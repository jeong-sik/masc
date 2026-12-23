//! Makes the sound that the rules of `tools/music-rules` order. It begins and
//! ends no note by itself. The functions here are what a page calls when this is
//! WebAssembly; they import nothing.
mod chorus;
mod envelope;
mod filter;
mod line;
pub mod orders;
mod reverb;
pub mod sound;
mod voice;

use sound::Sound;

/// The most frames one call of `sound_render` makes.
const MOST_FRAMES: usize = 4096;

pub struct Player {
    sound: Sound,
    words: Vec<i32>,
    out: Vec<f32>,
}

/// Room for so many samples that the page fills, for `sound_new` to take.
#[no_mangle]
pub extern "C" fn samples_new(count: usize) -> *mut i16 {
    Box::into_raw(vec![0i16; count].into_boxed_slice()) as *mut i16
}

/// A player for these samples. They belong to it from now on.
///
/// # Safety
/// `samples` comes from `samples_new(count)` and is not used again.
#[no_mangle]
pub unsafe extern "C" fn sound_new(samples: *mut i16, count: usize, rate: f32) -> *mut Player {
    let samples = Box::from_raw(std::ptr::slice_from_raw_parts_mut(samples, count));
    Box::into_raw(Box::new(Player {
        sound: Sound::new(samples.into_vec(), rate),
        words: vec![],
        out: vec![0.; 2 * MOST_FRAMES],
    }))
}

/// Room for so many numbers, for the next `sound_follow`.
#[no_mangle]
pub extern "C" fn sound_words(player: &mut Player, count: usize) -> *mut i32 {
    player.words.clear();
    player.words.resize(count, 0);
    player.words.as_mut_ptr()
}

/// Follows the orders in those numbers. The answer is 0, or a `Trouble`.
#[no_mangle]
pub extern "C" fn sound_follow(player: &mut Player) -> u32 {
    match player.sound.follow(&player.words) {
        Ok(()) => 0,
        Err(trouble) => trouble as u32,
    }
}

/// Left and right in turn, for as many frames as were asked for, up to 4096.
#[no_mangle]
pub extern "C" fn sound_render(player: &mut Player, frames: usize) -> *const f32 {
    player
        .sound
        .render(&mut player.out[..2 * frames.min(MOST_FRAMES)]);
    player.out.as_ptr()
}
