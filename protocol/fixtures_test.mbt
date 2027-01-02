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

fn normalize_capability_response(response : Json) -> Json {
  match response {
    Object(outer_fields) => {
      let outer = outer_fields.copy()
      match outer.get("result") {
        Some(Object(result_fields)) => {
          let result = result_fields.copy()
          match result.get("capabilities") {
            Some(Object(capability_fields)) => {
              let capabilities = capability_fields.copy()
              capabilities.remove("sandboxInfo")
              capabilities.remove("sandbox")
              capabilities.remove("runtimeInfo")
              capabilities.remove("capabilityDiscovery")
              result.set("capabilities", Json::object(capabilities))
              outer.set("result", Json::object(result))
            }
            _ => ()
          }
        }
        _ => ()
      }
      Json::object(outer)
    }
    _ => response
  }
}

fn normalize_capabilities(value : Json) -> Json {
  match value {
    Object(fields) => {
      let capabilities = fields.copy()
      capabilities.remove("sandboxInfo")
      capabilities.remove("sandbox")
      capabilities.remove("runtimeInfo")
      capabilities.remove("capabilityDiscovery")
      Json::object(capabilities)
    }
    _ => value
  }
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
  @test.assert_eq(total_cases, 124)
}

async test "golden fixtures include job recovery and calibrated context budgets" {
  let root = fixtures_root()
  let session_doc = load_fixture(root, "session.json")
  let recovered = find_case(session_doc, "job_status_recovered")
  let recovered_result = json_field(json_field(recovered, "response"), "result")
  @test.assert_eq(json_string_field(recovered_result, "status"), "failed")
  @test.assert_eq(
    json_string_field(recovered_result, "error"),
    "job_recovery_failed",
  )
  let recovery = json_field(recovered_result, "recovery")
  @test.assert_eq(json_string_field(recovery, "code"), "core_restart")
  @test.assert_eq(json_string_field(recovery, "previousStatus"), "running")
  let events_doc = load_fixture(root, "events.json")
  let usage_updated = find_case(events_doc, "usage_updated")
  let usage_params = json_field(json_field(usage_updated, "frame"), "params")
  let usage = json_field(usage_params, "usage")
  let turn_usage = json_field(usage_params, "turnUsage")
  let context = json_field(usage_params, "context")
  let window_tokens = json_number_field(context, "windowTokens")
  let effective_window_tokens = json_number_field(
    context,
    "effectiveWindowTokens",
  )
  let reserved_output_tokens = json_number_field(context, "reservedOutputTokens")
  let used_tokens = json_number_field(context, "usedTokens")
  let remaining_tokens = json_number_field(context, "remainingTokens")
  let system_tokens = json_number_field(context, "systemTokens")
  let tool_tokens = json_number_field(context, "toolTokens")
  let history_tokens = json_number_field(context, "historyTokens")
  let image_tokens = json_number_field(context, "imageTokens")
  let image_bytes = json_number_field(context, "imageBytes")
  @test.assert_eq(effective_window_tokens, window_tokens - reserved_output_tokens)
  let local_estimate_tokens = system_tokens + tool_tokens + history_tokens + image_tokens
  let turn_input = json_number_field(turn_usage, "inputTokens")
  let turn_cache_read = json_number_field(turn_usage, "cacheReadTokens")
  let turn_cache_write = json_number_field(turn_usage, "cacheWriteTokens")
  let calibrated = @context.ContextBudget::{
    window_tokens: window_tokens.to_int(),
    effective_window_tokens: effective_window_tokens.to_int(),
    used_tokens: local_estimate_tokens.to_int(),
    remaining_tokens: (effective_window_tokens - local_estimate_tokens).to_int(),
    system_tokens: system_tokens.to_int(),
    tool_tokens: tool_tokens.to_int(),
    history_tokens: history_tokens.to_int(),
    image_tokens: image_tokens.to_int(),
    image_count: json_number_field(context, "imageCount").to_int(),
    image_bytes: image_bytes.to_int(),
    image_tokens_estimated: true,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
    compression_before_tokens: 0,
    compression_after_tokens: 0,
    compression_savings_tokens: 0,
    reserved_output_tokens: reserved_output_tokens.to_int(),
    estimated: true,
    source: "core-estimate",
    window_source: "configured",
    measurement_source: "none",
    counter_profile: "generic-v1",
    counter_source: "generic-fallback",
    measurement_model: "",
    snapshot_model: "",
    measurement_provider_id: "",
    measurement_model_id: "",
    snapshot_provider_id: "",
    snapshot_model_id: "",
    estimated_prompt_tokens: local_estimate_tokens.to_int(),
    measured_prompt_tokens: 0,
    incremental_tokens: 0,
    calibration_delta_tokens: 0,
    next_request_budget_tokens: (effective_window_tokens - local_estimate_tokens).to_int(),
    image_accounting_source: "bytes-fallback",
    accounting_complete: true,
  }
    .reconcile_provider_usage(
      turn_input.to_int(),
      turn_cache_read.to_int(),
      turn_cache_write.to_int(),
      false,
    )
    .with_compression(
      json_number_field(context, "compressionBeforeTokens").to_int(),
      json_number_field(context, "compressionAfterTokens").to_int(),
    )
  let calibrated_json = calibrated.to_json()
  @test.assert_eq(
    used_tokens,
    json_number_field(calibrated_json, "usedTokens"),
  )
  @test.assert_eq(
    remaining_tokens,
    json_number_field(calibrated_json, "remainingTokens"),
  )
  @test.assert_eq(
    json_string_field(context, "source"),
    json_string_field(calibrated_json, "source"),
  )
  @test.assert_eq(
    json_field(context, "estimated"),
    json_field(calibrated_json, "estimated"),
  )
  @test.assert_eq(used_tokens, turn_input)
  @test.assert_eq(json_number_field(context, "imageCount"), 1.0)
  @test.assert_eq(image_bytes, 20480.0)
  @test.assert_eq(
    image_tokens,
    @context.estimate_image_tokens(image_bytes.to_int()).to_double(),
  )
  @test.assert_eq(
    json_field(context, "imageTokensEstimated"),
    Json::boolean(true),
  )
  let compression_before = json_number_field(
    context,
    "compressionBeforeTokens",
  )
  let compression_after = json_number_field(context, "compressionAfterTokens")
  @test.assert_eq(compression_after, local_estimate_tokens)
  @test.assert_eq(
    json_number_field(context, "compressionSavingsTokens"),
    compression_before - compression_after,
  )
  let context_cache_read = json_number_field(context, "cacheReadTokens")
  let context_cache_write = json_number_field(context, "cacheWriteTokens")
  @test.assert_eq(
    context_cache_read,
    json_number_field(turn_usage, "cacheReadTokens"),
  )
  @test.assert_eq(
    context_cache_write,
    json_number_field(turn_usage, "cacheWriteTokens"),
  )
  @test.assert_eq(
    json_number_field(usage, "cacheReadTokens") >= context_cache_read,
    true,
  )
  @test.assert_eq(
    json_number_field(usage, "cacheWriteTokens") >= context_cache_write,
    true,
  )
  @test.assert_eq(
    json_number_field(usage, "totalTokens"),
    json_number_field(usage, "inputTokens") +
    json_number_field(usage, "outputTokens"),
  )
  @test.assert_eq(
    json_number_field(turn_usage, "totalTokens"),
    json_number_field(turn_usage, "inputTokens") +
    json_number_field(turn_usage, "outputTokens"),
  )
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
  let actual_init = run_frame(fixture_server, init_frame)
  @test.assert_eq(
    normalize_capability_response(actual_init),
    normalize_capability_response(init_expected),
  )
  @test.assert_eq(
    json_field(
      json_field(json_field(actual_init, "result"), "capabilities"),
      "sandboxInfo",
    ),
    @platform.sandbox_capability_json(),
  )
  @test.assert_eq(
    json_field(
      json_field(json_field(actual_init, "result"), "capabilities"),
      "sandbox",
    ),
    Json::boolean(@platform.sandbox_available()),
  )
  let repeated = run_frame(fixture_server, init_frame)
  @test.assert_eq(
    normalize_capability_response(repeated),
    normalize_capability_response(init_expected),
  )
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
    normalize_capability_response(
      run_frame(custom_profile_server, json_field(custom_profile_case, "frame")),
    ),
    normalize_capability_response(json_field(custom_profile_case, "response")),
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
  let advertised = json_field(info_result, "capabilities")
  @test.assert_eq(advertised, json_field(json_field(actual_init, "result"), "capabilities"))
  let legacy = normalize_capabilities(json_field(expected_info_result, "capabilities"))
  for key, value in must_object(legacy, "legacy capabilities") {
    @test.assert_eq(json_field(advertised, key), value)
  }
  @test.assert_eq(
    json_field(
      json_field(info_result, "capabilities"),
      "sandboxInfo",
    ),
    @platform.sandbox_capability_json(),
  )
  @test.assert_eq(
    json_field(json_field(info_result, "capabilities"), "sandbox"),
    Json::boolean(@platform.sandbox_available()),
  )
  @test.assert_eq(json_number_field(info_result, "uptimeMs") >= 0.0, true)
  let schema_root = try @json.parse(@fs.read_text(schema_test_locate())) catch {
    _ => abort("could not parse mbp schema for capability replay")
  }
  let capability_list_case = find_case(server_doc, "capabilities_list")
  let capability_list_response = run_frame(
    fixture_server,
    json_field(capability_list_case, "frame"),
  )
  let capability_list_result = json_field(capability_list_response, "result")
  @test.assert_eq(
    schema_test_valid(
      schema_root,
      schema_test_field(schema_test_field(schema_root, "$defs"), "capabilityList"),
      capability_list_result,
      "capabilities/list.result",
    ),
    true,
  )
  @test.assert_eq(
    capability_list_result,
    json_field(json_field(capability_list_case, "response"), "result"),
  )
  let capability_get_case = find_case(server_doc, "capabilities_get")
  let capability_get_response = run_frame(
    fixture_server,
    json_field(capability_get_case, "frame"),
  )
  let capability_get_result = json_field(capability_get_response, "result")
  @test.assert_eq(
    schema_test_valid(
      schema_root,
      schema_test_field(schema_test_field(schema_root, "$defs"), "capabilityGet"),
      capability_get_result,
      "capabilities/get.result",
    ),
    true,
  )
  let actual_sandbox_capability = json_field(capability_get_result, "capability")
  let expected_sandbox_capability = json_field(
    json_field(json_field(capability_get_case, "response"), "result"),
    "capability",
  )
  for key in ["name", "supported", "scope", "sources", "methods", "constraints"] {
    @test.assert_eq(
      json_field(actual_sandbox_capability, key),
      json_field(expected_sandbox_capability, key),
    )
  }
  @test.assert_eq(
    json_field(actual_sandbox_capability, "available"),
    Json::boolean(@platform.sandbox_available()),
  )
  @test.assert_eq(
    json_field(actual_sandbox_capability, "reason"),
    Json::string(@platform.sandbox_unavailable_reason()),
  )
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

async test "runtime capability extensions keep old fixtures valid and reject invalid contracts" {
  let root = @json.parse(@fs.read_text(schema_test_locate()))
  let defs = schema_test_field(root, "$defs")
  let caps_schema = schema_test_field(
    schema_test_field(schema_test_field(defs, "server"), "properties"),
    "capabilities",
  )
  let fixtures_root_path = fixtures_root()
  let init_doc = load_fixture(fixtures_root_path, "initialize.json")
  let init_ok = find_case(init_doc, "initialize_ok")
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let init_response = run_frame(server, json_field(init_ok, "frame"))
  let capabilities = json_field(
    json_field(init_response, "result"),
    "capabilities",
  )
  @test.assert_eq(
    schema_test_valid(root, caps_schema, capabilities, "capabilities"),
    true,
  )
  for field in [
    "completionDetails",
    "idempotency",
  ] {
    @test.assert_eq(
      json_field(json_field(capabilities, "turnInfo"), field),
      Json::boolean(true),
    )
  }
  for field in ["historyRevision", "rewindPreview"] {
    @test.assert_eq(
      json_field(json_field(capabilities, "sessionInfo"), field),
      Json::boolean(true),
    )
  }
  for field in [
    "requestTimeouts",
    "shellLimits",
    "runBudget",
    "goalUpdate",
    "goalComplete",
  ] {
    @test.assert_eq(
      json_field(json_field(capabilities, "runtimeInfo"), field),
      Json::boolean(true),
    )
  }
  let server_doc = load_fixture(fixtures_root_path, "server.json")
  let legacy_info = find_case(server_doc, "server_info")
  let legacy_caps = json_field(
    json_field(json_field(legacy_info, "response"), "result"),
    "capabilities",
  )
  @test.assert_eq(
    schema_test_valid(root, caps_schema, legacy_caps, "legacy capabilities"),
    true,
  )
  @test.assert_eq(
    schema_test_valid(
      root,
      schema_test_field(schema_test_field(root, "$defs"), "request"),
      json_field(init_ok, "frame"),
      "legacy initialize request",
    ),
    true,
  )
  for key, value in must_object(legacy_caps, "legacy capabilities") {
    if key != "sandbox" && key != "sandboxInfo" {
      @test.assert_eq(json_field(capabilities, key), value)
    }
  }
  let invalid_caps = @json.parse(
    "{\"agentProfile\":true,\"runtimeInfo\":{\"shellLimits\":\"yes\"}}",
  )
  @test.assert_eq(
    schema_test_valid(root, caps_schema, invalid_caps, "invalid capabilities"),
    false,
  )
  let request_schema = schema_test_field(defs, "request")
  let valid_goal_update = @json.parse(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"s1\",\"limits\":{\"maxModelRequests\":2}}}",
  )
  let missing_limits = @json.parse(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"s1\"}}",
  )
  let missing_session = @json.parse(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"turn/start\",\"params\":{\"input\":{\"text\":\"hi\"}}}",
  )
  @test.assert_eq(
    schema_test_valid(root, request_schema, valid_goal_update, "goal/update"),
    true,
  )
  @test.assert_eq(
    schema_test_valid(root, request_schema, missing_limits, "goal/update missing limits"),
    false,
  )
  @test.assert_eq(
    schema_test_valid(root, request_schema, missing_session, "turn/start missing session"),
    false,
  )
  let bad_error_code = @json.parse(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32099,\"message\":\"bad\",\"data\":{}}}",
  )
  let bad_provider_data = @json.parse(
    "{\"jsonrpc\":\"2.0\",\"id\":\"m-1\",\"error\":{\"code\":-32005,\"message\":\"provider_error: quota\",\"data\":{\"status\":429}}}",
  )
  @test.assert_eq(
    schema_test_valid(root, root, bad_error_code, "invalid error enum"),
    false,
  )
  @test.assert_eq(
    schema_test_valid(root, root, bad_provider_data, "provider error missing retryable"),
    false,
  )
}

async test "generated MBP catalog stays aligned with the protocol contract" {
  @test.assert_eq(@protocol.catalog_protocol_version, "mbp/1")
  let method_names : Array[String] = Array(capacity=0)
  let mut reverse_request_count = 0
  for catalog_method in @protocol.catalog_methods {
    let mut duplicate = false
    for seen_name in method_names {
      if seen_name == catalog_method.name {
        duplicate = true
      }
    }
    @test.assert_eq(duplicate, false)
    method_names.push(catalog_method.name)
    if catalog_method.direction == "core->bridge" {
      reverse_request_count += 1
    }
  }
  @test.assert_eq(
    @protocol.catalog_reverse_requests.length(),
    reverse_request_count,
  )
  @test.assert_eq(@protocol.catalog_methods.length() > 0, true)
  @test.assert_eq(@protocol.catalog_events.length() > 0, true)
  @test.assert_eq(@protocol.catalog_errors.length() > 0, true)
  for reverse_request in @protocol.catalog_reverse_requests {
    let mut found = false
    for catalog_method in @protocol.catalog_methods {
      if {
        catalog_method.name == reverse_request.name &&
        catalog_method.direction == "core->bridge"
      } {
        found = true
      }
    }
    @test.assert_eq(found, true)
  }
  let event_names : Array[String] = Array(capacity=0)
  for catalog_event in @protocol.catalog_events {
    let mut duplicate = false
    for seen_name in event_names {
      if seen_name == catalog_event.name {
        duplicate = true
      }
    }
    @test.assert_eq(duplicate, false)
    event_names.push(catalog_event.name)
  }
  let error_codes : Array[Int] = Array(capacity=0)
  for catalog_error in @protocol.catalog_errors {
    let mut duplicate = false
    for seen_code in error_codes {
      if seen_code == catalog_error.code {
        duplicate = true
      }
    }
    @test.assert_eq(duplicate, false)
    error_codes.push(catalog_error.code)
  }
}
