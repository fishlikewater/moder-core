pub(all) enum TokenCounterProfile {
  GenericV1
  CompactV1
  DenseV1
}

pub fn TokenCounterProfile::from_name(name : String) -> TokenCounterProfile {
  if name == "compact-v1" {
    CompactV1
  } else if name == "dense-v1" {
    DenseV1
  } else {
    GenericV1
  }
}

pub fn TokenCounterProfile::name(self : TokenCounterProfile) -> String {
  match self {
    GenericV1 => "generic-v1"
    CompactV1 => "compact-v1"
    DenseV1 => "dense-v1"
  }
}

fn is_cjk_or_fullwidth(code : Int) -> Bool {
  (code >= 0x2E80 && code <= 0x9FFF) ||
  (code >= 0xF900 && code <= 0xFAFF) ||
  (code >= 0xFE30 && code <= 0xFE4F) ||
  (code >= 0xFF00 && code <= 0xFFEF) ||
  (code >= 0x20000 && code <= 0x2FA1F)
}

fn text_class_units(
  profile : TokenCounterProfile,
  class_id : Int,
) -> Int {
  match profile {
    GenericV1 =>
      if class_id == 0 {
        8
      } else if class_id == 1 {
        2
      } else if class_id == 2 {
        5
      } else {
        1
      }
    CompactV1 =>
      if class_id == 0 {
        6
      } else if class_id == 1 {
        1
      } else if class_id == 2 {
        4
      } else {
        1
      }
    DenseV1 =>
      if class_id == 0 {
        10
      } else if class_id == 1 {
        3
      } else if class_id == 2 {
        6
      } else {
        1
      }
  }
}

pub fn count_text_tokens(
  text : String,
  profile : TokenCounterProfile,
) -> Int {
  let mut units = 0
  for ch in text.iter() {
    let code = ch.to_int()
    let class_id = if ch.is_whitespace() {
      3
    } else if ch.is_ascii_alphabetic() || ch.is_ascii_digit() {
      1
    } else if ch.is_ascii_punctuation() {
      2
    } else if is_cjk_or_fullwidth(code) {
      0
    } else {
      1
    }
    units += text_class_units(profile, class_id)
  }
  if units <= 0 {
    0
  } else {
    (units + 7) / 8
  }
}

fn scale_image_dimension(value : Int) -> Int {
  if value <= 0 || value > 1000000 {
    1
  } else {
    value
  }
}

fn high_detail_tiles(width : Int, height : Int) -> Int {
  let mut eff_w = scale_image_dimension(width)
  let mut eff_h = scale_image_dimension(height)
  let longest = if eff_w > eff_h { eff_w } else { eff_h }
  if longest > 2048 {
    let scaled_w = eff_w * 2048 / longest
    let scaled_h = eff_h * 2048 / longest
    eff_w = if scaled_w < 1 { 1 } else { scaled_w }
    eff_h = if scaled_h < 1 { 1 } else { scaled_h }
  }
  let shortest = if eff_w < eff_h { eff_w } else { eff_h }
  if shortest > 768 {
    let scaled_w = eff_w * 768 / shortest
    let scaled_h = eff_h * 768 / shortest
    eff_w = if scaled_w < 1 { 1 } else { scaled_w }
    eff_h = if scaled_h < 1 { 1 } else { scaled_h }
  }
  let columns = (eff_w + 511) / 512
  let rows = (eff_h + 511) / 512
  let tiles = columns * rows
  if tiles < 1 { 1 } else { tiles }
}

pub fn count_image_tokens(
  width : Int,
  height : Int,
  detail : String,
  profile : TokenCounterProfile,
) -> Int {
  let normalized = @model.normalize_image_detail(detail)
  let low = match profile {
    GenericV1 => 256
    CompactV1 => 192
    DenseV1 => 320
  }
  let tile_cost = match profile {
    GenericV1 => 170
    CompactV1 => 144
    DenseV1 => 204
  }
  let use_high = if normalized == "high" {
    true
  } else if normalized == "low" {
    false
  } else {
    let scaled_w = scale_image_dimension(width)
    let scaled_h = scale_image_dimension(height)
    let longest = if scaled_w > scaled_h { scaled_w } else { scaled_h }
    let shortest = if scaled_w < scaled_h { scaled_w } else { scaled_h }
    longest >= 1024 || shortest >= 768
  }
  if !use_high {
    return low
  }
  let tiles = high_detail_tiles(width, height)
  let total = low + tile_cost * tiles
  if total > 4096 {
    4096
  } else if total < low {
    low
  } else {
    total
  }
}
