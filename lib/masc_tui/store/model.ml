open Masc_tui_core
open Masc_tui_protocol

module String_set = Set.Make (String)

type viewport = {
  cols : int;
  rows : int;
}

type breakpoint = Masc_tui_ui.Layout.breakpoint =
  | Wide
  | Standard
  | Compact
  | Micro

type composer_mode = Masc_tui_ui.Composer.mode =
  | Auto_folded_pill
  | Collapsed_bar
  | Expanded_multiline

type memory_diff_pin_frame = {
  pin_keeper : string option;
  from_rev : int;
  to_rev : int;
}

type workspace_return_frame = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
  work_tab : Nav.work_tab;
  work_return_entity_id : string option;
  knowledge_tab : Nav.knowledge_tab;
  runtime_tab : Nav.runtime_tab;
  infra_tab : Nav.infra_tab;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  overlay : Nav.overlay option;
  memory_diff_pin : memory_diff_pin_frame option;
}

type fold_mode =
  | Fold_compact
  | Fold_expanded

let equal_fold_mode a b =
  match (a, b) with
  | Fold_compact, Fold_compact | Fold_expanded, Fold_expanded -> true
  | Fold_compact, Fold_expanded | Fold_expanded, Fold_compact -> false

let toggle_fold_mode = function
  | Fold_compact -> Fold_expanded
  | Fold_expanded -> Fold_compact

type nav_state = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
  workspace_return_stack : workspace_return_frame list;
  overlay : Nav.overlay option;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  filter_focused : bool;
  sidebar_open : bool option;
  sidebar_focused : bool;
  sidebar_cursor : int;
  sidebar_scroll : int;
  collapsed_sidebar_sections : Nav.menu_section list;
  sidebar_width_delta : int;
  split_ratio_delta : float;
  inspector_scroll_offset : int;
  inspector_fold : fold_mode;
  detail_payload_fold : fold_mode;
  keeper_detail_scroll_offset : int;
  json_scroll_offset : int;
  help_scroll_offset : int;
  help_filter_query : string;
  queue_scroll_offset : int;
  dialog_scroll_offset : int;
  palette_scroll_offset : int;
  modal_edit_cursor : int;
  return_overlay : Nav.overlay option;
}

type pulse_pane =
  | Pulse_attention
  | Pulse_companies
  | Pulse_goals
  | Pulse_world

type freshness_state = {
  observer : Health.source_freshness;
  fleet : Health.source_freshness;
  view_stream : Health.source_freshness option;
  last_observer_cursor : int option;
  last_wall_unix : float;
  last_mono : Clock.Mono.t;
  server_offline : bool;
}

type mismatch_state =
  | Mismatch_none
  | Mismatch_recovering
  | Mismatch_halted

type server_identity = {
  health : Wire_common.server_health option;
  workspace : Wire_common.workspace_identity option;
  observer_instance_id : string option;
  observer_version : string option;
  observer_commit : string option;
  mismatch_state : mismatch_state;
  last_mismatch_epoch : Epoch.t option;
  autostart_attempted : bool;
  start_failure : string option;
}

type discord_source = {
  target : Wire_discord_reply.target;
  speaker : string;
  excerpt : string;
}

type palette_mode =
  | Palette_commands
  | Palette_keepers
  | Palette_discord_replies of {
      epoch : Epoch.t;
      workspace : Wire_common.expected_workspace;
      sources : discord_source list;
    }

type palette_state = {
  mode : palette_mode;
  query : string;
  selected : int;
}

type modal_form_field = {
  key : string;
  label : Say.t;
  value : string;
  required : bool;
  secret : bool;
}

type direct_review =
  | Confirm_readers of Wire_board.Direct.checked
  | Check_submission of Wire_board.Direct.submission

type direct_status =
  | Publishing_direct of int
  | Recovering_direct of int
  | Unconfirmed_direct of Say.t
  | Refused_direct of Say.t

type direct_attempt = {
  submission : Wire_board.Direct.submission;
  status : direct_status;
  draft_fields : modal_form_field list;
  draft_focus : int;
}

type board_draft =
  | Workspace_post of Drafts.board_attachments
  | Attachment_conflict of Drafts.board_attachments
  | Direct_draft
  | Direct_review of direct_review

type correction_recovery =
  | Checking_label of Wire_verification.harness_verdict_decision
  | Reviewed_label of {
      submitted : Wire_verification.harness_verdict_decision;
      observed : Wire_verification.correction_history option;
    }

type goal_proof_read =
  | No_goal_read
  | Reading_goal_proof of int
  | Goal_standing of Wire_goal_confirmation.standing

type held_verification_reason = {
  reason_owner : Rbac.auth_session;
  reason_target : Nav.verification_target;
  reason_fields : modal_form_field list;
  reason_active : int;
  reason_cursor : int;
}

type goal_due_date_base = Due_date_read of string option | Due_date_sent

type inline_modal_state = {
  kind : Nav.inline_action_kind;
  fields : modal_form_field list;
  active_field : int;
  submitting : bool;
  submission_id : int;
  schedule_draft_id : string option;
  correction_recovery : correction_recovery option;
  board_draft : board_draft;
  addon_preview_at_open : Wire_lane_addon_packages.addon_package_preview option;
  skill_target_at_open : Yojson.Safe.t option;
  skill_preview_id : int option;
  addon_check_failed_for : (string * string) option;
  note_prefill_id : int option;
  goal_standing : goal_proof_read;
  prompt_as_read : Wire_prompts.prompt_item option;
  goal_due_date_base : goal_due_date_base;
  error : string option;
}

module Ask_draft_key = struct
  type t = {
    owner : Answer_guard.ask_owner;
    ask_id : string;
    question_id : string;
  }

  let compare a b =
    let c = Answer_guard.compare_ask_owner a.owner b.owner in
    if c <> 0 then c
    else
      let c = String.compare a.ask_id b.ask_id in
      if c <> 0 then c else String.compare a.question_id b.question_id
end

module Ask_draft_map = Map.Make (Ask_draft_key)

type ask_answer_mode =
  | Ask_mode_choices of string list
  | Ask_mode_free_text

type ask_question_draft = {
  mode : ask_answer_mode;
  skipped : bool;
  free_text : string;
  free_text_cursor : int;
}

type ask_modal_row =
  | Ask_row_choice of int * Wire_approvals.ask_choice
  | Ask_row_free_text
  | Ask_row_skip

type ask_live_status =
  | Ask_live_open
  | Ask_live_in_flight
  | Ask_live_closed

type ask_modal = {
  ask : Wire_approvals.ask_row;
  lane_addon_declaration_id : string option;
  opens_study : bool;
  study_notes : Shared_types.Study_notes.t list;
  notes_open : bool;
  question_idx : int;
  cursor : int;
  prompt_scroll : int;
  editing_free_text : bool;
  submitting : bool;
  error : Say.t option;
}

type toast_level =
  | Toast_info
  | Toast_success
  | Toast_warning
  | Toast_error

type toast_tag =
  | Toast_generic
  | Toast_quit_arm
  | Toast_keeper_stop_arm

(* What a second [U] would cut. A binding row carries the Keeper it names, so
   a row bound to another Keeper since the first press is another target. *)
type unbind_target =
  | Unbind_oauth_provider of { keeper : string; provider : string; account : string }
  | Unbind_connector_target of {
      connector : string;
      target : Wire_connectors.binding_target;
      keeper_name : string;
    }

type toast = {
  message : Say.t;
  level : toast_level;
  tag : toast_tag;
  expires_at : Clock.Mono.t;
}

type cell_pos = { x : int; y : int }

type mouse_selection_state =
  | No_selection
  | Dragging of { anchor : cell_pos; cursor : cell_pos }
  | Settled of { anchor : cell_pos; cursor : cell_pos; copied : bool }

type inspector_fetched_image = {
  url : string;
  png_bytes : string;
  dims : (int * int) option;
  decoded_rgba : (Masc_tui_term.Png_decode.rgba_image, string) result;
}

type image_inspector_state = {
  images : Wire_chat_history.retained_image list;
  index : int;
  zoom : float;
  pan_x : float;
  pan_y : float;
  fetched : inspector_fetched_image Observed.t;
}

type server_starting = {
  step : Server_boot.step option;
  retry_at : Clock.Mono.t option;
}

type t = {
  epoch : Epoch.t;
  viewport : viewport;
  breakpoint : breakpoint;
  lang : Say.lang;
  theme_preset : Theme.preset;
  cli_lang_override : bool;
  cli_theme_override : bool;
  tz_offset_sec : int;
  tui_version : string;
  tui_commit : string option;
  nav : nav_state;
  freshness : freshness_state;
  server_identity : server_identity;
  auth_session : Rbac.auth_session;
  last_auth_recheck_mono : Clock.Mono.t option;
  server_starting : server_starting option;
  attention : Attention.t;
  incidents : Incidents.t;
  unknown_observation_topics : String_set.t;
  drafts : Drafts.t;
  chat_origin : (Rbac.auth_session * Wire_common.workspace_identity option) option;
  (** The owner of chat drafts and unresolved Direct posts survives a
      health probe. Only [auth_session] grants access. A server restart
      can change the instance within the same workspace. *)
  fleet : Fleet_state.t;
  keeper_context : Keeper_context_store.t;
  keeper_changes : Keeper_changes_store.t;
  work : Work_store.t;
  knowledge : Knowledge_state.t;
  runtime : Runtime_state.t;
  infra : Infra_store.t;
  config : Config_store.t;
  account : Account_store.t;
  personal_keepers : Personal_keepers_store.t;
  personal_memory : Personal_memory_store.t;
  palette : palette_state;
  global_search : Global_search_store.t;
  inline_modal : inline_modal_state option;
  held_verification_reason : held_verification_reason option;
  direct_attempt : direct_attempt option;
  image_inspector : image_inspector_state option;
  discord_replies : Discord_reply_store.t;
  ask_modal : ask_modal option;
  ask_drafts : ask_question_draft Ask_draft_map.t;
  toast : toast option;
  quit_armed_at : Clock.Mono.t option;
  keeper_stop_armed : (string * Clock.Mono.t) option;
  unbind_armed : (unbind_target * Clock.Mono.t) option;
  typing_guard : Typing_guard.t;
  answer_guard : Answer_guard.t;
  keeper_resume_op_ids : (string * string * int) list;
  keeper_lifecycle_seq : int;
  modal_submission_seq : int;
  mouse_selection : mouse_selection_state;
  terminal_focused : bool;
}

let next_keeper_lifecycle_seq m =
  let seq = m.keeper_lifecycle_seq in
  let next_seq = if seq = Int.max_int then 1 else seq + 1 in
  (seq, { m with keeper_lifecycle_seq = next_seq })

let next_modal_submission_id m =
  let id = m.modal_submission_seq in
  let next_id = if id = Int.max_int then 1 else id + 1 in
  (id, { m with modal_submission_seq = next_id })

let modal_mark_submitting_with_id (modal : inline_modal_state) m =
  let sub_id, m1 = next_modal_submission_id m in
  ( sub_id
  , {
      m1 with
      inline_modal =
        Some
          {
            modal with
            submitting = true;
            submission_id = sub_id;
            correction_recovery = None;
            skill_preview_id = None;
            addon_check_failed_for = None;
            note_prefill_id = None;
            error = None;
          };
    } )

let interrupt_direct attempt =
  match attempt.status with
  | Publishing_direct _ | Recovering_direct _ ->
      let reason =
        Say.make ~ko:"연결이 끊겨 게시 여부를 확인하지 못했습니다."
          ~en:"The connection was interrupted before the post was confirmed."
      in
      { attempt with status = Unconfirmed_direct reason }
  | Unconfirmed_direct _ | Refused_direct _ -> attempt

let resume_direct (modal : inline_modal_state) m =
  match m.direct_attempt with
  | None -> m, modal
  | Some { submission; status; draft_fields; draft_focus } ->
      let modal =
        { modal with fields = draft_fields; active_field = draft_focus;
                     board_draft = Direct_review (Check_submission submission) }
      in
      let stopped reason =
        { modal with submitting = false; error = Some (Say.resolve m.lang reason) }
      in
      match status with
      | Publishing_direct submission_id | Recovering_direct submission_id ->
          m, { modal with submitting = true; submission_id; error = None }
      | Unconfirmed_direct reason -> m, stopped reason
      | Refused_direct reason ->
          { m with direct_attempt = None }, { (stopped reason) with board_draft = Direct_draft }

let equal_breakpoint = Masc_tui_ui.Layout.equal_breakpoint
let equal_composer_mode = Masc_tui_ui.Composer.equal_mode

let equal_palette_mode a b =
  match a, b with
  | Palette_commands, Palette_commands
  | Palette_keepers, Palette_keepers ->
      true
  | Palette_discord_replies a, Palette_discord_replies b ->
      Epoch.is_current ~current:a.epoch ~reply:b.epoch
      && a.workspace = b.workspace && a.sources = b.sources
  | (Palette_commands | Palette_keepers | Palette_discord_replies _), _ -> false

let equal_mismatch_state a b =
  match a, b with
  | Mismatch_none, Mismatch_none
  | Mismatch_recovering, Mismatch_recovering
  | Mismatch_halted, Mismatch_halted ->
      true
  | Mismatch_none, (Mismatch_recovering | Mismatch_halted)
  | Mismatch_recovering, (Mismatch_none | Mismatch_halted)
  | Mismatch_halted, (Mismatch_none | Mismatch_recovering) ->
      false

let equal_pulse_pane a b =
  match a, b with
  | Pulse_attention, Pulse_attention
  | Pulse_companies, Pulse_companies
  | Pulse_goals, Pulse_goals
  | Pulse_world, Pulse_world ->
      true
  | Pulse_attention, (Pulse_companies | Pulse_goals | Pulse_world)
  | Pulse_companies, (Pulse_attention | Pulse_goals | Pulse_world)
  | Pulse_goals, (Pulse_attention | Pulse_companies | Pulse_world)
  | Pulse_world, (Pulse_attention | Pulse_companies | Pulse_goals) ->
      false

let classify_viewport { cols; rows } =
  Masc_tui_ui.Layout.classify_viewport ~cols ~rows

let is_too_small_viewport { cols; rows } = cols < 40 || rows < 12

let initial ?(cols = 140) ?(rows = 40) ?(lang = Say.Lang_ko)
    ?(theme_preset = Theme.Midnight) ?(cli_lang_override = false)
    ?(cli_theme_override = false) ?(tz_offset_sec = 0) ?(wall_unix = 0.0)
    ?(tui_version = "") ?(tui_commit = None)
    ?(auth_session = Rbac.Probing_health) () =
  let viewport = { cols = max 0 cols; rows = max 0 rows } in
  let breakpoint = classify_viewport viewport in
  let last_wall_unix =
    if Float.is_finite wall_unix && wall_unix > 0.0 then wall_unix else 0.0
  in
  {
    epoch = Epoch.initial;
    viewport;
    breakpoint;
    lang;
    theme_preset;
    cli_lang_override;
    cli_theme_override;
    tz_offset_sec;
    tui_version;
    tui_commit;
    nav =
      {
        workspace = Nav.Pulse;
        inspector = None;
        inspector_return = None;
        workspace_return_stack = [];
        overlay = None;
        pane_index = 0;
        pre_zoom_pane_index = None;
        zoomed = false;
        filter_focused = false;
        sidebar_open = None;
        sidebar_focused = false;
        sidebar_cursor = 0;
        sidebar_scroll = 0;
        collapsed_sidebar_sections = [];
        sidebar_width_delta = 0;
        split_ratio_delta = 0.0;
        inspector_scroll_offset = 0;
        inspector_fold = Fold_compact;
        detail_payload_fold = Fold_expanded;
        keeper_detail_scroll_offset = 0;
        json_scroll_offset = 0;
        help_scroll_offset = 0;
        help_filter_query = "";
        queue_scroll_offset = 0;
        dialog_scroll_offset = 0;
        palette_scroll_offset = 0;
        modal_edit_cursor = 0;
        return_overlay = None;
      };
    freshness =
      {
        observer = Health.Connecting;
        fleet = Health.Connecting;
        view_stream = None;
        last_observer_cursor = None;
        last_wall_unix;
        last_mono = Clock.Mono.zero;
        server_offline = false;
      };
    server_identity =
      {
        health = None;
        workspace = None;
        observer_instance_id = None;
        observer_version = None;
        observer_commit = None;
        mismatch_state = Mismatch_none;
        last_mismatch_epoch = None;
        autostart_attempted = false;
        start_failure = None;
      };
    auth_session;
    last_auth_recheck_mono = None;
    server_starting = None;
    attention = Attention.empty;
    incidents = Incidents.empty;
    unknown_observation_topics = String_set.empty;
    drafts = Drafts.empty;
    chat_origin = (if Rbac.is_authenticated auth_session then Some (auth_session, None) else None);
    fleet = Fleet_roster.set_wall_unix last_wall_unix Fleet_state.empty;
    keeper_context = Keeper_context_store.empty;
    keeper_changes = Keeper_changes_store.empty;
    work = Work_store.empty;
    knowledge = Knowledge_state.empty;
    runtime = Runtime_state.empty;
    infra = Infra_store.empty;
    config = Config_store.empty;
    account = Account_store.empty;
    personal_keepers = Personal_keepers_store.empty;
    personal_memory = Personal_memory_store.empty;
    palette = { mode = Palette_commands; query = ""; selected = 0 };
    global_search = Global_search_store.empty;
    inline_modal = None;
    held_verification_reason = None;
    direct_attempt = None;
    image_inspector = None;
    discord_replies = Discord_reply_store.empty;
    ask_modal = None;
    ask_drafts = Ask_draft_map.empty;
    toast = None;
    quit_armed_at = None;
    keeper_stop_armed = None;
    unbind_armed = None;
    typing_guard = Typing_guard.released;
    answer_guard = Answer_guard.start;
    keeper_resume_op_ids = [];
    keeper_lifecycle_seq = 1;
    modal_submission_seq = 1;
    mouse_selection = No_selection;
    terminal_focused = true;
  }

let active_inspector m = m.nav.inspector

let tools_keeper_names m =
  List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) (Fleet_state.keepers_list m.fleet)

let tools_surface_keeper m =
  Runtime_skills_store.selected_tools_surface_keeper ~keeper_names:(tools_keeper_names m) m.runtime

let step_tools_surface_keeper ~delta m =
  let runtime, _ =
    Runtime_skills_store.step_tools_surface_keeper ~keeper_names:(tools_keeper_names m) ~delta m.runtime
  in
  {m with runtime}

let inspected_tool_backend m =
  match active_inspector m with
  | Some (Nav.Tool_inspector name) -> Some (Runtime_tools_store.tool_backend ~name m.runtime)
  | None | Some (Nav.Skill_inspector _ | Nav.Verification_inspector _
                | Nav.Exact_run_inspector _ | Nav.File_inspector _) -> None

let active_machine_view m =
  if
    Nav.equal_workspace m.nav.workspace Nav.Runtime
    && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_addons_browser
    && Option.is_none m.nav.overlay
    && Option.is_none (active_inspector m)
    && m.runtime.addon_view = Installations
    && not (equal_breakpoint m.breakpoint Micro)
    && not m.freshness.server_offline
    && m.server_identity.mismatch_state = Mismatch_none
    && Rbac.is_allowed m.auth_session Rbac.Machine_play
  then m.runtime.machine_view
  else None

let drawer_queue ~keeper m =
  let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
  let server_ids =
    queue.operations
    |> List.fold_left (fun ids (row : Wire_chat_operations.chat_operation) ->
         Fleet_state.String_set.add (Keeper_chat_operation.Operation_id.to_string row.id) ids) Fleet_state.String_set.empty
  in
  let remaining = Drafts.pending_txs_for_keeper ~keeper m.drafts
    |> List.filter (fun (tx : Drafts.pending_message) ->
         match tx.state with
         | Drafts.Delivered -> false
         | Drafts.Queued | Drafts.Sending | Drafts.Pending_processing
         | Drafts.Confirming_delivery | Drafts.Interrupting | Drafts.No_operation_record | Drafts.Failed_retryable _ ->
             not (Fleet_state.String_set.mem
               (Option.value tx.operation_id ~default:tx.request_id) server_ids))
  in
  queue, remaining

let wardrobe_target ~keeper m : Wire_wardrobe.target option =
  Option.map (fun (ws : Wire_common.workspace_identity) ->
    { Wire_wardrobe.keeper; workspace = ws.base_path }) m.server_identity.workspace

let selected_keeper_name m =
  let explicit =
    Option.bind m.fleet.selected_keeper (fun s ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed)
  in
  let filter_empty = String.equal (String.trim m.fleet.filter_query) "" in
  match explicit with
  | Some name
    when filter_empty
         && (m.nav.zoomed
             || Option.is_some (Fleet_state.find_keeper ~name m.fleet)) ->
      Some name
  | Some _ | None -> (
      match Fleet_roster.selected_keeper_summary m.fleet with
      | Some k -> Some k.name
      | None -> if filter_empty then explicit else None)

let target_keeper m =
  match m.drafts.active_keeper with
  | Some k when not (String.equal (String.trim k) "") -> Some (String.trim k)
  | Some _ | None -> selected_keeper_name m

let target_keeper_key m =
  Option.value (target_keeper m) ~default:(Drafts.target_keeper_key m.drafts)

let is_personal_keepers_mode m =
  Nav.equal_keepers_fleet_mode m.fleet.fleet_mode Nav.Fleet_personal

let shows_personal_keepers m =
  Nav.equal_workspace m.nav.workspace Nav.Keepers && is_personal_keepers_mode m

let can_zoom_current_view m =
  if
    is_too_small_viewport m.viewport
    || equal_breakpoint m.breakpoint Micro
    || Option.is_some m.nav.overlay
  then false
  else
    match active_inspector m with
    | Some _ -> false
    | None -> (
        match m.nav.workspace with
        | Nav.Keepers ->
            (not (is_personal_keepers_mode m))
            && Option.is_some (selected_keeper_name m)
        | Nav.Knowledge -> true
        | Nav.Work -> (
            match m.work.active_tab with
            | Nav.Work_pipeline
            | Nav.Work_tasks
            | Nav.Work_schedules
            | Nav.Work_harness ->
                true
            | Nav.Work_inbox -> (
                match m.work.inbox_subview with
                | Work_store.Inbox_rules -> true
                | Work_store.Inbox_history -> false
                | Work_store.Inbox_queue ->
                    Option.is_some
                      (Attention.current_filtered_item ~query:m.work.filter_query
                         m.attention))
            | Nav.Work_candle_scorecard -> false)
        | Nav.Runtime -> (
            match m.runtime.active_tab with
            | Nav.Runtime_tools_usage -> (
                match m.runtime.tools_subview with
                | Runtime_state.Tools_keeper_skills
                | Runtime_state.Tools_quality_gate
                | Runtime_state.Tools_prompts_presets ->
                    true
                | Runtime_state.Tools_usage_calls
                | Runtime_state.Tools_catalog_tree ->
                    false)
            | Nav.Runtime_addons_browser -> m.runtime.addon_view <> Browser
            | Nav.Runtime_models
            | Nav.Runtime_job_runs
            | Nav.Runtime_efficiency_spend
            | Nav.Runtime_connectors ->
                false)
        | Nav.Infra -> (
            match m.infra.active_tab with
            | Nav.Infra_sandboxes
            | Nav.Infra_repos_changes
            | Nav.Infra_activity_logs
            | Nav.Infra_code ->
                true)
        | Nav.Pulse -> false)

let is_zoomed_active m = m.nav.zoomed && can_zoom_current_view m

let target_keeper_for_lifecycle m =
  match active_inspector m with
  | Some _ -> target_keeper m
  | None -> (
      match m.nav.workspace with
      | Nav.Keepers -> (
          match m.fleet.selected_collapsed_company with
          | Some _
            when Nav.equal_keepers_fleet_mode m.fleet.fleet_mode
                   Nav.Fleet_companies
                 && m.nav.pane_index = 0
                 && not (is_zoomed_active m) ->
              None
          | Some _ | None -> selected_keeper_name m)
      | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra ->
          target_keeper m)

let pulse_panes m =
  if Attention.is_empty m.attention then
    [ Pulse_companies; Pulse_goals; Pulse_world ]
  else [ Pulse_attention; Pulse_companies; Pulse_goals; Pulse_world ]

let active_pulse_pane m =
  let panes = pulse_panes m in
  let idx = Text_util.clamp_index (List.length panes) m.nav.pane_index in
  match List.nth_opt panes idx with
  | Some p -> p
  | None -> Pulse_companies

let is_in_keeper_chat m =
  (not (is_personal_keepers_mode m))
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
  && Option.is_some (selected_keeper_name m)
  && (m.nav.pane_index >= 1 || is_zoomed_active m)

let uses_keeper_split ~width m =
  (equal_breakpoint m.breakpoint Wide || equal_breakpoint m.breakpoint Standard)
  && width >= 104 && not (is_zoomed_active m)

let composer_mode m =
  if
    Drafts.is_focused m.drafts
    || Drafts.is_voice_active m.drafts
    || Drafts.current_draft_is_multiline m.drafts
  then Expanded_multiline
  else
    match m.breakpoint with
    | Wide | Standard -> Collapsed_bar
    | Compact | Micro ->
        let keeper = Drafts.target_keeper_key m.drafts in
        let has_tx =
          Drafts.has_active_tx_for ~keeper m.drafts
          || Fleet_turns.has_active_chat_stream ~keeper m.fleet
          || Option.is_some (Fleet_state.active_turn_for ~keeper m.fleet)
        in
        if
          (not (Drafts.has_non_empty_draft m.drafts))
          && (not (is_in_keeper_chat m))
          && not has_tx
        then Auto_folded_pill
        else Collapsed_bar

let keeper_dive_focused m =
  is_zoomed_active m
  && Option.is_none (active_inspector m)
  && Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Option.is_some (selected_keeper_name m)

let tool_approval_markdown ~lang (approval : Wire_approvals.held_tool_approval) =
  match approval.because with
  | Some reason when not (String.equal (String.trim reason) "") ->
      let label = Say.resolve lang (Say.make ~ko:"요청 사유" ~en:"Reason") in
      approval.question ^ "\n\n**" ^ label ^ "**\n\n" ^ reason
  | Some _ | None -> approval.question

let with_toast ~now ?duration_s ?(tag = Toast_generic) ~level message m =
  let eff_duration =
    match duration_s with
    | Some d -> d
    | None -> (
        match level with
        | Toast_error -> 7.0
        | Toast_info | Toast_success | Toast_warning -> 4.0)
  in
  (* Do not let a transient Toast_info silently clobber an active, unexpired
     Toast_error so critical failure notices remain readable. *)
  let keep_existing_error =
    match m.toast, level with
    | Some existing, Toast_info ->
        (match existing.level with
         | Toast_error -> Clock.Mono.compare now existing.expires_at < 0
         | Toast_info | Toast_success | Toast_warning -> false)
    | Some _, (Toast_success | Toast_warning | Toast_error) | None, _ -> false
  in
  if keep_existing_error then m
  else
    let expires_at = Clock.Mono.after_s now eff_duration in
    { m with toast = Some { message; level; tag; expires_at } }

let with_incident ~source ~summary ~detail ~status m =
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source ~summary
      ~detail ~status m.incidents
  in
  { m with incidents }

let expire_toast ~now m =
  match m.toast with
  | None -> m
  | Some t ->
      if Clock.Mono.compare now t.expires_at >= 0 then { m with toast = None }
      else m

let rebuild_attention m =
  let attention =
    Attention.rebuild
      ~asks:(Work_store.asks_list m.work)
      ~tool_approvals:(Work_store.tool_approvals_list m.work)
      ~gate_pending:(Work_store.gate_pending_list m.work)
      ~goals:(Work_store.awaiting_confirmation_goals m.work)
      m.attention
  in
  let attention =
    if
      Option.is_none m.nav.inspector
      && Nav.equal_workspace m.nav.workspace Nav.Work
      && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
    then Attention.sync_selection ~query:m.work.filter_query attention
    else attention
  in
  let attention_names =
    List.fold_left
      (fun acc (entry : Attention.entry) ->
        match entry.keeper with
        | Some name -> Fleet_state.String_set.add name acc
        | None -> acc)
      Fleet_state.String_set.empty attention.items
  in
  let fleet = Fleet_roster.set_attention_names attention_names m.fleet in
  { m with attention; fleet }

let mark_all_answers_stale m =
  {
    m with
    fleet = Fleet_transcript_view.mark_stale_all m.fleet;
    keeper_context = Keeper_context_store.mark_stale_all m.keeper_context;
    keeper_changes = Keeper_changes_store.mark_stale_all m.keeper_changes;
    work = Work_store.mark_stale_all m.work;
    knowledge = Knowledge_store.mark_stale_all m.knowledge;
    runtime = Runtime_store.mark_stale_all ~now:m.freshness.last_mono m.runtime;
    infra = Infra_store.mark_stale_all m.infra;
    config = Config_store.mark_stale_all m.config;
    account = Account_store.mark_stale m.account;
    personal_keepers = Personal_keepers_store.mark_stale m.personal_keepers;
  }

let mark_all_domains_stale m =
  let m = mark_all_answers_stale m in
  {
    m with
    keeper_context = Keeper_context_store.close_opened m.keeper_context;
    work = Work_store.close_opened m.work;
    knowledge = Knowledge_documents_store.clear_pending_artifact_revision m.knowledge;
    runtime = { m.runtime with pending_addon_decl_path = None };
  }

let selected_sandbox_keeper m =
  Infra_store.selected_sandbox_keeper ~fleet:m.fleet m.infra

let expected_workspace_of (m : t) : Wire_common.expected_workspace option =
  match m.server_identity.workspace with
  | Some ws -> Some { base_path = ws.base_path; masc_root = ws.masc_root }
  | None -> None

let sync_runtime_companies_if_needed (m : t) =
  match Observed.to_option m.fleet.keepers with
  | Some ks when ks <> [] -> Runtime_spend_store.sync_keeper_companies ks m.runtime
  | Some _ | None -> m.runtime
