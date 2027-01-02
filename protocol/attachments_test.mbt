fn attach_test_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn attach_test_id(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

fn attach_test_entry(path : String, name : String) -> Json {
  attach_test_obj([
    ("kind", Json::string("file")),
    ("path", Json::string(path)),
    ("mime", Json::string("text/plain")),
    ("name", Json::string(name)),
  ])
}

fn attach_test_turn_frame(
  id : Int,
  session_id : String,
  text : String,
  attachments : Json,
) -> String {
  attach_test_obj([
    ("jsonrpc", Json::string("2.0")),
    ("id", attach_test_id(id)),
    ("method", Json::string("turn/start")),
    (
      "params",
      attach_test_obj([
        ("sessionId", Json::string(session_id)),
        (
          "input",
          attach_test_obj([
            ("text", Json::string(text)),
            ("attachments", attachments),
          ]),
        ),
      ]),
    ),
  ]).stringify()
}

async fn attach_test_emit_started(
  server : @protocol.Server,
  session_id : String,
  job : @protocol.TurnJob,
) -> Unit {
  let entries : Array[(String, Json)] = [
    ("turnId", Json::string(job.turn_id)),
    ("startedAt", @protocol.json_uint(@env.now())),
    ("inputText", Json::string(job.text)),
  ]
  if job.attachments.length() > 0 {
    entries.push((
      "attachments",
      Json::array(job.attachments.map(fn(item) { item.to_json() })),
    ))
  }
  let _ = server.emit_event(
    session_id,
    job.session_generation,
    "turn/started",
    attach_test_obj(entries),
  )
}

async test "turn attachments validate limits and restore across retry edit" {
  let root = @fs.tmpdir(prefix="moder-attach-root-")
  let workspace = @fs.tmpdir(prefix="moder-attach-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let root_norm = @platform.normalize_path(root)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  @fs.write_text(@platform.path_join(workspace_norm, "note.txt"), "attachment-body")
  @fs.write_text(@platform.path_join(workspace_norm, "second.txt"), "second-body")
  @fs.write_text(@platform.path_join(workspace_norm, "big.txt"), "a".repeat(8388609))
  @fs.write_text(@platform.path_join(root_norm, "outside.txt"), "outside")
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let _ = run_line(server, ws_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_attach\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let expected_note_path = @platform.resolve_workspace_path(workspace_norm, "note.txt")
  let start = run_line(
    server,
    attach_test_turn_frame(
      4,
      "sess_attach",
      "查看附件",
      Json::array([attach_test_entry("note.txt", "note.txt")]),
    ),
  )
  @test.assert_eq(
    json_field(json_field(start, "result"), "accepted"),
    Json::boolean(true),
  )
  let first_turn = json_string_field(json_field(start, "result"), "turnId")
  let first_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected attachment pending job")
  }
  @test.assert_eq(first_job.attachments.length(), 1)
  @test.assert_eq(first_job.attachments[0].kind, "file")
  @test.assert_eq(first_job.attachments[0].path, expected_note_path)
  @test.assert_eq(first_job.attachments[0].mime, "text/plain")
  @test.assert_eq(first_job.attachments[0].name, "note.txt")
  @test.assert_eq(first_job.goal_continuation, false)
  attach_test_emit_started(server, "sess_attach", first_job)
  server.complete_turn_for("sess_attach", first_turn, first_job.session_generation)

  let retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_attach\",\"turnId\":\"" +
    first_turn +
    "\"}}",
  )
  let retry_turn = json_string_field(json_field(retry, "result"), "turnId")
  let retry_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected retry pending job")
  }
  @test.assert_eq(retry_job.attachments.length(), 1)
  @test.assert_eq(retry_job.attachments[0].name, "note.txt")
  @test.assert_eq(retry_job.attachments[0].path, expected_note_path)
  attach_test_emit_started(server, "sess_attach", retry_job)
  server.complete_turn_for("sess_attach", retry_turn, retry_job.session_generation)

  let edit_inherit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_attach\",\"turnId\":\"" +
    retry_turn +
    "\",\"newText\":\"编辑继承附件\"}}",
  )
  let edit_inherit_turn = json_string_field(json_field(edit_inherit, "result"), "turnId")
  let edit_inherit_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected edit inherit pending job")
  }
  @test.assert_eq(edit_inherit_job.attachments.length(), 1)
  @test.assert_eq(edit_inherit_job.attachments[0].path, expected_note_path)
  attach_test_emit_started(server, "sess_attach", edit_inherit_job)
  server.complete_turn_for(
    "sess_attach",
    edit_inherit_turn,
    edit_inherit_job.session_generation,
  )

  let edit_clear = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_attach\",\"turnId\":\"" +
    edit_inherit_turn +
    "\",\"newText\":\"清空附件\",\"attachments\":[]}}",
  )
  let edit_clear_turn = json_string_field(json_field(edit_clear, "result"), "turnId")
  let edit_clear_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected edit clear pending job")
  }
  @test.assert_eq(edit_clear_job.attachments.length(), 0)
  attach_test_emit_started(server, "sess_attach", edit_clear_job)
  server.complete_turn_for(
    "sess_attach",
    edit_clear_turn,
    edit_clear_job.session_generation,
  )

  let expected_second_path = @platform.resolve_workspace_path(workspace_norm, "second.txt")
  let edit_frame = attach_test_obj([
    ("jsonrpc", Json::string("2.0")),
    ("id", attach_test_id(9)),
    ("method", Json::string("turn/edit")),
    (
      "params",
      attach_test_obj([
        ("sessionId", Json::string("sess_attach")),
        ("turnId", Json::string(edit_clear_turn)),
        ("newText", Json::string("替换附件")),
        (
          "attachments",
          Json::array([attach_test_entry("second.txt", "second.txt")]),
        ),
      ]),
    ),
  ]).stringify()
  let edit_override = run_line(server, edit_frame)
  let edit_override_turn = json_string_field(json_field(edit_override, "result"), "turnId")
  let edit_override_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected edit override pending job")
  }
  @test.assert_eq(edit_override_job.attachments.length(), 1)
  @test.assert_eq(edit_override_job.attachments[0].name, "second.txt")
  @test.assert_eq(edit_override_job.attachments[0].path, expected_second_path)
  attach_test_emit_started(server, "sess_attach", edit_override_job)
  server.complete_turn_for(
    "sess_attach",
    edit_override_turn,
    edit_override_job.session_generation,
  )

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_attach_err\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let non_array = run_line(
    server,
    attach_test_turn_frame(11, "sess_attach_err", "坏附件", attach_test_obj([])),
  )
  @test.assert_eq(json_error_code(non_array), -32602)
  @test.assert_eq(
    json_string_field(json_error(non_array), "message"),
    "invalid_params: input.attachments must be an array",
  )
  let missing_kind = run_line(
    server,
    attach_test_turn_frame(
      12,
      "sess_attach_err",
      "缺 kind",
      Json::array([attach_test_obj([("path", Json::string("note.txt"))])]),
    ),
  )
  @test.assert_eq(json_error_code(missing_kind), -32602)
  @test.assert_eq(
    json_string_field(json_field(json_error(missing_kind), "data"), "field"),
    "input",
  )
  let outside = run_line(
    server,
    attach_test_turn_frame(
      13,
      "sess_attach_err",
      "越界",
      Json::array([
        attach_test_entry(@platform.path_join(root_norm, "outside.txt"), "outside.txt"),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(outside), -32602)
  @test.assert_eq(
    json_string_field(json_field(json_error(outside), "data"), "reason"),
    "attachment path outside workspace",
  )
  let missing_file = run_line(
    server,
    attach_test_turn_frame(
      14,
      "sess_attach_err",
      "缺失文件",
      Json::array([attach_test_entry("missing.txt", "missing.txt")]),
    ),
  )
  @test.assert_eq(json_error_code(missing_file), -32602)
  @test.assert_eq(
    json_string_field(json_field(json_error(missing_file), "data"), "reason"),
    "attachment file not found: missing.txt",
  )
  let many_items : Array[Json] = []
  let mut count = 0
  while count < 17 {
    many_items.push(attach_test_entry("note.txt", "note.txt"))
    count = count + 1
  }
  let too_many = run_line(
    server,
    attach_test_turn_frame(
      15,
      "sess_attach_err",
      "过多",
      Json::array(many_items),
    ),
  )
  @test.assert_eq(json_error_code(too_many), -32009)
  @test.assert_eq(
    json_number_field(json_field(json_error(too_many), "data"), "limit"),
    16.0,
  )
  let too_large = run_line(
    server,
    attach_test_turn_frame(
      16,
      "sess_attach_err",
      "过大",
      Json::array([attach_test_entry("big.txt", "big.txt")]),
    ),
  )
  @test.assert_eq(json_error_code(too_large), -32009)
  @test.assert_eq(
    json_number_field(json_field(json_error(too_large), "data"), "limit"),
    8388608.0,
  )
  @test.assert_eq(server.take_pending_turn() is None, true)
}

fn attach_test_reason(response : Json) -> String {
  json_string_field(json_field(json_error(response), "data"), "reason")
}

async test "turn attachments enforce real paths sizes boundaries and additional dirs" {
  let root = @fs.tmpdir(prefix="moder-attach-edge-root-")
  let workspace = @fs.tmpdir(prefix="moder-attach-edge-ws-")
  let other = @fs.tmpdir(prefix="moder-attach-edge-other-")
  let outside = @fs.tmpdir(prefix="moder-attach-edge-out-")
  let workspace_norm = @platform.normalize_path(workspace)
  let other_norm = @platform.normalize_path(other)
  let outside_norm = @platform.normalize_path(outside)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace, other, outside] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  @fs.write_text(@platform.path_join(workspace_norm, "note.txt"), "edge-note")
  @fs.write_text(@platform.path_join(other_norm, "shared.txt"), "shared-body")
  let outside_file = @platform.path_join(outside_norm, "secret.txt")
  @fs.write_text(outside_file, "outside-body")
  @fs.mkdir(@platform.path_join(workspace_norm, "subdir"), recursive=true, allow_existing=true)
  @fs.write_text(
    @platform.path_join(workspace_norm, "pair_a.bin"),
    "a".repeat(5 * 1024 * 1024),
  )
  @fs.write_text(
    @platform.path_join(workspace_norm, "pair_b.bin"),
    "b".repeat(4 * 1024 * 1024),
  )
  @fs.write_text(
    @platform.path_join(workspace_norm, "exact.bin"),
    "e".repeat(8388608),
  )
  let link_path = @platform.path_join(workspace_norm, "link_out.txt")
  let symlink_ready = try {
    @fs.symlink(target=outside_file, link_path, force_symlink=true)
    true
  } catch {
    _ => false
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let _ = run_line(server, ws_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"additionalDirs\":[\"" +
    other_norm +
    "\"]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_attach_edges\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let relative_escape = run_line(
    server,
    attach_test_turn_frame(
      10,
      "sess_attach_edges",
      "相对越界",
      Json::array([attach_test_entry("../outside.txt", "outside.txt")]),
    ),
  )
  @test.assert_eq(json_error_code(relative_escape), -32602)
  @test.assert_eq(attach_test_reason(relative_escape), "attachment path outside workspace")
  let non_object = run_line(
    server,
    attach_test_turn_frame(
      11,
      "sess_attach_edges",
      "非对象",
      Json::array([Json::number(1.0, repr="1")]),
    ),
  )
  @test.assert_eq(json_error_code(non_object), -32602)
  @test.assert_eq(attach_test_reason(non_object), "attachment entry must be an object")
  let empty_kind = run_line(
    server,
    attach_test_turn_frame(
      12,
      "sess_attach_edges",
      "空 kind",
      Json::array([
        attach_test_obj([
          ("kind", Json::string("  ")),
          ("path", Json::string("note.txt")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(empty_kind), -32602)
  @test.assert_eq(attach_test_reason(empty_kind), "attachment kind must be a non-empty string")
  let number_kind = run_line(
    server,
    attach_test_turn_frame(
      13,
      "sess_attach_edges",
      "数字 kind",
      Json::array([
        attach_test_obj([
          ("kind", Json::number(1.0, repr="1")),
          ("path", Json::string("note.txt")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(number_kind), -32602)
  @test.assert_eq(attach_test_reason(number_kind), "attachment kind must be a non-empty string")
  let empty_path = run_line(
    server,
    attach_test_turn_frame(
      14,
      "sess_attach_edges",
      "空 path",
      Json::array([
        attach_test_obj([
          ("kind", Json::string("file")),
          ("path", Json::string("")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(empty_path), -32602)
  @test.assert_eq(attach_test_reason(empty_path), "attachment path must be a non-empty string")
  let number_path = run_line(
    server,
    attach_test_turn_frame(
      15,
      "sess_attach_edges",
      "数字 path",
      Json::array([
        attach_test_obj([
          ("kind", Json::string("file")),
          ("path", Json::number(1.0, repr="1")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(number_path), -32602)
  @test.assert_eq(attach_test_reason(number_path), "attachment path must be a non-empty string")
  let bad_name = run_line(
    server,
    attach_test_turn_frame(
      16,
      "sess_attach_edges",
      "数字 name",
      Json::array([
        attach_test_obj([
          ("kind", Json::string("file")),
          ("path", Json::string("note.txt")),
          ("name", Json::number(1.0, repr="1")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(bad_name), -32602)
  @test.assert_eq(attach_test_reason(bad_name), "attachment name must be a non-empty string")
  let bad_mime = run_line(
    server,
    attach_test_turn_frame(
      17,
      "sess_attach_edges",
      "数字 mime",
      Json::array([
        attach_test_obj([
          ("kind", Json::string("file")),
          ("path", Json::string("note.txt")),
          ("mime", Json::number(1.0, repr="1")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(bad_mime), -32602)
  @test.assert_eq(attach_test_reason(bad_mime), "attachment mime must be a string")
  let directory = run_line(
    server,
    attach_test_turn_frame(
      18,
      "sess_attach_edges",
      "目录",
      Json::array([attach_test_entry("subdir", "subdir")]),
    ),
  )
  @test.assert_eq(json_error_code(directory), -32602)
  @test.assert_eq(attach_test_reason(directory), "attachment must be a regular file")
  if symlink_ready {
    let symlink_out = run_line(
      server,
      attach_test_turn_frame(
        19,
        "sess_attach_edges",
        "符号链接越界",
        Json::array([attach_test_entry("link_out.txt", "link_out.txt")]),
      ),
    )
    @test.assert_eq(json_error_code(symlink_out), -32602)
    @test.assert_eq(attach_test_reason(symlink_out), "attachment path outside workspace")
  }
  let total_over = run_line(
    server,
    attach_test_turn_frame(
      20,
      "sess_attach_edges",
      "总大小超限",
      Json::array([
        attach_test_entry("pair_a.bin", "pair_a.bin"),
        attach_test_entry("pair_b.bin", "pair_b.bin"),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(total_over), -32009)
  @test.assert_eq(
    json_number_field(json_field(json_error(total_over), "data"), "limit"),
    8388608.0,
  )
  let exact_frame = attach_test_turn_frame(
    21,
    "sess_attach_edges",
    "恰好限额",
    Json::array([attach_test_entry("exact.bin", "exact.bin")]),
  )
  let exact_start = run_line(server, exact_frame)
  @test.assert_eq(
    json_field(json_field(exact_start, "result"), "accepted"),
    Json::boolean(true),
  )
  let exact_turn = json_string_field(json_field(exact_start, "result"), "turnId")
  let exact_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected exact size pending job")
  }
  @test.assert_eq(exact_job.attachments.length(), 1)
  server.complete_turn_for(
    "sess_attach_edges",
    exact_turn,
    exact_job.session_generation,
  )
  let shared_path = @platform.path_join(other_norm, "shared.txt")
  let shared_start = run_line(
    server,
    attach_test_turn_frame(
      22,
      "sess_attach_edges",
      "附加目录",
      Json::array([attach_test_entry(shared_path, "shared.txt")]),
    ),
  )
  @test.assert_eq(
    json_field(json_field(shared_start, "result"), "accepted"),
    Json::boolean(true),
  )
  let shared_turn = json_string_field(json_field(shared_start, "result"), "turnId")
  let shared_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected additional dir pending job")
  }
  @test.assert_eq(shared_job.attachments.length(), 1)
  @test.assert_eq(shared_job.attachments[0].path, shared_path)
  server.complete_turn_for(
    "sess_attach_edges",
    shared_turn,
    shared_job.session_generation,
  )
  let sixteen : Array[Json] = []
  let mut index = 0
  while index < 16 {
    sixteen.push(attach_test_entry("note.txt", "note.txt"))
    index = index + 1
  }
  let sixteen_start = run_line(
    server,
    attach_test_turn_frame(
      23,
      "sess_attach_edges",
      "恰好 16 项",
      Json::array(sixteen),
    ),
  )
  @test.assert_eq(
    json_field(json_field(sixteen_start, "result"), "accepted"),
    Json::boolean(true),
  )
  let sixteen_turn = json_string_field(json_field(sixteen_start, "result"), "turnId")
  let sixteen_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected sixteen attachment pending job")
  }
  @test.assert_eq(sixteen_job.attachments.length(), 16)
  server.complete_turn_for(
    "sess_attach_edges",
    sixteen_turn,
    sixteen_job.session_generation,
  )
  @test.assert_eq(symlink_ready, true)
}

fn attach_image_bytes(values : Array[Int]) -> Bytes {
  let bytes : Array[Byte] = []
  for value in values {
    bytes.push((value & 0xff).to_byte())
  }
  Bytes::from_array(bytes[:])
}

fn attach_png_bytes(width : Int, height : Int) -> Bytes {
  attach_image_bytes([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D,
    0x49, 0x48, 0x44, 0x52,
    (width >> 24) & 0xff, (width >> 16) & 0xff,
    (width >> 8) & 0xff, width & 0xff,
    (height >> 24) & 0xff, (height >> 16) & 0xff,
    (height >> 8) & 0xff, height & 0xff,
  ])
}

fn attach_jpeg_bytes(width : Int, height : Int) -> Bytes {
  let values = [
    0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x12,
    0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41,
    0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41,
    0xFF, 0xC0, 0x00, 0x11, 0x08,
    (height >> 8) & 0xff, height & 0xff,
    (width >> 8) & 0xff, width & 0xff,
    0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42,
  ]
  attach_image_bytes(values)
}

fn attach_gif_bytes(width : Int, height : Int) -> Bytes {
  attach_image_bytes([
    0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
    width & 0xff, (width >> 8) & 0xff,
    height & 0xff, (height >> 8) & 0xff,
  ])
}

fn attach_webp_bytes(width : Int, height : Int) -> Bytes {
  let w = width - 1
  let h = height - 1
  attach_image_bytes([
    0x52, 0x49, 0x46, 0x46,
    0x2A, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x58,
    0x0A, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00,
    w & 0xff, (w >> 8) & 0xff, (w >> 16) & 0xff,
    h & 0xff, (h >> 8) & 0xff, (h >> 16) & 0xff,
  ])
}

fn attach_image_like(
  path : String,
  mime : String,
  name : String,
  detail : String,
  forged_width : Int,
  forged_height : Int,
) -> Json {
  attach_test_obj([
    ("kind", Json::string("file")),
    ("path", Json::string(path)),
    ("mime", Json::string(mime)),
    ("name", Json::string(name)),
    ("detail", Json::string(detail)),
    ("width", Json::number(forged_width.to_double(), repr=forged_width.to_string())),
    ("height", Json::number(forged_height.to_double(), repr=forged_height.to_string())),
  ])
}

async test "turn attachments parse real image headers persist dimensions and validate detail" {
  let root = @fs.tmpdir(prefix="moder-attach-img-root-")
  let workspace = @fs.tmpdir(prefix="moder-attach-img-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
          _ => ()
        }
      }
    })
  }
  @fs.write_binary(
    @platform.to_os_path(@platform.path_join(workspace_norm, "pixel.png")),
    attach_png_bytes(64, 48),
  )
  @fs.write_binary(
    @platform.to_os_path(@platform.path_join(workspace_norm, "photo.jpg")),
    attach_jpeg_bytes(160, 120),
  )
  @fs.write_binary(
    @platform.to_os_path(@platform.path_join(workspace_norm, "anim.gif")),
    attach_gif_bytes(320, 200),
  )
  @fs.write_binary(
    @platform.to_os_path(@platform.path_join(workspace_norm, "pic.webp")),
    attach_webp_bytes(4096, 2048),
  )
  @fs.write_binary(
    @platform.to_os_path(@platform.path_join(workspace_norm, "broken.png")),
    attach_png_bytes(64, 48)[:12],
  )
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let _ = run_line(server, ws_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_attach_images\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let attachments = Json::array([
    attach_image_like("pixel.png", "image/png", "pixel.png", "high", 9999, 9999),
    attach_image_like("photo.jpg", "image/jpeg", "photo.jpg", "low", 1, 1),
    attach_image_like("anim.gif", "image/gif", "anim.gif", "auto", 0, 0),
    attach_image_like("pic.webp", "image/webp", "pic.webp", "high", 0, 0),
  ])
  let start = run_line(
    server,
    attach_test_turn_frame(4, "sess_attach_images", "检查图片", attachments),
  )
  let turn_id = json_string_field(json_field(start, "result"), "turnId")
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected image attachment job")
  }
  @test.assert_eq(job.attachments.length(), 4)
  @test.assert_eq(job.attachments[0].width, 64)
  @test.assert_eq(job.attachments[0].height, 48)
  @test.assert_eq(job.attachments[0].detail, "high")
  @test.assert_eq(job.attachments[1].width, 160)
  @test.assert_eq(job.attachments[1].height, 120)
  @test.assert_eq(job.attachments[1].detail, "low")
  @test.assert_eq(job.attachments[2].width, 320)
  @test.assert_eq(job.attachments[2].height, 200)
  @test.assert_eq(job.attachments[2].detail, "auto")
  @test.assert_eq(job.attachments[3].width, 4096)
  @test.assert_eq(job.attachments[3].height, 2048)
  @test.assert_eq(job.attachments[3].detail, "high")
  attach_test_emit_started(server, "sess_attach_images", job)
  let started_events = server
    .events("sess_attach_images")
    .filter(event => event.method_name == "turn/started")
  @test.assert_eq(started_events.length(), 1)
  let started_data = started_events[0].data
  let started_items = match json_field(started_data, "attachments") {
    Array(items) => items
    _ => []
  }
  @test.assert_eq(started_items.length(), 4)
  @test.assert_eq(json_string_field(started_items[0], "detail"), "high")
  @test.assert_eq(json_number_field(started_items[0], "width"), 64.0)
  @test.assert_eq(json_number_field(started_items[0], "height"), 48.0)
  match started_items[2] {
    Object(map) => {
      @test.assert_eq(map.get("detail") is None, true)
      @test.assert_eq(json_number_field(started_items[2], "width"), 320.0)
      @test.assert_eq(json_number_field(started_items[2], "height"), 200.0)
    }
    _ => fail("started attachment must be an object")
  }
  server.complete_turn_for("sess_attach_images", turn_id, job.session_generation)

  let broken_start = run_line(
    server,
    attach_test_turn_frame(
      5,
      "sess_attach_images",
      "损坏图片",
      Json::array([
        attach_image_like("broken.png", "image/png", "broken.png", "high", 0, 0),
      ]),
    ),
  )
  @test.assert_eq(
    json_field(json_field(broken_start, "result"), "accepted"),
    Json::boolean(true),
  )
  let broken_turn = json_string_field(json_field(broken_start, "result"), "turnId")
  let broken_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected broken image job")
  }
  @test.assert_eq(broken_job.attachments.length(), 1)
  @test.assert_eq(broken_job.attachments[0].width, 0)
  @test.assert_eq(broken_job.attachments[0].height, 0)
  @test.assert_eq(broken_job.attachments[0].detail, "high")
  attach_test_emit_started(server, "sess_attach_images", broken_job)
  let broken_events = server
    .events("sess_attach_images")
    .filter(event => event.method_name == "turn/started")
  let broken_data = broken_events[broken_events.length() - 1].data
  let broken_items = match json_field(broken_data, "attachments") {
    Array(items) => items
    _ => []
  }
  @test.assert_eq(broken_items.length(), 1)
  @test.assert_eq(json_string_field(broken_items[0], "detail"), "high")
  match broken_items[0] {
    Object(map) => {
      @test.assert_eq(map.get("width") is None, true)
      @test.assert_eq(map.get("height") is None, true)
    }
    _ => fail("broken attachment must be an object")
  }
  server.complete_turn_for(
    "sess_attach_images",
    broken_turn,
    broken_job.session_generation,
  )

  let invalid_detail = run_line(
    server,
    attach_test_turn_frame(
      6,
      "sess_attach_images",
      "非法 detail",
      Json::array([
        attach_image_like("pixel.png", "image/png", "pixel.png", "ultra", 0, 0),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(invalid_detail), -32602)
  @test.assert_eq(
    attach_test_reason(invalid_detail),
    "attachment detail must be auto|low|high",
  )
  let invalid_detail_type = run_line(
    server,
    attach_test_turn_frame(
      7,
      "sess_attach_images",
      "错误 detail 类型",
      Json::array([
        attach_test_obj([
          ("kind", Json::string("file")),
          ("path", Json::string("pixel.png")),
          ("mime", Json::string("image/png")),
          ("name", Json::string("pixel.png")),
          ("detail", Json::number(1.0, repr="1")),
        ]),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(invalid_detail_type), -32602)
  @test.assert_eq(
    attach_test_reason(invalid_detail_type),
    "attachment detail must be auto|low|high",
  )
  @test.assert_eq(server.take_pending_turn() is None, true)
}
