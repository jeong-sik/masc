(** Agent memory tool runtime — search, context status, write. *)

val ordinary_fact_version : Keeper_memory_os_types.fact -> string option
(** The same fingerprint emitted in search results, for proving a replayed
    fact matches the captured version. Personal facts have no fingerprint. *)

val keeper_memory_search_json
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> ctx_work:Keeper_types.working_context
  -> args:Yojson.Safe.t
  -> string

val keeper_memory_search_with_outcome
  :  ?turn_ref:Ids.Turn_ref.t
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> ctx_work:Keeper_types.working_context
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** [query] must be a string. An explicit blank requests a browse of durable
    stores. [limit] is an integer from 1 through 10, default 5. Malformed
    arguments are refused before matching or revalidating any file claim.

    Adding [question] to a nonblank [query] requests a model judgment
    over ordinary current claims alone. A question requires [limit] of at
    least 2 for both sides of a conflict and accepts no cursor or other
    scope. The tool returns stored claims, ordered by the model, and a
    verdict over the candidates it saw. Insufficient evidence never
    certifies absence. A failed question returns no lexical substitute.

    A file-bound claim in [current] or [all] can also be found by its full
    stored path or basename, compared with exact case. The whole query may
    name the file, or one whitespace-delimited term may name it. Lookup uses
    the stored locator; the file's bytes are revalidated before returning a match.

    [current] scores ordinary and verified file candidates together.
    [total_candidates] counts the durable rows entering that ranking,
    before the result limit. Unverified files and conversations are excluded.
    [all] includes the historical stores and one full page of matching
    conversation in the same BM25 ranking, before the result limit.
    A predecessor is eligible even when its replacement
    uses the same query terms. Literal coverage describes a returned result.

    Confirmed removals from this read are in [source_verification.invalidated_sources].
    Each receipt has the previous digest, path, time and reason. A full receipt
    larger than [limit] can be paged with [keeper_artifact_read]. A cursor
    rejected after a committed invalidation also returns this evidence.
    A change of writer table at the final read check suppresses matches,
    absence and retrieval events. Confirmed removals remain in the failure.

    [source=current] returns bounded pages. Pass [next_cursor] with the same
    query to continue; the cursor binds the Keeper, workspace and current corpus
    and answer ordering. A changed corpus/query is refused as stale. Historical
    scopes do not accept cursors. A verified file-bound match in either current
    or all scope carries [source_path] and [source_sha256] from the same fact.
    Only emitted ordinary facts get retrieval events ([Retrieved] for a
    non-blank query, [Browsed] for an unfiltered browse). When the ranking index
    cannot answer, [ranking_unavailable=true] marks a partial scan over query
    terms. A partial scan preserves known matches and omits [no_match].

    Emitted ordinary current facts retain a query-independent [fact_version] of
    the visible claim and its precise observation times. When the retrieval
    sidecar records the search, [retrieval_id] joins those versions to the
    server's record of the snapshot it actually read. The tool result carries neither
    the mixed-visibility snapshot's revision nor its update time.

    [turn_ref] names the Keeper turn that searched, for the decision log;
    a call outside a Keeper turn leaves it out. *)

module For_testing : sig
  val search
    :  after_question:(unit -> unit)
    -> config:Workspace.config
    -> meta:Keeper_meta_contract.keeper_meta
    -> ctx_work:Keeper_types.working_context
    -> args:Yojson.Safe.t
    -> Keeper_tool_execution.t
  (** Let a real write intervene between forming a question response
      and the tool's last check of the writer. *)
end

val keeper_context_status_with_outcome
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> ctx_work:Keeper_types.working_context
  -> Keeper_tool_execution.t
(** Read durable checkpoint size, ordinary and source-bound memory counts
    (revalidating source bindings), and sandbox status. If the writer table
    or directory changes before the status answer can be issued, returns a
    structured [Dependency_unavailable] failure with [error_kind =
    "memory_store_changed"], preserving committed revalidation removal
    receipts, retained artifacts, and [Proven_post_effect] when removals
    committed ([Effect_outcome_unknown] otherwise). *)
