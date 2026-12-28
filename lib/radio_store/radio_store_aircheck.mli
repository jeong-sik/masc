(** A presenter compares completed turns on the microphone. No call here
    changes what went on the air. Load the current roster, including
    temporary channels, in the caller's transaction. The actor comes
    from the authenticated port. [None] denotes the operator. *)

val recent :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> host:string -> reader:string option ->
  (Yojson.Safe.t option, string) result
(** The authorized script reader sees the last complete turns of the
    current host. Only that host sees the editor's approval feedback. *)

val heard :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> host:string -> string ->
  (bool, string) result
(** A new observation must concern a line the author can currently
    see in [recent]. No private feedback leaves this check. *)

val citation :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> host:string -> segment:string ->
  (Yojson.Safe.t option, string) result
(** Recheck the current draft's reference, even after three more turns. *)

val for_relief :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> actor:string option -> history:bool ->
  busy:(string -> (bool, string) result) -> closing:(unit -> (bool, string) result) ->
  room:(unit -> (bool, string) result) -> string ->
  ((Radio_store_standby.kept * Radio_store_fields.fields) option, string) result
(** Re-read one offer in the caller's current station snapshot and
    verify the same channel, presenter, roster and time as for delivery.
    Only its invited substitute can see the last completed lines. The
    operator can see the offer. An unrelated Keeper gets no entry. *)

val active :
  Radio_store_database.t -> Radio_station.Config.t -> current:bool -> host:string -> at:float ->
  ((Radio_store_shifts.kept * Radio_store_fields.fields) option, string) result
(** Supply the authenticated caller as [host]. For their actual shift,
    return the route to the previous observed shift of the same host
    on the same channel, when permitted. *)

val report :
  Radio_store_database.t -> Radio_station.Config.t -> current:bool -> actor:string option ->
  channel:string option -> id:string -> at:float ->
  (Radio_store_shifts.kept * Radio_store_fields.fields, Radio_store_command.trouble) result
(** Authorize the report before reading the shared timeline. Only the
    completed shift's presenter gets the private fields. Never publish
    these fields as part of the shared report. *)

type correction

val correction : Radio_store_fields.fields -> (correction, string) result
(** The revision and self-review of a [reflect] action. The caller
    checks the outer fields and the shift identifier. *)

val reflect :
  Radio_store_database.writing -> Radio_station.Config.t -> current:bool -> actor:string option ->
  channel:string option -> id:string -> at:float -> fits:(Yojson.Safe.t -> bool) ->
  mark_effect:(unit -> unit) -> correction -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** Recheck ownership, recorded speech and revision under the writer.
    An identical retry does not write. The response must fit before
    the first effect. A storage error must roll back the transaction. *)
