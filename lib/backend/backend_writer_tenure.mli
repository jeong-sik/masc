(** The server that wrote a lock record, named so that a later server can tell
    that it has ended.

    A server takes the BasePath lease before it opens a store and keeps it
    until its process ends. The lease is a kernel lock on one file, and the
    kernel gives it to one process at a time. So a server that holds the lock
    now knows of every other process that wrote a record under the same lock:
    it has ended. No clock, pid or host name is compared. *)

type lease_lock =
  { boot : string
  ; device : int
  ; inode : int
  }
(** The kernel lock of a BasePath lease: the boot of the kernel that keeps it
    ([Kernel_boot.id]), and the lease file as that kernel names it ([st_dev],
    [st_ino]). Two servers of one workspace can both be alive under different
    lease files ([MASC_BASE_PATH_LEASE_DIR]), or under two kernels that share
    a folder. Neither knows of the other's end then, and the locks they name
    differ. A machine that is copied while it runs is not covered: both copies
    keep one boot id, so on one shared folder each takes the other for ended. *)

type t =
  { process : string
  ; lease : lease_lock
  }
(** One process, by an id that no other process has
    ([Build_identity.runtime_instance_id]), while it holds [lease]. The id is
    of the running program: an exec keeps the lease and the pid, and what runs
    after it has another id, because nothing runs on of what was before. *)

val begin_ : t -> unit
(** This process holds the lock [lease] and keeps it until it ends. From here
    on its lock records name this tenure. Only
    [Server_startup_takeover.begin_writer_tenure], which checks the lease, and
    a test that plays a server call it. *)

val end_under : device:int -> inode:int -> unit
(** The lease on this file is about to be given up, so a tenure under it ends.
    A tenure under another file goes on. *)

val current : unit -> t option
(** The tenure of this process. [None] in a program that is not the server of
    a workspace, such as the TUI or a command line tool. *)

val writer_has_ended : t option -> bool
(** Whether the process that wrote a record has ended, given the tenure that
    the record names. [true] only when this process holds the lock that the
    writer held, and is not the writer. [false] when the record names no
    tenure, when this process has none, and when the two name different locks:
    nothing is known of the writer then. *)

val to_json : t -> Yojson.Safe.t

val of_json : Yojson.Safe.t -> t option
(** [None] unless every field is there once and has its type. *)
