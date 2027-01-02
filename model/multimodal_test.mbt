fn multimodal_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn multimodal_messages(path : String) -> Array[Json] {
  [
    multimodal_obj([
      ("role", Json::string("user")),
      ("content", Json::string("请识别图片")),
      (
        "attachments",
        Json::array([
          multimodal_obj([
            ("kind", Json::string("file")),
            ("path", Json::string(path)),
            ("mime", Json::string("image/png")),
            ("name", Json::string("pixel.png")),
            ("sizeBytes", Json::number(5.0, repr="5")),
          ]),
        ]),
      ),
    ]),
  ]
}

fn multimodal_config(kind : String, port : Int) -> @model.ProviderConfig {
  {
    id: "p_" + kind,
    kind: kind,
    base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
    api_key: "sk-image-test",
    models: [{ id: "vision", context_window: 8192, max_output: 512, capabilities: ["vision", "tools"], token_counter: "generic-v1", token_counter_explicit: false }],
    headers: Map([]),
  }
}

fn multimodal_has_data_url(value : Json) -> Bool {
  value.stringify().contains("data:image/png;base64,aGVsbG8=")
}

async test "stream_agent materializes images for chat responses and anthropic" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let body = conn.text.read_all()
        captured.push(@json.parse(body))
        conn.send_response(200, "OK")
        if request.path.contains("/messages") {
          conn.text.write(
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"ok\"}}\n\n",
          )
          conn.text.write("data: {\"type\":\"message_stop\"}\n\n")
        } else if request.path.contains("/responses") {
          conn.text.write(
            "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"ok\"}\n\n",
          )
          conn.text.write(
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":9,\"output_tokens\":1}}}\n\n",
          )
        } else {
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n")
          conn.text.write("data: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-multimodal-")
    let image_path = @platform.path_join(@platform.normalize_path(root), "pixel.png")
    @fs.write_text(image_path, "hello")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
      })
    }
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let run = async fn(kind : String) {
      let outcome = @model.stream_agent(
        multimodal_config(kind, port.to_int()),
        "vision",
        multimodal_messages(image_path),
        [],
        "system",
        on_delta,
        fn() { false },
      )
      match outcome {
        Ok(result) => @test.assert_eq(result.text, "ok")
        _ => @test.fail("expected multimodal provider response")
      }
    }
    run("openai-compatible")
    run("openai-responses")
    run("anthropic")
    @test.assert_eq(captured.length(), 3)
    @test.assert_eq(multimodal_has_data_url(captured[0]), true)
    @test.assert_eq(multimodal_has_data_url(captured[1]), true)
    @test.assert_eq(multimodal_has_data_url(captured[2]), false)
    @test.assert_eq(captured[2].stringify().contains("aGVsbG8="), true)
    @test.assert_eq(captured[0].stringify().contains("image_url"), true)
    @test.assert_eq(captured[1].stringify().contains("input_image"), true)
    @test.assert_eq(captured[2].stringify().contains("\"type\":\"image\""), true)
    @test.assert_eq(captured[2].stringify().contains("\"media_type\":\"image/png\""), true)
    let missing = @model.stream_agent(
      multimodal_config("openai-compatible", port.to_int()),
      "vision",
      multimodal_messages(@platform.path_join(root, "missing.png")),
      [],
      "system",
      on_delta,
      fn() { false },
    )
    match missing {
      Failed(failure) => {
        @test.assert_eq(failure.category, "media_input_invalid")
        @test.assert_eq(failure.retryable, false)
      }
      _ => @test.fail("expected missing image failure")
    }
    @test.assert_eq(captured.length(), 3)
  })
}

fn multimodal_messages_with_detail(path : String, detail : String) -> Array[Json] {
  [
    multimodal_obj([
      ("role", Json::string("user")),
      ("content", Json::string("请识别图片")),
      (
        "attachments",
        Json::array([
          multimodal_obj([
            ("kind", Json::string("file")),
            ("path", Json::string(path)),
            ("mime", Json::string("image/png")),
            ("name", Json::string("pixel.png")),
            ("sizeBytes", Json::number(5.0, repr="5")),
            ("detail", Json::string(detail)),
          ]),
        ]),
      ),
    ]),
  ]
}

fn multimodal_collect_image_blocks(value : Json, out : Array[Json]) -> Unit {
  match value {
    Object(map) => {
      let is_image = match map.get("type") {
        Some(String(kind)) =>
          kind == "image_url" || kind == "input_image" || kind == "image"
        _ => false
      }
      if is_image {
        out.push(value)
      }
      for _key, child in map {
        multimodal_collect_image_blocks(child, out)
      }
    }
    Array(items) =>
      for item in items {
        multimodal_collect_image_blocks(item, out)
      }
    _ => ()
  }
}

fn multimodal_optional_string(value : Json?) -> String? {
  match value {
    Some(String(text)) => Some(text)
    _ => None
  }
}

fn multimodal_image_detail(block : Json, kind : String) -> String? {
  match block {
    Object(map) =>
      if kind == "openai-compatible" {
        match map.get("image_url") {
          Some(Object(image)) => multimodal_optional_string(image.get("detail"))
          _ => None
        }
      } else {
        multimodal_optional_string(map.get("detail"))
      }
    _ => None
  }
}

async test "stream_agent forwards image detail only for OpenAI protocols" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let body = conn.text.read_all()
        captured.push(@json.parse(body))
        conn.send_response(200, "OK")
        if request.path.contains("/messages") {
          conn.text.write(
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"ok\"}}\n\n",
          )
          conn.text.write("data: {\"type\":\"message_stop\"}\n\n")
        } else if request.path.contains("/responses") {
          conn.text.write(
            "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"ok\"}\n\n",
          )
          conn.text.write(
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":9,\"output_tokens\":1}}}\n\n",
          )
        } else {
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n")
          conn.text.write("data: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-multimodal-detail-")
    let image_path = @platform.path_join(@platform.normalize_path(root), "pixel.png")
    @fs.write_text(image_path, "hello")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
          _ => ()
        }
      })
    }
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let run = async fn(kind : String, detail : String) {
      let outcome = @model.stream_agent(
        multimodal_config(kind, port.to_int()),
        "vision",
        multimodal_messages_with_detail(image_path, detail),
        [],
        "system",
        on_delta,
        fn() { false },
      )
      match outcome {
        Ok(result) => @test.assert_eq(result.text, "ok")
        _ => @test.fail("expected detailed multimodal response")
      }
    }
    run("openai-compatible", "high")
    run("openai-responses", "high")
    run("anthropic", "high")
    run("openai-compatible", "auto")
    run("openai-responses", "auto")
    run("anthropic", "auto")
    @test.assert_eq(captured.length(), 6)
    let kinds = [
      "openai-compatible", "openai-responses", "anthropic",
      "openai-compatible", "openai-responses", "anthropic",
    ]
    for index, kind in kinds {
      let blocks : Array[Json] = []
      multimodal_collect_image_blocks(captured[index], blocks)
      @test.assert_eq(blocks.length(), 1)
      let detail = multimodal_image_detail(blocks[0], kind)
      if index < 3 {
        if kind == "anthropic" {
          @test.assert_eq(detail is None, true)
          @test.assert_eq(captured[index].stringify().contains("\"detail\""), false)
        } else {
          @test.assert_eq(detail, Some("high"))
        }
      } else {
        @test.assert_eq(detail is None, true)
        @test.assert_eq(captured[index].stringify().contains("\"detail\""), false)
      }
    }
  })
}
