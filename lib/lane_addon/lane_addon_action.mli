(** One request identity belongs to one worker incarnation. A package's confirmed
    result is explicitly distinct from the host merely queuing or dispatching it. *)
type state = Lane_action_laws.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown
type receipt = {
  instance_id : string;
  incarnation : string;
  request_id : string;
  requester : string;
  executor : Lane_addon_lifecycle.resource option;
  input_sha256 : string;
  action : Yojson.Safe.t;
  state : state;
  result : Yojson.Safe.t option;
  detail : string option;
}
type package_status = Lane_action_laws.package_status =
  | Package_confirmed | Package_failed_before_effect | Package_outcome_unknown
type package_result = { status : package_status; result : Yojson.Safe.t; output : Lane_addon_types.output option }
(** A worker may report [None] when it could not produce a new
    observation for a refusal or an uncertain effect. It is distinct
    from observing a table with no rows. Confirmations require evidence. *)

val state_name : state -> string
val to_json : receipt -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (receipt, string) result
(** Confirmed receipts require a retained object result. Other states may have
    no result, including an unknown outcome after a lost worker reply. *)

val canonical : Yojson.Safe.t -> (Yojson.Safe.t, string) result
val arguments : instance_id:string -> request_id:string -> action:Yojson.Safe.t -> Yojson.Safe.t
val context : string -> Yojson.Safe.t
val validate_schema : Yojson.Safe.t -> (unit, string) result
val validate_value_schema : Yojson.Safe.t -> (unit, string) result
(** General tool/output contracts accept explicit open objects as well as
    closed ones. Declared fields remain checked; open contents must still be
    canonical JSON. Action-envelope schemas remain recursively closed. *)

val validate_value : schema:Yojson.Safe.t -> name:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Pure schema and value validation, including nested [oneOf] alternatives.
    Candidate branches produce no tool-validation logs, counters or span events;
    the returned error belongs to the caller's actual validation boundary. *)

(** Purely check and canonicalize an input against an already accepted schema.
    Emits no tool-validation telemetry. *)
val validate_input : schema:Yojson.Safe.t -> name:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result

val validate : schema:Yojson.Safe.t -> name:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Pure action-envelope schema and input validation, with the same observation
    boundary as {!validate_value}. *)

val input_digest : Yojson.Safe.t -> string
val decode_result : store:Lane_addon_store.t -> Yojson.Safe.t -> (package_result, string) result
(** An explicit null output carries only a refusal or uncertainty. A
    missing field is an invalid worker reply, including for failures. *)
