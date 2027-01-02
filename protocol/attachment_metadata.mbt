fn requested_attachment_detail(
  obj : Map[String, Json],
) -> Result[String, String] {
  match obj.get("detail") {
    None => Ok("auto")
    Some(String(value)) if value == "auto" || value == "low" ||
      value == "high" => Ok(value)
    Some(_) => Err("attachment detail must be auto|low|high")
  }
}

async fn attachment_image_dimensions(
  real_path : String,
  mime : String,
  size_bytes : Int64,
) -> (Int, Int) {
  if !mime.to_lower().has_prefix("image/") ||
    size_bytes <= 0L || size_bytes > 8388608L {
    return (0, 0)
  }
  let raw : Bytes? = try {
    Some(@fs.read_binary(@platform.to_os_path(real_path)))
  } catch {
    _ => None
  }
  match raw {
    Some(bytes) =>
      match @model.parse_image_dimensions(bytes) {
        Some(dimensions) => (dimensions.width, dimensions.height)
        None => (0, 0)
      }
    None => (0, 0)
  }
}
