pub(all) struct MediaAdapterRegistry {
  adapters : Map[String, MediaProviderAdapter]
}

pub fn MediaAdapterRegistry::new() -> MediaAdapterRegistry {
  { adapters: Map([]) }
}

pub fn MediaAdapterRegistry::register(
  self : MediaAdapterRegistry,
  adapter : MediaProviderAdapter,
) -> Unit {
  self.adapters.set(adapter.contract.family, adapter)
}

pub fn MediaAdapterRegistry::find(
  self : MediaAdapterRegistry,
  family : String,
) -> MediaProviderAdapter? {
  self.adapters.get(family)
}

fn kind_listed(kinds : Array[MediaKind], kind : MediaKind) -> Bool {
  for candidate in kinds {
    if candidate.wire_name() == kind.wire_name() {
      return true
    }
  }
  false
}

fn operation_listed(
  operations : Array[MediaOperation],
  operation : MediaOperation,
) -> Bool {
  for candidate in operations {
    if candidate.wire_name() == operation.wire_name() {
      return true
    }
  }
  false
}

fn model_declares_kind(
  model : @model.MediaModelCapability,
  kind : MediaKind,
) -> Bool {
  model.kinds.contains(kind.wire_name())
}

fn model_declares_operation(
  model : @model.MediaModelCapability,
  operation : MediaOperation,
) -> Bool {
  model.operations.contains(operation.wire_name())
}

fn model_artifact_types_for_kind(
  model : @model.MediaModelCapability,
  kind : MediaKind,
  contract : MediaAdapterContract,
) -> Array[String] {
  let mime_matches_kind = fn(mime : String) -> Bool {
    match kind {
      Image =>
        mime == "image/png" || mime == "image/jpeg" || mime == "image/webp"
      Video => mime == "video/mp4" || mime == "video/webm"
    }
  }
  let allowed : Array[String] = []
  for mime in model.artifact_types {
    if contract.artifact_types.contains(mime) &&
      !allowed.contains(mime) &&
      mime_matches_kind(mime) {
      allowed.push(mime)
    }
  }
  allowed
}

fn model_operations_for_kind(
  model : @model.MediaModelCapability,
  kind : MediaKind,
  contract : MediaAdapterContract,
) -> Array[MediaOperation] {
  let supported : Array[MediaOperation] = []
  for declared in model.operations {
    match MediaOperation::parse(declared) {
      Some(operation) if operation.kind().wire_name() == kind.wire_name() &&
        operation_listed(contract.operations, operation) &&
        !operation_listed(supported, operation) =>
        supported.push(operation)
      _ => ()
    }
  }
  supported
}

fn model_capability_for_kind(
  provider_id : String,
  model : @model.MediaModelCapability,
  adapter : MediaProviderAdapter,
  kind : MediaKind,
) -> MediaProviderCapability? {
  if !model_declares_kind(model, kind) ||
    !kind_listed(adapter.contract.kinds, kind) {
    return None
  }
  if !@model.is_valid_media_cancel_mode(model.cancel_mode) {
    return None
  }
  if model.cancel_mode == "provider" &&
    !adapter.contract.supports_provider_cancel {
    return None
  }
  let operations = model_operations_for_kind(model, kind, adapter.contract)
  if operations.is_empty() {
    return None
  }
  let artifact_types = model_artifact_types_for_kind(
    model,
    kind,
    adapter.contract,
  )
  if artifact_types.is_empty() {
    return None
  }
  let options_schema : Array[@model.MediaOptionConstraint] = []
  for constraint in model.options_schema {
    if adapter.contract.option_keys.contains(constraint.key) {
      options_schema.push(constraint)
    } else if constraint.required {
      return None
    }
  }
  Some({
    provider_id,
    model_id: model.model_id,
    protocol_family: model.protocol_family,
    kind,
    operations,
    cancel_mode: model.cancel_mode,
    artifact_types,
    options_schema,
    constraints: adapter.contract.constraints,
  })
}

pub fn MediaAdapterRegistry::capabilities_for_model(
  self : MediaAdapterRegistry,
  provider_id : String,
  model : @model.MediaModelCapability,
) -> Array[MediaProviderCapability] {
  let capabilities : Array[MediaProviderCapability] = []
  match self.find(model.protocol_family) {
    None => ()
    Some(adapter) => {
      for kind in [Image, Video] {
        match model_capability_for_kind(provider_id, model, adapter, kind) {
          Some(capability) => capabilities.push(capability)
          None => ()
        }
      }
    }
  }
  capabilities
}

pub fn MediaAdapterRegistry::capability_for_model(
  self : MediaAdapterRegistry,
  provider_id : String,
  model : @model.MediaModelCapability,
  kind : MediaKind,
  operation : MediaOperation,
) -> MediaCapabilityResolution {
  if operation.kind().wire_name() != kind.wire_name() {
    return Unsupported("invalid_operation")
  }
  if !model_declares_kind(model, kind) ||
    !model_declares_operation(model, operation) {
    return Unsupported("model_capability_unavailable")
  }
  let adapter = match self.find(model.protocol_family) {
    Some(adapter) => adapter
    None => return Unsupported("provider_contract_unavailable")
  }
  if !kind_listed(adapter.contract.kinds, kind) ||
    !operation_listed(adapter.contract.operations, operation) {
    return Unsupported("provider_contract_unavailable")
  }
  match model_capability_for_kind(provider_id, model, adapter, kind) {
    Some(capability) =>
      if operation_listed(capability.operations, operation) {
        Supported(capability)
      } else {
        Unsupported("provider_contract_unavailable")
      }
    None => Unsupported("provider_contract_unavailable")
  }
}

pub fn default_media_adapter_registry() -> MediaAdapterRegistry {
  let registry = MediaAdapterRegistry::new()
  registry.register(openai_image_adapter())
  registry
}
