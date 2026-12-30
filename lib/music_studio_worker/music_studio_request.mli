(** A request for a phrase: what a musician selected in a song and asked of a
    Keeper, and what became of it. *)

module Laws = Studio_arrangement_laws
module Shape = Argument_shape

type source =
  | Part of string  (** A MIDI part that the phrase is written to go with. *)
  | Bars_of of string  (** A MIDI part whose notes in the range the phrase takes the place of. *)
  | Track of int  (** An audio track of a Cubase project. *)

type selection = {
  project_id : string;
  request_id : string;
  expected_revision : string;
  source : source;
  start_tick : int;
  end_tick : int;
  keeper : string;
  instruction : string;
}

type part = { name : string; program : int option; percussion : bool option }
type note = { tick : int; duration : int; pitch : int; velocity : int }
type phrase = { new_part : part; notes : note list }

type t = {
  asked : selection;
  now : (phrase, string) Laws.progress;  (** With the revision of the song that has it. *)
  channel : int option;
  (** The MIDI channel that the music programs gave the part, or that of the bars it takes the place of. *)
}

val longest_name : int
(** In characters. *)

val name : string Shape.t
val midi_byte : int Shape.t
val velocity : int Shape.t
(** 0 would end a note. *)

val selection : selection Shape.fields
val part : part Shape.t
val note : note Shape.t
val notes : note list Shape.t
val phrase : phrase Shape.fields

val range : selection -> int * int
val lengths : phrase -> (int * int) list
(** Where each note starts, and how long it sounds. *)

val fields : t -> (string * Yojson.Safe.t) list
(** As it is kept, and as the musician and the Keeper see it. *)

val range_fields : selection -> (string * Yojson.Safe.t) list

val source_fields : selection -> (string * Yojson.Safe.t) list
(** Which part or track it is. *)

val replaced_fields : selection -> (string * Yojson.Safe.t) list
(** The bars that the phrase takes the place of, for a check of the phrase there. Nothing for a phrase that is a part
    of its own. *)

val phrase_fields : phrase -> (string * Yojson.Safe.t) list

val of_text : string -> (t, string) result
(** Reads {!fields}. *)
