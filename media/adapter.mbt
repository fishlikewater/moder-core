pub(all) struct MediaAdapterContract {
  family : String
  kinds : Array[MediaKind]
  operations : Array[MediaOperation]
  artifact_types : Array[String]
  supports_provider_cancel : Bool
  option_keys : Array[String]
  constraints : Array[String]
}

pub(all) struct MediaProviderCapability {
  provider_id : String
  model_id : String
  protocol_family : String
  kind : MediaKind
  operations : Array[MediaOperation]
  cancel_mode : String
  artifact_types : Array[String]
  options_schema : Array[@model.MediaOptionConstraint]
  constraints : Array[String]
}

pub fn MediaProviderCapability::to_json(
  self : MediaProviderCapability,
) -> Json {
  let options : Map[String, Json] = Map([])
  for constraint in self.options_schema {
    options.set(constraint.key, constraint.to_json())
  }
  @model.make_json_object([
    ("providerId", Json::string(self.provider_id)),
    ("modelId", Json::string(self.model_id)),
    ("protocolFamily", Json::string(self.protocol_family)),
    ("kind", Json::string(self.kind.wire_name())),
    (
      "operations",
      Json::array(
        self.operations.map(operation => Json::string(operation.wire_name())),
      ),
    ),
    ("cancel", Json::string(self.cancel_mode)),
    (
      "artifactTypes",
      Json::array(
        self.artifact_types.map(value => Json::string(value)),
      ),
    ),
    (
      "constraints",
      Json::array(self.constraints.map(value => Json::string(value))),
    ),
    ("optionsSchema", Json::object(options)),
  ])
}

pub(all) struct MediaSubmitContext {
  provider : @model.ProviderConfig
  capability : MediaProviderCapability
  request : MediaRequest
  session_dir : String
  stem : String
  is_cancelled : () -> Bool
  timeout_ms : Int
}

pub(all) struct MediaPollContext {
  provider : @model.ProviderConfig
  capability : MediaProviderCapability
  handle : MediaProviderHandle
  request : MediaRequest
  is_cancelled : () -> Bool
}

pub(all) struct MediaCancelContext {
  provider : @model.ProviderConfig
  capability : MediaProviderCapability
  handle : MediaProviderHandle
  request : MediaRequest
}

pub(all) enum MediaSubmitResult {
  Completed(Array[MediaArtifactPayload])
  Pending(MediaProviderHandle)
  Cancelled
  Failed(@model.ProviderFailure)
}

pub(all) struct MediaPollUpdate {
  percent : Int?
  poll_after_ms : Int?
}

pub(all) enum MediaPollResult {
  Pending(MediaPollUpdate)
  Running(MediaPollUpdate)
  Completed(Array[MediaArtifactPayload])
  Failed(@model.ProviderFailure)
  Cancelled
  Expired
}

pub(all) enum MediaCancelResult {
  Accepted
  Cancelled
  Unsupported
  Failed(@model.ProviderFailure)
}

pub(all) struct MediaProviderAdapter {
  contract : MediaAdapterContract
  submit : async (MediaSubmitContext) -> MediaSubmitResult
  poll : async (MediaPollContext) -> MediaPollResult
  cancel : async (MediaCancelContext) -> MediaCancelResult
}

pub(all) enum MediaCapabilityResolution {
  Supported(MediaProviderCapability)
  Unsupported(String)
}
