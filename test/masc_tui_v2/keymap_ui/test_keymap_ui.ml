module Nav = Masc_tui_core.Nav
module Observed = Masc_tui_core.Observed
module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Clock = Masc_tui_core.Clock
module Format_val = Masc_tui_core.Format_val
module Glyph = Masc_tui_core.Glyph
module Attr = Masc_tui_term.Attr
module Cell_grid = Masc_tui_term.Cell_grid
module Grapheme = Masc_tui_term.Grapheme
module Input = Masc_tui_term.Input_decoder
module Presenter = Masc_tui_term.Presenter
module Keymap = Masc_tui_keymap.Keymap
module Slash = Masc_tui_keymap.Slash
module Layout = Masc_tui_ui.Layout
module Card = Masc_tui_ui.Card
module Chart = Masc_tui_ui.Chart
module Memory_charts = Masc_tui_ui.Memory_charts
module Table = Masc_tui_ui.Table
module Code_lexer = Masc_tui_ui.Code_lexer
module Diff = Masc_tui_ui.Diff
module Json_tree = Masc_tui_ui.Json_tree
module Markdown = Masc_tui_ui.Markdown
module Markdown_source = Masc_tui_ui.Markdown_source
module Form = Masc_tui_ui.Form
module Composer = Masc_tui_ui.Composer
module Composer_line = Masc_tui_ui.Composer_line

let key_ev ?(ctrl = false) ?(alt = false) ?(shift = false) key : Input.key_event =
  { key; mods = { ctrl; alt; shift } }

let char_ev ?(ctrl = false) ?(alt = false) ?(shift = false) c =
  key_ev ~ctrl ~alt ~shift (Input.Char (String.make 1 c))

let grid_row_text (grid : Cell_grid.t) ~y =
  let buf = Buffer.create (Cell_grid.cols grid) in
  for x = 0 to Cell_grid.cols grid - 1 do
    let cell = Cell_grid.get grid ~x ~y in
    match cell.glyph with
    | Cell_grid.Empty -> Buffer.add_char buf ' '
    | Cell_grid.Ascii ch -> Buffer.add_char buf ch
    | Cell_grid.Braille mask -> Buffer.add_string buf (Cell_grid.braille_utf8 mask)
    | Cell_grid.Utf8 s -> Buffer.add_string buf s
    | Cell_grid.Continuation -> ()
  done;
  Buffer.contents buf

let contains_sub ~needle ~haystack =
  let n = String.length needle and h = String.length haystack in
  if n = 0 then true
  else if n > h then false
  else
    let rec loop i =
      if i + n > h then false
      else if String.equal (String.sub haystack i n) needle then true
      else loop (i + 1)
    in
    loop 0

(* --- 1. Keymap Tests --- *)

let test_keymap_no_collisions () =
  let cols = Keymap.collisions () in
  Alcotest.(check int) "zero collisions across all scopes" 0 (List.length cols)

let test_keymap_ctrl_k_never_approves () =
  let all_focuses =
    [
      Nav.Global;
      Nav.Workspace_focused Nav.Pulse;
      Nav.Workspace_focused Nav.Work;
      Nav.Inspector_focused (Nav.Verification_inspector "v-1");
      Nav.Composer_focused;
      Nav.Ask_choice_focused;
      Nav.Approval_strip_focused;
      Nav.Overlay_focused Nav.Palette;
    ]
  in
  let ctrl_k = char_ev ~ctrl:true 'k' in
  List.iter
    (fun focus ->
      List.iter
        (fun approval_strip_active ->
          let scope_chain =
            Keymap.scope_chain_of_focus ~approval_strip_active focus
          in
          match Keymap.dispatch ~scope_chain ctrl_k with
          | Some Keymap.Open_palette -> ()
          | Some Keymap.Fast_approve_top ->
              Alcotest.fail "Ctrl+K must NEVER dispatch Fast_approve_top"
          | Some _ | None ->
              Alcotest.fail "Ctrl+K must dispatch Open_palette everywhere")
        [ false; true ])
    all_focuses

let test_keymap_retired_p_v_and_vt100_safety () =
  let all_focuses =
    [
      Nav.Global;
      Nav.Workspace_focused Nav.Pulse;
      Nav.Workspace_focused Nav.Keepers;
      Nav.Ask_choice_focused;
      Nav.Approval_strip_focused;
      Nav.Composer_focused;
      Nav.Overlay_focused Nav.Help;
    ]
  in
  List.iter
    (fun focus ->
      let scope_chain =
        Keymap.scope_chain_of_focus ~approval_strip_active:true focus
      in
      Alcotest.(check bool) "bare p never triggers legacy Palette" true
        (not
           (Option.equal Keymap.equal_action (Some Keymap.Open_palette)
              (Keymap.dispatch ~scope_chain (char_ev 'p'))));
      Alcotest.(check bool) "bare v never triggers legacy Voice PTT" true
        (not
           (Option.equal Keymap.equal_action (Some Keymap.Voice_ptt_toggle)
              (Keymap.dispatch ~scope_chain (char_ev 'v'))));
      Alcotest.(check bool) "Ctrl+I unbound (VT100 Tab)" true
        (Option.is_none (Keymap.dispatch ~scope_chain (char_ev ~ctrl:true 'i')));
      Alcotest.(check bool) "Ctrl+M unbound (VT100 Enter)" true
        (Option.is_none (Keymap.dispatch ~scope_chain (char_ev ~ctrl:true 'm')));
      Alcotest.(check bool) "Ctrl+H unbound (VT100 Backspace)" true
        (Option.is_none (Keymap.dispatch ~scope_chain (char_ev ~ctrl:true 'h'))))
    all_focuses

let test_keymap_scopes_and_3_tiers () =
  (* Bare 1..6 ALWAYS switches workspaces (even in Ask_choice_focused), while
     a..d answers Ask choices without hijacking workspace navigation. *)
  let ws_chain = Keymap.scope_chain_of_focus (Nav.Workspace_focused Nav.Pulse) in
  Alcotest.(check bool) "bare 4 -> Keepers" true
    (Option.equal Keymap.equal_action
       (Some (Keymap.Switch_workspace Nav.Keepers))
       (Keymap.dispatch ~scope_chain:ws_chain (char_ev '4')));
  let ask_chain = Keymap.scope_chain_of_focus Nav.Ask_choice_focused in
  Alcotest.(check bool) "bare b in Ask_choice -> Ask_select_choice 2" true
    (Option.equal Keymap.equal_action
       (Some (Keymap.Ask_select_choice 2))
       (Keymap.dispatch ~scope_chain:ask_chain (char_ev 'b')));
  Alcotest.(check bool) "Alt+b in Ask_choice -> Toggle_sidebar (escape hatch)" true
    (Option.equal Keymap.equal_action
       (Some Keymap.Toggle_sidebar)
       (Keymap.dispatch ~scope_chain:ask_chain (char_ev ~alt:true 'b')));
  Alcotest.(check bool) "bare 2 in Ask_choice -> Work workspace (no hijack)" true
    (Option.equal Keymap.equal_action
       (Some (Keymap.Switch_workspace Nav.Work))
       (Keymap.dispatch ~scope_chain:ask_chain (char_ev '2')));
  Alcotest.(check bool) "Ctrl+2 in Ask_choice -> Work workspace" true
    (Option.equal Keymap.equal_action
       (Some (Keymap.Switch_workspace Nav.Work))
       (Keymap.dispatch ~scope_chain:ask_chain (char_ev ~ctrl:true '2')));
  Alcotest.(check bool) "F6 -> Infra" true
    (Option.equal Keymap.equal_action
       (Some (Keymap.Switch_workspace Nav.Infra))
       (Keymap.dispatch ~scope_chain:ask_chain (key_ev (Input.Function 6))));
  (* Y/N only active when approval strip active; Composer does not hijack bare Y/N *)
  Alcotest.(check bool) "Y inactive without strip" true
    (Option.is_none (Keymap.dispatch ~scope_chain:ws_chain (char_ev 'Y')));
  let strip_ws_chain =
    Keymap.scope_chain_of_focus ~approval_strip_active:true
      (Nav.Workspace_focused Nav.Pulse)
  in
  Alcotest.(check bool) "Y approves with strip" true
    (Option.equal Keymap.equal_action (Some Keymap.Fast_approve_top)
       (Keymap.dispatch ~scope_chain:strip_ws_chain (char_ev 'Y')));
  Alcotest.(check bool) "N denies with strip" true
    (Option.equal Keymap.equal_action (Some Keymap.Fast_deny_top)
       (Keymap.dispatch ~scope_chain:strip_ws_chain (char_ev 'N')));
  let comp_strip_chain =
    Keymap.scope_chain_of_focus ~approval_strip_active:true Nav.Composer_focused
  in
  Alcotest.(check bool) "bare Y types in Composer" true
    (Option.is_none (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev 'Y')));
  Alcotest.(check bool) "Alt+Y approves in Composer when strip active" true
    (Option.equal Keymap.equal_action (Some Keymap.Fast_approve_top)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~alt:true 'y')));
  (* Universal Ctrl chords & Composer chords & Esc never quits *)
  Alcotest.(check bool) "Ctrl+G in Composer" true
    (Option.equal Keymap.equal_action (Some Keymap.Open_keeper_switcher)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~ctrl:true 'g')));
  Alcotest.(check bool) "Ctrl+W kill word in Composer" true
    (Option.equal Keymap.equal_action (Some Keymap.Composer_kill_word)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~ctrl:true 'w')));
  Alcotest.(check bool) "Ctrl+J newline in Composer" true
    (Option.equal Keymap.equal_action (Some Keymap.Composer_newline)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~ctrl:true 'j')));
  Alcotest.(check bool) "Shift+Enter newline in Composer" true
    (Option.equal Keymap.equal_action (Some Keymap.Composer_newline)
       (Keymap.dispatch ~scope_chain:comp_strip_chain
          (key_ev ~shift:true Input.Enter)));
  Alcotest.(check bool) "Enter queues a follow-up in Composer (never steers)"
    true
    (Option.equal Keymap.equal_action (Some Keymap.Submit_followup)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (key_ev Input.Enter)));
  Alcotest.(check bool) "Ctrl+Enter steers in Composer" true
    (Option.equal Keymap.equal_action (Some Keymap.Submit_steer)
       (Keymap.dispatch ~scope_chain:comp_strip_chain
          (key_ev ~ctrl:true Input.Enter)));
  Alcotest.(check bool) "Alt+Enter steers in Composer" true
    (Option.equal Keymap.equal_action (Some Keymap.Submit_steer)
       (Keymap.dispatch ~scope_chain:comp_strip_chain
          (key_ev ~alt:true Input.Enter)));
  Alcotest.(check bool) "Esc pops, never quits" true
    (Option.equal Keymap.equal_action (Some Keymap.Pop_back_or_close)
       (Keymap.dispatch ~scope_chain:ws_chain (key_ev Input.Escape)));
  Alcotest.(check bool) "Ctrl+Q quits" true
    (Option.equal Keymap.equal_action (Some Keymap.Quit_app)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~ctrl:true 'q')));
  Alcotest.(check bool) "Ctrl+Shift+Q does NOT quit" true
    (Option.is_none
       (Keymap.dispatch ~scope_chain:comp_strip_chain
          (char_ev ~ctrl:true ~shift:true 'q')));
  (* Modern accelerators *)
  Alcotest.(check bool) "Ctrl+, settings" true
    (Option.equal Keymap.equal_action (Some Keymap.Open_settings)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~ctrl:true ',')));
  Alcotest.(check bool) "F10 settings" true
    (Option.equal Keymap.equal_action (Some Keymap.Open_settings)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (key_ev (Input.Function 10))));
  Alcotest.(check bool) "F8 voice" true
    (Option.equal Keymap.equal_action (Some Keymap.Voice_ptt_toggle)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (key_ev (Input.Function 8))));
  Alcotest.(check bool) "Alt+V voice" true
    (Option.equal Keymap.equal_action (Some Keymap.Voice_ptt_toggle)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~alt:true 'v')));
  Alcotest.(check bool) "Ctrl+B toggles Left Navigation Sidebar" true
    (Option.equal Keymap.equal_action (Some Keymap.Toggle_sidebar)
       (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev ~ctrl:true 'b')));
  (* Keeper lifecycle W / D bindings: active in Screen_context, never hijack Composer or other screens *)
  let keeper_ctx_chain = Keymap.Screen_context :: ws_chain in
  Alcotest.(check bool) "W -> Keeper_wake_or_online in Screen_context" true
    (Option.equal Keymap.equal_action (Some Keymap.Keeper_wake_or_online)
       (Keymap.dispatch ~scope_chain:keeper_ctx_chain (char_ev 'W')));
  Alcotest.(check bool) "D -> Keeper_stop_armed in Screen_context" true
    (Option.equal Keymap.equal_action (Some Keymap.Keeper_stop_armed)
       (Keymap.dispatch ~scope_chain:keeper_ctx_chain (char_ev 'D')));
  Alcotest.(check bool) "W types in Composer (never triggers lifecycle)" true
    (Option.is_none (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev 'W')));
  Alcotest.(check bool) "D types in Composer (never triggers lifecycle)" true
    (Option.is_none (Keymap.dispatch ~scope_chain:comp_strip_chain (char_ev 'D')))

let test_help_filter () =
  let check_language lang =
    let groups = Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang in
    let results query = Keymap.filter_help_groups ~query groups in
    let entries query =
      results query |> List.concat_map (fun (g : Keymap.help_group) -> g.entries)
    in
    let finds query action =
      Alcotest.(check bool) ("find " ^ query) true
        (List.exists (fun (e : Keymap.help_entry) -> Keymap.equal_action action e.action)
           (entries query))
    in
    Alcotest.(check bool) "blank search keeps the shortcuts" true (results "   " = groups);
    finds "alt+m" Keymap.Open_settings;
    finds "/ACCOUNT" Keymap.Open_account;
    (match List.find_opt (fun (e : Keymap.help_entry) -> e.desc <> "") (entries "") with
     | Some e -> finds e.desc e.action
     | None -> Alcotest.fail "no shortcut with a description");
    Alcotest.(check bool) "unmatched search clears results" true
      (results "__no_such_shortcut_xyz__" = [])
  in
  List.iter check_language [ Say.Lang_ko; Say.Lang_en ]

(* --- Slash commands --- *)

let test_slash_commands () =
  let cases =
    [
      ("/account", Slash.Account);
      ("/pulse", Slash.Pulse);
      ("/work", Slash.Work);
      ("/knowledge", Slash.Knowledge);
      ("/keepers", Slash.Keepers);
      ("/runtime", Slash.Runtime);
      ("/infra", Slash.Infra);
      ("/keeper alpha", Slash.Keeper (Some "alpha"));
      ("/model", Slash.Model);
      ("/config cache_ttl", Slash.Config (Some "cache_ttl"));
      ("/incidents", Slash.Incidents);
      ("/jump", Slash.Jump);
      ("/voice", Slash.Voice);
      ("/play", Slash.Play None);
      ("/play 2", Slash.Play (Some "2"));
      ("/stop", Slash.Stop);
      ("/page 2", Slash.Page { page = 2; target = None });
      ("/page 3 spec.docx", Slash.Page { page = 3; target = Some "spec.docx" });
      ("/btw what failed?", Slash.Btw "what failed?");
      ("/discord-reply", Slash.Discord_reply);
      ("/wake", Slash.Wake None);
      ("/wake alpha", Slash.Wake (Some "alpha"));
      ("/up", Slash.Up None);
      ("/up alpha", Slash.Up (Some "alpha"));
      ("/boot alpha", Slash.Up (Some "alpha"));
      ("/resume alpha", Slash.Resume (Some "alpha"));
      ("/pause alpha", Slash.Pause (Some "alpha"));
      ("/down alpha", Slash.Down (Some "alpha"));
      ("/queue", Slash.Queue);
      ("/context", Slash.Context);
      ( "/ctl resume alpha",
        Slash.Ctl { action = Slash.Ctl_resume; target = Some "alpha" } );
      ("/ctl checkpoints", Slash.Ctl { action = Slash.Ctl_checkpoints; target = None });
      ("/gate mode manual", Slash.Gate (Slash.Gate_mode_set "manual"));
      ( "/gate external-mode auto_judge",
        Slash.Gate (Slash.Gate_external_mode_set "auto_judge") );
      ("/gate del-rule rule-1", Slash.Gate (Slash.Gate_rule_delete "rule-1"));
      ( "/gate approve-always appr-1",
        Slash.Gate (Slash.Gate_approve_always "appr-1") );
      ("/gate retry appr-1", Slash.Gate (Slash.Gate_retry "appr-1"));
      ( "/gate keeper-mode alpha yolo",
        Slash.Gate (Slash.Gate_keeper_mode_set { keeper = "alpha"; mode = "yolo" }) );
      ( "/gate ack-uncertain alpha cons-1",
        Slash.Gate
          (Slash.Gate_ack_uncertain { keeper = "alpha"; consume_id = "cons-1" }) );
      ("/gate restore-late", Slash.Gate Slash.Gate_restore_late);
      ("/exec masc_status", Slash.Exec { tool_name = "masc_status"; args_json = None });
      ( "/exec masc_board_list {\"limit\":5}",
        Slash.Exec
          { tool_name = "masc_board_list"; args_json = Some "{\"limit\":5}" } );
      ("/skill refresh", Slash.Skill Slash.Skill_refresh);
      ("/skill new", Slash.Skill Slash.Skill_new);
      ("/skill read ocaml-coding", Slash.Skill (Slash.Skill_read "ocaml-coding"));
      ("/skill edit ocaml-coding", Slash.Skill (Slash.Skill_edit "ocaml-coding"));
      ( "/skill delete ocaml-coding",
        Slash.Skill (Slash.Skill_delete "ocaml-coding") );
      ( "/prompt set system.greeting hello world",
        Slash.Prompt
          (Slash.Prompt_set
             { key = "system.greeting"; value = Some "hello world" }) );
      ( "/prompt clear system.greeting",
        Slash.Prompt (Slash.Prompt_clear "system.greeting") );
      ("/preset", Slash.Preset Slash.Preset_list);
      ("/preset list", Slash.Preset Slash.Preset_list);
      ("/preset show baseline", Slash.Preset (Slash.Preset_show "baseline"));
      ( "/preset save baseline prod snap",
        Slash.Preset
          (Slash.Preset_save { name = "baseline"; description = "prod snap" }) );
      ( "/preset create v2",
        Slash.Preset (Slash.Preset_create { name = Some "v2"; description = "" })
      );
      ("/preset restore baseline", Slash.Preset (Slash.Preset_restore "baseline"));
      ("/preset delete old", Slash.Preset (Slash.Preset_delete "old"));
      ( "/addon attach /tmp/manifest.toml run-1 {\"k\":1}",
        Slash.Addon
          (Slash.Addon_attach
             {
               manifest_path = "/tmp/manifest.toml";
               run_id = "run-1";
               binding_json = Some "{\"k\":1}";
             }) );
      ("/addon detach inst-1", Slash.Addon (Slash.Addon_detach "inst-1"));
      ("/addon observe inst-1", Slash.Addon (Slash.Addon_observe "inst-1"));
      ( "/addon act inst-1 {\"op\":\"ping\"}",
        Slash.Addon
          (Slash.Addon_act
             { instance_id = "inst-1"; action_json = Some "{\"op\":\"ping\"}" }) );
      ("/addon asks all", Slash.Addon (Slash.Addon_asks { include_resolved = true }));
      ( "/browser scene 7 regions",
        Slash.Browser
          (Slash.Browser_scene
             { tab_id = Some 7; view = `Regions }) );
      ( "/browser screenshot 7",
        Slash.Browser
          (Slash.Browser_screenshot { tab_id = Some 7 }) );
      ( "/browser interact click #go",
        Slash.Browser
          (Slash.Browser_interact
             {
               tab_id = None;
               action = Some "click";
               selector = Some "#go";
               text = None;
             }) );
      ( "/browser command {\"action\":\"reload\"}",
        Slash.Browser (Slash.Browser_command "{\"action\":\"reload\"}") );
      ("/tools full", Slash.Tools (Some Slash.Tools_full));
      ("/clear", Slash.Clear);
      ("/theme arcade_hi", Slash.Theme (Some Theme.Arcade_hi));
      ("/theme muted", Slash.Theme (Some Theme.Muted));
      ("/lang ko", Slash.Lang (Some Say.Lang_ko));
      ("/help", Slash.Help);
      ("/restart", Slash.Restart);
      ("/quit", Slash.Quit);
    ]
  in
  Alcotest.(check bool) "/gate strict invalid subcommand rejected" true
    (match Slash.parse "/gate bogus" with
    | Error (Slash.Invalid_argument _) -> true
    | Ok _ | Error _ -> false);
  Alcotest.(check bool) "/exec missing tool name rejected" true
    (match Slash.parse "/exec" with
    | Error (Slash.Invalid_argument _) -> true
    | Ok _ | Error _ -> false);
  Alcotest.(check bool) "/gate completion lists mode" true
    (List.mem "/gate mode" (Slash.complete ~prefix:"/gate m"));
  Alcotest.(check bool) "/skill completion lists refresh" true
    (List.mem "/skill refresh" (Slash.complete ~prefix:"/skill r"));
  Alcotest.(check bool) "/prompt completion lists clear" true
    (List.mem "/prompt clear" (Slash.complete ~prefix:"/prompt c"));
  Alcotest.(check bool) "/preset completion lists restore" true
    (List.mem "/preset restore" (Slash.complete ~prefix:"/preset r"));
  Alcotest.(check bool) "/addon completion lists attach" true
    (List.mem "/addon attach" (Slash.complete ~prefix:"/addon at"));
  Alcotest.(check bool) "/browser completion lists interact" true
    (List.mem "/browser interact" (Slash.complete ~prefix:"/browser in"));
  Alcotest.(check bool) "/addon bogus rejected" true
    (match Slash.parse "/addon bogus" with
    | Error (Slash.Invalid_argument _) -> true
    | Ok _ | Error _ -> false);
  Alcotest.(check bool) "/browser bogus rejected" true
    (match Slash.parse "/browser bogus" with
    | Error (Slash.Invalid_argument _) -> true
    | Ok _ | Error _ -> false);
  Alcotest.(check bool) "/skill unknown subcommand rejected" true
    (match Slash.parse "/skill bogus" with
    | Error (Slash.Invalid_argument _) -> true
    | Ok _ | Error _ -> false);
  Alcotest.(check bool) "/preset show missing name rejected" true
    (match Slash.parse "/preset show" with
    | Error (Slash.Invalid_argument _) -> true
    | Ok _ | Error _ -> false);
  List.iter
    (fun (input, expected) ->
      match Slash.parse input with
      | Ok actual ->
          Alcotest.(check bool)
            ("parse " ^ input) true
            (expected = actual)
      | Error _ -> Alcotest.fail ("expected Ok for " ^ input))
    cases;
  (* Strict errors: unknown command, invalid enum, missing /btw question *)
  Alcotest.(check bool) "unknown command rejected" true
    (match Slash.parse "/nonexistent_cmd" with
     | Error (Slash.Unknown_command "/nonexistent_cmd") -> true
     | Ok _
     | Error
         ( Slash.Not_a_slash_command
         | Slash.Empty_command
         | Slash.Unknown_command _
         | Slash.Unexpected_argument _
         | Slash.Invalid_argument _ ) ->
         false);
  Alcotest.(check bool) "invalid theme rejected" true
    (match Slash.parse "/theme neon_legacy" with
     | Error (Slash.Invalid_argument _) -> true
     | Ok _
     | Error
         ( Slash.Not_a_slash_command
         | Slash.Empty_command
         | Slash.Unknown_command _
         | Slash.Unexpected_argument _ ) ->
         false);
  Alcotest.(check bool) "invalid lang rejected" true
    (match Slash.parse "/lang jp" with
     | Error (Slash.Invalid_argument _) -> true
     | Ok _
     | Error
         ( Slash.Not_a_slash_command
         | Slash.Empty_command
         | Slash.Unknown_command _
         | Slash.Unexpected_argument _ ) ->
         false);
  Alcotest.(check bool) "fuzzy filter matches" true
    (List.exists (fun (s : Slash.spec) -> String.equal s.name "/knowledge")
       (Slash.filter ~query:"knw" ~lang:Say.Lang_en));
  Alcotest.(check (list string)) "theme arg completion lists the muted family"
    [
      "/theme muted";
      "/theme muted_warm";
      "/theme muted_green";
      "/theme muted_dusk";
      "/theme muted_graphite";
    ]
    (Slash.complete ~prefix:"/theme mu");
  Alcotest.(check (list string)) "theme arg completion narrows by prefix"
    [ "/theme muted_warm" ]
    (Slash.complete ~prefix:"/theme muted_w");
  List.iter
    (fun (typed, full) ->
      Alcotest.(check (list string)) ("theme arg completion for " ^ typed)
        [ "/theme " ^ full ]
        (Slash.complete ~prefix:("/theme " ^ typed)))
    [
      ("so", "solarized_dark");
      ("no", "nord");
      ("dr", "dracula");
      ("gr", "gruvbox_dark");
      ("ca", "catppuccin_mocha");
    ];
  (* Every name the picker lists is a name /theme accepts. *)
  List.iter
    (fun preset ->
      let input = "/theme " ^ Theme.preset_name preset in
      match Slash.parse input with
      | Ok actual ->
          Alcotest.(check bool) ("parse " ^ input) true
            (Slash.Theme (Some preset) = actual)
      | Error _ -> Alcotest.fail ("expected Ok for " ^ input))
    Theme.all_presets

(* --- 4. Card LRU Cache Test --- *)

let test_card_lru_cache () =
  let grid = Cell_grid.create ~cols:50 ~rows:10 in
  let theme = Theme.default in
  let cache = Card.Cache.create ~capacity:4 () in
  let rect = Rect.make ~x:0 ~y:0 ~w:40 ~h:6 in
  let spec =
    {
      (Card.default_spec ~title:"Pulse") with
      hotkey = Some "[Alt+J] Jump";
      focused = false;
    }
  in
  let inner = Card.draw ~cache grid ~rect ~theme spec in
  Alcotest.(check int) "inner width" 38 inner.w;
  Alcotest.(check int) "inner height" 4 inner.h;
  (* Focus toggle reuses cached geometry -> cache hit! *)
  ignore (Card.draw ~cache grid ~rect ~theme { spec with focused = true });
  let s1 = Card.Cache.stats cache in
  Alcotest.(check int) "1 miss" 1 s1.misses;
  Alcotest.(check int) "1 hit on focus flip" 1 s1.hits;
  (* Exceed capacity=4 -> bounded evictions *)
  for i = 1 to 6 do
    ignore
      (Card.draw ~cache grid ~rect ~theme
         (Card.default_spec ~title:(Printf.sprintf "Card %d" i)))
  done;
  let s2 = Card.Cache.stats cache in
  Alcotest.(check int) "bounded at capacity 4" 4 s2.entries;
  Alcotest.(check bool) "evictions occurred" true (s2.evictions >= 3)

(* --- 5. Chart Adaptive Mode Degradation & Unread/Absent Semantics --- *)

let sample_ts_spec () =
  let samples =
    [|
      Chart.Series.Unread;
      Chart.Series.Absent;
      Chart.Series.Zero;
      Chart.Series.Value 12.0;
      Chart.Series.Value 45.0;
      Chart.Series.Value 90.0;
    |]
  in
  let series : Chart.Series.t =
    {
      label = Say.make ~ko:"토큰" ~en:"Tokens";
      unit = Format_val.Rate_per_sec;
      gradient = Chart.Gradient.Cool_flow;
      samples;
      current = Observed.known ~observed_at:Clock.Mono.zero 90.0;
      peak = Observed.known ~observed_at:Clock.Mono.zero 90.0;
      avg = Observed.known ~observed_at:Clock.Mono.zero 36.7;
      delta_pct = Some 12.4;
    }
  in
  {
    Chart.Spec.title = Say.make ~ko:"토큰 처리량" ~en:"Token Velocity";
    kind =
      Chart.Spec.Time_series
        {
          series;
          scale = Chart.Scale.Rounded;
          window = Chart.Time_window.Last_24h;
        };
    hotkey_hint = Some "[w] 24h";
  }

let test_chart_degradation_and_tiers () =
  let braille_caps = Presenter.default_capabilities in
  let block_caps = { braille_caps with braille_safe = false; unicode_blocks = true } in
  let ascii_caps = { braille_caps with braille_safe = false; unicode_blocks = false } in
  let check_layout ~w ~h expected =
    Alcotest.(check bool)
      (Printf.sprintf "%dx%d" w h)
      true
      (Chart.time_series_layout ~w ~h = expected)
  in
  check_layout ~w:140 ~h:12
    (Chart.Area { cols = 132; rows = 10; axis = true; ticks = true });
  check_layout ~w:90 ~h:6 (Chart.Area { cols = 82; rows = 4; axis = true; ticks = true });
  check_layout ~w:60 ~h:3 (Chart.Area { cols = 52; rows = 2; axis = true; ticks = false });
  check_layout ~w:24 ~h:2 (Chart.Line { cols = 12 });
  check_layout ~w:10 ~h:1 Chart.Number;
  (* What is on the screen at each size, and with each kind of glyph *)
  let spec = sample_ts_spec () in
  let drawn ?(caps = braille_caps) ~w ~h () =
    let grid = Cell_grid.create ~cols:w ~rows:h in
    let rows =
      Chart.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w ~h) ~theme:Theme.default ~caps
        ~lang:Say.Lang_en spec
    in
    let glyphs =
      List.concat_map
        (fun y -> List.init w (fun x -> (Cell_grid.get grid ~x ~y).glyph))
        (List.init h Fun.id)
    in
    (rows, glyphs)
  in
  let shows glyph glyphs = List.exists glyph glyphs in
  let braille = function
    | Cell_grid.Braille _ -> true
    | Cell_grid.Empty | Cell_grid.Ascii _ | Cell_grid.Utf8 _ | Cell_grid.Continuation ->
        false
  in
  let block = function
    | Cell_grid.Utf8 text -> String.equal text "█"
    | Cell_grid.Empty | Cell_grid.Ascii _ | Cell_grid.Braille _ | Cell_grid.Continuation ->
        false
  in
  let hash = function
    | Cell_grid.Ascii c -> Char.equal c '#'
    | Cell_grid.Empty | Cell_grid.Utf8 _ | Cell_grid.Braille _ | Cell_grid.Continuation ->
        false
  in
  let rows, glyphs = drawn ~w:90 ~h:6 () in
  Alcotest.(check int) "a plot takes the whole room" 6 rows;
  Alcotest.(check bool) "dots" true (shows braille glyphs);
  let _, glyphs = drawn ~caps:block_caps ~w:90 ~h:6 () in
  Alcotest.(check (pair bool bool)) "blocks and no dots" (true, false)
    (shows block glyphs, shows braille glyphs);
  let _, glyphs = drawn ~caps:ascii_caps ~w:90 ~h:6 () in
  Alcotest.(check (triple bool bool bool)) "letters only" (true, false, false)
    (shows hash glyphs, shows block glyphs, shows braille glyphs);
  let rows, _ = drawn ~w:10 ~h:4 () in
  Alcotest.(check int) "a number takes one row" 1 rows;
  (* Unread and Absent NEVER plotted as 0 *)
  Alcotest.(check int) "Unread -> 0 dots (blank)" 0
    (Chart.Series.dot_level ~dots:16 ~ceiling:100.0 Chart.Series.Unread);
  Alcotest.(check int) "Absent -> 0 dots (blank)" 0
    (Chart.Series.dot_level ~dots:16 ~ceiling:100.0 Chart.Series.Absent);
  Alcotest.(check int) "Zero -> 1 dot (baseline)" 1
    (Chart.Series.dot_level ~dots:16 ~ceiling:100.0 Chart.Series.Zero);
  Alcotest.(check bool) "tiny positive Value >= 2 dots (above baseline)" true
    (Chart.Series.dot_level ~dots:16 ~ceiling:1000.0 (Chart.Series.Value 0.1) >= 2)

(* Embeds the server found are drawn from its list, never from code. *)
let test_markdown_embeds () =
  let theme = Theme.default in
  let spans ?(width = 60) embeds text =
    Markdown.render_lines ~theme ~width ~embeds text
    |> List.concat_map (fun (line : Markdown.rendered_line) -> line.spans)
  in
  let page =
    {
      Markdown.raw = "![[wiki:a|A page]]";
      shown = Markdown.Embed_link { label = "A page"; uri = "a.md" };
    }
  in
  (* Wrapping splits a span at its spaces, so text is read from the joined spans. *)
  let joined spans =
    String.concat "" (List.map (fun (span : Markdown.styled_span) -> span.text) spans)
  in
  let in_text = spans [ page ] "see ![[wiki:a|A page]] here" in
  Alcotest.(check string) "a page embed is a link to that page" "A page"
    (joined
       (List.filter
          (fun (span : Markdown.styled_span) ->
            Option.equal String.equal span.hyperlink (Some "a.md"))
          in_text));
  Alcotest.(check bool) "the embed source is not shown" false
    (contains_sub ~needle:"![[" ~haystack:(joined in_text));
  let in_code = spans [ page ] "`![[wiki:a|A page]]`" in
  Alcotest.(check bool) "an embed written in code stays code" true
    (List.for_all (fun (span : Markdown.styled_span) -> Option.is_none span.hyperlink) in_code
    && contains_sub ~needle:"![[wiki:a|A page]]" ~haystack:(joined in_code));
  let path = "/api/v1/media/" ^ String.make 64 'a' in
  let image ?(rows = 3) raw =
    {
      Markdown.raw;
      shown = Markdown.Embed_image { Markdown.label = "Chart"; path; rows; fallback = "loading" };
    }
  in
  let retained embeds text =
    Markdown.render_lines ~theme ~width:60 ~embeds text
    |> List.filter_map (fun (line : Markdown.rendered_line) ->
           match line.image_part with
           | Some
               {
                 Cell_grid.rows =
                   { Cell_grid.source = Cell_grid.Retained_image { path; mime_type = None }; count };
                 _;
               } ->
               Some (path, count)
           | Some
               {
                 Cell_grid.rows =
                   {
                     Cell_grid.source =
                       ( Cell_grid.Mermaid _ | Cell_grid.Pele_scene _ | Cell_grid.Embedded_png _
                       | Cell_grid.Retained_png _
                       | Cell_grid.Retained_image { mime_type = Some _; _ } );
                     _;
                   };
                 _;
               }
           | None ->
               None)
  in
  let obsidian = "![[media:" ^ String.make 64 'a' ^ "|Chart]]" in
  Alcotest.(check (list (pair string int)))
    "an image embed alone in a paragraph asks for the retained image"
    [ (path, 3); (path, 3); (path, 3) ]
    (retained [ image obsidian ] obsidian);
  (* The server gives a Markdown image's URL as its raw, and the image is found
     by its destination. *)
  let markdown = "![Chart](" ^ path ^ ")" in
  Alcotest.(check (list (pair string int)))
    "a Markdown media image alone in a paragraph asks for the same image"
    [ (path, 3); (path, 3); (path, 3) ]
    (retained [ image path ] markdown);
  let attachment_url = "/api/v1/attachments/att_" ^ String.make 64 'a' in
  Alcotest.(check (list (pair string int)))
    "a Markdown image written with an attachment URL asks for its media image"
    [ (path, 3); (path, 3); (path, 3) ]
    (retained [ image attachment_url ] ("![Chart](" ^ attachment_url ^ ")"));
  Alcotest.(check (list (pair string int))) "an image embed inside text asks for nothing" []
    (retained [ image obsidian ] ("before " ^ obsidian ^ " after"));
  Alcotest.(check (list (pair string int)))
    "without image rows the embed shows its label only" []
    (retained [ image ~rows:0 obsidian ] obsidian)

(* --- 6. Table Responsive Column Priority & CJK Safety --- *)

let test_table_priority_and_cjk () =
  let cols : Table.column list =
    [
      {
        id = "name";
        header = Say.make ~ko:"키퍼" ~en:"Keeper";
        priority = 0;
        min_width = 16;
        max_width = Some 24;
        weight = 2;
        align = Table.Left;
      };
      {
        id = "status";
        header = Say.make ~ko:"상태" ~en:"Status";
        priority = 1;
        min_width = 10;
        max_width = Some 14;
        weight = 1;
        align = Table.Left;
      };
      {
        id = "spark";
        header = Say.make ~ko:"24h 추이" ~en:"24h Pulse";
        priority = 2;
        min_width = 12;
        max_width = Some 16;
        weight = 1;
        align = Table.Left;
      };
      {
        id = "notes";
        header = Say.make ~ko:"메모" ~en:"Notes";
        priority = 3;
        min_width = 18;
        max_width = None;
        weight = 2;
        align = Table.Left;
      };
    ]
  in
  let rows : Table.row list =
    [
      {
        id = "r1";
        cells =
          [
            ("name", Table.text_cell "한글키퍼-알파");
            ("status", Table.Badge { glyph = Some Glyph.Live_healthy; text = "정상"; tone = Theme.Status_ok });
            ("spark", Table.Sparkline { samples = [| Chart.Series.Value 1.0; Chart.Series.Value 4.0 |]; gradient = Chart.Gradient.Cool_flow });
            ("notes", Table.text_cell "보조 메모 문자열");
          ];
      };
    ]
  in
  let grid = Cell_grid.create ~cols:34 ~rows:6 in
  let res =
    Table.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:34 ~h:6) ~theme:Theme.default
      ~caps:Presenter.default_capabilities ~lang:Say.Lang_ko ~selected:0
      ~columns:cols rows
  in
  (* Primary 'name' (priority 0) must stay visible; lowest priority 'notes' (3) and 'spark' (2) dropped first *)
  let vis_ids = List.map (fun ((c : Table.column), _) -> c.id) res.visible_columns in
  let drop_ids = List.map (fun (c : Table.column) -> c.id) res.dropped_columns in
  Alcotest.(check bool) "primary column retained" true (List.mem "name" vis_ids);
  Alcotest.(check bool) "lowest priority dropped" true (List.mem "notes" drop_ids);
  (* Verify CJK wide-cell Continuation integrity across entire grid *)
  for y = 0 to 5 do
    for x = 0 to 33 do
      let c = Cell_grid.get grid ~x ~y in
      if c.width = 2 then begin
        Alcotest.(check bool) "wide glyph not at last col" true (x + 1 < 34);
        let next = Cell_grid.get grid ~x:(x + 1) ~y in
        Alcotest.(check bool) "wide glyph paired with Continuation" true
          (Cell_grid.glyph_equal next.glyph Cell_grid.Continuation)
      end
    done
  done

(* --- 7. Json_tree Coloring, Folding & Secret Redaction --- *)

let test_json_tree_structured () =
  let json : Yojson.Safe.t =
    `Assoc
      [
        ("keeper", `String "e-masc-the-leader");
        ("active", `Bool true);
        ("calls", `Int 38700);
        ("api_key", `String ("sk-" ^ "super-secret-value-999"));
        ("nested", `Assoc [ ("a", `Int 1); ("b", `Int 2) ]);
      ]
  in
  let expanded = Json_tree.flatten json in
  Alcotest.(check bool) "expanded has nested children" true
    (List.exists (fun (l : Json_tree.line) -> String.equal l.path "$.nested.a") expanded);
  (* Secret redaction *)
  let secret_line =
    List.find (fun (l : Json_tree.line) -> String.equal l.path "$.api_key") expanded
  in
  Alcotest.(check bool) "api_key redacted" true
    (Json_tree.equal_value_display Json_tree.Redacted_secret secret_line.value);
  (* Folding hides children *)
  let collapsed_paths = Json_tree.toggle_path "$.nested" ~collapsed:[] in
  let folded = Json_tree.flatten ~collapsed:collapsed_paths json in
  Alcotest.(check bool) "folded hides nested children" false
    (List.exists (fun (l : Json_tree.line) -> String.equal l.path "$.nested.a") folded);
  (* Draw onto Cell_grid and verify no raw secret leak *)
  let grid = Cell_grid.create ~cols:60 ~rows:10 in
  ignore
    (Json_tree.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:60 ~h:10)
       ~theme:Theme.default expanded);
  let all_text =
    String.concat "\n" (List.init 10 (fun y -> grid_row_text grid ~y))
  in
  Alcotest.(check bool) "no secret leaked to grid" false
    (contains_sub ~needle:"sk-super-secret" ~haystack:all_text)

let test_json_tree_viewport_and_scroll_bound () =
  let json = `Assoc [
    "nested", `List [`Assoc ["wide", `String "한글"]; `List []];
    "credentials", `Assoc ["one", `String "private one"; "two", `String "private two"];
    "tail", `Int 42;
  ] in
  List.iter (fun max_depth ->
    Alcotest.(check int) "default fold count"
      (List.length (Json_tree.flatten ~max_depth json))
      (Json_tree.line_count ~max_depth json)) [min_int; 0; 1; 2; max_int];
  let cols = 35 and rows = 6 in
  let rect = Rect.make ~x:2 ~y:1 ~w:29 ~h:2 in
  let collapsed = ["$.nested"] and expanded = ["$"; "$.credentials"] in
  let lines = Json_tree.flatten ~max_depth:0 ~collapsed ~expanded json in
  List.iter (fun scroll ->
    let expected = Cell_grid.create ~cols ~rows and actual = Cell_grid.create ~cols ~rows in
    ignore (Json_tree.draw expected ~rect ~theme:Theme.default ~scroll lines : int);
    Json_tree.draw_viewport actual ~rect ~theme:Theme.default ~scroll ~max_depth:0
      ~collapsed ~expanded json;
    for i = 0 to cols * rows - 1 do
      Alcotest.(check bool) "same cell at the scroll position" true
        (Cell_grid.cell_equal (Cell_grid.get_linear expected i) (Cell_grid.get_linear actual i))
    done) [min_int; 2; List.length lines - rect.h; max_int]

(* --- 8. Markdown OSC 8 Links & Code Highlighting --- *)

let test_markdown_osc8_and_fence () =
  let md =
    "# Heading\nSee [MASC Repo](https://github.com/jeong-sik/masc) now.\n\n```ocaml\nlet x = 42\n```"
  in
  let grid = Cell_grid.create ~cols:60 ~rows:10 in
  let total =
    Markdown.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:60 ~h:10) ~theme:Theme.default
      ~osc8:true md
  in
  Alcotest.(check bool) "rendered multiple lines" true (total >= 5);
  let found_link = ref None in
  for y = 0 to 9 do
    for x = 0 to 59 do
      let id = (Cell_grid.get grid ~x ~y).style.hyperlink_id in
      if id > 0 then found_link := Cell_grid.hyperlink_uri grid id
    done
  done;
  Alcotest.(check (option string)) "OSC 8 URI interned"
    (Some "https://github.com/jeong-sik/masc") !found_link;
  (* Code_lexer + Diff direct draw *)
  Alcotest.(check bool) "diff:ocaml tag parsed" true
    (Option.equal Code_lexer.equal_language
       (Some (Code_lexer.Diff (Some Code_lexer.Ocaml)))
       (Code_lexer.language_of_tag "diff:ocaml"));
  Alcotest.(check bool) "unknown tag returns None" true
    (Option.is_none (Code_lexer.language_of_tag "not_a_real_lang"));
  let diff_rows =
    Diff.rows ~before:"let a = 1\nlet b = 2\n" ~after:"let a = 1\nlet b = 3\n"
  in
  let rem, add = Diff.counts diff_rows in
  Alcotest.(check int) "1 removed" 1 rem;
  Alcotest.(check int) "1 added" 1 add;
  let diff_grid = Cell_grid.create ~cols:50 ~rows:5 in
  let drawn_n =
    Diff.draw diff_grid ~rect:(Rect.make ~x:0 ~y:0 ~w:50 ~h:5)
      ~theme:Theme.default ~language:Code_lexer.Ocaml
      (Diff.number ~old_start:1 ~new_start:(Some 1) diff_rows)
  in
  Alcotest.(check int) "3 diff rows drawn" 3 drawn_n

(* --- 9. Form Secret Masking, Typed Validation & Inline Diff --- *)

let test_form_secret_and_validation () =
  let f_port =
    Form.make_field ~key:"server.port"
      ~label:(Say.make ~ko:"포트" ~en:"Port")
      ~provenance:Form.Prov_global_toml
      ~reload_scope:Form.Restart_required
      ~validators:[ Form.Int_range { min = Some 1024; max = Some 65535 } ]
      (Form.int_val 8935)
  in
  let f_secret =
    Form.make_field ~key:"voice.api_key"
      ~label:(Say.make ~ko:"API 키" ~en:"API Key")
      ~provenance:(Form.Prov_env "ELEVENLABS_API_KEY")
      ~reload_scope:Form.Hot_reload
      ~validators:[ Form.Required; Form.Min_length 8 ]
      (Form.secret_val "secret-token-xyz")
  in
  let f_bool =
    Form.make_field ~key:"ui.compact"
      ~label:(Say.make ~ko:"컴팩트" ~en:"Compact")
      (Form.Bool_val false)
  in
  let st0 = Form.create [ f_port; f_secret; f_bool ] in
  (* Draw masked secret -> raw secret bytes MUST NOT appear on Cell_grid *)
  let grid = Cell_grid.create ~cols:80 ~rows:12 in
  ignore
    (Form.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:12) ~theme:Theme.default
       ~lang:Say.Lang_en st0);
  let screen = String.concat "\n" (List.init 12 (fun y -> grid_row_text grid ~y)) in
  Alcotest.(check bool) "secret masked on grid" false
    (contains_sub ~needle:"secret-token-xyz" ~haystack:screen);
  (* Out-of-range port fails typed validation; optional unset empty numeric passes unless Required *)
  let accepts field = Option.is_none (Form.validate_field field) in
  Alcotest.(check bool) "port 80 rejected by Int_range" false
    (accepts { f_port with Form.value = Form.int_val 80 });
  Alcotest.(check bool) "unset empty int passes optional Int_range" true
    (accepts { f_port with Form.value = Form.int_val_of_raw "" });
  Alcotest.(check bool) "unset empty int rejected when Required is also attached" false
    (accepts
       {
         f_port with
         Form.value = Form.int_val_of_raw "";
         validators = Form.Required :: f_port.validators;
       });
  Alcotest.(check bool) "non-empty invalid int still rejected" false
    (accepts { f_port with Form.value = Form.int_val_of_raw "abc" });
  (* A share kept may be 0 but stays below the whole. *)
  let keep_ratio_field value =
    Form.make_field ~key:"models.m.compaction-keep-ratio"
      ~label:(Say.make ~ko:"남길 비율" ~en:"Keep ratio")
      ~validators:
        [
          Form.Float_range
            {
              lower = Some (Shared_types.Config_field_kind.Inclusive 0.0);
              upper = Some (Shared_types.Config_field_kind.Exclusive 1.0);
            };
        ]
      value
  in
  let keep_ratio_ok value = accepts (keep_ratio_field (Form.float_val value)) in
  Alcotest.(check bool) "keep ratio 0 is taken" true (keep_ratio_ok 0.0);
  Alcotest.(check bool) "keep ratio 0.99 is taken" true (keep_ratio_ok 0.99);
  Alcotest.(check bool) "keep ratio 1.0 is refused" false (keep_ratio_ok 1.0);
  Alcotest.(check bool) "unset empty float passes optional Float_range" true
    (accepts (keep_ratio_field (Form.float_val_of_raw "")));
  Alcotest.(check bool) "non-empty invalid float still rejected" false
    (accepts (keep_ratio_field (Form.float_val_of_raw "bad")));
  (* Valid update + secret update -> diff preview redacts secret *)
  let port = { f_port with Form.value = Form.int_val 9000 } in
  let secret = { f_secret with Form.value = Form.secret_val "new-secret-99999" } in
  Alcotest.(check bool) "valid changes pass" true
    (accepts port && accepts secret);
  let st_good = Form.create [ port; secret; f_bool ] in
  let diff = Form.diff_preview st_good in
  let diff_text =
    diff
    |> List.map (fun (n : Diff.numbered) ->
           match n.nrow with
           | Diff.Context s | Diff.Removed s | Diff.Added s -> s)
    |> String.concat "\n"
  in
  Alcotest.(check bool) "diff shows new port" true
    (contains_sub ~needle:"9000" ~haystack:diff_text);
  Alcotest.(check bool) "diff redacts secret" false
    (contains_sub ~needle:"new-secret-99999" ~haystack:diff_text)

let test_form_edit_shows_both_sides_of_the_cursor () =
  let before = String.concat "/" (List.init 12 (Printf.sprintf "before-%02d")) in
  let after = String.concat "/" (List.init 12 (Printf.sprintf "after-%02d")) in
  let field =
    Form.make_field ~key:"exec.root" ~label:(Say.literal "Root")
      (Form.Text_val (before ^ after))
  in
  let grid = Cell_grid.create ~cols:120 ~rows:4 in
  ignore
    (Form.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:120 ~h:4) ~theme:Theme.default
       ~lang:Say.Lang_en ~edit_cursor:(String.length before)
       { (Form.create [ field ]) with editing = true }
      : int);
  let screen = String.concat "\n" (List.init 4 (fun y -> grid_row_text grid ~y)) in
  Alcotest.(check bool) "the text on each side of the cursor is on the screen" true
    (contains_sub ~needle:"before-11▏after-00" ~haystack:screen)

(* --- 10. Composer Auto-Fold, Pending Tx Pills & Voice Recording Cursor --- *)

let test_composer_modes_and_voice () =
  let st0 = Composer.empty ~target_keeper:"wkbl-growth" in
  Alcotest.(check bool) "Compact idle empty auto-folds" true
    (Composer.equal_mode Composer.Auto_folded_pill
       (Composer.resolve_mode ~breakpoint:Layout.Compact st0));
  Alcotest.(check int) "Auto-folded height is 0" 0
    (Composer.desired_height ~breakpoint:Layout.Compact ~max_height:6 st0);
  (* Pending transmission keeps composer visible on Compact *)
  let st_tx = { st0 with pending_tx = Composer.Tx_sending } in
  Alcotest.(check bool) "Compact with pending tx stays visible" false
    (Composer.equal_mode Composer.Auto_folded_pill
       (Composer.resolve_mode ~breakpoint:Layout.Compact st_tx));
  let draft = "hello 한글 " in
  let st_edit =
    { st0 with focused = true; draft; cursor = String.length draft }
  in
  (* Voice PTT recording keeps the focused cursor visible *)
  let st_voice =
    {
      st_edit with
      voice = Composer.Voice_recording { levels = [| 0.2; 0.8; 0.5; 1.0 |]; elapsed_s = 1.5 };
      pending_tx = Composer.Tx_awaiting_turn;
    }
  in
  let grid = Cell_grid.create ~cols:80 ~rows:4 in
  let cursor =
    Composer.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:4) ~theme:Theme.default
      ~lang:Say.Lang_ko ~breakpoint:Layout.Wide st_voice
  in
  Alcotest.(check bool) "focused cursor visible" true cursor.visible;
  (* Slash popup draws cleanly above anchor *)
  let pop_grid = Cell_grid.create ~cols:60 ~rows:12 in
  let popup =
    Composer.Popup_slash
      {
        query = "pu";
        items = [ { trigger = "/pulse"; label = "Jump to Pulse"; detail = None } ];
        selected = Some 0;
      }
  in
  let pop_rect =
    Composer.draw_popup pop_grid ~anchor:(Rect.make ~x:0 ~y:10 ~w:60 ~h:2)
      ~theme:Theme.default ~lang:Say.Lang_en popup
  in
  Alcotest.(check bool) "popup rendered above composer anchor" true
    (Option.is_some pop_rect)

(* --- 11. Verifier Regression Suite (P1-1..P1-3, P2-1..P2-2) --- *)

let test_json_tree_telemetry_vs_secrets () =
  let json : Yojson.Safe.t =
    `Assoc
      [
        ("input_tokens", `Int 18810000);
        ("output_tokens", `Int 420000);
        ("cache_read_tokens", `Int 18000000);
        ("max_tokens", `Int 200000);
        ("tokens_per_sec", `Float 142.5);
        ("api_key_env", `String "OPENAI_API_KEY");
        ("file_path", `String "/tmp/demo.toml");
        ( "token_usage",
          `Assoc [ ("prompt_tokens", `Int 1000); ("completion_tokens", `Int 250) ] );
        ("x-api-key", `String "raw-header-secret");
        ("credential", `String "cred-val");
        ("passphrase", `String "my-passphrase");
        ("access_key", `String "my-access-key");
        ("bearer", `String "my-bearer-val");
        ("github_pat", `String "my-pat-val");
        ("pat", `String "short-pat");
        ("bot_token", `String "bot-secret-value");
        ("note_sk", `String ("sk-proj-" ^ "1234567890abcdef"));
        ("note_ghp", `String ("ghp_" ^ "1234567890abcdef"));
        ("note_ghpat", `String ("github_pat_" ^ "11AAABBBCCC"));
        ("note_aws", `String ("AKIA" ^ "IOSFODNN7EXAMPLE"));
        ("note_dsn", `String ("postgres://" ^ "admin:supersecret" ^ "@db.local:5432/masc"));
      ]
  in
  let lines = Json_tree.flatten json in
  let value_of path =
    (List.find (fun (l : Json_tree.line) -> String.equal l.path path) lines).value
  in
  (* Telemetry & metadata keys MUST NOT be redacted *)
  Alcotest.(check bool) "input_tokens preserved" true
    (Json_tree.equal_value_display (Json_tree.Int_val 18810000)
       (value_of "$.input_tokens"));
  Alcotest.(check bool) "output_tokens preserved" true
    (Json_tree.equal_value_display (Json_tree.Int_val 420000)
       (value_of "$.output_tokens"));
  Alcotest.(check bool) "cache_read_tokens preserved" true
    (Json_tree.equal_value_display (Json_tree.Int_val 18000000)
       (value_of "$.cache_read_tokens"));
  Alcotest.(check bool) "max_tokens preserved" true
    (Json_tree.equal_value_display (Json_tree.Int_val 200000)
       (value_of "$.max_tokens"));
  Alcotest.(check bool) "tokens_per_sec preserved" true
    (Json_tree.equal_value_display (Json_tree.Float_val 142.5)
       (value_of "$.tokens_per_sec"));
  Alcotest.(check bool) "api_key_env preserved" true
    (Json_tree.equal_value_display (Json_tree.String_val "OPENAI_API_KEY")
       (value_of "$.api_key_env"));
  Alcotest.(check bool) "file_path preserved (pat substring does not false-positive)" true
    (Json_tree.equal_value_display (Json_tree.String_val "/tmp/demo.toml")
       (value_of "$.file_path"));
  Alcotest.(check bool) "token_usage.prompt_tokens preserved" true
    (Json_tree.equal_value_display (Json_tree.Int_val 1000)
       (value_of "$.token_usage.prompt_tokens"));
  (* Credential keys & structural secret values MUST be redacted *)
  List.iter
    (fun path ->
      Alcotest.(check bool) (path ^ " redacted") true
        (Json_tree.equal_value_display Json_tree.Redacted_secret (value_of path)))
    [
      "$.x-api-key";
      "$.credential";
      "$.passphrase";
      "$.access_key";
      "$.bearer";
      "$.github_pat";
      "$.pat";
      "$.bot_token";
      "$.note_sk";
      "$.note_ghp";
      "$.note_ghpat";
      "$.note_aws";
      "$.note_dsn";
    ]

let test_json_tree_non_string_secrets_and_bearer () =
  let json : Yojson.Safe.t =
    `Assoc
      [
        ("secret_pin", `Int 123456);
        ("api_key", `Intlit "9223372036854775807");
        ("signing_key", `Float 3.14);
        ("token", `Bool true);
        ("password", `Null);
        ( "credentials",
          `Assoc
            [
              ("pin", `Int 654321);
              ("big", `Intlit "18446744073709551615");
              ("ratio", `Float 0.5);
              ("enabled", `Bool false);
              ("empty", `Null);
              ("codes", `List [ `Int 1111; `Bool true ]);
            ] );
        ("count", `Int 42);
      ]
  in
  let lines = Json_tree.flatten ~redact_secrets:true json in
  let value_of rows path =
    (List.find (fun (l : Json_tree.line) -> String.equal l.path path) rows).value
  in
  List.iter
    (fun path ->
      Alcotest.(check bool) (path ^ " redacted") true
        (Json_tree.equal_value_display Json_tree.Redacted_secret
           (value_of lines path)))
    [
      "$.secret_pin";
      "$.api_key";
      "$.signing_key";
      "$.token";
      "$.password";
      "$.credentials.pin";
      "$.credentials.big";
      "$.credentials.ratio";
      "$.credentials.enabled";
      "$.credentials.empty";
      "$.credentials.codes[0]";
      "$.credentials.codes[1]";
    ];
  Alcotest.(check bool) "non-secret int preserved" true
    (Json_tree.equal_value_display (Json_tree.Int_val 42)
       (value_of lines "$.count"));
  let raw_lines = Json_tree.flatten ~redact_secrets:false json in
  Alcotest.(check bool) "secret_pin unredacted when redact_secrets=false" true
    (Json_tree.equal_value_display (Json_tree.Int_val 123456)
       (value_of raw_lines "$.secret_pin"));
  Alcotest.(check bool) "credentials.pin unredacted when redact_secrets=false" true
    (Json_tree.equal_value_display (Json_tree.Int_val 654321)
       (value_of raw_lines "$.credentials.pin"));
  Alcotest.(check bool) "Bearer prose sentence not redacted" false
    (Json_tree.is_secret_value "Send a Bearer authentication header");
  Alcotest.(check bool) "Bearer multi-word prose phrase not redacted" false
    (Json_tree.is_secret_value "Bearer authentication header");
  Alcotest.(check bool) "Bearer sentence starting with Bearer not redacted" false
    (Json_tree.is_secret_value "Bearer tokens open the door; ./next.sh");
  Alcotest.(check bool) "standalone opaque Bearer token redacted" true
    (Json_tree.is_secret_value "Bearer abcdefghijkl");
  Alcotest.(check bool) "standalone hyphenated Bearer token redacted" true
    (Json_tree.is_secret_value "Bearer sample-value");
  Alcotest.(check bool) "Bearer token with digit redacted" true
    (Json_tree.is_secret_value "Bearer abcdef123");
  Alcotest.(check bool) "sk- underscore body redacted" true
    (Json_tree.is_secret_value "sk-_proj_abc123");
  Alcotest.(check bool) "xoxb- underscore body redacted" true
    (Json_tree.is_secret_value "xoxb-_123_abc")

let test_form_secret_diff_and_scroll () =
  (* 1. Secret-only edit produces non-zero (-1/+1) diff without leaking raw bytes *)
  let f_sec =
    Form.make_field ~key:"voice.api_key"
      ~label:(Say.make ~ko:"API 키" ~en:"API Key")
      (Form.secret_val "old-secret-1111")
  in
  let st_sec =
    Form.create [ { f_sec with Form.value = Form.secret_val "new-secret-2222" } ]
  in
  let sec_diff = Form.diff_preview st_sec in
  let rem, add =
    Diff.counts (List.map (fun (n : Diff.numbered) -> n.nrow) sec_diff)
  in
  Alcotest.(check int) "secret-only diff removed = 1" 1 rem;
  Alcotest.(check int) "secret-only diff added = 1" 1 add;
  let sec_diff_text =
    sec_diff
    |> List.map (fun (n : Diff.numbered) ->
           match n.nrow with
           | Diff.Context s | Diff.Removed s | Diff.Added s -> s)
    |> String.concat "\n"
  in
  Alcotest.(check bool) "old secret not leaked" false
    (contains_sub ~needle:"old-secret-1111" ~haystack:sec_diff_text);
  Alcotest.(check bool) "new secret not leaked" false
    (contains_sub ~needle:"new-secret-2222" ~haystack:sec_diff_text);
  (* 2. The focused field stays in a short viewport *)
  let fields =
    List.init 10 (fun i ->
        Form.make_field
          ~key:(Printf.sprintf "section.field_%02d" i)
          ~label:(Say.make ~ko:(Printf.sprintf "항목 %02d" i) ~en:(Printf.sprintf "Field %02d" i))
          (Form.Bool_val false))
  in
  let st_many = Form.create fields in
  let st_focus8 = { st_many with focused = 8 } in
  let grid = Cell_grid.create ~cols:60 ~rows:4 in
  ignore
    (Form.draw grid ~rect:(Rect.make ~x:0 ~y:0 ~w:60 ~h:4) ~theme:Theme.default
       ~lang:Say.Lang_en st_focus8);
  let viewport_text =
    String.concat "\n" (List.init 4 (fun y -> grid_row_text grid ~y))
  in
  Alcotest.(check bool) "focused field 08 scrolled into 4-row viewport" true
    (contains_sub ~needle:"Field 08" ~haystack:viewport_text)

let test_slash_trailing_space_completion () =
  Alcotest.(check (list string)) "/theme <space> lists all presets"
    (List.map (fun p -> "/theme " ^ Theme.preset_name p) Theme.all_presets)
    (Slash.complete ~prefix:"/theme ");
  Alcotest.(check (list string)) "/lang <space> lists ko and en"
    [ "/lang ko"; "/lang en" ]
    (Slash.complete ~prefix:"/lang ");
  Alcotest.(check (list string)) "/tools <space> lists all modes"
    [ "/tools compact"; "/tools results"; "/tools full" ]
    (Slash.complete ~prefix:"/tools ")

let test_composer_voice_h2_narrow_and_panning () =
  (* 1. At rect.h = 2 with Voice_recording, row 1 preserves Braille waveform *)
  let st_h2 =
    {
      (Composer.empty ~target_keeper:"wkbl") with
      focused = true;
      draft = "draft text should not overwrite voice bar";
      cursor = 41;
      voice = Composer.Voice_recording { levels = [| 0.4; 0.9; 0.7; 1.0 |]; elapsed_s = 2.0 };
    }
  in
  let g_h2 = Cell_grid.create ~cols:60 ~rows:2 in
  ignore
    (Composer.draw g_h2 ~rect:(Rect.make ~x:0 ~y:0 ~w:60 ~h:2) ~theme:Theme.default
       ~lang:Say.Lang_en ~breakpoint:Layout.Wide st_h2);
  let row1_braille = ref 0 in
  for x = 0 to 59 do
    match (Cell_grid.get g_h2 ~x ~y:1).glyph with
    | Cell_grid.Braille _ -> incr row1_braille
    | Cell_grid.Empty | Cell_grid.Ascii _ | Cell_grid.Utf8 _ | Cell_grid.Continuation -> ()
  done;
  Alcotest.(check bool) "h=2 preserves voice waveform on row 1" true
    (!row1_braille > 0);
  (* 2. Narrow Collapsed_bar where right pills don't fit still displays draft *)
  let st_narrow =
    {
      (Composer.empty ~target_keeper:"k") with
      focused = false;
      draft = "visible-draft";
      cursor = 13;
      pending_tx = Composer.Tx_sending;
      draft_count_other_keepers = 2;
    }
  in
  let g_narrow = Cell_grid.create ~cols:24 ~rows:1 in
  ignore
    (Composer.draw g_narrow ~rect:(Rect.make ~x:0 ~y:0 ~w:24 ~h:1)
       ~theme:Theme.default ~lang:Say.Lang_en ~breakpoint:Layout.Wide st_narrow);
  let narrow_row = grid_row_text g_narrow ~y:0 in
  Alcotest.(check bool) "narrow collapsed bar shows draft when right pills skipped"
    true (contains_sub ~needle:"visible-draft" ~haystack:narrow_row);
  (* 3. Horizontal panning keeps typed tail visible on both Expanded and Collapsed *)
  let long_draft = "0123456789abcdefghijklmnopqrstuvwxyz" in
  let st_pan =
    {
      (Composer.empty ~target_keeper:"k") with
      focused = true;
      draft = long_draft;
      cursor = String.length long_draft;
    }
  in
  let g_exp = Cell_grid.create ~cols:16 ~rows:3 in
  let cur_exp =
    Composer.draw g_exp ~rect:(Rect.make ~x:0 ~y:0 ~w:16 ~h:3) ~theme:Theme.default
      ~lang:Say.Lang_en ~breakpoint:Layout.Wide st_pan
  in
  let body_row = grid_row_text g_exp ~y:1 in
  Alcotest.(check bool) "expanded composer pans to show tail xyz" true
    (contains_sub ~needle:"xyz" ~haystack:body_row);
  Alcotest.(check bool) "expanded cursor stays in bounds" true
    (cur_exp.visible && cur_exp.x >= 2 && cur_exp.x < 16);
  let g_col = Cell_grid.create ~cols:24 ~rows:1 in
  let cur_col =
    Composer.draw g_col ~rect:(Rect.make ~x:0 ~y:0 ~w:24 ~h:1) ~theme:Theme.default
      ~lang:Say.Lang_en ~breakpoint:Layout.Micro st_pan
  in
  let col_row = grid_row_text g_col ~y:0 in
  Alcotest.(check bool) "collapsed composer pans to show tail xyz" true
    (contains_sub ~needle:"xyz" ~haystack:col_row);
  Alcotest.(check bool) "collapsed cursor stays in bounds" true
    (cur_col.visible && cur_col.x >= 0 && cur_col.x < 24);
  (* 4. The wide letter at the cursor is shown whole, and nothing is shown past
     a letter that was left out *)
  let mixed_draft = "12345abc가def" in
  (* The cursor is right before '가' (column 8), and the four columns end with it. *)
  let st_mixed =
    {
      (Composer.empty ~target_keeper:"k") with
      focused = true;
      draft = mixed_draft;
      cursor = 8;
    }
  in
  let g_mix = Cell_grid.create ~cols:6 ~rows:3 in
  ignore
    (Composer.draw g_mix ~rect:(Rect.make ~x:0 ~y:0 ~w:6 ~h:3) ~theme:Theme.default
       ~lang:Say.Lang_en ~breakpoint:Layout.Wide st_mixed);
  let mix_row = grid_row_text g_mix ~y:1 in
  Alcotest.(check bool) "the letter at the cursor is in view" true
    (contains_sub ~needle:"bc가" ~haystack:mix_row);
  Alcotest.(check bool) "nothing is spliced across a letter left out" false
    (contains_sub ~needle:"cd" ~haystack:mix_row)

(* --- 12. v2.5 Visual Design System & Core UI Foundation --- *)

let test_memory_age_ladder_math_and_keymap_bindings () =
  (* 1. The least merging that fits the width *)
  let merging =
    Alcotest.testable
      (fun fmt merge ->
        Format.pp_print_string fmt
          (match merge with
           | Memory_charts.Each_bin -> "each bin"
           | Memory_charts.Pairs -> "pairs"
           | Memory_charts.Fours -> "fours"))
      ( = )
  in
  List.iter
    (fun (width, expected) ->
      Alcotest.(check (option merging)) (Printf.sprintf "width %d" width) expected
        (Memory_charts.merge_of_width width))
    [ 30, Some Memory_charts.Each_bin; 24, Some Memory_charts.Each_bin
    ; 23, Some Memory_charts.Pairs; 12, Some Memory_charts.Pairs
    ; 6, Some Memory_charts.Fours; 5, None ];

  (* 2. Counts by colour *)
  let bins =
    match
      Keeper_memory_age_bins.of_counts
        (List.init Keeper_memory_age_bins.bin_count (fun i -> i + 1))
    with
    | Ok bins -> bins
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check (triple int int int))
    "1..9 within a day, 10..17 within a week, 18..24 older" (45, 108, 147)
    (Memory_charts.tier_counts bins);

  (* 3. Folding oldest-left to newest-right + newest-bin tier inheritance *)
  let cells = Memory_charts.fold_bins ~merge:Memory_charts.Each_bin bins in
  Alcotest.(check int) "24 cells" 24 (List.length cells);
  let first = List.nth cells 0 in
  let last = List.nth cells 23 in
  Alcotest.(check int) "leftmost cell is the oldest bin (count 24)" 24 first.count;
  Alcotest.(check bool) "leftmost tier >7d" true
    (Memory_charts.equal_age_tier first.tier Memory_charts.Tier_past_week);
  Alcotest.(check int) "rightmost cell is the newest bin (count 1)" 1 last.count;
  Alcotest.(check bool) "rightmost tier <1d" true
    (Memory_charts.equal_age_tier last.tier Memory_charts.Tier_within_day);
  let pairs = Memory_charts.fold_bins ~merge:Memory_charts.Pairs bins in
  Alcotest.(check int) "12 cells" 12 (List.length pairs);
  Alcotest.(check int) "the oldest pair is 24 + 23" 47 (List.nth pairs 0).count;
  (* The eighth cell joins the first bin past a day with the last one within it. *)
  let boundary_cell = List.nth pairs 7 in
  Alcotest.(check int) "boundary pair is 10 + 9" 19 boundary_cell.count;
  Alcotest.(check bool) "boundary cell takes its newest bin's tier (<1d)" true
    (Memory_charts.equal_age_tier boundary_cell.tier Memory_charts.Tier_within_day);
  Alcotest.(check int) "6 cells" 6
    (List.length (Memory_charts.fold_bins ~merge:Memory_charts.Fours bins));

  (* 4. Level glyphs never floor positive counts to empty & tick header exact width *)
  Alcotest.(check string) "0 -> dot" "·"
    (Memory_charts.level_glyph ~unicode:true ~count:0 ~max_count:100);
  Alcotest.(check bool) "positive count never floors to dot" false
    (String.equal "·" (Memory_charts.level_glyph ~unicode:true ~count:1 ~max_count:10000));
  Alcotest.(check string) "max count -> full block" "█"
    (Memory_charts.level_glyph ~unicode:true ~count:100 ~max_count:100);
  let hdr24 = Memory_charts.tick_header ~width:24 in
  Alcotest.(check int) "tick_header exact width 24" 24 (String.length hdr24);
  Alcotest.(check int) "tick_header exact width 12" 12
    (String.length (Memory_charts.tick_header ~width:12));

  let nav_chain = Keymap.scope_chain_of_focus (Nav.Workspace_focused Nav.Knowledge) in
  let ev_char c =
    { Keymap.Input.key = Keymap.Input.Char c; mods = Keymap.Input.no_mods }
  in
  Alcotest.(check bool) "t -> Cycle_memory_view" true
    (Option.equal Keymap.equal_action
       (Keymap.dispatch ~scope_chain:nav_chain (ev_char "t"))
       (Some Keymap.Cycle_memory_view));
  Alcotest.(check bool) "s -> Toggle_memory_sort" true
    (Option.equal Keymap.equal_action
       (Keymap.dispatch ~scope_chain:nav_chain (ev_char "s"))
       (Some Keymap.Toggle_memory_sort));
  Alcotest.(check bool) ". stays unbound for PR 2 Pele Card" true
    (Option.is_none (Keymap.dispatch ~scope_chain:nav_chain (ev_char ".")));
  let ctrl_o =
    {
      Keymap.Input.key = Keymap.Input.Char "o";
      mods = { ctrl = true; alt = false; shift = false };
    }
  in
  Alcotest.(check bool) "Ctrl+O stays Toggle_tool_details (PR 2 hook)" true
    (Option.equal Keymap.equal_action
       (Keymap.dispatch ~scope_chain:nav_chain ctrl_o)
       (Some Keymap.Toggle_tool_details))

let test_wave2_html_doc_renderer () =
  let theme = Theme.of_preset Theme.Midnight in
  let html =
    {|<!doctype html>
    <html>
      <head><title>Ignored Head</title><style>.x{color:red}</style></head>
      <body>
        <script>alert("XSS_SECRET_SCRIPT");</script>
        <div hidden>HIDDEN_SECRET</div>
        <span aria-hidden="true">ARIA_HIDDEN_SECRET</span>
        <h1>Wave 2 Report</h1>
        <p>한글과 English가 섞인 문단입니다. See <a href="https://example.invalid/docs">Docs</a>.</p>
        <table>
          <thead><tr><th>Metric</th><th>Value</th></tr></thead>
          <tbody>
            <tr><td>Cache Hit</td><td>95.2%</td></tr>
            <tr><td>Latency p95</td><td>42ms</td></tr>
          </tbody>
        </table>
        <ul><li>First bullet</li><li>Second bullet</li></ul>
        <pre>let ok = true</pre>
        <img alt="Chart" src="data:image/png;base64,AAAA" />
      </body>
    </html>|}
  in
  let lines =
    Masc_tui_ui.Html_doc.render_lines ~theme ~width:60 ~lang:Say.Lang_en html
  in
  let joined =
    lines
    |> List.map (fun (l : Masc_tui_ui.Html_doc.rendered_line) -> l.text)
    |> String.concat "\n"
  in
  let contains ~needle hay =
    let nlen = String.length needle and hlen = String.length hay in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub hay i nlen = needle then true
      else loop (i + 1)
    in
    loop 0
  in
  Alcotest.(check bool) "strips <script>" false
    (contains ~needle:"XSS_SECRET_SCRIPT" joined);
  Alcotest.(check bool) "strips <style>" false
    (contains ~needle:"color:red" joined);
  Alcotest.(check bool) "strips hidden" false
    (contains ~needle:"HIDDEN_SECRET" joined);
  Alcotest.(check bool) "strips aria-hidden" false
    (contains ~needle:"ARIA_HIDDEN_SECRET" joined);
  Alcotest.(check bool) "keeps the table" true (contains ~needle:"95.2%" joined);

  (* Script/style-only HTML must NEVER leak raw script tags or tokens *)
  let script_only = "<script>LEAK_ME_NEVER();</script><style>body{color:red}</style>" in
  let empty_lines =
    Masc_tui_ui.Html_doc.render_lines ~theme ~width:40 ~lang:Say.Lang_en script_only
  in
  let empty_joined =
    empty_lines
    |> List.map (fun (l : Masc_tui_ui.Html_doc.rendered_line) -> l.text)
    |> String.concat "\n"
  in
  Alcotest.(check bool) "script-only HTML does not leak script content" false
    (contains ~needle:"LEAK_ME_NEVER" empty_joined)

let test_html_doc_korean_workspace_path_utf8_safety () =
  let module H = Masc_tui_ui.Html_doc in
  let ell = Glyph.to_utf8 Glyph.Ellipsis in
  let cases =
    [
      "/workspace/보고서_최종본_검토자료.png";
      "/api/v1/media/가나다라마바사아자차카타파하.png";
      "/workspace/mix_한글_1234567890_끝.webp";
      "/api/v1/attachments/att_" ^ String.make 64 'a';
      "/workspace/보고서.png";
      "보고서_최종본_검토자료.png";
    ]
  in
  List.iter
    (fun path ->
      let short = H.short_workspace_path path in
      Alcotest.(check bool)
        ("valid UTF-8 for " ^ path)
        true
        (String.is_valid_utf_8 short);
      Alcotest.(check bool)
        (Printf.sprintf "display width <= %d for %S (got %S, w=%d)"
           H.short_path_tail_max_len path short (Grapheme.display_width short))
        true
        (Grapheme.display_width short <= H.short_path_tail_max_len))
    cases;
  let long_ko = H.short_workspace_path "/workspace/보고서_최종본_검토자료.png" in
  Alcotest.(check bool)
    "long Korean workspace path truncates with Glyph.Ellipsis" true
    (String.ends_with ~suffix:ell long_ko);
  Alcotest.(check string) "short Korean filename preserved intact"
    "보고서.png"
    (H.short_workspace_path "/workspace/보고서.png");
  let hex64 = String.make 64 'b' in
  let html =
    Printf.sprintf
      {|<html><body><h1>보고서 최종 검토</h1><p>한글 본문과 이미지</p><img alt="보고서_최종본_검토자료" src="/api/v1/attachments/att_%s" /></body></html>|}
      hex64
  in
  List.iter
    (fun lang ->
      let lines = H.render_lines ~theme:Theme.default ~width:48 ~lang html in
      Alcotest.(check bool) "rendered non-empty HTML lines" true (lines <> []);
      List.iter
        (fun (line : H.rendered_line) ->
          Alcotest.(check bool) "rendered line is valid UTF-8" true
            (String.is_valid_utf_8 line.text))
        lines)
    [ Say.Lang_ko; Say.Lang_en ]

let test_html_doc_workspace_media_parser_and_anchors () =
  let module H = Masc_tui_ui.Html_doc in
  let hex64_a = String.make 64 'a' in
  let hex64_mixed =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  let att_canonical = "/api/v1/attachments/att_" ^ hex64_a in
  let media_sha_canonical = "/api/v1/media/" ^ hex64_mixed in
  let media_att_canonical = "/api/v1/media/att_" ^ hex64_a in
  let valid_cases =
    [
      (att_canonical, att_canonical);
      (att_canonical ^ "?max_px=640", att_canonical);
      (att_canonical ^ "?max_px=240&format=png", att_canonical);
      (att_canonical ^ "?download=0&poster=1", att_canonical);
      ("./api/v1/attachments/att_" ^ hex64_a, att_canonical);
      ("api/v1/attachments/att_" ^ hex64_a ^ "?max_px=512", att_canonical);
      (media_sha_canonical, media_sha_canonical);
      ("./api/v1/media/" ^ hex64_mixed, media_sha_canonical);
      ("api/v1/media/" ^ hex64_mixed ^ "?format=png", media_sha_canonical);
      (media_att_canonical, media_att_canonical);
      ("./api/v1/media/att_" ^ hex64_a, media_att_canonical);
      ("  " ^ att_canonical ^ "  ", att_canonical);
    ]
  in
  List.iter
    (fun (raw, expected) ->
      Alcotest.(check (option string))
        ("accepts canonical workspace src: " ^ raw)
        (Some expected)
        (H.normalize_workspace_media_src raw);
      Alcotest.(check bool)
        ("parse_image_source yields Workspace_media for " ^ raw)
        true
        (H.equal_image_source (H.parse_image_source raw)
           (H.Workspace_media { path = expected })))
    valid_cases;

  let data_src = "data:image/png;base64,AAAA" in
  Alcotest.(check bool) "data:image/png;base64 parses as Embedded_data" true
    (H.equal_image_source (H.parse_image_source data_src)
       (H.Embedded_data { mime = "image/png"; bytes_len = 4 }));

  let rejected_external_or_malformed =
    [
      "https://example.com/a.png";
      "https://example.com" ^ att_canonical;
      "http://127.0.0.1:8935" ^ media_sha_canonical;
      "//evil.invalid" ^ media_sha_canonical;
      "../api/v1/attachments/att_" ^ hex64_a;
      "/api/v1/attachments/../media/" ^ hex64_a;
      "/api/v1/attachments/att_" ^ String.make 64 'A';
      "/api/v1/attachments/att_" ^ String.make 63 'a';
      "/api/v1/attachments/att_" ^ String.make 65 'a';
      "/api/v1/attachments/" ^ hex64_a;
      att_canonical ^ "/meta";
      "/api/v1/media/" ^ String.make 63 'b';
      "/api/v1/media/" ^ String.make 64 'F';
      "/api/v1/media/att_" ^ String.make 63 'a';
      "/api/v1/media/tok_not_hex";
      att_canonical ^ "?";
      att_canonical ^ "?max_px=0";
      att_canonical ^ "?max_px=-10";
      att_canonical ^ "?max_px=0640";
      att_canonical ^ "?max_px=abc";
      att_canonical ^ "?max_px=999999";
      att_canonical ^ "?format=jpeg";
      att_canonical ^ "?max_px=640&evil=1";
      media_sha_canonical ^ "#frag";
      "/api/v1/media/" ^ String.make 32 'a' ^ " " ^ String.make 31 'a';
      "/api/v1/media/\\.." ^ hex64_a;
    ]
  in
  List.iter
    (fun raw ->
      Alcotest.(check (option string))
        ("rejects unsafe src: " ^ raw)
        None
        (H.normalize_workspace_media_src raw);
      Alcotest.(check bool)
        ("parse_image_source fails closed for " ^ raw)
        true
        (H.equal_image_source (H.parse_image_source raw)
           (H.Unavailable "external image source; use open in browser")))
    rejected_external_or_malformed;

  List.iter
    (fun empty_raw ->
      Alcotest.(check (option string))
        "empty src rejected by normalize_workspace_media_src" None
        (H.normalize_workspace_media_src empty_raw);
      Alcotest.(check bool) "empty src yields image has no source" true
        (H.equal_image_source (H.parse_image_source empty_raw)
           (H.Unavailable "image has no source")))
    [ ""; "   "; "\t\n" ];

  (* Project alt text extraction & mixed valid/rejected <img> handling *)
  let html =
    Printf.sprintf
      {|<html><body>
          <p>Lead</p>
          <img alt="Architecture   Diagram" src="%s?max_px=640" />
          <img alt="   " src="./api/v1/media/%s" />
          <img src="api/v1/media/att_%s" />
          <img alt="External" src="https://evil.example/x.png" />
          <img alt="Missing" />
          <img alt="InlineData" src="data:image/png;base64,BBBB" />
        </body></html>|}
      att_canonical hex64_mixed hex64_a
  in
  let (doc : H.document) = H.project html in
  Alcotest.(check int) "project collects all 6 images" 6
    (List.length doc.images);
  let check_img idx expected_label expected_src =
    let (img : H.image) = List.nth doc.images idx in
    Alcotest.(check string)
      (Printf.sprintf "image[%d] alt label" idx)
      expected_label img.label;
    Alcotest.(check bool)
      (Printf.sprintf "image[%d] source" idx)
      true
      (H.equal_image_source img.source expected_src)
  in
  check_img 0 "Architecture Diagram" (H.Workspace_media { path = att_canonical });
  check_img 1 "Image" (H.Workspace_media { path = media_sha_canonical });
  check_img 2 "Image" (H.Workspace_media { path = media_att_canonical });
  check_img 3 "External"
    (H.Unavailable "external image source; use open in browser");
  check_img 4 "Missing" (H.Unavailable "image has no source");
  check_img 5 "InlineData"
    (H.Embedded_data { mime = "image/png"; bytes_len = 4 });

  (* Anchors and Cell_grid placement registration with viewport clipping *)
  let theme = Theme.default in
  let single_html =
    Printf.sprintf
      "<html><body><p>Header</p><img alt=\"Chart\" src=\"%s\" /><img alt=\"Ext\" src=\"https://example.invalid/x.png\" /></body></html>"
      att_canonical
  in
  let lines = H.render_lines ~theme ~width:60 ~lang:Say.Lang_en single_html in
  let anchors = H.workspace_image_anchors lines in
  Alcotest.(check int) "exactly 1 workspace image anchor" 1
    (List.length anchors);
  let (anchor : H.workspace_image_anchor) = List.hd anchors in
  Alcotest.(check string) "anchor canonical path" att_canonical anchor.path;
  Alcotest.(check int) "anchor row height matches default"
    H.default_workspace_image_rows anchor.rows;

  let narrow_lines =
    H.render_lines ~theme ~width:(H.min_workspace_image_width - 1)
      ~lang:Say.Lang_en single_html
  in
  Alcotest.(check int) "narrow viewport reserves 0 workspace image anchors" 0
    (List.length (H.workspace_image_anchors narrow_lines));

  (* The rows that [h] lines have room for, from [scroll] down. *)
  let paint grid ~scroll ~h =
    List.drop scroll lines |> List.take h
    |> List.iteri (fun row line ->
           H.draw_line grid ~rect:(Rect.make ~x:2 ~y:(1 + row) ~w:60 ~h:1) line)
  in
  let g_full = Cell_grid.create ~cols:64 ~rows:24 in
  paint g_full ~scroll:0 ~h:20;
  let full_placements = Cell_grid.document_placements g_full in
  (match full_placements with
  | [ { Cell_grid.image; rect } ] -> (
      match image with
      | Cell_grid.Retained_image { path; mime_type } ->
          Alcotest.(check (option string)) "placement mime_type is None" None
            mime_type;
          Alcotest.(check string) "placement path matches workspace src"
            att_canonical path;
          Alcotest.(check int) "placement x" 2 rect.x;
          Alcotest.(check int) "placement y" (1 + anchor.start_line) rect.y;
          Alcotest.(check int) "placement w" 60 rect.w;
          Alcotest.(check int) "placement h" H.default_workspace_image_rows
            rect.h
      | Cell_grid.Mermaid _
      | Cell_grid.Pele_scene _
      | Cell_grid.Embedded_png _
      | Cell_grid.Retained_png _ ->
          Alcotest.fail "expected Retained_image placement")
  | [] | _ :: _ :: _ ->
      Alcotest.fail
        (Printf.sprintf "expected 1 Retained_image placement, got %d"
           (List.length full_placements)));

  (* Partial top scroll clips placement out so graphics never bleed past rect.y *)
  let g_top_clip = Cell_grid.create ~cols:64 ~rows:24 in
  paint g_top_clip ~scroll:(anchor.start_line + 1) ~h:20;
  Alcotest.(check int) "top-scrolled partial image registers 0 placements" 0
    (List.length (Cell_grid.document_placements g_top_clip));

  (* Partial bottom viewport clip omits placement so graphics never bleed below rect *)
  let g_bot_clip = Cell_grid.create ~cols:64 ~rows:24 in
  paint g_bot_clip ~scroll:0 ~h:(anchor.start_line + 2);
  Alcotest.(check int) "bottom-clipped partial image registers 0 placements" 0
    (List.length (Cell_grid.document_placements g_bot_clip))

let test_markdown_parse_inline_linear_unmatched_delimiters () =
  let theme = Theme.default in
  let sample =
    "**bold** *em* __strong__ _ital_ ~~gone~~ `code` [site](https://example.com)"
  in
  let rendered = Markdown.render_lines ~theme ~width:120 ~osc8:true sample in
  let spans =
    List.concat_map (fun (l : Markdown.rendered_line) -> l.spans) rendered
  in
  Alcotest.(check bool) "bold span rendered" true
    (List.exists
       (fun (s : Markdown.styled_span) ->
         String.equal s.text "bold" && Attr.has s.style.attrs Attr.bold)
       spans);
  Alcotest.(check bool) "italic span rendered" true
    (List.exists
       (fun (s : Markdown.styled_span) ->
         String.equal s.text "ital" && Attr.has s.style.attrs Attr.italic)
       spans);
  Alcotest.(check bool) "link hyperlink attached" true
    (List.exists
       (fun (s : Markdown.styled_span) ->
         String.equal s.text "site"
         && Option.equal String.equal s.hyperlink (Some "https://example.com"))
       spans);
  let targets =
    List.init 12 (fun index -> Printf.sprintf "https://example.com/files/%d" index)
  in
  let code_links =
    List.mapi
      (fun index target -> Printf.sprintf "[``file[`%d]``](%s)" index target)
      targets
  in
  let rows prefix suffix =
    List.map (fun link -> prefix ^ link ^ suffix) code_links |> String.concat "\r\n"
  in
  List.iter
    (fun (context, source) ->
      let linked_spans =
        Markdown.render_lines ~theme ~width:120 ~osc8:true source
        |> List.concat_map (fun (l : Markdown.rendered_line) -> l.spans)
      in
      List.iter
        (fun target ->
          Alcotest.(check bool) (context ^ " keeps the OSC 8 link " ^ target) true
            (List.exists
               (fun (span : Markdown.styled_span) ->
                 Option.equal String.equal span.hyperlink (Some target))
               linked_spans))
        targets)
    [ ("tight list", rows "- " "");
      ("ordered list", rows "1. " "");
      ("nested list in quote", "> - Files\r\n" ^ rows ">   - " "");
      ("table", "| File |\r\n| --- |\r\n" ^ rows "| " " |");
      ("paragraph", String.concat " " code_links) ];
  let nested = "- " ^ String.make 20 '[' ^ "[site](https://example.com)" in
  let fallback =
    Markdown.render_lines ~theme ~width:120 ~osc8:true nested
    |> List.concat_map (fun (l : Markdown.rendered_line) -> l.spans)
  in
  Alcotest.(check bool) "over-deep labels inside one bullet keep literal source" true
    (List.for_all (fun (span : Markdown.styled_span) -> Option.is_none span.hyperlink) fallback);
  let pathological =
    [
      String.concat " " (List.init 10_000 (fun _ -> "_a"));
      String.concat " " (List.init 10_000 (fun _ -> "__a"));
      String.make 10_000 '[' ^ "]";
      String.make 10_000 '[' ^ "](";
      String.make 10_000 '[' ^ "](   )";
      String.make 10_000 '*';
    ]
  in
  let t0 = Masc_tui_core.Clock.Mono.now () in
  List.iter
    (fun line ->
      let out = Markdown.render_lines ~theme ~width:80 ~osc8:true line in
      Alcotest.(check bool) "rendered non-empty lines" true (out <> []))
    pathological;
  let elapsed_s =
    Masc_tui_core.Clock.Mono.seconds_since (Masc_tui_core.Clock.Mono.now ())
      ~since:t0
  in
  Alcotest.(check bool)
    (Printf.sprintf "10k unmatched delimiters parsed linearly (%.3fs < 2.0s)"
       elapsed_s)
    true (elapsed_s < 2.0)

let test_markdown_inline_mermaid_blocks () =
  let theme = Theme.default in
  let has_sub s sub =
    let n = String.length s and m = String.length sub in
    let rec go i =
      if i + m > n then false
      else if String.equal (String.sub s i m) sub then true
      else go (i + 1)
    in
    m = 0 || go 0
  in
  let line_text (l : Markdown.rendered_line) =
    String.concat "" (List.map (fun (sp : Markdown.styled_span) -> sp.text) l.spans)
  in
  (* draw reports the line count that render_lines produced. *)
  let check_parity ~width md =
    let lines = Markdown.render_lines ~theme ~width ~osc8:true md in
    let total = List.length lines in
    let grid = Cell_grid.create ~cols:width ~rows:(max 4 (total + 2)) in
    let drawn =
      Markdown.draw grid
        ~rect:(Rect.make ~x:0 ~y:0 ~w:width ~h:(max 4 (total + 2)))
        ~theme ~osc8:true md
    in
    Alcotest.(check int)
      (Printf.sprintf "draw total == render_lines length at w=%d" width)
      total drawn;
    List.iter
      (fun l ->
        Alcotest.(check bool) "rendered line width <= width" true
          (Grapheme.display_width (line_text l) <= width))
      lines;
    lines
  in

  (* 1. Horizontal LR flowchart inside ```Mermaid renders as real Unicode box-and-arrow diagram
        with automatic TD reflow at narrow width=48 *)
  let md_lr =
    "Intro paragraph.\n\n```Mermaid\nflowchart LR\n  A[\"Alpha Stage\"] --> B[\"Beta Review\"]\n  B --> C[\"Final Land\"]\n```\n\nAfter."
  in
  let lines_48 = check_parity ~width:48 md_lr in
  let joined_48 = String.concat "\n" (List.map line_text lines_48) in
  Alcotest.(check bool) "renders Unicode box border (not raw flowchart LR)" true
    (has_sub joined_48 "\xe2\x94\x8c" && has_sub joined_48 "\xe2\x94\x82");
  Alcotest.(check bool) "preserves diagram labels" true
    (has_sub joined_48 "Alpha Stage" && has_sub joined_48 "Final Land");
  Alcotest.(check bool) "replaces raw mermaid syntax with drawing" false
    (has_sub joined_48 "flowchart LR");
  ignore (check_parity ~width:80 md_lr);

  (* 2. Unsupported mermaid kind falls back cleanly to raw fenced code lines with exact parity *)
  let md_unsupported = "```mermaid\npie title Tasks\n  \"Done\" : 70\n  \"Open\" : 30\n```" in
  let lines_unsup = check_parity ~width:60 md_unsupported in
  let joined_unsup = String.concat "\n" (List.map line_text lines_unsup) in
  Alcotest.(check bool) "unsupported mermaid keeps raw source fallback" true
    (has_sub joined_unsup "pie title Tasks");

  (* 3. Oversized > 200 lines and > 32768 bytes blocks skip Mermaid layout and fall back safely *)
  let many_lines =
    "```mermaid\nflowchart TD\n"
    ^ String.concat "\n" (List.init 205 (fun i -> Printf.sprintf "N%d --> N%d" i (i + 1)))
    ^ "\n```"
  in
  let lines_many = check_parity ~width:60 many_lines in
  Alcotest.(check bool) "over-200-line mermaid falls back to source lines" true
    (has_sub (String.concat "\n" (List.map line_text lines_many)) "N0 --> N1");

  let huge_bytes =
    "```mermaid\nflowchart TD\nA[\"" ^ String.make 33000 'x' ^ "\"] --> B[end]\n```"
  in
  let lines_huge = check_parity ~width:60 huge_bytes in
  Alcotest.(check bool) "over-32768-byte mermaid falls back safely" true
    (List.length lines_huge > 10);

  (* 4. An empty rect draws nothing; tiny width = 4 falls back with parity *)
  let empty_grid = Cell_grid.create ~cols:10 ~rows:5 in
  Alcotest.(check int) "draw empty rect == 0" 0
    (Markdown.draw empty_grid ~rect:(Rect.make ~x:0 ~y:0 ~w:0 ~h:5) ~theme
       ~osc8:true md_lr);
  (* render_lines raises a tiny width to its floor, so only the line count
     is compared here. *)
  let total_w4 =
    List.length (Markdown.render_lines ~theme ~width:4 ~osc8:true md_lr)
  in
  let grid_w4 = Cell_grid.create ~cols:4 ~rows:(max 4 (total_w4 + 2)) in
  Alcotest.(check int) "width=4 draw == render_lines length" total_w4
    (Markdown.draw grid_w4
       ~rect:(Rect.make ~x:0 ~y:0 ~w:4 ~h:(max 4 (total_w4 + 2)))
       ~theme ~osc8:true md_lr);

  (* 5. Parse-error mermaid falls back cleanly to raw source lines with exact parity *)
  let md_parse_err = "```mermaid\nflowchart TD\nA[\"bad\"]::: --> B\n```" in
  let lines_perr = check_parity ~width:60 md_parse_err in
  Alcotest.(check bool) "parse-error mermaid keeps raw source fallback" true
    (has_sub (String.concat "\n" (List.map line_text lines_perr)) "A[\"bad\"]::: --> B");

  (* 6. Korean/CJK labels inside ```mermaid render cleanly without width overflow *)
  let md_cjk =
    "```mermaid\nflowchart LR\n  A[기억 스냅샷] -->|검증| B[최종 반영]\n```"
  in
  let lines_cjk = check_parity ~width:36 md_cjk in
  let joined_cjk = String.concat "\n" (List.map line_text lines_cjk) in
  Alcotest.(check bool) "CJK inline mermaid draws box borders" true
    (has_sub joined_cjk "\xe2\x94\x8c" && has_sub joined_cjk "\xe2\x94\x82");
  Alcotest.(check bool) "CJK inline mermaid preserves Korean labels" true
    (has_sub joined_cjk "기억 스냅샷" && has_sub joined_cjk "최종 반영")

(* The outline lists the heading blocks the renderer draws, not '#' lines. *)
let test_markdown_headings () =
  let source =
    String.concat "\n"
      [
        "# Title"; ""; "```sh"; "# install"; "make"; "```"; "";
        "Setext two"; "----------"; ""; "#### Deep *em* `code`"; "";
        "    # indented code"; ""; "> ### Quoted"; "";
      ]
  in
  Alcotest.(check (list (pair int string)))
    "headings outside code, setext included, inline marks dropped"
    [ (1, "Title"); (2, "Setext two"); (4, "Deep em code"); (3, "Quoted") ]
    (List.map
       (fun ({ level; text } : Markdown_source.heading) -> (level, text))
       (Markdown_source.headings source))

(* The parser's time grows exponentially with the depth, so a reader that does
   not refuse this text never answers. *)
let test_markdown_too_deep_to_read () =
  let depth = 60 in
  let score = "```alphatex\n:4 0.6\n```" in
  let source =
    String.concat "\n\n"
      [ "# Title"; score; String.make depth '[' ^ "x" ^ String.make depth ']' ]
  in
  Alcotest.(check int) "no outline" 0 (List.length (Markdown_source.headings source));
  Alcotest.(check (list string)) "no score" [] (Markdown_source.alphatex_code_blocks source);
  match Markdown.render_lines ~theme:Theme.default ~width:80 source with
  | { Markdown.spans = [ { Markdown.text; _ } ]; _ } :: _ ->
      Alcotest.(check string) "shown as it was written" "# Title" text
  | _ -> Alcotest.fail "the first line is missing"

let test_markdown_link_first_lines_and_selected_link () =
  let theme = Theme.default in
  let source =
    "See [B](page-b.md) and [site](https://example.com).\n\n\
     Again [Bee](page-b.md), then [C](page-c.md)."
  in
  let lines = Markdown.render_lines ~theme ~width:120 ~osc8:true source in
  let firsts = Markdown.link_first_lines lines in
  Alcotest.(check (list string)) "each link target once, in reading order"
    [ "page-b.md"; "https://example.com"; "page-c.md" ]
    (List.map fst firsts);
  let links_on index =
    match List.nth_opt lines index with
    | Some (line : Markdown.rendered_line) ->
        List.filter_map (fun (span : Markdown.styled_span) -> span.hyperlink) line.spans
    | None -> []
  in
  List.iter
    (fun (uri, index) ->
      Alcotest.(check bool) (uri ^ " is on its line") true
        (List.mem uri (links_on index));
      Alcotest.(check bool) (uri ^ " is on no earlier line") false
        (List.exists (fun earlier -> List.mem uri (links_on earlier))
           (List.init index Fun.id)))
    firsts;
  let reversed_cells ?selected_link () =
    let grid = Cell_grid.create ~cols:120 ~rows:6 in
    let rect = Rect.make ~x:0 ~y:0 ~w:120 ~h:6 in
    ignore (Markdown.draw grid ~rect ~theme ?selected_link source);
    List.init 6 (fun y ->
        List.init 120 (fun x ->
            Attr.has (Cell_grid.get grid ~x ~y).style.attrs Attr.reverse))
    |> List.concat
    |> List.filter Fun.id
    |> List.length
  in
  Alcotest.(check int) "no selected link draws nothing reversed" 0
    (reversed_cells ());
  Alcotest.(check int) "every label linking to the selected target is reversed"
    (String.length "B" + String.length "Bee")
    (reversed_cells ~selected_link:"page-b.md" ());
  Alcotest.(check int) "only that target's labels are reversed"
    (String.length "C")
    (reversed_cells ~selected_link:"page-c.md" ())

let test_density_and_say_common_invariants () =
  Alcotest.(check bool) "density_of_string parses compact" true
    (Option.equal Layout.equal_density
       (Layout.density_of_string " compact ")
       (Some Layout.Density_compact));
  Alcotest.(check bool) "density_of_string parses normal" true
    (Option.equal Layout.equal_density
       (Layout.density_of_string "NORMAL")
       (Some Layout.Density_normal));
  Alcotest.(check bool) "density_of_string parses comfortable" true
    (Option.equal Layout.equal_density
       (Layout.density_of_string "comfortable")
       (Some Layout.Density_comfortable));
  Alcotest.(check bool) "density_of_string rejects unknown values" true
    (Option.is_none (Layout.density_of_string "ultra")
     && Option.is_none (Layout.density_of_string ""));
  List.iter
    (fun d ->
      Alcotest.(check bool) "density roundtrip" true
        (Option.equal Layout.equal_density
           (Layout.density_of_string (Layout.density_to_string d))
           (Some d)))
    [ Layout.Density_compact; Layout.Density_normal; Layout.Density_comfortable ];
  Alcotest.(check bool) "density padding is monotonic on Wide" true
    (Layout.card_pad_x_with_density Layout.Density_compact Layout.Wide
     <= Layout.card_pad_x_with_density Layout.Density_normal Layout.Wide
     && Layout.card_pad_x_with_density Layout.Density_normal Layout.Wide
        <= Layout.card_pad_x_with_density Layout.Density_comfortable Layout.Wide);
  Alcotest.(check bool) "density col gap is monotonic on Wide" true
    (Layout.table_col_gap_with_density Layout.Density_compact Layout.Wide
     <= Layout.table_col_gap_with_density Layout.Density_normal Layout.Wide
     && Layout.table_col_gap_with_density Layout.Density_normal Layout.Wide
        <= Layout.table_col_gap_with_density Layout.Density_comfortable Layout.Wide);
  let shared_terms =
    [
      Say.Common.working;
      Say.Common.loading;
      Say.Common.empty;
      Say.Common.no_data;
      Say.Common.retry;
      Say.Common.reload;
      Say.Common.apply;
      Say.Common.cancel;
      Say.Common.close;
      Say.Common.reset_default;
      Say.Common.removed;
    ]
  in
  List.iter
    (fun term ->
      Alcotest.(check bool) "Say.Common has non-empty ko & en" true
        (String.length (Say.resolve Say.Lang_ko term) > 0
         && String.length (Say.resolve Say.Lang_en term) > 0))
    shared_terms;
  Alcotest.(check bool) "masked_display_localized never leaks raw secret" false
    (contains_sub ~needle:"super-secret"
       ~haystack:(Form.masked_display_localized ~lang:Say.Lang_ko "super-secret"));
  Alcotest.(check bool) "masked_display_localized non-empty for empty secret" true
    (String.length (Form.masked_display_localized ~lang:Say.Lang_ko "") > 0
     && String.length (Form.masked_display_localized ~lang:Say.Lang_en "") > 0)

let test_rich_media_callouts_and_json_copy () =
  let check_callout label expected raw =
    Alcotest.(check bool) label true
      (Markdown_source.callout_marker raw = expected)
  in
  check_callout "NOTE marker" (Some Markdown_source.Callout_note) "[!NOTE]";
  check_callout "tip lowercase" (Some Markdown_source.Callout_tip) "  [!tip]  ";
  check_callout "IMPORTANT marker" (Some Markdown_source.Callout_important) "[!IMPORTANT]";
  check_callout "WARNING marker" (Some Markdown_source.Callout_warning) "[!WARNING]";
  check_callout "CAUTION marker" (Some Markdown_source.Callout_caution) "[!CAUTION]";
  check_callout "reject unknown marker" None "[!UNKNOWN]";
  check_callout "reject plain text" None "normal quote";
  (* Verify YouTube embed emits watch hyperlink *)
  let yt_embed : Markdown.embed =
    {
      raw = "![[youtube:dQw4w9WgXcQ]]";
      shown =
        Markdown.Embed_youtube
          { video_id = "dQw4w9WgXcQ"; start_s = Some 42; label = Some "Demo" };
    }
  in
  let yt_lines =
    Markdown.render_lines ~theme:Theme.default ~width:80 ~embeds:[ yt_embed ]
      "Watch ![[youtube:dQw4w9WgXcQ]]"
  in
  let yt_links = Markdown.link_first_lines yt_lines in
  Alcotest.(check (list (pair string int)))
    "Embed_youtube attaches canonical watch URL with start offset"
    [ ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", 0) ]
    yt_links;
  (* Json_tree.copy_payload_of_line preserves path & masks secrets *)
  let json = `Assoc [ ("count", `Int 7); ("api_key", `String "sk-secret1234567890") ] in
  let lines = Json_tree.flatten json in
  let count_line =
    List.find (fun (l : Json_tree.line) -> String.equal l.path "$.count") lines
  in
  let secret_line =
    List.find (fun (l : Json_tree.line) -> String.equal l.path "$.api_key") lines
  in
  Alcotest.(check (pair string string))
    "copy_payload_of_line formats int value" ("$.count", "7")
    (Json_tree.copy_payload_of_line count_line);
  Alcotest.(check (pair string string))
    "copy_payload_of_line keeps redacted secrets masked" ("$.api_key", "[REDACTED]")
    (Json_tree.copy_payload_of_line secret_line)

let test_slash_addon_status () =
  (match Slash.parse "/addon status inst-1 req-9" with
  | Ok (Slash.Addon (Slash.Addon_status { instance_id; request_id })) ->
      Alcotest.(check string) "instance_id" "inst-1" instance_id;
      Alcotest.(check string) "request_id" "req-9" request_id
  | Ok _ | Error _ ->
      Alcotest.fail "expected Ok (Addon (Addon_status { instance_id; request_id }))");
  Alcotest.(check bool) "/addon status rejects 0 args" true
    (Result.is_error (Slash.parse "/addon status"));
  Alcotest.(check bool) "/addon status rejects 1 arg" true
    (Result.is_error (Slash.parse "/addon status inst-1"));
  Alcotest.(check bool) "/addon status rejects 3 args" true
    (Result.is_error (Slash.parse "/addon status inst-1 req-9 extra"));
  Alcotest.(check bool) "/addon st completes to /addon status" true
    (List.mem "/addon status" (Slash.complete ~prefix:"/addon st"))

let test_composer_line_locates_the_cursor () =
  let locates cursor expected =
    Alcotest.(check (pair int int)) (Printf.sprintf "offset %d" cursor) expected
      (Composer_line.locate "ab\n다라\n" ~cursor)
  in
  locates 0 (0, 0);
  locates 2 (0, 2);
  locates 3 (1, 0);
  locates 9 (1, 6);
  locates 10 (2, 0)

(* What the composer shows on the two sides of the cursor, without the arrows,
   and which arrows stand there. *)
let composer_sides ~max_width ~cursor_byte line =
  let shown, column = Composer_line.pan ~max_width ~cursor_byte line in
  if Grapheme.display_width shown > max_width then
    Alcotest.failf "%S is wider than %d" shown max_width;
  if max_width > 0 && (column < 0 || column >= max_width) then
    Alcotest.failf
      "cursor column %d out of bounds [0, %d) for %S (cursor_byte=%d, shown=%S)"
      column max_width line cursor_byte shown;
  let rec split before at = function
    | (text, width) :: rest when at < column -> split (before ^ text) (at + width) rest
    | rest ->
        if not (Int.equal at column) then
          Alcotest.failf "the cursor cuts a letter of %S at column %d" shown column;
        (before, String.concat "" (List.map fst rest))
  in
  let before, after = split "" 0 (Grapheme.split_clusters shown) in
  let left = String.starts_with ~prefix:"‹" before in
  let right = String.ends_with ~suffix:"›" after in
  let without arrow text at = String.sub text at (String.length text - String.length arrow) in
  ( (if left then without "‹" before (String.length "‹") else before),
    (if right then without "›" after 0 else after),
    (left, right) )

let test_composer_line_keeps_the_cursor_in_view () =
  let check_at line cursor_byte max_width =
    let hold what condition =
      if not condition then
        Alcotest.failf "%s: %S, offset %d, width %d" what line cursor_byte max_width
    in
    let before = String.sub line 0 cursor_byte in
    let after = String.sub line cursor_byte (String.length line - cursor_byte) in
    let shown_before, shown_after, (left, right) =
      composer_sides ~max_width ~cursor_byte line
    in
    hold "the text before the cursor" (String.ends_with ~suffix:shown_before before);
    hold "the text after the cursor" (String.starts_with ~prefix:shown_after after);
    hold "the letter at the cursor"
      (max_width < 2 || String.equal after "" || not (String.equal shown_after ""));
    let arrows = max_width >= 8 in
    hold "an arrow where the start is hidden"
      (Bool.equal left (arrows && not (String.equal shown_before before)));
    hold "an arrow where the end is hidden"
      (Bool.equal right (arrows && not (String.equal shown_after after)))
  in
  List.iter
    (fun line ->
      let clusters = Grapheme.split_clusters line in
      let boundaries =
        List.fold_left
          (fun ends (text, _) -> (List.hd ends + String.length text) :: ends)
          [ 0 ] clusters
      in
      List.iter
        (fun cursor_byte ->
          for max_width = 1 to Grapheme.display_width line + 1 do
            check_at line cursor_byte max_width
          done)
        boundaries)
    [
      "a line of plain words";
      "두칸글자만있는긴줄입니다";
      "a 섞인 줄 with 한글 b";
      "가나다라";
      "abcdefgh";
    ]

let () =
  Alcotest.run "masc_tui_keymap_ui"
    [
      ( "keymap",
        [
          Alcotest.test_case "zero collisions per scope" `Quick
            test_keymap_no_collisions;
          Alcotest.test_case "filter shortcuts by key, command or description" `Quick
            test_help_filter;
          Alcotest.test_case "Ctrl+K never triggers approve" `Quick
            test_keymap_ctrl_k_never_approves;
          Alcotest.test_case "bare p/v retired and VT100 safe" `Quick
            test_keymap_retired_p_v_and_vt100_safety;
          Alcotest.test_case "3-tier scopes and dispatch" `Quick
            test_keymap_scopes_and_3_tiers;
        ] );
      ( "slash",
        [
          Alcotest.test_case "parse slash commands and aliases, reject invalid input, filter and complete"
            `Quick test_slash_commands;
          Alcotest.test_case "trailing-space argument completion (/theme /lang /tools)"
            `Quick test_slash_trailing_space_completion;
          Alcotest.test_case "/addon status parsing, arity rejection & completion"
            `Quick test_slash_addon_status;
        ] );
      ( "layout_and_card",
        [
          Alcotest.test_case "Card rounded borders & 64-entry LRU cache" `Quick
            test_card_lru_cache;
        ] );
      ( "chart",
        [
          Alcotest.test_case "adaptive mode degradation, tiers & Unread/Absent semantics"
            `Quick test_chart_degradation_and_tiers;
        ] );
      ( "table",
        [
          Alcotest.test_case "column priority dropping & CJK width safety" `Quick
            test_table_priority_and_cjk;
        ] );
      ( "rich_content",
        [
          Alcotest.test_case "Json_tree folding & redaction"
            `Quick test_json_tree_structured;
          Alcotest.test_case "Json_tree viewport and scroll bound match the full tree"
            `Quick test_json_tree_viewport_and_scroll_bound;
          Alcotest.test_case "Json_tree preserves LLM token telemetry & masks value secrets"
            `Quick test_json_tree_telemetry_vs_secrets;
          Alcotest.test_case "Json_tree redacts non-string secret leaves & aligns Bearer rule"
            `Quick test_json_tree_non_string_secrets_and_bearer;
          Alcotest.test_case "Markdown OSC 8 links & fenced code" `Quick
            test_markdown_osc8_and_fence;
          Alcotest.test_case "Markdown draws server-found embeds outside code" `Quick
            test_markdown_embeds;
          Alcotest.test_case
            "Markdown inline ```mermaid blocks (adaptive LR->TD, parity & guards)"
            `Quick test_markdown_inline_mermaid_blocks;
          Alcotest.test_case "Markdown O(N) parse_inline on 10k unmatched delimiters"
            `Quick test_markdown_parse_inline_linear_unmatched_delimiters;
          Alcotest.test_case "Markdown link targets by first line and the selected link"
            `Quick test_markdown_link_first_lines_and_selected_link;
          Alcotest.test_case "Markdown headings are the heading blocks" `Quick
            test_markdown_headings;
          Alcotest.test_case "Markdown: a text too deep to read is shown as written" `Quick
            test_markdown_too_deep_to_read;
          Alcotest.test_case "Markdown callouts, YouTube embeds & Json_tree copy payload"
            `Quick test_rich_media_callouts_and_json_copy;
          Alcotest.test_case "Wave 2: Html_doc strips script/style/hidden & finds search matches"
            `Quick test_wave2_html_doc_renderer;
          Alcotest.test_case
            "Html_doc Workspace_media strict parser, normalization & Cell_grid anchors"
            `Quick test_html_doc_workspace_media_parser_and_anchors;
          Alcotest.test_case
            "Html_doc short_workspace_path keeps Korean UTF-8 valid within width"
            `Quick test_html_doc_korean_workspace_path_utf8_safety;
        ] );
      ( "form_and_composer",
        [
          Alcotest.test_case "Form secret masking, validation & diff preview"
            `Quick test_form_secret_and_validation;
          Alcotest.test_case "an edit shows both sides of the cursor" `Quick
            test_form_edit_shows_both_sides_of_the_cursor;
          Alcotest.test_case "Form secret-only diff and scroll to the focused field"
            `Quick test_form_secret_diff_and_scroll;
          Alcotest.test_case "Composer auto-fold, pending tx & voice recording cursor"
            `Quick test_composer_modes_and_voice;
          Alcotest.test_case "Composer h=2 voice safety, narrow bar & horizontal panning"
            `Quick test_composer_voice_h2_narrow_and_panning;
          Alcotest.test_case "the composer finds the line of the cursor" `Quick
            test_composer_line_locates_the_cursor;
          Alcotest.test_case "a narrow composer keeps the letter at the cursor in view" `Quick
            test_composer_line_keeps_the_cursor_in_view;
        ] );
      ( "v25_design_system",
        [
          Alcotest.test_case "24-bin Age Ladder folding/tiers/ticks & Memory keymap invariants"
            `Quick test_memory_age_ladder_math_and_keymap_bindings;
          Alcotest.test_case "Density strict parser, monotonicity & Say.Common invariants"
            `Quick test_density_and_say_common_invariants;
        ] );
    ]
