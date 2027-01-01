(** Run exactly one argv with a complete stdout capture. *)

val run :
  ?cwd:string -> ?input:string -> string list ->
  (Unix.process_status * string * string, string) result
(** A short station protocol exchange. The executable is the first
    argument. Omit [input] to send EOF immediately and [cwd] to use the
    process runner's working directory. Return the actual child status,
    complete stdout and bounded stderr. A launch failure, incomplete
    capture or expired greeting deadline is an error. *)

val checkout : env:string array -> string list -> (Unix.process_status * string, string) result
(** Git and the release record helper use a controlled environment.
    Repository operations have no station greeting deadline. *)
