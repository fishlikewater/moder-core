let max_turn_attachments : Int = 16

let max_attachment_total_bytes : Int64 = 8388608L

fn attachment_limit_error(id : Json, limit : Int) -> Json {
  error_response(
    id,
    err_payload_too_large,
    if limit == max_turn_attachments {
      "payload_too_large: attachment count exceeds limit"
    } else {
      "payload_too_large: attachments exceed 8 MiB limit"
    },
    make_object([("limit", json_int(limit))]),
  )
}

fn attachment_reason_error(
  id : Json,
  field : String,
  reason : String,
) -> Json {
  invalid_params_response(id, field, reason, "invalid_params: " + reason)
}

async fn Server::validate_attachment_entry(
  self : Server,
  id : Json,
  field : String,
  obj : Map[String, Json],
  candidate : String,
  root_real : String,
  additional_real : Array[String],
) -> (@session.Attachment?, Json?, Int64) {
  let _ = self
  let kind = match obj.get("kind") {
    Some(String(value)) =>
      if value.trim().is_empty() {
        return (
          None,
          Some(
            attachment_reason_error(
              id,
              field,
              "attachment kind must be a non-empty string",
            ),
          ),
          0L,
        )
      } else {
        value.trim().to_owned()
      }
    _ =>
      return (
        None,
        Some(
          attachment_reason_error(
            id,
            field,
            "attachment kind must be a non-empty string",
          ),
        ),
        0L,
      )
  }
  let raw_path = match obj.get("path") {
    Some(String(value)) => value.trim().to_owned()
    _ => ""
  }
  let real_candidate = match self.attachment_real(candidate) {
    Some(value) => value
    None =>
      return (
        None,
        Some(
          attachment_reason_error(
            id,
            field,
            "attachment file not found: " + raw_path,
          ),
        ),
        0L,
      )
  }
  let mut within_real = @platform.is_within_workspace(
    root_real,
    real_candidate,
  )
  if !within_real {
    for dir_real in additional_real {
      if !dir_real.is_empty() &&
        @platform.is_within_workspace(dir_real, real_candidate) {
        within_real = true
      }
    }
  }
  if !within_real {
    return (
      None,
      Some(
        invalid_params_response(
          id,
          field,
          "attachment path outside workspace",
          "invalid_params: attachment path must be within workspace",
        ),
      ),
      0L,
    )
  }
  let target_kind : @fs.FileKind = try @fs.kind(
    @platform.to_os_path(real_candidate),
    follow_symlink=true,
  ) catch {
    _ => @fs.FileKind::Unknown
  }
  if target_kind != @fs.FileKind::Regular {
    return (
      None,
      Some(
        attachment_reason_error(
          id,
          field,
          "attachment must be a regular file",
        ),
      ),
      0L,
    )
  }
  let size_opt : Int64? = try Some(
    @fs.file_size(@platform.to_os_path(real_candidate)),
  ) catch {
    _ => None
  }
  let size = match size_opt {
    Some(value) => value
    None =>
      return (
        None,
        Some(
          attachment_reason_error(
            id,
            field,
            "attachment file not found: " + raw_path,
          ),
        ),
        0L,
      )
  }
  let name = match obj.get("name") {
    Some(String(value)) =>
      if value.trim().is_empty() {
        return (
          None,
          Some(
            attachment_reason_error(
              id,
              field,
              "attachment name must be a non-empty string",
            ),
          ),
          0L,
        )
      } else {
        value.trim().to_owned()
      }
    Some(_) =>
      return (
        None,
        Some(
          attachment_reason_error(
            id,
            field,
            "attachment name must be a non-empty string",
          ),
        ),
        0L,
      )
    None => @platform.base_name(candidate)
  }
  let mime = match obj.get("mime") {
    Some(String(value)) => value.trim().to_owned()
    Some(_) =>
      return (
        None,
        Some(attachment_reason_error(id, field, "attachment mime must be a string")),
        0L,
      )
    None => "application/octet-stream"
  }
  let final_mime = if mime.is_empty() {
    "application/octet-stream"
  } else {
    mime
  }
  let detail = match requested_attachment_detail(obj) {
    Ok(value) => value
    Err(reason) => return (None, Some(attachment_reason_error(id, field, reason)), 0L)
  }
  let (width, height) = attachment_image_dimensions(
    real_candidate,
    final_mime,
    size,
  )
  (
    Some({
      kind: kind,
      path: candidate,
      mime: final_mime,
      name: name,
      size_bytes: size.to_int(),
      width,
      height,
      detail,
    }),
    None,
    size,
  )
}

async fn Server::validate_attachments(
  self : Server,
  id : Json,
  items : Array[Json],
  field : String,
) -> (Array[@session.Attachment], Json?) {
  let result : Array[@session.Attachment] = []
  if items.length() > max_turn_attachments {
    return (
      result,
      Some(attachment_limit_error(id, max_turn_attachments)),
    )
  }
  let root = self.workspace_root_path()
  let root_real = match self.attachment_real(@platform.normalize_path(root)) {
    Some(value) => value
    None => @platform.normalize_path(root)
  }
  let additional : Array[String] = []
  let additional_real : Array[String] = []
  for dir in self.workspace_config.additional_dirs {
    let dir_norm = @platform.normalize_path(dir)
    if !dir_norm.is_empty() {
      additional.push(dir_norm)
      match self.attachment_real(dir_norm) {
        Some(value) => additional_real.push(value)
        None => ()
      }
    }
  }
  let mut total_size : Int64 = 0L
  for item in items {
    let obj = match item {
      Object(map) => map
      _ =>
        return (
          result,
          Some(
            attachment_reason_error(
              id,
              field,
              "attachment entry must be an object",
            ),
          ),
        )
    }
    let kind = match obj.get("kind") {
      Some(String(value)) => value.trim().to_owned()
      _ => ""
    }
    if kind.is_empty() {
      return (
        result,
        Some(
          attachment_reason_error(
            id,
            field,
            "attachment kind must be a non-empty string",
          ),
        ),
      )
    }
    let raw_path = match obj.get("path") {
      Some(String(value)) => value.trim().to_owned()
      _ => ""
    }
    if raw_path.is_empty() {
      return (
        result,
        Some(
          attachment_reason_error(
            id,
            field,
            "attachment path must be a non-empty string",
          ),
        ),
      )
    }
    let candidate = @platform.resolve_workspace_path(root, raw_path)
    let mut within = @platform.is_within_workspace(root, candidate)
    if !within {
      for dir in additional {
        if @platform.is_within_workspace(dir, candidate) {
          within = true
        }
      }
    }
    if !within {
      return (
        result,
        Some(
          invalid_params_response(
            id,
            field,
            "attachment path outside workspace",
            "invalid_params: attachment path must be within workspace",
          ),
        ),
      )
    }
    let (attachment, error, size) = self.validate_attachment_entry(
      id,
      field,
      obj,
      candidate,
      root_real,
      additional_real,
    )
    match error {
      Some(response) => return (result, Some(response))
      None => ()
    }
    total_size = total_size + size
    if total_size > max_attachment_total_bytes {
      return (
        result,
        Some(attachment_limit_error(id, 8388608)),
      )
    }
    match attachment {
      Some(value) => result.push(value)
      None => ()
    }
  }
  (result, None)
}

async fn Server::attachment_real(self : Server, path : String) -> String? {
  let _ = self
  let resolved : String? = try {
    Some(@platform.normalize_path(@fs.realpath(@platform.to_os_path(path))))
  } catch {
    _ => None
  }
  resolved
}

fn Server::attachments_from_event(
  self : Server,
  event : @session.SessionEvent,
) -> Array[@session.Attachment] {
  let _ = self
  let result : Array[@session.Attachment] = []
  match event.data {
    Object(map) =>
      match map.get("attachments") {
        Some(Array(items)) => {
          for item in items {
            match @session.Attachment::from_json(item) {
              Some(attachment) => result.push(attachment)
              None => ()
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  result
}
