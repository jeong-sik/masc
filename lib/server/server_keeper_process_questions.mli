(** The questions a chat turn asks about its Tool calls, for a Keeper in a
    process of its own.

    The turn waits in the Keeper's process, whose registry decides which answer
    wins. The server shows the questions, takes the answers and keeps the ones
    that come after the wait: a process that ended leaves its questions there. *)

(** {1 In the Keeper's process} *)

val ask_the_server : Server_keeper_process_link.t -> unit
(** Answers that came late are taken from the server, and questions that nobody
    answered in time are kept there. *)

val open_now : base_path:string -> keeper_name:string -> Yojson.Safe.t list

val settle :
  base_path:string ->
  keeper_name:string ->
  Keeper_process_wire.answer ->
  Keeper_process_wire.question_settlement

(** {1 In the server} *)

val of_wire : Yojson.Safe.t list -> (Keeper_tool_question.t list, string) result
val decision_to_wire : Keeper_tool_approval_registry.decision -> Keeper_process_wire.decision

val settlement_of_wire :
  Keeper_process_wire.question_settlement -> Keeper_tool_approval_registry.settlement

val take :
  base_path:string -> keeper_name:string -> Yojson.Safe.t -> Keeper_process_wire.call_answer

val timed_out :
  base_path:string -> keeper_name:string -> Yojson.Safe.t -> Keeper_process_wire.read_answer

val asked : base_path:string -> keeper_name:string -> Keeper_tool_question.t -> unit
(** The process asks this now: what it asked before about the same call is
    withdrawn. *)

val keep : base_path:string -> keeper_name:string -> Keeper_tool_question.ask -> unit
(** Nobody waits for the answer to this question any more. One that comes counts
    for the same call made again. *)
