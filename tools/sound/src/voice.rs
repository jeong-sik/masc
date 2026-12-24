//! One sample that sounds because a key was struck.
use crate::envelope::{concave, convex, quieter, Envelope, Wave, BLOCK};
use crate::filter::{Cutoffs, Filter};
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

/// Fonts were made for a chip that made sounds quieter by 0.4 of what they
/// say. Every player that wants to sound right does the same.
const ATTENUATION_AS_HEARD: f32 = 0.4;
/// As far as a font can lift or lower the volume with the wave (8.1.3).
const MOST_TREMOLO: f32 = 960.;
/// Twenty octaves from how it was recorded nothing is left of a sound. A broken
/// font can ask for more than a number can hold, and what is not a number would
/// stay in the reverb for ever.
const FARTHEST: f32 = 24000.;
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
    /// How much of it goes where, at the end of the last block.
    places: Places,
    filter: Filter,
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
    places: Places,
}

/// How much of a note goes to the left, the right, the reverb and the chorus.
/// The effects hear it without its place between left and right.
type Places = [f32; 4];

/// What is the same for every note.
pub struct World<'a> {
    pub pcm: &'a [i16],
    pub rate: f32,
    pub cutoffs: &'a Cutoffs,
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
            places: Places::default(),
            filter: Filter::default(),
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
        let sent = |effect: usize| ((g[effect] + moved[effect]) / 1000.).clamp(0., 1.);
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
            places: [angle.cos(), angle.sin(), sent(TO_REVERB), sent(TO_CHORUS)],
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

    /// Adds one block, or the part of it that there is room for.
    pub fn render(&mut self, recording: &Recording, world: &World, block: &mut Block) {
        let &World { pcm, rate, .. } = world;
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
        let tremolo = g[LFO_TO_VOLUME].clamp(-MOST_TREMOLO, MOST_TREMOLO);
        let tremolo = 10f32.powf(self.lfo.value() * tremolo / 200.);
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
            step: (cents.clamp(-FARTHEST, FARTHEST) / 1200.).exp2() as f64
                * (recording.rate / rate) as f64,
        };
        let mut played = [0.; BLOCK];
        let count;
        (self.at, count) = reader.read(self.at, &mut played[..frames]);
        let cutoff = self.set.cutoff
            + self.lfo.value() * g[LFO_TO_CUTOFF]
            + self.tone.reach() * g[ENVELOPE_TO_CUTOFF];
        if amplitude == 0. {
            // While a note waits, its sample and its waves go on and nothing
            // listens. The filter stays where the note began.
            self.filter.begin(cutoff, self.set.resonance);
            self.silent = self.is_silent(recording);
            return;
        }
        let sound = &mut played[..frames];
        (self.filter).pass(world.cutoffs, cutoff, self.set.resonance, sound);
        let played = &mut played[..count];
        let part = |from: f32, to: f32| (to - from) / frames as f32;
        let (mut loud, step) = (self.amplitude, part(self.amplitude, amplitude));
        for x in played.iter_mut() {
            *x *= loud;
            loud += step;
        }
        let places = self.set.places;
        let [mut left, mut right, to_reverb, to_chorus] =
            std::array::from_fn(|i| (self.places[i], part(self.places[i], places[i])));
        for (x, frame) in played.iter().zip(block.out.chunks_exact_mut(2)) {
            frame[0] += x * left.0;
            frame[1] += x * right.0;
            left.0 += left.1;
            right.0 += right.1;
        }
        for ((mut amount, step), effect) in [
            (to_reverb, &mut *block.to_reverb),
            (to_chorus, &mut *block.to_chorus),
        ] {
            if amount > 0. || step > 0. {
                for (x, value) in played.iter().zip(effect) {
                    *value += x * amount;
                    amount += step;
                }
            }
        }
        self.amplitude = amplitude;
        self.places = places;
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
