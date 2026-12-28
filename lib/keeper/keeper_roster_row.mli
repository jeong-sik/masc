(** One Keeper roster row and one roster page as values. The MCP tool and the
    HTTP route write them as JSON with {!page_to_json}; GraphQL reads them.

    Every row names its Keeper: a runtime row by the name it was listed under,
    a declaration by the name it declares.

    Every signed-in reader may list the Keepers, but the words of a fault
    belong to whoever may read that Keeper. A page is made whole, and
    {!detailed_for_reader} and the functions beside it cut it for one reader
    before it is written.

    Every float a row writes is finite: its times are {!Finite_float.t},
    read once when the row is built, and its context ratios divide two
    counts by a positive window. *)

(** [runtime_path_rest]: whether the Keeper's next dispatch waits on a
    resting runtime path, or has no path at all. [release_at] is [None] only
    when the walk's release time was not a finite number; the JSON then leaves
    [release_at] out. *)
type path_rest =
  | Path_serving of { runtime_id : string }
  | Path_resting of {
      runtime_id : string;
      release_at : Finite_float.t option;
      release_basis : Keeper_walk_rest.release_basis;
    }
  | Path_missing of Keeper_meta_contract.missing_runtime_route

val path_rest_of_walk : Keeper_walk_rest.walk_rest -> path_rest

(** A Keeper's turn pulse. A pulse whose [known_since] is not finite is not
    a reading, and the row carries no pulse. *)
type turn_pulse = {
  known_since : Finite_float.t;
  slots : Keeper_turn_pulse.slot list;
}

val turn_pulse_of_pulse : Keeper_turn_pulse.pulse -> turn_pulse option

(** A short roster row: which Keepers exist and whether each can take work.
    A Running, healthy Keeper whose every path rests cannot dispatch until a
    path releases, and only [path_rest] says so. *)
type short = {
  name : Keeper_id.Keeper_name.t;
  status : string;
  phase : string;
  health : string;
  paused : bool;
  path_rest : path_rest;
}

type last_failure = {
  cause : string;
  at_unix : Finite_float.t option;
}

(** The run of failed turns behind a failing row. [since] is [None] when the
    streak was restored at registration, because the durable store keeps the
    count and not the start. *)
type failure_streak = {
  count : int;
  since : Finite_float.t option;
}

(** What blocks a Keeper: {!Keeper_status_bridge_blocker.runtime_blocker_surface}
    with its summary read. *)
type runtime_blocker = {
  headline : string;
  summary : string;
  signature : string option;
}

(** Everything a Keeper pane shows for a Keeper whose metadata was read. *)
type ready = {
  runtime_class : string;
  name : Keeper_id.Keeper_name.t;
      (** The name the Keeper was listed under. [meta] names the same Keeper:
          metadata naming another is an [Unreadable] row. *)
  meta : Keeper_meta_contract.keeper_meta;
  runtime_id : string option;
      (** The runtime the row was read under, resolved once when it was
          built. [None] exactly when [path_rest] is [Path_missing]. *)
  group : string option;
  status : string;
  phase : string;
  health : string;
  next_action : string option;
      (** [None]: the diagnostic named no action, which is not "nothing to
          do". *)
  last_failure : last_failure option;
  runtime_blocker : runtime_blocker option;
  attention : Keeper_status_bridge_blocker.attention;
  runtime_lane : Keeper_execution_receipt.runtime_lane_observation option;
      (** [None] when the Keeper has no receipt, and in the row of a reader who
          may not read the Keeper. *)
  path_rest : path_rest;
  actions : Keeper_execution_receipt.operator_actions;
  failing_since : Finite_float.t option;
  turn_failure_streak : failure_streak option;
  recent_turns : turn_pulse option;
  keepalive_running : bool;
  context : Keeper_context_observation_projection.reading;
}

(** Why a listed Keeper has no readable row. [Meta_unreadable] carries the
    reader's or the profile's error. [Stored_name_differs] carries the name
    the stored metadata holds when it is not the name the Keeper was listed
    under, the empty name included: that metadata is not this Keeper's
    reading. [Trace_changed] says that the registration or the trace changed
    while the row was read. [Cause_withheld] stands in the row of a reader who
    may not read the Keeper, for the first two causes: they quote its files. *)
type unreadable_cause =
  | Meta_unreadable of string
  | Stored_name_differs of string
  | Trace_changed
  | Cause_withheld

(** The snapshot records identity and times. Configuration can only come
    from a parsed declaration of that same Keeper. An incomplete profile
    may still name one of the two settings. *)
type persisted

val persisted_of_snapshot :
  ?declaration:Keeper_types_profile.keeper_profile_defaults ->
  Keeper_meta_contract.keeper_meta -> persisted

val persisted_sandbox_profile : persisted -> string option
val persisted_activation_mode : persisted -> string option

(** A listed Keeper whose effective metadata could not be read. *)
type unreadable = {
  runtime_class : string;
  name : Keeper_id.Keeper_name.t;
  keepalive_running : bool;
  cause : unreadable_cause;
  group : Keeper_declared_roster.group;
  persisted : persisted option;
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

(** The three answer shapes are three page types. A list without [detailed]
    answers a [short_body page]; a list without [detailed] that names a
    Keeper answers a [named_body page], that Keeper's whole row beside the
    listed names; a detailed list answers a [detailed_body page], which
    names one Keeper or carries an observer's window. *)
type short_body = {
  names : Keeper_id.Keeper_name.t list;
  short_rows : short_row list;
}

type named_body = {
  name : Keeper_id.Keeper_name.t;
  listed : Keeper_id.Keeper_name.t list;
  rows : row list;
}

type detailed_scope =
  | Detailed_named of Keeper_id.Keeper_name.t
  | Detailed_listed of Keeper_roster_page.window option

type detailed_body = {
  scope : detailed_scope;
  listed_rows : row list;
}

type 'body page = {
  body : 'body;
  total : int;  (** Names before [limit] applied. *)
  limit : int;
  truncated : bool;
}

val row_name : row -> Keeper_id.Keeper_name.t

(** The row this reader gets. [reads] is whether they may read the Keeper of a
    name ([Keeper_access_scope.Private_read]). For one they may not read, the
    blocker's summary and the attention say the headline, the signature and
    the runtime lane are absent, and an unreadable row quotes none of its
    files. Everything else stays: that the Keeper is blocked, by which kind of
    fault, since when and who has to act is status. *)
val row_for_reader : reads:(string -> bool) -> row -> row

val unreadable_message : unreadable -> string
(** The [effective_meta_error] message. A differing stored name reads
    [stored meta names "X", listed as "Y"], both JSON-quoted. *)

val path_rest_to_json : path_rest -> Yojson.Safe.t

val walk_rest_to_json : Keeper_walk_rest.walk_rest -> Yojson.Safe.t
(** {!path_rest_to_json} of {!path_rest_of_walk}. *)

val short_to_json : short -> Yojson.Safe.t
val row_to_json : row -> Yojson.Safe.t
val short_row_to_json : short_row -> Yojson.Safe.t

(** The [masc_keeper_list] payloads. Whole rows lead with [portrait] of their
    Keeper; short rows never ask for one. [projection_cache_bypassed] leads
    when [cache_bypassed]. *)

val short_page_for_reader : reads:(string -> bool) -> short_body page -> short_body page
(** {!row_for_reader} of every row. *)

val short_page_to_json : cache_bypassed:bool -> short_body page -> Yojson.Safe.t

val named_page_for_reader : reads:(string -> bool) -> named_body page -> named_body page
(** {!row_for_reader} of every row. *)

val named_page_to_json :
  portrait:(string -> Keeper_portrait_equipment.reading) ->
  cache_bypassed:bool -> named_body page -> Yojson.Safe.t

(** A detailed page with its rows already written. The list cache keeps this,
    so a cache hit writes no row again; only the response's portraits are new. *)
type detailed

val detailed : detailed_body page -> detailed
val page_of_detailed : detailed -> detailed_body page

val detailed_for_reader : reads:(string -> bool) -> detailed -> detailed
(** {!row_for_reader} of every row. The rows this reader gets whole are not
    written again. *)

val detailed_page_to_json :
  portrait:(string -> Keeper_portrait_equipment.reading) ->
  cache_bypassed:bool -> detailed -> Yojson.Safe.t
