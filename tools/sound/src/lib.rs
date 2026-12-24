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
pub const MOST_FRAMES: usize = 4096;

pub struct Player {
    sound: Sound,
    /// The samples of a font that is on its way.
    samples: Vec<i16>,
    words: Vec<i32>,
    out: Vec<f32>,
}

impl Player {
    /// It has no samples yet.
    pub fn new(rate: f32) -> Player {
        Player {
            sound: Sound::new(rate),
            samples: vec![],
            words: vec![],
            out: vec![0.; 2 * MOST_FRAMES],
        }
    }

    /// The next frames, left and right in turn. With fewer than were asked for the
    /// sound would fall behind the rules, so asking for more than there is room for
    /// ends the program.
    pub fn render(&mut self, frames: usize) -> &[f32] {
        assert!(frames <= MOST_FRAMES, "too many frames at once");
        let out = &mut self.out[..2 * frames];
        self.sound.render(out);
        out
    }
}

#[no_mangle]
pub extern "C" fn sound_new(rate: f32) -> *mut Player {
    Box::into_raw(Box::new(Player::new(rate)))
}

/// Makes room for a font of so many samples. `samples_next` takes them in.
#[no_mangle]
pub extern "C" fn samples_new(player: &mut Player, count: usize) {
    player.samples = Vec::with_capacity(count);
}

/// The place of the next so many samples, which are 0 until the page writes them. An
/// audio thread has no time to take in a whole font at once.
#[no_mangle]
pub extern "C" fn samples_next(player: &mut Player, count: usize) -> *mut i16 {
    let from = player.samples.len();
    player.samples.resize(from + count, 0);
    player.samples[from..].as_mut_ptr()
}

/// The font is complete. The answer is the number that its recordings are taught
/// with.
#[no_mangle]
pub extern "C" fn sound_add(player: &mut Player) -> usize {
    player.sound.add(std::mem::take(&mut player.samples))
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

/// `Player::render`, for at most `MOST_FRAMES` frames.
#[no_mangle]
pub extern "C" fn sound_render(player: &mut Player, frames: usize) -> *const f32 {
    player.render(frames).as_ptr()
}
