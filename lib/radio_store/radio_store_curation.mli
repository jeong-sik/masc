(** Private reserve assignments. Supply a resolved station, live
    context and plan from the same database observation. Requests,
    replies and delivery checks never admit a song to playout. *)

type inputs = {
  outputs : string list;
  current : bool;
  library : bool;  (** A station library is installed and not suspended. *)
  step : float;
  handoff : float option;
  stage : bool;
  listener : bool;
  promised : bool;
  busy : bool;
  pickup : bool;
  stocked : unit -> (bool, string) result;
  held : Radio_station.Track.t -> (bool, string) result;
  links : Radio_station.Track.t -> (string list, string) result;
}
(** [handoff] is the end of the current, cleared sound. [step] is the
    clock tick. [stocked] asks the approved reserve about availability.
    [held] includes station and listener reservations, rotation and
    waiting songs. [links] follows explicit recording ids only. *)

val request :
  Radio_store_database.writing -> Radio_store_clock.context ->
  plan:Radio_store_reserve_plan.t -> inputs -> (bool, string) result
(** Wake the sender only after commit. A superseded reissue is
    restored with its original identity. *)

val check :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  plan:Radio_store_reserve_plan.t -> inputs -> (Radio_store_recipients.decision, string) result
(** Check the same role, edition, recipient and private line again at
    reservation. A conversation can delay a handoff to a presenter. *)

type viewer = Operator | Member of string

val view :
  Radio_store_database.t -> Radio_store_clock.context -> plan:Radio_store_reserve_plan.t -> inputs ->
  viewer:viewer -> returning:bool -> (Yojson.Safe.t option, string) result
(** Only an authenticated operator may see a retained receipt. [returning]
    means the current guest has finished answering. *)

val for_editor :
  Radio_store_database.t -> Radio_store_clock.context -> plan:Radio_store_reserve_plan.t -> inputs ->
  editor:string -> slot_start:int option -> ((string * Yojson.Safe.t) list, string) result
(** Remind the assigned curator of a received, outstanding request.
    Omit its delivery id even when another story is on the same desk. *)

type change = { response : Yojson.Safe.t; wakes : bool }

val offer :
  Radio_store_database.writing -> Radio_store_clock.context -> plan:Radio_store_reserve_plan.t -> inputs ->
  actor:string -> edition:string -> track:Radio_station.Track.t -> body:string ->
  mark_effect:(unit -> unit) -> (change, Radio_store_command.trouble) result

val redispatch :
  Radio_store_database.writing -> Radio_store_clock.context -> plan:Radio_store_reserve_plan.t -> inputs ->
  delivery_id:string -> mark_effect:(unit -> unit) -> (change, Radio_store_command.trouble) result
(** Operator only. The caller checks the role before entering the
    writer. A later request invalidates the old receipt. *)

val has_proposal :
  Radio_store_database.t -> Radio_store_clock.context -> host:string -> (bool, string) result

val origin :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> host:string ->
  track:Radio_store_tracks.kept -> links:(Radio_station.Track.t -> (string list, string) result) ->
  prior:Radio_store_copy.offer option -> (Radio_store_copy.offer option, string) result
(** Reconcile all recommendations for this recording and opening,
    preserving the earliest deadline across script revisions. *)
