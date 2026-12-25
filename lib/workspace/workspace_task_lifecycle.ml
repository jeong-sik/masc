(* Pure lifecycle rules (unique mutation target, claim, transitions, cancellation,
   verdict provenance/matching, and rejection focus) are proved in
   proofs/task_lifecycle/TaskLifecycleLaws.v and extracted to
   Workspace_task_lifecycle_laws. This module owns string trimming/emptiness
   normalization and total constructor bijections with Masc_domain types. *)

module Laws = Workspace_task_lifecycle_laws

let candidate task_id (task : Masc_domain.task) =
  String.equal (String.trim task.id) task_id
;;

let find_for_update ~task_id tasks =
  let open Result.Syntax in
  let* task_id = Workspace_utils_ops.validate_task_id_r task_id in
  match Laws.locate (candidate task_id) tasks with
  | Laws.Missing -> Ok None
  | Laws.Unique task when String.equal task.id task_id -> Ok (Some task)
  | Laws.Unique _ | Laws.Ambiguous ->
    Error
      (Masc_domain.Task
         (Masc_domain.Task_error.InvalidState
            (Printf.sprintf "Backlog contains duplicate rows or an alias for task %s." task_id)))
;;

let require_for_update ~task_id tasks =
  match find_for_update ~task_id tasks with
  | Ok (Some task) -> Ok task
  | Ok None -> Error (Masc_domain.Task (Masc_domain.Task_error.NotFound task_id))
  | Error _ as error -> error
;;

let replace_task (updated : Masc_domain.task) tasks =
  List.map (Laws.replace_if_selected (candidate updated.id) updated) tasks
;;

type invalid =
  | Verification_submission_required
  | Verification_pending_verdict
  | Current_owner_required of { current_assignee : string }
  | Claim_required
  | Invalid_transition

type verdict_invalid =
  | Verdict_authority_identity_required
  | Verdict_rejection_reason_required
  | Verification_id_mismatch of { expected : string; actual : string }
  | Not_awaiting_verdict

type decision =
  { new_status : Masc_domain.task_status
  ; set_current : string option
  }

type claim_resolution =
  | Worker_claim of
      { claimed_status : Masc_domain.task_status
      ; final_status : Masc_domain.task_status
      }
  | Start_owned of Masc_domain.task_status
  | Self_owned
  | Held_by_other of string
  | Held_terminal of Masc_domain.task_status
  | Held_pending_verdict of { verification_id : string }

type verdict_decision =
  { decision : decision
  ; authority : Masc_domain.completion_authority
  ; producer : string
  ; verification_id : string
  }

let option_of_non_empty value = if String.equal value "" then None else Some value

let status_to_laws : Masc_domain.task_status -> (string, string, string, string) Laws.status =
  function
  | Masc_domain.Todo -> Laws.Todo
  | Masc_domain.Claimed { assignee; claimed_at } -> Laws.Claimed (assignee, claimed_at)
  | Masc_domain.InProgress { assignee; started_at } -> Laws.InProgress (assignee, started_at)
  | Masc_domain.AwaitingVerification { assignee; started_at; submitted_at; verification_id } ->
    Laws.AwaitingVerification (assignee, started_at, submitted_at, verification_id)
  | Masc_domain.Done { assignee; completed_at; notes } ->
    Laws.Done (assignee, completed_at, notes)
  | Masc_domain.Cancelled { cancelled_by; cancelled_at; reason } ->
    Laws.Cancelled (cancelled_by, cancelled_at, reason)
;;

let status_of_laws : (string, string, string, string) Laws.status -> Masc_domain.task_status =
  function
  | Laws.Todo -> Masc_domain.Todo
  | Laws.Claimed (assignee, claimed_at) -> Masc_domain.Claimed { assignee; claimed_at }
  | Laws.InProgress (assignee, started_at) -> Masc_domain.InProgress { assignee; started_at }
  | Laws.AwaitingVerification (assignee, started_at, submitted_at, verification_id) ->
    Masc_domain.AwaitingVerification { assignee; started_at; submitted_at; verification_id }
  | Laws.Done (assignee, completed_at, notes) ->
    Masc_domain.Done { assignee; completed_at; notes }
  | Laws.Cancelled (cancelled_by, cancelled_at, reason) ->
    Masc_domain.Cancelled { cancelled_by; cancelled_at; reason }
;;

let action_to_laws : Masc_domain.task_action -> Laws.action = function
  | Masc_domain.Claim -> Laws.Claim
  | Masc_domain.Start -> Laws.Start
  | Masc_domain.Done_action -> Laws.Done_action
  | Masc_domain.Cancel -> Laws.Cancel
  | Masc_domain.Release -> Laws.Release
  | Masc_domain.Submit_for_verification -> Laws.Submit_for_verification
;;

let invalid_of_laws : string Laws.invalid -> invalid = function
  | Laws.Verification_submission_required -> Verification_submission_required
  | Laws.Verification_pending_verdict -> Verification_pending_verdict
  | Laws.Current_owner_required current_assignee ->
    Current_owner_required { current_assignee }
  | Laws.Claim_required -> Claim_required
  | Laws.Invalid_transition -> Invalid_transition
;;

let verdict_invalid_of_laws : string Laws.verdict_invalid -> verdict_invalid = function
  | Laws.Verdict_authority_identity_required -> Verdict_authority_identity_required
  | Laws.Verdict_rejection_reason_required -> Verdict_rejection_reason_required
  | Laws.Verification_id_mismatch (expected, actual) ->
    Verification_id_mismatch { expected; actual }
  | Laws.Not_awaiting_verdict -> Not_awaiting_verdict
;;

let decision_of_laws (d : (string, string, string, string, string) Laws.decision) : decision =
  { new_status = status_of_laws d.new_status; set_current = d.set_current }
;;

let outcome_to_result ~ok ~err = function
  | Laws.Ok_out v -> Ok (ok v)
  | Laws.Err_out e -> Error (err e)
;;

let decide_operator_cancel ~operator_id ~task_status ~now ~reason =
  Laws.decide_operator_cancel
    operator_id
    (status_to_laws task_status)
    now
    (String_util.option_trim reason)
  |> outcome_to_result ~ok:decision_of_laws ~err:invalid_of_laws
;;

let resolve_claim ~same_actor ~auto_start ~agent_name ~now (task : Masc_domain.task) =
  match Laws.resolve_claim same_actor auto_start agent_name now (status_to_laws task.task_status) with
  | Laws.Worker_claim (claimed, final) ->
    Worker_claim { claimed_status = status_of_laws claimed; final_status = status_of_laws final }
  | Laws.Start_owned st -> Start_owned (status_of_laws st)
  | Laws.Self_owned -> Self_owned
  | Laws.Held_by_other holder -> Held_by_other holder
  | Laws.Held_terminal st -> Held_terminal (status_of_laws st)
  | Laws.Held_pending_verdict verification_id -> Held_pending_verdict { verification_id }
;;

let decide
      ~new_verification_id
      ~same_agent
      ~agent_name
      ~task_id
      ~task_status
      ~action
      ~now
      ~notes:_
      ~reason
  =
  Laws.decide
    new_verification_id
    same_agent
    agent_name
    task_id
    (status_to_laws task_status)
    (action_to_laws action)
    now
    reason
  |> outcome_to_result ~ok:decision_of_laws ~err:invalid_of_laws
;;

let verdict_to_laws : Masc_domain.completion_verdict -> Laws.verdict_input = function
  | Masc_domain.Verdict_approved -> Laws.Verdict_approved
  | Masc_domain.Verdict_rejected { reason; flaws = _ } ->
    Laws.Verdict_rejected (not (String.equal (String.trim reason) ""))
;;

let decide_verdict
      ~(authority : Masc_domain.completion_authority)
      ~(verdict : Masc_domain.completion_verdict)
      ~task_id
      ~verification_id:expected_verification_id
      ~(task_status : Masc_domain.task_status)
      ~now
      ~notes
  =
  Laws.decide_verdict
    (Masc_domain.completion_authority_has_identity authority)
    String.equal
    (verdict_to_laws verdict)
    task_id
    expected_verification_id
    (status_to_laws task_status)
    now
    (option_of_non_empty notes)
  |> outcome_to_result
       ~ok:(fun (vd : (string, string, string, string, string) Laws.verdict_outcome) ->
         { decision = decision_of_laws vd.vd_decision
         ; authority
         ; producer = vd.vd_producer
         ; verification_id = vd.vd_verification_id
         })
       ~err:verdict_invalid_of_laws
;;

let retires_rejection action = Laws.Rejection.retired_by (action_to_laws action)

type ('obligation, 'evidence) evidence_step =
      ('obligation, 'evidence) Laws.Reading.step =
  | Commit of ('obligation * 'evidence) option
  | Read of 'obligation
  | Overtaken

let evidence_step ~same ~read ~needed = Laws.Reading.next same read needed
let version_stands ~at_version ~unchanged = Laws.Reading.version_stands at_version unchanged

let can_stage_verdict ~task_id decided approvals =
  let present value = not (String.equal (String.trim value) "") in
  Laws.can_stage_verdict
    (fun (pending : Masc_domain.pending_completion_approval) ->
      String.equal (String.trim pending.task_id) task_id)
    (present decided.producer)
    (present decided.verification_id)
    approvals
;;

let focus_after_rejection ~producer ~rejected_task ~current_task ~tasks =
  let current_task = Option.bind current_task (fun id ->
      Result.to_option (Workspace_utils_ops.validate_task_id_r id)) in
  let projected =
    List.map (fun (task : Masc_domain.task) -> (task.id, status_to_laws task.task_status)) tasks
  in
  Laws.focus_after_rejection
    String.equal
    String.equal
    String.trim
    producer
    rejected_task
    current_task
    projected
;;

let valid_next_actions ~same_agent ~task_status =
  let same_agent_pred _ = same_agent in
  let try_action action =
    match
      decide
        ~new_verification_id:(fun () -> "")
        ~same_agent:same_agent_pred
        ~agent_name:""
        ~task_id:""
        ~task_status
        ~action
        ~now:""
        ~notes:"preview"
        ~reason:(Some "preview")
    with
    (* An action the FSM admits but that leaves the status where it is -- Claim
       on a Task you already hold, Start on one already started, Release on a
       Todo, Cancel on a Cancelled one -- is not a next action. It is accepted
       so a repeat is idempotent rather than an error, which is a different
       question from "what can you do from here". *)
    | Ok { new_status; _ } -> new_status <> task_status
    | Error _ -> false
  in
  List.filter try_action Masc_domain.all_task_actions
;;
