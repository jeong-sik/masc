(** Filesystem Compatibility Layer - Eio-native I/O with fallback

    @since 2026-02 - Keeper Emergent Identity v2.0
*)

open Fs_compat_internal

module Atomic_orphan_size_class = Atomic_orphan_size_class

module Input : sig
  (** Own one channel across chunk reads and callbacks. Admission and final
      [close_in_noerr] use one captured canonical data-path mutex key; the body
      runs outside the mutex on its caller's context. The opener receives the
      path and must open it synchronously, without Eio effects or mutex reentry,
      settling rejected descriptors itself. The body borrows the channel and
      must not close or retain it. No content snapshot, admission/tail policy,
      per-chunk reopening or arbitrary inode-alias coordination is added.
      Acquisition/handoff and cleanup are cancellation-protected; normal reads
      check cancellation after cleanup, and body failures keep their backtrace. *)
  val with_open :
    path:string -> open_input:(string -> in_channel) ->
    (in_channel -> 'a) -> 'a
  val with_open_result :
    path:string -> open_input:(string -> (in_channel, 'error) result) ->
    (in_channel -> ('a, 'error) result) -> ('a, 'error) result

  module For_testing : sig
    val with_open :
      before_close:(in_channel -> unit) ->
      path:string -> open_input:(string -> in_channel) ->
      (in_channel -> 'a) -> 'a
    val with_open_result :
      before_close:(in_channel -> unit) ->
      path:string -> open_input:(string -> (in_channel, 'error) result) ->
      (in_channel -> ('a, 'error) result) -> ('a, 'error) result
    val path_mutex_available : string -> bool
    (** [before_close] runs under the actual path mutex; the real close follows
        even if this probe raises. No same-path mutex reentry is permitted. *)
  end
end

(** #9921: raised by mutating [Fs_compat] entry points
    ([append_lines], [save_file], [mkdir_p]) when the target path falls
    under [HOME] and the process is a test executable. Defense in depth
    behind [Env_config_core.base_path_prod_guard]. Bypass with
    [MASC_TEST_ALLOW_HOME_BASE_PATH=1]. *)
exception Test_isolation_breach of string

(** Set global Eio filesystem. Call at server startup. *)
val set_fs : Eio.Fs.dir_ty Eio.Path.t -> unit

(** Clear global fs (testing/shutdown). *)
val clear_fs : unit -> unit

(** Get the global Eio filesystem if available. *)
val get_fs_opt : unit -> Eio.Fs.dir_ty Eio.Path.t option

(** Check if Eio fs is available. *)
val has_fs : unit -> bool

type execution_context =
  | Eio_fiber
  | Non_eio

val execution_context : unit -> execution_context
(** Actual execution context of the current caller. Process-global filesystem
    installation does not imply that a raw Domain has an Eio effect handler. *)

type exact_path_kind =
  | Exact_missing
  | Exact_kind of Unix.file_kind
  | Exact_unknown

(** Eio-native exact path classification. Unlike {!path_kind}, this preserves
    regular files, symbolic links, FIFOs, sockets, and devices as distinct
    [Unix.file_kind] values. Classification followed by a separate path-based
    I/O operation is not atomic; owned-file readers must use
    {!load_owned_regular_file}. *)
val exact_path_kind : ?follow:bool -> string -> exact_path_kind

type path_kind =
  | Missing
  | Directory
  | Other

(** Coarse projection of {!exact_path_kind}. [follow=false] classifies a
    symbolic link as [Other] instead of classifying its target. Non-missing
    I/O failures remain explicit. *)
val path_kind : ?follow:bool -> string -> path_kind

type owned_directory_chain_rejection = Owned_directory_chain.rejection =
  | Owned_path_outside_root of
      { ownership_root : string
      ; path : string
      }
  | Owned_path_non_directory of
      { path : string
      ; kind : Unix.file_kind
      }

type owned_directory_chain_observation = Owned_directory_chain.observation =
  | Owned_directory_missing
  | Owned_directory of Unix.stats

val inspect_owned_directory_chain
  :  ownership_root:string
  -> string
  -> (owned_directory_chain_observation, owned_directory_chain_rejection) result
(** Shared no-follow ownership-boundary inspection. *)

val file_kind_to_string : Unix.file_kind -> string
(** Render a [Unix.file_kind] as the lowercase snake_case name of the
    constructor ([S_REG] becomes ["regular_file"], [S_FIFO] becomes
    ["fifo"]). *)

val owned_directory_chain_rejection_to_string
  :  owned_directory_chain_rejection
  -> string

val owned_directory_paths
  :  ownership_root:string
  -> string
  -> (string list, owned_directory_chain_rejection) result
(** Lexical ordered descendant paths for ownership-aware directory creation. *)

type owned_regular_file_read_operation =
  | Inspect_parent
  | Inspect_path
  | Open_path
  | Inspect_descriptor
  | Read_contents
  | Close_descriptor

type owned_regular_file_read_failure =
  | Ownership_boundary_rejected of
      { path : string
      ; rejection : owned_directory_chain_rejection
      }
  | Path_is_not_regular_file of
      { path : string
      ; kind : Unix.file_kind
      }
  | Filesystem_identity_changed of { path : string }
  | Owned_path_owner_mismatch of { path : string; expected_uid : int; actual_uid : int }
  | Owned_path_writable_by_others of { path : string; permissions : int }
  | Owned_file_operation_failed of
      { path : string
      ; operation : owned_regular_file_read_operation
      ; cause : exn
      }

type owned_regular_file_read_error =
  { failure : owned_regular_file_read_failure
  ; close_failure : exn option
  }

(** Read one process-owned regular file without accepting symbolic links or a
    changed parent chain. [Ok None] means that the owned directory or file is
    absent. OCaml 5.4 does not expose [O_NOFOLLOW], so the implementation
    validates [lstat]/[fstat] identity before reading and revalidates the
    no-follow parent and leaf boundary after the read. Blocking Unix operations
    run in a system thread when the Eio filesystem is active. A simultaneous
    read and descriptor-close failure preserves both causes. *)
val load_owned_regular_file
  :  ownership_root:string
  -> string
  -> (string option, owned_regular_file_read_error) result

type owned_regular_file_snapshot =
  { device : int
  ; inode : int
  ; owner_uid : int
  ; permissions : int
  ; file_size : int
  ; modified_at : float
  ; changed_at : float
  }

val equal_owned_regular_file_snapshot
  :  owned_regular_file_snapshot
  -> owned_regular_file_snapshot
  -> bool

type owned_regular_file_contents =
  { content : string
  ; snapshot : owned_regular_file_snapshot
  }

val load_owned_regular_file_with_snapshot
  :  ?owner_uid:int
  -> ?single_link:bool
  -> ownership_root:string
  -> string
  -> (owned_regular_file_contents option, owned_regular_file_read_error) result
(** Whole-file owned read plus the exact descriptor snapshot validated before
    and after I/O. Consumers may cache a content digest against [snapshot] and
    reuse it only while a later owned read reports an equal snapshot.
    [owner_uid] additionally requires every parent and the descriptor to have
    that UID, and every parent to lack group/other write permission, inside
    the same before/open/after-read validation. All parent identities are
    retained for this mode. Without it, existing no-follow and
    immediate-parent identity checks are unchanged; ownership is not enforced.
    [single_link] defaults to false. When true, the observed leaf and actual
    descriptor must have exactly one hard link before and after I/O. This
    policy is independent of [owner_uid]. Only initial absence returns None;
    a lost or changed observed file remains an error, never fresh authority. *)

val observe_owned_regular_file
  :  owner_uid:int
  -> ownership_root:string
  -> string
  -> (owned_regular_file_snapshot option, owned_regular_file_read_error) result
(** Observe descriptor metadata without reading or allocating file contents.
    The required [owner_uid] enforces the same parent/leaf ownership and
    parent-permission checks as {!load_owned_regular_file_with_snapshot} with
    that UID. No-follow, before/after identity and descriptor-close checks,
    initial absence, and Eio/system-thread cancellation behavior are preserved.
    This is a point-in-time observation, not authority for a later read or
    write. Callers must still use their authoritative transaction protocol. *)

val load_owned_regular_file_with_snapshot_locked
  : ?owner_uid:int -> ?single_link:bool -> ownership_root:string -> string
  -> (owned_regular_file_contents option, owned_regular_file_read_error) result
(** Same policies, absence and errors as {!load_owned_regular_file_with_snapshot},
    with open/read/validation/close under the canonical data-path append mutex.
    Opens read-only and creates nothing. No cross-process read lock is added.
    Do not call inside a private-file update callback: that mutex is not
    reentrant. Use the updater's descriptor-bound observation instead.
    Cooperating path aliases share the canonical directory/leaf key; arbitrary
    external inode aliases are not a new guarantee. *)

module Owned_read_for_testing : sig
  val load_with_snapshot : ?single_link:bool -> parent_lstat:(string -> Unix.stats) -> owner_uid:int ->
    ownership_root:string -> string -> (owned_regular_file_contents option, owned_regular_file_read_error) result
  val observe : parent_lstat:(string -> Unix.stats) -> owner_uid:int ->
    ownership_root:string -> string -> (owned_regular_file_snapshot option, owned_regular_file_read_error) result
  val load_with_snapshot_locked : ?single_link:bool -> parent_lstat:(string -> Unix.stats) -> owner_uid:int ->
    ownership_root:string -> string -> (owned_regular_file_contents option, owned_regular_file_read_error) result
end

val sha256_owned_regular_file
  : ownership_root:string -> string -> (string option, owned_regular_file_read_error) result
(** Stream SHA-256 using a fixed-size buffer through one validated owned regular
    descriptor. The same parent-chain, identity and before/after snapshot checks
    as {!load_owned_regular_file_with_snapshot} apply; no file-size allocation. *)

type owned_regular_file_prefix =
  { content : string
  ; file_size : int
  ; modified_at : float
        (** From the same validated descriptor as [file_size], so a caller
            listing a directory can order by modification time without a
            second stat and without reading past [max_bytes]. *)
  ; truncated : bool
  }

val load_owned_regular_file_prefix
  :  ownership_root:string
  -> max_bytes:int
  -> string
  -> (owned_regular_file_prefix option, owned_regular_file_read_error) result
(** Bounded-prefix sibling of {!load_owned_regular_file}. It preserves the
    same no-follow parent-chain, descriptor identity, regular-file, and
    changed-during-read checks, but reads at most [max_bytes]. The existing
    whole-file API and its callers are unchanged. *)

type owned_regular_file_range =
  { content : string
  ; snapshot : owned_regular_file_snapshot
  }

val load_owned_regular_file_range
  :  ownership_root:string
  -> offset:int
  -> max_bytes:int
  -> string
  -> (owned_regular_file_range option, owned_regular_file_read_error) result
(** Bounded random-access sibling of {!load_owned_regular_file}. It preserves
    the same owned path and stable-descriptor checks while reading at most
    [max_bytes] from [offset]. The returned snapshot is the descriptor
    snapshot validated across that exact read. Negative bounds return a typed
    read error; an offset at or beyond EOF returns empty [content]. *)

(** A request-held root descriptor. Canonicalization is performed once and
    checked against the identity observed before it. The callback result is
    refused if the original root spelling or canonical directory changed.
    The callback and entry reads are blocking; run this entire scope on a
    system thread in Eio contexts. The handle is valid only in the callback. *)
type owned_inventory_root
val with_owned_inventory_root
  : string
  -> (owned_inventory_root -> ('a, owned_regular_file_read_error) result)
  -> ('a, owned_regular_file_read_error) result
val owned_inventory_root_path : owned_inventory_root -> string
val owned_inventory_root_stat : owned_inventory_root -> Unix.stats
(** The immutable descriptor observation captured when the held root opened.
    Valid only within its callback. This is not a fresh permission check or
    effect authority; the enclosing scope must return successfully before its
    observation is used outside the callback. *)

type owned_relative_path
(** An entry below a held root, named by its components from that root. The
    held root is canonical ([owned_inventory_root_path]), so an absolute path
    spelled from the requested root would not compare equal to it when an
    ancestor is a symbolic link (macOS [/var] is [/private/var]). *)

val owned_relative_path : string list -> (owned_relative_path, string) result
(** Refuses an empty list and a component that is empty, ["."], [".."] or
    contains a directory separator. *)

val owned_relative_path_to_string : owned_relative_path -> string

val owned_inventory_entry_kind
  : owned_inventory_root -> owned_relative_path
  -> (Unix.file_kind, owned_regular_file_read_error) result

val load_single_link_regular_file_beneath
  : root:string -> ?excluded_directory:owned_relative_path -> owned_relative_path
  -> (owned_regular_file_contents option, owned_regular_file_read_error) result
(** Read a regular file through held, no-follow directory and file descriptors
    below [root]. Every leaf must have exactly one hard link. When supplied,
    [excluded_directory] names a directory beneath the root whose descriptor
    identity no component of the requested path may match; an absent excluded
    directory is allowed. An invalid or unreadable excluded directory fails
    closed. Unlike owned mutation helpers, this read does not require files
    to belong to the process UID. [None] means the tree has no regular file of
    exactly that name: every component must equal, byte for byte, a name its
    held directory lists, so a spelling the file system would fold onto an
    entry (another case or Unicode form) is absent. A component before the
    last that names a regular file, a last component that names a directory,
    and an entry that vanished during the read are absent too. Other failures
    remain explicit, among them a symbolic link, a second hard link and a
    directory that cannot be listed. The snapshot is the one
    of the opened descriptor, which the file still had after the read. When
    the Eio filesystem is active in a fiber, the whole blocking scope runs in
    a system thread. *)

type owned_regular_file_reread =
  | Same_file  (** The file has the snapshot the caller holds. Nothing was read. *)
  | Read of owned_regular_file_contents
  (** The file has another snapshot. These are its bytes and that snapshot. *)

val reload_single_link_regular_file_beneath
  : root:string -> ?excluded_directory:owned_relative_path
  -> held:owned_regular_file_snapshot -> owned_relative_path
  -> (owned_regular_file_reread option, owned_regular_file_read_error) result
(** {!load_single_link_regular_file_beneath} for a caller that holds the bytes
    of an earlier read and the snapshot they were read under. Every check of
    the load runs: the root, each directory opened without following links,
    the excluded directory, the single hard link, and the identities again
    afterwards. Only the read of the bytes is skipped, when the opened file
    has the snapshot [held].

    A write that keeps the file's inode and size and leaves both its
    modification and change time as they were is not seen: the result is
    [Same_file] and the caller's bytes are the earlier ones. A file system
    gives such a write the times of the write before it only when both fall
    within one step of its file-time clock. *)

val with_owned_inventory_regular_file
  : owner_uid:int -> owned_inventory_root -> owned_relative_path
  -> (file:Unix.file_descr -> parent:Unix.file_descr -> stat:Unix.stats -> 'a)
  -> ('a, owned_regular_file_read_error) result
(** Existing regular file and its actual parent through the same no-follow
    chain. Descriptors are borrowed for blocking I/O only: do not close, retain
    or use them from another fiber. Fresh UID/permission, path/descriptor and
    single-link and file-snapshot checks finish before returning the callback's result. The
    callback may fsync those very descriptors; this scope does not itself make
    data durable. Run the complete enclosing root scope on a system thread. *)

type owned_reader
val open_owned_reader :
  sw:Eio.Switch.t -> parent:Eio.Fs.dir_ty Eio.Path.t -> leaf:string ->
  (owned_reader, owned_regular_file_read_error) result
(** Open an existing single-link controller-owned regular leaf using atomic
    no-follow, nonblocking openat. The canonical owned root is compared with
    the held parent capability before leaf access and after opening. A newly
    owned duplicate is registered with [sw] before cancellation can escape;
    this does not extend any borrowed inventory descriptor's lifetime. *)

val owned_reader_stat : owned_reader -> Eio.File.Stat.t
val owned_reader_pread : owned_reader -> offset:int64 -> length:int -> string
(** Positioned reads of the held descriptor. May return fewer bytes at EOF;
    I/O/closed-resource errors raise, as for Eio.File. [sw] must cover use. *)

val sync_owned_reader :
  parent:Eio.Fs.dir_ty Eio.Path.t -> leaf:string -> owned_reader ->
  (unit, owned_regular_file_read_error) result
(** Match the held reader with the canonical single-link owned regular file
    under the verified parent capability, fsync that exact file and its actual
    parent, then revalidate both attachments/snapshots. No creation, overwrite,
    repair or retry. The bounded entered sync is cancellation protected; the
    original cancellation is checked after cleanup. *)

module Owned_reader_for_testing : sig
  type sync_stage = Sync_file | Sync_parent
  val sync_owned_reader :
    before_sync:(sync_stage -> unit) ->
    parent:Eio.Fs.dir_ty Eio.Path.t -> leaf:string -> owned_reader ->
    (unit, owned_regular_file_read_error) result
  (** Fault hook on the real matched descriptor boundary, immediately before
      each fsync. It runs in the worker and must not perform Eio effects. *)
end

type owned_regular_file_range_digest =
  { content : string
  ; sha256 : string
  ; snapshot : owned_regular_file_snapshot
  }

(** Hash a regular file opened relative to the held root descriptor. *)
val owned_inventory_entry_digest
  : owned_inventory_root -> owned_relative_path
  -> (owned_regular_file_range_digest, owned_regular_file_read_error) result

val load_owned_regular_file_range_with_sha256
  :  ownership_root:string
  -> offset:int
  -> max_bytes:int
  -> string
  -> (owned_regular_file_range_digest option, owned_regular_file_read_error) result
(** {!load_owned_regular_file_range} and {!sha256_owned_regular_file} through
    one validated owned descriptor. The whole file streams through a
    fixed-size buffer into the SHA-256; the window of at most [max_bytes]
    bytes from [offset] is copied out on the way. So
    [content] is a slice of exactly the bytes [sha256] covers: a caller that
    checks [sha256] against a content address has checked [content] too, and
    no second open can observe a different file state. Memory is bounded by
    [max_bytes] and the buffer, not the file size. [snapshot] and the
    parent-chain, identity and changed-during-read checks are those of
    {!load_owned_regular_file_range}; bounds behave the same. *)

val owned_regular_file_read_error_to_string
  :  owned_regular_file_read_error
  -> string

(** Enumerate an owned directory through a descriptor rooted at the canonical
    [ownership_root]. Each relative component is opened with no-follow [openat];
    names come from that final descriptor, never from a second pathname lookup.
    [before_read] runs after the directory is bound, for deterministic consumers
    that exercise replacement races; [after_read] runs before final validation.
    Changed pathname identities are refused. With [owner_uid], every bound
    pathname and actual descriptor must have that UID and lack group/other write
    permission, including empty directories. Those checks repeat during final
    validation using fresh descriptor/path stats. Omitted [owner_uid] preserves
    the existing no-follow identity-only behavior.
    Errors contain no file contents; callers must redact host paths at public
    boundaries. Blocking operations use a system thread in Eio contexts. *)
val read_owned_directory
  : ?owner_uid:int
  -> ?inventory_root:owned_inventory_root
  -> ?before_read:(string -> unit)
  -> ?after_read:(string -> unit)
  -> ownership_root:string
  -> string
  -> (string list, owned_regular_file_read_error) result

val read_owned_directory_if_present
  : owner_uid:int
  -> ?inventory_root:owned_inventory_root
  -> ?before_read:(string -> unit)
  -> ?after_read:(string -> unit)
  -> ownership_root:string
  -> string
  -> (string list option, owned_regular_file_read_error) result
(** Owned optional descendant inventory. [None] is produced only when an
    initial descriptor-relative child open reports ENOENT and the already bound
    root/ancestors pass fresh identity, UID and permission validation. The root
    itself must be bound; missing/replaced root authority is always an error.
    A missing path or failure after the requested directory was bound, including
    enumeration/final-validation failure, remains an error. [Some []] is an
    existing empty directory. Uses the same no-follow descriptors and cleanup
    contract as {!read_owned_directory}, never a separate pathname preflight. *)

val with_owned_directory_inventory_if_present
  : owner_uid:int -> inventory_root:owned_inventory_root
  -> sync_directory:(Unix.file_descr -> unit)
  -> string -> (owned_inventory_root -> string list -> 'a)
  -> ('a option, owned_regular_file_read_error) result
(** The same optional no-follow directory binding, retaining the root and every
    ancestor descriptor throughout the callback and its entry reads. The nested
    root is borrowed and must not escape. Initial child absence returns [None]
    only after actual bound ancestors settle and pass fresh ownership checks.
    Listed-directory disappearance, callback/settlement failures and replaced
    ancestors are errors. The complete scope is blocking; callers supply their
    original process lease and run it on one system thread. *)

(** The names in a directory, sorted, without [.] and [..]. On an Eio fiber
    the directory is read on the system thread {!Systhread_host.run} picks,
    elsewhere on the calling thread. A directory that cannot be read raises
    [Sys_error]. *)
val read_dir : string -> string list

type cleanup_directory = Fs_compat_internal.Owned_tree_cleanup.directory =
  { path : string
  ; device : int
  ; inode : int
  ; owner_uid : int
  ; permissions : int
  }
module Retention_directory : module type of Fs_compat_internal.Retention_directory

module Systhread_host : module type of Fs_compat_internal.Systhread_host
(** Where the blocking calls of this library run their system threads. *)

val remove_owned_tree : cleanup_directory list -> (unit, string) result
(** Remove an execution-owned stopped writer's tree beneath its frozen,
    descriptor-bound parent chain. Never follows links. Missing target recovery
    still requires all retained parent identities. Partial/uncertain deletion
    remains an error. Blocking; caller supplies the ownership transaction. *)

(** Load entire file as string. *)
val load_file : string -> string

(** Like {!load_file}, with descriptor open/read/close protected by the same
    canonical data-path mutex as appenders. The text opener, captured length,
    [close_in_noerr] and I/O exceptions are unchanged. This follows symlinks
    and adds no ownership or file-kind policy. Inside Eio, dispatch precedes
    the blocking mutex even when no global filesystem is installed; pending
    cancellation is checked after cleanup. Coordination is by canonical path,
    including normalized ancestor aliases; distinct leaf-symlink or hardlink
    names for one inode do not share a mutex. *)
val load_file_locked : string -> string

(** [Unix.lstat] under that same mutex, so no append of this process is half
    done: a write gives a file its new times before its new length, and a
    plain [lstat] between the two reads like a same-length edit. Appends made
    by another process are not waited for. Dispatch and cancellation follow
    {!load_file_locked}; raises [Unix.Unix_error] as [lstat] does. *)
val lstat_between_appends : string -> Unix.stats

module Lstat_between_appends_for_testing : sig
  val with_before_lock : (string -> unit) -> (unit -> 'a) -> 'a
  (** Call the first argument with the path each time {!lstat_between_appends}
      is about to take the append mutex, on the caller. *)
end

(** Read binary physical lines to EOF under that same mutex, in reverse file
    order. The final unterminated line is included; no JSON parsing, blank-line
    filtering, history cap or missing-file default is applied. Uses
    [open_in_bin], [input_line] and [close_in_noerr], preserving their errors.
    Dispatch and cancellation follow {!load_file_locked}. *)
val load_lines_rev_locked : string -> string list

module Locked_read_for_testing : sig
  val load_file : before_read:(Unix.file_descr -> unit) -> string -> string
  val load_lines_rev :
    before_read:(Unix.file_descr -> unit) -> string -> string list
  val path_mutex_available : string -> bool
  (** Hooks run in the blocking reader after open (and after length capture
      for [load_file]); do not perform Eio effects or close the descriptor.
      The nonblocking probe uses the actual canonical append path mutex. *)
end

(** Load entire file as string, or [None] when the file is missing.
    A file that vanishes before it is opened is also absent. Other I/O
    failures, including denied or non-directory parents and a directory used
    as the file, raise [Sys_error].
    This preserves {!load_file}'s opened-descriptor read across a concurrent
    atomic replacement; the path need not keep naming that descriptor.
    Only an absent path at open is [None]. Open, read and close form one
    blocking job; cancellation is checked after that job has released its file. *)
val load_file_opt : string -> string option

module Optional_read_for_testing : sig
  val load_file_opt : before_read:(unit -> unit) -> string -> string option
  (** Run the synchronous hook after the opened file's length is captured,
      before reading its bytes. The hook runs in the same blocking job and
      must not perform Eio effects. *)
end

type regular_file_read_error =
  | Not_a_regular_file of Unix.file_kind
      (** The opened entry is a directory, a device, a FIFO or a socket. *)
  | Regular_file_unix_error of
      { error : Unix.error
      ; function_name : string
      ; argument : string
      }
      (** A Unix operation failed with its original errno and syscall context. *)
  | Regular_file_unreadable of string
      (** The channel reported an I/O diagnostic. *)

val regular_file_read_error_to_string : regular_file_read_error -> string

(** Load an entire regular file, or [Ok None] when the path is absent at
    open. The open does not wait: a FIFO without a writer is
    [Error (Not_a_regular_file S_FIFO)], not a blocked caller. The kind is
    read from the opened descriptor, so the entry cannot change between the
    check and the read. A link to a regular file is followed; a dangling link
    is [Ok None], like any path that does not resolve. Open, read and close
    form one blocking job, as in {!load_file_opt}. *)
val load_regular_file_opt :
  string -> (string option, regular_file_read_error) result

(** Read through a regular file with [use], for a reader that wants the
    descriptor: a tail reader, which walks back from the end. [Ok None] when
    the path is absent at open, and the same errors as
    {!load_regular_file_opt}; the two share one open. The descriptor is back
    in blocking mode. [use] must not close it: it is closed afterwards, also
    when [use] raises, and what [use] raises is re-raised. Open, [use] and
    close are one blocking job, as in {!load_file_opt}. *)
val with_regular_file_opt :
  string -> (Unix.file_descr -> 'a) -> ('a option, regular_file_read_error) result

(** Save string to file (overwrite). A write, flush or close error is raised
    as [Sys_error], on the Eio branch and the inline branch alike: both run
    one writer. *)
val save_file : string -> string -> unit

(** The descriptor-level writer behind {!save_file} and every atomic writer:
    writes the string through the open descriptor, flushes, closes, and raises
    the first write, flush or close error. The descriptor is closed whether or
    not it raises. A caller that holds the descriptor gets the same error
    reporting as {!save_file}; nothing is swallowed. *)
val write_all_and_close : Unix.file_descr -> string -> unit

(** Write content to path via temp file + rename.
    Returns [Error msg] on I/O failure instead of raising. *)
val save_file_atomic : string -> string -> (unit, string) Result.t

(** Sync an existing file and its parent without rewriting. Caller holds the
    store lock; errors preserve contents and cancellation propagates. *)
val sync_file_and_parent_strict : string -> (unit, string) Result.t

(** {!save_file_atomic} without any fsync: temp file, then rename. After a
    power loss the renamed file can be empty or partial, so only a file the
    caller rebuilds on its next pass may be written this way. *)
val save_file_atomic_rename_only : string -> string -> (unit, string) Result.t

type atomic_replace_failure_stage =
  Atomic_replace.atomic_replace_failure_stage =
  | Before_rename
  | After_rename

type atomic_replace_failure =
  Atomic_replace.atomic_replace_failure =
  { path : string
  ; stage : atomic_replace_failure_stage
  ; exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

val atomic_replace_failure_to_string : atomic_replace_failure -> string

val save_file_atomic_staged : string -> string -> (unit, atomic_replace_failure) result
(** Uses the same file sync and best-effort parent sync as {!save_file_atomic}.
    The caller can inspect the original exception and its backtrace before
    converting an ordinary failure to a message. *)

val create_file_atomic_staged : string -> string -> (unit, atomic_replace_failure) result
(** Sync the staged file, publish only to a free name with {!rename_noreplace},
    then sync the parent. An existing entry gives [Before_rename] with
    [Unix.EEXIST]. An [After_rename] error leaves the published file in place. *)

val save_file_atomic_rename_only_staged
  :  string
  -> string
  -> (unit, atomic_replace_failure) Result.t
(** Rename-only replacement retaining the shared writer's exception/backtrace.
    Uses canonical temporary names without fsync. Only for files rebuilt from
    the caller's source on a later pass. Cancellation propagates after cleanup.
    Inside an existing host worker this runs inline. *)

val save_file_atomic_strict_staged
  :  string
  -> string
  -> (unit, atomic_replace_failure) Result.t
(** Strict replacement retaining whether a failure preceded or followed the
    target rename. Payload and parent-directory [Unix.fsync] must both return
    successfully. This supports process-restart recovery, not hardware or
    power-loss persistence, and does not use Darwin [F_FULLFSYNC]. Transaction
    owners must converge any dependent in-memory publication before
    propagating an [After_rename] failure. Cancellation is re-raised with its
    original exception and backtrace after staging cleanup. A target already
    published by rename remains in place. *)

val write_file_atomic_strict_staged_blocking
  : string
  -> write:(out_channel -> unit)
  -> (unit, atomic_replace_failure) Result.t
(** Strict streaming replacement on the calling worker, without a thread hop.
    Only use in an existing blocking job. The callback and syncs obey the
    same staged publication contract as {!write_file_atomic_strict_staged}. *)

val write_file_atomic_strict_staged
  :  string
  -> write:(out_channel -> unit)
  -> (unit, atomic_replace_failure) Result.t
(** Streaming sibling of {!save_file_atomic_strict_staged}. [write] receives a
    binary channel and runs synchronously inside the blocking replacement job
    (a system thread when called from Eio). It must not perform Eio effects,
    close the channel, or retain it. The channel is closed before payload sync
    and rename. Ordinary callback failures preserve the original exception
    and backtrace in a [Before_rename] failure. Cancellation is re-raised with
    its original exception and backtrace after staging cleanup. *)

(** Atomic replacement whose payload and parent-directory fsyncs are mandatory. *)
val save_file_atomic_strict : string -> string -> (unit, string) Result.t

module Atomic_replace_for_testing : sig
  val save_file_atomic_strict_staged
    :  ?sync_file:(string -> unit)
    -> sync_parent:(string -> unit)
    -> string
    -> string
    -> (unit, atomic_replace_failure) Result.t

  val write_file_atomic_strict_staged
    :  ?sync_file:(string -> unit)
    -> sync_parent:(string -> unit)
    -> string
    -> write:(out_channel -> unit)
    -> (unit, atomic_replace_failure) Result.t
end

(** [open_atomic_temp_file ~temp_dir ()] creates and opens a fresh
    temp file in [temp_dir] using the canonical [.atomic_*.tmp]
    filename shape. The caller owns the returned channel and file. *)
val open_atomic_temp_file : temp_dir:string -> unit -> string * out_channel

(** [true] exactly for one non-empty lexical child component. This is the
    shared path-effect and mutation-lease validation boundary. *)
val is_capability_leaf : string -> bool

type capability_append_operation_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

type capability_append_failure =
  | Capability_append_posix_descriptor_unavailable
  | Capability_append_mutation_contended
  | Capability_append_operation_failed of capability_append_operation_failure

type capability_append_target_binding =
  | Capability_append_target_not_checked
  | Capability_append_target_verified
  | Capability_append_target_changed
  | Capability_append_target_check_failed of capability_append_operation_failure

type capability_append_outcome =
  { requested_bytes : int
  ; bytes_written : int
  ; write_failure : capability_append_failure option
  ; sync_failure : capability_append_operation_failure option
  ; target_binding : capability_append_target_binding
  }

val capability_append_failure_to_string : capability_append_failure -> string

type capability_append_open_error =
  | Capability_append_open_invalid_leaf of string
  | Capability_append_open_missing
  | Capability_append_open_failed of capability_append_operation_failure

type capability_append_file

val capability_append_open_error_to_string : capability_append_open_error -> string

(** Open an opaque append capability. The resource is always opened by this
    module with kernel append semantics; callers cannot construct a capability
    from an arbitrary file resource. Its lifetime belongs to [sw]. *)
val open_capability_append_file
  :  sw:Eio.Switch.t
  -> parent:Eio.Fs.dir_ty Eio.Path.t
  -> leaf:string
  -> (capability_append_file, capability_append_open_error) result

val capability_append_file_stat : capability_append_file -> Eio.File.Stat.t

(** Append through an opaque append capability without destructive rollback.
    Cooperative same-process mutations of the same opened target identity use
    one shared non-blocking lease without lexical-name normalization. An active
    absent-target publication under the same parent also excludes the append,
    covering the transition from an absent name to a visible inode. The
    leaf-to-open-file identity is checked before and after the write, so an
    external rename is reported rather than misclassified as a visible append.
    External processes are an observation boundary, not an exclusion
    guarantee. Partial bytes and their fsync result remain explicit. The caller
    owns the next cancellation checkpoint. *)
val append_capability_observed
  :  capability_append_file
  -> string
  -> capability_append_outcome

type capability_append_io_for_testing =
  { write_substring : Unix.file_descr -> string -> int -> int -> int
  ; fsync : Unix.file_descr -> unit
  }

module Capability_append_for_testing : sig
  val append_capability_observed
    :  after_write:(unit -> unit)
    -> capability_append_file
    -> string
    -> capability_append_outcome

  val append_fd_observed
    :  io:capability_append_io_for_testing
    -> fd:Unix.file_descr
    -> string
    -> capability_append_outcome
end

type capability_publication_target = Atomic_write.capability_publication_target
type capability_publication_target_error = Atomic_write.capability_publication_target_error

type directory_file = Atomic_write.directory_file =
  { leaf : string
  ; content : string
  ; permissions : int
  }

type directory_payload = Atomic_write.directory_payload

type directory_payload_error = Atomic_write.directory_payload_error =
  | Invalid_directory_leaf of string
  | Duplicate_directory_leaf of string
  | Invalid_directory_file_permissions of { leaf : string; permissions : int }

(** Pure capture of unique flat file leaves, exact bytes and validated modes.
    Empty payloads are valid. Traversal, separators and NUL bytes are refused. *)
val directory_payload
  : directory_file list -> (directory_payload, directory_payload_error) result

val directory_payload_error_to_string : directory_payload_error -> string

module Publication_recovery : sig
  val directory_leaf : string
  (** The directory {!open_registry} keeps below its registry root. *)

  type registry = Fs_compat_internal.Publication_recovery_access.registry
  type t = Fs_compat_internal.Publication_recovery_access.t
  type owner = Fs_compat_internal.Publication_recovery_access.owner
  type registry_error =
    Fs_compat_internal.Publication_recovery_access.registry_error
  type lane_open_error =
    Fs_compat_internal.Publication_recovery_access.lane_open_error
  type lane_release_failure =
    Fs_compat_internal.Publication_recovery_access.lane_release_failure

  type lane_open_error_category =
    | Invalid_owner_category
    | Reconciliation_blocked_category
    | Store_failed_category

  type owner_discovery_row =
    | Discovered_owner of owner
    | Invalid_owner_name of string

  type discovery_failure

  type discovery_error =
    | Registry_discovery_in_progress
    | Registry_discovery_terminal of discovery_failure

  type discovery_health_phase =
    | Health_discovery_required
    | Health_discovery_running
    | Health_discovery_failed
    | Health_discovery_complete

  type owner_health_counts =
    { inspection_pending : int
    ; inspection_running : int
    ; reconciliation_pending : int
    ; reconciliation_running : int
    ; ready_without_obligation : int
    ; ready : int
    ; blocked : int
    }

  type health_snapshot =
    { discovery_phase : discovery_health_phase
    ; discovery_row_count : int
    ; discovered_owner_count : int
    ; invalid_owner_name_count : int
    ; retryable_lane_failure_count : int
    ; owners : owner_health_counts
    }

  type 'a lane_outcome =
    | Lane_released of 'a
    | Lane_release_failed of
        { value : 'a
        ; release_failure : lane_release_failure
        }

  val open_registry
    :  sw:Eio.Switch.t
    -> fs:Eio.Fs.dir_ty Eio.Path.t
    -> registry_root:Eio.Fs.dir_ty Eio.Path.t
    -> (registry, registry_error) result

  (** An independent registry below a durable private namespace. An observed
      symlink is rejected and the opened directory identity is checked. *)
  val open_namespaced_registry
    :  sw:Eio.Switch.t
    -> fs:Eio.Fs.dir_ty Eio.Path.t
    -> registry_root:Eio.Fs.dir_ty Eio.Path.t
    -> namespace:string
    -> (registry, registry_error) result

  val discover_owners
    :  registry
    -> (owner_discovery_row list, discovery_error) result

  val health_snapshot : registry -> health_snapshot
  val owner_to_string : owner -> string
  val owner_discovery_row_to_string : owner_discovery_row -> string
  val registry_error_to_string : registry_error -> string
  val discovery_failure_to_string : discovery_failure -> string
  val discovery_error_to_string : discovery_error -> string

  val with_lane
    :  registry:registry
    -> owner:string
    -> (t -> 'a)
    -> ('a lane_outcome, lane_open_error) result

  val lane_open_error_to_string : lane_open_error -> string
  val lane_release_failure_to_string : lane_release_failure -> string
  val lane_open_error_category : lane_open_error -> lane_open_error_category

  (** Path-free operational diagnostics for errors exposed outside the host. *)
  val safe_registry_error : registry_error -> string
  val safe_lane_open_error : lane_open_error -> string
  val safe_lane_release_failure : lane_release_failure -> string
end

(** Build the immutable recovery locator projection used by replacement and
    exclusive staged publication. *)
val capability_publication_target
  :  allowed_root_path:string
  -> allowed_root_device:int64
  -> allowed_root_inode:int64
  -> parent_components:string list
  -> target_leaf:string
  -> permissions:int
  -> (capability_publication_target, capability_publication_target_error) result

val capability_publication_target_error_to_string
  :  capability_publication_target_error
  -> string

type capability_write_operation = Atomic_write.capability_write_operation =
  | Atomic_replace_operation
  | Create_exclusive_operation

type capability_write_stage = Atomic_write.capability_write_stage =
  | Acquire_mutation_lease
  | Acquire_publication_lease
  | Inspect_target_entry
  | Verify_target_binding
  | Prepare_recovery_obligation
  | Create_staging_directory
  | Inspect_staging_directory
  | Acquire_staging_directory
  | Apply_staging_directory_permissions
  | Verify_staging_directory_identity
  | Preserve_unbound_recovery_obligation
  | Bind_recovery_obligation
  | Create_staging_entry
  | Inspect_open_resource
  | Write_payload
  | Apply_permissions
  | Sync_payload
  | Close_payload
  | Verify_entry_identity
  | Publish_replace
  | Publish_exclusive
  | Sync_staging_directory
  | Sync_parent
  | Remove_staging_directory
  | Close_staging_directory
  | Discharge_bound_recovery_obligation
  | Cleanup_close
  | Cleanup_verify_identity
  | Cleanup_unlink
  | Cleanup_sync_staging_directory
  | Cleanup_verify_staging_directory_identity
  | Cleanup_remove_staging_directory
  | Cleanup_close_staging_directory
  | Cleanup_sync_parent

type capability_write_target_effect = Atomic_write.capability_write_target_effect =
  | Target_unchanged
  | Target_created
  | Target_replaced
  | Target_state_unknown

type capability_write_operation_failure =
  Atomic_write.capability_write_operation_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

type capability_write_payload_failure =
  Atomic_write.capability_write_payload_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  ; bytes_written : int
  }

type capability_write_cause = Atomic_write.capability_write_cause =
  | Invalid_recovery_target of capability_publication_target_error
  | Mutation_contended
  | Target_already_exists
  | Posix_descriptor_unavailable
  | Unexpected_resource_kind of Eio.File.Stat.kind
  | Resource_identity_unavailable
  | Resource_identity_changed
  | Payload_write_failed of capability_write_payload_failure
  | Operation_failed of capability_write_operation_failure

type capability_write_failure = Atomic_write.capability_write_failure =
  { stage : capability_write_stage
  ; cause : capability_write_cause
  }

type capability_recovery_phase = Atomic_write.capability_recovery_phase =
  | Recovery_prepare
  | Recovery_preserve_unbound
  | Recovery_bind
  | Recovery_discharge_prepared
  | Recovery_discharge_bound

type capability_recovery_removal_transition =
  Atomic_write.capability_recovery_removal_transition =
  | Recovery_discharge_active
  | Recovery_discharge_owned
  | Recovery_active_to_owned
  | Recovery_active_to_forensic
  | Recovery_owned_to_forensic

type capability_recovery_effect = Atomic_write.capability_recovery_effect =
  | Recovery_no_record_change
  | Recovery_layout_may_be_incomplete
  | Recovery_layout_ready
  | Recovery_active_record_state_unknown
  | Recovery_active_record_durable
  | Recovery_active_record_discharged
  | Recovery_owned_record_state_unknown_with_active
  | Recovery_owned_record_durable_with_active
  | Recovery_owned_record_durable
  | Recovery_owned_record_discharged
  | Recovery_forensic_record_state_unknown_with_source
  | Recovery_forensic_record_durable_with_source
  | Recovery_forensic_record_durable
  | Recovery_source_removal_durability_unknown of
      capability_recovery_removal_transition

type capability_recovery_failure = Atomic_write.capability_recovery_failure

val capability_recovery_phase_to_string : capability_recovery_phase -> string
val capability_recovery_effect_to_string : capability_recovery_effect -> string

val capability_recovery_failure_phase
  :  capability_recovery_failure
  -> capability_recovery_phase

val capability_recovery_failure_effect
  :  capability_recovery_failure
  -> capability_recovery_effect

val capability_recovery_failure_to_string
  :  capability_recovery_failure
  -> string

type capability_recovery_access_failure =
  Atomic_write.capability_recovery_access_failure =
  | Recovery_access_not_available

type capability_write_primary_failure =
  Atomic_write.capability_write_primary_failure =
  | Write_primary_failure of capability_write_failure
  | Recovery_primary_failure of capability_recovery_failure
  | Recovery_access_primary_failure of capability_recovery_access_failure

type capability_write_cleanup_failure =
  Atomic_write.capability_write_cleanup_failure =
  | Write_cleanup_failure of capability_write_failure
  | Recovery_cleanup_failure of capability_recovery_failure

type capability_write_error = Atomic_write.capability_write_error =
  { operation : capability_write_operation
  ; target_effect : capability_write_target_effect
  ; primary_failure : capability_write_primary_failure
  ; cleanup_failures : capability_write_cleanup_failure list
  }

type capability_directory_sync_error = Atomic_write.capability_directory_sync_error =
  { failure : capability_write_failure
  ; cleanup_failures : capability_write_failure list
  }

type capability_write_cancellation = Atomic_write.capability_write_cancellation =
  { operation : capability_write_operation
  ; target_effect : capability_write_target_effect
  ; interrupted_primary_failure : capability_write_primary_failure option
  ; interrupted_recovery : capability_recovery_failure option
  ; cleanup_failures : capability_write_cleanup_failure list
  }

exception Capability_write_cancelled of exn * capability_write_cancellation

(** Durable replacement below an already-open target-parent capability.
    Recovery access and the immutable target projection are mandatory. *)
val replace_capability_file
  :  recovery:Publication_recovery.t
  -> parent:Eio.Fs.dir_ty Eio.Path.t
  -> target:capability_publication_target
  -> string
  -> (unit, capability_write_error) result

(** Durable staged creation with descriptor-relative no-replace publication.
    Existing targets are never overwritten or removed by failure cleanup. *)
val create_capability_file_exclusive
  :  recovery:Publication_recovery.t
  -> parent:Eio.Fs.dir_ty Eio.Path.t
  -> target:capability_publication_target
  -> string
  -> (unit, capability_write_error) result

(** Durable exclusive directory publication. The canonical journal stage is the
    directory payload itself; file publication keeps its nested [stage/payload].
    A sealed directory is renamed within the same parent, preserving its final
    mode from first public visibility without changing the recovery record
    format (which identifies the exact stage and target). Every captured file
    and the payload directory are synced before the descriptor-relative
    no-replace rename.
    Cleanup only removes exact owned entries; sealed directory permissions are
    restored through a held descriptor. Unknown or replaced entries are retained.
    Published targets are never removed. [Target_created] after an error means
    rename completed, not that subsequent parent sync and recovery discharge did.
    Cancellation preserves the existing file-publication evidence contract. *)
val create_capability_directory_exclusive
  :  recovery:Publication_recovery.t
  -> parent:Eio.Fs.dir_ty Eio.Path.t
  -> target:capability_publication_target
  -> directory_payload
  -> (unit, capability_write_error) result

val capability_write_error_to_string : capability_write_error -> string

type create_file_failure =
  | Target_rejected of capability_publication_target_error
  | Registry_failed of Publication_recovery.registry_error
  | Lane_failed of Publication_recovery.lane_open_error
  | Publication_failed of capability_write_error
  | Lane_release_failed of {
      value : (unit, capability_write_error) result;
      release_failure : Publication_recovery.lane_release_failure;
    }

type create_file_error =
  | Create_failed of create_file_failure
  | Boundary_failed of {
      observed : (unit, create_file_failure) result option;
      failure : Eio.Exn.with_bt;
    }

val create_file_error_target_effect
  : create_file_error -> capability_write_target_effect option
(** [None] means no target-effect evidence was received. Preparation errors do
    not establish the destination's state. Original publication results remain
    available through lane-release and subsequent path-boundary failures. *)

val create_file_error_to_string : create_file_error -> string

type create_file_cancellation
val create_file_cancellation : exn -> create_file_cancellation option
(** Structural cancellation evidence retaining the original exception, including
    nested publication/recovery/cleanup failures. This does not consume it. *)

val create_file_cancellation_effect
  : create_file_cancellation -> capability_write_target_effect option
(** [None] is unobserved, never proof of an unchanged destination. *)

val create_file_cancellation_to_string : create_file_cancellation -> string

(** Path boundary for standalone file exports. The existing destination parent
    owns the durable [fs-publication-recovery] registry. [owner] is a stable
    caller identity reused on restart; recovery precedes publication. This uses
    the same mandatory recovery access and staged exclusive writer as capability
    callers. Recovery records are retained on uncertain outcomes, and cancellation
    propagates with the original backtrace. A returned write or lane-release
    failure is preserved even if later path cleanup fails. The destination
    parent is not created by this function. *)
val create_file_exclusive
  : fs:Eio.Fs.dir_ty Eio.Path.t
  -> owner:string
  -> path:string
  -> permissions:int
  -> string
  -> (unit, create_file_error) result

val capability_write_operation_to_string : capability_write_operation -> string
val capability_write_stage_to_string : capability_write_stage -> string

val capability_write_target_effect_to_string
  :  capability_write_target_effect
  -> string

val capability_write_cause_to_string : capability_write_cause -> string
val capability_write_failure_to_string : capability_write_failure -> string

val sync_directory_capability
  :  _ Eio.Path.t
  -> (unit, capability_directory_sync_error) result

(** [true] iff [name] matches canonical unpublished staging patterns
    ([.atomic_*.tmp] and [.private_jsonl_*.stage]) produced by this module.
    Exposed for tests and recovery sweeps. *)
val is_atomic_orphan_name : string -> bool

(** Recognize unpublished staging files, pre-lock basenames and capability
    publication directories, including ASCII case aliases of the latter.
    Use for read-only directory scanners and blob scope classification.
    Orphan cleanup uses {!is_atomic_orphan_name}. *)
val is_unpublished_write_name : string -> bool

(** Acquire a non-blocking exclusive stage [flock] on [fd]. Test-only. *)
val try_lock_stage_fd_for_testing : Unix.file_descr -> bool

type atomic_orphan_cleanup_operation =
  | Inspect_cleanup_root
  | Read_cleanup_directory
  | Inspect_orphan
  | Create_recovery_directory
  | Sync_recovery_parent
  | Link_preserved_orphan
  | Verify_preserved_orphan
  | Sync_preserved_orphan
  | Sync_recovery_directory
  | Delete_empty_orphan
  | Delete_preserved_source
  | Sync_source_directory
  | Close_cleanup_descriptor

type atomic_orphan_cleanup_cause =
  | Unix_failure of Unix.error * string * string
  | Sys_failure of string
  | Unexpected_file_kind of Unix.file_kind
  | Outside_ownership_root of { ownership_root : string }
  | Identity_changed
  | Other_failure of exn

type atomic_orphan_cleanup_failure =
  { operation : atomic_orphan_cleanup_operation
  ; path : string
  ; cause : atomic_orphan_cleanup_cause
  }

type atomic_orphan_cleanup_report =
  { inspected : int
  ; deleted : int
  ; preserved : int
  ; failures : atomic_orphan_cleanup_failure list
  }

val atomic_orphan_cleanup_failure_to_string
  :  atomic_orphan_cleanup_failure
  -> string

(** No-follow orphan cleanup, bounded by the named staging inventory: it
    scans exactly [base_path]. Every failed mutation or unexpected
    orphan-shaped entry is returned in the typed report. The caller must own
    stable directory identities and quiesce the matching temp namespace.
    Portable [Unix] operations validate inode identity before mutation but
    cannot make replacement of intermediate path components atomic. *)
val cleanup_atomic_orphans
  :  ?unlink_private_jsonl_stages:bool
  -> ?recovery_parent:string
  -> ?recovery_ownership_root:string
  -> ownership_root:string
  -> base_path:string
  -> unit
  -> atomic_orphan_cleanup_report

(** An append could not examine, open, read or write the file.
    [errno] is absent when the writer returned without making progress.
    [detail] retains the path and any partial-write rollback outcome. *)
type append_io_error =
  { errno : Unix.error option
  ; detail : string
  }

exception Append_io_error of append_io_error

(** Append whole lines to file. [lines] contains one or more complete
    lines, each ending in a newline. If an earlier writer left unfinished
    bytes, a newline is written first so the new lines can be read whole.
    The last byte of a regular file is checked on every call. If the byte
    cannot be read and the file is still nonempty, the leading newline
    can leave an empty line. A FIFO or another stream receives [lines]
    as supplied.

    A partial failed write is removed when the file is exactly as long
    as this call alone would have left it. The error reports whether
    any bytes remain. See [Fd_append_whole] for concurrent writers using
    another descriptor. A regular file must be readable and writable.
    @raise Append_io_error when the path cannot be examined, opened,
    read or written. The detail starts with the canonical path. *)
val append_lines : string -> string -> unit

(** Check if path exists (follows symlinks via [Eio.Path.stat] when Eio fs
    is installed, falling back to [Stdlib.Sys.file_exists]). *)
val file_exists : string -> bool

(** Single-stat directory check. Follows symbolic links like
    [Stdlib.Sys.is_directory] and returns [false] when missing, not a
    directory, or unreadable ([Sys_error] / [Eio.Io]). Unlike {!path_kind} and
    {!exact_path_kind}, non-missing I/O errors are folded into [false]. *)
val is_directory : string -> bool

(** Single-stat existing non-directory check. Follows symbolic links and
    returns [true] iff [path] exists and is not a directory, folding missing
    or unreadable ([Sys_error] / [Eio.Io]) paths into [false]. Unlike
    {!path_kind} and {!exact_path_kind}, non-missing I/O errors are folded into
    [false]. *)
val is_file : string -> bool

(** Return file size or None *)
val file_size : string -> int option

(** Rename file. *)
val rename : string -> string -> unit

val exchange_paths : string -> string -> unit
(** Atomically exchange two existing paths on the same filesystem. Uses
    RENAME_EXCHANGE on Linux and RENAME_SWAP on macOS. Raises [Unix_error]
    without changing either path if unsupported; never falls back to two
    renames. The caller owns path validation and post-publication sync. *)

val rename_noreplace : string -> string -> unit
(** Publish [src] at [dst] only if [dst] does not exist, including an empty
    directory or dangling symlink. Unsupported filesystems raise Unix_error. *)

val clone_file : string -> string -> unit
(** Create [dst] as a copy-on-write clone of the regular file [src] with
    macOS fclonefileat(2). Raises [Unix_error] without creating [dst] when
    [dst] exists (even as a dangling symlink), when [src] is a symlink
    ([ELOOP]) or not a regular file ([EINVAL]), when the filesystem cannot
    clone, and on other platforms ([ENOSYS]); it never falls back to copying
    data, as [cp -c] does. Blocking: a caller on an Eio domain runs it off
    the scheduler. *)

(** [rename_if_exists ~src ~dst] renames [src] to [dst], returning [true]
    on success and [false] if [src] did not exist. Other I/O errors
    propagate as [Sys_error] (Eio.Io is normalized internally, matching
    {!rename}). Both runtime paths recognize the missing-source case
    via typed catches ([Eio.Fs.Not_found] / verified [Sys.file_exists])
    rather than substring matching on the libc message. *)
val rename_if_exists : src:string -> dst:string -> bool

val unlink_if_exists : string -> bool
(** Remove a single file or symlink without following it. Returns [false]
    only for a missing path, [true] after removal. Directories are refused;
    other I/O failures propagate as [Sys_error]. *)

(** Remove a file, symlink, or directory tree without invoking a shell.
    Missing paths are ignored. Symlinks are unlinked, not followed. *)
val remove_tree : string -> unit

(** [subdirectory_names dir] names the entries of [dir] that are directories,
    following symbolic links, in [String.compare] order. A missing [dir], or
    one that is not a directory, has none. An entry that disappears while it
    is read, or a symbolic link whose target is missing, is not a directory.
    Other failures raise: [Unix.Unix_error] from a stat, [Sys_error] from
    reading [dir]. *)
val subdirectory_names : string -> string list

(** Get realpath. *)
val realpath : string -> string

(** [realpath] with a fallback for paths that do not (fully) exist on
    disk: walks up the directory tree until an ancestor resolves, then
    reconstructs the remaining suffix onto the resolved ancestor.  This
    canonicalizes symlinked spellings (e.g. [/tmp] vs [/private/tmp] on
    macOS) even when the leaf directories have not been created yet, so
    two spellings of the same location compare equal.  Total: a path
    with no resolvable ancestor is returned reconstructed as-is. *)
val realpath_lenient : string -> string

(** Whether two spellings name one place: they are the same text, or the same
    after {!realpath_lenient}. The same text is answered without a look at the
    disk, so a caller that asks on every event and almost always holds one
    spelling pays nothing. Two relative spellings are read from the same
    working directory. *)
val same_path : string -> string -> bool

(** Create directory recursively. *)
val mkdir_p : string -> unit

(** Load JSONL file as list of JSON values.
    Malformed lines are logged and dropped. *)
val load_jsonl : string -> Yojson.Safe.t list

(** Load JSONL file, returning parsed values and count of malformed lines.
    Logs each malformed line with the provided source label. Use when the caller needs
    to surface degraded state (e.g. dashboard malformed_lines field). *)
val load_jsonl_diagnostics : string -> Yojson.Safe.t list * int

(** Parse pre-read string lines as JSONL, returning parsed values and
    malformed count.  [source] is used in log messages.
    Use when lines come from tail-readers or non-file sources. *)
val number_jsonl_lines : string list -> (int * string) list
(** The non-blank rows, trimmed, each with the 1-based number the malformed
    warning would print for it. Blank rows are dropped and take no number, so
    the number is the printed JSONL row an operator sees in [cat -n]. *)

val parse_jsonl_line : source:string -> line_no:int -> string -> Yojson.Safe.t option
(** Parse one trimmed row. A malformed row warns on stderr, naming [source]
    and [line_no], and returns [None] - the same warning {!parse_jsonl_lines}
    prints. Use it with {!number_jsonl_lines} to walk rows without parsing the
    ones the walk never reaches. *)

val parse_jsonl_lines : source:string -> string list -> Yojson.Safe.t list * int

(** Stream JSONL line-by-line via [Eio.Buf_read.lines] when the global
    fs is registered, falling back to a raw-line iterator over the
    Stdlib channel otherwise (both branches share the same [line_no]
    counting).  [line_no] is the 1-based index of {b non-blank}
    JSONL rows — blank lines are skipped, malformed lines emit a
    stderr warning and are skipped but {i still consume} the index
    so the counter tracks the printed JSONL row number rather than
    the count of successfully parsed values.  Use when the file may
    be too large to materialize as a list, e.g. audit/metrics JSONL
    on HTTP hot paths.

    Returns [init] when [path] is missing (consistent with
    {!load_jsonl}); raises [Sys_error] on read failures of an
    existing file. *)
val fold_jsonl_lines
  :  init:'acc
  -> f:('acc -> line_no:int -> Yojson.Safe.t -> 'acc)
  -> string
  -> 'acc

(** [read_slice ~path ~from ~len] returns the byte slice
    [[from, from+len)] of the file, clamped to its current size.
    Missing file or empty clamped range returns [""]. Callers bound
    [len], so one call never scales with file size. *)
val read_slice : path:string -> from:int -> len:int -> string

(** [fold_appended_lines ~path ~from ~init ~f] folds [f] over the raw
    non-blank, newline-terminated lines whose bytes start at offset
    [from], returning [(acc, boundary)] where [boundary] is the offset
    just past the last ['\n'] consumed.

    Contract for incremental readers over append-only JSONL stores:
    cache [(boundary, acc)] per path and pass the cached [boundary] as
    [from] on the next call — only the appended delta is re-read.
    Bytes after the last ['\n'] (a partially flushed line) are neither
    folded nor included in [boundary], so they are re-read once the
    writer completes the line. A [from] outside [0, file_size] (file
    truncated or rotated) restarts the scan from byte 0. Returns
    [(init, 0)] when [path] does not exist. Lines are raw strings;
    callers parse (and decide how to surface malformed rows). *)
val fold_appended_lines
  :  path:string
  -> from:int
  -> init:'acc
  -> f:('acc -> string -> 'acc)
  -> 'acc * int

(** Whether the two observations can describe the same append-only file. *)
val jsonl_append_only_successor : Unix.stats -> Unix.stats -> bool

(** Whether the later look at this path is [prior] with rows appended. A new
    time on an unchanged length is either an edit in place or an append caught
    before its length was published. Only then is the file inspected again with
    {!lstat_between_appends}: the append has its length by that time and the
    edit still does not. The caller must not hold the append mutex. Raises
    [Unix.Unix_error] when that second inspection fails. *)
val jsonl_appended_since : string -> prior:Unix.stats -> Unix.stats -> bool

type 'a appended_read =
  | Append_missing
  | Append_changed
  | Append_read of
      { stats : Unix.stats
      ; from : int
      ; boundary : int
      ; value : 'a
      }

(** Like [fold_appended_lines], with the opened file's stats and effective
    start offset. [Append_changed] means a later chunk observed a
    replacement, shrink, same-size mutation, or early EOF.
    Callbacks can already have run before a change is observed. *)
val fold_appended_lines_observed
  :  path:string
  -> from:int
  -> init:'acc
  -> f:('acc -> string -> 'acc)
  -> 'acc appended_read

(** Count non-blank, newline-terminated lines up to the size of one opened
    descriptor. Used when a bounded scan is invalidated by file replacement.
    Returns the count and last complete line's byte boundary. Holds the
    append mutex for the scan. A missing file returns [(0, 0)]. *)
val count_complete_lines_snapshot : string -> int * int

module Private_jsonl_slice : sig
  type t =
    { bytes : string
    ; end_offset : int
    }

  type error =
    | Negative_offset of int
    | Missing_file_after_offset of int
    | Offset_beyond_end of
        { offset : int
        ; end_offset : int
        }
    | Offset_not_at_row_boundary of int
    | Incomplete_tail of int
    | Non_regular_file of Unix.file_kind
    | Io_failed of exn

  val error_to_string : error -> string
end

type durable_append_operation =
  | Incomplete_tail_read
  | Incomplete_tail_truncate
  | Incomplete_tail_fsync
  | Write
  | Append_fsync
  | Rollback_truncate
  | Rollback_fsync

type durable_append_failure =
  | Unix_error of
      { operation : durable_append_operation
      ; error : Unix.error
      ; function_name : string
      ; argument : string
      }
  | No_write_progress

type durable_append_error =
  { append_failure : durable_append_failure
  ; rollback_failures : durable_append_failure list
  }

module Private_jsonl_content : sig
  (** The bytes a private JSONL file must hold, kept as the pieces they
      arrived in. Reading gives one piece; appending a row adds one piece and
      leaves earlier pieces as the same physical strings. No function joins
      the pieces into one string. *)
  type t

  val of_read : string -> t
  (** One piece holding the read bytes, without copying them. *)

  val append : t -> string -> t
  (** Add one piece after the last byte in O(log pieces). An empty piece
      returns [t]. *)

  val length : t -> int

  val equal : t -> t -> bool
  (** Same bytes, wherever either side was split. Physically equal values are
      equal without reading a byte. *)

  val fold_pieces : t -> init:'a -> f:('a -> offset:int -> string -> 'a) -> 'a
  (** Non-empty pieces in file order; [offset] is where the piece starts. *)

  val blit : t -> src_offset:int -> Bytes.t -> dst_offset:int -> len:int -> unit
  (** Copy file bytes [[src_offset, src_offset + len)] into the buffer, across
      piece boundaries. Raises [Invalid_argument] on an out-of-range request,
      as [Bytes.blit_string] does. *)
end

module Private_jsonl_cursor : sig
  (** Durable identity of a private JSONL store. The file identity is part of
      the cursor so an atomic rewrite cannot be mistaken for an append-only
      continuation at the same byte offset. *)
  type t

  val equal : t -> t -> bool
  val is_missing : t -> bool

  val fingerprint : t -> string
  (** Opaque observation identity, including the file identity and end offset.
      Comparing fingerprints grants no write or retirement authority; mutations
      still require the original snapshot through the guarded transaction. *)

  val matches_regular_stats : t -> Unix.stats -> bool
  (** [matches_regular_stats cursor st] is [true] iff [cursor] describes a
      present regular file whose device, inode, and byte length match [st],
      and [st] is a uniquely linked regular file ([st_kind = S_REG],
      [st_nlink = 1]). Always [false] for a missing cursor. *)
end

type private_jsonl_read =
  { bytes : string
  ; cursor : Private_jsonl_cursor.t
  }
(** What a read returned: the bytes and the cursor at their end. Readers that
    only parse the store use [bytes]. A write fence is a
    [private_jsonl_snapshot]. *)

type private_jsonl_snapshot =
  { content : Private_jsonl_content.t
  ; cursor : Private_jsonl_cursor.t
  }
(** What the file must hold for an at-snapshot write to proceed: its cursor
    and every byte, kept as pieces. An at-snapshot append returns the next
    snapshot with the appended rows as one more piece. *)

val snapshot_of_read : private_jsonl_read -> private_jsonl_snapshot
(** A one-piece snapshot of a read, without copying its bytes. *)

type private_jsonl_transaction_operation =
  | Create_parent_directory
  | Canonicalize_parent_directory
  | Inspect_stable_lock
  | Open_stable_lock
  | Set_stable_lock_permissions
  | Sync_stable_lock_parent
  | Acquire_stable_lock
  | Read_stable_lock_state
  | Write_stable_lock_state
  | Sync_stable_lock
  | Close_stable_lock
  | Open_transaction_data
  | Set_transaction_data_permissions
  | Inspect_transaction_data
  | Inspect_transaction_path
  | Read_transaction_data
  | Close_transaction_data
  | Create_rewrite_stage
  | Set_rewrite_stage_permissions
  | Write_rewrite_stage
  | Sync_rewrite_stage
  | Close_rewrite_stage
  | Rename_rewrite_stage
  | Sync_rewrite_parent
  | Inspect_rewritten_data
  | Remove_rewrite_stage
  | Truncate_transaction_data
  | Sync_transaction_data
  | Remove_transaction_data
  | Sync_removal_parent

type private_jsonl_operation_failure =
  { operation : private_jsonl_transaction_operation
  ; exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

type ('value, 'error) private_file_transaction_outcome =
  | Private_file_succeeded of 'value
  | Private_file_succeeded_with_cleanup_failure of
      { value : 'value
      ; cleanup_failure : private_jsonl_operation_failure
      }
  | Private_file_failed of 'error
  | Private_file_failed_with_cleanup_failure of
      { error : 'error
      ; cleanup_failure : private_jsonl_operation_failure
      }
(** Result and descriptor-settlement outcome of a blocking private-file
    transaction. A cleanup failure never replaces the primary value/error, and
    a successful durable effect remains distinguishable from a primary failure
    so callers cannot retry it accidentally. Exceptions documented by the
    underlying operation still propagate. *)

val private_jsonl_operation_failure_to_string :
  private_jsonl_operation_failure -> string

(** Read the exact complete JSONL bytes in [[from, end_offset)] while holding
    the same per-path in-process mutex and a cross-process read lock used by
    durable private JSONL writers. A missing file at offset zero is the empty
    stream; every other cursor mismatch is explicit. The opened descriptor is
    checked for a regular file before locking or reading; opening a FIFO for
    reading does not wait for a writer. Descriptor-close failure preserves the
    successful slice or primary read error. *)
val read_private_jsonl_slice_locked_result :
  string ->
  from:int ->
  ( Private_jsonl_slice.t
  , Private_jsonl_slice.error )
  private_file_transaction_outcome

module Private_jsonl_rows : sig
  type t =
    | Rows_missing  (** No file at the path. *)
    | Rows_present of
        { rows : string
              (** Bytes [[0, rows_end)]: every ['\n']-terminated row, in order. *)
        ; rows_end : int  (** Offset just past the last ['\n']; [0] for an empty store. *)
        ; end_offset : int
              (** File length under the lock. [rows_end < end_offset] means a
                  final fragment with no ['\n'] follows the rows: an append
                  that never completed. *)
        }

  type error =
    | Non_regular_file of Unix.file_kind
    | Io_failed of exn

  val error_to_string : error -> string
end

(** Read a private JSONL store through the writer's own framing rule (a tail
    without ['\n'] is not a row: {!append_private_jsonl_durable_locked_result}
    cuts it before writing, and
    {!append_private_jsonl_durable_locked_at_end_offset_result} cuts it for
    a caller whose offset stops before it), while holding the same per-path
    in-process mutex and
    a shared cross-process lock the durable writer takes exclusively — so no
    append is in progress while the bytes are read, and the read runs in a
    systhread when the caller is an Eio fiber. The complete rows come back
    as bytes; a torn tail is reported by offset, never returned. Unlike
    {!read_private_jsonl_slice_locked_result}, a missing file is its own
    value, not the empty stream. The descriptor is opened nonblocking and
    verified as a regular file before locking or reading. Symlinks to regular
    files remain supported; other descriptor kinds are {!Private_jsonl_rows.Non_regular_file}. *)
val read_private_jsonl_rows_locked_result :
  string ->
  ( Private_jsonl_rows.t
  , Private_jsonl_rows.error )
  private_file_transaction_outcome

module Private_jsonl_fold : sig
  type 'a t =
    | Missing
    | Present of { value : 'a; rows_end : int; end_offset : int }

  type error =
    | Read_error of Private_jsonl_rows.error
    | Snapshot_changed
end

val read_private_jsonl_rows_with_source_locked_result :
  string ->
  ( (Private_jsonl_rows.t * Unix.stats option)
  , Private_jsonl_fold.error )
  private_file_transaction_outcome
(** The complete rows with the regular descriptor's stats from the same
    locked read. Only a missing file has no stats. Replacing the binding or
    changing the data while it is copied refuses the snapshot. *)

val fold_private_jsonl_locked_result
  : string -> init:'a -> f:('a -> string -> 'a)
  -> ('a Private_jsonl_fold.t, Private_jsonl_fold.error)
       private_file_transaction_outcome
(** Stream every newline-terminated row, including blank rows, under the same
    in-process path mutex and shared descriptor lock as the private JSONL
    reader. Retains a read buffer and the current row, not the whole file.
    [f] runs in the blocking worker and must not use Eio effects or re-enter
    this path. The final unterminated fragment is not passed to [f];
    [rows_end < end_offset] reports it explicitly. An empty file is [Present],
    while only the initial open's ENOENT produces [Missing].

    The opened regular descriptor and the current path target must have the
    same identity and unchanged size/mtime/ctime before and after the fold.
    Symlinks to regular files retain the existing reader contract. A changed
    binding is [Snapshot_changed], never [Missing]. The operation does not
    create, chmod, truncate, append or fsync. It is a read snapshot, not proof
    of durable publication or permission to mutate later. Cancellation
    propagates; descriptor settlement uses the existing transaction outcome. *)

module Private_jsonl_window : sig
  (** Which row before [from] a window read looks for. *)
  type previous_row_wanted =
    | No_previous_row  (** Nothing before [from] is read. *)
    | Nearest_accepted of (string -> bool)
        (** The nearest row before [from] the predicate accepts. The read
            walks back from [from] a row at a time until one is accepted, to
            the first row when none is, so it costs the rows it walks. The
            predicate runs in the blocking worker under the lock: it must not
            raise or use Eio effects. *)

  type t =
    | Window_missing  (** No file at the path. *)
    | Window_present of
        { previous_row : (int * string) option
              (** When [from] starts a row after the first and a row was asked
                  for: the nearest row before [from] the predicate accepts, as
                  its start offset and its bytes without the ['\n']. *)
        ; from_starts_row : bool
              (** [from] is [0], or lies at or before [rows_end] right after a
                  ['\n']. *)
        ; rows : string
              (** Bytes [[from, window_end)]: at most [max_rows] complete rows,
                  each ending in ['\n']. Empty when [from] lies past
                  [rows_end] or inside a row. *)
        ; window_end : int
        ; rows_end : int  (** As {!Private_jsonl_rows}: just past the last ['\n']. *)
        ; end_offset : int  (** File length under the lock. *)
        }
end

(** Part of a private JSONL store under the lock and framing of
    {!read_private_jsonl_rows_locked_result}: where the complete rows end,
    the row before [from] when one is asked for, and at most [max_rows]
    complete rows from [from]. It reads the rows it returns, the rows
    [previous_row_wanted] walks, and the bytes from the end of the store back
    to its last ['\n'], not the whole store.
    Raises [Invalid_argument] for a negative [from] or a [max_rows] below one. *)
val read_private_jsonl_window_locked_result :
  string ->
  from:int ->
  max_rows:int ->
  previous_row_wanted:Private_jsonl_window.previous_row_wanted ->
  ( Private_jsonl_window.t
  , Private_jsonl_rows.error )
  private_file_transaction_outcome

(** Reads a forward window only when the descriptor starts with [prefix],
    checked under the same shared lock. [None] means that the prefix did
    not match. A missing file remains [Some Window_missing]. The reader
    requests no preceding row by default. A backward search uses the
    same validated descriptor. *)
val read_private_jsonl_window_if_prefix_locked_result :
  ?previous_row_wanted:Private_jsonl_window.previous_row_wanted ->
  string ->
  prefix:string ->
  from:int ->
  max_rows:int ->
  ( Private_jsonl_window.t option
  , Private_jsonl_rows.error )
  private_file_transaction_outcome

(** Confirm the last complete row under the shared data lock.
    [Some (offset, row)] excludes the LF. Confirmation requires file
    and parent fsync and a stable single-link binding. By default reads
    back only through the fragment and last complete row. When provided,
    [validate_previous_row] receives the tail offset and the immediately
    preceding row without the LF (or [None] at offset zero) under that
    same lock. A refusal fails confirmation. A file with no complete row
    or a missing file returns [None] without invoking the callback.
    Never creates, truncates or appends. *)
val confirm_private_jsonl_tail_locked_result :
  ?validate_previous_row:(at:int -> string option -> (unit, string) result) ->
  string ->
  ( (int * string) option
  , Private_jsonl_rows.error )
  private_file_transaction_outcome

(** The same transaction with hooks immediately before each fsync. *)
val confirm_private_jsonl_tail_locked_for_testing :
  before_sync_file:(unit -> unit) ->
  before_sync_parent:(unit -> unit) ->
  string ->
  ( (int * string) option
  , Private_jsonl_rows.error )
  private_file_transaction_outcome

module Private_jsonl_tail : sig
  type t =
    | Tail_missing
    | Tail_present of
        { rows : string
        ; prefix_omitted : bool
        ; incomplete_tail : bool
        ; end_offset : int
        }

  type error =
    | Invalid_max_bytes of int
    | Read_error of Private_jsonl_rows.error

  val error_to_string : error -> string
end

(** Read a bounded observational tail under the same locks and descriptor
    validation as {!read_private_jsonl_rows_locked_result}. [max_bytes] must
    be positive. By default reads at most [max_bytes] trailing bytes plus
    one boundary lookbehind byte.
    Only complete rows are returned. A leading partial row is discarded
    by default. With [include_crossing_row], the reader extends the window
    back to the start of that one row;
    [prefix_omitted] means older bytes were outside the window, so an empty
    [rows] value does not establish absence in the full store. A final fragment
    is discarded and reported by [incomplete_tail]. [end_offset] is the locked
    file length, not a durable consumer cursor. Missing stores and descriptor
    cleanup failures retain the full reader's distinct outcomes. *)
val read_private_jsonl_tail_locked_result :
  ?include_crossing_row:bool ->
  string ->
  max_bytes:int ->
  ( Private_jsonl_tail.t
  , Private_jsonl_tail.error )
  private_file_transaction_outcome

type private_jsonl_transaction_success =
  | Read_succeeded of private_jsonl_read
  | Snapshot_succeeded of private_jsonl_snapshot
  | Cursor_succeeded of Private_jsonl_cursor.t
  | Cursor_precondition_succeeded of Private_jsonl_cursor.t

type private_jsonl_transaction_primary =
  | Transaction_succeeded of private_jsonl_transaction_success
  | Transaction_failed of private_jsonl_transaction_error

and private_jsonl_transaction_error =
  | Stable_lock_contended of { lock_path : string }
  | Unexpected_stable_lock_permissions of
      { path : string
      ; actual : int
      }
  | Invalid_stable_lock_state of
      { path : string
      ; observed_length : int
      }
  | Cursor_mismatch of
      { expected : Private_jsonl_cursor.t
      ; actual : Private_jsonl_cursor.t
      }
  | Unexpected_transaction_file_kind of Unix.file_kind
  | Ambiguous_transaction_file_identity of
      { path : string
      ; link_count : int
      }
  | Transaction_path_binding_changed of { path : string }
  | Transaction_content_changed of { path : string }
  | Incomplete_transaction_tail of { end_offset : int }
  | Invalid_transaction_suffix
  | Private_jsonl_operation_failed of private_jsonl_operation_failure
  | Rewrite_stage_failed of
      { failure : private_jsonl_operation_failure
      ; cleanup_failures : private_jsonl_operation_failure list
      }
  | Rewrite_published_durability_unknown of
      { cursor : Private_jsonl_cursor.t option
      ; failure : private_jsonl_operation_failure
      }
  | Transaction_settlement_failed of
      { primary : private_jsonl_transaction_primary
      ; cleanup_failures : private_jsonl_operation_failure list
      }
  | Transaction_append_failed of durable_append_error

module Private_jsonl_unique_fold : sig
  type error =
    | Non_regular_file of Unix.file_kind
    | Snapshot_changed
    | Binding_refused of private_jsonl_transaction_error
    | Operation_failed of private_jsonl_operation_failure

  val error_to_string : error -> string
end

val fold_private_jsonl_unique_regular_locked_result :
  string -> init:'a -> f:('a -> string -> 'a) ->
  ('a Private_jsonl_fold.t, Private_jsonl_unique_fold.error)
    private_file_transaction_outcome
(** Noncreating observation of a uniquely linked regular JSONL file. The
    existing descriptor reader and row-fold kernel are shared with
    {!fold_private_jsonl_locked_result}, whose symlink-support contract is
    unchanged. This variant checks lstat/fstat identity and single-link binding
    before the first callback and after the last callback. A dangling symlink
    is refused, not reported as [Missing]. Only actual initial absence yields
    [Missing]; observed replacement, disappearance or content drift is an error.

    Complete rows, including blanks, reach [f] in order in the blocking worker;
    [f] must not use Eio effects or re-enter this path. A final unterminated
    fragment is reported by [rows_end < end_offset] and never reaches [f].
    Primary operation failures retain the original exception and backtrace;
    descriptor settlement remains separate in [private_file_transaction_outcome].

    This operation creates no parent, sibling lock or stage and does not chmod,
    truncate, append or fsync. It takes the data-reader shared lock, not the
    stable sibling lock. Before/after checks describe a read observation;
    they confer no stable cursor, durability, history or later write authority. *)

type 'a private_jsonl_success_receipt =
  { value : 'a
  ; settlement_error : private_jsonl_transaction_error option
  }
(** A completed transaction value together with exact evidence that descriptor
    settlement remained incomplete. Consumers may advance from [value], but
    must observe [settlement_error]. Primary failures and mismatched success
    kinds are never converted to receipts. *)

val private_jsonl_read_success_receipt :
  (private_jsonl_read, private_jsonl_transaction_error) result ->
  ( private_jsonl_read private_jsonl_success_receipt
  , private_jsonl_transaction_error )
  result

val private_jsonl_snapshot_success_receipt :
  (private_jsonl_snapshot, private_jsonl_transaction_error) result ->
  ( private_jsonl_snapshot private_jsonl_success_receipt
  , private_jsonl_transaction_error )
  result

val private_jsonl_cursor_success_receipt :
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result ->
  ( Private_jsonl_cursor.t private_jsonl_success_receipt
  , private_jsonl_transaction_error )
  result

type private_jsonl_guard_failure = {
  guard_path : string;
  guard_error : private_jsonl_transaction_error;
}

type 'a private_jsonl_guard_result =
  | Guard_refused of private_jsonl_guard_failure
  | Guard_executed of {
      value : 'a;
      cleanup_failures : private_jsonl_guard_failure list;
    }

type 'a private_jsonl_dependency_guard_result =
  | Dependency_is_target of {
      target_path : string;
      dependency_path : string;
    }
  | Dependency_guarded of 'a private_jsonl_guard_result
(** [Dependency_is_target]: the dependency names the file whose stable lock the
    target guard already holds, judged by that lock file's device and inode.
    The dependency guard never started and nothing was appended. *)

val private_jsonl_transaction_error_to_string :
  private_jsonl_transaction_error -> string

(** [true] for [Incomplete_transaction_tail _], and for
    [Transaction_settlement_failed { primary = Transaction_failed
    (Incomplete_transaction_tail _); _ }] (the tail error plus a descriptor
    settlement failure). Every other error is [false], including a
    [Transaction_settlement_failed] nested inside another one. A reader may
    call {!recover_private_jsonl_durable_locked_result} for the [true] cases. *)
val private_jsonl_transaction_error_is_incomplete_tail :
  private_jsonl_transaction_error -> bool

(** What a lock file's name adds to the path it locks: [<path>.lock]. The
    private JSONL lock and [File_lock_eio] both use it. *)
val lock_suffix : string

(** Whether [name] is [<nonempty><lock_suffix>]. A lock file holds no record:
    a [File_lock_eio] lock is empty, and a private JSONL lock holds one ready
    marker byte. *)
val is_lock_name : string -> bool

(** Stable sibling lock owned by the private JSONL transaction protocol,
    [<path><lock_suffix>]. It is created with mode [0600] and must never be
    renamed or removed while the store may be in use. *)
val private_jsonl_lock_path : string -> string
val private_jsonl_stable_lock_ready_size : int

type private_jsonl_stale_lock_cleanup =
  | Private_jsonl_stale_lock_removed
  | Private_jsonl_stale_lock_kept_target_present
  | Private_jsonl_stale_lock_kept_held
  | Private_jsonl_stale_lock_already_absent
  | Private_jsonl_stale_lock_cleanup_failed of string

(** Remove a private JSONL stable sibling lock ([<data_path>.lock]) only when
    [target_absent ()] holds, the in-process canonical [data_path] mutex is
    uncontended, a non-blocking exclusive lock confirms there is no other holder, and
    [target_absent ()] plus unique regular-file identity hold before unlink. *)
val unlink_private_jsonl_stable_lock_if_unheld :
  data_path:string ->
  target_absent:(unit -> bool) ->
  private_jsonl_stale_lock_cleanup

(** Remove a store under its stable sibling lock and fsync its parent. Success
    returns [Missing], including an already absent store. The stable lock is
    retained so existing waiters and a successor store share one lock identity.
    Non-regular or aliased data and lock contention fail closed. A parent-sync
    failure may follow unlink and must not be treated as completed removal. *)
val purge_private_jsonl_durable_locked_result :
  string -> (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Remove only the exact observed file identity, end offset and bytes under
    the retained stable sibling lock. Replacement and content edits fail
    without unlinking; an already missing file remains idempotent. Participants
    must use the stable transaction protocol and keep the directory owned while
    it runs. Path/descriptor revalidation is not an atomic POSIX compare-unlink
    against actors bypassing that protocol. *)
val purge_private_jsonl_durable_locked_at_snapshot_result :
  string -> expected:private_jsonl_snapshot ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Read a private JSONL store under its stable sibling lock. [after = None]
    returns the full store. [after = Some cursor] returns only bytes appended
    after that exact file identity and offset. A replacement, truncation, or
    disappearance is a typed [Cursor_mismatch], never an implicit full rescan.
    The returned cursor distinguishes a missing store from a present empty
    store. Stable transactions report Missing only when a failed existing-file
    open is followed by lstat confirming actual leaf absence. A dangling leaf
    symlink is refused, and an entry observed after the failed open is never
    accepted as Missing. This remains an observation under the cooperative
    stable lock, not an atomic comparison against actors bypassing that lock.
    The parent and sibling lock may be initialized by the transaction.
    The data path is opened nonblocking before its regular-file check, so a
    FIFO with no writer is refused without waiting for one. *)
val read_private_jsonl_durable_locked_result :
  string ->
  after:Private_jsonl_cursor.t option ->
  (private_jsonl_read, private_jsonl_transaction_error) result

val read_private_jsonl_durable_locked_chunk_result :
  string ->
  after:Private_jsonl_cursor.t option ->
  max_bytes:int ->
  (private_jsonl_read, private_jsonl_transaction_error) result
(** Read at most [max_bytes] of an already committed file using the same stable
    lock, identity and tail checks as the full snapshot. The returned cursor
    marks the end of these bytes and can resume the next chunk. A shorter chunk
    reached the committed tail. Chunk boundaries may divide a row. *)

type owned_private_jsonl_permissions = Owned_regular | Private_0600
type owned_private_jsonl_role = Owned_data | Owned_stable_lock
type owned_private_jsonl_read_error =
  | Owned_admission_failed of
      { role : owned_private_jsonl_role; error : owned_regular_file_read_error }
  | Owned_private_permissions_required of
      { role : owned_private_jsonl_role; path : string; actual : int }
  | Owned_transaction_failed of private_jsonl_transaction_error

val read_owned_private_jsonl_durable_locked_result :
  owner_uid:int -> ownership_root:string ->
  permissions:owned_private_jsonl_permissions -> string ->
  after:Private_jsonl_cursor.t option ->
  (private_jsonl_read, owned_private_jsonl_read_error) result
(** Owned, single-link data and stable-lock admission runs under the canonical
    data-path mutex, before any parent/lock creation or body read. All admission
    descriptors close before the stable lock is acquired. The same mutex then
    covers the unchanged stable-lock snapshot read and its settlement.
    [Private_0600] additionally requires exact 0600 on both existing leaves;
    [Owned_regular] retains their modes (the stable protocol still requires a
    private lock). Missing leaves remain admissible; [after] retains the
    ordinary snapshot reader's missing/cursor semantics. Eio cancellation is
    checked after the worker has settled every descriptor and released the
    mutex; it does not return a stale read result after cancellation. *)


(** Process-start or prepared-transaction recovery read of a private JSONL store
    under its stable sibling lock. Behaves like
    {!read_private_jsonl_durable_locked_result} with [after = None], except that
    a torn tail (an incomplete final row left by a
    mid-append crash) is truncated to the last complete row and fsynced while
    the lock is held, after which reading resumes with the truncated cursor.
    Every other failure propagates unchanged. Only process-start recovery or a
    serialized writer recovering a prepared transaction whose committed state
    it has verified may use this entry point; general reads keep hard-failing on
    [Incomplete_transaction_tail]. *)
val recover_private_jsonl_durable_locked_result :
  string ->
  (private_jsonl_read, private_jsonl_transaction_error) result

type private_jsonl_transaction_io_for_testing =
  { before_sync_parent : string -> unit
  ; close_fd : Unix.file_descr -> unit
  }

val with_private_jsonl_snapshot_guard_result :
  string -> expected:private_jsonl_snapshot ->
  f:(unit -> 'a) -> 'a private_jsonl_guard_result
(** Exact snapshot validation and the existing stable lock span [f]. Refused
    means the callback never ran. Executed retains its result before guard
    cleanup, including reserved cleanup causes. The callback runs in the
    blocking worker and performs filesystem effects only: no Eio effects,
    model mutation or re-entry into this path. Callers consistently order any
    nested guards and target locks. Directory/file binding still belongs to
    the existing cooperative private JSONL protocol. *)

val with_private_jsonl_snapshot_guard_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string -> expected:private_jsonl_snapshot ->
  f:(unit -> 'a) -> 'a private_jsonl_guard_result

val append_private_jsonl_durable_locked_at_snapshot_with_dependency_result :
  string -> expected:private_jsonl_snapshot ->
  dependency_path:string -> dependency:private_jsonl_snapshot -> string ->
  (private_jsonl_snapshot, private_jsonl_transaction_error) result
    private_jsonl_dependency_guard_result private_jsonl_guard_result
(** Target stable lock, then a distinct read-dependency lock, retained through
    the existing exact-snapshot append. Never re-enters the target: a dependency
    that is the target file under any spelling is [Dependency_is_target], and a
    dependency lock entry that cannot be inspected is an inner refusal. Outer/inner
    refusal means no append; nested executed values preserve the append result
    and both guard cleanup lists. Filesystem worker only, with no model effects.
    This does not make arbitrary multi-file writes atomic. *)

val append_private_jsonl_durable_locked_at_snapshot_with_dependency_with_io_for_testing :
  ?io:private_jsonl_transaction_io_for_testing ->
  ?dependency_io:private_jsonl_transaction_io_for_testing ->
  string -> expected:private_jsonl_snapshot ->
  dependency_path:string -> dependency:private_jsonl_snapshot -> string ->
  (private_jsonl_snapshot, private_jsonl_transaction_error) result
    private_jsonl_dependency_guard_result private_jsonl_guard_result


val fold_private_jsonl_unique_regular_locked_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string -> init:'a -> f:('a -> string -> 'a) ->
  ('a Private_jsonl_fold.t, Private_jsonl_unique_fold.error)
    private_file_transaction_outcome
(** Same noncreating observation with actual descriptor-settlement injection.
    [before_sync_parent] is never called by this read-only operation. *)

val purge_private_jsonl_durable_locked_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string -> (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

val purge_private_jsonl_durable_locked_at_snapshot_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string -> expected:private_jsonl_snapshot ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Same non-creating shared-lock read with injected descriptor settlement. *)
val read_private_jsonl_rows_locked_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  (Private_jsonl_rows.t, Private_jsonl_rows.error) private_file_transaction_outcome

val read_private_jsonl_slice_locked_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  from:int ->
  ( Private_jsonl_slice.t
  , Private_jsonl_slice.error )
  private_file_transaction_outcome

val update_private_file_durable_locked_with_io_for_testing :
  ?create:bool ->
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  (string -> string option * 'a) ->
  ('a, durable_append_error) private_file_transaction_outcome
(** Same creating transaction with injected parent-sync and descriptor settlement.
    [before_sync_parent] runs after opening the data descriptor, before the
    parent sync and locked canonical read. It can physically replace the path
    to verify that stale descriptor bytes never reach [decide]. *)

(** Production-path seams for owned admission, mutex ownership and settlement. *)
module Owned_private_jsonl_for_testing : sig
  val read :
    parent_lstat:(string -> Unix.stats) ->
    io:private_jsonl_transaction_io_for_testing ->
    owner_uid:int -> ownership_root:string ->
    permissions:owned_private_jsonl_permissions -> string ->
    after:Private_jsonl_cursor.t option ->
    (private_jsonl_read, owned_private_jsonl_read_error) result
  val path_mutex_available : string -> bool
  (** Nonblocking probe of the actual canonical transaction mutex. *)
end

(** Production-path seam for deterministic stable-lock creation and descriptor
    settlement tests. *)
val read_private_jsonl_durable_locked_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  after:Private_jsonl_cursor.t option ->
  (private_jsonl_read, private_jsonl_transaction_error) result

(** Append complete rows under the canonical in-process mutex and stable
    sibling lock used by {!recover_private_jsonl_durable_locked_result}.
    A torn final row is truncated and fsynced under that same lock before the
    append; complete malformed rows are never removed. Existing-file appends
    read only the final byte unless recovery is needed. Descriptor settlement
    failures retain the committed cursor in the typed error. A contended
    cross-process lock returns [Stable_lock_contended] without changing data.
    All writers of a store using this operation must use the stable protocol;
    data-inode locking and cached JSONL appends do not share its authority. *)
val append_private_jsonl_durable_stable_result :
  string ->
  string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** The same single append, waiting for the stable sibling lock in the
    filesystem worker. Use only when the holder needs no resource held by
    the caller. [revalidate] runs in that worker after acquisition, before
    accessing the data file. It must not re-enter the transaction. A false
    result refuses the append with [Transaction_path_binding_changed].
    An uncertain append is never attempted again. *)
val append_private_jsonl_durable_stable_wait_result :
  revalidate:(unit -> bool) ->
  string ->
  string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

type private_jsonl_append_observation =
  { before : Unix.stats; after : Unix.stats; suffix : string }

val append_private_jsonl_durable_observed_result :
  string -> string ->
  (Private_jsonl_cursor.t * private_jsonl_append_observation option,
   private_jsonl_transaction_error) result
(** Same durable append transaction, with an existing-file observation captured
    under its stable lock. [None] means a new file was created. [before] precedes
    any tail recovery; only exact previous identity plus an exact suffix-sized
    append permits extending a cached projection. Errors never publish an
    observation, including settlement failures after a committed append. *)

(** Append complete newline-terminated JSONL rows iff [expected] still names
    the exact store identity and end offset observed by the caller. All
    participants must use this stable-lock transaction family for [path]; the
    sibling lock is never renamed, so atomic rewrites cannot strand an appender
    on the old inode. Lock contention and stale cursors fail explicitly without
    timeout, retry, or backoff policy. *)
val append_private_jsonl_durable_locked_at_cursor_result :
  string ->
  expected:Private_jsonl_cursor.t ->
  string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Production-path seam for cancellation during descriptor settlement. *)
val append_private_jsonl_durable_locked_at_cursor_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  expected:Private_jsonl_cursor.t ->
  string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Append only if identity, length and all previously observed bytes still
    match [expected] under the same stable sibling lock. This also refuses
    same-cursor content changes and inode-reuse ABA before writing. It reads
    the complete previous bytes on each append; it never recovers torn tails.
    The result is the snapshot after the append: [expected]'s pieces, the
    appended rows as one more piece, and the committed cursor. A settlement
    failure carries the same snapshot as [Snapshot_succeeded]. Append fsync,
    rollback and descriptor-settlement evidence retain the existing transaction
    semantics. *)
val append_private_jsonl_durable_locked_at_snapshot_result :
  string -> expected:private_jsonl_snapshot -> string ->
  (private_jsonl_snapshot, private_jsonl_transaction_error) result

(** The same exact-snapshot append with actual descriptor-settlement injection. *)
val append_private_jsonl_durable_locked_at_snapshot_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string -> expected:private_jsonl_snapshot -> string ->
  (private_jsonl_snapshot, private_jsonl_transaction_error) result

(** Atomically replace a complete private JSONL store iff [expected] still
    names the exact current store. The staged payload and parent directory are
    fsynced; no directory-fsync failure is suppressed. The stable sibling lock
    remains the serialization authority across the inode replacement. *)
val rewrite_private_jsonl_durable_locked_at_cursor_result :
  string ->
  expected:Private_jsonl_cursor.t ->
  string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Atomically replace a complete store only if its identity, length and full
    bytes still match [expected] under the stable sibling lock. A same-cursor
    content change is refused before staging the replacement. *)
val rewrite_private_jsonl_durable_locked_at_snapshot_result :
  string -> expected:private_jsonl_snapshot -> string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Production-path seam for descriptor settlement after a snapshot check.
    [before_sync_rewrite_parent] runs after publication, immediately before
    the real parent-directory fsync, inside its [Sync_rewrite_parent] failure
    boundary. Raising there retains [Rewrite_published_durability_unknown];
    visible replacement bytes do not prove completed durability. *)
val rewrite_private_jsonl_durable_locked_at_snapshot_with_io_for_testing :
  ?before_sync_rewrite_parent:(string -> unit) ->
  io:private_jsonl_transaction_io_for_testing ->
  string -> expected:private_jsonl_snapshot -> string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Production-path seam for private JSONL stage lease acquisition and
    [.prep] -> [.stage] promotion before rewrite bytes are written. *)
val rewrite_private_jsonl_durable_locked_at_snapshot_with_stage_hooks_for_testing :
  ?before_lock_stage:(string -> unit) ->
  ?after_promote_stage:(string -> unit) ->
  ?lock_stage_fd:(Unix.file_descr -> path:string -> unit) ->
  ?dup_stage_fd:(Unix.file_descr -> Unix.file_descr) ->
  ?before_sync_rewrite_parent:(string -> unit) ->
  io:private_jsonl_transaction_io_for_testing ->
  string -> expected:private_jsonl_snapshot -> string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Production-path seam proving that a descriptor settlement failure while
    reading the rewrite precondition is not classified as a committed rewrite.
    [before_sync_rewrite_parent] runs after publication inside the real
    [Sync_rewrite_parent] boundary, as in the snapshot rewrite seam. *)
val rewrite_private_jsonl_durable_locked_at_cursor_with_io_for_testing :
  ?before_sync_rewrite_parent:(string -> unit) ->
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  expected:Private_jsonl_cursor.t ->
  string ->
  (Private_jsonl_cursor.t, private_jsonl_transaction_error) result

(** Render a structured durable-append failure without discarding the original
    [Unix.error] or rollback failures. *)
val durable_append_error_to_string : durable_append_error -> string

(** [update_private_file_durable_locked_result path decide] serializes in-process
    callers with the shared per-path append mutex, takes a cross-process file
    lock, reads the exact existing bytes, and calls [decide]. [Some suffix]
    appends the complete suffix and fsyncs it before returning a successful
    outcome; [None] performs no write. If writing or the append fsync fails,
    the file is truncated to its original length and that rollback is fsynced.
    A failed outcome preserves the append failure and every rollback failure.
    Descriptor-close failure is returned together with the primary value or
    error, so a committed append is never misclassified as retryable. Setup,
    read, and [decide] exceptions still propagate. The file is created with
    mode [0600], and every transaction fsyncs its parent directory before
    touching payload bytes so a failed creation can be retried without silently
    skipping that durability boundary. Filesystems that reject directory fsync
    fail explicitly. Existing paths must be uniquely linked regular files.
    The current path and opened descriptor must retain the same device/inode
    after open, lock and read, on both sides of [decide], and after a successful
    append/fsync. Changed bindings fail through the setup/read exception
    contract without returning an authorization result or claiming safe replay.
    A post-append rejection does not undo committed bytes. The
    shared path mutex serializes this operation with
    cached JSONL writers without closing their already-flushed descriptors.
    When the Eio filesystem is active, the transaction and [decide] run in a
    system thread so a contended file cannot stop unrelated fibers; [decide]
    therefore must not perform Eio effects. *)
val update_private_file_durable_locked_result :
  string ->
  (string -> string option * 'a) ->
  ('a, durable_append_error) private_file_transaction_outcome

type private_jsonl_rows_end =
  { device : int
  ; inode : int
  ; end_offset : int
  }
(** The end of the rows an update read: an offset in the file of that device
    and inode. It is a plain value a caller may keep anywhere, a file beside
    the rows included. It grants nothing: the next update checks it against
    the file it locked. *)

type private_jsonl_locked_file =
  { locked_device : int
  ; locked_inode : int
  ; locked_length : int
    (** The file as the update locked it. *)
  ; read_locked : offset:int -> length:int -> string
    (** [read_locked ~offset ~length] is [length] bytes of the locked file
        from [offset]. It raises [Invalid_argument] for a range outside
        [0, locked_length] and once [after] has returned. *)
  }
(** What [after] sees of the file it names an end in. *)

type 'kept private_jsonl_rows_read =
  | Rows_after_cursor of 'kept
      (** The read started at the end [after] named: the rows after it, with
          what the caller kept with that end. *)
  | Rows_from_start
      (** [after] named no end, or one of another file, past this file's end,
          or where no row of this file starts: every row of the file, without
          what the caller kept. *)

type 'kept private_jsonl_rows_from_cursor =
  { read : 'kept private_jsonl_rows_read
  ; rows : string
    (** The bytes read, up to and including their last newline. Bytes after
        it are an append that stopped part way and not a row: [decide] does
        not receive them. *)
  ; rows_end : private_jsonl_rows_end
    (** This file at the end of [rows]. *)
  }

(** [update_private_jsonl_after_cursor_durable_locked_result path ~after decide]
    is {!update_private_file_durable_locked_result} for an append-only JSONL
    file whose caller keeps what it derived from the rows it has already read.
    The lock, the append, the rollback and the binding checks are the same; the
    read is not.

    [after] runs under the lock, before the read, and names where the read
    starts. A caller that keeps its end where another process or another
    holder can move it reads that end here, so two holders that take turns
    never read the same rows as new. [after] may read the bytes of the locked
    file, to check that the bytes before its end are the ones it derived
    [kept] from. With [Some (rows_end, kept)], where [rows_end] names this
    file's device and inode and an offset no greater than its length at which
    a row starts (the first byte, or the byte after a newline), the read starts
    at that offset, and [decide] receives the rows after it together with
    [kept]. Otherwise the read starts at the first byte, and [decide] receives
    every row and not [kept]: what was derived from a file that has since been
    replaced, shortened or rewritten across that offset does not describe this
    one. When the caller has taken [rows] into what it keeps, it keeps
    [rows_end] with that and names them next time.

    A suffix [decide] returns is written after the last row. Bytes after the
    file's last newline are cut and the cut fsynced before the suffix goes in,
    as {!append_private_jsonl_durable_locked_result} cuts them; an update
    whose [decide] returns no suffix leaves them where they are.

    Of the bytes before the end, the update itself reads only the last. A
    change below it that keeps the device, the inode, at least the length and
    a row start at the end is seen only by an [after] that reads those bytes.
    [after] and [decide] run in the same blocking worker and must not perform
    Eio effects. *)
val update_private_jsonl_after_cursor_durable_locked_result :
  ?create:bool ->
  string ->
  after:(private_jsonl_locked_file -> (private_jsonl_rows_end * 'kept) option) ->
  ('kept private_jsonl_rows_from_cursor -> string option * 'a) ->
  ('a, durable_append_error) private_file_transaction_outcome

type 'a private_file_decision =
  | Refuse_update of 'a
  | Confirm_existing of 'a
  | Append_confirmed of string * 'a

type private_file_locking = Wait_for_lock | Try_lock
(** [Try_lock] fails with [Sys_error] on in-process or cross-process lock
    contention. It never changes the durable append or confirmation rules. *)

val reconcile_private_file_durable_locked_result :
  ?locking:private_file_locking -> string -> (string -> 'a private_file_decision) ->
  ('a, durable_append_error) private_file_transaction_outcome
(** The same complete-byte, path-mutex and exclusive data-descriptor transaction
    as {!update_private_file_durable_locked_result}. [Refuse_update] returns
    without a data sync; [Confirm_existing] fsyncs the actual held file and
    revalidates its binding; [Append_confirmed] uses the existing durable append
    and rollback. The parent is synced during setup in all cases. Refusal does
    not repair, truncate or append bytes. Setup may create an empty private log.
    The callback runs in the blocking worker and must not perform Eio effects or
    re-enter this path. Existing-file confirmation failure means durability is
    unknown, irrespective of the append rollback field. A successful value with
    cleanup failure still establishes the data/parent durability boundary. *)

(** Bounded-tail admission transaction using the same path mutex and descriptor
    lock as the strict JSONL readers and appenders. By default [decide] receives
    at most [max_bytes] of the existing suffix, dropping the first boundary
    fragment. With [include_crossing_row], the suffix extends back to the
    start of that one row. Append and rollback still use the full file's
    original length.
    The callback runs under the lock and must not perform Eio effects. *)
val update_private_file_tail_durable_locked_result :
  ?include_crossing_row:bool ->
  string ->
  max_bytes:int ->
  (string -> string option * 'a) ->
  ('a, durable_append_error) private_file_transaction_outcome

type 'a private_jsonl_recovery_validation =
  | Recovery_authorized
  | Recovery_refused of 'a

(** Recovery transaction for a journal whose incomplete final event has no
    externally committed effect. Under the same opened descriptor, path mutex
    and exclusive file lock, [validate_prefix] checks all complete rows before
    any truncation. This validation also runs when the journal has no torn tail.
    [Recovery_refused value] preserves every payload byte and returns [value]
    without calling [decide]. Only [Recovery_authorized] permits truncating and
    fsyncing the incomplete suffix, then calling [decide] with the complete
    prefix. The current path/descriptor binding is checked after validation
    and before returning either result. Complete malformed or foreign-owner
    prefixes can therefore be refused without discarding their torn suffixes.
    Both callbacks run under the lock in a system thread and must avoid Eio
    effects. Validation exceptions and cancellation propagate; truncate,
    append/rollback and descriptor-settlement failures keep their existing
    outcomes. Failed truncation/fsync never calls [decide]. [create=false]
    neither creates a missing journal nor prepares its parent. *)
val recover_and_update_private_jsonl_durable_locked_result :
  ?create:bool ->
  ?locking:private_file_locking ->
  validate_prefix:(string -> 'a private_jsonl_recovery_validation) ->
  string -> (string -> string option * 'a) ->
  ('a, durable_append_error) private_file_transaction_outcome

(** Existing-only sibling of {!update_private_file_durable_locked_result}.
    Returns [None] without calling [decide] when the journal is absent; never
    creates its parent directory, journal, or a lock file. Existing journals
    must be uniquely linked regular files, with the path still bound to the
    opened descriptor after acquiring the same exclusive journal lock used by
    the creating updater. Reads and appends retain that lock through [decide].
    [Some value] preserves the callback result, including a semantic [Error].
    Append/rollback and descriptor-settlement failures remain typed. Setup and
    read failures also remain typed; [decide] exceptions propagate. As with the
    creating updater, [decide] runs in a system thread and must avoid Eio effects. *)
val update_existing_private_file_durable_locked_result :
  string ->
  (string -> string option * 'a) ->
  ('a option, private_jsonl_transaction_error) private_file_transaction_outcome

(** Existing-only transaction with injected descriptor settlement. *)
val update_existing_private_file_durable_locked_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  (string -> string option * 'a) ->
  ('a option, private_jsonl_transaction_error) private_file_transaction_outcome

(** [rewrite_private_file_durable_locked_result path decide] is the whole-file
    replacement sibling of {!update_private_file_durable_locked_result}. It takes
    the same shared per-path append mutex, reads the exact existing bytes (empty
    string when the file is absent), and calls [decide]. [Some content] replaces
    the file's entire contents with [content] via a temp-file + atomic rename
    (see {!save_file_atomic}); [None] performs no write. Because it shares the
    append mutex, in-process appends and rewrites of the same path are
    serialized. The atomic rename leaves the original file untouched until it
    succeeds, so a failed rewrite never leaves a partially written ledger. This
    coordinates in-process writers only; unlike the append primitive it does not
    hold a whole-file lock across the read/rewrite, so a second OS process must
    not write the same path concurrently. With [strict=true], uses
    {!save_file_atomic_strict} and reports sync failures, including after
    the rename. Re-read on failure before retrying. Exceptions from
    [decide] still propagate. *)
val rewrite_private_file_durable_locked_result :
  ?strict:bool -> string -> (string -> string option * 'a) -> ('a, string) result

type private_jsonl_append_error =
  | Incomplete_jsonl_tail
      (** The file ends with a row that has no ['\n'] and the caller's end
          offset counts that row in. *)
  | Incomplete_jsonl_tail_truncate_failed of durable_append_failure
      (** Reading the file to find the last ['\n'], cutting the final row that
          has none, or fsyncing the cut failed. The suffix was not written. *)
  | Existing_jsonl_refused of string
      (** A caller validator rejected the first existing row before any mutation. *)
  | Invalid_jsonl_suffix
  | Negative_expected_end_offset of int
  | End_offset_mismatch of
      { expected : int
      ; actual : int
      }
  | Durable_jsonl_append_failed of durable_append_error

(** Append one or more complete JSONL rows. The operation holds the same
    in-process and cross-process path locks as
    {!update_private_file_durable_locked_result}, then checks whether an
    existing file ends at a newline boundary. When it does not, the bytes after
    the last ['\n'] are an append a crash cut short: under the same locks they
    are truncated and the file fsynced, a WARN with the path and the cut byte
    count goes to stderr, and the append writes from that boundary. It then
    appends and fsyncs with rollback on failure. Every transaction also fsyncs
    the parent directory. Runtime cost is proportional to [suffix], not to
    historical file size; only the append that cuts a torn tail reads the
    tail backwards to find the last ['\n']. From an Eio
    fiber, the entire blocking lock/write/fsync transaction runs in a system
    thread, including directory creation and in-process mutex acquisition, so
    one contended file cannot stop unrelated fibers. Non-Eio callers execute
    the same transaction directly. Descriptor-close failure is returned with
    the primary commit or rejection. *)
val append_private_jsonl_durable_locked_with_end_offset_result :
  string ->
  string ->
  (int, private_jsonl_append_error) private_file_transaction_outcome

(** Append only when the file's rows end at [expected_end_offset] under the
    lock: the byte after the last ['\n']. A stale writer receives
    [End_offset_mismatch] and writes no bytes. Bytes after the last ['\n'] are
    an append a crash cut short and were never a row, so when
    [expected_end_offset] names that ['\n'] boundary they are cut exactly as
    {!append_private_jsonl_durable_locked_with_end_offset_result} cuts them,
    and the append writes from the boundary; the bytes the caller read are
    not touched. A caller whose offset is the full length of such a file
    counted the fragment as a row: it is refused with [Incomplete_jsonl_tail]
    and the file is left as it is. The successful result is the committed
    newline-end byte offset. When supplied, [validate_last_row] runs
    after the offset check under the same lock, before any cut or append.
    It receives the last complete row without LF or [None] for no rows.
    It must not reenter the store. Refusal leaves any fragment intact. *)
val append_private_jsonl_durable_locked_at_end_offset_result :
  ?validate_last_row:(string option -> (unit, string) result) ->
  string ->
  expected_end_offset:int ->
  string ->
  (int, private_jsonl_append_error) private_file_transaction_outcome

(** As {!append_private_jsonl_durable_locked_with_end_offset_result}, discarding
    the committed newline-end byte offset. *)
val append_private_jsonl_durable_locked_result :
  string ->
  string ->
  (unit, private_jsonl_append_error) private_file_transaction_outcome

val append_private_jsonl_durable_locked_validated_result :
  validate_first_row:(string -> (unit, string) result) ->
  string -> string ->
  (unit, private_jsonl_append_error) private_file_transaction_outcome
(** Like {!append_private_jsonl_durable_locked_result}, but a non-empty file's
    first row (or its fragment when no complete row exists) must pass the
    caller's validator under the same exclusive append lock, before any tail
    truncation or append. Empty files need no validation. A rejection preserves
    all existing bytes. The callback must be pure and must not re-enter file IO. *)

val append_private_jsonl_durable_locked_at_end_offset_with_io_for_testing :
  io:private_jsonl_transaction_io_for_testing ->
  string ->
  expected_end_offset:int ->
  string ->
  (int, private_jsonl_append_error) private_file_transaction_outcome

val private_jsonl_append_error_to_string : private_jsonl_append_error -> string

type durable_append_io_for_testing =
  { write : Unix.file_descr -> bytes -> int -> int -> int
  ; ftruncate : Unix.file_descr -> int -> unit
  ; fsync : Unix.file_descr -> unit
  }

val reconcile_private_file_durable_locked_with_append_io_for_testing :
  append_io:durable_append_io_for_testing -> string ->
  (string -> 'a private_file_decision) ->
  ('a, durable_append_error) private_file_transaction_outcome
(** The production confirmation/append transaction with only data-descriptor
    write, fsync and rollback calls replaced for actual fault-stage tests. *)

val update_private_file_tail_durable_locked_with_append_io_for_testing :
  append_io:durable_append_io_for_testing ->
  string ->
  max_bytes:int ->
  (string -> string option * 'a) ->
  ('a, durable_append_error) private_file_transaction_outcome
(** Same complete locked tail transaction with only its actual fd write,
    rollback and fsync operations replaced for deterministic fault injection. *)

(** Direct fd-level seam for deterministic partial-write and rollback tests.
    Production code uses the same implementation with [Unix] operations. *)
val append_fd_durable_for_testing :
  io:durable_append_io_for_testing ->
  fd:Unix.file_descr ->
  original_length:int ->
  string ->
  (unit, durable_append_error) result

(** Append JSON value as line to JSONL file.

    Raises [Append_io_error] for writer I/O failures and [Unix.Unix_error]
    if the parent directory cannot be made.

    The directory of [path] is made when it is not there. Nothing about it
    is remembered between calls, so a directory removed after an earlier
    append is made again by the next one.

    In an Eio fiber, directory preparation, encoding and the complete
    per-path writer critical section run on a joined system thread.
    Other execution contexts run inline. A successful return means the
    record reached the kernel; cancellation does not imply that no record was
    written. There is no additional cancellation check after the writer
    returns, so callers can record their commit acknowledgement first.

    The record starts at a line start. When the file ends in the middle
    of a line (a writer died part-way, or raw bytes were appended), a
    newline is written before the record, so the unfinished bytes stay a
    line of their own and the record is read whole.

    Backed by a process-local per-path fd cache (RFC-0162 §3.4).
    Each path keeps one cached descriptor reused across appends;
    cross-domain serialization is provided by the same per-path
    mutex registry as {!append_lines}, so two records this process
    appends to one path never interleave. The cache holds at most 32
    descriptors that are not in use, with LRU eviction, and closes
    them at [at_exit] ([Fd_cache]). *)
val append_jsonl : string -> Yojson.Safe.t -> unit

(** [append_jsonl_rows path rows] is {!append_jsonl} for rows the caller has
    rendered already: [rows] is one or more whole rows, each ended by its
    newline. A caller that also has to know the exact text on disk renders
    once and passes it here. The directory, the writer, the line start and the
    commit acknowledgement boundary are {!append_jsonl}'s. *)
val append_jsonl_rows : string -> string -> unit

val append_jsonl_rows_locked : string -> string -> unit
(** Append to a regular file while holding a descriptor-owned write lock over the
    entire file, including tail observation and rollback after a failed write.
    Its dedicated descriptor is closed before releasing the per-path mutex. *)

val with_locked_jsonl_write_for_testing :
  prepare:(path:string -> Unix.file_descr -> string -> int -> int -> int) -> (unit -> 'a) -> 'a

(** [append_jsonl_batch path jsons] writes multiple JSON entries to [path]
    under one hold of the path lock, as one append. When it fails and its
    bytes cannot be taken back (see {!append_lines}), the entries written
    before the failure stay in the file, and writing the batch again
    repeats them. More efficient than calling [append_jsonl]
    repeatedly when batching pending entries. Uses the same joined-thread
    and commit acknowledgement boundary as {!append_jsonl}.
    No-op if [jsons] is empty. *)
val append_jsonl_batch : string -> Yojson.Safe.t list -> unit

(** [invalidate_cached_writer path] drops the cached [append_jsonl]
    writer for [path] (a no-op if none is cached). Call it after
    replacing the inode at [path] with [save_file_atomic]: the cached
    [O_APPEND] descriptor still points at the pre-rename inode, so without
    this a later [append_jsonl] would write to the orphaned file.
    Serialization with concurrent [append_jsonl] calls is handled by the
    same per-path append mutex used by the append path. *)
val invalidate_cached_writer : string -> unit

(** Drop and close every cached writer. Test-only — production
    relies on process-lifetime persistence and [at_exit] drain. *)
val reset_fd_cache_for_testing : unit -> unit

(** Lease the cached writer directly. Test-only — production callers
    should use {!append_jsonl} / {!append_jsonl_batch} so directory
    creation, HOME guards, and per-path write serialization stay composed
    at the public append boundary. *)
val with_cached_writer_for_testing : string -> (Unix.file_descr -> 'a) -> 'a

(** The line append with its descriptor operations supplied by the caller.
    Test-only. Uses the same cached descriptor and per-path mutex so a test
    can inject a partial failure at the actual write boundary. Raises
    [Append_io_error] for writer I/O failures, like {!append_jsonl}. *)
val append_lines_unix_with_io_for_testing
  :  io:Fs_compat_internal.Fd_append_whole.io
  -> string
  -> string
  -> unit

(** Current number of live entries in the per-path append mutex table.
    Test-only — verifies refcounted cleanup leaves zero leaked entries. *)
val append_path_mutex_count_for_testing : unit -> int

(** Canonical per-path mutex key resolved via the nearest existing parent
    directory [realpath] + leaf basename. Test-only. *)
val canonical_append_mutex_path_for_testing : string -> string

type 'error owned_file_update_error =
  | Owned_observation_failed of owned_regular_file_read_error
  | Underlying_update_failed of 'error

val update_owned_private_file_durable_locked_result :
  ?owner_uid:int -> ownership_root:string -> string ->
  (owned_regular_file_contents -> string option * 'a) ->
  ('a, durable_append_error owned_file_update_error) private_file_transaction_outcome
(** Create/update one data leaf in an already prepared owned parent. Admission
    precedes creation or permission changes. The callback borrows the actual
    transaction bytes and descriptor snapshot; it must not reopen the path.
    No sidecar is created. The existing private writer's unique-leaf policy,
    append/fsync/rollback and primary/close-failure outcomes are preserved.
    Eio cancellation waits for settlement and does not discard a committed
    receipt. Callbacks must not suspend or reopen this cooperating path. *)

val update_existing_owned_private_file_durable_locked_result :
  ?owner_uid:int -> ownership_root:string -> string ->
  (owned_regular_file_contents -> string option * 'a) ->
  ('a option, private_jsonl_transaction_error owned_file_update_error)
    private_file_transaction_outcome
(** Existing-only sibling. Missing parent/data returns a successful [None],
    without creating anything or invoking the callback. Both APIs require one
    hard link, as their matching existing private-file writers already do.
    Ownership remains optional: [None] retains the owned reader's no-follow and
    immediate-parent identity policy without adding UID/parent-mode authority. *)

module Owned_private_file_for_testing : sig
  val create :
    io:private_jsonl_transaction_io_for_testing ->
    ?owner_uid:int -> ownership_root:string -> string ->
    (owned_regular_file_contents -> string option * 'a) ->
    ('a, durable_append_error owned_file_update_error) private_file_transaction_outcome
  val existing :
    io:private_jsonl_transaction_io_for_testing ->
    ?owner_uid:int -> ownership_root:string -> string ->
    (owned_regular_file_contents -> string option * 'a) ->
    ('a option, private_jsonl_transaction_error owned_file_update_error)
      private_file_transaction_outcome
  val path_mutex_available : string -> bool
end
