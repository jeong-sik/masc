(** SSOT for OS-level / runtime error classification surfaced to MASC
    fleet reactors (FD pressure circuit breaker, disk pressure circuit
    breaker, dashboard coverage-gap hint).

    A new named variant is added only when (a) a backend reactor exists
    for the failure mode and (b) a canonical RFC describes the operator
    remediation.  Otherwise the original message is preserved verbatim
    in [Other s] — parse-don't-validate escape hatch, not a catch-all. *)

type t =
  | Fd_exhaustion  (** [Unix.EMFILE] or [Unix.ENFILE]. *)
  | Disk_exhaustion  (** [Unix.ENOSPC]. *)
  | Permission_denied  (** [Unix.EACCES] or [Unix.EPERM]. *)
  | Connection_refused  (** [Unix.ECONNREFUSED]. *)
  | Timeout  (** [Unix.ETIMEDOUT]. *)
  | Other of string  (** Unclassified diagnostic text. *)

(** The errnos MASC acts on, as a closed sum of our own.

    [Unix.error] is a foreign closed variant with far more constructors than
    any call site decides on.  Call sites must not match on its constructors
    with a catch-all arm, because a constructor added by a new OCaml release
    would silently take that arm.  A call site that decides on a few errnos
    matches on [errno] and names each case, so a case added here is a compile
    error at every such site.  A module that needs an answer for every errno
    lists the [Unix.error] constructors itself, without a catch-all arm. *)
type errno =
  | Emfile  (** Per-process file descriptor table is full. *)
  | Enfile  (** System-wide file table is full. *)
  | Enospc  (** No space left on the device. *)
  | Eacces  (** Permission denied. *)
  | Eperm  (** Operation not permitted. *)
  | Enoent  (** No such file or directory. *)
  | Econnrefused  (** Connection refused. *)
  | Etimedout  (** Connection or operation timed out. *)
  | Epipe  (** The reader of a pipe or socket has closed it. *)
  | Eaddrinuse  (** The address is already in use. *)
  | Eaddrnotavail  (** The address is not available on this host. *)
  | Other_errno of Unix.error
      (** Any other errno, carried unchanged so no information is lost. *)

val errno_of_unix_error : Unix.error -> errno
(** Total over [Unix.error]: every constructor is listed in the
    implementation, with no catch-all arm. *)

val errno_of_exn : exn -> errno option
(** [Some _] for [Unix.Unix_error], and for [Fs_compat.Append_io_error]
    when it carries an errno. Also matches the [Eio_unix.Unix_error]
    backend payload Eio nests inside [Eio.Exn.Io] — bare as [Eio.Exn.X] or under the
    [Eio.Fs.E] / [Eio.Net.E] vocabularies, including [Eio.Exn.Multiple_io]
    members; and for the first such member of [Eio.Exn.Multiple].  [None] for
    every other exception. *)

val classify_exn : exn -> t
(** A named class is returned only for a matching errno from [errno_of_exn].
    [Sys_error] and [Failure] diagnostics are retained verbatim in [Other].
    Other unclassified exceptions retain [Printexc.to_string exn] in [Other]. *)

val to_short_tag : t -> string
(** Stable wire-format tag.  Returns one of:
    ["fd_exhaustion"], ["disk_exhaustion"], ["permission_denied"],
    ["connection_refused"], ["timeout"], ["other"]. *)
