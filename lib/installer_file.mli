(** A downloaded installer that masc hands to the system: it must be a private
    file of this process's user, and hold the bytes its publisher named. *)

val digest : string -> (string * int) option
(** The lowercase SHA-256 and the size. [None] when the path is not a regular
    file that only its owner, this process's user, can open; when it cannot be
    read; and when it changed while it was read. *)

type mismatch =
  | Unreadable  (** {!digest} gave nothing. *)
  | Other_bytes

val verify : path:string -> sha256:string -> size:int -> (unit, mismatch) result

val copy : source:string -> out_channel -> size:int -> unit
(** Copies at most [size] bytes.
    @raise Sys_error when the source cannot be read or holds more. *)

val root_staging_directory : unit -> string option
(** Where a root process copies an installer before it runs it. [None] when
    this process is not root. *)
