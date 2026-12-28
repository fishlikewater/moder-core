fn image_test_png_bytes() -> Bytes {
  Bytes::from_array([
    b'\x89',
    b'P',
    b'N',
    b'G',
    b'\x0D',
    b'\x0A',
    b'\x1A',
    b'\x0A',
    b'p',
    b'n',
    b'g',
  ])
}

fn image_test_tool_delta(
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  let tool_call = agent_bg_obj([
    ("index", Json::number(0.0, repr="0")),
    ("id", Json::string(call_id)),
    (
      "function",
      agent_bg_obj([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = agent_bg_obj([
    ("choices", Json::array([
      agent_bg_obj([
        ("delta", agent_bg_obj([("tool_calls", Json::array([tool_call]))])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

async test "image_generate tool saves artifacts and reports only safe metadata" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut image_requests = 0
    let image_prompts : Array[String] = []
    let mut chat_requests = 0
    let advertised : Array[Bool] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let body = conn.text.read_all()
        if request.path == "/v1/images/generations" {
          image_requests = image_requests + 1
          match @json.parse(body) {
            Object(map) =>
              match map.get("prompt") {
                Some(String(value)) => image_prompts.push(value)
                _ => ()
              }
            _ => ()
          }
          conn.send_response(200, "OK")
          conn.text.write("{\"data\":[{\"b64_json\":\"iVBORw0KGgpwbmc=\"}]}")
          conn.end_response()
        } else {
          chat_requests = chat_requests + 1
          advertised.push(agent_bg_tool_names(@json.parse(body)).contains("image_generate"))
          conn.send_response(200, "OK")
          if chat_requests == 1 {
            let args = agent_bg_obj([
              ("prompt", Json::string("draw a fox in snow")),
              ("count", Json::number(1.0, repr="1")),
              ("size", Json::string("1024x1024")),
            ]).stringify()
            conn.text.write(
              image_test_tool_delta("call_image_1", "image_generate", args),
            )
            conn.text.write("data: [DONE]\n\n")
          } else {
            conn.text.write(agent_bg_text_delta("IMAGE_DONE"))
            conn.text.write("data: [DONE]\n\n")
          }
          conn.end_response()
        }
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-image-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-image-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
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
      session_root,
      true,
    )
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-image-tool-secret\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}],\"imageModels\":[{\"id\":\"img-1\"}]}]}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_image\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_image\",\"input\":{\"text\":\"generate an image\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected image turn job")
    }
    let ok = @agent.run_turn_chain(server, job)
    assert_eq(ok, true)
    assert_eq(chat_requests, 2)
    assert_eq(image_requests, 1)
    assert_eq(image_prompts.length(), 1)
    assert_eq(image_prompts[0], "draw a fox in snow")
    let tool_event = match agent_bg_latest_tool(
      server,
      "sess_image",
      "image_generate",
    ) {
      Some(event) => event
      None => fail("expected image_generate tool completion")
    }
    let event_text = tool_event.to_json().stringify()
    assert_eq(event_text.contains("sk-image-tool-secret"), false)
    assert_eq(event_text.contains("iVBORw0KGgpwbmc"), false)
    assert_eq(event_text.contains("base64"), false)
    let output_text = agent_bg_event_string(tool_event, "output")
    let output_json = agent_bg_parse(output_text)
    let output_map = match output_json {
      Object(map) => map
      _ => fail("image_generate output must be object JSON")
    }
    assert_eq(output_map.get("providerId"), Some(Json::string("p1")))
    assert_eq(output_map.get("modelId"), Some(Json::string("img-1")))
    let artifact_path = agent_bg_event_string(tool_event, "artifactPath")
    assert_eq(@fs.exists(@platform.to_os_path(artifact_path)), true)
    assert_eq(@fs.read_binary(@platform.to_os_path(artifact_path)), image_test_png_bytes())
    let session_text = @fs.read_text(
      @platform.path_join(
        server.session_directory("sess_image"),
        "events.jsonl",
      ),
    )
    assert_eq(session_text.contains("sk-image-tool-secret"), false)
    assert_eq(session_text.contains("iVBORw0KGgpwbmc"), false)
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() + "/v1\",\"models\":[{\"id\":\"m1\"}]}]}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_image\",\"input\":{\"text\":\"just chat\"}}}",
    )
    let chat_only = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected chat-only turn")
    }
    assert_eq(@agent.run_turn_chain(server, chat_only), true)
    assert_eq(advertised, [true, true, false])
  })
}

async test "image_generate waits for approval and stops on turn interrupt" {
  let root = @fs.tmpdir(prefix="moder-image-approval-")
  defer @async.protect_from_cancel(async fn() {
    @fs.remove(root, recursive=true, allow_missing=true)
  })
  let approvals : Array[String] = []
  let leaked_provider_options : Array[String] = []
  let server = @protocol.Server::with_sink("0.1.5", "win32", "x64", root, true, fn(text) {
    if text.contains("providerOptions") {
      leaked_provider_options.push(text)
    }
    let frame = agent_bg_parse(text)
    if agent_bg_string_field(frame, "method") == "host/interaction/request" {
      approvals.push(agent_bg_string_field(frame, "id"))
    }
  })
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        @async.sleep(10000)
      })
    })
    let _ = agent_bg_line(server,
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_bg\",\"root\":\"" +
      @platform.normalize_path(root) + "\"},\"capabilities\":{\"hostInteractions\":true}}}",
    )
    let _ = agent_bg_line(server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      http_server.local_addr().port.to_string() + "/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"img-1\",\"protocolFamily\":\"openai-images\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"core\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"style\":{\"type\":\"string\",\"enum\":[\"vivid\",\"natural\"]}}}]}]}}",
    )
    let _ = agent_bg_line(server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_img_approval\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let _ = agent_bg_line(server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_img_approval\",\"input\":{\"text\":\"draw\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("expected pending turn")
    }
    for index, decision in ["deny", "allow"] {
      let task = group.spawn(async fn() {
        @agent.execute_tool_call(
          server, job,
          { id: "call_img_" + decision, name: "image_generate", arguments: "{\"prompt\":\"a tree\",\"providerOptions\":{\"style\":\"vivid\"}}" },
          [], () => server.is_turn_cancelled(job.session_id, job.turn_id),
        )
      })
      @async.with_timeout(3000, async fn() {
        while approvals.length() <= index { @async.sleep(5) }
        assert_eq(requests, 0)
        let _ = server.handle_line(
          "{\"jsonrpc\":\"2.0\",\"id\":\"" + approvals[index] + "\",\"result\":{\"decision\":\"" + decision + "\"}}",
        )
        if decision == "allow" {
          while requests == 0 { @async.sleep(5) }
          let _ = agent_bg_line(server,
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_img_approval\"}}",
          )
        }
        task.wait()
      })
      let result = match agent_bg_latest_tool(server, job.session_id, "image_generate") {
        Some(event) => event
        None => fail("tool/completed missing")
      }
      let expected = if decision == "deny" { "permission_denied" } else { "cancelled" }
      assert_eq(agent_bg_event_error_code(result), expected)
    }
    assert_eq(requests, 1)
    assert_eq(leaked_provider_options.length(), 0)
    assert_eq(
      server.events(job.session_id).map(fn(event) {
        event.data.stringify()
      }).join("\n").contains("providerOptions"),
      false,
    )
    assert_eq(@fs.exists(@platform.path_join(server.session_directory(job.session_id), "artifacts/images")), false)
  })
}

async test "image_generate tool reports readable quota and missing provider errors" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut chat_requests = 0
    let mut image_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let _ = conn.text.read_all()
        if request.path == "/v1/images/generations" {
          image_requests = image_requests + 1
          conn.send_response(429, "Too Many Requests")
          conn.text.write(
            "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"quota exhausted for sk-image-tool-secret\"}}",
          )
          conn.end_response()
        } else {
          chat_requests = chat_requests + 1
          conn.send_response(200, "OK")
          if chat_requests == 1 {
            let args = agent_bg_obj([
              ("prompt", Json::string("quota image")),
            ]).stringify()
            conn.text.write(
              image_test_tool_delta("call_image_quota", "image_generate", args),
            )
            conn.text.write("data: [DONE]\n\n")
          } else if chat_requests == 2 {
            let args = agent_bg_obj([
              ("prompt", Json::string("missing image")),
              ("providerId", Json::string("missing-provider")),
            ]).stringify()
            conn.text.write(
              image_test_tool_delta("call_image_missing", "image_generate", args),
            )
            conn.text.write("data: [DONE]\n\n")
          } else {
            conn.text.write(agent_bg_text_delta("ERROR_CASE_DONE"))
            conn.text.write("data: [DONE]\n\n")
          }
          conn.end_response()
        }
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-image-error-root-")
    let workspace = @fs.tmpdir(prefix="moder-image-error-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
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
      session_root,
      true,
    )
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-image-tool-secret\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}],\"imageModels\":[{\"id\":\"img-1\"}]}]}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_image_err\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_image_err\",\"input\":{\"text\":\"quota then missing\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected image error turn job")
    }
    let ok = @agent.run_turn_chain(server, job)
    assert_eq(ok, true)
    assert_eq(chat_requests, 3)
    assert_eq(image_requests, 1)
    let mut quota_event : @session.SessionEvent? = None
    let mut missing_event : @session.SessionEvent? = None
    for event in server.events("sess_image_err") {
      if event.method_name == "tool/completed" {
        match event.data {
          Object(data) =>
            match data.get("callId") {
              Some(String(call_id)) =>
                if call_id == "call_image_quota" {
                  quota_event = Some(event)
                } else if call_id == "call_image_missing" {
                  missing_event = Some(event)
                }
              _ => ()
            }
          _ => ()
        }
      }
    }
    match quota_event {
      Some(event) => {
        let serialized = event.to_json().stringify()
        assert_eq(serialized.contains("sk-image-tool-secret"), false)
        match event.data {
          Object(data) => {
            assert_eq(data.get("ok"), Some(Json::boolean(false)))
            match data.get("error") {
              Some(Object(error_obj)) => {
                assert_eq(
                  error_obj.get("code"),
                  Some(Json::string("provider_error")),
                )
                match error_obj.get("message") {
                  Some(String(message)) => {
                    assert_eq(message.contains("余额或额度不足"), true)
                    assert_eq(message.contains("HTTP 429"), true)
                  }
                  _ => fail("expected readable quota error message")
                }
              }
              _ => fail("expected structured tool error")
            }
          }
          _ => fail("expected tool event data object")
        }
      }
      None => fail("expected quota tool event")
    }
    match missing_event {
      Some(event) =>
        match event.data {
          Object(data) =>
            match data.get("error") {
              Some(Object(error_obj)) => {
                assert_eq(
                  error_obj.get("code"),
                  Some(Json::string("image_provider_unavailable")),
                )
                match error_obj.get("message") {
                  Some(String(message)) => {
                    assert_eq(message.contains("is not configured"), true)
                  }
                  _ => fail("expected readable provider missing message")
                }
              }
              _ => fail("expected structured provider unavailable error")
            }
          _ => fail("expected missing tool event data")
        }
      None => fail("expected missing provider tool event")
    }
  })
}

fn image_tool_fake_adapter(calls : Array[String]) -> @media.MediaProviderAdapter {
  {
    contract: {
      family: "fake-tool-image",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: false,
      option_keys: ["seed"],
      constraints: ["size"],
    },
    submit: async fn(
      context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      let seed = match context.request.provider_options.get("seed") {
        Some(Number(value, ..)) => value.to_int().to_string()
        _ => "none"
      }
      let size = match context.request.constraints.size {
        Some(value) => value
        None => "none"
      }
      calls.push(context.request.prompt + "|" + seed + "|" + size)
      let mime = if context.request.prompt == "fake bad mime" {
        Some("image/jpeg")
      } else {
        Some("image/png")
      }
      @media.MediaSubmitResult::Completed([
        {
          bytes: image_test_png_bytes(),
          mime_type: mime,
        },
      ])
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      @media.MediaPollResult::Failed(
        @media.media_failure("unused", "internal_error"),
      )
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      @async.sleep(0)
      @media.MediaCancelResult::Unsupported
    },
  }
}

async test "image_generate tool uses registered adapter contracts" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut chat_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        chat_requests = chat_requests + 1
        conn.send_response(200, "OK")
        if chat_requests == 1 {
          let args = agent_bg_obj([
            ("prompt", Json::string("invalid option")),
            ("providerId", Json::string("p1")),
            ("modelId", Json::string("fake-img")),
            (
              "providerOptions",
              agent_bg_obj([("seed", Json::number(99.0, repr="99"))]),
            ),
          ]).stringify()
          conn.text.write(
            image_test_tool_delta("call_image_invalid", "image_generate", args),
          )
          conn.text.write("data: [DONE]\n\n")
        } else if chat_requests == 2 {
          let args = agent_bg_obj([
            ("prompt", Json::string("fake png")),
            ("providerId", Json::string("p1")),
            ("modelId", Json::string("fake-img")),
            (
              "constraints",
              agent_bg_obj([("size", Json::string("1024x1024"))]),
            ),
            (
              "providerOptions",
              agent_bg_obj([("seed", Json::number(7.0, repr="7"))]),
            ),
          ]).stringify()
          conn.text.write(
            image_test_tool_delta("call_image_success", "image_generate", args),
          )
          conn.text.write("data: [DONE]\n\n")
        } else if chat_requests == 3 {
          conn.text.write(agent_bg_text_delta("FAKE_IMAGE_DONE"))
          conn.text.write("data: [DONE]\n\n")
        } else if chat_requests == 4 {
          let args = agent_bg_obj([
            ("prompt", Json::string("fake bad mime")),
            ("providerId", Json::string("p1")),
            ("modelId", Json::string("fake-img")),
            (
              "providerOptions",
              agent_bg_obj([("seed", Json::number(7.0, repr="7"))]),
            ),
          ]).stringify()
          conn.text.write(
            image_test_tool_delta("call_image_mime", "image_generate", args),
          )
          conn.text.write("data: [DONE]\n\n")
        } else {
          conn.text.write(agent_bg_text_delta("FAKE_MIME_DONE"))
          conn.text.write("data: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-image-adapter-root-")
    let workspace = @fs.tmpdir(prefix="moder-image-adapter-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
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
      session_root,
      true,
    )
    let calls : Array[String] = []
    server.register_media_provider_adapter(image_tool_fake_adapter(calls))
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}],\"mediaModels\":[{\"id\":\"fake-img\",\"protocolFamily\":\"fake-tool-image\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"unsupported\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"seed\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":10}}}]}]}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_image_adapter\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_image_adapter\",\"input\":{\"text\":\"use fake adapter\"}}}",
    )
    let first_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected fake adapter turn")
    }
    assert_eq(@agent.run_turn_chain(server, first_job), true)
    assert_eq(chat_requests, 3)
    assert_eq(calls, ["fake png|7|1024x1024"])

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_image_adapter\",\"input\":{\"text\":\"use bad mime\"}}}",
    )
    let second_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected fake mime turn")
    }
    assert_eq(@agent.run_turn_chain(server, second_job), true)
    assert_eq(chat_requests, 5)
    assert_eq(calls.length(), 2)
    assert_eq(calls[1], "fake bad mime|7|none")

    let mut invalid_event : @session.SessionEvent? = None
    let mut success_event : @session.SessionEvent? = None
    let mut mime_event : @session.SessionEvent? = None
    for event in server.events("sess_image_adapter") {
      if event.method_name == "tool/completed" {
        match event.data {
          Object(data) =>
            match data.get("callId") {
              Some(String(call_id)) =>
                if call_id == "call_image_invalid" {
                  invalid_event = Some(event)
                } else if call_id == "call_image_success" {
                  success_event = Some(event)
                } else if call_id == "call_image_mime" {
                  mime_event = Some(event)
                }
              _ => ()
            }
          _ => ()
        }
      }
    }
    assert_eq(
      server.events("sess_image_adapter").map(fn(event) {
        event.data.stringify()
      }).join("\n").contains("providerOptions"),
      false,
    )
    assert_eq(
      @fs.read_text(
        @platform.path_join(
          server.session_directory("sess_image_adapter"),
          "events.jsonl",
        ),
      ).contains("providerOptions"),
      false,
    )
    match invalid_event {
      Some(event) =>
        match event.data {
          Object(data) =>
            match data.get("error") {
              Some(Object(error)) =>
                assert_eq(
                  error.get("code"),
                  Some(Json::string("invalid_params")),
                )
              _ => fail("expected invalid option tool error")
            }
          _ => fail("expected invalid option tool event")
        }
      None => fail("expected invalid option event")
    }
    match success_event {
      Some(event) => {
        let artifact_path = agent_bg_event_string(event, "artifactPath")
        assert_eq(@fs.exists(@platform.to_os_path(artifact_path)), true)
        assert_eq(
          @fs.read_binary(@platform.to_os_path(artifact_path)),
          image_test_png_bytes(),
        )
        match event.data {
          Object(data) =>
            match data.get("output") {
              Some(String(output)) => {
                assert_eq(output.contains("\"providerId\":\"p1\""), true)
                assert_eq(output.contains("\"modelId\":\"fake-img\""), true)
              }
              _ => fail("expected fake adapter output")
            }
          _ => fail("expected success tool event")
        }
      }
      None => fail("expected success tool event")
    }
    match mime_event {
      Some(event) =>
        match event.data {
          Object(data) =>
            match data.get("error") {
              Some(Object(error)) => {
                assert_eq(
                  error.get("code"),
                  Some(Json::string("media_error")),
                )
                match error.get("message") {
                  Some(String(message)) =>
                    assert_eq(message.contains("格式"), true)
                  _ => fail("expected artifact MIME error message")
                }
              }
              _ => fail("expected artifact MIME tool error")
            }
          _ => fail("expected artifact MIME event")
        }
      None => fail("expected artifact MIME event")
    }
  })
}
