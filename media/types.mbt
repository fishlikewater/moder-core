pub let max_image_count : Int = 4

pub let max_image_bytes : Int = 12 * 1024 * 1024

pub let max_total_image_bytes : Int = 32 * 1024 * 1024

pub let max_response_bytes : Int = 64 * 1024 * 1024

pub let max_prompt_chars : Int = 16000

pub let max_size_chars : Int = 64

pub let max_quality_chars : Int = 32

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
