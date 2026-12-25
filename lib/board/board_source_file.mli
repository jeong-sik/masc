(** When a refused Board source is read again (#55449, #55465, #55546).

    Every source asks the same two questions: what its cause says of the next
    read, and whether the directory still says what the refusing read saw.
    Only {!inspect} and {!changed_since} touch the file system, with [lstat]
    alone: nothing here opens a file or takes a lock. *)

open Board_types

val inspect : path:string -> Source_file.entries
(** [lstat] of the source's file at [path], of the lock file its transactions
    take ({!Fs_compat.private_jsonl_lock_path}) and of the directory that
    holds both. Of the two files: kind, permission bits, owner, group, device,
    inode, size, modification time, change time and link count. Of the
    directory: kind, permission bits, owner, group, device and inode, without
    its size and times, which every file written beside the source moves. A
    directory that is missing carries its parent instead, up to the nearest
    one that exists, where a transaction would create it. All are taken in
    one call on the system thread {!Fs_compat.Systhread_host.run} picks, or
    in place outside Eio. A missing entry is absent; any other [lstat] error
    is kept as uninspected, and two entries that could not be inspected are
    the same when the error is, so a path that stays unreachable is not a
    change. *)

val changed_since : Source_file.seen -> path:string -> bool
(** Whether the entries at [path] differ from the ones a refusal carries.
    [true] without IO for [Unread]; otherwise one {!inspect}. *)

(** What a refusing cause says of the read after it. *)
type cause =
  | Lasts_while_unchanged
  (** A read of the same three entries meets it again: what the file holds
      (a torn last line, a row that does not decode), what the file or its
      lock file is (not a regular file, a second name, a lock file with the
      wrong mode or marker), who may reach, open and create them ([EACCES],
      [EPERM]), and a base path or workspace directory that is missing,
      replaced or not a directory. *)
  | May_end_unchanged
  (** The entries do not tell whether a read meets it again: another
      writer's lock, an observation another writer made stale, an operation
      that failed for any other errno (no descriptor or lock left, an I/O
      error, an entry that went away between two steps), and an exception
      that carries no errno. *)

val exception_cause : exn -> cause
(** [Lasts_while_unchanged] for an exception that carries [EACCES] or [EPERM]
    ({!System_error_class.errno_of_exn}); [May_end_unchanged] for every other
    errno and for an exception without one. *)

val transaction_cause : Fs_compat.private_jsonl_transaction_error -> cause
(** The cause of a file transaction's error. A failed operation follows its
    exception ({!exception_cause}). *)

val workspace_cause : Board_workspace_binding.rejection -> cause
(** The cause of a refused workspace check. One that raised follows its
    exception ({!exception_cause}). *)

(** What a source's state says about reading it again. A source answers from
    its fields, without IO. *)
type refusal =
  | Not_refused
  (** Never observed, readable, publishing, or holding a write of unknown
      outcome. *)
  | Read_again
  (** Refused for a cause that {!May_end_unchanged}: read again at every
      call. *)
  | Read_again_once_changed of Source_file.seen
  (** Refused for a cause that {!Lasts_while_unchanged}: read again once
      {!changed_since}. *)

val refusal_for : cause -> seen:Source_file.seen -> refusal
(** [Read_again] for {!May_end_unchanged}, whatever the refusal carries;
    [Read_again_once_changed seen] for {!Lasts_while_unchanged}. *)

val still_due : asked:refusal -> refusal -> bool
(** Asked under persistence by a call that found the source due before it
    waited: whether the source is still to be read. [asked] is what the
    source answered then, the other argument what it answers now. A source
    another call read in between is left as that read left it, unless that
    read met a cause that {!May_end_unchanged}. No IO. *)

val contradicts_observation : Fs_compat.private_jsonl_transaction_error -> bool
(** The file is not the one the source observed: another identity, other
    bytes, a torn last line. What holds the observation is then refused and
    read again. A file that is not a regular one is an obstruction and not a
    contradiction. *)

val contradicts_or_obstructs_observation : Fs_compat.private_jsonl_transaction_error -> bool
(** {!contradicts_observation}, or something that is not a regular file is at
    the source's path. *)
