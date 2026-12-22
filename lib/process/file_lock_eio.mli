(** File_lock_eio — per-key mutexes and descriptor-owned file locks.

    {!Cross_context_mutex} serialises fibers, threads and domains for the
    same key. After local admission, {!Storage_file_lock.try_lock} checks
    the file lock without waiting. Fibers yield between attempts.

    Distributed backend paths (non-local keys in
    [workspace_utils_ops.ml]) are not affected. *)

(** {1 Low-level flock helpers}

    Used by non-Eio systhread contexts. Prefer {!with_lock} for
    ordinary callers. *)

exception Flock_timeout of { caller : string; path : string; attempts : int }

val wait_after_contention : unit -> unit
(** Cooperatively pace a retry after a nonwaiting file-lock attempt reports
    contention, using the existing file-lock retry interval. The wait is
    cancellable and imposes no timeout or attempt limit. Call from a fiber
    running on an Eio Unix backend. *)

type durable_lock_phase =
  | Open_lock_file
  | Acquire_process_lock
  | Release_process_lock

type unix_failure =
  { error : Unix.error
  ; operation : string
  ; argument : string
  }

type durable_lock_error =
  { lock_path : string
  ; phase : durable_lock_phase
  ; cause : unix_failure
  ; cleanup_failure : unix_failure option
  }

val durable_lock_error_to_string : durable_lock_error -> string

(** Non-blocking exclusive lock with retry. On success returns the open
    file descriptor holding the lock. On timeout closes the fd and
    raises {!Flock_timeout}. [clock] is accepted but ignored in this
    variant (systhread-friendly). *)
val acquire_flock_retry :
  ?clock:'a option ->
  lock_path:string ->
  mode:Unix.open_flag list ->
  perm:int ->
  ?max_attempts:int ->
  ?sleep_sec:float ->
  caller:string ->
  unit ->
  Unix.file_descr

(** [release_flock_fd fd] unlocks (best-effort) and closes [fd]. *)
val release_flock_fd : Unix.file_descr -> unit

(** {1 High-level scoped locking} *)

val lock_file_path : string -> string
(** Physical flock file used by {!with_lock} for the supplied logical key.
    Store readers use this same path contract to distinguish bookkeeping
    from event data. Does not create or inspect the file. *)

(** The name {!with_mutex} and {!with_lock} know [path] by: the nearest
    existing ancestor directory resolved, then the rest of [path]. *)
val canonical_table_key : string -> string

(** [with_mutex path f] runs [f] while holding the cooperative
    per-[path] cross-context mutex only. Symlinked parent directories
    canonicalize to the same entry; leaf symlinks lock their own logical path.
    Use for in-memory backends that need single-process fiber serialisation but
    have no filesystem artifact to flock. *)
val with_mutex : string -> (unit -> 'a) -> 'a

(** {!with_mutex} under the entry named [canonical], a name
    {!canonical_table_key} gave: it is not resolved again. *)
val with_mutex_canonical : string -> (unit -> 'a) -> 'a

(** [with_mutex_canonical_until name ~stop_waiting f] is {!with_mutex} for an
    Eio fiber that waits no longer than [stop_waiting] takes to return, and
    whose [f] may give the mutex back before it ends
    ({!Cross_context_mutex.with_lock_until}). [name] is the entry's name as it
    is: it is not resolved as a path. [None] means the wait ended first and
    [f] did not run. An Eio fiber acquiring a keyed workspace lease waits
    here, under a name made of the lease's backend root and key. *)
val with_mutex_canonical_until :
  string ->
  stop_waiting:(unit -> unit) ->
  (give_back:(unit -> unit) -> 'a) ->
  'a option

val try_with_mutex : string -> (unit -> 'a) -> 'a option
(** One cooperative mutex admission attempt. [None] means the body did not run;
    after admission the body runs with cancellation deferred through release. *)

(** [with_lock ?clock path f] runs [f] while holding both the
    cooperative cross-context mutex and a descriptor-owned lock on the canonical
    parent's [<basename>.lock] sidecar (leaf symlinks are not dereferenced and
    lock their own [<leaf>.lock] sidecar). The file lock uses non-blocking
    retries — max 200 attempts, ~2s total with default sleeps. A symbolic
    link to a regular file at the sidecar path is rejected with [ELOOP].
    The sidecar opens in nonblocking mode to avoid waiting for a FIFO
    reader before the lock attempt. If the opened inode
    repeatedly stops matching the sidecar, {!Flock_timeout} identifies
    the retry exhaustion with caller [File_lock_eio.stale_inode]. *)
val with_lock :
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  string ->
  (unit -> 'a) ->
  'a

(** {!with_lock} on [canonical], a name {!canonical_table_key} gave: it is
    not resolved again. *)
val with_lock_canonical :
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  string ->
  (unit -> 'a) ->
  'a

val with_lock_canonical_observed :
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  caller:string -> string -> (unit -> 'a) -> 'a
(** As {!with_lock_canonical}, with an explicit caller for lock observations.
    A replaced sidecar and a busy sidecar consume the same retry budget. *)

(** Cross-context/process transaction lock on the explicit [lock_path]. Eio
    admission is cooperatively cancellable, paced by the retry interval without
    busy-spinning, and unbounded (unlike {!with_lock}'s bounded 200-attempt
    cap); cancellation is masked only after the OS lock is held, through body
    execution and release. The parent directory must exist. I/O failures are
    typed and body exceptions survive cleanup errors. A FIFO with no reader
    fails in [Open_lock_file] without waiting for another process. *)
type 'a durable_lock_observation =
  | Lock_not_acquired of durable_lock_error
  | Body_completed of
      { value : 'a
      ; release_error : durable_lock_error option
      }

val with_durable_lock_observed :
  lock_path:string -> (unit -> 'a) -> 'a durable_lock_observation
(** Preserve a completed body value even when releasing the process lock
    fails. Open/acquire failures return [Lock_not_acquired] without running the
    body. Body exceptions retain their original exception and raw backtrace. *)

type 'a durable_lock_attempt =
  | Lock_held_elsewhere
      (** Another fiber of this process, or another process, holds the lock
          now. [f] did not run and nothing was waited for. *)
  | Lock_attempted of 'a durable_lock_observation

val try_with_durable_lock_observed :
  lock_path:string -> (unit -> 'a) -> 'a durable_lock_attempt
(** {!with_durable_lock_observed} for a caller that must not wait: one
    attempt at each layer, and [Lock_held_elsewhere] when either is held. *)

val acquire_liveness_lock :
  sw:Eio.Switch.t -> lock_path:string -> (unit, durable_lock_error) result
(** Hold an exclusive flock on an existing lock file until [sw]'s release hooks
    run, after all children and their protected settlement have drained. The
    file must be a regular file owned by the effective uid, with mode 0600 and
    a single link; a symlink, a missing path, a path replaced while locking or
    any other file returns an error. Acquisition through release registration
    is cancellation-protected; registration failure closes the descriptor and
    preserves the original exception. A conflicting owner returns an
    acquisition error without waiting. The switch owns the opaque descriptor,
    with idempotent close and no early-release operation. Missing authority is
    never created or replaced. *)

val with_durable_lock :
  lock_path:string -> (unit -> 'a) -> ('a, durable_lock_error) result
(** Compatibility projection of {!with_durable_lock_observed}. A release
    failure remains [Error] here; transaction owners that distinguish their
    completed body result must use the observed surface. *)

type stale_lock_cleanup =
  | Stale_lock_removed
  | Stale_lock_kept_target_present
  | Stale_lock_kept_held
  | Stale_lock_already_absent
  | Stale_lock_cleanup_failed of string

val unlink_if_unheld :
  lock_path:string ->
  target_absent:(unit -> bool) ->
  stale_lock_cleanup
(** Safely unlink an unreferenced durable [.lock] file only after confirming:
    1. [target_absent ()] is [true] both before and after acquiring locks,
    2. neither the in-process cooperative mutex (for [lock_path] and its
       unsuffixed target key, when applicable), nor a BSD [flock(2)] lock
       (checked via non-blocking [LOCK_EX | LOCK_NB]), nor a POSIX [F_TLOCK]
       record lock is held,
    3. [Unix.lstat] confirms [lock_path] is a regular file (rejecting symlinks),
       [openfile] without [O_CREAT] opens it, [Unix.fstat] confirms its inode
       matches [lstat], and a post-lock [Unix.lstat] re-verifies the same
       regular-file inode immediately before [Unix.unlink].
    Never creates [lock_path] if absent and never unlinks a held lock. *)

module For_testing : sig
  val holders_and_waiters : lock_path:string -> int
  (** Read the existing entry reference count without changing lock state.
      Normalizes [lock_path] with the same parent-directory canonicalization as
      {!with_lock}, {!with_mutex}, and {!with_durable_lock}, so callers may pass
      either raw or canonical paths. *)

  val with_durable_lock_observed_with_release_failure :
    release_failure:durable_lock_error ->
    lock_path:string ->
    (unit -> 'a) ->
    'a durable_lock_observation
  (** Acquire and release the real durable lock, then deterministically report
      [release_failure] through the same [Body_completed] path used by a real
      release error. The file descriptor is released before the injected
      observation is returned. *)
end

(** {1 Observability hook} *)

(** Reports the final outcome of {!acquire_flock_retry}, {!with_lock},
    or an Eio {!with_durable_lock} or {!with_durable_lock_observed} call.
    [outcome] is ["acquired"] or ["timeout"]. A rejected file does not
    generate a successful acquisition. Reopening a stale inode continues
    the same attempt sequence.

    Scoped operations capture the callback and sample at admission or
    timeout, then deliver after releasing the descriptor and path mutex.
    A callback failure cannot replace the result of the scoped operation.
    The low-level function returning an open descriptor reports immediately.

    [retries] counts conflicts and discarded inodes. [elapsed_s] is
    monotonic time in the retry loop, excluding opens and the body.

    Default no-op.  Wired by [lib/workspace_metric_hooks.ml] to an Otel_metric_store
    counter ([masc_file_lock_retries_total]) and histogram
    ([masc_file_lock_acquire_seconds]) so contention storms surface in
    metrics.  [masc_process] cannot depend on [Otel_metric_store] (sub-library
    boundary), so emission goes through this Atomic ref. *)
val on_lock_attempt_fn :
  (caller:string -> retries:int -> elapsed_s:float -> outcome:string -> unit)
    Atomic.t

(** Observability hook fired on every CAS retry inside [atomic_update*].
    The lock table is shared by [prune_stale_entries] and [get_entry];
    high fiber contention (many fibers traversing the table for
    different paths) drives retry rate, the precise contention signal
    that was previously invisible. Wired at startup ([lib/workspace.ml]) to
    a no-label Otel_metric_store counter ([masc_file_lock_table_cas_retries]).
    [masc_process] cannot depend on [Otel_metric_store] (sub-library
    boundary), so emission goes through this Atomic ref. *)
val on_cas_retry_fn : (unit -> unit) Atomic.t

(** {1 Diagnostics} *)

(** Current number of tracked entries: lock paths, and the names keyed
    workspace leases wait under. *)
val lock_count : unit -> int

val lock_suffix : string
(** What {!lock_file_path} appends to a path. *)


type 'a liveness_claim = Held_elsewhere | Claimed of 'a
val try_with_liveness_lock :
  lock_path:string -> (unit -> 'a) -> ('a liveness_claim, durable_lock_error) result
(** For one cancellable receiver execution. Creates the private lock file
    on first use. Its parent directory must exist. Competing processes and
    fibers receive [Held_elsewhere], and process death releases the claim. *)
