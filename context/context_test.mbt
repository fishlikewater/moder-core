fn make_event(
  seq : Int,
  method_name : String,
  data : Json,
) -> @session.SessionEvent {
  {
    seq: seq,
    ts: seq.to_uint64() + 1000UL,
    session_id: "sess_ctx",
    method_name: method_name,
    data: data,
  }
}

test "build_messages projects user assistant tool calls and tool results" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"读取文件\"}",
    )),
    make_event(2, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_1\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"我先读取\"},{\"type\":\"tool_call\",\"callId\":\"call_1\",\"tool\":\"read_file\",\"input\":{\"path\":\"README.md\"}}]}}",
    )),
    make_event(3, "tool/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"callId\":\"call_1\",\"tool\":\"read_file\",\"ok\":true,\"output\":\"hello\"}",
    )),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 3)
  let expected_user = @json.parse(
    "{\"role\":\"user\",\"content\":\"读取文件\"}",
  )
  assert_eq(messages[0].stringify(), expected_user.stringify())
  assert_true(messages[1].stringify().contains("\"tool_calls\""))
  assert_true(messages[1].stringify().contains("read_file"))
  assert_true(messages[2].stringify().contains("\"tool_call_id\":\"call_1\""))
  assert_true(messages[2].stringify().contains("hello"))
}

test "build_messages keeps full conversation history in its original roles" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"第一问\"}",
    )),
    make_event(2, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_1\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"第一答\"}]}}",
    )),
    make_event(3, "turn/started", @json.parse(
      "{\"turnId\":\"turn_2\",\"inputText\":\"第二问\"}",
    )),
  ]
  let full = @context.build_messages(events, "")
  assert_eq(full.length(), 3)
  let system = @context.build_system_prompt("base", "extra", events)
  assert_eq(system.contains("第一问"), false)
  assert_eq(system.contains("第一答"), false)
  assert_eq(system.contains("第二问"), false)
  assert_true(full[0].stringify().contains("\"role\":\"user\""))
  assert_true(full[0].stringify().contains("第一问"))
  assert_true(full[1].stringify().contains("\"role\":\"assistant\""))
  assert_true(full[1].stringify().contains("第一答"))
  assert_true(full[2].stringify().contains("\"role\":\"user\""))
  assert_true(full[2].stringify().contains("第二问"))
}

test "summary is an assistant context message and replaces older events" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"旧问题\"}",
    )),
    make_event(2, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_1\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"旧回答\"}]}}",
    )),
    make_event(3, "summary", @json.parse(
      "{\"summary\":\"已讨论旧问题\",\"droppedBeforeSeq\":4}",
    )),
    make_event(4, "turn/started", @json.parse(
      "{\"turnId\":\"turn_2\",\"inputText\":\"新问题\"}",
    )),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 2)
  assert_true(messages[0].stringify().contains("\"role\":\"assistant\""))
  assert_true(messages[0].stringify().contains("已讨论旧问题"))
  assert_true(messages[1].stringify().contains("新问题"))
  let system_prompt = @context.build_system_prompt("base", "extra", events)
  assert_true(system_prompt.contains("base"))
  assert_true(system_prompt.contains("extra"))
  assert_eq(system_prompt.contains("已讨论旧问题"), false)
  let (prompt, dropped) = @context.compact_prompt(events, 2)
  assert_eq(dropped, 3)
  assert_true(prompt.contains("旧问题"))
  assert_true(prompt.contains("旧回答"))
  assert_true(prompt.contains("Previous summary: 已讨论旧问题"))
  assert_true(@context.estimate_tokens("abcdefgh") > 0)
}

test "summary cutoff preserves post-summary tool call pairing" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"summarized request\"}",
    )),
    make_event(2, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_old\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"summarized response\"}]}}",
    )),
    make_event(3, "summary", @json.parse(
      "{\"summary\":\"Earlier work was summarized\",\"droppedBeforeSeq\":4}",
    )),
    make_event(4, "turn/started", @json.parse(
      "{\"turnId\":\"turn_2\",\"inputText\":\"run a tool\"}",
    )),
    make_event(5, "message/completed", @json.parse(
      "{\"turnId\":\"turn_2\",\"message\":{\"messageId\":\"msg_2\",\"role\":\"assistant\",\"parts\":[{\"type\":\"tool_call\",\"callId\":\"call_2\",\"tool\":\"read_file\",\"input\":{\"path\":\"a.txt\"}}]}}",
    )),
    make_event(6, "tool/completed", @json.parse(
      "{\"turnId\":\"turn_2\",\"callId\":\"call_2\",\"tool\":\"read_file\",\"ok\":true,\"output\":\"tool output\"}",
    )),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 4)
  assert_true(messages[0].stringify().contains("Earlier work was summarized"))
  assert_eq(messages[0].stringify().contains("summarized request"), false)
  assert_true(messages[1].stringify().contains("run a tool"))
  assert_true(messages[2].stringify().contains("\"tool_calls\""))
  assert_true(messages[2].stringify().contains("call_2"))
  assert_true(messages[3].stringify().contains("\"tool_call_id\":\"call_2\""))
  assert_true(messages[3].stringify().contains("tool output"))
}

test "build_messages completes missing tool results from legacy interrupted turns" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"run tools\"}",
    )),
    make_event(2, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_1\",\"role\":\"assistant\",\"parts\":[{\"type\":\"tool_call\",\"callId\":\"call_1\",\"tool\":\"read_file\",\"input\":{}},{\"type\":\"tool_call\",\"callId\":\"call_2\",\"tool\":\"glob\",\"input\":{}}]}}",
    )),
    make_event(3, "tool/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"callId\":\"call_1\",\"tool\":\"read_file\",\"ok\":true,\"output\":\"ok\"}",
    )),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 4)
  assert_true(messages[2].stringify().contains("\"tool_call_id\":\"call_1\""))
  assert_true(messages[3].stringify().contains("\"tool_call_id\":\"call_2\""))
  assert_true(messages[3].stringify().contains("did not complete"))
}

test "build_messages skips orphan tool results after a truncated history" {
  let events = [
    make_event(1, "tool/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"callId\":\"call_missing\",\"tool\":\"read_file\",\"ok\":true,\"output\":\"orphan\"}",
    )),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 0)
}

test "compact prompt keeps the turn boundary when recent window starts at a tool result" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_old\",\"inputText\":\"old question\"}",
    )),
    make_event(2, "message/completed", @json.parse(
      "{\"turnId\":\"turn_old\",\"message\":{\"messageId\":\"msg_old\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"old answer\"}]}}",
    )),
    make_event(3, "turn/completed", @json.parse(
      "{\"turnId\":\"turn_old\",\"stopReason\":\"end_turn\"}",
    )),
    make_event(4, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"run tools\"}",
    )),
    make_event(5, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_1\",\"role\":\"assistant\",\"parts\":[{\"type\":\"tool_call\",\"callId\":\"call_1\",\"tool\":\"read_file\",\"input\":{}}]}}",
    )),
    make_event(6, "tool/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"callId\":\"call_1\",\"tool\":\"read_file\",\"ok\":true,\"output\":\"result\"}",
    )),
    make_event(7, "message/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"message\":{\"messageId\":\"msg_2\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"done\"}]}}",
    )),
    make_event(8, "turn/completed", @json.parse(
      "{\"turnId\":\"turn_1\",\"stopReason\":\"end_turn\"}",
    )),
  ]
  let (prompt, dropped) = @context.compact_prompt(events, 3)
  assert_eq(dropped, 4)
  assert_true(prompt.contains("old question"))
  assert_true(prompt.contains("old answer"))
  assert_eq(prompt.contains("run tools"), false)
  assert_eq(prompt.contains("result"), false)
}

test "workspace instructions append to system prompt without changing base behavior" {
  let events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"问题\"}",
    )),
  ]
  let with_ws = @context.build_system_prompt_with_workspace(
    "base",
    "extra",
    events,
    "  遵循 AGENTS.md 约定  ",
    "",
  )
  assert_true(with_ws.contains("base"))
  assert_true(with_ws.contains("extra"))
  assert_true(with_ws.contains("Workspace instructions:\n遵循 AGENTS.md 约定"))
  let blank = @context.build_system_prompt_with_workspace(
    "base",
    "extra",
    events,
    "   ",
    "   ",
  )
  assert_eq(blank, @context.build_system_prompt("base", "extra", events))
  let with_skills = @context.build_system_prompt_with_workspace(
    "base",
    "extra",
    events,
    "规则",
    "Available skills:\n- deploy: Deploy checklist",
  )
  assert_true(
    with_skills.contains(
      "Workspace instructions:\n规则\n\nSkills catalog:\nAvailable skills:\n- deploy: Deploy checklist",
    ),
  )
}


test "turn attachments append model visible attachment list" {
  let events = [
    make_event(
      1,
      "turn/started",
      @json.parse(
        "{\"turnId\":\"turn_att\",\"inputText\":\"查看附件\",\"attachments\":[{\"kind\":\"file\",\"path\":\"E:/work/note.txt\",\"mime\":\"text/plain\",\"name\":\"note.txt\"}]}",
      ),
    ),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 1)
  let content = match messages[0] {
    Object(map) =>
      match map.get("content") {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
  assert_true(
    content.contains(
      "查看附件\n\nAttachments:\n- note.txt (text/plain) [file]: E:/work/note.txt",
    ),
  )
  let plain_events = [
    make_event(1, "turn/started", @json.parse(
      "{\"turnId\":\"turn_1\",\"inputText\":\"纯文本\"}",
    )),
  ]
  let plain = @context.build_messages(plain_events, "")
  assert_true(plain[0].stringify().contains("\"content\":\"纯文本\""))
  assert_eq(plain[0].stringify().contains("Attachments:"), false)
}

test "turn attachments remain structured for provider materialization" {
  let events = [
    make_event(
      1,
      "turn/started",
      @json.parse(
        "{\"turnId\":\"turn_image\",\"inputText\":\"识别图片\",\"attachments\":[{\"kind\":\"file\",\"path\":\"E:/work/photo.png\",\"mime\":\"image/png\",\"name\":\"photo.png\",\"sizeBytes\":1024}]}",
      ),
    ),
  ]
  let messages = @context.build_messages(events, "")
  assert_eq(messages.length(), 1)
  match messages[0] {
    Object(map) => {
      assert_true(map.get("attachments") is Some(Array(_)))
      assert_true(messages[0].stringify().contains("image/png"))
      assert_true(messages[0].stringify().contains("photo.png"))
      assert_eq(messages[0].stringify().contains("data:image"), false)
    }
    _ => fail("expected structured user message")
  }
}
