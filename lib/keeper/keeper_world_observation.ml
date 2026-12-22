(** Keeper_world_observation — Structured world state for keeper cycles.

    Extracts and normalizes observation signals from workspace state, keeper meta,
    and context so the unified prompt and turn runner consume a single snapshot.

    @since Unified Keeper Loop *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile
open Keeper_memory_recall

type board_reaction_event =
  { target_type : Board.reaction_target_type
  ; target_id : string
  ; user_id : string
  ; emoji : string
  ; reacted : bool
  }

type answered_ask_input = {
  original_ask : Keeper_ask.ask;
  answers : Keeper_ask.answer list;
  answered_at : float;
}

type attention_mark =
  | Addressed
  | Judged_relevant
  | Unjudged

type pending_board_event_kind =
  | Board_post_created of attention_mark
  | Board_post_updated of attention_mark
  | Board_comment_added of attention_mark * Board_dispatch.board_comment_identity
  | Board_reaction_changed of attention_mark * board_reaction_event
  | Board_vote_cast of attention_mark * Board_dispatch.board_vote_change
  | Fusion_completed
  | Delegate_completed of Keeper_event_queue.delegate_terminal
  | Ask_answered_row of {
      answered_by : Keeper_input_speaker.person;
      answer_source_id : string option;
      input : answered_ask_input;
    }
      (** A human answered a question this Keeper asked. Like
          {!Composition_completed} the row carries the answer itself: the
          asker has nowhere else to read it mid-cycle, and a wake with no
          content is a wake it cannot act on. *)
  | Composition_completed
  | Fork_completed of Keeper_event_queue.fork_completion
  | Owned_job_completed of Keeper_event_queue.owned_job_completion
  | Schedule_due of Keeper_event_queue.scheduled_wake
  | External_attention of Keeper_counterpart_observation.t
  | Completion_authority_rejected of Keeper_event_queue.completion_authority_rejection
  | Task_outcome of Keeper_event_queue.task_outcome
      (** The approval twin of {!Completion_authority_rejected}: the task id,
          verification id and authority provenance are the row; the approval
          fact itself needs no content store beyond the verdict record. *)
  | Task_cancelled of Keeper_event_queue.task_cancellation
  | Work_event of {
      sentence : string;
      outcome : string option;
      received : string option;
      wake : Keeper_stimulus_wake_policy.stimulus_wake_policy;
    }
      (** A patchbay cable delivered an event to this Keeper
          ({!Keeper_event_queue.Patchbay_event}), or a group check it started
          ended ({!Keeper_event_queue.Check_run_finished}). The row is the one
          sentence about the Work. [outcome] is what a deliberation
          concluded, or the reason a check ended with, when a cable delivered
          that end. The row of a check this Keeper started has none: its
          sentence ends with the reason. [received] is the signed webhook the
          sentence names, when this Keeper may read it and it is short. [wake] is the cable's wake, read
          back from the queued row's urgency, and [Now] for a check. *)

type pending_board_event =
  { event_kind : pending_board_event_kind
  ; post_id : string
  ; author : string
  ; title : string option
  ; preview : string option
  ; hearth : string option
  ; post_kind : Board.post_kind
  ; updated_at : float
  ; explicit_mention : bool
  ; matched_targets : string list
  ; latest_external_author : string option
  ; latest_external_preview : string option
  }

let same_board_event_identity (left : pending_board_event) (right : pending_board_event) =
  String.equal left.post_id right.post_id
  && match left.event_kind, right.event_kind with
     (* The mark says how the event reached the Keeper, not which event it
        is: the same event read twice is one event. *)
     | Board_comment_added (_, left_comment), Board_comment_added (_, right_comment) ->
       String.equal
         (Board.Comment_id.to_string left_comment.Board_dispatch.comment_id)
         (Board.Comment_id.to_string right_comment.Board_dispatch.comment_id)
     | Board_post_updated _, Board_post_updated _ -> Float.equal left.updated_at right.updated_at
     | Board_post_created _, Board_post_created _ -> true
     | Board_reaction_changed (_, left_reaction), Board_reaction_changed (_, right_reaction) ->
       left_reaction = right_reaction
     | Board_vote_cast (_, left_vote), Board_vote_cast (_, right_vote) -> left_vote = right_vote
     | Ask_answered_row left, Ask_answered_row right ->
       left.answered_by = right.answered_by && left.answer_source_id = right.answer_source_id
     (* The row's post id is the event. The sentence is wording and the wake
        is the cable's choice; neither tells two events apart. *)
     | Work_event _, Work_event _ -> true
     | ( ( Board_post_created _ | Board_post_updated _ | Board_comment_added _
         | Board_reaction_changed _ | Board_vote_cast _ | Fusion_completed
         | Delegate_completed _ | Ask_answered_row _ | Composition_completed
         | Owned_job_completed _ | Fork_completed _
         | Schedule_due _ | External_attention _ | Completion_authority_rejected _
         | Task_outcome _ | Task_cancelled _ | Work_event _ )
       , ( Board_post_created _ | Board_post_updated _ | Board_comment_added _
         | Board_reaction_changed _ | Board_vote_cast _ | Fusion_completed
         | Delegate_completed _ | Ask_answered_row _ | Composition_completed
         | Owned_job_completed _ | Fork_completed _
         | Schedule_due _ | External_attention _ | Completion_authority_rejected _
         | Task_outcome _ | Task_cancelled _ | Work_event _ ) ) -> left.event_kind = right.event_kind
;;

let is_board_activity_event (event : pending_board_event) =
  match event.event_kind with
  | Schedule_due _ -> false
  | Board_post_created _
  | Board_post_updated _
  | Board_comment_added _
  | Board_reaction_changed _
  | Board_vote_cast _
  | Fusion_completed
  (* Like [Fusion_completed] this has no Board post behind its id, and for the
     same reason it is still counted here: this block is the only one that
     renders the row's title and preview, and the answer is the whole point of
     the wake. Excluded, the Keeper would be woken with nothing to read. *)
  | Delegate_completed _
  (* Same shape: no Board post behind the id, and this block is the only one
     that renders the row, so leaving it out would wake the Keeper with an
     empty pending-events list. *)
  | Composition_completed
  | Owned_job_completed _ | Fork_completed _
  (* Ask stays reactive activity for intake/decision classification. Its typed
     payload is rendered once as ordinary user input rather than Board context. *)
  | Ask_answered_row _
  | External_attention _ -> true
  (* Neither carries a Board post, so routing either here would count a
     non-existent post in [board_activity_count]. Each has its own renderer,
     as does the Task_outcome approval twin of the rejection. *)
  | Completion_authority_rejected _ | Task_outcome _ | Task_cancelled _
  (* No Board post either, and its own renderer: one sentence per row. *)
  | Work_event _ ->
    false
;;

let is_answered_ask_event (event : pending_board_event) =
  match event.event_kind with
  | Ask_answered_row _ -> true
  | Board_post_created _ | Board_post_updated _ | Board_comment_added _
  | Board_reaction_changed _ | Board_vote_cast _ | Fusion_completed
  | Delegate_completed _ | Composition_completed | Owned_job_completed _ | Fork_completed _
  | Schedule_due _ | External_attention _ | Completion_authority_rejected _
  | Task_outcome _ | Task_cancelled _ | Work_event _ -> false
;;

let is_board_context_event event =
  is_board_activity_event event && not (is_answered_ask_event event)
;;

let webhook_received (event : pending_board_event) =
  match event.event_kind with
  | Work_event { received; _ } -> received
  | Board_post_created _ | Board_post_updated _ | Board_comment_added _
  | Board_reaction_changed _ | Board_vote_cast _ | Fusion_completed
  | Delegate_completed _ | Ask_answered_row _ | Composition_completed
  | Fork_completed _ | Owned_job_completed _ | Schedule_due _ | External_attention _
  | Completion_authority_rejected _ | Task_outcome _ | Task_cancelled _ -> None
;;

let is_scheduled_automation_event (event : pending_board_event) =
  match event.event_kind with
  | Schedule_due _ -> true
  | Board_post_created _
  | Board_post_updated _
  | Board_comment_added _
  | Board_reaction_changed _
  | Board_vote_cast _
  | Fusion_completed
  | Delegate_completed _
  | Composition_completed
  | Owned_job_completed _ | Fork_completed _
  | Ask_answered_row _
  | External_attention _
  | Completion_authority_rejected _
  | Task_outcome _
  | Task_cancelled _
  | Work_event _ -> false
;;

let is_completion_authority_rejection_event (event : pending_board_event) =
  match event.event_kind with
  | Completion_authority_rejected _ -> true
  | Board_post_created _
  | Board_post_updated _
  | Board_comment_added _
  | Board_reaction_changed _
  | Board_vote_cast _
  | Fusion_completed
  | Delegate_completed _
  | Composition_completed
  | Owned_job_completed _ | Fork_completed _
  | Ask_answered_row _
  | Schedule_due _
  | External_attention _
  | Task_outcome _
  | Task_cancelled _
  | Work_event _ -> false
;;

(* The approval twin. Like the rejection it is its own system-LLM boundary
   layer, not Board activity and not scheduled automation. *)
let is_task_outcome_event (event : pending_board_event) =
  match event.event_kind with
  | Task_outcome _ -> true
  | Board_post_created _
  | Board_post_updated _
  | Board_comment_added _
  | Board_reaction_changed _
  | Board_vote_cast _
  | Fusion_completed
  | Delegate_completed _
  | Composition_completed
  | Owned_job_completed _ | Fork_completed _
  | Ask_answered_row _
  | Schedule_due _
  | External_attention _
  | Completion_authority_rejected _
  | Task_cancelled _
  | Work_event _ -> false
;;

(* A cancellation of a Task this Keeper authored. Kept off the Board Activity
   and Scheduled Automation renderers: it has no Board post to point at and no
   schedule behind it. *)
let is_task_cancellation_event (event : pending_board_event) =
  match event.event_kind with
  | Task_cancelled _ -> true
  | Delegate_completed _
  | Composition_completed
  | Owned_job_completed _ | Fork_completed _
  | Ask_answered_row _
  | Board_post_created _
  | Board_post_updated _
  | Board_comment_added _
  | Board_reaction_changed _
  | Board_vote_cast _
  | Fusion_completed
  | Schedule_due _
  | External_attention _
  | Completion_authority_rejected _
  | Task_outcome _
  | Work_event _ -> false
;;

type scheduled_automation_action =
  | Dispatch_ready

let scheduled_automation_action_to_string = function
  | Dispatch_ready -> "dispatch_ready"

type scheduled_automation_item =
  { schedule_id : string
  ; action : scheduled_automation_action
  ; status : Schedule_domain.schedule_status
  ; payload_kind : string option
  ; recurrence_summary : string
  ; due_at : float
  }

type scheduled_automation_observation =
  { active_count : int
  ; due_ready_count : int
  ; next_due_at : float option
  ; items : scheduled_automation_item list
  }

let empty_scheduled_automation_observation =
  { active_count = 0
  ; due_ready_count = 0
  ; next_due_at = None
  ; items = []
  }
;;

type pending_approval_observation =
  { approval_id : string
  ; tool_name : string
  ; sequence : int
  ; requested_at : float
  ; task_id : string option
  ; goal_id : string option
  }

type approval_authority_state =
  | Approval_authority_complete
  | Approval_authority_partial of { read_error_count : int }
  | Approval_authority_unavailable

type approval_authority_observation =
  { revision : int
  ; state : approval_authority_state
  ; pending : pending_approval_observation list
  }

let pending_approval_observation_of_entry
      (entry : Keeper_approval_queue_rules_types.pending_approval)
  =
  { approval_id = entry.id
  ; tool_name = entry.tool_name
  ; sequence = entry.sequence
  ; requested_at = entry.requested_at
  ; task_id = entry.task_id
  ; goal_id = entry.goal_id
  }
;;

let read_approval_authority_observation
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
  =
  match
    Keeper_approval_queue.pending_entries_snapshot_for_workspace
      ~base_path:config.base_path
  with
  | Error _error ->
    { revision =
        Keeper_approval_queue.store_revision_for_workspace
          ~base_path:config.base_path
    ; state = Approval_authority_unavailable
    ; pending = []
    }
  | Ok snapshot ->
    let pending =
      snapshot.entries
      |> List.filter (fun
        (entry : Keeper_approval_queue_rules_types.pending_approval) ->
        String.equal entry.keeper_name meta.name)
      |> List.map pending_approval_observation_of_entry
    in
    let state =
      match snapshot.read_errors with
      | [] -> Approval_authority_complete
      | _ ->
        Approval_authority_partial
          { read_error_count = List.length snapshot.read_errors }
    in
    { revision = snapshot.revision; state; pending }
;;

module Inputs = Keeper_world_observation_inputs

type world_observation =
  { pending_messages : Keeper_world_observation_message_scope.pending_message list
  ; pending_board_events : pending_board_event list
  ; idle_seconds : int
  ; active_goals : (string list, Goal_store.unavailable) result
  ; unclaimed_task_count : int
  ; claimable_tasks : Inputs.claimable_task_identity list
  ; failed_task_count : int
  ; scheduled_automation : scheduled_automation_observation
  ; approval_authority : approval_authority_observation
  ; backlog_revision : int option
  ; running_keeper_fiber_count : int
  ; connected_surfaces : Gate_surface.surface_presence list
  ; connected_surface_failures : Gate_surface.presence_failure list
  ; own_recent_board_posts : Board.post list
  ; fleet_messages : Keeper_world_observation_message_scope.fleet_message list
  ; own_recent_actions :
      (Keeper_own_recent_actions.turn list, Keeper_tool_call_log.index_error) result
  }

type keeper_cycle_channel =
  Keeper_world_observation_turn_types.keeper_cycle_channel =
  | Reactive
  | Scheduled_autonomous

type event_queue_trigger =
  Keeper_world_observation_turn_types.event_queue_trigger =
  | Bootstrap_stimulus
  | Tool_result_ready_stimulus
  | Scheduled_automation_stimulus
  | Connector_attention_stimulus
  | Ask_answered_stimulus
  | Hitl_resolved_stimulus
  | Completion_authority_rejection_stimulus
  | Task_cancellation_stimulus
  | Workspace_message_stimulus

type turn_reason = Keeper_world_observation_turn_types.turn_reason =
  | Mention_pending
  | Board_event_pending
  | Scope_message_pending
  | Bootstrap_stimulus_pending
  | Tool_result_ready_pending
  | Connector_attention_pending
  | Ask_answered_pending
  | Hitl_resolved_pending
  | Completion_authority_rejection_pending
  | Task_outcome_pending
  | Task_cancellation_pending
  | Workspace_message_pending
  | Work_event_pending
  | Deferred_runtime_lane_pending
  | Scheduled_autonomous_turn
  | Scheduled_automation_due
  | Task_backlog of
      { unclaimed : int
      ; failed : int
      }
  | Never_started

type skip_reason = Keeper_world_observation_turn_types.skip_reason =
  | Keeper_paused
  | Scheduled_autonomous_disabled
  | No_periodic_or_scheduled_stimulus
  | Reactive_disabled

type turn_verdict = Keeper_world_observation_turn_types.turn_verdict =
  | Run of { reasons : turn_reason * turn_reason list }
  | Skip of { reasons : skip_reason * skip_reason list }

let turn_reason_of_event_queue_trigger =
  Keeper_world_observation_turn_types.turn_reason_of_event_queue_trigger
let channel_to_string = Keeper_world_observation_turn_types.channel_to_string
let channel_of_string = Keeper_world_observation_turn_types.channel_of_string
let is_autonomous = Keeper_world_observation_turn_types.is_autonomous
let verdict_reasons_to_strings =
  Keeper_world_observation_turn_types.verdict_reasons_to_strings

type keeper_cycle_decision =
  { should_run : bool
  ; channel : keeper_cycle_channel
  ; verdict : turn_verdict
  ; since_last_scheduled_autonomous : int option
  }

module Board_signal = Keeper_world_observation_board_signal
module Board_audience = Keeper_board_audience

type board_signal_match = Board_signal.match_result =
  { explicit_mention : bool
  ; matched_targets : string list
  }

module Message_scope = Keeper_world_observation_message_scope

let self_ids = Message_scope.self_ids
let is_self_author = Message_scope.is_self_author

let collect_message_scope_and_fleet = Message_scope.collect_message_scope_and_fleet
let read_backlog_snapshot = Inputs.read_backlog_snapshot

let claimable_task_count observation = List.length observation.claimable_tasks
let count_running_keeper_fibers = Inputs.count_running_keeper_fibers
let compute_idle_seconds = Inputs.compute_idle_seconds
let compare_board_cursor_token = Board_signal.compare_cursor_token
let board_cursor_token_of_post = Board_signal.cursor_token_of_post
let list_board_posts_after_cursor = Board_signal.list_posts_after_cursor

(** The keeper's own latest board posts, newest first. Cursor-independent:
    the board-event collector routes new source events and ignores the Keeper's
    own authored signals, so without this a keeper never observes its own
    published posts in-prompt (production: one keeper posted 23 near-duplicate
    posts in a single hour). Raw observation only — bounded by
    [Keeper_config.keeper_board_own_recent_max]; no dedup gate. *)
let collect_own_recent_board_posts ~(meta : keeper_meta) : Board.post list =
  let max_posts = Keeper_config.keeper_board_own_recent_max () in
  if max_posts <= 0
  then []
  else (
    let self_ids = self_ids meta in
    try
      Board_dispatch.list_recent_posts_matching_author_unchecked
        ~author_matches:(fun author ->
          is_self_author ~self_ids (Board.Agent_id.to_string author))
        ~limit:max_posts
        ()
    with
    | exn -> (* Re-raises the same exception after cleanup. *)
      (* Same fail-loud contract as board event collection: counted, warned,
         re-raised — never an empty list on a storage failure. *)
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ObservationQueryFailures)
        ~labels:[ ("operation", Runtime_observation_query_operation.(to_label Board_events)) ]
        ();
      Log.Keeper.warn
        "own recent board posts collection failed keeper=%s: %s"
        meta.name
        (Printexc.to_string exn);
      raise exn)
;;

let scheduled_automation_item_limit = 5

let schedule_payload_kind (request : Schedule_domain.schedule_request) =
  match Schedule_domain.payload_to_yojson request.payload with
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields with
     | Some (`String kind) -> Some kind
     | _ -> None)
  | _ -> None
;;

let schedule_effectively_expired ~now (request : Schedule_domain.schedule_request) =
  let open Schedule_domain in
  match request.status, request.expires_at with
  | (Scheduled | Due), Some expires_at when expires_at <= now ->
    true
  | (Scheduled | Due | Running | Succeeded | Failed | Cancelled | Expired)
    , _ ->
    false
;;

let schedule_effectively_active ~now (request : Schedule_domain.schedule_request) =
  (not (Schedule_domain.is_terminal request.status))
  && not (schedule_effectively_expired ~now request)
;;

(* Every item is a due schedule that is ready to dispatch. *)
let schedule_attention_item (request : Schedule_domain.schedule_request) =
  { schedule_id = request.schedule_id
  ; action = Dispatch_ready
  ; status = request.status
  ; payload_kind = schedule_payload_kind request
  ; recurrence_summary = Schedule_domain.recurrence_summary request.recurrence
  ; due_at = request.due_at
  }
;;

let compare_schedule_attention_item left right =
  match compare left.due_at right.due_at with
  | 0 -> String.compare left.schedule_id right.schedule_id
  | cmp -> cmp
;;

let take n values =
  let rec loop acc remaining = function
    | [] -> List.rev acc
    | _ when remaining <= 0 -> List.rev acc
    | item :: rest -> loop (item :: acc) (remaining - 1) rest
  in
  loop [] n values
;;

let next_active_schedule_due_at ~now schedules =
  schedules
  |> List.filter (schedule_effectively_active ~now)
  |> List.fold_left
       (fun acc (request : Schedule_domain.schedule_request) ->
          match acc with
          | None -> Some request.due_at
          | Some due_at -> Some (min due_at request.due_at))
       None
;;

let schedule_query_failure_message = function
  | Schedule_store.Corrupt_ledger_exn { primary_err; recovery_err } ->
    (match recovery_err with
     | None ->
       Printf.sprintf
         "schedule ledger corrupt while reading keeper observation: %s"
         primary_err
     | Some recovery_err ->
       Printf.sprintf
         "schedule ledger corrupt while reading keeper observation: %s; recovery: %s"
         primary_err
         recovery_err)
  | exn -> Printexc.to_string exn
;;

(* Two keepers can be involved in one schedule: the one that created it and
   the one the payload wakes. Filtering on [scheduled_by] alone showed it to
   the first and hid it from the second, so a wake an operator scheduled was
   invisible to every keeper while still being delivered to one of them
   (#25689). Show it to both — this only adds rows. *)
let schedule_visible_to_keeper = Schedule_payload_projection.visible_to_keeper
;;

let read_scheduled_automation_observation
      ~(keeper_name : string option)
      ~(config : Workspace.config)
      ~now
  =
  try
    let state = Schedule_store.read_state config in
    let schedules =
      List.filter (schedule_visible_to_keeper keeper_name) state.schedules
    in
    let due_ready =
      Schedule_store.due_wake_candidates state
      |> List.filter (schedule_visible_to_keeper keeper_name)
      |> List.filter (fun request -> not (schedule_effectively_expired ~now request))
    in
    let active_count =
      schedules
      |> List.fold_left
           (fun count request ->
              if schedule_effectively_active ~now request then count + 1 else count)
           0
    in
    let due_items =
      List.map schedule_attention_item due_ready
    in
    { active_count
    ; due_ready_count = List.length due_ready
    ; next_due_at = next_active_schedule_due_at ~now schedules
    ; items =
        due_items
        |> List.sort compare_schedule_attention_item
        |> take scheduled_automation_item_limit
    }
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ObservationQueryFailures)
      ~labels:
        [ ( "operation"
          , Runtime_observation_query_operation.(to_label Scheduled_automation) )
        ]
      ();
    Log.Keeper.warn "%s" (schedule_query_failure_message exn);
    empty_scheduled_automation_observation
;;

let board_reaction_event_of_dispatch
      (reaction : Board_dispatch.board_reaction_change)
  : board_reaction_event
  =
  { target_type = reaction.target_type
  ; target_id = reaction.target_id
  ; user_id = reaction.user_id
  ; emoji = reaction.emoji
  ; reacted = reaction.reacted
  }
;;

let pending_board_event_kind_of_observation
      ~mark
      (observation : Board_signal.board_observation)
  =
  match observation.kind with
  | Board_signal.Observed_post_created -> Board_post_created mark
  | Board_signal.Observed_post_updated _ -> Board_post_updated mark
  | Board_signal.Observed_comment_added identity -> Board_comment_added (mark, identity)
  | Board_signal.Observed_reaction_changed reaction ->
    Board_reaction_changed (mark, board_reaction_event_of_dispatch reaction)
  | Board_signal.Observed_vote_cast vote -> Board_vote_cast (mark, vote)
;;

let attention_mark_of_admission = function
  | Keeper_event_queue.Judged_relevant -> Judged_relevant
  | Keeper_event_queue.Judgment_failed -> Unjudged
;;

(* An addressed event reaches the Keeper whatever its parent's visibility; a
   judged or unjudged one was found by discovery and keeps the parent's
   discoverability rule. *)
let pending_board_event_of_board_observation
      ~mark
      ~(meta : keeper_meta)
      ~(arrived_at : float)
      (observation : Board_signal.board_observation)
  : (pending_board_event option, Board_signal.board_unavailable) result
  =
  match Board_dispatch.read_post_for_evidence_unchecked ~post_id:observation.post_id with
  | Error error ->
    Error
      { Board_signal.operation = Board_signal.Get_post
      ; post_id = observation.post_id
      ; error
      }
  | Ok post_snapshot ->
    let readable = Masc_board_handlers.Board_access.can_read
      ~reader:(Keeper_board_audience.reader_for_keeper meta) post_snapshot in
    let discoverable_parent =
      match post_snapshot.visibility, observation.kind with
      | Board.Direct, _ -> false
      | Board.Unlisted, Board_signal.Observed_comment_added _ -> false
      | (Board.Public | Board.Internal), _
      | Board.Unlisted, (Board_signal.Observed_post_created | Observed_post_updated _
          | Observed_reaction_changed _ | Observed_vote_cast _) -> true in
    let discoverable =
      match mark with
      | Addressed -> false
      | Judged_relevant | Unjudged -> true
    in
    if not readable || (discoverable && not discoverable_parent) then Ok None else
    let matched =
      Board_signal.match_observation
        ~post_kind:(post_snapshot : Board.post).post_kind
        ~audience:observation.audience
        ~meta
        ~observation
    in
    let title, preview, hearth, post_kind, updated_at =
      let post : Board.post = post_snapshot in
      match observation.kind with
      | Board_signal.Observed_post_created ->
        ( Some observation.title, Some (short_preview ~max_len:80 observation.content)
        , observation.hearth, post.post_kind, post.created_at )
      | Board_signal.Observed_post_updated { content_updated_at } ->
        ( Some observation.title, Some (short_preview ~max_len:80 observation.content)
        , observation.hearth, post.post_kind, content_updated_at )
      | Board_signal.Observed_comment_added _
      | Board_signal.Observed_reaction_changed _ | Board_signal.Observed_vote_cast _ ->
        (* The event audience belongs to the comment or action, not to the
           parent post. Its current content has no recipient binding here. *)
        ( None, None, None, post.post_kind
        , Option.value observation.updated_at ~default:arrived_at )
    in
    let event_kind = pending_board_event_kind_of_observation ~mark observation in
    let latest_external_author, latest_external_preview =
      match observation.kind with
      | Board_signal.Observed_comment_added _ ->
        Some observation.author, Some (short_preview ~max_len:60 observation.content)
      | Board_signal.Observed_post_created | Board_signal.Observed_post_updated _
      | Board_signal.Observed_reaction_changed _ | Board_signal.Observed_vote_cast _ -> None, None
    in
    Ok (Some
      { event_kind; post_id = observation.post_id; author = observation.author
      ; title; preview; hearth; post_kind; updated_at
      ; explicit_mention = matched.explicit_mention; matched_targets = matched.matched_targets
      ; latest_external_author; latest_external_preview })
;;

(* Fusion answers are the deliberation result the keeper requested,
   so the in-prompt preview is longer than a board headline preview (80). The
   full answer also persists in the sink's board post + chat lane. *)
let fusion_result_preview_max_len = 480

(* Event-row wording renders through the prompt registry at observation-
   creation time: the row carries finished text, so the template must render
   here rather than at prompt assembly. The condition (which row, which
   outcome) stays in this module; only the wording lives in
   config/prompts/keeper.md. A render failure logs and falls
   back to the bare data: losing the wording is recoverable, losing the fact
   is not. *)
let event_row_text key vars ~fallback =
  match Prompt_registry.render_prompt_template key vars with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.warn "keeper world event row prompt %s did not render: %s" key detail;
    fallback
;;

(* Turn a completed async fusion deliberation into actionable turn
   input. The sink already created a System_post board record carrying the
   panel/judge detail; here we surface that result as a just-arrived
   [pending_board_event]. When the sink failed to create the board post
   ([board_post_id = ""]) we still deliver the answer under a synthetic
   [fusion-run:<id>] id so it is never silently dropped. *)
let pending_board_event_of_fusion_completion
      ~(meta : keeper_meta)
      ~(arrived_at : float)
      (fc : Keeper_event_queue.fusion_completion)
  : pending_board_event
  =
  let post_id = Keeper_event_queue.fusion_completion_post_id fc in
  let title, message =
    match fc.terminal with
    | Keeper_event_queue.Fusion_succeeded answer ->
      ( event_row_text
          Prompt_names.keeper_world_event_rows_fusion_title_succeeded
          [ "run_id", fc.run_id ]
          ~fallback:fc.run_id
      , answer )
    | Keeper_event_queue.Fusion_failed detail ->
      ( event_row_text
          Prompt_names.keeper_world_event_rows_fusion_title_failed
          [ "run_id", fc.run_id ]
          ~fallback:fc.run_id
      , detail )
    | Keeper_event_queue.Fusion_cancelled ->
      ( event_row_text
          Prompt_names.keeper_world_event_rows_fusion_title_cancelled
          [ "run_id", fc.run_id ]
          ~fallback:fc.run_id
      , event_row_text
          Prompt_names.keeper_world_event_rows_fusion_cancelled_preview
          []
          ~fallback:"" )
  in
  (* The lookup line is offered only when the sink actually wrote an evidence
     post. A terminal failure or a cancellation wakes with board_post_id = "",
     and masc_fusion_status has nothing to answer for such a run -- sending the
     Keeper there spends a turn to be told the evidence is unavailable. *)
  let lookup =
    if String.equal fc.board_post_id "" then ""
    else
      event_row_text Prompt_names.keeper_world_event_rows_fusion_result_lookup
        [ "run_id", fc.run_id ]
        ~fallback:(Yojson.Safe.to_string
          (`Assoc [ "tool", `String "masc_fusion_status"
                  ; "arguments", `Assoc [ "run_id", `String fc.run_id ] ]))
  in
  { event_kind = Fusion_completed
  ; post_id
  ; author = meta.name
  ; title = Some title
  ; preview =
      Some (let body = short_preview ~max_len:fusion_result_preview_max_len message in
            if String.equal lookup "" then body else body ^ "\n" ^ lookup)
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = None
  ; latest_external_preview = None
  }
;;


let delegate_reply_preview_max_len = 480

(* An async composition this Keeper submitted has settled. It arrives as a
   just-arrived board event for the same reason a delegation answer does: the
   submitter is mid-cycle and reads its pending events, not a request store.
   The Keeper is its own author here -- it submitted the work.

   Resolve the exact canonical request when assembling the observation.
   Selected results and their source reach the next prompt without copying
   full intermediate node bodies into the durable queue. *)
let pending_board_event_of_composition_completion
      ~base_path:_
      ~(keeper_name : string)
      ~(arrived_at : float)
      (cc : Keeper_event_queue.composition_completion)
  : pending_board_event
  =
  let outcome =
    match cc.cc_terminal with
    | Keeper_event_queue.Composition_succeeded -> "succeeded"
    | Keeper_event_queue.Composition_failed _ -> "failed"
    | Keeper_event_queue.Composition_cancelled _ -> "cancelled"
  in
  let preview =
    `Assoc
      [ "request_id", `String cc.cc_request_id
      ; "tool", `String cc.cc_tool
      ; "outcome", `String outcome
      ]
    |> Yojson.Safe.to_string
  in
  { event_kind = Composition_completed
  ; post_id = Keeper_event_queue.composition_completion_post_id cc
  ; author = keeper_name
    (* Joined rather than formatted: the ratchet counts a format literal as a
       model-facing prose slot, and the three fields already say everything
       the row states. *)
  ; title = Some (String.concat " " [ cc.cc_tool; outcome; cc.cc_request_id ])
  ; preview = Some preview
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = None
  ; latest_external_preview = None
  }
;;

let pending_board_event_of_fork ~keeper_name ~arrived_at completion ~pocket =
  { event_kind = Fork_completed completion
  ; post_id = Keeper_event_queue.fork_completion_post_id completion
  ; author = keeper_name
  ; title = Some "Result of my earlier fork"
  ; preview = Some (Yojson.Safe.to_string pocket)
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = None
  ; latest_external_preview = None }
;;

let pending_board_event_of_owned_job_completion ~base_path ~keeper_name ~arrived_at completion =
  let result = Keeper_owned_job_completion_result.read ~base_path ~keeper_name completion in
  Result.map (fun () ->
    { event_kind = Owned_job_completed completion
    ; post_id = Keeper_event_queue.owned_job_completion_post_id completion
    ; author = keeper_name
    ; title = Some ("job " ^ Keeper_owned_job_identity.Job_id.to_string completion.Keeper_event_queue.oj_job_id)
    ; preview = Some (Yojson.Safe.to_string (Keeper_owned_job_completion_result.to_json result))
    ; hearth = None
    ; post_kind = Board.System_post
    ; updated_at = arrived_at
    ; explicit_mention = false
    ; matched_targets = []
    ; latest_external_author = None
    ; latest_external_preview = None })
    (Keeper_owned_job_completion_result.check result)
;;

(* The answer to a turn this Keeper asked another Keeper to run. It arrives as
   a just-arrived board event for the same reason a Fusion result does: the
   asker is mid-cycle and reads its pending events, not a request store. The
   Keeper that ran the turn is named as the author so the row reads as an
   answer from someone rather than a note this Keeper wrote to itself. *)
let pending_board_event_of_delegate_completion
      ~(arrived_at : float)
      (dc : Keeper_event_queue.delegate_completion)
  : pending_board_event
  =
  (* The row is already [event=... post_id=... author=... preview=...], so the
     title states the outcome and nothing else: a sentence here would repeat
     what the structured fields say, and model-facing prose belongs in the
     config prompt files rather than in this module. [Delegate_no_reply] has no
     preview because there was no text; the outcome is the whole fact. *)
  let outcome, message =
    match dc.dc_terminal with
    | Keeper_event_queue.Delegate_replied reply -> "replied", reply
    | Keeper_event_queue.Delegate_no_reply -> "no_reply", ""
    | Keeper_event_queue.Delegate_failed detail -> "failed", detail
  in
  (* The preview stays bounded, while [Delegate_completed] preserves the
     original terminal payload. The unified prompt adds [reply_full] for a
     cut reply; the configured note names that field as the primary source
     and retains the operation lookup only for events without it. A prompt
     render failure still leaves the lookup coordinates as structured data. *)
  let preview =
    (* [short_preview] measures after [String.trim], so the cut test must
       measure the same trimmed bytes: a space-padded short reply must not
       read as cut. Trim once here and share it with the preview. *)
    let message = String.trim message in
    let cut = short_preview ~max_len:delegate_reply_preview_max_len message in
    if String.length message > delegate_reply_preview_max_len then
      let note =
        event_row_text
          Prompt_names.keeper_world_event_rows_delegate_reply_lookup
          [ "operation_id", dc.dc_operation_id; "keeper", dc.dc_keeper ]
          ~fallback:(Yojson.Safe.to_string
            (`Assoc
               [ "tool", `String "masc_keeper_delegate_status"
               ; "arguments", `Assoc
                   [ "target", `String dc.dc_keeper
                   ; "operation_id", `String dc.dc_operation_id
                   ] ]))
      in
      if String.equal note "" then cut else cut ^ "\n" ^ note
    else cut
  in
  { event_kind = Delegate_completed dc.dc_terminal
  ; post_id = Keeper_event_queue.delegate_completion_post_id dc
  ; author = dc.dc_keeper
  ; title = Some (Printf.sprintf "%s %s" dc.dc_keeper outcome)
  ; preview = Some preview
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = None
  ; latest_external_preview = None
  }
;;

let scheduled_automation_actor = "scheduled_automation"

let pending_board_event_of_scheduled_wake
      ~meta:(_ : keeper_meta)
      ~post_id
      ~(arrived_at : float)
      (sw : Keeper_event_queue.scheduled_wake)
  : pending_board_event
  =
  (* [schedule_id] rides in [event_kind] as a typed pointer, so the fallback
     title no longer smuggles it into prose. That string form only survived on
     the untitled path, which left the pointer unreachable whenever the request
     set a title. *)
  let title =
    match sw.title with
    | Some title -> title
    | None ->
      event_row_text
        Prompt_names.keeper_world_event_rows_scheduled_wake_title
        []
        ~fallback:sw.schedule_id
  in
  { event_kind = Schedule_due sw
  ; post_id
  ; author = scheduled_automation_actor
  ; title = Some title
  ; preview = Some sw.message
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = None
  ; latest_external_preview = None
  }
;;

let external_attention_actor_label (item : Keeper_external_attention.item) =
  match item.actor.display_name with
  | Some name when String.trim name <> "" -> name
  | Some _ | None ->
    (match item.actor.actor_id with
     | Some id when String.trim id <> "" -> id
     | Some _ | None -> item.source_label)
;;

let pending_board_event_of_external_attention
      ~(meta : keeper_meta)
      (item : Keeper_external_attention.item)
  : pending_board_event
  =
  let surface_label = Surface_ref.lane_label item.conversation.surface in
  let urgency_label = Keeper_external_attention.urgency_to_string item.urgency in
  let actor = external_attention_actor_label item in
  let counterpart = Keeper_counterpart_observation.of_external_attention item in
  let explicit_mention, matched_targets =
    match item.urgency with
    | Keeper_external_attention.Mention
    | Keeper_external_attention.Direct_message ->
      true, [ meta.name ]
    | Keeper_external_attention.Ambient
    | Keeper_external_attention.System ->
      false, []
  in
  { event_kind = External_attention counterpart
  ; post_id = "connector-attention:" ^ item.event_id
  ; author = actor
  ; title =
      Some (event_row_text
        Prompt_names.keeper_world_event_rows_external_attention_title
        [ "surface", surface_label
        ; "urgency", urgency_label
        ; "conversation_id", item.conversation.conversation_id
        ]
        ~fallback:item.conversation.conversation_id)
  ; preview = Some (short_preview ~max_len:fusion_result_preview_max_len item.content_preview)
  ; hearth = None
  ; post_kind = Board.Human_post
  ; updated_at = item.received_at
  ; explicit_mention
  ; matched_targets
  ; latest_external_author = Some actor
  ; latest_external_preview = Some (short_preview ~max_len:80 item.content_preview)
  }
;;

(* A human answered a question this Keeper asked. The row carries the answer
   itself for the same reason [Composition_completed] does: the asker has
   nowhere else to read it mid-cycle, and a wake with no content is a wake it
   cannot act on. Choice ids are resolved to labels here — the id is the
   durable identity, the label is what a reader understands. *)
let ask_answer_line (ask : Keeper_ask.ask) (answer : Keeper_ask.answer) =
  let question =
    List.find_opt
      (fun (q : Keeper_ask.question) ->
        String.equal q.Keeper_ask.question_id answer.Keeper_ask.question_id)
      ask.Keeper_ask.questions
  in
  let header =
    match question with
    | Some q -> q.Keeper_ask.header
    | None -> answer.Keeper_ask.question_id
  in
  let said =
    match answer.Keeper_ask.response with
    | Keeper_ask.Wrote text -> text
    | Keeper_ask.Skipped ->
      event_row_text Prompt_names.keeper_world_event_rows_ask_skipped [] ~fallback:""
    | Keeper_ask.Chose { choice_ids } ->
      let label choice_id =
        match question with
        | None -> choice_id
        | Some q ->
          (match
             List.find_opt
               (fun (c : Keeper_ask.choice) ->
                 String.equal c.Keeper_ask.choice_id choice_id)
               q.Keeper_ask.choices
           with
           | Some c -> c.Keeper_ask.label
           (* A choice the question no longer offers. Naming the id beats
              dropping the answer: the Keeper can still see one was made. *)
           | None -> choice_id)
      in
      String.concat ", " (List.map label choice_ids)
  in
  header ^ ": " ^ said
;;

let pending_board_event_of_ask_answer
      ~(meta : keeper_meta)
      ~(ask : Keeper_ask.ask)
      ~(answers : Keeper_ask.answer list)
      ~(responder : Keeper_ask.responder)
      ~(answered_at : float)
  : pending_board_event
  =
  let who =
    match responder.Keeper_ask.display_name with
    | Some name -> name
    | None ->
      (match responder.Keeper_ask.actor_id with
       | Some id -> id
       | None -> Surface_ref.lane_label responder.Keeper_ask.surface)
  in
  let body = String.concat " · " (List.map (ask_answer_line ask) answers) in
  { event_kind =
      Ask_answered_row
        { answered_by = Keeper_input_speaker.of_ask_responder responder
        ; answer_source_id = Keeper_ask.answer_source_id ~ask_id:ask.ask_id ~answered_at
        ; input = { original_ask = ask; answers; answered_at } }
  ; post_id = "keeper-ask:" ^ ask.Keeper_ask.ask_id
  ; author = who
  ; title =
      Some (event_row_text
        Prompt_names.keeper_world_event_rows_ask_title
        [ "ask_id", ask.Keeper_ask.ask_id
        ; "surface", Surface_ref.lane_label responder.Keeper_ask.surface
        ]
        ~fallback:ask.Keeper_ask.ask_id)
  (* A display preview only. The model consumes the typed original questions
     and answers, not this joined display text or its short excerpt. *)
  ; preview = Some body
  ; hearth = None
    (* Not a Board post: masc wrote this row, nobody posted it. Marked
       [Human_post] the Keeper read it as a post it could fetch and spent a
       masc_board_post_get on "Invalid post_id: keeper-ask" — the same waste
       the reply-content fields above were added to stop. The four sibling
       rows with no Board post behind them all say [System_post]. *)
  ; post_kind = Board.System_post
  ; updated_at = answered_at
  ; explicit_mention = true
  ; matched_targets = [ meta.name ]
  ; latest_external_author = Some who
  ; latest_external_preview = Some (short_preview ~max_len:80 body)
  }
;;

let pending_board_event_of_completion_authority_rejection
      ~(arrived_at : float)
      (rejection : Keeper_event_queue.completion_authority_rejection)
  : pending_board_event
  =
  { event_kind = Completion_authority_rejected rejection
  ; post_id = Keeper_event_queue.completion_authority_rejection_post_id rejection
  ; author = Masc_domain.completion_authority_actor rejection.car_authority
  ; title =
      Some (event_row_text
        Prompt_names.keeper_world_event_rows_completion_authority_title
        [ "task_id", rejection.car_task_id ]
        ~fallback:rejection.car_task_id)
  ; preview =
      Some (short_preview
        ~max_len:fusion_result_preview_max_len
        (event_row_text
           Prompt_names.keeper_world_event_rows_completion_authority_preview
           [ "task_id", rejection.car_task_id
           ; "verification_id", rejection.car_verification_id
           ; ( "authority_kind"
             , Masc_domain.completion_authority_kind rejection.car_authority )
           ; "reason", rejection.car_reason
           ]
           ~fallback:(rejection.car_task_id ^ " " ^ rejection.car_verification_id)))
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author =
      Some (Masc_domain.completion_authority_actor rejection.car_authority)
  ; latest_external_preview = Some (short_preview ~max_len:80 rejection.car_reason)
  }
;;

(* The author asked for this work and another Keeper ended it. Without this
   projection the cancellation reached the author through no channel at all:
   completion posts a verdict to Board and submission posts a request, but a
   cancellation left only a backlog field and an activity row. *)
let pending_board_event_of_task_cancellation
      ~(arrived_at : float)
      (cancellation : Keeper_event_queue.task_cancellation)
  : pending_board_event
  =
  let reason_text =
    match cancellation.tc_reason with
    | Some reason when String.trim reason <> "" -> reason
    | Some _ | None ->
      event_row_text
        Prompt_names.keeper_world_event_rows_task_cancelled_no_reason
        []
        ~fallback:""
  in
  { event_kind = Task_cancelled cancellation
  ; post_id = Keeper_event_queue.task_cancellation_post_id cancellation
  ; author = cancellation.tc_cancelled_by
  ; title =
      Some (event_row_text
        Prompt_names.keeper_world_event_rows_task_cancelled_title
        [ "task_id", cancellation.tc_task_id ]
        ~fallback:cancellation.tc_task_id)
  ; preview =
      Some (short_preview
        ~max_len:fusion_result_preview_max_len
        (event_row_text
           Prompt_names.keeper_world_event_rows_task_cancelled_preview
           [ "task_id", cancellation.tc_task_id
           ; "cancelled_by", cancellation.tc_cancelled_by
           ; "reason", reason_text
           ]
           ~fallback:(cancellation.tc_task_id ^ " " ^ cancellation.tc_cancelled_by)))
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = Some cancellation.tc_cancelled_by
  ; latest_external_preview = Some (short_preview ~max_len:80 reason_text)
  }
;;

(* The approval twin of the rejection row above. The title states the outcome
   and the structured fields carry the correlation keys — the same choice the
   rejection and cancellation rows make: a sentence here would repeat what the
   fields say. *)
let pending_board_event_of_task_outcome
      ~(arrived_at : float)
      (outcome : Keeper_event_queue.task_outcome)
  : pending_board_event
  =
  { event_kind = Task_outcome outcome
  ; post_id = Keeper_event_queue.task_outcome_post_id outcome
  ; author = Masc_domain.completion_authority_actor outcome.to_authority
  ; title =
      Some (event_row_text
        Prompt_names.keeper_world_event_rows_task_outcome_title
        [ "task_id", outcome.to_task_id ]
        ~fallback:outcome.to_task_id)
  ; preview =
      Some (short_preview
        ~max_len:fusion_result_preview_max_len
        (event_row_text
           Prompt_names.keeper_world_event_rows_task_outcome_preview
           [ "task_id", outcome.to_task_id
           ; "verification_id", outcome.to_verification_id
           ; ( "authority_kind"
             , Masc_domain.completion_authority_kind outcome.to_authority )
           ]
           ~fallback:
             (outcome.to_task_id ^ " " ^ outcome.to_verification_id)))
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author =
      Some (Masc_domain.completion_authority_actor outcome.to_authority)
  ; latest_external_preview = None
  }
;;

let work_event_actor = "work_event"

(* The sentence already says which work, what changed and who did it, so there
   is no title and no author to render beside it. *)
let pending_board_event_of_work ~post_id ~(arrived_at : float) ~sentence ~outcome ~received ~wake
  : pending_board_event
  =
  { event_kind = Work_event { sentence; outcome; received; wake }
  ; post_id
  ; author = work_event_actor
  ; title = None
  ; preview = Some sentence
  ; hearth = None
  ; post_kind = Board.System_post
  ; updated_at = arrived_at
  ; explicit_mention = false
  ; matched_targets = []
  ; latest_external_author = None
  ; latest_external_preview = None
  }
;;

(* Seven days to 2026-12-22 held 14,242 webhook reads by Keepers: half were
   564 bytes or less and 99% were 732 or less. *)
let webhook_received_max_bytes = 4096

(* What the Keeper would read by the event ID the sentence names, through the
   same recipient check. Every failure leaves the row as it was: the ID is
   still there and the tool says why it cannot be read. *)
let received_webhook ~base_path ~keeper_name (event : Keeper_event_queue.patchbay_event) =
  if not (Lane_webhook_ingress_store.is_event_id event.pe_event_id) then None
  else
    match
      Lane_webhook_ingress_store.evidence ~decode:Lane_webhook_wire.payload
        ~config:(Workspace.default_config base_path)
        ~access:(Lane_addon_sources.Keeper keeper_name) ~event_id:event.pe_event_id
    with
    | Ok None -> None
    | Ok (Some (row, evidence)) ->
      (match row.origin.protocol with
       | Lane_webhook_config.Masc_v1 ->
         let text = Yojson.Safe.to_string evidence in
         if String.length text <= webhook_received_max_bytes then Some text else None
       (* The protocol says who signed, not who wrote. masc_v1 is signed with a
          key the operator gave a sender, and such a sender can relay an
          outsider's words (a call, a text message), so the User message is
          marked as holding an unknown writer's. The others arrive from a
          service outside, and their bodies stay behind the tool: the Librarian
          and memory selection read the turn input whole. *)
       | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1
       | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 -> None)
    | Error detail ->
      Log.Keeper.emit Log.Warn ~keeper_name
        (Printf.sprintf "webhook %s could not be read for its work row: %s" event.pe_event_id detail);
      None
;;

(* The row a patchbay cable delivered. The end of a deliberation or of a
   check also carries the words it ended with, and a webhook what arrived. *)
let pending_board_event_of_patchbay_event
      ~base_path
      ~keeper_name
      ~post_id
      ~arrived_at
      ~(urgency : Keeper_event_queue.urgency)
      (event : Keeper_event_queue.patchbay_event)
  =
  pending_board_event_of_work
    ~post_id
    ~arrived_at
    ~sentence:event.pe_sentence
    ~outcome:event.pe_outcome
    ~received:(received_webhook ~base_path ~keeper_name event)
    ~wake:(Keeper_stimulus_wake_policy.stimulus_wake_policy_of_urgency urgency)
;;

(* The Keeper started the check and waits for its end, so the row opens a turn
   whatever urgency an operator gave it, as an owned job's result does. *)
let pending_board_event_of_check_run_finish
      ~arrived_at
      (finish : Keeper_event_queue.check_run_finish)
  =
  pending_board_event_of_work
    ~post_id:(Keeper_event_queue.check_run_finish_post_id finish)
    ~arrived_at
    ~sentence:finish.cr_sentence
    ~outcome:None
    ~received:None
    ~wake:Keeper_stimulus_wake_policy.Now
;;

let pending_board_event_of_stimulus
      ~base_path
      ~(meta : keeper_meta)
  (stimulus : Keeper_event_queue.stimulus)
  : (pending_board_event option, Board_signal.board_unavailable) result
  =
  match stimulus.payload with
  | Keeper_event_queue.Board_routing_pending bs ->
    let open Result.Syntax in
    let* observation =
      Board_signal.board_observation_of_board_stimulus ~post_id:stimulus.post_id bs in
    let addressed = Board_signal.addressed_signal_of_observation observation in
    let* audience =
      Keeper_board_audience.of_board_audience addressed.audience
      |> Result.map_error (fun error ->
        { Board_signal.operation = Board_signal.Parse_queued_audience
        ; post_id = stimulus.post_id
        ; error = Board.Read_invalid_id (Keeper_board_audience.classification_error_to_string error) }) in
    (match Keeper_board_audience.route_for_keeper ~audience ~meta ~signal:addressed.signal with
     | Board_signal.Unavailable unavailable -> Error unavailable
     | Board_signal.Available Keeper_board_audience.Ignore -> Ok None
     | Board_signal.Available (Keeper_board_audience.Deliver _) ->
       pending_board_event_of_board_observation
         ~mark:Addressed ~meta ~arrived_at:stimulus.arrived_at observation
     | Board_signal.Available Keeper_board_audience.Judge_discoverable ->
       let record_failed detail =
         { Board_signal.operation = Board_signal.Record_attention_candidate
         ; post_id = stimulus.post_id
         ; error = Board.Read_source_unavailable (Board.Io_error detail) }
       in
       let* author =
         Keeper_board_attention_candidate.author_of_signal ~base_path addressed.signal
         |> Result.map_error record_failed
       in
       let candidate = Keeper_board_attention_candidate.of_board_signal
         ~meta ~author ~recorded_at:stimulus.arrived_at addressed in
       (* The candidate identity derives from the original immutable event.
          Replaying after an ACK failure cannot submit a second judgment. *)
       Keeper_board_attention_candidate.record_and_wake ~base_path candidate
       |> Result.map (fun _ -> None)
       |> Result.map_error record_failed)
  | Keeper_event_queue.Board_signal bs ->
    Result.bind
      (Board_signal.board_observation_of_board_stimulus ~post_id:stimulus.post_id bs)
      (pending_board_event_of_board_observation
         ~mark:Addressed
         ~meta
         ~arrived_at:stimulus.arrived_at)
  | Keeper_event_queue.Board_attention attention ->
    Result.bind
      (Board_signal.board_observation_of_board_stimulus ~post_id:stimulus.post_id attention.signal)
      (pending_board_event_of_board_observation
         ~mark:(attention_mark_of_admission attention.admission)
         ~meta
         ~arrived_at:stimulus.arrived_at)
  | Keeper_event_queue.Fusion_completed fc ->
    Ok (Some (pending_board_event_of_fusion_completion ~meta ~arrived_at:stimulus.arrived_at fc))
  | Keeper_event_queue.Schedule_due sw ->
    Ok
      (Some
         (pending_board_event_of_scheduled_wake
            ~meta
            ~post_id:stimulus.post_id
            ~arrived_at:stimulus.arrived_at
            sw))
  | Keeper_event_queue.Completion_authority_rejected rejection ->
    Ok
      (Some
         (pending_board_event_of_completion_authority_rejection
            ~arrived_at:stimulus.arrived_at
            rejection))
  | Keeper_event_queue.Task_outcome outcome ->
    Ok
      (Some
         (pending_board_event_of_task_outcome
            ~arrived_at:stimulus.arrived_at
            outcome))
  | Keeper_event_queue.Task_cancelled cancellation ->
    Ok
      (Some
         (pending_board_event_of_task_cancellation
            ~arrived_at:stimulus.arrived_at
            cancellation))
  | Keeper_event_queue.Patchbay_event event ->
    Ok
      (Some
         (pending_board_event_of_patchbay_event
            ~base_path
            ~keeper_name:meta.name
            ~post_id:stimulus.post_id
            ~arrived_at:stimulus.arrived_at
            ~urgency:(Keeper_stimulus_wake_policy.effective_urgency stimulus)
            event))
  | Keeper_event_queue.Check_run_finished finish ->
    Ok (Some (pending_board_event_of_check_run_finish ~arrived_at:stimulus.arrived_at finish))
  | Keeper_event_queue.Delegate_completed dc ->
    Ok
      (Some
         (pending_board_event_of_delegate_completion
            ~arrived_at:stimulus.arrived_at
            dc))
  | Keeper_event_queue.Composition_completed cc ->
    Ok
      (Some
         (pending_board_event_of_composition_completion
            ~base_path
            ~keeper_name:meta.name
            ~arrived_at:stimulus.arrived_at
            cc))
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Hitl_resolved _
  (* Same as [Hitl_resolved]: the wake and its turn reason are what steer the
     keeper back to the question. The answer itself stays in
     [Keeper_ask_store], which the keeper reads with masc_ask_status, so
     nothing is injected here and the text lives in one place. *)
  | Keeper_event_queue.Ask_answered _
  (* Job authority has its own typed retry contract in stimulus intake. *)
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _
  | Keeper_event_queue.Fork_completed _
  | Keeper_event_queue.Workspace_message _ ->
    (* Not a board event. The wake
       fires via the trigger itself; [Hitl_resolved] carries no observation to
       inject — the keeper resumes on its own state once the approval is gone
       from the queue. [Workspace_message] carries a pointer to a transcript row
       the message lane already reads, so injecting a board event here would
       show the operator the same message twice. *)
    Ok None
;;

type board_replay_failure =
  | Source_unavailable of Board_signal.board_unavailable
  | Delivery_failed of string

(** Collect recent board activity using cursor-based tracking.
    Cursor state lives in Keeper_registry as [(updated_at, post_id)].
    Returns (structured events, new post count, mention count).

    Replay each new post/comment through the same audience route as live
    delivery. Historical participation is not an address. Cursor progress
    follows complete posts; a failed candidate-storage write retains its
    boundary. *)
let collect_board_events_with_cursor_policy
      ~advance_cursor
      ~(base_path : string)
      ~(meta : keeper_meta)
  : pending_board_event list * int * int
  =
  try
    match Board_dispatch.require_persisted_sources_readable () with
    | Error error ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ObservationQueryFailures)
        ~labels:[ ("operation", Runtime_observation_query_operation.(to_label Board_events)) ] ();
      Log.Keeper.warn "board event collection retained cursor: source unavailable: %s"
        (Board.show_board_error error);
      [], 0, 0
    | Ok () ->
    let cursor_ts, cursor_post_id =
      Keeper_registry.get_board_cursor ~base_path meta.name
    in
    let base_cursor =
      if cursor_ts > 0.0
      then Some (cursor_ts, cursor_post_id)
      else (
        let initial_cursor = Board_dispatch.current_post_cursor () in
        if advance_cursor
        then (
          let ts, post_id = initial_cursor in
          Keeper_registry.set_board_cursor ~base_path meta.name ts post_id;
          (match post_id with
           | Some post_id ->
             Log.Keeper.info
               "board cursor initialized at current head for %s: (%f, %s)"
               meta.name
               ts
               post_id
           | None ->
             Log.Keeper.info
               "board cursor initialized at empty current head for %s: (%f, no post)"
               meta.name
               ts));
        None)
    in
    let posts =
      match base_cursor with
      | None -> []
      | Some cursor -> list_board_posts_after_cursor cursor
    in
    let new_count = List.length posts in
    let mention_count = ref 0 in
    (* Who wrote an event decides its row's urgency, here as in the live hook.
       A Keeper that has left the registry since it wrote is still named by its
       stored metadata. Both lists are read once per scan, and only when a
       delivery asks. A list that cannot be read is a failed delivery: the
       cursor stays and the next scan reads the post again. *)
    let registered = lazy (Keeper_registry.all ~base_path ()) in
    let persisted =
      lazy
        (Keeper_meta_store.persisted_keeper_names_in_base_path_read_only_result
           ~base_path)
    in
    let sender_kind_of_author author =
      Result.map
        (fun persisted ->
           Board_signal.sender_kind_of_author
             ~registered:(Lazy.force registered)
             ~persisted
             author)
        (Lazy.force persisted)
    in
    let author_of_name author =
      Result.map
        (fun persisted ->
           Board_signal.author_of_name
             ~registered:(Lazy.force registered)
             ~persisted
             author)
        (Lazy.force persisted)
    in
    (* A read that answers no row mid-scan names a post that was swept or an
       id that does not parse. Reading again gives the same answer, so the
       scan counts it, logs it and moves past that post. *)
    let log_and_count_unavailable ~context (unavailable : Board_signal.board_unavailable) =
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ObservationQueryFailures)
        ~labels:[ ("operation", Runtime_observation_query_operation.(to_label Board_events)) ]
        ();
      Log.Keeper.warn
        "board event collection (%s): unavailable, skipping post_id=%s keeper=%s: %s"
        context
        unavailable.Board_signal.post_id
        meta.name
        (Board_signal.unavailable_to_string unavailable)
    in
    let signal_after_cursor (p : Board.post) created_at =
      match base_cursor with
      | None -> false
      | Some (ts, post_id) ->
        let token = created_at, Board.Post_id.to_string p.id in
        (* DET-OK: compare persisted source coordinates with the existing cursor;
           None is the empty Board boundary, not an unknown post identity. *)
        (match post_id with
         | None -> created_at >= ts
         | Some id -> compare_board_cursor_token token (ts, id) > 0)
        && compare_board_cursor_token token (board_cursor_token_of_post p) <= 0
    in
    let route_signal
        ~classified
        ~(board_audience : Board.audience option)
        (signal : Board_dispatch.board_signal)
      =
      match classified with
      | Error error ->
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string ObservationQueryFailures)
          ~labels:[ "operation", Runtime_observation_query_operation.(to_label Board_events) ] ();
        Log.Keeper.warn
          "board replay audience rejected: keeper=%s post=%s error=%s"
          meta.name signal.post_id (Board_audience.classification_error_to_string error);
        Ok None
      | Ok audience ->
        (match board_audience with
         | None ->
           Otel_metric_store.inc_counter
             Keeper_metrics.(to_string ObservationQueryFailures)
             ~labels:[ "operation", Runtime_observation_query_operation.(to_label Board_events) ] ();
           Log.Keeper.warn
             "board replay audience missing: keeper=%s post=%s"
             meta.name signal.post_id;
           Ok None
         | Some pinned ->
           let addressed : Board_dispatch.addressed_board_signal = { signal; audience = pinned } in
           (match Board_audience.route_for_keeper ~audience ~meta ~signal with
            | Board_signal.Unavailable unavailable -> Error (Source_unavailable unavailable)
            | Board_signal.Available Board_audience.Ignore -> Ok None
            | Board_signal.Available Board_audience.Judge_discoverable ->
              (* Prompt previews never persist candidates or wake a lane. *)
              if advance_cursor then (
                let author =
                  match author_of_name signal.author with
                  | Ok author -> author
                  | Error detail ->
                    raise (Keeper_board_attention_candidate.Candidate_unavailable detail)
                in
                let candidate = Keeper_board_attention_candidate.of_board_signal
                    ~meta ~author ~recorded_at:(Time_compat.now ()) addressed in
             match Keeper_board_attention_candidate.record_and_wake ~base_path candidate with
             | Ok acceptance ->
               let persistence =
                 match acceptance.persistence with
                 | Keeper_board_attention_candidate.Candidate_recorded -> "recorded"
                 | Keeper_board_attention_candidate.Candidate_already_present -> "duplicate"
               in
               let kind =
                 match signal.kind with
                 | Board_dispatch.Board_post_created -> "post_created"
                 | Board_dispatch.Board_post_updated _ -> "post_updated"
                 | Board_dispatch.Board_comment_added _ -> "comment_added"
                 | Board_dispatch.Board_reaction_changed _ -> "reaction_changed"
                 | Board_dispatch.Board_vote_cast _ -> "vote_cast"
               in
               Otel_metric_store.inc_counter
                 Keeper_metrics.(to_string BoardSignalAttentionCandidateTotal)
                 ~labels:[ "keeper", meta.name; "kind", kind
                         ; "audience", Board_audience.label audience
                         ; "persistence", persistence ] ()
             | Error detail ->
               raise (Keeper_board_attention_candidate.Candidate_unavailable detail));
           Ok None
         | Board_signal.Available (Board_audience.Deliver reason) ->
           let result =
             if advance_cursor then (
               match sender_kind_of_author signal.author with
               | Error detail -> Error (Delivery_failed detail)
               | Ok sender_kind ->
                 let stimulus = Board_signal.board_signal_stimulus
                     ~sender_kind ~arrived_at:(Time_compat.now ()) ~reason addressed in
                 (* This lane's queue already took this event, and a turn may
                    have consumed the row since, which the queue no longer
                    remembers. It answers as a row still queued does. *)
                 if Keeper_registry.board_event_was_queued ~base_path meta.name stimulus
                 then Ok None
                 else (
                   match Keeper_registry_event_queue.enqueue_stimulus_durable_result
                           ~base_path meta.name stimulus with
                   | Keeper_registry_event_queue.Stimulus_enqueued
                   | Keeper_registry_event_queue.Stimulus_already_present ->
                     Keeper_registry.record_board_event_queued
                       ~base_path
                       meta.name
                       ~cursor_token:
                         (Keeper_board_attention_candidate.signal_cursor_token signal)
                       stimulus;
                     Ok None
                   | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
                     Error
                       (Delivery_failed
                          (Keeper_registry_event_queue.shutdown_reserved_detail operation_id))
                   | Keeper_registry_event_queue.Stimulus_storage_error detail ->
                     Error (Delivery_failed detail)))
             else
               Result.bind
                 (Board_signal.board_observation_of_board_stimulus
                    ~post_id:signal.post_id
                    (Board_signal.board_stimulus_of_signal_with_audience
                       ~signal
                       ~audience:pinned))
                 (pending_board_event_of_board_observation
                    ~mark:Addressed
                    ~meta
                    ~arrived_at:(Time_compat.now ()))
               |> Result.map_error (fun error -> Source_unavailable error)
           in
           (match result with
            | Ok _ when reason = Board_signal.Explicit_mention -> incr mention_count
            | Ok _ | Error _ -> ());
           result))
    in
    let events_of_post (p : Board.post) =
      let post_id = Board.Post_id.to_string p.id in
      match Board_dispatch.read_comments_unchecked ~post_id with
      | Error error -> Error (Source_unavailable { Board_signal.operation = Board_signal.Get_comments; post_id; error })
      | Ok comments ->
        let post_signal : Board_dispatch.board_signal =
          { kind =
              (if Float.equal p.content_updated_at p.created_at
               then Board_dispatch.Board_post_created
               else Board_dispatch.Board_post_updated { content_updated_at = p.content_updated_at })
          ; post_id
          ; author = Board.Agent_id.to_string p.author; title = p.title; content = p.body
          ; hearth = p.hearth; updated_at = Some p.content_updated_at }
        in
        (* Each signal is paired with the audience its post or comment recorded. *)
        let signals =
          (if signal_after_cursor p p.content_updated_at
           then [ Board_audience.of_post p, p.audience, post_signal ]
           else [])
          @ List.filter_map (fun (comment : Board.comment) ->
              if not (signal_after_cursor p comment.created_at) then None
              else Some
                ( Board_audience.of_comment comment
                , comment.audience
                , { post_signal with
                    kind = Board_dispatch.Board_comment_added
                      { comment_id = comment.id; parent_id = comment.parent_id }
                  ; author = Board.Agent_id.to_string comment.author
                  ; content = comment.content; updated_at = Some comment.created_at } ))
            comments
        in
        let rec collect acc = function
          | [] -> Ok (List.rev acc)
          | (classified, board_audience, signal) :: rest ->
            (match route_signal ~classified ~board_audience signal with
             | Error (Source_unavailable ({ error = Board.Read_source_unavailable _; _ } as unavailable)) ->
               Error (Source_unavailable unavailable)
             | Error
                 (Source_unavailable
                    ({ error =
                         (Board.Read_invalid_id _
                         | Board.Read_post_not_found _
                         | Board.Read_comment_not_found _)
                     ; _
                     } as unavailable)) ->
               log_and_count_unavailable ~context:"signal replay" unavailable;
               collect acc rest
             | Error (Delivery_failed _ as error) -> Error error
             | Ok None -> collect acc rest
             | Ok (Some event) -> collect (event :: acc) rest)
        in
        collect [] signals
    in
    let rec consume_posts last_cursor acc = function
      | [] -> List.rev acc, last_cursor
      | (p : Board.post) :: rest ->
        let next_cursor = board_cursor_token_of_post p in
        match events_of_post p with
        | Ok events ->
          consume_posts (Some next_cursor) (List.rev_append events acc) rest
        | Error (Delivery_failed detail) ->
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string ObservationQueryFailures)
            ~labels:[ "operation", Runtime_observation_query_operation.(to_label Board_events) ] ();
          Log.Keeper.warn "board catchup retained cursor: keeper=%s post=%s delivery=%s"
            meta.name (Board.Post_id.to_string p.id) detail;
          List.rev acc, last_cursor
        | Error (Source_unavailable ({ error = Board.Read_source_unavailable _; _ } as unavailable)) ->
          log_and_count_unavailable ~context:"source retained" unavailable;
          List.rev acc, last_cursor
        | Error
            (Source_unavailable
               ({ error =
                    (Board.Read_invalid_id _
                    | Board.Read_post_not_found _
                    | Board.Read_comment_not_found _)
                ; _
                } as unavailable)) ->
          log_and_count_unavailable ~context:"signal replay" unavailable;
          consume_posts (Some next_cursor) acc rest
    in
    let final_events, last_cursor = consume_posts None [] posts in
    if advance_cursor
    then (
      match base_cursor, last_cursor with
      | None, _ -> ()
      | Some base_cursor, Some (ts, post_id)
        when compare_board_cursor_token
               (ts, post_id)
               (fst base_cursor, Option.value ~default:"" (snd base_cursor))
             > 0 ->
        Keeper_registry.advance_board_cursor
          ~base_path
          meta.name
          ~passed:(fun token -> compare_board_cursor_token token (ts, post_id) <= 0)
          ts
          post_id
      | Some base_cursor, Some (ts, post_id) ->
        Log.Keeper.debug
          "board cursor not advanced for %s: new=(%f, %s) not greater than base=(%f, %s)"
          meta.name
          ts
          post_id
          (fst base_cursor)
          (Option.value ~default:"" (snd base_cursor))
      | Some _, None ->
        if final_events <> []
        then (
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string ObservationQueryFailures)
            ~labels:[ ("operation", Runtime_observation_query_operation.(to_label Cursor_stale)) ]
            ();
          Log.Keeper.warn
            "board cursor not updated for %s despite %d events processed"
            meta.name
            (List.length final_events))
    );
    final_events, new_count, !mention_count
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | Keeper_board_attention_candidate.Candidate_unavailable detail as exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ObservationQueryFailures)
      ~labels:
        [ ( "operation"
          , Runtime_observation_query_operation.(to_label Board_events) )
        ]
      ();
    Log.Keeper.warn
      "board event collection retained cursor: candidate storage unavailable: %s"
      detail;
    raise exn
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ObservationQueryFailures)
      ~labels:[ ("operation", Runtime_observation_query_operation.(to_label Board_events)) ]
      ();
    Log.Keeper.warn "board event collection failed: %s" (Printexc.to_string exn);
    raise exn
;;

let collect_board_events
      ~(base_path : string)
      ~(meta : keeper_meta)
  : pending_board_event list * int * int
  =
  collect_board_events_with_cursor_policy
    ~advance_cursor:true
    ~base_path
    ~meta
;;

let collect_board_events_without_advancing_cursor
      ~(base_path : string)
      ~(meta : keeper_meta)
  : pending_board_event list * int * int
  =
  collect_board_events_with_cursor_policy
    ~advance_cursor:false
    ~base_path
    ~meta
;;

let observe
      ~(pending_board_events : pending_board_event list option)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
  : world_observation
  =
  let pending_messages, fleet_messages =
    collect_message_scope_and_fleet
      ~config
      ~meta
      ~fleet_limit:(Keeper_config.keeper_fleet_messages_max ())
  in
  (* Goals are shared intent: the store is the only record of which ones are
     still open. One read gives the observation's [active_goals] and the Goal
     links of its claimable Task rows, so the two cannot describe different
     Goal store states. *)
  let active_goals = Inputs.in_progress_goal_ids ~config in
  let backlog_snapshot = read_backlog_snapshot ~config ~meta ~active_goals in
  let unclaimed_task_count = backlog_snapshot.unclaimed_count in
  let claimable_tasks = backlog_snapshot.claimable_tasks in
  let failed_task_count = backlog_snapshot.failed_count in
  let backlog_revision = backlog_snapshot.revision in
  let running_keeper_fiber_count = count_running_keeper_fibers ~config in
  let idle_seconds = compute_idle_seconds ~meta in
  let scheduled_automation =
    read_scheduled_automation_observation
      ~keeper_name:(Some meta.name)
      ~config
      ~now:(Time_compat.now ())
  in
  let approval_authority = read_approval_authority_observation ~config ~meta in
  let pending_board_events =
    match pending_board_events with
    | Some events -> events
    | None ->
      let events, _board_new_count, _board_mention_count =
        collect_board_events ~base_path:config.base_path ~meta
      in
      events
  in
  let surface_presence =
    Gate_surface.connected_surfaces_for_keeper ~keeper_name:meta.name
  in
  { pending_messages
  ; pending_board_events
  ; idle_seconds
  ; active_goals
  ; unclaimed_task_count
  ; claimable_tasks
  ; failed_task_count
  ; scheduled_automation
  ; approval_authority
  ; backlog_revision
  ; running_keeper_fiber_count
  ; connected_surfaces = surface_presence.surfaces
  ; connected_surface_failures = surface_presence.failures
  ; own_recent_board_posts = collect_own_recent_board_posts ~meta
  ; fleet_messages
  ; own_recent_actions =
      Keeper_own_recent_actions.collect
        ~keeper_name:meta.name
        ~max_turns:(Keeper_config.keeper_own_recent_turns_max ())
  }
;;

let observe_direct_keeper_msg ~(config : Workspace.config) ~(meta : keeper_meta)
      ~(active_goals : (string list, Goal_store.unavailable) result)
  : world_observation
  =
  let backlog_snapshot = read_backlog_snapshot ~config ~meta ~active_goals in
  let unclaimed_task_count = backlog_snapshot.unclaimed_count in
  let claimable_tasks = backlog_snapshot.claimable_tasks in
  let failed_task_count = backlog_snapshot.failed_count in
  let backlog_revision = backlog_snapshot.revision in
  let scheduled_automation =
    read_scheduled_automation_observation
      ~keeper_name:(Some meta.name)
      ~config
      ~now:(Time_compat.now ())
  in
  let approval_authority = read_approval_authority_observation ~config ~meta in
  let surface_presence =
    Gate_surface.connected_surfaces_for_keeper ~keeper_name:meta.name
  in
  { pending_messages = []
  ; pending_board_events = []
  ; idle_seconds = compute_idle_seconds ~meta
  ; active_goals
  ; unclaimed_task_count
  ; claimable_tasks
  ; failed_task_count
  ; scheduled_automation
  ; approval_authority
  ; backlog_revision
  ; running_keeper_fiber_count = count_running_keeper_fibers ~config
  ; connected_surfaces = surface_presence.surfaces
  ; connected_surface_failures = surface_presence.failures
  ; own_recent_board_posts = collect_own_recent_board_posts ~meta
    (* No fleet layer here. This path answers a direct keeper message and
       empties the reactive lanes because the triggering message is the point,
       and collecting fleet rows would mean a full transcript read
       ([Keeper_chat_store.load_all], 1.8 MB in production) on a path that
       performs no transcript I/O at all. The keeper sees fleet context on its
       next [observe] turn, where the same load already happens. *)
  ; fleet_messages = []
  ; own_recent_actions = Ok []
  }
;;

(* Backlog facts are raw wake observations. Whether and how to act is a model
   decision after wake; local tool-name or mutation semantics must not suppress
   a signal before the Keeper can observe it. *)
let claimable_drives_wake claimable_task_count = claimable_task_count > 0
let failed_drives_wake failed_task_count = failed_task_count > 0

let has_pending_board_activity (observation : world_observation) =
  List.exists is_board_activity_event observation.pending_board_events

let has_pending_completion_authority_rejection
      (observation : world_observation)
  =
  List.exists
    is_completion_authority_rejection_event
    observation.pending_board_events
;;

let has_pending_task_cancellation (observation : world_observation) =
  List.exists is_task_cancellation_event observation.pending_board_events
;;

type cycle_wake =
  | Periodic_tick
  | Attention_wake
  | Deferred_runtime_lane of { periodic_due : bool }

let cycle_source = function
  | Periodic_tick -> Keeper_cycle_laws.Periodic
  | Attention_wake -> Keeper_cycle_laws.Attention
  | Deferred_runtime_lane { periodic_due } -> Keeper_cycle_laws.Deferred periodic_due
;;

let keeper_cycle_decision
      ?(wake = Periodic_tick)
      ?(event_queue_triggers = [])
      ~(meta : keeper_meta)
      (observation : world_observation)
  =
  let module Cycle = Keeper_cycle_laws in
  (* Lifecycle policy is resolved once at the environment boundary. Spontaneous
     work uses the global autonomy setting and the Keeper activation mode;
     an explicit due schedule supplies its own execution authority below. *)
  let reactive_gate_enabled =
    Keeper_lifecycle_gate_env.enabled Keeper_lifecycle_gate.Reactive meta
  in
  let proactive_gate_enabled =
    Keeper_lifecycle_gate_env.enabled Keeper_lifecycle_gate.Proactive meta
  in
  let source = cycle_source wake in
  (* A queue schedule can outlive the scheduler's due count. The extracted
     partition keeps the other triggers in input order and carries one
     due flag into the same decision as the store observation. *)
  let queued_schedule, event_queue_reactive_triggers =
    List.map turn_reason_of_event_queue_trigger event_queue_triggers
    |> Cycle.separate (function
      | Scheduled_automation_due -> true
      | Mention_pending
      | Board_event_pending
      | Scope_message_pending
      | Bootstrap_stimulus_pending
      | Tool_result_ready_pending
      | Connector_attention_pending
      | Ask_answered_pending
      | Hitl_resolved_pending
      | Completion_authority_rejection_pending
      | Task_outcome_pending
      | Task_cancellation_pending
      | Workspace_message_pending
      | Work_event_pending
      | Deferred_runtime_lane_pending
      | Scheduled_autonomous_turn
      | Task_backlog _
      | Never_started -> false)
  in
  let approval_wakes, approval_carried =
    List.fold_left (fun (wakes, carried) (event : pending_board_event) ->
      match event.event_kind with
      | Task_outcome outcome ->
        (* Admission follows the policy table even if a verdict is reclassified. *)
        (match Keeper_stimulus_wake_policy.task_verdict_wake_policy
                 ~input_kind:Keeper_stimulus_wake_policy.Task_outcome_approved outcome.to_authority with
         | Keeper_stimulus_wake_policy.Carry -> wakes, true
         | Keeper_stimulus_wake_policy.Now | Keeper_stimulus_wake_policy.At_tick -> true, carried)
      | Board_post_created _ | Board_post_updated _ | Board_comment_added _
      | Board_reaction_changed _ | Board_vote_cast _ | Fusion_completed
      | Delegate_completed _ | Ask_answered_row _ | Composition_completed
      | Owned_job_completed _ | Fork_completed _ | Schedule_due _ | External_attention _
      | Completion_authority_rejected _ | Task_cancelled _ | Work_event _ -> wakes, carried)
      (false, false) observation.pending_board_events
  in
  (* A patchbay cable chose its event's wake. [now] and [at_tick] rows are
     reactive input. A [carry] row opens no turn of its own: like a carried
     approval it is served at a due periodic boundary, and any turn that runs
     for another reason shows it. *)
  let work_event_wakes, work_event_carried =
    List.fold_left (fun (wakes, carried) (event : pending_board_event) ->
      match event.event_kind with
      | Work_event { wake = Keeper_stimulus_wake_policy.Carry; _ } -> wakes, true
      | Work_event
          { wake = Keeper_stimulus_wake_policy.Now | Keeper_stimulus_wake_policy.At_tick; _ } ->
        true, carried
      | Board_post_created _ | Board_post_updated _ | Board_comment_added _
      | Board_reaction_changed _ | Board_vote_cast _ | Fusion_completed
      | Delegate_completed _ | Ask_answered_row _ | Composition_completed
      | Owned_job_completed _ | Fork_completed _ | Schedule_due _ | External_attention _
      | Completion_authority_rejected _ | Task_outcome _ | Task_cancelled _ -> wakes, carried)
      (false, false) observation.pending_board_events
  in
  (* The law sees one carried input; the reasons name what was carried. On a
     reaction the trigger list already names a waking work event, and one
     turn names it once. *)
  let carried_reasons ~reacting =
    (if approval_carried then [ Task_outcome_pending ] else [])
    @ (if work_event_carried && not (reacting && work_event_wakes)
       then [ Work_event_pending ]
       else [])
  in
  let add_observed_reason ~pending reason triggers =
    if pending && not (List.mem reason triggers) then triggers @ [ reason ] else triggers
  in
  (* A message and a due schedule are read from their own stores, whatever the
     batch holds. Neither opens a turn on a person's Runtime
     ([Keeper_person_wake]). A cycle a message decided would be refused, and it
     would take the place of the Keeper's own turn at every boundary; one a due
     schedule decided is named for the Keeper's own cadence and would be
     admitted. A turn that runs for another reason still shows them. *)
  let stores_open_a_turn = not (Keeper_person_wake.owned_by_a_person ~keeper_name:meta.name) in
  let message_opens_a_turn kind =
    stores_open_a_turn && Message_scope.has_kind kind observation.pending_messages
  in
  let reactive_triggers =
    [ (if message_opens_a_turn Message_scope.Mention then Some Mention_pending else None)
    ; (if has_pending_board_activity observation then Some Board_event_pending else None)
    ; (if message_opens_a_turn Message_scope.Scope then Some Scope_message_pending else None)
    ]
    |> List.filter_map Fun.id
    |> (fun triggers -> triggers @ event_queue_reactive_triggers)
    |> add_observed_reason
         ~pending:(has_pending_completion_authority_rejection observation)
         Completion_authority_rejection_pending
    |> add_observed_reason ~pending:approval_wakes Task_outcome_pending
    |> add_observed_reason ~pending:(has_pending_task_cancellation observation) Task_cancellation_pending
    |> add_observed_reason ~pending:work_event_wakes Work_event_pending
  in
  let inputs : Cycle.inputs =
    { source; paused = meta.paused
    ; reactive_enabled = reactive_gate_enabled
    ; proactive_enabled = proactive_gate_enabled
    ; queued_schedule
    ; observed_schedule =
        stores_open_a_turn && observation.scheduled_automation.due_ready_count > 0
    ; carried = approval_carried || work_event_carried
    }
  in
  let reasons_of_duty ~reacting = function
    | Cycle.Serve_schedule -> [ Scheduled_automation_due ]
    | Serve_carried -> carried_reasons ~reacting
    | Resume_lane -> [ Deferred_runtime_lane_pending ]
    | Inspect_backlog ->
        let unclaimed = claimable_task_count observation in
        let failed = observation.failed_task_count in
        if claimable_drives_wake unclaimed || failed_drives_wake failed
        then [ Task_backlog { unclaimed; failed } ]
        else []
  in
  let since_last () =
    if meta.runtime.proactive_rt.last_ts <= 0.0
    then max_int
    else int_of_float (max 0.0 (Time_compat.now () -. meta.runtime.proactive_rt.last_ts))
  in
  let skip channel since_last_scheduled_autonomous reason =
    { should_run = false; channel; verdict = Skip { reasons = reason, [] }
    ; since_last_scheduled_autonomous }
  in
  let run channel since_last_scheduled_autonomous first rest =
    { should_run = true; channel; verdict = Run { reasons = first, rest }
    ; since_last_scheduled_autonomous }
  in
  match Cycle.decide inputs reactive_triggers with
  | Paused pending ->
      skip (if pending then Reactive else Scheduled_autonomous) None Keeper_paused
  | React (first, rest, duties) ->
      run Reactive None first (rest @ List.concat_map (reasons_of_duty ~reacting:true) duties)
  | Autonomous (resuming, duties) ->
      let age = since_last () in
      let rest = List.concat_map (reasons_of_duty ~reacting:false) duties in
      let rest = if age = max_int then Never_started :: rest else rest in
      let first, rest =
        if resuming then Deferred_runtime_lane_pending, Scheduled_autonomous_turn :: rest
        else Scheduled_autonomous_turn, rest in
      run Scheduled_autonomous (Some age) first rest
  | Skip why ->
      let age = Some (since_last ()) in
      (match why with
       | Reactions_disabled -> skip Reactive age Reactive_disabled
       | Autonomy_disabled -> skip Scheduled_autonomous age Scheduled_autonomous_disabled
       | No_boundary -> skip Scheduled_autonomous age No_periodic_or_scheduled_stimulus)
;;
