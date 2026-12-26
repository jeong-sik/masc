(** A note as alphaTex writes it: [fret.string]. *)

(** How a note sounds on its beat. *)
type attack =
  | Struck  (** picked on its beat *)
  | Muted  (** [x]: picked dead *)
  | Tied  (** [-]: held on from the earlier note on its string *)

type t = {
  fret : string;  (** as written, [x] for a dead note; a tie's is the fret it holds *)
  on_string : int;  (** 1 is the highest string; always one the tuning has *)
  marked : bool;  (** technique markup rode on it *)
  attack : attack;
}

(** Both readers take how many [strings] the tuning has, and [held], which
    finds the earlier note a tie on a string holds. A tie to a dead note is a
    failure: alphaTab 1.8.4 copies only the dead note's internal fret 0 and
    reads the tie as a held open string, [(0)]. *)

val of_word :
  strings:int ->
  held:(int -> t option) ->
  string ->
  (t * Alphatex_rhythm.length option, Alphatex_failure.t) result
(** A lone note and the [.dur] after it. *)

val of_chord :
  strings:int ->
  held:(int -> t option) ->
  string ->
  (t list, Alphatex_failure.t) result
(** The members of a chord, whitespace apart. No two are on one string: they
    would share a cell. A chord is one beat, so a member has no duration of its
    own and its effect group cannot change one. A tied member holds a note from
    an earlier beat, never one of its own chord. *)
