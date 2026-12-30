async fn check_provider_failure(
  kind : String,
  status : Int,
  body : String,
) -> @model.ProviderFailure {
  let mut outcome : @model.ModelOutcome = Cancelled
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        conn.send_response(status, "Test")
        conn.text.write(body)
        conn.end_response()
      })
    })
    let config = retry_test_config(server.local_addr().port)
    config.headers.set("Authorization", "Bearer custom-test-secret")
    outcome = @model.stream_chat(
      { ..config, kind },
      "m1",
      "hello",
      "",
      async fn(_channel, _delta) {
        @async.sleep(0)
        fail("unexpected model delta")
      },
      () => false,
    )
    @test.assert_eq(requests, 1)
  })
  guard outcome is Failed(failure) else { fail("expected provider failure") }
  @test.assert_eq(failure.status, status)
  @test.assert_eq(failure.retryable, false)
  failure
}

async test "HTTP quota errors are not retried and only safe fields reach the message" {
  let failure = check_provider_failure(
    "openai-compatible",
    429,
    "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"Payment required\\ncustom-test-secret sk-retry-test Bearer another-token\",\"debug\":\"private trace\"}}",
  )
  @test.assert_eq(failure.category, "insufficient_quota")
  @test.assert_eq(failure.provider_code, Some("insufficient_quota"))
  @test.assert_eq(failure.message.contains("Payment required"), true)
  @test.assert_eq(failure.message.contains("余额"), true)
  @test.assert_eq(failure.message.contains("HTTP 429"), true)
  for secret in ["custom-test-secret", "sk-retry-test", "another-token", "private trace", "\n"] {
    @test.assert_eq(failure.message.contains(secret.to_string_view()), false)
  }
}

async test "third party payment details survive plain text, JSON and SSE envelopes" {
  for (kind, status, body, expected) in [
    ("openai-compatible", 402, "Insufficient Balance", "Insufficient Balance"),
    ("openai-compatible", 403, "{\"msg\":\"用户额度不足，请充值\"}", "请充值"),
    ("openai-compatible", 429, "{\"error\":{\"code\":\"insufficient_user_quota\",\"message\":\"请充值后重试\"}}", "请充值后重试"),
    ("openai-compatible", 429, "{\"detail\":{\"type\":\"insufficient_balance\",\"message\":\"Top up account\"}}", "Top up account"),
    ("openai-compatible", 429, "event: error\ndata: {\"error\":{\"message\":\"额度已耗尽\"},\"debug\":\"private trace\"}\n\n", "额度已耗尽"),
    ("openai-compatible", 200, "Insufficient Balance", "Insufficient Balance"),
    ("openai-compatible", 200, "{\n  \"error\": \"当前账户余额不足\"\n}", "当前账户余额不足"),
    ("openai-responses", 200, "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"Upgrade plan\"}}}\n\n", "Upgrade plan"),
    ("anthropic", 200, "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"Your credit balance is too low\"}}\n\n", "credit balance"),
    ("openai-compatible", 200, "event: error\ndata: 代理余额不足\n\n", "代理余额不足"),
  ] {
    let failure = check_provider_failure(kind, status, body)
    @test.assert_eq(failure.category, "insufficient_quota")
    @test.assert_eq(failure.message.contains(expected.to_string_view()), true)
    @test.assert_eq(failure.message.contains("private trace"), false)
  }
}

async test "HTTP error fallbacks omit HTML, malformed and oversized bodies" {
  for body in [
    "<!DOCTYPE html><html>internal trace</html>",
    "{\"error\":\"internal trace\"",
    "internal trace" + String::make(17000, 'a'),
  ] {
    let failure = check_provider_failure("openai-responses", 401, body)
    @test.assert_eq(failure.category, "authentication_error")
    @test.assert_eq(failure.message.contains("HTTP 401"), true)
    @test.assert_eq(failure.message.contains("internal trace"), false)
  }
  let long_message = "{\"detail\":\"invalid model " + String::make(900, '试') + "\"}"
  let failure = check_provider_failure("anthropic", 400, long_message)
  @test.assert_eq(failure.message.contains("invalid model"), true)
  @test.assert_eq(failure.message.length() < 600, true)
}

test "provider text redacts short and quoted media payloads without hiding ordinary errors" {
  let config = retry_test_config(1)
  let samples = [
    "rejected image b64_json=iVBORw0KGgoAAAANSUhEUg",
    "{\"b64_json\":\"iVBORw0KGgpwbmc=\"}",
    "{\"image_base64\":\"abcd\"}",
    "payload=AAAA",
    "data:image/png;base64,AAAA",
    "x-api-key: short-secret",
    "{\"access_token\":\"short-token\"}",
  ]
  for sample in samples {
    let cleaned = @model.sanitize_provider_text(sample, config)
    @test.assert_eq(cleaned.contains("iVBORw0KGgo"), false)
    @test.assert_eq(cleaned.contains("iVBORw0KGgpwbmc"), false)
    @test.assert_eq(cleaned.contains("AAAA"), false)
    @test.assert_eq(cleaned.contains("short-secret"), false)
    @test.assert_eq(cleaned.contains("short-token"), false)
    @test.assert_eq(cleaned.contains("[REDACTED]"), true)
  }
  let ordinary = "invalid image request: prompt is too long"
  @test.assert_eq(
    @model.sanitize_provider_text(ordinary, config),
    ordinary,
  )
  let failure = @model.provider_http_failure(
    400,
    "{\"error\":{\"message\":\"rejected b64_json: iVBORw0KGgoAAAANSUhEUg\"}}",
    config,
  )
  @test.assert_eq(failure.category, "invalid_request")
  @test.assert_eq(failure.message.contains("iVBORw0KGgo"), false)
  @test.assert_eq(failure.message.contains("[REDACTED]"), true)
}

async test "an empty or HTML response is not a successful chat" {
  for body in ["", "<html>\ninternal trace\n</html>"] {
    let failure = check_provider_failure("openai-responses", 200, body)
    @test.assert_eq(failure.category, "provider_error")
    @test.assert_eq(failure.message.contains("internal trace"), false)
  }
}

async test "stream timeout phases are explicit and do not retry" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        if requests == 1 {
          conn.send_response(200, "OK")
          conn.text.write(":\n\n")
          conn.flush_partial_data()
          @async.sleep(180)
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"late\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n")
        } else {
          conn.send_response(200, "OK")
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"first\"}}]}\n\n")
          conn.flush_partial_data()
          @async.sleep(180)
          conn.text.write("data: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let config = retry_test_config(upstream.local_addr().port)
    let options : Json = {
      "timeouts": { "connectMs": 40, "firstContentMs": 40, "idleMs": 40, "totalMs": 300 },
    }
    match config.compile_agent_request("m1", [], Some(options)) {
      Ok(request) => @test.assert_eq(request.options.timeouts.unwrap_or(@model.RequestTimeouts::default()).first_content_ms, 40)
      Err(error) => fail("timeout options rejected: " + error.provider_code.unwrap_or("none"))
    }
    let first_started = @env.now()
    let first = @model.stream_chat_with_options(
      config, "m1", "hello", "", Some(options),
      async fn(_channel, _delta) { @async.sleep(0) },
      () => false,
    )
    guard first is Failed(failure) else {
      match first {
        Ok(result) => fail("first content timeout returned success after " + (@env.now() - first_started).to_string() + "ms: " + result.telemetry.duration_ms.to_string() + "ms: " + result.text)
        Cancelled => fail("first content timeout returned cancellation")
        CancelledWithUsage(_) => fail("first content timeout returned cancellation with usage")
        Failed(_) => fail("unexpected failure")
        FailedWithUsage(_, _) => fail("unexpected failure with usage")
      }
    }
    @test.assert_eq(failure.provider_code, Some("first_content_timeout"))
    @test.assert_eq(failure.retryable, false)
    @test.assert_eq(requests, 1)
    let second = @model.stream_chat_with_options(
      config, "m1", "hello", "", Some(options),
      async fn(_channel, _delta) { @async.sleep(0) },
      () => false,
    )
    guard second is Failed(failure) else { fail("idle timeout must fail") }
    @test.assert_eq(failure.provider_code, Some("idle_timeout"))
    @test.assert_eq(failure.retryable, false)
    @test.assert_eq(requests, 2)
  })
}

async test "total timeout includes retry backoff" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        requests += 1
        let headers : Map[@http.CaseInsensitiveString, String] = Map([])
        headers.set(@http.CaseInsensitiveString("Retry-After"), "5")
        conn.send_response(429, "Too Many Requests", extra_headers=headers)
        conn.end_response()
      })
    })
    let config = retry_test_config(upstream.local_addr().port)
    let options : Json = {
      "timeouts": { "connectMs": 40, "firstContentMs": 40, "idleMs": 40, "totalMs": 80 },
    }
    let outcome = @model.stream_chat_with_options(
      config, "m1", "hello", "", Some(options),
      async fn(_channel, _delta) { @async.sleep(0) },
      () => false,
    )
    guard outcome is Failed(failure) else { fail("expected total timeout") }
    @test.assert_eq(failure.provider_code, Some("total_timeout"))
    @test.assert_eq(requests, 1)
  })
}
