fn tool_order_test_name(spec : Json) -> String {
  match spec {
    Object(map) =>
      match map.get("name") {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

test "tool spec order is canonical" {
  let first = [
    @json.parse("{\"name\":\"zeta\",\"description\":\"Z\",\"input_schema\":{\"type\":\"object\"}}"),
    @json.parse("{\"name\":\"alpha\",\"description\":\"A\",\"input_schema\":{\"type\":\"object\"}}"),
    @json.parse("{\"name\":\"middle\",\"description\":\"M\",\"input_schema\":{\"type\":\"object\"}}"),
  ]
  let second = [first[2], first[0], first[1]]
  let left = @agent.canonical_tool_specs(first)
  let right = @agent.canonical_tool_specs(second)
  assert_eq(left.length(), 3)
  assert_eq(left.map(spec => spec.stringify()).join(",").to_string(), right.map(spec => spec.stringify()).join(",").to_string())
  assert_eq(left.map(tool_order_test_name).join(",").to_string(), "alpha,middle,zeta")
  assert_eq(tool_order_test_name(left[0]), "alpha")
  assert_eq(tool_order_test_name(left[1]), "middle")
  assert_eq(tool_order_test_name(left[2]), "zeta")
  assert_eq(tool_order_test_name(first[0]), "zeta")
}

test "tool content changes are not hidden by sorting" {
  let base = [
    @json.parse("{\"name\":\"alpha\",\"description\":\"A\",\"input_schema\":{\"type\":\"object\",\"properties\":{}}}"),
  ]
  let descriptionChanged = [
    @json.parse("{\"name\":\"alpha\",\"description\":\"A2\",\"input_schema\":{\"type\":\"object\",\"properties\":{}}}"),
  ]
  let schemaChanged = [
    @json.parse("{\"name\":\"alpha\",\"description\":\"A\",\"input_schema\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\"}}}}"),
  ]
  assert_eq(
    @agent.canonical_tool_specs(base)[0].stringify() == @agent.canonical_tool_specs(descriptionChanged)[0].stringify(),
    false,
  )
  assert_eq(
    @agent.canonical_tool_specs(base)[0].stringify() == @agent.canonical_tool_specs(schemaChanged)[0].stringify(),
    false,
  )
}

test "canonical tool ordering keeps same-name relative order" {
  let specs = [
    @json.parse("{\"name\":\"same\",\"description\":\"first\",\"input_schema\":{\"type\":\"object\"}}"),
    @json.parse("{\"name\":\"same\",\"description\":\"second\",\"input_schema\":{\"type\":\"object\"}}"),
  ]
  let sorted = @agent.canonical_tool_specs(specs)
  assert_eq(sorted.length(), 2)
  assert_eq(sorted[0].stringify().contains("first"), true)
  assert_eq(sorted[1].stringify().contains("second"), true)
}
