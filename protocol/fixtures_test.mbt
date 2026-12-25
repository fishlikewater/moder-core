async fn fixtures_root() -> String {
  match @env.get_env_var("MODER_MBP_FIXTURES") {
    Some(path) =>
      if path.is_empty() {
        locate_fixtures()
      } else {
        path
      }
    None => locate_fixtures()
  }
}

async fn locate_fixtures() -> String {
  let candidates : Array[String] = [
    "fixtures/mbp",
    "../fixtures/mbp",
    "../../fixtures/mbp",
  ]
  let mut found = ""
  for candidate in candidates {
    if found.is_empty() && @fs.exists(candidate + "/initialize.json") {
      found = candidate
    }
  }
  if found.is_empty() {
    abort("could not locate fixtures/mbp; set MODER_MBP_FIXTURES")
  }
  found
}

async fn load_fixture(root : String, name : String) -> Json {
  parse_json(@fs.read_text(root + "/" + name))
}

fn fixture_cases(doc : Json) -> Array[Json] {
  match json_field(doc, "cases") {
    Array(items) => items
    _ => abort("fixture cases must be an array")
  }
}

fn find_case(doc : Json, case_name : String) -> Json {
  for item in fixture_cases(doc) {
    if json_string_field(item, "name") == case_name {
      return item
    }
  }
  abort("fixture case not found: " + case_name)
}

async fn run_frame(server : @protocol.Server, frame : Json) -> Json {
  match server.handle_frame(frame) {
    Some(response) => response
    None => abort("expected a response frame")
  }
}

fn must_object(value : Json, context : String) -> Map[String, Json] {
  match value {
    Object(obj) => obj
    _ => abort("expected JSON object: " + context)
  }
}

fn validate_error_response(response : Json) -> Unit {
  let outer = must_object(response, "error response")
  if !outer.contains("error") {
    abort("error response is missing error field")
  }
  let error = must_object(json_field(response, "error"), "error")
  match error.get("code") {
    Some(Number(code, ..)) =>
      if code != code.to_int64().to_double() {
        abort("error.code must be an integer number")
      }
    _ => abort("error.code must be an integer number")
  }
  let message = json_string_field(json_field(response, "error"), "message")
  if message.length() == 0 {
    abort("error.message must be non-empty")
  }
  let data = json_field(json_field(response, "error"), "data")
  let _ = must_object(data, "error.data")
}

async test "mbp fixtures corpus parses and envelopes are consistent" {
  let root = fixtures_root()
  let files : Array[String] = [
    "envelopes.json",
    "initialize.json",
    "server.json",
    "config.json",
    "session.json",
    "turn.json",
    "goal.json",
    "reverse-requests.json",
    "events.json",
    "errors.json",
    "workflow.json",
    "media.json",
  ]
  let mut total_cases = 0
  for file in files {
    let doc = load_fixture(root, file)
    @test.assert_eq(json_string_field(doc, "fixture").length() > 0, true)
    @test.assert_eq(json_string_field(doc, "protocolVersion"), "mbp/1")
    let cases = fixture_cases(doc)
    @test.assert_eq(cases.length() > 0, true)
    for item in cases {
      total_cases += 1
      let case_obj = must_object(item, "fixture case in " + file)
      let case_name = json_string_field(item, "name")
      @test.assert_eq(case_name.length() > 0, true)
      let direction = json_string_field(item, "direction")
      @test.assert_eq(
        direction == "bridge->core" || direction == "core->bridge",
        true,
      )
      if case_obj.contains("rawFrame") {
        let raw = json_string_field(item, "rawFrame")
        @test.assert_eq(raw.length() > 0, true)
        let response = json_field(item, "response")
        @test.assert_eq(json_string_field(response, "jsonrpc"), "2.0")
        @test.assert_eq(json_field(response, "id"), Json::null())
        validate_error_response(response)
      } else {
        let frame = json_field(item, "frame")
        @test.assert_eq(json_string_field(frame, "jsonrpc"), "2.0")
        let frame_obj = must_object(frame, "frame in " + file + "/" + case_name)
        if frame_obj.contains("method") {
          @test.assert_eq(json_string_field(frame, "method").length() > 0, true)
        } else {
          validate_error_response(json_field(item, "response"))
        }
        if frame_obj.contains("id") {
          @test.assert_eq(case_obj.contains("response"), true)
          let response = json_field(item, "response")
          let response_obj = must_object(response, "response")
          @test.assert_eq(json_string_field(response, "jsonrpc"), "2.0")
          @test.assert_eq(
            json_field(response, "id"),
            json_field(frame, "id"),
          )
          let has_result = response_obj.contains("result")
          let has_error = response_obj.contains("error")
          @test.assert_eq(has_result != has_error, true)
          if has_error {
            validate_error_response(response)
          }
        } else {
          @test.assert_eq(case_obj.contains("response"), false)
        }
      }
    }
  }
  @test.assert_eq(total_cases, 96)
}

async test "protocol-level fixtures match Core responses" {
  let root = fixtures_root()
  let init_doc = load_fixture(root, "initialize.json")
  let server_doc = load_fixture(root, "server.json")
  let envelopes_doc = load_fixture(root, "envelopes.json")
  let errors_doc = load_fixture(root, "errors.json")
  let init_ok = find_case(init_doc, "initialize_ok")
  let init_frame = json_field(init_ok, "frame")
  let init_expected = json_field(init_ok, "response")
  let fixture_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  @test.assert_eq(run_frame(fixture_server, init_frame), init_expected)
  let repeated = run_frame(fixture_server, init_frame)
  @test.assert_eq(json_field(repeated, "result"), json_field(init_expected, "result"))
  let custom_profile_case = find_case(
    init_doc,
    "initialize_custom_agent_profile",
  )
  let custom_profile_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/AppData/Local/ExampleApp/sessions",
    true,
  )
  @test.assert_eq(
    run_frame(custom_profile_server, json_field(custom_profile_case, "frame")),
    json_field(custom_profile_case, "response"),
  )
  let invalid_profile_case = find_case(init_doc, "error_invalid_agent_profile")
  let invalid_profile_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  @test.assert_eq(
    run_frame(invalid_profile_server, json_field(invalid_profile_case, "frame")),
    json_field(invalid_profile_case, "response"),
  )
  let invalid_profile_followup = find_case(init_doc, "error_not_initialized")
  @test.assert_eq(
    run_frame(
      invalid_profile_server,
      json_field(invalid_profile_followup, "frame"),
    ),
    json_field(invalid_profile_followup, "response"),
  )
  let not_initialized_case = find_case(init_doc, "error_not_initialized")
  let fresh_for_gate = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  @test.assert_eq(
    run_frame(
      fresh_for_gate,
      json_field(not_initialized_case, "frame"),
    ),
    json_field(not_initialized_case, "response"),
  )
  let bad_version_case = find_case(init_doc, "error_unsupported_protocol_version")
  let fresh_for_version = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  @test.assert_eq(
    run_frame(
      fresh_for_version,
      json_field(bad_version_case, "frame"),
    ),
    json_field(bad_version_case, "response"),
  )
  let policy_case = find_case(
    init_doc,
    "error_unsupported_capability_session_tool_policy",
  )
  let policy_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    false,
  )
  @test.assert_eq(
    json_string_field(
      json_field(run_frame(policy_server, init_frame), "result"),
      "protocolVersion",
    ),
    "mbp/1",
  )
  @test.assert_eq(
    run_frame(policy_server, json_field(policy_case, "frame")),
    json_field(policy_case, "response"),
  )
  let ping_case = find_case(server_doc, "server_ping")
  let ping_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let ping_response = run_frame(ping_server, json_field(ping_case, "frame"))
  @test.assert_eq(
    json_field(ping_response, "id"),
    json_field(json_field(ping_case, "response"), "id"),
  )
  @test.assert_eq(
    json_number_field(json_field(ping_response, "result"), "now") > 0.0,
    true,
  )
  let info_case = find_case(server_doc, "server_info")
  let info_response = run_frame(fixture_server, json_field(info_case, "frame"))
  let info_result = json_field(info_response, "result")
  let expected_info_result = json_field(
    json_field(info_case, "response"),
    "result",
  )
  @test.assert_eq(
    json_field(info_result, "serverInfo"),
    json_field(expected_info_result, "serverInfo"),
  )
  @test.assert_eq(
    json_field(info_result, "capabilities"),
    json_field(expected_info_result, "capabilities"),
  )
  @test.assert_eq(json_number_field(info_result, "uptimeMs") >= 0.0, true)
  let shutdown_case = find_case(server_doc, "server_shutdown")
  let shutdown_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let _ = run_frame(shutdown_server, init_frame)
  let shutdown_response = run_frame(
    shutdown_server,
    json_field(shutdown_case, "frame"),
  )
  @test.assert_eq(
    json_field(shutdown_response, "id"),
    json_field(json_field(shutdown_case, "response"), "id"),
  )
  @test.assert_eq(json_field(shutdown_response, "result"), Json::empty_object())
  @test.assert_eq(shutdown_server.is_shutdown_requested(), true)
  let forward_case = find_case(envelopes_doc, "forward_request_and_result_response")
  let forward_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let forward_response = run_frame(
    forward_server,
    json_field(forward_case, "frame"),
  )
  @test.assert_eq(
    json_field(forward_response, "id"),
    json_field(json_field(forward_case, "response"), "id"),
  )
  @test.assert_eq(
    json_number_field(json_field(forward_response, "result"), "now") > 0.0,
    true,
  )
  let notification_case = find_case(envelopes_doc, "notification_without_id")
  match forward_server.handle_frame(json_field(notification_case, "frame")) {
    None => ()
    Some(_) => @test.fail("notification must not produce a response")
  }
  let parse_case = find_case(errors_doc, "parse_error")
  let parse_response = run_line(
    forward_server,
    json_string_field(parse_case, "rawFrame"),
  )
  @test.assert_eq(parse_response, json_field(parse_case, "response"))
  let invalid_case = find_case(errors_doc, "invalid_request")
  @test.assert_eq(
    run_frame(forward_server, json_field(invalid_case, "frame")),
    json_field(invalid_case, "response"),
  )
  let _ = run_frame(forward_server, init_frame)
  let unknown_case = find_case(errors_doc, "method_not_found")
  @test.assert_eq(
    run_frame(forward_server, json_field(unknown_case, "frame")),
    json_field(unknown_case, "response"),
  )
  let gate_case = find_case(errors_doc, "not_initialized")
  let gate_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  @test.assert_eq(
    run_frame(gate_server, json_field(gate_case, "frame")),
    json_field(gate_case, "response"),
  )
  let capability_case = find_case(errors_doc, "unsupported_capability")
  let capability_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    false,
  )
  let _ = run_frame(capability_server, init_frame)
  @test.assert_eq(
    run_frame(capability_server, json_field(capability_case, "frame")),
    json_field(capability_case, "response"),
  )
  let version_case = find_case(errors_doc, "unsupported_protocol_version")
  let version_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  @test.assert_eq(
    run_frame(version_server, json_field(version_case, "frame")),
    json_field(version_case, "response"),
  )
  let media_missing_case = find_case(errors_doc, "media_job_not_found")
  let media_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let _ = run_frame(media_server, init_frame)
  @test.assert_eq(
    run_frame(media_server, json_field(media_missing_case, "frame")),
    json_field(media_missing_case, "response"),
  )
}
