pub fn provider_usage_to_session_usage(
  usage : @model.ProviderUsage,
) -> @session.Usage {
  {
    input_tokens: usage.input_tokens,
    output_tokens: usage.output_tokens,
    cache_read_tokens: usage.cache_read_tokens,
    cache_write_tokens: usage.cache_write_tokens,
  }
}

pub fn turn_usage_payload(
  server : @protocol.Server,
  session_id : String,
  turn_id : String,
  turn_usage : @session.Usage,
  usage_complete : Bool,
  current_context : @context.ContextBudget?,
  provider_telemetry : Array[Json],
) -> Json? {
  if turn_usage.total() <= 0 && usage_complete {
    return None
  }
  let session_usage = server.session_usage(session_id).add(turn_usage)
  let entries : Array[(String, Json)] = [
    ("turnId", Json::string(turn_id)),
    ("usage", session_usage.to_json()),
    ("turnUsage", turn_usage.to_json()),
    ("usageComplete", Json::boolean(usage_complete)),
  ]
  match current_context {
    Some(context) => entries.push(("context", context.to_json()))
    None => ()
  }
  entries.push(("providerTelemetry", Json::array(provider_telemetry)))
  let payload : Map[String, Json] = Map([])
  for entry in entries { payload.set(entry.0, entry.1) }
  Some(Json::object(payload))
}
