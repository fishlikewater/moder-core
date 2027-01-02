fn image_test_bytes(values : Array[Int]) -> Bytes {
  let bytes : Array[Byte] = []
  for value in values {
    bytes.push((value & 0xff).to_byte())
  }
  Bytes::from_array(bytes[:])
}

fn image_test_u32_be(value : Int) -> Array[Int] {
  [
    (value >> 24) & 0xff,
    (value >> 16) & 0xff,
    (value >> 8) & 0xff,
    value & 0xff,
  ]
}

fn image_test_u32_le(value : Int) -> Array[Int] {
  [
    value & 0xff,
    (value >> 8) & 0xff,
    (value >> 16) & 0xff,
    (value >> 24) & 0xff,
  ]
}

fn image_test_png(width : Int, height : Int) -> Array[Int] {
  let values = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  ]
  values.push(0)
  values.push(0)
  values.push(0)
  values.push(13)
  values.push(0x49)
  values.push(0x48)
  values.push(0x44)
  values.push(0x52)
  for byte in image_test_u32_be(width) {
    values.push(byte)
  }
  for byte in image_test_u32_be(height) {
    values.push(byte)
  }
  values
}

fn image_test_gif(width : Int, height : Int) -> Array[Int] {
  [
    0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
    width & 0xff, (width >> 8) & 0xff,
    height & 0xff, (height >> 8) & 0xff,
  ]
}

fn image_test_jpeg(width : Int, height : Int) -> Array[Int] {
  let values = [
    0xFF, 0xD8,
    0xFF, 0xE0, 0x00, 0x10,
  ]
  let mut fill = 0
  while fill < 14 {
    values.push(0x41)
    fill += 1
  }
  values.push(0xFF)
  values.push(0xC0)
  values.push(0x00)
  values.push(0x11)
  values.push(0x08)
  values.push((height >> 8) & 0xff)
  values.push(height & 0xff)
  values.push((width >> 8) & 0xff)
  values.push(width & 0xff)
  fill = 0
  while fill < 10 {
    values.push(0x42)
    fill += 1
  }
  values
}

fn image_test_webp_vp8(width : Int, height : Int) -> Array[Int] {
  let values = [
    0x52, 0x49, 0x46, 0x46,
    0x22, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x20,
    0x0A, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
    0x9D, 0x01, 0x2A,
    width & 0xff, (width >> 8) & 0xff,
    height & 0xff, (height >> 8) & 0xff,
  ]
  values
}

fn image_test_webp_vp8l(width : Int, height : Int) -> Array[Int] {
  let bits = (width - 1) | ((height - 1) << 14)
  let values = [
    0x52, 0x49, 0x46, 0x46,
    0x15, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x4C,
    0x05, 0x00, 0x00, 0x00,
    0x2F,
  ]
  for byte in image_test_u32_le(bits) {
    values.push(byte)
  }
  values
}

fn image_test_webp_vp8x(width : Int, height : Int) -> Array[Int] {
  let values = [
    0x52, 0x49, 0x46, 0x46,
    0x2A, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x58,
    0x0A, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00,
  ]
  let w = width - 1
  let h = height - 1
  values.push(w & 0xff)
  values.push((w >> 8) & 0xff)
  values.push((w >> 16) & 0xff)
  values.push(h & 0xff)
  values.push((h >> 8) & 0xff)
  values.push((h >> 16) & 0xff)
  values
}

test "parse_image_dimensions reads real PNG GIF JPEG and WebP headers" {
  let png = @model.parse_image_dimensions(image_test_bytes(image_test_png(64, 48)))
  match png {
    Some(dim) => {
      assert_eq(dim.width, 64)
      assert_eq(dim.height, 48)
    }
    None => fail("expected PNG dimensions")
  }
  let gif = @model.parse_image_dimensions(image_test_bytes(image_test_gif(320, 200)))
  match gif {
    Some(dim) => {
      assert_eq(dim.width, 320)
      assert_eq(dim.height, 200)
    }
    None => fail("expected GIF dimensions")
  }
  let jpeg = @model.parse_image_dimensions(image_test_bytes(image_test_jpeg(160, 120)))
  match jpeg {
    Some(dim) => {
      assert_eq(dim.width, 160)
      assert_eq(dim.height, 120)
    }
    None => fail("expected JPEG dimensions")
  }
  let vp8 = @model.parse_image_dimensions(image_test_bytes(image_test_webp_vp8(640, 480)))
  match vp8 {
    Some(dim) => {
      assert_eq(dim.width, 640)
      assert_eq(dim.height, 480)
    }
    None => fail("expected VP8 dimensions")
  }
  let vp8l = @model.parse_image_dimensions(image_test_bytes(image_test_webp_vp8l(100, 50)))
  match vp8l {
    Some(dim) => {
      assert_eq(dim.width, 100)
      assert_eq(dim.height, 50)
    }
    None => fail("expected VP8L dimensions")
  }
  let vp8x = @model.parse_image_dimensions(image_test_bytes(image_test_webp_vp8x(4096, 2048)))
  match vp8x {
    Some(dim) => {
      assert_eq(dim.width, 4096)
      assert_eq(dim.height, 2048)
    }
    None => fail("expected VP8X dimensions")
  }
}

test "parse_image_dimensions rejects truncated forged and zero-sized headers" {
  let png = image_test_png(64, 48)
  let truncated_png : Array[Int] = []
  let mut index = 0
  while index < png.length() - 1 {
    truncated_png.push(png[index])
    index += 1
  }
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(truncated_png)) is None,
    true,
  )
  let wrong_chunk = image_test_png(64, 48)
  wrong_chunk[12] = 0x58
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(wrong_chunk)) is None,
    true,
  )
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(image_test_png(0, 48))) is None,
    true,
  )
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(image_test_gif(0, 10))) is None,
    true,
  )
  let wrong_gif = image_test_gif(10, 10)
  wrong_gif[4] = 0x30
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(wrong_gif)) is None,
    true,
  )
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(image_test_jpeg(0, 120))) is None,
    true,
  )
  let no_sof = image_test_jpeg(160, 120)
  no_sof[21] = 0xE1
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(no_sof)) is None,
    true,
  )
  let trimmed = image_test_jpeg(160, 120)
  let truncated_jpeg : Array[Int] = []
  index = 0
  while index < 24 {
    truncated_jpeg.push(trimmed[index])
    index += 1
  }
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(truncated_jpeg)) is None,
    true,
  )
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes([0x00, 0x01, 0x02, 0x03])) is None,
    true,
  )
  let truncated_webp : Array[Int] = []
  let vp8x = image_test_webp_vp8x(4096, 2048)
  index = 0
  while index < 24 {
    truncated_webp.push(vp8x[index])
    index += 1
  }
  assert_eq(
    @model.parse_image_dimensions(image_test_bytes(truncated_webp)) is None,
    true,
  )
}

test "effective_image_detail forces auto for Anthropic and preserves explicit details" {
  assert_eq(@model.effective_image_detail("openai-compatible", "high"), "high")
  assert_eq(@model.effective_image_detail("openai-responses", "low"), "low")
  assert_eq(@model.effective_image_detail("openai-compatible", "auto"), "auto")
  assert_eq(@model.effective_image_detail("openai-compatible", "other"), "auto")
  assert_eq(@model.effective_image_detail("anthropic", "high"), "auto")
}
