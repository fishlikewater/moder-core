pub(all) struct ToolContext {
  session_id : String
  turn_id : String
  call_id : String
  workspace_root : String
  session_dir : String
  skills_dirs : Array[String]
  execution_policy : @permissions.ExecutionPolicy
}

pub(all) struct ToolDefinition {
  name : String
  description : String
  input_schema : Json
  source : String
  category : String
}

pub(all) struct ToolResult {
  ok : Bool
  output : String
  error_code : String?
  error_message : String?
  artifact_path : String?
  truncated : Bool
}

pub(all) struct TruncatedOutput {
  text : String
  artifact_path : String?
  truncated : Bool
}

pub fn ToolResult::success(output : String) -> ToolResult {
  {
    ok: true,
    output: output,
    error_code: None,
    error_message: None,
    artifact_path: None,
    truncated: false,
  }
}

pub fn ToolResult::failure(code : String, message : String) -> ToolResult {
  {
    ok: false,
    output: "",
    error_code: Some(code),
    error_message: Some(message),
    artifact_path: None,
    truncated: false,
  }
}

pub fn json_string_field(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

pub fn json_int_field(obj : Map[String, Json], key : String) -> Int? {
  match obj.get(key) {
    Some(Number(value, ..)) => Some(value.to_int())
    _ => None
  }
}

pub fn json_bool_field(obj : Map[String, Json], key : String) -> Bool? {
  match obj.get(key) {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
}

pub fn make_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}
