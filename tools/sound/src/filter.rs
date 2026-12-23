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
        let moves = to != from || shape != was;
        let mut taken = cutoffs.at(to, &shape);
        for (i, x) in sound.iter_mut().enumerate() {
            if moves {
                let part = i as f32 / BLOCK as f32;
                let shape = Shape {
                    width: was.width + (shape.width - was.width) * part,
                    level: was.level + (shape.level - was.level) * part,
                };
                taken = cutoffs.at(from + (to - from) * part, &shape);
            }
            let [b, a1, a2] = taken;
            let [last, before] = self.last;
            let fed = *x - a1 * last - a2 * before;
            *x = b * (0.5 * (fed + before) + last);
            self.last = [fed, last];
        }
        self.place = Some((to, shape));
    }
}
