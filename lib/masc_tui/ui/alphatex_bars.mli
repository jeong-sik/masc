(** The bars of a score while it is read.

    The bars are alphaTab 1.8.4's: a bar is its directives and then its beats.
    A bar with no beat is kept, because alphaTab plays it as a rest and a tie
    counts it. *)

type beat = {
  start : int;  (** in ticks, from the start of its measure *)
  span : int;  (** in ticks *)
  duration : Alphatex_rhythm.duration;  (** how the beat reads, for a cell to draw *)
  marked : bool;  (** a rhythm effect rode on it *)
  notes : Alphatex_note.t list;  (** [[]] is a rest; at most one note on a string *)
}

type measure = {
  ticks : int;  (** the ticks its beats take *)
  beats : beat list;
      (** [[]] is a bar with no beat, which alphaTab plays as a rest for the
          whole bar *)
  repeat_start : bool;  (** a [\ro] opened this bar *)
  repeat_end : int option;  (** a [\rc N] closed it: the count of total plays *)
  endings : int list;  (** [\ae] numbers, ascending, no two alike *)
}

type t

val empty : t
(** One open bar with nothing in it. A beat lasts a quarter until one says
    otherwise. *)

val started : t -> bool
(** A beat or a bar line has been read. *)

val measures : t -> measure list
(** The measures so far. alphaTab drops the bars with no beat from the end of a
    score, up to one that carries a change of its own; [[]] when no bar has a
    beat. *)

(** {1 Beats} *)

val add : t -> ?length:Alphatex_rhythm.length -> Alphatex_note.t list -> t
(** A beat that says its [length] sets it for the beats after it. *)

val set_length : t -> Alphatex_rhythm.length -> t
(** For the beats that follow. *)

val set_latest_length : t -> Alphatex_rhythm.length -> t option
(** Also for the beats that follow. [None] when the open bar has no beat. *)

val reshape_latest :
  t ->
  markup:string ->
  (Alphatex_rhythm.length -> Alphatex_rhythm.duration) ->
  (t, Alphatex_failure.t) result
(** Changes how long the latest beat lasts, and nothing after it. [markup] is
    the group that asks for it, for the failure to name. *)

val mark_latest : t -> (t, Alphatex_failure.t) result
(** Technique markup rode on the notes of the latest beat. *)

val held : t -> int -> Alphatex_note.t option
(** The note a tie on this string holds: the latest earlier one there, past
    rests and notes on other strings, in the open bar or the three before it,
    which is where alphaTab looks. With none, alphaTab plays the tie as an open
    string. *)

(** {1 Bars} *)

val close : t -> t

val before_directive : t -> t
(** A directive after a beat starts the next bar. *)

(** Each of these stands at the start of the open bar, and makes it a bar with
    a change of its own. *)

val open_repeat : t -> t

val close_repeat : t -> plays:int -> t
(** The latest count wins. *)

val add_endings : t -> int list -> t
val note_change : t -> t

val set : t -> (Alphatex_notation.setting -> Alphatex_notation.setting) -> t
(** The setting of the open bar and those after it. It is a change only when it
    differs from the bar before. *)
