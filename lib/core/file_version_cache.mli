(** A value decoded from a file, kept with the version of the file it was
    decoded from.

    A version is the file's device, inode, size and modification time. A
    writer that replaces the file gives it a new inode, one that appends
    changes its size, so a reader of an unchanged file takes the kept value
    without reading the file, and any other reader decodes again. The kept
    value is shared by every reader of that version, so it must not be
    mutable. *)

type version = private
  { device : int
  ; inode : int
  ; size : int
  ; mtime : float
  }
(** A file's device, inode, size and modification time. *)

val version_of_stats : Unix.stats -> version

val version_of_path : string -> version option
(** The version of what the path names now, links followed. [None] when it
    cannot be inspected. *)

val same_version : version -> version -> bool

type 'a t

val create : unit -> 'a t

val load : 'a t -> string -> decode:(unit -> ('a, 'e) result) -> ('a, 'e) result
(** [load cache path ~decode] returns the value kept for [path] when its
    version matches. Otherwise it drops that old value, runs [decode] and
    returns the result. A successful value is kept when the file had the
    same version before and after the read and the same cache slot still
    belongs to that path. Concurrent reads may each decode.
    Inspection and decoding run outside the cache lock. Errors and files
    without an observable version are never kept. *)

val forget : 'a t -> string -> unit
(** Drop what is kept for [path], and stop older decodes of that path from
    keeping their value. A writer calls it after it writes, so that a
    write that keeps the inode and the size within one file-time tick is not
    taken for the version already kept, even by a reader that was decoding
    while it wrote. *)

val keep_replacement : 'a t -> string -> version -> 'a -> unit
(** Keep a decoded replacement whose version came from its own written
    descriptor. A concurrent publication or a different file now at the
    path takes precedence. Readers still stat the path on every hit. *)

val keep_written : 'a t -> string -> 'a -> unit
(** [keep_written cache path value] is for a writer that has just replaced
    [path] with a new file and holds [value], what {!load}'s [decode] would
    return for the bytes it wrote. The value is kept for the version [path]
    has now, so the next reader of that file takes it without decoding.
    Like {!forget}, it stops older decodes of [path] from keeping their value.

    The caller must exclude every other writer of [path] from before its
    write until this returns, and must have replaced the file rather than
    written into it: the version read here is then the version of the bytes
    [value] stands for. A path that cannot be stat'ed keeps nothing. *)

module Strict : sig
  (** Full file-metadata version including [st_kind], [st_ctime], [st_perm],
      [st_uid], and [st_gid] in addition to device, inode, size, and mtime.
      Permission changes ([chmod 000]), ownership changes, and kind
      replacements invalidate cached entries even when size and mtime match. *)
  type version

  val version_of_stats : Unix.stats -> version
  val stat_regular : string -> version option
  val lstat_regular : string -> version option
  val lstat_any : string -> version option
  val same_version : version -> version -> bool

  val settled : now:float -> version -> bool
  (** Whether the file's last change is far enough before [now] that a later
      change gets a different version. File clocks move in steps, so two
      writes within one step leave the same times, and a value read between
      them would pass for the second. A read that began at [now] saw all of a
      settled version. *)

  type 'a t
  type read_stamp

  val create : ?max_entries:int -> unit -> 'a t
  (** Bounded versioned cache. [max_entries] defaults to [256] and is clamped
      to at least [1]. *)

  val load_regular :
    'a t -> string -> decode:(unit -> ('a, 'e) result) -> ('a, 'e) result
  (** Like {!load}, following symlinks via [Unix.stat] and caching only regular
      files ([Unix.S_REG]) whose full {!version} was {!settled} when the read
      began and matches after [decode]. Errors, missing paths, and non-regular
      entries are never kept and drop any stale cached entry for [path]. *)

  val keep_written : 'a t -> string -> 'a -> unit
  (** The outer {!keep_written}, for a cache read with {!load_regular}. The
      caller has just replaced [path] with a new file, and no other writer can
      reach [path] until this returns. *)

  val load_lstat_regular :
    ?force:bool -> ?on_hit:(unit -> unit) -> 'a t -> string -> decode:(unit -> ('a, 'e) result) -> ('a, 'e) result
  (** Like {!load_regular}, inspecting [path] with [Unix.lstat] so symbolic
      links are never followed or cached. [force] evicts the cached value and
      decodes directly. [on_hit] runs outside the lock before returning a hit. *)

  val load_directory :
    'a t -> string -> decode:(unit -> ('a, 'e) result) -> ('a, 'e) result
  (** The same for what [decode] read from the directory at [path], such as its
      names. Adding, renaming or removing an entry changes the directory's
      version; writing to a file inside it does not. A symbolic link and
      anything else that is not a directory is decoded on each call. *)

  val find_regular : 'a t -> string -> 'a option
  (** Fast-path lookup for a regular file via [Unix.stat]: returns [Some value]
      only when [path] is currently [Unix.S_REG] and its full {!version}
      matches a published entry. Does not run a decoder or mutate the table. *)

  val stamp_regular : 'a t -> string -> read_stamp option
  (** Capture the current invalidation epoch and regular-file {!version} before
      reading [path] manually. Pair with {!remember_regular} after a successful
      decode. [None] when what this read finds must not be kept: [path] is not
      a regular file, or its version is not {!settled}. *)

  val remember_regular : 'a t -> string -> read_stamp -> 'a -> unit
  (** Publish [value] for [path] only when [stat_regular path] still matches
      [stamp] and no {!forget} or {!clear} occurred since [stamp] was captured.
      Detaches any older in-flight slot for [path]. *)

  val forget : 'a t -> string -> unit
  (** Drop any cached entry for [path], advance the invalidation epoch, and
      prevent older in-flight decodes from publishing. *)

  val clear : 'a t -> unit
  (** Drop all cached entries, advance the invalidation epoch, and detach all
      in-flight slots. *)

  (** A value read from several files and directories. *)
  module Paths : sig
    type seen
    (** What stood at each of some paths: a version, or nothing. *)

    val see : started:float -> string list -> seen option
    (** [started] is a time taken before the paths were chosen. [None] when a
        value read from these paths now must not be kept: one is a symbolic
        link or a special file, cannot be examined, or was not {!settled} at
        [started]. *)

    val unchanged : seen -> bool
    (** Whether each path still holds what it held. *)

    type ('key, 'a) t

    val create : ?max_entries:int -> unit -> ('key, 'a) t
    (** At most [max_entries] keys, [256] when it is left out. *)

    val load :
      ('key, 'a) t
      -> 'key
      -> paths:(unit -> string list option)
      -> decode:(unit -> ('a, 'e) result)
      -> ('a, 'e) result
    (** The value kept for the key while every path it was read from is
        {!unchanged}, and [decode ()] otherwise. [paths] names all of them,
        with a directory for each list of names the value depends on; a file
        that may appear later is named although it is missing. An [Error] is
        not kept, nor is a value for which [paths] answers [None].
        Concurrent misses for the same key may each run [paths ()] and
        [decode ()]. *)

    val forget : ('key, 'a) t -> 'key -> unit
    (** Drop what is kept for the key. A writer calls it after it writes. *)
  end
end
