//! Follows the orders of the rules and adds up what sounds.
use crate::chorus::Chorus;
use crate::envelope::BLOCK;
use crate::filter::Cutoffs;
use crate::orders::{next, Line, Order, Recording, Trouble, Turns};
use crate::reverb::Reverb;
use crate::voice::{Buses, Voice, World};

/// Full scale of a sample, and room for many notes at once. It is the gain
/// FluidSynth starts with.
const GAIN: f32 = 0.2 / 32768.;

pub struct Sound {
    /// The samples of each font.
    sounds: Vec<Vec<i16>>,
    rate: f32,
    recordings: Vec<Recording>,
    lines: Vec<Option<Line>>,
    voices: Vec<Voice>,
    cutoffs: Cutoffs,
    reverb: Reverb,
    chorus: Chorus,
    trouble: Option<Trouble>,
}

impl Sound {
    pub fn new(rate: f32) -> Self {
        Sound {
            sounds: vec![],
            rate,
            recordings: vec![],
            lines: vec![],
            voices: vec![],
            cutoffs: Cutoffs::new(rate),
            reverb: Reverb::new(rate),
            chorus: Chorus::new(rate),
            trouble: None,
        }
    }

    /// Takes the samples of a font. The recordings in it are taught with the
    /// number that this gives.
    pub fn add(&mut self, samples: Vec<i16>) -> usize {
        self.sounds.push(samples);
        self.sounds.len() - 1
    }

    /// Follows orders, one after another. At the first that it cannot follow the
    /// sound stops for good: a guess would play something that nobody decided.
    pub fn follow(&mut self, mut words: &[i32]) -> Result<(), Trouble> {
        if let Some(trouble) = self.trouble {
            return Err(trouble);
        }
        while !words.is_empty() {
            let followed = next(&mut words).and_then(|order| self.obey(order));
            if let Err(trouble) = followed {
                self.trouble = Some(trouble);
                self.voices.clear();
                return Err(trouble);
            }
        }
        Ok(())
    }

    fn obey(&mut self, order: Order) -> Result<(), Trouble> {
        match order {
            Order::Learn(which, recording) => {
                if which != self.recordings.len() {
                    return Err(Trouble::WrongNumber);
                }
                if !self.holds(&recording) {
                    return Err(Trouble::Outside);
                }
                self.recordings.push(*recording);
            }
            Order::Move(which, line) => {
                if which >= self.lines.len() {
                    self.lines.resize_with(which + 1, || None);
                }
                for voice in self.voices.iter_mut().filter(|v| v.note.line == which) {
                    voice.follow(&self.recordings[voice.note.recording], &line);
                }
                self.lines[which] = Some(*line);
            }
            Order::Begin(note) => {
                let recording = self
                    .recordings
                    .get(note.recording)
                    .ok_or(Trouble::NoRecording)?;
                let line = self.lines.get(note.line).and_then(Option::as_ref);
                let line = line.ok_or(Trouble::NoLine)?;
                if self.voices.iter().any(|v| v.note.number == note.number) {
                    return Err(Trouble::SoundsAlready);
                }
                self.voices
                    .push(Voice::new(note, recording, line, self.rate));
            }
            Order::LetGo(note) => self.voice(note)?.let_go(),
            Order::CutOff(note, blocks) => self.voice(note)?.cut_off(blocks),
            Order::End(note) => {
                let at = self.place(note)?;
                self.voices.remove(at);
            }
        }
        Ok(())
    }

    /// The recording is there, and so is the part that goes round. That can begin
    /// before the recording, which never begins behind it.
    fn holds(&self, r: &Recording) -> bool {
        let samples = self.sounds.get(r.sound).map_or(0, Vec::len);
        let turns = match r.turns {
            Turns::Never => true,
            Turns::Always(from, to) | Turns::WhileHeld(from, to) => {
                r.first < to && from < to && to <= samples
            }
        };
        r.first < r.last && r.last <= samples && r.rate > 0. && turns
    }

    fn place(&self, note: i32) -> Result<usize, Trouble> {
        let found = self.voices.iter().position(|v| v.note.number == note);
        found.ok_or(Trouble::NoNote)
    }
    fn voice(&mut self, note: i32) -> Result<&mut Voice, Trouble> {
        let at = self.place(note)?;
        Ok(&mut self.voices[at])
    }

    /// Fills `out`, left and right in turn. After an order that made no sense
    /// nothing sounds, not even the room.
    pub fn render(&mut self, out: &mut [f32]) {
        out.fill(0.);
        if self.trouble.is_some() {
            return;
        }
        let world = World {
            sounds: &self.sounds,
            rate: self.rate,
            cutoffs: &self.cutoffs,
        };
        for out in out.chunks_mut(2 * BLOCK) {
            let frames = out.len() / 2;
            let mut buses: Buses = [[0.; BLOCK]; 4];
            for voice in &mut self.voices {
                let recording = &self.recordings[voice.note.recording];
                voice.render(recording, &world, frames, &mut buses);
            }
            let [left, right, to_reverb, to_chorus] = &buses;
            for (frame, (left, right)) in out.chunks_exact_mut(2).zip(left.iter().zip(right)) {
                frame.copy_from_slice(&[*left, *right]);
            }
            self.reverb.add(&to_reverb[..frames], out);
            self.chorus.add(&to_chorus[..frames], out);
        }
        for value in out {
            *value *= GAIN;
        }
    }
}
