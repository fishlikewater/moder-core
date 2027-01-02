pub(all) struct TurnContextState {
  tracker : @context.ContextTracker
  mut pending_compression_before_tokens : Int
  mut compression_before_tokens : Int
  mut compression_after_tokens : Int
}

pub fn TurnContextState::new(
  system_text : String,
  tools : Array[Json],
  messages : Array[Json],
  provider_kind : String,
  provider_id : String,
  model : @model.ProviderModel,
) -> TurnContextState {
  let tracker = @context.ContextTracker::new(provider_kind, model)
  tracker.bind_provider(provider_id)
  tracker.set_prompt(system_text, tools)
  tracker.add_messages(messages)
  {
    tracker,
    pending_compression_before_tokens: 0,
    compression_before_tokens: 0,
    compression_after_tokens: 0,
  }
}

pub fn TurnContextState::budget(
  self : TurnContextState,
  model : @model.ProviderModel,
) -> @context.ContextBudget {
  self.tracker.budget(model).with_compression(
    self.compression_before_tokens,
    self.compression_after_tokens,
  )
}

pub fn TurnContextState::add_messages(
  self : TurnContextState,
  messages : Array[Json],
) -> Unit {
  self.tracker.add_messages(messages)
}

pub fn TurnContextState::reconcile(
  self : TurnContextState,
  provider_id : String,
  model_id : String,
  input_tokens : Int,
  cache_read_tokens : Int,
  cache_write_tokens : Int,
  cache_tokens_additive : Bool,
  usage_complete : Bool,
) -> Unit {
  self.tracker.reconcile(
    provider_id,
    model_id,
    input_tokens,
    cache_read_tokens,
    cache_write_tokens,
    cache_tokens_additive,
    usage_complete,
  )
}

pub fn TurnContextState::begin_compaction(
  self : TurnContextState,
  model : @model.ProviderModel,
) -> Int {
  let local_tokens = self.tracker.budget(model).estimated_prompt_tokens
  self.pending_compression_before_tokens = local_tokens
  local_tokens
}

pub fn TurnContextState::reset_after_compaction(
  self : TurnContextState,
  messages : Array[Json],
  model : @model.ProviderModel,
) -> Int {
  let before_tokens = self.pending_compression_before_tokens
  self.tracker.reset(messages)
  let local_tokens = self.tracker.budget(model).estimated_prompt_tokens
  self.compression_before_tokens = before_tokens
  self.compression_after_tokens = local_tokens
  self.pending_compression_before_tokens = 0
  local_tokens
}
