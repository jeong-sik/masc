//! The low-pass filter of a note.
use crate::envelope::{hertz, BLOCK};
use std::f32::consts::PI;

/// A cutoff as high as this lets all of the sound through (8.1.2, 8), and the
/// lowest one the format knows (8.1.3), in cents.
const OPEN: f32 = 13500.;
const LOWEST: f32 = 1500.;
/// The cutoff gets no nearer to half the sample rate than this.
const HIGHEST: f32 = 0.45;
/// The most blocks a filter takes to get to its cutoff.
const SLOWEST: f32 = 5.;

/// The sine and the cosine that make a filter, for every cent from the lowest
/// cutoff to the open one. A filter that moves needs new ones at each frame.
pub struct Cutoffs(Vec<[f32; 2]>);

impl Cutoffs {
    pub fn new(rate: f32) -> Self {
        let angle = |cents| 2. * PI * hertz(cents).min(HIGHEST * rate) / rate;
        Cutoffs(
            (LOWEST as usize..=OPEN as usize)
                .map(|cents| angle(cents as f32).sin_cos().into())
                .collect(),
        )
    }
    /// What a filter takes of the sound and of its own last two values.
    fn at(&self, cents: f32, shape: &Shape) -> [f32; 3] {
        let [sin, cos] = self.0[(cents.clamp(LOWEST, OPEN) - LOWEST) as usize];
        let alpha = sin * shape.width;
        let whole = 1. / (1. + alpha);
        [
            (1. - cos) * whole * shape.level,
            -2. * cos * whole,
            (1. - alpha) * whole,
        ]
    }
}

/// How sharp the peak at the cutoff is.
#[derive(Clone, Copy, PartialEq)]
struct Shape {
    width: f32,
    /// This keeps a sharp peak from making the note louder.
    level: f32,
}

impl Shape {
    fn new(resonance: f32) -> Self {
        Shape {
            width: 0.5 / resonance,
            level: 1. / resonance.sqrt(),
        }
    }
}

#[derive(Default)]
pub struct Filter {
    /// Where it has got to, in cents, and its peak. Nowhere before the first block.
    place: Option<(f32, Shape)>,
    /// Its last two values.
    last: [f32; 2],
}

impl Filter {
    /// Puts it at its first cutoff.
    pub fn begin(&mut self, cutoff: f32, resonance: f32) {
        (self.place).get_or_insert((cutoff.min(OPEN), Shape::new(resonance)));
    }

    /// Filters a block, or a part of one. The sharper the peak, the more blocks
    /// the cutoff takes to get to `goal`.
    pub fn pass(&mut self, cutoffs: &Cutoffs, goal: f32, resonance: f32, sound: &mut [f32]) {
        let goal = goal.min(OPEN);
        let shape = Shape::new(resonance);
        let (from, was) = *self.place.get_or_insert((goal, shape));
        let blocks = resonance.clamp(1., SLOWEST);
        let to = from + (goal - from) * (sound.len() as f32 / BLOCK as f32 / blocks).min(1.);
        let [mut last, mut before] = self.last;
        let mut filter = |x: &mut f32, [b, a1, a2]: [f32; 3]| {
            // The part with `last` comes at the end: everything waits for it.
            let fed = (*x - a2 * before) - a1 * last;
            *x = b * (0.5 * (fed + before) + last);
            (last, before) = (fed, last);
        };
        if to == from && shape == was {
            let still = cutoffs.at(to, &shape);
            sound.iter_mut().for_each(|x| filter(x, still));
        } else {
            let frames = sound.len() as f32;
            let mut cent = from.floor();
            let mut taken = cutoffs.at(cent, &was);
            for (i, x) in sound.iter_mut().enumerate() {
                let part = i as f32 / frames;
                let now = (from + (to - from) * part).floor();
                // Most filters move by less than a cent in a frame.
                if now != cent || shape != was {
                    cent = now;
                    let shape = Shape {
                        width: was.width + (shape.width - was.width) * part,
                        level: was.level + (shape.level - was.level) * part,
                    };
                    taken = cutoffs.at(cent, &shape);
                }
                filter(x, taken);
            }
        }
        self.last = [last, before];
        self.place = Some((to, shape));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_short_block_is_the_start_of_a_whole_one() {
        let cutoffs = Cutoffs::new(44100.);
        let play = |frames: usize| {
            let mut sound: Vec<f32> = (0..frames).map(|i| (i % 20) as f32 - 10.).collect();
            let mut filter = Filter::default();
            filter.begin(6000., 4.);
            filter.pass(&cutoffs, 12000., 4., &mut sound);
            sound
        };
        let (whole, half) = (play(BLOCK), play(BLOCK / 2));
        for (i, (a, b)) in whole.iter().zip(&half).enumerate() {
            assert!((a - b).abs() < 0.001, "frame {i}: {a} and {b}");
        }
    }
}
