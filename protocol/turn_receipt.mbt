fn canonical_turn_json(value : Json) -> String {
  match value {
    Object(fields) => {
      let keys : Array[String] = []
      for key, _ in fields { keys.push(key) }
      keys.sort()
      let parts : Array[String] = []
      for key in keys {
        if fields.get(key) is Some(item) {
          parts.push(Json::string(key).stringify() + ":" + canonical_turn_json(item))
        }
      }
      "{" + parts.join(",").to_string() + "}"
    }
    Array(items) => "[" + items.map(item => canonical_turn_json(item)).join(",").to_string() + "]"
    _ => value.stringify()
  }
}

fn turn_rotate(value : UInt, bits : Int) -> UInt {
  (value >> bits) | (value << (32 - bits))
}

fn sha256_words(text : String) -> Array[UInt] {
  let input = @utf8.encode(text)
  let bytes : Array[UInt] = []
  for index in 0..<input.length() { bytes.push(input[index].to_int().reinterpret_as_uint()) }
  let bit_length = input.length().to_uint64() * 8UL
  bytes.push(128U)
  while bytes.length() % 64 != 56 { bytes.push(0U) }
  let mut shift = 56
  while shift >= 0 {
    bytes.push(((bit_length >> shift) & 255UL).to_uint())
    shift -= 8
  }
  let constants : Array[UInt] = [
    0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U, 0x923f82a4U, 0xab1c5ed5U,
    0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU, 0x9bdc06a7U, 0xc19bf174U,
    0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU, 0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU,
    0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U, 0xc6e00bf3U, 0xd5a79147U, 0x06ca6351U, 0x14292967U,
    0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU, 0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U,
    0xa2bfe8a1U, 0xa81a664bU, 0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U,
    0x19a4c116U, 0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU, 0x682e6ff3U,
    0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U, 0x90befffaU, 0xa4506cebU, 0xbef9a3f7U, 0xc67178f2U,
  ]
  let hash : Array[UInt] = [
    0x6a09e667U, 0xbb67ae85U, 0x3c6ef372U, 0xa54ff53aU,
    0x510e527fU, 0x9b05688cU, 0x1f83d9abU, 0x5be0cd19U,
  ]
  let mut offset = 0
  while offset < bytes.length() {
    let words : Array[UInt] = Array::make(64, 0U)
    for index in 0..<16 {
      let start = offset + index * 4
      words[index] = (bytes[start] << 24) | (bytes[start + 1] << 16) |
        (bytes[start + 2] << 8) | bytes[start + 3]
    }
    for index in 16..<64 {
      let first = words[index - 15]
      let second = words[index - 2]
      let small_a = turn_rotate(first, 7) ^ turn_rotate(first, 18) ^ (first >> 3)
      let small_b = turn_rotate(second, 17) ^ turn_rotate(second, 19) ^ (second >> 10)
      words[index] = words[index - 16] + small_a + words[index - 7] + small_b
    }
    let mut state = hash.copy()
    for index in 0..<64 {
      let big_e = turn_rotate(state[4], 6) ^ turn_rotate(state[4], 11) ^ turn_rotate(state[4], 25)
      let choice = (state[4] & state[5]) ^ ((state[4] ^ 0xffffffffU) & state[6])
      let first = state[7] + big_e + choice + constants[index] + words[index]
      let big_a = turn_rotate(state[0], 2) ^ turn_rotate(state[0], 13) ^ turn_rotate(state[0], 22)
      let majority = (state[0] & state[1]) ^ (state[0] & state[2]) ^ (state[1] & state[2])
      let second = big_a + majority
      state = [first + second, state[0], state[1], state[2], state[3] + first, state[4], state[5], state[6]]
    }
    for index in 0..<8 { hash[index] = hash[index] + state[index] }
    offset += 64
  }
  hash
}

fn turn_digest(text : String) -> String {
  sha256_words(text).map(word => word.to_string()).join(".").to_string()
}

pub fn sha256_hex(text : String) -> String {
  let hex_chars = "0123456789abcdef".to_array()
  let builder = StringBuilder()
  for word in sha256_words(text) {
    let mut shift = 28
    while shift >= 0 {
      let digit = ((word >> shift) & 15U).reinterpret_as_int()
      builder.write_char(hex_chars[digit])
      shift -= 4
    }
  }
  builder.to_string()
}

fn turn_key(params : Map[String, Json]) -> (String?, String?) {
  match params.get("idempotencyKey") {
    None => (None, None)
    Some(String(key)) if !key.trim().is_empty() && key.length() <= 128 &&
      !key.contains("\n") && !key.contains("\r") => (Some(key), None)
    _ => (None, Some("idempotencyKey must be a non-empty string up to 128 characters"))
  }
}

fn turn_fingerprint(params : Map[String, Json]) -> String {
  let explicit = params.copy()
  explicit.remove("idempotencyKey")
  turn_digest(canonical_turn_json(Json::object(explicit)))
}

fn Server::replay_turn_receipt(
  self : Server, id : Json, session_id : String, method_name : String, params : Map[String, Json],
) -> Json? {
  let key = match turn_key(params) {
    (Some(value), _) => value
    (_, Some(reason)) => return Some(invalid_params_response(
      id, "idempotencyKey", reason, "invalid_params: " + reason,
    ))
    _ => return None
  }
  guard self.store.turn_receipt(session_id, turn_digest(key)) is Some(Object(receipt)) else { return None }
  if receipt.get("method") != Some(Json::string(method_name)) ||
    receipt.get("fingerprint") != Some(Json::string(turn_fingerprint(params))) {
    return Some(invalid_params_response(
      id, "idempotencyKey", "key used for a different request",
      "invalid_params: idempotencyKey was already used with a different turn request",
    ))
  }
  guard receipt.get("turnId") is Some(turn_id) else { return None }
  Some(success_response(id, make_object([
    ("turnId", turn_id), ("sessionId", Json::string(session_id)),
    ("accepted", Json::boolean(true)), ("replayed", Json::boolean(true)),
  ])))
}

fn turn_receipt_entry(
  params : Map[String, Json], method_name : String, turn_id : String,
) -> (String, Json)? {
  guard turn_key(params) is (Some(key), _) else { return None }
  Some((turn_digest(key), make_object([
    ("method", Json::string(method_name)), ("fingerprint", Json::string(turn_fingerprint(params))),
    ("turnId", Json::string(turn_id)),
  ])))
}

fn Server::check_turn_revision(
  self : Server, id : Json, session_id : String, params : Map[String, Json],
) -> Json? {
  guard params.get("historyRevision") is Some(value) else { return None }
  let requested = match parse_integer(value) {
    Some(number) if number >= 0 => number
    _ => return Some(invalid_params_response(
      id, "historyRevision", "expected non-negative integer",
      "invalid_params: historyRevision must be a non-negative integer",
    ))
  }
  let current = self.store.history_revision(session_id)
  if requested == current { return None }
  let fields : Map[String, Json] = Map([
    ("sessionId", Json::string(session_id)), ("historyRevision", json_int(current)),
    ("resyncRequired", Json::boolean(true)),
  ])
  if self.store.rewritten_from_seq(session_id) is Some(seq) { fields.set("rewrittenFromSeq", json_int(seq)) }
  Some(error_response(id, err_turn_conflict, "history_revision_conflict: reload session history", Json::object(fields)))
}
