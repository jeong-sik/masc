(** The files an [fs_watch] watch follows under a directory, and the
    signals two scans in a row make ([validate_fs_glob_pattern],
    [scan_directory_snapshot] and [diff_fs_snapshots] of [detectors.py],
    with the glob of Python 3.14's [pathlib]). The directory is read
    through {!type-tree}, which the caller backs with the file system;
    polling stays with the caller. *)

type glob
(** A pattern relative to the watched directory: parts between [/], each
    [**] (any number of directories), text without [*], [?] or [[] (that
    name exactly), or a shell pattern for one name, as [fnmatch] reads it.
    Empty parts and [.] parts are dropped. *)

type glob_error =
  | Empty
  | Holds_nul
  | Not_utf8
  | Absolute  (** Starts with [/] or [\\]. *)
  | Parent_traversal  (** A [..] part, [\\] counting as a separator. *)
  | No_part  (** Only [/] and [.]. *)
  | Names_directories  (** Ends with [/], so it can name only directories. *)
  | Name_too_long
      (** A part without [*], [?] or [[] of more than 255 characters: no
          file system holds such a name. Linux allows 255 bytes, macOS
          255 UTF-16 units. *)

val glob : string -> (glob, glob_error) result
(** Differs from Python on purpose: [No_part], [Names_directories] and
    [Name_too_long] are refused here. Python accepted all three; the
    first made the watch fail at its first scan, and the others watched
    nothing, as a scan keeps only files and a name that long is never
    there. *)

type file = { size : int; modified : float  (** Seconds, as [lstat] gave them. *) }

type entry =
  | Directory
  | File of file  (** A regular file. *)
  | Other  (** A symbolic link, whatever it points to, or anything else. *)

type ('directory, 'error) tree = {
  entry : 'directory -> string -> (entry option, 'error) result;
      (** What a name in an open directory is, the name not followed when
          it is a link ([fstatat] with [AT_SYMLINK_NOFOLLOW]); [Ok None]
          when there is none ([ENOENT]), or when the name is longer than
          this file system holds ([ENAMETOOLONG]), so none can be there. *)
  read_dir : 'directory -> ((string * entry) list, 'error) result;
      (** The open directory's names, without [.] and [..], each with
          [entry]'s answer. A name gone before it was looked at is left
          out. *)
  with_child : 'a. 'directory -> string -> ('directory -> 'a) -> ('a option, 'error) result;
      (** The directory a name in an open directory stands for, opened
          without following a link ([openat] with [O_NOFOLLOW] and
          [O_DIRECTORY]), given to the function and closed when it
          returns or raises. [Ok None] when the name is gone or is not a
          directory, a link included ([ENOENT], [ENOTDIR], [ELOOP]). *)
}
(** The watched directory, read through open directories: ['directory]
    is the caller's open directory, ['error] its account of a call that
    failed. Every name is looked up in the open directory that holds it,
    so a directory swapped for a link while a scan runs is never
    followed. *)

type step =
  | Listing  (** A directory could not be opened ([with_child]) or listed ([read_dir]). *)
  | Lookup  (** A name could not be looked up ([entry]). *)

type 'error failure = { path : string; step : step; error : 'error }
(** A place the scan could not read: its path below the watched
    directory, parts joined by [/] (the empty path is the watched
    directory itself), what failed there, and the tree's error. *)

type snapshot

val empty : snapshot
(** No files. Python's first scan was its baseline and made no signal:
    on the first poll, keep the snapshot [diff ~previous:empty] gives and
    send none of its changes. When the first scan fails, the baseline is
    [empty], as Python's [{}] was, and the files a later scan finds come
    as created. *)

type 'error scan = private { found : snapshot; unread : 'error failure list }
(** What one scan read: the files it found, and each place it could not
    read, in path order, one failure a path. Two routes can fail at one
    path at both steps; the [Listing] failure then stands, as it learned
    a directory is there. Keep [unread] as evidence to log or report;
    {!diff} reads it so nothing there looks changed. *)

val scan : ('directory, 'error) tree -> 'directory -> glob -> ('error scan, 'error failure) result
(** The regular files under the open watched directory whose path
    matches the glob, through directories only: what
    [scan_directory_snapshot] kept of [Path.glob]'s results. Part by
    part: [**] stands for the directory and every directory under it;
    exact text is looked up with [entry], so a file system that ignores
    case finds it in any case and the path keeps the glob's; a pattern is
    matched against each name [read_dir] gives.

    Each directory is read at most once for each part of the glob still
    to apply there, so a glob of several [**] costs the directories times
    the parts. A [**] that ends the glob reads each directory once.

    A directory below the watched one that cannot be opened or listed, or
    a name that cannot be looked up, is passed over and named in
    [unread]; the rest of the tree is still read. That covers a tree
    deeper than the process has file descriptors left: the scan holds
    one open directory for each level it is below the watched one, so
    past them [with_child] fails ([EMFILE]) and the deeper directories
    are unread. The scan fails as a whole only when the watched directory
    itself cannot be listed; the caller then keeps the snapshot it had
    and sends no signal for that poll.

    Differs from Python on purpose:
    - Python's glob passed over a place it could not read as if it held
      nothing, so the diff reported every file under it deleted, and
      created again once it could be read. Here those files keep their
      last state until the place can be read. When the watched directory
      itself cannot be listed, Python reported every file deleted; here
      the poll makes no signal.
    - Python opened each directory by its path. Here every name is
      looked up in the open directory that holds it.
    - A name that is not UTF-8 never matches. Python matched it as text
      with lone surrogates, which the signal then wrote as [\udcXX]
      escapes. *)

type change = private
  | Created of { path : string; size : int }
  | Modified of { path : string; size : int }
      (** Its size or modification time changed.

          Differs from Python on purpose, for want of a choice: the time
          is the float [lstat] gives OCaml, about a quarter of a
          microsecond apart at today's dates. Python compared
          nanoseconds. *)
  | Deleted of { path : string }

val diff : previous:snapshot -> 'error scan -> snapshot * change list
(** The snapshot to keep for the next poll, and the changes from
    [previous] to it: files created or modified, in path order, then
    files deleted, in path order. The snapshot holds the files the scan
    found and each previous file it could not read, as it was: those
    under a directory in [unread] ([Listing]), and those at or under a
    name in [unread] ([Lookup]), whose kind the scan never learned. A
    file once at a [Listing] path is gone, as a directory is there now.

    Differs from Python on purpose: Python listed the changes in the
    order the file system gave the names. *)

val signal : directory:string -> change -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [fs_watch] signal, without [trigger_kind] and [observed_at]:
    [directory], [event] ([created], [modified] or [deleted]), [path], and
    [size] unless deleted. *)
