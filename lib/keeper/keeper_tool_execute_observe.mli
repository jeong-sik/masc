(** The observe stage of a [tool_execute] call.

    Between the gate's tables and its judge sits one run of the request
    inside the executor's box. [Observe] refuses writes outside a scratch
    and sockets; [Guest_local] permits guest writes but refuses sockets.
    This module owns that run for one call. It
    resolves where the box is ({!Keeper_sandbox_shell_ir_target.observe_route}),
    dispatches the same Shell IR the real call would dispatch, and turns what
    came back into the gate's {!Keeper_gate.observation}. A settled run's
    output travels with the decision because it {e is} the call's result: the gate that
    allows on {!Keeper_gate.Observed_in_box} must not run the call again.

    The stage is a value the gate calls at most once, at the one point where
    it would otherwise pay the judge; a caller that never reaches that point
    never resolves the route, so an always-allowed keeper spends no box run
    and no guest acquisition. *)

type t

val create
  :  execution_evidence:(unit -> Keeper_sandbox_remote.execution_observation list)
  -> route:(unit -> Keeper_sandbox_shell_ir_target.observe_route)
  -> dispatch:
       (Masc_exec.Sandbox_target.t
        -> ( Masc_exec.Exec_dispatch.dispatch_result
           , Keeper_tooling.Execute_shell_ir.dispatch_error )
           result)
  -> t
(** [route] says where the box is for this call; [dispatch] runs the call's
    Shell IR against a sandbox target and is what the real dispatch would do
    with the same target, output streaming aside. *)

val observe : t -> unit -> Keeper_gate.observation
(** Return the payload's actual status/output only when every dispatched stage
    acknowledged the requested enforced box. Nonzero exits are results, not
    implicit permission requests. Every stage's receipt is read. When every
    stage's box could not be built the answer is
    {!Keeper_gate.Observed_refused} with the first kind the child named, and
    nothing started. When some stage's box applied and another stage's box
    could not be built it is
    {!Keeper_gate.Observed_partly_refused}. A missing receipt is
    {!Keeper_gate.Observation_unavailable}. This does not prove that no syscall was denied, and never
    authorizes replay outside the box. *)

val dispatch_authorized
  :  source:Keeper_gate.authorization_source
  -> on_output_chunk:([ `Stdout of string | `Stderr of string ] -> unit)
  -> dispatch:
       (unit
        -> ( Masc_exec.Exec_dispatch.dispatch_result
           , Keeper_tooling.Execute_shell_ir.dispatch_error )
           result
           option)
  -> ( Masc_exec.Exec_dispatch.dispatch_result
     , Keeper_tooling.Execute_shell_ir.dispatch_error )
     result
     option
(** Return an already executed boxed result and emit its captured streams,
    or perform a dispatch authorised by another source. There is no missing
    boxed-result fallback: the authorization carries that result. [dispatch]
    answers [None] for a call that was withdrawn before it started. A boxed call
    has run, so its result is returned even if the call was withdrawn since. *)

val outcome : t -> Keeper_gate.observation option
(** What {!observe} answered the gate, [None] until the gate asked. A caller
    whose request was deferred reads a refusal here to tell the keeper what
    the box refused, with the same bytes the judge sees. *)
