(** The files an [fs_watch] watch follows under a directory, and the
    signals two scans in a row make ([validate_fs_glob_pattern],
    [scan_directory_snapshot] and [diff_fs_snapshots] of [detectors.py],
    with the glob of Python 3.14's [pathlib]). The directory is read
    through {!tree}, which the caller backs with the file system; polling
    stays with the caller. *)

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

val glob : string -> (glob, glob_error) result
(** Differs from Python on purpose: [No_part] and [Names_directories] are
    refused here. Python accepted both; the first made the watch fail at
    its first scan, and the second watched nothing, as a scan keeps only
    files. *)

type file = { size : int; modified : float  (** Seconds, as [lstat] gave them. *) }

type entry =
  | Directory
  | File of file  (** A regular file. *)
  | Other  (** A symbolic link, whatever it points to, or anything else. *)

type tree = {
  lstat : string list -> entry option;
      (** The entry at a path below the directory, not following its last
          part when it is a link; [None] when there is none. *)
  read_dir : string list -> (string * entry) list option;
      (** A directory's names, without [.] and [..], each with
          {!lstat}'s answer; [None] when it cannot be read. *)
}
(** The watched directory, already resolved. A path is its parts from the
    directory down; {!scan} asks only for paths whose every part but the
    last is a directory, so no link is ever followed. *)

type snapshot

val scan : tree -> glob -> snapshot
(** The regular files whose path matches the glob, through directories
    only: what [scan_directory_snapshot] kept of [Path.glob]'s results.
    Part by part: [**] stands for the directory and every directory
    under it; exact text is looked up with [lstat], so a file system that
    ignores case finds it in any case and the path keeps the glob's; a
    pattern is matched against each name [read_dir] gives.

    Differs from Python on purpose: a name that is not UTF-8 never
    matches. Python matched it as text with lone surrogates, which the
    signal then wrote as [\udcXX] escapes. *)

val files : snapshot -> (string * int) list
(** Each file's path, its parts joined by [/], with its size, in path
    order. *)

type change =
  | Created of { path : string; size : int }
  | Modified of { path : string; size : int }
      (** Its size or modification time changed.

          Differs from Python on purpose, for want of a choice: the time
          is the float [lstat] gives OCaml, about a quarter of a
          microsecond apart at today's dates. Python compared
          nanoseconds. *)
  | Deleted of { path : string }

val diff : previous:snapshot -> snapshot -> change list
(** Files created or modified, in path order, then files deleted, in path
    order.

    Differs from Python on purpose: Python listed them in the order the
    file system gave the names. *)

val signal : directory:string -> change -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [fs_watch] signal, without [trigger_kind] and [observed_at]:
    [directory], [event] ([created], [modified] or [deleted]), [path], and
    [size] unless deleted. *)
