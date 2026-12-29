//! What foreign.rt calls.

pub fn many(a: u64, b: &str, c: &[u32], d: &mut [u8], e: u16, f: i8, g: bool, h: f64, i: i64) -> i16 {
    d.reverse();
    let is_right = (a, b, c, e, f, g, h, i) == (1, "four", &[5, 6][..], 7, -8, true, 0.5, -9);
    if is_right { -1234 } else { 0 }
}

pub fn byte(from: u64) -> u8 { from as u8 }
pub fn signed_byte(from: u64) -> i8 { from as i8 }
pub fn half(from: u64) -> u16 { from as u16 }
pub fn word(from: u64) -> u32 { from as u32 }
pub fn signed_word(from: u64) -> i32 { from as i32 }
pub fn truth(from: u64) -> bool { from != 0 }
pub fn letter(from: u64) -> char { char::from_u32(from as u32).unwrap() }
pub fn long(from: u64) -> i64 { from as i64 }
pub fn single(from: f32) -> f32 { from * 2.0 }
pub fn text(from: &str) -> &str { from.get(1..).unwrap_or("") }
pub fn list(from: &[u16]) -> &[u16] { &from[1..] }
