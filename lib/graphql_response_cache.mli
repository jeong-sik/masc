(** The response cache: which selections it may hold, its keys, and whether the snapshots behind an entry are still current. *)

type preencoded_response = {
  body : string;
  etag : string;
  digest : Digest.t;
}
(** Pre-serialized JSON response together with its content digest and weak ETag,
    returned on hits (and fresh cacheable fills) of the generation-stamped
    response fast path so HTTP handlers can validate [If-None-Match] or select
    a cached compressed representation without re-serializing or re-hashing. *)

module For_testing : sig
  val with_memo_load_observer : (string -> unit) -> (unit -> 'a) -> 'a
  (** Observe per-request memoization cache misses ([label] is one of
      ["goals"], ["tasks"], ["task_goal_map"], ["verification_runs"],
      ["goal_verification_runs"], ["keeper_groups"], ["keeper_reader"]).
      Production never installs an observer. *)

  val response_cache_hit_count : unit -> int
  (** Total number of generation-stamped response cache hits since process
      start. *)

  val clear_response_cache : unit -> unit
  (** Clear the generation-stamped response cache between isolated tests. *)
end

val collect_doc_fragments :
  Graphql_parser.document -> Graphql_parser.fragment Map.Make(String).t

val is_pure_planning_selection_set :
  frag_map:Graphql_parser.fragment Map.Make(String).t -> visiting:Set.Make(String).t ->
  Graphql_parser.selection list -> bool

val preencode_json_response : Yojson.Basic.t -> preencoded_response

val canonical_variables_key : (string * Graphql_parser.const_value) list -> string option

val response_cache_hits : int Atomic.t

module Response_cache_key : sig
  type t = {
    rc_base_path : string;
    rc_query : string;
    rc_operation_name : string option;
    rc_variables_key : string;
  }

  val compare : t -> t -> int
end

val lookup_response_cache_entry :
  now:float -> Response_cache_key.t -> preencoded_response option

val store_response_cache_entry :
  now:float -> Response_cache_key.t ->
  stamps:Graphql_request_context.backing_cache_stamp list -> preencoded:preencoded_response ->
  unit
