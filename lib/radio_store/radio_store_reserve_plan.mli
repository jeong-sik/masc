(** The station's opt-in reserve. Only previously reviewed recordings
    supplied by the station's catalogue may enter this selection. *)

type t

val read : home:string -> (t option, string) result
(** [None] means that the operator has removed the plan. An error does
    not withdraw a previous plan. *)

val same : t -> t -> bool
val enabled : t -> string -> bool
val minimum : t -> int
val retry_seconds : t -> int
val curator : t -> string option

val printed : Radio_store_copy.recording -> string
val introduction :
  t -> Radio_store_copy.recording -> script:string -> midnight:int ->
  aired:Radio_store_date.t -> (string, string) result
(** The word choice is stable for one approved script on one broadcast
    day. The spoken month and day are those of the earlier performance.
    A credit can supply pronunciation only for the exact printed pair. *)

type 'a candidate = {
  item : 'a;
  song : Radio_store_copy.recording;
  reserved : bool;  (** Booked or requested, or the station's own music. *)
  playable : bool;
  recent : bool;  (** Under rotation or already played today. *)
}

type history = {
  latest : float;  (** Last start of any song on the channel. *)
  last_start : string -> (float, string) result;  (** Latest among all uploads of that song. *)
}

type 'a choice = { chosen : 'a; last_heard : float option }

val room_for : room:float -> step:float -> seconds:int -> (bool, string) result
(** Enough room for this many whole seconds, the handover tick and
    a strictly positive introduction. *)

val time_left : room:float -> step:float -> Radio_store_copy.recording -> (bool, string) result
val choose :
  t -> room:float -> step:float -> wanted:string list -> draw:(int -> int) ->
  history:(unit -> (history, string) result) -> 'a candidate list -> ('a choice option, string) result
(** Choose the first available fresh recording on the programme's list,
    then draw among the fresh ones. Read full history only for an early
    return. The draw takes the exclusive upper bound. [step] is the
    station tick between the introduction and the recording. *)

val still_free :
  t -> 'a candidate -> previous:float option -> current:float option -> (bool, string) result
(** Re-read reservations and rotation before starting an introduction.
    [previous] is the [last_heard] saved at preparation. *)

val promised :
  owned:bool -> playable:bool -> stop:float -> deadline:float option -> (bool, string) result
(** After an introduction, a late tick or a restart. *)
