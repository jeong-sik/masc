//! One sample that sounds because a key was struck.
use crate::envelope::{concave, convex, hertz, quieter, Envelope, Wave, BLOCK};
use crate::orders::{Line, Note, Recording, Turns, SETTINGS};
use std::f32::consts::PI;

/// The settings that are read here, by their numbers (8.1.2).
mod setting {
    pub const LFO_TO_PITCH: usize = 5;
    pub const VIBRATO_TO_PITCH: usize = 6;
    pub const ENVELOPE_TO_PITCH: usize = 7;
    pub const CUTOFF: usize = 8;
    pub const RESONANCE: usize = 9;
    pub const LFO_TO_CUTOFF: usize = 10;
    pub const ENVELOPE_TO_CUTOFF: usize = 11;
    pub const LFO_TO_VOLUME: usize = 13;
    pub const TO_CHORUS: usize = 15;
    pub const TO_REVERB: usize = 16;
    pub const PAN: usize = 17;
    pub const LFO_DELAY: usize = 21;
    pub const LFO_FREQUENCY: usize = 22;
    pub const VIBRATO_DELAY: usize = 23;
    pub const VIBRATO_FREQUENCY: usize = 24;
    pub const FIXED_KEY: usize = 46;
    pub const ATTENUATION: usize = 48;
    pub const COARSE_TUNE: usize = 51;
    pub const FINE_TUNE: usize = 52;
    pub const SCALE_TUNING: usize = 56;
}
use setting::*;

/// A cutoff as high as this lets all of the sound through (8.1.2, 8).
const OPEN: f32 = 13500.;
/// The most blocks a filter takes to get to its cutoff.
const SLOWEST_FILTER: f32 = 5.;
/// The lowest cutoff the format knows (8.1.3), in cents.
const LOWEST_CUTOFF: f32 = 1500.;
/// The filter gets no nearer to half the sample rate than this.
const HIGHEST_CUTOFF: f32 = 0.45;
/// Fonts were made for a chip that made sounds quieter by 0.4 of what they
/// say. Every player that wants to sound right does the same.
const ATTENUATION_AS_HEARD: f32 = 0.4;
/// 100 dB under full scale. A note that fell this far cannot be heard.
const INAUDIBLE: f32 = 1e-5;

pub struct Voice {
    pub note: Note,
    /// Nothing of it can be heard any more. The rules still count it, and end it.
    silent: bool,
    at: f64,
    volume: Envelope,
    tone: Envelope,
    lfo: Wave,
    vibrato: Wave,
    set: Settings,
    amplitude: f32,
    /// The same for the left and the right side.
    sides: [f32; 2],
    /// Where the filter has got to, in cents. Nowhere before the first block.
    cutoff: Option<f32>,
    /// What the filter takes of the sound and of its own last two values. There
    /// is none before the first block.
    coefficients: Option<[f32; 3]>,
    /// Those last two values.
    filter: [f32; 2],
}

/// What the controllers of the line make of the recording.
#[derive(Default)]
struct Settings {
    /// Cents from the sample's own pitch.
    pitch: f32,
    vibrato: f32,
    cutoff: f32,
    resonance: f32,
    loudness: f32,
    left: f32,
    right: f32,
    /// How much of the sound goes to the effects.
    to_reverb: f32,
    to_chorus: f32,
}

/// The sound of one block: left and right in turn, and what goes to the effects.
pub struct Block<'a> {
    pub out: &'a mut [f32],
    pub to_reverb: &'a mut [f32],
    pub to_chorus: &'a mut [f32],
}

/// The value of a controller for a modulator (8.2), from 0 to 1 or -1 to 1.
fn controller(source: u16, note: &Note, line: &Line) -> f32 {
    let index = source & 127;
    let value = if source & 0x80 != 0 {
        line.controls[index as usize] as f32
    } else {
        match index {
            0 => return 1.,
            2 => note.velocity,
            3 => note.key,
            13 => line.pressure,
            // The pitch wheel (14, 16) moves the pitch of the line itself.
            _ => return 0.,
        }
    };
    let curve = |value: f32| match source >> 10 {
        0 => value / 128.,
        1 => concave(value),
        2 => convex(value),
        3 => f32::from(value >= 64.),
        _ => 0.,
    };
    let (downwards, both_ways) = (source & 0x100 != 0, source & 0x200 != 0);
    if !both_ways {
        return curve(if downwards { 127. - value } else { value });
    }
    let value = if downwards { 128. - value } else { value } - 64.;
    if source >> 10 == 0 {
        value / 64.
    } else if value >= 0. {
        curve(value * 127. / 63.)
    } else {
        -curve(-value * 127. / 64.)
    }
}

impl Voice {
    pub fn new(note: Note, recording: &Recording, line: &Line, rate: f32) -> Voice {
        let s = &recording.settings;
        let mut voice = Voice {
            note,
            silent: false,
            at: recording.first as f64,
            volume: Envelope::new(note.volume),
            tone: Envelope::new(note.tone),
            lfo: Wave::new(s[LFO_DELAY], s[LFO_FREQUENCY], rate),
            vibrato: Wave::new(s[VIBRATO_DELAY], s[VIBRATO_FREQUENCY], rate),
            set: Settings::default(),
            amplitude: 0.,
            sides: [0.; 2],
            cutoff: None,
            coefficients: None,
            filter: [0.; 2],
        };
        voice.follow(recording, line);
        voice
    }

    /// Takes up the controllers of the line as they are now.
    pub fn follow(&mut self, recording: &Recording, line: &Line) {
        let mut moved = [0.; SETTINGS];
        for m in &recording.movers {
            let value = m.amount
                * controller(m.source, &self.note, line)
                * controller(m.by, &self.note, line);
            // Transform 2 takes the size of the value without its sign (8.3).
            moved[m.target] += if m.transform == 2 { value.abs() } else { value };
        }
        let g = &recording.settings;
        let key = if g[FIXED_KEY] >= 0. {
            g[FIXED_KEY]
        } else {
            self.note.key
        };
        let pan = (g[PAN] + moved[PAN]).clamp(-500., 500.);
        let angle = (pan + 500.) / 1000. * PI / 2.;
        let attenuation = g[ATTENUATION] * ATTENUATION_AS_HEARD + moved[ATTENUATION];
        // 3 dB less than the format says: a filter of this kind has a peak of
        // 3 dB where the format means none.
        let decibels = (g[RESONANCE] + moved[RESONANCE]).clamp(0., 960.) / 10. - 3.01;
        self.set = Settings {
            pitch: g[SCALE_TUNING] * (key - recording.root)
                + 100. * (g[COARSE_TUNE] + moved[COARSE_TUNE])
                + g[FINE_TUNE]
                + moved[FINE_TUNE]
                + recording.tuning
                + line.cents
                - 100. * (self.note.key - self.note.struck),
            vibrato: g[VIBRATO_TO_PITCH] + moved[VIBRATO_TO_PITCH],
            cutoff: g[CUTOFF] + moved[CUTOFF],
            resonance: 10f32.powf(decibels / 20.),
            loudness: quieter(attenuation.min(1440.)),
            left: angle.cos(),
            right: angle.sin(),
            to_reverb: ((g[TO_REVERB] + moved[TO_REVERB]) / 1000.).clamp(0., 1.),
            to_chorus: ((g[TO_CHORUS] + moved[TO_CHORUS]) / 1000.).clamp(0., 1.),
        };
    }

    pub fn let_go(&mut self) {
        if !self.volume.is_let_go() {
            // Both fall from where they are, also in the middle of a rise.
            self.volume.let_go(self.volume.level_in_decibels());
            self.tone.let_go(self.tone.reach());
        }
    }
    /// Another note of its class ends this one: the volume fades in so many
    /// blocks from full, and the tone as it would have.
    pub fn cut_off(&mut self, blocks: f32) {
        self.let_go();
        self.volume.cut_off(blocks);
    }

    fn around(&self, recording: &Recording) -> Option<(usize, usize)> {
        match recording.turns {
            Turns::Always(from, to) => Some((from, to)),
            Turns::WhileHeld(from, to) if !self.volume.is_let_go() => Some((from, to)),
            _ => None,
        }
    }
    fn is_silent(&self, recording: &Recording) -> bool {
        self.volume.is_silent()
            || self.volume.is_let_go() && self.amplitude < INAUDIBLE
            || self.around(recording).is_none() && self.at >= recording.last as f64
    }

    /// The low-pass filter at the end of this block. The sharper its peak, the
    /// more blocks it takes to get where the envelope and the wave want it.
    fn coefficients(&mut self, g: &[f32; SETTINGS], by: f32, rate: f32) -> [f32; 3] {
        let goal = self.set.cutoff
            + self.lfo.value() * g[LFO_TO_CUTOFF]
            + self.tone.reach() * g[ENVELOPE_TO_CUTOFF];
        let from = self.cutoff.unwrap_or(goal);
        let blocks = self.set.resonance.clamp(1., SLOWEST_FILTER);
        let cents = from + (goal - from) * (by / blocks).min(1.);
        self.cutoff = Some(cents);
        #[cfg(feature = "fluidsynth-pitch")]
        let cents = cents.floor();
        let hertz = hertz(cents.clamp(LOWEST_CUTOFF, OPEN)).min(HIGHEST_CUTOFF * rate);
        let (sin, cos) = (2. * PI * hertz / rate).sin_cos();
        let alpha = sin / (2. * self.set.resonance);
        let whole = 1. / (1. + alpha);
        // The square root keeps a sharp peak from making the note louder.
        let gain = (1. - cos) * whole / self.set.resonance.sqrt();
        [gain, -2. * cos * whole, (1. - alpha) * whole]
    }

    /// Adds one block, or the part of it that there is room for.
    pub fn render(&mut self, recording: &Recording, pcm: &[i16], rate: f32, block: &mut Block) {
        let frames = block.to_reverb.len();
        if frames == 0 || self.silent {
            return;
        }
        let by = frames as f32 / BLOCK as f32;
        self.volume.step(by);
        self.tone.step(by);
        self.lfo.step(by);
        self.vibrato.step(by);
        let g = &recording.settings;
        let next = self.coefficients(g, by, rate);
        let tremolo = 10f32.powf(self.lfo.value() * g[LFO_TO_VOLUME] / 200.);
        let amplitude = self.set.loudness * tremolo * self.volume.loudness();
        let cents = self.set.pitch
            + self.lfo.value() * g[LFO_TO_PITCH]
            + self.vibrato.value() * self.set.vibrato
            + self.tone.reach() * g[ENVELOPE_TO_PITCH];
        #[cfg(feature = "fluidsynth-pitch")]
        let cents = cents.floor();
        let around = self.around(recording);
        let reader = Reader {
            pcm,
            start: recording.first,
            end: around.map_or(recording.last, |a| a.1),
            around,
            step: (cents / 1200.).exp2() as f64 * (recording.rate / rate) as f64,
        };
        let [mut b, mut a1, mut a2] = self.coefficients.unwrap_or(next);
        let part = |from: f32, to: f32| (to - from) / frames as f32;
        let (b_step, a1_step, a2_step) = (part(b, next[0]), part(a1, next[1]), part(a2, next[2]));
        let [mut last, mut before] = self.filter;
        let [mut left, mut right] = self.sides;
        let sides = [amplitude * self.set.left, amplitude * self.set.right];
        let (left_step, right_step) = (part(left, sides[0]), part(right, sides[1]));
        let mut played = [0.; BLOCK];
        let count;
        (self.at, count) = reader.read(self.at, &mut played[..frames]);
        let played = &mut played[..count];
        for (x, frame) in played.iter_mut().zip(block.out.chunks_exact_mut(2)) {
            let fed = *x - a1 * last - a2 * before;
            *x = b * (0.5 * (fed + before) + last);
            before = last;
            last = fed;
            b += b_step;
            a1 += a1_step;
            a2 += a2_step;
            frame[0] += *x * left;
            frame[1] += *x * right;
            left += left_step;
            right += right_step;
        }
        // The effects hear the note without its place between left and right.
        for (amount, effect) in [
            (self.set.to_reverb, &mut *block.to_reverb),
            (self.set.to_chorus, &mut *block.to_chorus),
        ] {
            if amount > 0. {
                let mut loud = amount * self.amplitude;
                let step = part(loud, amount * amplitude);
                for (x, value) in played.iter().zip(effect) {
                    *value += x * loud;
                    loud += step;
                }
            }
        }
        self.coefficients = Some(next);
        self.filter = [last, before];
        self.amplitude = amplitude;
        self.sides = sides;
        self.silent = self.is_silent(recording);
    }
}

/// Reads a sample at any speed, with a cubic curve through four of its values.
struct Reader<'a> {
    pcm: &'a [i16],
    start: usize,
    /// The end of what is read: of the sample, or of the part that repeats.
    end: usize,
    around: Option<(usize, usize)>,
    step: f64,
}

/// A place in the sample inside a run, in parts of 1 / 2^32.
const ONE: f64 = 4294967296.;

fn cubic(w: [f32; 4], t: f32) -> f32 {
    let [a, b, c, d] = w;
    b + 0.5 * t * (c - a + t * (2. * a - 5. * b + 4. * c - d + t * (3. * (b - c) + d - a)))
}

impl Reader<'_> {
    /// Reads a value for each frame of `out`. It returns the place after them and
    /// how many there were: without a part that repeats it stops at the end.
    fn read(&self, mut at: f64, out: &mut [f32]) -> (f64, usize) {
        let wanted = out.len();
        let mut frames = out.iter_mut();
        while frames.len() > 0 {
            let k = at as usize;
            if k >= self.end {
                break;
            }
            // Where all four values lie side by side there is nothing to ask.
            let run = if k > self.start && k + 3 < self.end {
                (((self.end - 3) as f64 - at) / self.step).ceil() as usize
            } else {
                0
            };
            if run > 0 {
                let piece = &self.pcm[k - 1..self.end];
                let mut place = ((at - k as f64) * ONE) as u64;
                let step = (self.step * ONE) as u64;
                let run = run.min(frames.len());
                for frame in frames.by_ref().take(run) {
                    let i = (place >> 32) as usize;
                    let w: &[i16; 4] = piece[i..i + 4].try_into().expect("four values");
                    *frame = cubic(w.map(f32::from), (place as u32) as f32 / ONE as f32);
                    place += step;
                }
                at += self.step * run as f64;
            } else if let Some(frame) = frames.next() {
                let w = [k as isize - 1, k as isize, k as isize + 1, k as isize + 2];
                *frame = cubic(w.map(|i| self.value(i)), (at - k as f64) as f32);
                at += self.step;
            }
            if let Some((from, to)) = self.around {
                if at >= to as f64 {
                    at = from as f64 + (at - from as f64) % (to - from) as f64;
                }
            }
        }
        (at, wanted - frames.len())
    }

    fn value(&self, at: isize) -> f32 {
        let at = at.max(self.start as isize) as usize;
        match self.around {
            Some((from, to)) if at >= to => self.pcm[from + (at - from) % (to - from)] as f32,
            None if at >= self.end => 0.,
            _ => self.pcm[at] as f32,
        }
    }
}
