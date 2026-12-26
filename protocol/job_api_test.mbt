async test "job API lists active work and reports missing jobs" {
  let server = new_test_server(true)
  let _ = run_line(server, init_request(1))
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"job/list\",\"params\":{}}",
  )
  let result = json_field(listed, "result")
  match json_field(result, "jobs") {
    Array(_) => ()
    _ => fail("job/list must return an array")
  }
  let missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"job/status\",\"params\":{\"jobId\":\"missing\"}}",
  )
  @test.assert_eq(json_error_code(missing), -32014)
  let cancel = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"missing\"}}",
  )
  @test.assert_eq(
    json_field(json_field(cancel, "result"), "cancelled"),
    Json::boolean(false),
  )
}
