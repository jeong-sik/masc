(** The scheduling priority of the threads of the server and of the DOS and MSX
    workers.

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
  | Kept
      (** Nothing changed. The process was started with a priority of its own
          (nice, taskpolicy, launchd), or macOS did not give the calling
          thread this one. *)
  | Refused of Unix.error
      (** Nothing changed. [ENOSYS]: this macOS does not tell a process of its
          new threads. *)

val raise_all : unit -> outcome
(** On macOS, gives the calling thread and every thread the process starts
    later one fixed priority. It is above that of ordinary processes and below
    that of the main threads of the application a person is looking at. A
    program this process executes keeps the ordinary priority.

    Call it before the process starts its first thread or domain: a thread
    that is already running keeps its priority. *)

val log_outcome : outcome -> unit
(** Writes to the log what {!raise_all} answered. A server that keeps its log
    in a file opens the file after {!raise_all} and calls this then. A worker
    writes it to stderr, and the server keeps each line of that in its log. *)
