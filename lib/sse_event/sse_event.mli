(** Typed Agent Core payloads, observation invalidations and the run-registry
    push carried by SSE.

    [Types] and [Json] are generated from [sse_event.atd]. The dashboard's
    TypeScript decoders are generated from the same file. The envelope around a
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
