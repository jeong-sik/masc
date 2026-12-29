(** Backend: OCaml 5.x Eio-native storage backend *)

(** {1 Types (from Backend_types)} *)

include module type of struct include Backend_types end

(** {1 FileSystem Backend (Eio)} *)

module FileSystem : sig
  type t

  (** Install observers for write-mutex contention.

      Called once at startup from the main library to wire mutex
      acquire/hold timings into Otel_metric_store histograms.  The default
      observers are no-ops, so [masc_backend] does not depend on
      [Otel_metric_store] at link time.

      [acquire] receives the seconds a fiber waited before entering
      the lock; [held] receives the seconds spent in the write critical
      section. Both run *outside* the mutex critical section to avoid
      nested locking.

      [op] is one of [set | delete | set_if_not_exists]. Read paths
      are not measured by these histograms. *)
  val set_mutex_observers :
    acquire:(op:string -> seconds:float -> unit) ->
    held:(op:string -> seconds:float -> unit) ->
    unit

  val create :
    fs:Eio.Fs.dir_ty Eio.Path.t ->
    ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
    config ->
    t
  val validate_key : string -> (string, error) Stdlib.result

  (** Core operations *)
  val get : t -> string -> string result

  (** Payload writes through Unix-backed file capabilities run on a system
      thread, keeping the caller's Eio scheduler available during disk I/O.
      A descriptor lock protects the stage through rename or cleanup.
      Later writers reclaim abandoned private slots on collision. Old
      siblings that may alias payload keys are left for offline cleanup.
      Writers sharing this directory must follow the same lock protocol. *)
  val set : t -> string -> string -> unit result
  val set_with_file_version :
    t -> string -> string -> File_version_cache.version option result
  (** Write through an exclusively created sibling. After a successful
      rename, return the version measured on the written descriptor. A
      capability without a Unix descriptor, or an unavailable stat, gives
      [None] and still commits the payload. *)

  val exists : t -> string -> bool
  val delete : t -> string -> unit result
  val list_keys : t -> prefix:string -> string list result

  (** Atomically publish a new entry. [AlreadyExists] also covers another
      writer winning after staging. A filesystem without descriptor-relative
      no-replace publication returns an error. *)
  val set_if_not_exists : t -> string -> string -> bool result

  (** Lock operations *)
  type lock_info = {
    owner: string;
    acquired_at: float;
    expires_at: float;
    writer_tenure: Backend_writer_tenure.t option;
        (** The server that wrote the record. [None] for a program that is
            not the server of a workspace: its end cannot be told, so its
            record blocks until it expires. *)
  }

  val lock_info_to_json : lock_info -> string
  val lock_info_of_json : string -> lock_info option
  (** Require a single owner and one finite value for each timestamp.
      Accept numeric strings from older records and ignore extension fields.
      An invalid record cannot authorize a publication or block recovery. A
      [writer_tenure] that cannot be read leaves the rest of the record valid
      and gives [None]. *)

  val acquire_lock : t -> key:string -> owner:string -> ttl_seconds:int -> bool result
  val try_acquire_lock : t -> key:string -> owner:string -> ttl_seconds:int -> bool result
  (** One attempt at the fence and lease; [Ok false] means no lease was acquired. *)

  val release_lock : t -> key:string -> owner:string -> bool result
  val extend_lock : t -> key:string -> owner:string -> ttl_seconds:int -> bool result
  (** [acquire_lock], [release_lock], [extend_lock] and [commit_under_lease]
      each run inside one fence per [key]: a process-wide mutex keyed by the
      fence file's path under {!physical_root}, then an fcntl lock on that
      file. A lease record
      therefore cannot change hands between an owner check and the write
      that depended on it, across fibers, backend values and processes on
      the host.

      [acquire_lock] and [try_acquire_lock] take a lease that has expired, and
      one that a server that has ended left behind
      ({!Backend_writer_tenure.writer_has_ended}). *)

  type lease_counts = { held : int; expired : int; malformed : int }

  val observe_leases : t -> now:float -> lease_counts result
  (** Read the stored leases against one finite observation time. [held]
      counts records that would prevent acquisition at [now], including
      the expiry instant. An expired record can still be renewed by its
      owner before another acquisition. A removed record is skipped and a
      read fault returns an error. This is a read-only view across keys,
      with no authority to acquire, renew or release one. A record that a
      server left behind when it ended counts as [expired] before its expiry
      too: it prevents no acquisition.
      @raise Invalid_argument if [now] is not finite. *)

  type lease_lost = { holder : string option }
  (** The lease was not [owner]'s when checked inside the fence: [holder]
      is the owner then recorded, [None] when no lease record existed or it
      could not be decoded. *)

  val commit_under_lease :
    t -> key:string -> owner:string -> ttl_seconds:int ->
    (unit -> 'a) -> ('a, lease_lost) Stdlib.result result
  (** Inside [key]'s fence: when [owner] holds the lease, renew it to
      [ttl_seconds] from now and run the publication, returning [Ok (Ok v)].
      Otherwise return [Ok (Error lost)] without running it. [Error] is a
      backend or fence failure; the publication did not run. *)

  val physical_root : t -> string result
  (** The backend's base directory resolved by the filesystem ([realpath]).
      Backend values created for a link to one directory, for a path through
      [..], or for another spelling of it return the same root. [Error] when
      the directory cannot be resolved; there is no fallback to the base path
      as written. The lease fence and the workspace's lease lookup are both
      named from this root. *)

  val lease_fence_path : t -> key:string -> string result
  (** Native path of [key]'s fence file under {!physical_root}, for tests that
      probe the fence from another process. *)

  val after_lease_owner_read_hook : (key:string -> unit) Stdlib.Atomic.t
  (** Test seam: called inside [commit_under_lease]'s fence after the owner
      is read and before renewal and publication. Production never sets it. *)

  (** Serialize with updates that use the same sidecar. The transform
      receives [None] for an absent key and [Some ""] for an empty value.
      Successful publication replaces the entry in one step. Existing
      readers retain their old snapshot. Unconditional [set] and [delete]
      do not participate in this read-modify-write protocol. *)
  val atomic_update : t -> string -> f:(string option -> string) -> string result

  (** Create an exclusive, per-call probe and remove it. A write failure is
      an [Error]. A removal failure returns [is_healthy = false] with the
      elapsed time through that attempt. *)
  val health_check : t -> health_result result
end

(** {1 Memory Backend (for testing)} *)

module Memory : sig
  type t

  val create : unit -> t
  val get : t -> string -> string result
  val set : t -> string -> string -> unit result
  val exists : t -> string -> bool
  val delete : t -> string -> unit result

  val delete_if_value : t -> string -> expected:string -> bool
  (** Compare and remove under the same lock. A missing or changed value is retained. *)

  val list_keys : t -> prefix:string -> string list result
  val get_or_create : base_path:string -> t
end
