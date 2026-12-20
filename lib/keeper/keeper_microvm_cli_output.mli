(** Complete stdout from actual microVM CLI execution. Bounded process previews
    never establish facts or absence. Raw stdout is secret-bearing. *)

type error =
  { reason : Process_output_capture.stdout_error
  ; status : Unix.process_status option
      (** [None] when reserving output failed before the runner was called.
          A runner status includes synthesized setup failures. It proves
          neither child creation nor complete output. *)
  }

val read : timeout_sec:float -> argv:string list -> (Unix.process_status * string, error) result
(** Reserve an unlinked private descriptor before starting any command.
    Only confirmed EOF establishes a complete result. Nonzero exits may
    carry complete stdout. Unix fallback previews cannot. Temporary storage
    belongs to the process capture, including on cancellation. *)

val read_with_environment :
  ?timeout_sec:float -> stdout_limit:int -> env:string array ->
  cwd:string -> argv:string list -> unit -> (Unix.process_status * string, error) result
(** Read with an explicit environment and cwd. Requires Eio. A result over
    [stdout_limit] is unavailable. Stderr is drained separately and discarded. *)

val error_message : error -> string
(** Includes no stdout, stderr, argv, capture paths or raw errors. *)
