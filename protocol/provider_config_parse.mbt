fn parse_provider_models(
  value : Json?,
) -> Result[Array[@model.ProviderModel], String] {
  let model_items = match value {
    Some(Array(items)) => items
    _ => return Err("provider models must be an array")
  }
  let models : Array[@model.ProviderModel] = []
  for model_item in model_items {
    let model_obj = match model_item {
      Object(map) => map
      _ => return Err("provider model must be an object")
    }
    let model_id = match model_obj.get("id") {
      Some(String(value)) if !value.is_empty() => value
      _ => return Err("model id is required")
    }
    let context_window = match model_obj.get("contextWindow") {
      Some(value) =>
        match parse_integer(value) {
          Some(number) => number
          None => return Err("model contextWindow must be an integer")
        }
      None => 0
    }
    let max_output = match model_obj.get("maxOutput") {
      Some(value) =>
        match parse_integer(value) {
          Some(number) => number
          None => return Err("model maxOutput must be an integer")
        }
      None => 0
    }
    let (token_counter, token_counter_explicit) =
      match model_obj.get("tokenCounter") {
        Some(String(value)) if value == "generic-v1" || value == "compact-v1" ||
          value == "dense-v1" => (value, true)
        Some(_) => return Err("tokenCounter must be generic-v1|compact-v1|dense-v1")
        None => ("generic-v1", false)
      }
    let capabilities : Array[String] = match model_obj.get("capabilities") {
      Some(Array(items)) => {
        let values : Array[String] = []
        for item in items {
          match item {
            String(value) if !value.trim().is_empty() =>
              values.push(value.trim().to_owned())
            _ => ()
          }
        }
        values
      }
      _ => []
    }
    models.push({
      id: model_id,
      context_window,
      max_output,
      capabilities,
      token_counter,
      token_counter_explicit,
    })
  }
  Ok(models)
}
