open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_modals
open Update_action_steps

let closed (m : Model.t) = { m with nav = { m.nav with overlay = None } }

let slash_command ~now (m : Model.t) (spec : Slash.spec) =
  match spec.id with
  | Cmd_btw -> Nav_forms.open_inline_modal m Nav.Btw_query
  | Cmd_exec ->
      Nav_forms.open_inline_modal m
        (Nav.Tool_execute_form { tool_name = None; args_json = "{}" })
  | Cmd_preset -> Update_slash.execute ~now m (Slash.Preset Slash.Preset_list)
  | Cmd_ctl | Cmd_gate | Cmd_skill | Cmd_prompt | Cmd_addon | Cmd_browser ->
      (* These say nothing without an argument: it is typed in the composer. *)
      let drafts =
        m.drafts |> Drafts.set_current_text (spec.name ^ " ") |> Drafts.set_focus true
      in
      ({ m with drafts }, [])
  | Cmd_pulse | Cmd_work | Cmd_knowledge | Cmd_keepers | Cmd_runtime | Cmd_infra | Cmd_keeper
  | Cmd_model | Cmd_config | Cmd_incidents | Cmd_jump | Cmd_voice | Cmd_attach | Cmd_detach
  | Cmd_paste_image | Cmd_play | Cmd_stop | Cmd_page | Cmd_music | Cmd_discord_reply | Cmd_wake
  | Cmd_up | Cmd_resume | Cmd_pause | Cmd_down | Cmd_queue | Cmd_context | Cmd_tools | Cmd_clear
  | Cmd_theme | Cmd_lang | Cmd_account | Cmd_help | Cmd_restart | Cmd_quit -> (
      match Slash.parse spec.name with
      | Ok cmd -> Update_slash.execute ~now m cmd
      | Error _ -> (m, []))

(* Zoomed when the detail pane would not fit beside the list. *)
let dive_sandbox (m : Model.t) keeper =
  let infra =
    m.infra
    |> Infra_store.set_tab Nav.Infra_sandboxes
    |> Infra_store.select_sandbox_by_keeper ~fleet:m.fleet keeper
  in
  let there = { m with infra } in
  let nav =
    {
      there.nav with
      workspace = Nav.Infra;
      inspector = None;
      inspector_return = None;
      overlay = None;
      zoomed = false;
    }
  in
  let zoomed = not (Pane_layout.detail_visible { there with nav }) in
  Nav_jump.jump_to_workspace ~pane_index:1 ~zoomed ~return_from:m there Nav.Infra

let choose ~now ~press (m : Model.t) : Palette_search.palette_action -> _ = function
  | Pal_keymap_action action -> press m action
  | Pal_slash_spec spec -> slash_command ~now m spec
  | Pal_keeper_lifecycle { keeper; op } -> (
      match op with
      | Op_wake_or_online -> dispatch_keeper_smart_wake ~now ~name:keeper m
      | Op_pause -> dispatch_keeper_pause ~now ~name:keeper m
      | Op_resume -> dispatch_keeper_resume ~now ~name:keeper m
      | Op_shutdown -> open_keeper_lifecycle_modal m ~keeper ~default_action:"shutdown")
  | Pal_menu_target target -> Nav_open.navigate_menu_target m target
  | Pal_dive_keeper name ->
      Nav_jump.jump_to_keeper ~preserve_return:true ~tab:Nav.Keeper_chat m name
  | Pal_select_company company ->
      let fleet = Fleet_roster.set_filter company m.fleet in
      Nav_jump.switch_workspace { m with fleet } Nav.Keepers
  | Pal_dive_goal id -> Nav_jump.jump_to_goal ~zoomed:true ~return_from:m m id
  | Pal_dive_task id -> Nav_jump.jump_to_task ~zoomed:true ~return_from:m m id
  | Pal_dive_thread id -> Nav_jump.jump_to_knowledge_thread ~return_from:m m id
  | Pal_dive_wiki slug -> Nav_jump.jump_to_knowledge_wiki ~return_from:m m slug
  | Pal_dive_sandbox keeper -> dive_sandbox m keeper
  | Pal_open_infra_sandboxes pool ->
      let infra =
        m.infra |> Infra_store.set_tab Nav.Infra_sandboxes |> Infra_store.set_filter pool
      in
      Nav_jump.switch_workspace { m with infra } Nav.Infra
  | Pal_open_setting { full_key; tab } ->
      let config =
        m.config
        |> Config_store.set_target Wire_config.Target_runtime
        |> Config_store.set_tab tab
        |> Config_store.set_search_query full_key
      in
      Nav_open.open_overlay { m with config } (Nav.Settings config.active_tab)

let highlighted (m : Model.t) lines =
  List.nth_opt lines (Text_util.clamp_index (List.length lines) m.palette.selected)

let confirm ~now ~press (m : Model.t) =
  match m.palette.mode with
  | Palette_commands -> (
      match highlighted m (Palette_search.palette_entries m) with
      | Some entry -> choose ~now ~press (closed m) entry.action
      | None -> (closed m, []))
  | Palette_keepers -> (
      match highlighted m (Palette_search.palette_filtered_keepers m) with
      | Some keeper ->
          Nav_jump.jump_to_keeper ~preserve_return:true ~tab:Nav.Keeper_chat (closed m)
            keeper.name
      | None -> (closed m, []))
  | Palette_discord_replies { workspace; _ } -> (
      match List.nth_opt (Palette_search.palette_discord_sources m) m.palette.selected with
      | Some { target = { keeper; chat_id; origin }; _ } ->
          Nav_forms.open_inline_modal m
            (Nav.Discord_reply_form
               {
                 keeper;
                 chat_id;
                 guild_id = origin.guild_id;
                 channel_id = origin.channel_id;
                 message_id = origin.original_message_id;
                 workspace_base_path = workspace.base_path;
                 workspace_masc_root = workspace.masc_root;
               })
      | None -> (m, []))
