(** The scheduling priority of the server's threads.

    macOS starts every thread of a command-line process at priority 31, the
    same as a compiler's or a virtual machine's, and lowers it as the thread
    computes. On a busy host the thread that serves requests then waits for a
    processor longer than it computes. The other threads delay it too: a
    minor collection waits for every domain, and a system thread keeps its
    domain's lock while it waits for a processor.

    A quality-of-service class does not help: in a process without an
    application role it leaves the priority at 31. *)

type outcome =
  | Not_mac  (** Nothing changed. Other systems ask for a privilege. *)
  | Raised
      (** The calling thread has the priority, and each later thread is given it
          as it starts. *)
  | Refused of Unix.error  (** Nothing changed. *)

val raise_all : unit -> outcome
(** On macOS, gives the calling thread and every thread the process starts
    later one fixed priority. It is above that of ordinary processes and below
    that of the main threads of the application a person is looking at. A
    program this process executes keeps the ordinary priority.

    Call it before the process starts its first thread or domain: a thread
    that is already running keeps its priority. *)

val raise_at_start : unit -> unit
(** {!raise_all} for a process that serves a workspace. The server's log says
    what came of it, and the server runs either way. *)
