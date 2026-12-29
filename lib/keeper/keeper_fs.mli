(** Keeper_fs — Centralized keeper filesystem operations.

    Provides atomic file writes (write-to-temp + rename) and
    fiber-safe directory creation.

    @since 2.162.0 — #3721 keeper stabilization *)

(** {1 Directory Management} *)

(** Ensure [path] exists, creating it recursively if needed. Every call
    checks the filesystem, so a directory removed outside is made again.
    Takes no lock and keeps no cache: concurrent callers may each stat or
    create the same path. Returns [path] for chaining. *)
val ensure_dir : string -> string

(** Forget that [path]'s directory chain was made durable, so the next
    durable write prepares it again. Call after external deletion or move. *)
val invalidate_dir : string -> unit

(** Forget every directory chain made durable. *)
val clear_dir_cache : unit -> unit

(** {1 Atomic File Writes} *)

(** Atomically save [content] to [path] via write-to-temp + rename.
    Returns [Error msg] on I/O failure. Cancellation still re-raises. *)
val save_atomic : string -> string -> (unit, string) result

(** Atomically save a JSON value as pretty-printed JSON.
    Returns [Error msg] on I/O failure. Cancellation still re-raises. *)
val save_json_atomic : string -> Yojson.Safe.t -> (unit, string) result

type durable_write_stage =
  | Directory_prepare
  | Payload_encode
  | Temp_file_create
  | Payload_write
  | Payload_fsync
  | Temp_file_close
  | Atomic_rename
  | Parent_directory_fsync_after_rename
  | Temp_directory_fsync_after_rename

type directory_chain_error = Keeper_fs_durable_directory.chain_error =
  | Non_directory_ancestor of { path : string }
  | Outside_ownership_root of
      { ownership_root : string
      ; path : string
      }
  | Missing_root of { path : string }
  | Creation_not_observed of { path : string }

type durable_write_failure =
  | Directory_chain_failed of directory_chain_error
  | Operation_failed of string

type durable_write_error =
  { renamed : bool
  ; stage : durable_write_stage
  ; failure : durable_write_failure
  }

type durable_commit_outcome =
  | Committed
  | Committed_but_observer_failed of Eio.Exn.with_bt

(** Strict durable atomic write with a required terminal observer.
    [on_durable_commit] runs exactly once in the caller fiber after the payload,
    rename, required directory fsyncs, and final directory-lease confirmations
    have all succeeded, but before pending cooperative cancellation is checked.
    It is not called on an error. The callback must be synchronous,
    non-blocking, and perform no I/O or Eio operation.

    A normally returning callback produces [Committed], after which pending
    cooperative cancellation is checked as usual. A direct [Eio.Cancel.Cancelled]
    raised by the observer propagates. Other observer exceptions produce
    [Committed_but_observer_failed] with their raw backtrace. The caller owns any
    identity-bound reconciliation required by that outcome. *)
val save_bytes_durable_atomic_observed
  :  on_durable_commit:(unit -> unit)
  -> ?ownership_root:string
  -> ?temp_dir:string
  -> string
  -> string
  -> (durable_commit_outcome, durable_write_error) result

(** Strict durable atomic write of the supplied immutable byte string.
    An interruption during a write stage propagates, including when wrapped by
    cleanup or concurrent failures. If rename already ran, the new file can be
    visible even when the write is interrupted. The payload is written
    exactly, without parsing or re-encoding. It provides
    equivalent semantics through the same core transaction and completion
    check without installing an observer. *)
val save_bytes_durable_atomic
  :  ?ownership_root:string
  -> ?temp_dir:string
  -> string
  -> string
  -> (unit, durable_write_error) result

(** Like {!save_bytes_durable_atomic}, returning the stats of the installed
    file from its own descriptor after the payload fsync. Unlike
    {!save_encoded_durable_atomic_from}, this writes already-encoded bytes
    directly without submitting a CPU job to the executor pool. *)
val save_bytes_durable_atomic_stats
  :  ?ownership_root:string
  -> ?temp_dir:string
  -> string
  -> string
  -> (Unix.stats, durable_write_error) result

(** Strict durable atomic JSON write. Unlike the compatibility
    [save_json_atomic] boundary, parent-directory fsync failure is returned as
    an error and never downgraded to success. When [temp_dir] differs from the
    target parent, the rename is anchored by fsyncing both directories. When
    [ownership_root] is supplied, both directory chains must be lexically
    contained below it and symbolic-link components are rejected. The caller
    keeps that subtree process-owned while the write runs because OCaml 5.4
    has no portable dirfd-relative rename API. [pretty] (default [true])
    selects [Yojson.Safe.pretty_to_string] vs [Yojson.Safe.to_string]; pass
    [~pretty:false] for machine-only artifacts that are never read directly by
    a human (e.g. checkpoint payloads, which pretty-print to 0.7-1.4MB and are
    only ever consumed through a JSON parser). *)
val save_json_durable_atomic
  :  ?ownership_root:string
  -> ?temp_dir:string
  -> ?pretty:bool
  -> string
  -> Yojson.Safe.t
  -> (unit, durable_write_error) result

(** Strict durable write whose bytes are produced through the process executor
    pool when it is available. [encoded_source] returns the payload as
    consecutive pieces, which are appended to the file in order; the live
    canonical checkpoints measured 2026-09-16 were 111MB and 107MB, so a source
    that joined them would allocate that whole document again on every save.
    [encoded_source] must be a pure closure. An ordinary encoder exception
    becomes a [Payload_encode] failure. Interruptions propagate as they do for
    {!save_bytes_durable_atomic}. This keeps large checkpoint encodes from monopolizing the Eio
    scheduler while preserving the same atomic publication and ownership
    contract; blocking filesystem operations still run in a systhread.

    On success it returns the stats of the file it wrote, taken from that
    file's descriptor after the fsync. The rename keeps the inode, size and
    mtime, so they name the installed file even when another writer replaces
    [path] right after the rename; a stat of [path] would not. *)
val save_encoded_durable_atomic_from
  :  ?ownership_root:string
  -> ?temp_dir:string
  -> string
  -> (unit -> string list)
  -> (Unix.stats, durable_write_error) result

val durable_write_error_to_string : durable_write_error -> string

type durable_remove_stage =
  | Unlink
  | Parent_directory_fsync

type durable_remove_error =
  { removed : bool
  ; failure : durable_remove_stage * string
  }

(** Idempotently unlink [path] and fsync its parent directory. When
    [ownership_root] is supplied, the parent chain is inspected without
    following symbolic links immediately before the mutation. *)
val remove_file_durable
  :  ?ownership_root:string
  -> string
  -> (unit, durable_remove_error) result
val durable_remove_error_to_string : durable_remove_error -> string

module For_testing : sig
  (** Deterministic fault boundary. [before_stage] runs immediately before the
      named filesystem operation. [before_directory_fsync] runs immediately
      before anchoring one directory component in the durability systhread.
      Either may raise to verify the typed contract and retry behavior. *)
  val save_bytes_durable_atomic_observed
    :  on_durable_commit:(unit -> unit)
    -> before_stage:(durable_write_stage -> unit)
    -> ?before_directory_fsync:(string -> unit)
    -> ?ownership_root:string
    -> ?temp_dir:string
    -> string
    -> string
    -> (durable_commit_outcome, durable_write_error) result

  val save_bytes_durable_atomic
    :  before_stage:(durable_write_stage -> unit)
    -> ?before_directory_fsync:(string -> unit)
    -> ?ownership_root:string
    -> ?temp_dir:string
    -> string
    -> string
    -> (unit, durable_write_error) result

  val save_bytes_durable_atomic_stats
    :  before_stage:(durable_write_stage -> unit)
    -> ?before_directory_fsync:(string -> unit)
    -> ?ownership_root:string
    -> ?temp_dir:string
    -> string
    -> string
    -> (Unix.stats, durable_write_error) result

  val save_encoded_durable_atomic_from
    :  before_stage:(durable_write_stage -> unit)
    -> ?before_directory_fsync:(string -> unit)
    -> ?ownership_root:string
    -> ?temp_dir:string
    -> string
    -> (unit -> string list)
    -> (Unix.stats, durable_write_error) result

  val save_json_durable_atomic
    :  before_stage:(durable_write_stage -> unit)
    -> ?before_directory_fsync:(string -> unit)
    -> ?ownership_root:string
    -> ?temp_dir:string
    -> ?pretty:bool
    -> string
    -> Yojson.Safe.t
    -> (unit, durable_write_error) result

  val remove_file_durable
    :  before_stage:(durable_remove_stage -> unit)
    -> ?ownership_root:string
    -> string
    -> (unit, durable_remove_error) result
end

(** {1 Path Locks} *)

(** A lock held in the process-wide registry under one path key, carrying an
    [Eio.Mutex.t] and the number of holders that currently reference it. *)
type path_lock

(** The [Eio.Mutex.t] carried by [path_lock]. *)
val path_lock_mutex : path_lock -> Eio.Mutex.t

(** Return the lock registered under [key], creating and registering a fresh
    one when the key has no entry, and add one to its holder count. *)
val acquire_path_lock : string -> path_lock

(** Subtract one from the holder count of [lock]. When the count reaches zero
    and the entry registered under [key] is still physically the same lock,
    that entry is removed from the registry. *)
val release_path_lock : string -> path_lock -> unit

(** {1 Standard Keeper Paths} *)

(** Per-call execution directories, shared by the writers and retention scan. *)
val request_executions_dirname : string
val request_journal_dirname : string
val native_executions_dirname : string

(** [.masc/keepers/] directory. *)
val keeper_dir : Workspace.config -> string

(** [.masc/traces/] directory. *)
val session_base_dir : Workspace.config -> string

(** [.masc/traces/<trace_id>/] directory. *)
val keeper_session_dir : Workspace.config -> string -> string

val session_store_path : Workspace.config -> string
(** Pure path to the retained trace-session store. Unlike
    {!keeper_session_dir}, this accessor does not create the directory. *)

val session_store_path_for_runtime_root : string -> string
(** [<runtime_root>/traces]: the session store beside [<runtime_root>/keepers]. *)

val session_store_path_for_base_path : string -> string
(** Pure path to the retained trace-session store for an already resolved
    runtime base path. This follows the producer's trace-store rules. *)
