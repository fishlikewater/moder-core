fn invalid_params_response(
  id : Json,
  field : String,
  reason : String,
  message : String,
) -> Json {
  error_response(
    id,
    err_invalid_params,
    message,
    make_object([
      ("field", Json::string(field)),
      ("reason", Json::string(reason)),
    ]),
  )
}

fn session_not_found_response(id : Json, session_id : String) -> Json {
  error_response(
    id,
    err_session_not_found,
    "session_not_found: " + session_id,
    make_object([("sessionId", Json::string(session_id))]),
  )
}

fn model_config_invalid_response(
  id : Json,
  provider_id : String,
  model_id : String,
  message : String,
) -> Json {
  error_response(
    id,
    err_model_config_invalid,
    message,
    make_object([
      ("providerId", Json::string(provider_id)),
      ("modelId", Json::string(model_id)),
    ]),
  )
}

fn is_valid_mode(mode : String) -> Bool {
  mode == "plan" ||
  mode == "build" ||
  mode == "edit" ||
  mode == "yolo" ||
  mode == "guarded"
}

fn mode_invalid_response(id : Json) -> Json {
  invalid_params_response(
    id,
    "mode",
    "expected one of plan|build|edit|yolo|guarded",
    "invalid_params: mode must be one of plan|build|edit|yolo|guarded",
  )
}

fn parse_integer(value : Json) -> Int? {
  match value {
    Number(n, ..) =>
      if n == n.to_int64().to_double() {
        Some(n.to_int64().to_int())
      } else {
        None
      }
    _ => None
  }
}

fn parse_session_title_options(
  id : Json,
  params : Map[String, Json],
) -> (String, String, Bool, Json?) {
  let title = match params.get("title") {
    Some(String(value)) => value
    Some(_) =>
      return (
        "",
        "default",
        true,
        Some(
          invalid_params_response(
            id,
            "title",
            "expected string",
            "invalid_params: title must be a string",
          ),
        ),
      )
    None => "New session"
  }
  let title_generation_enabled = match params.get("titleGenerationEnabled") {
    Some(False) => false
    Some(True) => true
    Some(_) =>
      return (
        "",
        "default",
        true,
        Some(
          invalid_params_response(
            id,
            "titleGenerationEnabled",
            "expected boolean",
            "invalid_params: titleGenerationEnabled must be a boolean",
          ),
        ),
      )
    None => true
  }
  let title_source = if title.trim().is_empty() || title == "New session" {
    "default"
  } else {
    "custom"
  }
  (title, title_source, title_generation_enabled, None)
}

fn Server::model_error(
  self : Server,
  id : Json,
  provider_id : String,
  model_id : String,
) -> Json? {
  match self.providers.get(provider_id) {
    None =>
      if provider_id.is_empty() {
        Some(
          model_config_invalid_response(
            id,
            provider_id,
            model_id,
            "model_config_invalid: session has no configured model",
          ),
        )
      } else {
        Some(
          model_config_invalid_response(
            id,
            provider_id,
            model_id,
            "model_config_invalid: provider " + provider_id + " is not configured",
          ),
        )
      }
    Some(provider) =>
      match provider.find_model(model_id) {
        None =>
          Some(
            model_config_invalid_response(
              id,
              provider_id,
              model_id,
              "model_config_invalid: model " +
              model_id +
              " is not configured for provider " +
              provider_id,
            ),
          )
        Some(_) => None
      }
  }
}

fn read_session_id_param(
  params : Map[String, Json],
  id : Json,
) -> Json? {
  match params.get("sessionId") {
    Some(String(value)) =>
      if @session.is_safe_session_id(value) {
        None
      } else {
        Some(
          invalid_params_response(
            id,
            "sessionId",
            "invalid session id",
            "invalid_params: sessionId is invalid",
          ),
        )
      }
    _ =>
      Some(
        invalid_params_response(
          id,
          "sessionId",
          "expected non-empty string",
          "invalid_params: sessionId must be a string",
        ),
      )
  }
}

fn valid_media_protocol_family(value : String) -> Bool {
  if value.is_empty() || value.length() > 64 {
    return false
  }
  let mut first = true
  for ch in value.iter() {
    let code = ch.to_int()
    let is_lower = code >= 97 && code <= 122
    let is_digit = code >= 48 && code <= 57
    if first {
      if !(is_lower || is_digit) {
        return false
      }
      first = false
    } else if !(is_lower || is_digit || code == 45 || code == 46 ||
      code == 95) {
      return false
    }
  }
  true
}

fn valid_media_mime_type(value : String) -> Bool {
  if value.is_empty() || value.length() > 64 || !value.contains("/") {
    return false
  }
  let parts = value.split("/").collect()
  if parts.length() != 2 {
    return false
  }
  for part in parts {
    if part.is_empty() {
      return false
    }
    for ch in part.iter() {
      let code = ch.to_int()
      let allowed = (code >= 48 && code <= 57) ||
        (code >= 97 && code <= 122) ||
        code == 43 ||
        code == 45 ||
        code == 46
      if !allowed {
        return false
      }
    }
  }
  true
}

fn parse_media_model_id(fields : Map[String, Json], source : String) -> Result[String, String] {
  match fields.get("id") {
    Some(String(value)) if !value.trim().is_empty() &&
      value.char_length() <= 128 =>
      Ok(value.trim().to_owned())
    _ =>
      Err(source + " model id must be a non-empty string up to 128 characters")
  }
}

fn parse_media_model_kinds(
  fields : Map[String, Json],
  source : String,
) -> Result[Array[String], String] {
  match fields.get("kinds") {
    None => Ok(["image"])
    Some(Array(items)) if !items.is_empty() => {
      let kinds : Array[String] = []
      for item in items {
        let value = match item {
          String(value) => value.trim().to_owned()
          _ => return Err(source + " kinds entries must be strings")
        }
        let kind = match @media.MediaKind::parse(value) {
          Some(kind) => kind
          None =>
            return Err(
              source + " kinds entries must be image or video",
            )
        }
        let wire = kind.wire_name()
        if kinds.contains(wire) {
          return Err(source + " kinds must not contain duplicates")
        }
        kinds.push(wire)
      }
      Ok(kinds)
    }
    _ => Err(source + " kinds must be a non-empty array")
  }
}

fn parse_media_model_operations(
  fields : Map[String, Json],
  kinds : Array[String],
  source : String,
) -> Result[Array[String], String] {
  match fields.get("operations") {
    None => {
      let operations : Array[String] = []
      if kinds.contains("image") {
        operations.push("image_generation")
      }
      if kinds.contains("video") {
        operations.push("video_generation")
      }
      Ok(operations)
    }
    Some(Array(items)) if !items.is_empty() => {
      let operations : Array[String] = []
      for item in items {
        let value = match item {
          String(value) => value.trim().to_owned()
          _ => return Err(source + " operations entries must be strings")
        }
        let operation = match @media.MediaOperation::parse(value) {
          Some(operation) => operation
          None =>
            return Err(
              source +
              " operations entries must be image_generation, image_edit, image_variation, or video_generation",
            )
        }
        let wire = operation.wire_name()
        if operations.contains(wire) {
          return Err(source + " operations must not contain duplicates")
        }
        if !kinds.contains(operation.kind().wire_name()) {
          return Err(
            source + " operation " + wire + " requires a matching kind",
          )
        }
        operations.push(wire)
      }
      Ok(operations)
    }
    _ => Err(source + " operations must be a non-empty array")
  }
}

fn default_media_artifact_types(kinds : Array[String]) -> Array[String] {
  let result : Array[String] = []
  if kinds.contains("image") {
    for mime in @media.MediaKind::Image.default_artifact_types() {
      if !result.contains(mime) {
        result.push(mime)
      }
    }
  }
  if kinds.contains("video") {
    for mime in @media.MediaKind::Video.default_artifact_types() {
      if !result.contains(mime) {
        result.push(mime)
      }
    }
  }
  result
}

fn parse_media_model_artifact_types(
  fields : Map[String, Json],
  kinds : Array[String],
  source : String,
) -> Result[Array[String], String] {
  match fields.get("artifactTypes") {
    None => Ok(default_media_artifact_types(kinds))
    Some(Array(items)) if !items.is_empty() => {
      let types : Array[String] = []
      for item in items {
        let value = match item {
          String(value) => value.trim().to_owned()
          _ => return Err(source + " artifactTypes entries must be strings")
        }
        if !valid_media_mime_type(value) {
          return Err(source + " artifactTypes entries must be valid MIME types")
        }
        if types.contains(value) {
          return Err(source + " artifactTypes must not contain duplicates")
        }
        if value.has_prefix("image/") && !kinds.contains("image") {
          return Err(
            source + " image artifact type requires the image kind",
          )
        }
        if value.has_prefix("video/") && !kinds.contains("video") {
          return Err(
            source + " video artifact type requires the video kind",
          )
        }
        types.push(value)
      }
      Ok(types)
    }
    _ => Err(source + " artifactTypes must be a non-empty array")
  }
}

fn parse_optional_media_int(
  fields : Map[String, Json],
  key : String,
  minimum : Int,
  maximum : Int,
  source : String,
) -> Result[Int?, String] {
  match fields.get(key) {
    None => Ok(None)
    Some(Number(value, ..)) if value >= minimum.to_double() &&
      value <= maximum.to_double() &&
      value == value.to_int().to_double() => Ok(Some(value.to_int()))
    Some(_) =>
      Err(
        source + " " + key + " must be an integer between " +
        minimum.to_string() +
        " and " +
        maximum.to_string(),
      )
  }
}

fn parse_media_option_constraint(
  key : String,
  value : Json,
  source : String,
) -> Result[@model.MediaOptionConstraint, String] {
  let path = source + " providerOptions." + key
  if !valid_media_option_key(key) {
    return Err(
      source +
      " option keys must be ASCII identifiers of at most 32 characters",
    )
  }
  let fields = match value {
    Object(fields) => fields
    _ => return Err(path + " constraint must be an object")
  }
  let allowed : Array[String] = [
    "type",
    "required",
    "enum",
    "minimum",
    "maximum",
    "minLength",
    "maxLength",
    "description",
  ]
  for field, _ in fields {
    if !allowed.contains(field) {
      return Err(path + " has unknown field: " + field)
    }
  }
  let value_type = match fields.get("type") {
    Some(String(value)) if value == "string" || value == "integer" ||
      value == "boolean" =>
      value
    _ => return Err(path + " type must be string, integer, or boolean")
  }
  let required = match fields.get("required") {
    None => false
    Some(True) => true
    Some(False) => false
    Some(_) => return Err(path + " required must be a boolean")
  }
  let enum_values : Array[String] = match fields.get("enum") {
    None => []
    Some(Array(items)) if !items.is_empty() => {
      let values : Array[String] = []
      for item in items {
        let entry = match item {
          String(value) if !value.trim().is_empty() &&
            value.char_length() <= 256 => value.trim().to_owned()
          _ =>
            return Err(
              path + " enum entries must be non-empty strings up to 256 characters",
            )
        }
        if values.contains(entry) {
          return Err(path + " enum entries must be unique")
        }
        values.push(entry)
      }
      values
    }
    Some(_) => return Err(path + " enum must be a non-empty array of strings")
  }
  if value_type != "string" && !enum_values.is_empty() {
    return Err(path + " enum is only supported for string options")
  }
  let minimum = match parse_optional_media_int(
    fields,
    "minimum",
    -2147483648,
    2147483647,
    path,
  ) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let maximum = match parse_optional_media_int(
    fields,
    "maximum",
    -2147483648,
    2147483647,
    path,
  ) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  if value_type != "integer" && (minimum is Some(_) || maximum is Some(_)) {
    return Err(path + " minimum/maximum are only supported for integer options")
  }
  match (minimum, maximum) {
    (Some(low), Some(high)) if low > high =>
      return Err(path + " minimum must not exceed maximum")
    _ => ()
  }
  let min_length = match parse_optional_media_int(
    fields,
    "minLength",
    0,
    4096,
    path,
  ) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let max_length = match parse_optional_media_int(
    fields,
    "maxLength",
    0,
    4096,
    path,
  ) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  if value_type != "string" &&
    (min_length is Some(_) || max_length is Some(_)) {
    return Err(path + " minLength/maxLength are only supported for string options")
  }
  match (min_length, max_length) {
    (Some(low), Some(high)) if low > high =>
      return Err(path + " minLength must not exceed maxLength")
    _ => ()
  }
  let description = match fields.get("description") {
    None => None
    Some(String(value)) if value.char_length() <= 512 =>
      Some(value.trim().to_owned())
    Some(_) =>
      return Err(path + " description must be a string up to 512 characters")
  }
  Ok({
    key,
    value_type,
    required,
    enum_values,
    minimum,
    maximum,
    min_length,
    max_length,
    description,
  })
}

fn parse_media_model_options(
  fields : Map[String, Json],
  source : String,
) -> Result[Array[@model.MediaOptionConstraint], String] {
  match fields.get("optionsSchema") {
    None => Ok([])
    Some(Object(options)) if options.length() <= @media.max_provider_options => {
      let constraints : Array[@model.MediaOptionConstraint] = []
      for key, value in options {
        match parse_media_option_constraint(key, value, source) {
          Ok(constraint) => constraints.push(constraint)
          Err(reason) => return Err(reason)
        }
      }
      Ok(constraints)
    }
    Some(_) =>
      Err(
        source +
        " optionsSchema must be an object with at most " +
        @media.max_provider_options.to_string() +
        " options",
      )
  }
}

fn parse_media_models(
  kind : String,
  value : Json?,
) -> Result[Array[@model.MediaModelCapability], String] {
  let items = match value {
    None => return Ok([])
    Some(Array(items)) if !items.is_empty() => items
    _ => return Err("mediaModels must be a non-empty array")
  }
  let models : Array[@model.MediaModelCapability] = []
  let seen : Map[String, Bool] = Map([])
  let mut index = 0
  for item in items {
    let source = "mediaModels[" + index.to_string() + "]"
    let fields = match item {
      Object(fields) => fields
      _ => return Err(source + " must be an object")
    }
    let allowed : Array[String] = [
      "id",
      "protocolFamily",
      "kinds",
      "operations",
      "cancel",
      "artifactTypes",
      "optionsSchema",
    ]
    for field, _ in fields {
      if !allowed.contains(field) {
        return Err(source + " has unknown field: " + field)
      }
    }
    let model_id = match parse_media_model_id(fields, source) {
      Ok(value) => value
      Err(reason) => return Err(reason)
    }
    if seen.contains(model_id) {
      return Err("media model id must be unique per provider")
    }
    seen.set(model_id, true)
    let protocol_family = match fields.get("protocolFamily") {
      Some(String(value)) => {
        let trimmed = value.trim().to_owned()
        if !valid_media_protocol_family(trimmed) {
          return Err(
            source +
            " protocolFamily must be a lowercase identifier up to 64 characters",
          )
        }
        trimmed
      }
      None =>
        if kind == "openai-compatible" || kind == "openai-responses" {
          @model.media_protocol_family_openai_images
        } else {
          return Err(
            source + " protocolFamily is required for this provider kind",
          )
        }
      Some(_) => return Err(source + " protocolFamily must be a string")
    }
    let kinds = match parse_media_model_kinds(fields, source) {
      Ok(value) => value
      Err(reason) => return Err(reason)
    }
    let operations = match parse_media_model_operations(
      fields,
      kinds,
      source,
    ) {
      Ok(value) => value
      Err(reason) => return Err(reason)
    }
    let cancel_mode = match fields.get("cancel") {
      None => "core"
      Some(String(value)) if @model.is_valid_media_cancel_mode(value) => value
      Some(_) =>
        return Err(
          source + " cancel must be core, provider, or unsupported",
        )
    }
    let artifact_types = match parse_media_model_artifact_types(
      fields,
      kinds,
      source,
    ) {
      Ok(value) => value
      Err(reason) => return Err(reason)
    }
    let options_schema = match parse_media_model_options(fields, source) {
      Ok(value) => value
      Err(reason) => return Err(reason)
    }
    models.push({
      model_id,
      protocol_family,
      kinds,
      operations,
      cancel_mode,
      artifact_types,
      options_schema,
    })
    index = index + 1
  }
  Ok(models)
}

fn parse_image_models(
  kind : String,
  value : Json?,
) -> Result[Array[@model.MediaModelCapability], String] {
  let items = match value {
    None => return Ok([])
    Some(Array(items)) if !items.is_empty() => items
    _ => return Err("imageModels must be a non-empty array")
  }
  if kind != "openai-compatible" && kind != "openai-responses" {
    return Err("imageModels requires openai-compatible or openai-responses")
  }
  let models : Array[@model.MediaModelCapability] = []
  let seen : Map[String, Bool] = Map([])
  for item in items {
    let fields = match item {
      Object(fields) => fields
      _ => return Err("imageModels entries must be objects")
    }
    let name = match fields.get("id") {
      Some(String(name)) if !name.trim().is_empty() =>
        name.trim().to_owned()
      _ => return Err("image model id must be a non-empty string")
    }
    if seen.contains(name) {
      return Err("image model id must be unique per provider")
    }
    seen.set(name, true)
    models.push({
      model_id: name,
      protocol_family: @model.media_protocol_family_openai_images,
      kinds: ["image"],
      operations: ["image_generation"],
      cancel_mode: "core",
      artifact_types: @media.MediaKind::Image.default_artifact_types(),
      options_schema: [],
    })
  }
  Ok(models)
}

fn Server::handle_provider_set(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  let items : Array[Json] = match params.get("providers") {
    Some(Array(values)) => values
    _ =>
      return invalid_params_response(
        id,
        "providers",
        "expected array",
        "invalid_params: providers must be an array",
      )
  }
  let parsed : Map[String, @model.ProviderConfig] = Map([])
  let parsed_media_models : Map[String, Array[@model.MediaModelCapability]] = Map([])
  let ids : Array[String] = []
  for item in items {
    let obj = match item {
      Object(map) => map
      _ =>
        return invalid_params_response(
          id,
          "providers",
          "expected provider objects",
          "invalid_params: provider must be an object",
        )
    }
    let provider_id = match obj.get("id") {
      Some(String(value)) =>
        if value.is_empty() {
          return invalid_params_response(
            id,
            "providers",
            "provider id is required",
            "invalid_params: provider id is required",
          )
        } else {
          value
        }
      _ =>
        return invalid_params_response(
          id,
          "providers",
          "provider id is required",
          "invalid_params: provider id is required",
        )
    }
    let kind = match obj.get("kind") {
      Some(String(value)) => value
      _ => ""
    }
    if kind != "anthropic" &&
      kind != "openai-compatible" &&
      kind != "openai-responses" {
      return invalid_params_response(
        id,
        "providers",
        "expected anthropic|openai-compatible|openai-responses",
        "invalid_params: provider kind must be anthropic|openai-compatible|openai-responses",
      )
    }
    let image_models = match parse_image_models(kind, obj.get("imageModels")) {
      Ok(values) => values
      Err(reason) =>
        return invalid_params_response(id, "providers", reason, "invalid_params: " + reason)
    }
    let media_models = match parse_media_models(kind, obj.get("mediaModels")) {
      Ok(values) => values
      Err(reason) =>
        return invalid_params_response(id, "providers", reason, "invalid_params: " + reason)
    }
    let combined_media_models : Array[@model.MediaModelCapability] = []
    for model in image_models {
      combined_media_models.push(model)
    }
    for model in media_models {
      let mut duplicate = false
      for existing in combined_media_models {
        if existing.model_id == model.model_id {
          duplicate = true
        }
      }
      if duplicate {
        return invalid_params_response(
          id,
          "providers",
          "media model id must be unique per provider",
          "invalid_params: media model id must be unique per provider",
        )
      }
      combined_media_models.push(model)
    }
    let base_url = match obj.get("baseUrl") {
      Some(String(value)) =>
        if value.is_empty() {
          return invalid_params_response(
            id,
            "providers",
            "baseUrl is required",
            "invalid_params: provider baseUrl is required",
          )
        } else {
          value
        }
      _ =>
        return invalid_params_response(
          id,
          "providers",
          "baseUrl is required",
          "invalid_params: provider baseUrl is required",
        )
    }
    let api_key = match obj.get("apiKey") {
      Some(String(value)) => value
      None => ""
      _ =>
        return invalid_params_response(
          id,
          "providers",
          "apiKey must be a string",
          "invalid_params: provider apiKey must be a string",
        )
    }
    let models : Array[@model.ProviderModel] = []
    match obj.get("models") {
      Some(Array(model_items)) => {
        for model_item in model_items {
          let model_obj = match model_item {
            Object(map) => map
            _ =>
              return invalid_params_response(
                id,
                "providers",
                "models must be objects",
                "invalid_params: provider model must be an object",
              )
          }
          let model_id = match model_obj.get("id") {
            Some(String(value)) =>
              if value.is_empty() {
                return invalid_params_response(
                  id,
                  "providers",
                  "model id is required",
                  "invalid_params: model id is required",
                )
              } else {
                value
              }
            _ =>
              return invalid_params_response(
                id,
                "providers",
                "model id is required",
                "invalid_params: model id is required",
              )
          }
          let context_window = match model_obj.get("contextWindow") {
            Some(value) =>
              match parse_integer(value) {
                Some(number) => number
                None =>
                  return invalid_params_response(
                    id,
                    "providers",
                    "contextWindow must be an integer",
                    "invalid_params: model contextWindow must be an integer",
                  )
              }
            None => 0
          }
          let max_output = match model_obj.get("maxOutput") {
            Some(value) =>
              match parse_integer(value) {
                Some(number) => number
                None =>
                  return invalid_params_response(
                    id,
                    "providers",
                    "maxOutput must be an integer",
                    "invalid_params: model maxOutput must be an integer",
                  )
              }
            None => 0
          }
          let capabilities : Array[String] = match model_obj.get("capabilities") {
            Some(Array(items)) => {
              let values : Array[String] = []
              for item in items {
                match item {
                  String(value) if !value.trim().is_empty() => values.push(value.trim().to_owned())
                  _ => ()
                }
              }
              values
            }
            _ => []
          }
          models.push({
            id: model_id,
            context_window: context_window,
            max_output: max_output,
            capabilities: capabilities,
          })
        }
      }
      None =>
        return invalid_params_response(
          id,
          "providers",
          "models must be an array",
          "invalid_params: provider models must be an array",
        )
      _ =>
        return invalid_params_response(
          id,
          "providers",
          "models must be an array",
          "invalid_params: provider models must be an array",
        )
    }
    let headers : Map[String, String] = Map([])
    match obj.get("headers") {
      Some(Object(header_obj)) => {
        for key, value in header_obj {
          match value {
            String(text) => headers.set(key, text)
            _ =>
              return invalid_params_response(
                id,
                "providers",
                "header values must be strings",
                "invalid_params: provider headers values must be strings",
              )
          }
        }
      }
      Some(_) =>
        return invalid_params_response(
          id,
          "providers",
          "headers must be an object",
          "invalid_params: provider headers must be an object",
        )
      None => ()
    }
    parsed.set(provider_id, {
      id: provider_id,
      kind: kind,
      base_url: base_url,
      api_key: api_key,
      models: models,
      headers: headers,
    })
    if !combined_media_models.is_empty() {
      parsed_media_models.set(provider_id, combined_media_models)
    }
    ids.push(provider_id)
  }
  self.providers = parsed
  self.media_models = parsed_media_models
  let provider_ids : Array[Json] = []
  for provider_id in ids {
    provider_ids.push(Json::string(provider_id))
  }
  success_response(
    id,
    make_object([
      ("applied", Json::boolean(true)),
      ("providers", Json::array(provider_ids)),
    ]),
  )
}

fn Server::default_model(self : Server) -> (String, String) {
  let mut provider_id = ""
  let mut model_id = ""
  let mut found = false
  for _key, provider in self.providers {
    if !found && provider.models.length() > 0 {
      provider_id = provider.id
      model_id = provider.models[0].id
      found = true
    }
  }
  (provider_id, model_id)
}

fn read_tool_policy_array(
  id : Json,
  policy : Map[String, Json],
  field : String,
) -> (Array[String], Json?) {
  match policy.get(field) {
    Some(value) =>
      match @session.parse_json_string_array(value) {
        Some(items) => {
          for item in items {
            if item.trim().is_empty() {
              return (
                [],
                Some(
                  invalid_params_response(
                    id,
                    "toolPolicy." + field,
                    "expected non-empty strings",
                    "invalid_params: toolPolicy." + field + " entries must be non-empty strings",
                  ),
                ),
              )
            }
          }
          (items, None)
        }
        None =>
          (
            [],
            Some(
              invalid_params_response(
                id,
                "toolPolicy." + field,
                "expected string array",
                "invalid_params: toolPolicy." + field + " must be an array of strings",
              ),
            ),
          )
      }
    None => ([], None)
  }
}

fn intersect_tool_sources(
  left : Array[String]?,
  right : Array[String]?,
) -> Array[String]? {
  match (left, right) {
    (None, None) => None
    (Some(values), None) | (None, Some(values)) => Some(values.copy())
    (Some(left_values), Some(right_values)) => {
      let result : Array[String] = []
      for source in left_values {
        if right_values.contains(source) {
          result.push(source)
        }
      }
      Some(result)
    }
  }
}

fn intersect_tool_names(
  parent : Array[String],
  requested : Array[String],
) -> (Array[String], Bool) {
  if parent.length() == 0 {
    return (requested.copy(), false)
  }
  if requested.length() == 0 {
    return (parent.copy(), false)
  }
  let result : Array[String] = []
  for name in parent {
    if requested.contains(name) && !result.contains(name) {
      result.push(name)
    }
  }
  (result, result.length() == 0)
}

fn union_tool_names(left : Array[String], right : Array[String]) -> Array[String] {
  let result = left.copy()
  for name in right {
    if !result.contains(name) {
      result.push(name)
    }
  }
  result
}

async fn Server::handle_session_create(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  let workspace_id = match params.get("workspaceId") {
    Some(String(value)) =>
      if value.is_empty() {
        return invalid_params_response(
          id,
          "workspaceId",
          "expected non-empty string",
          "invalid_params: workspaceId must be a string",
        )
      } else {
        value
      }
    _ =>
      return invalid_params_response(
        id,
        "workspaceId",
        "expected non-empty string",
        "invalid_params: workspaceId must be a string",
      )
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) =>
      if @session.is_safe_session_id(value) {
        value
      } else {
        return invalid_params_response(
          id,
          "sessionId",
          "invalid session id",
          "invalid_params: sessionId is invalid",
        )
      }
    Some(_) =>
      return invalid_params_response(
        id,
        "sessionId",
        "expected string",
        "invalid_params: sessionId must be a string",
      )
    None => self.next_id("sess")
  }
  let (title, title_source, parsed_title_generation, title_error) = parse_session_title_options(
    id,
    params,
  )
  match title_error {
    Some(response) => return response
    None => ()
  }
  let mode = match params.get("mode") {
    Some(String(value)) =>
      if is_valid_mode(value) {
        value
      } else {
        return mode_invalid_response(id)
      }
    Some(_) => return mode_invalid_response(id)
    None => self.workspace_default_mode()
  }
  let kind = match params.get("kind") {
    Some(String(value)) =>
      if value == "root" || value == "subagent" || value == "background" {
        value
      } else {
        return invalid_params_response(
          id,
          "kind",
          "expected one of root|subagent|background",
          "invalid_params: kind must be one of root|subagent|background",
        )
      }
    Some(_) =>
      return invalid_params_response(
        id,
        "kind",
        "expected one of root|subagent|background",
        "invalid_params: kind must be one of root|subagent|background",
      )
    None => "root"
  }
  let run_limits = match params.get("limits") {
    None => @session.RunLimits::empty()
    Some(value) => match @session.RunLimits::parse(value, true) {
      Ok(limits) => limits
      Err(field) => return invalid_params_response(id, field, "expected a supported positive integer limit", "invalid_params: " + field)
    }
  }
  let max_steps = match params.get("limits") {
    None => 64
    Some(Object(limits)) =>
      match limits.get("maxSteps") {
        None => 64
        Some(value) =>
          match parse_integer(value) {
            Some(number) if number >= 1 && number <= 256 => number
            _ => return invalid_params_response(
              id,
              "limits.maxSteps",
              "expected integer from 1 to 256",
              "invalid_params: limits.maxSteps must be an integer from 1 to 256",
            )
          }
      }
    Some(_) => return invalid_params_response(
      id,
      "limits",
      "expected object",
      "invalid_params: limits must be an object",
    )
  }
  let parent_session_id : String? = match params.get("parentSessionId") {
    Some(String(value)) =>
      if value.is_empty() {
        None
      } else {
        Some(value)
      }
    Some(Null) => None
    Some(_) =>
      return invalid_params_response(
        id,
        "parentSessionId",
        "expected string",
        "invalid_params: parentSessionId must be a string",
      )
    None => None
  }
  let mut tool_allowlist : Array[String] = []
  let mut tool_denylist : Array[String] = []
  if kind != "root" || self.is_custom_agent() {
    match params.get("toolPolicy") {
      Some(Object(policy)) => {
        match read_tool_policy_array(id, policy, "allowlist") {
          (items, None) => tool_allowlist = items
          (_, Some(response)) => return response
        }
        match read_tool_policy_array(id, policy, "denylist") {
          (items, None) => tool_denylist = items
          (_, Some(response)) => return response
        }
      }
      Some(_) =>
        return invalid_params_response(
          id,
          "toolPolicy",
          "expected object",
          "invalid_params: toolPolicy must be an object",
        )
      None => ()
    }
  }
  let (provider_id, model_id) = match params.get("model") {
    Some(Object(model)) => {
      let provider_id = match model.get("providerId") {
        Some(String(value)) if !value.is_empty() => value
        _ =>
          return invalid_params_response(
            id,
            "model",
            "expected providerId and modelId",
            "invalid_params: model.providerId must be a string",
          )
      }
      let model_id = match model.get("modelId") {
        Some(String(value)) if !value.is_empty() => value
        _ =>
          return invalid_params_response(
            id,
            "model",
            "expected providerId and modelId",
            "invalid_params: model.modelId must be a string",
          )
      }
      (provider_id, model_id)
    }
    Some(_) =>
      return invalid_params_response(
        id,
        "model",
        "expected object",
        "invalid_params: model must be an object",
      )
    None => self.default_model()
  }
  match self.model_error(id, provider_id, model_id) {
    Some(response) => return response
    None => ()
  }
  self.store.ensure_loaded()
  if self.store.exists(session_id) {
    return invalid_params_response(
      id,
      "sessionId",
      "already exists",
      "invalid_params: sessionId already exists",
    )
  }
  let mut tool_sources : Array[String]? = match self.agent_profile {
    Some(profile) => Some(profile.tool_sources.copy())
    None => None
  }
  if self.is_custom_agent() {
    match parent_session_id {
      Some(parent_id) =>
        match self.store.get_meta(parent_id) {
          Some(parent) => {
            tool_sources = intersect_tool_sources(
              parent.tool_sources,
              tool_sources,
            )
            let child_allowlist = tool_allowlist
            let child_denylist = tool_denylist
            let (effective_allowlist, no_allowed_names) = intersect_tool_names(
              parent.tool_allowlist,
              child_allowlist,
            )
            tool_allowlist = effective_allowlist
            tool_denylist = union_tool_names(
              parent.tool_denylist,
              child_denylist,
            )
            if no_allowed_names {
              tool_sources = Some([])
            }
          }
          None => return session_not_found_response(id, parent_id)
        }
      None => ()
    }
  }
  let now = @env.now()
  let title_generation_enabled = parsed_title_generation &&
    kind == "root" &&
    (match parent_session_id {
      None => true
      Some(_) => false
    })
  let meta : @session.SessionMeta = {
    session_id: session_id,
    workspace_id: workspace_id,
    title: title,
    title_source: title_source,
    title_generation_enabled: title_generation_enabled,
    status: "idle",
    mode: mode,
    provider_id: provider_id,
    model_id: model_id,
    parent_session_id: parent_session_id,
    kind: kind,
    created_at: now,
    updated_at: now,
    last_seq: 0,
    last_durable_seq: Some(0),
    max_steps: max_steps,
    run_limits: run_limits,
    run_budget: @session.RunBudget::empty(),
    goal: None,
    tool_allowlist: tool_allowlist,
    tool_denylist: tool_denylist,
    tool_sources: tool_sources,
  }
  let created = self.store.create(meta)
  if !created {
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to create session",
      make_object([("component", Json::string("session"))]),
    )
  }
  let _ = self.set_max_turn_steps(session_id, max_steps)
  let _ = self.register_new_generation(session_id)
  let _ = self.run_session_start_hook(session_id, fn() { false })
  success_response(id, make_object([("session", meta.to_json())]))
}

async fn Server::handle_session_load(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  match self.store.load(session_id) {
    None => session_not_found_response(id, session_id)
    Some(replay) => {
      let info : Array[(String, Json)] = [
        ("lastSeq", json_int(replay.last_seq)),
        ("lastDurableSeq", json_int(replay.last_durable_seq)),
        ("status", Json::string(replay.status)),
        ("historyRevision", json_int(self.store.history_revision(session_id))),
      ]
      if self.store.rewritten_from_seq(session_id) is Some(seq) {
        info.push(("rewrittenFromSeq", json_int(seq)))
      }
      if replay.recovery is Some(recovery) { info.push(("recovery", recovery)) }
      success_response(
        id,
        make_object([
          ("session", replay.meta.to_json()),
          ("replay", make_object(info)),
        ]),
      )
    }
  }
}

async fn Server::handle_session_list(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  let workspace_id : String? = match params.get("workspaceId") {
    Some(String(value)) => Some(value)
    Some(_) =>
      return invalid_params_response(
        id,
        "workspaceId",
        "expected string",
        "invalid_params: workspaceId must be a string",
      )
    None => None
  }
  let limit = match params.get("limit") {
    Some(value) =>
      match parse_integer(value) {
        Some(number) =>
          if number < 1 {
            return invalid_params_response(
              id,
              "limit",
              "expected positive integer",
              "invalid_params: limit must be a positive integer",
            )
          } else if number > 200 {
            200
          } else {
            number
          }
        None =>
          return invalid_params_response(
            id,
            "limit",
            "expected integer",
            "invalid_params: limit must be an integer",
          )
      }
    None => 50
  }
  let metas = self.store.list(workspace_id, limit)
  let items : Array[Json] = []
  for meta in metas {
    items.push(meta.to_json())
  }
  success_response(id, make_object([("sessions", Json::array(items))]))
}

async fn Server::handle_session_get(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  match self.store.load(session_id) {
    None => session_not_found_response(id, session_id)
    Some(replay) => {
      let usage = @session.usage_from_events(replay.events)
      let result_map : Map[String, Json] = Map([
        ("session", replay.meta.to_json()),
        ("usage", usage.to_json()),
        ("historyRevision", json_int(self.store.history_revision(session_id))),
      ])
      if self.store.rewritten_from_seq(session_id) is Some(seq) {
        result_map.set("rewrittenFromSeq", json_int(seq))
      }
      match self.store.latest_context(session_id) {
        Some(context) => result_map.set("context", context)
        None => ()
      }
      match replay.meta.goal {
        Some(goal) => result_map.set("goal", replay.meta.goal_json(goal))
        None => ()
      }
      success_response(id, Json::object(result_map))
    }
  }
}

async fn Server::handle_session_fork(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  let replay = match self.store.load(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let from_seq = match params.get("fromSeq") {
    Some(value) =>
      match parse_integer(value) {
        Some(number) =>
          if number < 0 || number > replay.last_seq {
            return invalid_params_response(
              id,
              "fromSeq",
              "expected integer within 0..lastSeq",
              "invalid_params: fromSeq is out of range",
            )
          } else {
            number
          }
        None =>
          return invalid_params_response(
            id,
            "fromSeq",
            "expected integer",
            "invalid_params: fromSeq must be an integer",
          )
      }
    None => replay.last_durable_seq
  }
  let (title, fork_title_source) = match params.get("title") {
    Some(String(value)) => (value, "custom")
    Some(_) =>
      return invalid_params_response(
        id,
        "title",
        "expected string",
        "invalid_params: title must be a string",
      )
    None => (replay.meta.title + " (fork)", "generated")
  }
  let new_session_id = self.next_id("sess")
  let now = @env.now()
  let new_meta : @session.SessionMeta = {
    session_id: new_session_id,
    workspace_id: replay.meta.workspace_id,
    title: title,
    title_source: fork_title_source,
    title_generation_enabled: false,
    status: "idle",
    mode: replay.meta.mode,
    provider_id: replay.meta.provider_id,
    model_id: replay.meta.model_id,
    parent_session_id: None,
    kind: "root",
    created_at: now,
    updated_at: now,
    last_seq: 0,
    last_durable_seq: Some(0),
    max_steps: replay.meta.max_steps,
    run_limits: replay.meta.run_limits,
    run_budget: @session.RunBudget::empty(),
    goal: None,
    tool_allowlist: if self.is_custom_agent() {
      replay.meta.tool_allowlist.copy()
    } else {
      []
    },
    tool_denylist: if self.is_custom_agent() {
      replay.meta.tool_denylist.copy()
    } else {
      []
    },
    tool_sources: if self.is_custom_agent() {
      copy_tool_sources(replay.meta.tool_sources)
    } else {
      None
    },
  }
  let copied : Array[@session.SessionEvent] = []
  for event in replay.events {
    if event.seq <= from_seq {
      copied.push(event)
    }
  }
  let created = self.store.fork(new_meta, copied)
  if !created {
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to fork session",
      make_object([("component", Json::string("session"))]),
    )
  }
  let _ = self.register_new_generation(new_session_id)
  let session_json = match self.store.get_meta(new_session_id) {
    Some(meta) => meta.to_json()
    None => new_meta.to_json()
  }
  success_response(
    id,
    make_object([
      ("session", session_json),
      ("forkedFromSeq", json_int(from_seq)),
    ]),
  )
}

fn durable_page(
  replay : @session.ReplayResult, from_seq : Int, limit : Int, revision : Int,
  rewritten_from : Int?, requested_revision : Int?,
) -> Json {
  let stale = requested_revision is Some(previous) && previous != revision
  let events = replay.events
  let mut low = 0
  let mut high = events.length()
  while low < high {
    let mid = low + (high - low) / 2
    if events[mid].seq < from_seq {
      low = mid + 1
    } else {
      high = mid
    }
  }
  let items : Array[Json] = []
  let mut next_seq = replay.last_durable_seq + 1
  while !stale && low < events.length() && items.length() < limit {
    items.push(events[low].to_json())
    next_seq = events[low].seq + 1
    low += 1
  }
  let fields : Array[(String, Json)] = [
    ("events", Json::array(items)),
    ("nextSeq", json_int(if stale { 1 } else { next_seq })),
    ("lastSeq", json_int(replay.last_seq)),
    ("lastDurableSeq", json_int(replay.last_durable_seq)),
    ("historyRevision", json_int(revision)),
    ("hasMore", Json::boolean(!stale && low < events.length())),
    ("resyncRequired", Json::boolean(stale || from_seq > replay.last_seq + 1)),
  ]
  if rewritten_from is Some(seq) { fields.push(("rewrittenFromSeq", json_int(seq))) }
  make_object(fields)
}

async fn Server::handle_session_events(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  let requested_revision = match params.get("historyRevision") {
    None => None
    Some(value) =>
      match parse_integer(value) {
        Some(number) if number >= 0 => Some(number)
        _ => return invalid_params_response(
          id, "historyRevision", "expected non-negative integer",
          "invalid_params: historyRevision must be a non-negative integer",
        )
      }
  }
  let from_seq = match params.get("fromSeq") {
    Some(value) =>
      match parse_integer(value) {
        Some(number) =>
          if number < 1 {
            return invalid_params_response(
              id,
              "fromSeq",
              "expected positive integer",
              "invalid_params: fromSeq must be a positive integer",
            )
          } else {
            number
          }
        None =>
          return invalid_params_response(
            id,
            "fromSeq",
            "expected integer",
            "invalid_params: fromSeq must be an integer",
          )
      }
    None => 1
  }
  let limit = match params.get("limit") {
    Some(value) =>
      match parse_integer(value) {
        Some(number) =>
          if number < 1 {
            return invalid_params_response(
              id,
              "limit",
              "expected positive integer",
              "invalid_params: limit must be a positive integer",
            )
          } else if number > 2000 {
            2000
          } else {
            number
          }
        None =>
          return invalid_params_response(
            id,
            "limit",
            "expected integer",
            "invalid_params: limit must be an integer",
          )
      }
    None => 500
  }
  match self.store.load(session_id) {
    None => session_not_found_response(id, session_id)
    Some(replay) => success_response(id, durable_page(
      replay, from_seq, limit, self.store.history_revision(session_id),
      self.store.rewritten_from_seq(session_id), requested_revision,
    ))
  }
}

async fn Server::queue_session_updated(
  self : Server,
  session_id : String,
) -> Unit {
  match self.store.append_session_updated(session_id) {
    Some(event) => self.queue_pending_notification(event)
    None => ()
  }
}

async fn Server::handle_session_delete(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  match self.cancel_background_jobs_for_session_outcome(
    session_id,
    "session_deleted",
  ) {
    JobCancelPersistFailed =>
      return error_response(
        id,
        err_internal_error,
        "internal_error: failed to persist background job cancellation",
        make_object([
          ("component", Json::string("session")),
          ("sessionId", Json::string(session_id)),
        ]),
      )
    _ => ()
  }
  self.cancel_media_jobs_for_session(session_id)
  let _ = self.run_lifecycle_hook(
    session_id,
    self.session_generation(session_id),
    "SessionEnd",
    None,
    Some("session deleted"),
    None,
    fn() { false },
  )
  match self.active_turns.get(session_id) {
    Some(active) => {
      active.cancelled = true
      self.cancel_reverse_for_turn(session_id, active.turn_id, "session_deleted")
      self.active_turns.remove(session_id)
    }
    None => ()
  }
  self.invalidate_generation(session_id)
  self.hook_contexts.remove(session_id)
  let deleted = self.store.delete(session_id)
  if !deleted {
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to delete session",
      make_object([("component", Json::string("session"))]),
    )
  }
  self.cleanup_media_session(session_id)
  success_response(id, make_object([("deleted", Json::boolean(true))]))
}

async fn Server::handle_session_set_mode(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let mode = match params.get("mode") {
    Some(String(value)) =>
      if is_valid_mode(value) {
        value
      } else {
        return mode_invalid_response(id)
      }
    _ => return mode_invalid_response(id)
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  meta.mode = mode
  self.queue_session_updated(session_id)
  success_response(id, make_object([("mode", Json::string(mode))]))
}

async fn Server::handle_session_set_model(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let provider_id = match params.get("providerId") {
    Some(String(value)) if !value.is_empty() => value
    _ =>
      return invalid_params_response(
        id,
        "providerId",
        "expected non-empty string",
        "invalid_params: providerId must be a string",
      )
  }
  let model_id = match params.get("modelId") {
    Some(String(value)) if !value.is_empty() => value
    _ =>
      return invalid_params_response(
        id,
        "modelId",
        "expected non-empty string",
        "invalid_params: modelId must be a string",
      )
  }
  match self.model_error(id, provider_id, model_id) {
    Some(response) => return response
    None => ()
  }
  meta.provider_id = provider_id
  meta.model_id = model_id
  self.queue_session_updated(session_id)
  success_response(
    id,
    make_object([
      (
        "model",
        make_object([
          ("providerId", Json::string(provider_id)),
          ("modelId", Json::string(model_id)),
        ]),
      ),
    ]),
  )
}

async fn Server::handle_session_set_title(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  let title = match params.get("title") {
    Some(String(value)) => {
      let trimmed = value.trim().to_owned()
      if trimmed.is_empty() {
        return invalid_params_response(
          id,
          "title",
          "expected non-empty string",
          "invalid_params: title must be a non-empty string",
        )
      }
      trimmed
    }
    _ =>
      return invalid_params_response(
        id,
        "title",
        "expected non-empty string",
        "invalid_params: title must be a non-empty string",
      )
  }
  self.store.ensure_loaded()
  match self.store.get_meta(session_id) {
    Some(meta) => {
      meta.title = title
      meta.title_source = "custom"
      self.queue_session_updated(session_id)
      success_response(
        id,
        make_object([
          ("title", Json::string(title)),
          ("titleSource", Json::string("custom")),
        ]),
      )
    }
    None => session_not_found_response(id, session_id)
  }
}

async fn Server::dispatch_session(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json? {
  if method_name == "session/create" {
    return Some(self.handle_session_create(id, params))
  }
  if method_name == "session/load" {
    return Some(self.handle_session_load(id, params))
  }
  if method_name == "session/list" {
    return Some(self.handle_session_list(id, params))
  }
  if method_name == "session/get" {
    return Some(self.handle_session_get(id, params))
  }
  if method_name == "session/events" {
    return Some(self.handle_session_events(id, params))
  }
  if method_name == "session/delete" {
    return Some(self.handle_session_delete(id, params))
  }
  if method_name == "session/setMode" {
    return Some(self.handle_session_set_mode(id, params))
  }
  if method_name == "session/setModel" {
    return Some(self.handle_session_set_model(id, params))
  }
  if method_name == "session/setTitle" {
    return Some(self.handle_session_set_title(id, params))
  }
  None
}
