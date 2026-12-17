(** Typed Agent Core payloads, observation invalidations, the run-registry
    push and the workspace dataset names carried by SSE.

    [Types] and [Json] are generated from [sse_event.atd]. The envelope around a
    payload is built by [Keeper_event_bridge.wrap_event]. *)

(** The generated payload types and their JSON readers and writers. A decoder
    of these events outside the server reads them with these rather than with
    a copy of the field names, so the two sides share one contract. *)
module Types = Sse_event_t

module Json = Sse_event_j

val dashboard_observation_changed_payload_to_json
  : Types.dashboard_observation_changed_payload -> Yojson.Safe.t

val dashboard_observation_changed_payload_of_json
  : Yojson.Safe.t -> (Types.dashboard_observation_changed_payload, string) result
(** Decode the shared topic contract. Unknown topics and non-null empty scope
    identifiers are rejected rather than interpreted as workspace changes. *)

val dashboard_observation_topic_of_wire
  : string -> Types.dashboard_observation_topic option
(** The topic a [dashboard_observation] notice names. [None] for a word this
    build does not know, so a reader can tell a topic a newer server added
    from a malformed notice. *)

(** Encode the typed [agent_failed] payload without an envelope. Adapter
    boundaries that own a richer canonical envelope can reuse the schema
    encoder without decoding or rebuilding its fields. *)
val agent_failed_payload
  :  agent_name:string
  -> task_id:string
  -> elapsed_s:float
  -> error:string
  -> error_domain:string
  -> error_code:string
  -> error_retryable:bool
  -> error_detail:Yojson.Safe.t
  -> Yojson.Safe.t

(** The push that says an internal agent run registry changed.

    The verification, goal-verification and exact-lane run registries each
    cause one when a run is registered or settled, and the frame names which
    registry. The exact-lane registry also causes one when settling a run
    fails to persist, and the verification registry when a reconcile ends,
    even if it only confirmed the row already stored. So a push is a reason
    to read again, not a statement that the content differs.
    The server builds the frame here and the terminal client reads it here,
    so the two cannot disagree on the type name or on a registry's word. The
    dashboard passes the type through without reading the registry, so
    [sse_event.atd] has no type for it. *)
module Internal_agent_runs : sig
  val event_type : string
  (** The [type] field the frame carries. *)

  type registry =
    | Verification
    | Goal_verification
    | Exact_lane

  val to_json : registry -> Yojson.Safe.t
  (** The whole frame: [type] and [registry]. *)

  val registry_of_wire : string -> registry option
  (** The registry a frame's [registry] field names. [None] for a word this
      build does not know. *)
end

(** The board event words a push frame can carry in its [type] field. One
    decoder for both readers (the observation input and the dashboard
    bridge); a word outside this set is not a board event. *)
module Board_event : sig
  type kind =
    | Board_changed
    | Post_created
    | Comment_added
    | Post_voted
    | Comment_voted
    | Reaction_changed
    | Post_changed

  val kind_of_string : string -> kind option
  (** [None] for a word no board producer emits. *)

  val kind_to_string : kind -> string

  val is_board_kind : string -> bool
  (** Whether the word names a board event. *)
end

(** The name a [workspace_dataset_changed] frame carries in its [dataset]
    field.

    The names are the [workspace_dataset_kind] variant of [sse_event.atd]:
    [workspace_dataset_named] (the names that say a dataset was written) and
    [dashboard_observation]. [Workspace_dataset_event] writes a frame's name
    with [kind_to_wire] and reads it back with [kind_of_wire], and the TUI
    decoder ([Wire_observer]) reads it the same way, so those readers have a
    constructor to answer for every name the server can write. The two
    visibility gates for [lane_addons] decode through [kind_of_wire] (via
    [Sse.event_visibility], which the dashboard bridge shares), so an
    unknown dataset name is denied there rather than spelled around; the
    dashboard still spells names by hand. A name changed here has to be
    changed in the dashboard. The two names of the
    [tui_v2_dataset_changed] frame are not in this type; the server and the
    TUI decoder each spell them. *)
module Workspace_dataset : sig
  val event_type : string
  (** The [type] field the frame carries. *)

  type kind = Types.workspace_dataset_kind
  (** Every name the frame can carry. *)

  val kind_to_wire : kind -> string
  (** The word the frame's [dataset] field carries for [kind]. Every kind is
      a bare name today. @raise Invalid_argument for a kind that carries an
      argument, which has no single word. *)

  val kind_of_wire : string -> kind option
  (** [None] for a name this build does not know. *)
end
