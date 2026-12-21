(** One Keeper roster row and one roster page as values. The MCP tool and the
    HTTP route write them as JSON with {!page_to_json}; GraphQL reads them.

    Every row names its Keeper: a runtime row by the name it was listed under,
    a declaration by the name it declares. *)

(** A short roster row: which Keepers exist and whether each can take work.
    A Running, healthy Keeper whose every path rests cannot dispatch until a
    path releases, and only [path_rest] says so. *)
type short = {
  name : string;
  status : string;
  phase : string;
  health : string;
  paused : bool;
  path_rest : Keeper_turn_driver.walk_rest;
}

type last_failure = {
  cause : string;
  at_unix : float option;
}

(** The run of failed turns behind a failing row. [since] is [None] when the
    streak was restored at registration, because the durable store keeps the
    count and not the start. *)
type failure_streak = {
  count : int;
  since : float option;
}

(** Everything a Keeper pane shows for a Keeper whose metadata was read. *)
type ready = {
  runtime_class : string;
  meta : Keeper_meta_contract.keeper_meta;
  runtime_id : string;
      (** The runtime the row was read under, resolved once when it was
          built. *)
  group : string option;
  status : string;
  phase : string;
  health : string;
  next_action : string option;
      (** [None]: the diagnostic named no action, which is not "nothing to
          do". *)
  last_failure : last_failure option;
  runtime_blocker_summary : string option;
  runtime_blocker_signature : string option;
  attention : Keeper_status_bridge_blocker.attention;
  runtime_lane : Keeper_execution_receipt.runtime_lane_observation option;
      (** [None] when the Keeper has no receipt. *)
  path_rest : Keeper_turn_driver.walk_rest;
  disposition :
    (Keeper_execution_receipt.operator_disposition_kind
    * Keeper_execution_receipt.operator_disposition_reason)
    option;
  failing_since : float option;
  turn_failure_streak : failure_streak option;
  recent_turns : Keeper_turn_pulse.pulse option;
  keepalive_running : bool;
  context : Keeper_context_observation_projection.reading;
}

(** Why a listed Keeper has no readable row. [Meta_unreadable] carries the
    reader's or the profile's error. [Stored_name_differs] carries the name
    the stored metadata holds when it is not the name the Keeper was listed
    under, the empty name included: that metadata is not this Keeper's
    reading. *)
type unreadable_cause =
  | Meta_unreadable of string
  | Stored_name_differs of string

(** A listed Keeper whose effective metadata could not be read. [persisted]
    is the stored metadata when that part was readable. *)
type unreadable = {
  runtime_class : string;
  name : string;
  keepalive_running : bool;
  cause : unreadable_cause;
  group : Keeper_declared_roster.group;
  persisted : Keeper_meta_contract.keeper_meta option;
}

type row =
  | Ready of ready
  | Declared of Keeper_declared_roster.t
  | Unreadable of unreadable

(** A short roster lists no declarations: a declaration has no runtime
    reading to put in a short row. *)
type short_row =
  | Short_ready of short
  | Short_unreadable of unreadable

(** The three answer shapes. A list without [detailed] answers short rows; a
    list without [detailed] that names a Keeper answers that Keeper's whole
    row beside the listed names; a detailed list answers whole rows. *)
type body =
  | Short_roster of { names : string list; rows : short_row list }
  | Named_detail of { names : string list; rows : row list }
  | Detailed of row list

type page = {
  body : body;
  total : int;  (** Names before [limit] applied. *)
  limit : int;
  truncated : bool;
  window : Keeper_roster_page.window option;
  name : Keeper_id.Keeper_name.t option;
}

val row_name : row -> string

val unreadable_message : unreadable -> string
(** The [effective_meta_error] message. A differing stored name reads
    [stored meta names "X", listed as "Y"], both JSON-quoted. *)

(** The [effective_meta_error] an unreadable row carries beside its message:
    always this terminal reason, severity and next action, and always an
    operator action. *)
val unreadable_terminal_reason : string
val unreadable_severity : string
val unreadable_next_action : string

val walk_rest_to_json : Keeper_turn_driver.walk_rest -> Yojson.Safe.t
(** A row's [runtime_path_rest]. *)

val short_to_json : short -> Yojson.Safe.t
val row_to_json : row -> Yojson.Safe.t
val short_row_to_json : short_row -> Yojson.Safe.t

val page_to_json :
  portrait:(string -> Keeper_portrait_equipment.reading) ->
  cache_bypassed:bool ->
  page ->
  Yojson.Safe.t
(** The [masc_keeper_list] payload. Whole rows lead with [portrait] of their
    Keeper; short rows never ask for one. [projection_cache_bypassed] leads
    when [cache_bypassed]. *)
