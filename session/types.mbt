pub fn json_uint(value : UInt64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

pub fn json_int(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

pub fn make_json_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

pub(all) enum JobRecordOutcome {
  JobRecordRecorded
  JobRecordAlreadyTerminal
  JobRecordFailed
}

pub(all) struct JobSnapshotUpdate {
  record_id : String
  job_alias : String?
  snapshot : Json
}

pub(all) struct Usage {
  input_tokens : Int
  output_tokens : Int
  cache_read_tokens : Int
  cache_write_tokens : Int
}

pub fn Usage::zero() -> Usage {
  { input_tokens: 0, output_tokens: 0, cache_read_tokens: 0, cache_write_tokens: 0 }
}

pub fn Usage::total(self : Usage) -> Int {
  self.input_tokens + self.output_tokens
}

pub fn Usage::add(self : Usage, other : Usage) -> Usage {
  {
    input_tokens: self.input_tokens + other.input_tokens,
    output_tokens: self.output_tokens + other.output_tokens,
    cache_read_tokens: self.cache_read_tokens + other.cache_read_tokens,
    cache_write_tokens: self.cache_write_tokens + other.cache_write_tokens,
  }
}

pub fn Usage::to_json(self : Usage) -> Json {
  make_json_object([
    ("inputTokens", json_int(self.input_tokens)),
    ("outputTokens", json_int(self.output_tokens)),
    ("cacheReadTokens", json_int(self.cache_read_tokens)),
    ("cacheWriteTokens", json_int(self.cache_write_tokens)),
    ("totalTokens", json_int(self.total())),
  ])
}

pub(all) struct RunLimits {
  values : Map[String, Int]
}

pub fn RunLimits::empty() -> RunLimits {
  { values: Map([]) }
}

pub fn RunLimits::to_json(self : RunLimits) -> Json {
  let fields : Map[String, Json] = Map([])
  for name, value in self.values { fields.set(name, json_int(value)) }
  Json::object(fields)
}

pub fn run_limit_names() -> Array[String] {
  ["maxTurns", "maxModelRequests", "maxToolCalls", "maxDurationMs", "maxConcurrentSubagents", "maxTotalTokens"]
}

pub fn RunLimits::parse(value : Json, session : Bool) -> Result[RunLimits, String] {
  guard value is Object(fields) else { return Err("limits") }
  let values : Map[String, Int] = Map([])
  for name, item in fields {
    if session && name == "maxSteps" { continue }
    if !run_limit_names().contains(name) { return Err("limits." + name) }
    guard item is Number(number, ..) && number >= 1.0 && number <= 2147483647.0 &&
      number == number.to_int().to_double() else { return Err("limits." + name) }
    let limit = number.to_int()
    if name == "maxConcurrentSubagents" && limit > 256 { return Err("limits." + name) }
    values.set(name, limit)
  }
  Ok({ values: values })
}

pub(all) struct RunBudget {
  turns : Int
  model_requests : Int
  tool_calls : Int
  total_tokens : Int
  reserved_tokens : Int
  elapsed_ms : Int
  active_since : UInt64?
  concurrent_subagents : Int
  usage_complete : Bool
  reason : String?
  limit : String?
  last_failure_hash : String?
  repeated_failures : Int
}

pub fn RunBudget::empty() -> RunBudget {
  {
    turns: 0, model_requests: 0, tool_calls: 0, total_tokens: 0,
    reserved_tokens: 0, elapsed_ms: 0, active_since: None, concurrent_subagents: 0,
    usage_complete: true, reason: None, limit: None, last_failure_hash: None, repeated_failures: 0,
  }
}

pub fn RunBudget::to_json(self : RunBudget) -> Json {
  let fields : Array[(String, Json)] = [
    ("turns", json_int(self.turns)), ("modelRequests", json_int(self.model_requests)),
    ("toolCalls", json_int(self.tool_calls)), ("totalTokens", json_int(self.total_tokens)),
    ("reservedTokens", json_int(self.reserved_tokens)),
    ("elapsedMs", json_int(self.elapsed_ms)), ("concurrentSubagents", json_int(self.concurrent_subagents)),
    ("usageComplete", Json::boolean(self.usage_complete)),
  ]
  if self.active_since is Some(value) { fields.push(("activeSince", json_uint(value))) }
  if self.reason is Some(value) { fields.push(("reason", Json::string(value))) }
  if self.limit is Some(value) { fields.push(("limit", Json::string(value))) }
  fields.push(("repeatedFailures", json_int(self.repeated_failures)))
  make_json_object(fields)
}

pub fn RunBudget::storage_json(self : RunBudget) -> Json {
  let result = self.to_json()
  if result is Object(fields) && self.last_failure_hash is Some(value) {
    fields.set("lastFailureHash", Json::string(value))
  }
  result
}

fn parse_run_budget(value : Json) -> RunBudget {
  let empty = RunBudget::empty()
  guard value is Object(fields) else { return empty }
  let count = fn(name : String) {
    match int_field(fields, name) { Some(number) if number >= 0 => number; _ => 0 }
  }
  {
    turns: count("turns"), model_requests: count("modelRequests"),
    tool_calls: count("toolCalls"), total_tokens: count("totalTokens"), reserved_tokens: count("reservedTokens"),
    elapsed_ms: count("elapsedMs"), concurrent_subagents: count("concurrentSubagents"),
    active_since: match fields.get("activeSince") {
      Some(Number(number, ..)) if number > 0.0 => Some(number.to_int64().reinterpret_as_uint64())
      _ => None
    },
    usage_complete: match fields.get("usageComplete") { Some(False) => false; _ => true },
    reason: string_field(fields, "reason"), limit: string_field(fields, "limit"),
    last_failure_hash: string_field(fields, "lastFailureHash"), repeated_failures: count("repeatedFailures"),
  }
}

pub(all) struct Goal {
  status : String
  objective : String
  created_at : UInt64
  updated_at : UInt64
  limits : RunLimits
}

pub fn Goal::to_json(self : Goal) -> Json {
  let fields : Array[(String, Json)] = [
    ("status", Json::string(self.status)),
    ("objective", Json::string(self.objective)),
    ("createdAt", json_uint(self.created_at)),
    ("updatedAt", json_uint(self.updated_at)),
  ]
  if !self.limits.values.is_empty() { fields.push(("limits", self.limits.to_json())) }
  make_json_object(fields)
}

pub(all) struct Attachment {
  kind : String
  path : String
  mime : String
  name : String
  size_bytes : Int
  width : Int
  height : Int
  detail : String
}

pub fn Attachment::to_json(self : Attachment) -> Json {
  let entries : Array[(String, Json)] = [
    ("kind", Json::string(self.kind)),
    ("path", Json::string(self.path)),
    ("mime", Json::string(self.mime)),
    ("name", Json::string(self.name)),
  ]
  if self.size_bytes > 0 {
    entries.push(("sizeBytes", json_int(self.size_bytes)))
  }
  if self.width > 0 && self.height > 0 {
    entries.push(("width", json_int(self.width)))
    entries.push(("height", json_int(self.height)))
  }
  if self.detail != "auto" && (self.detail == "low" || self.detail == "high") {
    entries.push(("detail", Json::string(self.detail)))
  }
  make_json_object(entries)
}

pub fn Attachment::from_json(value : Json) -> Attachment? {
  match value {
    Object(obj) => {
      let kind = string_field(obj, "kind")
      let path = string_field(obj, "path")
      let mime = string_field(obj, "mime")
      let name = string_field(obj, "name")
      let size_bytes = match int_field(obj, "sizeBytes") {
        Some(value) if value > 0 => value
        _ => 0
      }
      let width = match int_field(obj, "width") {
        Some(value) if value > 0 => value
        _ => 0
      }
      let height = match int_field(obj, "height") {
        Some(value) if value > 0 => value
        _ => 0
      }
      let detail = match string_field(obj, "detail") {
        Some(value) if value == "low" || value == "high" => value
        _ => "auto"
      }
      match (kind, path, mime, name) {
        (Some(kind), Some(path), Some(mime), Some(name)) =>
          if kind.is_empty() ||
            path.is_empty() ||
            mime.is_empty() ||
            name.is_empty() {
            None
          } else {
            Some({
              kind: kind,
              path: path,
              mime: mime,
              name: name,
              size_bytes: size_bytes,
              width,
              height,
              detail,
            })
          }
        _ => None
      }
    }
    _ => None
  }
}

pub fn parse_goal(value : Json) -> Goal? {
  match value {
    Object(obj) => {
      let status = string_field(obj, "status")
      let objective = string_field(obj, "objective")
      let created_at = uint_field(obj, "createdAt")
      let updated_at = uint_field(obj, "updatedAt")
      match (status, objective, created_at, updated_at) {
        (Some(status), Some(objective), Some(created_at), Some(updated_at)) =>
          Some({
            status: status,
            objective: objective,
            created_at: created_at,
            updated_at: updated_at,
            limits: match obj.get("limits") {
              Some(value) => match RunLimits::parse(value, false) { Ok(limits) => limits; Err(_) => RunLimits::empty() }
              None => RunLimits::empty()
            },
          })
        _ => None
      }
    }
    _ => None
  }
}

pub(all) struct SessionMeta {
  session_id : String
  workspace_id : String
  mut title : String
  mut title_source : String
  title_generation_enabled : Bool
  mut status : String
  mut mode : String
  mut provider_id : String
  mut model_id : String
  parent_session_id : String?
  kind : String
  created_at : UInt64
  mut updated_at : UInt64
  mut last_seq : Int
  mut last_durable_seq : Int?
  max_steps : Int
  run_limits : RunLimits
  mut run_budget : RunBudget
  mut goal : Goal?
  tool_allowlist : Array[String]
  tool_denylist : Array[String]
  tool_sources : Array[String]?
}

fn SessionMeta::template_limits(self : SessionMeta) -> (Map[String, Int], Map[String, String]) {
  let values : Map[String, Int] = Map([
    ("maxTurns", 20), ("maxModelRequests", 100), ("maxToolCalls", 200),
    ("maxDurationMs", 1800000), ("maxConcurrentSubagents", 4),
  ])
  let sources : Map[String, String] = Map([])
  for name in values.keys() { sources.set(name, "core") }
  for name, value in self.run_limits.values {
    values.set(name, value)
    sources.set(name, "session")
  }
  (values, sources)
}

pub fn SessionMeta::effective_limits(self : SessionMeta) -> (Map[String, Int], Map[String, String]) {
  match self.goal {
    Some(goal) if goal.status == "active" || goal.status == "paused" =>
      self.effective_limits_for_goal(goal)
    _ => self.template_limits()
  }
}

pub fn SessionMeta::effective_limits_for_goal(
  self : SessionMeta,
  goal : Goal,
) -> (Map[String, Int], Map[String, String]) {
  let (values, sources) = self.template_limits()
  for name, value in goal.limits.values {
    values.set(name, value)
    sources.set(name, "goal")
  }
  (values, sources)
}

pub fn SessionMeta::goal_json(self : SessionMeta, goal : Goal) -> Json {
  let result = goal.to_json()
  let (limits, sources) = self.effective_limits_for_goal(goal)
  let limit_json : Map[String, Json] = Map([])
  let source_json : Map[String, Json] = Map([])
  for name, value in limits { limit_json.set(name, json_int(value)) }
  for name, value in sources { source_json.set(name, Json::string(value)) }
  if result is Object(fields) {
    fields.set("effectiveLimits", Json::object(limit_json))
    fields.set("limitSources", Json::object(source_json))
    fields.set("budget", self.run_budget.to_json())
    if self.run_budget.reason is Some(reason) { fields.set("reason", Json::string(reason)) }
  }
  result
}

pub fn SessionMeta::to_json(self : SessionMeta) -> Json {
  let entries : Array[(String, Json)] = [
    ("sessionId", Json::string(self.session_id)),
    ("workspaceId", Json::string(self.workspace_id)),
    ("title", Json::string(self.title)),
    ("titleSource", Json::string(self.title_source)),
    (
      "titleGenerationEnabled",
      Json::boolean(self.title_generation_enabled),
    ),
    ("status", Json::string(self.status)),
    ("mode", Json::string(self.mode)),
    (
      "model",
      make_json_object([
        ("providerId", Json::string(self.provider_id)),
        ("modelId", Json::string(self.model_id)),
      ]),
    ),
    (
      "parentSessionId",
      match self.parent_session_id {
        Some(parent) => Json::string(parent)
        None => Json::null()
      },
    ),
    ("kind", Json::string(self.kind)),
    ("createdAt", json_uint(self.created_at)),
    ("updatedAt", json_uint(self.updated_at)),
    ("lastSeq", json_int(self.last_seq)),
  ]
  if self.last_durable_seq is Some(seq) {
    entries.push(("lastDurableSeq", json_int(seq)))
  }
  if self.max_steps != 64 || !self.run_limits.values.is_empty() {
    let limits = self.run_limits.to_json()
    if limits is Object(fields) && self.max_steps != 64 { fields.set("maxSteps", json_int(self.max_steps)) }
    entries.push(("limits", limits))
  }
  match self.goal {
    Some(goal) => entries.push(("goal", self.goal_json(goal)))
    None => ()
  }
  if self.goal is Some(_) || self.run_budget.turns > 0 || self.run_budget.model_requests > 0 {
    entries.push(("runBudget", self.run_budget.to_json()))
  }
  if self.tool_allowlist.length() > 0 || self.tool_denylist.length() > 0 {
    entries.push((
      "toolPolicy",
      make_json_object([
        (
          "allowlist",
          Json::array(self.tool_allowlist.map(fn(item) { Json::string(item) })),
        ),
        (
          "denylist",
          Json::array(self.tool_denylist.map(fn(item) { Json::string(item) })),
        ),
      ]),
    ))
  }
  match self.tool_sources {
    Some(sources) =>
      entries.push((
        "toolSources",
        Json::array(sources.map(fn(source) { Json::string(source) })),
      ))
    None => ()
  }
  make_json_object(entries)
}

pub(all) struct SessionEvent {
  seq : Int
  ts : UInt64
  session_id : String
  method_name : String
  data : Json
}

pub fn SessionEvent::to_json(self : SessionEvent) -> Json {
  make_json_object([
    ("seq", json_int(self.seq)),
    ("ts", json_uint(self.ts)),
    ("sessionId", Json::string(self.session_id)),
    ("method", Json::string(self.method_name)),
    ("data", self.data),
  ])
}

pub(all) struct ReplayResult {
  meta : SessionMeta
  events : Array[SessionEvent]
  status : String
  last_seq : Int
  last_durable_seq : Int
  recovery : Json?
}

pub fn is_safe_session_id(session_id : String) -> Bool {
  if session_id.is_empty() || session_id.length() > 128 {
    return false
  }
  if session_id == "." || session_id == ".." {
    return false
  }
  session_id.find("/") is None &&
  session_id.find("\\") is None &&
  session_id.find("..") is None
}

fn string_field(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn uint_field(obj : Map[String, Json], key : String) -> UInt64? {
  match obj.get(key) {
    Some(Number(value, ..)) => Some(value.to_uint64())
    _ => None
  }
}

fn int_field(obj : Map[String, Json], key : String) -> Int? {
  match obj.get(key) {
    Some(Number(value, ..)) => Some(value.to_int64().to_int())
    _ => None
  }
}

pub fn parse_json_string_array(value : Json) -> Array[String]? {
  match value {
    Array(items) => {
      let result : Array[String] = []
      for item in items {
        match item {
          String(text) => result.push(text)
          _ => return None
        }
      }
      Some(result)
    }
    _ => None
  }
}

pub fn parse_session_meta(text : String) -> SessionMeta? {
  let doc = try @json.parse(text) catch { _ => return None }
  match doc {
    Object(obj) => {
      let session_id = string_field(obj, "sessionId")
      let workspace_id = string_field(obj, "workspaceId")
      let title = string_field(obj, "title")
      let status = string_field(obj, "status")
      let mode = string_field(obj, "mode")
      let kind = string_field(obj, "kind")
      let created_at = uint_field(obj, "createdAt")
      let updated_at = uint_field(obj, "updatedAt")
      let last_seq = int_field(obj, "lastSeq")
      match (session_id, workspace_id, title, status, mode, kind, created_at, updated_at, last_seq) {
        (
          Some(session_id),
          Some(workspace_id),
          Some(title),
          Some(status),
          Some(mode),
          Some(kind),
          Some(created_at),
          Some(updated_at),
          Some(last_seq),
        ) => {
          let mut provider_id = ""
          let mut model_id = ""
          match obj.get("model") {
            Some(Object(model)) => {
              match string_field(model, "providerId") {
                Some(value) => provider_id = value
                None => ()
              }
              match string_field(model, "modelId") {
                Some(value) => model_id = value
                None => ()
              }
            }
            _ => ()
          }
          let parent_session_id : String? = match obj.get("parentSessionId") {
            Some(String(parent)) =>
              if parent.is_empty() {
                None
              } else {
                Some(parent)
              }
            _ => None
          }
          let goal : Goal? = match obj.get("goal") {
            Some(value) => parse_goal(value)
            None => None
          }
          let mut tool_allowlist : Array[String] = []
          let mut tool_denylist : Array[String] = []
          match obj.get("toolPolicy") {
            Some(Object(policy)) => {
              match policy.get("allowlist") {
                Some(value) =>
                  match parse_json_string_array(value) {
                    Some(items) => tool_allowlist = items
                    None => return None
                  }
                None => ()
              }
              match policy.get("denylist") {
                Some(value) =>
                  match parse_json_string_array(value) {
                    Some(items) => tool_denylist = items
                    None => return None
                  }
                None => ()
              }
            }
            Some(_) => return None
            None => ()
          }
          let tool_sources : Array[String]? = match obj.get("toolSources") {
            Some(value) =>
              match parse_json_string_array(value) {
                Some(items) => {
                  let seen : Map[String, Bool] = Map([])
                  for source in items {
                    if (source != "builtin" && source != "host" && source != "mcp") ||
                      seen.contains(source) {
                      return None
                    }
                    seen.set(source, true)
                  }
                  Some(items)
                }
                None => return None
              }
            None => None
          }
          let title_source = match obj.get("titleSource") {
            Some(String(value)) =>
              if value == "default" ||
                value == "generated" ||
                value == "custom" {
                value
              } else if value == "first_input" {
                "generated"
              } else if title.trim().is_empty() || title == "New session" {
                "default"
              } else {
                "custom"
              }
            _ =>
              if title.trim().is_empty() || title == "New session" {
                "default"
              } else {
                "custom"
              }
          }
          let title_generation_enabled = match obj.get("titleGenerationEnabled") {
            Some(False) => false
            Some(True) => true
            _ => true
          }
          let reserved = int_field(obj, "reservedThrough").unwrap_or(last_seq)
          let max_steps = match obj.get("limits") {
            Some(Object(limits)) =>
              match int_field(limits, "maxSteps") {
                Some(value) if value >= 1 && value <= 256 => value
                _ => 64
              }
            _ => 64
          }
          Some({
            session_id: session_id,
            workspace_id: workspace_id,
            title: title,
            title_source: title_source,
            title_generation_enabled: title_generation_enabled,
            status: status,
            mode: mode,
            provider_id: provider_id,
            model_id: model_id,
            parent_session_id: parent_session_id,
            kind: kind,
            created_at: created_at,
            updated_at: updated_at,
            last_seq: if reserved > last_seq { reserved } else { last_seq },
            last_durable_seq: int_field(obj, "lastDurableSeq"),
            max_steps: max_steps,
            run_limits: match obj.get("limits") {
              Some(value) => match RunLimits::parse(value, true) { Ok(limits) => limits; Err(_) => RunLimits::empty() }
              None => RunLimits::empty()
            },
            run_budget: match obj.get("runBudget") { Some(value) => parse_run_budget(value); None => RunBudget::empty() },
            goal: goal,
            tool_allowlist: tool_allowlist,
            tool_denylist: tool_denylist,
            tool_sources: tool_sources,
          })
        }
        _ => None
      }
    }
    _ => None
  }
}

pub fn parse_session_event(text : String) -> SessionEvent? {
  let doc = try @json.parse(text) catch { _ => return None }
  match doc {
    Object(obj) => {
      let seq = int_field(obj, "seq")
      let ts = uint_field(obj, "ts")
      let session_id = string_field(obj, "sessionId")
      let method_name = string_field(obj, "method")
      let data = obj.get("data")
      match (seq, ts, session_id, method_name, data) {
        (Some(seq), Some(ts), Some(session_id), Some(method_name), Some(Object(_) as data)) =>
          if seq >= 1 {
            Some({
              seq: seq,
              ts: ts,
              session_id: session_id,
              method_name: method_name,
              data: data,
            })
          } else {
            None
          }
        _ => None
      }
    }
    _ => None
  }
}

pub fn usage_from_events(events : Array[SessionEvent]) -> Usage {
  let mut usage = Usage::zero()
  for event in events {
    if event.method_name == "usage/updated" {
      match event.data {
        Object(obj) =>
          match obj.get("usage") {
            Some(Object(values)) => {
              let input_tokens = match int_field(values, "inputTokens") {
                Some(value) => value
                None => 0
              }
              let output_tokens = match int_field(values, "outputTokens") {
                Some(value) => value
                None => 0
              }
              let cache_read_tokens = match int_field(values, "cacheReadTokens") {
                Some(value) => value
                None => 0
              }
              let cache_write_tokens = match int_field(values, "cacheWriteTokens") {
                Some(value) => value
                None => 0
              }
              usage = {
                input_tokens: input_tokens,
                output_tokens: output_tokens,
                cache_read_tokens: cache_read_tokens,
                cache_write_tokens: cache_write_tokens,
              }
            }
            _ => ()
          }
        _ => ()
      }
    }
  }
  usage
}
