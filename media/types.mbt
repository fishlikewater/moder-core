pub let max_image_count : Int = 4

pub let max_image_bytes : Int = 12 * 1024 * 1024

pub let max_total_image_bytes : Int = 32 * 1024 * 1024

pub let max_response_bytes : Int = 64 * 1024 * 1024

pub let max_prompt_chars : Int = 16000

pub let max_size_chars : Int = 64

pub let max_quality_chars : Int = 32

pub let max_aspect_ratio_chars : Int = 32

pub let max_duration_seconds : Int = 600

pub let default_media_timeout_ms : Int = 180000

pub let max_media_inputs : Int = 4

pub let max_provider_options : Int = 16

pub let max_idempotency_key_chars : Int = 128

pub let max_provider_handle_chars : Int = 128

pub let max_provider_poll_after_ms : Int = 3600000

pub let default_media_poll_after_ms : Int = 500

pub fn normalize_media_poll_delay(delay : Int?) -> Int {
  match delay {
    Some(value) if value >= 0 && value <= max_provider_poll_after_ms => value
    _ => default_media_poll_after_ms
  }
}

pub(all) enum MediaKind {
  Image
  Video
}

pub fn MediaKind::wire_name(self : MediaKind) -> String {
  match self {
    Image => "image"
    Video => "video"
  }
}

pub fn MediaKind::parse(value : String) -> MediaKind? {
  match value {
    "image" => Some(Image)
    "video" => Some(Video)
    _ => None
  }
}

pub fn MediaKind::default_artifact_types(self : MediaKind) -> Array[String] {
  match self {
    Image => ["image/png", "image/jpeg", "image/webp"]
    Video => ["video/mp4", "video/webm"]
  }
}

pub(all) enum MediaOperation {
  ImageGeneration
  ImageEdit
  ImageVariation
  VideoGeneration
}

pub fn MediaOperation::wire_name(self : MediaOperation) -> String {
  match self {
    ImageGeneration => "image_generation"
    ImageEdit => "image_edit"
    ImageVariation => "image_variation"
    VideoGeneration => "video_generation"
  }
}

pub fn MediaOperation::parse(value : String) -> MediaOperation? {
  match value {
    "image_generation" => Some(ImageGeneration)
    "image_edit" => Some(ImageEdit)
    "image_variation" => Some(ImageVariation)
    "video_generation" => Some(VideoGeneration)
    _ => None
  }
}

pub fn MediaOperation::kind(self : MediaOperation) -> MediaKind {
  match self {
    ImageGeneration | ImageEdit | ImageVariation => Image
    VideoGeneration => Video
  }
}

pub fn MediaOperation::operation_method(self : MediaOperation) -> String {
  match self {
    ImageGeneration => "media/generate"
    ImageEdit => "media/edit"
    ImageVariation => "media/variation"
    VideoGeneration => "media/video"
  }
}

pub(all) struct MediaInput {
  artifact_path : String
}

pub fn MediaInput::to_json(self : MediaInput) -> Json {
  @model.make_json_object([
    ("artifactPath", Json::string(self.artifact_path)),
  ])
}

pub(all) struct MediaConstraints {
  size : String?
  quality : String?
  aspect_ratio : String?
  duration_seconds : Int?
}

pub fn MediaConstraints::empty() -> MediaConstraints {
  {
    size: None,
    quality: None,
    aspect_ratio: None,
    duration_seconds: None,
  }
}

pub fn MediaConstraints::is_empty(self : MediaConstraints) -> Bool {
  self.size is None &&
  self.quality is None &&
  self.aspect_ratio is None &&
  self.duration_seconds is None
}

pub(all) struct MediaRequest {
  kind : MediaKind
  operation : MediaOperation
  model_id : String
  prompt : String
  count : Int
  inputs : Array[MediaInput]
  constraints : MediaConstraints
  idempotency_key : String?
  provider_options : Map[String, Json]
}

pub fn MediaRequest::legacy_image(
  request : ImageGenerationRequest,
) -> MediaRequest {
  {
    kind: Image,
    operation: ImageGeneration,
    model_id: request.model_id,
    prompt: request.prompt,
    count: request.count,
    inputs: [],
    constraints: {
      size: request.size,
      quality: request.quality,
      aspect_ratio: None,
      duration_seconds: None,
    },
    idempotency_key: None,
    provider_options: Map([]),
  }
}

pub(all) struct MediaArtifactPayload {
  bytes : Bytes
  mime_type : String?
}

pub(all) struct MediaProviderHandle {
  provider_job_id : String
  poll_after_ms : Int?
}

pub fn MediaProviderHandle::to_json(self : MediaProviderHandle) -> Json {
  let entries : Array[(String, Json)] = [
    ("providerJobId", Json::string(self.provider_job_id)),
  ]
  if self.poll_after_ms is Some(value) {
    entries.push(("pollAfterMs", @model.json_int(value)))
  }
  @model.make_json_object(entries)
}

fn valid_provider_handle_id(value : String) -> Bool {
  if value.is_empty() || value.length() > max_provider_handle_chars {
    return false
  }
  for ch in value.iter() {
    let code = ch.to_int()
    let allowed = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 95 ||
      code == 45 ||
      code == 46 ||
      code == 58
    if !allowed {
      return false
    }
  }
  true
}

pub fn validate_media_provider_handle(
  handle : MediaProviderHandle,
) -> Result[MediaProviderHandle, String] {
  if !valid_provider_handle_id(handle.provider_job_id) {
    return Err("provider job handle must be an opaque identifier of at most 128 characters")
  }
  match handle.poll_after_ms {
    Some(value) if value < 0 || value > max_provider_poll_after_ms =>
      return Err("provider poll interval is out of range")
    _ => ()
  }
  Ok(handle)
}

pub(all) struct MediaProgress {
  percent : Int
}

pub fn MediaProgress::new(percent : Int) -> MediaProgress? {
  if percent < 0 || percent > 100 {
    None
  } else {
    Some(MediaProgress::{ percent })
  }
}

pub fn MediaProgress::to_json(self : MediaProgress) -> Json {
  @model.make_json_object([
    ("percent", @model.json_int(self.percent)),
  ])
}

pub(all) struct ImageGenerationRequest {
  model_id : String
  prompt : String
  count : Int
  size : String?
  quality : String?
}

pub(all) struct GeneratedImage {
  artifact_path : String
  mime_type : String
  size_bytes : Int
}

pub fn GeneratedImage::to_json(self : GeneratedImage) -> Json {
  let entries : Array[(String, Json)] = [
    ("artifactPath", Json::string(self.artifact_path)),
    ("mimeType", Json::string(self.mime_type)),
    ("sizeBytes", @model.json_int(self.size_bytes)),
  ]
  @model.make_json_object(entries)
}

pub fn media_failure_code(failure : @model.ProviderFailure) -> String {
  if failure.category == "cancelled" {
    "cancelled"
  } else if failure.category == "network_error" ||
    failure.category == "invalid_response" ||
    failure.category == "artifact_error" ||
    failure.category == "internal_error" ||
    failure.category == "expired" ||
    (failure.category == "invalid_request" && failure.status == 0) {
    "media_error"
  } else {
    "provider_error"
  }
}

pub(all) enum ImageGenerationOutcome {
  Ok(Array[GeneratedImage])
  Cancelled
  Failed(@model.ProviderFailure)
}

pub fn media_failure(
  message : String,
  category : String,
  retryable? : Bool = false,
  status? : Int = 0,
) -> @model.ProviderFailure {
  {
    message,
    status,
    retryable,
    category,
    provider_code: None,
  }
}
