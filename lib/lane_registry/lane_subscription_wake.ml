module Sub = Lane_addon_subscription

let wake_id_prefix = "lane-sub-wake:"
let subscription_prefix_of_key sub_key = wake_id_prefix ^ sub_key ^ ":"

let sequence_prefix_of_candidate (candidate : Sub.wake_candidate) =
  Printf.sprintf
    "%s%s:%d:"
    (subscription_prefix_of_key (Sub.key candidate.subscription))
    candidate.instance_id
    candidate.latest_sequence
;;

let schedule_id_of_candidate ?(generation = 0) (candidate : Sub.wake_candidate) =
  Printf.sprintf "%s%d" (sequence_prefix_of_candidate candidate) generation
;;

let sub_key_of_schedule_id (schedule_id : string) : string option =
  let prefix_len = String.length wake_id_prefix in
  let total_len = String.length schedule_id in
  if total_len <= prefix_len || not (String.starts_with ~prefix:wake_id_prefix schedule_id)
  then None
  else (
    match String.index_from_opt schedule_id prefix_len ':' with
    | None -> None
    | Some colon_idx when colon_idx <= prefix_len -> None
    | Some colon_idx -> Some (String.sub schedule_id prefix_len (colon_idx - prefix_len)))
;;

let is_non_terminal_status = function
  | Schedule_domain.Scheduled | Schedule_domain.Due | Schedule_domain.Running -> true
  | Schedule_domain.Succeeded
  | Schedule_domain.Failed
  | Schedule_domain.Cancelled
  | Schedule_domain.Expired -> false
;;

let has_wake_history
    (state : Schedule_store.state)
    (req : Schedule_domain.schedule_request)
  =
  req.prior_instance_ids <> []
  || List.exists
       (fun (w : Schedule_domain.wake_record) ->
          String.equal w.schedule_id req.schedule_id)
       state.wakes
;;

let finite_timestamp_or_neg_inf value =
  if Float.is_finite value then value else Float.neg_infinity
;;

let wake_sort_key (w : Schedule_domain.wake_record) =
  let primary = Option.value w.finished_at ~default:w.started_at in
  finite_timestamp_or_neg_inf primary, finite_timestamp_or_neg_inf w.started_at
;;

let latest_wake_for_instance
    (state : Schedule_store.state)
    (req : Schedule_domain.schedule_request)
  =
  List.fold_left
    (fun best (w : Schedule_domain.wake_record) ->
       if
         not
           (String.equal w.schedule_id req.schedule_id
            && String.equal w.schedule_instance_id req.schedule_instance_id)
       then best
       else (
         match best with
         | None -> Some w
         | Some cur ->
           let w_fin, w_start = wake_sort_key w in
           let cur_fin, cur_start = wake_sort_key cur in
           let cmp = Float.compare w_fin cur_fin in
           if cmp > 0 || (cmp = 0 && Float.compare w_start cur_start > 0)
           then Some w
           else best))
    None
    state.wakes
;;

let failed_wake_blocks_same_sequence
    ~config
    ~keeper_name
    (state : Schedule_store.state)
    (req : Schedule_domain.schedule_request)
  =
  match latest_wake_for_instance state req with
  | None -> true
  | Some (wake : Schedule_domain.wake_record) ->
    (match wake.settlement_kind with
     | Some Schedule_domain.Occurrence_rejected ->
       (match wake.finished_at with
        | None -> true
        | Some failed_at ->
          (match Keeper_meta_store.read_meta_presence config keeper_name with
           | Ok (Keeper_meta_store.Meta_present (meta : Keeper_meta_contract.keeper_meta))
             ->
             (match
                Time_codec.parse_rfc3339_opt
                  ~strict:false
                  meta.Keeper_meta_contract.created_at
              with
              | Some created_at ->
                not
                  (Float.is_finite created_at
                   && Float.is_finite failed_at
                   && Float.compare created_at failed_at > 0)
              | None -> true)
           | Ok Keeper_meta_store.Meta_absent
           | Ok (Keeper_meta_store.Meta_not_current _)
           | Error _ -> true))
     | None
     | Some Schedule_domain.Accepted
     | Some Schedule_domain.Schedule_rejected
     | Some Schedule_domain.Retryable_failure
     | Some Schedule_domain.Process_interrupted
     | Some Schedule_domain.Unsupported_payload
     | Some Schedule_domain.Cancelled_schedule
     | Some Schedule_domain.Orphaned_attempt -> true)
;;

let existing_blocking_wake
    ~config
    ~keeper_name
    (state : Schedule_store.state)
    ~sub_prefix
    ~seq_prefix
  =
  List.find_opt
    (fun (req : Schedule_domain.schedule_request) ->
       (String.starts_with ~prefix:sub_prefix req.schedule_id
        && is_non_terminal_status req.status)
       || (String.starts_with ~prefix:seq_prefix req.schedule_id
           &&
           match req.status with
           | Schedule_domain.Succeeded -> true
           | Schedule_domain.Failed ->
             failed_wake_blocks_same_sequence ~config ~keeper_name state req
           | Schedule_domain.Scheduled
           | Schedule_domain.Due
           | Schedule_domain.Running
           | Schedule_domain.Cancelled
           | Schedule_domain.Expired -> false))
    state.schedules
;;

let notes_read_error_to_string = function
  | Schedule_store.Corrupt_notes_log detail -> "corrupt schedule notes log: " ^ detail
  | Schedule_store.Corrupt_notes_ledger read_err ->
    "corrupt schedule ledger while reading notes: "
    ^ Schedule_store.read_error_to_string read_err
;;

let prune_never_run_cancelled_wake
    ?state
    ~config
    (req : Schedule_domain.schedule_request)
  =
  try
    match sub_key_of_schedule_id req.schedule_id with
    | None -> Ok ()
    | Some _ ->
      let state_result =
        match state with
        | Some s -> Ok s
        | None ->
          Schedule_store.read_state_result config
          |> Result.map_error Schedule_store.read_error_to_string
      in
      (match state_result with
       | Error detail -> Error detail
       | Ok state ->
         (match Schedule_store.find_schedule state ~schedule_id:req.schedule_id with
          | None -> Ok ()
          | Some (current : Schedule_domain.schedule_request) ->
            (match current.status with
             | Schedule_domain.Cancelled
               when String.equal current.schedule_instance_id req.schedule_instance_id
                    && not (has_wake_history state current) ->
               (match
                  Schedule_store.read_notes_for_schedule_result
                    config
                    ~schedule_id:current.schedule_id
                with
                | Ok [] ->
                  (match
                     Schedule_service.prune
                       ~scope:(Schedule_store.Selected_terminal
                                 { schedule_id = current.schedule_id
                                 ; instance_id = current.schedule_instance_id })
                       config
                   with
                   | Ok _ -> Ok ()
                   | Error err -> Error (Schedule_service.service_error_to_string err))
                | Ok (_ :: _) -> Ok ()
                | Error notes_err ->
                  Log.Keeper.warn
                    "lane subscription wake retaining cancelled row after notes read \
                     failure schedule_id=%s error=%s"
                    current.schedule_id
                    (notes_read_error_to_string notes_err);
                  Ok ())
             | Schedule_domain.Cancelled
             | Schedule_domain.Scheduled
             | Schedule_domain.Due
             | Schedule_domain.Running
             | Schedule_domain.Succeeded
             | Schedule_domain.Failed
             | Schedule_domain.Expired -> Ok ())))
  with
  | Eio.Cancel.Cancelled _ as exn ->
    let bt = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace exn bt
  | exn -> Error (Printexc.to_string exn)
;;

let next_generation_schedule_id
    ~config
    (state : Schedule_store.state)
    ~seq_prefix
    (candidate : Sub.wake_candidate)
  =
  let initial_gen =
    List.fold_left
      (fun count (req : Schedule_domain.schedule_request) ->
         if String.starts_with ~prefix:seq_prefix req.schedule_id then count + 1 else count)
      0
      state.schedules
  in
  let rec pick generation =
    let schedule_id = schedule_id_of_candidate ~generation candidate in
    match Schedule_store.find_schedule state ~schedule_id with
    | Some _ -> pick (generation + 1)
    | None ->
      (match Schedule_store.read_notes_for_schedule_result config ~schedule_id with
       | Ok [] -> schedule_id
       | Ok (_ :: _) -> pick (generation + 1)
       | Error notes_err ->
         Log.Keeper.warn
           "lane subscription wake notes check failed during id allocation \
            schedule_id=%s error=%s"
           schedule_id
           (notes_read_error_to_string notes_err);
         schedule_id)
  in
  pick initial_gen
;;

let wake_actor (s : Sub.subscription) : Schedule_domain.actor =
  { id = "lane-subscription:" ^ s.installation_id
  ; kind = Schedule_domain.System
  ; display_name = Some "Lane Subscription Wake"
  }
;;

let cancel_actor : Schedule_domain.actor =
  { id = "lane-subscription:reconciler"
  ; kind = Schedule_domain.System
  ; display_name = Some "Lane Subscription Wake Reconciler"
  }
;;

let build_payload (candidate : Sub.wake_candidate) =
  let open Result.Syntax in
  let s = candidate.subscription in
  let base_payload =
    `Assoc
      [ "kind", `String Schedule_supported_kinds.keeper_wake
      ; ( "body"
        , `Assoc
            [ "keeper_name", `String s.keeper_name
            ; ( "title"
              , `String
                  (Printf.sprintf
                     "Lane update: %s/%s (#%d)"
                     s.installation_id
                     s.output_id
                     candidate.latest_sequence) )
            ; ( "message"
              , `String
                  (Printf.sprintf
                     "Subscribed Add-on Lane output %s/%s in run %s has unread \
                      observations (at least #%d, unread after #%d). Read and \
                      acknowledge all pending observations using \
                      masc_lane_updates with operation=read for run_id=%S, \
                      installation_id=%S, output_id=%S. Some of them may repeat \
                      rows you already acknowledged; go on to the last one."
                     s.installation_id
                     s.output_id
                     s.run_id
                     candidate.latest_sequence
                     candidate.after_sequence
                     s.run_id
                     s.installation_id
                     s.output_id) )
            ] )
      ]
  in
  let* payload =
    Schedule_payload_projection.set_keeper_wake_result_delivery
      ~payload:base_payload
      ~channel:None
  in
  let* () =
    Schedule_payload_projection.validate_request_payload_for_creation_detailed ~payload
    |> Result.map_error Schedule_payload_projection.creation_rejection_message
  in
  Ok payload
;;

module For_testing = struct
  type outcome =
    | Enqueued of string
    | Already_enqueued of string
    | Cancelled_stale of string
    | Skipped_unregistered of string
    | Withdrawn of string
    | Failed of string * string

  let cancel_stale_request ~config (req : Schedule_domain.schedule_request) =
    try
      match
        Schedule_service.cancel
          ~expected_instance_id:req.schedule_instance_id
          config
          ~authority:Schedule_store.Operator_authority
          ~schedule_id:req.schedule_id
          ~cancelled_by:cancel_actor
          ~reason:"lane subscription wake disabled or subscription removed"
          ~withdraw_queued_wakes:(Keeper_schedule_cancel_withdrawal.run config)
      with
      | Ok (cancelled_req : Schedule_domain.schedule_request) ->
        (match prune_never_run_cancelled_wake ~config cancelled_req with
         | Ok () -> ()
         | Error detail ->
           Log.Keeper.warn
             "lane subscription wake prune after cancel failed schedule_id=%s error=%s"
             cancelled_req.schedule_id
             detail);
        Some (Cancelled_stale req.schedule_id)
      | Error ((Schedule_service.Store_error store_err) as err) ->
        (match store_err with
         | Schedule_store.Schedule_not_found
         | Schedule_store.Stale_instance _
         | Schedule_store.Transition_refused _ -> None
         | Schedule_store.Schedule_already_exists
         | Schedule_store.Not_schedule_owner _
         | Schedule_store.Invalid_initial_status _
         | Schedule_store.Invalid_timing _
         | Schedule_store.Occurrence_may_have_begun _
         | Schedule_store.Changed_due_already_past _
         | Schedule_store.Interval_below_runner_tick _
         | Schedule_store.Expiry_before_reachable_due _
         | Schedule_store.Running_wake_absent _
         | Schedule_store.Running_wake_settled _
         | Schedule_store.Schedule_not_due_candidate
         | Schedule_store.Running_attempt_superseded _
         | Schedule_store.Running_attempt_unavailable _
         | Schedule_store.Queued_wake_withdrawal_failed _
         | Schedule_store.Persistence_failed _
         | Schedule_store.Primary_ledger_unavailable _
         | Schedule_store.Corrupt_ledger _ ->
           Some (Failed (req.schedule_id, Schedule_service.service_error_to_string err)))
      | Error
          (( Schedule_service.Invalid_request _
           | Schedule_service.Creation_rejected _
           | Schedule_service.Due_already_past _ ) as err) ->
        Some (Failed (req.schedule_id, Schedule_service.service_error_to_string err))
    with
    | Eio.Cancel.Cancelled _ as exn ->
      let bt = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace exn bt
    | exn -> Some (Failed (req.schedule_id, Printexc.to_string exn))
  ;;

  let reconcile_stale_wakes ~config =
    match Sub.active_wake_subscription_keys ~config with
    | Error detail ->
      [ Failed ("lane-sub-wake:reconcile", "active wake key scan failed: " ^ detail) ]
    | Ok active_keys ->
      (match Schedule_store.read_state_result config with
       | Error read_err ->
         [ Failed ("lane-sub-wake:reconcile", Schedule_store.read_error_to_string read_err) ]
       | Ok state ->
         List.filter_map
           (fun (req : Schedule_domain.schedule_request) ->
              match sub_key_of_schedule_id req.schedule_id with
              | None -> None
              | Some sub_key ->
                (match req.status with
                 | Schedule_domain.Cancelled ->
                   if not (has_wake_history state req)
                   then (
                     match prune_never_run_cancelled_wake ~state ~config req with
                     | Ok () -> ()
                     | Error detail ->
                       Log.Keeper.warn
                         "lane subscription wake prune of stale cancelled row failed \
                          schedule_id=%s error=%s"
                         req.schedule_id
                         detail);
                   None
                 | Schedule_domain.Scheduled | Schedule_domain.Due ->
                   if List.mem sub_key active_keys
                   then None
                   else (
                     match Sub.with_wake_choice ~config ~subscription_key:sub_key
                         (fun ~active -> if active then None else cancel_stale_request ~config req) with
                     | Ok outcome -> outcome
                     | Error detail -> Some (Failed (req.schedule_id, detail)))
                 | Schedule_domain.Running
                 | Schedule_domain.Succeeded
                 | Schedule_domain.Failed
                 | Schedule_domain.Expired -> None))
           state.schedules)
  ;;

  let enqueue_candidate ~now ~runner_tick_sec ~config (candidate : Sub.wake_candidate) =
    let s = candidate.subscription in
    let sub_prefix = subscription_prefix_of_key (Sub.key s) in
    let seq_prefix = sequence_prefix_of_candidate candidate in
    let default_id = schedule_id_of_candidate candidate in
    let chosen_id = ref default_id in
    try
      match Schedule_store.read_state_result config with
      | Error read_err ->
        Failed (default_id, Schedule_store.read_error_to_string read_err)
      | Ok state ->
        (match
           existing_blocking_wake
             ~config
             ~keeper_name:s.keeper_name
             state
             ~sub_prefix
             ~seq_prefix
         with
         | Some existing -> Already_enqueued existing.schedule_id
         | None ->
           (match
              (Atomic.get Workspace_hooks.schedule_wake_target_registered_fn)
                config
                s.keeper_name
            with
            | Ok false -> Skipped_unregistered default_id
            | Error detail ->
              Failed (default_id, "keeper registration read failed: " ^ detail)
            | Ok true ->
              (match build_payload candidate with
               | Error detail -> Failed (default_id, "invalid wake payload: " ^ detail)
               | Ok payload ->
                 let actor = wake_actor s in
                 let coalesced_id = ref None in
                 let insert () =
                   match Schedule_store.read_state_result config with
                   | Error read_err ->
                     Error
                       (Schedule_service.Creation_rejected
                          (Schedule_store.read_error_to_string read_err))
                   | Ok current_state ->
                     (match
                        existing_blocking_wake
                          ~config
                          ~keeper_name:s.keeper_name
                          current_state
                          ~sub_prefix
                          ~seq_prefix
                      with
                      | Some existing ->
                        coalesced_id := Some existing.schedule_id;
                        Error
                          (Schedule_service.Store_error
                             Schedule_store.Schedule_already_exists)
                      | None ->
                        let fresh_id =
                          next_generation_schedule_id
                            ~config
                            current_state
                            ~seq_prefix
                            candidate
                        in
                        chosen_id := fresh_id;
                        Schedule_service.create
                          config
                          ~now
                          ~runner_tick_sec
                          ~schedule_id:fresh_id
                          ~requested_at:now
                          ~requested_by:actor
                          ~scheduled_by:actor
                          ~due_at:now
                          ~payload
                          ~source:Schedule_domain.System_request
                          ~recurrence:Schedule_domain.One_shot
                          ())
                 in
                 let write_request () =
                   (* Scanning and registration can yield to a save. Once admitted,
                      check the current decision and keep it through insertion. *)
                   match Sub.with_wake_choice ~config ~subscription_key:(Sub.key s)
                       (fun ~active -> if active then Result.map Option.some (insert ()) else Ok None) with
                   | Ok result -> result
                   | Error detail -> Error (Schedule_service.Creation_rejected detail)
                 in
                 (match
                    Keeper_schedule_creation_admission.run
                      config
                      ~keeper_name:s.keeper_name
                      write_request
                  with
                  | Ok None -> Withdrawn default_id
                  | Ok (Some (_ : Schedule_domain.schedule_request)) -> Enqueued !chosen_id
                  | Error ((Schedule_service.Store_error store_err) as err) ->
                    (match store_err with
                     | Schedule_store.Schedule_already_exists ->
                       let existing_id =
                         match !coalesced_id with
                         | Some id -> id
                         | None -> !chosen_id
                       in
                       Already_enqueued existing_id
                     | Schedule_store.Schedule_not_found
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
                     | Schedule_store.Running_attempt_superseded _
                     | Schedule_store.Running_attempt_unavailable _
                     | Schedule_store.Stale_instance _
                     | Schedule_store.Queued_wake_withdrawal_failed _
                     | Schedule_store.Persistence_failed _
                     | Schedule_store.Primary_ledger_unavailable _
                     | Schedule_store.Corrupt_ledger _ ->
                       Failed (!chosen_id, Schedule_service.service_error_to_string err))
                  | Error
                      (( Schedule_service.Invalid_request _
                       | Schedule_service.Creation_rejected _
                       | Schedule_service.Due_already_past _ ) as err) ->
                    Failed (!chosen_id, Schedule_service.service_error_to_string err)))))
    with
    | Eio.Cancel.Cancelled _ as exn ->
      let bt = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace exn bt
    | exn -> Failed (!chosen_id, Printexc.to_string exn)
  ;;

  let enqueue_due_wakes_detailed ?now ?runner_tick_sec ~config () =
    let now = match now with Some t -> t | None -> Time_compat.now () in
    let runner_tick_sec =
      match runner_tick_sec with
      | Some tick -> tick
      | None -> Env_config_runtime_services.ScheduleRunner.interval_sec_live ()
    in
    let cancel_outcomes = reconcile_stale_wakes ~config in
    match Sub.unread_wake_candidates ~config with
    | Error detail -> Error detail
    | Ok candidates ->
      let enqueue_outcomes =
        List.map (enqueue_candidate ~now ~runner_tick_sec ~config) candidates
      in
      Ok (cancel_outcomes @ enqueue_outcomes)
  ;;
end

let enqueue_due_wakes ~config =
  try
    match For_testing.enqueue_due_wakes_detailed ~config () with
    | Error detail -> Log.Keeper.warn "lane subscription wake scan failed: %s" detail
    | Ok outcomes ->
      List.iter
        (function
          | For_testing.Enqueued _
          | For_testing.Already_enqueued _
          | For_testing.Cancelled_stale _
          | For_testing.Skipped_unregistered _
          | For_testing.Withdrawn _ -> ()
          | For_testing.Failed (schedule_id, detail) ->
            Log.Keeper.warn
              "lane subscription wake enqueue failed schedule_id=%s error=%s"
              schedule_id
              detail)
        outcomes
  with
  | Eio.Cancel.Cancelled _ as exn ->
    let bt = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace exn bt
  | exn ->
    Log.Keeper.warn
      "lane subscription wake raised unexpectedly: %s"
      (Printexc.to_string exn)
;;

let install () =
  Lane_addon_instance.install_change_observer (fun ~base_path ->
    enqueue_due_wakes ~config:(Workspace.default_config base_path));
  Lane_addon_subscription.install_save_observer enqueue_due_wakes
;;
