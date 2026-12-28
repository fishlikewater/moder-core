test "media types normalize operations and legacy image requests" {
  assert_eq(@media.MediaKind::Image.wire_name(), "image")
  assert_eq(@media.MediaKind::Video.wire_name(), "video")
  assert_eq(@media.MediaKind::parse("video") is Some(_), true)
  assert_eq(@media.MediaKind::parse("audio") is None, true)
  assert_eq(
    @media.MediaOperation::ImageEdit.kind().wire_name(),
    "image",
  )
  assert_eq(
    @media.MediaOperation::VideoGeneration.operation_method(),
    "media/video",
  )
  let legacy : @media.ImageGenerationRequest = {
    model_id: "img-1",
    prompt: "draw a cat",
    count: 2,
    size: Some("1024x1024"),
    quality: Some("high"),
  }
  let normalized = @media.MediaRequest::legacy_image(legacy)
  assert_eq(normalized.kind.wire_name(), "image")
  assert_eq(normalized.operation.wire_name(), "image_generation")
  assert_eq(normalized.constraints.size, Some("1024x1024"))
  assert_eq(normalized.constraints.quality, Some("high"))
  assert_eq(normalized.provider_options.is_empty(), true)
}

test "media option constraints validate declared values" {
  let enum_constraint : @model.MediaOptionConstraint = {
    key: "style",
    value_type: "string",
    required: false,
    enum_values: ["natural", "vivid"],
    minimum: None,
    maximum: None,
    min_length: None,
    max_length: Some(16),
    description: None,
  }
  assert_eq(
    enum_constraint.validate(Json::string("vivid")) is Ok(_),
    true,
  )
  match enum_constraint.validate(Json::string("painterly")) {
    Err(reason) => assert_eq(reason.contains("natural"), true)
    Ok(_) => fail("expected enum validation failure")
  }
  let integer_constraint : @model.MediaOptionConstraint = {
    key: "steps",
    value_type: "integer",
    required: true,
    enum_values: [],
    minimum: Some(1),
    maximum: Some(50),
    min_length: None,
    max_length: None,
    description: None,
  }
  assert_eq(
    integer_constraint.validate(Json::number(20.0)) is Ok(_),
    true,
  )
  match integer_constraint.validate(Json::number(1.5)) {
    Err(reason) => assert_eq(reason.contains("32-bit integer"), true)
    Ok(_) => fail("expected fractional integer failure")
  }
}

test "media provider handles validate opaque identifiers and poll delays" {
  let ok = @media.validate_media_provider_handle({
    provider_job_id: "job_123:abc",
    poll_after_ms: Some(250),
  })
  assert_eq(ok is Ok(_), true)
  let bad_handle = @media.validate_media_provider_handle({
    provider_job_id: "https://provider.example/job",
    poll_after_ms: None,
  })
  assert_eq(bad_handle is Err(_), true)
  let bad_delay = @media.validate_media_provider_handle({
    provider_job_id: "job_123",
    poll_after_ms: Some(@media.max_provider_poll_after_ms + 1),
  })
  assert_eq(bad_delay is Err(_), true)
  assert_eq(@media.MediaProgress::new(42) is Some(_), true)
  assert_eq(@media.MediaProgress::new(101) is None, true)
}

test "adapter registry resolves only contract-compatible capabilities" {
  let registry = @media.default_media_adapter_registry()
  let model : @model.MediaModelCapability = {
    model_id: "img-1",
    protocol_family: @model.media_protocol_family_openai_images,
    kinds: ["image"],
    operations: ["image_generation", "image_edit"],
    cancel_mode: "core",
    artifact_types: ["image/png", "image/jpeg"],
    options_schema: [],
  }
  match registry.capabilities_for_model("p1", model) {
    [capability] => {
      assert_eq(capability.provider_id, "p1")
      assert_eq(capability.model_id, "img-1")
      assert_eq(capability.kind.wire_name(), "image")
      assert_eq(capability.operations.length(), 1)
      assert_eq(capability.artifact_types.length(), 2)
    }
    _ => fail("expected one compatible image capability")
  }
  match registry.capability_for_model(
    "p1",
    model,
    @media.MediaKind::Image,
    @media.MediaOperation::ImageEdit,
  ) {
    @media.MediaCapabilityResolution::Unsupported(reason) =>
      assert_eq(reason, "provider_contract_unavailable")
    _ => fail("image edit is not supported by the current adapter")
  }
  let provider_cancel_model : @model.MediaModelCapability = {
    model_id: "img-2",
    protocol_family: @model.media_protocol_family_openai_images,
    kinds: ["image"],
    operations: ["image_generation"],
    cancel_mode: "provider",
    artifact_types: ["image/png"],
    options_schema: [],
  }
  assert_eq(
    registry.capabilities_for_model("p1", provider_cancel_model).is_empty(),
    true,
  )
}

test "adapter capabilities filter undeclared options and reject required unsupported options" {
  let registry = @media.default_media_adapter_registry()
  let style : @model.MediaOptionConstraint = {
    key: "style",
    value_type: "string",
    required: false,
    enum_values: ["vivid", "natural"],
    minimum: None,
    maximum: None,
    min_length: None,
    max_length: None,
    description: None,
  }
  let seed : @model.MediaOptionConstraint = {
    key: "seed",
    value_type: "integer",
    required: false,
    enum_values: [],
    minimum: Some(1),
    maximum: Some(10),
    min_length: None,
    max_length: None,
    description: None,
  }
  let model : @model.MediaModelCapability = {
    model_id: "img-filtered",
    protocol_family: @model.media_protocol_family_openai_images,
    kinds: ["image"],
    operations: ["image_generation"],
    cancel_mode: "core",
    artifact_types: ["image/png"],
    options_schema: [style, seed],
  }
  match registry.capabilities_for_model("p1", model) {
    [capability] => {
      assert_eq(capability.options_schema.length(), 1)
      assert_eq(capability.options_schema[0].key, "style")
      assert_eq(capability.constraints.contains("size"), true)
      assert_eq(capability.constraints.contains("quality"), true)
    }
    _ => fail("expected filtered image capability")
  }
  let required_seed : @model.MediaOptionConstraint = {
    ..seed,
    required: true,
  }
  let unsupported : @model.MediaModelCapability = {
    ..model,
    options_schema: [required_seed],
  }
  assert_eq(
    registry.capabilities_for_model("p1", unsupported).is_empty(),
    true,
  )
}
