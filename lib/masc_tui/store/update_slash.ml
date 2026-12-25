open Masc_tui_core
open Masc_tui_keymap
open Update_action_reads
open Update_action_steps

(* A workspace this session may not read still opens, and its screen says so. *)
let opens_a_workspace : Slash.parsed -> bool = function
  | Pulse | Work | Knowledge | Keepers | Runtime | Infra -> true
  | Keeper _ | Model | Config _ | Account | Incidents | Jump | Voice | Attach _ | Detach _
  | Paste_image | Play _ | Stop | Page _ | Btw _ | Discord_reply | Wake _ | Up _ | Resume _
  | Pause _ | Down _ | Queue | Context | Ctl _ | Gate _ | Exec _ | Skill _ | Prompt _
  | Preset _ | Addon _ | Browser _ | Tools _ | Clear | Theme _ | Lang _ | Help | Restart
  | Quit | Music _ | Score _ ->
      false

let run ~now (m : Model.t) (cmd : Slash.parsed) =
  let on_keeper act ~cmd arg =
    match resolve_slash_lifecycle_keeper m arg with
    | Some name -> act ~now ~name m
    | None -> missing_lifecycle_keeper_usage ~now ~cmd m
  in
  match cmd with
  | Discord_reply -> Update_slash_chat.discord_reply ~now m
  | Pulse -> Nav_jump.switch_workspace m Nav.Pulse
  | Work -> Nav_jump.switch_workspace m Nav.Work
  | Knowledge -> Nav_jump.switch_workspace m Nav.Knowledge
  | Keepers -> Nav_jump.switch_workspace m Nav.Keepers
  | Runtime -> Nav_jump.switch_workspace m Nav.Runtime
  | Infra -> Nav_jump.switch_workspace m Nav.Infra
  | Keeper None -> Palette_search.open_palette m Model.Palette_keepers
  | Keeper (Some name) ->
      Nav_jump.jump_to_keeper ~preserve_return:false ~tab:Nav.Keeper_chat m name
  | Model -> open_models m
  | Config None -> Nav_open.open_global_settings m
  | Config (Some query) -> Nav_open.open_global_settings ~search_query:query m
  | Account -> Nav_open.open_overlay m Nav.Account
  | Incidents -> Nav_open.open_incidents m
  | Jump -> Attention_answers.teleport_blocked ~now m
  | Voice -> Voice_toggle.toggle_voice ~now m
  | Attach raw_path -> Update_slash_chat.attach ~now m raw_path
  | Detach which -> Update_slash_chat.detach ~now m which
  | Paste_image -> Update_slash_chat.paste_image ~now m
  | Play arg_opt -> Update_slash_chat.play ~now m arg_opt
  | Stop -> (m, [ Cmd.Stop_media_playback ])
  | Page { page; target } -> Update_slash_chat.page ~now m ~page ~target
  | Btw prompt -> Chat_submit.start_btw_query ~now ~prompt m
  | Wake arg -> on_keeper dispatch_keeper_smart_wake ~cmd:"/wake" arg
  | Up arg -> on_keeper dispatch_keeper_up ~cmd:"/up" arg
  | Resume arg -> on_keeper dispatch_keeper_resume ~cmd:"/resume" arg
  | Pause arg -> on_keeper dispatch_keeper_pause ~cmd:"/pause" arg
  | Down arg -> on_keeper dispatch_keeper_shutdown ~cmd:"/down" arg
  | Queue -> Nav_open.open_overlay m (Nav.Queue_context Nav.Drawer_queue)
  | Context -> Nav_open.open_overlay m (Nav.Queue_context Nav.Drawer_context)
  | Ctl { action; target } -> Update_slash_keeper.ctl ~now m ~action ~target
  | Gate gate_act -> Update_slash_keeper.gate ~now m gate_act
  | Exec { tool_name; args_json } -> Update_slash_keeper.exec ~now m ~tool_name ~args_json
  | Skill act -> Update_slash_keeper.skill ~now m act
  | Prompt act -> Update_slash_keeper.prompt ~now m act
  | Preset act -> Update_slash_keeper.preset ~now m act
  | Addon act -> Update_slash_lanes.addon ~now m act
  | Browser act -> Update_slash_lanes.browser ~now m act
  | Tools mode -> apply_slash_tools ~now mode m
  | Clear -> Update_slash_chat.clear ~now m
  | Theme opt -> Update_slash_chat.theme ~now m opt
  | Lang opt -> Update_slash_chat.lang ~now m opt
  | Help -> Nav_open.open_overlay m Nav.Help
  | Restart -> (m, [ Cmd.Restart_tui ])
  | Quit -> (m, [ Cmd.Quit Exit_reason.Quit_key ])
  | Music action ->
      let program =
        match action with
        | Music_workbench -> Cmd.Music_workbench
        | Music_open_file path -> Cmd.Music_open_file path
        | Music_import_midi path -> Cmd.Music_import_midi path
      in
      (m, [ Cmd.Open_terminal_program program ])
  | Score index -> Update_slash_chat.score ~now m index

let execute ~now (m : Model.t) cmd =
  let verdict =
    if opens_a_workspace cmd then Rbac.Allowed
    else Rbac_policy.decide_slash_parsed m.auth_session cmd
  in
  match verdict with
  | Denied reason -> rbac_denied_toast ~now reason m
  | Allowed -> run ~now m cmd

let submit ~now (m : Model.t) cmd =
  let drafts = m.drafts |> Drafts.clear_current_draft_text |> Drafts.set_focus false in
  execute ~now { m with drafts } cmd

let refusal : Slash.parse_error -> Say.t = function
  | Not_a_slash_command | Empty_command ->
      Say.make ~ko:"슬래시 명령어를 입력하세요" ~en:"Enter a slash command"
  | Unknown_command name ->
      Say.make ~ko:("알 수 없는 명령어: " ^ name) ~en:("Unknown command: " ^ name)
  | Unexpected_argument { command; arg } ->
      Say.make
        ~ko:(Printf.sprintf "%s 명령은 인자(%s)를 받지 않습니다" command arg)
        ~en:(Printf.sprintf "%s takes no argument (%s)" command arg)
  | Invalid_argument { command; expected; got } ->
      Say.make
        ~ko:(Printf.sprintf "%s 잘못된 인자 %s (기대: %s)" command got expected.ko)
        ~en:(Printf.sprintf "Invalid %s argument %s (expected: %s)" command got expected.en)

let submit_text ~now (m : Model.t) text =
  match Slash.parse text with
  | Ok cmd -> submit ~now m cmd
  | Error err -> (Model.with_toast ~now ~level:Model.Toast_warning (refusal err) m, [])
