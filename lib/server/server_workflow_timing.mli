(** A deliberate edit to the repeat rule of an existing schedule. A
    routing-only change never recalculates when the next occurrence is due. *)
type t

val active
  :  config:Workspace.config
  -> keeper_caller:Keeper_access.caller
  -> (Schedule_domain.schedule_request list, string) result
(** Active recurring registrations the caller can see. Only read the
    primary ledger for edits. *)

val read : Otoml.t -> (Schedule_domain.recurrence, string) result
val render : Schedule_domain.recurrence -> string
(** Inline TOML tables use the scheduler's recurrence vocabulary. *)

val plan
  :  now:float
  -> Schedule_payload_projection.known_kind
  -> Schedule_domain.schedule_request
  -> Schedule_domain.recurrence option
  -> (t, string) result

val changes : t -> bool
val compared : t -> Yojson.Safe.t
(** A new rule must still replace the same upcoming occurrence. Calendar
    edits also compare the exact first run of the proposed rule. An interval
    is relative to the time the edit commits. *)

val diff : Schedule_domain.schedule_request -> t -> string

val update
  :  config:Workspace.config
  -> Schedule_payload_projection.known_kind
  -> Schedule_domain.schedule_request
  -> t
  -> payload:Yojson.Safe.t
  -> (Schedule_domain.schedule_request, Schedule_service.service_error) result
(** The caller admits the original target before this update and compares
    the preview. The store rechecks the instance and any in-flight action. *)

val recorded
  :  config:Workspace.config
  -> agent:string
  -> Server_settings_apply.chosen
  -> (unit -> (Server_settings_apply.outcome, string) result)
  -> Server_settings_apply.applied
(** The call and its outcome share a cancellation boundary. *)
