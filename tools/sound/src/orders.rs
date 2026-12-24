//! What the rules say, as `tools/music-rules/sounder.ml` writes it: the kind of
//! an order, how many numbers follow, and those numbers.

/// The settings that a recording comes with (SoundFont 2.04, 8.1.2).
pub const SETTINGS: usize = 61;
const LENGTHS: usize = 7;
const MOVER: usize = 5;
pub const CONTROLS: usize = 128;
/// 16 channels on each of 256 ports.
const LINES: usize = 4096;

/// Why the orders were not followed. The sound has stopped then.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[repr(u32)]
pub enum Trouble {
    /// The numbers end inside an order.
    CutShort = 1,
    /// No order has this kind, or not this many numbers.
    NotAnOrder = 2,
    /// A recording has another number than the next one.
    WrongNumber = 3,
    /// A recording lies outside its samples, or nobody gave them.
    Outside = 4,
    /// A note is told of a recording that was not taught.
    NoRecording = 5,
    /// A note is on a line that was not told of.
    NoLine = 6,
    /// A note begins that sounds already.
    SoundsAlready = 7,
    /// An order is about a note that does not sound.
    NoNote = 8,
}

/// How a controller moves a setting (8.2).
#[derive(Clone, Copy, Debug)]
pub struct Mover {
    pub source: u16,
    pub target: usize,
    pub amount: f32,
    pub by: u16,
    pub transform: u16,
}

/// The part of a recording that goes round.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Turns {
    Never,
    Always(usize, usize),
    /// Until the key is let go of.
    WhileHeld(usize, usize),
}

#[derive(Debug)]
pub struct Recording {
    /// The samples that it lies in.
    pub sound: usize,
    pub first: usize,
    pub last: usize,
    pub turns: Turns,
    pub rate: f32,
    pub root: f32,
    pub tuning: f32,
    pub settings: [f32; SETTINGS],
    pub movers: Vec<Mover>,
}

impl Recording {
    /// The lowest sample that it plays. A note that was let go of can still be
    /// in the part that went round.
    pub fn lowest(&self) -> usize {
        match self.turns {
            Turns::Never => self.first,
            Turns::Always(from, _) | Turns::WhileHeld(from, _) => self.first.min(from),
        }
    }
}

/// How a line is set. The rules tell all of it each time it changes.
#[derive(Debug)]
pub struct Line {
    pub controls: [u8; CONTROLS],
    pub pressure: f32,
    /// How far the wheel and the tuning move every note.
    pub cents: f32,
}

/// How long the volume or the tone of a note takes for its stages, in blocks,
/// and how much a held note loses, from 0 to 1.
#[derive(Clone, Copy, Debug)]
pub struct Lengths {
    pub waits: f32,
    pub rises: f32,
    pub holds: f32,
    pub falls: f32,
    pub loses: f32,
    pub sinks: f32,
    pub fades: f32,
}

#[derive(Clone, Copy, Debug)]
pub struct Note {
    pub number: i32,
    pub line: usize,
    /// The key that was struck, and the one that sounds.
    pub struck: f32,
    pub key: f32,
    pub velocity: f32,
    pub recording: usize,
    pub volume: Lengths,
    pub tone: Lengths,
}

#[derive(Debug)]
pub enum Order {
    Learn(usize, Box<Recording>),
    Move(usize, Box<Line>),
    Begin(Note),
    LetGo(i32),
    CutOff(i32, f32),
    End(i32),
}

/// Takes the first order off `words`.
pub fn next(words: &mut &[i32]) -> Result<Order, Trouble> {
    let [kind, count, rest @ ..] = *words else {
        return Err(Trouble::CutShort);
    };
    let count = usize::try_from(*count).map_err(|_| Trouble::NotAnOrder)?;
    if count > rest.len() {
        return Err(Trouble::CutShort);
    }
    let (own, rest) = rest.split_at(count);
    *words = rest;
    match (kind, own) {
        (1, own) => learn(own),
        (2, own) => line(own),
        (3, own) => begin(own),
        (4, &[note]) => Some(Order::LetGo(note)),
        (5, &[note, blocks]) if blocks > 0 => Some(Order::CutOff(note, blocks as f32)),
        (6, &[note]) => Some(Order::End(note)),
        _ => None,
    }
    .ok_or(Trouble::NotAnOrder)
}

fn index(word: i32) -> Option<usize> {
    usize::try_from(word).ok()
}

fn learn(words: &[i32]) -> Option<Order> {
    let (&[which, sound, first, last, way, from, to, rate, root, tuning], rest) =
        words.split_first_chunk()?;
    let (settings, movers) = rest.split_first_chunk::<SETTINGS>()?;
    if movers.len() % MOVER != 0 {
        return None;
    }
    let turns = match way {
        0 => Turns::Never,
        1 => Turns::Always(index(from)?, index(to)?),
        2 => Turns::WhileHeld(index(from)?, index(to)?),
        _ => return None,
    };
    let movers = movers.chunks_exact(MOVER).map(|m| {
        Some(Mover {
            source: u16::try_from(m[0]).ok()?,
            target: index(m[1]).filter(|&target| target < SETTINGS)?,
            amount: m[2] as f32,
            by: u16::try_from(m[3]).ok()?,
            transform: u16::try_from(m[4]).ok()?,
        })
    });
    let recording = Recording {
        sound: index(sound)?,
        first: index(first)?,
        last: index(last)?,
        turns,
        rate: rate as f32,
        root: root as f32,
        tuning: tuning as f32,
        settings: settings.map(|v| v as f32),
        movers: movers.collect::<Option<_>>()?,
    };
    Some(Order::Learn(index(which)?, Box::new(recording)))
}

/// Where the wheel, the fine tuning and the coarse one do nothing.
const WHEEL_CENTER: f32 = 8192.;
const COARSE_CENTER: f32 = 64.;

fn line(words: &[i32]) -> Option<Order> {
    let (&[which, pressure, wheel, semitones, cents, fine, coarse], pairs) =
        words.split_first_chunk()?;
    if pairs.len() % 2 != 0 {
        return None;
    }
    let mut controls = [0; CONTROLS];
    for pair in pairs.chunks_exact(2) {
        *controls.get_mut(index(pair[0])?)? = u8::try_from(pair[1]).ok()?;
    }
    let range = semitones as f32 * 100. + cents as f32;
    // FluidSynth's wheel ends a little early: 127 / 128 of the way.
    #[cfg(feature = "fluidsynth-pitch")]
    let range = range * 127. / 128.;
    let from_center = |value: i32| (value as f32 - WHEEL_CENTER) / WHEEL_CENTER;
    let line = Line {
        controls,
        pressure: pressure as f32,
        cents: from_center(wheel) * range
            + from_center(fine) * 100.
            + (coarse as f32 - COARSE_CENTER) * 100.,
    };
    let which = index(which).filter(|&which| which < LINES)?;
    Some(Order::Move(which, Box::new(line)))
}

/// A held note that loses this much is silent.
const ALL: i32 = 1000;

fn lengths(words: &[i32; LENGTHS]) -> Option<Lengths> {
    let &[waits, rises, holds, falls, lost, sinks, fades] = words;
    // The rules promise all of this. Without it a level would not be a number.
    let whole = words.iter().all(|&w| w >= 0) && rises > 0 && falls > 0 && fades > 0;
    (whole && lost <= ALL).then_some(Lengths {
        waits: waits as f32,
        rises: rises as f32,
        holds: holds as f32,
        falls: falls as f32,
        loses: lost as f32 / ALL as f32,
        sinks: sinks as f32,
        fades: fades as f32,
    })
}

fn begin(words: &[i32]) -> Option<Order> {
    let (&[number, line, struck, key, velocity, recording], rest) = words.split_first_chunk()?;
    let (volume, rest) = rest.split_first_chunk::<LENGTHS>()?;
    let tone = <&[i32; LENGTHS]>::try_from(rest).ok()?;
    Some(Order::Begin(Note {
        number,
        line: index(line)?,
        struck: struck as f32,
        key: key as f32,
        velocity: velocity as f32,
        recording: index(recording)?,
        volume: lengths(volume)?,
        tone: lengths(tone)?,
    }))
}
