(** Event-Layer stimulus intake for the keeper heartbeat loop.

    Extracted from [keeper_heartbeat_loop.ml] (lines 375-553) as part of
    the godfile decomp campaign. Owns:

    - the [heartbeat_event_intake] record returned to the heartbeat loop;
    - per-class string labels used in Otel_metric_store and log lines;
    - per-stimulus observation ([observe_single_heartbeat_stimulus]);
    - the bounded-batch intake function ([heartbeat_event_intake]) that reads
      one durable snapshot. *)

open Keeper_meta_contract
open Keeper_types_profile

let pending_board_event_of_stimulus ~base_path ~meta_after_triage stim =
  Keeper_world_observation.pending_board_event_of_stimulus ~base_path ~meta:meta_after_triage stim
;;

type stimulus_intake_result =
  | Stimulus_observed of Keeper_world_observation.pending_board_event list
  | Stimulus_board_unavailable of Keeper_world_observation_board_signal.board_unavailable
  | Stimulus_connector_retry_later of Keeper_external_attention.read_error
  | Stimulus_connector_missing of string
  | Stimulus_owner_mention_withdrawn of string
  | Stimulus_owner_mention_cable_unread of string
  | Stimulus_ask_retry_later of Keeper_ask_store.read_error
  | Stimulus_ask_missing of string
  | Stimulus_ask_not_answered of string
  | Stimulus_fork_unavailable of string * string
  | Stimulus_completion_rejection_obsolete
  | Stimulus_completion_rejection_retry_later of string
  | Stimulus_invalid_verdict of string

type event_queue_intake_error =
  | Pending_selection_failed of string
  | Board_unavailable of Keeper_world_observation_board_signal.board_unavailable
  | Connector_read_failed of Keeper_external_attention.read_error
  | Connector_item_missing of string
  | Owner_mention_cable_unread of string
  | Ask_read_failed of Keeper_ask_store.read_error
  | Fork_result_unavailable of string * string
  | Completion_rejection_read_failed of string
  | Invalid_verdict of string

let event_queue_intake_error_to_string = function
  | Owner_mention_cable_unread event_id ->
    "cannot read which cable brings a post that calls the owner: " ^ event_id
  | Pending_selection_failed detail ->
    "event queue pending selection failed: " ^ detail
  | Board_unavailable unavailable ->
    "Board input unavailable: " ^ Keeper_world_observation_board_signal.unavailable_to_string unavailable
  | Connector_read_failed error ->
    "connector attention intake retry: " ^ Keeper_external_attention.read_error_to_string error
  | Connector_item_missing event_id ->
    "connector attention item missing: " ^ event_id
  | Ask_read_failed error ->
    "ask answer intake retry: " ^ Keeper_ask_store.read_error_to_string error
  | Invalid_verdict detail -> "invalid Task verdict for intake: " ^ detail
  | Completion_rejection_read_failed detail ->
    "completion rejection authority intake retry: " ^ detail
  | Fork_result_unavailable (id,detail) -> "fork result unavailable " ^ id ^ ": " ^ detail
;;

let event_queue_intake_error_reason_label = function
  | Pending_selection_failed _ -> "event_queue_selection_failed"
  | Board_unavailable { error = Board.Read_source_unavailable _; _ } ->
    "event_queue_board_source_unavailable"
  | Board_unavailable { error = (Board.Read_invalid_id _ | Board.Read_post_not_found _
                              | Board.Read_comment_not_found _); _ } ->
    "event_queue_board_unavailable"
  | Connector_read_failed _ -> "event_queue_connector_read_failed"
  | Connector_item_missing _ -> "event_queue_connector_item_missing"
  | Owner_mention_cable_unread _ -> "event_queue_owner_mention_cable_unread"
  | Ask_read_failed _ -> "event_queue_ask_read_failed"
  | Invalid_verdict _ -> "event_queue_invalid_verdict"
  | Completion_rejection_read_failed _ -> "event_queue_completion_rejection_read_failed"
  | Fork_result_unavailable _ -> "event_queue_fork_result_unavailable"
;;

let event_queue_intake_error_counts_as_cycle_failure = function
  | Pending_selection_failed _ -> true
  | Connector_read_failed _ | Connector_item_missing _ | Owner_mention_cable_unread _
  | Board_unavailable _ | Ask_read_failed _
  | Completion_rejection_read_failed _ | Invalid_verdict _
  | Fork_result_unavailable _ -> false
;;

let classify_pending_board_event_result = function
  | Ok events_opt -> Stimulus_observed (Option.to_list events_opt)
  | Error (unavailable : Keeper_world_observation_board_signal.board_unavailable) ->
    (match unavailable.error with
     | Board.Read_source_unavailable _ -> Stimulus_board_unavailable unavailable
     | Board.Read_invalid_id _ | Board.Read_post_not_found _ | Board.Read_comment_not_found _ ->
       Stimulus_observed [])
;;

let completion_rejection_intake ~config ~(meta_after_triage : keeper_meta) stim
      (rejection : Keeper_event_queue.completion_authority_rejection) =
  match Workspace_task_rejection_outbox.standing config
    ~task_id:rejection.car_task_id ~verification_id:rejection.car_verification_id
    ~producer:meta_after_triage.name ~reason:rejection.car_reason
    ~authority:rejection.car_authority with
  | Error detail -> Stimulus_completion_rejection_retry_later detail
  | Ok Workspace_task_rejection_outbox.Obsolete -> Stimulus_completion_rejection_obsolete
  | Ok Workspace_task_rejection_outbox.Current ->
    (match pending_board_event_of_stimulus ~base_path:config.base_path ~meta_after_triage stim with
     | Ok events -> Stimulus_observed (Option.to_list events)
     | Error unavailable ->
       Stimulus_completion_rejection_retry_later
         (Keeper_world_observation_board_signal.unavailable_to_string unavailable))
;;

(* A Board read that answers no row names a swept post or an id that does not
   parse, and reading again gives the same answer. The stimulus is consumed so
   it cannot be reselected on every snapshot. *)
let pending_board_events_of_checked_stimulus ~(config : Workspace_utils.config) ~meta_after_triage stim =
  let base_path = config.base_path in
  match stim.Keeper_event_queue.payload with
  | Keeper_event_queue.Completion_authority_rejected rejection ->
    completion_rejection_intake ~config ~meta_after_triage stim rejection
  | Keeper_event_queue.Fork_completed completion ->
    (match Keeper_fork_workspace.read_pocket ~config ~keeper:meta_after_triage.name
       ~trace:(Keeper_id.Trace_id.to_string meta_after_triage.runtime.trace_id)
       ~post_id:stim.post_id completion with
     | Ok { pocket; made_in } ->
       Stimulus_observed
         [ Keeper_world_observation.pending_board_event_of_fork
             ~keeper_name:meta_after_triage.name ~arrived_at:stim.arrived_at ~made_in completion
             ~pocket ]
     | Error detail -> Stimulus_fork_unavailable (completion.fk_id, detail))
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Tool_result_ready _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Schedule_due _ | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Hitl_resolved _ | Keeper_event_queue.Ask_answered _
  | Keeper_event_queue.Task_outcome _
  | Keeper_event_queue.Task_cancelled _ | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _ | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Check_run_finished _ | Keeper_event_queue.Patchbay_event _ ->
  let read_result = pending_board_event_of_stimulus ~base_path ~meta_after_triage stim in
  match read_result with
  | Ok _ -> classify_pending_board_event_result read_result
  | Error (unavailable : Keeper_world_observation_board_signal.board_unavailable) ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ObservationQueryFailures)
      ~labels:
        [ ( "operation"
          , Runtime_observation_query_operation.(to_label Board_stimulus_intake) )
        ]
      ();
    let disposition =
      match unavailable.error with
      | Board.Read_source_unavailable _ -> "retaining"
      | Board.Read_invalid_id _ | Board.Read_post_not_found _ | Board.Read_comment_not_found _ ->
        "consuming"
    in
    Log.Keeper.warn
      "stimulus intake: board read unavailable, %s stimulus \
       stimulus_id=%s keeper=%s: %s"
      disposition
      stim.Keeper_event_queue.post_id
      meta_after_triage.name
      (Keeper_world_observation_board_signal.unavailable_to_string unavailable);
    classify_pending_board_event_result read_result
;;

let pending_board_events_of_stimulus_result ~config ~meta_after_triage stim =
  match Keeper_verdict_input.check stim with
  | Error detail -> Stimulus_invalid_verdict detail
  | Ok () -> pending_board_events_of_checked_stimulus ~config ~meta_after_triage stim
;;

let record_event_queue_stimulus_turn_finished
      ~(ctx : _ context)
      ~keeper_name
      ~disposition
      (stimulus : Keeper_event_queue.stimulus)
  =
  try
    Keeper_reaction_ledger.record_event_queue_turn_finished
      ~base_path:ctx.config.base_path
      ~keeper_name
      ~disposition
      stimulus
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Keeper.error
      "turn exit: failed to persist event queue turn-finished reaction \
       post_id=%s keeper=%s: %s"
      stimulus.Keeper_event_queue.post_id
      keeper_name
      (Printexc.to_string exn)
;;

let record_event_queue_stimulus_turn_started
      ~(ctx : _ context)
      ~keeper_name
      (stimulus : Keeper_event_queue.stimulus)
  =
  try
    Keeper_reaction_ledger.record_event_queue_turn_started
      ~base_path:ctx.config.base_path
      ~keeper_name
      stimulus
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Keeper.error
      "turn entry: failed to persist event queue stimulus reaction post_id=%s \
       (keeper=%s): %s"
      stimulus.post_id
      keeper_name
      (Printexc.to_string exn)
;;

type heartbeat_event_intake = {
  pending_board_events : Keeper_world_observation.pending_board_event list;
  source_batch : Keeper_heartbeat_source_batch.t;
  diagnostic_selection : Keeper_event_queue_state.pending_selection option;
  event_queue_intake_error : event_queue_intake_error option;
  event_queue_triggers : Keeper_world_observation.event_queue_trigger list;
  waiting_for_slack : bool;
      (** This snapshot held work pending app verification. *)
}

let recorded_attention_item_by_event_id ~base_path ~keeper_name ~event_id =
  Keeper_external_attention.recorded_items_by_event_ids
    ~base_path ~keeper_name ~event_ids:[ event_id ]
  |> Result.map (List.assoc_opt event_id)
;;

(* A post that called the owner waits in the queue like any other. The cable
   that brought it may be off, or its channel taken out, by the time a turn
   can open (RFC a-cable-brings-the-posts-that-call-the-owner D6). *)
let owner_mention_standing ~base_path ~keeper_name item =
  match Slack_message_admission.owner_mention_channel item with
  | None -> `Stands
  | Some channel_id ->
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    (match Patchbay_connector_path.read_owner_mention ~config_root ~keeper_name ~channel_id with
     | Ok (Some _) -> `Stands
     | Ok None -> `Withdrawn
     | Error () -> `Unread)
;;

let event_queue_trigger_of_stimulus (stim : Keeper_event_queue.stimulus) =
  match stim.payload with
  | Keeper_event_queue.Bootstrap -> Some Keeper_world_observation.Bootstrap_stimulus
  | Keeper_event_queue.Tool_result_ready _ ->
    Some Keeper_world_observation.Tool_result_ready_stimulus
  | Keeper_event_queue.Schedule_due _ ->
    Some Keeper_world_observation.Scheduled_automation_stimulus
  | Keeper_event_queue.Connector_attention _ ->
    Some Keeper_world_observation.Connector_attention_stimulus
  | Keeper_event_queue.Ask_answered _ ->
    (* A dedicated turn_reason for the same reason the HITL one below has it:
       the prompt has to steer the keeper back to the question it asked, not
       let it proceed on its own state as if nothing came back. *)
    Some Keeper_world_observation.Ask_answered_stimulus
  | Keeper_event_queue.Hitl_resolved _ ->
    (* Give the HITL-resolution wake a dedicated turn_reason so
       the prompt can steer the keeper back to the originating conversation
       instead of silently proceeding on its own state. This changes only how
       the turn is described, not whether it runs. *)
    Some Keeper_world_observation.Hitl_resolved_stimulus
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Check_run_finished _
  | Keeper_event_queue.Fork_completed _ ->
    (* No dedicated turn_reason: like the other async-completion wakes, the
       stimulus itself forces the keeper to re-run its cycle and proceed on its
       own state. The answer travels in the Board Activity row, so the turn
       does not have to be named for the Keeper to read it. *)
    None
  | Keeper_event_queue.Completion_authority_rejected _ ->
    Some Keeper_world_observation.Completion_authority_rejection_stimulus
  (* The authoritative approval observation carries the verdict and selects
     its wake policy in the cycle decision. *)
  | Keeper_event_queue.Task_outcome _ -> None
  (* The observed row carries the cable's wake and the cycle decision reads it
     there, so a [carry] row cannot open a turn through a trigger. *)
  | Keeper_event_queue.Patchbay_event _ -> None
  (* Dedicated turn_reason: the author has to be able to tell a cancellation
     wake from an autonomous tick, otherwise the turn is indistinguishable from
     the 96%-of-turns scheduled channel and the cancellation reads as noise. *)
  | Keeper_event_queue.Task_cancelled _ ->
    Some Keeper_world_observation.Task_cancellation_stimulus
  (* Dedicated turn_reason: the transcript scan reports the same message as
     [Mention_pending] only while the row is still ahead of the ack watermark.
     The queue entry is the durable delivery, so the turn names it as such. *)
  | Keeper_event_queue.Workspace_message _ ->
    Some Keeper_world_observation.Workspace_message_stimulus
;;

let observe_single_heartbeat_stimulus
      ~(ctx : _ context)
      ~meta_after_triage
      ?connector_attention_items
      ?ask_rows
      (stim : Keeper_event_queue.stimulus)
  =
  let class_str = Keeper_event_queue.payload_kind_label stim.payload in
  let intake_result =
    match stim.payload with
    | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ | Keeper_event_queue.Board_attention _ ->
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Schedule_due sw ->
      Log.Keeper.info
        "turn entry: scheduled wake observed schedule_id=%s due_at=%.3f (keeper=%s)"
        sw.schedule_id
        sw.due_at
        meta_after_triage.name;
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Completion_authority_rejected _ ->
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Task_cancelled cancellation ->
      Log.Keeper.info
        "turn entry: task cancellation observed task_id=%s cancelled_by=%s \
         (keeper=%s)"
        cancellation.tc_task_id
        cancellation.tc_cancelled_by
        meta_after_triage.name;
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Ask_answered answered ->
      (* The ask_id is a pointer only; the answer stays in Keeper_ask_store.
         Load it here and promote it to a pending observation, the same split
         Connector_attention makes — a wake carrying no answer is one the
         Keeper cannot act on, which is how this feature went unused. *)
      let rows = match ask_rows with
        | Some snapshot -> snapshot
        | None -> Keeper_ask_store.rows_result
            ~base_path:ctx.config.base_path ~keeper_name:meta_after_triage.name in
      (match rows with
       | Error error -> Stimulus_ask_retry_later error
       | Ok Keeper_ask_store.Missing_log -> Stimulus_ask_missing answered.ask_id
       | Ok (Keeper_ask_store.Stored_rows rows) ->
         match List.assoc_opt answered.ask_id rows with
         | Some (ask, Keeper_ask.Answered_by { answers; responder; answered_at }) ->
           Log.Keeper.info
             "turn entry: ask answer observed ask_id=%s (keeper=%s)"
             answered.ask_id meta_after_triage.name;
           Stimulus_observed
             [ Keeper_world_observation.pending_board_event_of_ask_answer
                 ~meta:meta_after_triage ~ask ~answers ~responder ~answered_at ]
         | Some (_, Keeper_ask.Open)
         | Some (_, Keeper_ask.Withdrawn_because _) ->
           Stimulus_ask_not_answered answered.ask_id
         | None -> Stimulus_ask_missing answered.ask_id)
    | Keeper_event_queue.Bootstrap ->
      Log.Keeper.info
        "turn entry: bootstrap stimulus observed (keeper=%s)"
        meta_after_triage.name;
      Stimulus_observed []
    | Keeper_event_queue.Connector_attention ca ->
      (* The stimulus woke this keeper.
         The event_id is a pointer only; the message/surface content stays in
         Keeper_external_attention. Load it here and promote it to a pending
         observation so the turn has real connector context instead of a
         contentless wake reason. *)
      let recorded_item =
        match connector_attention_items with
        | Some preloaded ->
          (* The caller already loaded every batch member's
             attention item in one scan (see
             [connector_attention_items_of_batch] below) — reuse it instead
             of re-scanning the whole event log for this one id. *)
          Result.map (List.assoc_opt ca.event_id) preloaded
        | None ->
          recorded_attention_item_by_event_id
            ~base_path:ctx.config.base_path
            ~keeper_name:meta_after_triage.name
            ~event_id:ca.event_id
      in
      (match recorded_item with
       | Error error -> Stimulus_connector_retry_later error
       | Ok None -> Stimulus_connector_missing ca.event_id
       | Ok (Some item) ->
         (match
            owner_mention_standing ~base_path:ctx.config.base_path
              ~keeper_name:meta_after_triage.name item
          with
          | `Withdrawn -> Stimulus_owner_mention_withdrawn ca.event_id
          | `Unread -> Stimulus_owner_mention_cable_unread ca.event_id
          | `Stands ->
            Log.Keeper.info
              "turn entry: connector attention stimulus observed event_id=%s (keeper=%s)"
              ca.event_id
              meta_after_triage.name;
            Stimulus_observed
              [ Keeper_world_observation.pending_board_event_of_external_attention
                  ~meta:meta_after_triage item ]))
    | Keeper_event_queue.Hitl_resolved r ->
      (* The approval has left the queue, so this cycle no longer skips. There
         is no observation to fabricate: the typed resolution itself is
         threaded as cycle context. *)
      Log.Keeper.info
        "turn entry: hitl resolution observed approval=%s decision=%s (keeper=%s)"
        r.approval_id
        (Keeper_event_queue.hitl_resolution_decision_to_string r.decision)
        meta_after_triage.name;
      Stimulus_observed []
    | Keeper_event_queue.Delegate_completed dc ->
      (* A turn this Keeper asked another to run has ended. The answer is
         surfaced as a pending_board_event so this turn acts on it (a non-empty
         list, unlike Bootstrap which injects nothing). *)
      (* The level comes from the outcome: a delegation the asker is still
         waiting on that could not finish is not routine. *)
      (match dc.dc_terminal with
       | Keeper_event_queue.Delegate_failed _ -> Log.Keeper.warn
       | Keeper_event_queue.Delegate_replied _ | Keeper_event_queue.Delegate_no_reply -> Log.Keeper.info)
        "turn entry: delegation answer observed operation_id=%s from=%s \
         outcome=%s (keeper=%s)"
        dc.dc_operation_id
        dc.dc_keeper
        (match dc.dc_terminal with
         | Keeper_event_queue.Delegate_replied _ -> "replied"
         | Keeper_event_queue.Delegate_no_reply -> "no_reply"
         | Keeper_event_queue.Delegate_failed _ -> "failed")
        meta_after_triage.name;
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Tool_result_ready _
    | Keeper_event_queue.Fork_completed _ ->
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Composition_completed cc ->
      (* Same shape as [Delegate_completed]: work this Keeper started and did
         not wait for has settled, surfaced as a pending_board_event so this
         turn acts on it instead of the Keeper having to remember the id. *)
      (match cc.cc_terminal with
       | Keeper_event_queue.Composition_failed _
       | Keeper_event_queue.Composition_cancelled _ -> Log.Keeper.warn
       | Keeper_event_queue.Composition_succeeded -> Log.Keeper.info)
        "turn entry: composition result observed request_id=%s tool=%s \
         outcome=%s (keeper=%s)"
        cc.cc_request_id
        cc.cc_tool
        (match cc.cc_terminal with
         | Keeper_event_queue.Composition_succeeded -> "succeeded"
         | Keeper_event_queue.Composition_failed _ -> "failed"
         | Keeper_event_queue.Composition_cancelled _ -> "cancelled")
        meta_after_triage.name;
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Task_outcome _ ->
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Patchbay_event event ->
      Log.Keeper.info
        "turn entry: patchbay event observed event_id=%s (keeper=%s)"
        event.pe_event_id
        meta_after_triage.name;
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Check_run_finished finish ->
      Log.Keeper.info
        "turn entry: check run end observed run_id=%s (keeper=%s)"
        finish.cr_run_id
        meta_after_triage.name;
      pending_board_events_of_stimulus_result ~config:ctx.config ~meta_after_triage stim
    | Keeper_event_queue.Workspace_message message ->
      (* The transcript row committed at the delivery boundary carries the
         content and the message lane reads it, so there is no observation to
         fabricate here — injecting one would put the same message in front of
         the keeper twice. *)
      Log.Keeper.info
        "turn entry: keeper message observed request_id=%s from=%s (keeper=%s)"
        message.wmsg_request_id
        message.wmsg_from
        meta_after_triage.name;
      Stimulus_observed []
  in
  match intake_result with
  | Stimulus_board_unavailable _
  | Stimulus_connector_retry_later _ | Stimulus_connector_missing _
  | Stimulus_owner_mention_withdrawn _ | Stimulus_owner_mention_cable_unread _
  | Stimulus_ask_retry_later _ | Stimulus_ask_missing _
  | Stimulus_completion_rejection_obsolete | Stimulus_completion_rejection_retry_later _
  | Stimulus_invalid_verdict _
  | Stimulus_ask_not_answered _ | Stimulus_fork_unavailable _ -> intake_result
  | Stimulus_observed _ ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string StimulusObserved)
      ~labels:[ "keeper", meta_after_triage.name; "class", class_str ]
      ();
    Log.Keeper.info
      "turn entry: observed stimulus stimulus_id=%s post_id=%s urgency=%s class=%s (keeper=%s)"
      (Keeper_reaction_ledger.stimulus_id_of_event_queue stim)
      stim.post_id
      (Keeper_event_queue.urgency_to_string stim.urgency)
      class_str
      meta_after_triage.name;
    intake_result
;;

module Slack_locations = Set.Make (struct
  type t = Keeper_continuation_channel.slack_location
  let compare = Stdlib.compare
end)

(* The queue already ranked these rows. Hold a verifying conversation before
   it can claim an approval batch or a turn, including older rows without a
   registration at that same destination. No row moves or receives an ACK. *)
let available_rows ~keeper_name ~source rows =
  let scope row =
    let (item : Keeper_event_queue.stimulus) = source row in
    match Keeper_event_queue.continuation_channel_of_payload item.payload with
    | Some (Slack { registration; _ } as route) ->
      Option.map
        (fun location ->
          location, Option.is_some registration && Keeper_event_queue_time.finite item)
        (Keeper_continuation_channel.slack_location route)
    | None | Some (Dashboard _ | Discord _ | Imessage _ | Telegram _ | Gate _ | Keeper _
                  | Unrouted _) -> None
  in
  Connector_laws.available_wakes scope Slack_locations.empty Slack_locations.add
    Slack_locations.mem (Slack_apps.verification_pending ~keeper_name) rows
;;

let available_selections ~base_path ~keeper_name =
  Keeper_registry_event_queue.intake_selections_result ~base_path keeper_name
  |> Result.map (available_rows ~keeper_name
        ~source:(fun (s : Keeper_event_queue_state.pending_selection) -> s.source))
;;

module Decision_line = Keeper_scheduling_laws.Decision_line

(* A person calls a request off by taking it out of the queue or by stopping
   its turn. A turn that a server stop cut is [Interrupted_by_restart]. *)
let request_stage : Keeper_chat_operation.state -> Decision_line.stage = function
  | Keeper_chat_operation.Queued -> Decision_line.Stands
  | Keeper_chat_operation.Running _ -> Decision_line.Runs
  | Keeper_chat_operation.Cancelled _
  | Keeper_chat_operation.Failed
      { failure = { kind = Keeper_chat_operation.Turn_cancelled; _ }; _ } ->
    Decision_line.Called_off
  | Keeper_chat_operation.Succeeded _
  | Keeper_chat_operation.Failed
      { failure =
          { kind =
              ( Keeper_chat_operation.Interrupted_by_restart
              | Keeper_chat_operation.Turn_exception
              | Keeper_chat_operation.Store_unavailable
              | Keeper_chat_operation.No_queued_operation
              | Keeper_chat_operation.Invalid_input
              | Keeper_chat_operation.Turn_invariant
              | Keeper_chat_operation.Delivery_failed )
          ; _
          }
      ; _
      } -> Decision_line.Ended
;;

(* Who a queued row is for. Only a decision can belong to a chat request: the
   approval names the request that asked, and the stored run of that request
   names the approvals it stopped for. An approval that is still pending is
   [Not_yet] for anybody. *)
let row_owner ~base_path (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  (* Nothing else has to settle first: the answer is already durable when the
     wake is enqueued. *)
  | Keeper_event_queue.Ask_answered _ -> Ok Decision_line.A_turn
  | Keeper_event_queue.Hitl_resolved { approval_id; decision = _; channel = _ } ->
    let open Result.Syntax in
    let* observed =
      Keeper_approval_queue.observe_waiting_request ~base_path ~id:approval_id
      |> Result.map_error Keeper_approval_queue_result.storage_error_to_string
    in
    (match observed with
     | None -> Ok (Decision_line.whose None)
     | Some { Keeper_approval_queue.waiting_decision = None; _ } -> Ok Decision_line.Not_yet
     | Some { Keeper_approval_queue.waiting_request; waiting_decision = Some _ } ->
       (match waiting_request.origin.source with
        | Keeper_approval_origin.Admitted_sources _
        | Keeper_approval_origin.No_admitted_source -> Ok (Decision_line.whose None)
        | Keeper_approval_origin.Direct_operation operation_id ->
          let path =
            Keeper_chat_operation_store.path_for_keeper
              ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path)
              ~keeper_name:waiting_request.keeper_name
          in
          let* request =
            Eio_guard.run_in_systhread ~label:"approval-request" (fun () ->
              Keeper_chat_operation_inspection.inspect_request_approvals ~path ~operation_id)
            |> Result.map_error Keeper_chat_operation_store.error_to_string
          in
          Ok
            (Decision_line.whose
               (Option.map
                  (fun (request : Keeper_chat_operation_inspection.request_approvals) ->
                     { Decision_line.at_stage = request_stage request.request_state
                     ; names = List.mem approval_id request.approval_ids
                     })
                  request))))
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Schedule_due _
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
  | Keeper_event_queue.Fork_completed _
  | Keeper_event_queue.Task_outcome _
  | Keeper_event_queue.Patchbay_event _ ->
    Ok Decision_line.A_turn
;;

(* Check before opening a HITL batch or promoting a scheduled wake.
   Damaged historical rows remain in the queue for inspection. *)
let row_owner_or_hold ~base_path (stimulus : Keeper_event_queue.stimulus) =
  if not (Keeper_event_queue_time.finite stimulus) then Decision_line.Not_yet
  else (
    match row_owner ~base_path stimulus with
    | Ok owner -> owner
    | Error detail ->
      (* Held, as with an approval still pending, but said aloud: a broken
         store would otherwise hold every HITL resolution out of intake with
         the same silence as one not yet resolved. *)
      Log.Keeper.warn
        "turn entry: HITL resolution held back because its approval or the \
         request that asked could not be read post=%s: %s"
        stimulus.post_id
        detail;
      Decision_line.Not_yet)
;;

(* A queued approved resolution whose durable record is gone is retired by
   [reconcile_spent_selection] when the queue reaches it. Projecting it into
   an earlier turn would hand the replay an id with nothing behind it. A read
   failure keeps the entry projectable, as before: the store may answer
   inside the turn. *)
let resolution_has_durable_record
      ~base_path
      (resolution : Keeper_event_queue.hitl_resolution)
  =
  match resolution.decision with
  | Keeper_event_queue.Hitl_rejected _ -> true
  | Keeper_event_queue.Hitl_approved ->
    (match
       Keeper_approval_queue.approved_resolution_delivery
         ~base_path
         ~id:resolution.approval_id
     with
     | Ok _ -> true
     | Error error ->
       (match Keeper_approval_queue_result.resolution_absence_of_grant_error error with
        | Some _ -> false
        | None -> true))
;;

(* A resolution whose continuation slot is settled has nothing left for a
   turn to do: the turn that received its replay completed, checkpointed, or
   failed after the provider answered. Projecting it again hands the model
   evidence it already consumed, which is the loop #32956 measured (one
   approval on 24 turns). [reconcile_spent_selection] retires the queue entry
   when the queue reaches it. *)
let continuation_settled
      ~base_path
      ~keeper_name
      (resolution : Keeper_event_queue.hitl_resolution)
  =
  Keeper_approval_queue.continuation_settled_chat_projection_present
    ~base_path
    ~keeper_name
    ~approval_id:resolution.approval_id
;;

(* #28809: a ready [Hitl_resolved] may sit behind the stimulus that woke this
   turn — typically a redelivered workspace message whose own earlier turn
   deferred on that very approval. The resolution is durable truth in the
   approval journal, not queue-ordered content, so a turn may project it as
   cycle context without admitting it (the queue entry is untouched here).
   After the projected replay spends the grant and the receiving turn settles
   the continuation, [reconcile_spent_selection] retires the still-queued
   entry without costing a turn; until then the resolution is projected
   again, because the model has not seen its outcome yet. A decision that a
   chat request can still take from the approval store is never lent. *)
let ready_hitl_resolution_peek ~base_path ~keeper_name =
  match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
  | Error _ -> None
  | Ok pending ->
    let pending, _ = available_rows ~keeper_name ~source:Fun.id (Keeper_event_queue.to_list pending) in
    List.find_map
      (fun (stimulus : Keeper_event_queue.stimulus) ->
         match stimulus.payload with
         | Keeper_event_queue.Hitl_resolved resolution ->
           (match row_owner_or_hold ~base_path stimulus with
            | Decision_line.A_turn
              when resolution_has_durable_record ~base_path resolution
                   && not (continuation_settled ~base_path ~keeper_name resolution) ->
              Some resolution
            | Decision_line.A_turn | Decision_line.Nobody | Decision_line.Not_yet -> None)
         | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
         | Keeper_event_queue.Board_attention _
         | Keeper_event_queue.Bootstrap
         | Keeper_event_queue.Schedule_due _
         | Keeper_event_queue.Connector_attention _
         | Keeper_event_queue.Ask_answered _
         | Keeper_event_queue.Completion_authority_rejected _
         | Keeper_event_queue.Task_cancelled _
         | Keeper_event_queue.Workspace_message _
         | Keeper_event_queue.Delegate_completed _
         | Keeper_event_queue.Composition_completed _
         | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
         | Keeper_event_queue.Fork_completed _
         | Keeper_event_queue.Task_outcome _
         | Keeper_event_queue.Patchbay_event _ -> None)
      pending
;;

(* A selection can be ready to intake and still have nothing left for a turn to
   do, because the work it refers to settled elsewhere. Delivering one costs a
   full turn and leaves the entry at the queue head, so a turn that checkpoints
   instead of completing re-reads the same entry on the next cycle and the
   Keeper makes no progress for as long as that entry stays spent. Retire them
   here, before a turn is spent on them. *)
type spent_selection_reconciliation =
  | Selection_actionable
  | Spent_grant_replay_acknowledged
  | Tool_result_hint_retired
  | Absent_grant_retired of
      { approval_id : string
      ; absence : Keeper_approval_queue_result.resolution_absence
      }

(* Route support and the wake status of the receipts a turn can read. *)
type tool_result_outbox_view =
  | Route_cannot_consume
  | Unowned_receipts of Keeper_client_tool_outbox_wake.automatic_wakes

(* One read of the Keeper's meta and unowned outbox, kept for one turn entry.
   A row is enqueued only after its receipt is retained ([notify] loads the
   outbox, then enqueues), so a read taken after the rows were listed finds
   each row's receipt either still pending or already acknowledged. A receipt
   acknowledged after this read still looks pending: that row is admitted and
   the next turn entry retires it. Reading the whole outbox again for every
   row made retiring N rows N full loads of N receipts. *)
let tool_result_outbox_reader ~config ~keeper_name =
  let read () =
    let open Result.Syntax in
    let* meta = Keeper_meta_store.read_effective_meta config keeper_name in
    match meta with
    | Some meta when Keeper_client_tool_outbox_wake.route_can_consume meta ->
      let* snapshot =
        Keeper_client_tool_outbox_wake.automatic_wakes
          ~base_path:config.Workspace_utils.base_path ~keeper_name
      in
      Ok (Unowned_receipts snapshot)
    | Some _ | None -> Ok Route_cannot_consume
  in
  let cached = lazy (read ()) in
  fun () -> Lazy.force cached
;;

(* What intake reads again, under the queue owner lock, before it drops an ask
   pointer whose ask looked unanswered. *)
type ask_pointer_recheck =
  | Ask_answered_since of Keeper_ask_store.rows_snapshot
  | Ask_recheck_unreadable of Keeper_ask_store.read_error

let recheck_ask_pointer ~base_path ~keeper_name ~ask_id () =
  match Keeper_ask_store.rows_result ~base_path ~keeper_name with
  | Error error -> Ok (Some (Ask_recheck_unreadable error))
  | Ok Keeper_ask_store.Missing_log -> Ok None
  | Ok (Keeper_ask_store.Stored_rows rows as snapshot) ->
    (match List.assoc_opt ask_id rows with
     | Some (_, Keeper_ask.Answered_by _) -> Ok (Some (Ask_answered_since snapshot))
     | Some (_, (Keeper_ask.Open | Keeper_ask.Withdrawn_because _)) | None -> Ok None)
;;

(* The receipt of a result row that opens no turn, and why it opens none. One
   whose route cannot consume results is retired without a look at the store:
   unreadable evidence stays untouched while unrelated work proceeds, and
   Codex re-entry resumes authoritative receipt reads. *)
let spent_result_row view selection =
  match Keeper_client_tool_outbox_wake.selected_result selection with
  | None -> None
  | Some receipt_id ->
    (match view with
     | Route_cannot_consume -> Some (receipt_id, "route_not_ready")
     | Unowned_receipts wakes ->
       (match Keeper_client_tool_outbox_wake.eligibility wakes ~receipt_id with
        | Can_wake -> None
        | Held -> Some (receipt_id, "held_after_failure")
        | No_unowned_result -> Some (receipt_id, "no_unowned_result")))
;;

let reconcile_spent_source
      ~config
      ~keeper_name
      (selection : Keeper_event_queue_state.pending_selection)
  =
  match selection.source.Keeper_event_queue.payload with
  (* Its receipt waits to be read: a spent result row is retired before. *)
  | Tool_result_ready _
  | Schedule_due _ -> Ok Selection_actionable
  | Hitl_resolved {approval_id; decision=Keeper_event_queue.Hitl_approved; _}
    when Keeper_approval_queue.continuation_settled_chat_projection_present
      ~base_path:config.Workspace_utils.base_path ~keeper_name ~approval_id ->
    (* The native input receipt proves delivery, independently of whether the
       model chose to spend a non-replayable one-shot grant. Keep that grant's
       authority untouched while retiring the delivered input wake. *)
    (match Keeper_registry_event_queue.ack_pending_result
       ~base_path:config.Workspace_utils.base_path keeper_name ~selection with
     | Ok () -> Ok Spent_grant_replay_acknowledged
     | Error message -> Error ("native continuation input ack failed: " ^ message))
  | Hitl_resolved
      { approval_id; decision = Keeper_event_queue.Hitl_approved; _ } ->
    (* An approved grant is one-shot, but consumption alone is not terminal:
       host replay consumes before running the effect, then durably records the
       outcome. If evidence or journal persistence fails after the effect,
       [Keeper_gate_replay] keeps the raw result in-process and needs this wake
       to repair publication without running the effect again.

       Retire only [consumed + durable outcome + continuation settlement]. The
       settlement is written after the replay-owning model turn completed,
       durably checkpointed, or failed after the provider answered (#32956:
       a failed continuation used to leave no receipt, so the same approval
       rode 24 turns); without it, a crash between effect journaling and
       model continuation must replay the evidence into a fresh turn instead of
       silently draining the wake. A read error, an unconsumed grant, or a
       consumed grant without its outcome stays actionable. *)
    (match Keeper_approval_queue.approved_resolution_delivery
             ~base_path:config.Workspace_utils.base_path
             ~id:approval_id
     with
     | Ok
         { request
         ; state = Keeper_approval_queue_result.Resolution_consumed
         ; replay_outcome = Some replay_outcome
         ; _
         } ->
       (match
          Keeper_approval_queue.ensure_resolution_chat_projection
            ~base_path:config.Workspace_utils.base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some request.tool_name)
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
        with
        | Error message -> Error ("approval resolution projection failed: " ^ message)
        | Ok () ->
          (match
             Keeper_approval_queue.ensure_replay_chat_projection
               ~base_path:config.Workspace_utils.base_path
               ~keeper_name
               ~approval_id
               ~tool_name:(Some request.tool_name)
               ~outcome:replay_outcome
           with
           | Error message -> Error ("approval replay projection failed: " ^ message)
           | Ok () ->
             if
               not
                 (Keeper_approval_queue.continuation_settled_chat_projection_present
                    ~base_path:config.Workspace_utils.base_path
                    ~keeper_name
                    ~approval_id)
             then Ok Selection_actionable
             else
               (match
                  Keeper_registry_event_queue.ack_pending_result
                    ~base_path:config.Workspace_utils.base_path
                    keeper_name
                    ~selection
                with
                | Error message ->
                  Error ("spent grant replay ack failed: " ^ message)
                | Ok () -> Ok Spent_grant_replay_acknowledged)))
     | Ok
         { request
         ; state =
             ( Keeper_approval_queue_result.Resolution_unconsumed
             | Keeper_approval_queue_result.Resolution_consumed )
         ; replay_outcome = None
         ; _
         }
     | Ok
         { request
         ; state = Keeper_approval_queue_result.Resolution_unconsumed
         ; replay_outcome = Some _
         ; _
         } ->
       (match
          Keeper_approval_queue.ensure_resolution_chat_projection
            ~base_path:config.Workspace_utils.base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some request.tool_name)
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
        with
        | Ok () -> Ok Selection_actionable
        | Error message -> Error ("approval resolution projection failed: " ^ message))
     | Error error ->
       let project_approved () =
         Keeper_approval_queue.ensure_resolution_chat_projection
           ~base_path:config.Workspace_utils.base_path
           ~keeper_name
           ~approval_id
           ~tool_name:None
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       in
       (match Keeper_approval_queue_result.resolution_absence_of_grant_error error with
        | None ->
          (* A read failure: the store may answer on the next turn. *)
          (match project_approved () with
           | Ok () -> Ok Selection_actionable
           | Error message ->
             Error ("approval resolution projection failed: " ^ message))
        | Some absence ->
          (* The store's answer is a fact that reading again will not change:
             nothing stands behind this entry to replay. A turn spent on it
             failed the same way every cycle after a store version cut removed
             the delivery rows while the queues kept their wakes (#33373), so
             the entry is retired here. The queued decision is projected as the
             resolution only where the store holds no decision of its own; a
             store that recorded a rejection already speaks for itself. *)
          let projection =
            match absence with
            | Keeper_approval_queue_result.Resolution_not_approved -> Ok ()
            | Keeper_approval_queue_result.Resolution_missing
            | Keeper_approval_queue_result.Resolution_still_pending
            | Keeper_approval_queue_result.Resolution_workspace_mismatch _ ->
              project_approved ()
          in
          (match projection with
           | Error message ->
             Error ("approval resolution projection failed: " ^ message)
           | Ok () ->
             (match
                Keeper_registry_event_queue.ack_pending_result
                  ~base_path:config.Workspace_utils.base_path
                  keeper_name
                  ~selection
              with
              | Error message ->
                Error ("absent grant retirement ack failed: " ^ message)
              | Ok () -> Ok (Absent_grant_retired { approval_id; absence })))))
  | Hitl_resolved
      { approval_id; decision = Keeper_event_queue.Hitl_rejected rationale; _ } ->
    (match
       Keeper_approval_queue.ensure_resolution_chat_projection
         ~base_path:config.Workspace_utils.base_path
         ~keeper_name
         ~approval_id
         ~tool_name:None
         ~decision:(Keeper_approval_queue_rules_types.Decision.Reject rationale)
     with
     | Ok () ->
       if
         not
           (Keeper_approval_queue.continuation_settled_chat_projection_present
              ~base_path:config.Workspace_utils.base_path
              ~keeper_name
              ~approval_id)
       then Ok Selection_actionable
       else
         (match
            Keeper_registry_event_queue.ack_pending_result
              ~base_path:config.Workspace_utils.base_path
              keeper_name
              ~selection
          with
          | Error message ->
            Error ("rejected approval continuation ack failed: " ^ message)
          | Ok () -> Ok Spent_grant_replay_acknowledged)
     | Error message -> Error ("approval resolution projection failed: " ^ message))
  | Ask_answered _
  | Board_routing_pending _ | Board_signal _
  | Board_attention _
  | Bootstrap
  | Connector_attention _
  | Completion_authority_rejected _
  (* A committed approval cannot be un-committed, so the selection stays worth
     a turn — the same rule as the rejection twin beside it. *)
  | Task_outcome _
  (* A committed cancellation cannot be undone or settled elsewhere, so the
     selection is always still worth a turn. *)
  | Task_cancelled _
  (* A committed workspace message cannot be withdrawn, so the selection stays
     worth a turn. *)
  | Workspace_message _
  (* An answer that has arrived cannot be un-sent, so the selection stays worth
     a turn. *)
  | Delegate_completed _
  (* A settled composition cannot un-settle, so the selection stays worth a
     turn. *)
  | Composition_completed _ | Check_run_finished _ | Fork_completed _
  (* The event happened; nothing settles the row elsewhere. *)
  | Patchbay_event _ ->
    Ok Selection_actionable
;;

(* The request that asked is read before the slot, because it settles the slot
   first and stops naming the approval after that. *)
let reconcile_unspent_row ~config ~keeper_name
      (selection : Keeper_event_queue_state.pending_selection) =
  let open Result.Syntax in
  let base_path = config.Workspace_utils.base_path in
  let* owner =
    row_owner ~base_path selection.source
    |> Result.map_error (fun detail -> "approval owner read failed: " ^ detail)
  in
  let* reconciled =
    reconcile_spent_source ~config ~keeper_name selection
  in
  match owner, reconciled with
  | Decision_line.Nobody, Selection_actionable ->
    Keeper_registry_event_queue.ack_pending_result ~base_path keeper_name ~selection
    |> Result.map (fun () -> Spent_grant_replay_acknowledged)
    |> Result.map_error (fun detail -> "chat request approval ack failed: " ^ detail)
  | Decision_line.Not_yet, Selection_actionable ->
    Error "the approval is pending, or the chat request that asked can still take the decision"
  | Decision_line.A_turn, Selection_actionable
  | ( (Decision_line.Nobody | Decision_line.A_turn | Decision_line.Not_yet)
    , ( Spent_grant_replay_acknowledged | Tool_result_hint_retired
      | Absent_grant_retired _ ) ) ->
    Ok reconciled
;;

let reconcile_spent_selection_with ~tool_result_outbox ~config ~keeper_name ~behind selection =
  let open Result.Syntax in
  let* spent =
    match Keeper_client_tool_outbox_wake.selected_result selection with
    | None -> Ok (fun _ -> None)
    | Some _ -> Result.map spent_result_row (tool_result_outbox ())
  in
  match spent selection with
  | None ->
    let+ reconciled = reconcile_unspent_row ~config ~keeper_name selection in
    reconciled, behind
  | Some first ->
    let retired, behind =
      List.partition_map
        (fun row ->
           match spent row with
           | Some why -> Either.Left (row, why)
           | None -> Either.Right row)
        behind
    in
    let+ () =
      Keeper_registry_event_queue.ack_all_pending_result
        ~base_path:config.Workspace_utils.base_path
        keeper_name
        ~selections:(selection :: List.map fst retired)
    in
    List.iter
      (fun (receipt_id, reason) ->
         Log.Keeper.info ~keeper_name
           "turn entry: retired inactive tool result hint keeper=%s receipt=%s reason=%s"
           keeper_name receipt_id reason)
      (first :: List.map snd retired);
    Tool_result_hint_retired, behind
;;

let reconcile_spent_selection ~config ~keeper_name selection =
  reconcile_spent_selection_with
    ~tool_result_outbox:(tool_result_outbox_reader ~config ~keeper_name)
    ~config
    ~keeper_name
    ~behind:[]
    selection
  |> Result.map fst
;;

(* A Slack or Discord conversation gets a turn of its own, so the woken turn
   can name it and answer there (RFC a-keeper-asks-in-discord-and-edits-its-own-post
   D1). A row of any other channel shares a turn with work that has none. *)
type intake_source_scope =
  | General_sources
  | Routed_attention
  | Conversation_attention of Keeper_continuation_channel.t
  | Conversation_approval of Keeper_continuation_channel.t
  | Fork_delivery
  | Unrouted_scheduled_work
  | Scheduled_delivery of Keeper_continuation_channel.t

let routed_scope ~approval channel =
  if not (Keeper_continuation_channel.has_own_turn channel) then Routed_attention
  else if approval then Conversation_approval channel
  else Conversation_attention channel

let source_scope (selection : Keeper_event_queue_state.pending_selection) =
  match selection.source.payload with
  | Keeper_event_queue.Fork_completed _ -> Fork_delivery
  | Keeper_event_queue.Hitl_resolved r -> routed_scope ~approval:true r.channel
  | Keeper_event_queue.Schedule_due { result_delivery = None; _ } -> Unrouted_scheduled_work
  | Keeper_event_queue.Schedule_due { result_delivery = Some channel; _ } ->
    Scheduled_delivery channel
  (* A tool result always carries a channel. One started by a turn without a
     channel carries the kind that names no conversation, so it replies
     nowhere and shares a turn with scheduled work that has no result
     delivery. The other kinds below keep any channel as a conversation: an
     approval resolved without a channel is not admitted with scheduled work,
     because an approved replay turn does not write the message that carries
     a scheduled request. *)
  | Keeper_event_queue.Tool_result_ready { tr_channel; _ }
    when not (Keeper_continuation_channel.is_routable tr_channel) -> General_sources
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ | Board_attention _ | Bootstrap
  | Connector_attention _
  | Ask_answered _ | Completion_authority_rejected _ | Task_cancelled _
  | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Tool_result_ready _ | Check_run_finished _ | Task_outcome _ | Patchbay_event _ ->
    match Keeper_event_queue.continuation_channel_of_payload selection.source.payload with
    | None -> General_sources
    | Some channel -> routed_scope ~approval:false channel

let merge_source_scope left right = match left,right with
  (* A conversation turn has one thread. Bind the whole batch on the first
     successful read, including asks and tool results. Resuming a grant
     additionally requires the original sender and delivery binding. *)
  | Conversation_attention a, Conversation_attention b ->
    if Keeper_continuation_channel.same_conversation a b then Some left else None
  | Conversation_approval a, Conversation_approval b ->
    if Keeper_continuation_channel.same_route a b then Some left else None
  | (Conversation_attention _ | Conversation_approval _),
    (General_sources | Routed_attention | Fork_delivery | Unrouted_scheduled_work | Scheduled_delivery _)
  | (General_sources | Routed_attention | Fork_delivery | Unrouted_scheduled_work | Scheduled_delivery _),
    (Conversation_attention _ | Conversation_approval _)
  | Conversation_approval _, Conversation_attention _
  | Conversation_attention _, Conversation_approval _ -> None
  (* A successful read admits just this pocket. Two occurrences can name
     the same destination yet belong to different source turns. *)
  | Fork_delivery, (General_sources | Routed_attention | Unrouted_scheduled_work
                   | Scheduled_delivery _ | Fork_delivery)
  | (General_sources | Routed_attention | Unrouted_scheduled_work | Scheduled_delivery _),
    Fork_delivery -> None
  | General_sources, General_sources -> Some General_sources
  | General_sources, Routed_attention | Routed_attention, General_sources
  | Routed_attention, Routed_attention -> Some Routed_attention
  | General_sources, Unrouted_scheduled_work | Unrouted_scheduled_work, General_sources
  | Unrouted_scheduled_work, Unrouted_scheduled_work -> Some Unrouted_scheduled_work
  | Scheduled_delivery left, Scheduled_delivery right ->
    if Keeper_continuation_channel.same_route left right then Some (Scheduled_delivery left)
    else None
  | Routed_attention, Unrouted_scheduled_work | Unrouted_scheduled_work, Routed_attention
  | Scheduled_delivery _, (General_sources | Routed_attention | Unrouted_scheduled_work)
  | (General_sources | Routed_attention | Unrouted_scheduled_work), Scheduled_delivery _ -> None

let extended_source_scope admitted selection =
  let scope = source_scope selection in
  match admitted with None -> Some scope | Some current -> merge_source_scope current scope

let immediate_patchbay stimulus =
  Option.is_some (Keeper_event_queue.patchbay_event stimulus)
  && Keeper_arrived_stimuli.follows_up_at_once stimulus
;;

let immediate_patchbay_pending ~(ctx : _ context) ~keeper_name =
  let opens_a_turn = Keeper_person_wake.opens_a_turn ~keeper_name in
  match
    Keeper_registry_event_queue.peek_when_result
      ~base_path:ctx.config.base_path
      keeper_name
      ~now:(Time_compat.now ())
      ~ready:(fun row -> opens_a_turn row && immediate_patchbay row)
  with
  | Ok (Some _) -> true
  | Ok None -> false
  | Error detail ->
    Log.Keeper.warn ~keeper_name "startup queue read failed: %s" detail;
    false
;;

let intake
      ~wake
      ~eligible
      ~ctx
      ~meta_after_triage
  =
  (* One turn observes a bounded batch of
     ready sources from this durable snapshot. The queue is a wake/attention
     layer, not a second work tracker: admitting one row per turn made a
     steady arrival rate an unbounded backlog even while every Keeper remained
     alive.

     Connector attention keeps a conversation boundary:
     only the first readable ready connector conversation is eligible, while rows for
     other conversations remain pending for their own routed turn. *)
  let base_path = ctx.config.base_path in
  let keeper_name = meta_after_triage.name in
  let connector_attention_event_id (s : Keeper_event_queue.stimulus) =
    match s.Keeper_event_queue.payload with
    | Keeper_event_queue.Connector_attention { event_id; _ } -> Some event_id
    | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
    | Keeper_event_queue.Board_attention _
    | Keeper_event_queue.Bootstrap
    | Keeper_event_queue.Schedule_due _
    | Keeper_event_queue.Hitl_resolved _
    | Keeper_event_queue.Ask_answered _
    | Keeper_event_queue.Completion_authority_rejected _
    | Keeper_event_queue.Task_cancelled _
    | Keeper_event_queue.Workspace_message _
    | Keeper_event_queue.Delegate_completed _
    | Keeper_event_queue.Composition_completed _
    | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
    | Keeper_event_queue.Fork_completed _
    | Keeper_event_queue.Task_outcome _
    | Keeper_event_queue.Patchbay_event _ ->
      None
  in
  let opens_a_turn = Keeper_person_wake.opens_a_turn ~keeper_name in
  let ready_batch selections =
    let hitl_batch = ref (Ok Keeper_hitl_resolution_batch.empty) in
    let admitted =
      List.filter
        (fun (selection : Keeper_event_queue_state.pending_selection) ->
           (* In the batch, a row that opens no turn would have the turn of
              every other row refused. *)
           let joins_a_turn = opens_a_turn selection.source in
           eligible selection.source
           &&
           match row_owner_or_hold ~base_path selection.source with
           | Decision_line.Not_yet -> false
           (* Retired when the queue reaches it, as is a decision that somebody
              has received. It joins no turn, so it fences no decision that is
              for one, and it leaves the queue of a person's Keeper too. *)
           | Decision_line.Nobody -> true
           | Decision_line.A_turn ->
           match selection.source.payload with
           | Keeper_event_queue.Hitl_resolved resolution
             when continuation_settled ~base_path ~keeper_name resolution -> true
           | Keeper_event_queue.Hitl_resolved resolution ->
             (* An incompatible ready input fences the remaining HITL suffix.
                Independent source families keep their existing admission;
                an unready input never reaches this compatibility decision. *)
             joins_a_turn
             &&
             (match !hitl_batch with
              | Error _ -> false
              | Ok batch ->
                match Keeper_hitl_resolution_batch.try_append
                  ~base_path ~keeper_name batch resolution with
                | Ok joined -> hitl_batch := Ok joined; true
                | Error error -> hitl_batch := Error error; false)
           (* Every other kind is eligible here; the Connector snapshot
              below selects one readable conversation. A new kind is listed here on
              purpose, so whether it may share a batch is decided, not
              inherited. *)
           | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
           | Keeper_event_queue.Board_attention _
           | Keeper_event_queue.Bootstrap
           | Keeper_event_queue.Schedule_due _
           | Keeper_event_queue.Connector_attention _
           | Keeper_event_queue.Ask_answered _
           | Keeper_event_queue.Completion_authority_rejected _
           | Keeper_event_queue.Task_cancelled _
           | Keeper_event_queue.Workspace_message _
           | Keeper_event_queue.Delegate_completed _
           | Keeper_event_queue.Composition_completed _
           | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
           | Keeper_event_queue.Fork_completed _
           | Keeper_event_queue.Task_outcome _
           | Keeper_event_queue.Patchbay_event _ ->
             joins_a_turn)
        selections
    in
    (* A fork occupies the turn alone. With both reactions and spontaneous
       work disabled, it cannot open that turn, even at a periodic boundary.
       Let a ready schedule or carry supply its own authority. The actual
       intake still selects, verifies and settles only what it observed. *)
    let exclusive s = match source_scope s with
      | Fork_delivery | Conversation_attention _ | Conversation_approval _ -> true
      | General_sources | Routed_attention | Unrouted_scheduled_work | Scheduled_delivery _ -> false in
    let periodic, resume = match wake with
      | Keeper_world_observation.Periodic_tick -> true, false
      | Attention_wake -> false, false
      | Deferred_runtime_lane {periodic_due} -> periodic_due, true in
    let scheduled (s : Keeper_event_queue_state.pending_selection) =
      Option.is_some (Keeper_event_queue.scheduled_wake s.source) in
    let carry (s : Keeper_event_queue_state.pending_selection) =
      Keeper_stimulus_wake_policy.carried s.source in
    Keeper_fork_laws.intake_order scheduled carry (List.exists exclusive admitted)
      (Keeper_lifecycle_gate_env.enabled Reactive meta_after_triage)
      (Keeper_lifecycle_gate_env.enabled Proactive meta_after_triage)
      periodic resume admitted
  in
  let max_events = Env_config_keeper.KeeperAdmissionBounds.max_events () in
  let is_board_source (selection : Keeper_event_queue_state.pending_selection) =
    match selection.source.payload with
    | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ | Keeper_event_queue.Board_attention _ -> true
    | Keeper_event_queue.Ask_answered _
    | Keeper_event_queue.Bootstrap
    | Keeper_event_queue.Schedule_due _
    | Keeper_event_queue.Connector_attention _
    | Keeper_event_queue.Hitl_resolved _
    | Keeper_event_queue.Completion_authority_rejected _
    | Keeper_event_queue.Task_cancelled _
    | Keeper_event_queue.Workspace_message _
    | Keeper_event_queue.Delegate_completed _
    | Keeper_event_queue.Composition_completed _
    | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
    | Keeper_event_queue.Fork_completed _
    | Keeper_event_queue.Task_outcome _
    | Keeper_event_queue.Patchbay_event _ -> false
  in
  let observe_batch selections =
    (* Defer the one Connector snapshot until admission reaches a Connector.
       Index once, then select the first readable conversation and withdraw
       missing pointers in one linear pass without per-pointer reconciliation. *)
    let module Connector_item_map = Map.Make (String) in
    let connector_snapshot = ref None in
    let ask_snapshot = ref None in
    let admitted_scope = ref None in
    let prepare_connectors selections =
      let event_ids = List.filter_map
        (fun (selection : Keeper_event_queue_state.pending_selection) ->
          connector_attention_event_id selection.source) selections in
      let loaded = Keeper_external_attention.recorded_items_by_event_ids
        ~base_path ~keeper_name ~event_ids
        |> Result.map (fun pairs ->
          List.fold_left
            (fun acc (id, item) -> Connector_item_map.add id item acc)
            Connector_item_map.empty
            pairs) in
      connector_snapshot := Some loaded;
      match loaded with
      | Error _ -> selections, None
      | Ok items ->
        let first_channel = ref None in
        let first_missing = ref None in
        let missing_count = ref 0 in
        let selected = List.filter
          (fun (selection : Keeper_event_queue_state.pending_selection) ->
            match connector_attention_event_id selection.source with
            | None -> true
            | Some _ when Option.is_none (extended_source_scope !admitted_scope selection) -> false
            | Some event_id when not (Connector_item_map.mem event_id items) ->
              incr missing_count;
              (match !first_missing with
               | None -> first_missing := Some (selection, Connector_item_missing event_id)
               | Some _ -> ());
              false
            | Some _ ->
              match Keeper_event_queue.connector_attention_channel selection.source.payload with
              | None -> false
              | Some channel ->
                match !first_channel with
                | None -> first_channel := Some channel; true
                | Some first -> Keeper_continuation_channel.same_conversation channel first)
          selections in
        if !missing_count > 0 then
          Log.Keeper.warn
            "turn entry: retaining missing connector attention keeper=%s count=%d"
            keeper_name !missing_count;
        selected, !first_missing
    in
    let tool_result_outbox = tool_result_outbox_reader ~config:ctx.config ~keeper_name in
    let rec loop
          remaining
          observations_rev
          selections_rev
          first_withdrawn
          selections
      =
      match remaining, selections with
      | 0, _ | _, [] ->
        ( List.rev observations_rev
        , List.rev selections_rev
        , first_withdrawn
        , None )
      | _, (selection : Keeper_event_queue_state.pending_selection) :: rest
        when Option.is_none (extended_source_scope !admitted_scope selection) ->
        (* Another invocation/conversation, or a channel-less general source,
           stays durable for its own turn. Skipping does not ACK it or spend
           this batch's existing admission allowance. *)
        loop remaining observations_rev selections_rev first_withdrawn rest
      | _, (selection : Keeper_event_queue_state.pending_selection) :: _
        when Option.is_none !connector_snapshot
             && Option.is_some (connector_attention_event_id selection.source) ->
        let selections, missing = prepare_connectors selections in
        let first_withdrawn = match first_withdrawn with
          | None -> missing | Some _ as kept -> kept in
        loop remaining observations_rev selections_rev first_withdrawn selections
      | _, selection :: rest ->
        (match
           reconcile_spent_selection_with
             ~tool_result_outbox
             ~config:ctx.config
             ~keeper_name
             ~behind:rest
             selection
         with
         | Error message ->
           ( List.rev observations_rev
           , List.rev selections_rev
           , first_withdrawn
           , Some (selection, Pending_selection_failed message) )
         | Ok (Spent_grant_replay_acknowledged, rest) ->
           Log.Keeper.info
             "turn entry: acknowledged a Gate resolution that needs no turn \
              keeper=%s"
             keeper_name;
           loop remaining observations_rev selections_rev first_withdrawn rest
         | Ok (Tool_result_hint_retired, behind) ->
           loop remaining observations_rev selections_rev first_withdrawn behind
         | Ok (Absent_grant_retired { approval_id; absence }, rest) ->
           Log.Keeper.warn
             "turn entry: retired approved Gate resolution without a durable \
              record keeper=%s approval=%s store=%s"
             keeper_name
             approval_id
             (Keeper_approval_queue_result.resolution_absence_to_string absence);
           loop remaining observations_rev selections_rev first_withdrawn rest
         | Ok (Selection_actionable, rest) ->
           let connector_attention_items =
             match connector_attention_event_id selection.source with
             | None -> None
             | Some event_id ->
               Option.map (Result.map (fun items ->
                 match Connector_item_map.find_opt event_id items with
                 | None -> [] | Some item -> [event_id, item])) !connector_snapshot
           in
           let retain_for_retry error =
             Log.Keeper.warn
               "turn entry: retaining unavailable stimulus keeper=%s: %s"
               keeper_name (event_queue_intake_error_to_string error);
             let first_withdrawn = match first_withdrawn with
               | None -> Some (selection, error)
               | Some _ as kept -> kept
             in
             loop remaining observations_rev selections_rev first_withdrawn rest
           in
           let ack_terminal_ask ~ask_id detail =
             (* The answer route admits this pointer before it records the
                answer, inside the same queue owner lock, so an ask this
                snapshot read as unanswered may have been answered since.
                Decide the ACK under that lock from a fresh read. An answer
                recorded since then is observed now, from that read. A
                missing log, an absent ask id, or an Open or Withdrawn ask
                there cannot gain this pointer's answer: the append-only log
                gives a later answer its own admission. Retaining such a
                source would reselect the same poison every heartbeat, so it
                is withdrawn with the typed terminal ACK a Board source with
                no remaining observation gets. *)
             (match
                Keeper_registry_event_queue.ack_pending_unless_result
                  ~base_path
                  keeper_name
                  ~selection
                  ~withhold:(recheck_ask_pointer ~base_path ~keeper_name ~ask_id)
              with
              | Ok Keeper_event_queue_persistence.Ack_committed ->
                Log.Keeper.info
                  "turn entry: acknowledged terminal ask answer keeper=%s: %s"
                  keeper_name
                  detail;
                loop remaining observations_rev selections_rev first_withdrawn rest
              | Ok (Keeper_event_queue_persistence.Ack_withheld (Ask_answered_since snapshot)) ->
                Log.Keeper.info
                  "turn entry: ask answered while its pointer was read keeper=%s ask_id=%s"
                  keeper_name
                  ask_id;
                ask_snapshot := Some (Ok snapshot);
                loop remaining observations_rev selections_rev first_withdrawn (selection :: rest)
              | Ok (Keeper_event_queue_persistence.Ack_withheld (Ask_recheck_unreadable error)) ->
                retain_for_retry (Ask_read_failed error)
              | Error message ->
                let failure_detail =
                  "failed to acknowledge terminal ask answer source ("
                  ^ detail
                  ^ "): "
                  ^ message
                in
                ( List.rev observations_rev
                , List.rev selections_rev
                , first_withdrawn
                , Some (selection, Pending_selection_failed failure_detail) ))
           in
           let ask_rows = match selection.source.payload with
             | Keeper_event_queue.Ask_answered _ ->
               let snapshot = match !ask_snapshot with
                 | Some snapshot -> snapshot
                 | None ->
                   let snapshot = Keeper_ask_store.rows_result ~base_path ~keeper_name in
                   ask_snapshot := Some snapshot;
                   snapshot in
               Some snapshot
             | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ | Keeper_event_queue.Board_attention _
             | Keeper_event_queue.Bootstrap
             | Keeper_event_queue.Schedule_due _ | Keeper_event_queue.Connector_attention _
             | Keeper_event_queue.Hitl_resolved _ | Keeper_event_queue.Completion_authority_rejected _
             | Keeper_event_queue.Task_cancelled _ | Keeper_event_queue.Workspace_message _
             | Keeper_event_queue.Delegate_completed _ | Keeper_event_queue.Composition_completed _ | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
             | Keeper_event_queue.Fork_completed _
             | Keeper_event_queue.Task_outcome _ | Keeper_event_queue.Patchbay_event _ -> None
           in
           (match
              observe_single_heartbeat_stimulus
                ~ctx
                ~meta_after_triage
                ?connector_attention_items
                ?ask_rows
                selection.source
            with
            | Stimulus_connector_missing event_id ->
              Log.Keeper.warn
                "turn entry: retaining missing connector attention keeper=%s event_id=%s"
                keeper_name event_id;
              let first_withdrawn = match first_withdrawn with
                | None -> Some (selection, Connector_item_missing event_id)
                | Some _ as kept -> kept
              in
              loop remaining observations_rev selections_rev first_withdrawn rest
            | Stimulus_connector_retry_later error ->
              Log.Keeper.warn
                "turn entry: retaining unread connector attention keeper=%s: %s"
                keeper_name (Keeper_external_attention.read_error_to_string error);
              let first_withdrawn = match first_withdrawn with
                | None -> Some (selection, Connector_read_failed error)
                | Some _ as kept -> kept
              in
              (* Every Connector row uses the same failed store snapshot. Leave
                 the rest pending without repeating reconciliation and warnings;
                 independent source kinds can still fill the admission batch. *)
              let rest = List.filter (fun (selection : Keeper_event_queue_state.pending_selection) ->
                Option.is_none (connector_attention_event_id selection.source)) rest in
              loop remaining observations_rev selections_rev first_withdrawn rest
            | Stimulus_owner_mention_cable_unread event_id ->
              retain_for_retry (Owner_mention_cable_unread event_id)
            | Stimulus_owner_mention_withdrawn event_id ->
              (match Keeper_registry_event_queue.ack_pending_result
                 ~base_path keeper_name ~selection with
               | Ok () ->
                 Log.Keeper.info
                   "turn entry: no cable brings this post any more event_id=%s (keeper=%s)"
                   event_id keeper_name;
                 loop remaining observations_rev selections_rev first_withdrawn rest
               | Error message ->
                 ( List.rev observations_rev
                 , List.rev selections_rev
                 , first_withdrawn
                 , Some (selection, Pending_selection_failed
                     ("failed to acknowledge a post no cable brings any more: " ^ message)) ))
            | Stimulus_ask_retry_later error -> retain_for_retry (Ask_read_failed error)
            | Stimulus_ask_missing ask_id ->
              ack_terminal_ask ~ask_id ("ask answer source missing: " ^ ask_id)
            | Stimulus_ask_not_answered ask_id ->
              ack_terminal_ask ~ask_id ("ask source has no recorded answer: " ^ ask_id)
            | Stimulus_completion_rejection_retry_later detail ->
              retain_for_retry (Completion_rejection_read_failed detail)
            | Stimulus_invalid_verdict detail -> retain_for_retry (Invalid_verdict detail)
            | Stimulus_completion_rejection_obsolete ->
              (match Keeper_registry_event_queue.ack_pending_result
                 ~base_path keeper_name ~selection with
               | Ok () ->
                 loop remaining observations_rev selections_rev first_withdrawn rest
               | Error message ->
                 ( List.rev observations_rev
                 , List.rev selections_rev
                 , first_withdrawn
                 , Some (selection, Pending_selection_failed
                     ("failed to acknowledge obsolete completion rejection: " ^ message)) ))
            | Stimulus_fork_unavailable (id,detail) ->
              retain_for_retry (Fork_result_unavailable (id,detail))
            | Stimulus_board_unavailable unavailable ->
              let error = Board_unavailable unavailable in
              Log.Keeper.warn "turn entry: retaining unavailable Board stimulus keeper=%s: %s"
                keeper_name (event_queue_intake_error_to_string error);
              let first_withdrawn = match first_withdrawn with
                | None -> Some (selection, error) | Some _ as kept -> kept in
              loop remaining observations_rev selections_rev first_withdrawn rest
            | Stimulus_observed [] when is_board_source selection ->
              (* Permanent Board absence is terminal before dispatch. It is the
                 one safe empty-source ACK: the post id cannot become readable
                 later, while retaining it would reselect the same poison on
                 every snapshot. *)
              (match
                 Keeper_registry_event_queue.ack_pending_result
                   ~base_path
                   keeper_name
                   ~selection
               with
               | Ok () ->
                 Log.Keeper.info
                   "turn entry: acknowledged Board stimulus with no remaining \
                    observation stimulus_id=%s keeper=%s"
                   selection.source.post_id
                   keeper_name;
                 loop remaining observations_rev selections_rev first_withdrawn rest
               | Error message ->
                 let detail =
                   "failed to acknowledge Board stimulus with no remaining \
                    observation: "
                   ^ message
                 in
                 ( List.rev observations_rev
                 , List.rev selections_rev
                 , first_withdrawn
                 , Some (selection, Pending_selection_failed detail) ))
            | Stimulus_observed observations ->
              (* Choose only after the source read succeeds. An unread
                 Add-on must not anchor the batch and starve independent work. *)
              admitted_scope := extended_source_scope !admitted_scope selection;
              loop
                (remaining - 1)
                (List.rev_append observations observations_rev)
                (selection :: selections_rev)
                first_withdrawn
                rest))
    in
    let observations, admitted, withdrawn, error = loop max_events [] [] None selections in
    let connector_items =
      match !connector_snapshot with
      | None | Some (Error _) -> []
      | Some (Ok items) ->
        List.filter_map (fun (selection : Keeper_event_queue_state.pending_selection) ->
          match connector_attention_event_id selection.source with
          | None -> None
          | Some id -> Option.map (fun item -> id, item) (Connector_item_map.find_opt id items))
          admitted
    in
    observations, admitted, withdrawn, error, connector_items
  in
  let ( queued_observations
      , observed_selections
      , first_withdrawn
      , hard_error
      , connector_items
      , waiting_for_slack )
    =
    match available_selections ~base_path ~keeper_name with
    | Error message ->
      Log.Keeper.error
        "turn entry: event queue selection failed keeper=%s: %s"
        keeper_name
        message;
      [], [], None
      , Some (None, Pending_selection_failed message), [], false
    | Ok (pending, waiting) ->
      let batch = ready_batch pending in
      let observations, selections, withdrawn, error, connector_items =
        observe_batch batch
      in
      ( observations
      , selections
      , withdrawn
      , Option.map (fun (selection, error) -> Some selection, error) error
      , connector_items
      , waiting )
  in
  let source_batch =
    Keeper_heartbeat_source_batch.of_selections ~connector_items observed_selections
  in
  let diagnostic_selection =
    match hard_error, first_withdrawn with
    | Some (Some selection, _), _ -> Some selection
    | _, Some (selection, _) -> Some selection
    | (None | Some (None, _)), None -> None
  in
  let event_queue_intake_error =
    match hard_error, first_withdrawn with
    | Some (_, error), _ -> Some error
    | None, Some (_, error) -> Some error
    | None, None -> None
  in
  let event_queue_trigger_rank = function
    | Keeper_world_observation.Bootstrap_stimulus -> 0
    | Keeper_world_observation.Tool_result_ready_stimulus -> 1
    | Keeper_world_observation.Scheduled_automation_stimulus -> 2
    | Keeper_world_observation.Connector_attention_stimulus -> 3
    | Keeper_world_observation.Ask_answered_stimulus -> 4
    | Keeper_world_observation.Hitl_resolved_stimulus -> 5
    | Keeper_world_observation.Completion_authority_rejection_stimulus -> 6
    | Keeper_world_observation.Task_cancellation_stimulus -> 7
    | Keeper_world_observation.Workspace_message_stimulus -> 8
  in
  let compare_event_queue_trigger a b =
    Int.compare (event_queue_trigger_rank a) (event_queue_trigger_rank b)
  in
  let event_queue_triggers =
    List.filter_map event_queue_trigger_of_stimulus
      (Keeper_heartbeat_source_batch.stimuli source_batch)
    |> List.sort_uniq compare_event_queue_trigger
  in
  let pending_board_events =
    List.fold_left
      (fun acc (event : Keeper_world_observation.pending_board_event) ->
         if
           List.exists
             (Keeper_world_observation.same_board_event_identity event)
             acc
         then acc
         else (
           (match event.Keeper_world_observation.event_kind with
            | Keeper_world_observation.Schedule_due wake ->
              Log.Keeper.info
                "turn entry: promoted scheduled work schedule_id=%s \
                 occurrence_id=%s keeper=%s"
                wake.Keeper_event_queue.schedule_id
                event.Keeper_world_observation.post_id
                meta_after_triage.name
            | Keeper_world_observation.Board_post_created _
  | Keeper_world_observation.Board_post_updated _
            | Keeper_world_observation.Board_comment_added _
            | Keeper_world_observation.Board_reaction_changed _
            | Keeper_world_observation.Board_vote_cast _
            | Keeper_world_observation.External_attention _
            | Keeper_world_observation.Completion_authority_rejected _
            | Keeper_world_observation.Task_outcome _
            | Keeper_world_observation.Task_cancelled _
            | Keeper_world_observation.Work_event _
            | Keeper_world_observation.Delegate_completed _
            | Keeper_world_observation.Ask_answered_row _
            | Keeper_world_observation.Composition_completed
            | Keeper_world_observation.Fork_completed _ ->
              Log.Keeper.info
                "turn entry: promoted queued observation post_id=%s keeper=%s"
                event.Keeper_world_observation.post_id
                meta_after_triage.name);
           event :: acc))
      []
      (List.rev queued_observations)
  in
  { pending_board_events
  ; source_batch
  ; diagnostic_selection
  ; event_queue_intake_error
  ; event_queue_triggers
  ; waiting_for_slack
  }
;;

let intake_for_wake ~wake ~ctx ~meta_after_triage =
  intake ~wake ~eligible:(fun _ -> true) ~ctx ~meta_after_triage
;;

let heartbeat_event_intake ~ctx ~meta_after_triage =
  intake_for_wake ~wake:Periodic_tick ~ctx ~meta_after_triage
;;

let warmup_intake ~ctx ~meta_after_triage =
  intake ~wake:Attention_wake ~eligible:immediate_patchbay ~ctx ~meta_after_triage
;;
