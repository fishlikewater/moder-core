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

pub(all) struct TurnUsageReport {
  turn_usage : @session.Usage
  usage_complete : Bool
  current_context : @context.ContextBudget?
  provider_telemetry : Array[Json]
  prompt_plan : Json?
}

pub fn turn_usage_payload(
  server : @protocol.Server,
  session_id : String,
  turn_id : String,
  report : TurnUsageReport,
) -> Json? {
  let turn_usage = report.turn_usage
  let usage_complete = report.usage_complete
  if turn_usage.total() <= 0 && usage_complete && report.prompt_plan is None {
    return None
  }
  let session_usage = server.session_usage(session_id).add(turn_usage)
  let entries : Array[(String, Json)] = [
    ("turnId", Json::string(turn_id)),
    ("usage", session_usage.to_json()),
    ("turnUsage", turn_usage.to_json()),
    ("usageComplete", Json::boolean(usage_complete)),
  ]
  match report.current_context {
    Some(context) => entries.push(("context", context.to_json()))
    None => ()
  }
  match report.prompt_plan {
    Some(prompt_plan) => entries.push(("promptPlan", prompt_plan))
    None => ()
  }
  entries.push(("providerTelemetry", Json::array(report.provider_telemetry)))
  let payload : Map[String, Json] = Map([])
  for entry in entries { payload.set(entry.0, entry.1) }
  Some(Json::object(payload))
}
