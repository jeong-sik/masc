(** What a Keeper is told about a call that a patch's tool cable stopped.

    The sentence comes from the managed [keeper.gate_cable.*] prompts. The
    typed answer goes with it, so nobody has to read a fact out of the
    sentence. Nothing waits and nobody is asked: the Keeper chooses what to do
    in the same turn. *)

val failure_class : Keeper_gate.refusal -> Tool_result.tool_failure_class
(** [Dependency_unavailable] when nothing was decided about the call: the judge
    gave no verdict, or its cable changed or could not be read again during the
    judgment. The same call may run when it is made again.
    [Workflow_rejection] otherwise: this exact call does not run now, and a
    changed one may. *)

val message : Keeper_gate.refusal -> string
(** Why the call did not run. The note of a judge that stopped it is in it. *)

val fields : Keeper_gate.refusal -> (string * Yojson.Safe.t) list
(** [gate]: the answer as {!Keeper_gate.decision_to_yojson} writes it. *)

val payload : Keeper_gate.refusal -> string
(** The two together as one JSON object, for a tool that answers with one. *)

val to_execution : Keeper_gate.refusal -> Keeper_tool_execution.t
(** {!payload} as a failure whose effect did not begin. *)
