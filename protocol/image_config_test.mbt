async test "image provider config keeps the previous target after invalid replacement" {
  let root = @fs.tmpdir(prefix="moder-image-config-")
  defer @async.protect_from_cancel(async fn() {
    @fs.remove(root, recursive=true, allow_missing=true)
  })
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, @platform.normalize_path(root)))
  let configured = media_run_line(
    server,
    media_provider_set_json(2, "http://127.0.0.1:1/v1", "sk-config-secret"),
  )
  @test.assert_eq(
    media_test_field(media_test_field(configured, "result"), "applied"),
    Json::boolean(true),
  )
  let _ = media_run_line(server, media_session_create_json(3, "sess_image_config"))
  let rejected = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\"img-a\"},{\"id\":\"img-a\"}]}]}}",
  )
  @test.assert_eq(media_test_error_code(rejected), -32602)
  let accepted = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_image_config\",\"prompt\":\"keep target\"}}",
  )
  @test.assert_eq(
    media_test_string(
      media_test_field(media_test_field(accepted, "result"), "model"),
      "modelId",
    ),
    "img-a",
  )
}

async test "legacy imageModels keeps long ids while mediaModels enforces its limit" {
  let root = @fs.tmpdir(prefix="moder-image-config-long-")
  defer @async.protect_from_cancel(async fn() {
    @fs.remove(root, recursive=true, allow_missing=true)
  })
  let server = @protocol.Server::new("0.1.7", "win32", "x64", root, true)
  let _ = media_run_line(server, media_init_request(1, @platform.normalize_path(root)))
  let legacy_id = String::make(129, 'i')
  let legacy = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"imageModels\":[{\"id\":\"" +
    legacy_id +
    "\"}]}]}}",
  )
  @test.assert_eq(
    media_test_field(media_test_field(legacy, "result"), "applied"),
    Json::boolean(true),
  )
  let modern = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"" +
    legacy_id +
    "\",\"protocolFamily\":\"openai-images\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"artifactTypes\":[\"image/png\"]}]}]}}",
  )
  @test.assert_eq(media_test_error_code(modern), -32602)
}
