(** Universal Bi-Temporal Property Graph for Multi-Corporation Memory & Wiki
    Assets.

    Models every MASC domain entity (corporations, keepers, goals, tasks, wiki
    claims, artifacts, equity fills, and musical phrases) in a single directed
    graph where edges carry two orthogonal time axes:
    - World validity interval: `[valid_from, valid_to)`
    - Ledger transaction interval: `[recorded_at, superseded_at)`

    Conflicting or updated knowledge never overwrites prior edges or their
    original `[valid_from, valid_to)` interval; `supersede_edge` records
    `superseded_at` and links the replacement via an explicit lineage.
    `query_active_as_of` applies the replacement's validity bound only when
    `observed_at >= superseded_at` (following chained supersessions that are
    likewise in effect at `observed_at`). *)

type node_kind =
  | Node_corporation
  | Node_keeper
  | Node_goal
  | Node_task
  | Node_wiki_claim
  | Node_artifact
  | Node_trade_fill
  | Node_music_phrase

type node = {
  node_id : string;
  kind : node_kind;
  label : string;
  corporation_id : string option;
  attrs : (string * string) list;
}

type edge_rel =
  | Employs
  | Owns_equity
  | Pursues_goal
  | Decomposes_to
  | Asserts_claim
  | Cites_artifact
  | Settles_trade
  | Composes_phrase
  | Supersedes_claim
  | Contradicts_claim

type edge = {
  edge_id : string;
  src_id : string;
  dst_id : string;
  rel : edge_rel;
  claim_key : string;
  claim_value : string;
  weight_bps : int;
  valid_from : int64;
  valid_to : int64 option;
  recorded_at : int64;
  superseded_at : int64 option;
  evidence_uri : string;
}

type subgraph_slice = {
  root_id : string;
  max_hops : int;
  nodes : node list;
  edges : edge list;
}

type contradiction = {
  subject_id : string;
  claim_key : string;
  left_edge : edge;
  right_edge : edge;
}

type t

val empty : t
val node_count : t -> int
val edge_count : t -> int

val upsert_node : t -> node -> (t, string) result
val find_node : t -> string -> node option

val add_edge : t -> edge -> (t, string) result

val supersede_edge :
  t ->
  old_edge_id:string ->
  replacement:edge ->
  superseded_at:int64 ->
  (t, string) result

val query_active_as_of :
  t ->
  valid_at:int64 ->
  observed_at:int64 ->
  edge list

val bfs_neighborhood :
  t ->
  root_id:string ->
  max_hops:int ->
  valid_at:int64 ->
  observed_at:int64 ->
  subgraph_slice

val detect_contradictions :
  t ->
  valid_at:int64 ->
  observed_at:int64 ->
  contradiction list

val subgraph_slice_to_yojson : subgraph_slice -> Yojson.Safe.t
val contradiction_to_yojson : contradiction -> Yojson.Safe.t
val to_yojson : t -> Yojson.Safe.t
