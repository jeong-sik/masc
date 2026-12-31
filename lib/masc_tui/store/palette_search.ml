open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let utf8_folded_uchars s =
  let len = String.length s in
  let rec loop i acc =
    if i >= len then Array.of_list (List.rev acc)
    else
      let d = String.get_utf_8_uchar s i in
      let n = Uchar.utf_decode_length d in
      let u = Uchar.utf_decode_uchar d in
      let code = Uchar.to_int u in
      let folded =
        if code >= Char.code 'A' && code <= Char.code 'Z' then
          Uchar.of_int (code + 32)
        else u
      in
      loop (i + max 1 n) (folded :: acc)
  in
  loop 0 []

let fuzzy_score ~query target =
  let q = String.lowercase_ascii (String.trim query) in
  let q_len = String.length q in
  if q_len = 0 then Some 100
  else
    let t = String.lowercase_ascii target in
    let t_len = String.length t in
    if String.equal q t then Some 1000
    else if String.starts_with ~prefix:q t then Some (800 - (t_len - q_len))
    else if Text_util.contains_ci ~needle:q t then Some (500 - (t_len - q_len))
    else
      let qa = utf8_folded_uchars q in
      let ta = utf8_folded_uchars t in
      let qn = Array.length qa in
      let tn = Array.length ta in
      if qn > tn then None
      else
        let rec match_seq qi ti score consecutive =
          if qi >= qn then Some (Int.max 1 score)
          else if ti >= tn then None
          else if Uchar.equal qa.(qi) ta.(ti) then
            let bonus = if consecutive then 12 else 4 in
            let start_bonus = if ti = 0 then 10 else 0 in
            match_seq (qi + 1) (ti + 1) (score + bonus + start_bonus) true
          else match_seq qi (ti + 1) (score - 1) false
        in
        match_seq 0 0 100 false

type palette_section =
  | Pal_sec_commands
  | Pal_sec_workspaces
  | Pal_sec_keepers
  | Pal_sec_companies
  | Pal_sec_goals_tasks
  | Pal_sec_board_wiki
  | Pal_sec_sandboxes
  | Pal_sec_settings
  | Pal_sec_slash

type keeper_lifecycle_op =
  | Op_wake_or_online
  | Op_pause
  | Op_resume
  | Op_shutdown

type palette_action =
  | Pal_keymap_action of Keymap.action
  | Pal_create_keeper_group
  | Pal_keeper_lifecycle of {
      keeper : string;
      op : keeper_lifecycle_op;
    }
  | Pal_menu_target of Nav.menu_target
  | Pal_dive_keeper of string
  | Pal_select_company of string
  | Pal_dive_goal of string
  | Pal_dive_task of string
  | Pal_dive_thread of string
  | Pal_dive_wiki of string
  | Pal_dive_sandbox of string
  | Pal_open_infra_sandboxes of string
  | Pal_open_setting of {
      full_key : string;
      tab : Nav.settings_tab;
    }
  | Pal_slash_spec of Slash.spec

type palette_entry = {
  section : palette_section;
  badge : string;
  title : string;
  meta : string;
  tone : Theme.status_token option;
  action : palette_action;
}

(* The row gives [meta] a third of its width and cuts the end, so the state
   word comes first. *)
let keeper_badge_tone_meta ~lang (k : Wire_keepers_roster.keeper_summary) =
  let glyph, tone, state = Fleet_roster.keeper_status k in
  ( Glyph.to_utf8 glyph
  , tone
  , String.concat " · "
      (Say.resolve lang state :: k.company
       :: Option.to_list (Wire_keepers_roster.keeper_runtime_id k)) )

let open_palette (m : Model.t) mode =
  let palette = { Model.mode; query = ""; selected = 0 } in
  let nav =
    {
      m.nav with
      overlay = Some Nav.Palette;
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      palette_scroll_offset = 0;
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  let next =
    { m with nav; drafts; config; palette; inline_modal = None; ask_modal }
  in
  (next, [])

let palette_filtered_commands (m : Model.t) =
  let q = String.trim m.palette.query in
  let all =
    Keymap.palette_commands ~lang:m.lang
    |> List.filter (fun (c : Keymap.palette_command) ->
           Rbac_policy.can_run_keymap_action_in_model m c.action)
  in
  if String.equal q "" then all
  else
    List.filter
      (fun (c : Keymap.palette_command) ->
        Text_util.contains_ci ~needle:q c.title
        || Text_util.contains_ci ~needle:q c.shortcut
        ||
        match c.slash_twin with
        | Some s -> Text_util.contains_ci ~needle:q s
        | None -> false)
      all

let palette_filtered_keepers (m : Model.t) =
  let q = String.trim m.palette.query in
  let all = Fleet_roster.filtered_keepers { m.fleet with filter_query = "" } in
  if String.equal q "" then all
  else
    List.filter
      (fun (k : Wire_keepers_roster.keeper_summary) ->
        Text_util.contains_ci ~needle:q k.name || Text_util.contains_ci ~needle:q k.company)
      all

let palette_entries_with_overflow (m : Model.t) :
    palette_entry list * (palette_section * int) list =
  let lang = m.lang in
  let q = String.trim m.palette.query in
  let fuzzy_opt s = fuzzy_score ~query:q s in
  let overflow = ref [] in
  let cap_section sec limit items =
    let total = List.length items in
    let shown = List.take limit items in
    let hidden = total - List.length shown in
    if hidden > 0 then overflow := (sec, hidden) :: !overflow;
    shown
  in
  let keeper_lifecycle_entries =
    if not (Rbac.can_admin m.auth_session) then []
    else
    match Model.target_keeper_for_lifecycle m with
    | None -> []
    | Some name ->
        let specs =
          [
            ( Op_wake_or_online
            , "W"
            , "/wake"
            , Theme.Status_active
            , Say.make
                ~ko:(Printf.sprintf "Keeper: 깨우기 / 온라인 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Wake / Online (%s)" name)
            , "wake online boot up 깨우기 온라인 부팅 " ^ name );
            ( Op_pause
            , "—"
            , "/pause"
            , Theme.Status_active
            , Say.make
                ~ko:(Printf.sprintf "Keeper: 일시정지 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Pause (%s)" name)
            , "pause 일시정지 " ^ name );
            ( Op_resume
            , "—"
            , "/resume"
            , Theme.Status_active
            , Say.make
                ~ko:(Printf.sprintf "Keeper: 재개 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Resume (%s)" name)
            , "resume online 재개 온라인 " ^ name );
            ( Op_shutdown
            , "D"
            , "/down"
            , Theme.Status_attention
            , Say.make
                ~ko:(Printf.sprintf "Keeper: 중지 / 오프라인 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Shutdown (%s)" name)
            , "shutdown down stop offline 중지 오프라인 " ^ name );
          ]
        in
        List.filter_map
          (fun (op, badge, slash, tone, title_say, keywords) ->
            let haystack =
              Printf.sprintf "%s %s %s %s %s" badge slash
                (Say.resolve Say.Lang_ko title_say)
                (Say.resolve Say.Lang_en title_say)
                keywords
            in
            if String.equal q "" || Option.is_some (fuzzy_opt haystack) then
              Some
                {
                  section = Pal_sec_commands;
                  badge;
                  title = Say.resolve lang title_say;
                  meta = slash;
                  tone = Some tone;
                  action = Pal_keeper_lifecycle { keeper = name; op };
                }
            else None)
          specs
  in
  let keeper_group_entries =
    let title = Keeper_group_form.title in
    let keywords =
      String.concat " "
        [ Say.resolve Say.Lang_ko title; Say.resolve Say.Lang_en title;
          "그룹 만들기 그룹 생성" ]
    in
    if Rbac_policy.can_access_inline_action m.auth_session Nav.Keeper_group_create_form
       && (String.equal q "" || Option.is_some (fuzzy_opt keywords))
    then
      [ { section = Pal_sec_commands;
          badge = "";
          title = Say.resolve lang title;
          meta = "";
          tone = Some Theme.Status_active;
          action = Pal_create_keeper_group } ]
    else []
  in
  let cmd_entries =
    (palette_filtered_commands m
    |> List.map (fun (c : Keymap.palette_command) ->
           let slash_s =
             match c.slash_twin with Some s -> s | None -> ""
           in
           {
             section = Pal_sec_commands;
             badge = c.shortcut;
             title = c.title;
             meta = slash_s;
             tone = Some Theme.Status_active;
             action = Pal_keymap_action c.action;
           }))
    @ keeper_lifecycle_entries @ keeper_group_entries
  in
  let ws_entries =
    Nav.all_menu_items
    |> List.filter (fun (it : Nav.menu_item) ->
           Rbac_policy.can_access_menu_target m.auth_session it.target)
    |> List.filter_map (fun (it : Nav.menu_item) ->
           let lbl = Say.resolve lang it.label in
           let sec_lbl = Say.resolve lang (Nav.menu_section_label it.section) in
           let sec_en = Say.resolve Say.Lang_en (Nav.menu_section_label it.section) in
           let sec_ko = Say.resolve Say.Lang_ko (Nav.menu_section_label it.section) in
           let lbl_en = Say.resolve Say.Lang_en it.label in
           let lbl_ko = Say.resolve Say.Lang_ko it.label in
           let sc_s =
             match it.shortcut with
             | Some s -> s
             | None ->
                 Option.value (Nav.menu_section_shortcut it.section) ~default:""
           in
           let extra_aliases =
             match it.target with
             | Nav.Menu_infra Nav.Infra_repos_changes ->
                 [ "workspace"; "작업 공간"; "워크스페이스"; "repo"; "repos";
                   "repository"; "저장소"; "git"; "diff"; "변경" ]
             | Nav.Menu_infra Nav.Infra_code ->
                 [ "workspace"; "작업 공간"; "워크스페이스"; "code"; "코드";
                   "files"; "파일"; "tree"; "트리"; "git" ]
             | Nav.Menu_infra Nav.Infra_sandboxes ->
                 [ "sandbox"; "vm"; "ssh"; "docker"; "container"; "샌드박스" ]
             | Nav.Menu_account ->
                 [ "account"; "session"; "token"; "pat"; "provider"; "auth";
                   "계정"; "세션"; "토큰"; "인증"; "제공자"; "프로바이더" ]
             | Nav.Menu_pulse -> [ "펄스" ]
             | Nav.Menu_work Nav.Work_pipeline -> [ "목표" ]
             | Nav.Menu_work Nav.Work_tasks -> [ "태스크"; "작업" ]
             | Nav.Menu_work Nav.Work_schedules -> [ "일정" ]
             | Nav.Menu_work Nav.Work_candle_scorecard -> [ "캔들" ]
             | Nav.Menu_knowledge Nav.Knowledge_board -> [ "보드"; "게시판" ]
             | Nav.Menu_knowledge Nav.Knowledge_wiki -> [ "위키" ]
             | Nav.Menu_knowledge Nav.Knowledge_artifacts -> [ "아티팩트" ]
             | Nav.Menu_keepers | Nav.Menu_keeper_tab _ -> [ "키퍼" ]
             | Nav.Menu_runtime Nav.Runtime_models -> [ "프로바이더"; "제공자" ]
             | Nav.Menu_runtime Nav.Runtime_addons_browser ->
                 [ "애드온"; "플러그인" ]
             | Nav.Menu_queue_context -> [ "큐" ]
             | Nav.Menu_infra Nav.Infra_activity_logs
             | Nav.Menu_work (Nav.Work_inbox | Nav.Work_harness)
             | Nav.Menu_knowledge Nav.Knowledge_memory
             | Nav.Menu_runtime
                 ( Nav.Runtime_efficiency_spend
                 | Nav.Runtime_job_runs
                 | Nav.Runtime_tools_usage
                 | Nav.Runtime_connectors )
             | Nav.Menu_settings
             | Nav.Menu_incidents
             | Nav.Menu_help ->
                 []
           in
           let search_s =
             Printf.sprintf "%s %s %s %s %s" sc_s sec_ko sec_en lbl_ko lbl_en
           in
           let matches_alias =
             List.exists (String.equal (String.lowercase_ascii q)) extra_aliases
           in
           if Option.is_none (fuzzy_opt search_s) && not matches_alias then None
           else
               let badge =
                 match it.shortcut with
                 | Some s -> Printf.sprintf "[%s]" s
                 | None -> "→"
               in
               Some
                 {
                   section = Pal_sec_workspaces;
                   badge;
                   title = lbl;
                   meta = sec_lbl;
                   tone = Some Theme.Status_ok;
                   action = Pal_menu_target it.target;
                 })
    |> cap_section Pal_sec_workspaces (if String.equal q "" then 6 else 12)
  in
  let keeper_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) then []
    else
    Fleet_roster.filtered_keepers { m.fleet with filter_query = "" }
    |> List.filter_map (fun (k : Wire_keepers_roster.keeper_summary) ->
           match fuzzy_opt (k.name ^ " " ^ k.company) with
           | None -> None
           | Some _ ->
               let badge, tone, meta = keeper_badge_tone_meta ~lang k in
               Some
                 {
                   section = Pal_sec_keepers;
                   badge;
                   title = k.name;
                   meta;
                   tone = Some tone;
                   action = Pal_dive_keeper k.name;
                 })
    |> cap_section Pal_sec_keepers (if String.equal q "" then 3 else 6)
  in
  let company_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) then []
    else
    Fleet_roster.company_groups m.fleet
    |> List.filter_map (fun (g : Keeper_companies.company_group) ->
           match fuzzy_opt g.company with
           | None -> None
           | Some _ ->
               Some
                 {
                   section = Pal_sec_companies;
                   badge = "CO";
                   title = g.company;
                   meta = Printf.sprintf "%d keepers" (List.length g.keepers);
                   tone = None;
                   action = Pal_select_company g.company;
                 })
    |> cap_section Pal_sec_companies (if String.equal q "" then 2 else 5)
  in
  let goal_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) then []
    else
    Work_store.goals m.work
    |> List.filter_map (fun (g : Wire_goals.goal) ->
           match fuzzy_opt (g.id ^ " " ^ g.title) with
           | None -> None
           | Some _ ->
               Some
                 {
                   section = Pal_sec_goals_tasks;
                   badge = "G";
                   title = g.title;
                   meta = Wire_goals.goal_phase_to_string g.phase;
                   tone = Some Theme.Status_ok;
                   action = Pal_dive_goal g.id;
                 })
  in
  let task_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) then []
    else
    Work_store.tasks m.work
    |> List.filter_map (fun (t : Wire_tasks.task) ->
           match fuzzy_opt (t.id ^ " " ^ t.title) with
           | None -> None
           | Some _ ->
               Some
                 {
                   section = Pal_sec_goals_tasks;
                   badge = "T";
                   title = t.title;
                   meta = t.id;
                   tone = None;
                   action = Pal_dive_task t.id;
                 })
  in
  let goals_tasks_entries =
    cap_section Pal_sec_goals_tasks
      (if String.equal q "" then 2 else 5)
      (goal_entries @ task_entries)
  in
  let board_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Member_read) then []
    else
    Knowledge_board_store.filtered_posts { m.knowledge with filter_query = "" }
    |> List.filter_map (fun (p : Wire_board.board_post) ->
           match fuzzy_opt (p.title ^ " " ^ p.author) with
           | None -> None
           | Some _ ->
               Some
                 {
                   section = Pal_sec_board_wiki;
                   badge = "#";
                   title = p.title;
                   meta = p.author;
                   tone = None;
                   action = Pal_dive_thread p.id;
                 })
  in
  let wiki_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) then []
    else
    match Observed.to_option m.knowledge.wiki_index with
    | None -> []
    | Some wi ->
        wi.pages
        |> List.filter_map (fun (p : Wire_wiki.wiki_page_summary) ->
               match fuzzy_opt (p.slug ^ " " ^ p.title) with
               | None -> None
               | Some _ ->
                   Some
                     {
                       section = Pal_sec_board_wiki;
                       badge = "W";
                       title = p.title;
                       meta = p.slug;
                       tone = Some Theme.Status_active;
                       action = Pal_dive_wiki p.slug;
                     })
  in
  let board_wiki_entries =
    cap_section Pal_sec_board_wiki
      (if String.equal q "" then 2 else 5)
      (board_entries @ wiki_entries)
  in
  let sandbox_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Admin_only) then []
    else
    let items =
      match Infra_store.sandbox_snapshot m.infra with
      | None -> []
      | Some sb ->
          let vms =
            List.filter_map
              (fun (g : Wire_infra.microvm_guest) ->
                match fuzzy_opt (g.keeper ^ " " ^ g.guest_name) with
                | None -> None
                | Some _ ->
                    Some
                      {
                        section = Pal_sec_sandboxes;
                        badge = "VM";
                        title = g.keeper;
                        meta = g.backend;
                        tone = Some Theme.Status_active;
                        action = Pal_dive_sandbox g.keeper;
                      })
              sb.microvm_guests
          in
          let sshs =
            List.filter_map
              (fun (p : Wire_infra.ssh_pool) ->
                match fuzzy_opt (p.pool_name ^ " " ^ p.host) with
                | None -> None
                | Some _ ->
                    Some
                      {
                        section = Pal_sec_sandboxes;
                        badge = "SSH";
                        title = p.pool_name;
                        meta = Printf.sprintf "%s:%d" p.host p.port;
                        tone = Some Theme.Status_active;
                        action = Pal_open_infra_sandboxes p.pool_name;
                      })
              sb.ssh_pools
          in
          vms @ sshs
    in
    cap_section Pal_sec_sandboxes (if String.equal q "" then 2 else 4) items
  in
  let settings_entries =
    if not (Rbac.can_admin m.auth_session) then []
    else
    let items =
      match Observed.to_option m.config.schema with
      | None -> []
      | Some sc ->
          sc.sections
          |> List.concat_map (fun (s : Wire_config.schema_section) ->
                 let tab = Wire_config.settings_tab_of_category s.category in
                 List.filter_map
                   (fun (f : Wire_config.schema_field) ->
                     let leaf = Config_store.field_label ~lang f in
                     match fuzzy_opt (f.full_key ^ " " ^ leaf) with
                     | None -> None
                     | Some _ ->
                         Some
                           {
                             section = Pal_sec_settings;
                             badge = "CFG";
                             title = leaf;
                             meta = f.full_key;
                             tone = None;
                             action =
                               Pal_open_setting { full_key = f.full_key; tab };
                           })
                   s.fields)
    in
    cap_section Pal_sec_settings (if String.equal q "" then 2 else 5) items
  in
  let slash_entries =
    Slash.filter ~query:q ~lang
    |> List.filter (fun (s : Slash.spec) ->
           Rbac_policy.can_run_slash_command_id m.auth_session s.id)
    |> List.map (fun (s : Slash.spec) ->
           {
             section = Pal_sec_slash;
             badge = s.name;
             title = Say.resolve lang s.description;
             meta =
               (match s.arg_hint with
               | Some h -> Say.resolve lang h
               | None -> "");
             tone = Some Theme.Status_active;
             action = Pal_slash_spec s;
           })
  in
  ( cmd_entries @ ws_entries @ keeper_entries @ company_entries
    @ goals_tasks_entries @ board_wiki_entries @ sandbox_entries
    @ settings_entries @ slash_entries
  , List.rev !overflow )

let palette_entries (m : Model.t) : palette_entry list =
  fst (palette_entries_with_overflow m)

let discord_sources_in_history ~keeper (m : Model.t) =
  let single_line text =
    text |> Chat_secrets.scrub_secrets_in_text
    |> String.map (function '\r' | '\n' | '\t' -> ' ' | c -> c)
    |> Masc_tui_term.Grapheme.truncate_to_width ~max_width:100
  in
  let source (row : Wire_chat_history.chat_message) =
    let discord_source name origin =
      if String.equal row.id "" then None
      else
        Some ({ target = { keeper; chat_id = row.id; origin };
                speaker = single_line name; excerpt = single_line row.content }
              : Model.discord_source)
    in
    match row.role with
    | Wire_chat_history.Role_user
    | Wire_chat_history.Role_assistant
    | Wire_chat_history.Role_system
    | Wire_chat_history.Role_approval _
    | Wire_chat_history.Role_tool
    | Wire_chat_history.Role_request_failure -> None
    | Wire_chat_history.Role_peer
        { peer =
            ( Wire_chat_history.Peer_keeper _
            | Wire_chat_history.Peer_agent_session _
            | Wire_chat_history.Peer_unresolved _ );
          surface = _ } ->
        None
    | Wire_chat_history.Role_peer { peer = Wire_chat_history.Peer_external name; surface } ->
        (match surface with
         | Some (Wire_chat_history.Surface_discord { reply_origin = Some origin; _ }) ->
             discord_source name origin
         | Some (Wire_chat_history.Surface_discord { reply_origin = None; _ })
         | Some
             ( Wire_chat_history.Surface_dashboard
             | Wire_chat_history.Surface_agent
             | Wire_chat_history.Surface_broadcast
             | Wire_chat_history.Surface_slack _
             | Wire_chat_history.Surface_telegram _
             | Wire_chat_history.Surface_webhook
             | Wire_chat_history.Surface_gate _ )
         | None -> None)
  in
  match Option.bind (Fleet_state.String_map.find_opt keeper m.fleet.chat_histories)
          Observed.to_option with
  | Some page -> List.rev page.messages |> List.filter_map source
  | None -> []

let palette_discord_sources (m : Model.t) =
  match m.palette.mode with
  | Model.Palette_discord_replies { epoch; workspace; sources }
    when Epoch.is_current ~current:m.epoch ~reply:epoch
         && Model.expected_workspace_of m = Some workspace ->
      List.filter
        (fun ({ target; speaker; excerpt } : Model.discord_source) ->
          let origin = target.origin in
          Option.is_some
            (fuzzy_score ~query:m.palette.query
               (String.concat " " [ speaker; excerpt; origin.channel_id;
                                    origin.original_message_id ])))
        sources
  | Model.Palette_commands
  | Model.Palette_keepers
  | Model.Palette_discord_replies _ ->
      []

let palette_section_rank = function
  | Pal_sec_commands -> 0
  | Pal_sec_workspaces -> 1
  | Pal_sec_keepers -> 2
  | Pal_sec_companies -> 3
  | Pal_sec_goals_tasks -> 4
  | Pal_sec_board_wiki -> 5
  | Pal_sec_sandboxes -> 6
  | Pal_sec_settings -> 7
  | Pal_sec_slash -> 8

let equal_palette_section a b =
  Int.equal (palette_section_rank a) (palette_section_rank b)

type command_row =
  | Row_header of palette_section
  | Row_overflow of int
  | Row_entry of {
      selectable_idx : int;
      entry : palette_entry;
    }

let command_rows (m : Model.t) =
  let entries, overflow = palette_entries_with_overflow m in
  let overflow_for sec =
    List.find_map
      (fun (s, n) -> if equal_palette_section s sec then Some n else None)
      overflow
  in
  let rows = ref [] in
  let prev_sec = ref None in
  let flush_overflow () =
    match !prev_sec with
    | None -> ()
    | Some sec -> (
        match overflow_for sec with
        | Some n when n > 0 -> rows := Row_overflow n :: !rows
        | Some _ | None -> ())
  in
  List.iteri
    (fun selectable_idx (entry : palette_entry) ->
      let changed =
        match !prev_sec with
        | Some s -> not (equal_palette_section s entry.section)
        | None -> true
      in
      if changed then begin
        flush_overflow ();
        rows := Row_header entry.section :: !rows;
        prev_sec := Some entry.section
      end;
      rows := Row_entry { selectable_idx; entry } :: !rows)
    entries;
  flush_overflow ();
  List.rev !rows

let show_mode_bar ~inner_h (mode : Model.palette_mode) =
  inner_h >= 4
  &&
  match mode with
  | Model.Palette_discord_replies _ -> false
  | Model.Palette_commands | Model.Palette_keepers -> true

let list_height_for_inner ~inner_h (mode : Model.palette_mode) =
  Int.max 0 (inner_h - if show_mode_bar ~inner_h mode then 3 else 2)

let list_height (m : Model.t) =
  let modal_h = Int.min (Int.max 0 (m.viewport.rows - 4)) 22 in
  let inner_h = Int.max 0 (modal_h - 2) in
  Int.max 1 (list_height_for_inner ~inner_h m.palette.mode)

type visual_bounds = {
  selectable_len : int;
  total_rows : int;
  selected_row_pos : int;
}

let visual_bounds ?selected (m : Model.t) =
  let sel = match selected with Some s -> s | None -> m.palette.selected in
  match m.palette.mode with
  | Model.Palette_commands ->
      let rows = command_rows m in
      let selectable_len =
        List.fold_left
          (fun acc -> function
            | Row_entry _ -> acc + 1
            | Row_header _ | Row_overflow _ -> acc)
          0 rows
      in
      let total_rows = List.length rows in
      let clamped_sel = Text_util.clamp_index selectable_len sel in
      let rec find i = function
        | [] -> 0
        | Row_entry { selectable_idx; _ } :: _
          when selectable_len > 0 && Int.equal selectable_idx clamped_sel ->
            i
        | (Row_header _ | Row_overflow _ | Row_entry _) :: rest ->
            find (i + 1) rest
      in
      { selectable_len; total_rows; selected_row_pos = find 0 rows }
  | Model.Palette_keepers ->
      let len = List.length (palette_filtered_keepers m) in
      let clamped_sel = Text_util.clamp_index len sel in
      { selectable_len = len; total_rows = len; selected_row_pos = clamped_sel }
  | Model.Palette_discord_replies _ ->
      let len = List.length (palette_discord_sources m) in
      let clamped_sel = Text_util.clamp_index len sel in
      { selectable_len = len; total_rows = len; selected_row_pos = clamped_sel }

let compute_scroll_for_selection ~selected (m : Model.t) =
  let { selectable_len; total_rows; selected_row_pos } =
    visual_bounds ~selected m
  in
  if selectable_len = 0 || total_rows = 0 then 0
  else
    let list_h = list_height m in
    let scroll, _ =
      Masc_tui_ui.Table.compute_viewport ~total_rows ~viewport_rows:list_h
        ~scroll:m.nav.palette_scroll_offset
        ~selected:(Some selected_row_pos)
    in
    let clamped_sel = Text_util.clamp_index selectable_len selected in
    if clamped_sel = 0 && selected_row_pos = 1 && scroll = 1 && list_h >= 2 then
      0
    else scroll

let palette_len (m : Model.t) =
  match m.palette.mode with
  | Model.Palette_commands -> List.length (palette_entries m)
  | Model.Palette_keepers -> List.length (palette_filtered_keepers m)
  | Model.Palette_discord_replies _ -> List.length (palette_discord_sources m)
