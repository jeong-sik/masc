//! The room around the notes: the plate of J. Dattorro, "Effect Design, Part 1",
//! J. Audio Eng. Soc. 45 (1997), figure 1 and tables 1 and 2. FluidSynth's sound
//! is this plate without the slow movement of its first stages.
use crate::line::{loudest, Line, Rest};

/// The paper counts its lines in frames of this rate.
const RATE: f32 = 29761.;
/// Two rounds of the tank go to and fro for this long, in frames of the paper.
const LONGEST: usize = 672 + 4453 + 1800 + 3720 + 908 + 4217 + 2656 + 3163;

/// Seconds until the first of it is heard.
const BEFORE: f32 = 0.004;
/// How much stays in the tank from one half to the other.
const DECAY: f32 = 0.59;
/// How much of the last value stays in the low-pass filter of a half.
const DAMPING: f32 = 0.2;
const FIRST_DIFFUSION: f32 = 0.7;
const SECOND_DIFFUSION: f32 = 0.5;
/// What a tap adds for a sound of 1.
const LEVEL: f32 = 0.362_325;
/// How much of each output goes to its own side and to the other.
const SIDES: [f32; 2] = [0.9, 0.1];

/// A stage that spreads a sound in time and keeps its colour.
struct Diffuser {
    line: Line,
    length: usize,
    amount: f32,
}

impl Diffuser {
    fn new(length: usize, amount: f32) -> Self {
        Diffuser {
            line: Line::new(length),
            length,
            amount,
        }
    }
    fn pass(&mut self, x: f32) -> f32 {
        let old = self.line.back(self.length);
        let new = x + self.amount * old;
        self.line.put(new);
        old - self.amount * new
    }
}

/// One half of the tank.
struct Half {
    first: Diffuser,
    long: Line,
    long_length: usize,
    damped: f32,
    second: Diffuser,
    last: Line,
    last_length: usize,
}

impl Half {
    fn new([first, long, second, last]: [usize; 4]) -> Self {
        Half {
            first: Diffuser::new(first, FIRST_DIFFUSION),
            long: Line::new(long),
            long_length: long,
            damped: 0.,
            second: Diffuser::new(second, SECOND_DIFFUSION),
            last: Line::new(last),
            last_length: last,
        }
    }
    /// What it hands to the other half.
    fn end(&self) -> f32 {
        self.last.back(self.last_length)
    }
    fn pass(&mut self, x: f32) {
        let spread = self.first.pass(x);
        let old = self.long.back(self.long_length);
        self.long.put(spread);
        self.damped = (1. - DAMPING) * old + DAMPING * self.damped;
        self.last.put(self.second.pass(DECAY * self.damped));
    }
    fn clear(&mut self) {
        for line in [
            &mut self.first.line,
            &mut self.long,
            &mut self.second.line,
            &mut self.last,
        ] {
            line.clear();
        }
        self.damped = 0.;
    }
}

/// Where the outputs listen to the tank, in frames back from the newest value.
/// `other` are places in the half of the other side, `own` in that of this side.
struct Taps {
    other_long: [usize; 2],
    other_second: usize,
    other_last: usize,
    own_long: usize,
    own_second: usize,
    own_last: usize,
}

impl Taps {
    fn listen(&self, other: &Half, own: &Half) -> f32 {
        other.long.back(self.other_long[0]) + other.long.back(self.other_long[1])
            - other.second.line.back(self.other_second)
            + other.last.back(self.other_last)
            - own.long.back(self.own_long)
            - own.second.line.back(self.own_second)
            - own.last.back(self.own_last)
    }
}

pub struct Reverb {
    before: Line,
    before_length: usize,
    input: [Diffuser; 4],
    left: Half,
    right: Half,
    left_taps: Taps,
    right_taps: Taps,
    rest: Rest,
}

impl Reverb {
    pub fn new(rate: f32) -> Self {
        let frames = |n: usize| ((n as f32 * rate / RATE).round() as usize).max(1);
        // FluidSynth hears it a frame before that.
        let before = ((BEFORE * rate) as usize).saturating_sub(1).max(1);
        // FluidSynth counts the taps from the far end of a line.
        let tap = |length: usize, n: usize| frames(length) - frames(n) + 1;
        let input = |n, amount| Diffuser::new(frames(n), amount);
        Reverb {
            before: Line::new(before),
            before_length: before,
            input: [
                input(142, 0.75),
                input(107, 0.75),
                input(379, 0.625),
                input(277, 0.625),
            ],
            left: Half::new([672, 4453, 1800, 3720].map(frames)),
            // The left half hears the right one a frame late.
            right: Half::new([frames(908), frames(4217), frames(2656), frames(3163) + 1]),
            left_taps: Taps {
                other_long: [tap(4217, 266), tap(4217, 2974)],
                other_second: tap(2656, 1913),
                other_last: tap(3163, 1996),
                own_long: tap(4453, 1990),
                own_second: tap(1800, 187),
                own_last: tap(3720, 1066),
            },
            right_taps: Taps {
                other_long: [tap(4453, 353), tap(4453, 3627)],
                other_second: tap(1800, 1228),
                other_last: tap(3720, 2673),
                own_long: tap(4217, 2111),
                own_second: tap(2656, 335),
                own_last: tap(3163, 121),
            },
            rest: Rest::new(before + frames(LONGEST)),
        }
    }

    /// Adds the room to `out`, for the sound that goes into it.
    pub fn add(&mut self, sound: &[f32], out: &mut [f32]) {
        let mut most = loudest(sound);
        if !self.rest.is_over() && most == 0. {
            return;
        }
        for (&x, frame) in sound.iter().zip(out.chunks_exact_mut(2)) {
            let late = self.before.back(self.before_length);
            self.before.put(x);
            let x = (self.input.iter_mut()).fold(late, |x, stage| stage.pass(x));
            let (from_left, from_right) = (self.left.end(), self.right.end());
            self.left.pass(x + DECAY * from_right);
            self.right.pass(x + DECAY * from_left);
            let left = LEVEL * self.left_taps.listen(&self.right, &self.left);
            let right = LEVEL * self.right_taps.listen(&self.left, &self.right);
            frame[0] += SIDES[0] * left + SIDES[1] * right;
            frame[1] += SIDES[1] * left + SIDES[0] * right;
            most = most.max(left.abs()).max(right.abs());
        }
        if self.rest.count(sound.len(), most) {
            self.clear();
        }
    }

    fn clear(&mut self) {
        self.before.clear();
        for stage in &mut self.input {
            stage.line.clear();
        }
        self.left.clear();
        self.right.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::envelope::BLOCK;

    /// The room of one click, for so many seconds.
    fn click(reverb: &mut Reverb, seconds: usize) -> Vec<f32> {
        let mut sound = vec![0.; seconds * 44100 / BLOCK * BLOCK];
        sound[0] = 1.;
        let mut out = vec![0.; 2 * sound.len()];
        for (sound, out) in sound.chunks(BLOCK).zip(out.chunks_mut(2 * BLOCK)) {
            reverb.add(sound, out);
        }
        out
    }

    #[test]
    fn it_dies_away_and_then_sounds_the_same_again() {
        let mut reverb = Reverb::new(44100.);
        let first = click(&mut reverb, 20);
        assert!(loudest(&first) > 0.01);
        assert_eq!(loudest(&first[first.len() / 2..]), 0.);
        assert!(first == click(&mut reverb, 20));
    }
}
