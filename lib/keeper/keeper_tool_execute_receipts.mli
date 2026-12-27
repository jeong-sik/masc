(** What the shim reported about each process one Execute call started.

    One collector belongs to exactly one call. Both an Observe attempt and
    the later authorized stages add their own report, without consulting
    endpoint-wide latest status. *)

type t

val create : unit -> t
val record : t -> Keeper_sandbox_remote.execution_observation -> unit

val all : t -> Keeper_sandbox_remote.execution_observation list
(** Oldest first. *)

type mark

val mark : t -> mark

val since : t -> mark -> Keeper_sandbox_remote.execution_observation list
(** The reports added after [mark] was taken, oldest first. *)

type command_observation =
  | Command_result_observed
  | Command_request_not_sent
  | Command_refused of string  (** The shim's reason. *)
  | Command_effect_unknown

val command_observation :
  Keeper_sandbox_remote.execution_observation list -> command_observation
(** How far one dispatch got, read from its reports together. *)

val evidence_field :
  Keeper_sandbox_remote.execution_observation list -> string * Yojson.Safe.t
(** Every report, under [shim_execution_evidence]. *)

val model_fields :
  Keeper_sandbox_remote.execution_observation list -> (string * Yojson.Safe.t) list
(** {!evidence_field} for a completed call's answer: nothing when the reports
    are one usual receipt. An Observe or Guest_local stage, a refusal, a setup
    failure, a missing acknowledgement, a missing receipt or several stages
    still reach the model (#34112). The ledger keeps every report either way
    (#39035). *)
