(** The ways a package's records refuse, one tag each. A function names
    the tags it can return, so a caller handles exactly those. *)

type log_error = [ `Log_error of string ]
(** The log or a kept body cannot be read as this package's history. A log
    that cannot be read refuses every write. *)

type invalid_result = [ `Invalid_result of string ]
(** A delivered result this package cannot consume. It is not accepted, so
    the host keeps it and shows the failed delivery. *)

type invalid_binding = [ `Invalid_binding of string ]
(** The installation's binding does not name what a session reads. *)

type io_error = [ `Io_error of string ]
(** The file system refused an open, read, write, sync or rename. *)

type t = [ log_error | invalid_result | invalid_binding | io_error ]

val message : [< t ] -> string
(** The words of the refusal, without its tag. *)
