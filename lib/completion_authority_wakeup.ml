(** Durable verdict delivery to the producer Keeper after a completion
    authority settles submitted evidence. *)

type rejection_outcome =
  | Delivery of Keeper_task_outcome_wake.delivery
  | Rejection_superseded of { task_id : string; verification_id : string }

let wake_rejected_producer ~config ~(item : Masc_domain.pending_completion_rejection) =
  let { Masc_domain.task_id; verification_id; producer; reason; authority; committed_at = _ } = item in
  match Keeper_task_outcome_wake.producer_keeper ~config ~producer ~task_id with
  | Error delivery -> Delivery delivery
  | Ok keeper_name ->
    let rejection : Keeper_event_queue.completion_authority_rejection =
      { car_task_id = task_id
      ; car_verification_id = verification_id
      ; car_reason = reason
      ; car_authority = authority
      }
    in
    let wake_policy = Keeper_keepalive_signal.task_verdict_wake_policy
        ~input_kind:Keeper_keepalive_signal.Task_cancelled_or_rejected authority in
    let stimulus : Keeper_event_queue.stimulus =
      { post_id = Keeper_event_queue.completion_authority_rejection_post_id rejection
      ; urgency = Keeper_keepalive_signal.urgency_of_stimulus_wake_policy wake_policy
      ; arrived_at = Time_compat.now ()
      ; payload = Keeper_event_queue.Completion_authority_rejected rejection
      }
    in
    let publication, _shutdown =
      Keeper_shutdown_intake_fence.run_durable_intake_observing
        ~base_path:config.base_path ~keeper_name
        (fun intake_token ->
          Workspace_task_rejection_outbox.deliver_if_pending config ~item
            ~deliver:(fun () ->
              Keeper_registry_event_queue.enqueue_verdict_deferred_notifications_result
                ~intake_token ~base_path:config.base_path keeper_name stimulus))
    in
    (match publication with
     | Error detail ->
       Delivery (Keeper_task_outcome_wake.Durable_queue_failed { keeper_name; detail })
     | Ok Workspace_task_rejection_outbox.Superseded ->
       Rejection_superseded { task_id; verification_id }
     | Ok (Workspace_task_rejection_outbox.Published publication) ->
       (* The publication is durable. Notify only after releasing the
          backlog and intake locks. Confirmation rechecks the source. *)
       Delivery (Keeper_task_outcome_wake.wake_producer_keeper ~wake_policy ~publication ~config ~keeper_name))


type recovery_report = { delivered : int; unroutable : int; retained : int }

(* A normal release changes the Task and retires the obligation in one
   backlog write. Only an unusable id or authority can require separate
   retirement. The outbox checks the actual row and route again. *)
let release_failure_is_permanent (error : Masc_domain.masc_error) =
  match error with
  | Masc_domain.System system ->
    (match system with
     | Masc_domain.System_error.ValidationError _
     | Masc_domain.System_error.StructuredValidation _ -> true
     (* Every one of these says the backlog itself is unavailable, so the
        acknowledgement that would end the obligation fails with it. *)
     | Masc_domain.System_error.NotInitialized
     | Masc_domain.System_error.IoError _
     | Masc_domain.System_error.LockContention _
     | Masc_domain.System_error.StorageUnavailable _ -> false)
  | Masc_domain.Task task ->
    (match task with
     | Masc_domain.Task_error.InvalidId _ -> true
     | Masc_domain.Task_error.NotFound _
     | Masc_domain.Task_error.AlreadyClaimed _
     | Masc_domain.Task_error.TransitionRejected _
     | Masc_domain.Task_error.InvalidState _
     | Masc_domain.Task_error.BacklogVersionConflict _
     | Masc_domain.Task_error.VerificationSuperseded _ -> false)
  (* Spelled out rather than left to a catch-all: the release cannot raise
     these today, and a change that makes it raise one has to decide here
     instead of inheriting "retry forever". *)
  | Masc_domain.Agent _
  | Masc_domain.Auth _ -> false
;;

let still_unroutable ~config producer () =
  Keeper_producer_route.resolve ~config producer
  |> Result.map_error Keeper_producer_route.failure_to_string
  |> Result.map (function
    | Keeper_producer_route.No_keeper -> true
    | Keeper_producer_route.Keeper _ -> false)
;;

let release_unroutable_task ~config (item : Masc_domain.pending_completion_rejection) =
  (* Asked again inside the backlog lock: the routing answer above was read
     before it, and a Keeper meta can land at the producer's name in between.
     A meta this binary does not decode may still be a Keeper: [resolve]
     answers [Error] for it, the release reports [Producer_route_unread], and
     the obligation stays for the next interval. *)
  match
    Workspace_task.release_unroutable_rejected_task_r config ~item
      ~still_unroutable:(still_unroutable ~config item.producer)
      ()
  with
  | Error error when release_failure_is_permanent error ->
    Log.Misc.error
      "completion rejection cannot be released and retrying cannot change that \
       task_id=%s verification_id=%s producer=%s detail=%s"
      item.task_id
      item.verification_id
      item.producer
      (Masc_domain.masc_error_to_string error);
    Ok `Release_refused
  | Error error -> Error (Masc_domain.masc_error_to_string error)
  | Ok (Workspace_task.Released { previous_status; backlog_version; post_commit_errors })
    ->
    List.iter
      (fun detail ->
         Log.Misc.warn
           "completion rejection release projection failed task_id=%s detail=%s"
           item.task_id detail)
      post_commit_errors;
    Ok
      (`Released
        (Masc_domain.task_status_to_string previous_status, backlog_version))
  (* A queue exists after all. Keep the obligation: the next interval routes
     to that Keeper and delivers what this one could not. *)
  | Ok Workspace_task.Producer_became_routable ->
    Error "a Keeper queue appeared at the producer's name; delivering next interval"
  (* The producer's route could not be read under the lock. It may be a
     Keeper, so the task is not released and the obligation is kept. *)
  | Ok (Workspace_task.Producer_route_unread { detail }) ->
    Error
      ("the producer's route could not be read inside the backlog lock; \
        retrying next interval: "
       ^ detail)
  | Ok Workspace_task.Rejection_superseded -> Ok `Superseded
;;

let reconcile_rejections ~config =
  match Workspace_task_rejection_outbox.pending config with
  | Error detail -> Error detail
  | Ok pending ->
    let deliver report (item : Masc_domain.pending_completion_rejection) =
      let queued =
        match wake_rejected_producer ~config ~item with
        | Rejection_superseded _ -> Ok `Superseded
        | Delivery (Keeper_task_outcome_wake.Previously_settled _
                   | Keeper_task_outcome_wake.Signaled _
                   | Keeper_task_outcome_wake.Queued_for_later _) -> Ok `Queued
        | Delivery (Keeper_task_outcome_wake.Durable_deferred { keeper_name; _ }) ->
          Log.Misc.warn
            "completion repair queued; Keeper wake deferred task_id=%s keeper=%s"
            item.task_id keeper_name;
          Ok `Queued
        | Delivery (Keeper_task_outcome_wake.Durable_wake_failed { keeper_name; detail }) ->
          Log.Misc.error
            "completion repair queued; live wake failed task_id=%s keeper=%s detail=%s"
            item.task_id keeper_name detail;
          Ok `Queued
        (* No Keeper carries this name and none has a meta file under it, so
           no queue will ever be read for it: an MCP client that submitted
           the Task is the usual producer here. Retrying cannot create one.
           The verdict and its reason already stand on the Task (the rejection
           handoff committed with it), so the obligation ends here instead of
           being retried every interval for good — and the Task goes back to
           the backlog, because the producer named on it cannot act again. *)
        | Delivery (Keeper_task_outcome_wake.Unroutable_producer _) ->
          release_unroutable_task ~config item
        | Delivery
            ( Keeper_task_outcome_wake.Producer_identity_lookup_failed { detail; _ }
            | Keeper_task_outcome_wake.Durable_queue_failed { detail; _ } ) ->
          Error detail
      in
      let acknowledged =
        let module Outbox = Workspace_task_rejection_outbox in
        let confirm delivery result =
          Outbox.acknowledge config ~item ~delivery
          |> Result.map (function
             | Outbox.Acknowledged -> result
             | Outbox.Already_retired -> `Superseded)
        in
        match queued with
        | Error _ as error -> error
        | Ok (`Superseded | `Released _) as result -> result
        | Ok `Queued -> confirm Outbox.Queued `Queued
        | Ok `Release_refused ->
          confirm (Outbox.Release_refused {still_unroutable = still_unroutable ~config item.producer})
            `Release_refused
      in
      match acknowledged with
      | Ok `Superseded -> report
      | Ok `Queued ->
        Log.Misc.info
          "completion repair confirmed task_id=%s verification_id=%s producer=%s"
          item.task_id item.verification_id item.producer;
        { report with delivered = report.delivered + 1 }
      | Ok (`Released (previous_status, backlog_version)) ->
        Log.Misc.warn
          "completion rejection has no Keeper to deliver to; the task returned \
           to the backlog task_id=%s verification_id=%s producer=%s from=%s \
           version=%d"
          item.task_id item.verification_id item.producer previous_status
          backlog_version;
        { report with unroutable = report.unroutable + 1 }
      | Ok `Release_refused ->
        (* Already logged as an error with the reason at the refusal. *)
        { report with unroutable = report.unroutable + 1 }
      | Error detail when Workspace_task_rejection_outbox.is_retired config ~item ->
        Log.Misc.warn
          "completion rejection retired during recovery task_id=%s verification_id=%s detail=%s"
          item.task_id item.verification_id detail;
        report
      | Error detail ->
        Log.Misc.error
          "completion repair remains pending task_id=%s verification_id=%s producer=%s detail=%s"
          item.task_id item.verification_id item.producer detail;
        { report with retained = report.retained + 1 }
    in
    Ok (List.fold_left deliver { delivered = 0; unroutable = 0; retained = 0 } pending)
;;

(* Approval is terminal, so an unroutable producer is not released back to Todo.
   Lookup/queue/ack failures are still retryable: Done cannot be used to infer
   that its producer received the outcome. *)
let reconcile_approvals ~config =
  let open Result.Syntax in
  let* pending = Workspace_task_approval_outbox.pending config in
  let deliver report (item : Masc_domain.pending_completion_approval) =
    let acknowledged =
      let open Keeper_task_outcome_wake in
      let module Approval = Workspace_task_approval_outbox in
      let acknowledge delivery =
        let* ack = Approval.acknowledge config ~item ~delivery in
        match ack, delivery with
        | Approval.Already_retired, _ -> Ok `Superseded
        | Approval.Acknowledged, Approval.Queued -> Ok `Queued
        | Approval.Acknowledged, Approval.Unroutable _ -> Ok `Unroutable
      in
      match wake_approved_producer ~config ~item with
      | Approval_superseded -> Ok `Superseded
      | Approval_delivery (Previously_settled _ | Queued_for_later _ | Signaled _ | Durable_deferred _) ->
        acknowledge Approval.Queued
      | Approval_delivery (Durable_wake_failed { keeper_name; detail }) ->
        Log.Misc.warn "approval queued; live wake failed task_id=%s keeper=%s detail=%s"
          item.task_id keeper_name detail;
        acknowledge Approval.Queued
      | Approval_delivery (Unroutable_producer _) ->
        acknowledge (Approval.Unroutable {still_unroutable = still_unroutable ~config item.producer})
      | Approval_delivery (Producer_identity_lookup_failed { detail; _ }
                          | Durable_queue_failed { detail; _ }) -> Error detail
    in
    match acknowledged with
    | Ok `Superseded -> report
    | Ok `Queued ->
      Log.Misc.info "completion approval confirmed task_id=%s verification_id=%s producer=%s"
        item.task_id item.verification_id item.producer;
      { report with delivered = report.delivered + 1 }
    | Ok `Unroutable ->
      Log.Misc.warn "completion approval has no producer Keeper task_id=%s verification_id=%s producer=%s"
        item.task_id item.verification_id item.producer;
      { report with unroutable = report.unroutable + 1 }
    | Error detail when Workspace_task_approval_outbox.is_retired config ~item ->
      Log.Misc.warn
        "completion approval retired during recovery task_id=%s verification_id=%s detail=%s"
        item.task_id item.verification_id detail;
      report
    | Error detail ->
      Log.Misc.error
        "completion approval remains pending task_id=%s verification_id=%s producer=%s detail=%s"
        item.task_id item.verification_id item.producer detail;
      { report with retained = report.retained + 1 }
  in
  Ok (List.fold_left deliver { delivered = 0; unroutable = 0; retained = 0 } pending)
;;

let reconcile_pending ~config =
  let open Result.Syntax in
  let* rejected = reconcile_rejections ~config in
  let* approved = reconcile_approvals ~config in
  Ok { delivered = rejected.delivered + approved.delivered
     ; unroutable = rejected.unroutable + approved.unroutable
     ; retained = rejected.retained + approved.retained }
;;
