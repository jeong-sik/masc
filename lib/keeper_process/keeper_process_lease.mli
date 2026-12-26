(** The lease of one Keeper process: a kernel lock on a file of its own.

    The process that holds it is the only writer of that Keeper's files. The
    kernel drops the lock when the process ends, however it ends, and no
    process it started inherits it, so a lease nobody holds means that the last
    writer has exited.

    The lock is a POSIX record lock: it ends when its process closes any
    descriptor of the file. Only this module opens the file. *)

type error = string

val record_socket : path:string -> socket:string -> (unit, error) result
(** Write where the next holder will listen. The server writes it while nobody
    holds the lease, before it starts the process, so a held lease always names
    the socket of its holder. *)

type taken =
  | Taken  (** Held until this process ends. *)
  | Held_by_another

val take : path:string -> (taken, error) result
(** Take the lease for this process. *)

type owner =
  { pid : int  (** As the kernel names it. *)
  ; socket : string
  }

val owner : path:string -> (owner option, error) result
(** The process that holds the lease now. [None] when no process holds it. *)

val recorded_socket : path:string -> (string option, error) result
(** The last recorded address, whoever holds the lease now. *)

val ask_holder_to_end : path:string -> (unit, error) result
(** SIGTERM to the process that holds the lease now, if one does. *)

val await_free : path:string -> (unit, error) result
(** Sleep in the kernel until no process holds the lease. Blocks the calling
    system thread. *)
