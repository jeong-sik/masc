(** Synchronous foreground execution. Only the parent's pipe ends are
    nonblocking. Adjacent programs exchange bytes directly through the OS. *)

type stage =
  { program : string
  ; arguments : string list
  ; env : string array
  ; cwd : string option
  ; input : string option
  }
(** [arguments] excludes argv[0]. [Some input] replaces the preceding link,
    including [Some ""]. Without a predecessor, [None] gives immediate EOF. *)

type completion =
  | Finished of Unix.process_status list
  | Timed_out of Timeout_origin.t

type capture =
  { completion : completion
  ; stdout : Exec_buffer.t
  ; stderr : string
  }

type failure =
  | Not_started of exn
  | After_start of { during_spawn : string option; cause : exn; stderr : string }

val run :
  deadline:Monotonic_deadline.t option ->
  capture_stderr:bool ->
  first:stage ->
  rest:stage list ->
  (capture, failure) result
(** One deadline, one owner per process group. Only final stdout and each
    stage's stderr are retained, with bounded previews. Stderr is returned
    in stage order or inherited from the parent. An error after any launch
    cannot be reported as refusal to start. Every return relinquishes all
    descriptors and reaps all owned children. *)
