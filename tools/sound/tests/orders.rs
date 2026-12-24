//! Orders that make no sense stop the sound and say why. None of them may read
//! outside the samples or end the program.
use masc_sound::orders::{Trouble, SETTINGS};
use masc_sound::sound::Sound;
use masc_sound::{
    samples_new, samples_next, sound_add, sound_follow, sound_words, Player, MOST_FRAMES,
};

const RATE: f32 = 44100.;
const SAMPLES: usize = 400;
const SOUND: i32 = 1;

fn sound() -> Sound {
    let wave = |i: usize| (8000. * (i as f32 / 20. * std::f32::consts::TAU).sin()) as i16;
    let mut sound = Sound::new(RATE);
    // The recordings here are in the second one.
    assert_eq!(sound.add(vec![0; 10]), 0);
    assert_eq!(sound.add((0..SAMPLES).map(wave).collect()), SOUND as usize);
    sound
}

fn order(kind: i32, words: &[i32]) -> Vec<i32> {
    [&[kind, words.len() as i32], words].concat()
}

/// Recording `which`, from 0 to `last`, of which the part from 100 to `to` goes
/// round.
fn learn(which: i32, last: i32, to: i32) -> Vec<i32> {
    learn_moved(which, last, to, &[])
}
/// The same, with controllers that move its settings.
fn learn_moved(which: i32, last: i32, to: i32, movers: &[[i32; 5]]) -> Vec<i32> {
    learn_from(SOUND, which, last, to, movers)
}
fn learn_from(sound: i32, which: i32, last: i32, to: i32, movers: &[[i32; 5]]) -> Vec<i32> {
    let mut settings = [0; SETTINGS];
    settings[8] = 13500; // the filter lets everything through
    settings[46] = -1; // the key that was struck is the one that sounds
    settings[56] = 100; // a semitone for each key
    order(
        1,
        &[
            &[which, sound, 0, last, 1, 100, to, 44100, 60, 0],
            &settings[..],
            &movers.concat(),
        ]
        .concat(),
    )
}
/// The same recording, from another sample on.
fn from_sample(first: i32, mut learn: Vec<i32>) -> Vec<i32> {
    assert_eq!(learn[4], 0);
    learn[4] = first;
    learn
}
fn line(which: i32) -> Vec<i32> {
    order(2, &[which, 0, 8192, 2, 0, 8192, 64])
}
fn begin(note: i32, line: i32, recording: i32) -> Vec<i32> {
    let lengths = [0, 1, 0, 1, 0, 0, 100];
    let note = [note, line, 60, 60, 100, recording];
    order(3, &[&note[..], &lengths, &lengths].concat())
}

fn render(sound: &mut Sound) -> Vec<f32> {
    let mut out = vec![0.; 2 * 1000];
    sound.render(&mut out);
    out
}
fn is_quiet(sound: &mut Sound) -> bool {
    render(sound).iter().all(|&x| x == 0.)
}

#[test]
fn a_note_sounds_until_it_is_ended() {
    let mut sound = sound();
    assert!(is_quiet(&mut sound));
    sound
        .follow(&[learn(0, 400, 400), line(0), begin(7, 0, 0)].concat())
        .unwrap();
    assert!(!is_quiet(&mut sound));
    assert!(!is_quiet(&mut sound));
    sound.follow(&order(6, &[7])).unwrap();
    assert!(is_quiet(&mut sound));
}

#[test]
fn a_recording_can_begin_inside_the_part_that_goes_round() {
    let mut sound = sound();
    let learn = from_sample(299, learn(0, 400, 300));
    sound
        .follow(&[learn, line(0), begin(7, 0, 0)].concat())
        .unwrap();
    // It goes on far longer than there are samples behind its begin.
    assert!(!is_quiet(&mut sound));
    assert!(!is_quiet(&mut sound));
}

#[test]
fn wrong_orders_stop_the_sound_and_say_why() {
    let wrong = [
        (vec![4], Trouble::CutShort),
        (vec![4, 1], Trouble::CutShort),
        (order(9, &[]), Trouble::NotAnOrder),
        (vec![4, -1], Trouble::NotAnOrder),
        (order(4, &[7, 7]), Trouble::NotAnOrder),
        (order(1, &[1, 0, 400]), Trouble::NotAnOrder),
        (line(i32::MAX), Trouble::NotAnOrder),
        (learn(2, 400, 400), Trouble::WrongNumber),
        (learn(1, 401, 400), Trouble::Outside),
        (learn(1, 0, 400), Trouble::Outside),
        (learn(1, 400, 401), Trouble::Outside),
        (learn(1, 400, 100), Trouble::Outside),
        (from_sample(300, learn(1, 400, 300)), Trouble::Outside),
        (learn_from(0, 1, 400, 400, &[]), Trouble::Outside),
        (learn_from(2, 1, 400, 400, &[]), Trouble::Outside),
        (learn_from(-1, 1, 400, 400, &[]), Trouble::NotAnOrder),
        (begin(8, 0, 1), Trouble::NoRecording),
        (begin(8, 1, 0), Trouble::NoLine),
        (begin(7, 0, 0), Trouble::SoundsAlready),
        (order(4, &[8]), Trouble::NoNote),
        (order(5, &[8, 10]), Trouble::NoNote),
        (order(5, &[7, 0]), Trouble::NotAnOrder),
        (order(6, &[8]), Trouble::NoNote),
    ];
    for (words, trouble) in wrong {
        let mut sound = sound();
        sound
            .follow(&[learn(0, 400, 400), line(0), begin(7, 0, 0)].concat())
            .unwrap();
        assert!(!is_quiet(&mut sound));
        assert_eq!(sound.follow(&words), Err(trouble), "{words:?}");
        assert!(is_quiet(&mut sound), "{words:?}");
        // It does not come back with an order that it could follow.
        assert_eq!(sound.follow(&line(0)), Err(trouble), "{words:?}");
    }
}

/// Tells a page's player orders, as the page does.
fn tell(player: &mut Player, words: &[i32]) -> u32 {
    let room = sound_words(player, words.len());
    unsafe { std::slice::from_raw_parts_mut(room, words.len()) }.copy_from_slice(words);
    sound_follow(player)
}

#[test]
fn a_font_comes_in_parts_and_what_the_page_leaves_out_is_silent() {
    let mut player = Player::new(RATE);
    // Of the first font nothing is written, and of the second one half.
    samples_new(&mut player, SAMPLES);
    samples_next(&mut player, SAMPLES);
    assert_eq!(sound_add(&mut player), 0);
    samples_new(&mut player, SAMPLES);
    let half = samples_next(&mut player, SAMPLES / 2);
    unsafe { std::slice::from_raw_parts_mut(half, SAMPLES / 2) }.fill(8000);
    assert_eq!(sound_add(&mut player), 1);
    let all = learn_from(0, 0, 400, 400, &[]);
    assert_eq!(
        tell(&mut player, &[all, line(0), begin(7, 0, 0)].concat()),
        0
    );
    assert!(player.render(1000).iter().all(|&x| x == 0.));
    let half = learn_from(1, 1, 200, 200, &[]);
    assert_eq!(tell(&mut player, &[half, begin(8, 0, 1)].concat()), 0);
    assert!(player.render(1000).iter().any(|&x| x != 0.));
    // The font is as long as what came of it, and no longer.
    let longer = learn_from(1, 2, 201, 200, &[]);
    assert_eq!(tell(&mut player, &longer), Trouble::Outside as u32);
}

#[test]
fn as_many_frames_come_as_were_asked_for() {
    let mut player = Player::new(RATE);
    for frames in [0, 1, 64, MOST_FRAMES] {
        assert_eq!(player.render(frames).len(), 2 * frames);
    }
}

#[test]
#[should_panic(expected = "too many frames at once")]
fn more_frames_than_there_is_room_for_are_refused() {
    Player::new(RATE).render(MOST_FRAMES + 1);
}

/// Numbers from 0 up to `n`, the same ones each time (xorshift).
struct Chance(u32);
impl Chance {
    fn below(&mut self, n: u32) -> i32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 17;
        self.0 ^= self.0 << 5;
        (self.0 % n) as i32
    }
}

#[test]
fn whatever_is_said_the_sound_stays_a_number() {
    // The velocity moves the pitch and the volume, and the wheel the cutoff.
    let movers = [
        [2, 51, 12, 0, 0],
        [1282, 48, 960, 0, 0],
        [129, 8, -2400, 0, 2],
    ];
    let mut chance = Chance(20261224);
    let mut followed = 0;
    for _ in 0..3000 {
        let mut sound = sound();
        let learnt = learn_moved(0, 400, 400, &movers);
        let mut words = [learnt, line(0), begin(1, 0, 0)].concat();
        for _ in 0..chance.below(4) {
            let at = chance.below(words.len() as u32) as usize;
            words[at] = match chance.below(5) {
                0 => i32::MIN + chance.below(3),
                1 => i32::MAX - chance.below(3),
                2 => chance.below(40000) - 20000,
                3 => chance.below(1000) - 100,
                _ => chance.below(4),
            };
        }
        followed += i32::from(sound.follow(&words).is_ok());
        let is_number = |sound: &mut Sound| render(sound).iter().all(|x| x.is_finite());
        assert!(is_number(&mut sound), "{words:?}");
        let _ = sound.follow(&order(4, &[1]));
        assert!(is_number(&mut sound), "{words:?}");
    }
    assert!((500..2900).contains(&followed), "{followed} were followed");
}
