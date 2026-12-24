//! Three more of the same sound, each a little late, by a time that slowly comes
//! and goes. The numbers are the ones that FluidSynth starts with, measured from
//! its sound.
use crate::line::{loudest, Line, Rest};
use std::f64::consts::TAU;

/// The longest that one of them is late, in seconds.
const DEPTH: f32 = 0.00425;
/// Seconds in which it comes and goes once.
const ROUND: f32 = 5.;
/// The lateness changes after so many frames.
const STEP: usize = 5;
/// What each of the three adds to the left and to the right for a sound of 1.
const SIDES: [[f32; 2]; 3] = [[1.1, -0.9], [-0.9, 1.1], [0.2, 0.2]];

/// How late one of them is: whole frames, and how much of the next one to leave
/// out.
#[derive(Clone, Copy)]
struct Late {
    whole: usize,
    rest: f32,
    last: f32,
}

pub struct Chorus {
    line: Line,
    late: [Late; 3],
    /// Frames since the round began, and in a round.
    now: usize,
    round: usize,
    /// The lateness goes this many frames up and down.
    half: usize,
    rest: Rest,
}

impl Chorus {
    pub fn new(rate: f32) -> Self {
        let half = (DEPTH * rate) as usize / 2;
        // The latest that is read is a frame behind `half` twice and one more.
        let length = 2 * half + 3;
        Chorus {
            line: Line::new(length),
            late: [Late {
                whole: 0,
                rest: 0.,
                last: 0.,
            }; 3],
            now: 0,
            round: ((ROUND * rate) as usize).max(1),
            half,
            rest: Rest::new(length),
        }
    }

    /// Adds the three to `out`, for the sound that goes into them.
    pub fn add(&mut self, sound: &[f32], out: &mut [f32]) {
        let mut most = loudest(sound);
        let silent = !self.rest.is_over() && most == 0.;
        for (&x, frame) in sound.iter().zip(out.chunks_exact_mut(2)) {
            if self.now.is_multiple_of(STEP) {
                self.turn();
            }
            self.now = (self.now + 1) % self.round;
            if silent {
                continue;
            }
            self.line.put(x);
            for (late, sides) in self.late.iter_mut().zip(SIDES) {
                // Between two frames, without losing the high notes.
                let new = self.line.back(late.whole + 1);
                let old = self.line.back(late.whole + 2);
                late.last = late.rest * (new - late.last) + old;
                frame[0] += sides[0] * late.last;
                frame[1] += sides[1] * late.last;
                most = most.max(late.last.abs());
            }
        }
        if self.rest.count(sound.len(), most) {
            self.line.clear();
            for late in &mut self.late {
                late.last = 0.;
            }
        }
    }

    /// Takes up where the three will be at the end of this step.
    fn turn(&mut self) {
        let round = (self.now + STEP) as f64 / self.round as f64;
        for (i, late) in self.late.iter_mut().enumerate() {
            let height = ((round + i as f64 / 3.) * TAU).sin();
            let frames = self.half as f64 * (1. - height) + 1.;
            late.whole = frames as usize;
            late.rest = 1. - frames.fract() as f32;
        }
    }
}
