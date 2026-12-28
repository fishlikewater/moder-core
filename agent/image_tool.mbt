async fn handle_image_generate(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call_id : String,
  input : Json,
  started_ms : UInt64,
  is_cancelled : () -> Bool,
) -> Unit {
  let public_input = public_tool_input("image_generate", input)
  let finish_error = async fn(code : String, message : String) {
    finish_tool_after_hooks(
      server, job, call_id, "image_generate", public_input, false, "",
      Some(code), Some(message), None, started_ms, is_cancelled,
    )
  }
  let params = match input {
    Object(fields) => fields
    _ => return finish_error("invalid_params", "image_generate input must be an object")
  }
  let (provider, adapter, capability, request) = match server.image_generation_target(
    job.session_id,
    params,
    Some(input),
  ) {
    Ready(provider, adapter, capability, request) =>
      (provider, adapter, capability, request)
    InvalidParams(_, reason) => return finish_error("invalid_params", reason)
    Unavailable(_, _, reason) => return finish_error("image_provider_unavailable", reason)
  }
  let outcome = @media.execute_image_adapter(
    adapter,
    provider,
    capability,
    request,
    server.session_directory(job.session_id),
    server.next_id("image"),
    is_cancelled,
  )
  match outcome {
    Ok(images) => {
      let output = make_obj([
        ("images", Json::array(images.map(image => image.to_json()))),
        ("providerId", Json::string(provider.id)),
        ("modelId", Json::string(request.model_id)),
      ]).stringify()
      finish_tool_after_hooks(
        server, job, call_id, "image_generate", public_input, true, output,
        None, None, Some(images[0].artifact_path), started_ms, is_cancelled,
      )
    }
    Cancelled => finish_error("cancelled", "图片生成已取消。")
    Failed(failure) => finish_error(@media.media_failure_code(failure), failure.message)
  }
}
