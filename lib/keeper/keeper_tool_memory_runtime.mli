(** Agent memory tool runtime — search, context status, write. *)

(** Issue #8484: Variant SSOT for memory search scope.  The memory search tool
    schema lists the same strings by hand (cycle avoidance); the sync regression
    test catches drift. *)
type memory_search_source =
  | Current
      (** Ordinary and source-bound facts that are current now. This is the
          default and excludes absorbed history. *)
  | Absorbed
      (** Facts that left for another fact: merged, revised or superseded,
          read from the Memory commit log ({!Keeper_memory_left}). *)
  | Dropped
      (** Facts that left with nothing in their place, with the reason, read
          from the same log. These are not current claims or authority to
          restore them. *)
  | History
  | All

val memory_search_source_of_string_opt : string -> memory_search_source option
val valid_memory_search_source_strings : string list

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

    A file-bound claim in [current] or [all] can also be found by its full
    stored path or basename, compared with exact case. The whole query may
    name the file, or one whitespace-delimited term may name it. Lookup uses
    the stored locator; the file's bytes are revalidated before returning a match.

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
