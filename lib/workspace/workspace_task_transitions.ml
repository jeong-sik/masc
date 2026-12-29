(* * Workspace_task — Task lifecycle: add, claim, transition, complete, cancel, claim_next. *)
open Masc_domain
open! Workspace_utils
open! Workspace_state
open! Workspace_broadcast
open Workspace_backlog
(* Sub-module includes — re-export all bindings from extracted modules. *)
include Workspace_task_classify
include Workspace_task_create
include Workspace_task_claim
(* Typed surface for the idempotent no-op transition (#21065 review).
   Previously the only signal was the "(no-op)" substring in
   the [Ok msg] string, which callers had to sniff with substring matching. *)
type transition_outcome =
  { message : string
  ; noop : bool
  }

(* What a submission puts before an authority, as one look decided it on the
   Task that it saw. *)
type obligation =
  { seen : Masc_domain.task
  ; assignee : string
  ; verification_id : string
  ; follows_rejected_verification_id : string option
  ; claim : Masc_domain.verification_claim
  }

(* A new rejection can put the Task back in progress under the same
   producer, with the same reason and timestamp. The verification being
   answered must still be the one seen before the evidence read. *)
let same_obligation a b =
  let (Masc_domain.Completion_evidence { evidence_refs = refs_a }) = a.claim in
  let (Masc_domain.Completion_evidence { evidence_refs = refs_b }) = b.claim in
  Masc_domain.equal_task_status a.seen.task_status b.seen.task_status
  && Option.equal
       Masc_domain.equal_stored_handoff_context
       a.seen.handoff_context
       b.seen.handoff_context
  && String.equal a.assignee b.assignee
  && String.equal a.verification_id b.verification_id
  && Option.equal String.equal a.follows_rejected_verification_id b.follows_rejected_verification_id
  && List.equal String.equal refs_a refs_b
;;

type verification_submission =
  { task : Masc_domain.task
  ; obligation : obligation
  ; (* Set when the submission superseded a pending one, so the record it
       replaced can be removed after the commit. The task points only at the
       new id; leaving the old file behind would show the dashboard a request
       no task is waiting on. *)
    superseded_verification_id : string option
  }

let log_committed_verification config (history : Patchbay_task_input.verification_history) =
  Workspace_utils_ops.log_event_at config ~at:history.recorded_at history.entry
;;

(* Workspace-visible wording for a committed transition, or [None] when the
   action already reaches readers through a richer channel.

   [claim_task_r] broadcasts "Claimed <id>", but this entry point emitted only
   an activity event, so ownership changes taken through [masc_transition] left
   the workspace message log silent. Measured on the reference workspace:
   53 [task.cancelled] activity events in one month against 0 cancellation
   broadcasts, while the claim path produced 196. An operator reading the
   message log saw tasks get claimed and never saw one end, and a cancellation
   reason reached no reader at all.

   Exhaustive on [task_action]: a new action must state its own wording, or
   state which channel already carries it. [stated_reason] rides along on the
   two actions that stop work in progress — it is the only place the "why"
   reaches a reader who is not polling the backlog.

   The "why" arrives on either of two arguments depending on the entry point.
   [release_task_r] takes no [reason] at all and forwards only
   [handoff_context], so the production release tool — which requires a handoff
   context for a strict release — reached this function with an empty [reason]
   and published a bare "Released <id>", dropping the explanation it was given.
   [Masc_domain.stated_reason] owns that rule. The caller resolves it once and
   passes the result in, so this row prints the sentence the record, the
   committed Task, the transition log row and the activity event print. *)
let transition_broadcast_content ~new_status ~task_id ~(stated_reason : string option)
  : string option
  =
  let with_reason verb =
    match stated_reason with
    | None -> Some (Printf.sprintf "%s %s" verb task_id)
    | Some reason -> Some (Printf.sprintf "%s %s - %s" verb task_id reason)
  in
  (* The message says what happened to the Task, so it is read off the status
     the transition produced rather than the action that asked for it.

     Each status is produced by exactly one action on this path, so nothing
     is lost: [Claimed] only by [Claim], [InProgress] only by [Start], [Todo]
     only by [Release], [Cancelled] only by [Cancel]. A rejection verdict also
     yields [InProgress], but verdicts never reach this function — only the
     agent action path calls it. The idempotent repeats ([Cancel] on [Cancelled],
     [Release] on [Todo]) are filtered as no-ops before this is reached. *)
  match (new_status : Masc_domain.task_status) with
  | Masc_domain.Claimed _ -> Some (claim_broadcast_content ~task_id)
  | Masc_domain.InProgress _ -> Some (Printf.sprintf "Started %s" task_id)
  | Masc_domain.Cancelled _ -> with_reason "Cancelled"
  | Masc_domain.Todo -> with_reason "Released"
  (* A completion submission posts its request, criteria and evidence refs to
     Board through [Verification_protocol.notify_submit_for_verification]; a
     message row would restate a strictly poorer version of that post. *)
  | Masc_domain.AwaitingVerification _ -> None
  (* [Done] never reaches this commit: the lifecycle answers [Done_action] with
     [Verification_submission_required] from every non-terminal status, and
     Done→Done is filtered earlier as a no-op. Completion commits through
     [commit_verdict_r], which posts the verdict to Board. *)
  | Masc_domain.Done _ -> None
;;

type shutdown_task_release_plan =
  | Release_with_handoff of Masc_domain.task_handoff_context
  | Already_receipted of string

type shutdown_task_release = Shutdown_released | Shutdown_receipted

type shutdown_task_release_outcome =
  { task_id : string
  ; backlog_version : int
  ; release : shutdown_task_release
  ; post_commit_error : Masc_domain.masc_error option
  }

type executed_transition =
  { result : transition_outcome Masc_domain.masc_result
  ; task_id : string
  ; backlog_version : int
  }

type prepared_transition =
  | Continue_transition of Masc_domain.task_handoff_context option
  | Observe_shutdown_receipt of string

type committed_terminal =
  { actor : Workspace_hooks.task_terminal_actor
  ; task : Masc_domain.task
  }

(* What a saved change says to others once the backlog lock is released. *)
type announcement =
  { system_broadcast : (string * string) option (* content, sender *)
  ; terminal : committed_terminal option
  ; submission : verification_submission option
  }

type transition_request =
  | Agent_action of { agent_name : string; action : Masc_domain.task_action }
  | Operator_cancel of { operator_id : string }
  | Shutdown_release of
      { agent_name : string
      ; plan : Masc_domain.backlog -> Masc_domain.task -> shutdown_task_release_plan Masc_domain.masc_result
      }

let perform_task_transition
      config
      ~request
      ~task_id
      ?prepare_verification_request
      ?expected_version
      ?(notes = "")
      ?(reason = "")
      ?handoff_context
      ()
  : executed_transition Masc_domain.masc_result
  =
  let notes = Safe_ops.sanitize_text_utf8 notes in
  let reason = Safe_ops.sanitize_text_utf8 reason in
  let agent_name, action, actor_kind =
    match request with
    | Agent_action { agent_name; action } -> agent_name, action, Agent
    | Operator_cancel { operator_id } -> operator_id, Masc_domain.Cancel, Operator
    | Shutdown_release { agent_name; _ } -> agent_name, Masc_domain.Release, Agent
  in
  let module Transaction = struct
    (* What one look at the Task under the backlog lock came to. A look that
       is refused, or fails before it writes the backlog, is an [Error] beside
       these. *)
    type look =
      | Settled of executed_transition
      | Evidence_needed of obligation
      | Raised of Masc_domain.masc_error (* The write may have landed. *)
  end in
  (* The workspace API owns the task FSM, while persistence of the
     verification request remains behind the neutral hook registry. The
     caller may provide an explicit adapter, but omitting it must still use
     the installed runtime adapter; otherwise the FSM would create an
     [AwaitingVerification] state with no request for the system LLM authority
     to inspect. Which transitions need one is decided below from the state
     the lifecycle produced, not from the action that produced it. *)
  let prepare_verification_request =
    match prepare_verification_request with
    | Some prepare -> prepare
    | None ->
      fun ~task_id ~assignee ~verification_id ~claim ->
        (Atomic.get Workspace_hooks.verification_prepare_request_fn)
          config
          ~task_id
          ~assignee
          ~verification_id
          ~claim
  in
  (* One of the two steps of a request, with what it raises as its refusal. *)
  let request_step ~verification_id step =
    let refused detail =
      Error
        (Masc_domain.System
           (Masc_domain.System_error.IoError
              (Printf.sprintf
                 "verification request creation failed before status transition \
                  (task=%s vrf=%s): %s"
                 task_id
                 verification_id
                 detail)))
    in
    match step () with
    | Ok answer -> Ok answer
    | Error detail -> refused detail
    | exception (Eio.Cancel.Cancelled _ as e) -> raise e
    | exception e -> refused (Printexc.to_string e)
  in
  (* Deletes the request of a submission that nothing will commit, and the
     evidence stored for it. This compensation is not a caller's choice, and
     what stops it is logged: the caller already has the refusal to report. *)
  let withdraw { verification_id; _ } =
    let degraded detail =
      Log.TaskState.error
        "verification request compensation degraded task_id=%s verification_id=%s detail=%s"
        task_id
        verification_id
        detail
    in
    match
      (Atomic.get Workspace_hooks.verification_delete_request_fn) config ~verification_id
    with
    | Ok () -> ()
    | Error detail -> degraded detail
    | exception (Eio.Cancel.Cancelled _ as e) -> raise e
    | exception e -> degraded (Printexc.to_string e)
  in
  let open Result.Syntax in
  let* () =
    if not (is_initialized config)
    then Error (Masc_domain.System Masc_domain.System_error.NotInitialized)
    else Ok ()
  in
  let* () =
    match validate_agent_name_r agent_name, validate_task_id_r task_id with
    | Error e, _ -> Error e
    | _, Error e -> Error e
    | Ok _, Ok _ -> Ok ()
  in
  (* What to tell of the change, set once it is known to be saved. *)
  let announcement = ref None in
  (* One look at the Task under the backlog lock. [read] is the evidence read
     since the look before, for a submission. *)
  let look read =
    (* The submission this look began to write, unless the write said that it
       failed. Its review is asked for as the look ends, however it ends: a turn
       that is stopped in a step after the save would leave a Task awaiting a
       review that nobody was asked for. A write that did not land asks in vain,
       because the authority reviews only a Task that it finds awaiting. *)
    let submitting = ref None in
    let ask_for_review () =
      Option.iter
        (fun (task, { assignee; verification_id; _ }) ->
           try
             (Atomic.get Workspace_hooks.verification_submitted_fn)
               config
               ~task
               ~assignee
               ~verification_id
           with
           | exn ->
             (* cancel-guard-ok: the hook leaves a note and wakes the authority,
                so what it raises is its own failure. A cancelled caller keeps
                its own cancellation. *)
             Log.TaskState.error
               "verification authority scheduling degraded after submit commit \
                task_id=%s verification_id=%s detail=%s"
               task_id
               verification_id
               (Printexc.to_string exn))
        !submitting
    in
    Workspace_task_observation.with_backlog_lock config (fun ~record ->
    Fun.protect ~finally:ask_for_review @@ fun () ->
    let writing = ref false in
    try
      match read_backlog_r config with
      | Error msg -> Error (Masc_domain.System (Masc_domain.System_error.IoError msg))
      | Ok backlog ->
        let found = Workspace_task_lifecycle.require_for_update ~task_id backlog.tasks in
        let* () =
          match expected_version with
          | None -> Ok ()
          | Some expected ->
            let unchanged =
              Option.map
                (fun ({ seen; _ }, _) ->
                   match found with
                   | Ok task -> Masc_domain.equal_task seen task
                   | Error _ -> false)
                read
            in
            if
              Workspace_task_lifecycle.version_stands
                ~at_version:(Int.equal backlog.version expected)
                ~unchanged
            then Ok ()
            else
              Error
                (Masc_domain.Task
                   (Masc_domain.Task_error.BacklogVersionConflict
                      { expected; actual = backlog.version }))
        in
        let* task = found in
        let* prepared_transition =
          match request with
          | Agent_action _ | Operator_cancel _ -> Ok (Continue_transition handoff_context)
          | Shutdown_release { plan; _ } ->
            let* planned = plan backlog task in
            (match planned with
             | Already_receipted receipt_id ->
               let* receipt = Workspace_task_lifecycle.find_for_update
                   ~task_id:receipt_id backlog.tasks in
               let invalid_receipt () =
                  Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState
                    "shutdown receipt does not name one canonical Todo Task")) in
               (match receipt with
                | Some candidate ->
                  (match candidate.task_status with
                   | Masc_domain.Todo -> Ok (Observe_shutdown_receipt receipt_id)
                   | Claimed _ | InProgress _ | AwaitingVerification _ | Done _ | Cancelled _ ->
                     invalid_receipt ())
                | None -> invalid_receipt ())
             | Release_with_handoff handoff ->
               (match task.task_status with
                | Masc_domain.Claimed _ | Masc_domain.InProgress _ ->
                  Ok (Continue_transition (Some handoff))
                | Masc_domain.Todo | Masc_domain.AwaitingVerification _
                | Masc_domain.Done _ | Masc_domain.Cancelled _ ->
                  Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState
                    "shutdown release plan does not match the canonical Task state"))))
        in
        match prepared_transition with
        | Observe_shutdown_receipt task_id ->
          Ok (Transaction.Settled
            { result = Ok { message = task_id ^ " shutdown release already receipted"; noop = true }
            ; task_id; backlog_version = backlog.version })
        | Continue_transition handoff_context ->
        let projection_owner =
          match request with
          | Agent_action { agent_name; _ } | Shutdown_release { agent_name; _ } -> Some agent_name
          | Operator_cancel _ -> task_assignee_of_status task.task_status
        in
        let now_ts = Time_compat.now () in
        let now = iso8601_of_unix_seconds now_ts in
        (* The one sentence a stop states, resolved once from this call's
           [reason] and [handoff_context]: a caller may put the whole
           explanation in the summary instead of [reason]. The Cancelled record, the transition log row, the message log and
           the activity event all read this value, so the author's wake and
           the log see one sentence.

           Only this call's arguments. The note already on the Task is the
           previous owner's release summary, kept across the claim so the
           incoming owner can read it; resolving from it would put
           that owner's sentence forward as this owner's reason. *)
        let stated_reason =
          Masc_domain.stated_reason
            ~reason:(Some reason)
            ~handoff_context:
              (Option.map
                 (fun context -> Masc_domain.Handoff_decoded context)
                 handoff_context)
          |> Option.map Safe_ops.sanitize_text_utf8
        in
        let action_s = Masc_domain.task_action_to_string action in
        let* decision =
          let decision = match request with
          | Operator_cancel { operator_id } ->
            Workspace_task_lifecycle.decide_operator_cancel
              ~operator_id ~task_status:task.task_status ~now ~reason:stated_reason
          | Agent_action _ | Shutdown_release _ ->
            Workspace_task_lifecycle.decide
              ~new_verification_id:(fun () ->
                (* The evidence is stored under the id it was read for. *)
                match read with
                | Some ({ verification_id; _ }, _) -> verification_id
                | None -> Random_id.prefixed ~prefix:"vrf-" ~bytes:16)
              ~same_agent:(same_task_actor config agent_name)
              ~agent_name
              ~task_id
              ~task_status:task.task_status
              ~action
              ~now
              ~notes
              ~reason:stated_reason
          in
          match decision with
          | Ok decision -> Ok decision
          | Error
              (Workspace_task_lifecycle.Current_owner_required { current_assignee }) ->
            Error
              (Masc_domain.Task
                 (Masc_domain.Task_error.TransitionRejected
                    { task_id
                    ; requested_agent = agent_name
                    ; task_status = task.task_status
                    ; action
                    ; reason = Masc_domain.Task_error.Current_owner_required { current_assignee }
                    ; valid_next_actions =
                        Workspace_task_lifecycle.valid_next_actions
                          ~same_agent:false ~task_status:task.task_status
                    }))
          | Error Workspace_task_lifecycle.Claim_required ->
            Error
              (Masc_domain.Task
                 (Masc_domain.Task_error.TransitionRejected
                    { task_id
                    ; requested_agent = agent_name
                    ; task_status = task.task_status
                    ; action
                    ; reason = Masc_domain.Task_error.Claim_required
                    ; valid_next_actions =
                        Workspace_task_lifecycle.valid_next_actions
                          ~same_agent:true ~task_status:task.task_status
                    }))
          | Error Workspace_task_lifecycle.Verification_submission_required ->
            Error
              (Masc_domain.Task
                 (Masc_domain.Task_error.InvalidState
                    "Task completion must be submitted for verification; use \
                     submit_for_verification with evidence"))
          | Error Workspace_task_lifecycle.Verification_pending_verdict ->
            Error
              (Masc_domain.Task
                 (Masc_domain.Task_error.InvalidState
                    (Printf.sprintf
                       "Task %s awaits a completion authority's verdict and is not \
                        claimable by any agent (%s included). A Keeper is not a \
                        verifier."
                       task_id
                       agent_name)))
          | Error Workspace_task_lifecycle.Invalid_transition ->
            let assignee_hint, actions_hint =
              match task_assignee_of_status task.task_status with
              | Some a when not (same_task_actor config a agent_name) ->
                Printf.sprintf ", current_assignee=%s" a, ""
              | Some _ | None -> "", next_actions_hint task.task_status
            in
            Error
              (Masc_domain.Task
                 (Masc_domain.Task_error.InvalidState
                    (Printf.sprintf
                       "Invalid transition: %s -> %s (%s, agent=%s%s%s)."
                       (task_status_to_string task.task_status)
                       action_s
                       task_id
                       agent_name
                       assignee_hint
                       actions_hint)))
        in
        let new_status = decision.Workspace_task_lifecycle.new_status in
        let set_current = decision.set_current in
        let backlog_update =
          Workspace_task_transition_executor.build_backlog_update
            ~backlog ~task ~action ~new_status ~handoff_context
        in
        (* An operator stops the Task without authoring its owner's handoff.
           The stored note stays, so nothing was replaced. *)
        let backlog_update =
          match request with
          | Agent_action _ | Shutdown_release _ -> backlog_update
          | Operator_cancel _ ->
            let transitioned_task =
              { backlog_update.transitioned_task with handoff_context = task.handoff_context }
            in
            let backlog = backlog_update.backlog in
            { Workspace_task_transition_executor.transitioned_task;
              replaced_unreadable_handoff = None;
              persisted_handoff_context = None;
              backlog = { backlog with tasks =
                Workspace_task_lifecycle.replace_task transitioned_task backlog.tasks }
            }
        in
        (* The obligation the lifecycle just created, if any: the evidence
           references parsed from the notes and handoff. Keyed on the produced
           state so every path into [AwaitingVerification] writes the record
           the authority reads. *)
        let* needed =
          match backlog_update.transitioned_task.task_status with
          | Masc_domain.AwaitingVerification
              { assignee; verification_id; _ } ->
            (* The handoff this submission authored, not the stored field:
               an exit-class submit replaces the stored value with exactly this
               argument, and the argument is typed readable. *)
            let submitted_handoff =
              backlog_update.persisted_handoff_context
            in
            let has_summary =
              match submitted_handoff with
              | Some context -> String.trim context.Masc_domain.summary <> ""
              | None -> false
            in
            if String.trim notes = "" && not has_summary
            then
              Error
                (Masc_domain.Task
                   (Masc_domain.Task_error.InvalidState
                      "submit_for_verification requires non-empty notes or handoff_context.summary \
                       describing the deliverable and evidence references"))
            else
              let* follows_rejected_verification_id =
                Workspace_task_rejection_outbox.unanswered_verification backlog ~task_id
                |> Result.map_error (fun detail ->
                  Masc_domain.Task (Masc_domain.Task_error.InvalidState detail))
              in
              Ok
                (Some
                   { seen = task
                   ; assignee
                   ; verification_id
                   ; follows_rejected_verification_id
                   ; claim =
                       Masc_domain.Completion_evidence
                         { evidence_refs =
                             Workspace_task_verification
                             .verification_submission_evidence_refs
                               ~handoff:submitted_handoff
                               ~notes
                         }
                   })
          | Masc_domain.Todo
          | Masc_domain.Claimed _
          | Masc_domain.InProgress _
          | Masc_domain.Done _
          | Masc_domain.Cancelled _ -> Ok None
        in
        match
          Workspace_task_lifecycle.evidence_step ~same:same_obligation ~read ~needed
        with
        | Workspace_task_lifecycle.Read obligation ->
          Ok (Transaction.Evidence_needed obligation)
        | Workspace_task_lifecycle.Overtaken ->
          Error
            (Masc_domain.Task
               (Masc_domain.Task_error.TransitionRejected
                  { task_id
                  ; requested_agent = agent_name
                  ; task_status = task.task_status
                  ; action
                  ; reason = Masc_domain.Task_error.Overtaken
                  ; valid_next_actions =
                      Workspace_task_lifecycle.valid_next_actions
                        ~same_agent:true ~task_status:task.task_status
                  }))
        | Workspace_task_lifecycle.Commit submitted ->
        let* () =
          match submitted with
          | None -> Ok ()
          | Some ({ verification_id; _ }, write_request) ->
            request_step ~verification_id (fun () ->
              write_request ~task:backlog_update.transitioned_task)
        in
        if new_status = task.task_status && set_current = None
        then begin
(* Idempotent no-op: status unchanged, skip write/events. Match None explicitly so set_current=Some is never silently dropped. *)
          Log.TaskState.debug "task %s: %s on %s — no-op" task_id action_s
            (task_status_to_string task.task_status);
          Ok (Transaction.Settled
            { result = Ok { message =
                Printf.sprintf
                  "%s already %s (no-op)"
                  task_id
                  (task_status_to_string task.task_status)
            ; noop = true
            }; task_id; backlog_version = backlog.version })
        end
        else (
          let backlog_update =
            if not (Workspace_task_lifecycle.retires_rejection action)
            then backlog_update
            else
              let backlog = backlog_update.backlog in
              { backlog_update with
                backlog =
                  { backlog with
                    pending_completion_rejections =
                      List.filter
                        (fun (pending : Masc_domain.pending_completion_rejection) ->
                          not (String.equal pending.task_id task_id))
                        backlog.pending_completion_rejections;
                    delivered_completion_rejections =
                      List.filter
                        (fun (delivered : Masc_domain.pending_completion_rejection) ->
                          not (String.equal delivered.task_id task_id))
                        backlog.delivered_completion_rejections
                  }
              }
          in
          (* Completion side effects key off the RESULT (Done), not
             the action — a verdict-produced completion arrives through
             [decide_verdict] and never as an agent action, so keying off the
             action would record no duration for it. The value measures from
             the start the status carries ([task_started_at_unix]: claimed_at
             for claimed, started_at for in_progress and
             awaiting_verification). *)
          let completes_task =
            Masc_domain.task_status_is_done new_status
            && not (Masc_domain.task_status_is_done task.task_status)
          in
          let phase_duration_ms () =
            task_duration_ms_since ~now:now_ts task.task_status
          in
          let duration_ms =
            if completes_task
            then phase_duration_ms ()
            else (
              match action with
              | Masc_domain.Cancel -> phase_duration_ms ()
              | Masc_domain.Done_action
              | Masc_domain.Claim
              | Masc_domain.Start
              | Masc_domain.Release
              | Masc_domain.Submit_for_verification -> None)
          in
          let observation = Workspace_hooks.Task_moved
               { task_id
               ; agent_name
               ; action
               ; from_status = task.task_status
               ; to_status = new_status
               ; notes = (if notes = "" then None else Some notes)
               ; reason = (if reason = "" then None else Some reason)
               ; handoff = backlog_update.persisted_handoff_context
               ; duration_ms
               ; authority = None
               } in
          let transition_entry =
            transition_log_event
              ~actor_kind ~agent_name ~task_id ~from_status:task.task_status
              ~to_status:new_status ~action:action_s ~now
              ?follows_rejected_verification_id:(Option.bind submitted
                (fun ((obligation : obligation), _) -> obligation.follows_rejected_verification_id))
              ?assignee:(Masc_domain.task_assignee_of_status task.task_status)
              ?notes:(String_util.option_trim (Some notes)) ?reason:stated_reason
              ?handoff_context:backlog_update.persisted_handoff_context
              ?replaced_unreadable_handoff:backlog_update.replaced_unreadable_handoff
              ()
          in
          let verification_history =
            Option.map
              (fun ((obligation : obligation), _) ->
                (obligation.verification_id,
                 { Patchbay_task_input.recorded_at = now_ts;
                   entry = Safe_ops.sanitize_json_utf8 transition_entry }))
              submitted
          in
          let committed_backlog, after_primary_commit =
            Workspace_task_observation.stage_source ?verification_history
              config backlog_update.backlog observation in
          (* [write_backlog_result] is the atomic commit point for the task
             outcome. A transition into [AwaitingVerification] writes the
             verification record before it (content the verifier reads). An
             [Error] comes before the new backlog is in place, so [settle]
             deletes the record. (The one that does not is a close that fails
             right after. The producer then has to submit again.) An exception,
             here or further on, may come after the commit. The record then
             stays, because an awaiting Task without one has nothing that an
             authority could judge, and its review is asked for
             ([ask_for_review]). The record also stays when the fiber is
             cancelled, because running store I/O inside a cancelled fiber is
             unsafe. The price is a record that no Task points at: the dashboard
             shows it, and [decide_verdict] refuses any verdict carrying its
             id. *)
          writing := true;
          submitting :=
            Option.map
              (fun (obligation, _) -> backlog_update.transitioned_task, obligation)
              submitted;
          let* persistence =
            write_backlog_result ?after_primary_commit config committed_backlog
            |> Result.map_error (fun detail ->
              submitting := None;
              Masc_domain.System (Masc_domain.System_error.IoError detail))
          in
          let terminal =
            if Masc_domain.task_status_is_terminal new_status
               && not (Masc_domain.task_status_is_terminal task.task_status)
            then Some
              { actor = (match request with
                  | Agent_action { agent_name; _ } | Shutdown_release { agent_name; _ } ->
                    Workspace_hooks.Task_terminal_agent agent_name
                  | Operator_cancel { operator_id } ->
                    Workspace_hooks.Task_terminal_operator operator_id)
              ; task = backlog_update.transitioned_task }
            else None
          in
          let system_broadcast =
            transition_broadcast_content ~new_status ~task_id ~stated_reason
            |> Option.map (fun content -> content, agent_name)
          in
          let submission = match submitted with
           | None -> None
           | Some (obligation, _) ->
               Some
                 { task = backlog_update.transitioned_task
                 ; obligation
                 ; superseded_verification_id =
                     (match task.task_status with
                      | Masc_domain.AwaitingVerification
                          { verification_id = superseded; _ } ->
                        Some superseded
                      | Masc_domain.Todo
                      | Masc_domain.Claimed _
                      | Masc_domain.InProgress _
                      | Masc_domain.Done _
                      | Masc_domain.Cancelled _ -> None)
                 }
          in
          announcement := Some { system_broadcast; terminal; submission };
          record observation;
          (* A projection error changes the public result, not what is told of
             the saved change. *)
          let result =
            try
              let run_post_commit label f =
                try f () with
                | Eio.Cancel.Cancelled _ as exn -> raise exn
                | exn ->
                  Log.TaskState.error
                    "task transition committed but projection failed task_id=%s agent=%s action=%s label=%s detail=%s"
                    task_id agent_name action_s label (Printexc.to_string exn)
              in
              protect_backlog_commit_settlement (fun () ->
              (* Clear stale agent task-cache entries AFTER the
                 commit so agents that cache the task don't emit stale broadcasts
                 referencing the old status. *)
              run_post_commit "task_cache" (fun () ->
                Option.iter (fun agent_name ->
                  Task_cache_invariant.clear_stale_agent_task config
                    ~cause:Task_cache_invariant.After_commit
                    ~agent_name ~task_id
                    ~module_name:"transition_task_r") projection_owner);
              run_post_commit "agent_state" (fun () ->
              Option.iter (fun agent_name ->
              update_local_agent_state config ~agent_name (fun agent ->
                match set_current with
                | Some _ -> agent_with_task agent (Some task_id)
                | None ->
                  if agent.current_task = Some task_id
                  then agent_with_task agent None
                  else agent)) projection_owner);
              run_post_commit "transition_log" (fun () ->
              match verification_history with
              | None -> log_event config transition_entry
              | Some (_, history) -> log_committed_verification config history);
              run_post_commit "activity" (fun () ->
              (match new_status with
               | Masc_domain.Claimed _ ->
                 emit_task_activity config ~agent_name ~task_id
                   ~kind:(Event_kind.Task.to_string Event_kind.Task.Claimed)
                   ~payload:(`Assoc [ "task_id", `String task_id ])
               | Masc_domain.InProgress _ ->
                 emit_task_activity config ~agent_name ~task_id
                   ~kind:(Event_kind.Task.to_string Event_kind.Task.Started)
                   ~payload:(`Assoc [ "task_id", `String task_id ])
               | Masc_domain.Done _ ->
                 emit_task_activity config ~agent_name ~task_id
                   ~kind:(Event_kind.Task.to_string Event_kind.Task.Done)
                   ~payload:(`Assoc [ "task_id", `String task_id; ("notes", if notes = "" then `Null else `String notes) ])
               | Masc_domain.Cancelled _ ->
                 emit_task_activity
                   ~actor_kind
                   config
                   ~agent_name
                   ~task_id
                   ~kind:(Event_kind.Task.to_string Event_kind.Task.Cancelled)
                   ~payload:
                     (`Assoc
                         [ "task_id", `String task_id
                         ; ( "reason"
                           , match stated_reason with
                             | None -> `Null
                             | Some reason -> `String reason )
                         ])
               | Masc_domain.Todo ->
                 emit_task_activity
                   config
                   ~agent_name
                   ~task_id
                   ~kind:(Event_kind.Task.to_string Event_kind.Task.Released)
                   ~payload:
                     (`Assoc
                         ([ "task_id", `String task_id ]
                          @
                          match handoff_context with
                          | Some handoff_context ->
                            [ ( "handoff_context"
                              , Masc_domain.task_handoff_context_to_yojson handoff_context )
                            ]
                          | None -> []))
               | Masc_domain.AwaitingVerification _ ->
                 let payload =
                   `Assoc
                     ([ "task_id", `String task_id ]
                      @
                      match handoff_context with
                      | Some handoff_context ->
                        [ ( "handoff_context"
                          , Masc_domain.task_handoff_context_to_yojson handoff_context )
                        ]
                      | None -> [])
                 in
                 emit_task_activity
                   config
                   ~agent_name
                   ~task_id
                   ~kind:(Event_kind.Task.to_string Event_kind.Task.Submit_for_verification)
                   ~payload)));
              (* Learning from the change is not part of writing its history.
                 A learning hook can wait while holding the backlog lock and
                 must be interruptible once the records are in place. *)
              (* Done hooks (relation/hebbian) fire for every transition
                 that PRODUCES Done, including a Done produced by an approval verdict.
                 The completer is the Done record's assignee — never the actor, which
                 for a verdict is a completion authority rather than an agent. *)
              (match new_status with
               | Masc_domain.Done { assignee; _ } ->
                 if completes_task
                 then
                   Workspace_task_cleanup.run_done_hooks config ~agent_name:assignee
               | Masc_domain.Todo
               | Masc_domain.Claimed _
               | Masc_domain.InProgress _
               | Masc_domain.AwaitingVerification _
               | Masc_domain.Cancelled _ -> ());
              (match action with
               | Masc_domain.Cancel ->
                 run_post_commit "cancel_hooks" (fun () ->
                   Option.iter
                     (fun agent_name -> Workspace_task_cleanup.run_cancel_hooks config ~agent_name)
                     projection_owner)
               | Masc_domain.Done_action
               | Masc_domain.Release
               | Masc_domain.Claim
               | Masc_domain.Start
               | Masc_domain.Submit_for_verification -> ());
              Ok
                { message =
                    Printf.sprintf
                      "%s %s → %s"
                      task_id
                      (task_status_to_string task.task_status)
                      (task_status_to_string new_status)
                ; noop = false
                }
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | e ->
              Error (Masc_domain.System (Masc_domain.System_error.IoError (Printexc.to_string e)))
          in
          Ok (Transaction.Settled
            { result; task_id; backlog_version = persistence.committed_revision }))
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | e ->
      let failure =
        Masc_domain.System (Masc_domain.System_error.IoError (Printexc.to_string e))
      in
      if !writing then Ok (Transaction.Raised failure) else Error failure)
  in
  (* Every Task is changed under the one backlog lock, and others wait for it
     for seconds only. Reading a producer's files can take minutes, so it is
     done here, between two looks, with the lock given back. Only the first
     look asks for it ([Reading.only_the_first_look_reads]), so this ends. *)
  let rec settle read =
    match look read with
    | Ok (Transaction.Settled execution) -> Ok execution
    | Ok (Transaction.Raised error) -> Error error
    | Ok (Transaction.Evidence_needed
            ({ assignee; verification_id; claim; _ } as obligation)) ->
      (match
         request_step ~verification_id (fun () ->
           prepare_verification_request ~task_id ~assignee ~verification_id ~claim)
       with
       | Ok write_request -> settle (Some (obligation, write_request))
       | Error refusal ->
         withdraw obligation;
         Error refusal)
    | Error refusal ->
      Option.iter (fun (obligation, _) -> withdraw obligation) read;
      Error refusal
  in
  (* A cancelled delivery must not skip the following one. Remember the first
     cancellation and raise it only if the transition itself returned. Raising
     in [finally] would mask a cancellation from [settle]. *)
  let delivery_cancellation = ref None in
  let remember_cancellation exn =
    if Option.is_none !delivery_cancellation then
      delivery_cancellation := Some (exn, Printexc.get_raw_backtrace ())
  in
  let announce { system_broadcast; terminal; submission } =
    (* System records retain their explicit mention semantics, so broadcast
       delivery may acquire intake too. Keep the original broadcast -> terminal
       order after releasing backlog, using only the captured commit. *)
    let action_s = Masc_domain.task_action_to_string action in
    (match system_broadcast with
     | None -> ()
     | Some (content, from_agent) ->
       (try
          match broadcast ~audience:System_record config ~from_agent ~content with
          | Ok _ -> ()
          | Error error ->
            Log.TaskState.error
              "task transition committed but broadcast was not persisted task_id=%s agent=%s action=%s detail=%s"
              task_id from_agent action_s (broadcast_error_to_string error)
        with
        | Eio.Cancel.Cancelled _ as exn -> remember_cancellation exn
        | exn ->
          Log.TaskState.error
            "task transition committed but broadcast failed task_id=%s agent=%s action=%s detail=%s"
            task_id from_agent action_s (Printexc.to_string exn)));
    (* The backlog acquisition has ended. A cancellation delivery may acquire
       intake, whose recovery paths acquire backlog; never call it under the
       canonical lock. Use the immutable commit even if projections failed. *)
    (match terminal with
     | None -> ()
     | Some { actor; task } ->
       let degraded kind detail =
         Log.TaskState.error
           "task terminal commit succeeded but reconciliation delivery degraded task_id=%s agent=%s kind=%s detail=%s"
           task.id agent_name kind detail
       in
       (match (Atomic.get Workspace_hooks.task_terminal_committed_fn) config ~actor ~task with
        | Workspace_hooks.Task_terminal_delivered -> ()
        | Workspace_hooks.Task_terminal_delivery_degraded { kind; detail } -> degraded kind detail
        | exception (Eio.Cancel.Cancelled _ as exn) -> remember_cancellation exn
        | exception exn -> degraded "hook_exception" (Printexc.to_string exn)));
    match submission with
    | None -> ()
    | Some
        { task
        ; obligation = { assignee; verification_id; claim; _ }
        ; superseded_verification_id
        } ->
      (* Order matters: remove the superseded record before announcing the new
         one, so no reader woken by the notification can see two open requests
         for one task. A failed removal leaves a request no task points at --
         visible in the dashboard, refused by [decide_verdict] on the id -- which
         is why it degrades rather than failing the committed transition. *)
      Option.iter
        (fun superseded ->
           let degraded detail =
             Log.TaskState.error
               "verification supersede delete degraded after commit task_id=%s \
                superseded=%s replaced_by=%s detail=%s"
               task_id
               superseded
               verification_id
               detail
           in
           match
             (Atomic.get Workspace_hooks.verification_delete_request_fn) config
               ~verification_id:superseded
           with
           | Ok () -> ()
           | Error detail -> degraded detail
           | exception (Eio.Cancel.Cancelled _ as exn) -> remember_cancellation exn
           | exception exn -> degraded (Printexc.to_string exn))
        superseded_verification_id;
      (try
         (Atomic.get Workspace_hooks.verification_notify_submit_fn)
           config
           ~task
           ~assignee
           ~verification_id
           ~claim
       with
       | Eio.Cancel.Cancelled _ as exn -> remember_cancellation exn
       | exn ->
         Log.TaskState.error
           "verification submit notification degraded after commit task_id=%s verification_id=%s detail=%s"
           task_id
           verification_id
           (Printexc.to_string exn))
  in
  (* Nothing tells of a saved change later. A turn that is stopped in a step
     after the save would leave the author of a cancelled Task waiting, so the
     change is told of however [settle] ends. *)
  let result =
    Fun.protect
      ~finally:(fun () ->
        Option.iter
          (fun saved -> protect_backlog_commit_settlement (fun () -> announce saved))
          !announcement)
      (fun () -> settle None)
  in
  match !delivery_cancellation with
  | None -> result
  | Some (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
;;

let transition_task_outcome_r config ~agent_name ~task_id ~action
    ?prepare_verification_request ?expected_version ?notes ?reason ?handoff_context () =
  let open Result.Syntax in
  let* execution = perform_task_transition config ~request:(Agent_action { agent_name; action })
    ~task_id ?prepare_verification_request ?expected_version ?notes ?reason
    ?handoff_context () in
  execution.result
;;

let cancel_task_as_operator_r config ~operator_id ~task_id ~reason ?expected_version () =
  let open Result.Syntax in
  let* execution = perform_task_transition config ~request:(Operator_cancel { operator_id })
    ~task_id ~reason ?expected_version () in
  execution.result
;;

let release_task_for_shutdown_r config ~agent_name ~task_id ~plan () =
  let open Result.Syntax in
  let* execution = perform_task_transition config
      ~request:(Shutdown_release { agent_name; plan }) ~task_id () in
  let release, post_commit_error = match execution.result with
    | Ok { noop = true; _ } -> Shutdown_receipted, None
    | Ok { noop = false; _ } -> Shutdown_released, None
    | Error error -> Shutdown_released, Some error in
  Ok { task_id = execution.task_id; backlog_version = execution.backlog_version; release; post_commit_error }
;;

let transition_task_r
      config
      ~agent_name
      ~task_id
      ~action
      ?prepare_verification_request
      ?expected_version
      ?notes
      ?reason
      ?handoff_context
      ()
  : string Masc_domain.masc_result
  =
  transition_task_outcome_r
    config
    ~agent_name
    ~task_id
    ~action
    ?prepare_verification_request
    ?expected_version
    ?notes
    ?reason
    ?handoff_context
    ()
  |> Result.map (fun outcome -> outcome.message)
;;

(** Commit a completion verdict issued by a [Masc_domain.completion_authority].

    A separate entry from {!transition_task_outcome_r} because a verdict is not an
    agent action. The caller authenticates the authority before constructing
    this provenance value; the Keeper task-action surface has no verdict arm.

    This path is what keeps an [AwaitingVerification] obligation resolvable.
    Removing the verifier-as-keeper route without it would leave every pending
    obligation with no resolver, which is a fleet stop rather than a fix. *)
let commit_verdict_r
      config
      ~(authority : Masc_domain.completion_authority)
      ~(verdict : Masc_domain.completion_verdict)
      ~task_id
      ~verification_id
      ?(notes = "")
      ?evaluator_runtime
      ?(evidence_reads : Yojson.Safe.t option)
      ()
  : transition_outcome Masc_domain.masc_result
  =
  let open Result.Syntax in
  let notes = Safe_ops.sanitize_text_utf8 notes in
  let verdict =
    match verdict with
    | Masc_domain.Verdict_approved -> verdict
    | Masc_domain.Verdict_rejected { reason; flaws } ->
        Masc_domain.Verdict_rejected { reason = Safe_ops.sanitize_text_utf8 reason; flaws }
  in
  let* () =
    if not (is_initialized config)
    then Error (Masc_domain.System Masc_domain.System_error.NotInitialized)
    else Ok ()
  in
  let* () =
    match validate_task_id_r task_id with
    | Error e -> Error e
    | Ok _ -> Ok ()
  in
  let run_post_commit ~authority_actor label f =
    try f () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      Log.TaskState.error
        "completion verdict committed but post-commit projection failed \
         task_id=%s authority=%s label=%s detail=%s"
        task_id
        authority_actor
        label
        (Printexc.to_string exn)
  in
  let verdict_record ~authority_kind ~authority_actor ~producer ~verification_id =
    let evaluator_runtime_field =
      match evaluator_runtime with
      | None -> []
      | Some runtime -> [ "evaluator_runtime", `String runtime ]
    in
    let authority_fields =
      [ Workspace_task_loop_event.Key.verdict_task, `String task_id
      ; "authority_kind", `String authority_kind
      ; "authority_actor", `String authority_actor
      ; Event_kind.Task.producer_payload_key, `String producer
      ; "verification_id", `String verification_id
      ]
      @ evaluator_runtime_field
    in
    let verdict_fields =
      let verdict_word =
        ( Workspace_task_loop_event.Key.verdict
        , `String
            (Masc_domain.Completion_verdict_tag.to_string
               (Masc_domain.completion_verdict_tag verdict)) )
      in
      match verdict with
      | Masc_domain.Verdict_approved ->
        verdict_word
        :: (match String.trim notes with
            | "" -> []
            | stated -> [ "notes", `String stated ])
      | Masc_domain.Verdict_rejected { reason; flaws = _ } ->
        [ verdict_word; "reason", `String reason ]
    in
    let evidence_reads_fields =
      match evidence_reads with
      | None -> []
      | Some reads -> [ "evidence_reads", reads ]
    in
    authority_fields @ verdict_fields @ evidence_reads_fields
  in
  (* Whether this call began to write the verdict. Its delivery to the producer
     is asked for as the call ends, however it ends. A write that did not land
     asks in vain: the delivery reads what is pending from the backlog. It is
     asked for last. A rejection that no Keeper can take puts its Task back in
     the backlog, and the review that gave it looks for it in the Task right
     after this call. That order is usual, not certain: a delivery takes every
     rejection that is pending, so one asked for by another verdict can come
     first. *)
  let writing = ref false in
  let ask_for_delivery () =
    if !writing
    then (
      try (Atomic.get Workspace_hooks.rejection_delivery_requested_fn) config with
      | exn ->
        (* cancel-guard-ok: the hook sets a flag and wakes the authority, so what
           it raises is its own failure. A cancelled caller keeps its own
           cancellation. *)
        Log.TaskState.error
          "verdict delivery signal failed; durable obligation remains task_id=%s detail=%s"
          task_id (Printexc.to_string exn))
  in
  Fun.protect ~finally:ask_for_delivery @@ fun () ->
  let committed_result =
    Workspace_task_observation.with_backlog_lock config (fun ~record ->
      try
        match read_backlog_r config with
        | Error msg -> Error (Masc_domain.System (Masc_domain.System_error.IoError msg))
        | Ok backlog ->
          (match Workspace_task_lifecycle.require_for_update ~task_id backlog.tasks with
           | Error _ as error -> error
           | Ok task ->
             let recorded_at = Time_compat.now () in
             let now = iso8601_of_unix_seconds recorded_at in
             let* decided =
               match
                 Workspace_task_lifecycle.decide_verdict
                   ~authority
                   ~verdict
                   ~task_id
                   ~verification_id
                   ~task_status:task.task_status
                   ~now
                   ~notes
               with
               | Ok decided -> Ok decided
               | Error
                   Workspace_task_lifecycle.Verdict_rejection_reason_required ->
                 Error
                   (Masc_domain.Task
                      (Masc_domain.Task_error.InvalidState
                         "a rejection verdict requires a non-empty reason explaining \
                          what must be fixed"))
               | Error
                   Workspace_task_lifecycle.Verdict_authority_identity_required ->
                 Error
                   (Masc_domain.Task
                      (Masc_domain.Task_error.InvalidState
                          "a completion verdict requires a non-empty authenticated \
                          authority identity"))
               | Error
                   (Workspace_task_lifecycle.Verification_id_mismatch
                         { expected; actual }) ->
                 Error
                   (Masc_domain.Task
                      (Masc_domain.Task_error.VerificationSuperseded
                         { task_id; requested = expected; current = actual }))
               | Error Workspace_task_lifecycle.Not_awaiting_verdict ->
                 Error
                   (Masc_domain.Task
                      (Masc_domain.Task_error.InvalidState
                         (Printf.sprintf
                            "Task %s is %s; a completion verdict applies only to an \
                             obligation awaiting one"
                            task_id
                            (task_status_to_string task.task_status))))
             in
             let new_status = decided.Workspace_task_lifecycle.decision.new_status in
             let authority = decided.Workspace_task_lifecycle.authority in
             let authority_kind = Masc_domain.completion_authority_kind authority in
             let authority_actor = Masc_domain.completion_authority_actor authority in
             let authority_actor_kind =
               match authority with
               | Masc_domain.Human_operator _ -> Workspace_task_classify.Operator
               | Masc_domain.System_llm_agent _ -> Workspace_task_classify.System
             in
             let producer = decided.Workspace_task_lifecycle.producer in
             let verification_id = decided.Workspace_task_lifecycle.verification_id in
             let* () =
               if Workspace_task_lifecycle.can_stage_verdict
                    ~task_id decided backlog.pending_completion_approvals
               then Ok ()
               else Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState
                 "A verdict needs a producer, a verification id and no outstanding approval for the Task."))
             in
             (* An approval leaves the producer's handoff where it is: it is the
                producer's account of the work, and the verdict
                has its own record. A rejection replaces it with what must be
                fixed, because that is what the producer resumes from. *)
             let handoff_context =
               match verdict with
               | Masc_domain.Verdict_approved -> task.handoff_context
               | Masc_domain.Verdict_rejected { reason; flaws = _ } ->
                 Some
                   (Masc_domain.Handoff_decoded
                      { Masc_domain.summary = reason
                      ; reason = Some reason
                      ; next_step = None
                      ; failure_mode = None
                      ; evidence_refs = []
                      ; updated_at = Some now
                      ; updated_by = Some authority_actor
                      })
             in
             let pending_completion_rejections =
               List.filter
                 (fun (pending : Masc_domain.pending_completion_rejection) ->
                   not (String.equal pending.task_id task_id))
                 backlog.pending_completion_rejections
             in
             let pending_completion_rejections =
               match verdict with
               | Masc_domain.Verdict_approved -> pending_completion_rejections
               | Masc_domain.Verdict_rejected { reason; flaws = _ } ->
                 { Masc_domain.task_id; verification_id; producer; reason; authority
                 ; committed_at = now
                 } :: pending_completion_rejections
             in
             let delivered_completion_rejections =
               List.filter
                 (fun (delivered : Masc_domain.pending_completion_rejection) ->
                   not (String.equal delivered.task_id task_id))
                 backlog.delivered_completion_rejections
             in
             let pending_completion_approvals =
               match verdict with
               | Masc_domain.Verdict_rejected _ -> backlog.pending_completion_approvals
               | Masc_domain.Verdict_approved ->
                 { Masc_domain.task_id; verification_id; producer; authority; committed_at = now }
                 :: backlog.pending_completion_approvals
             in
             (* A rejection overwrites the stored note; an unreadable one it
                replaces goes on the verdict audit row (#38219). *)
             let replaced_unreadable_handoff_fields =
               match verdict with
               | Masc_domain.Verdict_approved -> []
               | Masc_domain.Verdict_rejected _ ->
                 (match
                    Workspace_task_transition_executor.unreadable_handoff_replaced
                      task.handoff_context
                  with
                  | Some replaced ->
                    [ ( "replaced_unreadable_handoff"
                      , Masc_domain.replaced_unreadable_handoff_to_yojson replaced )
                    ]
                  | None -> [])
             in
             (* The row and its progress are written with the verdict, in one
                backlog write: every committed rejection that names flaws has a
                row, and no other rejection has one. *)
             let* flaw_rejections, outcome =
               match verdict with
               | Masc_domain.Verdict_approved ->
                 Ok (task.flaw_rejections, Workspace_hooks.Decided_approval)
               | Masc_domain.Verdict_rejected { flaws = None; reason = _ } ->
                 Ok (task.flaw_rejections, Workspace_hooks.Decided_rejection)
               | Masc_domain.Verdict_rejected { flaws = Some flaws; reason = _ } ->
                 Flaw_rejection_chain.append
                   task.flaw_rejections
                   ~verification_id
                   ~authority
                   ~flaws
                   ~rejected_at:now
                 |> Result.map (fun (rows, (row : Masc_domain.Flaw_rejection.t)) ->
                   rows, Workspace_hooks.Decided_flaw_rejection row.progress)
                 |> Result.map_error (fun detail ->
                   Masc_domain.Task (Masc_domain.Task_error.InvalidState detail))
             in
             let committed_task =
               { task with task_status = new_status; handoff_context; flaw_rejections }
             in
             let new_backlog =
               { backlog with
                 pending_completion_rejections;
                 delivered_completion_rejections;
                 pending_completion_approvals;
                 tasks = Workspace_task_lifecycle.replace_task committed_task backlog.tasks
               }
             in
             let observation = match new_status with
              | Masc_domain.Done { assignee; _ } ->
                Some (Workspace_hooks.Task_moved
                     { task_id
                     ; agent_name = assignee
                     ; action = Masc_domain.Done_action
                     ; from_status = task.task_status
                     ; to_status = new_status
                     ; notes = (if notes = "" then None else Some notes)
                     ; reason = None
                       (* An approval leaves the producer's handoff where it is. *)
                     ; handoff = None
                     ; duration_ms =
                         task_duration_ms_since ~now:(Time_compat.now ()) task.task_status
                     ; authority = Some authority
                     })
              | Masc_domain.Todo
              | Masc_domain.Claimed _
              | Masc_domain.InProgress _
              | Masc_domain.AwaitingVerification _
              | Masc_domain.Cancelled _ -> None in
             let completion_verdict_fields =
               verdict_record ~authority_kind ~authority_actor ~producer ~verification_id in
             let history =
               { Patchbay_task_input.recorded_at;
                 entry = Safe_ops.sanitize_json_utf8 @@
                   `Assoc
                     (( Workspace_task_loop_event.Key.event_type
                      , `String Workspace_task_loop_event.verdict_type )
                     :: ( Workspace_task_loop_event.Key.from_status
                        , `String (task_status_to_string task.task_status) )
                     :: ( Workspace_task_loop_event.Key.to_status
                        , `String (task_status_to_string new_status) )
                     :: ( Workspace_task_loop_event.Key.recorded_at, `String now )
                     :: (completion_verdict_fields @ replaced_unreadable_handoff_fields)) }
             in
             let decision = Workspace_hooks.Decision
                 { task_id; producer; verification_id; authority; outcome;
                   details = completion_verdict_fields } in
             let inputs = match observation with
               | None -> [decision]
               | Some move -> [Workspace_hooks.Transition move; decision] in
             let new_backlog, after_primary_commit =
               Workspace_task_observation.stage_inputs
                 ~verification_history:(verification_id, history) config new_backlog inputs in
             writing := true;
             write_backlog ?after_primary_commit config new_backlog;
             Option.iter record observation;
             protect_backlog_commit_settlement @@ fun () ->
             (* The row and the activity event are written with the save. The
                steps after this lock can take minutes, and a server that stops
                during them would leave a decided Task without either. *)
             run_post_commit ~authority_actor "verdict_audit" (fun () ->
               log_committed_verification config history);
             run_post_commit ~authority_actor "task_activity" (fun () ->
               let event_kind =
                 match verdict with
                 | Masc_domain.Verdict_approved -> Event_kind.Task.Approved
                 | Masc_domain.Verdict_rejected _ -> Event_kind.Task.Rejected
               in
               emit_task_activity
                 config
                 ~actor_kind:authority_actor_kind
                 ~agent_name:authority_actor
                 ~task_id
                 ~kind:(Event_kind.Task.to_string event_kind)
                 ~payload:(`Assoc completion_verdict_fields));
             run_post_commit ~authority_actor "producer_task_binding" (fun () ->
               match decided.Workspace_task_lifecycle.decision.set_current with
               | Some rejected_task ->
                 (* [new_backlog] is the document this commit just wrote while
                    holding the backlog lock, so the producer's other task cannot
                    be released or finished between that write and this read. *)
                 update_local_agent_state config ~agent_name:producer (fun agent ->
                   let current_task =
                     Workspace_task_lifecycle.focus_after_rejection
                       ~producer
                       ~rejected_task
                       ~current_task:agent.current_task
                       ~tasks:new_backlog.tasks
                   in
                   agent_with_task agent (Some current_task))
               | None ->
                 Task_cache_invariant.clear_stale_agent_task
                   config
                   ~cause:Task_cache_invariant.After_commit
                   ~agent_name:producer
                   ~task_id
                   ~module_name:"commit_verdict_r");
             Ok
               ( task
               , committed_task
               , new_status
               , authority
               , authority_kind
               , authority_actor
               , producer
               , verification_id ))
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | e ->
        Error (Masc_domain.System (Masc_domain.System_error.IoError (Printexc.to_string e))))
  in
  match committed_result with
  | Error _ as error -> error
  | Ok
      ( task
      , committed_task
      , new_status
      , authority
      , authority_kind
      , authority_actor
      , producer
      , verification_id ) ->
    (* The backlog acquisition has ended. Run cross-subsystem projections and
       terminal reconciliation outside [backlog.json.lock] so Board writes,
       intake hooks, and notifications cannot deadlock or starve the backlog
       lock (matching [perform_task_transition]). *)
    let run_post_commit label f = run_post_commit ~authority_actor label f in
    let reconcile_terminal () =
      run_post_commit "terminal_reconciliation" (fun () ->
        match
          (Atomic.get Workspace_hooks.task_terminal_committed_fn)
            config
            ~actor:(match authority with
              | Masc_domain.Human_operator { operator_id } ->
                Workspace_hooks.Task_terminal_operator operator_id
              | Masc_domain.System_llm_agent _ ->
                Workspace_hooks.Task_terminal_system authority_actor)
            ~task:committed_task
        with
        | Workspace_hooks.Task_terminal_delivered -> ()
        | Workspace_hooks.Task_terminal_delivery_degraded { kind; detail } ->
          Log.TaskState.error
            "task verdict terminal reconciliation degraded task_id=%s \
             producer=%s kind=%s detail=%s"
            task_id
            producer
            kind
            detail)
    in
    (* Completion hooks key off the RESULT, and the completer is the
       producer — never the authority, which is not an agent and owns no
       task. *)
    (match new_status with
     | Masc_domain.Done { assignee; _ } ->
       reconcile_terminal ();
       run_post_commit "done_hooks" (fun () ->
         Workspace_task_cleanup.run_done_hooks config ~agent_name:assignee);
       run_post_commit "completion_metric" (fun () ->
         match task_started_at_unix task.task_status with
         | Some started_at ->
           (Atomic.get Workspace_hooks.record_task_metric_fn)
             config
             ~agent_id:assignee
             ~task_id
             ~started_at
             ~completed_at:(Some (Time_compat.now ()))
             ~terminal:Task_outcome_measurement.Approved
             ~error_message:None
             ~collaborators:[]
             ~handoff_from:None
             ~handoff_to:None
         | None -> ())
     | Masc_domain.Cancelled _ -> reconcile_terminal ()
     | Masc_domain.Todo
     | Masc_domain.Claimed _
     | Masc_domain.InProgress _
     | Masc_domain.AwaitingVerification _ -> ());
    run_post_commit "verification_notification" (fun () ->
      let decision =
        match verdict with
        | Masc_domain.Verdict_approved -> `Approve notes
        | Masc_domain.Verdict_rejected { reason; flaws = _ } -> `Reject reason
      in
      (Atomic.get Workspace_hooks.verification_notify_verdict_fn)
        config
        ~task_id
        ~producer
        ~authority
        ~verification_id
        ~decision);
    Ok
      { message =
          Printf.sprintf
            "%s %s → %s (verdict by %s)"
            task_id
            (task_status_to_string task.task_status)
            (task_status_to_string new_status)
            authority_kind
      ; noop = false
      }
;;
