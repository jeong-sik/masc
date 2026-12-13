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
  -> ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> ctx_work:Keeper_types.working_context
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** A file-bound claim in [current] or [all] can also be found by its full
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
    Only emitted ordinary facts get Retrieved events. When the ranking index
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

val keeper_context_status_json
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> ctx_work:Keeper_types.working_context
  -> string
(** Raw JSON output projection of {!keeper_context_status_with_outcome}. *)

(** Explicit memory write surface.

    Without [source_path], writes the current Memory OS snapshot.
    With [source_path], writes only the source-bound current store.
    Body is stored as [**title** content] when [title] is non-empty.

    Args (JSON object):
    - [title] — optional hook. May be empty; then [content] stands alone.
    - [content] — body. Required; must be non-empty.
    - [source_path] — optional keeper-visible regular file. When present, the
      claim enters the source-bound current store and is revalidated before
      every recall instead of entering the ordinary Memory OS snapshot.
    - [source_sha256] — optional digest from the read of [source_path]. When
      supplied, the write requires those exact bytes.
    - [rule_id] and [premise_ids] — optional pair for an ordinary-current
      derived conclusion. Premises are exact ordinary Memory OS identities.

    Returns a JSON string with [{ok, error_kind, ...}]:
    - On success: [ok=true], [rows_written], [outcome], [store].
    - On validation or persistence failure: [ok=false] with the
      corresponding explicit [error_kind]. *)
val keeper_memory_write_with_outcome
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** Validate and persist an explicit candidate or current claim according to
    its typed provenance and operation. The write stays inside MASC and never enters the
    external-effect Gate or approval replay path. *)

(** The answer of a [keeper_memory_write] receipt for the repeat guard: the
    fields that say what the write did ([memory_id], [identity_disposition],
    [outcome], the source of a source-bound write, the error of a refused one),
    without snapshot [revision] and [recorded_at], which change on repeated
    calls. [None] for output that is not a receipt object. *)
val memory_write_answer_of_output : string -> Yojson.Safe.t option

(** Current fact stores. *)
type fact_store = Keeper_tool_memory_validation.fact_store =
  | Ordinary_current
  | Source_bound_current

(** Which half of a derivation arrived without the other. *)
type derivation_half = Keeper_tool_memory_validation.derivation_half =
  | Rule_id_without_premise_ids
  | Premise_ids_without_rule_id

(** Why the [rule_id] and [premise_ids] a call carried cannot name a
    derivation. Closed and produced only by {!validate_memory_write_args}, so a
    new refusal has to say what to change before it can be made.
    {!Keeper_memory_os_types.is_memory_id} stays the single premise grammar;
    this type only records which element broke it and where. *)
type derivation_rejection = Keeper_tool_memory_validation.derivation_rejection =
  | Rule_id_not_a_string
  | Premise_ids_not_an_array
  | Rule_id_blank
  | Premise_ids_empty
  | Premise_not_a_string of { index : int }
  | Premise_repeated of
      { index : int
      ; premise_id : string
      }
  | Premise_not_a_memory_id of
      { index : int
      ; premise_id : string
      }

(** Why Memory could not acknowledge the write. Recovery must
    confirm the journal before a failed append can be retried. *)
type memory_unwritable = Keeper_tool_memory_validation.memory_unwritable =
  | Recovery_required of Librarian_store.recovery
  (** The writer took this call. Check its commit evidence before retrying. *)
  | Store_stopped of Librarian_store.stop
  (** The Keeper's store is stopped. An operator resumes or adopts it. *)
  | Keeper_not_registered
  | No_writer_in_process
  (** This process started no Memory writers for the workspace. The server
      of the workspace has them. *)
  | Refused_past_validation of Librarian_direct.refusal
  (** The writer refused what this tool's validation lets through: a
      turn without a trace, or a derivation it does not accept. *)
  | Not_a_snapshot of Librarian_envelope.refusal
  | Answer_of_another_write
  (** The writer answered a claim as it answers a retraction, or a
      retraction as it answers a claim. *)

(** Result of validating a [keeper_memory_write] call's args. Exposed
    so tests can pin the error_kind taxonomy without constructing a
    [Workspace.config]. *)
type memory_write_error_kind = Keeper_tool_memory_validation.memory_write_error_kind =
  | Content_empty
  | Source_path_invalid
  | Source_sha256_invalid
  | Source_sha256_without_path
  | Source_changed_since_read
  | Source_read_failed of Keeper_memory_source_current.source_read_failure
  | Derivation_incomplete of derivation_half
  | Derivation_invalid of derivation_rejection
  | Derived_source_path_unsupported
  | Board_ref_invalid
      (** [board_post_id] or [board_comment_id] is not a string, is blank, or
          fails the Board id grammar. *)
  | Board_comment_without_post
      (** [board_comment_id] was given without [board_post_id]. *)
  | Board_ref_with_derivation_unsupported
      (** A Board reference is an observation source; a derived conclusion
          cannot carry one. *)
  | Board_ref_with_source_path_unsupported
      (** A source-bound claim already names its file; it cannot also name a
          Board post. *)
  | Unsupported_derivation
  | Supersedes_invalid
      (** [supersedes] is not a string holding a memory identity. *)
  | Supersedes_with_source_path_unsupported
      (** [supersedes] names an ordinary current fact; a source-bound claim
          is replaced by writing its [source_path] again. *)
  | Supersedes_self
      (** The new claim has the exact bytes of the fact it supersedes. *)
  | Supersedes_not_current
      (** No current fact has the [supersedes] identity, and the claim is
          not current either. *)
  | Supersedes_premise_of_successor
      (** The new claim is derived and one of its missing premises is the
          fact [supersedes] removes. *)
  | Memory_unwritable of memory_unwritable
      (** Memory took no write, for a reason that is not in the arguments. *)
  | Ordinary_persistence_failed
      (** The ordinary store did not confirm the outcome of this write. *)
  | Source_persistence_failed of Keeper_memory_budget_laws.Replacement.evidence
      (** The replacement stage distinguishes refusal, an uncertain save and
          a confirmed rename. The last carries the published revision. *)
  | Commit_receipt_inconsistent
  | No_memory_write_error

val memory_write_error_kind_to_string : memory_write_error_kind -> string

val memory_write_rejection_fields
  :  memory_write_error_kind
  -> (string * Yojson.Safe.t) list
(** [rejected_field] and [expected] for a refusal this kind can answer: which
    field to change and what it takes. Empty for the kinds whose payload
    already carries its own coordinates. Derived from the kind, so no failure
    site states it. *)

val memory_write_error_effect_disposition
  :  memory_write_error_kind
  -> Tool_result.failure_effect_disposition
(** What a failed write with this kind committed. The same match on the kind
    also picks the payload's [what_committed] sentence, so no failure site
    states either. *)

type memory_write_validation =
  | Memory_write_ok of
      { body : string
      ; source : Keeper_tool_memory_validation.file_binding option
      ; basis : Keeper_memory_os_types.basis
      ; supersedes : string option
      }
  | Memory_write_invalid of
      { error_kind : memory_write_error_kind
      ; extras : (string * Yojson.Safe.t) list
      }

val validate_memory_write_args : Yojson.Safe.t -> memory_write_validation

(** Explicitly retract one exact ordinary-current fact. The durable reason is
    journaled with the same commit, and unsupported derived facts are removed
    by the Memory OS support fixed point. *)
val keeper_memory_retract_with_outcome
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

type memory_retract_error_kind =
  | Memory_id_invalid
  | Reason_empty
  | Fact_not_found
  | Retract_unwritable of memory_unwritable
  | Retract_persistence_failed
  | No_memory_retract_error

val memory_retract_error_kind_to_string : memory_retract_error_kind -> string

type memory_retract_validation =
  | Memory_retract_ok of
      { memory_id : string
      ; reason : string
      }
  | Memory_retract_invalid of memory_retract_error_kind

val validate_memory_retract_args : Yojson.Safe.t -> memory_retract_validation

(** The two receipt fields that say what a commit took out of Memory:
    [removed_memory_ids], and [support_invalidations] for the derived facts
    among them that left because a premise did. *)
val removal_receipt : Librarian_effects.t -> (string * Yojson.Safe.t) list

module For_testing : sig
  val read_current_facts
    :  keepers_dir:string
    -> keeper_id:string
    -> (Keeper_memory_os_types.fact list, string) result
end
