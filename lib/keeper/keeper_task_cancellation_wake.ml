(** See [keeper_task_cancellation_wake.mli] for the contract. *)

module Laws = Keeper_heartbeat_laws

type outcome =
  | Delivered of { keeper_name : string }
  | Already_present of { keeper_name : string }
  | Not_cancelled
  | Self_cancelled
  | No_author
  | Author_not_a_keeper of { author : string }
  | Author_lookup_failed of
      { author : string
      ; detail : string
      }
  | Canceller_lookup_failed of
      { agent_name : string
      ; detail : string
      }
  | Enqueue_failed of
      { keeper_name : string
      ; detail : string
      }

let outcome_label = function
  | Delivered _ -> "delivered"
  | Already_present _ -> "already_present"
  | Not_cancelled -> "not_cancelled"
  | Self_cancelled -> "self_cancelled"
  | No_author -> "no_author"
  | Author_not_a_keeper _ -> "author_not_a_keeper"
  | Author_lookup_failed _ -> "author_lookup_failed"
  | Canceller_lookup_failed _ -> "canceller_lookup_failed"
  | Enqueue_failed _ -> "enqueue_failed"
;;

(* The wake resolves the same "why" the committed broadcast published. New
   cancels always commit a stated reason ([Workspace_task_lifecycle.decide]
   refuses one without), so the persisted-handoff fallback below serves only
   rows committed before that gate; reading only [Cancelled.reason] for those
   delivered the author a row with none, losing exactly the context this wake
   exists to carry. [Masc_domain.stated_reason] is the shared rule. *)
let cancellation_of_task (task : Masc_domain.task) =
  match task.task_status with
  | Masc_domain.Cancelled { cancelled_by; reason; _ } ->
    Some
      ( cancelled_by
      , Masc_domain.stated_reason ~reason ~handoff_context:task.handoff_context )
  | Masc_domain.Todo
  | Masc_domain.Claimed _
  | Masc_domain.InProgress _
  | Masc_domain.AwaitingVerification _
  | Masc_domain.Done _ -> None
;;

let enqueue
      ~config
      ~keeper_name
      ~canceller
      ~(cancellation : Keeper_event_queue.task_cancellation)
  =
  let wake_policy = Keeper_keepalive_signal.cancellation_wake_policy canceller in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = Keeper_event_queue.task_cancellation_post_id cancellation
    ; urgency = Keeper_keepalive_signal.urgency_of_stimulus_wake_policy wake_policy
    ; arrived_at = Time_compat.now ()
    ; payload = Keeper_event_queue.Task_cancelled cancellation
    }
  in
  match
    Keeper_registry_event_queue.enqueue_stimulus_durable_result
      ~base_path:config.Workspace.base_path
      keeper_name
      stimulus
  with
  | Keeper_registry_event_queue.Stimulus_enqueued ->
    (* The queued row is the durable delivery. The wake only decides when it is
       read, so a wake that fails is not a delivery failure. *)
    (match
       Keeper_task_outcome_wake.notify_and_wake
         ~wake_policy
         ~notify:(fun () -> ())
         ~base_path:config.Workspace.base_path
         ~keeper_name
     with
     | Keeper_task_outcome_wake.Durable_wake_failed { keeper_name; detail } ->
       Log.Keeper.warn
         ~keeper_name
         "task cancellation queued; live wake failed task_id=%s: %s"
         cancellation.tc_task_id
         detail
     | Keeper_task_outcome_wake.Queued_for_later _
     | Keeper_task_outcome_wake.Signaled _
     | Keeper_task_outcome_wake.Durable_deferred _
     | Keeper_task_outcome_wake.Previously_settled _
     | Keeper_task_outcome_wake.Unroutable_producer _
     | Keeper_task_outcome_wake.Producer_identity_lookup_failed _
     | Keeper_task_outcome_wake.Durable_queue_failed _ -> ());
    Delivered { keeper_name }
  | Keeper_registry_event_queue.Stimulus_already_present ->
    Already_present { keeper_name }
  | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
    Enqueue_failed
      { keeper_name
      ; detail = Keeper_registry_event_queue.shutdown_reserved_detail operation_id
      }
  | Keeper_registry_event_queue.Stimulus_storage_error detail ->
    Enqueue_failed { keeper_name; detail }
;;

(* The Keeper that [name] is, looked up in this workspace: a Keeper of the same
   name elsewhere never reads a row written under this workspace's path. A
   record that does not decode still names its Keeper. Nothing sends this
   notice again, so the row waits in that Keeper's queue until it starts. A
   record that could not be read says nothing about the name, so it is
   reported. Read as "no Keeper", it would drop the author's notice or pass a
   Keeper off as a person. *)
let keeper_named ~config name =
  match Keeper_producer_route.resolve ~config name with
  | Ok (Keeper_producer_route.Keeper keeper_name)
  | Error
      (Keeper_producer_route.Undecodable_record { keeper_name; detail = (_ : string) }) ->
    Ok (Some keeper_name)
  | Ok Keeper_producer_route.No_keeper -> Ok None
  | Error (Keeper_producer_route.Unresolved { detail }) -> Error detail
;;

let notify_author ~config ~actor ~(task : Masc_domain.task) =
  match cancellation_of_task task with
  | None -> Not_cancelled
  | Some (cancelled_by, reason) ->
    (match task.created_by with
     | None -> No_author
     | Some author ->
       (match keeper_named ~config author with
        | Error detail -> Author_lookup_failed { author; detail }
        | Ok None -> Author_not_a_keeper { author }
        | Ok (Some author_keeper) ->
          let deliver canceller =
            enqueue
              ~config
              ~keeper_name:author_keeper
              ~canceller
              ~cancellation:
                { tc_task_id = task.id; tc_cancelled_by = cancelled_by; tc_reason = reason }
          in
          (* The typed actor, not the task's current row or a raw name, decides
             who cancelled. An operator or system identity may be spelled like
             the author without being that Keeper. *)
          (match (actor : Workspace_hooks.task_terminal_actor) with
           | Workspace_hooks.Task_terminal_operator _ -> deliver Laws.Canceller_operator
           | Workspace_hooks.Task_terminal_system _ -> deliver Laws.Canceller_system
           | Workspace_hooks.Task_terminal_agent agent_name ->
             (match keeper_named ~config agent_name with
              | Error detail -> Canceller_lookup_failed { agent_name; detail }
              | Ok None -> deliver (Laws.Canceller_agent false)
              | Ok (Some canceller) ->
                if String.equal canceller author_keeper
                then Self_cancelled
                else deliver (Laws.Canceller_agent true)))))
;;
