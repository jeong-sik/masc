//! A sound that is heard again later.

/// The loudest value of a recording is 32768. Below this, 180 dB under it, there
/// is nothing left to hear.
const NOTHING: f32 = 32768. * 1e-9;

pub struct Line {
    values: Vec<f32>,
    /// Where the next value goes, over the oldest one.
    next: usize,
}

impl Line {
    pub fn new(length: usize) -> Self {
        Line {
            values: vec![0.; length],
            next: 0,
        }
    }
    pub fn put(&mut self, value: f32) {
        self.values[self.next] = value;
        self.next = (self.next + 1) % self.values.len();
    }
    /// The value from `ago` frames back: 1 is the one that was put in last, and
    /// the length of the line is the oldest.
    pub fn back(&self, ago: usize) -> f32 {
        let at = self.next + self.values.len() - ago;
        self.values[at % self.values.len()]
    }
    pub fn clear(&mut self) {
        self.values.fill(0.);
    }
}

/// Knows when an effect has nothing left to do. Its numbers would shrink for ever
/// otherwise, and the smallest ones take a processor many times as long.
pub struct Rest {
    quiet: usize,
    /// The frames after which nothing can come back.
    enough: usize,
}

impl Rest {
    pub fn new(enough: usize) -> Self {
        Rest {
            quiet: enough,
            enough,
        }
    }
    pub fn is_over(&self) -> bool {
        self.quiet < self.enough
    }
    /// Counts a block of so many frames in which nothing went beyond `loudest`.
    /// It is true when the effect goes to rest with this block.
    pub fn count(&mut self, frames: usize, loudest: f32) -> bool {
        let was_over = self.is_over();
        self.quiet = if loudest > NOTHING {
            0
        } else {
            (self.quiet + frames).min(self.enough)
        };
        was_over && !self.is_over()
    }
}

pub fn loudest(sound: &[f32]) -> f32 {
    sound.iter().fold(0., |most, x| x.abs().max(most))
}
