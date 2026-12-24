//! What moves in a note while it sounds: two envelopes and two waves.
//!
//! Time is counted in blocks. A block can end early, so every step takes the
//! part of a block that passes. The rules say how many blocks each stage of an
//! envelope takes; the level inside of them is worked out here.
use crate::orders::Lengths;

/// Frames in a block. From one to the next the volume, the two sides and the
/// filter move in a straight line, and the pitch jumps.
pub const BLOCK: usize = 64;

/// The shortest time a font can name, in timecents.
const SHORTEST: f32 = -12000.;

fn seconds(timecents: f32) -> f32 {
    (timecents / 1200.).exp2()
}
pub fn hertz(cents: f32) -> f32 {
    8.175_799 * (cents / 1200.).exp2()
}
/// How much is left of a sound that is quieter by this many tenths of a decibel.
pub fn quieter(centibels: f32) -> f32 {
    10f32.powf(-centibels.max(0.) / 200.)
}

/// The concave curve of 9.5.3, from 0 to 1 for a controller from 0 to 127. It
/// is straight between two whole numbers.
pub fn concave(value: f32) -> f32 {
    let at = |whole: f32| {
        if whole >= 127. {
            1.
        } else {
            ((400. / 960.) * (127. / (127. - whole)).log10()).min(1.)
        }
    };
    let whole = value.clamp(0., 127.).floor();
    at(whole) + (at(whole + 1.) - at(whole)) * (value - whole)
}
pub fn convex(value: f32) -> f32 {
    1. - concave(127. - value)
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Stage {
    Delay,
    Attack,
    Hold,
    Decay,
    Sustain,
    Release,
}

pub struct Envelope {
    stage: Stage,
    /// Blocks left of a stage that ends by itself.
    left: f32,
    level: f32,
    lengths: Lengths,
}

impl Envelope {
    pub fn new(lengths: Lengths) -> Self {
        Envelope {
            stage: Stage::Delay,
            left: lengths.waits,
            level: 0.,
            lengths,
        }
    }

    pub fn step(&mut self, by: f32) {
        loop {
            match self.stage {
                Stage::Delay | Stage::Hold if self.left > 0. => {
                    self.left -= by;
                    return;
                }
                Stage::Delay => {
                    self.stage = Stage::Attack;
                    self.left = self.lengths.rises;
                }
                Stage::Hold => {
                    self.stage = Stage::Decay;
                    self.left = self.lengths.sinks;
                }
                Stage::Attack => {
                    self.left -= by;
                    if self.left > 0. {
                        self.level = 1. - self.left / self.lengths.rises;
                    } else {
                        self.level = 1.;
                        self.stage = Stage::Hold;
                        self.left = self.lengths.holds;
                    }
                    return;
                }
                Stage::Decay => {
                    self.left -= by;
                    self.level -= by / self.lengths.falls;
                    if self.left <= 0. {
                        self.level = 1. - self.lengths.loses;
                        self.stage = Stage::Sustain;
                    }
                    return;
                }
                Stage::Sustain => return,
                Stage::Release => {
                    self.level = (self.level - by / self.lengths.fades).max(0.);
                    return;
                }
            }
        }
    }

    /// The loudness: a rise is straight in the sound itself, everything after
    /// it is straight in decibels.
    pub fn loudness(&self) -> f32 {
        match self.stage {
            Stage::Delay => 0.,
            Stage::Attack => self.level,
            _ => quieter(960. * (1. - self.level)),
        }
    }
    /// How far it moves pitch and cutoff: a rise is convex.
    pub fn reach(&self) -> f32 {
        match self.stage {
            Stage::Attack => convex(127. * self.level),
            _ => self.level,
        }
    }

    pub fn let_go(&mut self, from: f32) {
        self.level = from;
        self.stage = Stage::Release;
    }
    pub fn is_let_go(&self) -> bool {
        self.stage == Stage::Release
    }
    /// The level at which a fall in decibels is as loud as the rise is now.
    pub fn level_in_decibels(&self) -> f32 {
        match self.stage {
            Stage::Delay => 0.,
            Stage::Attack => (1. + self.level.log10() * 200. / 960.).clamp(0., 1.),
            _ => self.level,
        }
    }
    pub fn is_silent(&self) -> bool {
        self.stage == Stage::Release && self.level <= 0.
    }
    /// From now on it fades in this many blocks, counted from full.
    pub fn cut_off(&mut self, blocks: f32) {
        self.lengths.fades = blocks;
    }
}

/// A triangle between -1 and 1 that starts at 0 and rises.
pub struct Wave {
    wait: f32,
    /// Which part of a period has passed.
    phase: f32,
    step: f32,
}

impl Wave {
    pub fn new(delay: f32, frequency: f32, rate: f32) -> Self {
        let block = BLOCK as f32 / rate;
        Wave {
            wait: seconds(delay.max(SHORTEST)) / block,
            phase: 0.,
            step: hertz(frequency) * block,
        }
    }
    pub fn step(&mut self, by: f32) {
        if self.wait > 0. {
            self.wait -= by;
        } else {
            self.phase = (self.phase + self.step * by).fract();
        }
    }
    pub fn value(&self) -> f32 {
        1. - 4. * ((self.phase + 0.25).fract() - 0.5).abs()
    }
}
