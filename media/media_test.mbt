test "media types serialize metadata without image payloads" {
  let image : @media.GeneratedImage = {
    artifact_path: "C:/sessions/s/artifacts/images/media_1-1.png",
    mime_type: "image/png",
    size_bytes: 11,
  }
  let json = @media.GeneratedImage::to_json(image).stringify()
  assert_eq(json.contains("artifactPath"), true)
  assert_eq(json.contains("image/png"), true)
  assert_eq(json.contains("sizeBytes"), true)
  assert_eq(json.contains("base64"), false)
  let failure = @media.media_failure(
    "bad image",
    "invalid_response",
    retryable=false,
    status=400,
  )
  assert_eq(failure.category, "invalid_response")
  assert_eq(failure.retryable, false)
  assert_eq(failure.status, 400)
}

test "media failure codes classify provider and local media errors" {
  let cases : Array[(String, Int, String)] = [
    ("cancelled", 0, "cancelled"),
    ("network_error", 0, "media_error"),
    ("invalid_response", 200, "media_error"),
    ("artifact_error", 0, "media_error"),
    ("internal_error", 0, "media_error"),
    ("invalid_request", 0, "media_error"),
    ("invalid_request", 400, "provider_error"),
    ("insufficient_quota", 429, "provider_error"),
  ]
  for item in cases {
    let failure = @media.media_failure("failure", item.0, status=item.1)
    assert_eq(@media.media_failure_code(failure), item.2)
  }
}
