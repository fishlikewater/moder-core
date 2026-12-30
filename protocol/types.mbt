pub let protocol_version : String = "mbp/1"

pub let frame_limit_bytes : Int = 8388608

pub let err_parse_error : Int32 = -32700

pub let err_invalid_request : Int32 = -32600

pub let err_method_not_found : Int32 = -32601

pub let err_invalid_params : Int32 = -32602

pub let err_internal_error : Int32 = -32603

pub let err_not_initialized : Int32 = -32000

pub let err_session_not_found : Int32 = -32001

pub let err_turn_conflict : Int32 = -32002

pub let err_cancelled : Int32 = -32003

pub let err_permission_denied : Int32 = -32004

pub let err_provider_error : Int32 = -32005

pub let err_model_config_invalid : Int32 = -32006

pub let err_tool_failed : Int32 = -32007

pub let err_unsupported_capability : Int32 = -32008

pub let err_payload_too_large : Int32 = -32009

pub let err_busy : Int32 = -32010

pub let err_hook_blocked : Int32 = -32011

pub let err_unsupported_protocol_version : Int32 = -32012

pub let err_media_job_not_found : Int32 = -32013

pub let err_job_not_found : Int32 = -32014

pub type FrameSink = async (String) -> Unit

fn make_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

pub fn json_uint(value : UInt64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

pub fn json_int(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

fn completion_details(stop_reason : String, provider_reason : String?) -> Json {
  let mut reason = stop_reason
  let fields : Map[String, Json] = Map([])
  if provider_reason is Some(code) && @model.completion_reason(code) is Some(normalized) &&
    ((stop_reason == "error" && normalized != "end_turn" && normalized != "tool_call") ||
    (stop_reason == "end_turn" && normalized == "end_turn")) {
    reason = normalized
    fields.set("providerReason", Json::string(code))
  }
  fields.set("reason", Json::string(reason))
  fields.set("partial", Json::boolean(false))
  fields.set("canContinue", Json::boolean(reason == "length" || reason == "stream_interrupted" ||
    (reason == "incomplete" && provider_reason != Some("incomplete_tool_call"))))
  Json::object(fields)
}

pub fn provider_error_data(failure : @model.ProviderFailure) -> Map[String, Json] {
  let data : Map[String, Json] = Map([
    ("status", json_int(failure.status)),
    ("category", Json::string(failure.category)),
    ("retryable", Json::boolean(failure.retryable)),
  ])
  if failure.provider_code is Some(code) {
    data.set("providerCode", Json::string(code))
  }
  data
}

pub fn success_response(id : Json, result : Json) -> Json {
  make_object([
    ("jsonrpc", Json::string("2.0")),
    ("id", id),
    ("result", result),
  ])
}

pub fn error_response(id : Json, code : Int32, message : String, data : Json) -> Json {
  make_object([
    ("jsonrpc", Json::string("2.0")),
    ("id", id),
    (
      "error",
      make_object([
        ("code", Json::number(code.to_double())),
        ("message", Json::string(message)),
        ("data", data),
      ]),
    ),
  ])
}
