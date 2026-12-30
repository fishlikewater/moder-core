pub fn plan_compaction(
  events : Array[@session.SessionEvent],
  target_tokens : Int,
  prompt_tokens : Int,
  force : Bool,
) -> (String, Int)? {
  let previous = match latest_summary(events) { Some((_, cutoff)) => cutoff; None => 0 }
  let mut remaining = 0
  for event in events {
    if event.seq >= previous && event.method_name != "summary" {
      if flatten_event_for_summary(event) is Some(line) { remaining += estimate_tokens(line) }
    }
  }
  let mut cutoff = previous
  let mut consumed = 0
  let mut open_turn = false
  let mut seen_content = false
  let mut stopped = false
  for event in events {
    if event.seq < previous { continue }
    if event.method_name == "turn/started" {
      if !force && cutoff > previous && remaining - consumed <= target_tokens {
        stopped = true
        break
      }
      if seen_content && (force || remaining - consumed > target_tokens) {
        cutoff = event.seq
      }
      open_turn = true
    } else if event.method_name == "turn/completed" {
      open_turn = false
    }
    if event.method_name != "summary" && flatten_event_for_summary(event) is Some(line) {
      consumed += estimate_tokens(line)
      seen_content = true
    }
  }
  if !stopped && !open_turn && seen_content && (force || remaining > target_tokens) && !events.is_empty() {
    cutoff = events[events.length() - 1].seq + 1
  }
  if cutoff <= previous || prompt_tokens <= 0 { return None }
  let mut prompt_size = 32
  if latest_summary(events) is Some((summary, _)) { prompt_size += estimate_tokens(summary) + 8 }
  let mut feasible = previous
  let mut has_new_content = false
  for event in events {
    if event.seq < previous || event.seq >= cutoff { continue }
    if event.method_name == "turn/started" && has_new_content && prompt_size <= prompt_tokens && event.seq > previous {
      feasible = event.seq
    }
    if event.method_name != "summary" && flatten_event_for_summary(event) is Some(line) {
      has_new_content = true
      let length = if event.method_name == "tool/completed" && line.length() > 2048 { 2048 + 24 } else { line.length() }
      prompt_size += (length + 4) / 4
    }
  }
  let selected = if prompt_size <= prompt_tokens { cutoff } else { feasible }
  if selected <= previous { return None }
  let prompt = render_compaction(events, selected, prompt_tokens)
  if prompt.is_empty() { None } else { Some((prompt, selected)) }
}
