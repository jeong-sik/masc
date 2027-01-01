(** Server_utils — shared HTTP query-param parsing and board-actor identity
    resolution.

    Open'd by every HTTP-route module that needs query-param
    extraction or actor-identity rendering. *)

(** {1 HTTP query-param helpers} *)

val query_segments : string -> (string * string) list
(** [query_segments target] is each [key=value] segment of the query of a
    request target, in order: its key, decoded, and the segment as it was
    received. No value is decoded. [[]] when the target has no query. *)

val query_param_from_target : string -> string -> string option
(** [query_param_from_target target key] returns [Some value] when the
    request target string has the named query parameter, [None] otherwise. *)

val query_param : Httpun.Request.t -> string -> string option
(** [query_param request key] returns [Some value] when the
    request URL has the named query parameter, [None] otherwise.
    Empty values render as [Some ""] — callers must trim if they
    want empty-as-absent semantics. *)

val query_params : Httpun.Request.t -> (string * string) list
(** [query_params request] decodes every non-empty [key=value] (or bare [key])
    query segment of [request] in order, preserving duplicates. Both keys and
    values decode [+] as space and percent-escapes; bare keys yield [""].
    Fragments starting at ['#'] are ignored. *)

val single_query_param :
  Httpun.Request.t ->
  string ->
  (string option, [ `Duplicate of string ]) result
(** [single_query_param request key] returns [Ok None] when [key] is absent,
    [Ok (Some value)] when it occurs once (decoding [+] and percent-escapes),
    and [Error (`Duplicate key)] when it occurs more than once. *)

val accepts_input_prompt_link : Httpun.Request.t -> bool
(** Turn records and provider manifests can expose their preparation
    receipt to an explicitly opted-in reader. This changes no permissions. *)

val accepts_turn_evidence : Httpun.Request.t -> bool
(** Exactly one [keeperTurnEvidence=retained] opts into the retained
    turn reference check independently of prompt preparation receipts. *)

val int_param : name:string -> string option -> (int option, string) result
(** [int_param ~name raw] reads a query value as decimal digits with an
    optional leading [-]. An absent value is [Ok None]; one that does not
    read is an [Error] that names the parameter. *)

val int_query_param :
  Httpun.Request.t -> string -> default:int -> (int, string) result
(** [int_query_param request key ~default] is {!int_param} on the named
    parameter of [request], with [default] for an absent one.
    No range checking — callers compose with {!clamp}. *)

val unix_window : Httpun.Request.t -> (float * float, string) result
(** [unix_window request] reads [from] and [until] as Unix seconds: both
    present, finite and not negative, with [until] not before [from]. The
    error names the parameter that is wrong. *)

val bool_query_param :
  Httpun.Request.t -> string -> default:bool -> bool
(** [bool_query_param request key ~default] is the param read by
    {!String_util.bool_of_word}, and [default] when it is absent or no
    boolean word. *)

(** {1 Generic helpers} *)

val clamp : min_v:int -> max_v:int -> int -> int
(** [clamp ~min_v ~max_v v] returns [v] bounded to
    [\[min_v, max_v\]]. *)

val evict_oldest_if_full :
  max_entries:int -> age_of:('a -> float) -> ('k, 'a) Hashtbl.t -> unit
(** [evict_oldest_if_full ~max_entries ~age_of cache] removes the single entry
    with the smallest [age_of] value when [cache] already holds [max_entries]
    or more, otherwise a no-op. Call before inserting a new key to keep a cache
    keyed partly by client input bounded over process lifetime. *)

(** {1 Board actor identity}

    Resolves a raw author/voter string into a structured identity
    record. A name the keeper registry holds is a keeper
    ([source: "keeper_registry_name"]); there is no alias or agent-name
    lookup tier, because a keeper appears everywhere under its
    keeper_name. Misses fall through as [`agent`] kind with
    [source: "raw_agent"]. *)

val board_actor_identity_json : string -> Yojson.Safe.t
(** [board_actor_identity_json raw] renders the resolved identity
    as a JSON object with fields [kind] (["keeper"] or ["agent"])
    / [id] / [key] / [display_name] / [raw] / [source].  [key] is
    [keeper:<keeper_name>] for a registry keeper, whose name is already
    lowercase, and [agent:<lowercased trimmed raw>] otherwise. *)

val board_actor_entity : string -> Activity_graph.entity_ref
(** [board_actor_entity raw] returns the graph entity (kind +
    id pair) for graph-API consumers — the same resolution logic
    as {!board_actor_identity_json} but in the graph-typed shape. *)

val board_reactions_batch :
  reader:Masc_board_handlers.Board_access.reader ->
  targets:(Board.reaction_target_type * string) list ->
  voter:string ->
  ((Board.reaction_target_type * string) * Board.reaction_summary list) list option
(** One store scan. An unavailable source/parent observation is not an empty
    summary. An empty requested target set requires no source observation. *)

val board_reactions_lookup :
  ((Board.reaction_target_type * string) * Board.reaction_summary list) list option ->
  Board.reaction_target_type * string ->
  Board.reaction_summary list option
(** [None] for every target when the batch could not be read, and [Some []] for
    one it read and found no reactions on. *)

val board_current_vote_lookup :
  reader:Masc_board_handlers.Board_access.reader ->
  voter:string ->
  targets:(Board.reaction_target_type * string) list ->
  Board.reaction_target_type * string ->
  Board.vote_direction option option
(** The voter's vote on each target, from one reading of the Board made when
    [targets] is given. [None] where the vote is not known: the target was not
    in [targets], or the Board could not be read. *)

(** {1 Path-param extraction} *)

val extract_path_param : prefix:string -> string -> string option
(** [extract_path_param ~prefix path] returns [Some param] when
    [path] starts with [prefix] AND has a non-empty trimmed
    suffix, [None] otherwise.  Guards against bounds violations
    that would crash {!String.sub} — pinned because the
    pre-extraction-helper code had three independent
    String.sub callsites that all crashed on edge inputs. *)

val path_parts : string -> string list
(** [path_parts rest] splits [rest] on ['/'] and drops the
    segments that are empty after trimming. *)
