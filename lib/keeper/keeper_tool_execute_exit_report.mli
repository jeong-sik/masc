(** What a finished process's exit status means for the answer.

    Every value below is a function of the status the child exited with, so
    a synthesized {!Unix.process_status} is enough to ask what an exit means;
    no test has to run a real child.

    A nonzero exit or signal is an observed tool result. Treating a failed
    [ls] as a tool failure ended the turn before the Keeper could respond to
    the result (masc#28983). Infrastructure failures keep the failure
    disposition and are handled outside this module. *)

type t = {
  ok : bool;
      (** false for any nonzero exit, signal or stop. The call still
          completed; this says what the child reported. *)
  status : Yojson.Safe.t;  (** the status as the payload carries it *)
  timeout_fields : (string * Yojson.Safe.t) list;
      (** the limit that stopped the call, and whether the caller named it.
          Empty unless the status is a timeout. *)
}

val of_status
  :  status:Unix.process_status
  -> timeout_budget:Keeper_tool_execute_input.timeout_budget
  -> t
(** Read a finished child's status. Total: every status yields a report, and
    none of them is a failure disposition. *)
