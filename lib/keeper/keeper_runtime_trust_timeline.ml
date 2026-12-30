let json_member key json =
  match Json_util.assoc_member_opt key json with
  | Some v -> v
  | None -> `Null
let json_int_opt_member key json = Json_util.get_int json key
let json_float_opt_member key json = Json_util.get_float json key
let json_string_opt_member key json = Json_util.get_string_nonempty json key

let json_string_opt_value = function
  | `String value when String.trim value <> "" -> Some value
  | _ -> None

let json_bool_opt_member key json = Json_util.get_bool json key

let json_string_list_member = Json_util.json_string_list_member

let goal_ids_of_json json =
  match json_string_list_member "goal_ids" json with
  | [] -> (
      match json_string_opt_member "goal_id" json with
      | Some goal_id -> [ goal_id ]
      | None -> [])
  | goal_ids -> goal_ids

let keeper_turn_id_of_json json =
  match json_int_opt_member "keeper_turn_id" json with
  | Some _ as value -> value
  | None -> (
      match json_int_opt_member "turn_id" json with
      | Some _ as value -> value
      | None -> json_int_opt_member "turn" json)

let timeline_event_json ?trace_id ?keeper_turn_id ?task_id ?(goal_ids = [])
    ?next_human_action ?observed_at_unix ?(observation_only = false)
    ~ts_unix ~kind ~title ~summary ~severity () =
  let observed_at_unix = Option.value ~default:ts_unix observed_at_unix in
  `Assoc
    [
      ("kind", `String kind);
      ("ts", `String (Masc_domain.iso8601_of_unix_seconds ts_unix));
      ("ts_unix", `Float ts_unix);
      ("observed_at", `String (Masc_domain.iso8601_of_unix_seconds observed_at_unix));
      ("observed_at_unix", `Float observed_at_unix);
      ("observation_only", `Bool observation_only);
      ("trace_id", Json_encode.string_opt trace_id);
      ("keeper_turn_id", Json_encode.int_opt keeper_turn_id);
      ("task_id", Json_encode.string_opt task_id);
      ("goal_ids", `List (List.map (fun goal_id -> `String goal_id) goal_ids));
      ("title", `String title);
      ("summary", `String summary);
      ("severity", `String severity);
      ("next_human_action", Json_encode.string_opt next_human_action);
    ]

let severity_of_outcome = function
  | Keeper_decision_outcome.Success | Checkpoint | Input_required -> "ok"
  | Failed -> "bad"
  | Rested -> "warn"
;;

(* The compact event also reaches readers without access to the Keeper's
   words. In particular, a background request's address stays in the ledger. *)
let command_summary : Keeper_command_result.t -> string = function
  | Process status -> "process " ^ Process_exit_text.of_status status
  | Timed_out (Default seconds | Named_by_caller seconds) ->
    Printf.sprintf "timed out (limit %gs)" seconds
  | Started _ -> "started in the background"
  | Effect_unknown -> "command effect unknown"
  | Unknown -> "command outcome unknown"
;;

let completed_command row command =
  let summary = command_summary command in
  let settlement = Keeper_tool_settlement.of_command command in
  let wire =
    Keeper_row_facts.unique_string "wire_outcome" row
    |> Option.map Tool_result.tool_call_outcome_of_string
  in
  match wire with
  | Some (Ok Tool_result.Error) -> summary ^ " · reply failed", "bad"
  | Some (Ok Tool_result.Ok) ->
    summary, (match settlement with Succeeded -> "ok" | Failed -> "bad" | Unsettled -> "warn")
  | Some (Ok Tool_result.Unknown | Error _) | None ->
    summary ^ " · reply unconfirmed",
    (match settlement with Failed -> "bad" | Succeeded | Unsettled -> "warn")
;;

let tool_call_report ~tool row =
  let command () = Keeper_command_result.of_evidence ~tool (Some row) in
  match Tool_result.recorded_call_outcome row with
  | Recorded_succeeded ->
    (match command () with
     | None -> "succeeded", "ok"
     | Some result -> completed_command row result)
  | Recorded_failed ->
    (match command () with
     | None | Some Unknown -> "failed", "bad"
     | Some ((Process _ | Timed_out _ | Started _ | Effect_unknown) as result) ->
       "call failed · " ^ command_summary result, "bad")
  | Recorded_deferred -> "deferred", "warn"
  | Recorded_unsettled -> "outcome unknown", "warn"
  | Recorded_malformed -> "outcome unreadable", "warn"
;;

(* Severities follow how the writer already treats each event: [Log.Keeper.error]
   at the site becomes "bad", [Log.Keeper.warn] becomes "warn", and the paths
   that log nothing because they are the success path become "ok". *)
let severity_of_approval_event (event : Keeper_approval.Audit.event)
    decision_kind =
  match event with
  | Gate_allowed | Grant_consumed | Grant_closed_unused | Rule_created
  | Rule_renewed | Rule_deleted | Auto_judge_operator_retry_started | Summary_updated ->
      "ok"
  | Pending | Gate_exact_rule_expired | Gate_grant_unavailable
  | Auto_judge_block_observation_superseded
  | Auto_judge_restart_worker_recovered | Auto_judge_restart_judgment_recovered
    ->
      "warn"
  | Gate_exact_rule_store_degraded -> "bad"
  | Resolved -> (
      (* The writer records the decision on its own axis; reading that is what
         the old substring scan for "reject" over the rendered decision text was
         approximating. An approval whose text merely mentioned the word came
         out as a rejection. *)
      match decision_kind with
      | Some Keeper_approval.Audit.Decision_reject -> "bad"
      | Some Keeper_approval.Audit.Decision_approve | None -> "ok")

type timeline_call =
  { event : Yojson.Safe.t
  ; trace : string option
  ; turn : int option
  ; at : float
  }

let tool_time = Keeper_row_facts.unique_time "ts"

let timeline_call json =
  match tool_time json, json_string_opt_member "tool" json with
  | Some ts_unix, Some tool_name ->
      let trace = Keeper_row_facts.trace_id json in
      let turn = Keeper_row_facts.turn_number "keeper_turn_id" json in
      let outcome_word, severity = tool_call_report ~tool:tool_name json in
      let duration_ms = json_float_opt_member "duration_ms" json in
      let summary =
        match duration_ms with
        | Some ms ->
            Printf.sprintf "%s %s in %.0fms" tool_name outcome_word ms
        | None -> Printf.sprintf "%s %s" tool_name outcome_word
      in
      let event =
        timeline_event_json
           ?trace_id:trace ?keeper_turn_id:turn
           ?task_id:(json_string_opt_member "task_id" json)
           ~goal_ids:(goal_ids_of_json json)
           ~ts_unix ~kind:"tool_call"
           ~title:(Printf.sprintf "Tool · %s" tool_name)
           ~summary ~severity ()
      in
      Ok { event; trace; turn; at = ts_unix }
  | None, _ -> Error "tool call has no displayable timestamp"
  | Some _, None -> Error "tool call has no name"
;;

(* A row with no readable time still happened. Date its event by this
   observation and say so in the summary, rather than leave it out. *)
let dated ~observed_at_unix ~summary = function
  | Some ts_unix -> ts_unix, false, summary
  | None -> observed_at_unix, true, summary ^ " · recorded time unreadable"
;;

let live_pending_approval_timeline_event ~observed_at_unix json =
  let tool_name =
    json_string_opt_member "tool_name" json |> Option.value ~default:"tool"
  in
  let approval_id =
    json_string_opt_member "id" json |> Option.value ~default:"unknown"
  in
  let ts_unix, _, summary =
    dated ~observed_at_unix
      ~summary:
        (Printf.sprintf
           "operator decision requested · id=%s · Keeper lane remains available"
           approval_id)
      (Keeper_row_facts.unique_time "requested_at" json)
  in
  timeline_event_json
    ?task_id:(json_string_opt_member "task_id" json)
    ~ts_unix ~kind:"approval_pending_live"
    ~title:(Printf.sprintf "Operator Decision Pending · %s" tool_name)
    ~summary
    ~severity:"warn"
    ~observation_only:true
    ~next_human_action:"resolve_approval"
    ()

let approval_event_timeline_event ~observed_at_unix json =
  match json_string_opt_member "event" json with
  | Some event ->
      let tool_name =
        json_string_opt_member "tool" json |> Option.value ~default:"tool"
      in
      let keeper_name = json_string_opt_member "keeper" json in
      let approval_summary text =
        match keeper_name with
        | Some keeper when String.trim keeper <> "" ->
            Printf.sprintf "%s · keeper=%s" text keeper
        | _ -> text
      in
      let decision_kind =
        Option.bind
          (json_string_opt_member "decision_kind" json)
          Keeper_approval.Audit.decision_kind_of_string
      in
      let approval_title = Printf.sprintf "Approval · %s" tool_name in
      let rule_title = Printf.sprintf "Approval Rule · %s" tool_name in
      let gate_title = Printf.sprintf "Approval Gate · %s" tool_name in
      let judge_title = Printf.sprintf "Approval Judge · %s" tool_name in
      let render (parsed : Keeper_approval.Audit.event) =
        match parsed with
        | Pending ->
            ( "approval_requested",
              approval_title,
              "approval requested and waiting for operator decision",
              Some "resolve_approval" )
        | Resolved ->
            (* A record with no decision is not one that was resolved as
               "resolved"; say which of the two the operator is looking at.
               The reason a person wrote with a rejection is in the record's
               [decision] and stays there: this event reaches readers who may
               not read the Keeper. *)
            let outcome =
              match decision_kind with
              | Some kind ->
                  Printf.sprintf "approval %s"
                    (Keeper_approval.Audit.decision_kind_to_string kind)
              | None -> "approval resolved with no recorded decision"
            in
            ("approval_resolved", approval_title, outcome, None)
        | Summary_updated ->
            ("approval_summary", approval_title, "approval summary updated", None)
        | Rule_created ->
            ( "approval_rule_created",
              rule_title,
              "persistent approval rule recorded",
              None )
        | Rule_renewed ->
            ( "approval_rule_renewed",
              rule_title,
              "persistent approval rule expiry updated",
              None )
        | Rule_deleted ->
            ( "approval_rule_deleted",
              rule_title,
              "persistent approval rule removed",
              None )
        | Gate_allowed ->
            ("approval_gate_allowed", gate_title, "gate allowed the call", None)
        | Grant_consumed ->
            ( "approval_grant_consumed",
              gate_title,
              "one-shot approval grant consumed",
              None )
        | Grant_closed_unused ->
            ( "approval_grant_closed_unused",
              gate_title,
              "approval ended without the call",
              None )
        | Gate_exact_rule_expired ->
            ( "approval_gate_rule_expired",
              gate_title,
              "exact Always Allowed rule had expired, so the call needs a \
               decision again",
              Some "resolve_approval" )
        | Gate_exact_rule_store_degraded ->
            ( "approval_gate_store_degraded",
              gate_title,
              "exact rule store is unreadable, so no rule can be honoured",
              Some "inspect_approval_store" )
        | Gate_grant_unavailable ->
            ( "approval_gate_grant_unavailable",
              gate_title,
              "approved grant could not be read back",
              Some "retry_or_rerun" )
        | Auto_judge_operator_retry_started ->
            ( "approval_judge_retry",
              judge_title,
              "operator restarted the auto judge",
              None )
        | Auto_judge_block_observation_superseded ->
            ( "approval_judge_observation_superseded",
              judge_title,
              "auto judge block observation was superseded by a later write",
              None )
        | Auto_judge_restart_worker_recovered ->
            ( "approval_judge_recovered",
              judge_title,
              "auto judge worker recovered durable work after a restart",
              None )
        | Auto_judge_restart_judgment_recovered ->
            ( "approval_judge_recovered",
              judge_title,
              "auto judge recovered a durable judgment after a restart",
              None )
      in
      let kind, title, summary, next_human_action, severity =
        match Keeper_approval.Audit.event_of_string event with
        | Some parsed ->
            let kind, title, summary, next_human_action = render parsed in
            ( kind,
              title,
              approval_summary summary,
              next_human_action,
              severity_of_approval_event parsed decision_kind )
        | None ->
            (* Written by a build that knew a spelling this one does not. Say so
               rather than dressing it as a warning about the tool. *)
            ( "approval_event_unrecognized",
              approval_title,
              approval_summary
                (Printf.sprintf "unrecognized approval audit event %S" event),
              None,
              "warn" )
      in
      let ts_unix, observation_only, summary =
        dated ~observed_at_unix ~summary (Keeper_row_facts.unique_time "ts" json)
      in
      Some
        (timeline_event_json
           ?keeper_turn_id:(keeper_turn_id_of_json json)
           ?task_id:(json_string_opt_member "task_id" json)
           ~goal_ids:(goal_ids_of_json json)
           ?next_human_action ~observation_only
           ~ts_unix ~kind ~title ~summary ~severity ())
  | None -> None

let decision_time json =
  match Keeper_row_facts.unique_time "ts_unix" json with
  | Some ts when ts > 0. -> Some ts
  | Some _ | None -> None
;;

let receipt_time json =
  match Keeper_row_facts.receipt_end json with
  | Some (ts, _) when ts > 0. -> Some ts
  | Some _ | None -> None
;;

let decision_timeline_event ?next_human_action ~observed_at_unix json =
  let field key = Keeper_row_facts.unique_member key json in
  (* A current turn writer emits these three fields. An auxiliary row or an
     unknown outcome cannot supply a new timeline event. *)
  match field "event", field "outcome", Keeper_row_facts.turn_number "turn_id" json with
  | Some (`String "turn"), Some (`String wire), Some keeper_turn_id ->
    Option.map (fun outcome ->
      let ts_unix, observation_only, summary =
        dated ~observed_at_unix
          ~summary:("turn outcome=" ^ Keeper_decision_outcome.to_string outcome)
          (decision_time json)
      in
      timeline_event_json ~ts_unix ~kind:"decision"
        ?trace_id:(Keeper_row_facts.trace_id json) ~keeper_turn_id
        ?next_human_action ~observation_only ~title:"Turn Outcome"
        ~summary ~severity:(severity_of_outcome outcome) ())
      (Keeper_decision_outcome.of_string wire)
  | _ -> None
;;

let transition_timeline_event ~observed_at_unix json =
  let prev_phase =
    json |> json_member "prev_phase"
    |> json_string_opt_value
  in
  let new_phase =
    json |> json_member "new_phase"
    |> json_string_opt_value
  in
  let selected_event =
    json |> json_member "selected_event"
  in
  let event_type =
    (match json_string_opt_member "event_type" json with
     | Some _ as value -> value
     | None -> json_string_opt_member "type" selected_event)
    |> Option.value ~default:"transition"
  in
  let prev_phase = Option.value ~default:"unknown" prev_phase in
  let new_phase = Option.value ~default:"unknown" new_phase in
  let transition_outcome =
    match
      Option.bind
        (json_string_opt_member "transition_outcome" json)
        Keeper_transition_audit.transition_outcome_of_string
    with
    | Some outcome ->
      Keeper_transition_audit.transition_outcome_to_string outcome
    | None -> "unknown"
  in
  let ts_unix, observation_only, summary =
    dated ~observed_at_unix
      ~summary:
        (Printf.sprintf
           "%s -> %s via %s; outcome=%s"
           prev_phase
           new_phase
           event_type
           transition_outcome)
      (Keeper_row_facts.unique_time "wall_clock_at_decision" json)
  in
  timeline_event_json ~ts_unix ~kind:"transition" ~observation_only
    ~title:(Printf.sprintf "Transition · %s" event_type)
    ~summary ~severity:"info" ()

let receipt_timeline_event ?next_human_action ~observed_at_unix receipt =
  let module R = Keeper_execution_receipt_types in
  let field = Keeper_row_facts.unique_string in
  let outcome = field "outcome" receipt in
  let kind = Option.bind outcome Keeper_execution_receipt_outcome_kind.outcome_kind_of_receipt_tag in
  let outcome = Option.value outcome ~default:"unknown" in
  let completion_contract_result =
    field "completion_contract_result" receipt |> Option.value ~default:"unknown"
  in
  (* Absence of runtime evidence is valid. A repeated, malformed or
     unrecognized value cannot establish a successful attempt. *)
  let absent key = function
    | `Assoc fields -> not (List.mem_assoc key fields)
    | _ -> false
  in
  let runtime = Keeper_row_facts.unique_member "runtime" receipt in
  let runtime_outcome_raw = Option.bind runtime (field "outcome") in
  let runtime_outcome =
    match runtime, runtime_outcome_raw with
    | _, Some raw -> R.runtime_outcome_of_string raw
    | Some `Null, None -> Some R.Runtime_not_observed
    | None, None when absent "runtime" receipt -> Some R.Runtime_not_observed
    | Some row, None when absent "outcome" row -> Some R.Runtime_not_observed
    | _ -> None
  in
  let error = Keeper_row_facts.unique_member "error" receipt in
  let error_kind = Option.bind error (field "kind") in
  let no_error =
    match error with
    | Some `Null -> true
    | None -> absent "error" receipt
    | Some _ -> false
  in
  let no_fallback =
    match runtime with
    | None | Some `Null -> true
    | Some row ->
      absent "fallback_applied" row
      || Keeper_row_facts.unique_member "fallback_applied" row = Some (`Bool false)
  in
  let severity =
    match kind, error_kind, runtime_outcome with
    | Some `Error, _, _ | _, Some _, _ | _, _, Some R.Runtime_failed -> "bad"
    | _, None, Some (R.Runtime_completed | Runtime_not_observed | Runtime_not_dispatched) ->
      if kind = Some `Ok && no_error && no_fallback then "ok" else "warn"
    | _, None, (Some R.Runtime_passed_to_next_model | None) -> "warn"
  in
  let ts_unix, observation_only, summary =
    dated ~observed_at_unix
      ~summary:
        (Printf.sprintf "%s · completion_observation=%s · runtime=%s"
           outcome
           completion_contract_result
           (Option.fold ~none:"unknown" ~some:R.runtime_outcome_to_string runtime_outcome))
      (receipt_time receipt)
  in
  timeline_event_json
    ?trace_id:(Keeper_row_facts.trace_id receipt)
    ?keeper_turn_id:(Keeper_row_facts.turn_number "turn_count" receipt)
    ?task_id:(json_string_opt_member "current_task_id" receipt)
    ~goal_ids:(goal_ids_of_json receipt)
    ?next_human_action ~observation_only
    ~ts_unix ~kind:"execution_receipt"
    ~title:"Execution Receipt"
    ~summary ~severity ()

let blocker_timeline_event ?task_id ?(goal_ids = []) ?trace_id
    ?observed_at_unix ~ts_unix
    ~(runtime_blocker : Keeper_status_bridge_blocker.runtime_blocker_surface option)
    ~next_human_action ?(observation_only = true) () =
  Option.map
    (fun (blocker : Keeper_status_bridge_blocker.runtime_blocker_surface) ->
       timeline_event_json ?trace_id ?task_id ~goal_ids ?next_human_action
         ?observed_at_unix ~observation_only
         ~ts_unix ~kind:"runtime_blocker"
         ~title:"Runtime Blocker"
         ~summary:(Lazy.force blocker.summary)
         ~severity:
           (match blocker.blocker_class with
            | Keeper_status_bridge_blocker.Blocked_by_sandbox_lane -> "bad"
            | Keeper_status_bridge_blocker.Blocked_by_heartbeat_failures
            | Keeper_status_bridge_blocker.Blocked_by_turn_failures
            | Keeper_status_bridge_blocker.Blocked_by_provider_runtime_error
            | Keeper_status_bridge_blocker.Blocked_by_effect_review
            | Keeper_status_bridge_blocker.Blocked_by_turn_configuration_error
            | Keeper_status_bridge_blocker.Blocked_by_unresolved_fiber
            | Keeper_status_bridge_blocker.Blocked_by_exception
            | Keeper_status_bridge_blocker.Blocked_by_operator_interrupt -> "warn")
         ())
    runtime_blocker


let tool_call_for_status = function
  | `Assoc fields ->
    (* Status is also a Keeper tool. The audit ledger owns received MCP
       envelopes, but exposing their handles here would let a model read
       content excluded by the MCP audience projection. Keep operator and
       retention reads intact; only this model-facing view is filtered. *)
    `Assoc (List.filter_map (fun (key, value) ->
      if String.equal key "mcp_images" || String.equal key "mcp_view" then None
      else if key <> "artifact_refs" then Some (key, value)
      else match value with
        | `List references ->
          let visible = List.filter (fun reference ->
            match Tool_output.normalized_artifact_ref_of_json reference with
            | Tool_output.Decoded_normalized_artifact_ref reference ->
              not (String.equal reference.mime Keeper_mcp_content.private_result_mime
                   || String.equal reference.mime Keeper_mcp_view.mime)
            | Tool_output.Not_normalized_artifact_ref
            | Tool_output.Invalid_normalized_artifact_ref _ -> false) references in
          (match visible with [] -> None | _ :: _ -> Some (key, `List visible))
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> None)
      fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as value -> value
;;

let latest_tool_call_json ~(keeper_name : string) =
  Keeper_tool_call_log.read_latest ~keeper_name () |> Option.map tool_call_for_status
;;

let pending_approval_json_with_reader
    ~(read_pending :
       base_path:string ->
       (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result)
    ~(base_path : string) ~(keeper_name : string) =
  read_pending ~base_path
  |> Result.map (fun entries ->
         entries
         |> List.filter (fun json ->
                String.equal keeper_name
                  (Safe_ops.json_string ~default:"" "keeper_name" json))
         |> List.stable_sort (fun left right ->
                Float.compare
                  (Safe_ops.json_float ~default:0.0 "requested_at" right)
                  (Safe_ops.json_float ~default:0.0 "requested_at" left)))

let sort_timeline_events ?(completed_turn = []) ?(tool_calls = []) events =
  let trace = Keeper_row_facts.trace_id in
  let number = Keeper_row_facts.turn_number "keeper_turn_id" in
  let calls = List.rev tool_calls in
  (* The receipt writer records whole seconds. Its own last call in
     that second bounds completion from below. Keep the ledger position
     as well as time: a later turn may have the very same timestamp.
     Derive one key per event so comparison stays transitive. *)
  let completion_key event at =
    match trace event, number event with
    | Some id, Some n ->
      let rec locate position before = function
        | [] -> at, before
        | { trace = Some other; turn = Some turn; at = ts; _ } :: rest when String.equal id other ->
            if n = turn && (Float.equal at ts || Float.equal at (Float.floor ts))
            then ts, position
            else
              let before =
                if turn > n && Float.equal at ts then position + 1 else before
              in
              locate (position + 1) before rest
        | _ :: rest -> locate (position + 1) before rest
      in
      locate 0 0 calls
    | _ -> at, 0
  in
  let key rank event =
    let only = Option.value ~default:false (json_bool_opt_member "observation_only" event) in
    let at = Option.value ~default:0. (json_float_opt_member "ts_unix" event) in
    let at, position = rank event at in
    only, at, position, event
  in
  let by_order position _ at = at, position in
  let compare (only_a, a, i, _) (only_b, b, j, _) =
    match Bool.compare only_a only_b with
    | 0 ->
      (match Float.compare b a with
       | 0 -> Int.compare i j
       | by_time -> by_time)
    | by_kind -> by_kind
  in
  let call_events =
    List.mapi (fun i call -> key (by_order i) call.event) calls
  in
  List.map (key completion_key) completed_turn
  @ call_events @ List.map (key (by_order (List.length calls))) events
  |> List.stable_sort compare
  |> List.map (fun (_, _, _, event) -> event)
;;

let latest_causal_from_timeline = function
  | `List items -> (
      match
        List.find_opt
          (fun json ->
             not
               (json_bool_opt_member "observation_only" json
                |> Option.value ~default:false))
          items
      with
      | Some event -> event
      | None -> (
          match items with
          | event :: _ -> event
          | [] -> `Null))
  | _ -> `Null
