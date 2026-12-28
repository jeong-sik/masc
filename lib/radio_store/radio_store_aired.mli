(** Read finished microphone turns in start order. This internal module
    shares the exact same evidence with current scripts and past shifts. *)

val in_full : finished:bool -> seconds:float -> started:float -> ended:float -> bool
(** Completion from the immutable playout facts, independent of a later clock reading. *)

val complete : finished:bool -> seconds:float -> started:float -> ended:float -> through:float -> bool
(** Compare the actual end with the full duration at the time of recording. *)

type span = {
  channel : string;
  host : string;
  programme : string;
  first : float;
  past : float;
  through : float;
  floor : int;
  ceiling : int option;
  archived : bool;
}

type line = private { id : string; text : string; ended : float; seconds : float; seq : int }
type review = private { line : line; details : Radio_store_fields.fields }

val live :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> host:string -> (span option, string) result

val lines : Radio_store_database.t -> span -> string option -> (line list, string) result
(** With a reference, read just its turn even when it has left the
    last three. Interruptions still close a live citation. *)

val for_cover :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_standby.kept ->
  (line option * line option, string) result
(** The primary's last complete line and the invited substitute's last
    accepted recording since the interruption. Caller verifies the offer. *)

val citation : line -> Radio_store_fields.fields

val read : Radio_store_database.t -> span -> author:bool -> (review list, string) result
(** Only the author sees approval feedback on their own note. *)

val page : review list -> Radio_store_fields.fields
