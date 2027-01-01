(** Typed projection and registry for schedule payload envelopes.

    The schedule domain keeps payloads opaque. This module is the boundary that
    names the payload kinds MASC can understand, validates their objective
    schemas, and returns typed views for production dispatch. *)

type known_kind =
  | Keeper_wake
  | Lane_act
      (** One action for a declared Lane Add-on installation's live worker
          (RFC operator-quiz §4.7). Body: [installation_id], [action]. *)

type support_status =
  | Supported
  | Unsupported
  | Unknown

type creation_rejection =
  | Creation_invalid_payload of string
  | Creation_invalid_supported_payload of known_kind * string
  | Creation_unsupported_kind of string

type dispatch_rejection =
  | Dispatch_invalid_payload of string
  | Dispatch_invalid_supported_payload of known_kind * string
  | Dispatch_unsupported_kind of string

type payload_view

val support_status_to_string : support_status -> string
val creation_rejection_message : creation_rejection -> string
val dispatch_rejection_message : dispatch_rejection -> string

val validate_request_payload_for_creation_detailed
  :  payload:Yojson.Safe.t
  -> (unit, creation_rejection) result

(** Extract the wake target keeper name from a creation payload. [Ok (Some name)]
    for a structurally complete [masc.keeper_wake] payload, [Ok None] for any
    other kind (creation validation rejects those separately). Total on raw
    JSON so callers can consult the target before the request is persisted. *)
val creation_keeper_wake_target
  :  payload:Yojson.Safe.t
  -> (string option, string) result

(** Extract the target Lane Add-on [installation_id] from a creation payload.
    [Ok (Some id)] for a structurally complete [masc.lane_act] payload,
    [Ok None] for any other kind. *)
val creation_lane_act_installation_id
  :  payload:Yojson.Safe.t
  -> (string option, string) result

val delivery_of_payload
  :  Yojson.Safe.t
  -> (Schedule_supported_kinds.keeper_wake_delivery, string) result
(** How a [masc.keeper_wake] payload's due wake reaches its Keeper: the
    [delivery] body field, or the default when it is absent. The default for any
    other payload, which has no delivery. [Error] for an unknown [delivery]. *)

(** How a due [masc.keeper_wake] reaches its Keeper, with the name of the
    schedule when that is a receipt ({!Schedule_supported_kinds.receipt_key}). *)
type keeper_wake_route =
  | Queue_route
  | Receipt_route of Schedule_supported_kinds.receipt_key
  | Patchbay_route

val route_of_payload : Yojson.Safe.t -> (keeper_wake_route, string) result
(** The route of a [masc.keeper_wake] payload; [Queue_route] for any other
    payload. [Error] for an unknown [delivery], a queue delivery that holds a
    [receipt_key], or a receipt delivery that holds none. *)

val set_keeper_wake_receipt_key :
  payload:Yojson.Safe.t ->
  key:Schedule_supported_kinds.receipt_key ->
  (Yojson.Safe.t, string) result
(** Stamp the key of a receipt delivery into a Keeper wake payload. A key the
    payload already holds is replaced, never trusted. A queue delivery and any
    other payload kind get none. *)

val keeper_participants : Schedule_domain.schedule_request -> string list
(** The automated creator, followed by a distinct decoded wake target. Human
    and system actor IDs are not Keeper identities. An absent or malformed
    target adds no participant; the creator remains visible for diagnosis. *)

val visible_to_keeper : string option -> Schedule_domain.schedule_request -> bool
(** [None] selects the full inventory. [Some name] selects only requests in
    which [name] participates, as creator or wake target. *)

val public_payload_json : Yojson.Safe.t -> Yojson.Safe.t
(** Omit the internal result delivery registration from display copies.
    Dispatch and payload digests use the original stored payload. *)

val set_keeper_wake_result_delivery :
  payload:Yojson.Safe.t ->
  channel:Keeper_continuation_channel.t option ->
  (Yojson.Safe.t, string) result
(** Stamp the creation-boundary result policy into a Keeper wake payload.
    A routable current continuation becomes [reply_to_origin]; absence or an
    unroutable continuation becomes explicit [none]. Caller-supplied delivery
    coordinates are replaced, never trusted. *)

val dispatch_view_detailed
  :  Schedule_domain.schedule_request
  -> (known_kind * payload_view, dispatch_rejection) result

val support_status : Schedule_domain.schedule_request -> support_status
val kind : Schedule_domain.schedule_request -> string option

val dispatch_tool_for_request_result
  :  Schedule_domain.schedule_request
  -> (string, dispatch_rejection) result

val target_summary : Schedule_domain.schedule_request -> string option * string option

(** [wake_keeper_name request] is the bare keeper name a [masc.keeper_wake]
    payload targets, without the ["keeper:"] display prefix that
    [target_summary] carries. [None] for every other payload kind and for a
    malformed payload (logged, same policy as [target_summary]). Consumers
    that need the keeper identity read this instead of parsing the prefixed
    display string. *)
val wake_keeper_name : Schedule_domain.schedule_request -> string option

(** Like {!wake_keeper_name}, returning [Error] when the stored payload envelope
    cannot be decoded so authorization callers fail closed. *)
val wake_keeper_name_result
  :  Schedule_domain.schedule_request
  -> (string option, string) result

(** Bare [installation_id] a stored [masc.lane_act] payload targets, returning
    [Ok None] for other payload kinds and [Error] when the payload envelope
    cannot be decoded so authorization callers fail closed. *)
val lane_act_installation_id_result
  :  Schedule_domain.schedule_request
  -> (string option, string) result
val result_delivery :
  Schedule_domain.schedule_request ->
  (Keeper_continuation_channel.t option, string) result

val body_required_string : payload_view -> string -> (string, string) result
val body_optional_string : payload_view -> string -> (string option, string) result

val body_keeper_wake_route : payload_view -> (keeper_wake_route, string) result
(** {!route_of_payload} for a payload the dispatch view already decoded. *)

val reroute_recurring_wake
  :  Schedule_domain.schedule_request
  -> destination:[ `Queue of Schedule_supported_kinds.keeper_wake_urgency option | `Patchbay ]
  -> (Yojson.Safe.t, string) result
(** Keep the original message, title and reply address. A Patchbay cable
    supplies its own timing, so an explicit queue urgency no longer applies.
    [`Queue None] leaves the queue urgency alone.
    One-shot requests, receipts and Lane actions cannot be changed here. *)
val body_result_delivery :
  payload_view -> (Keeper_continuation_channel.t option, string) result

val lane_act_body : payload_view -> (string * Yojson.Safe.t, string) result
(** A [masc.lane_act] body's installation id and action object. *)

val classify_kind : string -> known_kind option
(** The kind a payload's [kind] word names; {!kind} reads that word from a
    stored request. [None] for a word this build does not name. A reader that
    holds only the word matches on this result instead of comparing the
    word. *)

val runner_passes_per_run : known_kind -> int
(** How many passes of the schedule runner one run takes, for
    {!Schedule_domain.interval_fires_as_declared}. A Keeper wake is accepted in
    the pass that dispatches it. A Lane act is handed over in one pass and
    accepted in a later one, when the runner finds that it started. *)
