async test "media snapshots expose artifact metadata without provider secrets" {
  let root = @fs.tmpdir(prefix="moder-media-snapshot-")
  defer @async.protect_from_cancel(async fn() {
    @fs.remove(root, recursive=true, allow_missing=true)
  })
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, @platform.normalize_path(root)))
  let _ = media_run_line(
    server,
    media_provider_set_json(2, "http://127.0.0.1:1/v1", "sk-media-snapshot-secret"),
  )
  let _ = media_run_line(server, media_session_create_json(3, "sess_media_snapshot"))
  let accepted = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media_snapshot\",\"prompt\":\"metadata only\"}}",
  )
  let result = media_test_field(accepted, "result")
  let job_id = media_test_string(result, "jobId")
  let status = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/status\",\"params\":{\"jobId\":\"" + job_id + "\"}}",
  )
  let text = status.stringify()
  @test.assert_eq(text.contains("sk-media-snapshot-secret"), false)
  @test.assert_eq(text.contains("b64_json"), false)
  @test.assert_eq(media_test_has_field(media_test_field(status, "result"), "images"), true)
}
