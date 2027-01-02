fn canonical_tool_spec_name(spec : Json) -> String {
  match host_tool_string(spec, "name") {
    Some(value) => value
    None => ""
  }
}

pub fn canonical_tool_specs(specs : Array[Json]) -> Array[Json] {
  let sorted : Array[Json] = []
  for spec in specs {
    let name = canonical_tool_spec_name(spec)
    let mut index = sorted.length()
    while index > 0 &&
      canonical_tool_spec_name(sorted[index - 1]).lexical_compare(name) > 0 {
      index -= 1
    }
    sorted.insert(index, spec)
  }
  sorted
}
