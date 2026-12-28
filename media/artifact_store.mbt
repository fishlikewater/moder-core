fn safe_artifact_stem(value : String) -> String {
  let builder = StringBuilder()
  let mut count = 0
  for ch in value.iter() {
    if count >= 80 {
      break
    }
    let code = ch.to_int()
    let allowed = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 95 ||
      code == 45
    if allowed {
      builder.write_char(ch)
    } else {
      builder.write_char('_')
    }
    count = count + 1
  }
  let stem = builder.to_string()
  if stem.is_empty() {
    "media"
  } else {
    stem
  }
}

fn detect_image_type(bytes : Bytes) -> (String, String)? {
  let length = bytes.length().to_int()
  if length >= 8 &&
    bytes.at(0).to_int() == 0x89 &&
    bytes.at(1).to_int() == 0x50 &&
    bytes.at(2).to_int() == 0x4E &&
    bytes.at(3).to_int() == 0x47 &&
    bytes.at(4).to_int() == 0x0D &&
    bytes.at(5).to_int() == 0x0A &&
    bytes.at(6).to_int() == 0x1A &&
    bytes.at(7).to_int() == 0x0A {
    Some(("image/png", "png"))
  } else if length >= 3 &&
    bytes.at(0).to_int() == 0xFF &&
    bytes.at(1).to_int() == 0xD8 &&
    bytes.at(2).to_int() == 0xFF {
    Some(("image/jpeg", "jpg"))
  } else if length >= 12 &&
    bytes.at(0).to_int() == 0x52 &&
    bytes.at(1).to_int() == 0x49 &&
    bytes.at(2).to_int() == 0x46 &&
    bytes.at(3).to_int() == 0x46 &&
    bytes.at(8).to_int() == 0x57 &&
    bytes.at(9).to_int() == 0x45 &&
    bytes.at(10).to_int() == 0x42 &&
    bytes.at(11).to_int() == 0x50 {
    Some(("image/webp", "webp"))
  } else {
    None
  }
}

async fn cleanup_files(paths : Array[String]) -> Unit {
  let cleanup : async () -> Unit = async fn() {
    for path in paths {
      let _ = try @fs.remove(
        @platform.to_os_path(path),
        allow_missing=true,
      ) catch {
        _ => ()
      }
    }
  }
  let _ = @async.protect_from_cancel(cleanup)
}

async fn write_artifact_file(
  artifact_path : String,
  bytes : Bytes,
) -> Bool {
  let temp_path = artifact_path + ".tmp"
  let file = try @fs.open(
    @platform.to_os_path(temp_path), mode=WriteOnly, create_mode=CreateNew,
  ) catch {
    _ => return false
  }
  let written = try {
    defer file.close()
    file.write(bytes)
    true
  } catch {
    _ => false
  }
  let committed = written && (try {
    @fs.rename(
      @platform.to_os_path(temp_path),
      @platform.to_os_path(artifact_path),
      replace=false,
    )
    true
  } catch {
    _ => false
  })
  if !committed {
    cleanup_files([temp_path])
  }
  committed
}

async fn ensure_artifact_directory(path : String) -> Bool {
  let os_path = @platform.to_os_path(path)
  try {
    @fs.mkdir(os_path, allow_existing=true)
    @fs.kind(os_path, follow_symlink=false) is Directory
  } catch {
    _ => false
  }
}

fn detect_video_type(bytes : Bytes) -> (String, String)? {
  let length = bytes.length().to_int()
  if length >= 12 &&
    bytes.at(4).to_int() == 0x66 &&
    bytes.at(5).to_int() == 0x74 &&
    bytes.at(6).to_int() == 0x79 &&
    bytes.at(7).to_int() == 0x70 {
    Some(("video/mp4", "mp4"))
  } else if length >= 4 &&
    bytes.at(0).to_int() == 0x1A &&
    bytes.at(1).to_int() == 0x45 &&
    bytes.at(2).to_int() == 0xDF &&
    bytes.at(3).to_int() == 0xA3 {
    Some(("video/webm", "webm"))
  } else {
    None
  }
}

fn detect_media_type(
  kind : MediaKind,
  bytes : Bytes,
) -> (String, String)? {
  match kind {
    Image => detect_image_type(bytes)
    Video => detect_video_type(bytes)
  }
}

fn media_artifact_dir_name(kind : MediaKind) -> String {
  match kind {
    Image => "images"
    Video => "videos"
  }
}

fn media_dir_failure(kind : MediaKind) -> @model.ProviderFailure {
  match kind {
    Image => media_failure("无法创建会话图片 artifacts 目录。", "artifact_error")
    Video => media_failure("无法创建会话媒体 artifacts 目录。", "artifact_error")
  }
}

fn media_write_failure(kind : MediaKind) -> @model.ProviderFailure {
  match kind {
    Image => media_failure("无法写入生成图片 artifacts。", "artifact_error")
    Video => media_failure("无法写入生成媒体 artifacts。", "artifact_error")
  }
}

fn media_unsupported_type_failure(
  kind : MediaKind,
) -> @model.ProviderFailure {
  match kind {
    Image =>
      media_failure("图片服务返回了不支持的图片格式。", "invalid_response")
    Video =>
      media_failure("媒体服务返回了不支持的 artifact 格式。", "invalid_response")
  }
}

fn media_empty_failure(kind : MediaKind) -> @model.ProviderFailure {
  match kind {
    Image => media_failure("图片服务未返回任何图片。", "invalid_response")
    Video => media_failure("媒体服务未返回任何内容。", "invalid_response")
  }
}

fn media_count_failure(kind : MediaKind) -> @model.ProviderFailure {
  match kind {
    Image =>
      media_failure("图片服务返回的图片数量超过限制。", "invalid_response")
    Video =>
      media_failure("媒体服务返回的内容数量超过限制。", "invalid_response")
  }
}

pub(all) enum ArtifactMaterializeOutcome {
  Stored(Array[GeneratedImage])
  Cancelled
  Failed(@model.ProviderFailure)
}

pub async fn materialize_media_artifacts(
  kind : MediaKind,
  payloads : Array[MediaArtifactPayload],
  session_dir : String,
  stem_value : String,
  allowed_mime_types : Array[String],
  is_cancelled : () -> Bool,
) -> ArtifactMaterializeOutcome {
  if payloads.length() == 0 {
    return Failed(media_empty_failure(kind))
  }
  if payloads.length() > max_image_count {
    return Failed(media_count_failure(kind))
  }
  let per_artifact_limit = match kind {
    Image => max_image_bytes
    Video => max_response_bytes
  }
  let total_limit = match kind {
    Image => max_total_image_bytes
    Video => max_response_bytes
  }
  let types : Array[(String, String)] = []
  let mut total_bytes = 0
  for payload in payloads {
    let length = payload.bytes.length().to_int()
    if length == 0 || length > per_artifact_limit {
      return Failed(media_unsupported_type_failure(kind))
    }
    let detected = match detect_media_type(kind, payload.bytes) {
      Some(detected) => detected
      None => return Failed(media_unsupported_type_failure(kind))
    }
    let (mime_type, extension) = detected
    if !allowed_mime_types.contains(mime_type) {
      return Failed(media_unsupported_type_failure(kind))
    }
    match payload.mime_type {
      Some(declared) if declared != mime_type =>
        return Failed(media_unsupported_type_failure(kind))
      _ => ()
    }
    total_bytes += length
    if total_bytes > total_limit {
      return Failed(
        match kind {
          Image => media_failure("生成图片总大小超过允许范围。", "invalid_response")
          Video => media_failure("生成媒体总大小超过允许范围。", "invalid_response")
        },
      )
    }
    types.push((mime_type, extension))
  }
  if @async.is_being_cancelled() || is_cancelled() {
    return Cancelled
  }
  let artifacts_dir = @platform.path_join(session_dir, "artifacts")
  let media_dir = @platform.path_join(
    artifacts_dir,
    media_artifact_dir_name(kind),
  )
  if !ensure_artifact_directory(artifacts_dir) ||
    !ensure_artifact_directory(media_dir) {
    return Failed(media_dir_failure(kind))
  }
  let stem = safe_artifact_stem(stem_value)
  let written_paths : Array[String] = []
  let stored : Array[GeneratedImage] = []
  let mut index = 0
  while index < payloads.length() {
    if @async.is_being_cancelled() || is_cancelled() {
      cleanup_files(written_paths)
      return Cancelled
    }
    let (mime_type, extension) = types[index]
    let file_name = stem + "-" + (index + 1).to_string() + "." + extension
    let artifact_path = @platform.path_join(media_dir, file_name)
    let bytes = payloads[index].bytes
    let written = @async.protect_from_cancel(async fn() {
      write_artifact_file(artifact_path, bytes)
    })
    if written {
      written_paths.push(artifact_path)
    }
    if @async.is_being_cancelled() || is_cancelled() {
      cleanup_files(written_paths)
      return Cancelled
    }
    if !written {
      cleanup_files(written_paths)
      return Failed(media_write_failure(kind))
    }
    stored.push({
      artifact_path,
      mime_type,
      size_bytes: bytes.length().to_int(),
    })
    index = index + 1
  }
  Stored(stored)
}
