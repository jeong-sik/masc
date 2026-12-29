(* TEL-OK: read-only GraphQL projections over [Keeper_ask_store], [Schedule_store],
   [Schedule_runner_status], [Keeper_event_queue_persistence], and
   [Keeper_reaction_ledger]. No durable mutations or dispatches occur here. *)

module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Evidence = Schedule_wake_evidence

module Instance_set = Set.Make (struct
  type t = string * string

  let compare (ka, sa) (kb, sb) =
    let cmp = String.compare ka kb in
    if cmp <> 0 then cmp else String.compare sa sb
end)

open Result.Syntax

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : string -> bool
  ; answers_keeper : string -> bool
  }

(* ------------------------------------------------------------------------- *)
(* Keeper Asks projection types and helpers                                   *)
(* ------------------------------------------------------------------------- *)

(* Where the turn an answer wakes may speak. An operator who answers on the
   dashboard cannot see that conversation, and one that is not a direct message
   has other readers. The route marks only direct messages: a channel, a group
   DM and the app's Home tab all come without the mark, so they share one name.
   A Discord route carries no such mark, so every Discord conversation is named
   as one with other readers. [masc_ask] records only the asking Keeper, a Slack
   conversation or a Discord conversation; any other route a row holds is named
   as such rather than shown as one of those. *)
type ask_returns_to =
  | Returns_to_keeper
  | Returns_to_slack_direct_message
  | Returns_to_slack_conversation
  | Returns_to_discord_conversation
  | Returns_elsewhere

let ask_returns_to (ask : Keeper_ask.ask) =
  match ask.continuation with
  | Keeper_continuation_channel.Keeper _ -> Returns_to_keeper
  | Keeper_continuation_channel.Slack { direct_messages_team_id = Some _; _ } ->
      Returns_to_slack_direct_message
  | Keeper_continuation_channel.Slack { direct_messages_team_id = None; _ } ->
      Returns_to_slack_conversation
  | Keeper_continuation_channel.Discord _ -> Returns_to_discord_conversation
  | Keeper_continuation_channel.Dashboard _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Unrouted _ ->
      Returns_elsewhere

type ask_row_view =
  { ask_base_path : string
  ; ask_keeper : string
  ; ask_id : string
  ; ask : Keeper_ask.ask
  ; resolution : Keeper_ask.resolution
  ; can_answer : bool
  }

type ask_page =
  { questions : ask_row_view list
  ; older_by_keeper : (string * int) list
  }

type answered_ask =
  { row : ask_row_view
  ; answers : Keeper_ask.answer list
  ; answered_at : float
  }

(* [Keeper_ask_followup.turn] without what each point carries, so GraphQL can
   list its values. *)
type ask_turn_state =
  | Ask_turn_not_started
  | Ask_turn_taken_without_turn
  | Ask_turn_started
  | Ask_turn_finished
  | Ask_turn_cancelled

type 'ctx bundle =
  { query_fields : ('ctx, unit) Schema.field list
  ; pool_fields : ('ctx, unit) Schema.field list
  ; keeper_ask_typ : ('ctx, ask_row_view option) Schema.typ
  }

type asks_not_found_view =
  { nf_keeper_name : string
  ; nf_detail : string
  }

type ask_single_io =
  | Single_unavailable of Keeper_ask_store.read_error
  | Single_not_found
  | Single_rows of Keeper_ask_store.row list

type ask_fleet_io =
  | Fleet_unavailable of Keeper_ask_store.read_error
  | Fleet_owners of (string * Keeper_ask_store.row list) list

let ask_is_open = function
  | Keeper_ask.Open -> true
  | Keeper_ask.Answered_by _ | Keeper_ask.Withdrawn_because _ -> false

(* Both the rows and counts come from the same authorized, folded logs.
   A request can be old when its answer is new. Only a terminal event
   has a time that can put it in earlier history. *)
let ask_page ~resolved_since rows =
  match resolved_since with
  | None -> { questions = rows; older_by_keeper = [] }
  | Some start ->
    let module Counts = Map.Make (String) in
    let collect (kept, counts) (row : ask_row_view) =
      let earlier =
        match row.resolution with
        | Keeper_ask.Open -> false
        | Keeper_ask.Answered_by { answered_at; _ } -> answered_at < start
        | Keeper_ask.Withdrawn_because { withdrawn_at; _ } -> withdrawn_at < start
      in
      if earlier then
        kept, Counts.update row.ask_keeper (function None -> Some 1 | Some n -> Some (n + 1)) counts
      else row :: kept, counts
    in
    let reversed, counts = List.fold_left collect ([], Counts.empty) rows in
    { questions = List.rev reversed; older_by_keeper = Counts.bindings counts }

let sanitize_ask_read_error (err : Keeper_ask_store.read_error) =
  Log.Keeper.warn "graphql keeperAsks: %s"
    (Keeper_ask_store.read_error_to_string err);
  match err with
  | Keeper_ask_store.Log_read_failed _ ->
      "keeper ask log could not be read"
  | Keeper_ask_store.Log_decode_failed { line; _ } ->
      Printf.sprintf "keeper ask log contains an unreadable row at line %d" line

let after_answer ~keeper_name ~source = function
  | Ok observed -> Some observed
  | Error reason ->
      Log.Keeper.warn ~keeper_name "graphql KeeperAskAnswered: %s unreadable: %s"
        source reason;
      None

(* [keeperAsks] of one Keeper and the [KeeperAsk] Node read that Keeper's log
   here. *)
let read_keeper_ask_rows ~base_path keeper_name =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      match Keeper_ask_store.rows_result ~base_path ~keeper_name with
      | Error err -> Single_unavailable err
      | Ok Keeper_ask_store.Missing_log ->
          if Keeper_registry.is_registered ~base_path keeper_name then
            Single_rows []
          else Single_not_found
      | Ok (Keeper_ask_store.Stored_rows rows) -> Single_rows rows)

let ask_row_view ~base_path ~keeper_name ~can_answer ask_id (ask, resolution) =
  { ask_base_path = base_path
  ; ask_keeper = keeper_name
  ; ask_id
  ; ask
  ; resolution
  ; can_answer
  }

let project_ask_rows ~base_path ~include_resolved ~keeper_name ~can_answer
    (rows : Keeper_ask_store.row list) =
  rows
  |> List.filter (fun (_, (_, resolution)) ->
         include_resolved || ask_is_open resolution)
  |> List.map (fun (ask_id, row) -> ask_row_view ~base_path ~keeper_name ~can_answer ask_id row)

let load_keeper_ask (auth : authorized)
    ({ keeper_name; ask_id } : Graphql_node_ref.keeper_ask) =
  if not (auth.reads_keeper keeper_name) then
    Graphql_node_ref.Forbidden (Keeper_access.denial_to_string Keeper_access.Denied_access)
  else
    let base_path = auth.config.Workspace.base_path in
    match read_keeper_ask_rows ~base_path keeper_name with
    | Single_unavailable err ->
        Graphql_node_ref.Failed
          (Gql_field_error.Failed (sanitize_ask_read_error err))
    | Single_not_found -> Graphql_node_ref.Hidden
    | Single_rows rows -> (
        match List.assoc_opt ask_id rows with
        | None -> Graphql_node_ref.Hidden
        | Some row ->
            Graphql_node_ref.Found
              (ask_row_view ~base_path ~keeper_name
                 ~can_answer:(auth.answers_keeper keeper_name) ask_id row))

(* ------------------------------------------------------------------------- *)
(* Scheduled Automation projection types and helpers                          *)
(* ------------------------------------------------------------------------- *)

let schedule_projection_request_limit = 20
let schedule_projection_selected_request_limit = 200

let unix_iso ts = Masc_domain.iso8601_of_unix_seconds ts
let unix_iso_opt = Option.map unix_iso

let sanitize_schedule_store_read_error (err : Schedule_store.read_error) =
  Log.Misc.warn "graphql scheduledAutomation: %s"
    (Schedule_store.read_error_to_string err);
  match err with
  | Schedule_store.Corrupt_read_ledger { recovery_err = None; _ } ->
      "schedule store ledger could not be read"
  | Schedule_store.Corrupt_read_ledger { recovery_err = Some _; _ } ->
      "schedule store ledger and recovery mirror could not be read"

let schedules_due schedules =
  schedules
  |> List.filter (fun (request : Schedule_domain.schedule_request) ->
         request.status = Schedule_domain.Due)
  |> List.length

(* ------------------------------------------------------------------------- *)
(* Schedule view records                                                      *)
(* ------------------------------------------------------------------------- *)

type dispatch_receipt_kind =
  | Receipt_kind_keeper_wake_enqueued
  | Receipt_kind_lane_act_handed_over
  | Receipt_kind_keeper_receipt_delivered
  | Receipt_kind_patchbay_tick_emitted
  | Receipt_kind_unrecognized

type dispatch_receipt_view =
  { dr_kind : dispatch_receipt_kind
  ; dr_raw_kind : string option
  }

type reaction_evidence_view =
  { re_status : Schedule_contract_values.reaction_projection_status
  ; re_turn_finished_disposition :
      Keeper_reaction_ledger.Turn_disposition.t option
  ; re_turn_started_recorded_at : float option
  ; re_turn_finished_recorded_at : float option
  ; re_event_queue_ack_recorded_at : float option
  ; re_event_queue_cancelled_recorded_at : float option
  ; re_reason : string option
  }

type wake_view =
  { wv_wake : Schedule_domain.wake_record
  ; wv_receipt : dispatch_receipt_view option
  ; wv_reaction : reaction_evidence_view option
  }

type keeper_watch_view =
  | Watch_github_run of Schedule_run_watch.target
  | Watch_github_checks of Schedule_checks_watch.target

type keeper_wake_def_view =
  { kw_keeper_name : string
  ; kw_message : string
  ; kw_title : string option
  ; kw_urgency : Schedule_supported_kinds.keeper_wake_urgency option
  ; kw_delivery : Schedule_supported_kinds.keeper_wake_delivery option
  ; kw_watch : keeper_watch_view option
  }

type lane_act_def_view =
  { la_installation_id : string
  ; la_action_json : string
  }

type payload_definition_view =
  | Def_keeper_wake of keeper_wake_def_view
  | Def_lane_act of lane_act_def_view
  | Def_opaque of string option  (* the kind the payload names *)

type request_view =
  { rv_request : Schedule_domain.schedule_request
  ; rv_next_due_at : float option
  ; rv_payload_kind : string option
  ; rv_payload_support : Schedule_payload_projection.support_status
  ; rv_payload_target : string option
  ; rv_payload_keeper_name : string option
  ; rv_payload_summary : string option
  ; rv_definition : payload_definition_view
  ; rv_last_wake : wake_view option
  ; rv_queue_status : Schedule_contract_values.queue_projection_status option
  ; rv_runner_hold : Schedule_runner_status.held_occurrence option
  }

type wake_counts_view =
  { wc_succeeded : int
  ; wc_failed : int
  }

type page_view =
  { pv_payload_target_selector : string option
  ; pv_active_only_selector : bool
  ; pv_request_count : int
  ; pv_keeper_targets : string list option
  ; pv_truncated : bool
  ; pv_page_cursor : string option
  ; pv_next_cursor : string option
  ; pv_due_count : int
  ; pv_active_count : int
  ; pv_wake_counts : wake_counts_view
  ; pv_requests : request_view list
  }

type detail_view =
  { dv_schedule_id : string
  ; dv_request : request_view
  ; dv_wakes : wake_view list
  ; dv_prior_wakes : wake_view list
  ; dv_wake_retention_per_schedule : int
  }

type scheduled_automation_outcome =
  | Outcome_page of page_view
  | Outcome_detail of detail_view
  | Outcome_not_found of string  (* the schedule id asked for *)
  | Outcome_invalid_cursor of string
  | Outcome_invalid_id of string
  | Outcome_unavailable of string

(* ------------------------------------------------------------------------- *)
(* Projection builders for wakes, evidence, payloads, requests, pages         *)
(* ------------------------------------------------------------------------- *)

let project_dispatch_receipt (wake : Schedule_domain.wake_record) =
  match wake.detail with
  | None -> None
  | Some detail ->
      Some
        (match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
        | Error _ -> { dr_kind = Receipt_kind_unrecognized; dr_raw_kind = None }
        | Ok (Schedule_dispatch_receipt.Keeper_wake_enqueued _) ->
            { dr_kind = Receipt_kind_keeper_wake_enqueued
            ; dr_raw_kind =
                Some Schedule_dispatch_receipt.keeper_wake_enqueued_kind
            }
        | Ok (Schedule_dispatch_receipt.Lane_act_handed_over _) ->
            { dr_kind = Receipt_kind_lane_act_handed_over
            ; dr_raw_kind = Some "masc.lane_act.handed_over"
            }
        | Ok (Schedule_dispatch_receipt.Keeper_receipt_delivered _) ->
            { dr_kind = Receipt_kind_keeper_receipt_delivered
            ; dr_raw_kind = Some "masc.keeper_receipt.delivered"
            }
        | Ok (Schedule_dispatch_receipt.Patchbay_tick_emitted _) ->
            { dr_kind = Receipt_kind_patchbay_tick_emitted
            ; dr_raw_kind = Some "masc.patchbay.tick_emitted"
            })

let schedule_queue_holds ~schedule_instance_id ~schedule_id ~due_at
    ~payload_digest ~post_id ~stimulus_label (queue : Keeper_event_queue.t) =
  queue
  |> Keeper_event_queue.to_list
  |> List.exists (fun (stimulus : Keeper_event_queue.stimulus) ->
         String.equal stimulus.post_id post_id
         && String.equal
              (Keeper_event_queue.payload_kind_label stimulus.payload)
              stimulus_label
         &&
         match Keeper_event_queue.scheduled_wake stimulus with
         | Some wake ->
             (String.equal wake.occurrence_id post_id
             || (String.equal wake.occurrence_id ""
                && Option.is_none wake.result_delivery))
             && String.equal wake.schedule_instance_id schedule_instance_id
             && String.equal wake.schedule_id schedule_id
             && Float.equal wake.due_at due_at
             && String.equal wake.payload_digest payload_digest
         | None -> false)

let project_queue_status ~evidence_snapshot
    ~(request : Schedule_domain.schedule_request)
    (wake : Schedule_domain.wake_record option) =
  let schedule_cancelled =
    match request.status with
    | Schedule_domain.Cancelled -> true
    | Schedule_domain.Scheduled
    | Schedule_domain.Due
    | Schedule_domain.Running
    | Schedule_domain.Succeeded
    | Schedule_domain.Failed
    | Schedule_domain.Expired -> false
  in
  match wake with
  | None -> None
  | Some wake -> (
      match wake.detail with
      | None -> None
      | Some detail -> (
          match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
          | Error _ -> Some Schedule_contract_values.Queue_unrecognized_receipt
          | Ok
              ( Schedule_dispatch_receipt.Lane_act_handed_over _
              | Schedule_dispatch_receipt.Keeper_receipt_delivered _
              | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) -> None
          | Ok
              (Schedule_dispatch_receipt.Keeper_wake_enqueued
                 { keeper_name; schedule_id; post_id; stimulus; stimulus_id; _ })
            ->
              let due_at = wake.due_at in
              let payload_digest = wake.payload_digest in
              let { Keeper_event_queue_persistence.pending; read_errors } =
                Evidence.queue evidence_snapshot ~keeper_name
              in
              let holds_occurrence =
                schedule_queue_holds
                  ~schedule_instance_id:wake.schedule_instance_id ~schedule_id
                  ~due_at ~payload_digest ~post_id ~stimulus_label:stimulus
              in
              let source_matches source =
                let arrived_at =
                  match source with
                  | Keeper_event_queue_state.Full_source s -> s.arrived_at
                  | Keeper_event_queue_state.Compact_source compact ->
                      compact.arrived_at
                in
                (* A payload edited after the dispatch cannot verify what was
                   dispatched. *)
                String.equal payload_digest
                  (Schedule_domain.payload_digest request.payload)
                &&
                match
                  let* _, expected =
                    Keeper_schedule_input.for_occurrence ~request
                      ~occurrence_id:post_id ~due_at ~arrived_at
                  in
                  Keeper_schedule_input.verify_source ~expected source
                with
                | Ok actual ->
                    holds_occurrence
                      (Keeper_event_queue.enqueue Keeper_event_queue.empty actual)
                | Error _ -> false
              in
              let when_source_matches source status =
                if source_matches source then status
                else Schedule_contract_values.Queue_evidence_invalid
              in
              let terminal source evidence status =
                when_source_matches source
                  (match evidence with
                  | Keeper_event_queue_state.Terminal_evidence_pending _ ->
                      Schedule_contract_values.Queue_terminal_projection_pending
                  | Keeper_event_queue_state.Terminal_evidence_recorded -> status)
              in
              Some
                (match stimulus_id, read_errors with
                | None, _ -> Schedule_contract_values.Queue_unrecognized_receipt
                | Some _, _ :: _ ->
                    Log.Misc.warn
                      "graphql scheduledAutomation queue read error keeper=%s: %s"
                      keeper_name
                      (String.concat "; "
                         (List.map
                            (fun (e :
                                   Keeper_event_queue_persistence
                                   .snapshot_read_error) -> e.message)
                            read_errors));
                    Schedule_contract_values.Queue_read_error
                | Some stimulus_id, [] -> (
                    match
                      Evidence.disposition evidence_snapshot ~keeper_name
                        ~stimulus_id
                    with
                    | Error reason ->
                        Log.Misc.warn
                          "graphql scheduledAutomation queue disposition error keeper=%s: %s"
                          keeper_name reason;
                        Schedule_contract_values.Queue_read_error
                    | Ok (Evidence.Terminal_completed_at (_, source, evidence)) ->
                        terminal source evidence
                          Schedule_contract_values
                          .Queue_matched_terminal_completed
                    | Ok (Evidence.Terminal_cancelled_at (_, source, evidence)) ->
                        terminal source evidence
                          Schedule_contract_values
                          .Queue_matched_terminal_cancelled
                    | Ok (Evidence.Transfer_projecting_at (_, _, source)) ->
                        when_source_matches source
                          Schedule_contract_values
                          .Queue_transfer_projection_pending
                    | Ok (Evidence.Pending_at { source; _ }) ->
                        when_source_matches
                          (Keeper_event_queue_state.Full_source source)
                          (if schedule_cancelled then
                             Schedule_contract_values.Queue_retained_terminal_wake
                           else Schedule_contract_values.Queue_matched_pending)
                    | Ok (Evidence.Absent_at _) ->
                        (* A pending source conflicts with the exact durable
                           occurrence identity. *)
                        if holds_occurrence pending then
                          Schedule_contract_values.Queue_evidence_invalid
                        else if schedule_cancelled then
                          Schedule_contract_values.Queue_withdrawn_at_cancel
                        else Schedule_contract_values.Queue_not_found))))

let project_reaction_evidence ~evidence_snapshot
    (wake : Schedule_domain.wake_record) =
  let without_evidence status reason =
    Some
      { re_status = status
      ; re_turn_finished_disposition = None
      ; re_turn_started_recorded_at = None
      ; re_turn_finished_recorded_at = None
      ; re_event_queue_ack_recorded_at = None
      ; re_event_queue_cancelled_recorded_at = None
      ; re_reason = Some reason
      }
  in
  match wake.detail with
  | None -> None
  | Some detail -> (
      match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
      | Error reason ->
          without_evidence Schedule_contract_values.Reaction_unrecognized_receipt
            reason
      | Ok
          ( Schedule_dispatch_receipt.Lane_act_handed_over _
          | Schedule_dispatch_receipt.Keeper_receipt_delivered _
          | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) -> None
      | Ok
          (Schedule_dispatch_receipt.Keeper_wake_enqueued
             { keeper_name; stimulus_id; _ }) -> (
          match stimulus_id with
          | None ->
              without_evidence
                Schedule_contract_values.Reaction_missing_stimulus_id
                "dispatch receipt predates stimulus_id projection"
          | Some stimulus_id ->
              let owner, reaction =
                Evidence.reaction evidence_snapshot ~keeper_name ~stimulus_id
              in
              let with_evidence ?reason status
                  (evidence :
                     Keeper_reaction_ledger.event_queue_reaction_evidence) =
                Some
                  { re_status = status
                  ; re_turn_finished_disposition = evidence.turn_finished
                  ; re_turn_started_recorded_at =
                      evidence.turn_started_recorded_at
                  ; re_turn_finished_recorded_at =
                      evidence.turn_finished_recorded_at
                  ; re_event_queue_ack_recorded_at =
                      evidence.event_queue_ack_recorded_at
                  ; re_event_queue_cancelled_recorded_at =
                      evidence.event_queue_cancelled_recorded_at
                  ; re_reason = reason
                  }
              in
              (match reaction with
              | Evidence.Failed
                  (Keeper_reaction_ledger.Evidence_invalid_stimulus_id as error)
                ->
                  without_evidence
                    Schedule_contract_values.Reaction_invalid_stimulus_id
                    (Keeper_reaction_ledger
                     .event_queue_reaction_evidence_error_to_string error)
              | Evidence.Failed
                  (Keeper_reaction_ledger.Evidence_read_error _ as error) ->
                  Log.Misc.warn
                    "graphql scheduledAutomation reaction read error keeper=%s: %s"
                    owner
                    (Keeper_reaction_ledger
                     .event_queue_reaction_evidence_error_to_string error);
                  without_evidence Schedule_contract_values.Reaction_read_error
                    "keeper reaction ledger could not be read"
              | Evidence.Not_captured ->
                  without_evidence Schedule_contract_values.Reaction_read_error
                    "reaction evidence was not captured in the request snapshot"
              | Evidence.Observed
                  (Keeper_reaction_ledger.Evidence_complete evidence) ->
                  let status =
                    Schedule_occurrence_consumption.reaction_reading_to_status
                      (Schedule_occurrence_consumption
                       .reaction_reading_of_evidence evidence)
                  in
                  with_evidence status evidence
              | Evidence.Observed
                  (Keeper_reaction_ledger.Evidence_quarantined
                     { evidence; first_reason }) ->
                  with_evidence
                    ~reason:
                      (Keeper_reaction_ledger.row_quarantine_reason_to_string
                         first_reason)
                    Schedule_contract_values.Reaction_quarantined evidence)))

let project_wake ~evidence_snapshot (wake : Schedule_domain.wake_record) =
  { wv_wake = wake
  ; wv_receipt = project_dispatch_receipt wake
  ; wv_reaction = project_reaction_evidence ~evidence_snapshot wake
  }

let project_payload_definition (request : Schedule_domain.schedule_request) =
  let payload_json = Schedule_domain.payload_to_yojson request.payload in
  let opaque () =
    Def_opaque (Schedule_payload_projection.kind request)
  in
  match Schedule_payload_projection.dispatch_view_detailed request with
  | Error _ -> opaque ()
  | Ok (Schedule_payload_projection.Lane_act, view) -> (
      match Schedule_payload_projection.lane_act_body view with
      | Ok (installation_id, action) ->
          Def_lane_act
            { la_installation_id = installation_id
            ; la_action_json = Yojson.Safe.to_string action
            }
      | Error _ -> opaque ())
  | Ok (Schedule_payload_projection.Keeper_wake, view) -> (
      let parsed =
        let* keeper_name = Keeper_schedule_input.keeper_name view in
        let* message =
          Schedule_payload_projection.body_required_string view "message"
        in
        let* title =
          Schedule_payload_projection.body_optional_string view "title"
        in
        let* raw_urgency =
          Schedule_payload_projection.body_optional_string view "urgency"
        in
        let* urgency =
          match raw_urgency with
          | None -> Ok None
          | Some value ->
              Result.map Option.some
                (Schedule_supported_kinds.keeper_wake_urgency_of_string value)
        in
        let* raw_delivery =
          Schedule_payload_projection.body_optional_string view "delivery"
        in
        let* delivery =
          match raw_delivery with
          | None -> Ok None
          | Some value ->
              Result.map Option.some
                (Schedule_supported_kinds.keeper_wake_delivery_of_string value)
        in
        let* run_watch = Schedule_run_watch.watch_of_payload payload_json in
        let* checks_watch = Schedule_checks_watch.watch_of_payload payload_json in
        let* watch =
          match run_watch, checks_watch with
          | None, None -> Ok None
          | Some target, None -> Ok (Some (Watch_github_run target))
          | None, Some target -> Ok (Some (Watch_github_checks target))
          | Some _, Some _ -> Error "conflicting watches"
        in
        Ok
          { kw_keeper_name = keeper_name
          ; kw_message = message
          ; kw_title = title
          ; kw_urgency = urgency
          ; kw_delivery = delivery
          ; kw_watch = watch
          }
      in
      match parsed with
      | Ok def -> Def_keeper_wake def
      | Error _ -> opaque ())

let project_request ~evidence_snapshot ~runner_status ~last_wake
    (request : Schedule_domain.schedule_request) =
  let next_due_at =
    match request.status with
    | Schedule_domain.Scheduled | Schedule_domain.Due -> Some request.due_at
    | Schedule_domain.Running
    | Schedule_domain.Succeeded
    | Schedule_domain.Failed
    | Schedule_domain.Cancelled
    | Schedule_domain.Expired -> None
  in
  let payload_target, payload_summary =
    Schedule_payload_projection.target_summary request
  in
  { rv_request = request
  ; rv_next_due_at = next_due_at
  ; rv_payload_kind = Schedule_payload_projection.kind request
  ; rv_payload_support = Schedule_payload_projection.support_status request
  ; rv_payload_target = payload_target
  ; rv_payload_keeper_name = Schedule_payload_projection.wake_keeper_name request
  ; rv_payload_summary = payload_summary
  ; rv_definition = project_payload_definition request
  ; rv_last_wake = Option.map (project_wake ~evidence_snapshot) last_wake
  ; rv_queue_status =
      project_queue_status ~evidence_snapshot ~request last_wake
  ; rv_runner_hold =
      Schedule_runner_status.held_occurrence runner_status
        ~schedule_instance_id:request.schedule_instance_id
        ~schedule_id:request.schedule_id
  }

let compute_wake_counts ~selected_instances (state : Schedule_store.state) =
  let succeeded, failed =
    List.fold_left
      (fun (succeeded, failed) (wake : Schedule_domain.wake_record) ->
        if
          Instance_set.mem
            (wake.schedule_id, wake.schedule_instance_id)
            selected_instances
        then
          match wake.status with
          | Schedule_domain.Wake_running -> succeeded, failed
          | Schedule_domain.Wake_succeeded -> succeeded + 1, failed
          | Schedule_domain.Wake_failed -> succeeded, failed + 1
        else succeeded, failed)
      (0, 0) state.wakes
  in
  { wc_succeeded = succeeded; wc_failed = failed }

let load_scheduled_automation_page ~config ~caller ~payload_target ~active_only
    ~cursor ~after =
  let runner_snapshot = Schedule_runner_status.snapshot () in
  let narrowed = active_only || Option.is_some payload_target in
  let request_limit =
    if narrowed then schedule_projection_selected_request_limit
    else schedule_projection_request_limit
  in
  let selects (request : Schedule_domain.schedule_request) =
    ((not active_only) || Schedule_page.is_active request)
    &&
    match payload_target with
    | None -> true
    | Some target -> (
        match Schedule_payload_projection.target_summary request with
        | Some request_target, _ -> String.equal request_target target
        | None, _ -> false)
  in
  match Schedule_store.read_state_result config with
  | Error err -> Outcome_unavailable (sanitize_schedule_store_read_error err)
  | Ok state ->
      (* Every number, target and cursor below is taken from these rows, so a
         row the caller may not read shows in none of them. *)
      let schedules =
        List.filter
          (fun request ->
            selects request
            && Tool_schedule.schedule_readable_by ~config ~caller request)
          state.schedules
      in
      let selected_instances =
        List.fold_left
          (fun acc (request : Schedule_domain.schedule_request) ->
            Instance_set.add
              (request.schedule_id, request.schedule_instance_id)
              acc)
          Instance_set.empty schedules
      in
      let keeper_targets =
        match payload_target with
        | Some _ -> None
        | None ->
            Some
              (schedules
              |> List.filter_map (fun (request : Schedule_domain.schedule_request) ->
                     let payload =
                       Schedule_domain.payload_to_yojson request.payload
                     in
                     match
                       Schedule_payload_projection.creation_keeper_wake_target
                         ~payload
                     with
                     | Ok name -> name
                     | Error _ -> None)
              |> List.sort_uniq String.compare)
      in
      let active_count =
        List.fold_left
          (fun count request ->
            if Schedule_page.is_active request then count + 1 else count)
          0 schedules
      in
      let sorted = List.sort Schedule_page.compare_requests schedules in
      let remaining =
        match after with
        | None -> sorted
        | Some key -> List.filter (Schedule_page.is_after key) sorted
      in
      let request_rows = List.take request_limit remaining in
      let next_cursor =
        if List.length remaining <= request_limit then None
        else
          match List.rev request_rows with
          | [] -> None
          | last :: _ ->
              Some
                (Schedule_page.cursor ~payload_target ~active_only
                   (Schedule_page.key last))
      in
      let request_rows_with_wakes =
        List.map
          (fun (request : Schedule_domain.schedule_request) ->
            let last_wake =
              Schedule_store.last_wake_for_schedule_instance state
                ~schedule_instance_id:request.schedule_instance_id
                ~schedule_id:request.schedule_id
            in
            request, last_wake)
          request_rows
      in
      let evidence_snapshot =
        Evidence.capture ~config (List.filter_map snd request_rows_with_wakes)
      in
      let requests =
        List.map
          (fun (request, last_wake) ->
            project_request ~evidence_snapshot ~runner_status:runner_snapshot
              ~last_wake request)
          request_rows_with_wakes
      in
      Outcome_page
        { pv_payload_target_selector = payload_target
        ; pv_active_only_selector = active_only
        ; pv_request_count = List.length schedules
        ; pv_keeper_targets = keeper_targets
        ; pv_truncated = List.length schedules > List.length request_rows
        ; pv_page_cursor = cursor
        ; pv_next_cursor = next_cursor
        ; pv_due_count = schedules_due schedules
        ; pv_active_count = active_count
        ; pv_wake_counts = compute_wake_counts ~selected_instances state
        ; pv_requests = requests
        }

let load_scheduled_automation_detail ~config ~caller ~schedule_id =
  if String.trim schedule_id = "" then
    Outcome_invalid_id "schedule_id must be non-empty"
  else
    match Schedule_store.read_state_result config with
    | Error err -> Outcome_unavailable (sanitize_schedule_store_read_error err)
    | Ok state -> (
        match Schedule_store.find_schedule state ~schedule_id with
        | Some request
          when Tool_schedule.schedule_readable_by ~config ~caller request ->
            let runner_snapshot = Schedule_runner_status.snapshot () in
            let wakes =
              Schedule_store.wakes_for_schedule_instance state
                ~schedule_instance_id:request.schedule_instance_id
                ~schedule_id:request.schedule_id
            in
            let last_wake = List.nth_opt wakes 0 in
            let prior_wakes =
              List.concat_map
                (fun schedule_instance_id ->
                  Schedule_store.wakes_for_schedule_instance state
                    ~schedule_instance_id ~schedule_id)
                request.prior_instance_ids
              |> List.stable_sort
                   (fun (a : Schedule_domain.wake_record)
                        (b : Schedule_domain.wake_record) ->
                     Float.compare b.started_at a.started_at)
            in
            let evidence_snapshot =
              Evidence.capture ~config (wakes @ prior_wakes)
            in
            let request_view =
              project_request ~evidence_snapshot ~runner_status:runner_snapshot
                ~last_wake request
            in
            let projected_wakes =
              List.map (project_wake ~evidence_snapshot) wakes
            in
            let projected_prior_wakes =
              List.map (project_wake ~evidence_snapshot) prior_wakes
            in
            Outcome_detail
              { dv_schedule_id = schedule_id
              ; dv_request = request_view
              ; dv_wakes = projected_wakes
              ; dv_prior_wakes = projected_prior_wakes
              ; dv_wake_retention_per_schedule =
                  Schedule_store.terminal_wakes_retained_per_schedule
              }
        | Some _ | None ->
            (* One answer for both: a refusal would tell the caller that another
               person's Keeper has a schedule under this id. *)
            Outcome_not_found schedule_id)

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builder                                                     *)
(* ------------------------------------------------------------------------- *)

let make_bundle (type ctx)
    ~(authorize :
       ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result)
    ~(keeper : (ctx, _) Graphql_node_ref.pointed) =
  (* --- Keeper Asks types --- *)
  let keeper_ask_returns_to_enum =
    Schema.enum "KeeperAskReturnsTo"
      ~values:
        [ Schema.enum_value "KEEPER" ~value:Returns_to_keeper
        ; Schema.enum_value "SLACK_DIRECT_MESSAGE"
            ~value:Returns_to_slack_direct_message
        ; Schema.enum_value "SLACK_CONVERSATION" ~value:Returns_to_slack_conversation
        ; Schema.enum_value "DISCORD_CONVERSATION"
            ~value:Returns_to_discord_conversation
        ; Schema.enum_value "ELSEWHERE" ~value:Returns_elsewhere
        ]
  in
  let keeper_ask_mode_enum =
    Schema.enum "KeeperAskMode"
      ~values:
        [ Schema.enum_value "SINGLE" ~value:Keeper_ask.Single
        ; Schema.enum_value "MULTI" ~value:Keeper_ask.Multi
        ]
  in
  let keeper_ask_choice_typ =
    Schema.obj "KeeperAskChoice"
      ~fields:
        [ Schema.field "choiceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.choice_id)
        ; Schema.field "label" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.label)
        ; Schema.field "description" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.description)
        ]
  in
  let keeper_ask_free_text_typ =
    Schema.obj "KeeperAskFreeText"
      ~fields:
        [ Schema.field "allowed" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_ask.free_text) -> true)
        ; Schema.field "hint" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (ft : Keeper_ask.free_text) ->
              match ft with
              | Keeper_ask.Choices_only -> None
              | Keeper_ask.Free_text_allowed { hint } -> hint)
        ]
  in
  let keeper_ask_question_typ =
    Schema.obj "KeeperAskQuestion"
      ~fields:
        [ Schema.field "questionId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.question_id)
        ; Schema.field "header" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.header)
        ; Schema.field "prompt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.prompt)
        ; Schema.field "mode" ~typ:(Schema.non_null keeper_ask_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.mode)
        ; Schema.field "freeText"
            ~typ:(Schema.non_null keeper_ask_free_text_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.free_text)
        ; Schema.field "choices"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_ask_choice_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.choices)
        ]
  in
  let keeper_ask_open_typ =
    Schema.obj "KeeperAskOpen"
      ~fields:
        [ Schema.field "open" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let schedule_turn_disposition_enum =
    Schema.enum "ScheduleTurnDisposition"
      ~values:
        [ Schema.enum_value "COMPLETED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Completed
        ; Schema.enum_value "CHECKPOINTED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Checkpointed
        ; Schema.enum_value "INPUT_REQUIRED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Input_required
        ; Schema.enum_value "CANCELLED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Cancelled
        ; Schema.enum_value "SKIPPED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Skipped
        ; Schema.enum_value "FAILED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Failed
        ; Schema.enum_value "RESTED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Rested
        ]
  in
  let keeper_ask_turn_state_enum =
    Schema.enum "KeeperAskTurnState"
      ~values:
        [ Schema.enum_value "NOT_STARTED" ~value:Ask_turn_not_started
        ; Schema.enum_value "TAKEN_WITHOUT_TURN" ~value:Ask_turn_taken_without_turn
        ; Schema.enum_value "STARTED" ~value:Ask_turn_started
        ; Schema.enum_value "FINISHED" ~value:Ask_turn_finished
        ; Schema.enum_value "CANCELLED" ~value:Ask_turn_cancelled
        ]
  in
  let keeper_ask_turn_typ =
    Schema.obj "KeeperAskTurn"
      ~fields:
        [ Schema.field "state" ~typ:(Schema.non_null keeper_ask_turn_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Keeper_ask_followup.turn) ->
              match turn with
              | Not_started -> Ask_turn_not_started
              | Taken_without_turn _ -> Ask_turn_taken_without_turn
              | Started _ -> Ask_turn_started
              | Finished _ -> Ask_turn_finished
              | Cancelled _ -> Ask_turn_cancelled)
        ; Schema.field "at" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (turn : Keeper_ask_followup.turn) ->
              match turn with
              | Not_started -> None
              | Taken_without_turn at | Started at | Cancelled at
              | Finished { at; disposition = _ } -> Some at)
        ; Schema.field "disposition" ~typ:schedule_turn_disposition_enum
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Keeper_ask_followup.turn) ->
              match turn with
              | Finished { disposition; at = _ } -> Some disposition
              | Not_started | Taken_without_turn _ | Started _ | Cancelled _ -> None)
        ]
  in
  let keeper_ask_tool_call_typ =
    Schema.obj "KeeperAskToolCall"
      ~fields:
        [ Schema.field "tool" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (call : Keeper_ask_followup.tool_call) -> call.tool)
        ; Schema.field "at" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (call : Keeper_ask_followup.tool_call) -> call.at)
        ]
  in
  let keeper_ask_tool_results_typ =
    Schema.obj "KeeperAskToolResults"
      ~fields:
        [ Schema.field "succeeded" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.succeeded)
        ; Schema.field "failed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.failed)
        ; Schema.field "unconfirmed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.unconfirmed)
        ; Schema.field "latest" ~typ:keeper_ask_tool_call_typ ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.latest)
        ]
  in
  let keeper_ask_answered_typ =
    Schema.obj "KeeperAskAnswered"
      ~fields:
        [ Schema.field "answeredAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) -> r.answered_at)
        ; Schema.field "answeredQuestionIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) ->
              List.map (fun (a : Keeper_ask.answer) -> a.question_id) r.answers)
        ; Schema.io_field "turn"
            ~doc:
              "How far the turn that took this answer has gone; null when its \
               record cannot be read."
            ~typ:keeper_ask_turn_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) ->
              let keeper_name = r.row.ask_keeper in
              Ok
                (after_answer ~keeper_name ~source:"turn"
                   (Keeper_ask_followup.turn ~base_path:r.row.ask_base_path
                      ~keeper_name ~ask:r.row.ask ~answered_at:r.answered_at)))
        ; Schema.io_field "toolResults"
            ~doc:
              "Results of the tool calls made with this answer in the turn's \
               input; null when the tool-call log cannot be read."
            ~typ:keeper_ask_tool_results_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) ->
              let keeper_name = r.row.ask_keeper in
              Ok
                (after_answer ~keeper_name ~source:"tool results"
                   (Keeper_ask_followup.tool_results
                      ~base_path:r.row.ask_base_path ~keeper_name
                      ~ask_id:r.row.ask_id ~answered_at:r.answered_at)))
        ]
  in
  let keeper_ask_withdrawn_typ =
    Schema.obj "KeeperAskWithdrawn"
      ~fields:
        [ Schema.field "reason" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((reason, _) : string * float) -> reason)
        ; Schema.field "withdrawnAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, withdrawn_at) : string * float) ->
              withdrawn_at)
        ]
  in
  let keeper_ask_resolution_typ :
      (ctx, [ `KeeperAskResolution ]) Schema.abstract_typ =
    Schema.union "KeeperAskResolution"
  in
  let ask_res_as_open =
    Schema.add_type keeper_ask_resolution_typ keeper_ask_open_typ
  in
  let ask_res_as_answered =
    Schema.add_type keeper_ask_resolution_typ keeper_ask_answered_typ
  in
  let ask_res_as_withdrawn =
    Schema.add_type keeper_ask_resolution_typ keeper_ask_withdrawn_typ
  in
  let keeper_ask_typ =
    Schema.obj "KeeperAsk"
      ~fields:
        [ Schema.field "id" ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              Graphql_node_ref.(
                encode
                  (Keeper_ask { keeper_name = r.ask_keeper; ask_id = r.ask_id })))
        ; Schema.field "askId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask_id)
        ; Graphql_node_ref.keeper_field keeper
            (fun (r : ask_row_view) -> Some r.ask_keeper)
        ; Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask_keeper)
        ; Schema.field "askedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.asked_at)
        ; Schema.field "context" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.context)
        ; Schema.field "returnsTo"
            ~typ:(Schema.non_null keeper_ask_returns_to_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> ask_returns_to r.ask)
        ; Schema.field "taskId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.task_id)
        ; Schema.field "goalId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.goal_id)
        ; Schema.field "questions"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null keeper_ask_question_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.questions)
        ; Schema.field "resolution"
            ~typ:(Schema.non_null keeper_ask_resolution_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              match r.resolution with
              | Keeper_ask.Open -> ask_res_as_open ()
              | Keeper_ask.Answered_by { answers; answered_at; _ } ->
                  ask_res_as_answered
                    ({ row = r; answers; answered_at } : answered_ask)
              | Keeper_ask.Withdrawn_because { reason; withdrawn_at } ->
                  ask_res_as_withdrawn (reason, withdrawn_at))
        ; Schema.field "pushedToOperator"
            ~doc:
              "Whether the server pushes this question, while it is open, to \
               the browsers of the operator's Admin accounts; null when it \
               cannot say whose Keeper asks."
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              Result.to_option
                (Operator_wait_push.pushed
                   (Operator_wait_push.Keepers_wait r.ask_keeper)))
        ; Schema.field "viewerCanAnswer"
            ~doc:"Whether the reader may answer this question."
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.can_answer)
        ]
  in
  let older_count_typ =
    Schema.obj "KeeperAskOlderCount"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[] ~resolve:(fun _ (name, _) -> name)
        ; Schema.field "count" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[] ~resolve:(fun _ (_, count) -> count)
        ]
  in
  let keeper_asks_list_typ =
    Schema.obj "KeeperAsksList"
      ~fields:
        [ Schema.field "returned" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (page : ask_page) -> List.length page.questions)
        ; Schema.field "asks"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_ask_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (page : ask_page) -> page.questions)
        ; Schema.field "olderByKeeper"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null older_count_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (page : ask_page) -> page.older_by_keeper)
        ]
  in
  let keeper_asks_not_found_typ =
    Schema.obj "KeeperAsksNotFound"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_not_found_view) -> v.nf_keeper_name)
        ; Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_not_found_view) -> v.nf_detail)
        ]
  in
  let keeper_asks_unavailable_typ =
    Schema.obj "KeeperAsksUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let keeper_asks_result_typ :
      (ctx, [ `KeeperAsksResult ]) Schema.abstract_typ =
    Schema.union "KeeperAsksResult"
  in
  let asks_as_list =
    Schema.add_type keeper_asks_result_typ keeper_asks_list_typ
  in
  let asks_as_not_found =
    Schema.add_type keeper_asks_result_typ keeper_asks_not_found_typ
  in
  let asks_as_unavailable =
    Schema.add_type keeper_asks_result_typ keeper_asks_unavailable_typ
  in
  let keeper_asks_field =
    Schema.io_field "keeperAsks"
      ~typ:(Schema.non_null keeper_asks_result_typ)
      ~args:
        Arg.
          [ arg "includeResolved" ~typ:bool
          ; arg "keeper" ~typ:string
          ; arg "resolvedWithinMinutes" ~typ:int
          ]
      ~resolve:(fun info () include_resolved keeper within_minutes ->
        let* auth = authorize info.Schema.ctx ~parent:"Query" ~field:"keeperAsks" in
        let include_resolved = Option.value ~default:false include_resolved in
        let* resolved_since =
          match within_minutes with
          | None -> Ok None
          | Some minutes when include_resolved && minutes > 0 ->
            (* NDT-OK: capture a single cutoff at the observation boundary. *)
            Ok (Some (Time_compat.now () -. (float_of_int minutes *. Masc_time_constants.minute)))
          | Some _ ->
            Error (Gql_field_error.Failed "resolvedWithinMinutes requires includeResolved and a positive duration")
        in
        let listed rows = asks_as_list (ask_page ~resolved_since rows) in
        let base_path = auth.config.Workspace.base_path in
        (match keeper with
        | Some raw ->
            let keeper_name = String.trim raw in
            if keeper_name = "" then
              Error (Gql_field_error.Failed "keeper must be non-empty")
            else if not (auth.reads_keeper keeper_name) then
              Error (Graphql_keeper_access.refused Keeper_access.Denied_access)
            else
              (match read_keeper_ask_rows ~base_path keeper_name with
              | Single_unavailable err ->
                  Ok (asks_as_unavailable (sanitize_ask_read_error err))
              | Single_not_found ->
                  Ok
                    (asks_as_not_found
                       { nf_keeper_name = keeper_name
                       ; nf_detail = "keeper has no recorded questions"
                       })
              | Single_rows rows ->
                  Ok
                    (listed
                       (project_ask_rows ~base_path ~include_resolved ~keeper_name
                          ~can_answer:(auth.answers_keeper keeper_name) rows)))
        | None ->
            let discovered =
              Domain_pool_ref.submit_io_or_inline
                ~name:"graphql_gate.keeper_asks_fleet" (fun () ->
                  match Keeper_ask_store.discover_rows_result ~base_path with
                  | Error err -> Fleet_unavailable err
                  | Ok logs ->
                      let folded =
                        List.fold_left
                          (fun acc log ->
                            let* owners = acc in
                            match log with
                            | Keeper_ask_store.Unreadable_log err ->
                                Error err
                            | Keeper_ask_store.Canonical_rows
                                { keeper_name; rows } ->
                                Ok ((keeper_name, rows) :: owners))
                          (Ok []) logs
                      in
                      (match folded with
                      | Error err -> Fleet_unavailable err
                      | Ok owners -> Fleet_owners owners))
            in
            (match discovered with
            | Fleet_unavailable err ->
                Ok (asks_as_unavailable (sanitize_ask_read_error err))
            | Fleet_owners owners ->
                let asks =
                  owners
                  |> List.filter (fun (keeper_name, _) ->
                         auth.reads_keeper keeper_name)
                  |> List.sort (fun (ka, _) (kb, _) -> String.compare ka kb)
                  |> List.concat_map (fun (keeper_name, rows) ->
                         project_ask_rows ~base_path ~include_resolved ~keeper_name
                           ~can_answer:(auth.answers_keeper keeper_name) rows)
                in
                Ok (listed asks))))
  in

  (* --- Scheduled Automation enums --- *)
  let schedule_status_enum =
    Schema.enum "ScheduleStatus"
      ~values:
        [ Schema.enum_value "SCHEDULED" ~value:Schedule_domain.Scheduled
        ; Schema.enum_value "DUE" ~value:Schedule_domain.Due
        ; Schema.enum_value "RUNNING" ~value:Schedule_domain.Running
        ; Schema.enum_value "SUCCEEDED" ~value:Schedule_domain.Succeeded
        ; Schema.enum_value "FAILED" ~value:Schedule_domain.Failed
        ; Schema.enum_value "CANCELLED" ~value:Schedule_domain.Cancelled
        ; Schema.enum_value "EXPIRED" ~value:Schedule_domain.Expired
        ]
  in
  let schedule_source_enum =
    Schema.enum "ScheduleSource"
      ~values:
        [ Schema.enum_value "OPERATOR_REQUEST"
            ~value:Schedule_domain.Operator_request
        ; Schema.enum_value "AUTOMATED_REQUEST"
            ~value:Schedule_domain.Automated_request
        ; Schema.enum_value "SYSTEM_REQUEST"
            ~value:Schedule_domain.System_request
        ]
  in
  let schedule_actor_kind_enum =
    Schema.enum "ScheduleActorKind"
      ~values:
        [ Schema.enum_value "HUMAN_OPERATOR"
            ~value:Schedule_domain.Human_operator
        ; Schema.enum_value "AUTOMATED_ACTOR"
            ~value:Schedule_domain.Automated_actor
        ; Schema.enum_value "SYSTEM" ~value:Schedule_domain.System
        ]
  in
  let schedule_payload_support_enum =
    Schema.enum "SchedulePayloadSupport"
      ~values:
        [ Schema.enum_value "SUPPORTED"
            ~value:Schedule_payload_projection.Supported
        ; Schema.enum_value "UNSUPPORTED"
            ~value:Schedule_payload_projection.Unsupported
        ; Schema.enum_value "UNKNOWN" ~value:Schedule_payload_projection.Unknown
        ]
  in
  let schedule_wake_status_enum =
    Schema.enum "ScheduleWakeStatus"
      ~values:
        [ Schema.enum_value "RUNNING" ~value:Schedule_domain.Wake_running
        ; Schema.enum_value "SUCCEEDED" ~value:Schedule_domain.Wake_succeeded
        ; Schema.enum_value "FAILED" ~value:Schedule_domain.Wake_failed
        ]
  in
  let schedule_wake_settlement_kind_enum =
    Schema.enum "ScheduleWakeSettlementKind"
      ~values:
        [ Schema.enum_value "ACCEPTED" ~value:Schedule_domain.Accepted
        ; Schema.enum_value "SCHEDULE_REJECTED"
            ~value:Schedule_domain.Schedule_rejected
        ; Schema.enum_value "OCCURRENCE_REJECTED"
            ~value:Schedule_domain.Occurrence_rejected
        ; Schema.enum_value "RETRYABLE_FAILURE"
            ~value:Schedule_domain.Retryable_failure
        ; Schema.enum_value "PROCESS_INTERRUPTED"
            ~value:Schedule_domain.Process_interrupted
        ; Schema.enum_value "UNSUPPORTED_PAYLOAD"
            ~value:Schedule_domain.Unsupported_payload
        ; Schema.enum_value "CANCELLED_SCHEDULE"
            ~value:Schedule_domain.Cancelled_schedule
        ; Schema.enum_value "ORPHANED_ATTEMPT"
            ~value:Schedule_domain.Orphaned_attempt
        ]
  in
  let schedule_queue_status_enum =
    Schema.enum "ScheduleQueueStatus"
      ~values:
        [ Schema.enum_value "MATCHED_PENDING"
            ~value:Schedule_contract_values.Queue_matched_pending
        ; Schema.enum_value "RETAINED_TERMINAL_WAKE"
            ~value:Schedule_contract_values.Queue_retained_terminal_wake
        ; Schema.enum_value "WITHDRAWN_AT_CANCEL"
            ~value:Schedule_contract_values.Queue_withdrawn_at_cancel
        ; Schema.enum_value "NOT_FOUND"
            ~value:Schedule_contract_values.Queue_not_found
        ; Schema.enum_value "MATCHED_TERMINAL_COMPLETED"
            ~value:Schedule_contract_values.Queue_matched_terminal_completed
        ; Schema.enum_value "MATCHED_TERMINAL_CANCELLED"
            ~value:Schedule_contract_values.Queue_matched_terminal_cancelled
        ; Schema.enum_value "TERMINAL_PROJECTION_PENDING"
            ~value:Schedule_contract_values.Queue_terminal_projection_pending
        ; Schema.enum_value "TRANSFER_PROJECTION_PENDING"
            ~value:Schedule_contract_values.Queue_transfer_projection_pending
        ; Schema.enum_value "EVIDENCE_INVALID"
            ~value:Schedule_contract_values.Queue_evidence_invalid
        ; Schema.enum_value "READ_ERROR"
            ~value:Schedule_contract_values.Queue_read_error
        ; Schema.enum_value "UNRECOGNIZED_RECEIPT"
            ~value:Schedule_contract_values.Queue_unrecognized_receipt
        ]
  in
  let schedule_reaction_status_enum =
    Schema.enum "ScheduleReactionStatus"
      ~values:
        [ Schema.enum_value "CONFLICTING_TERMINAL_EVIDENCE"
            ~value:
              Schedule_contract_values.Reaction_conflicting_terminal_evidence
        ; Schema.enum_value "MATCHED_TERMINAL_CANCELLED"
            ~value:Schedule_contract_values.Reaction_matched_terminal_cancelled
        ; Schema.enum_value "MATCHED_CONSUMED_ACK"
            ~value:Schedule_contract_values.Reaction_matched_consumed_ack
        ; Schema.enum_value "MATCHED_TURN_FINISHED"
            ~value:Schedule_contract_values.Reaction_matched_turn_finished
        ; Schema.enum_value "MATCHED_TURN_STARTED"
            ~value:Schedule_contract_values.Reaction_matched_turn_started
        ; Schema.enum_value "MATCHED_STIMULUS"
            ~value:Schedule_contract_values.Reaction_matched_stimulus
        ; Schema.enum_value "NOT_FOUND"
            ~value:Schedule_contract_values.Reaction_not_found
        ; Schema.enum_value "QUARANTINED"
            ~value:Schedule_contract_values.Reaction_quarantined
        ; Schema.enum_value "READ_ERROR"
            ~value:Schedule_contract_values.Reaction_read_error
        ; Schema.enum_value "MISSING_STIMULUS_ID"
            ~value:Schedule_contract_values.Reaction_missing_stimulus_id
        ; Schema.enum_value "INVALID_STIMULUS_ID"
            ~value:Schedule_contract_values.Reaction_invalid_stimulus_id
        ; Schema.enum_value "UNRECOGNIZED_RECEIPT"
            ~value:Schedule_contract_values.Reaction_unrecognized_receipt
        ]
  in
  let schedule_keeper_wake_urgency_enum =
    Schema.enum "ScheduleKeeperWakeUrgency"
      ~values:
        [ Schema.enum_value "IMMEDIATE"
            ~value:Schedule_supported_kinds.Keeper_wake_immediate
        ; Schema.enum_value "NORMAL"
            ~value:Schedule_supported_kinds.Keeper_wake_normal
        ; Schema.enum_value "LOW"
            ~value:Schedule_supported_kinds.Keeper_wake_low
        ]
  in
  let schedule_keeper_wake_delivery_enum =
    Schema.enum "ScheduleKeeperWakeDelivery"
      ~values:
        [ Schema.enum_value "QUEUE"
            ~value:Schedule_supported_kinds.Keeper_wake_to_queue
        ; Schema.enum_value "RECEIPT"
            ~value:Schedule_supported_kinds.Keeper_wake_to_receipt
        ; Schema.enum_value "PATCHBAY"
            ~value:Schedule_supported_kinds.Keeper_wake_to_patchbay
        ]
  in
  let schedule_hold_start_wait_enum =
    Schema.enum "ScheduleHoldStartWait"
      ~values:
        [ Schema.enum_value "TARGET_UNREAD" ~value:Schedule_runner.Target_unread
        ; Schema.enum_value "NO_WORKER" ~value:Schedule_runner.No_worker
        ; Schema.enum_value "IN_QUEUE" ~value:Schedule_runner.In_queue
        ]
  in
  let schedule_dispatch_receipt_kind_enum =
    Schema.enum "ScheduleDispatchReceiptKind"
      ~values:
        [ Schema.enum_value "KEEPER_WAKE_ENQUEUED"
            ~value:Receipt_kind_keeper_wake_enqueued
        ; Schema.enum_value "LANE_ACT_HANDED_OVER"
            ~value:Receipt_kind_lane_act_handed_over
        ; Schema.enum_value "KEEPER_RECEIPT_DELIVERED"
            ~value:Receipt_kind_keeper_receipt_delivered
        ; Schema.enum_value "PATCHBAY_TICK_EMITTED"
            ~value:Receipt_kind_patchbay_tick_emitted
        ; Schema.enum_value "UNRECOGNIZED" ~value:Receipt_kind_unrecognized
        ]
  in

  (* --- Scheduled Automation objects & unions --- *)
  let schedule_actor_typ =
    Schema.obj "ScheduleActor"
      ~fields:
        [ Schema.field "actorId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Schedule_domain.actor) -> a.id)
        ; Schema.field "kind" ~typ:(Schema.non_null schedule_actor_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Schedule_domain.actor) -> a.kind)
        ]
  in
  let schedule_cancellation_typ =
    Schema.obj "ScheduleCancellation"
      ~fields:
        [ Schema.field "cancelledBy" ~typ:(Schema.non_null schedule_actor_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Schedule_domain.cancellation) -> c.cancelled_by)
        ; Schema.field "reason" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Schedule_domain.cancellation) -> c.reason)
        ]
  in
  let schedule_recurrence_one_shot_typ =
    Schema.obj "ScheduleRecurrenceOneShot"
      ~fields:
        [ Schema.field "oneShot" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let schedule_recurrence_interval_typ =
    Schema.obj "ScheduleRecurrenceInterval"
      ~fields:
        [ Schema.field "intervalSec" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (interval_sec : int) -> interval_sec)
        ]
  in
  let schedule_recurrence_daily_typ =
    Schema.obj "ScheduleRecurrenceDaily"
      ~fields:
        [ Schema.field "hour" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((hour, _, _, _) : int * int * int * string) -> hour)
        ; Schema.field "minute" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((_, minute, _, _) : int * int * int * string) ->
              minute)
        ; Schema.field "second" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((_, _, second, _) : int * int * int * string) ->
              second)
        ; Schema.field "timezone" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, _, _, timezone) : int * int * int * string) ->
              timezone)
        ]
  in
  let schedule_recurrence_cron_typ =
    Schema.obj "ScheduleRecurrenceCron"
      ~fields:
        [ Schema.field "expression" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((expression, _) : string * string) -> expression)
        ; Schema.field "timezone" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, timezone) : string * string) -> timezone)
        ]
  in
  let schedule_recurrence_typ :
      (ctx, [ `ScheduleRecurrence ]) Schema.abstract_typ =
    Schema.union "ScheduleRecurrence"
  in
  let rec_as_one_shot =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_one_shot_typ
  in
  let rec_as_interval =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_interval_typ
  in
  let rec_as_daily =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_daily_typ
  in
  let rec_as_cron =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_cron_typ
  in
  let schedule_github_run_watch_typ =
    Schema.obj "ScheduleGithubRunWatch"
      ~fields:
        [ Schema.field "url" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_run_watch.target) ->
              Schedule_run_watch.target_url t)
        ]
  in
  let schedule_github_checks_watch_typ =
    Schema.obj "ScheduleGithubChecksWatch"
      ~fields:
        [ Schema.field "url" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_checks_watch.target) ->
              Schedule_checks_watch.target_url t)
        ]
  in
  let schedule_keeper_watch_typ :
      (ctx, [ `ScheduleKeeperWatch ]) Schema.abstract_typ =
    Schema.union "ScheduleKeeperWatch"
  in
  let watch_as_run =
    Schema.add_type schedule_keeper_watch_typ schedule_github_run_watch_typ
  in
  let watch_as_checks =
    Schema.add_type schedule_keeper_watch_typ schedule_github_checks_watch_typ
  in
  let schedule_keeper_wake_def_typ =
    Schema.obj "ScheduleKeeperWakeDefinition"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_keeper_name)
        ; Schema.field "message" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_message)
        ; Schema.field "title" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_title)
        ; Schema.field "urgency" ~typ:schedule_keeper_wake_urgency_enum
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_urgency)
        ; Schema.field "delivery" ~typ:schedule_keeper_wake_delivery_enum
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_delivery)
        ; Schema.field "watch" ~typ:schedule_keeper_watch_typ ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) ->
              match d.kw_watch with
              | None -> None
              | Some (Watch_github_run target) -> Some (watch_as_run target)
              | Some (Watch_github_checks target) ->
                  Some (watch_as_checks target))
        ]
  in
  let schedule_lane_act_def_typ =
    Schema.obj "ScheduleLaneActDefinition"
      ~fields:
        [ Schema.field "installationId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : lane_act_def_view) -> d.la_installation_id)
        ; Schema.field "actionJson" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : lane_act_def_view) -> d.la_action_json)
        ]
  in
  let schedule_opaque_payload_def_typ =
    Schema.obj "ScheduleOpaquePayloadDefinition"
      ~fields:
        [ Schema.field "kind" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (kind : string option) -> kind)
        ]
  in
  let schedule_payload_definition_typ :
      (ctx, [ `SchedulePayloadDefinition ]) Schema.abstract_typ =
    Schema.union "SchedulePayloadDefinition"
  in
  let def_as_keeper_wake =
    Schema.add_type schedule_payload_definition_typ schedule_keeper_wake_def_typ
  in
  let def_as_lane_act =
    Schema.add_type schedule_payload_definition_typ schedule_lane_act_def_typ
  in
  let def_as_opaque =
    Schema.add_type schedule_payload_definition_typ
      schedule_opaque_payload_def_typ
  in
  let schedule_hold_waiting_until_typ =
    Schema.obj "ScheduleHoldWaitingUntil"
      ~fields:
        [ Schema.field "until" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (until : float) -> until)
        ; Schema.field "untilIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (until : float) -> unix_iso until)
        ]
  in
  let schedule_hold_consumption_unavailable_typ =
    let source =
      Schema.enum "ScheduleHoldConsumptionSource"
        ~values:
          [ Schema.enum_value "SCHEDULE_LEDGER" ~value:Schedule_runner.Schedule_ledger
          ; Schema.enum_value "KEEPER_QUEUE" ~value:Schedule_runner.Keeper_queue ]
    in
    Schema.obj "ScheduleHoldConsumptionUnavailable"
      ~fields:
        [ Schema.field "source" ~typ:(Schema.non_null source) ~args:Arg.[]
            ~resolve:(fun _ source -> source) ]
  in
  let schedule_hold_prev_unconsumed_typ =
    Schema.obj "ScheduleHoldPreviousOccurrenceUnconsumed"
      ~fields:
        [ Schema.field "previousOccurrenceUnconsumed"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let schedule_hold_target_fenced_typ =
    Schema.obj "ScheduleHoldTargetIntakeFenced"
      ~fields:
        [ Schema.field "target" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (target : string) -> target)
        ]
  in
  let schedule_hold_target_not_started_typ =
    Schema.obj "ScheduleHoldTargetNotStarted"
      ~fields:
        [ Schema.field "wait"
            ~typ:(Schema.non_null schedule_hold_start_wait_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (wait : Schedule_runner.start_wait) -> wait)
        ]
  in
  let schedule_hold_reason_typ :
      (ctx, [ `ScheduleHoldReason ]) Schema.abstract_typ =
    Schema.union "ScheduleHoldReason"
  in
  let hold_as_waiting_until =
    Schema.add_type schedule_hold_reason_typ schedule_hold_waiting_until_typ
  in
  let hold_as_consumption_unavailable =
    Schema.add_type schedule_hold_reason_typ schedule_hold_consumption_unavailable_typ
  in
  let hold_as_prev_unconsumed =
    Schema.add_type schedule_hold_reason_typ schedule_hold_prev_unconsumed_typ
  in
  let hold_as_target_fenced =
    Schema.add_type schedule_hold_reason_typ schedule_hold_target_fenced_typ
  in
  let hold_as_target_not_started =
    Schema.add_type schedule_hold_reason_typ schedule_hold_target_not_started_typ
  in
  let schedule_runner_hold_typ =
    Schema.obj "ScheduleRunnerHold"
      ~fields:
        [ Schema.field "reason" ~typ:(Schema.non_null schedule_hold_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              match h.reason with
              | Schedule_runner.Waiting_until until ->
                  hold_as_waiting_until until
              | Schedule_runner.Consumption_unavailable source ->
                  hold_as_consumption_unavailable source
              | Schedule_runner.Previous_occurrence_unconsumed ->
                  hold_as_prev_unconsumed ()
              | Schedule_runner.Target_intake_fenced { target; fence_owner = _ }
                ->
                  hold_as_target_fenced target
              | Schedule_runner.Target_not_started { target = _; wait } ->
                  hold_as_target_not_started wait)
        ; Schema.field "observedAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              unix_iso h.observed_at)
        ]
  in
  let schedule_dispatch_receipt_typ =
    Schema.obj "ScheduleDispatchReceipt"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null schedule_dispatch_receipt_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_kind)
        ; Schema.field "rawKind" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_raw_kind)
        ]
  in
  let schedule_queue_evidence_typ =
    Schema.obj "ScheduleQueueEvidence"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null schedule_queue_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _
                          (status :
                            Schedule_contract_values.queue_projection_status) ->
              status)
        ]
  in
  let schedule_reaction_evidence_typ =
    Schema.obj "ScheduleReactionEvidence"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null schedule_reaction_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_status)
        ; Schema.field "turnFinishedDisposition"
            ~typ:schedule_turn_disposition_enum ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_finished_disposition)
        ; Schema.field "turnStartedRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_started_recorded_at)
        ; Schema.field "turnStartedRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_turn_started_recorded_at)
        ; Schema.field "turnFinishedRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_finished_recorded_at)
        ; Schema.field "turnFinishedRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_turn_finished_recorded_at)
        ; Schema.field "eventQueueAckRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_event_queue_ack_recorded_at)
        ; Schema.field "eventQueueAckRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_event_queue_ack_recorded_at)
        ; Schema.field "eventQueueCancelledRecordedAt" ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_event_queue_cancelled_recorded_at)
        ; Schema.field "eventQueueCancelledRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_event_queue_cancelled_recorded_at)
        ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_reason)
        ]
  in
  let schedule_wake_typ =
    Schema.obj "ScheduleWake"
      ~fields:
        [ Schema.field "scheduleInstanceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.schedule_instance_id)
        ; Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.schedule_id)
        ; Schema.field "attemptId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) ->
              match w.wv_wake.attempt_identity with
              | Schedule_domain.Unidentified -> None
              | Schedule_domain.Identified id ->
                  Some (Schedule_domain.wake_attempt_id_to_string id))
        ; Schema.field "status"
            ~typ:(Schema.non_null schedule_wake_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.status)
        ; Schema.field "settlementKind" ~typ:schedule_wake_settlement_kind_enum
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.settlement_kind)
        ; Schema.field "dueAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.due_at)
        ; Schema.field "dueAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> unix_iso w.wv_wake.due_at)
        ; Schema.field "startedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.started_at)
        ; Schema.field "startedAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> unix_iso w.wv_wake.started_at)
        ; Schema.field "finishedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.finished_at)
        ; Schema.field "finishedAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> unix_iso_opt w.wv_wake.finished_at)
        ; Schema.field "error" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.error)
        ; Schema.field "dispatchReceipt" ~typ:schedule_dispatch_receipt_typ
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_receipt)
        ; Schema.field "keeperReactionEvidence"
            ~typ:schedule_reaction_evidence_typ ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_reaction)
        ]
  in
  let schedule_request_typ =
    Schema.obj "ScheduleRequest"
      ~fields:
        [ Schema.field "scheduleInstanceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              r.rv_request.schedule_instance_id)
        ; Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.schedule_id)
        ; Schema.field "status" ~typ:(Schema.non_null schedule_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.status)
        ; Schema.field "source" ~typ:(Schema.non_null schedule_source_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.source)
        ; Schema.field "requestedBy" ~typ:(Schema.non_null schedule_actor_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.requested_by)
        ; Schema.field "scheduledBy" ~typ:(Schema.non_null schedule_actor_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.scheduled_by)
        ; Schema.field "requestedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.requested_at)
        ; Schema.field "requestedAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso r.rv_request.requested_at)
        ; Schema.field "createdAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.created_at)
        ; Schema.field "createdAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.created_at)
        ; Schema.field "editedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.edited_at)
        ; Schema.field "editedAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.edited_at)
        ; Schema.field "cancelledAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.cancelled_at)
        ; Schema.field "cancellation" ~typ:schedule_cancellation_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.cancellation)
        ; Schema.field "dueAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.due_at)
        ; Schema.field "dueAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> unix_iso r.rv_request.due_at)
        ; Schema.field "nextDueAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_next_due_at)
        ; Schema.field "nextDueAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> unix_iso_opt r.rv_next_due_at)
        ; Schema.field "expiresAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.expires_at)
        ; Schema.field "expiresAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.expires_at)
        ; Schema.field "recurrence"
            ~typ:(Schema.non_null schedule_recurrence_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              match r.rv_request.recurrence with
              | Schedule_domain.One_shot -> rec_as_one_shot ()
              | Schedule_domain.Interval { interval_sec } ->
                  rec_as_interval interval_sec
              | Schedule_domain.Daily { hour; minute; second; timezone } ->
                  rec_as_daily (hour, minute, second, timezone)
              | Schedule_domain.Cron { expression; timezone } ->
                  rec_as_cron (expression, timezone))
        ; Schema.field "recurrenceKind" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              Schedule_domain.recurrence_kind_to_string r.rv_request.recurrence)
        ; Schema.field "recurrenceSummary" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              Schedule_domain.recurrence_summary r.rv_request.recurrence)
        ; Schema.field "payloadKind" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_kind)
        ; Schema.field "payloadSupport"
            ~typ:(Schema.non_null schedule_payload_support_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_support)
        ; Schema.field "payloadTarget" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_target)
        ; Schema.field "payloadKeeperName" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_keeper_name)
        ; Schema.field "payloadSummary" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_summary)
        ; Schema.field "definition"
            ~typ:(Schema.non_null schedule_payload_definition_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              match r.rv_definition with
              | Def_keeper_wake def -> def_as_keeper_wake def
              | Def_lane_act def -> def_as_lane_act def
              | Def_opaque kind -> def_as_opaque kind)
        ; Schema.field "lastWake" ~typ:schedule_wake_typ ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_last_wake)
        ; Schema.field "keeperQueueEvidence" ~typ:schedule_queue_evidence_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_queue_status)
        ; Schema.field "runnerHold" ~typ:schedule_runner_hold_typ ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_runner_hold)
        ]
  in
  let schedule_status_counts_typ =
    Schema.obj "ScheduleStatusCounts"
      ~fields:
        [ Schema.field "due" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (due : int) -> due)
        ]
  in
  let schedule_wake_counts_typ =
    Schema.obj "ScheduleWakeCounts"
      ~fields:
        [ Schema.field "succeeded" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) -> c.wc_succeeded)
        ; Schema.field "failed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) -> c.wc_failed)
        ]
  in
  let schedule_fsm_typ =
    Schema.obj "ScheduleFsm"
      ~fields:
        [ Schema.field "activeCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (active : int) -> active)
        ]
  in
  let scheduled_automation_page_typ =
    Schema.obj "ScheduledAutomationPage"
      ~fields:
        [ Schema.field "payloadTargetSelector" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_payload_target_selector)
        ; Schema.field "activeOnlySelector" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_active_only_selector)
        ; Schema.field "requestCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_request_count)
        ; Schema.field "keeperTargets"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_keeper_targets)
        ; Schema.field "truncated" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_truncated)
        ; Schema.field "pageCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_page_cursor)
        ; Schema.field "nextCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_next_cursor)
        ; Schema.field "counts"
            ~typ:(Schema.non_null schedule_status_counts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_due_count)
        ; Schema.field "wakeCounts"
            ~typ:(Schema.non_null schedule_wake_counts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_wake_counts)
        ; Schema.field "fsm" ~typ:(Schema.non_null schedule_fsm_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_active_count)
        ; Schema.field "requests"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null schedule_request_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_requests)
        ]
  in
  let scheduled_automation_detail_typ =
    Schema.obj "ScheduledAutomationDetail"
      ~fields:
        [ Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_schedule_id)
        ; Schema.field "request" ~typ:(Schema.non_null schedule_request_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_request)
        ; Schema.field "wakes"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null schedule_wake_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_wakes)
        ; Schema.field "priorWakes"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null schedule_wake_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_prior_wakes)
        ; Schema.field "wakeRetentionPerSchedule"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) ->
              d.dv_wake_retention_per_schedule)
        ]
  in
  let scheduled_automation_not_found_typ =
    Schema.obj "ScheduledAutomationNotFound"
      ~fields:
        [ Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (schedule_id : string) -> schedule_id)
        ]
  in
  let scheduled_automation_invalid_cursor_typ =
    Schema.obj "ScheduledAutomationInvalidCursor"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let scheduled_automation_invalid_id_typ =
    Schema.obj "ScheduledAutomationInvalidId"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let scheduled_automation_unavailable_typ =
    Schema.obj "ScheduledAutomationUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let scheduled_automation_result_typ :
      (ctx, [ `ScheduledAutomationResult ]) Schema.abstract_typ =
    Schema.union "ScheduledAutomationResult"
  in
  let sa_as_page =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_page_typ
  in
  let sa_as_detail =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_detail_typ
  in
  let sa_as_not_found =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_not_found_typ
  in
  let sa_as_invalid_cursor =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_invalid_cursor_typ
  in
  let sa_as_invalid_id =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_invalid_id_typ
  in
  let sa_as_unavailable =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_unavailable_typ
  in
  let wrap_outcome = function
    | Outcome_page page -> sa_as_page page
    | Outcome_detail detail -> sa_as_detail detail
    | Outcome_not_found schedule_id -> sa_as_not_found schedule_id
    | Outcome_invalid_cursor detail -> sa_as_invalid_cursor detail
    | Outcome_invalid_id detail -> sa_as_invalid_id detail
    | Outcome_unavailable detail -> sa_as_unavailable detail
  in
  let scheduled_automation_field =
    Schema.io_field "scheduledAutomation"
      ~typ:(Schema.non_null scheduled_automation_result_typ)
      ~args:
        Arg.
          [ arg "activeOnly" ~typ:bool
          ; arg "cursor" ~typ:string
          ; arg "payloadTarget" ~typ:string
          ; arg "scheduleId" ~typ:string
          ]
      ~resolve:(fun info () active_only cursor payload_target schedule_id ->
        let* auth =
          authorize info.Schema.ctx ~parent:"Query"
            ~field:"scheduledAutomation"
        in
        match schedule_id with
        | Some schedule_id ->
            if
              Option.is_some active_only || Option.is_some cursor
              || Option.is_some payload_target
            then
              Error
                (Gql_field_error.Failed
                   "scheduleId cannot be combined with activeOnly, payloadTarget, or cursor")
            else
              let outcome =
                Domain_pool_ref.submit_io_or_inline
                  ~name:"graphql_gate.scheduled_automation_detail" (fun () ->
                    load_scheduled_automation_detail ~config:auth.config
                      ~caller:(Keeper_access.Caller auth.caller) ~schedule_id)
              in
              Ok (wrap_outcome outcome)
        | None ->
            let active_only = Option.value ~default:false active_only in
            let parsed_cursor =
              match cursor with
              | None -> Ok None
              | Some raw ->
                  Result.map Option.some
                    (Schedule_page.key_of_cursor ~payload_target ~active_only
                       raw)
            in
            (match parsed_cursor with
            | Error detail -> Ok (wrap_outcome (Outcome_invalid_cursor detail))
            | Ok after ->
                let outcome =
                  Domain_pool_ref.submit_io_or_inline
                    ~name:"graphql_gate.scheduled_automation_page" (fun () ->
                      load_scheduled_automation_page ~config:auth.config
                        ~caller:(Keeper_access.Caller auth.caller)
                        ~payload_target ~active_only ~cursor ~after)
                in
                Ok (wrap_outcome outcome)))
  in
  { query_fields = [ keeper_asks_field; scheduled_automation_field ]
  ; pool_fields = [ scheduled_automation_field ]
  ; keeper_ask_typ
  }
