type cumulative_position = Fresh | Resumed

type basis =
  | Per_request
  | Turn_total
  | Conversation_counter of
      { runtime_id : string
      ; conversation_id : string
      ; position : cumulative_position
      }
  | Unavailable

(** What one reading counted. [input_tokens] is inclusive, as in
    {!Agent_core.Types.api_usage}. A cache count is [None] when the runtime
    did not report it: the runtime did not say, which is not a count of
    zero. *)
type sample =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int option
  ; cache_read_input_tokens : int option
  ; cost_usd : float option
  }

(** What spend counts: a cache count the runtime did not report counts as
    none. *)
val spend_usage : sample -> Agent_core.Types.api_usage

type cursor =
  { runtime_id : string
  ; conversation_id : string
  ; cumulative : sample
  }

(** The latest cumulative sample per runtime and conversation. *)
type cursors

val publications : cursors -> Keeper_spend_publication.t list
val with_publications : cursors -> Keeper_spend_publication.t list -> cursors
(** A commit that advances a counter keeps its rows through publication.
    After a successful ledger check the next Owner commit drops acknowledged
    rows. If the ledger could not be checked it carries all of them forward. *)

val empty_cursors : cursors
val find_cursor : cursors -> runtime_id:string -> conversation_id:string -> cursor option
val set_cursor : ?checkpoint:Agent_core_sha256.t -> cursors -> cursor -> cursors
(** Advancing a reading clears any previous confirmation. Only a
    matching terminal settlement can certify the new position. *)

val confirmed_cursor :
  cursors -> runtime_id:string -> conversation_id:string ->
  checkpoint:Agent_core_sha256.t -> cursor option
(** A resumed session's previous settlement must match the one committed
    with this counter. Old cursors are valid for spend but carry no proof. *)

(** The stored field uses null for no cursor, an object for one, and a
    list of objects for multiple conversations. A confirmed cursor adds
    [settlement_sha256]. The parser rejects duplicate
    runtime/conversation identities. A batch to publish wraps the positions
    and their corresponding ledger rows in one object. *)
val cursors_to_json : cursors -> Yojson.Safe.t
val cursors_of_json : Yojson.Safe.t -> (cursors, string) result

type status =
  | Exact
  | Usage_missing
  | Scope_unavailable
  | Invalid_observation
  | Exact_cost_unavailable
  | Baseline_missing
  | Counter_regressed

type t =
  { observation : sample option
  ; basis : basis
  ; delta : sample option
  ; status : status
  ; observed_at : float
  }

val scope_of_basis : basis -> Runtime_usage_scope.t
val delta_trust : t -> Keeper_usage_trust.t
(** Classify only the amount resolved from this reading. A terminal
    response can be absent even when the client stream reported usage. *)

val sample_to_json : sample -> Yojson.Safe.t
val sample_of_json : Yojson.Safe.t -> (sample, string) result

(** The cost the runtime reported with [sample], as the plain float that
    running totals hold. A sample with no reported cost adds 0.0: the totals
    sum reported costs. A cost-ledger row does not take this float; it takes
    [sample.cost_usd], so a row can tell a cost reported as zero from none. *)
val reported_cost_usd : sample -> float

val cursor_to_json : cursor -> Yojson.Safe.t
val cursor_of_json : Yojson.Safe.t -> (cursor, string) result
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
val status_to_string : status -> string
val status_of_string : string -> (status, string) result
val position_to_string : cumulative_position -> string
val position_of_string : string -> (cumulative_position, string) result

(** A resumed conversation's delta is its count less the cursor's count. A
    cache count's delta is a count only when the count and the cursor both
    reported it, and [None] otherwise. Regression checks compare the input
    and output counters and any cache or cost counters reported on both
    sides. An omitted cache counter cannot invalidate the reported deltas.
    A resumed zero counter that regressed or lacks a baseline is recorded
    without establishing a new baseline. The producer can explicitly
    replace a count to resume from zero. *)
val resolve :
  cursor:cursor option ->
  basis:basis ->
  observation:sample option ->
  observed_at:float ->
  t * cursor option

(** Resolve and advance only the cursor belonging to the observed conversation. *)
val resolve_in :
  cursor:cursors ->
  basis:basis ->
  observation:sample option ->
  observed_at:float ->
  t * cursors
