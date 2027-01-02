(** Wire codec and request path builder for GraphQL [Query.causalWaterfall]. *)

module G = Causal_waterfall_graphql_t

type node_kind = G.causal_waterfall_node_kind =
  | Node_turn
  | Node_patchbay_passage
  | Node_verification
  | Node_gap

type gap_reason = G.causal_waterfall_gap =
  | Gap_missing
  | Gap_unreadable

type edge_kind = G.causal_waterfall_edge_kind =
  | Edge_delegation
  | Edge_delegate_completion
  | Edge_patchbay_delivery
  | Edge_patchbay_wake
  | Edge_verification_submission
  | Edge_verification_followup

val equal_node_kind : node_kind -> node_kind -> bool
val equal_gap_reason : gap_reason -> gap_reason -> bool
val equal_edge_kind : edge_kind -> edge_kind -> bool

type node = {
  id : string;
  depth : int;
  keeper : string;
  kind : node_kind;
  turn_ref : string option;
  recorded_at : float option;
  request_latency_ms : int option;
  patch_id : string option;
  cable_id : string option;
  verification_id : string option;
  gap : gap_reason option;
}

type edge = {
  parent_id : string;
  child_id : string;
  kind : edge_kind;
}

type waterfall = {
  root_id : string;
  scope_notice : string;
  truncated : bool;
  nodes : node list;
  edges : edge list;
}

type error_class =
  | Error_forbidden
  | Error_invalid_request
  | Error_unavailable

type causal_waterfall_read =
  | Waterfall_ready of waterfall
  | Waterfall_refused of {
      kind : error_class;
      message : string;
    }

val default_scope_notice : string
(** Fixed, count-independent privacy scope banner used as fallback if the
    server returns a blank [scopeNotice]. *)

val default_max_depth : int
val default_max_nodes : int

val causal_waterfall_path :
  keeper:string ->
  turn_ref:string ->
  ?max_depth:int ->
  ?max_nodes:int ->
  unit ->
  string
(** Percent-encoded [GET /graphql?query=...] path for [Query.causalWaterfall]. *)

val decode_causal_waterfall_read :
  Yojson.Safe.t -> (causal_waterfall_read, string) result
(** Decode a GraphQL envelope for [Query.causalWaterfall]. Typed GraphQL errors
    become [Ok (Waterfall_refused _)] so the executor preserves HTTP
    retryability; malformed envelopes or invalid field shapes return [Error _]. *)
