type cumulative_position = Fresh | Resumed

type basis =
  | Per_request
  | Turn_total
  | Conversation_counter of
      { client_kind : Keeper_semantic_execution.official_client_kind
            (** The official client that counts the conversation. A Keeper
                keeps one resumable session for each client and runtime
                ({!Keeper_official_client_session_store.load_for_runtime}),
                so the two together name whose count a resumed conversation
                continues. *)
      ; runtime_id : string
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

(** The newest count settled for one conversation. *)
type cursor =
  { client_kind : Keeper_semantic_execution.official_client_kind
  ; runtime_id : string
  ; conversation_id : string
  ; cumulative : sample
  }

(** A Keeper's cursors: at most one for each client and runtime, ordered by
    client and then runtime. A conversation that resumes after turns on
    another client or runtime finds its own count here. A fresh conversation
    replaces only its own pair's cursor. *)
type cursors = private cursor list

val no_cursors : cursors

(** The cursor of [client_kind] on [runtime_id], if that pair has one. *)
val find_cursor :
  cursors ->
  client_kind:Keeper_semantic_execution.official_client_kind ->
  runtime_id:string ->
  cursor option

(** [cursors] with [cursor] in place of its pair's cursor. *)
val with_cursor : cursors -> cursor -> cursors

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

val sample_to_json : sample -> Yojson.Safe.t
val sample_of_json : Yojson.Safe.t -> (sample, string) result

(** The cost the runtime reported with [sample], as the plain float that
    running totals and cost-ledger rows hold. A sample with no reported cost
    adds 0.0: the totals sum reported costs, and a ledger row with usage but
    a zero cost names the missing report in its [cost_usd_source]. *)
val reported_cost_usd : sample -> float

(** A JSON array with one object per cursor, in the order {!cursors} keeps. *)
val cursors_to_json : cursors -> Yojson.Safe.t

(** Refuses an array that names a client and runtime twice or out of
    order: the writer never stores one. *)
val cursors_of_json : Yojson.Safe.t -> (cursors, string) result
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
val status_to_string : status -> string
val position_to_string : cumulative_position -> string
val position_of_string : string -> (cumulative_position, string) result

(** A resumed conversation's delta is its count less the count of its
    client and runtime's cursor, when that cursor counts the same
    conversation. A cache count's delta is a count only when the count and the
    cursor both reported it, and [None] otherwise. Whether the counter went
    back, and so the status and the cost delta, is read from {!spend_usage}
    of both, so a cache count that only one side reported does not change
    them. Only a conversation counter moves a cursor, and only its own
    pair's. *)
val resolve :
  cursors:cursors ->
  basis:basis ->
  observation:sample option ->
  observed_at:float ->
  t * cursors
