(** Next-day production and the next programme's music research.
    Use the same resolved station and transaction to find the team,
    book work and check it immediately before sending. *)

type job = Day_plans | Music_research

val observe :
  Radio_store_database.writing -> Radio_station.Config.t ->
  live:bool -> current:bool -> at:float -> heartbeat:float option -> (unit, string) result
(** At a clock cut, remember a day that has begun. [heartbeat] is the
    last completed observation, including one ahead of a clock rollback. *)

val request :
  Radio_store_database.writing -> Radio_station.Config.t -> job ->
  outputs:string list -> current:bool -> at:float -> heartbeat:float option -> (unit, string) result
(** One transaction per job. The caller supplies the resolved roster
    including temporary channels. A rejected settings file keeps the
    pending work unchanged. A music desk after a gap cannot leapfrog
    an earlier programme that has no music editor. *)

val check :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  outputs:string list -> current:bool -> heartbeat:float option -> (Radio_store_recipients.decision, string) result
(** Use only for [Day_plan] and [Music_research] editorial notices.
    Calendar and news notices belong to their own desks. Re-evaluate
    the original private desk and edition without changing any
    assignment. [Wait] postpones the original notice. *)

val day_plan :
  Radio_store_database.t -> Radio_station.Config.t -> channel:string -> actor:string option ->
  current:bool -> at:float -> heartbeat:float option -> start:int option ->
  (Yojson.Safe.t, Radio_store_command.trouble) result
(** In the caller's read transaction, consult the next local day as the
    channel's editor or as the authenticated operator ([None]). [start]
    pins the call to the day offered. This read needs no connected desk. *)

type work = {
  plans : Yojson.Safe.t list;
  research : Yojson.Safe.t list;
  next_assignment : Yojson.Safe.t option;
      (** The member of [research] for the requested channel and start, if any. *)
}

val mine :
  ?next:(string * int) -> Radio_store_database.t -> Radio_station.Config.t -> actor:string option -> outputs:string list ->
  current:bool -> at:float -> heartbeat:float option -> (work, string) result
(** For a live editor on a private line, across all channels. Includes
    only missing editions and current, unsettled research. Read inside
    the same transaction as the resolved station and heartbeat. No
    assignment, notification or acknowledgement is written. Only the
    general station report includes this list. Omit it from discussions
    and the reserve view. *)

val assignments :
  Radio_store_database.t -> Radio_station.Config.t -> actor:string option -> outputs:string list ->
  current:bool -> at:float -> (Yojson.Safe.t list, string) result
(** The short private desk report. Read no plans or later programmes. *)
