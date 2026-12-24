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

async test "an empty or HTML response is not a successful chat" {
  for body in ["", "<html>\ninternal trace\n</html>"] {
    let failure = check_provider_failure("openai-responses", 200, body)
    @test.assert_eq(failure.category, "provider_error")
    @test.assert_eq(failure.message.contains("internal trace"), false)
  }
}
