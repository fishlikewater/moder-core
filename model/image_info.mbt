pub(all) struct ImageDimensions {
  width : Int
  height : Int
}

let max_image_dimension : Int = 1000000
let jpeg_header_scan_limit : Int = 1048576

fn image_byte(bytes : Bytes, index : Int) -> Int {
  if index < 0 || index >= bytes.length().to_int() {
    -1
  } else {
    bytes.at(index.to_int()).to_int()
  }
}

fn image_uint16_le(bytes : Bytes, index : Int) -> Int {
  image_byte(bytes, index) | (image_byte(bytes, index + 1) << 8)
}

fn image_uint16_be(bytes : Bytes, index : Int) -> Int {
  (image_byte(bytes, index) << 8) | image_byte(bytes, index + 1)
}

fn image_uint24_le(bytes : Bytes, index : Int) -> Int {
  image_byte(bytes, index) | (image_byte(bytes, index + 1) << 8) |
  (image_byte(bytes, index + 2) << 16)
}

fn image_uint32_be(bytes : Bytes, index : Int) -> Int {
  (image_byte(bytes, index) << 24) | (image_byte(bytes, index + 1) << 16) |
  (image_byte(bytes, index + 2) << 8) | image_byte(bytes, index + 3)
}

fn image_uint32_le(bytes : Bytes, index : Int) -> Int {
  image_byte(bytes, index) | (image_byte(bytes, index + 1) << 8) |
  (image_byte(bytes, index + 2) << 16) | (image_byte(bytes, index + 3) << 24)
}

fn valid_image_dimensions(width : Int, height : Int) -> ImageDimensions? {
  if width <= 0 || height <= 0 || width > max_image_dimension ||
    height > max_image_dimension {
    None
  } else {
    Some({ width, height })
  }
}

fn parse_png_dimensions(bytes : Bytes) -> ImageDimensions? {
  let length = bytes.length().to_int()
  if length < 24 || image_byte(bytes, 0) != 0x89 || image_byte(bytes, 1) != 0x50 ||
    image_byte(bytes, 2) != 0x4E || image_byte(bytes, 3) != 0x47 ||
    image_byte(bytes, 4) != 0x0D || image_byte(bytes, 5) != 0x0A ||
    image_byte(bytes, 6) != 0x1A || image_byte(bytes, 7) != 0x0A {
    return None
  }
  if image_uint32_be(bytes, 8) != 13 || image_byte(bytes, 12) != 0x49 ||
    image_byte(bytes, 13) != 0x48 || image_byte(bytes, 14) != 0x44 ||
    image_byte(bytes, 15) != 0x52 {
    return None
  }
  valid_image_dimensions(
    image_uint32_be(bytes, 16),
    image_uint32_be(bytes, 20),
  )
}

fn parse_gif_dimensions(bytes : Bytes) -> ImageDimensions? {
  let length = bytes.length().to_int()
  if length < 10 || image_byte(bytes, 0) != 0x47 || image_byte(bytes, 1) != 0x49 ||
    image_byte(bytes, 2) != 0x46 || image_byte(bytes, 3) != 0x38 {
    return None
  }
  let version = image_byte(bytes, 4)
  let variant = image_byte(bytes, 5)
  if version != 0x37 && version != 0x39 {
    return None
  }
  if variant != 0x61 {
    return None
  }
  valid_image_dimensions(
    image_uint16_le(bytes, 6),
    image_uint16_le(bytes, 8),
  )
}

fn jpeg_is_sof_marker(marker : Int) -> Bool {
  marker == 0xC0 || marker == 0xC1 || marker == 0xC2 || marker == 0xC3 ||
  marker == 0xC5 || marker == 0xC6 || marker == 0xC7 || marker == 0xC9 ||
  marker == 0xCA || marker == 0xCB || marker == 0xCD || marker == 0xCE ||
  marker == 0xCF
}

fn parse_jpeg_dimensions(bytes : Bytes) -> ImageDimensions? {
  let length = bytes.length().to_int()
  if length < 4 || image_byte(bytes, 0) != 0xFF || image_byte(bytes, 1) != 0xD8 {
    return None
  }
  let scan_limit = if length < jpeg_header_scan_limit {
    length
  } else {
    jpeg_header_scan_limit
  }
  let mut index = 2
  while index + 1 < scan_limit {
    if image_byte(bytes, index) != 0xFF {
      return None
    }
    while index < scan_limit && image_byte(bytes, index) == 0xFF {
      index += 1
    }
    if index >= scan_limit {
      return None
    }
    let marker = image_byte(bytes, index)
    index += 1
    if marker == 0xD9 || marker == 0xDA {
      return None
    }
    if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
      continue
    }
    if marker == 0x00 || index + 1 >= scan_limit {
      return None
    }
    let segment_length = image_uint16_be(bytes, index)
    if segment_length < 2 || index + segment_length > scan_limit {
      return None
    }
    if jpeg_is_sof_marker(marker) {
      if segment_length < 7 {
        return None
      }
      let height = image_uint16_be(bytes, index + 3)
      let width = image_uint16_be(bytes, index + 5)
      return valid_image_dimensions(width, height)
    }
    index += segment_length
  }
  None
}

fn parse_webp_dimensions(bytes : Bytes) -> ImageDimensions? {
  let length = bytes.length().to_int()
  if length < 16 || image_byte(bytes, 0) != 0x52 || image_byte(bytes, 1) != 0x49 ||
    image_byte(bytes, 2) != 0x46 || image_byte(bytes, 3) != 0x46 ||
    image_byte(bytes, 8) != 0x57 || image_byte(bytes, 9) != 0x45 ||
    image_byte(bytes, 10) != 0x42 || image_byte(bytes, 11) != 0x50 {
    return None
  }
  let chunk = [
    image_byte(bytes, 12),
    image_byte(bytes, 13),
    image_byte(bytes, 14),
    image_byte(bytes, 15),
  ]
  if chunk[0] == 0x56 && chunk[1] == 0x50 && chunk[2] == 0x38 &&
    chunk[3] == 0x58 {
    if length < 30 || image_uint32_le(bytes, 16) < 10 {
      return None
    }
    return valid_image_dimensions(
      image_uint24_le(bytes, 24) + 1,
      image_uint24_le(bytes, 27) + 1,
    )
  }
  if chunk[0] == 0x56 && chunk[1] == 0x50 && chunk[2] == 0x38 &&
    chunk[3] == 0x4C {
    if length < 25 || image_uint32_le(bytes, 16) < 5 ||
      image_byte(bytes, 20) != 0x2F {
      return None
    }
    let bits = image_uint32_le(bytes, 21)
    let width = (bits & 0x3FFF) + 1
    let height = ((bits >> 14) & 0x3FFF) + 1
    return valid_image_dimensions(width, height)
  }
  if chunk[0] == 0x56 && chunk[1] == 0x50 && chunk[2] == 0x38 &&
    chunk[3] == 0x20 {
    if length < 30 || image_uint32_le(bytes, 16) < 10 ||
      image_byte(bytes, 23) != 0x9D ||
      image_byte(bytes, 24) != 0x01 || image_byte(bytes, 25) != 0x2A {
      return None
    }
    let width = image_uint16_le(bytes, 26) & 0x3FFF
    let height = image_uint16_le(bytes, 28) & 0x3FFF
    return valid_image_dimensions(width, height)
  }
  None
}

pub fn parse_image_dimensions(bytes : Bytes) -> ImageDimensions? {
  if bytes.length().to_int() < 4 {
    return None
  }
  let first = image_byte(bytes, 0)
  if first == 0x89 {
    parse_png_dimensions(bytes)
  } else if first == 0x47 {
    parse_gif_dimensions(bytes)
  } else if first == 0xFF {
    parse_jpeg_dimensions(bytes)
  } else if first == 0x52 {
    parse_webp_dimensions(bytes)
  } else {
    None
  }
}

pub fn normalize_image_detail(detail : String) -> String {
  if detail == "low" || detail == "high" {
    detail
  } else {
    "auto"
  }
}

pub fn effective_image_detail(provider_kind : String, detail : String) -> String {
  if provider_kind == "anthropic" {
    "auto"
  } else {
    normalize_image_detail(detail)
  }
}
