(* TEL-OK: this library returns structured [dispatch_result] values and persists
   generic wake records through [Schedule_store]. The server maintenance
   loop owns runtime Log telemetry when it installs a concrete consumer. *)

type wake_signal =
  { occurrence_id : Schedule_occurrence_id.t
  ; schedule_instance_id : string
  ; schedule_id : string
  ; due_at : float
  }

type start_wait =
  | Target_unread
  | No_worker
  | In_queue

type consumption_source = Schedule_ledger | Keeper_queue

type hold_reason =
  | Waiting_until of float
  | Previous_occurrence_unconsumed
      (** The target still holds this schedule's previous occurrence (#36213). *)
  | Consumption_unavailable of consumption_source
      (** The next tick must establish what is outstanding before replacing
          any wake. The due time and occurrence identity stay unchanged. *)
  | Target_intake_fenced of
      { target : string
      ; fence_owner : string
      }
      (** The target refuses intake while [fence_owner] holds its intake
          fence. The occurrence stays due and is reconsidered next tick
          (#34642). *)
  | Target_not_started of
      { target : string
      ; wait : start_wait
      }

type held =
  { signal : wake_signal
  ; reason : hold_reason
  }

type settlement_verdict = Retry_dispatch of string
  | Reject_dispatch of Schedule_store.failure_scope * string

type finish_stamp = Awaiting_finish_stamp | Finished_at of float

type pending_settlement =
  { attempt : Schedule_store.running_attempt
  ; occurrence_id : Schedule_occurrence_id.t
  ; schedule_id : string
  ; schedule_instance_id : string
  ; recurrence_now : float
  ; verdict : settlement_verdict
  ; finish_stamp : finish_stamp
  }

type settlement_failure =
  | Finish_clock_raised of string
  | Store_settlement_error of Schedule_store.store_error
  | Store_settlement_raised of string

type settlement_error =
  { occurrence_id : Schedule_occurrence_id.t
  ; schedule_id : string
  ; failure : settlement_failure
  }

type tick_result =
  { due_changed : int
  ; dispatches : dispatch_result list
  ; held : held list
  ; held_at : float
  ; pending_settlements : pending_settlement list
  ; settlement_errors : settlement_error list
  }

and dispatch_status =
  | Dispatch_succeeded
  | Dispatch_failed
  | Dispatch_unsupported
  | Dispatch_start_rejected

and dispatch_result =
  { occurrence_id : Schedule_occurrence_id.t
  ; schedule_id : string
  ; status : dispatch_status
  ; detail : Yojson.Safe.t option
  ; error : string option
  }

type consumer_dispatch_error =
  | Retryable_dispatch_failure of string
  | Occurrence_dispatch_rejection of string
  | Terminal_dispatch_rejection of string

type acceptance_commit = Acceptance_committed

type consumer_dispatch_result =
  | Work_accepted of
      { detail : Yojson.Safe.t
      ; acceptance_commit : acceptance_commit
      }

type consumer =
  { accepts : Schedule_domain.schedule_request -> (unit, string) result
  ; dispatch :
      Workspace_utils.config ->
      now:float ->
      wake_signal ->
      Schedule_domain.schedule_request ->
      commit_acceptance:
        (Yojson.Safe.t ->
         (acceptance_commit, consumer_dispatch_error) result) ->
      (consumer_dispatch_result, consumer_dispatch_error) result
  ; defer_wake :
      Workspace_utils.config ->
      now:float ->
      occurrence_id:Schedule_occurrence_id.t ->
      Schedule_domain.schedule_request -> hold_reason option
      (** [Some reason] holds this due schedule; see the interface.
          Self-clock: [Some Previous_occurrence_unconsumed] leaves this due schedule unfired this tick — no
          dispatch, no advance — because its target still holds the
          previous, unconsumed occurrence. The current [occurrence_id] is a
          retry, not a new wake, and must remain eligible for reconciliation.
          Dispatch then tracks consumption
          rather than wall-clock, bounding a slow keeper to one pending
          occurrence per instance. The consumer decides which schedules
          self-clock. *)
  ; may_have_begun : Workspace_utils.config -> Schedule_domain.schedule_request -> bool
  }

type runner_error =
  | Service_error of Schedule_service.service_error
  | Tick_raised of string

type tick_failure =
  { error : runner_error
  ; pending_settlements : pending_settlement list
  ; settlement_errors : settlement_error list
  }

let runner_error_to_string = function
  | Service_error err -> Schedule_service.service_error_to_string err
  | Tick_raised msg -> "schedule tick raised: " ^ msg
;;

let tick_failure_to_string (failure : tick_failure) = runner_error_to_string failure.error
;;

let settlement_error_to_string error =
  let failure = match error.failure with
    | Finish_clock_raised detail -> "settlement finish clock raised: " ^ detail
    | Store_settlement_error error -> Schedule_store.store_error_to_string error
    | Store_settlement_raised detail -> "settlement store raised: " ^ detail in
  Printf.sprintf "schedule_id=%s occurrence=%s: %s" error.schedule_id
    (Schedule_occurrence_id.to_string error.occurrence_id) failure
;;

let dispatch_status_to_string = function
  | Dispatch_succeeded -> "succeeded"
  | Dispatch_failed -> "failed"
  | Dispatch_unsupported -> "unsupported"
  | Dispatch_start_rejected -> "start_rejected"
;;

let occurrence_id (request : Schedule_domain.schedule_request) =
  let payload_digest = Schedule_domain.payload_digest request.payload in
  Schedule_occurrence_id.make
    ~schedule_instance_id:request.schedule_instance_id
    ~schedule_id:request.schedule_id
    ~due_at:request.due_at
    ~payload_digest
;;

let signal_of (request : Schedule_domain.schedule_request) : wake_signal =
  { occurrence_id = occurrence_id request
  ; schedule_instance_id = request.schedule_instance_id
  ; schedule_id = request.schedule_id
  ; due_at = request.due_at
  }
;;

let candidates state =
  Schedule_store.due_wake_candidates state
  |> List.map (fun request -> request, signal_of request)
;;

let dispatch_result ?detail ?error occurrence_id schedule_id status =
  { occurrence_id; schedule_id; status; detail; error }
;;

let replay_settlement config ~clock (pending : pending_settlement) =
  let stamp = match pending.finish_stamp with
    | Finished_at value -> Ok value
    | Awaiting_finish_stamp ->
      Cancel_safe.protect
        ~on_exn:(fun exn -> Error (Finish_clock_raised (Printexc.to_string exn)))
        (fun () -> Ok (clock ())) in
  let result, retained = match stamp with
    | Error failure -> Error failure, pending
    | Ok finished_at ->
      let retained = { pending with finish_stamp = Finished_at finished_at } in
      let result = Cancel_safe.protect
          ~on_exn:(fun exn -> Error (Store_settlement_raised (Printexc.to_string exn)))
          (fun () ->
            (match retained.verdict with
             | Retry_dispatch detail ->
               Schedule_store.retry_running ~finished_at config ~now:retained.recurrence_now
                 ~attempt:retained.attempt ~reason:(Schedule_store.Retryable_dispatch_failure detail)
             | Reject_dispatch (failure_scope, error) ->
               Schedule_store.fail_running ~finished_at config ~now:retained.recurrence_now
                 ~attempt:retained.attempt ~failure_scope ~error)
            |> Result.map_error (fun error -> Store_settlement_error error)) in
      result, retained in
  let keep failure =
    Some retained,
    Some { occurrence_id = retained.occurrence_id; schedule_id = retained.schedule_id; failure }
  in
  match result with
  | Ok _ -> None, None
  | Error ((Finish_clock_raised _ | Store_settlement_raised _) as failure) -> keep failure
  | Error (Store_settlement_error error as failure) ->
    (match error with
     | Schedule_store.Running_attempt_superseded _ | Schedule_store.Schedule_not_found ->
       None, None
     | Schedule_store.Schedule_already_exists
     | Schedule_store.Not_schedule_owner _
     | Schedule_store.Invalid_initial_status _
     | Schedule_store.Invalid_timing _
     | Schedule_store.Transition_refused _
     | Schedule_store.Occurrence_may_have_begun _
     | Schedule_store.Changed_due_already_past _
     | Schedule_store.Interval_below_runner_tick _
     | Schedule_store.Expiry_before_reachable_due _
     | Schedule_store.Running_wake_absent _
     | Schedule_store.Running_wake_settled _
     | Schedule_store.Schedule_not_due_candidate
     | Schedule_store.Running_attempt_unavailable _
     | Schedule_store.Stale_instance _
     | Schedule_store.Persistence_failed _
     | Schedule_store.Queued_wake_withdrawal_failed _
     | Schedule_store.Primary_ledger_unavailable _
     | Schedule_store.Corrupt_ledger _ -> keep failure)
;;

let finish_dispatch config ~now ~clock ~attempt ~occurrence_id ~schedule_id ~schedule_instance_id verdict =
  let pending = { attempt; occurrence_id; schedule_id; schedule_instance_id; recurrence_now = now;
    verdict; finish_stamp = Awaiting_finish_stamp } in
  let retained, error = replay_settlement config ~clock pending in
  let detail = match verdict with
    | Retry_dispatch reason -> Schedule_store.running_recovery_reason_to_string
        (Schedule_store.Retryable_dispatch_failure reason)
    | Reject_dispatch (_, detail) -> detail in
  let message = match verdict, error with
    | Retry_dispatch _, None -> detail ^ "; schedule returned to due for retry"
    | Reject_dispatch _, None -> detail
    | (Retry_dispatch _ | Reject_dispatch _), Some failure -> detail ^ "; " ^ settlement_error_to_string failure in
  dispatch_result ~error:message occurrence_id schedule_id Dispatch_failed, retained, error
;;

let safe_consumer_dispatch config ~now ~clock ~attempt consumer signal request =
  Cancel_safe.protect
    ~on_exn:(fun exn ->
      Error
        (Retryable_dispatch_failure
           ("consumer dispatch raised: " ^ Printexc.to_string exn)))
    (fun () ->
       consumer.dispatch
         config
         ~now
         signal
         request
         ~commit_acceptance:(fun detail ->
           match
             Schedule_store.accept_running
               ~finished_at:(clock ())
               config
               ~now
               ~attempt
               ~detail
               ()
           with
           | Ok _ -> Ok Acceptance_committed
           | Error error ->
             Error
               (Retryable_dispatch_failure
                  ("schedule acceptance commit failed: "
                   ^ Schedule_store.store_error_to_string error))))
;;

let dispatch_candidate
      config
      ~now
      ~clock
      consumer
      (signal : wake_signal)
      (request : Schedule_domain.schedule_request)
  =
  let schedule_id = request.Schedule_domain.schedule_id in
  let occurrence_id = signal.occurrence_id in
  match consumer.accepts request with
  | Error reason ->
    (match
       Schedule_store.fail_due_candidate
         ~attempted_at:(clock ())
         config
         ~now
         ~candidate:request
         ~error:reason
     with
     | Ok _ ->
       dispatch_result ~error:reason occurrence_id schedule_id Dispatch_unsupported, None, None
     | Error err ->
       let error =
         Printf.sprintf
           "%s; failed to mark schedule failed: %s"
           reason
           (Schedule_store.store_error_to_string err)
       in
       dispatch_result ~error occurrence_id schedule_id Dispatch_unsupported, None, None)
  | Ok () ->
    (match
       Schedule_store.start_due_candidate
         ~started_at:(clock ())
         config
         ~now
         ~candidate:request
     with
     | Error err ->
       dispatch_result ~error:(Schedule_store.store_error_to_string err) occurrence_id
         schedule_id Dispatch_start_rejected, None, None
     | Ok started ->
       (match
          safe_consumer_dispatch config ~now ~clock ~attempt:started.attempt
            consumer signal started.request
        with
        | Error (Retryable_dispatch_failure detail) ->
          finish_dispatch config ~now ~clock ~attempt:started.attempt
            ~occurrence_id ~schedule_id ~schedule_instance_id:started.request.schedule_instance_id
            (Retry_dispatch detail)
        | Error (Occurrence_dispatch_rejection detail) ->
          finish_dispatch config ~now ~clock ~attempt:started.attempt ~occurrence_id ~schedule_id
            ~schedule_instance_id:started.request.schedule_instance_id
            (Reject_dispatch (Schedule_store.Occurrence_failure, detail))
        | Error (Terminal_dispatch_rejection detail) ->
          finish_dispatch config ~now ~clock ~attempt:started.attempt ~occurrence_id ~schedule_id
            ~schedule_instance_id:started.request.schedule_instance_id
            (Reject_dispatch (Schedule_store.Schedule_failure, detail))
        | Ok (Work_accepted { detail; acceptance_commit = Acceptance_committed }) ->
          dispatch_result ~detail occurrence_id schedule_id Dispatch_succeeded, None, None))
;;

let dispatch_candidates config ~now ~clock consumer candidates =
  let rec loop dispatches = function
    | [] -> List.rev dispatches, None, None
    | (request, signal) :: rest ->
      let result, pending, error = dispatch_candidate config ~now ~clock consumer signal request in
      match pending with
      | Some _ -> List.rev (result :: dispatches), pending, error
      | None -> loop (result :: dispatches) rest
  in loop [] candidates
;;

let replay_settlements config ~clock pending_settlements =
  let pending, errors = List.fold_left
      (fun (pending, errors) intent ->
         let retained, failure = replay_settlement config ~clock intent in
         (match retained with None -> pending | Some value -> value :: pending),
         (match failure with None -> errors | Some value -> value :: errors))
      ([], []) pending_settlements in
  List.rev pending, List.rev errors
;;

module Settlement_key_set = Set.Make (struct
    type t = string * string

    let compare (inst_l, sched_l) (inst_r, sched_r) =
      let c = String.compare inst_l inst_r in
      if c <> 0 then c else String.compare sched_l sched_r
  end)

let tick ~consumer ?clock config ~pending_settlements ~now ~retention_days =
  (* Without a clock every wake stamp copies [now], which is the tick start:
     the store then records a dispatch that took fourteen seconds as one
     that took none. The production caller passes its wall clock; tests that
     reason about a fixed [now] pass nothing and keep their determinism. *)
  let clock =
    match clock with
    | Some clock -> clock
    | None -> fun () -> now
  in
  let progress = ref (pending_settlements, []) in
  let failed error =
    let pending_settlements, settlement_errors = !progress in
    Error { error; pending_settlements; settlement_errors } in
  let pending_settlement_keys =
    List.fold_left
      (fun acc (pending : pending_settlement) ->
         Settlement_key_set.add
           (pending.schedule_instance_id, pending.schedule_id)
           acc)
      Settlement_key_set.empty
      pending_settlements
  in
  let run_fresh () =
    match
      Schedule_store.refresh_due ~may_have_begun:(consumer.may_have_begun config) config ~now
        ~retention_days
    with
    | Error err -> Error (Service_error (Schedule_service.Store_error err))
    | Ok (state, due_changed) ->
      let all_candidates =
        candidates state
        |> List.filter (fun (_, (signal : wake_signal)) ->
             not
               (Settlement_key_set.mem
                  (signal.schedule_instance_id, signal.schedule_id)
                  pending_settlement_keys))
      in
      (* Self-clock (#36213): a consumer may hold a due schedule back when its
         target still carries the previous unconsumed occurrence. Held candidates
         are not dispatched or advanced — they stay due and are reconsidered next
         tick, so dispatch tracks consumption instead of the wall clock. *)
      let held, active =
        List.partition_map
          (fun ((request, (signal : wake_signal)) as candidate) ->
             match
               consumer.defer_wake config ~now ~occurrence_id:signal.occurrence_id request
             with
             | Some reason -> Either.Left { signal; reason }
             | None -> Either.Right candidate)
          all_candidates
      in
      (* Read before anything is dispatched: a dispatch can take seconds, and the
         tick's finish time would then describe the dispatches rather than when
         the holds were decided (#38411). *)
      let held_at = clock () in
      let dispatches, pending, error = dispatch_candidates config ~now ~clock consumer active in
      let retained, errors = !progress in
      let pending_settlements, settlement_errors = match pending with
        | Some intent -> retained @ [ intent ], errors @ Option.to_list error
        | None -> retained, errors in
      progress := pending_settlements, settlement_errors;
      Ok { due_changed; dispatches; held; held_at; pending_settlements; settlement_errors }
  in
  Cancel_safe.protect
    ~on_exn:(fun exn -> failed (Tick_raised (Printexc.to_string exn)))
    (fun () ->
      progress := replay_settlements config ~clock pending_settlements;
      match run_fresh () with Ok result -> Ok result | Error error -> failed error)
;;

let consumption_source_to_string = function
  | Schedule_ledger -> "schedule_ledger"
  | Keeper_queue -> "keeper_queue"
;;

let start_wait_to_string = function
  | Target_unread -> "target_unread"
  | No_worker -> "no_worker"
  | In_queue -> "in_queue"
;;

let hold_reason_to_json = function
  | Waiting_until until -> `Assoc [ "kind", `String "waiting_until"; "until", `Float until ]
  | Previous_occurrence_unconsumed ->
    `Assoc [ "kind", `String "previous_occurrence_unconsumed" ]
  | Consumption_unavailable source ->
    `Assoc [ "kind", `String "consumption_unavailable"
           ; "source", `String (consumption_source_to_string source) ]
  | Target_intake_fenced { target; fence_owner } ->
    `Assoc
      [ "kind", `String "target_intake_fenced"
      ; "target", `String target
      ; "fence_owner", `String fence_owner
      ]
  | Target_not_started { target; wait } ->
    `Assoc
      [ "kind", `String "target_not_started"
      ; "target", `String target
      ; "wait", `String (start_wait_to_string wait)
      ]
;;

let hold_reason_equal left right =
  match left, right with
  | Waiting_until a, Waiting_until b -> Float.equal a b
  | Previous_occurrence_unconsumed, Previous_occurrence_unconsumed -> true
  | Consumption_unavailable a, Consumption_unavailable b -> a = b
  | ( Target_intake_fenced { target; fence_owner }
    , Target_intake_fenced { target = target'; fence_owner = fence_owner' } ) ->
    String.equal target target' && String.equal fence_owner fence_owner'
  | Target_not_started { target; wait }, Target_not_started { target = target'; wait = wait' } ->
    String.equal target target' && wait = wait'
  | Consumption_unavailable _, (Waiting_until _ | Previous_occurrence_unconsumed
                                | Target_intake_fenced _ | Target_not_started _)
  | Waiting_until _, (Consumption_unavailable _ | Previous_occurrence_unconsumed | Target_intake_fenced _ | Target_not_started _)
  | Previous_occurrence_unconsumed, (Consumption_unavailable _ | Waiting_until _ | Target_intake_fenced _ | Target_not_started _)
  | Target_intake_fenced _, (Consumption_unavailable _ | Waiting_until _ | Previous_occurrence_unconsumed | Target_not_started _)
  | Target_not_started _, (Consumption_unavailable _ | Waiting_until _ | Previous_occurrence_unconsumed | Target_intake_fenced _) ->
    false
;;

let newly_held ~previous held =
  let was_held ({ signal; reason } : held) =
    List.exists
      (fun ({ signal = earlier; reason = earlier_reason } : held) ->
         String.equal
           (Schedule_occurrence_id.to_string earlier.occurrence_id)
           (Schedule_occurrence_id.to_string signal.occurrence_id)
         && hold_reason_equal earlier_reason reason)
      previous
  in
  List.filter (fun hold -> not (was_held hold)) held
;;
