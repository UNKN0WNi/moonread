/// 漫画图像头解析：PNG / JPEG / WebP（含 VP8 / VP8L / VP8X）以及 GIF。
///
/// 只读文件头中的尺寸，不做完整解码；结果填充 `ComicPage.width_hint/height_hint`，
/// 供跨页判定与缩放策略使用。无法识别或截断时返回 None，由调用方保留 0 提示。

///|
fn byte_at(b : Array[Int32], i : Int32) -> Int32 {
  if i < 0 || i >= b.length() {
    0
  } else {
    b[i] & 0xff
  }
}

///|
fn be16(b : Array[Int32], i : Int32) -> Int32 {
  (byte_at(b, i) << 8) | byte_at(b, i + 1)
}

///|
fn be32(b : Array[Int32], i : Int32) -> Int32 {
  (byte_at(b, i) << 24) |
  (byte_at(b, i + 1) << 16) |
  (byte_at(b, i + 2) << 8) |
  byte_at(b, i + 3)
}

///|
fn le16(b : Array[Int32], i : Int32) -> Int32 {
  byte_at(b, i) | (byte_at(b, i + 1) << 8)
}

///|
fn le24(b : Array[Int32], i : Int32) -> Int32 {
  byte_at(b, i) | (byte_at(b, i + 1) << 8) | (byte_at(b, i + 2) << 16)
}

///|
fn match_bytes(b : Array[Int32], at : Int32, sig : Array[Int32]) -> Bool {
  if at < 0 || at + sig.length() > b.length() {
    return false
  }
  let mut i = 0
  while i < sig.length() {
    if byte_at(b, at + i) != sig[i] {
      return false
    }
    i = i + 1
  }
  true
}

///|
fn png_size(b : Array[Int32]) -> (Double, Double)? {
  let sig : Array[Int32] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
  if !match_bytes(b, 0, sig) || b.length() < 24 {
    return None
  }
  // 第一个 chunk 必须是 IHDR：长度(4) + "IHDR"(4) + width(4) + height(4)
  if !match_bytes(b, 12, [0x49, 0x48, 0x44, 0x52]) {
    return None
  }
  let w = be32(b, 16)
  let h = be32(b, 20)
  if w <= 0 || h <= 0 {
    None
  } else {
    Some((w.to_double(), h.to_double()))
  }
}

///|
fn jpeg_size(b : Array[Int32]) -> (Double, Double)? {
  if b.length() < 4 || byte_at(b, 0) != 0xff || byte_at(b, 1) != 0xd8 {
    return None
  }
  let mut i = 2
  while i + 3 < b.length() {
    if byte_at(b, i) != 0xff {
      i = i + 1
      continue
    }
    // 跳过填充 0xFF
    let mut m = byte_at(b, i + 1)
    let mut j = i + 1
    while m == 0xff && j + 1 < b.length() {
      j = j + 1
      m = byte_at(b, j)
    }
    if m == 0xd8 || m == 0xd9 || (m >= 0xd0 && m <= 0xd7) || m == 0x01 {
      i = j + 1
      continue
    }
    if j + 2 >= b.length() {
      return None
    }
    let seg_len = be16(b, j + 1)
    if seg_len < 2 {
      return None
    }
    // SOF0..SOF15，排除 DHT(C4)、JPG(C8)、DAC(CC)
    let is_sof = m >= 0xc0 && m <= 0xcf && m != 0xc4 && m != 0xc8 && m != 0xcc
    if is_sof {
      if j + 8 >= b.length() {
        return None
      }
      let h = be16(b, j + 4)
      let w = be16(b, j + 6)
      if w > 0 && h > 0 {
        return Some((w.to_double(), h.to_double()))
      }
      return None
    }
    if m == 0xda {
      // SOS 之后是熵编码数据，不会再有 SOF
      return None
    }
    i = j + 1 + seg_len
  }
  None
}

///|
fn webp_size(b : Array[Int32]) -> (Double, Double)? {
  if b.length() < 20 ||
    !match_bytes(b, 0, [0x52, 0x49, 0x46, 0x46]) ||
    !match_bytes(b, 8, [0x57, 0x45, 0x42, 0x50]) {
    return None
  }
  // 第一个 chunk: FourCC(4) + size(4) + payload
  let w : Int32 = if match_bytes(b, 12, [0x56, 0x50, 0x38, 0x20]) {
    // VP8 lossy: frame tag(3) + start code 9D 01 2A(3) + width(2) + height(2)
    if b.length() < 30 ||
      byte_at(b, 23) != 0x9d ||
      byte_at(b, 24) != 0x01 ||
      byte_at(b, 25) != 0x2a {
      return None
    }
    let w = le16(b, 26) & 0x3fff
    let h = le16(b, 28) & 0x3fff
    if w > 0 && h > 0 {
      return Some((w.to_double(), h.to_double()))
    }
    return None
  } else if match_bytes(b, 12, [0x56, 0x50, 0x38, 0x4c]) {
    // VP8L: signature 0x2F, then 4 bytes bit-packed
    if b.length() < 25 || byte_at(b, 20) != 0x2f {
      return None
    }
    let b1 = byte_at(b, 21)
    let b2 = byte_at(b, 22)
    let b3 = byte_at(b, 23)
    let b4 = byte_at(b, 24)
    let w = 1 + (b1 | ((b2 & 0x3f) << 8))
    let h = 1 + (((b2 & 0xc0) >> 6) | (b3 << 2) | ((b4 & 0x0f) << 10))
    if w > 0 && h > 0 {
      return Some((w.to_double(), h.to_double()))
    }
    return None
  } else if match_bytes(b, 12, [0x56, 0x50, 0x38, 0x58]) {
    // VP8X: flags(1) + reserved(3) + canvas_width_minus_one(3) + height(3)
    if b.length() < 30 {
      return None
    }
    let w = 1 + le24(b, 24)
    let h = 1 + le24(b, 27)
    if w > 0 && h > 0 {
      return Some((w.to_double(), h.to_double()))
    }
    return None
  } else {
    return None
  }
  let _ = w
  None
}

///|
fn gif_size(b : Array[Int32]) -> (Double, Double)? {
  if b.length() < 10 {
    return None
  }
  let gif87 = match_bytes(b, 0, [0x47, 0x49, 0x46, 0x38, 0x37, 0x61])
  let gif89 = match_bytes(b, 0, [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
  if !gif87 && !gif89 {
    return None
  }
  let w = le16(b, 6)
  let h = le16(b, 8)
  if w <= 0 || h <= 0 {
    None
  } else {
    Some((w.to_double(), h.to_double()))
  }
}

///|
/// 从图像字节解析 (width, height)；未识别返回 None（不 panic）。
pub fn image_dimensions(bytes : Array[Int32]) -> (Double, Double)? {
  match png_size(bytes) {
    Some(d) => Some(d)
    None =>
      match jpeg_size(bytes) {
        Some(d) => Some(d)
        None =>
          match webp_size(bytes) {
            Some(d) => Some(d)
            None => gif_size(bytes)
          }
      }
  }
}
