(** What ended an Execute dispatch. A nonzero exit or signal is an observed
    result. The Keeper must be able to read it and choose the next action. *)

type t = {
  command_result : Keeper_command_result.t;
      (** The dispatcher's observation, before projecting a Unix status. *)
  ok : bool;
      (** True only when the command reported exit zero. *)
  status : Yojson.Safe.t;
      (** The status displayed in the payload. *)
  timeout_fields : (string * Yojson.Safe.t) list;
      (** The limit and its source, only for an observed deadline. A program
          that exits 124 on its own has no timeout fields. *)
}

val of_completion
  :  completion:Masc_exec.Exec_dispatch.completion
  -> timeout_budget:Keeper_tool_execute_input.timeout_budget
  -> t
(** Project a dispatch result without changing tool disposition. *)
