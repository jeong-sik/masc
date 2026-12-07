open Masc_tui_core
open Masc_tui_protocol

(* Lines shown above the target line when the File inspector opens. *)
let file_peek_context_lines = 3

let active_memory_reading (m : Model.t) :
    Knowledge_store.memory_reading_entry option =
  let scope_opt =
    match Model.active_inspector m with
    | Some _ -> None
    | None -> (
        match m.nav.workspace with
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_memory ->
            Some m.knowledge.memory_diff_keeper
        | Nav.Keepers
          when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory ->
            Option.map (fun name -> Some name) (Model.selected_keeper_name m)
        | Nav.Pulse
        | Nav.Work
        | Nav.Keepers
        | Nav.Knowledge
        | Nav.Runtime
        | Nav.Infra ->
            None)
  in
  match scope_opt, m.knowledge.memory_reading with
  | Some keeper_opt, Some entry
    when Knowledge_store.memory_reading_matches_scope ~keeper_opt entry ->
      Some entry
  | (Some _ | None), (Some _ | None) -> None

let next_theme_preset = function
  | Theme.Midnight -> Theme.Arcade_hi
  | Theme.Arcade_hi -> Theme.Paper_light
  | Theme.Paper_light -> Theme.Mono
  | Theme.Mono -> Theme.Muted
  | Theme.Muted -> Theme.Muted_warm
  | Theme.Muted_warm -> Theme.Muted_green
  | Theme.Muted_green -> Theme.Muted_dusk
  | Theme.Muted_dusk -> Theme.Muted_graphite
  | Theme.Muted_graphite -> Theme.Solarized_dark
  | Theme.Solarized_dark -> Theme.Nord
  | Theme.Nord -> Theme.Dracula
  | Theme.Dracula -> Theme.Gruvbox_dark
  | Theme.Gruvbox_dark -> Theme.Catppuccin_mocha
  | Theme.Catppuccin_mocha -> Theme.Midnight

let extract_first_http_url (text : string) : string option =
  let len = String.length text in
  let is_url_char = function
    | ' ' | '\t' | '\n' | '\r' | '"' | '\'' | '<' | '>' | ')' | ']' | ',' | ';' ->
        false
    | _ -> true
  in
  let has_prefix pos prefix =
    let plen = String.length prefix in
    pos + plen <= len && String.equal (String.sub text pos plen) prefix
  in
  let rec scan i =
    if i >= len then None
    else if has_prefix i "https://" || has_prefix i "http://" then (
      let rec find_end j =
        if j < len && is_url_char text.[j] then find_end (j + 1) else j
      in
      let stop = find_end i in
      let url = String.sub text i (stop - i) in
      if String.length url > 8 then Some url else scan (stop + 1))
    else scan (i + 1)
  in
  scan 0

(* The keeper whose conversation is on screen: the selected row of the Keepers
   workspace (whether in split view or zoomed Focus Mode). *)
let viewed_keeper_name (m : Model.t) : string option =
  match Model.active_inspector m with
  | Some _ -> None
  | None -> (
      match m.nav.workspace with
      | Nav.Keepers -> Model.selected_keeper_name m
      | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra -> None)

let latest_keeper_reply_text (m : Model.t) : (string * string) option =
  match viewed_keeper_name m with
  | None -> None
  | Some keeper -> (
      let stream_text =
        match Fleet_store.String_map.find_opt keeper m.fleet.chat_streams with
        | Some s when s.active && not (String.equal (String.trim s.text) "") ->
            Some s.text
        | Some _ | None -> None
      in
      match stream_text with
      | Some txt -> Some (keeper, txt)
      | None -> (
          match
            Fleet_store.String_map.find_opt keeper m.fleet.chat_histories
          with
          | None -> None
          | Some obs -> (
              match Observed.to_option obs with
              | None -> None
              | Some page ->
                  List.find_map
                    (fun (msg : Wire_fleet.chat_message) ->
                      match msg.role with
                      | Wire_fleet.Role_assistant
                        when not (String.equal (String.trim msg.content) "") ->
                          Some (keeper, msg.content)
                      | Wire_fleet.Role_assistant
                      | Wire_fleet.Role_user
                      | Wire_fleet.Role_peer _
                      | Wire_fleet.Role_system
                      | Wire_fleet.Role_tool
                      | Wire_fleet.Role_request_failure ->
                          None)
                    (List.rev page.messages))))

(* Closed alphaTex blocks of the loaded conversation on screen, newest first.
   [None] when no keeper conversation is on screen. *)
let loaded_alphatex_sources (m : Model.t) : string list option =
  Option.map
    (fun keeper ->
      match Fleet_store.String_map.find_opt keeper m.fleet.chat_histories with
      | None -> []
      | Some observed -> (
          match Observed.to_option observed with
          | None -> []
          | Some page ->
              List.rev
                (List.concat_map
                   (fun (msg : Wire_fleet.chat_message) ->
                     Masc_tui_ui.Markdown.alphatex_code_blocks msg.content)
                   page.messages)))
    (viewed_keeper_name m)

let find_actionable_ask (m : Model.t) =
  let on_work_inbox =
    Option.is_none m.nav.overlay
    && Option.is_none m.nav.inspector
    && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
  in
  if on_work_inbox then
    if
      Work_store.equal_inbox_subview m.work.inbox_subview
        Work_store.Inbox_queue
      && (not (Attention.is_empty m.attention)
         || Option.is_some m.attention.selected_id)
    then
      match
        Attention.current_filtered_item ~query:m.work.filter_query m.attention
      with
      | Some { payload = Attention.Payload_ask ask; id; _ }
        when not (Attention.is_in_flight ~id m.attention) ->
          Some ask
      | Some
          {
            payload =
              ( Attention.Payload_ask _
              | Attention.Payload_tool_approval _
              | Attention.Payload_gate _
              | Attention.Payload_goal_confirmation _ );
            _;
          }
      | None ->
          None
    else None
  else
    match Attention.current_triage_item m.attention with
    | Some { payload = Attention.Payload_ask ask; id; _ }
      when not (Attention.is_in_flight ~id m.attention) ->
        Some ask
    | Some
        {
          payload =
            ( Attention.Payload_ask _
            | Attention.Payload_tool_approval _
            | Attention.Payload_gate _
            | Attention.Payload_goal_confirmation _ );
          _;
        } ->
        None
    | None when Option.is_some m.attention.selected_id -> None
    | None -> (
        match Work_store.selected_open_ask m.work with
        | Some ask -> Some ask
        | None ->
            List.find_map
              (fun (e : Attention.entry) ->
                if Attention.is_in_flight ~id:e.id m.attention then None
                else
                  match e.payload with
                  | Attention.Payload_ask ask -> Some ask
                  | Attention.Payload_tool_approval _
                  | Attention.Payload_gate _
                  | Attention.Payload_goal_confirmation _ ->
                      None)
              m.attention.items)

let sync_settings_live_tui (m : Model.t) (cfg : Config_store.t) =
  Config_store.sync_live_tui_values ~theme_preset:m.theme_preset ~lang:m.lang
    ~board_sort:(Wire_knowledge.board_sort_to_string m.knowledge.board_sort_by)
    cfg

let resolve_memory_act_keeper (m : Model.t) =
  let keeper_tab_active =
    Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Keepers
    && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
    && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
  in
  match if keeper_tab_active then Model.selected_keeper_name m else None with
  | Some name -> Some name
  | None -> (
      match m.knowledge.memory_diff_keeper with
      | Some k when not (String.equal (String.trim k) "") -> Some k
      | Some _ | None -> (
          match Observed.to_option m.knowledge.world_memory with
          | Some wm -> (
              match wm.librarian_writers with
              | Wire_knowledge.Writers_running { keepers; _ } -> (
                  match
                    List.find_opt
                      (fun (w : Wire_knowledge.librarian_writer_row) ->
                        match w.state with
                        | Wire_knowledge.Writer_stopped _
                        | Wire_knowledge.Writer_refused_at_bottom ->
                            true
                        | Wire_knowledge.Writer_open
                        | Wire_knowledge.Writer_idle
                        | Wire_knowledge.Writer_asking
                        | Wire_knowledge.Writer_resting
                        | Wire_knowledge.Writer_booting
                        | Wire_knowledge.Writer_retired
                        | Wire_knowledge.Writer_no_writer ->
                            w.available_act_tokens <> [])
                      keepers
                  with
                  | Some w -> Some w.keeper
                  | None -> (
                      match keepers with
                      | first :: _ -> Some first.keeper
                      | [] -> Update_nav.resolve_target_keeper m))
              | Wire_knowledge.Writers_none_in_process ->
                  Update_nav.resolve_target_keeper m)
          | None -> Update_nav.resolve_target_keeper m))

let runtime_config_revision_opt (m : Model.t) : string option =
  Option.map
    (fun (meta : Wire_runtime.runtime_config_raw_meta) -> meta.source_revision)
    (Observed.to_option m.runtime.runtime_config_raw)

let selected_lane_for_crud (m : Model.t) : Wire_runtime.failover_lane option =
  match Model.active_inspector m with
  | Some _ -> None
  | None ->
      if
        Nav.equal_workspace m.nav.workspace Nav.Runtime
        && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_failover_lanes
      then Runtime_store.selected_lane m.runtime
      else None

let selected_board_post_for_crud (m : Model.t) : Wire_knowledge.board_post option =
  match Model.active_inspector m with
  | Some _ -> None
  | None ->
      if
        Nav.equal_workspace m.nav.workspace Nav.Knowledge
        && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
      then Knowledge_store.board_detail_post m.knowledge
      else None

let thread_vote_target ~post_id (knowledge : Knowledge_store.t) =
  match knowledge.thread_view with
  | Knowledge_store.Thread_post -> Some (Knowledge_store.Vote_post post_id)
  | Knowledge_store.Thread_comments ->
      Option.map
        (fun (tc : Knowledge_store.threaded_comment) ->
          Knowledge_store.Vote_comment { post_id; comment_id = tc.comment.id })
        (Knowledge_store.selected_thread_comment ~post_id knowledge)

let keeper_is_offline = function
  | Wire_fleet.Keeper_offline -> true
  | Keeper_healthy | Keeper_working | Keeper_idle | Keeper_degraded
  | Keeper_recovering | Keeper_failing | Keeper_paused | Keeper_booting -> false

let selected_keeper_name_for_lifecycle (m : Model.t) : string option =
  match Model.active_inspector m with
  | Some _ -> None
  | None ->
      if Nav.equal_workspace m.nav.workspace Nav.Keepers then
        Model.target_keeper_for_lifecycle m
      else None

let selected_keeper_for_lifecycle (m : Model.t) :
    Wire_fleet.keeper_summary option =
  match selected_keeper_name_for_lifecycle m with
  | None -> None
  | Some _ -> Fleet_store.selected_keeper_summary m.fleet

let active_keeper_for_tab target_tab (m : Model.t) =
  if Option.is_some m.nav.overlay then None
  else
    match Model.active_inspector m with
    | Some _ -> None
    | None ->
        if
          Nav.equal_workspace m.nav.workspace Nav.Keepers
          && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
          && Nav.equal_keeper_tab m.fleet.keeper_dive_tab target_tab
        then Model.selected_keeper_name m
        else None

let available_code_scopes (m : Model.t) : Wire_infra.workspace_scope list =
  let repo_scopes =
    List.map
      (fun (r : Wire_infra.repository) -> Wire_infra.Ws_repo r.id)
      (Infra_store.filtered_repositories m.infra)
  in
  let keeper_scopes =
    match Observed.to_option m.fleet.keepers with
    | Some ks ->
        List.map
          (fun (k : Wire_fleet.keeper_summary) -> Wire_infra.Ws_keeper k.name)
          ks
    | None -> []
  in
  Wire_infra.Ws_project :: (repo_scopes @ keeper_scopes)

let next_code_scope (m : Model.t) : Wire_infra.workspace_scope =
  let scopes = available_code_scopes m in
  let cur = m.infra.code.scope in
  let rec find = function
    | [] -> Wire_infra.Ws_project
    | [ _ ] -> (match scopes with s :: _ -> s | [] -> Wire_infra.Ws_project)
    | x :: y :: rest ->
        if Wire_infra.equal_workspace_scope x cur then y else find (y :: rest)
  in
  find scopes

let active_artifact_target (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.System_gate Nav.Media_viewer) ->
      Model.focused_artifact m
  | Some
      ( Nav.Palette
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate
          (Nav.Micro_viewport | Nav.Auth_gate | Nav.Server_offline) ) ->
      None
  | None -> (
      match Model.active_inspector m with
      | Some _ -> None
      | None ->
          if
            Nav.equal_workspace m.nav.workspace Nav.Knowledge
            && Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_artifacts
          then Knowledge_store.selected_artifact m.knowledge
          else None)

let active_keeper_for_context (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Queue_context Nav.Drawer_context) -> (
      match Drafts.target_keeper_key m.drafts with
      | k
        when (not (String.equal (String.trim k) ""))
             && not (String.equal k "fleet") ->
          Some k
      | _ -> Model.selected_keeper_name m)
  | Some
      ( Nav.Palette
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context (Nav.Drawer_queue | Nav.Drawer_schedules)
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ ) ->
      None
  | None -> (
      match Model.active_inspector m with
      | Some _ -> None
      | None ->
          if
            Nav.equal_workspace m.nav.workspace Nav.Keepers
            && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
            && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
          then
            match Model.selected_keeper_name m with
            | Some name ->
                let ks =
                  Keeper_context_store.get_keeper ~keeper:name m.keeper_context
                in
                if
                  Keeper_context_store.equal_trace_section ks.trace_section
                    Keeper_context_store.Trace_context
                then Some name
                else None
            | None -> None
          else None)

let flow_pager_keeper m =
  match active_keeper_for_context m with
  | Some keeper ->
    let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
    if Keeper_context_store.equal_context_subtab ks.subtab Keeper_context_store.Ctx_flow then Some keeper else None
  | None -> None

let board_work_keeper (m : Model.t) =
  if Model.sidebar_has_focus m then None else active_keeper_for_tab Nav.Keeper_work_sandbox m

let active_wardrobe_target (m : Model.t) =
  if Rbac.is_allowed m.auth_session Rbac.Workspace_read then
    Option.bind (board_work_keeper m) (fun keeper ->
      if Board_recovery.shown ~keeper m.knowledge.board_recovery then None
      else Model.wardrobe_target ~keeper m)
  else None

let board_recovery_keeper (m : Model.t) =
  Option.bind (board_work_keeper m) (fun keeper ->
    if Board_recovery.shown ~keeper m.knowledge.board_recovery then Some keeper else None)

let resolve_slash_lifecycle_keeper (m : Model.t) (arg : string option) =
  match arg with
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then Model.target_keeper_for_lifecycle m
      else Some trimmed
  | None -> Model.target_keeper_for_lifecycle m
