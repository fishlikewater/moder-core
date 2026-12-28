fn schema_type_ok(expected : String, value : Json) -> Bool {
  match expected {
    "object" =>
      match value {
        Object(_) => true
        _ => false
      }
    "array" =>
      match value {
        Array(_) => true
        _ => false
      }
    "string" =>
      match value {
        String(_) => true
        _ => false
      }
    "number" =>
      match value {
        Number(_, ..) => true
        _ => false
      }
    "integer" =>
      match value {
        Number(n, ..) => n == n.to_int64().to_double()
        _ => false
      }
    "boolean" =>
      match value {
        True => true
        False => true
        _ => false
      }
    "null" =>
      match value {
        Null => true
        _ => false
      }
    _ => true
  }
}

fn validate_schema(schema : Map[String, Json], value : Json, path : String) -> String? {
  match schema.get("type") {
    Some(String(expected)) =>
      if !schema_type_ok(expected, value) {
        return Some("expected " + expected + " at " + path)
      }
    _ => ()
  }
  match value {
    String(text) if schema.contains("minLength") || schema.contains("maxLength") => {
      let length = text.char_length().to_double()
      if schema.get("minLength") is Some(Number(minimum, ..)) && length < minimum {
        return Some("string too short at " + path)
      }
      if schema.get("maxLength") is Some(Number(maximum, ..)) && length > maximum {
        return Some("string too long at " + path)
      }
    }
    Number(value_number, ..) => {
      if schema.get("minimum") is Some(Number(minimum, ..)) && value_number < minimum {
        return Some("number below minimum at " + path)
      }
      if schema.get("maximum") is Some(Number(maximum, ..)) && value_number > maximum {
        return Some("number above maximum at " + path)
      }
    }
    _ => ()
  }
  match schema.get("enum") {
    Some(Array(options)) => {
      let mut matched = false
      for option in options {
        if option.stringify() == value.stringify() {
          matched = true
        }
      }
      if !matched {
        return Some("value not in enum at " + path)
      }
    }
    _ => ()
  }
  match value {
    Object(obj) => {
      match schema.get("required") {
        Some(Array(required)) => {
          for item in required {
            match item {
              String(key) =>
                if !obj.contains(key) {
                  return Some("missing required field " + key + " at " + path)
                }
              _ => ()
            }
          }
        }
        _ => ()
      }
      match schema.get("properties") {
        Some(Object(properties)) => {
          for key, prop_schema in properties {
            match obj.get(key) {
              Some(field_value) =>
                match prop_schema {
                  Object(subschema) =>
                    match validate_schema(subschema, field_value, path + "." + key) {
                      Some(error) => return Some(error)
                      None => ()
                    }
                  _ => ()
                }
              None => ()
            }
          }
        }
        _ => ()
      }
    }
    Array(items) => {
      match schema.get("items") {
        Some(Object(item_schema)) => {
          let mut index = 0
          for item in items {
            match validate_schema(item_schema, item, path + "[" + index.to_string() + "]") {
              Some(error) => return Some(error)
              None => ()
            }
            index = index + 1
          }
        }
        _ => ()
      }
    }
    _ => ()
  }
  None
}

pub fn validate_tool_input(schema : Json, input : Json) -> String? {
  match schema {
    Object(schema_obj) => validate_schema(schema_obj, input, "$")
    _ => None
  }
}

pub fn builtin_tool_definitions() -> Array[ToolDefinition] {
  [
    {
      name: "read_file",
      description: "Read a UTF-8 text file inside the workspace with optional line offset/limit.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("path", make_object([("type", Json::string("string"))])),
            ("offset", make_object([("type", Json::string("number"))])),
            ("limit", make_object([("type", Json::string("number"))])),
          ]),
        ),
        ("required", Json::array([Json::string("path")])),
      ]),
      source: "builtin",
      category: "read",
    },
    {
      name: "write_file",
      description: "Create or overwrite a UTF-8 text file inside the workspace.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("path", make_object([("type", Json::string("string"))])),
            ("content", make_object([("type", Json::string("string"))])),
          ]),
        ),
        (
          "required",
          Json::array([Json::string("path"), Json::string("content")]),
        ),
      ]),
      source: "builtin",
      category: "write",
    },
    {
      name: "edit_file",
      description: "Replace oldText with newText in a workspace text file.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("path", make_object([("type", Json::string("string"))])),
            ("oldText", make_object([("type", Json::string("string"))])),
            ("newText", make_object([("type", Json::string("string"))])),
            ("replaceAll", make_object([("type", Json::string("boolean"))])),
          ]),
        ),
        (
          "required",
          Json::array([
            Json::string("path"),
            Json::string("oldText"),
            Json::string("newText"),
          ]),
        ),
      ]),
      source: "builtin",
      category: "write",
    },
    {
      name: "list_dir",
      description: "List entries of a directory inside the workspace.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("path", make_object([("type", Json::string("string"))])),
            ("recursive", make_object([("type", Json::string("boolean"))])),
            ("maxDepth", make_object([("type", Json::string("number"))])),
          ]),
        ),
      ]),
      source: "builtin",
      category: "read",
    },
    {
      name: "glob",
      description: "Find workspace files matching a glob pattern (*, ?, **).",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("pattern", make_object([("type", Json::string("string"))])),
            ("path", make_object([("type", Json::string("string"))])),
          ]),
        ),
        ("required", Json::array([Json::string("pattern")])),
      ]),
      source: "builtin",
      category: "read",
    },
    {
      name: "grep",
      description: "Search workspace files for lines containing a substring.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("pattern", make_object([("type", Json::string("string"))])),
            ("path", make_object([("type", Json::string("string"))])),
            ("ignoreCase", make_object([("type", Json::string("boolean"))])),
            ("maxResults", make_object([("type", Json::string("number"))])),
          ]),
        ),
        ("required", Json::array([Json::string("pattern")])),
      ]),
      source: "builtin",
      category: "read",
    },
    {
      name: "shell",
      description: "Run a shell command in the workspace root.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("command", make_object([("type", Json::string("string"))])),
            ("timeoutMs", make_object([("type", Json::string("number"))])),
            ("background", make_object([("type", Json::string("boolean"))])),
          ]),
        ),
        ("required", Json::array([Json::string("command")])),
      ]),
      source: "builtin",
      category: "shell",
    },
    {
      name: "todo_write",
      description: "Normalize and record a todo list for the current task.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            (
              "todos",
              make_object([
                ("type", Json::string("array")),
                (
                  "items",
                  make_object([
                    ("type", Json::string("object")),
                    (
                      "properties",
                      make_object([
                        ("content", make_object([("type", Json::string("string"))])),
                        (
                          "status",
                          make_object([
                            ("type", Json::string("string")),
                            (
                              "enum",
                              Json::array([
                                Json::string("pending"),
                                Json::string("in_progress"),
                                Json::string("completed"),
                              ]),
                            ),
                          ]),
                        ),
                      ]),
                    ),
                    (
                      "required",
                      Json::array([
                        Json::string("content"),
                        Json::string("status"),
                      ]),
                    ),
                  ]),
                ),
              ]),
            ),
          ]),
        ),
        ("required", Json::array([Json::string("todos")])),
      ]),
      source: "builtin",
      category: "todo",
    },
    {
      name: "fetch_url",
      description: "Fetch text content from an HTTP(S) URL.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("url", make_object([("type", Json::string("string"))])),
            ("maxChars", make_object([("type", Json::string("number"))])),
          ]),
        ),
        ("required", Json::array([Json::string("url")])),
      ]),
      source: "builtin",
      category: "network",
    },
    {
      name: "image_generate",
      description: "Generate images with a configured image model and save them as session artifacts. Returns artifact metadata only.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            (
              "prompt",
              make_object([
                ("type", Json::string("string")),
                ("minLength", Json::number(1.0)),
                ("maxLength", Json::number(16000.0)),
              ]),
            ),
            ("providerId", make_object([("type", Json::string("string"))])),
            ("modelId", make_object([("type", Json::string("string"))])),
            ("size", make_object([("type", Json::string("string")), ("minLength", Json::number(1.0)), ("maxLength", Json::number(64.0))])),
            ("quality", make_object([("type", Json::string("string")), ("minLength", Json::number(1.0)), ("maxLength", Json::number(32.0))])),
            ("constraints", make_object([("type", Json::string("object"))])),
            ("providerOptions", make_object([("type", Json::string("object"))])),
            (
              "count",
              make_object([
                ("type", Json::string("integer")),
                ("minimum", Json::number(1.0)),
                ("maximum", Json::number(4.0)),
              ]),
            ),
          ]),
        ),
        ("required", Json::array([Json::string("prompt")])),
      ]),
      source: "builtin",
      category: "network",
    },
    {
      name: "Skill",
      description: "Load the full instructions and base directory of a workspace skill listed in the available skills catalog.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("skill", make_object([("type", Json::string("string"))])),
            ("args", make_object([("type", Json::string("string"))])),
          ]),
        ),
        ("required", Json::array([Json::string("skill")])),
      ]),
      source: "builtin",
      category: "read",
    },
    {
      name: "task",
      description: "Delegate a self-contained task to a subagent session and return its final text response.",
      input_schema: make_object([
        ("type", Json::string("object")),
        (
          "properties",
          make_object([
            ("prompt", make_object([("type", Json::string("string"))])),
            ("description", make_object([("type", Json::string("string"))])),
          ]),
        ),
        ("required", Json::array([Json::string("prompt")])),
      ]),
      source: "builtin",
      category: "subagent",
    },
  ]
}

pub fn find_builtin_definition(name : String) -> ToolDefinition? {
  let defs = builtin_tool_definitions()
  let mut found : ToolDefinition? = None
  let mut index = 0
  while found is None && index < defs.length() {
    if defs[index].name == name {
      found = Some(defs[index])
    }
    index = index + 1
  }
  found
}
