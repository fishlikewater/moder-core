fn schema_test_error(path : String, message : String) -> String {
  path + ": " + message
}

fn schema_test_resolve(root : Json, reference : String) -> Json? {
  if !reference.has_prefix("#/$defs/") {
    return None
  }
  let name = reference[8:].to_owned()
  match root {
    Object(obj) =>
      match obj.get("$defs") {
        Some(Object(definitions)) => definitions.get(name)
        _ => None
      }
    _ => None
  }
}

fn schema_test_type_matches(kind : String, value : Json) -> Bool {
  match kind {
    "object" =>
      match value {
        Object(_) => true
        _ => false
      }
    "array" =>
      match value {
        Array(_) => true
        _ => false
      }
    "string" =>
      match value {
        String(_) => true
        _ => false
      }
    "boolean" =>
      match value {
        True | False => true
        _ => false
      }
    "number" =>
      match value {
        Number(_, ..) => true
        _ => false
      }
    "integer" =>
      match value {
        Number(number, ..) => number == number.to_int64().to_double()
        _ => false
      }
    "null" =>
      match value {
        Null => true
        _ => false
      }
    _ => true
  }
}

fn schema_test_number(value : Json) -> Double? {
  match value {
    Number(number, ..) => Some(number)
    _ => None
  }
}

fn schema_test_validate(
  root : Json,
  schema : Json,
  value : Json,
  path : String,
) -> String? {
  match schema {
    True => None
    False => Some(schema_test_error(path, "schema is false"))
    Object(rules) => {
      match rules.get("$ref") {
        Some(String(reference)) =>
          match schema_test_resolve(root, reference) {
            Some(target) =>
              match schema_test_validate(root, target, value, path) {
                Some(error) => return Some(error)
                None => ()
              }
            None =>
              return Some(
                schema_test_error(path, "unresolved ref " + reference),
              )
          }
        _ => ()
      }
      match rules.get("allOf") {
        Some(Array(items)) =>
          for item in items {
            match schema_test_validate(root, item, value, path) {
              Some(error) => return Some(error)
              None => ()
            }
          }
        _ => ()
      }
      match rules.get("anyOf") {
        Some(Array(items)) => {
          let mut matched = false
          for item in items {
            if schema_test_validate(root, item, value, path) is None {
              matched = true
            }
          }
          if !matched {
            return Some(schema_test_error(path, "does not match anyOf"))
          }
        }
        _ => ()
      }
      match rules.get("oneOf") {
        Some(Array(items)) => {
          let mut count = 0
          for item in items {
            if schema_test_validate(root, item, value, path) is None {
              count += 1
            }
          }
          if count != 1 {
            return Some(
              schema_test_error(
                path,
                "matches " + count.to_string() + " oneOf branches",
              ),
            )
          }
        }
        _ => ()
      }
      match rules.get("not") {
        Some(inner) =>
          if schema_test_validate(root, inner, value, path) is None {
            return Some(schema_test_error(path, "matches forbidden schema"))
          }
        _ => ()
      }
      match rules.get("if") {
        Some(condition) =>
          if schema_test_validate(root, condition, value, path) is None {
            match rules.get("then") {
              Some(then_schema) =>
                match schema_test_validate(root, then_schema, value, path) {
                  Some(error) => return Some(error)
                  None => ()
                }
              None => ()
            }
          } else {
            match rules.get("else") {
              Some(else_schema) =>
                match schema_test_validate(root, else_schema, value, path) {
                  Some(error) => return Some(error)
                  None => ()
                }
              None => ()
            }
          }
        _ => ()
      }
      match rules.get("const") {
        Some(expected) =>
          if value != expected {
            return Some(schema_test_error(path, "does not match const"))
          }
        _ => ()
      }
      match rules.get("enum") {
        Some(Array(options)) => {
          let mut found = false
          for option in options {
            if value == option {
              found = true
            }
          }
          if !found {
            return Some(schema_test_error(path, "is not in enum"))
          }
        }
        _ => ()
      }
      match rules.get("type") {
        Some(String(kind)) =>
          if !schema_test_type_matches(kind, value) {
            return Some(schema_test_error(path, "is not " + kind))
          }
        _ => ()
      }
      match value {
        Number(number, ..) => {
          match rules.get("minimum") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if number < limit {
                    return Some(
                      schema_test_error(path, "is below minimum"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("maximum") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if number > limit {
                    return Some(
                      schema_test_error(path, "is above maximum"),
                    )
                  }
                None => ()
              }
            None => ()
          }
        }
        String(text) => {
          let length = text.char_length()
          match rules.get("minLength") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if length.to_double() < limit {
                    return Some(
                      schema_test_error(path, "is shorter than minLength"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("maxLength") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if length.to_double() > limit {
                    return Some(
                      schema_test_error(path, "is longer than maxLength"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("pattern") {
            Some(String(pattern)) =>
              if pattern == "[^\\t\\n\\r ]" && text.trim().is_empty() {
                return Some(
                  schema_test_error(path, "does not match pattern"),
                )
              } else if pattern == "^host/" {
                if !text.has_prefix("host/") {
                  return Some(
                    schema_test_error(path, "does not match pattern"),
                  )
                }
              } else if pattern == "^m-[1-9][0-9]*$" {
                let chars = text.to_array()
                let mut valid = chars.length() >= 3 && chars[0].to_int() == 109 &&
                  chars[1].to_int() == 45
                if valid {
                  let first_digit = chars[2].to_int()
                  if first_digit < 49 || first_digit > 57 {
                    valid = false
                  }
                  let mut index = 3
                  while index < chars.length() && valid {
                    let digit = chars[index].to_int()
                    if digit < 48 || digit > 57 {
                      valid = false
                    }
                    index += 1
                  }
                }
                if !valid {
                  return Some(
                    schema_test_error(path, "does not match pattern"),
                  )
                }
              }
            _ => ()
          }
        }
        Array(items) => {
          match rules.get("minItems") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if items.length().to_double() < limit {
                    return Some(
                      schema_test_error(path, "has fewer than minItems"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("maxItems") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if items.length().to_double() > limit {
                    return Some(
                      schema_test_error(path, "has more than maxItems"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("uniqueItems") {
            Some(True) =>
              for index in 0..<items.length() {
                for other in (index + 1)..<items.length() {
                  if items[index] == items[other] {
                    return Some(
                      schema_test_error(path, "contains duplicate items"),
                    )
                  }
                }
              }
            _ => ()
          }
          match rules.get("items") {
            Some(item_schema) =>
              for index, item in items {
                match schema_test_validate(
                  root,
                  item_schema,
                  item,
                  path + "[" + index.to_string() + "]",
                ) {
                  Some(error) => return Some(error)
                  None => ()
                }
              }
            _ => ()
          }
        }
        Object(fields) => {
          let properties = match rules.get("properties") {
            Some(Object(value)) => value
            _ => Map([])
          }
          match rules.get("minProperties") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if fields.length().to_double() < limit {
                    return Some(
                      schema_test_error(path, "has fewer than minProperties"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("maxProperties") {
            Some(bound) =>
              match schema_test_number(bound) {
                Some(limit) =>
                  if fields.length().to_double() > limit {
                    return Some(
                      schema_test_error(path, "has more than maxProperties"),
                    )
                  }
                None => ()
              }
            None => ()
          }
          match rules.get("required") {
            Some(Array(names)) =>
              for item in names {
                match item {
                  String(name) =>
                    if !fields.contains(name) {
                      return Some(
                        schema_test_error(
                          path,
                          "is missing required property " + name,
                        ),
                      )
                    }
                  _ => ()
                }
              }
            _ => ()
          }
          for key, property_schema in properties {
            match fields.get(key) {
              Some(field_value) =>
                match schema_test_validate(
                  root,
                  property_schema,
                  field_value,
                  path + "." + key,
                ) {
                  Some(error) => return Some(error)
                  None => ()
                }
              None => ()
            }
          }
          match rules.get("additionalProperties") {
            Some(allowed) =>
              for key, field_value in fields {
                if !properties.contains(key) {
                  match allowed {
                    False =>
                      return Some(
                        schema_test_error(
                          path,
                          "has unexpected property " + key,
                        ),
                      )
                    True => ()
                    Object(_) =>
                      match schema_test_validate(
                        root,
                        allowed,
                        field_value,
                        path + "." + key,
                      ) {
                        Some(error) => return Some(error)
                        None => ()
                      }
                    _ => ()
                  }
                }
              }
            _ => ()
          }
        }
        _ => ()
      }
      None
    }
    _ => None
  }
}

async fn schema_test_locate() -> String {
  for candidate in [
    "schema/mbp-v1.schema.json",
    "../schema/mbp-v1.schema.json",
    "../../schema/mbp-v1.schema.json",
  ] {
    if @fs.exists(candidate) {
      return candidate
    }
  }
  abort("could not locate schema/mbp-v1.schema.json")
}

fn schema_test_field(value : Json, key : String) -> Json {
  match value {
    Object(fields) =>
      match fields.get(key) {
        Some(field) => field
        None => abort("missing schema field: " + key)
      }
    _ => abort("expected schema object while reading " + key)
  }
}

fn schema_test_valid(
  root : Json,
  schema : Json,
  value : Json,
  path : String,
) -> Bool {
  schema_test_validate(root, schema, value, path) is None
}

fn schema_test_notification_method(frame : Json) -> String {
  match frame {
    Object(fields) =>
      match fields.get("method") {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn schema_test_notification_params(frame : Json) -> Json {
  schema_test_field(frame, "params")
}

fn schema_test_notification_job_id(frame : Json) -> String? {
  match schema_test_notification_params(frame) {
    Object(params) =>
      match params.get("jobId") {
        Some(String(value)) => Some(value)
        _ => None
      }
    _ => None
  }
}

fn schema_test_is_media_completed_for(
  frame : Json,
  first_id : String,
  second_id : String,
) -> Bool {
  if schema_test_notification_method(frame) != "media/completed" {
    return false
  }
  match schema_test_notification_job_id(frame) {
    Some(value) => value == first_id || value == second_id
    None => false
  }
}

async test "stream termination schema preserves old frames and restricts extension reasons" {
  let root = @json.parse(@fs.read_text(schema_test_locate()))
  let contract = schema_test_field(schema_test_field(root, "$defs"), "completed")
  let legacy : Json = { "turnId": "turn_old", "stopReason": "end_turn" }
  assert_true(schema_test_valid(root, contract, legacy, "completed"))
  let partial : Json = {
    "turnId": "turn_cut", "stopReason": "error",
    "completionDetails": { "reason": "length", "providerReason": "max_tokens", "partial": true, "canContinue": true },
    "partialMessage": { "status": "failed", "text": "partial text" },
  }
  assert_true(schema_test_valid(root, contract, partial, "completed"))
  let invalid : Json = {
    "turnId": "turn_cut", "stopReason": "error",
    "completionDetails": { "reason": "length", "providerReason": "private-value", "partial": true, "canContinue": true },
  }
  assert_false(schema_test_valid(root, contract, invalid, "completed"))
}

async test "request options schema distinguishes named tools and structured formats" {
  let root = @json.parse(@fs.read_text(schema_test_locate()))
  let contract = schema_test_field(schema_test_field(root, "$defs"), "providerRequestOptions")
  let valid : Array[Json] = [
    {},
    { "toolChoice": "auto", "responseFormat": { "type": "text" } },
    { "timeouts": { "connectMs": 1, "firstContentMs": 2, "idleMs": 3, "totalMs": 4 } },
    { "toolChoice": { "name": "lookup" }, "responseFormat": { "type": "json_object" } },
    {
      "toolChoice": { "type": "function", "function": { "name": "lookup" } },
      "responseFormat": {
        "type": "json_schema",
        "json_schema": { "name": "answer", "strict": true, "schema": { "type": "object" } },
      },
    },
  ]
  for options in valid {
    @test.assert_eq(schema_test_valid(root, contract, options, "requestOptions"), true)
  }
  let invalid : Array[Json] = [
    { "toolChoice": {} },
    { "toolChoice": { "name": "first", "function": { "name": "second" } } },
    { "toolChoice": { "function": { "name": "  " } } },
    { "responseFormat": { "type": "json_schema", "json_schema": { "name": "answer" } } },
    { "responseFormat": { "type": "json_schema", "json_schema": { "name": "answer", "schema": {}, "strict": 1 } } },
    { "responseFormat": { "type": "text", "unmapped": true } },
    { "timeouts": { "idleMs": 0 } },
    { "maxOutputTokens": 2147483648 },
  ]
  for options in invalid {
    @test.assert_eq(schema_test_valid(root, contract, options, "requestOptions"), false)
  }
}

async test "capability schema rejects contradictory states and unknown result fields" {
  let root = @json.parse(@fs.read_text(schema_test_locate()))
  let definitions = schema_test_field(root, "$defs")
  let capability = schema_test_field(definitions, "capability")
  let valid : Json = {
    "name": "sandbox",
    "supported": true,
    "available": false,
    "reason": "sandbox_unavailable",
    "sources": ["platform"],
    "scope": "platform",
    "methods": ["workspace/configure"],
    "constraints": ["unsupported platforms fail closed"],
  }
  @test.assert_eq(schema_test_valid(root, capability, valid, "capability"), true)
  let contradictory : Json = {
    "name": "sandbox",
    "supported": false,
    "available": true,
    "reason": "",
    "sources": ["platform"],
    "scope": "platform",
    "methods": [],
    "constraints": [],
  }
  @test.assert_eq(schema_test_valid(root, capability, contradictory, "capability"), false)
  let unknown_field : Json = {
    "capabilities": [],
    "hasMore": false,
    "extra": true,
  }
  let list_schema = schema_test_field(definitions, "capabilityList")
  @test.assert_eq(schema_test_valid(root, list_schema, unknown_field, "capabilityList"), false)
  let missing_cursor : Json = { "capabilities": [], "hasMore": true }
  @test.assert_eq(schema_test_valid(root, list_schema, missing_cursor, "capabilityList"), false)
  let stale_cursor : Json = {
    "capabilities": [], "hasMore": false, "nextCursor": "2",
  }
  @test.assert_eq(schema_test_valid(root, list_schema, stale_cursor, "capabilityList"), false)
}

async test "schema accepts legacy image models and validates actual media frames" {
  let schema_path = schema_test_locate()
  let root = try @json.parse(@fs.read_text(schema_path)) catch {
    _ => abort("could not parse mbp schema")
  }
  let sandbox_info_schema = schema_test_field(
    schema_test_field(root, "$defs"),
    "sandboxInfo",
  )
  let available_sandbox = @json.parse(
    "{\"available\":true,\"kind\":\"windows-appcontainer\",\"reason\":\"\"}",
  )
  @test.assert_eq(
    schema_test_valid(root, sandbox_info_schema, available_sandbox, "sandboxInfo"),
    true,
  )
  for mode in ["hard", "supervised", "invalid"] {
    let info = @json.parse(
      "{\"available\":true,\"kind\":\"macos-seatbelt\",\"reason\":\"\",\"processLimitMode\":\"" +
      mode + "\"}",
    )
    @test.assert_eq(
      schema_test_valid(root, sandbox_info_schema, info, "sandboxInfo"),
      mode != "invalid",
    )
  }
  let actual = @platform.sandbox_capability_json()
  @test.assert_eq(schema_test_valid(root, sandbox_info_schema, actual, "sandboxInfo"), true)
  guard actual is Object(fields) else { fail("sandbox capability must be an object") }
  let capability = @platform.platform_sandbox_capability()
  let expected_mode = if !capability.available {
    None
  } else if capability.kind == "windows-appcontainer" {
    Some(Json::string("hard"))
  } else {
    Some(Json::string("supervised"))
  }
  @test.assert_eq(fields.get("processLimitMode"), expected_mode)
  let overlong_reason = @json.parse(
    "{\"available\":false,\"kind\":\"linux-bubblewrap\",\"reason\":\"" +
    String::make(129, 'r') +
    "\"}",
  )
  @test.assert_eq(
    schema_test_valid(root, sandbox_info_schema, overlong_reason, "sandboxInfo"),
    false,
  )
  let provider_schema = schema_test_field(
    schema_test_field(root, "$defs"),
    "provider",
  )
  let provider_properties = schema_test_field(provider_schema, "properties")
  let legacy_items = schema_test_field(
    schema_test_field(provider_properties, "imageModels"),
    "items",
  )
  let media_items = schema_test_field(
    schema_test_field(provider_properties, "mediaModels"),
    "items",
  )
  let long_id = String::make(129, 'i')
  let long_model = @json.parse(
    "{\"id\":\"" + long_id + "\"}",
  )
  @test.assert_eq(
    schema_test_valid(root, legacy_items, long_model, "imageModels[0]"),
    true,
  )
  @test.assert_eq(
    schema_test_valid(root, media_items, long_model, "mediaModels[0]"),
    false,
  )
  let generate_schema = schema_test_field(
    schema_test_field(root, "$defs"),
    "mediaGenerate",
  )
  let fractional = @json.parse(
    "{\"sessionId\":\"s1\",\"prompt\":\"p\",\"providerOptions\":{\"seed\":1.5}}",
  )
  let integral = @json.parse(
    "{\"sessionId\":\"s1\",\"prompt\":\"p\",\"providerOptions\":{\"seed\":7}}",
  )
  @test.assert_eq(
    schema_test_valid(root, generate_schema, fractional, "media/generate"),
    false,
  )
  @test.assert_eq(
    schema_test_valid(root, generate_schema, integral, "media/generate"),
    true,
  )
  let notification_schema = schema_test_field(
    schema_test_field(root, "$defs"),
    "notification",
  )
  let media_completed_schema = schema_test_field(
    schema_test_field(root, "$defs"),
    "mediaCompleted",
  )

  let workspace = @fs.tmpdir(prefix="moder-schema-media-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let session_root = @fs.tmpdir(prefix="moder-schema-media-")
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [workspace, session_root] {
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
  let frames : Array[Json] = []
  let adapter : @media.MediaProviderAdapter = {
    contract: {
      family: "schema-test",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: true,
      option_keys: ["seed"],
      constraints: [],
    },
    submit: async fn(
      context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      if context.request.prompt == "expire" {
        @media.MediaSubmitResult::Pending({
          provider_job_id: "expire_job",
          poll_after_ms: Some(0),
        })
      } else {
        let payload : @media.MediaArtifactPayload = {
          bytes: media_fake_png_bytes(),
          mime_type: None,
        }
        @media.MediaSubmitResult::Completed([payload])
      }
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      @media.MediaPollResult::Expired
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      @async.sleep(0)
      @media.MediaCancelResult::Accepted
    },
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    session_root,
    true,
    fn(frame) { frames.push(media_parse(frame)) },
  )
  let _ = media_run_line(server, media_init_request(1, workspace_norm))
  let _ = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"schema-img\",\"protocolFamily\":\"schema-test\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"provider\",\"artifactTypes\":[\"image/png\"],\"optionsSchema\":{\"seed\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":10}}}]}]}}",
  )
  server.register_media_provider_adapter(adapter)
  let _ = media_run_line(
    server,
    media_session_create_json(3, "sess_schema_media"),
  )
  let invalid_runtime = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_schema_media\",\"prompt\":\"invalid seed\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"schema-img\"},\"providerOptions\":{\"seed\":1.5}}}",
  )
  @test.assert_eq(media_test_error_code(invalid_runtime), -32602)
  let request_params = @json.parse(
    "{\"sessionId\":\"sess_schema_media\",\"prompt\":\"complete\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"schema-img\"},\"providerOptions\":{\"seed\":7}}",
  )
  @test.assert_eq(
    schema_test_valid(
      root,
      generate_schema,
      request_params,
      "media/generate",
    ),
    true,
  )
  let generated = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_schema_media\",\"prompt\":\"complete\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"schema-img\"},\"providerOptions\":{\"seed\":7}}}",
  )
  let accepted = media_test_field(generated, "result")
  let completed_id = media_test_string(accepted, "jobId")
  @test.assert_eq(
    schema_test_valid(
      root,
      schema_test_field(schema_test_field(root, "$defs"), "mediaAccepted"),
      accepted,
      "media/generate.result",
    ),
    true,
  )
  let completed_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected schema completed job")
  }
  server.complete_media_job(completed_job)
  let expired = media_run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_schema_media\",\"prompt\":\"expire\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"schema-img\"},\"providerOptions\":{\"seed\":7}}}",
  )
  let expired_id = media_test_string(
    media_test_field(expired, "result"),
    "jobId",
  )
  let expire_job = match server.take_pending_media() {
    Some(value) => value
    None => fail("expected schema expired job")
  }
  server.complete_media_job(expire_job)
  server.poll_media_jobs()
  let completed_frames = frames.filter(fn(frame) {
    schema_test_is_media_completed_for(frame, completed_id, expired_id)
  })
  @test.assert_eq(completed_frames.length() >= 2, true)
  let statuses : Array[String] = []
  for frame in completed_frames {
    let params = schema_test_notification_params(frame)
    statuses.push(media_test_string(params, "status"))
    @test.assert_eq(
      schema_test_valid(root, notification_schema, frame, "notification"),
      true,
    )
    @test.assert_eq(
      schema_test_valid(
        root,
        media_completed_schema,
        params,
        "media/completed.params",
      ),
      true,
    )
  }
  @test.assert_eq(statuses.contains("completed"), true)
  @test.assert_eq(statuses.contains("expired"), true)
  let status_result = media_test_field(
    media_run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"media/status\",\"params\":{\"jobId\":\"" +
      completed_id +
      "\"}}",
    ),
    "result",
  )
  @test.assert_eq(
    schema_test_valid(
      root,
      schema_test_field(schema_test_field(root, "$defs"), "mediaJob"),
      status_result,
      "media/status.result",
    ),
    true,
  )
}

async test "nonBlank schema matches runtime ascii trim boundaries" {
  let root = try @json.parse(@fs.read_text(schema_test_locate())) catch {
    _ => abort("could not parse mbp schema")
  }
  let non_blank = schema_test_field(schema_test_field(root, "$defs"), "nonBlank")
  @test.assert_eq(
    schema_test_field(non_blank, "pattern"),
    Json::string("[^\\t\\n\\r ]"),
  )
  for blank in ["", " ", "\t", "\n", "\r", "   ", "\t\n", " \t\r\n "] {
    @test.assert_eq(
      schema_test_valid(root, non_blank, Json::string(blank), "nonBlank"),
      false,
    )
  }
  for value in [
    "s1",
    " s1 ",
    "\u{000B}",
    "\u{000C}",
    "\u{0085}",
    "\u{00A0}",
    "\u{1680}",
    "\u{2000}",
    "\u{2001}",
    "\u{2002}",
    "\u{2003}",
    "\u{2004}",
    "\u{2005}",
    "\u{2006}",
    "\u{2007}",
    "\u{2008}",
    "\u{2009}",
    "\u{200A}",
    "\u{2028}",
    "\u{2029}",
    "\u{202F}",
    "\u{205F}",
    "\u{3000}",
    "\u{FEFF}",
    " \t\u{00A0}\r\n ",
  ] {
    @test.assert_eq(
      schema_test_valid(root, non_blank, Json::string(value), "nonBlank"),
      true,
    )
  }
}
