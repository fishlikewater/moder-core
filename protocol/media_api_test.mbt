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
      @test.assert_eq(media_test_string(media_test_field(end, "error"), "category"), "cancelled")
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
  let job2 = match server.take_pending_media() {
    Some(value) => value
    None => abort("expected pending job for session delete")
  }
  server.complete_media_job(job2)
  let status2 = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
    job2_id +
    "\"}}",
  )
  @test.assert_eq(
    media_test_string(media_test_field(status2, "result"), "status"),
    "cancelled",
  )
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
    @test.assert_eq(media_test_string(cancelled_result, "error"), "user_cancelled")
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
