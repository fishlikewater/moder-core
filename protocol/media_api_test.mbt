fn media_parse(text : String) -> Json {
  try @json.parse(text) catch {
    _ => abort("media test could not parse JSON: " + text)
  }
}

async fn media_run_line(server : @protocol.Server, line : String) -> Json {
  match server.handle_line(line) {
    Some(text) => media_parse(text)
    None => abort("expected media protocol response line")
  }
}

fn media_test_field(value : Json, key : String) -> Json {
  match value {
    Object(obj) =>
      match obj.get(key) {
        Some(field) => field
        None => abort("missing JSON field: " + key)
      }
    _ => abort("expected JSON object while reading field: " + key)
  }
}

fn media_test_string(value : Json, key : String) -> String {
  match media_test_field(value, key) {
    String(text) => text
    _ => abort("expected string JSON field: " + key)
  }
}

fn media_test_has_field(value : Json, key : String) -> Bool {
  match value {
    Object(obj) => obj.contains(key)
    _ => abort("expected JSON object while checking field: " + key)
  }
}

fn media_test_error_code(response : Json) -> Int32 {
  match media_test_field(media_test_field(response, "error"), "code") {
    Number(code, ..) => code.to_int()
    _ => abort("error.code is not a number")
  }
}

fn media_test_frame_id(frame : Json) -> Int? {
  match frame {
    Object(fields) =>
      match fields.get("id") {
        Some(Number(value, ..)) => Some(value.to_int())
        _ => None
      }
    _ => None
  }
}

fn media_test_frame_method(frame : Json) -> String {
  match frame {
    Object(fields) =>
      match fields.get("method") {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn media_test_frame_job_id(frame : Json) -> String? {
  match frame {
    Object(fields) =>
      match fields.get("params") {
        Some(Object(params)) =>
          match params.get("jobId") {
            Some(String(value)) => Some(value)
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

fn media_init_request(id : Int, workspace_root : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_media\",\"root\":\"" +
  workspace_root +
  "\"}}}"
}

fn media_provider_set_json(id : Int, base_url : String, api_key : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"" +
  base_url +
  "\",\"apiKey\":\"" +
  api_key +
  "\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}],\"imageModels\":[{\"id\":\"img-a\"},{\"id\":\"img-b\"}]}]}}"
}

fn media_session_create_json(id : Int, session_id : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_media\",\"sessionId\":\"" +
  session_id +
  "\",\"title\":\"media\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}"
}

async test "media protocol validates provider imageModels and media job lifecycle" {
  let root = @fs.tmpdir(prefix="moder-media-protocol-")
  let workspace = @fs.tmpdir(prefix="moder-media-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(
        @platform.to_os_path(root),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
      let _ = try @fs.remove(
        @platform.to_os_path(workspace),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let init = media_run_line(
    server,
    media_init_request(1, workspace_norm),
  )
  let capabilities = media_test_field(
    media_test_field(init, "result"),
    "capabilities",
  )
  @test.assert_eq(
    media_test_field(capabilities, "media"),
    Json::boolean(true),
  )
  let bad_models = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\"a\"},{\"id\":\"a\"}]}]}}",
  )
  @test.assert_eq(media_test_error_code(bad_models), -32602)
  let empty_models = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[]}]}}",
  )
  @test.assert_eq(media_test_error_code(empty_models), -32602)
  let anthropic_images = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"anthropic\",\"baseUrl\":\"http://127.0.0.1:1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\"a\"}]}]}}",
  )
  @test.assert_eq(media_test_error_code(anthropic_images), -32602)
  let valid = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\"good\"}]}]}}",
  )
  @test.assert_eq(
    media_test_field(media_test_field(valid, "result"), "applied"),
    Json::boolean(true),
  )
  let rejected_replace = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\" \"}]}]}}",
  )
  @test.assert_eq(media_test_error_code(rejected_replace), -32602)
  let _ = media_run_line(server, media_session_create_json(7, "sess_validation"))
  for fields in [
    "\"prompt\":\"   \"",
    "\"prompt\":\"draw\",\"count\":0",
    "\"prompt\":\"draw\",\"count\":5",
    "\"prompt\":\"draw\",\"count\":1.5",
    "\"prompt\":\"draw\",\"count\":4294967297",
    "\"prompt\":\"draw\",\"size\":\" \"",
    "\"prompt\":\"draw\",\"quality\":\"" + "x".repeat(33) + "\"",
    "\"prompt\":\"draw\",\"model\":{\"modelId\":\" \"}",
    "\"prompt\":\"draw\",\"model\":false",
  ] {
    let response = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_validation\"," + fields + "}}",
    )
    @test.assert_eq(media_test_has_field(response, "error"), true)
    @test.assert_eq(media_test_error_code(response), -32602)
  }
  let unknown = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_validation\",\"prompt\":\"draw\",\"model\":{\"modelId\":\"m1\"}}}",
  )
  @test.assert_eq(media_test_error_code(unknown), -32006)
  @test.assert_eq(server.take_pending_media() is None, true)
  let preserved = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_validation\",\"prompt\":\"still valid\"}}",
  )
  @test.assert_eq(
    media_test_string(media_test_field(preserved, "result"), "status"),
    "queued",
  )
}

async test "media running cancellation produces one terminal event and never retries" {
  let root = @fs.tmpdir(prefix="moder-media-running-")
  defer @async.protect_from_cancel(async fn() {
    @fs.remove(root, recursive=true, allow_missing=true)
  })
  let frames : Array[Json] = []
  let server = @protocol.Server::with_sink(
    "0.1.5", "win32", "x64", root, true,
    fn(frame) { frames.push(media_parse(frame)) },
  )
  let _ = media_run_line(server, media_init_request(1, @platform.normalize_path(root)))
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let url = "http://127.0.0.1:" + http_server.local_addr().port.to_string() + "/v1"
    let _ = media_run_line(server, media_provider_set_json(2, url, "sk-running-secret"))
    let _ = media_run_line(server, media_session_create_json(3, "sess_running"))
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        @async.sleep(10000)
      })
    })
    for index in 0..<2 {
      let accepted = media_run_line(
        server,
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_running\",\"prompt\":\"cancel live\"}}",
      )
      let job_id = media_test_string(media_test_field(accepted, "result"), "jobId")
      let job = match server.take_pending_media() {
        Some(value) => value
        None => fail("expected queued job")
      }
      let task = group.spawn(async fn() { server.complete_media_job(job) })
      @async.with_timeout(3000, async fn() {
        while requests == index { @async.sleep(5) }
        if index == 0 {
          let reply = media_run_line(server,
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" + job_id + "\"}}",
          )
          let result = media_test_field(reply, "result")
          @test.assert_eq(media_test_string(result, "status"), "running")
          @test.assert_eq(media_test_field(result, "cancelled"), Json::boolean(true))
        } else {
          let _ = server.handle_line(
            "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"" + job_id + "\"}}",
          )
        }
        task.wait()
      })
      let events = frames.filter(fn(frame) {
        media_test_string(frame, "method").has_prefix("media/") &&
        media_test_string(media_test_field(frame, "params"), "jobId") == job_id
      })
      @test.assert_eq(events.length(), 2)
      @test.assert_eq(media_test_string(events[0], "method"), "media/started")
      @test.assert_eq(media_test_string(events[1], "method"), "media/completed")
      let end = media_test_field(events[1], "params")
      @test.assert_eq(media_test_string(end, "status"), "cancelled")
      let end_error = media_test_field(end, "error")
      @test.assert_eq(media_test_string(end_error, "category"), "cancelled")
      @test.assert_eq(
        media_test_string(end_error, "reason"),
        if index == 0 { "cancelled_by_client" } else { "cancelled" },
      )
      @test.assert_eq(media_test_field(end, "images"), Json::array([]))
      @test.assert_eq(server.cancel_media_job(job_id, "late"), false)
    }
    @test.assert_eq(requests, 2)
  })
}

async test "media generate status cancel and completion emit safe events" {
  let root = @fs.tmpdir(prefix="moder-media-flow-")
  let workspace = @fs.tmpdir(prefix="moder-media-flow-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(
        @platform.to_os_path(root),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
      let _ = try @fs.remove(
        @platform.to_os_path(workspace),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    let mut mode = "ok"
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let _ = conn.text.read_all()
        if request.path == "/v1/images/generations" {
          requests = requests + 1
          if mode == "quota" {
            conn.send_response(429, "Too Many Requests")
            conn.text.write(
              "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"quota exhausted for sk-media-secret\"}}",
            )
          } else {
            conn.send_response(200, "OK")
            conn.text.write(
              "{\"data\":[{\"b64_json\":\"iVBORw0KGgpwbmc=\"}]}",
            )
          }
          conn.end_response()
        } else {
          conn.send_response(404, "Not Found")
          conn.end_response()
        }
      })
    })
    let base_url = "http://127.0.0.1:" + port.to_string() + "/v1"
    let provider = media_run_line(
      server,
      media_provider_set_json(2, base_url, "sk-media-secret"),
    )
    match media_test_field(media_test_field(provider, "result"), "providers") {
      Array(providers) => {
        @test.assert_eq(providers.length(), 1)
        @test.assert_eq(providers[0], Json::string("p1"))
      }
      _ => fail("expected providers array")
    }
    let _ = media_run_line(server, media_session_create_json(3, "sess_media"))
    let generated = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media\",\"prompt\":\"a red fox\",\"count\":1,\"size\":\"1024x1024\",\"quality\":\"high\"}}",
    )
    let accepted = media_test_field(generated, "result")
    @test.assert_eq(
      media_test_field(accepted, "accepted"),
      Json::boolean(true),
    )
    @test.assert_eq(media_test_string(accepted, "status"), "queued")
    @test.assert_eq(
      media_test_string(media_test_field(accepted, "model"), "providerId"),
      "p1",
    )
    @test.assert_eq(
      media_test_string(media_test_field(accepted, "model"), "modelId"),
      "img-a",
    )
    let job_id = media_test_string(accepted, "jobId")
    let status = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      job_id +
      "\"}}",
    )
    @test.assert_eq(
      media_test_string(media_test_field(status, "result"), "status"),
      "queued",
    )
    let job = match server.take_pending_media() {
      Some(value) => value
      None => abort("expected pending media job")
    }
    let queued_result = media_test_field(status, "result")
    @test.assert_eq(media_test_string(queued_result, "prompt"), "a red fox")
    @test.assert_eq(media_test_field(queued_result, "count"), Json::number(1.0))
    @test.assert_eq(media_test_string(queued_result, "size"), "1024x1024")
    @test.assert_eq(media_test_string(queued_result, "quality"), "high")
    let cancelled = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
      job_id +
      "\"}}",
    )
    @test.assert_eq(
      media_test_field(media_test_field(cancelled, "result"), "cancelled"),
      Json::boolean(true),
    )
    server.complete_media_job(job)
    let cancelled_status = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      job_id +
      "\"}}",
    )
    let cancelled_result = media_test_field(cancelled_status, "result")
    @test.assert_eq(
      media_test_string(cancelled_result, "status"),
      "cancelled",
    )
    @test.assert_eq(requests, 0)
    @test.assert_eq(media_test_string(media_test_field(cancelled_result, "error"), "code"), "cancelled")
    @test.assert_eq(server.cancel_media_job(job_id, "again"), false)

    let second = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media\",\"prompt\":\"a blue bird\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"img-b\"}}}",
    )
    let second_job_id = media_test_string(
      media_test_field(second, "result"),
      "jobId",
    )
    let second_job = match server.take_pending_media() {
      Some(value) => value
      None => abort("expected second pending media job")
    }
    let second_snapshot = media_test_field(
      media_run_line(
        server,
        "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
        second_job_id +
        "\"}}",
      ),
      "result",
    )
    @test.assert_eq(media_test_string(second_snapshot, "prompt"), "a blue bird")
    @test.assert_eq(media_test_field(second_snapshot, "count"), Json::number(1.0))
    @test.assert_eq(
      media_test_has_field(second_snapshot, "size"),
      false,
    )
    @test.assert_eq(
      media_test_has_field(second_snapshot, "quality"),
      false,
    )
    server.complete_media_job(second_job)
    let completed = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      second_job_id +
      "\"}}",
    )
    let completed_result = media_test_field(completed, "result")
    @test.assert_eq(media_test_string(completed_result, "status"), "completed")
    @test.assert_eq(server.cancel_media_job(second_job_id, "late"), false)
    server.complete_media_job(second_job)
    match media_test_field(completed_result, "images") {
      Array(images) => {
        @test.assert_eq(images.length(), 1)
        let first = images[0]
        @test.assert_eq(media_test_string(first, "mimeType"), "image/png")
        let artifact_path = media_test_string(first, "artifactPath")
        @test.assert_eq(@fs.exists(@platform.to_os_path(artifact_path)), true)
      }
      _ => fail("expected images array")
    }
    @test.assert_eq(requests, 1)
    let events = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_media\",\"fromSeq\":1,\"limit\":100}}",
    )
    match media_test_field(media_test_field(events, "result"), "events") {
      Array(items) => {
        let mut started = 0
        let mut completed_events = 0
        for item in items {
          let event_name = media_test_string(item, "method")
          if event_name == "media/started" {
            started = started + 1
          } else if event_name == "media/completed" {
            completed_events = completed_events + 1
            let serialized = item.stringify()
            @test.assert_eq(serialized.contains("base64"), false)
            @test.assert_eq(serialized.contains("sk-media-secret"), false)
          }
        }
        @test.assert_eq(started, 1)
        @test.assert_eq(completed_events, 2)
      }
      _ => fail("expected session events array")
    }

    mode = "quota"
    let failed = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media\",\"prompt\":\"quota test\"}}",
    )
    let failed_job_id = media_test_string(
      media_test_field(failed, "result"),
      "jobId",
    )
    let failed_job = match server.take_pending_media() {
      Some(value) => value
      None => abort("expected failed pending media job")
    }
    server.complete_media_job(failed_job)
    let failed_status = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      failed_job_id +
      "\"}}",
    )
    let failed_result = media_test_field(failed_status, "result")
    @test.assert_eq(media_test_string(failed_result, "status"), "failed")
    @test.assert_eq(server.cancel_media_job(failed_job_id, "late"), false)
    let error_obj = media_test_field(failed_result, "error")
    @test.assert_eq(media_test_string(error_obj, "code"), "provider_error")
    @test.assert_eq(
      media_test_string(error_obj, "category"),
      "insufficient_quota",
    )
    @test.assert_eq(
      media_test_field(error_obj, "retryable"),
      Json::boolean(false),
    )
    @test.assert_eq(
      media_test_string(error_obj, "message").contains("余额或额度不足"),
      true,
    )
    @test.assert_eq(requests, 2)
    let missing = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"media/status\",\"params\":{\"jobId\":\"media_missing\"}}",
    )
    @test.assert_eq(media_test_error_code(missing), -32013)
  })
}

async test "media network failure is reported as media_error without breaking the session" {
  let root = @fs.tmpdir(prefix="moder-media-net-")
  let workspace = @fs.tmpdir(prefix="moder-media-net-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(
        @platform.to_os_path(root),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
      let _ = try @fs.remove(
        @platform.to_os_path(workspace),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.5", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(
    server,
    media_provider_set_json(2, "http://127.0.0.1:1/v1", "sk-media-secret"),
  )
  let _ = media_run_line(server, media_session_create_json(3, "sess_net"))
  let generated = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_net\",\"prompt\":\"network fail\"}}",
  )
  let job_id = media_test_string(media_test_field(generated, "result"), "jobId")
  let job = match server.take_pending_media() {
    Some(value) => value
    None => abort("expected pending media job")
  }
  server.complete_media_job(job)
  let status = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
    job_id +
    "\"}}",
  )
  let result = media_test_field(status, "result")
  @test.assert_eq(media_test_string(result, "status"), "failed")
  let error_obj = media_test_field(result, "error")
  @test.assert_eq(media_test_string(error_obj, "code"), "media_error")
  @test.assert_eq(
    media_test_string(error_obj, "category"),
    "network_error",
  )
  @test.assert_eq(
    media_test_field(error_obj, "retryable"),
    Json::boolean(false),
  )
  let message = media_test_string(error_obj, "message")
  @test.assert_eq(message.contains("无法连接图片服务"), true)
  @test.assert_eq(message.contains("sk-media-secret"), false)
  let next = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_net\",\"prompt\":\"still usable\"}}",
  )
  @test.assert_eq(
    media_test_string(media_test_field(next, "result"), "status"),
    "queued",
  )
}

async test "request cancel and session delete cancel media jobs" {
  let root = @fs.tmpdir(prefix="moder-media-cancel-")
  let workspace = @fs.tmpdir(prefix="moder-media-cancel-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(
        @platform.to_os_path(root),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
      let _ = try @fs.remove(
        @platform.to_os_path(workspace),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(
    server,
    media_provider_set_json(2, "http://127.0.0.1:1/v1", "sk-media-secret"),
  )
  let _ = media_run_line(server, media_session_create_json(3, "sess_cancel"))
  let generated = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_cancel\",\"prompt\":\"cancel me\"}}",
  )
  let job_id = media_test_string(media_test_field(generated, "result"), "jobId")
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"" +
    job_id +
    "\"}}",
  )
  let job = match server.take_pending_media() {
    Some(value) => value
    None => abort("expected pending job for request cancel")
  }
  server.complete_media_job(job)
  let status = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
    job_id +
    "\"}}",
  )
  @test.assert_eq(
    media_test_string(media_test_field(status, "result"), "status"),
    "cancelled",
  )

  let generated2 = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_cancel\",\"prompt\":\"delete session\"}}",
  )
  let job2_id = media_test_string(
    media_test_field(generated2, "result"),
    "jobId",
  )
  let _ = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_cancel\"}}",
  )
  @test.assert_eq(server.take_pending_media() is None, true)
  let status2 = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
    job2_id +
    "\"}}",
  )
  @test.assert_eq(media_test_has_field(status2, "error"), true)
}

async test "media capabilities expose unsupported kinds without creating jobs" {
  let root = @fs.tmpdir(prefix="moder-media-capabilities-")
  let workspace = @fs.tmpdir(prefix="moder-media-capabilities-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(@platform.to_os_path(root), recursive=true, allow_missing=true) catch { _ => () }
      let _ = try @fs.remove(@platform.to_os_path(workspace), recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let capabilities = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"media/capabilities\",\"params\":{}}",
  )
  let kinds = media_test_field(media_test_field(capabilities, "result"), "kinds")
  @test.assert_eq(kinds.stringify().contains("image_generation"), true)
  @test.assert_eq(kinds.stringify().contains("video_generation"), true)
  let unsupported = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"media/video\",\"params\":{\"prompt\":\"clip\"}}",
  )
  @test.assert_eq(media_test_error_code(unsupported), -32008)
  @test.assert_eq(
    media_test_string(media_test_field(unsupported, "error"), "message").contains("video_generation"),
    true,
  )
  @test.assert_eq(server.take_pending_media() is None, true)
}

async test "media cancellation and completed snapshots include kind across restart" {
  let root = @fs.tmpdir(prefix="moder-media-persist-")
  let workspace = @fs.tmpdir(prefix="moder-media-persist-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(@platform.to_os_path(root), recursive=true, allow_missing=true) catch { _ => () }
      let _ = try @fs.remove(@platform.to_os_path(workspace), recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let _ = conn.text.read_all()
        if request.path == "/v1/images/generations" {
          conn.send_response(200, "OK")
          conn.text.write(
            "{\"data\":[{\"b64_json\":\"iVBORw0KGgpwbmc=\"}]}",
          )
        } else {
          conn.send_response(404, "Not Found")
        }
        conn.end_response()
      })
    })
    let base_url = "http://127.0.0.1:" + port.to_string() + "/v1"
    let _ = media_run_line(
      server,
      media_provider_set_json(2, base_url, "sk-media-secret"),
    )
    let _ = media_run_line(
      server,
      media_session_create_json(3, "sess_media_persist"),
    )

    let queued = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media_persist\",\"prompt\":\"cancel before restart\"}}",
    )
    let cancelled_id = media_test_string(
      media_test_field(queued, "result"),
      "jobId",
    )
    let cancelled_reply = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
      cancelled_id +
      "\",\"reason\":\"user_cancelled\"}}",
    )
    @test.assert_eq(
      media_test_field(media_test_field(cancelled_reply, "result"), "cancelled"),
      Json::boolean(true),
    )
    let _ = server.take_pending_media()

    let restarted = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
    let _ = media_run_line(restarted, media_init_request(6, workspace_norm))
    let cancelled_status = media_run_line(
      restarted,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      cancelled_id +
      "\"}}",
    )
    let cancelled_result = media_test_field(cancelled_status, "result")
    @test.assert_eq(media_test_string(cancelled_result, "kind"), "media")
    @test.assert_eq(media_test_string(cancelled_result, "status"), "cancelled")
    let cancelled_error = media_test_field(cancelled_result, "error")
    @test.assert_eq(media_test_string(cancelled_error, "code"), "cancelled")
    @test.assert_eq(media_test_string(cancelled_error, "category"), "cancelled")
    @test.assert_eq(
      media_test_string(cancelled_error, "reason"),
      "user_cancelled",
    )
    @test.assert_eq(media_test_field(cancelled_error, "retryable"), Json::boolean(false))
    let listed = media_run_line(
      restarted,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_media_persist\"}}",
    )
    let listed_jobs = media_test_field(media_test_field(listed, "result"), "jobs")
    @test.assert_eq(listed_jobs.stringify().contains("\"kind\":\"media\""), true)
    @test.assert_eq(listed_jobs.stringify().contains("job_recovery_failed"), false)

    let completed = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media_persist\",\"prompt\":\"persist terminal snapshot\"}}",
    )
    let completed_id = media_test_string(
      media_test_field(completed, "result"),
      "jobId",
    )
    let job = match server.take_pending_media() {
      Some(value) => value
      None => abort("expected pending media job")
    }
    server.complete_media_job(job)
    let reloaded = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
    let _ = media_run_line(reloaded, media_init_request(10, workspace_norm))
    let completed_status = media_run_line(
      reloaded,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      completed_id +
      "\"}}",
    )
    let completed_result = media_test_field(completed_status, "result")
    @test.assert_eq(media_test_string(completed_result, "kind"), "media")
    @test.assert_eq(media_test_string(completed_result, "status"), "completed")
    @test.assert_eq(
      completed_result.stringify().contains("\"prompt\":\"persist terminal snapshot\""),
      true,
    )
  })
}

async test "media idempotency fingerprint ignores options schema order" {
  let root = @fs.tmpdir(prefix="moder-media-fingerprint-")
  let workspace = @fs.tmpdir(prefix="moder-media-fingerprint-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer @async.protect_from_cancel(async fn() {
    for path in [root, workspace] {
      let _ = try @fs.remove(
        @platform.to_os_path(path),
        recursive=true,
        allow_missing=true,
      ) catch {
        _ => ()
      }
    }
  })
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let first_config = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"img-order\",\"protocolFamily\":\"openai-images\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"style\":{\"type\":\"string\"},\"background\":{\"type\":\"string\"}}}]}]}}"
  let second_config = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"img-order\",\"protocolFamily\":\"openai-images\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"background\":{\"type\":\"string\"},\"style\":{\"type\":\"string\"}}}]}]}}"
  let _ = media_run_line(server, first_config)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_fingerprint"),
  )
  let request = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_fingerprint\",\"prompt\":\"ordered options\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"img-order\"},\"idempotencyKey\":\"order-key\",\"providerOptions\":{\"style\":\"vivid\",\"background\":\"opaque\"}}}"
  let first = media_test_field(media_run_line(server, request), "result")
  let job_id = media_test_string(first, "jobId")
  let _ = server.take_pending_media()
  let _ = media_run_line(server, second_config)
  let replay = media_test_field(
    media_run_line(server, request),
    "result",
  )
  @test.assert_eq(
    media_test_field(replay, "replayed"),
    Json::boolean(true),
  )
  @test.assert_eq(media_test_string(replay, "jobId"), job_id)
  @test.assert_eq(server.take_pending_media() is None, true)
}

fn media_models_provider_set_json(
  id : Int,
  base_url : String,
  api_key : String,
  media_models : String,
) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"" +
  base_url +
  "\",\"apiKey\":\"" +
  api_key +
  "\",\"headers\":{\"X-Custom-Secret\":\"header-secret\"},\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}],\"mediaModels\":" +
  media_models +
  "}]}}"
}

fn media_fake_png_bytes() -> Bytes {
  Bytes::from_array([
    b'\x89',
    b'P',
    b'N',
    b'G',
    b'\x0D',
    b'\x0A',
    b'\x1A',
    b'\x0A',
  ])
}

fn media_async_provider_set_json(id : Int) -> String {
  media_models_provider_set_json(
    id,
    "http://127.0.0.1:1/v1",
    "sk-async-secret",
    "[{\"id\":\"async-img\",\"protocolFamily\":\"fake-async\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"provider\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"seed\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":10}}},{\"id\":\"async-nocancel\",\"protocolFamily\":\"fake-async\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"unsupported\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"seed\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":10}}},{\"id\":\"async-core\",\"protocolFamily\":\"fake-async\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"core\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"seed\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":10}}}]",
  )
}

fn media_async_fake_adapter(
  submit_calls : Array[String],
  cancel_calls : Array[String],
  poll_calls : Array[String],
  poll_counts : Map[String, Int],
) -> @media.MediaProviderAdapter {
  {
    contract: {
      family: "fake-async",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: ["seed"],
      constraints: [],
    },
    submit: async fn(
      context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      submit_calls.push(context.request.prompt)
      @async.sleep(0)
      if context.request.prompt == "secret failure" {
        return @media.MediaSubmitResult::Failed({
          message: "provider rejected sk-async-secret header-secret Bearer token https://provider.invalid/download?sig=provider-url-secret data:image/png;base64,aGVsbG8tc2VjcmV0LWFydGlmYWN0 iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgQIA",
          status: 500,
          retryable: false,
          category: "server_error",
          provider_code: Some("bad/code"),
        })
      }
      let handle = match context.request.prompt {
        "idempotent job" => "job_idem"
        "idempotent cancel job" => "job_idem_cancel"
        "cancel job" => "job_cancel"
        "adapter cancel unsupported job" => "job_adapter_unsupported"
        "unsupported cancel job" => "job_unsupported_cancel"
        "restart job" => "job_restart"
        _ => "job_other"
      }
      @media.MediaSubmitResult::Pending({
        provider_job_id: handle,
        poll_after_ms: Some(1000),
      })
    },
    poll: async fn(
      context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      poll_calls.push(context.handle.provider_job_id)
      @async.sleep(0)
      if context.handle.provider_job_id == "job_cancel" {
        return @media.MediaPollResult::Cancelled
      }
      let count = match poll_counts.get(context.handle.provider_job_id) {
        Some(value) => value
        None => 0
      }
      poll_counts.set(context.handle.provider_job_id, count + 1)
      if context.handle.provider_job_id == "job_idem" {
        if count == 0 {
          @media.MediaPollResult::Running({
            percent: Some(40),
            poll_after_ms: Some(1000),
          })
        } else {
          let payload : @media.MediaArtifactPayload = {
            bytes: media_fake_png_bytes(),
            mime_type: None,
          }
          @media.MediaPollResult::Completed([payload, payload])
        }
      } else {
        @media.MediaPollResult::Pending({
          percent: Some(10),
          poll_after_ms: Some(1000),
        })
      }
    },
    cancel: async fn(
      context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      cancel_calls.push(context.handle.provider_job_id)
      @async.sleep(0)
      if context.handle.provider_job_id == "job_adapter_unsupported" {
        @media.MediaCancelResult::Unsupported
      } else {
        @media.MediaCancelResult::Accepted
      }
    },
  }
}

async test "media unified requests validate options and keep provider fields at adapter boundary" {
  let root = @fs.tmpdir(prefix="moder-media-unified-")
  let workspace = @fs.tmpdir(prefix="moder-media-unified-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let server = @protocol.Server::new(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  for invalid_models in [
    "[{\"id\":\"dup\"},{\"id\":\"dup\"}]",
    "[{\"id\":\"bad\",\"unknown\":true}]",
    "[{\"id\":\"bad\",\"kinds\":[\"image\"],\"operations\":[\"video_generation\"]}]",
    "[{\"id\":\"bad\",\"optionsSchema\":{\"style\":{\"type\":\"choice\"}}}]",
    "[]",
  ] {
    let rejected = media_run_line(
      server,
      media_models_provider_set_json(
        2,
        "http://127.0.0.1:1/v1",
        "sk-unified-secret",
        invalid_models,
      ),
    )
    @test.assert_eq(media_test_error_code(rejected), -32602)
  }
  let duplicate_legacy = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\"shared\"}],\"mediaModels\":[{\"id\":\"shared\"}]}]}}",
  )
  @test.assert_eq(media_test_error_code(duplicate_legacy), -32602)

  let configured = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-unified-secret\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"img-options\",\"protocolFamily\":\"openai-images\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"core\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"style\":{\"type\":\"string\",\"enum\":[\"vivid\",\"natural\"]},\"background\":{\"type\":\"string\",\"enum\":[\"transparent\",\"opaque\"]},\"seed\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":10}}},{\"id\":\"vid-1\",\"protocolFamily\":\"video-contract\",\"kinds\":[\"video\"],\"operations\":[\"video_generation\"],\"cancel\":\"unsupported\",\"artifactTypes\":[\"video/mp4\"]}]}]}}",
  )
  @test.assert_eq(
    media_test_field(
      media_test_field(configured, "result"),
      "applied",
    ),
    Json::boolean(true),
  )
  let capabilities = media_test_field(
    media_test_field(
      media_run_line(
        server,
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/capabilities\",\"params\":{}}",
      ),
      "result",
    ),
    "kinds",
  )
  let image_entry = match capabilities {
    Array(items) if items.length() == 4 => items[0]
    _ => fail("expected four media capability entries")
  }
  @test.assert_eq(
    media_test_string(image_entry, "kind"),
    "image_generation",
  )
  @test.assert_eq(
    media_test_field(image_entry, "supported"),
    Json::boolean(true),
  )
  let models = match media_test_field(image_entry, "models") {
    Array(items) => items
    _ => fail("expected media capability models")
  }
  @test.assert_eq(models.length(), 1)
  @test.assert_eq(
    media_test_string(models[0], "protocolFamily"),
    "openai-images",
  )
  let options = media_test_field(models[0], "optionsSchema")
  @test.assert_eq(
    media_test_string(media_test_field(options, "style"), "type"),
    "string",
  )
  @test.assert_eq(
    media_test_string(media_test_field(options, "background"), "type"),
    "string",
  )
  @test.assert_eq(media_test_has_field(options, "seed"), false)
  let constraints = match media_test_field(models[0], "constraints") {
    Array(items) => items
    _ => fail("expected media capability constraints")
  }
  @test.assert_eq(
    constraints.contains(Json::string("size")),
    true,
  )
  @test.assert_eq(
    constraints.contains(Json::string("quality")),
    true,
  )
  let video_entry = match capabilities {
    Array(items) if items.length() == 4 => items[3]
    _ => fail("expected video capability entry")
  }
  @test.assert_eq(
    media_test_field(video_entry, "supported"),
    Json::boolean(false),
  )
  @test.assert_eq(
    media_test_string(video_entry, "reason"),
    "provider_contract_unavailable",
  )

  let _ = media_run_line(server, media_session_create_json(5, "sess_unified"))
  let video_rejected = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_unified\",\"kind\":\"video\",\"prompt\":\"a fox\"}}",
  )
  @test.assert_eq(media_test_error_code(video_rejected), -32008)
  for invalid_params in [
    "\"prompt\":\"draw\",\"unknown\":true",
    "\"prompt\":\"draw\",\"constraints\":{\"unknown\":1}",
    "\"prompt\":\"draw\",\"inputs\":[{\"artifactPath\":\"a.png\",\"extra\":1}]",
    "\"prompt\":\"draw\",\"providerOptions\":{\"unknown\":true}",
    "\"prompt\":\"draw\",\"providerOptions\":{\"seed\":7}",
    "\"prompt\":\"draw\",\"providerOptions\":{\"style\":\"painterly\"}",
    "\"prompt\":\"draw\",\"providerOptions\":{\"style\":false}",
    "\"prompt\":\"draw\",\"size\":\"512x512\",\"constraints\":{\"size\":\"1024x1024\"}",
    "\"prompt\":\"draw\",\"constraints\":{\"aspectRatio\":\"1:1\"}",
    "\"prompt\":\"draw\",\"constraints\":{\"durationSeconds\":5}",
    "\"prompt\":\"draw\",\"kind\":\"image\",\"operation\":\"video_generation\"",
  ] {
    let rejected = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_unified\"," +
      invalid_params +
      "}}",
    )
    @test.assert_eq(media_test_error_code(rejected), -32602)
  }
  @test.assert_eq(server.take_pending_media() is None, true)

  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let captured_bodies : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        captured_bodies.push(media_parse(body))
        conn.send_response(200, "OK")
        conn.text.write(
          "{\"data\":[{\"b64_json\":\"iVBORw0KGgo=\"}]}",
        )
        conn.end_response()
      })
    })
    let base_url = "http://127.0.0.1:" +
      http_server.local_addr().port.to_string() +
      "/v1"
    let _ = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"" +
      base_url +
      "\",\"apiKey\":\"sk-unified-secret\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"img-options\",\"protocolFamily\":\"openai-images\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"core\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"style\":{\"type\":\"string\",\"enum\":[\"vivid\",\"natural\"]}}}]}]}}",
    )
    let submitted = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_unified\",\"kind\":\"image\",\"operation\":\"image_generation\",\"prompt\":\"safe prompt\",\"count\":1,\"constraints\":{\"size\":\"1024x1024\",\"quality\":\"high\"},\"idempotencyKey\":\"opt-key\",\"providerOptions\":{\"style\":\"vivid\"}}}",
    )
    let accepted = media_test_field(submitted, "result")
    @test.assert_eq(
      media_test_string(accepted, "mediaKind"),
      "image",
    )
    @test.assert_eq(
      media_test_string(accepted, "operation"),
      "image_generation",
    )
    let job_id = media_test_string(accepted, "jobId")
    let job = match server.take_pending_media() {
      Some(value) => value
      None => fail("expected unified image job")
    }
    server.complete_media_job(job)
    @test.assert_eq(captured_bodies.length(), 1)
    let upstream = captured_bodies[0].stringify()
    @test.assert_eq(upstream.contains("\"style\":\"vivid\""), true)
    @test.assert_eq(upstream.contains("providerOptions"), false)
    let status = media_test_field(
      media_run_line(
        server,
        "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
        job_id +
        "\"}}",
      ),
      "result",
    )
    @test.assert_eq(media_test_string(status, "status"), "completed")
    @test.assert_eq(
      media_test_string(status, "mediaKind"),
      "image",
    )
    @test.assert_eq(
      media_test_string(status, "operation"),
      "image_generation",
    )
    @test.assert_eq(
      media_test_string(status, "cancelMode"),
      "core",
    )
    let serialized = status.stringify()
    @test.assert_eq(serialized.contains("providerOptions"), false)
    @test.assert_eq(serialized.contains("sk-unified-secret"), false)
    let events = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_unified\",\"fromSeq\":1,\"limit\":100}}",
    )
    let events_text = media_test_field(
      media_test_field(events, "result"),
      "events",
    ).stringify()
    @test.assert_eq(events_text.contains("providerOptions"), false)
    @test.assert_eq(events_text.contains("sk-unified-secret"), false)
    @test.assert_eq(events_text.contains("base64"), false)
  })
}

async test "media async adapter persists handles supports cancel idempotency and restart" {
  let root = @fs.tmpdir(prefix="moder-media-async-")
  let workspace = @fs.tmpdir(prefix="moder-media-async-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let submit_calls : Array[String] = []
  let cancel_calls : Array[String] = []
  let poll_calls : Array[String] = []
  let poll_counts : Map[String, Int] = Map([])
  let adapter = media_async_fake_adapter(
    submit_calls,
    cancel_calls,
    poll_calls,
    poll_counts,
  )
  let server = @protocol.Server::new(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_async"),
  )

  let first_line = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"idem-1\",\"providerOptions\":{\"seed\":7}}}"
  let first = media_run_line(server, first_line)
  let first_job_id = media_test_string(
    media_test_field(first, "result"),
    "jobId",
  )
  let first_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected async media job")
  }
  server.complete_media_job(first_job)
  @test.assert_eq(submit_calls.length(), 1)
  let submitted = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      first_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_string(submitted, "status"),
    "submitted",
  )
  @test.assert_eq(
    media_test_string(
      media_test_field(submitted, "providerHandle"),
      "providerJobId",
    ),
    "job_idem",
  )

  let replay_line = "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"idem-1\",\"providerOptions\":{\"seed\":7}}}"
  let replay = media_test_field(
    media_run_line(server, replay_line),
    "result",
  )
  @test.assert_eq(
    media_test_field(replay, "replayed"),
    Json::boolean(true),
  )
  @test.assert_eq(
    media_test_string(replay, "jobId"),
    first_job_id,
  )
  @test.assert_eq(
    media_test_string(replay, "status"),
    "submitted",
  )
  @test.assert_eq(server.take_pending_media() is None, true)
  @test.assert_eq(submit_calls.length(), 1)
  let conflict = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"idem-1\",\"providerOptions\":{\"seed\":8}}}",
  )
  @test.assert_eq(media_test_error_code(conflict), -32602)

  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 0)
  @test.assert_eq(server.next_media_poll_delay_ms() is Some(_), true)
  @async.sleep(1050)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 1)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 1)
  let running = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      first_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(running, "status"), "running")
  @test.assert_eq(
    media_test_field(
      media_test_field(running, "progress"),
      "percent",
    ),
    Json::number(40.0),
  )
  @async.sleep(1050)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 2)
  let completed = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      first_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(completed, "status"), "completed")
  let artifacts = match media_test_field(completed, "artifacts") {
    Array(items) => items
    _ => fail("expected artifacts")
  }
  @test.assert_eq(artifacts.length(), 2)
  for artifact in artifacts {
    let path = media_test_string(artifact, "artifactPath")
    @test.assert_eq(@fs.exists(@platform.to_os_path(path)), true)
  }
  let completed_replay = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"idem-1\",\"providerOptions\":{\"seed\":7}}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_string(completed_replay, "status"),
    "completed",
  )
  @test.assert_eq(submit_calls.length(), 1)

  let core_cancel_accepted = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":101,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent cancel job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-core\"},\"idempotencyKey\":\"idem-cancel-1\",\"providerOptions\":{\"seed\":7}}}",
  )
  let core_cancel_id = media_test_string(
    media_test_field(core_cancel_accepted, "result"),
    "jobId",
  )
  let core_cancel_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected idempotent core cancel job")
  }
  server.complete_media_job(core_cancel_job)
  let core_cancel_reply = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":102,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
      core_cancel_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_field(core_cancel_reply, "cancelled"),
    Json::boolean(true),
  )
  @test.assert_eq(
    media_test_string(media_test_field(core_cancel_reply, "cancel"), "mode"),
    "core",
  )

  let cancel_accepted = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"cancel job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let cancel_job_id = media_test_string(
    media_test_field(cancel_accepted, "result"),
    "jobId",
  )
  let cancel_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected cancel media job")
  }
  server.complete_media_job(cancel_job)
  let cancel_requested = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
    cancel_job_id +
    "\"}}",
  )
  let cancel_result = media_test_field(cancel_requested, "result")
  @test.assert_eq(
    media_test_field(cancel_result, "cancelled"),
    Json::boolean(true),
  )
  @test.assert_eq(
    media_test_string(cancel_result, "status"),
    "cancel_requested",
  )
  @test.assert_eq(
    media_test_string(
      media_test_field(cancel_result, "cancel"),
      "mode",
    ),
    "provider",
  )
  @test.assert_eq(cancel_calls.length(), 1)
  @test.assert_eq(cancel_calls[0], "job_cancel")
  let repeated_cancel = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
      cancel_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_field(repeated_cancel, "cancelled"),
    Json::boolean(true),
  )
  @test.assert_eq(cancel_calls.length(), 1)
  @async.sleep(1050)
  server.poll_media_jobs()
  let cancelled = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      cancel_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(cancelled, "status"), "cancelled")

  let adapter_unsupported = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"adapter cancel unsupported job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let adapter_unsupported_id = media_test_string(
    media_test_field(adapter_unsupported, "result"),
    "jobId",
  )
  let adapter_unsupported_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected adapter unsupported job")
  }
  server.complete_media_job(adapter_unsupported_job)
  let adapter_cancel_reply = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
      adapter_unsupported_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_field(adapter_cancel_reply, "cancelled"),
    Json::boolean(false),
  )
  @test.assert_eq(
    media_test_string(adapter_cancel_reply, "status"),
    "submitted",
  )
  @test.assert_eq(cancel_calls.length(), 2)

  let unsupported_cancel = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"unsupported cancel job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-nocancel\"}}}",
  )
  let unsupported_cancel_id = media_test_string(
    media_test_field(unsupported_cancel, "result"),
    "jobId",
  )
  let unsupported_cancel_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected unsupported cancel job")
  }
  server.complete_media_job(unsupported_cancel_job)
  let unsupported_reply = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":18,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
      unsupported_cancel_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_field(unsupported_reply, "cancelled"),
    Json::boolean(false),
  )
  @test.assert_eq(
    media_test_string(
      media_test_field(unsupported_reply, "cancel"),
      "mode",
    ),
    "unsupported",
  )

  let secret_job = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"secret failure\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let secret_job_id = media_test_string(
    media_test_field(secret_job, "result"),
    "jobId",
  )
  let secret_job_item = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected secret failure job")
  }
  server.complete_media_job(secret_job_item)
  let secret_status = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      secret_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(secret_status, "status"), "failed")
  let secret_text = secret_status.stringify()
  @test.assert_eq(secret_text.contains("sk-async-secret"), false)
  @test.assert_eq(secret_text.contains("header-secret"), false)
  @test.assert_eq(secret_text.contains("Bearer token"), false)
  @test.assert_eq(secret_text.contains("bad/code"), false)
  @test.assert_eq(secret_text.contains("provider-url-secret"), false)
  @test.assert_eq(secret_text.contains("aGVsbG8tc2VjcmV0LWFydGlmYWN0"), false)
  @test.assert_eq(secret_text.contains("iVBORw0KGgoAAAANSUhEUg"), false)
  @test.assert_eq(secret_text.contains("[URL]") || secret_text.contains("[REDACTED]"), true)
  let events_disk = @fs.read_text(root + "/sess_async/events.jsonl")
  let jobs_disk = @fs.read_text(root + "/sess_async/jobs.json")
  for raw in [
    "sk-async-secret",
    "header-secret",
    "Bearer token",
    "provider-url-secret",
    "aGVsbG8tc2VjcmV0LWFydGlmYWN0",
    "iVBORw0KGgoAAAANSUhEUg",
  ] {
    @test.assert_eq(events_disk.contains(raw), false)
    @test.assert_eq(jobs_disk.contains(raw), false)
  }

  let restart_job = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"restart job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let restart_job_id = media_test_string(
    media_test_field(restart_job, "result"),
    "jobId",
  )
  let restart_job_item = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected restart media job")
  }
  server.complete_media_job(restart_job_item)
  let submitted_count = submit_calls.length()

  let restarted = @protocol.Server::new(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = media_run_line(restarted, media_init_request(30, workspace_norm))
  let expired = media_test_field(
    media_run_line(
      restarted,
      "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      restart_job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(expired, "status"), "expired")
  @test.assert_eq(
    media_test_string(
      media_test_field(expired, "providerHandle"),
      "providerJobId",
    ),
    "job_restart",
  )
  @test.assert_eq(
    media_test_string(media_test_field(expired, "error"), "category"),
    "expired",
  )
  @test.assert_eq(
    media_test_string(media_test_field(expired, "recovery"), "previousStatus"),
    "submitted",
  )
  @test.assert_eq(restarted.take_pending_media() is None, true)
  @test.assert_eq(submit_calls.length(), submitted_count)

  let _ = media_run_line(restarted, media_async_provider_set_json(32))
  restarted.register_media_provider_adapter(
    media_async_fake_adapter(
      submit_calls,
      cancel_calls,
      poll_calls,
      poll_counts,
    ),
  )
  let restart_replay = media_test_field(
    media_run_line(restarted, replay_line),
    "result",
  )
  @test.assert_eq(
    media_test_field(restart_replay, "replayed"),
    Json::boolean(true),
  )
  @test.assert_eq(
    media_test_string(restart_replay, "jobId"),
    first_job_id,
  )
  @test.assert_eq(
    media_test_string(restart_replay, "status"),
    "completed",
  )
  @test.assert_eq(submit_calls.length(), submitted_count)
  let cancel_replay = media_test_field(
    media_run_line(
      restarted,
      "{\"jsonrpc\":\"2.0\",\"id\":35,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent cancel job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-core\"},\"idempotencyKey\":\"idem-cancel-1\",\"providerOptions\":{\"seed\":7}}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_field(cancel_replay, "replayed"),
    Json::boolean(true),
  )
  @test.assert_eq(media_test_string(cancel_replay, "jobId"), core_cancel_id)
  @test.assert_eq(media_test_string(cancel_replay, "status"), "cancelled")
  @test.assert_eq(submit_calls.length(), submitted_count)
  @test.assert_eq(restarted.take_pending_media() is None, true)
  let restart_conflict = media_run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":33,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_async\",\"prompt\":\"idempotent job\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"idem-1\",\"providerOptions\":{\"seed\":8}}}",
  )
  @test.assert_eq(media_test_error_code(restart_conflict), -32602)
  let events_text = media_test_field(
    media_test_field(
      media_run_line(
        restarted,
        "{\"jsonrpc\":\"2.0\",\"id\":34,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_async\",\"fromSeq\":1,\"limit\":200}}",
      ),
      "result",
    ),
    "events",
  ).stringify()
  @test.assert_eq(events_text.contains("providerOptions"), false)
  @test.assert_eq(events_text.contains("sk-async-secret"), false)
  @test.assert_eq(events_text.contains("header-secret"), false)
  @test.assert_eq(events_text.contains("base64"), false)
}

async test "media poll reschedules after publishing provider progress" {
  let root = @fs.tmpdir(prefix="moder-media-resched-")
  let workspace = @fs.tmpdir(prefix="moder-media-resched-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let frames : Array[Json] = []
  let delay_update = [true]
  let sink : @protocol.FrameSink = async fn(frame : String) {
    let parsed = media_parse(frame)
    frames.push(parsed)
    if delay_update[0] && media_test_frame_method(parsed) == "media/updated" {
      let params = media_test_field(parsed, "params")
      if media_test_string(params, "status") == "running" {
        delay_update[0] = false
        @async.sleep(180)
      }
    }
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let poll_calls : Array[String] = []
  let adapter : @media.MediaProviderAdapter = {
    contract: {
      family: "fake-async",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: ["seed"],
      constraints: [],
    },
    submit: async fn(
      _context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      @media.MediaSubmitResult::Pending({
        provider_job_id: "job_resched",
        poll_after_ms: Some(50),
      })
    },
    poll: async fn(
      context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      poll_calls.push(context.handle.provider_job_id)
      if poll_calls.length() == 1 {
        @media.MediaPollResult::Running({
          percent: Some(40),
          poll_after_ms: Some(50),
        })
      } else {
        @media.MediaPollResult::Pending({
          percent: Some(40),
          poll_after_ms: Some(50),
        })
      }
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      @async.sleep(0)
      @media.MediaCancelResult::Accepted
    },
  }
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(server, media_session_create_json(3, "sess_resched"))
  let accepted = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_resched\",\"prompt\":\"reschedule after update\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"providerOptions\":{\"seed\":7}}}",
  )
  @test.assert_eq(
    media_test_has_field(media_test_field(accepted, "result"), "jobId"),
    true,
  )
  let job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected reschedule media job")
  }
  server.complete_media_job(job)
  @test.assert_eq(poll_calls.length(), 0)
  @async.sleep(70)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 1)
  @test.assert_eq(delay_update[0], false)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 1)
  @async.sleep(70)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 2)
  let mut saw_running = false
  for frame in frames {
    if media_test_frame_method(frame) == "media/updated" &&
      media_test_string(media_test_field(frame, "params"), "status") ==
      "running" {
      saw_running = true
    }
  }
  @test.assert_eq(saw_running, true)
}

async test "media provider cancellation requires durable state and keeps terminal snapshots" {
  let root = @fs.tmpdir(prefix="moder-media-cancel-durable-")
  let workspace = @fs.tmpdir(prefix="moder-media-cancel-durable-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let frames : Array[Json] = []
  let cancel_handles : Array[String] = []
  let adapter : @media.MediaProviderAdapter = {
    contract: {
      family: "fake-async",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: [],
      constraints: [],
    },
    submit: async fn(
      context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      let handle = if context.request.prompt == "queued cancel" {
        "queued_handle"
      } else {
        "direct_handle"
      }
      @media.MediaSubmitResult::Pending({
        provider_job_id: handle,
        poll_after_ms: Some(60000),
      })
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      @media.MediaPollResult::Pending({
        percent: None,
        poll_after_ms: Some(60000),
      })
    },
    cancel: async fn(
      context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      cancel_handles.push(context.handle.provider_job_id)
      @async.sleep(5)
      @media.MediaCancelResult::Cancelled
    },
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    fn(frame) { frames.push(media_parse(frame)) },
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_cancel_durable"),
  )
  let queued_request = "{\"sessionId\":\"sess_cancel_durable\",\"prompt\":\"queued cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"queued-cancel-key\"}"
  let queued = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":" +
    queued_request +
    "}",
  )
  let queued_id = media_test_string(
    media_test_field(queued, "result"),
    "jobId",
  )
  let blocked_path = @platform.to_os_path(
    root + "/sess_cancel_durable/jobs.json.tmp",
  )
  @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
  let blocked_queued = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
    queued_id +
    "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(media_test_error_code(blocked_queued), -32603)
  let queued_status_blocked = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      queued_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(queued_status_blocked, "status"), "queued")
  @fs.remove(blocked_path, recursive=true, allow_missing=true)
  let cancelled_queued = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
    queued_id +
    "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(
    media_test_field(media_test_field(cancelled_queued, "result"), "cancelled"),
    Json::boolean(true),
  )
  let queued_status = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      queued_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(queued_status, "status"), "cancelled")
  let queued_error = media_test_field(queued_status, "error")
  @test.assert_eq(media_test_string(queued_error, "code"), "cancelled")
  @test.assert_eq(
    media_test_string(queued_error, "reason"),
    "user_cancelled",
  )
  let queued_replay = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/generate\",\"params\":" +
      queued_request +
      "}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_field(queued_replay, "replayed"),
    Json::boolean(true),
  )
  @test.assert_eq(media_test_string(queued_replay, "status"), "cancelled")
  @test.assert_eq(media_test_string(queued_replay, "jobId"), queued_id)
  let jobs_disk = @fs.read_text(
    @platform.to_os_path(root + "/sess_cancel_durable/jobs.json"),
  )
  @test.assert_eq(jobs_disk.contains("\"status\":\"cancelled\""), true)
  @test.assert_eq(jobs_disk.contains("\"status\":\"queued\""), false)
  let _ = server.take_pending_media()

  let direct = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_cancel_durable\",\"prompt\":\"direct cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let direct_id = media_test_string(
    media_test_field(direct, "result"),
    "jobId",
  )
  let direct_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected direct media job")
  }
  server.complete_media_job(direct_job)
  @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
  let blocked_direct = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
    direct_id +
    "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(media_test_error_code(blocked_direct), -32603)
  @test.assert_eq(cancel_handles, ["direct_handle"])
  let direct_blocked_status = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      direct_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    media_test_string(direct_blocked_status, "status"),
    "submitted",
  )
  @test.assert_eq(
    media_test_has_field(direct_blocked_status, "error"),
    false,
  )
  @fs.remove(blocked_path, recursive=true, allow_missing=true)
  let cancelled_direct = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
    direct_id +
    "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(
    media_test_field(media_test_field(cancelled_direct, "result"), "cancelled"),
    Json::boolean(true),
  )
  @test.assert_eq(
    cancel_handles,
    ["direct_handle", "direct_handle"],
  )
  let direct_status = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      direct_id +
      "\"}}",
    ),
    "result",
  )
  let direct_job_status = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      direct_id +
      "\"}}",
    ),
    "result",
  )
  for field in ["status", "completedAt", "error"] {
    @test.assert_eq(
      media_test_field(direct_status, field).stringify(),
      media_test_field(direct_job_status, field).stringify(),
    )
  }
  let restarted = @protocol.Server::new(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = media_run_line(restarted, media_init_request(16, workspace_norm))
  let restarted_status = media_test_field(
    media_run_line(
      restarted,
      "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      direct_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(restarted_status, "status"), "cancelled")
  @test.assert_eq(
    media_test_string(media_test_field(restarted_status, "error"), "reason"),
    "user_cancelled",
  )
  @test.assert_eq(
    media_test_field(restarted_status, "completedAt").stringify(),
    media_test_field(direct_status, "completedAt").stringify(),
  )
}

async test "media cancel through process_line does not deadlock and flushes events after reply" {
  let root = @fs.tmpdir(prefix="moder-media-cancel-process-")
  let workspace = @fs.tmpdir(prefix="moder-media-cancel-process-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let frames : Array[Json] = []
  let cancel_calls : Array[String] = []
  let adapter : @media.MediaProviderAdapter = {
    contract: {
      family: "fake-async",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: [],
      constraints: [],
    },
    submit: async fn(
      context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      @media.MediaSubmitResult::Pending({
        provider_job_id: context.request.prompt,
        poll_after_ms: Some(60000),
      })
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      @media.MediaPollResult::Pending({
        percent: None,
        poll_after_ms: Some(60000),
      })
    },
    cancel: async fn(
      context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      cancel_calls.push(context.handle.provider_job_id)
      @async.sleep(20)
      if context.handle.provider_job_id == "accept" {
        @media.MediaCancelResult::Accepted
      } else {
        @media.MediaCancelResult::Cancelled
      }
    },
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    fn(frame) { frames.push(media_parse(frame)) },
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_process_cancel"),
  )
  let prompts = [
    ("accept", "media/updated", "cancel_requested"),
    ("cancel", "media/completed", "cancelled"),
  ]
  for index, item in prompts {
    let (prompt, expected_event, expected_status) = item
    let generated = media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":" +
      (4 + index * 2).to_string() +
      ",\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_process_cancel\",\"prompt\":\"" +
      prompt +
      "\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
    )
    let job_id = media_test_string(
      media_test_field(generated, "result"),
      "jobId",
    )
    let job = match server.take_pending_media() {
      Some(value) => value
      None => fail("expected process_line cancel job")
    }
    server.complete_media_job(job)
    let start = frames.length()
    let finished = try {
      @async.with_timeout(1500, async fn() {
        server.process_line(
          "{\"jsonrpc\":\"2.0\",\"id\":" +
          (5 + index * 2).to_string() +
          ",\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
          job_id +
          "\"}}",
        )
      })
      true
    } catch {
      _ => false
    }
    @test.assert_eq(finished, true)
    let added : Array[Json] = []
    for index in start..<frames.length() {
      added.push(frames[index])
    }
    @test.assert_eq(added.length(), 2)
    let reply = added[0]
    @test.assert_eq(
      media_test_field(
        media_test_field(reply, "result"),
        "cancelled",
      ),
      Json::boolean(true),
    )
    let note = added[1]
    @test.assert_eq(media_test_string(note, "method"), expected_event)
    let payload = media_test_field(note, "params")
    @test.assert_eq(
      media_test_string(payload, "status"),
      expected_status,
    )
    @test.assert_eq(media_test_string(payload, "jobId"), job_id)
  }
  @test.assert_eq(cancel_calls, ["accept", "cancel"])
}

async test "media poll completion wins over a late provider cancel acknowledgement" {
  let root = @fs.tmpdir(prefix="moder-media-cancel-race-")
  let workspace = @fs.tmpdir(prefix="moder-media-cancel-race-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let frames : Array[Json] = []
  let cancel_started : Array[String] = []
  let poll_calls : Array[String] = []
  let mut poll_finished = false
  let payload : @media.MediaArtifactPayload = {
    bytes: media_fake_png_bytes(),
    mime_type: None,
  }
  let adapter : @media.MediaProviderAdapter = {
    contract: {
      family: "fake-async",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: [],
      constraints: [],
    },
    submit: async fn(
      _context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      @media.MediaSubmitResult::Pending({
        provider_job_id: "race_job",
        poll_after_ms: Some(0),
      })
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      poll_calls.push("poll")
      @async.sleep(5)
      poll_finished = true
      @media.MediaPollResult::Completed([payload])
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      cancel_started.push("cancel")
      while !poll_finished {
        @async.sleep(1)
      }
      @media.MediaCancelResult::Accepted
    },
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    fn(frame) { frames.push(media_parse(frame)) },
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_cancel_race"),
  )
  let generated = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_cancel_race\",\"prompt\":\"race\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let job_id = media_test_string(
    media_test_field(generated, "result"),
    "jobId",
  )
  let job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected race media job")
  }
  server.complete_media_job(job)
  @async.with_task_group(group => {
    let cancel_task = group.spawn(async fn() {
      @async.with_timeout(3000, async fn() {
        server.process_line(
          "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/cancel\",\"params\":{\"jobId\":\"" +
          job_id +
          "\"}}",
        )
      })
    })
    @async.with_timeout(2500, async fn() {
      while cancel_started.is_empty() {
        @async.sleep(5)
      }
      server.poll_media_jobs()
      cancel_task.wait()
    })
  })
  @test.assert_eq(poll_calls.length(), 1)
  @test.assert_eq(cancel_started.length(), 1)
  let responses = frames.filter(fn(frame) {
    match media_test_frame_id(frame) {
      Some(value) => value == 5
      None => false
    }
  })
  @test.assert_eq(responses.length(), 1)
  let cancel_result = media_test_field(responses[0], "result")
  @test.assert_eq(
    media_test_field(cancel_result, "cancelled"),
    Json::boolean(false),
  )
  @test.assert_eq(media_test_string(cancel_result, "status"), "completed")
  let completed_events = frames.filter(fn(frame) {
    let matching_job = match media_test_frame_job_id(frame) {
      Some(value) => value == job_id
      None => false
    }
    matching_job && media_test_frame_method(frame) == "media/completed"
  })
  @test.assert_eq(completed_events.length(), 1)
  @test.assert_eq(
    media_test_string(
      media_test_field(completed_events[0], "params"),
      "status",
    ),
    "completed",
  )
  @test.assert_eq(
    frames.map(fn(frame) { frame.stringify() }).join("\n").contains(
      "\"cancel_requested\"",
    ),
    false,
  )
}

async test "media provider handle is not pollable until durable state is recorded" {
  let root = @fs.tmpdir(prefix="moder-media-handle-persist-")
  let workspace = @fs.tmpdir(prefix="moder-media-handle-persist-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let poll_calls : Array[String] = []
  let blocked_paths : Array[String] = []
  let adapter : @media.MediaProviderAdapter = {
    contract: {
      family: "fake-async",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: [],
      constraints: [],
    },
    submit: async fn(
      context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      let blocked = context.session_dir + "/jobs.json.tmp"
      @fs.mkdir(
        @platform.to_os_path(blocked),
        recursive=true,
        allow_existing=true,
      )
      blocked_paths.push(blocked)
      @async.sleep(0)
      @media.MediaSubmitResult::Pending({
        provider_job_id: "should_not_poll",
        poll_after_ms: Some(0),
      })
    },
    poll: async fn(
      context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      poll_calls.push(context.handle.provider_job_id)
      @media.MediaPollResult::Pending({
        percent: Some(10),
        poll_after_ms: Some(60000),
      })
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      @async.sleep(0)
      @media.MediaCancelResult::Accepted
    },
  }
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_handle_persist"),
  )
  let generated = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_handle_persist\",\"prompt\":\"handle persist\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"}}}",
  )
  let job_id = media_test_string(
    media_test_field(generated, "result"),
    "jobId",
  )
  let job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected handle persistence job")
  }
  server.complete_media_job(job)
  @test.assert_eq(blocked_paths.length(), 1)
  @test.assert_eq(poll_calls.length(), 0)
  server.poll_media_jobs()
  @test.assert_eq(poll_calls.length(), 0)
  @test.assert_eq(server.next_media_poll_delay_ms() is None, true)
  let status = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      job_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(media_test_string(status, "status"), "failed")
  @test.assert_eq(media_test_has_field(status, "providerHandle"), false)
  @test.assert_eq(
    media_test_string(media_test_field(status, "error"), "code"),
    "media_error",
  )
}

async test "media session delete clears idempotency jobs and blocks late callbacks" {
  let root = @fs.tmpdir(prefix="moder-media-session-reuse-")
  let workspace = @fs.tmpdir(prefix="moder-media-session-reuse-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let submit_calls : Array[String] = []
  let cancel_calls : Array[String] = []
  let poll_calls : Array[String] = []
  let poll_counts : Map[String, Int] = Map([])
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  server.register_media_provider_adapter(
    media_async_fake_adapter(
      submit_calls,
      cancel_calls,
      poll_calls,
      poll_counts,
    ),
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(server, media_async_provider_set_json(2))
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_reuse_generation"),
  )
  let request = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_reuse_generation\",\"prompt\":\"old prompt\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"reuse-key\"}}"
  let old_created = media_run_line(server, request)
  let old_id = media_test_string(
    media_test_field(old_created, "result"),
    "jobId",
  )
  let old_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected old media job")
  }
  let deleted = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_reuse_generation\"}}",
  )
  @test.assert_eq(
    media_test_field(media_test_field(deleted, "result"), "deleted"),
    Json::boolean(true),
  )
  let stale = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
    old_id +
    "\"}}",
  )
  @test.assert_eq(media_test_has_field(stale, "error"), true)
  let _ = media_run_line(
    server,
    media_session_create_json(7, "sess_reuse_generation"),
  )
  let new_created = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_reuse_generation\",\"prompt\":\"old prompt\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"async-img\"},\"idempotencyKey\":\"reuse-key\"}}",
  )
  let new_result = media_test_field(new_created, "result")
  @test.assert_eq(media_test_has_field(new_result, "accepted"), true)
  @test.assert_eq(media_test_has_field(new_result, "replayed"), false)
  let new_id = media_test_string(new_result, "jobId")
  @test.assert_eq(new_id == old_id, false)
  server.complete_media_job(old_job)
  let old_after_callback = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
    old_id +
    "\"}}",
  )
  @test.assert_eq(media_test_has_field(old_after_callback, "error"), true)
  let listed = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_reuse_generation\"}}",
    ),
    "result",
  )
  match media_test_field(listed, "jobs") {
    Array(jobs) => {
      @test.assert_eq(jobs.length(), 1)
      @test.assert_eq(media_test_string(jobs[0], "jobId"), new_id)
    }
    _ => fail("expected job list array")
  }
  let events_path = @platform.to_os_path(
    root + "/sess_reuse_generation/events.jsonl",
  )
  if @fs.exists(events_path) {
    @test.assert_eq(@fs.read_text(events_path).contains(old_id), false)
  }
}
