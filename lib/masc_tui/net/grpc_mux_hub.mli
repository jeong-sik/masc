(** gRPC subscribe mux: routes broadcast payloads to the TUI stream kinds.

    [Sse_hub] owns five HTTP SSE paths. The gRPC server carries the same
    broadcasts on [Subscribe]; this module maps Subscribe payloads back to
    those stream kinds so a TUI can consume either transport. The mux runs
    alongside [Sse_hub], it does not replace it. *)

(** The stream kinds a mux delivery can belong to. This is the same
    enumeration as [Sse_hub.Stream_spec.kind]; metric, series and log kinds
    ride fetch streams, not broadcasts, so they map to no types. *)
type kind = Sse_hub.Stream_spec.kind

(** Broadcast payload ["type"] values the observer wire decoder accepts. *)
val observer_types : string list

(** The fleet presence snapshot type, emitted with every keeper heartbeat. *)
val fleet_types : string list

(** Subscribe [event_types] filter for a kind ([] asks for everything, which
    teams that have no exact type list rely on). *)
val event_types_for_kind : kind -> string list

(** Union of [event_types_for_kind] over a desired set, deduplicated. *)
val event_types_for_desired : Sse_hub.Stream_spec.t list -> string list

(** The ["type"] of a broadcast payload, if it carries one. *)
val payload_type : Yojson.Safe.t -> string option

(** Kinds a payload with this ["type"] feeds. *)
val kinds_for_type : string -> kind list

(** Route a payload to its kinds ([] when unmapped). *)
val route_payload : Yojson.Safe.t -> kind list

(** The payload JSON inside gRPC [Event.payload_json] SSE text. Fails with
    [None] when no [data:] line parses as JSON. *)
val parse_event_text : string -> Yojson.Safe.t option

(** [parse_event_text] then [route_payload]. *)
val classify_event_text : string -> (kind list * Yojson.Safe.t) option
