(** Current memory claims whose truth is bound to one keeper-visible file.

    This store is separate from the existing LLM-selected Memory OS snapshot:
    only explicit [keeper_memory_write] calls carrying [source_path] enter it.
    Before a claim is recalled, the source file is read again and its exact
    bytes are compared with the recorded SHA-256. Changed or unavailable
    sources become durable invalidations and their old claims are not returned.

    The persisted shape is current-only and closed. A missing file means fresh
    empty state; no retired shape or alternate store is read.

    Only a changed snapshot needs the next revision. At [Int.max_int]
    upserts, invalidations and retirements that would change the file fail
    before publication. No-op reads and retirements still succeed. *)

type file_source =
  { path : string
  ; sha256 : Agent_core_sha256.t
  }

type revalidation_scope =
  | All_sources
  | Selected_sources of file_source list
      (** Exact path/digest identities admitted by a retrieval query. Other
          sources remain stored and unverified, including a selected path
          whose stored digest changed before the lock was acquired. *)

type fact =
  { claim : string
  ; first_seen : float
  ; source : file_source
  }

type invalidation_reason =
  | Source_changed
  | Source_unavailable

type invalidation =
  { source_path : string
  ; invalidated_at : float
  ; reason : invalidation_reason
  }

type observed_invalidation =
  { invalidation : invalidation
  ; previous_sha256 : Agent_core_sha256.t
  }

type t =
  { revision : int
  ; updated_at : float
  ; trace_id : string
  ; facts : fact list
  ; invalidations : invalidation list
  }

type projection =
  { snapshot : t option
  ; facts : fact list
  ; invalidations : invalidation list
  ; invalidated_sources : observed_invalidation list
      (** Bindings removed and committed by this revalidation, in source order.
          Earlier pending invalidations are only in [invalidations]. *)
  ; unverified_paths : string list
      (** Facts kept this time without a re-read: each one whose file could
          not be read ([Source_io_failed]); the one whose endpoint did not
          answer ([Source_endpoint_unanswered]) and every fact after it in
          the pass, which is not asked. A recall renders them as
          unverified. This also includes deliberately unselected identities
          when [revalidate] is called with [Selected_sources]. *)
  }

(** Why a source file could not be read. All but [Source_io_failed] and
    [Source_endpoint_unanswered] are the caller's to fix -- the path, not the
    store, is wrong. Those two are not answers about the source, and
    revalidation keeps a fact it could not re-read rather than invalidating
    it. *)
type source_read_failure =
  | Source_path_rejected of string
      (** Empty, or outside the keeper's read boundary; the boundary's own reason. *)
  | Source_missing
  | Source_not_a_regular_file
  | Source_too_large of
      { actual_bytes : int
      ; max_bytes : int
      }
  | Source_over_limit of { max_bytes : int }
      (** Read inside a sandbox, which stops one byte past [max_bytes] and so
          knows the source is larger without knowing by how much. *)
  | Source_io_failed of string
      (** This one file could not be read: a host I/O error, a path the
          endpoint tree cannot name, or the endpoint's open-failed exit
          ({!Keeper_sandbox_read_backend.Open_failed}). Other sources may
          still read. *)
  | Source_endpoint_unanswered of string
      (** The endpoint did not finish the read command with one of its
          declared exits: transport failure, absent guest, timeout, signal.
          Every further read in the same pass goes to the same endpoint. *)

val source_read_failure_to_string : source_read_failure -> string

val suffix : string

val install_commit_observer :
  (keepers_dir:string -> keeper_id:string -> unit) -> (unit -> unit)
(** Observe a source-store write attempt after its locks unwind, including
    unchanged writes and failures of the store operation. If a revision was
    committed, its notification runs before the observer, even if it raises.
    An observer failure alongside another error propagates with both causes.
    Input validation and store setup failures before the operation do not
    invoke the observer. Exceptions from the observer propagate to the caller.

    The most recently installed active observer receives the call. The
    returned function removes just this registration, in any order, and can
    be called repeatedly. A callback already selected can finish after removal. *)

(** The command a source read runs on an endpoint-owned tree (microVM,
    remote): at most [max_bytes] of [confined.path], through
    {!Keeper_sandbox_read_backend.confined_open_prelude}. It exits with
    {!Keeper_sandbox_read_backend.confined_open_exit} of the refusal when the
    path is missing, not a regular file, cannot be read, or opens a file
    outside [confined.root]. *)
val endpoint_source_argv :
  confined:Keeper_sandbox_read_backend.confined_path -> max_bytes:int -> string list

(** What one run of [endpoint_source_argv] says about the source. [Error]
    from the run (no declared exit reached) is [Source_endpoint_unanswered];
    each declared exit is an answer about this one file. *)
val endpoint_source_read_of_outcome :
  (Unix.process_status * string, string) result -> (string, source_read_failure) result

type write_error =
  | Source_read_failed of source_read_failure
  | Source_changed_since_read
  | Store_write_failed of string

val write_error_to_string : write_error -> string

val path_for_keepers_dir : keepers_dir:string -> keeper_id:string -> string

val keeper_id_of_filename : string -> string option
(** Parse this store's filename suffix without filesystem access. [None] means
    another filename kind; [Some id] is the exact stem, which may still require
    keeper-name validation by the discovery owner. *)

val list_keeper_ids_for_keepers_dir : keepers_dir:string -> string list
(** Every keeper id this store holds a file for, sorted. Read by the deploy
    preflight: this module's decoder refuses a row carrying an unknown field,
    so a deploy that changes the shape has to be told before it switches
    over, and nothing else reads the whole store. *)

(** Snapshot timestamps ([updated_at], fact [first_seen], and invalidation
    [invalidated_at]) must be non-negative and renderable as RFC 3339 UTC
    seconds. A dangling symlink or invalid snapshot is returned as [Error],
    not [Ok None]. *)
val read_for_keepers_dir :
  keepers_dir:string -> keeper_id:string -> (t option, string) result

(** A receipt for one rendered notice, bound to the source path of the
    store and the revision actually sampled. Never serialized. *)
type delivered_invalidation

val delivered_notice : delivered_invalidation -> invalidation

(** Pins the directory before reading. An unpinned read has no receipts. *)
val read_for_recall :
  keepers_dir:string -> keeper_id:string -> ((t * delivered_invalidation list) option, string) result

(** Upsert the single current claim for [source_path]. Read and hash the
    source under this Keeper's source-store lock. [now] must meet the same
    calendar constraint as [first_seen], even when refreshing an unchanged
    fact, because the receipt renders the new update time. With [expected_sha256],
    a mismatch returns [Source_changed_since_read] before changing memory. A
    successful replacement clears the pending invalidation for that path.
    Lock acquisition failures return [Store_write_failed] before publication.
    Callback and cleanup exceptions remain distinct from that refusal.

    [ordinary_facts] reads from the canonical directory used by the locked
    update. Admission uses one observation for both aggregate sizes. Only
    growth above the emergency limit without a healthy receiver is refused.
    The ordinary writer can advance independently. For growth inside the
    soft limit the supplier can be called once more after a confirmed save,
    outside the lock, to detect a crossing between admission and publication.
    This observation cannot reject an installed snapshot. Delivery runs
    after the lock unwinds, before the attempt observer, even when lock
    cleanup or the revision callback raises. In a fiber this saved
    observation and the wake are protected against inherited cancellation.
    The original notification exception propagates afterwards. *)
val upsert_file_fact :
  ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?expected_sha256:Agent_core_sha256.t
  -> ordinary_facts:(keepers_dir:string -> (Keeper_memory_os_types.fact list, string) result)
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keepers_dir:string
  -> now:float
  -> claim:string
  -> source_path:string
  -> unit
  -> (t, write_error) result

(** Tool boundary for {!upsert_file_fact}. A failed attempt includes the
    evidence for this replacement, even when cleanup or a listener raised.
    A visible revision proves publication but does not guarantee durability.
    Reserved exceptions propagate with their original backtrace. *)
val upsert_file_fact_with_outcome :
  ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?expected_sha256:Agent_core_sha256.t
  -> ordinary_facts:(keepers_dir:string -> (Keeper_memory_os_types.fact list, string) result)
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keepers_dir:string
  -> now:float
  -> claim:string
  -> source_path:string
  -> unit
  -> (t, write_error * Keeper_memory_budget_laws.Replacement.evidence) result

(** Re-read current sources in [scope] (default [All_sources]) under the same sandbox resolver used by the
    write path. Unchanged facts remain current. A source that answered as
    changed, missing or unusable is atomically removed and replaced by a
    pending invalidation. One whose file could not be read
    ([Source_io_failed]) keeps its fact as last verified, and the pass reads
    the next source. One whose endpoint did not answer
    ([Source_endpoint_unanswered], e.g. a stopped guest) keeps its fact the
    same way, and the pass asks no further source: the facts after it are
    kept unverified too, instead of each waiting out the read timeout under
    this store's lock. Invalidations
    survive subsequent turns until [upsert_file_fact] recreates that path or
    {!retire_delivered_invalidations} retires an invalidation after a committed
    turn delivered it.
    Revalidation takes only the source-store lock: its invalidation rendering
    is strictly shorter than the fact it replaces, so it cannot overcommit the
    aggregate byte reservation. [now] must be non-negative and renderable as
    RFC 3339 UTC seconds. Unselected identities are preserved and
    reported in [unverified_paths], never read or invalidated by this pass. *)
val revalidate :
  ?scope:revalidation_scope
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keepers_dir:string
  -> now:float
  -> unit
  -> (projection, string) result

(** Revalidate all sources and bind delivery to the actual locked store. *)
val revalidate_for_recall :
  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> keepers_dir:string
  -> now:float
  -> unit
  -> (projection * delivered_invalidation list, string) result

(** After a committed turn, retire only delivered rows from this store at
    this revision with matching path, reason and canonical JSON timestamp.
    Any intervening save, even on another source, defers removal until a
    later delivery. This assumes one monotone store history per canonical
    path, excluding external deletion or rollback. Empty or stale receipts
    cause no write or revision bump. Returns the number removed under the
    source lock. Removing notices only shrinks {!budget_lines}. *)
val retire_delivered_invalidations :
  ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> keepers_dir:string
  -> keeper_id:string
  -> delivered:delivered_invalidation list
  -> unit
  -> (int, string) result

val render_fact : ?verified:bool -> fact -> string
(** [~verified:false] marks a fact whose source could not be re-read this
    turn. *)
val render_invalidation : invalidation -> string
val observed_invalidation_to_json : observed_invalidation -> Yojson.Safe.t
(** File path, previous digest, observation time and reason. No former claim body. *)

val budget_lines : t option -> string list
(** The lines this store adds to the Memory OS facts payload that the commit
    budget measures: every fact reserved as unverified, then every pending
    invalidation. *)

val read_budget_lines :
  keepers_dir:string -> keeper_id:string -> (string list, string) result
(** {!budget_lines} of the stored snapshot. The Memory commit and every
    Librarian Memory prompt read the source part of the facts budget here. *)

val to_json : t -> Yojson.Safe.t
