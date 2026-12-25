(** Whether a host program answers. The checks of the browser, PDF and
    presentation tools ask here and word the readiness JSON themselves. *)

type answer =
  | Answered of string  (** It exited 0; what it printed on both streams. *)
  | Not_answered of { status : Unix.process_status; detail : string }

val version : string -> flag:string -> answer
(** Runs the program with its version flag, for at most ten seconds, under the
    scrubbed subprocess environment, so a server token never reaches it. *)

val process_to_json : Unix.process_status -> Yojson.Safe.t
(** How the process ended: one of [exit_code], [signal] and
    [stopped_signal]. *)
