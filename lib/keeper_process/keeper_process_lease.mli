(** The lease of one Keeper process: a kernel lock on a file of its own.

    Whoever holds it is the only writer of that Keeper's files. The server takes
    it before it starts the process and hands it over with the descriptor, so
    there is no moment at which a process that was started has no lease: a server
    that dies anywhere in between leaves the lease free or with the process.

    The lock belongs to the open file ({!Storage_file_lock}). It ends when the
    last copy of the descriptor closes, which the kernel does for a process that
    ends, however it ends. Only the process keeps a copy, and nothing it starts
    inherits one. *)

type error =
  { path : string
  ; call : string
  ; cause : Unix.error
  }

val error_to_string : error -> string

type t
(** The lock, held through a descriptor of this process. *)

type taken =
  | Taken of t
  | Held_by_another

val take : path:string -> (taken, error) result
(** Does not wait. *)

val is_held : path:string -> (bool, error) result
(** Whether some process holds it now. A file that is not there is held by
    nobody. *)

val descriptor : t -> Unix.file_descr
(** To give to the process that is started. *)

val drop : t -> unit
(** Close this process's copy. The lease is free unless another process has
    one. *)

type received =
  | Received of t
  | Not_the_lease  (** Another file than the one at the path, or not locked. *)

val receive : path:string -> Unix.file_descr -> (received, error) result
(** In the process that was started: make the descriptor it was given its lease.
    The descriptor is copied, and stays the caller's. *)

val is_at : t -> path:string -> (bool, error) result
(** Whether the lease is still the file at the path. When it is not, the lock
    keeps nobody out any more. *)
