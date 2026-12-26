(** Why an alphaTex text is not a score {!Alphatex_score} reads. *)

type unclosed =
  | Comment
  | Quoted_string
  | Effect_group
  | Chord

(** What a directive takes after its name. *)
type argument =
  | Quoted_text
  | Key_signature_name
  | Clef_name
  | Instrument_name
  | Number
  | Two_numbers
  | Note_names
  | Numbers

type t =
  | Unclosed of unclosed
  | Closes_nothing of char  (** a [)] or [}] with nothing open *)
  | Backslash_without_name
  | Unknown_directive of string  (** the name, without its backslash *)
  | Missing_argument of { directive : string; argument : argument }
      (** [directive] is the name as written *)
  | Second_tuning
  | Tuning_after_music
  | Invalid_tuning_group of string
  | Additional_track
  | Additional_staff
  | Unsupported_track_properties of string
  | Unsupported_staff_properties of string
  | Unsupported_instrument of string
  | Instrument_without_tuning
  | Instrument_after_music
  | Invalid_key_signature of string
  | Invalid_clef of string
  | Quoted_without_metadata
  | Duration_outside_subset of string  (** the duration as written *)
  | Chord_dot_without_duration
  | Empty_chord
  | Not_a_note of string  (** the word as written *)
  | Fret_out_of_range of string  (** more digits than a fret has *)
  | Chord_string_twice of int  (** the string two chord members share *)
  | Tie_without_note of int  (** the string of a tie with no note to hold *)
  | Tie_to_dead_note of int  (** the string of a tie whose note is dead *)
  | Effect_without_note
  | Unsupported_rhythm of string  (** the markup: a dot, a tuplet, a grace note *)
  | No_music  (** directives alone: no note and no rest *)
  | Too_many_strings of int
  | String_past_tuning of { string : int; strings : int }
  | Repeat_count_out_of_range of string  (** the count as written *)
  | Alternate_ending_out_of_range of string  (** the ending as written *)

val to_text : t -> string
(** The failure in a sentence a reader can show. *)
