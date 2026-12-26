(** The names alphaTex takes from outside its own grammar: keys, clefs, fretted
    instruments and the notes of a tuning. *)

type mode =
  | Major
  | Minor

type key = {
  fifths : int;  (** sharps, and negative for flats *)
  mode : mode;
}

val key_of_name : string -> key option

(** alphaTab 1.8.4's clefs (AlphaTex1EnumMappings.clef). *)
type clef =
  | Neutral
  | C3
  | C4
  | F4
  | G2

val clef_of_name : string -> clef option

(** What a bar is played under, which alphaTab carries on to the bars after it
    until a directive says otherwise. None of it moves a fret or a count. *)
type setting = {
  meter : int option * int option;
      (** the two numbers of the time signature; [None] for one no int holds *)
  key : key;
  clef : clef;
}

val initial_setting : setting
(** alphaTab's own before any directive: 4/4, C major, the treble clef. *)

val is_fretted_instrument : string -> bool
(** A General MIDI program from 24 to 39, the guitars and basses, or the
    standard name of one. *)

val line_name : string -> string option
(** [line_name word] is the note of a tuning without its octave: [E4] names its
    line [E]. [None] when the word is not a note with an octave. *)
