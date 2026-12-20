(** Modular TUI Studio Sub-Store: Consistent Modal Keymap, DAW Step Sequencer,
    MIDI Transport, and Guitar Tab / `alphaTex` Score Engine.

    Standalone TUI session state store mirroring `/music` terms
    (`Phrase`, `Arrangement`, `Take`, `Region`, `Audition`, and `alphaTex`)
    from `docs/spec/00-glossary.md` without reusing `/music` runtime types.
    Keeps TUI state/update decoupled into a pure Elm store instead of bloating
    `lib/masc_tui/store/update_nav.ml`. *)

type input_mode =
  | Mode_normal
  | Mode_command of string
  | Mode_perform

type focus_pane =
  | Pane_sequencer
  | Pane_guitar_tab
  | Pane_arrangement

type transport_state =
  | Stopped
  | Playing
  | Recording_take of { take_id : string }

type fret_note = {
  step_idx : int;
  string_idx : int;
  (** 1 = high E, 6 = low E in standard 6-string guitar numbering. *)
  fret : int;
  duration_denom : int;
  (** 4 = quarter, 8 = eighth, 16 = sixteenth in alphaTex syntax. *)
  velocity : int;
}

type phrase_track = {
  phrase_id : string;
  name : string;
  midi_channel : int;
  muted : bool;
  steps : bool array;
  (** 16-step drum/synth gate grid per bar. *)
}

type region = {
  region_id : string;
  phrase_id : string;
  start_bar : int;
  length_bars : int;
}

type state = {
  mode : input_mode;
  focus : focus_pane;
  transport : transport_state;
  bpm : int;
  playhead_step : int;
  cursor_track : int;
  cursor_step : int;
  cursor_string : int;
  tracks : phrase_track list;
  arrangement : region list;
  tab_notes : fret_note list;
  committed_takes : string list;
}

type key_input =
  | Key_char of char
  | Key_esc
  | Key_enter
  | Key_space
  | Key_tab
  | Key_backspace
  | Key_left
  | Key_right
  | Key_up
  | Key_down

type studio_effect =
  | Eff_midi_trigger of {
      midi_channel : int;
      note : int;
      velocity : int;
    }
      (** Silent headless MIDI transport note trigger; ignored by the TUI store
          (no external MIDI hardware output). *)
  | Eff_midi_all_notes_off
      (** Silent headless MIDI transport panic/stop event; ignored by the TUI
          store (no external MIDI hardware output). *)
  | Eff_audition_alphatex of string
      (** TUI state feedback effect indicating an alphaTex score audition
          request; surfaced as a status toast in `Masc_tui_store.Update`. *)
  | Eff_commit_take of {
      take_id : string;
      alphatex : string;
    }
      (** TUI state feedback effect emitted after a validated
          `:commit <take_id>` records a new take; surfaced as a success toast
          in `Masc_tui_store.Update`. *)
  | Eff_execute_command of string
      (** TUI state feedback effect for an unrecognized colon command;
          surfaced as a warning toast in `Masc_tui_store.Update`. *)
  | Eff_status_toast of string
      (** TUI state feedback effect carrying a status message; surfaced as an
          info toast in `Masc_tui_store.Update`. *)

val standard_guitar_midi_base : int array
val standard_guitar_labels : string array

val init_default : ?bpm:int -> unit -> state

val step_key : state -> key_input -> state * studio_effect list

val advance_clock_tick : state -> state * studio_effect list

val render_alphatex : bpm:int -> fret_note list -> string

val render_ascii_tab :
  ?steps:int ->
  fret_note list ->
  string list

val render_sequencer_grid : state -> string list

val state_to_yojson : state -> Yojson.Safe.t
