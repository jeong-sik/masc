open Operator_pending_confirm
open Result.Syntax

include Operator_digest_types

(* Used for workspace-level attention health *)
(* Read off the severities, not off the length. The old shape asked only
   whether any row was [Sev_bad] and called every other non-empty list "warn",
   which had two consequences: a [Sev_critical] row reported as amber, and a
   purely informational row -- a Keeper holding messages it has not answered
   yet -- turned the whole workspace amber. On the live runtime the second one
   held health at "warning" for eleven days over three Discord asides. *)
let health_from_attention_items (items : attention_item list) =
  let has severity =
    List.exists (fun (item : attention_item) -> item.severity = severity) items
  in
  if has Sev_critical || has Sev_bad then "bad"
  else if has Sev_warn then "warn"
  else "ok"

let workspace_attention_items (pending_confirms : pending_confirm list) =
  if pending_confirms = [] then []
  else
    [
      {
        kind = Pending_confirm_waiting;
        severity = Sev_warn;
        summary =
          Printf.sprintf "%d pending confirmation(s) are waiting for operator input"
            (List.length pending_confirms);
        target_type = Operator_action_constants.Workspace;
        target_id = None;
        actor = None;
        evidence = `Assoc [ ("count", `Int (List.length pending_confirms)) ];
      };
    ]

(* [Paused_on_blocker] and [Paused] share the wire reason, so both are
   [keeper_paused]; the row's [next_human_action] tells them apart. *)
let keeper_attention_kind reason = Keeper_reason reason

(* Which Keeper and why. Every item in this projection needs operator
   attention, and every surface that draws one titles its list for that, so
   the row carries only what differs between rows: the Keeper's name, the
   attention reason after a colon, and the runtime blocker summary in
   parentheses when there is one.

   The parenthetical is this row's own preview, not the blocker summary the
   source now carries whole: a digest row is one line among many, while the
   full cause -- which the failure path can write as a few hundred bytes of
   JSON -- stays one evidence field below ([evidence.runtime_blocker]). The
   edge that needs brevity cuts here; no other reader of the summary loses
   the rest. *)
let keeper_attention_summary ~name ~reason ~runtime_blocker_summary =
  let reason = Keeper_attention_reason.to_wire reason in
  match runtime_blocker_summary with
  | Some summary ->
    Printf.sprintf "%s: %s (%s)" name reason
      (Keeper_types_profile.short_preview ~max_len:160 summary)
  | None -> Printf.sprintf "%s: %s" name reason

(* What the digest could not read, by name. Shared logs record only a stable
   failure classification so a decoder or queue error never copies a Keeper's
   raw file or queue text into the shared dashboard log; original details stay
   on the authorized diagnostic paths. *)
type read_failure_class =
  | Event_queue_read_error of Keeper_event_queue_persistence.snapshot_read_error_kind
  | Approval_queue_storage_error
  | Approval_queue_entry_storage_error
  | Turn_trace_changed
  | Turn_store_unreadable of Keeper_runtime_trust_turn.issue
  | Turn_read_partial
  | Roster_read_failed
  | Meta_not_current
  | Meta_read_failed

let read_failure_class_to_string = function
  | Event_queue_read_error kind ->
    "event_queue_"
    ^ Keeper_event_queue_persistence.snapshot_read_error_kind_to_string kind
  | Approval_queue_storage_error -> "approval_queue_storage_error"
  | Approval_queue_entry_storage_error -> "approval_queue_entry_storage_error"
  | Turn_trace_changed -> "trace_changed"
  | Turn_store_unreadable issue -> Keeper_runtime_trust_turn.issue_to_wire issue
  | Turn_read_partial -> "turn_read_partial"
  | Roster_read_failed -> "roster_read_failed"
  | Meta_not_current -> "meta_not_current"
  | Meta_read_failed -> "meta_read_failed"

let unread what = function
  | [] -> []
  | classes ->
    let labels =
      classes
      |> List.map read_failure_class_to_string
      |> List.sort_uniq String.compare
    in
    Log.Dashboard.warn "operator digest: %s did not read (%s, count=%d)" what
      (String.concat ", " labels) (List.length classes);
    [ what ]

(* Waiting connector messages are read off the event queue, not off the
   attention log. The queue is what makes a Keeper judge a message: a turn
   consumes the stimulus and settles it, and nothing else does. The attention
   log records that the message arrived, which is a different fact -- and when
   the queue dropped its pending stimuli on a snapshot it could not decode,
   the two disagreed for eleven days while this row insisted the work was
   still coming.

   One row per Keeper rather than one per message. The operator decision here
   is whether a Keeper is falling behind, not what any single message said;
   the message itself is in that Keeper's chat, with its author and surface. *)
let connector_attention_pending_selections ~base_path ~keeper_name =
  let snapshot =
    Keeper_event_queue_persistence.load_selections_with_errors ~base_path
      ~keeper_name
  in
  let read_errors =
    List.map
      (fun (error : Keeper_event_queue_persistence.snapshot_read_error) ->
         Event_queue_read_error error.kind)
      snapshot.read_errors
    |> unread (Printf.sprintf "Keeper %s event queue" keeper_name) in
  let selections = snapshot.Keeper_event_queue_persistence.pending
  |> List.filter (fun (selection : Keeper_event_queue_state.pending_selection) ->
    match selection.Keeper_event_queue_state.source.payload with
    | Keeper_event_queue.Connector_attention _ -> true
    | Keeper_event_queue.Bootstrap | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
    | Keeper_event_queue.Board_attention _
    | Keeper_event_queue.Schedule_due _ | Keeper_event_queue.Hitl_resolved _
    | Keeper_event_queue.Ask_answered _ | Keeper_event_queue.Completion_authority_rejected _
    | Keeper_event_queue.Task_cancelled _ | Keeper_event_queue.Workspace_message _
    | Keeper_event_queue.Delegate_completed _ | Keeper_event_queue.Composition_completed _ | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
    | Keeper_event_queue.Fork_completed _
    | Keeper_event_queue.Task_outcome _ | Keeper_event_queue.Patchbay_event _ -> false) in
  selections, read_errors

let connector_attention_evidence ~keeper_name selections =
  let event_ids =
    selections
    |> List.filter_map
         (fun (selection : Keeper_event_queue_state.pending_selection) ->
            match selection.Keeper_event_queue_state.source.payload with
            | Keeper_event_queue.Connector_attention { event_id; _ } ->
              Some (`String event_id)
            | Keeper_event_queue.Bootstrap | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
            | Keeper_event_queue.Board_attention _
            | Keeper_event_queue.Schedule_due _ | Keeper_event_queue.Hitl_resolved _
            | Keeper_event_queue.Ask_answered _ | Keeper_event_queue.Completion_authority_rejected _
            | Keeper_event_queue.Task_cancelled _ | Keeper_event_queue.Workspace_message _
            | Keeper_event_queue.Delegate_completed _ | Keeper_event_queue.Composition_completed _ | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
            | Keeper_event_queue.Fork_completed _
            | Keeper_event_queue.Task_outcome _ | Keeper_event_queue.Patchbay_event _ -> None)
  in
  let oldest =
    List.fold_left
      (fun oldest (selection : Keeper_event_queue_state.pending_selection) ->
         Float.min oldest selection.Keeper_event_queue_state.source.arrived_at)
      Float.max_float selections
  in
  `Assoc
    [ ("source", `String "keeper_event_queue");
      ("keeper_name", `String keeper_name);
      ("pending_count", `Int (List.length selections));
      ("oldest_arrived_at", `Float oldest);
      ("event_ids", `List event_ids)
    ]

let connector_attention_projection ~base_path ~keeper_name =
  let selections, read_errors = connector_attention_pending_selections ~base_path ~keeper_name in
  let attention = match selections with
  | [] -> None
  | _ :: _ as selections ->
    let count = List.length selections in
    Some
      { kind = Keeper_connector_attention_pending;
        (* Not a warning. A Keeper holding messages it has not answered yet is
           the runtime working, and a health reading that turns amber on it
           spends the operator's attention on nothing. It earns a row so the
           queue is visible; it does not earn an alarm. *)
        severity = Sev_info;
        summary =
          (if count = 1 then
             Printf.sprintf "%s has 1 external message waiting" keeper_name
           else
             Printf.sprintf "%s has %d external messages waiting" keeper_name
               count);
        target_type = Operator_action_constants.Keeper;
        target_id = Some keeper_name;
        actor = Some keeper_name;
        evidence = connector_attention_evidence ~keeper_name selections
      } in
  attention, read_errors

(* The workspace has one approval queue. It is read once for all Keepers, so
   they are counted at one moment, and a queue that does not read is one unread
   thing however many Keepers there are. *)
let approval_queue_attention ~base_path =
  match
    Keeper_approval_queue.list_pending_entries_with_read_errors_for_workspace ~base_path
  with
  | Error error ->
    ( (fun ~keeper_name:_ -> Keeper_status_bridge.Approval_queue_unavailable error)
    , unread "approval queue" [ Approval_queue_storage_error ] )
  | Ok (entries, entry_errors) ->
    let waiting ~keeper_name =
      List.filter
        (fun (entry : Keeper_approval_queue_rules_types.pending_approval) ->
           String.equal entry.keeper_name keeper_name)
        entries
      |> List.length
    in
    let entry_classes =
      List.map
        (fun (_ : Keeper_approval_queue_result.storage_error) ->
           Approval_queue_entry_storage_error)
        entry_errors
    in
    ( (fun ~keeper_name -> Keeper_status_bridge.Approval_queue_ready (waiting ~keeper_name))
    , unread "part of the approval queue" entry_classes )

let keeper_attention ~words ~approval_queue config (meta : Keeper_meta_contract.keeper_meta) =
  let approval_queue = approval_queue ~keeper_name:meta.name in
  let reading = Keeper_status_bridge.observe_runtime config meta in
  (* The approval queue is named once for the workspace, so a Keeper names
     only its own reading here. *)
  let read_errors =
    match Keeper_status_bridge.read_completeness reading with
    | Dashboard_projection_read.Complete -> []
    | Partial _ ->
      let failure_class =
        if Keeper_status_bridge.trace_changed reading then Turn_trace_changed
        else
          match reading.turn.issue with
          | Some issue -> Turn_store_unreadable issue
          | None -> Turn_read_partial
      in
      unread (Printf.sprintf "Keeper %s latest turn" meta.name) [ failure_class ]
  in
  let attention, (_ : Dashboard_projection_read.completeness) =
    Keeper_status_bridge.attention_of_reading meta reading approval_queue
  in
  (* Cut here, once: the row's preview and its evidence are both made from this
     blocker. *)
  let runtime_blocker =
    Option.map
      (fun (observation : Keeper_status_bridge.runtime_blocker_observation) ->
         if words then observation.surface
         else Keeper_status_bridge.runtime_blocker_without_words observation.surface)
      reading.blocker
  in
  match attention with
  | None -> None, read_errors
  | Some reason ->
    let blocker_fields =
      Keeper_status_bridge.runtime_blocker_fields_json_of_surface ~words runtime_blocker
    in
    let runtime_blocker_summary =
      Option.map
        (fun (blocker : Keeper_status_bridge.runtime_blocker_surface) ->
           String.trim (Lazy.force blocker.summary))
        runtime_blocker
    in
    (* A runtime blocker is the bad case. The reason "runtime_blocked" comes
       only with one, so the blocker alone decides. *)
    let severity = if Option.is_some runtime_blocker then Sev_bad else Sev_warn in
    let evidence =
      `Assoc
        [
          ("source", `String "keeper_status_bridge");
          ("keeper_name", `String meta.name);
          ("paused", `Bool meta.paused);
          ( "attention",
            `Assoc
              (Keeper_status_bridge.attention_fields_json_of meta approval_queue attention)
          );
          ("runtime_blocker", `Assoc blocker_fields);
        ]
    in
    let item =
      {
        kind = keeper_attention_kind reason;
        severity;
        summary =
          keeper_attention_summary ~name:meta.name ~reason
            ~runtime_blocker_summary;
        target_type = Operator_action_constants.Keeper;
        target_id = Some meta.name;
        actor = Some meta.name;
        evidence;
      }
    in
    Some item, read_errors

(* The attention rows of every Keeper, and what could not be read for them. A
   Keeper that is only missing here would read as a Keeper with nothing
   waiting, so the digest answers [read_errors] beside the rows. That a Keeper
   needs attention is for every reader; what its fault says is for who may read
   the Keeper. *)
let keeper_attention_items ~caller config =
  let keeper_names, listing_errors =
    match Keeper_meta_store.keeper_names_result config with
    | Ok names -> names, []
    | Error _ -> [], unread "Keeper roster" [ Roster_read_failed ]
  in
  let approval_queue, approval_errors =
    approval_queue_attention ~base_path:config.Workspace.base_path
  in
  let status_attention name =
    match Keeper_meta_store.read_meta_presence config name with
    | Ok (Meta_present meta) ->
      let words =
        Keeper_access.check_in_process ~caller
          ~scope:Keeper_access_scope.Private_read ~keeper:meta.name
      in
      keeper_attention ~words ~approval_queue config meta
    | Ok Meta_absent -> None, []
    | Ok (Meta_not_current _) ->
      None, unread (Printf.sprintf "Keeper %s metadata" name) [ Meta_not_current ]
    | Error _ ->
      None, unread (Printf.sprintf "Keeper %s metadata" name) [ Meta_read_failed ]
  in
  let connector_attention keeper_name =
    connector_attention_projection ~base_path:config.base_path ~keeper_name
  in
  let items, read_errors =
    List.split
      (List.map status_attention keeper_names @ List.map connector_attention keeper_names)
  in
  ( List.filter_map Fun.id items
  , listing_errors @ approval_errors @ List.concat read_errors )

let workspace_state_json config =
  if not (Workspace.is_initialized config) then
    `Assoc
      [
        ("project", `String (Filename.basename config.base_path));
      ]
  else
    let state = Workspace.read_state config in
    `Assoc
      [
        ("project", `String state.project);
      ]

let compute_digest ~actor ~target_type ~caller (config : Workspace.config) =
  if not (Workspace.is_initialized config) then
    Ok
      (`Assoc
        [
          ("trace_id", `String (trace_id "opsd"));
          ( "target_type"
          , `String Operator_action_constants.workspace_target_type );
          ("target_id", `Null);
          ("health", `String "ok");
          ("attention_items", `List []);
          ("attention_summary", summary_of_attention_items []);
          ("read_errors", `List []);
          ("pending_confirm_summary", pending_confirm_summary_json_of_scope (pending_confirm_scope_of_entries ?actor []));
        ])
  else
    let* target_type = normalize_digest_target_type target_type in
    let workspace_state_json = workspace_state_json config in
    match Operator_action_constants.target_type_of_string target_type with
    | Some Operator_action_constants.Workspace ->
        let confirm_scope = pending_confirm_scope ?actor ~caller config in
        let keeper_attention, read_errors = keeper_attention_items ~caller config in
        let attention_items =
          workspace_attention_items confirm_scope.all_entries
          @ keeper_attention
          |> List.sort compare_attention
        in
        Ok
          (`Assoc
            [
              ("trace_id", `String (trace_id "opsd"));
              ( "target_type"
              , `String Operator_action_constants.workspace_target_type );
              ("target_id", `Null);
              ("health", `String (health_from_attention_items attention_items));
              ("attention_items", `List (List.map attention_item_to_yojson attention_items));
              ("attention_summary", summary_of_attention_items attention_items);
              ("read_errors", `List (List.map (fun what -> `String what) read_errors));
              ("pending_confirm_summary", pending_confirm_summary_json_of_scope confirm_scope);
              ("workspace", workspace_state_json);
            ])
    | Some Operator_action_constants.Keeper
    | Some Operator_action_constants.Goal
    | None -> Error "unsupported target_type"

let digest_json ?actor ?target_type ~caller config =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       compute_digest ~actor ~target_type ~caller config))
