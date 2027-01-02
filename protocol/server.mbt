pub(all) struct ActiveTurn {
  turn_id : String
  generation : UInt64
  mut cancelled : Bool
  goal_continuation : Bool
}

priv enum JobCancelOutcome {
  JobCancelNotFound
  JobCancelled
  JobCancelAlreadyTerminal
  JobCancelPersistFailed
}

pub(all) struct McpRequestJob {
  id : Json
  method_name : String
  target : String
  server : String?
  arguments : Json
  request_key : String
}

pub struct Server {
  mut initialized : Bool
  mut shutdown_requested : Bool
  version : String
  platform : String
  arch : String
  session_root : String
  session_tool_policy : Bool
  mut agent_profile : AgentProfile?
  mut session_root_lock_enabled : Bool
  mut session_root_explicit : Bool
  mut session_root_lock : @fs.File?
  started_ms : UInt64
  store : @session.SessionStore
  mut providers : Map[String, @model.ProviderConfig]
  mut execution_policy : @permissions.ExecutionPolicy
  mut media_models : Map[String, Array[@model.MediaModelCapability]]
  media_adapters : @media.MediaAdapterRegistry
  media_idempotency : Map[String, MediaIdempotencyEntry]
  active_turns : Map[String, ActiveTurn]
  pending_jobs : Array[TurnJob]
  pending_title_jobs : Array[TitleJob]
  pending_compact_jobs : Array[CompactJob]
  active_compacts : Map[String, CompactJob]
  compact_requests : Map[String, CompactJob]
  mcp_requests : Map[String, Bool]
  pending_mcp_jobs : Array[McpRequestJob]
  media_jobs : Map[String, MediaState]
  completed_media_ids : Array[String]
  pending_media_jobs : Array[MediaJob]
  mut defer_response : Bool
  background_jobs : Map[String, @subagent.BackgroundJob]
  background_record_ids : Map[String, String]
  mut pending_notifications : Array[Json]
  mut pending_raw_notifications : Array[Json]
  mut workspace_root : String
  workspace_config : @workspace.WorkspaceConfig
  mcp_manager : @mcp.McpManager
  hook_contexts : Map[String, Array[String]]
  mut reverse_counter : Int
  mut client_plugin_tools : Bool
  mut client_host_interactions : Bool
  mut client_capability_discovery : Bool
  reverse_pending : Map[String, ReversePending]
  reverse_results : Map[String, Json]
  allow_always : Map[String, Array[String]]
  output_lock : @async.Mutex
  turn_admission_lock : @async.Mutex
  run_budget_lock : @async.Mutex
  mut request_dispatch_active : Bool
  frame_sink : FrameSink?
  mut id_counter : Int
  mut generation_counter : UInt64
  session_generations : Map[String, UInt64]
  session_max_steps : Map[String, Int]
}

fn env_workspace_root() -> String {
  match @env.get_env_var("MODER_WORKSPACE_ROOT") {
    Some(value) => {
      let trimmed = value.trim().to_owned()
      if trimmed.is_empty() {
        "."
      } else {
        @platform.normalize_path(trimmed)
      }
    }
    None => "."
  }
}

fn create_server(
  version : String,
  platform : String,
  arch : String,
  session_root : String,
  session_tool_policy : Bool,
  frame_sink : FrameSink?,
) -> Server {
  let initial_root = env_workspace_root()
  let normalized_session_root = @platform.normalize_path(session_root)
  {
    initialized: false,
    shutdown_requested: false,
    version: version,
    platform: platform,
    arch: arch,
    session_root: normalized_session_root,
    session_tool_policy: session_tool_policy,
    agent_profile: None,
    session_root_lock_enabled: false,
    session_root_explicit: false,
    session_root_lock: None,
    started_ms: @env.now(),
    store: @session.SessionStore::new(normalized_session_root),
    providers: Map([]),
    execution_policy: @permissions.ExecutionPolicy::default(),
    media_models: Map([]),
    media_adapters: @media.default_media_adapter_registry(),
    media_idempotency: Map([]),
    active_turns: Map([]),
    pending_jobs: [],
    pending_title_jobs: [],
    pending_compact_jobs: [],
    active_compacts: Map([]),
    compact_requests: Map([]),
    mcp_requests: Map([]),
    pending_mcp_jobs: [],
    media_jobs: Map([]),
    completed_media_ids: [],
    pending_media_jobs: [],
    defer_response: false,
    background_jobs: Map([]),
    background_record_ids: Map([]),
    pending_notifications: [],
    pending_raw_notifications: [],
    workspace_root: initial_root,
    workspace_config: @workspace.default_workspace_config(initial_root),
    mcp_manager: @mcp.McpManager::new(),
    hook_contexts: Map([]),
    reverse_counter: 0,
    client_plugin_tools: false,
    client_host_interactions: false,
    client_capability_discovery: false,
    reverse_pending: Map([]),
    reverse_results: Map([]),
    allow_always: Map([]),
    output_lock: @async.Mutex(),
    turn_admission_lock: @async.Mutex(),
    run_budget_lock: @async.Mutex(),
    request_dispatch_active: false,
    frame_sink: frame_sink,
    id_counter: 0,
    generation_counter: 0,
    session_generations: Map([]),
    session_max_steps: Map([]),
  }
}

pub fn Server::new(
  version : String,
  platform : String,
  arch : String,
  session_root : String,
  session_tool_policy : Bool,
) -> Server {
  create_server(version, platform, arch, session_root, session_tool_policy, None)
}

pub fn Server::with_sink(
  version : String,
  platform : String,
  arch : String,
  session_root : String,
  session_tool_policy : Bool,
  frame_sink : FrameSink,
) -> Server {
  create_server(
    version,
    platform,
    arch,
    session_root,
    session_tool_policy,
    Some(frame_sink),
  )
}

pub fn Server::is_initialized(self : Server) -> Bool {
  self.initialized
}

pub fn Server::execution_policy(self : Server) -> @permissions.ExecutionPolicy {
  self.execution_policy
}

pub fn Server::set_execution_policy(
  self : Server,
  policy : @permissions.ExecutionPolicy,
) -> Bool {
  if !policy.is_valid() {
    false
  } else {
    self.execution_policy = policy
    true
  }
}

pub fn Server::max_turn_steps(self : Server, session_id : String) -> Int {
  match self.session_max_steps.get(session_id) {
    Some(value) if value > 0 => value
    _ =>
      match self.store.get_meta(session_id) {
        Some(meta) if meta.max_steps >= 1 && meta.max_steps <= 256 => meta.max_steps
        _ => 64
      }
  }
}

fn job_terminal_snapshot(
  job_id : String,
  session_id : String,
  kind : String,
  status : String,
  error : String?,
) -> Json {
  let entries : Array[(String, Json)] = [
    ("jobId", Json::string(job_id)),
    ("sessionId", Json::string(session_id)),
    ("kind", Json::string(kind)),
    ("status", Json::string(status)),
  ]
  match error {
    Some(value) => entries.push(("error", Json::string(value)))
    None => ()
  }
  make_object(entries)
}

async fn Server::record_job_terminal(
  self : Server,
  job_id : String,
  job_alias : String?,
  session_id : String,
  kind : String,
  status : String,
  error : String?,
) -> @session.JobRecordOutcome {
  self.store.record_job_snapshot(
    job_terminal_snapshot(job_id, session_id, kind, status, error),
    job_alias,
  )
}

async fn Server::record_job_terminal_best_effort(
  self : Server,
  job_id : String,
  job_alias : String?,
  session_id : String,
  kind : String,
  status : String,
  error : String?,
) -> @session.JobRecordOutcome {
  self.store.record_job_snapshot_best_effort(
    job_terminal_snapshot(job_id, session_id, kind, status, error),
    job_alias,
  )
}

pub async fn Server::remember_job_terminal(
  self : Server,
  job_id : String,
  session_id : String,
  kind : String,
  status : String,
  error : String?,
) -> Bool {
  match self.record_job_terminal(job_id, None, session_id, kind, status, error) {
    @session.JobRecordFailed => false
    _ => true
  }
}

pub async fn Server::remember_job_snapshot(
  self : Server,
  snapshot : Json,
) -> Bool {
  self.store.remember_job_terminal(snapshot)
}

pub fn Server::set_max_turn_steps(
  self : Server,
  session_id : String,
  value : Int,
) -> Bool {
  if value < 1 || value > 256 {
    false
  } else {
    self.session_max_steps.set(session_id, value)
    true
  }
}

pub fn Server::is_shutdown_requested(self : Server) -> Bool {
  self.shutdown_requested
}

pub fn Server::agent_profile(self : Server) -> AgentProfile? {
  self.agent_profile
}

pub fn Server::is_custom_agent(self : Server) -> Bool {
  self.agent_profile is Some(_)
}

pub fn Server::tool_source_enabled(self : Server, source : String) -> Bool {
  match self.agent_profile {
    Some(profile) => profile.tool_sources.contains(source)
    None => true
  }
}

pub fn Server::session_tool_source_enabled(
  self : Server,
  sources : Array[String]?,
  source : String,
) -> Bool {
  self.tool_source_enabled(source) &&
  (match sources {
    Some(values) => values.contains(source)
    None => true
  })
}

pub fn Server::enable_session_root_lock(
  self : Server,
  root_was_explicit : Bool,
) -> Unit {
  self.session_root_lock_enabled = true
  self.session_root_explicit = root_was_explicit
}

pub fn Server::client_supports_plugin_tools(self : Server) -> Bool {
  self.client_plugin_tools
}

pub fn Server::client_supports_host_interactions(self : Server) -> Bool {
  self.client_host_interactions
}

pub fn Server::next_id(self : Server, prefix : String) -> String {
  self.id_counter = self.id_counter + 1
  prefix + "_" + @env.now().to_string() + "_" + self.id_counter.to_string()
}

fn Server::begin_mcp_request(self : Server, id : Json) -> String {
  let key = compact_request_key(id)
  self.mcp_requests.set(key, false)
  key
}

fn Server::is_mcp_request_cancelled(self : Server, key : String) -> Bool {
  match self.mcp_requests.get(key) {
    Some(value) => value
    None => true
  }
}

fn Server::end_mcp_request(self : Server, key : String) -> Unit {
  self.mcp_requests.remove(key)
}

fn id_is_valid(id : Json) -> Bool {
  match id {
    Number(n, ..) => n == n.to_int64().to_double()
    String(value) => !value.is_empty()
    _ => false
  }
}

fn envelope_id(obj : Map[String, Json]) -> Json {
  match obj.get("id") {
    Some(id) => {
      if id_is_valid(id) {
        id
      } else {
        Json::null()
      }
    }
    None => Json::null()
  }
}

fn Server::server_info(self : Server) -> Json {
  make_object([
    ("name", Json::string("moder-core")),
    ("version", Json::string(self.version)),
    ("platform", Json::string(self.platform)),
    ("arch", Json::string(self.arch)),
  ])
}

fn Server::capabilities(self : Server) -> Json {
  make_object([
    ("streaming", Json::boolean(true)),
    ("turnInfo", make_object([
      ("completionDetails", Json::boolean(true)),
      ("idempotency", Json::boolean(true)),
    ])),
    ("runtimeInfo", make_object([
      ("requestTimeouts", Json::boolean(true)),
      ("shellLimits", Json::boolean(true)),
      ("runBudget", Json::boolean(true)),
      ("goalUpdate", Json::boolean(true)),
      ("goalComplete", Json::boolean(true)),
    ])),
    ("sessionInfo", make_object([
      ("historyRevision", Json::boolean(true)),
      ("rewindPreview", Json::boolean(true)),
    ])),
    ("cancellation", Json::boolean(true)),
    ("tools", Json::boolean(true)),
    ("mcp", Json::boolean(true)),
    ("skills", Json::boolean(true)),
    ("hooks", Json::boolean(true)),
    ("subagents", Json::boolean(true)),
    ("attachments", Json::boolean(true)),
    ("media", Json::boolean(true)),
    ("agentProfile", Json::boolean(true)),
    ("sessionToolPolicy", Json::boolean(self.session_tool_policy)),
    ("jobs", Json::boolean(true)),
    ("executionPolicy", Json::boolean(true)),
    ("contextControl", Json::boolean(true)),
    ("parallelReadOnlyTools", Json::boolean(true)),
    ("capabilityDiscovery", Json::boolean(true)),
    ("sandbox", Json::boolean(@platform.sandbox_available())),
    ("sandboxInfo", @platform.sandbox_capability_json()),
  ])
}

fn Server::initialize_result(self : Server) -> Json {
  make_object([
    ("protocolVersion", Json::string(protocol_version)),
    ("serverInfo", self.server_info()),
    ("capabilities", self.capabilities()),
    ("agentProfileApplied", Json::boolean(self.agent_profile is Some(_))),
    (
      "sessionStorage",
      make_object([("root", Json::string(self.session_root))]),
    ),
  ])
}

fn Server::handle_initialize(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  let requested = match params.get("protocolVersion") {
    Some(String(value)) => value
    _ =>
      return error_response(
        id,
        err_invalid_params,
        "invalid_params: protocolVersion must be a string",
        make_object([
          ("field", Json::string("protocolVersion")),
          ("reason", Json::string("expected string")),
        ]),
      )
  }
  if requested != protocol_version {
    return error_response(
      id,
      err_unsupported_protocol_version,
      "unsupported_protocol_version: only mbp/1 is supported",
      make_object([
        ("requested", Json::string(requested)),
        ("supported", Json::array([Json::string(protocol_version)])),
      ]),
    )
  }
  let requested_profile : AgentProfile? = match params.get("agentProfile") {
    Some(value) =>
      match parse_agent_profile(value) {
        Some(profile) => Some(profile)
        None =>
          return invalid_params_response(
            id,
            "agentProfile",
            "expected a non-empty systemPrompt and toolSources containing only builtin|host|mcp",
            "invalid_params: agentProfile is invalid",
          )
      }
    None => None
  }
  if requested_profile is Some(_) && self.session_root_lock_enabled &&
    (!self.session_root_explicit ||
    !@platform.is_absolute_path(self.session_root) ||
    @platform.is_windows_namespaced_path(self.session_root)) {
    return invalid_params_response(
      id,
      "MODER_SESSION_ROOT",
      "custom agent profiles require an explicit absolute session root",
      "invalid_params: MODER_SESSION_ROOT must be an explicit absolute path for agentProfile",
    )
  }
  if self.initialized {
    if !agent_profiles_equal(self.agent_profile, requested_profile) {
      return invalid_params_response(
        id,
        "agentProfile",
        "initialize cannot replace the active agent profile",
        "invalid_params: agentProfile cannot change after initialize",
      )
    }
    return success_response(id, self.initialize_result())
  }
  let mut requested_workspace_root : String? = None
  match params.get("workspace") {
    Some(Object(workspace_map)) =>
      match workspace_map.get("root") {
        Some(String(root)) => {
          let trimmed = root.trim().to_owned()
          if !trimmed.is_empty() {
            let normalized = @platform.normalize_path(trimmed)
            if @platform.is_windows_namespaced_path(normalized) {
              return invalid_params_response(
                id,
                "workspace.root",
                "unsupported Windows namespace path",
                "invalid_params: workspace.root contains an unsupported Windows namespace path",
              )
            }
            requested_workspace_root = Some(normalized)
          }
        }
        _ => ()
      }
    _ => ()
  }
  self.agent_profile = requested_profile
  self.initialized = true
  match params.get("capabilities") {
    Some(Object(capabilities)) => {
      self.client_plugin_tools = match capabilities.get("pluginTools") {
        Some(True) => true
        _ => false
      }
      self.client_host_interactions = match capabilities.get("hostInteractions") {
        Some(True) => true
        _ => false
      }
      self.client_capability_discovery = match capabilities.get("capabilityDiscovery") {
        Some(True) => true
        _ => false
      }
    }
    _ => ()
  }
  match requested_workspace_root {
    Some(normalized) => {
      self.workspace_root = normalized
      self.workspace_config.root = normalized
    }
    None => ()
  }
  success_response(id, self.initialize_result())
}

fn event_notification_json(event : @session.SessionEvent) -> Json {
  let params_map : Map[String, Json] = Map([])
  params_map.set("sessionId", Json::string(event.session_id))
  params_map.set("seq", json_int(event.seq))
  params_map.set("ts", json_uint(event.ts))
  match event.data {
    Object(obj) => {
      for key, value in obj {
        params_map.set(key, value)
      }
    }
    _ => ()
  }
  make_object([
    ("jsonrpc", Json::string("2.0")),
    ("method", Json::string(event.method_name)),
    ("params", Json::object(params_map)),
  ])
}

fn Server::queue_pending_notification(self : Server, event : @session.SessionEvent) -> Unit {
  self.pending_notifications.push(event_notification_json(event))
}

pub fn Server::take_pending_notifications(self : Server) -> Array[Json] {
  let notes = self.pending_notifications
  self.pending_notifications = []
  notes
}

pub fn Server::take_pending_turn(self : Server) -> TurnJob? {
  if self.pending_jobs.length() == 0 {
    None
  } else {
    Some(self.pending_jobs.remove(0))
  }
}

pub fn Server::take_pending_title(self : Server) -> TitleJob? {
  if self.pending_title_jobs.length() == 0 {
    None
  } else {
    Some(self.pending_title_jobs.remove(0))
  }
}

pub fn Server::take_pending_compact(self : Server) -> CompactJob? {
  if self.pending_compact_jobs.length() == 0 {
    None
  } else {
    Some(self.pending_compact_jobs.remove(0))
  }
}

pub fn Server::take_pending_media(self : Server) -> MediaJob? {
  if self.pending_media_jobs.length() == 0 {
    None
  } else {
    Some(self.pending_media_jobs.remove(0))
  }
}

pub fn Server::session_json(self : Server, session_id : String) -> Json? {
  match self.store.get_meta(session_id) {
    Some(meta) => Some(meta.to_json())
    None => None
  }
}

pub fn Server::session_usage(self : Server, session_id : String) -> @session.Usage {
  self.store.usage(session_id)
}

pub fn Server::latest_prompt_plan(
  self : Server,
  session_id : String,
) -> Json? {
  match self.store.latest_prompt_plan(session_id) {
    Some(prompt_plan) =>
      match prompt_valid_snapshot(prompt_plan) {
        Some(_) => Some(prompt_plan)
        None => None
      }
    None => None
  }
}

pub fn Server::is_turn_cancelled(
  self : Server,
  session_id : String,
  turn_id : String,
) -> Bool {
  match self.active_turns.get(session_id) {
    Some(active) => active.cancelled || active.turn_id != turn_id
    None => true
  }
}

pub fn Server::cancel_all_turns(self : Server) -> Unit {
  for _session_id, active in self.active_turns {
    active.cancelled = true
  }
  for _session_id, job in self.active_compacts {
    job.cancelled = true
  }
  for _, state in self.media_jobs {
    if state.completed_at is None {
      state.cancel_reason = Some("shutdown")
    }
  }
}

fn Server::next_generation(self : Server) -> UInt64 {
  self.generation_counter = self.generation_counter + 1
  self.generation_counter
}

fn Server::register_new_generation(self : Server, session_id : String) -> UInt64 {
  let generation = self.next_generation()
  self.session_generations.set(session_id, generation)
  generation
}

fn Server::invalidate_generation(self : Server, session_id : String) -> Unit {
  self.session_generations.remove(session_id)
  self.allow_always.remove(session_id)
  match self.active_compacts.get(session_id) {
    Some(job) => {
      job.cancelled = true
      self.active_compacts.remove(session_id)
      self.compact_requests.remove(job.request_key)
    }
    None => ()
  }
}

pub fn Server::session_generation(self : Server, session_id : String) -> UInt64 {
  match self.session_generations.get(session_id) {
    Some(generation) => generation
    None => self.register_new_generation(session_id)
  }
}

fn Server::is_generation_current(
  self : Server,
  session_id : String,
  generation : UInt64,
) -> Bool {
  match self.session_generations.get(session_id) {
    Some(current) => current == generation
    None => false
  }
}

pub async fn Server::set_status(
  self : Server,
  session_id : String,
  generation : UInt64,
  status : String,
) -> Unit {
  if !self.is_generation_current(session_id, generation) {
    return
  }
  match self.store.get_meta(session_id) {
    Some(meta) => {
      meta.status = status
      let _ = self.store.update_meta(session_id)
    }
    None => ()
  }
}

pub async fn Server::complete_turn_for(
  self : Server,
  session_id : String,
  turn_id : String,
  generation : UInt64,
) -> Unit {
  if !self.is_generation_current(session_id, generation) {
    return
  }
  let matches = match self.active_turns.get(session_id) {
    Some(active) => active.turn_id == turn_id && active.generation == generation
    None => false
  }
  if !matches {
    return
  }
  self.active_turns.remove(session_id)
  match self.store.get_meta(session_id) {
    Some(meta) => {
      meta.status = "idle"
      let _ = self.store.update_meta(session_id)
    }
    None => ()
  }
}

pub async fn Server::complete_turn(
  self : Server,
  session_id : String,
  turn_id : String,
) -> Unit {
  match self.active_turns.get(session_id) {
    Some(active) =>
      if active.turn_id == turn_id {
        self.complete_turn_for(session_id, turn_id, active.generation)
      }
    None => ()
  }
}

async fn Server::write_sink(self : Server, text : String) -> Unit {
  match self.frame_sink {
    Some(sink) => sink(text)
    None => ()
  }
}

async fn Server::publish_event(self : Server, event : @session.SessionEvent?) -> Unit {
  if event is Some(value) {
    self.write_sink(event_notification_json(value).stringify())
  }
}

pub async fn Server::emit_event(
  self : Server,
  session_id : String,
  generation : UInt64,
  method_name : String,
  data : Json,
) -> Unit {
  if self.request_dispatch_active {
    if self.is_generation_current(session_id, generation) {
      let event = @async.protect_from_cancel(async fn() {
        self.store.append_event(session_id, method_name, data)
      })
      match event {
        Some(value) =>
          if self.request_dispatch_active {
            if self.is_generation_current(session_id, generation) {
              self.queue_pending_notification(value)
            }
          } else {
            self.output_lock.acquire()
            defer { self.output_lock.release() }
            if self.is_generation_current(session_id, generation) {
              self.publish_event(Some(value))
            }
          }
        None => ()
      }
    }
    return
  }
  self.output_lock.acquire()
  defer { self.output_lock.release() }
  if self.is_generation_current(session_id, generation) {
    let event = @async.protect_from_cancel(async fn() {
      self.store.append_event(session_id, method_name, data)
    })
    self.publish_event(event)
  }
}

pub async fn Server::emit_session_updated(
  self : Server,
  session_id : String,
  generation : UInt64,
) -> Unit {
  self.output_lock.acquire()
  defer { self.output_lock.release() }
  if self.is_generation_current(session_id, generation) {
    self.publish_event(self.store.append_session_updated(session_id))
  }
}

pub async fn Server::finish_turn(
  self : Server,
  job : TurnJob,
  stop_reason : String,
  error? : Json,
  provider_reason? : String,
  usage? : Json,
) -> Unit {
  self.output_lock.acquire()
  defer { self.output_lock.release() }
  let session_id = job.session_id
  if !self.is_generation_current(session_id, job.session_generation) { return }
  guard self.active_turns.get(session_id) is Some(active) && active.turn_id == job.turn_id else { return }
  let entries : Array[(String, Json)] = [
    ("turnId", Json::string(job.turn_id)),
    ("stopReason", Json::string(stop_reason)),
    ("completionDetails", completion_details(stop_reason, provider_reason)),
  ]
  if stop_reason == "end_turn" { entries.push(("messageId", Json::string(job.message_id))) }
  if error is Some(detail) { entries.push(("error", detail)) }
  match @async.protect_from_cancel(async fn() {
    self.store.commit_turn(session_id, job.turn_id, make_object(entries), usage?=usage)
  }) {
    Some(event) => {
      self.active_turns.remove(session_id)
      if usage is Some(_) {
        for stored in self.store.events(session_id) {
          if stored.method_name == "usage/updated" && stored.data is Object(fields) &&
            fields.get("turnId") == Some(Json::string(job.turn_id)) {
            self.publish_event(Some(stored))
          }
        }
      }
      self.publish_event(Some(event))
      self.publish_event(self.store.append_session_updated(session_id))
    }
    None => {
      let notice = make_object([
        ("jsonrpc", Json::string("2.0")),
        ("method", Json::string("runtime/error")),
        ("params", make_object([
          ("sessionId", Json::string(session_id)),
          ("turnId", Json::string(job.turn_id)),
          ("code", Json::string("persistence_failed")),
          ("message", Json::string("回合终态持久化失败，会话已阻止继续调度。")),
          ("retryable", Json::boolean(true)),
        ])),
      ])
      self.write_sink(notice.stringify())
    }
  }
}

pub fn Server::turn_finalization_blocked(self : Server, session_id : String) -> Bool {
  self.store.turn_commit_blocked(session_id)
}

pub async fn Server::process_line(self : Server, raw : String) -> Unit {
  self.output_lock.acquire()
  self.request_dispatch_active = true
  defer {
    self.request_dispatch_active = false
    self.output_lock.release()
  }
  match self.handle_line(raw) {
    Some(text) => self.write_sink(text)
    None => ()
  }
  while true {
    let notes = self.take_pending_notifications()
    let raw_notes = self.take_pending_raw_notifications()
    if notes.is_empty() && raw_notes.is_empty() {
      break
    }
    for note in notes {
      self.write_sink(note.stringify())
    }
    for note in raw_notes {
      self.write_sink(note.stringify())
    }
  }
}

pub fn Server::events(
  self : Server,
  session_id : String,
) -> Array[@session.SessionEvent] {
  self.store.events(session_id)
}

pub fn Server::session_directory(self : Server, session_id : String) -> String {
  self.store.session_dir_path(session_id)
}

pub fn Server::workspace_root_path(self : Server) -> String {
  self.workspace_root
}

pub fn Server::workspace_instruction_files(self : Server) -> Array[String] {
  self.workspace_config.instructions_files.copy()
}

pub fn Server::workspace_skills_dirs(self : Server) -> Array[String] {
  let dirs : Array[String] = [".moder/skills", ".agents/skills"]
  for dir in self.workspace_config.skills_dirs {
    if !dirs.contains(dir) {
      dirs.push(dir)
    }
  }
  dirs
}

pub fn Server::workspace_default_mode(self : Server) -> String {
  self.workspace_config.permission_mode
}

pub fn Server::workspace_hooks_file(self : Server) -> String {
  self.workspace_config.hooks_file
}

pub fn Server::workspace_hooks_trusted(self : Server) -> Bool {
  self.workspace_config.hooks_trusted
}

pub fn Server::consume_hook_contexts(self : Server, session_id : String) -> Array[String] {
  match self.hook_contexts.get(session_id) {
    Some(items) => {
      self.hook_contexts.remove(session_id)
      items
    }
    None => []
  }
}

pub fn Server::store_hook_contexts(
  self : Server,
  session_id : String,
  contexts : Array[String],
) -> Unit {
  if contexts.length() == 0 {
    return
  }
  match self.hook_contexts.get(session_id) {
    Some(existing) => {
      for context in contexts {
        existing.push(context)
      }
    }
    None => self.hook_contexts.set(session_id, contexts.copy())
  }
}

async fn Server::dispatch(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json {
  if method_name == "server/ping" {
    let now = @env.now()
    return success_response(
      id,
      make_object([
        ("now", Json::number(now.to_double(), repr=now.to_string())),
      ]),
    )
  }
  if method_name == "server/shutdown" {
    self.shutdown_requested = true
    return success_response(id, make_object([]))
  }
  if method_name == "initialize" {
    return self.handle_initialize(id, params)
  }
  if !self.initialized {
    return error_response(
      id,
      err_not_initialized,
      "not_initialized: initialize must be the first frame",
      make_object([("method", Json::string(method_name))]),
    )
  }
  if method_name == "server/info" {
    let now = @env.now()
    let uptime = if now >= self.started_ms {
      (now - self.started_ms).to_double()
    } else {
      0.0
    }
    return success_response(
      id,
      make_object([
        ("serverInfo", self.server_info()),
        ("capabilities", self.capabilities()),
        ("uptimeMs", Json::number(uptime)),
      ]),
    )
  }
  if method_name == "capabilities/list" || method_name == "capabilities/get" {
    match self.handle_capability_api(id, method_name, params) {
      Some(response) => return response
      None => ()
    }
  }
  if method_name.has_prefix("job/") {
    match self.handle_job_api(id, method_name, params) {
      Some(response) => return response
      None => ()
    }
  }
  if self.session_root_lock_enabled &&
    (method_name.has_prefix("session/") ||
    method_name.has_prefix("turn/") ||
    method_name.has_prefix("goal/") ||
    method_name.has_prefix("media/")) {
    match self.acquire_session_root_lock() {
      SessionRootLocked => ()
      SessionRootContended => {
        return error_response(
          id,
          err_busy,
          "session_root_busy: session root is owned by another Core process",
          make_object([("reason", Json::string("lock_unavailable"))]),
        )
      }
      SessionRootFailed => {
        return error_response(
          id,
          err_internal_error,
          "internal_error: session root lock could not be acquired",
          make_object([("component", Json::string("session_root_lock"))]),
        )
      }
    }
  }
  if method_name == "session/create" &&
    !self.session_tool_policy &&
    params.contains("toolPolicy") {
    return error_response(
      id,
      err_unsupported_capability,
      "unsupported_capability: sessionToolPolicy is not declared",
      make_object([("capability", Json::string("sessionToolPolicy"))]),
    )
  }
  if method_name == "workspace/configure" {
    return self.handle_workspace_configure(id, params)
  }
  if method_name == "config/providers/set" {
    return self.handle_provider_set(id, params)
  }
  if method_name == "config/mcp/set" {
    return self.handle_mcp_set(id, params)
  }
  if method_name == "mcp/status" {
    return self.handle_mcp_status(id, params)
  }
  if method_name == "mcp/resources/list" {
    return self.handle_mcp_resources_list(id, params)
  }
  if method_name == "mcp/resources/read" {
    return self.handle_mcp_resources_read(id, params)
  }
  if method_name == "mcp/prompts/list" {
    return self.handle_mcp_prompts_list(id, params)
  }
  if method_name == "mcp/prompts/get" {
    return self.handle_mcp_prompts_get(id, params)
  }
  if method_name == "session/fork" {
    return self.handle_session_fork(id, params)
  }
  if method_name == "session/compact" {
    return self.handle_session_compact(id, params)
  }
  if method_name == "session/rewindFiles" {
    return self.handle_session_rewind_files(id, params)
  }
  if method_name.has_prefix("session/") {
    match self.dispatch_session(id, method_name, params) {
      Some(response) => return response
      None => ()
    }
  }
  if method_name.has_prefix("turn/") {
    match self.dispatch_turn(id, method_name, params) {
      Some(response) => return response
      None => ()
    }
  }
  if method_name.has_prefix("goal/") {
    match self.dispatch_goal(id, method_name, params) {
      Some(response) => return response
      None => ()
    }
  }
  if method_name.has_prefix("media/") {
    match self.dispatch_media(id, method_name, params) {
      Some(response) => return response
      None => ()
    }
  }
  error_response(
    id,
    err_method_not_found,
    "method_not_found: " + method_name,
    make_object([("method", Json::string(method_name))]),
  )
}

async fn Server::handle_envelope(
  self : Server,
  obj : Map[String, Json],
) -> Json? {
  let jsonrpc_ok = match obj.get("jsonrpc") {
    Some(String(value)) => value == "2.0"
    _ => false
  }
  if !jsonrpc_ok {
    return Some(
      error_response(
        envelope_id(obj),
        err_invalid_request,
        "invalid_request: jsonrpc must be \"2.0\"",
        make_object([("field", Json::string("jsonrpc"))]),
      ),
    )
  }
  let has_id = obj.contains("id")
  if has_id {
    match obj.get("id") {
      Some(Number(n, ..)) =>
        if n != n.to_int64().to_double() {
          return Some(
            error_response(
              Json::null(),
              err_invalid_request,
              "invalid_request: id must be an integer or string",
              make_object([("field", Json::string("id"))]),
            ),
          )
        }
      Some(String(value)) if !value.is_empty() => ()
      _ =>
        return Some(
          error_response(
            Json::null(),
            err_invalid_request,
            "invalid_request: id must be an integer or string",
            make_object([("field", Json::string("id"))]),
          ),
        )
    }
  }
  let response_id = match obj.get("id") {
    Some(id) => id
    None => Json::null()
  }
  match obj.get("method") {
    None => {
      match obj.get("id") {
        Some(String(id_text)) =>
          if id_text.has_prefix("m-") {
            let _ = self.settle_reverse_response(id_text, Json::object(obj))
            return None
          }
        _ => ()
      }
    }
    _ => ()
  }
  let method_name = match obj.get("method") {
    Some(String(value)) => value
    _ =>
      return Some(
        error_response(
          response_id,
          err_invalid_request,
          "invalid_request: missing method",
          make_object([("field", Json::string("method"))]),
        ),
      )
  }
  let params : Map[String, Json] = match obj.get("params") {
    None => Map([])
    Some(Object(map)) => map
    Some(_) =>
      return Some(
        error_response(
          response_id,
          err_invalid_params,
          "invalid_params: params must be an object",
          make_object([("field", Json::string("params"))]),
        ),
      )
  }
  if !has_id {
    if method_name == "request/cancel" {
      self.handle_request_cancel(params)
    }
    return None
  }
  let response = self.dispatch(response_id, method_name, params)
  if self.defer_response {
    self.defer_response = false
    return None
  }
  Some(response)
}

pub async fn Server::handle_frame(self : Server, frame : Json) -> Json? {
  match frame {
    Object(obj) => self.handle_envelope(obj)
    _ =>
      Some(
        error_response(
          Json::null(),
          err_invalid_request,
          "invalid_request: frame must be a JSON object",
          make_object([("field", Json::string("frame"))]),
        ),
      )
  }
}

pub async fn Server::handle_line(self : Server, raw : String) -> String? {
  let line = raw.trim_end(chars="\r\n").to_owned()
  let byte_length = @utf8.encode(line.to_string_view()).length()
  if byte_length > frame_limit_bytes {
    return Some(
      error_response(
        Json::null(),
        err_payload_too_large,
        "payload_too_large: frame exceeds 8 MiB limit",
        make_object([("limit", Json::number(frame_limit_bytes.to_double()))]),
      ).stringify(),
    )
  }
  let frame = try @json.parse(line) catch {
    _ =>
      return Some(
        error_response(
          Json::null(),
          err_parse_error,
          "parse_error: frame is not valid JSON",
          make_object([
            (
              "position",
              Json::number(
                (if byte_length > 0 {
                  byte_length - 1
                } else {
                  0
                }).to_double(),
              ),
            ),
          ]),
        ).stringify(),
      )
  }
  match self.handle_frame(frame) {
    Some(response) => Some(response.stringify())
    None => None
  }
}
