type delivery =
  | Previously_settled of { keeper_name : string }
  | Queued_for_later of { keeper_name : string }
  | Signaled of { keeper_name : string }
  | Durable_deferred of {
      keeper_name : string;
      wakeup : Keeper_registry.wakeup_outcome;
    }
  | Durable_wake_failed of { keeper_name : string; detail : string }
  | Unroutable_producer of { producer : string; task_id : string }
  | Producer_identity_lookup_failed of {
      producer : string;
      task_id : string;
      detail : string;
    }
  | Durable_queue_failed of { keeper_name : string; detail : string }

let producer_keeper
      ~(config : Workspace_utils_backend_setup.config)
      ~producer
      ~task_id
  =
  match Keeper_producer_route.resolve ~config producer with
  | Error failure ->
    let detail = Keeper_producer_route.failure_to_string failure in
    Error (Producer_identity_lookup_failed { producer; task_id; detail })
  | Ok Keeper_producer_route.No_keeper ->
    Error (Unroutable_producer { producer; task_id })
  | Ok (Keeper_producer_route.Keeper keeper_name) -> Ok keeper_name
;;

let notify_and_wake ~wake_policy ~notify ~base_path ~keeper_name =
  try
    notify ();
    match wake_policy with
    | Keeper_keepalive_signal.Carry -> Queued_for_later { keeper_name }
    | Keeper_keepalive_signal.At_tick ->
      if Keeper_registry.is_registered ~base_path keeper_name then (
        Keeper_keepalive_signal.notify_at_tick_pending
          ~base_path ~keeper_name ~now:(Time_compat.now ()) ();
        Queued_for_later { keeper_name })
      else Durable_deferred { keeper_name; wakeup = Keeper_registry.Deferred_unregistered }
    | Keeper_keepalive_signal.Now ->
      (match Keeper_registry.wakeup_running
               ~intent:Keeper_registry.Reactive_signal ~base_path keeper_name with
       | Keeper_registry.Signaled -> Signaled { keeper_name }
       | (Keeper_registry.Deferred_unregistered | Keeper_registry.Deferred_not_running _
         | Keeper_registry.Deferred_lifecycle _) as wakeup ->
         Durable_deferred { keeper_name; wakeup })
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Durable_wake_failed { keeper_name; detail = Printexc.to_string exn }
;;

let wake_producer_keeper
      ~wake_policy
      ~publication
      ~(config : Workspace_utils_backend_setup.config)
      ~keeper_name
  =
  match publication with
  | Keeper_registry_event_queue.Settled_verdict -> Previously_settled { keeper_name }
  | Keeper_registry_event_queue.Pending_verdict notify ->
    notify_and_wake ~wake_policy ~notify ~base_path:config.base_path ~keeper_name
;;

type approval_outcome = Approval_delivery of delivery | Approval_superseded

let wake_approved_producer
      ~(config : Workspace_utils_backend_setup.config)
      ~(item : Masc_domain.pending_completion_approval)
  =
  let { Masc_domain.task_id; verification_id; producer; authority; _ } = item in
  match producer_keeper ~config ~producer ~task_id with
  | Error delivery -> Approval_delivery delivery
  | Ok keeper_name ->
    let outcome : Keeper_event_queue.task_outcome =
      { to_task_id = task_id
      ; to_verification_id = verification_id
      ; to_producer = producer
      ; to_authority = authority
      }
    in
    let wake_policy = Keeper_keepalive_signal.task_verdict_wake_policy
        ~input_kind:Keeper_keepalive_signal.Task_outcome_approved authority in
    let stimulus : Keeper_event_queue.stimulus =
      { post_id = Keeper_event_queue.task_outcome_post_id outcome
      ; urgency = Keeper_keepalive_signal.urgency_of_stimulus_wake_policy wake_policy
      ; arrived_at = Time_compat.now ()
      ; payload = Keeper_event_queue.Task_outcome outcome
      }
    in
    let publication =
      Keeper_shutdown_intake_fence.run_durable_intake_if_open
        ~base_path:config.base_path ~keeper_name (fun intake_token ->
          Workspace_task_approval_outbox.deliver_if_pending config ~item
            ~deliver:(fun () ->
              Keeper_registry_event_queue.enqueue_verdict_deferred_notifications_result
                ~intake_token ~base_path:config.base_path keeper_name stimulus))
    in
    let failed detail = Approval_delivery (Durable_queue_failed { keeper_name; detail }) in
    match publication with
    | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
      failed (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
    | Keeper_shutdown_intake_fence.Intake_committed (Error detail) -> failed detail
    | Keeper_shutdown_intake_fence.Intake_committed (Ok Workspace_task_approval_outbox.Superseded) ->
      Approval_superseded
    | Keeper_shutdown_intake_fence.Intake_committed (Ok (Workspace_task_approval_outbox.Published publication)) ->
      Approval_delivery (wake_producer_keeper ~wake_policy ~publication ~config ~keeper_name)
