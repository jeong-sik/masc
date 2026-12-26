open Masc_tui_core
open Masc_tui_protocol

let chat_control_token_for ~keeper t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_control_tokens with
  | Some _ as tok -> tok
  | None -> (
      match
        List.find_opt
          (fun (r : Wire_keeper_turns.keeper_turn_row) ->
            String.equal r.keeper_name keeper)
          (Fleet_state.turns_list t)
      with
      | Some row -> row.chat_control_token
      | None -> None)

let update_chat_control_token ~keeper ~token t =
  let trimmed = String.trim token in
  if String.equal trimmed "" then t
  else
    let chat_control_tokens =
      Fleet_state.String_map.add keeper trimmed t.Fleet_state.chat_control_tokens
    in
    let turns =
      Observed.map
        (List.map (fun (r : Wire_keeper_turns.keeper_turn_row) ->
             if String.equal r.keeper_name keeper then
               { r with chat_control_token = Some trimmed }
             else r))
        t.Fleet_state.turns
    in
    { t with Fleet_state.chat_control_tokens; turns }

let has_active_chat_stream ~keeper t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
  | Some b -> b.Fleet_state.active
  | None -> false

let owner_turn_for ~keeper t =
  match
    List.find_opt
      (fun (r : Wire_keeper_turns.keeper_turn_row) ->
        String.equal r.keeper_name keeper)
      (Fleet_state.turns_list t)
  with
  | Some { state = Wire_keeper_turns.Turn_active turn; _ } -> Some turn
  | Some { state = Wire_keeper_turns.Turn_idle | Wire_keeper_turns.Turn_unavailable _; _ }
  | None ->
      None

let overlay_turn_on_keeper rows (k : Wire_keepers_roster.keeper_summary) =
  match List.find_opt (fun (r : Wire_keeper_turns.keeper_turn_row) ->
    String.equal r.keeper_name k.name) rows with
  | Some { state = Wire_keeper_turns.Turn_active turn; _ } -> { k with active_turn = Some turn }
  | Some { state = Wire_keeper_turns.Turn_idle; _ } -> { k with active_turn = None }
  | Some { state = Wire_keeper_turns.Turn_unavailable _; _ } | None -> k

let overlay_turns_on_keepers rows ks = List.map (overlay_turn_on_keeper rows) ks

let with_newer_preview (preview : Wire_keeper_turns.turn_preview)
    (turn : Wire_keeper_turns.active_turn) =
  if Option.compare Int.compare preview.revision turn.preview_observed_through > 0
  then { turn with preview = Some preview; preview_observed_through = preview.revision }
  else turn

let apply_preview (update : Wire_keeper_turns.turn_preview_update)
    (turn : Wire_keeper_turns.active_turn) =
  if Wire_keeper_turns.preview_update_belongs_to_turn update turn
  then with_newer_preview update.preview turn
  else turn

let map_active_turn f (row : Wire_keeper_turns.keeper_turn_row) =
  match row.state with
  | Wire_keeper_turns.Turn_active turn -> { row with state = Wire_keeper_turns.Turn_active (f turn) }
  | Wire_keeper_turns.Turn_idle | Wire_keeper_turns.Turn_unavailable _ -> row

let apply_row_preview update (row : Wire_keeper_turns.keeper_turn_row) =
  map_active_turn (apply_preview update) row

let apply_keeper_preview update (keeper : Wire_keepers_roster.keeper_summary) =
  { keeper with active_turn = Option.map (apply_preview update) keeper.active_turn }

let observe_turn_preview ~keeper (update : Wire_keeper_turns.turn_preview_update) t =
  let previous_revision =
    Option.bind (Fleet_state.String_map.find_opt keeper t.Fleet_state.turn_preview_updates)
      (fun previous -> previous.preview.revision)
  in
  if Option.compare Int.compare update.preview.revision previous_revision <= 0
  then t
  else
    let turn_preview_updates = Fleet_state.String_map.add keeper update t.Fleet_state.turn_preview_updates in
    let turns =
      Observed.map
        (List.map (fun (row : Wire_keeper_turns.keeper_turn_row) ->
           if String.equal row.keeper_name keeper then apply_row_preview update row
           else row))
        t.Fleet_state.turns
    in
    let keepers =
      Observed.map
        (List.map (fun (row : Wire_keepers_roster.keeper_summary) ->
           if String.equal row.name keeper then apply_keeper_preview update row
           else row))
        t.Fleet_state.keepers
    in
    { t with Fleet_state.turn_preview_updates; turns; keepers }

let clear_turn_preview_updates t =
  { t with Fleet_state.turn_preview_updates = Fleet_state.String_map.empty }

let clear_turns_scope ~since t =
  let keepers =
    Observed.map
      (List.map (fun (keeper : Wire_keepers_roster.keeper_summary) -> { keeper with active_turn = None }))
      t.Fleet_state.keepers
  in
  { t with
    keepers;
    Fleet_state.turns = Observed.unreported;
    Fleet_state.turns_observer_instance_id = None;
    Fleet_state.turns_scope_since = Some since;
    Fleet_state.turns_background_refresh = false;
    Fleet_state.turns_pending_lifecycle = Fleet_state.String_set.empty;
    Fleet_state.turns_refresh_queued = false;
    Fleet_state.turn_preview_updates = Fleet_state.String_map.empty;
    Fleet_state.interrupting_turn_tokens = Fleet_state.String_map.empty;
    Fleet_state.esc_attempted_turn_tokens = Fleet_state.String_map.empty;
    Fleet_state.chat_control_tokens = Fleet_state.String_map.empty;
    Fleet_state.turn_pulses = Fleet_state.String_map.empty;
  }

let current_turns_scope ~started_at t =
  Option.fold ~none:true
    ~some:(fun since -> Clock.Mono.compare started_at since >= 0)
    t.Fleet_state.turns_scope_since

let turns_owner_changed ~observer_instance_id t =
  match t.Fleet_state.turns_observer_instance_id, observer_instance_id with
  | Some held, Some observed -> not (String.equal held observed)
  | None, _ | Some _, None -> false

let turn_pulse t name = Fleet_state.String_map.find_opt name t.Fleet_state.turn_pulses

let enrich_scorecard f t =
  let raw_shell_scorecard =
    match t.Fleet_state.raw_shell_scorecard with
    | Some _ as r -> r
    | None ->
        Option.map
          (fun (sh : Wire_dashboard_shell.dashboard_shell) -> sh.scorecard_24h)
          (Observed.to_option t.Fleet_state.shell)
  in
  let shell =
    Observed.map
      (fun (sh : Wire_dashboard_shell.dashboard_shell) ->
        let raw = Option.value ~default:sh.scorecard_24h raw_shell_scorecard in
        { sh with scorecard_24h = f raw })
      t.Fleet_state.shell
  in
  { t with Fleet_state.shell; raw_shell_scorecard }

let observe_worked ~keeper ~at_unix ~elapsed_ms t =
  let worked =
    Fleet_state.String_map.update keeper (function
      | Some (latest, _) as previous when latest >= at_unix -> previous
      | Some _ | None -> Some (at_unix, elapsed_ms))
      t.Fleet_state.worked
  in
  { t with Fleet_state.worked }

let apply_turns ?observer_instance_id ~observed_at rows t =
  let preserve_current_preview keeper (turn : Wire_keeper_turns.active_turn) =
    match Fleet_state.active_turn_for ~keeper t with
    | Some previous when String.equal previous.interrupt_token turn.interrupt_token
      && Option.compare Int.compare previous.preview_observed_through
           turn.preview_observed_through > 0 ->
        { turn with preview = previous.preview;
          preview_observed_through = previous.preview_observed_through }
    | Some _ | None -> turn
  in
  let rows =
    List.map (fun (row : Wire_keeper_turns.keeper_turn_row) ->
      let row = map_active_turn (preserve_current_preview row.keeper_name) row in
      match Fleet_state.String_map.find_opt row.keeper_name t.Fleet_state.turn_preview_updates with
      | Some update -> apply_row_preview update row
      | None -> row) rows
  in
  let chat_control_tokens =
    List.fold_left
      (fun acc (r : Wire_keeper_turns.keeper_turn_row) ->
        match r.chat_control_token with
        | Some tok when not (String.equal (String.trim tok) "") ->
            Fleet_state.String_map.add r.keeper_name (String.trim tok) acc
        | Some _ | None -> acc)
      t.Fleet_state.chat_control_tokens rows
  in
  let prune_turn_tokens tokens =
    Fleet_state.String_map.filter
      (fun keeper tok ->
        match
          List.find_opt
            (fun (r : Wire_keeper_turns.keeper_turn_row) ->
              String.equal r.keeper_name keeper)
            rows
        with
        | Some { state = Wire_keeper_turns.Turn_active turn; _ } ->
            String.equal turn.interrupt_token tok
        | Some { state = Wire_keeper_turns.Turn_idle; _ } -> false
        | Some { state = Wire_keeper_turns.Turn_unavailable _; _ } | None -> true)
      tokens
  in
  let interrupting_turn_tokens = prune_turn_tokens t.Fleet_state.interrupting_turn_tokens in
  let esc_attempted_turn_tokens = prune_turn_tokens t.Fleet_state.esc_attempted_turn_tokens in
  let keepers = Observed.map (overlay_turns_on_keepers rows) t.Fleet_state.keepers in
  let turns = Observed.settle (Observed.answer ~observed_at rows) t.Fleet_state.turns in
  let stale = Observed.is_stale turns in
  {
    t with
    turns;
    Fleet_state.turns_observer_instance_id =
      (match observer_instance_id with
       | Some _ as owner -> owner
       | None -> t.Fleet_state.turns_observer_instance_id);
    Fleet_state.turns_background_refresh = t.Fleet_state.turns_background_refresh && stale;
    Fleet_state.turns_pending_lifecycle =
      (if stale then t.Fleet_state.turns_pending_lifecycle else Fleet_state.String_set.empty);
    Fleet_state.turns_refresh_queued = false;
    interrupting_turn_tokens;
    esc_attempted_turn_tokens;
    chat_control_tokens;
    keepers;
  }

let apply_fleet_stream_event ~observed_at ev t =
  match ev with
  | Wire_fleet_stream.Fleet_snapshot { reading; degraded; _ } ->
      {
        t with
        Fleet_state.fleet_reading =
          Observed.settle (Observed.answer ~observed_at reading) t.Fleet_state.fleet_reading;
        fleet_degradation = degraded;
      }
  | Wire_fleet_stream.Fleet_changed { reading; _ } ->
      {
        t with
        Fleet_state.fleet_reading =
          Observed.settle (Observed.answer ~observed_at reading) t.Fleet_state.fleet_reading;
        fleet_degradation = None;
      }
  | Wire_fleet_stream.Fleet_unavailable_snapshot { degradation; _ }
  | Wire_fleet_stream.Fleet_degraded { degradation; _ } ->
      { t with Fleet_state.fleet_degradation = Some degradation }

let mark_fleet_reading_stale t =
  { t with Fleet_state.fleet_reading = Observed.invalidate t.Fleet_state.fleet_reading }

let apply_heartbeat ~keeper ~in_turn ~at_unix t =
  let keepers =
    Observed.map
      (List.map (fun (k : Wire_keepers_roster.keeper_summary) ->
           if not (String.equal k.name keeper) then k
           else
             let active_turn =
               match in_turn with
               | Some false -> None
               | Some true | None -> k.active_turn
             in
             let last_turn_at_unix =
               match k.last_turn_at_unix with
               | Some prev when prev >= at_unix -> Some prev
               | Some _ | None -> Some at_unix
             in
             { k with active_turn; last_turn_at_unix }))
      t.Fleet_state.keepers
  in
  { t with Fleet_state.keepers }

let retire_pending_tool tool =
  match tool.Fleet_state.tool_state with
  | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ ->
      { tool with Fleet_state.tool_state = Fleet_state.Tool_unfinished; suspended_state = None }
  | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished -> { tool with Fleet_state.suspended_state = None }

let retire_pending_tools tools = List.map retire_pending_tool tools

let suspend_pending_tool tool =
  match tool.Fleet_state.tool_state with
  | (Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _) as prev ->
      { tool with Fleet_state.tool_state = Fleet_state.Tool_unfinished; suspended_state = Some prev }
  | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished -> tool

let suspend_pending_tools tools = List.map suspend_pending_tool tools

let reopen_suspended_tools tools =
  List.map
    (fun tool ->
      match tool.Fleet_state.tool_state, tool.Fleet_state.suspended_state with
      | Fleet_state.Tool_unfinished, Some prev ->
          { tool with Fleet_state.tool_state = prev; suspended_state = None }
      | (Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ | Fleet_state.Tool_settled), (Some _ | None)
      | Fleet_state.Tool_unfinished, None ->
          tool)
    tools
