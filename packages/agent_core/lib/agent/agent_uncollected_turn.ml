module Scope = Execution_agent_scope
module Writer = Execution_lane_writer
module Journal = Execution_journal

type retirement =
  | Not_uncollected
  | Retired of Execution_event.terminal * Scope.recovery_evidence

type error =
  | Writer_failed of Writer.scope_failure
  | Scope_failed of Scope.error
  | Host_refused of string
  | Raised of exn

let error_to_string = function
  | Writer_failed failure -> "execution writer: " ^ Writer.scope_failure_to_string failure
  | Scope_failed error -> "execution scope: " ^ Scope.error_to_string error
  | Host_refused detail -> "the host did not take the turn over: " ^ detail
  | Raised exn -> "execution writer raised: " ^ Printexc.to_string exn
;;

open Result.Syntax

(* Kept in the journal's terminal for whoever reads the tree; nothing parses it. *)
let cancelled_reason =
  "the host closed a turn its exited writer cut before an answer was collected"
;;

(* A topology the resume functions refuse (a finished root, several open turns,
   a failed frontier) is not the shape closed here.
   It stays as it is, and [Agent.run] meets the same refusal it meets today. *)
let within_shape = function
  | Ok value -> Ok (Some value)
  | Error (Scope.Resume_topology_mismatch _) -> Ok None
  | Error
      (( Scope.Admission_failed _
       | Scope.Mutation_failed _
       | Scope.Invalid_provider_attempt _
       | Scope.Scope_unavailable _
       | Scope.Run_not_found
       | Scope.Agent_identity_mismatch _
       | Scope.Invocation_locator_mismatch
       | Scope.Invalid_tool_result
       | Scope.Bus_observation_failed _
       | Scope.Settlement_failed _ ) as error) -> Error error
;;

let closed_terminal writer locator =
  match Writer.find_run writer (Scope.scope_locator_run_id locator) with
  | Error error -> Error (Scope.Scope_unavailable error)
  | Ok None -> Error Scope.Run_not_found
  | Ok (Some { Journal.status = Journal.Finished terminal; _ }) -> Ok terminal.value
  | Ok (Some { Journal.status = Journal.Running; _ }) ->
    Error (Scope.Resume_topology_mismatch "aborted execution run is still running")
;;

let scope_failed result = Result.map_error (fun error -> Scope_failed error) result

(* The effects are read before anything is closed, so the host's record says
   what the abort will leave. *)
let close writer locator scope ~before_close =
  let* effects = scope_failed (Scope.terminal_recovery_action scope) in
  let* () = Result.map_error (fun detail -> Host_refused detail) (before_close effects) in
  scope_failed
    (let* () =
       Scope.abort scope (Scope.Cancelled { reason = Some cancelled_reason; data = None })
     in
     let* terminal = closed_terminal writer locator in
     let* evidence = Scope.terminal_recovery_evidence scope in
     Ok (Retired (terminal, evidence)))
;;

let judge writer locator ~agent_name ~checkpoint_turn_count ~before_close =
  let* scope = scope_failed (within_shape (Scope.resume_running ~writer ~agent_name locator)) in
  match scope with
  | None -> Ok Not_uncollected
  | Some scope ->
    let* turn = scope_failed (within_shape (Scope.resume_current_turn scope)) in
    (match turn with
     | None | Some (Scope.Resume_turn_absent | Scope.Resume_turn_settled _) ->
       Ok Not_uncollected
     | Some (Scope.Resume_turn_open turn) ->
       let* unanswered = scope_failed (Scope.turn_unanswered turn) in
       if unanswered && Scope.turn_ordinal turn = checkpoint_turn_count
       then close writer locator scope ~before_close
       else Ok Not_uncollected)
;;

let retire ~codec ~dir locator ~agent_name ~checkpoint_turn_count ~before_close =
  match
    Eio.Cancel.protect (fun () ->
      Writer.resume ~codec ~dir (fun ~sw:_ writer ->
        match Writer.await_ready writer with
        | Error failure -> Error (Writer_failed failure)
        | Ok () -> judge writer locator ~agent_name ~checkpoint_turn_count ~before_close))
  with
  | Ok judged -> judged
  | Error failure -> Error (Writer_failed failure)
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception Writer.Callback_failed_after_scope_failure (_, failure) ->
    Error (Writer_failed failure)
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Error (Raised exn)
;;
