use telegram_clipboard_pictures::Bitmap;

const MASKS: [u8; 12] = [0, 0, 0xff, 0, 0, 0xff, 0, 0, 0xff, 0, 0, 0];

fn made_by_windows(bits: u16, compression: u32, after_header: &[u8], rows: &[u8]) -> Vec<u8> {
    let mut bytes = vec![0; 124];
    for (place, word) in [(0, 124), (4, 4), (8, 4), (16, compression)] {
        bytes[place..place + 4].copy_from_slice(&u32::to_le_bytes(word));
    }
    bytes[12..14].copy_from_slice(&[1, 0]);
    bytes[14..16].copy_from_slice(&bits.to_le_bytes());
    if compression == 3 {
        bytes[40..52].copy_from_slice(&MASKS);
    }
    bytes.extend(after_header);
    bytes.extend(rows);
    bytes
}

fn assert_red(bytes: &[u8]) {
    let bitmap = Bitmap::new(bytes, 16).unwrap();
    assert_eq!((bitmap.width, bitmap.height), (4, 4));
    assert_eq!(bitmap.premultiplied_rgba(), [255, 0, 0, 255].repeat(16));
}

#[test]
fn pixels_follow_the_masks_windows_repeats_after_the_header() {
    let bytes = made_by_windows(32, 3, &MASKS, &[0, 0, 0xff, 0xff].repeat(16));
    assert_eq!(bytes.len(), 200);
    assert_red(&bytes);
}

#[test]
fn pixels_follow_the_header_that_already_holds_the_masks() {
    assert_red(&made_by_windows(32, 3, &[], &[0, 0, 0xff, 0].repeat(16)));
}

#[test]
fn an_empty_fourth_byte_is_opaque() {
    let bytes = made_by_windows(32, 0, &[], &[0, 0, 0xff, 0].repeat(16));
    assert_eq!(bytes.len(), 188);
    assert_red(&bytes);
}

#[test]
fn three_bytes_a_pixel_are_opaque() {
    assert_red(&made_by_windows(24, 0, &[], &[0, 0, 0xff].repeat(16)));
}
