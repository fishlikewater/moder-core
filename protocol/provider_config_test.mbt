async test "config providers set accepts all tokenCounter profiles and rejects unknown" {
  let server = new_test_server(true)
  let _ = run_line(server, init_request(1))
  let accepted = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_ctx\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-config-test\",\"models\":[{\"id\":\"m_generic\",\"contextWindow\":8192,\"maxOutput\":512,\"tokenCounter\":\"generic-v1\"},{\"id\":\"m_compact\",\"contextWindow\":8192,\"maxOutput\":512,\"tokenCounter\":\"compact-v1\"},{\"id\":\"m_dense\",\"contextWindow\":8192,\"maxOutput\":512,\"tokenCounter\":\"dense-v1\"},{\"id\":\"m_default\",\"contextWindow\":8192,\"maxOutput\":512}]}]}}",
  )
  @test.assert_eq(
    json_field(json_field(accepted, "result"), "applied"),
    Json::boolean(true),
  )
  @test.assert_eq(
    json_field(json_field(accepted, "result"), "providers"),
    Json::array([Json::string("p_ctx")]),
  )
  let rejected = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_bad\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-config-test\",\"models\":[{\"id\":\"m_bad\",\"contextWindow\":8192,\"tokenCounter\":\"unknown-v9\"}]}]}}",
  )
  @test.assert_eq(json_error_code(rejected), -32602)
  let wrong_type = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_bad\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-config-test\",\"models\":[{\"id\":\"m_bad\",\"contextWindow\":8192,\"tokenCounter\":3}]}]}}",
  )
  @test.assert_eq(json_error_code(wrong_type), -32602)
  let non_array = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_bad\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-config-test\",\"models\":{}}]}}",
  )
  @test.assert_eq(json_error_code(non_array), -32602)
}
