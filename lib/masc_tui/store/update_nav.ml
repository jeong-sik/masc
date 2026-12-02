open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let drop_last_utf8 = Text_util.drop_last_utf8
let clamp_utf8_cursor = Text_util.clamp_utf8_cursor
let prev_utf8_boundary = Text_util.prev_utf8_boundary
let next_utf8_boundary = Text_util.next_utf8_boundary

let insert_at_cursor ~text ~cursor ~insert =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  let before = String.sub text 0 c in
  let after = String.sub text c (len - c) in
  (before ^ insert ^ after, c + String.length insert)

let backspace_at_cursor ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c <= 0 then (text, 0)
  else
    let prev = prev_utf8_boundary text c in
    (String.sub text 0 prev ^ String.sub text c (len - c), prev)

let delete_at_cursor ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c >= len then (text, c)
  else
    let next = next_utf8_boundary text c in
    (String.sub text 0 c ^ String.sub text next (len - next), c)

let move_cursor_utf8 dir ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  match dir with
  | `Left -> prev_utf8_boundary text c
  | `Right -> next_utf8_boundary text c
  | `Home -> 0
  | `End -> len

let kill_to_start ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c <= 0 then (text, 0) else (String.sub text c (len - c), 0)

let kill_word_back ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c <= 0 then (text, 0)
  else
    let is_sep ch = Char.equal ch ' ' || Char.equal ch '\t' || Char.equal ch '/' in
    let rec skip_sep i =
      if i > 0 && is_sep text.[i - 1] then skip_sep (i - 1) else i
    in
    let rec skip_word i =
      if i > 0 && not (is_sep text.[i - 1]) then
        skip_word (prev_utf8_boundary text i)
      else i
    in
    let start = skip_word (skip_sep c) in
    (String.sub text 0 start ^ String.sub text c (len - c), start)

let contains_ci = Store_scroll.contains_ci
let clamp_index = Store_scroll.clamp_index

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
    else if contains_ci ~needle:q t then Some (500 - (t_len - q_len))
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

let trim_left s =
  let len = String.length s in
  let rec skip i =
    if i < len && (Char.equal s.[i] ' ' || Char.equal s.[i] '\t') then
      skip (i + 1)
    else i
  in
  let start = skip 0 in
  if start = 0 then s else String.sub s start (len - start)

type popup_candidate_kind =
  | Popup_slash_cmd of Slash.spec
  | Popup_slash_arg of {
      spec : Slash.spec;
      arg : string;
      full_text : string;
    }
  | Popup_mention of Wire_fleet.keeper_summary

type popup_candidate = {
  kind : popup_candidate_kind;
  trigger : string;
  label : string;
  detail : string option;
}

type composer_popup_menu = {
  query : string;
  items : popup_candidate list;
  context : Drafts.popup_context;
  selected : int option;
  navigated : bool;
}

type composer_popup =
  | Composer_popup_none
  | Composer_popup_slash of composer_popup_menu
  | Composer_popup_mention of composer_popup_menu

let slash_spec_takes_arg (spec : Slash.spec) = Option.is_some spec.arg_hint

let slash_draft_arguments trimmed =
  let len = String.length trimmed in
  let rec first_blank i =
    if i >= len then None
    else match trimmed.[i] with ' ' | '\t' -> Some i | _ -> first_blank (i + 1)
  in
  match first_blank 0 with
  | None -> None
  | Some i ->
      let rest = String.trim (String.sub trimmed i (len - i)) in
      if String.equal rest "" then None else Some rest

(* Enter on the command popup. The popup ranks commands by the text before
   the cursor, so with the cursor inside the draft's first word its highlight
   can name another command than the word the draft already spells. *)
type command_popup_enter =
  | Submit_draft
  | Complete_word of string
  | Use_choice

let command_popup_enter ~navigated trimmed =
  match (slash_draft_arguments trimmed, navigated) with
  (* Arguments follow the word: send what is written. A word that is not a
     command, or arguments it refuses, end in a warning and keep the draft. *)
  | Some _, false -> Submit_draft
  (* The user picked another command for these arguments: write it in and
     let the next Enter send it. *)
  | Some args, true -> Complete_word args
  (* The draft spells a whole command: run that one, not the highlight. *)
  | None, false -> (
      match Slash.parse trimmed with Ok _ -> Submit_draft | Error _ -> Use_choice)
  | None, true -> Use_choice

let slash_spec_requires_arg (spec : Slash.spec) =
  match spec.id with
  | Slash.Cmd_btw | Slash.Cmd_attach | Slash.Cmd_page | Slash.Cmd_ctl | Slash.Cmd_gate
  | Slash.Cmd_exec | Slash.Cmd_skill | Slash.Cmd_prompt | Slash.Cmd_lane
  | Slash.Cmd_addon | Slash.Cmd_browser ->
      true
  | Slash.Cmd_pulse
  | Slash.Cmd_work
  | Slash.Cmd_knowledge
  | Slash.Cmd_keepers
  | Slash.Cmd_runtime
  | Slash.Cmd_infra
  | Slash.Cmd_keeper
  | Slash.Cmd_model
  | Slash.Cmd_config
  | Slash.Cmd_account
  | Slash.Cmd_incidents
  | Slash.Cmd_jump
  | Slash.Cmd_voice
  | Slash.Cmd_detach
  | Slash.Cmd_paste_image
  | Slash.Cmd_play
  | Slash.Cmd_stop
  | Slash.Cmd_music
  | Slash.Cmd_wake
  | Slash.Cmd_up
  | Slash.Cmd_resume
  | Slash.Cmd_pause
  | Slash.Cmd_down
  | Slash.Cmd_queue
  | Slash.Cmd_context
  | Slash.Cmd_preset
  | Slash.Cmd_tools
  | Slash.Cmd_clear
  | Slash.Cmd_theme
  | Slash.Cmd_lang
  | Slash.Cmd_help
  | Slash.Cmd_restart
  | Slash.Cmd_discord_reply
  | Slash.Cmd_quit ->
      false

let resolve_slash_arg_candidates ?cmd_name (m : Model.t) (spec : Slash.spec)
    ~arg_raw =
  let cmd_prefix = Option.value cmd_name ~default:spec.name in
  match spec.id with
  | Slash.Cmd_theme | Slash.Cmd_lang | Slash.Cmd_tools | Slash.Cmd_ctl
  | Slash.Cmd_gate | Slash.Cmd_skill | Slash.Cmd_prompt | Slash.Cmd_preset
  | Slash.Cmd_lane | Slash.Cmd_addon | Slash.Cmd_browser ->
      let prefix_matches = Slash.complete ~prefix:(spec.name ^ " " ^ arg_raw) in
      let all_for_cmd =
        if prefix_matches <> [] then prefix_matches
        else
          Slash.complete ~prefix:(spec.name ^ " ")
          |> List.filter (fun full -> contains_ci ~needle:arg_raw full)
      in
      List.filter_map
        (fun full ->
          match String.index_opt full ' ' with
          | None -> None
          | Some sp ->
              let arg =
                String.trim (String.sub full (sp + 1) (String.length full - sp - 1))
              in
              Some
                {
                  kind = Popup_slash_arg { spec; arg; full_text = full };
                  trigger = full;
                  label = Say.resolve m.lang spec.description;
                  detail = Some arg;
                })
        all_for_cmd
  | Slash.Cmd_keeper
  | Slash.Cmd_wake
  | Slash.Cmd_up
  | Slash.Cmd_resume
  | Slash.Cmd_pause
  | Slash.Cmd_down ->
      let preferred_keeper =
        match spec.id with
        | Slash.Cmd_wake
        | Slash.Cmd_up
        | Slash.Cmd_resume
        | Slash.Cmd_pause
        | Slash.Cmd_down ->
            Model.target_keeper_for_lifecycle m
        | Slash.Cmd_keeper
        | Slash.Cmd_pulse
        | Slash.Cmd_work
        | Slash.Cmd_knowledge
        | Slash.Cmd_keepers
        | Slash.Cmd_runtime
        | Slash.Cmd_infra
        | Slash.Cmd_model
        | Slash.Cmd_config
        | Slash.Cmd_account
        | Slash.Cmd_incidents
        | Slash.Cmd_jump
        | Slash.Cmd_voice
        | Slash.Cmd_attach
        | Slash.Cmd_detach
        | Slash.Cmd_paste_image
        | Slash.Cmd_play
        | Slash.Cmd_stop
        | Slash.Cmd_page
        | Slash.Cmd_music
        | Slash.Cmd_btw
        | Slash.Cmd_queue
        | Slash.Cmd_context
        | Slash.Cmd_ctl
        | Slash.Cmd_gate
        | Slash.Cmd_exec
        | Slash.Cmd_skill
        | Slash.Cmd_prompt
        | Slash.Cmd_preset
        | Slash.Cmd_lane
        | Slash.Cmd_addon
        | Slash.Cmd_browser
        | Slash.Cmd_tools
        | Slash.Cmd_clear
        | Slash.Cmd_theme
        | Slash.Cmd_lang
        | Slash.Cmd_help
        | Slash.Cmd_restart
        | Slash.Cmd_discord_reply
        | Slash.Cmd_quit ->
            None
      in
      let rank_keeper (k : Wire_fleet.keeper_summary) =
        let q = String.lowercase_ascii (String.trim arg_raw) in
        let n = String.lowercase_ascii k.name in
        let is_preferred =
          Option.equal String.equal preferred_keeper (Some k.name)
        in
        if String.equal q "" then if is_preferred then 0 else 1
        else if String.equal n q then 0
        else if String.starts_with ~prefix:q n then 1
        else if contains_ci ~needle:q k.name then 2
        else 3
      in
      Fleet_store.keepers_list m.fleet
      |> List.filter (fun (k : Wire_fleet.keeper_summary) ->
             contains_ci ~needle:arg_raw k.name
             || contains_ci ~needle:arg_raw k.company)
      |> List.stable_sort (fun a b ->
             Int.compare (rank_keeper a) (rank_keeper b))
      |> List.map (fun (k : Wire_fleet.keeper_summary) ->
             let full_text = cmd_prefix ^ " " ^ k.name in
             {
               kind = Popup_slash_arg { spec; arg = k.name; full_text };
               trigger = full_text;
               label = k.company;
               detail = Some k.runtime_id;
             })
  | Slash.Cmd_model ->
      let rank_model (r : Wire_runtime.runtime_option) =
        let q = String.lowercase_ascii (String.trim arg_raw) in
        let id = String.lowercase_ascii r.id in
        if String.equal q "" then 0
        else if String.equal id q then 0
        else if String.starts_with ~prefix:q id then 1
        else if contains_ci ~needle:q r.id then 2
        else 3
      in
      Runtime_store.runtime_options m.runtime
      |> List.filter (fun (r : Wire_runtime.runtime_option) ->
             contains_ci ~needle:arg_raw r.id
             || contains_ci ~needle:arg_raw r.provider
             ||
             match r.model with
             | Some mdl -> contains_ci ~needle:arg_raw mdl
             | None -> false)
      |> List.stable_sort (fun a b -> Int.compare (rank_model a) (rank_model b))
      |> List.map (fun (r : Wire_runtime.runtime_option) ->
             let full_text = spec.name ^ " " ^ r.id in
             {
               kind = Popup_slash_arg { spec; arg = r.id; full_text };
               trigger = full_text;
               label = r.provider;
               detail = r.model;
             })
  | Slash.Cmd_exec ->
      let q = String.trim arg_raw in
      let names =
        match Observed.to_option m.runtime.mcp_tools_list with
        | Some xs when xs <> [] ->
            List.map
              (fun (e : Wire_runtime.mcp_tool_schema_entry) ->
                (e.name, Option.value e.description ~default:"MCP tool"))
              xs
        | Some _ | None -> (
            match Observed.to_option m.runtime.tools_dashboard with
            | Some d ->
                List.map
                  (fun (e : Wire_runtime.tool_catalog_entry) ->
                    (e.name, Option.value e.description ~default:e.domain))
                  d.entries
            | None -> [])
      in
      names
      |> List.filter (fun (name, desc) ->
             String.equal q ""
             || contains_ci ~needle:q name
             || contains_ci ~needle:q desc)
      |> List.filteri (fun i _ -> i < 20)
      |> List.map (fun (name, desc) ->
             let full_text = spec.name ^ " " ^ name in
             {
               kind = Popup_slash_arg { spec; arg = name; full_text };
               trigger = full_text;
               label = desc;
               detail = Some "{}";
             })
  | Slash.Cmd_pulse
  | Slash.Cmd_work
  | Slash.Cmd_knowledge
  | Slash.Cmd_keepers
  | Slash.Cmd_runtime
  | Slash.Cmd_infra
  | Slash.Cmd_config
  | Slash.Cmd_account
  | Slash.Cmd_incidents
  | Slash.Cmd_jump
  | Slash.Cmd_voice
  | Slash.Cmd_attach
  | Slash.Cmd_detach
  | Slash.Cmd_paste_image
  | Slash.Cmd_play
  | Slash.Cmd_stop
  | Slash.Cmd_page
  | Slash.Cmd_music
  | Slash.Cmd_btw
  | Slash.Cmd_queue
  | Slash.Cmd_context
  | Slash.Cmd_clear
  | Slash.Cmd_help
  | Slash.Cmd_restart
  | Slash.Cmd_discord_reply
  | Slash.Cmd_quit ->
      []

let resolve_composer_popup (m : Model.t) : composer_popup =
  let menu constructor ~query ~context items =
    match Drafts.popup_choice ~context m.drafts with
    | None when items = [] -> Composer_popup_none
    | None ->
        constructor { query; items; context; selected = Some 0; navigated = false }
    | Some trigger -> (
        match List.find_index (fun item -> String.equal item.trigger trigger) items with
        | Some selected ->
            constructor { query; items; context; selected = Some selected; navigated = true }
        | None ->
            constructor { query; items; context; selected = None; navigated = false })
  in
  let slash menu = Composer_popup_slash menu in
  let mention menu = Composer_popup_mention menu in
  if
    Option.is_some m.nav.overlay
    || (not (Drafts.is_focused m.drafts))
    || m.drafts.popup_dismissed
  then Composer_popup_none
  else
    let draft = Drafts.current_draft m.drafts in
    let text = draft.text in
    let len = String.length text in
    let cursor = max 0 (min len draft.cursor) in
    let prefix = String.sub text 0 cursor in
    let left_trimmed = trim_left text in
    let lt_len = String.length left_trimmed in
    let leading_spaces = len - lt_len in
    if
      lt_len > 0
      && Char.equal left_trimmed.[0] '/'
      && (not (String.contains text '\n'))
      && cursor > leading_spaces
    then
      let prefix_trimmed = trim_left prefix in
      let pt_len = String.length prefix_trimmed in
      match String.index_opt prefix_trimmed ' ' with
      | None ->
          let query = String.sub prefix_trimmed 1 (max 0 (pt_len - 1)) in
          (* The cursor can sit inside the word, so the prefix alone may not
             spell an unlisted command that the whole draft does. *)
          let specs =
            if Slash.names_unlisted_command left_trimmed then []
            else
              Slash.filter ~query ~lang:m.lang
              |> List.filter (fun (s : Slash.spec) ->
                     Rbac_policy.can_run_slash_command_id m.auth_session s.id)
          in
          let items =
            List.map
              (fun (s : Slash.spec) ->
                {
                  kind = Popup_slash_cmd s;
                  trigger = s.name;
                  label = Say.resolve m.lang s.description;
                  detail = Option.map (Say.resolve m.lang) s.arg_hint;
                })
              specs
          in
          menu slash ~query ~context:(Drafts.Slash_command query) items
      | Some sp -> (
          let cmd_tok =
            String.lowercase_ascii (String.sub prefix_trimmed 0 sp)
          in
          let arg_raw =
            String.trim
              (String.sub prefix_trimmed (sp + 1) (pt_len - sp - 1))
          in
          match
            List.find_opt
              (fun (s : Slash.spec) ->
                String.equal (String.lowercase_ascii s.name) cmd_tok
                || (String.equal cmd_tok "/boot"
                    && Slash.equal_command_id s.id Slash.Cmd_up))
              Slash.all
          with
          | None -> Composer_popup_none
          | Some spec ->
              let items =
                resolve_slash_arg_candidates ~cmd_name:cmd_tok m spec ~arg_raw
              in
              menu slash ~query:arg_raw
                ~context:(Drafts.Slash_argument { command = cmd_tok; query = arg_raw }) items)
    else
      match String.rindex_opt prefix '@' with
      | Some idx
        when idx = 0
             || Char.equal prefix.[idx - 1] ' '
             || Char.equal prefix.[idx - 1] '\n' ->
          let after = String.sub prefix (idx + 1) (cursor - idx - 1) in
          if String.contains after ' ' || String.contains after '\n' then
            Composer_popup_none
          else
            let rank_keeper (k : Wire_fleet.keeper_summary) =
              let q = String.lowercase_ascii (String.trim after) in
              let n = String.lowercase_ascii k.name in
              if String.equal q "" then 0
              else if String.equal n q then 0
              else if String.starts_with ~prefix:q n then 1
              else if contains_ci ~needle:q k.name then 2
              else 3
            in
            let keepers =
              Fleet_store.filtered_keepers { m.fleet with filter_query = "" }
              |> List.filter (fun (k : Wire_fleet.keeper_summary) ->
                     contains_ci ~needle:after k.name
                     || contains_ci ~needle:after k.company)
              |> List.stable_sort (fun a b ->
                     Int.compare (rank_keeper a) (rank_keeper b))
            in
            let items =
              List.map
                (fun (k : Wire_fleet.keeper_summary) ->
                  {
                    kind = Popup_mention k;
                    trigger = "@" ^ k.name;
                    label = k.company;
                    detail = Some k.runtime_id;
                  })
                keepers
            in
            menu mention ~query:after
              ~context:(Drafts.Mention { start = idx; query = after }) items
      | Some _ | None -> Composer_popup_none

let apply_popup_completion (cand : popup_candidate) (m : Model.t) : Model.t =
  match cand.kind with
  | Popup_slash_cmd spec ->
      let draft_text = String.trim (Drafts.current_draft m.drafts).text in
      let completed =
        match slash_draft_arguments draft_text with
        | Some args -> spec.name ^ " " ^ args
        | None -> if slash_spec_takes_arg spec then spec.name ^ " " else spec.name
      in
      { m with drafts = Drafts.set_current_text completed m.drafts }
  | Popup_slash_arg { full_text; _ } ->
      { m with drafts = Drafts.set_current_text full_text m.drafts }
  | Popup_mention k ->
      let draft = Drafts.current_draft m.drafts in
      let len = String.length draft.text in
      let cursor = max 0 (min len draft.cursor) in
      let prefix = String.sub draft.text 0 cursor in
      let suffix = String.sub draft.text cursor (len - cursor) in
      let before =
        match String.rindex_opt prefix '@' with
        | Some idx -> String.sub prefix 0 idx
        | None -> prefix
      in
      let trailing =
        if String.starts_with ~prefix:" " suffix then "" else " "
      in
      let inserted = "@" ^ k.name ^ trailing in
      let next_text = before ^ inserted ^ suffix in
      let next_cursor = String.length before + String.length inserted in
      let drafts =
        if String.equal (String.trim before) "" then
          (* Leading @mention switches the target keeper directly so pressing
             Enter routes to the mentioned keeper instead of the previous one. *)
          let d0 =
            if String.equal (String.trim suffix) "" then
              Drafts.clear_current_draft_text m.drafts
            else m.drafts
          in
          d0
          |> Drafts.set_active_keeper k.name
          |> Drafts.set_current_text_and_cursor ~text:next_text
               ~cursor:next_cursor
        else
          Drafts.set_current_text_and_cursor ~text:next_text ~cursor:next_cursor
            m.drafts
      in
      { m with drafts }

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

let keeper_health_glyph_and_tone = function
  | Wire_fleet.Keeper_healthy -> (Glyph.Live_healthy, Theme.Status_ok)
  | Wire_fleet.Keeper_working -> (Glyph.Live_working, Theme.Status_active)
  | Wire_fleet.Keeper_idle -> (Glyph.Live_idle, Theme.Status_historical)
  | Wire_fleet.Keeper_degraded ->
      (Glyph.Warning_triangle, Theme.Status_attention)
  | Wire_fleet.Keeper_recovering | Wire_fleet.Keeper_booting ->
      (Glyph.Transport_reconnecting, Theme.Status_active)
  | Wire_fleet.Keeper_failing | Wire_fleet.Keeper_offline ->
      (Glyph.Live_failing, Theme.Status_critical)
  | Wire_fleet.Keeper_paused -> (Glyph.Live_paused, Theme.Status_historical)

let take_n n xs =
  let rec go k acc = function
    | _ when k <= 0 -> List.rev acc
    | [] -> List.rev acc
    | x :: rest -> go (k - 1) (x :: acc) rest
  in
  go n [] xs

let expected_workspace_of (m : Model.t) : Wire_work.expected_workspace option =
  match m.server_identity.workspace with
  | Some ws -> Some { base_path = ws.base_path; masc_root = ws.masc_root }
  | None -> None

let sync_config_for_keeper_tab ~name ~tab (config : Config_store.t) =
  match tab with
  | Nav.Keeper_config ->
      let config = Config_store.set_target (Wire_config.Target_keeper name) config in
      if Nav.equal_settings_tab config.active_tab Nav.Settings_general_ui then
        Config_store.set_tab Nav.Settings_keepers_companies config
      else config
  | Nav.Keeper_chat
  | Nav.Keeper_trace
  | Nav.Keeper_memory
  | Nav.Keeper_work_sandbox
  | Nav.Keeper_identity ->
      Config_store.cancel_edit_field config

let close_board_recovery (k : Knowledge_store.t) =
  { k with board_recovery = Board_recovery.close k.board_recovery }

let clear_btw_if_leaving (m : Model.t) drafts =
  if Option.exists (Nav.equal_overlay (Nav.Inline_action Nav.Btw_query)) m.nav.overlay then
    Drafts.clear_btw drafts
  else drafts

let sync_config_for_keeper_view (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Settings _) -> m
  | Some
      ( Nav.Palette
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ )
  | None -> (
      match Model.active_inspector m with
      | Some _ -> m
      | None -> (
          match m.nav.workspace, Model.selected_keeper_name m with
          | Nav.Keepers, Some name ->
              let knowledge0 =
                if Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
                then
                  if
                    Option.equal String.equal m.knowledge.memory_diff_keeper
                      (Some name)
                  then m.knowledge
                  else
                    Knowledge_store.set_memory_diff_keeper (Some name)
                      m.knowledge
                else
                  m.knowledge
                  |> Knowledge_store.close_memory_reading
                  |> Knowledge_store.close_memory_diagram
              in
              let knowledge =
                if
                  Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_work_sandbox
                then knowledge0
                else close_board_recovery knowledge0
              in
              {
                m with
                config =
                  sync_config_for_keeper_tab ~name
                    ~tab:m.fleet.keeper_dive_tab m.config;
                knowledge;
              }
          | Nav.Keepers, None ->
              {
                m with
                knowledge =
                  m.knowledge
                  |> Knowledge_store.close_memory_reading
                  |> Knowledge_store.close_memory_diagram
                  |> close_board_recovery;
              }
          | (Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra), _ ->
              m))

let close_drawer_if_floating (m : Model.t) =
  if Model.sidebar_drawer_open m then None else m.nav.sidebar_open

let exit_sidebar_focus (m : Model.t) =
  {
    m with
    nav =
      {
        m.nav with
        sidebar_focused = false;
        sidebar_open = close_drawer_if_floating m;
      };
  }

let sidebar_inner_height (m : Model.t) =
  match Model.sidebar_rect m with
  | Some sr -> Int.max 1 (sr.h - 2)
  | None -> Int.max 1 (Model.inner_body_height m - 2)

let enter_sidebar_focus (m : Model.t) =
  let cursor = Nav.menu_item_index (Model.active_menu_target m) in
  let inner_h = sidebar_inner_height m in
  let scroll =
    Model.sidebar_viewport_start ~inner_h ~scroll:m.nav.sidebar_scroll ~cursor
  in
  {
    m with
    nav =
      {
        m.nav with
        overlay = None;
        filter_focused = false;
        sidebar_focused = true;
        sidebar_cursor = cursor;
        sidebar_scroll = scroll;
      };
    drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m;
    config = Config_store.cancel_edit_field m.config;
    inline_modal = None;
    ask_modal =
      (if Model.has_preserved_ask_return m.nav then m.ask_modal else None);
  }
let switch_workspace (m : Model.t) ws =
  let nav =
    {
      m.nav with
      workspace = ws;
      inspector = None;
      inspector_return = None;
      workspace_return_stack = [];
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_store.unpin_memory_diff_revs
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
    |> Knowledge_store.clear_armed_vote
    |> Knowledge_store.clear_pending_artifact_revision
    |> close_board_recovery
  in
  let attention =
    match ws with
    | Nav.Work when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox ->
        Attention.sync_selection ~query:m.work.filter_query m.attention
    | Nav.Pulse -> Attention.sync_selection ~query:"" m.attention
    | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
        m.attention
  in
  let next =
    {
      m with
      nav;
      drafts;
      config;
      knowledge;
      attention;
      account = Account_store.disarm_clear_token m.account;
      personal_keepers = Personal_keepers_store.disarm_delete m.personal_keepers;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = None;
    }
    |> sync_config_for_keeper_view
    |> Model.sync_sidebar_cursor
  in
  (next, View_fetches.fetches_for_current_view next)

let capture_workspace_return_frame (m : Model.t) : Model.workspace_return_frame =
  let overlay =
    match m.nav.overlay with
    | Some ((Nav.Incidents | Nav.Queue_context _ | Nav.Ask_answer) as ov) ->
        Some ov
    | Some
        ( Nav.Palette
        | Nav.Settings _
        | Nav.Inline_action _
        | Nav.Account
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        None
  in
  let work_return_entity_id =
    match m.work.active_tab with
    | Nav.Work_pipeline ->
        Option.map (fun (g : Wire_work.goal) -> g.id)
          (Work_store.selected_goal m.work)
    | Nav.Work_tasks ->
        Option.map (fun (t : Wire_work.task) -> t.id)
          (Work_store.selected_task m.work)
    | Nav.Work_inbox
    | Nav.Work_harness
    | Nav.Work_schedules
    | Nav.Work_candle_scorecard ->
        None
  in
  {
    Model.workspace = m.nav.workspace;
    inspector = m.nav.inspector;
    inspector_return = m.nav.inspector_return;
    work_tab = m.work.active_tab;
    work_return_entity_id;
    knowledge_tab = m.knowledge.active_tab;
    runtime_tab = m.runtime.active_tab;
    infra_tab = m.infra.active_tab;
    pane_index = m.nav.pane_index;
    pre_zoom_pane_index = m.nav.pre_zoom_pane_index;
    zoomed = m.nav.zoomed;
    overlay;
    memory_diff_pin =
      (match m.knowledge.memory_diff_window with
       | Knowledge_store.Window_revs { from_rev; to_rev } ->
           Some
             {
               Model.pin_keeper = m.knowledge.memory_diff_keeper;
               from_rev;
               to_rev;
             }
       | Knowledge_store.Window_24h
       | Knowledge_store.Window_7d
       | Knowledge_store.Window_30d ->
           None);
  }

let jump_to_keeper ?tab ?trace_section ?zoomed ?pane_index
    ?(preserve_return = true) (m : Model.t) (name : string) =
  let target_tab = Option.value tab ~default:m.fleet.keeper_dive_tab in
  let keeper_context =
    match trace_section with
    | Some sec ->
        Keeper_context_store.set_trace_section ~keeper:name sec m.keeper_context
    | None -> m.keeper_context
  in
  let should_push_return =
    preserve_return
    && (Option.is_some m.nav.overlay
        || Option.is_some (Model.active_inspector m)
        || not (Nav.equal_workspace m.nav.workspace Nav.Keepers))
  in
  let workspace_return_stack =
    if should_push_return then
      capture_workspace_return_frame m :: m.nav.workspace_return_stack
    else if preserve_return then m.nav.workspace_return_stack
    else []
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Keepers;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Model.has_preserved_ask_return nav0 in
  let fleet0 =
    let in_filtered =
      List.exists
        (fun (k : Wire_fleet.keeper_summary) -> String.equal k.name name)
        (Fleet_store.filtered_keepers m.fleet)
    in
    if in_filtered || String.equal (String.trim m.fleet.filter_query) "" then
      m.fleet
    else Fleet_store.set_filter "" m.fleet
  in
  let fleet =
    fleet0
    |> Fleet_store.select_keeper name
    |> Fleet_store.set_keeper_dive_tab target_tab
  in
  let drafts =
    m.drafts |> Drafts.set_active_keeper name |> Drafts.set_focus false
    |> clear_btw_if_leaving m
  in
  let config = sync_config_for_keeper_tab ~name ~tab:target_tab m.config in
  let knowledge =
    let base0 =
      m.knowledge |> Knowledge_store.clear_armed_vote
      |> Knowledge_store.clear_pending_artifact_revision
      |> Knowledge_store.clear_pending_wiki_edit
    in
    match target_tab with
    | Nav.Keeper_memory ->
        base0
        |> Knowledge_store.close_memory_diagram
        |> close_board_recovery
        |> Knowledge_store.set_memory_diff_keeper (Some name)
    | Nav.Keeper_work_sandbox ->
        let base =
          if Board_recovery.shown ~keeper:name base0.board_recovery then base0
          else close_board_recovery base0
        in
        base
        |> Knowledge_store.unpin_memory_diff_revs
        |> Knowledge_store.close_memory_reading
        |> Knowledge_store.close_memory_diagram
    | Nav.Keeper_chat
    | Nav.Keeper_trace
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        base0
        |> Knowledge_store.unpin_memory_diff_revs
        |> Knowledge_store.close_memory_reading
        |> Knowledge_store.close_memory_diagram
        |> close_board_recovery
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      fleet;
      keeper_context;
      config;
      knowledge;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Model.sync_sidebar_cursor
  in
  let want_zoom =
    match zoomed with
    | Some z -> z
    | None ->
        not (Model.uses_keeper_split ~width:(Model.inner_body_width next0) next0)
  in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let target_pane = Option.value pane_index ~default:1 in
  let max_pane = max 0 (Model.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane target_pane) in
  let next =
    if eff_zoomed then
      let z_m =
        {
          next0 with
          nav =
            {
              next0.nav with
              zoomed = true;
              pre_zoom_pane_index = Some clamped;
              pane_index = 0;
            };
        }
      in
      let z_max = max 0 (Model.focusable_pane_count z_m - 1) in
      let z_pane =
        match pane_index with
        | Some p -> max 0 (min z_max p)
        | None -> 0
      in
      { z_m with nav = { z_m.nav with pane_index = z_pane } }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  (next, View_fetches.fetches_for_current_view next)

let jump_to_knowledge_thread ?zoomed ?return_from (m : Model.t)
    (post_id : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Knowledge;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Model.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let already_fresh_thread =
    match m.knowledge.active_thread with
    | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
        String.equal tp.id post_id
    | Observed.Failed { retryable = false; _ } ->
        Option.equal String.equal m.knowledge.active_thread_target
          (Some post_id)
    | Observed.Loading _
    | Observed.Value { freshness = Observed.Stale; _ }
    | Observed.Absent
    | Observed.Unreported
    | Observed.Failed _ ->
        false
  in
  let knowledge =
    m.knowledge
    |> Knowledge_store.unpin_memory_diff_revs
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
    |> Knowledge_store.clear_armed_vote
    |> Knowledge_store.clear_pending_artifact_revision
    |> close_board_recovery
    |> Knowledge_store.select_post_by_id
         ~read:
           (Cmd.read_of_get ~epoch:m.epoch ~now:m.freshness.last_mono
              (Cmd.Get_board_thread { post_id; comment_limit = Some 100 }))
         ~post_id
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Model.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:false in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let max_pane = max 0 (Model.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane 1) in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some clamped;
            pane_index = 0;
          };
      }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  let cmds =
    if already_fresh_thread then View_fetches.fetches_for_current_view next
    else
      Cmd.Http_get
        {
          epoch = next.epoch;
          req = Cmd.Get_board_thread { post_id; comment_limit = Some 100 };
        }
      :: View_fetches.fetches_for_current_view next
  in
  (next, cmds)

let jump_to_knowledge_wiki ?zoomed ?return_from (m : Model.t) (slug : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Knowledge;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Model.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_store.unpin_memory_diff_revs
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
    |> Knowledge_store.clear_armed_vote
    |> Knowledge_store.clear_pending_artifact_revision
    |> close_board_recovery
    |> Knowledge_store.select_wiki_slug ~slug
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Model.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:false in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let max_pane = max 0 (Model.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane 1) in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some clamped;
            pane_index = 0;
          };
      }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  (next, View_fetches.fetches_for_current_view next)

let jump_to_goal ?zoomed ?return_from (m : Model.t) (goal_id : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Work;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Model.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_store.unpin_memory_diff_revs
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
    |> Knowledge_store.clear_armed_vote
    |> Knowledge_store.clear_pending_artifact_revision
    |> close_board_recovery
  in
  match Work_store.select_goal_by_id ~goal_id m.work with
  | Error `Not_listed ->
      (* Zooming whatever stays selected would show, and let [a]/[x] act on,
         a different goal. *)
      ( Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_warning
          (Say.make
             ~ko:(Printf.sprintf "목록에 없는 목표라 열지 않았습니다: %s" goal_id)
             ~en:(Printf.sprintf "Goal %s is not in the loaded list; not opened" goal_id))
          m
      , [] )
  | Ok work ->
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      work;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Model.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:true in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some 0;
            pane_index = 0;
          };
      }
    else next0
  in
  (next, View_fetches.fetches_for_current_view next)

let jump_to_task ?zoomed ?return_from (m : Model.t) (task_id : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Work;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Model.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_store.unpin_memory_diff_revs
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
    |> Knowledge_store.clear_armed_vote
    |> Knowledge_store.clear_pending_artifact_revision
    |> close_board_recovery
  in
  match Work_store.select_task_by_id ~task_id m.work with
  | Error `Not_listed ->
      ( Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_warning
          (Say.make
             ~ko:(Printf.sprintf "목록에 없는 태스크라 열지 않았습니다: %s" task_id)
             ~en:(Printf.sprintf "Task %s is not in the loaded list; not opened" task_id))
          m
      , [] )
  | Ok work ->
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      work;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Model.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:true in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some 0;
            pane_index = 0;
          };
      }
    else next0
  in
  (next, View_fetches.fetches_for_current_view next)

let refresh_queue_on_entry (m : Model.t) =
  if Option.equal Nav.equal_overlay m.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue)) then
    match Model.target_keeper m with
    | Some keeper ->
        let queue = Fleet_store.chat_queue_for ~keeper m.fleet in
        let fleet =
          Fleet_store.set_chat_queue ~keeper
            { queue with read = Observed.invalidate queue.read } m.fleet
        in
        { m with fleet }
    | None -> m
  else m

let rbac_denied_nav (m : Model.t) reason =
  ( Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_warning
      (Rbac.deny_reason_say reason) m
  , [] )

let open_overlay (m : Model.t) overlay =
  match Rbac_policy.decide_overlay m.auth_session overlay with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let help_scroll_offset =
    match overlay with
    | Nav.Help -> 0
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.System_gate _ ->
        m.nav.help_scroll_offset
  in
  let queue_scroll_offset =
    match overlay with
    | Nav.Queue_context _ -> 0
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.Help
    | Nav.System_gate _ ->
        m.nav.queue_scroll_offset
  in
  let return_overlay =
    match overlay, m.nav.overlay with
    | ( Nav.Help
      , Some
          ( ( Nav.Account
            | Nav.Settings _
            | Nav.Incidents
            | Nav.Queue_context _
            | Nav.Ask_answer
            | Nav.System_gate Nav.Media_viewer ) as prev ) ) ->
        Some prev
    | Nav.Help, Some Nav.Help -> m.nav.return_overlay
    | ( Nav.Help
      , ( Some
            ( Nav.Palette
            | Nav.Inline_action _
            | Nav.System_gate
                (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) )
        | None ) )
    | ( ( Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.System_gate _ )
      , (Some _ | None) ) ->
        None
  in
  let nav =
    {
      m.nav with
      overlay = Some overlay;
      return_overlay;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      help_scroll_offset;
      queue_scroll_offset;
      btw_scroll_offset = 0;
      palette_scroll_offset = 0;
      modal_edit_cursor = 0;
    }
  in
  let drafts =
    let drafts = Drafts.set_focus false m.drafts in
    if Nav.equal_overlay overlay (Nav.Inline_action Nav.Btw_query) then drafts
    else clear_btw_if_leaving m drafts
  in
  let config =
    (match overlay, m.config.target with
    | Nav.Settings _, Wire_config.Target_keeper_create -> m.config
    | ( ( Nav.Settings _
        | Nav.Account
        | Nav.Palette
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.System_gate _ )
      , ( Wire_config.Target_runtime
        | Wire_config.Target_keeper _
        | Wire_config.Target_keeper_create ) ) ->
        Config_store.cancel_edit_field m.config)
    |> Config_store.disarm_discard_confirm
  in
  let incidents = Incidents.disarm_clear_confirm m.incidents in
  let knowledge =
    (match overlay with
    | Nav.System_gate Nav.Media_viewer ->
        { m.knowledge with detail_scroll_offset = 0 }
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.Help
    | Nav.System_gate
        (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) ->
        m.knowledge)
    |> Knowledge_store.clear_pending_wiki_edit
  in
  let ask_modal =
    match overlay with
    | Nav.Ask_answer -> m.ask_modal
    | Nav.Help ->
        if
          Option.equal Nav.equal_overlay return_overlay (Some Nav.Ask_answer)
          || Model.has_preserved_ask_return nav
        then m.ask_modal
        else None
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.System_gate _ ->
        if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  let inline_modal =
    match overlay with
    | Nav.Inline_action kind -> Some (Model.inline_modal_for kind)
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Ask_answer
    | Nav.Help
    | Nav.System_gate _ ->
        None
  in
  let account =
    Account_store.close_token_editor m.account
    |> Account_store.disarm_clear_token
  in
  let personal_keepers =
    Personal_keepers_store.disarm_delete m.personal_keepers
  in
  let next =
    {
      m with
      nav;
      drafts;
      config;
      account;
      personal_keepers;
      incidents;
      knowledge;
      inline_modal;
      ask_modal;
    }
    |> Model.sync_sidebar_cursor |> refresh_queue_on_entry
  in
  (next, View_fetches.fetches_for_current_view next)

let open_global_settings ?search_query (m : Model.t) =
  match Rbac_policy.decide_overlay m.auth_session (Nav.Settings Nav.Settings_general_ui) with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let config =
    m.config
    |> Config_store.set_target Wire_config.Target_runtime
    |> Config_store.set_tab Nav.Settings_general_ui
  in
  let config =
    match search_query with
    | Some q -> Config_store.set_search_query q config
    | None -> config
  in
  open_overlay { m with config } (Nav.Settings config.active_tab)

let select_settings_tab (m : Model.t) tab =
  let config = Config_store.set_tab tab m.config in
  let nav = { m.nav with overlay = Some (Nav.Settings tab) } in
  let next = { m with nav; config } in
  (next, View_fetches.fetches_for_current_view next)

let open_inspector (m : Model.t) (insp : Nav.inspector) =
  match Rbac_policy.decide_inspector m.auth_session insp with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let return_overlay =
    match m.nav.overlay with
    | Some ((Nav.Incidents | Nav.Queue_context _ | Nav.Ask_answer) as ov) ->
        Some ov
    | Some
        ( Nav.Palette
        | Nav.Settings _
        | Nav.Inline_action _
        | Nav.Account
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        None
  in
  let inspector_return =
    match m.nav.inspector, m.nav.inspector_return with
    | Some _, Some (p, z, prev_ov) ->
        let ov =
          if Option.equal Nav.equal_overlay return_overlay (Some Nav.Ask_answer)
          then Some Nav.Ask_answer
          else prev_ov
        in
        Some (p, z, ov)
    | Some _, None | None, (Some _ | None) ->
        Some (m.nav.pane_index, m.nav.zoomed, return_overlay)
  in
  let nav =
    {
      m.nav with
      inspector = Some insp;
      inspector_return;
      overlay = None;
      pane_index = 0;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      json_scroll_offset = 0;
    }
  in
  let work =
    match insp with
    | Nav.Verification_inspector _ ->
        Work_store.set_verification_dive_tab Work_store.Verif_tab_evidence m.work
    | Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _ ->
        m.work
  in
  let drafts =
    Drafts.set_focus false m.drafts |> clear_btw_if_leaving m
  in
  let fleet = m.fleet in
  let config = Config_store.cancel_edit_field m.config in
  let infra =
    let infra = { m.infra with show_raw_json = false } in
    match insp with
    | Nav.File_inspector peek ->
        Infra_store.open_file_peek ~keeper:peek.keeper ~path:peek.path infra
    | Nav.Verification_inspector _ | Nav.Tool_inspector _ | Nav.Skill_inspector _
    | Nav.Exact_run_inspector _ ->
        infra
  in
  let knowledge =
    let base0 =
      m.knowledge |> Knowledge_store.clear_armed_vote
      |> Knowledge_store.clear_pending_artifact_revision
    in
    let base = close_board_recovery base0 in
    base
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
  in
  let runtime =
    match insp with
    | Nav.Skill_inspector ref_s ->
        let skill_editor_loaded =
          match m.runtime.skill_editor_loaded with
          | Observed.Value { data = r, loaded; _ }
            when String.equal r ref_s || String.equal loaded.reference ref_s ->
              m.runtime.skill_editor_loaded
          | Observed.Value _
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              Observed.absent
        in
        {
          m.runtime with
          skill_editor_loaded;
          skill_editor_preview = Observed.absent;
        }
    | Nav.Exact_run_inspector run_id ->
        let exact_run_detail =
          match m.runtime.exact_run_detail with
          | Observed.Value { data = rid, _; _ } when String.equal rid run_id ->
              m.runtime.exact_run_detail
          | Observed.Value _
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              Observed.absent
        in
        { m.runtime with exact_run_detail }
    | Nav.Tool_inspector _ -> { m.runtime with scroll_offset = 0 }
    | Nav.Verification_inspector _ | Nav.File_inspector _ -> m.runtime
  in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  let next =
    {
      m with
      nav;
      drafts;
      fleet;
      work;
      runtime;
      config;
      knowledge;
      infra;
      inline_modal = None;
      ask_modal;
    }
  in
  (next, View_fetches.fetches_for_current_view next)

let navigate_menu_target ?(keep_sidebar_focus = false) (m : Model.t)
    (target : Nav.menu_target) =
  let preserve_sidebar (next, cmds) =
    if not keep_sidebar_focus then (next, cmds)
    else
      let cursor = Nav.menu_item_index target in
      let inner_h = sidebar_inner_height next in
      let scroll =
        Model.sidebar_viewport_start ~inner_h ~scroll:m.nav.sidebar_scroll
          ~cursor
      in
      ( {
          next with
          nav =
            {
              next.nav with
              sidebar_open = m.nav.sidebar_open;
              sidebar_focused = true;
              sidebar_cursor = cursor;
              sidebar_scroll = scroll;
            };
        }
      , cmds )
  in
  match target with
  | Nav.Menu_pulse -> switch_workspace m Nav.Pulse |> preserve_sidebar
  | Nav.Menu_work tab ->
      let work =
        if Nav.equal_work_tab m.work.active_tab tab then m.work
        else Work_store.set_tab tab m.work
      in
      switch_workspace { m with work } Nav.Work |> preserve_sidebar
  | Nav.Menu_knowledge tab ->
      let knowledge =
        if Nav.equal_knowledge_tab m.knowledge.active_tab tab then m.knowledge
        else Knowledge_store.set_tab tab m.knowledge
      in
      switch_workspace { m with knowledge } Nav.Knowledge |> preserve_sidebar
  | Nav.Menu_keepers -> switch_workspace m Nav.Keepers |> preserve_sidebar
  | Nav.Menu_keeper_tab tab ->
      let fleet = Fleet_store.set_keeper_dive_tab tab m.fleet in
      let m1, cmds1 = switch_workspace { m with fleet } Nav.Keepers in
      let next, cmds =
        match Model.selected_keeper_name m1 with
        | Some _ when Model.focusable_pane_count m1 >= 2 ->
            let m2 =
              { m1 with nav = { m1.nav with pane_index = 1 } }
              |> sync_config_for_keeper_view
              |> Model.sync_sidebar_cursor
            in
            (m2, cmds1 @ View_fetches.fetches_for_current_view m2)
        | Some name when not keep_sidebar_focus ->
            let m2, cmds2 =
              jump_to_keeper ~tab ~zoomed:true ~preserve_return:false m1 name
            in
            (m2, cmds1 @ cmds2)
        | Some _ | None -> (m1, cmds1)
      in
      preserve_sidebar (next, cmds)
  | Nav.Menu_runtime tab ->
      let runtime =
        if Nav.equal_runtime_tab m.runtime.active_tab tab then m.runtime
        else Runtime_store.set_tab tab m.runtime
      in
      switch_workspace { m with runtime } Nav.Runtime |> preserve_sidebar
  | Nav.Menu_infra tab ->
      let infra =
        if Nav.equal_infra_tab m.infra.active_tab tab then m.infra
        else Infra_store.set_tab tab m.infra
      in
      switch_workspace { m with infra } Nav.Infra |> preserve_sidebar
  | Nav.Menu_account ->
      if keep_sidebar_focus then (m, []) else open_overlay m Nav.Account
  | Nav.Menu_settings ->
      if keep_sidebar_focus then (m, []) else open_global_settings m
  | Nav.Menu_incidents ->
      if keep_sidebar_focus then (m, [])
      else
        let incidents =
          m.incidents |> Incidents.reset_view |> Incidents.mark_all_read
        in
        open_overlay { m with incidents } Nav.Incidents
  | Nav.Menu_queue_context ->
      if keep_sidebar_focus then (m, [])
      else open_overlay m (Nav.Queue_context Nav.Drawer_queue)
  | Nav.Menu_help ->
      if keep_sidebar_focus then (m, []) else open_overlay m Nav.Help

let move_sidebar (m : Model.t) (dir : Keymap.move_dir) =
  let n = List.length Nav.all_menu_items in
  if n <= 0 then (m, [])
  else
    let next_cursor =
      match dir with
      | Keymap.Up -> clamp_index n (m.nav.sidebar_cursor - 1)
      | Keymap.Down -> clamp_index n (m.nav.sidebar_cursor + 1)
      | Keymap.Page_up -> clamp_index n (m.nav.sidebar_cursor - 6)
      | Keymap.Page_down -> clamp_index n (m.nav.sidebar_cursor + 6)
      | Keymap.Home -> 0
      | Keymap.End -> n - 1
      | Keymap.Left | Keymap.Right -> clamp_index n m.nav.sidebar_cursor
    in
    let inner_h = sidebar_inner_height m in
    let scroll =
      Model.sidebar_viewport_start ~inner_h ~scroll:m.nav.sidebar_scroll
        ~cursor:next_cursor
    in
    let m_moved =
      {
        m with
        nav =
          {
            m.nav with
            sidebar_focused = true;
            filter_focused = false;
            sidebar_cursor = next_cursor;
            sidebar_scroll = scroll;
          };
        drafts = Drafts.set_focus false m.drafts;
      }
    in
    (m_moved, [])

let activate_sidebar_cursor (m : Model.t) =
  match Nav.menu_item_of_index m.nav.sidebar_cursor with
  | None -> (exit_sidebar_focus m, [])
  | Some it -> navigate_menu_target ~keep_sidebar_focus:false m it.target

(* The target and workspace of a reply form that names the workspace in view. *)
let discord_reply_form (m : Model.t) kind =
  match expected_workspace_of m, Discord_reply_store.target_of_form kind with
  | Some current_workspace, Some (target, workspace) when current_workspace = workspace ->
      Some (target, workspace)
  | Some _, (Some _ | None) | None, (Some _ | None) -> None

let discord_reply_attempt (m : Model.t) kind =
  Option.bind (discord_reply_form m kind) (fun (target, workspace) ->
      Discord_reply_store.find ~epoch:m.epoch ~workspace target m.discord_replies)

let discord_reply_files (m : Model.t) kind =
  match discord_reply_form m kind with
  | Some (target, workspace) ->
      Discord_reply_store.files ~epoch:m.epoch ~workspace target
        m.discord_replies
  | None -> []

let discord_reply_fields_holding body fields =
  List.map
    (fun (f : Model.modal_form_field) ->
      match Discord_reply_store.field_of_key f.key with
      | Some Discord_reply_store.Content ->
          { f with value = Wire_discord_reply.body_content body }
      | Some Discord_reply_store.Delivery ->
          { f with
            value =
              Discord_reply_store.delivery_value
                (Wire_discord_reply.body_delivery body)
          }
      | None -> f)
    fields

let discord_reply_unknown_delivery =
  let allowed = String.concat " | " Discord_reply_store.delivery_values in
  Say.make
    ~ko:("첨부 보내기 방식은 " ^ allowed ^ " 중 하나입니다")
    ~en:("Send attachments as one of " ^ allowed)

let discord_reply_fields attempt (modal : Model.inline_modal_state) =
  if not (Discord_reply_store.can_compose attempt) then []
  else
    match Discord_reply_store.refused_body attempt with
    | None -> modal.fields
    | Some body -> discord_reply_fields_holding body modal.fields

(* A path pasted on the reply form and a pasted clipboard image upload through
   the composer's own commands. The file is on the form before its upload
   starts, so the reply waits for it. *)
let attach_to_discord_reply ~now (m : Model.t) (modal : Model.inline_modal_state)
    ~name ~upload =
  let started =
    Option.bind (discord_reply_form m modal.kind) (fun (target, workspace) ->
        Discord_reply_store.begin_upload ~epoch:m.epoch ~workspace target ~name
          m.discord_replies)
  in
  match started with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"지금은 이 답장에 파일을 붙일 수 없습니다"
             ~en:"This reply takes no file now")
          m
      , [] )
  | Some (discord_replies, upload_id) ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:(Printf.sprintf "첨부 업로드 중: %s…" name)
             ~en:(Printf.sprintf "Uploading attachment: %s…" name))
          { m with
            discord_replies
          ; inline_modal = Some { modal with error = None }
          }
      , [ upload (Cmd.Upload_for_discord_reply { upload_id }) ] )

(* An upload fills only the form file that waits for it. When no file does, the
   result is dropped. *)
let finish_discord_reply_upload ~upload_id result (m : Model.t) =
  (* The form may have left the screen by any path that clears the modal, not
     only Esc. A result that arrives then belongs to nothing on screen. *)
  match m.inline_modal with
  | None -> (false, m)
  | Some modal -> (
      match discord_reply_form m modal.kind with
      | None -> (false, m)
      | Some _ -> (
          match
            Discord_reply_store.finish_upload ~epoch:m.epoch ~upload_id result
              m.discord_replies
          with
          | None -> (false, m)
          | Some discord_replies ->
              (* A refusal to send that named this upload no longer holds. *)
              let inline_modal = Some { modal with error = None } in
              (true, { m with discord_replies; inline_modal })))

(* Ctrl+D takes one file off the reply form. After the server answered that it
   has no record of the operation, it drops that operation instead. *)
let remove_from_discord_reply ~now (m : Model.t)
    (modal : Model.inline_modal_state) =
  match discord_reply_form m modal.kind with
  | None -> (m, [])
  | Some (target, workspace) -> (
      match
        Discord_reply_store.discard ~epoch:m.epoch ~workspace target
          m.discord_replies
      with
      | Some (discord_replies, body) ->
          let fresh = Model.inline_modal_for modal.kind in
          let modal =
            match body with
            | None -> fresh
            | Some body ->
                { fresh with
                  fields = discord_reply_fields_holding body fresh.fields
                }
          in
          let modal_edit_cursor =
            String.length (Model.modal_active_field_value modal)
          in
          ( { m with
              discord_replies
            ; inline_modal = Some modal
            ; nav = { m.nav with modal_edit_cursor }
            }
          , [] )
      | None -> (
          match
            Discord_reply_store.remove_file ~epoch:m.epoch ~workspace target
              m.discord_replies
          with
          | None ->
              if
                Discord_reply_store.can_resend
                  (discord_reply_attempt m modal.kind)
              then
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:"먼저 Enter 로 같은 작업을 다시 보내세요"
                       ~en:"Resend the same operation with Enter first")
                    m
                , [] )
              else (m, [])
          | Some (discord_replies, gone) ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:("첨부 제거됨: " ^ gone.name)
                     ~en:("Removed attachment: " ^ gone.name))
                  { m with
                    discord_replies
                  ; inline_modal = Some { modal with error = None }
                  }
              , [] )))

let discord_reply_held_back (held : Discord_reply_store.held_back) =
  let file_label = Wire_attachment.format_chip in
  match held with
  | Discord_reply_store.Not_composable ->
      Say.make ~ko:"앞선 답장의 결과를 먼저 확인하세요"
        ~en:"Check the earlier reply first"
  | Discord_reply_store.Upload_running ->
      Say.make ~ko:"업로드 중인 파일이 있어 아직 보낼 수 없습니다"
        ~en:"A file is still uploading"
  | Discord_reply_store.Upload_broken ->
      Say.make ~ko:"업로드에 실패한 파일이 있습니다. [Ctrl+D]로 뺀 뒤 보내세요"
        ~en:"A file failed to upload. Take it off with [Ctrl+D]"
  | Discord_reply_store.Unsendable error -> (
      match error with
      | Wire_discord_reply.Empty_reply ->
          Say.make ~ko:"답장 내용을 입력하세요" ~en:"Enter a reply"
      | Wire_discord_reply.Too_many_files ->
          let limit = Wire_discord_reply.max_files in
          Say.make
            ~ko:(Printf.sprintf "답장 하나에는 파일을 %d개까지 보냅니다" limit)
            ~en:(Printf.sprintf "One reply carries at most %d files" limit)
      | Wire_discord_reply.Repeated_file file ->
          Say.make
            ~ko:("같은 파일이 두 번 들어 있습니다: " ^ file_label file)
            ~en:("The same file is attached twice: " ^ file_label file)
      | Wire_discord_reply.Voice_needs_one_file ->
          Say.make ~ko:"음성 메시지는 음성 파일 1개로 보냅니다"
            ~en:"A voice message takes exactly one sound file"
      | Wire_discord_reply.Voice_carries_no_text ->
          Say.make ~ko:"음성 메시지에는 글을 함께 보낼 수 없습니다"
            ~en:"A voice message carries no text"
      | Wire_discord_reply.Voice_needs_audio file ->
          Say.make
            ~ko:
              ("음성 메시지는 MP3·WAV·OGG·MP4·WebM 음성만 보냅니다: "
              ^ file_label file)
            ~en:
              ("A voice message takes MP3, WAV, OGG, MP4 or WebM audio: "
              ^ file_label file))

let open_inline_modal (m : Model.t) kind =
  match Rbac_policy.decide_inline_action m.auth_session kind with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let modal = Model.inline_modal_for kind in
  let modal =
    match kind with
    | Nav.Discord_reply_form _ ->
        { modal with fields = discord_reply_fields (discord_reply_attempt m kind) modal }
    | Nav.Ma_keeper_turn_form { keeper_id; _ } -> (
        match Personal_keepers_store.turn_retry_draft ~keeper_id m.personal_keepers with
        | None -> modal
        | Some value ->
            let fields =
              List.map
                (fun (field : Model.modal_form_field) ->
                  if String.equal field.key "ma_turn_message" then { field with value }
                  else field)
                modal.fields
            in
            { modal with fields })
    | Nav.Ma_provider_key_add_form ->
        let default_integration =
          Account_store.integrations_list m.account
          |> List.find_map (fun (it : Wire_account.person_integration) ->
                 if List.exists
                      (Wire_account.equal_connect_method Wire_account.Connect_key)
                      it.connect
                 then Some it.integration_id
                 else None)
          |> Option.value ~default:""
        in
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "ma_key_integration" then
                { f with value = default_integration }
              else f)
            modal.fields
        in
        { modal with fields }
    | Nav.Ma_provider_verify_form { provider_account_id; integration_id } ->
        let default_model =
          let from_runtime =
            Account_store.runtimes_for_account ~provider_account_id m.account
            |> List.find_map (fun (r : Wire_account.provider_runtime) ->
                   match r.model with
                   | Wire_account.Runtime_model model -> Some model
                   | Wire_account.Runtime_model_unread _ -> None)
          in
          match from_runtime with
          | Some model -> model
          | None -> (
              match
                Account_store.integration_by_id ~integration_id m.account
              with
              | Some { models = first :: _; _ } -> first
              | Some { models = []; _ } | None -> "")
        in
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "ma_verify_model" then
                { f with value = default_model }
              else f)
            modal.fields
        in
        { modal with fields }
    | Nav.Ma_keeper_assign_form { keeper_id } ->
        let default_runtime =
          let current =
            Personal_keepers_store.keepers_list m.personal_keepers
            |> List.find_map (fun (k : Wire_personal_keepers.personal_keeper) ->
                   if String.equal k.keeper_id keeper_id then k.runtime_id
                   else None)
          in
          match current with
          | Some rt -> rt
          | None -> (
              match Account_store.all_runtimes m.account with
              | first :: _ -> first.runtime_id
              | [] -> "")
        in
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "ma_runtime_id" then
                { f with value = default_runtime }
              else f)
            modal.fields
        in
        { modal with fields }
    | Nav.Ma_provider_login_form
    | Nav.Ma_provider_key_replace_form _
    | Nav.Ma_provider_key_remove_confirm _
    | Nav.Ma_keeper_create_form
    | Nav.Btw_query
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Harness_overrule _
    | Nav.Task_cancel _
    | Nav.Goal_drop _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Goal_confirmation_proof
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Fusion_launch_form
    | Nav.Runtime_assign_form
    | Nav.Setup_account_key_form
    | Nav.Setup_login_start_form
    | Nav.Board_comment _
    | Nav.Github_token_form _
    | Nav.Code_finder_form
    | Nav.Code_search_form
    | Nav.Runtime_lane_create
    | Nav.Runtime_lane_edit _
    | Nav.Runtime_lane_delete _
    | Nav.Task_create_form
    | Nav.Task_transition_form _
    | Nav.Task_link_goal _
    | Nav.Goal_upsert_form _
    | Nav.Board_delete_post _
    | Nav.Keeper_lifecycle_form _
    | Nav.Keeper_purge_confirm _
    | Nav.Addon_attach_form
    | Nav.Addon_detach_confirm _
    | Nav.Addon_invoke_action _
    | Nav.Setup_login_input_form _
    | Nav.Keeper_control_confirm _
    | Nav.Keeper_clear_form _
    | Nav.Keeper_operator_note_form _
    | Nav.Tool_execute_form _
    | Nav.Skill_create_form
    | Nav.Skill_edit_form _
    | Nav.Skill_delete_confirm _
    | Nav.Prompt_override_form _
    | Nav.Preset_create_form
    | Nav.Runtime_param_set_form _
    | Nav.Default_route_edit
    | Nav.Lane_rename_form _
    | Nav.Addon_decl_form _
    | Nav.Addon_act_form _
    | Nav.Browser_interact_form _ ->
        modal
  in
  let modal_edit_cursor = String.length (Model.modal_active_field_value modal) in
  let return_overlay =
    if Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account) then
      Some Nav.Account
    else None
  in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      btw_scroll_offset = 0;
      modal_edit_cursor;
    }
  in
  let drafts =
    let drafts = Drafts.set_focus false m.drafts in
    if Nav.equal_inline_action_kind kind Nav.Btw_query then
      match drafts.btw with
      | Drafts.Btw_answered _ | Drafts.Btw_failed _ -> Drafts.clear_btw drafts
      | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _ -> drafts
    else clear_btw_if_leaving m drafts
  in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  let discord_replies =
    match discord_reply_form m kind with
    | Some (target, workspace) ->
        Discord_reply_store.open_form ~epoch:m.epoch ~workspace target
          m.discord_replies
    | None -> m.discord_replies
  in
  ( { m with
      nav
    ; drafts
    ; config
    ; discord_replies
    ; inline_modal = Some modal
    ; ask_modal
    }
  , [] )

let open_ask_modal ?preselect_choice_1based (m : Model.t)
    (ask : Wire_work.ask_row) =
  match Rbac_policy.decide_overlay m.auth_session Nav.Ask_answer with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let modal = Model.ask_modal_for ?preselect_choice_1based ask in
  let nav =
    {
      m.nav with
      overlay = Some Nav.Ask_answer;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  ({ m with nav; drafts; config; inline_modal = None; ask_modal = Some modal }, [])

let open_palette (m : Model.t) mode =
  let palette = { Model.mode; query = ""; selected = 0 } in
  let nav =
    {
      m.nav with
      overlay = Some Nav.Palette;
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      palette_scroll_offset = 0;
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  let next =
    { m with nav; drafts; config; palette; inline_modal = None; ask_modal }
  in
  let extra_cmds =
    match mode with
    | Model.Palette_models ->
        let resolved_cmd =
          match m.runtime.runtime_resolved with
          | Observed.Value { freshness = Observed.Fresh; _ } -> []
          | Observed.Loading _
          | Observed.Value { freshness = Observed.Stale; _ }
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved } ]
        in
        let raw_cmd =
          match m.runtime.runtime_config_raw with
          | Observed.Value { freshness = Observed.Fresh; _ } -> []
          | Observed.Loading _
          | Observed.Value { freshness = Observed.Stale; _ }
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw } ]
        in
        resolved_cmd @ raw_cmd
    | Model.Palette_commands | Model.Palette_keepers | Model.Palette_discord_replies _ -> []
  in
  (next, extra_cmds)

let cycle_sub_tab (m : Model.t) dir =
  match m.nav.overlay with
  | Some (Nav.Settings _) ->
      let config = Config_store.cycle_tab dir m.config in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.Settings config.active_tab);
          filter_focused = false;
        }
      in
      let next = { m with nav; config } in
      (next, View_fetches.fetches_for_current_view next)
  | Some (Nav.Queue_context tab) ->
      let next_tab =
        match dir with
        | Keymap.Next -> Nav.next_queue_context_tab tab
        | Keymap.Prev -> Nav.prev_queue_context_tab tab
      in
      let next =
        {
          m with
          nav =
            {
              m.nav with
              overlay = Some (Nav.Queue_context next_tab);
              filter_focused = false;
              queue_scroll_offset = 0;
            };
        } |> refresh_queue_on_entry
      in
      (next, View_fetches.fetches_for_current_view next)
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | Some modal when not modal.editing_free_text ->
          let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
          ({ m with ask_modal = Some (Model.ask_modal_step_question ~delta modal) }, [])
      | Some _ | None -> (m, []))
  | Some
      ( Nav.Palette
      | Nav.Incidents
      | Nav.Inline_action _
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ ) ->
      (m, [])
  | None -> (
      match m.nav.inspector with
      | Some _ -> (m, [])
      | None -> (
          match m.nav.workspace with
          | Nav.Pulse -> (m, [])
          | Nav.Work ->
              let work = Work_store.cycle_tab dir m.work in
              let attention =
                if Nav.equal_work_tab work.active_tab Nav.Work_inbox then
                  Attention.sync_selection ~query:work.filter_query m.attention
                else m.attention
              in
              let infra = { m.infra with show_raw_json = false } in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                  json_scroll_offset = 0;
                }
              in
              let next =
                { m with nav; work; attention; infra }
                |> Model.sync_sidebar_cursor
              in
              (next, View_fetches.fetches_for_current_view next)
          | Nav.Knowledge ->
              let knowledge = Knowledge_store.cycle_tab dir m.knowledge in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
              in
              let next =
                { m with nav; knowledge } |> Model.sync_sidebar_cursor
              in
              (next, View_fetches.fetches_for_current_view next)
          | Nav.Keepers ->
              let zoomed_keeper = Model.is_zoomed_active m in
              if m.nav.pane_index >= 1 || zoomed_keeper then
                let fleet = Fleet_store.cycle_keeper_dive_tab dir m.fleet in
                let drafts =
                  if Nav.equal_keeper_tab fleet.keeper_dive_tab Nav.Keeper_chat
                  then m.drafts
                  else Drafts.set_focus false m.drafts
                in
                let next_pane = if zoomed_keeper then 0 else 1 in
                let nav =
                  {
                    m.nav with
                    pane_index = next_pane;
                    filter_focused = false;
                    keeper_detail_scroll_offset = 0;
                  }
                in
                let config = Config_store.cancel_edit_field m.config in
                let knowledge =
                  let k =
                    m.knowledge
                    |> Knowledge_store.close_memory_reading
                    |> Knowledge_store.close_memory_diagram
                  in
                  let k =
                    {
                      k with
                      board_recovery = Board_recovery.close k.board_recovery;
                    }
                  in
                  if Nav.equal_keeper_tab fleet.keeper_dive_tab Nav.Keeper_memory
                  then k
                  else Knowledge_store.unpin_memory_diff_revs k
                in
                let next =
                  { m with nav; drafts; fleet; config; knowledge }
                  |> sync_config_for_keeper_view
                in
                (next, View_fetches.fetches_for_current_view next)
              else
                let fleet = Fleet_store.cycle_fleet_mode dir m.fleet in
                let nav =
                  {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
                in
                ({ m with nav; fleet }, [])
          | Nav.Runtime ->
              let runtime =
                {
                  (Runtime_store.cycle_tab dir m.runtime) with
                  addon_catalog_mode = false;
                }
              in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
              in
              let next =
                {
                  m with
                  nav;
                  runtime;
                  infra = { m.infra with show_raw_json = false };
                }
                |> Model.sync_sidebar_cursor
              in
              (next, View_fetches.fetches_for_current_view next)
          | Nav.Infra ->
              let infra =
                {
                  (Infra_store.cycle_tab dir m.infra
                  |> Infra_store.set_code_right_mode Infra_store.Code_file)
                  with
                  show_raw_json = false;
                }
              in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
              in
              let next = { m with nav; infra } |> Model.sync_sidebar_cursor in
              (next, View_fetches.fetches_for_current_view next)))

let current_filter_query (m : Model.t) =
  match m.nav.overlay with
  | Some Nav.Incidents -> m.incidents.filter_query
  | Some (Nav.Settings _) -> m.config.search_query
  | Some
      ( Nav.Palette
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ )
  | None ->
      if Model.is_artifact_doc_search_active m then
        m.knowledge.artifact_search_query
      else if Model.is_keeper_config_active m then m.config.search_query
      else
        match m.nav.workspace with
        | Nav.Pulse | Nav.Keepers -> m.fleet.filter_query
        | Nav.Work -> m.work.filter_query
        | Nav.Knowledge -> m.knowledge.filter_query
        | Nav.Runtime -> m.runtime.filter_query
        | Nav.Infra -> m.infra.filter_query

(* The changes panel answers for one repository. When a step leaves the
   Repos cursor on a repository the slot does not answer for (a cursor move,
   a filter edit), point the slot at it and ask for its activity. *)
let follow_selected_repository (m : Model.t) =
  let shown =
    Nav.equal_workspace m.nav.workspace Nav.Infra
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_repos_changes
  in
  let slot_answers_for repo_id =
    match m.infra.repo_activity with
    | Some slot -> String.equal slot.repo_id repo_id
    | None -> false
  in
  match Infra_store.selected_repository m.infra with
  | Some repo when shown && not (slot_answers_for repo.id) ->
      let detail_cmds =
        let obs = Infra_store.repository_detail_for ~repo_id:repo.id m.infra in
        if Observed.is_value obs && not (Observed.is_stale obs) then []
        else
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req = Cmd.Get_repository_detail { repo_id = repo.id };
              };
          ]
      in
      ( {
          m with
          infra = Infra_store.request_repo_activity ~repo_id:repo.id m.infra;
        },
        Cmd.Http_get
          {
            epoch = m.epoch;
            req = Cmd.Get_repository_activity { repo_id = repo.id };
          }
        :: detail_cmds )
  | Some _ | None -> (m, [])

let set_active_filter_query q (m : Model.t) =
  let updated =
    match m.nav.overlay with
    | Some Nav.Incidents ->
        { m with incidents = Incidents.set_filter q m.incidents }
    | Some (Nav.Settings _) ->
        { m with config = Config_store.set_search_query q m.config }
    | Some
        ( Nav.Palette
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Account
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        if Model.is_artifact_doc_search_active m then
          { m with knowledge = Knowledge_store.set_artifact_search q m.knowledge }
        else if Model.is_keeper_config_active m then
          {
            m with
            nav = { m.nav with keeper_detail_scroll_offset = 0 };
            config = Config_store.set_search_query q m.config;
          }
        else
          match m.nav.workspace with
          | Nav.Pulse | Nav.Keepers ->
              { m with fleet = Fleet_store.set_filter q m.fleet }
          | Nav.Work ->
              let work = Work_store.set_filter q m.work in
              let attention =
                if Nav.equal_work_tab work.active_tab Nav.Work_inbox then
                  Attention.sync_selection ~query:work.filter_query m.attention
                else m.attention
              in
              { m with work; attention }
          | Nav.Knowledge ->
              { m with knowledge = Knowledge_store.set_filter q m.knowledge }
          | Nav.Runtime ->
              { m with runtime = Runtime_store.set_filter q m.runtime }
          | Nav.Infra -> { m with infra = Infra_store.set_filter q m.infra }
  in
  let max_pane = max 0 (Model.focusable_pane_count updated - 1) in
  follow_selected_repository
    (if updated.nav.pane_index > max_pane then
       { updated with nav = { updated.nav with pane_index = max_pane } }
     else updated)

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
        contains_ci ~needle:q c.title
        || contains_ci ~needle:q c.shortcut
        ||
        match c.slash_twin with
        | Some s -> contains_ci ~needle:q s
        | None -> false)
      all

let palette_filtered_keepers (m : Model.t) =
  let q = String.trim m.palette.query in
  let all = Fleet_store.filtered_keepers { m.fleet with filter_query = "" } in
  if String.equal q "" then all
  else
    List.filter
      (fun (k : Wire_fleet.keeper_summary) ->
        contains_ci ~needle:q k.name || contains_ci ~needle:q k.company)
      all

let palette_filtered_models (m : Model.t) =
  let q = String.trim m.palette.query in
  let all = Runtime_store.runtime_options m.runtime in
  if String.equal q "" then all
  else
    List.filter
      (fun (r : Wire_runtime.runtime_option) ->
        contains_ci ~needle:q r.id
        || contains_ci ~needle:q r.provider
        ||
        match r.model with Some mdl -> contains_ci ~needle:q mdl | None -> false)
      all

let palette_entries_with_overflow (m : Model.t) :
    palette_entry list * (palette_section * int) list =
  let lang = m.lang in
  let q = String.trim m.palette.query in
  let fuzzy_opt s = fuzzy_score ~query:q s in
  let overflow = ref [] in
  let cap_section sec limit items =
    let total = List.length items in
    let shown = take_n limit items in
    let hidden = total - List.length shown in
    if hidden > 0 then overflow := (sec, hidden) :: !overflow;
    shown
  in
  let keeper_lifecycle_entries =
    if not (Rbac.can_single_user_token_admin m.auth_session) then []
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
                ~ko:(Printf.sprintf "키퍼: 깨우기 / 온라인 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Wake / Online (%s)" name)
            , "wake online boot up 깨우기 온라인 부팅 " ^ name );
            ( Op_pause
            , "—"
            , "/pause"
            , Theme.Status_active
            , Say.make
                ~ko:(Printf.sprintf "키퍼: 일시정지 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Pause (%s)" name)
            , "pause 일시정지 " ^ name );
            ( Op_resume
            , "—"
            , "/resume"
            , Theme.Status_active
            , Say.make
                ~ko:(Printf.sprintf "키퍼: 재개 (%s)" name)
                ~en:(Printf.sprintf "Keeper: Resume (%s)" name)
            , "resume online 재개 온라인 " ^ name );
            ( Op_shutdown
            , "D"
            , "/down"
            , Theme.Status_attention
            , Say.make
                ~ko:(Printf.sprintf "키퍼: 중지 / 오프라인 (%s)" name)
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
    @ keeper_lifecycle_entries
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
                 [ "workspace"; "워크스페이스"; "repo"; "repos"; "repository";
                   "저장소"; "git"; "diff"; "변경" ]
             | Nav.Menu_infra Nav.Infra_code ->
                 [ "workspace"; "워크스페이스"; "code"; "코드"; "files"; "파일";
                   "tree"; "트리"; "git" ]
             | Nav.Menu_infra Nav.Infra_sandboxes ->
                 [ "sandbox"; "vm"; "ssh"; "docker"; "container"; "샌드박스" ]
             | Nav.Menu_account ->
                 [ "account"; "session"; "token"; "pat"; "provider"; "auth";
                   "계정"; "세션"; "토큰"; "인증"; "프로바이더" ]
             | Nav.Menu_infra Nav.Infra_activity_logs
             | Nav.Menu_pulse
             | Nav.Menu_work _
             | Nav.Menu_knowledge _
             | Nav.Menu_keepers
             | Nav.Menu_keeper_tab _
             | Nav.Menu_runtime _
             | Nav.Menu_settings
             | Nav.Menu_incidents
             | Nav.Menu_queue_context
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
    if not (Rbac.is_allowed m.auth_session Rbac.Single_user_read) then []
    else
    Fleet_store.filtered_keepers { m.fleet with filter_query = "" }
    |> List.filter_map (fun (k : Wire_fleet.keeper_summary) ->
           match fuzzy_opt (k.name ^ " " ^ k.company) with
           | None -> None
           | Some _ ->
               let g, tone = keeper_health_glyph_and_tone k.health in
               Some
                 {
                   section = Pal_sec_keepers;
                   badge = Glyph.to_utf8 g;
                   title = k.name;
                   meta = Printf.sprintf "%s · %s" k.company k.runtime_id;
                   tone = Some tone;
                   action = Pal_dive_keeper k.name;
                 })
    |> cap_section Pal_sec_keepers (if String.equal q "" then 3 else 6)
  in
  let company_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Single_user_read) then []
    else
    Fleet_store.company_groups m.fleet
    |> List.filter_map (fun (g : Wire_fleet.company_group) ->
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
    |> List.filter_map (fun (g : Wire_work.goal) ->
           match fuzzy_opt (g.id ^ " " ^ g.title) with
           | None -> None
           | Some _ ->
               Some
                 {
                   section = Pal_sec_goals_tasks;
                   badge = "G";
                   title = g.title;
                   meta = Wire_work.goal_phase_to_string g.phase;
                   tone = Some Theme.Status_ok;
                   action = Pal_dive_goal g.id;
                 })
  in
  let task_entries =
    if not (Rbac.is_allowed m.auth_session Rbac.Workspace_read) then []
    else
    Work_store.tasks m.work
    |> List.filter_map (fun (t : Wire_work.task) ->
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
    if not (Rbac.is_allowed m.auth_session Rbac.Single_user_read) then []
    else
    Knowledge_store.filtered_posts { m.knowledge with filter_query = "" }
    |> List.filter_map (fun (p : Wire_knowledge.board_post) ->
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
        |> List.filter_map (fun (p : Wire_knowledge.wiki_page_summary) ->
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
    if not (Rbac.is_allowed m.auth_session Rbac.Su_read_ma_admin) then []
    else
    let items =
      match Observed.to_option m.infra.sandboxes with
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
    text |> Chat_transcript.scrub_secrets_in_text
    |> String.map (function '\r' | '\n' | '\t' -> ' ' | c -> c)
    |> Masc_tui_term.Grapheme.truncate_to_width ~max_width:100
  in
  let source (row : Wire_fleet.chat_message) =
    let discord_source name origin =
      if String.equal row.id "" then None
      else
        Some ({ target = { keeper; chat_id = row.id; origin };
                speaker = single_line name; excerpt = single_line row.content }
              : Model.discord_source)
    in
    match row.role with
    | Wire_fleet.Role_user
    | Wire_fleet.Role_assistant
    | Wire_fleet.Role_system
    | Wire_fleet.Role_tool
    | Wire_fleet.Role_request_failure -> None
    | Wire_fleet.Role_peer
        { peer = Wire_fleet.Peer_keeper _ | Wire_fleet.Peer_unresolved _;
          surface = _ } ->
        None
    | Wire_fleet.Role_peer { peer = Wire_fleet.Peer_external name; surface } ->
        (match surface with
         | Some (Wire_fleet.Surface_discord { reply_origin = Some origin; _ }) ->
             discord_source name origin
         | Some (Wire_fleet.Surface_discord { reply_origin = None; _ })
         | Some
             ( Wire_fleet.Surface_dashboard
             | Wire_fleet.Surface_agent
             | Wire_fleet.Surface_broadcast
             | Wire_fleet.Surface_slack _
             | Wire_fleet.Surface_telegram _
             | Wire_fleet.Surface_webhook
             | Wire_fleet.Surface_gate _ )
         | None -> None)
  in
  match Option.bind (Fleet_store.String_map.find_opt keeper m.fleet.chat_histories)
          Observed.to_option with
  | Some page -> List.rev page.messages |> List.filter_map source
  | None -> []

let palette_discord_sources (m : Model.t) =
  match m.palette.mode with
  | Model.Palette_discord_replies { epoch; workspace; sources }
    when Epoch.is_current ~current:m.epoch ~reply:epoch
         && expected_workspace_of m = Some workspace ->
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
  | Model.Palette_models
  | Model.Palette_discord_replies _ ->
      []

let palette_len (m : Model.t) =
  match m.palette.mode with
  | Model.Palette_commands -> List.length (palette_entries m)
  | Model.Palette_keepers -> List.length (palette_filtered_keepers m)
  | Model.Palette_models -> List.length (palette_filtered_models m)
  | Model.Palette_discord_replies _ -> List.length (palette_discord_sources m)

let resolve_target_keeper (m : Model.t) =
  match m.drafts.active_keeper with
  | Some k when not (String.equal (String.trim k) "") -> Some (String.trim k)
  | Some _ | None -> Model.selected_keeper_name m

type steer_refusal =
  | Steer_turn_not_own
  | Steer_no_control_token

type steer_resolution =
  | Steer_own of { control_token : string; operation_id : string }
  | Steer_refused of steer_refusal

let resolve_steer ~keeper (m : Model.t) =
  (* Only direct [Stream_keeper_chat] buffers ([not s.from_observer]) are
     guaranteed to be turns this TUI submitted, and the server keys that
     request's operation by its [request_id]. Observer-mirrored streams and the
     turn row's interrupt token can belong to another client or autonomous
     cycle, so they are never steer targets. *)
  match Fleet_store.String_map.find_opt keeper m.fleet.chat_streams with
  | Some s when s.active && not s.from_observer -> (
      match Fleet_store.chat_control_token_for ~keeper m.fleet with
      | Some control_token ->
          Steer_own { control_token; operation_id = s.request_id }
      | None -> Steer_refused Steer_no_control_token)
  | Some _ | None -> Steer_refused Steer_turn_not_own

let build_chat_submit_cmd (m : Model.t) (tx : Drafts.pending_message) ~mode
    ~is_btw =
  let req : Wire_fleet.chat_submit_request =
    {
      request_id = tx.request_id;
      keeper_name = tx.keeper;
      message = tx.body;
      origin = Wire_fleet.Origin_bare;
      mode;
      turn_instructions = None;
      since_seq = None;
      attachments = tx.attachments;
    }
  in
  Cmd.Http_post_stream
    { epoch = m.epoch; req = Cmd.Stream_keeper_chat { request = req; is_btw } }

let start_btw_query ~now ~prompt (m : Model.t) =
  match Rbac_policy.can_chat_with_keeper m.auth_session with
  | Rbac.Denied reason ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Rbac.deny_reason_say reason) m
      , [] )
  | Rbac.Allowed ->
  let trimmed = String.trim prompt in
  if String.equal trimmed "" then open_inline_modal m Nav.Btw_query
  else
    match resolve_target_keeper m with
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make ~ko:"대상 키퍼를 먼저 선택하세요"
               ~en:"Select a target keeper first")
            m
        , [] )
    | Some keeper ->
        let drafts, request_id =
          Drafts.start_btw ~now ~keeper ~prompt:trimmed m.drafts
        in
        let req : Wire_fleet.chat_submit_request =
          {
            request_id;
            keeper_name = keeper;
            message = trimmed;
            origin = Wire_fleet.Origin_bare;
            mode = Wire_fleet.Follow_up;
            turn_instructions =
              Some "Answer concisely as an ephemeral /btw side-query.";
            since_seq = None;
            attachments = [];
          }
        in
        let nav =
          {
            m.nav with
            overlay = Some (Nav.Inline_action Nav.Btw_query);
            return_overlay = None;
            filter_focused = false;
            btw_scroll_offset = 0;
            modal_edit_cursor = 0;
          }
        in
        let next =
          {
            m with
            nav;
            config = Config_store.cancel_edit_field m.config;
            drafts = Drafts.set_focus false drafts;
            inline_modal = Some (Model.inline_modal_for Nav.Btw_query);
          }
        in
        ( next
        , [
            Cmd.Http_post_stream
              {
                epoch = m.epoch;
                req = Cmd.Stream_keeper_chat { request = req; is_btw = true };
              };
          ] )

let active_attention_query (m : Model.t) =
  if
    Option.is_none m.nav.overlay
    && Option.is_none m.nav.inspector
    && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
  then m.work.filter_query
  else ""

let submit_ask_choice ~now (ask : Wire_work.ask_row) ~choice_1based (m : Model.t)
    =
  match Rbac.decide m.auth_session Rbac.Single_user_role_admin with
  | Rbac.Denied reason ->
      (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
  | Rbac.Allowed ->
  match ask.questions with
  | [] ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"선택 가능한 질문 항목이 없습니다" ~en:"Ask has no questions")
          m
      , [] )
  | q :: _ -> (
      match List.nth_opt q.choices (choice_1based - 1) with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:(Printf.sprintf "선택지 %d번이 없습니다" choice_1based)
                 ~en:(Printf.sprintf "Choice %d does not exist" choice_1based))
              m
          , [] )
      | Some choice ->
          (* Honest in-flight tracking: mark in-flight and advance triage cursor
             without optimistically deleting the item before server ack. *)
          let attn_id = "ask:" ^ ask.ask_id in
          let attention =
            m.attention
            |> Attention.mark_in_flight ~id:attn_id
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let cmd =
            Cmd.Http_post
              {
                epoch = m.epoch;
                req =
                  Cmd.Post_ask_answer
                    {
                      keeper = ask.keeper;
                      ask_id = ask.ask_id;
                      answers =
                        [ (q.question_id, Wire_work.Ask_chose [ choice.choice_id ]) ];
                    };
              }
          in
          let next =
            { m with attention }
            |> Model.with_toast ~now ~level:Model.Toast_info
                 (Say.make
                    ~ko:("질문 응답 전송: " ^ choice.label)
                    ~en:("Sent Ask choice: " ^ choice.label))
          in
          (next, [ cmd ]))

let skip_all_ask_questions ~now (ask : Wire_work.ask_row) (m : Model.t) =
  match ask.questions with
  | [] -> (m, [])
  | questions ->
      let attn_id = "ask:" ^ ask.ask_id in
      let answers =
        List.map
          (fun (q : Wire_work.ask_question) ->
            (q.question_id, Wire_work.Ask_skipped))
          questions
      in
      let attention =
        Attention.mark_in_flight ~id:attn_id m.attention
        |> Attention.advance_past_in_flight ~query:(active_attention_query m)
      in
      let cmd =
        Cmd.Http_post
          {
            epoch = m.epoch;
            req =
              Cmd.Post_ask_answer
                { keeper = ask.keeper; ask_id = ask.ask_id; answers };
          }
      in
      let next =
        { m with attention }
        |> Model.with_toast ~now ~level:Model.Toast_info
             (Say.make
                ~ko:(Printf.sprintf "@%s 질문 건너뛰기 전송 (%d개 문항)"
                       ask.keeper (List.length answers))
                ~en:(Printf.sprintf "Skipping Ask for @%s (%d question(s))"
                       ask.keeper (List.length answers)))
      in
      (next, [ cmd ])

let submit_ask_modal ~now (m : Model.t) =
  match m.ask_modal with
  | None -> (m, [])
  | Some modal -> (
      match Model.ask_live_status m modal.ask.ask_id with
      | Model.Ask_live_closed ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"이미 응답되었거나 철회된 질문입니다"
                 ~en:"This Ask was already answered or withdrawn")
              m
          , [] )
      | Model.Ask_live_in_flight ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"이미 응답 전송 중입니다"
                 ~en:"Ask response is already in flight")
              m
          , [] )
      | Model.Ask_live_open when modal.submitting -> (m, [])
      | Model.Ask_live_open -> (
          match Model.ask_modal_build_answers modal with
          | Error first_idx ->
              let jumped = Model.ask_modal_select_question first_idx modal in
              let total = List.length modal.ask.questions in
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:(Printf.sprintf "미응답 질문이 남아 있습니다 (Q %d/%d)"
                            (first_idx + 1) total)
                     ~en:(Printf.sprintf "Unanswered question remaining (Q %d/%d)"
                            (first_idx + 1) total))
                  { m with ask_modal = Some jumped }
              , [] )
          | Ok answers ->
              let attn_id = "ask:" ^ modal.ask.ask_id in
              let attention =
                match modal.lane_addon_declaration_id with
                | Some _ -> m.attention
                | None -> Attention.mark_in_flight ~id:attn_id m.attention
              in
              let cmd =
                match modal.lane_addon_declaration_id with
                | Some declaration_id ->
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_lane_addon_ask_answer
                            {
                              declaration_id;
                              ask_id = modal.ask.ask_id;
                              answers;
                            };
                      }
                | None ->
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_ask_answer
                            {
                              keeper = modal.ask.keeper;
                              ask_id = modal.ask.ask_id;
                              answers;
                            };
                      }
              in
              let submitting_modal =
                {
                  modal with
                  editing_free_text = false;
                  submitting = true;
                  error = None;
                }
              in
              let next =
                {
                  m with
                  ask_modal = Some submitting_modal;
                  attention;
                }
                |> Model.with_toast ~now ~level:Model.Toast_info
                     (Say.make
                        ~ko:(Printf.sprintf "@%s 질문 응답 전송 중 (%d개 문항)"
                               modal.ask.keeper (List.length answers))
                        ~en:(Printf.sprintf "Sending Ask answer to @%s (%d question(s))"
                               modal.ask.keeper (List.length answers)))
              in
              (next, [ cmd ])))

let actionable_approval_item (m : Model.t) =
  let on_work_inbox =
    Option.is_none m.nav.overlay
    && Option.is_none m.nav.inspector
    && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
  in
  let on_pulse_attention =
    Option.is_none m.nav.overlay
    && Option.is_none m.nav.inspector
    && Nav.equal_workspace m.nav.workspace Nav.Pulse
    && Model.equal_pulse_pane (Model.active_pulse_pane m) Model.Pulse_attention
  in
  if on_work_inbox then
    if
      Work_store.equal_inbox_subview m.work.inbox_subview
        Work_store.Inbox_queue
    then
      match
        Attention.current_filtered_item ~query:m.work.filter_query m.attention
      with
      | Some e when not (Attention.is_in_flight ~id:e.id m.attention) -> Some e
      | Some _ | None -> None
    else None
  else if on_pulse_attention then
    match Attention.current_filtered_item ~query:"" m.attention with
    | Some e when not (Attention.is_in_flight ~id:e.id m.attention) -> Some e
    | Some _ | None -> None
  else Model.fast_approval_strip_item m

let fast_approve_top ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Single_user_role_admin with
  | Rbac.Denied reason ->
      (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
  | Rbac.Allowed ->
  match actionable_approval_item m with
  | None -> (m, [])
  | Some entry -> (
      match entry.payload with
      | Attention.Payload_tool_approval ta ->
          let attention =
            Attention.mark_in_flight ~id:entry.id m.attention
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let cmd =
            Cmd.Http_post
              {
                epoch = m.epoch;
                req =
                  Cmd.Post_tool_approval
                    {
                      keeper = ta.keeper;
                      tool_call_id = ta.tool_call_id;
                      approval_id = ta.approval_id;
                      decision = Wire_work.Tool_approve;
                      expected_workspace = expected_workspace_of m;
                    };
              }
          in
          ({ m with attention }, [ cmd ])
      | Attention.Payload_gate g -> (
          match
            Rbac.decide m.auth_session Rbac.Single_user_token_admin_only
          with
          | Rbac.Denied reason ->
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Rbac.deny_reason_say reason) m
              , [] )
          | Rbac.Allowed ->
              let attention =
                Attention.mark_in_flight ~id:entry.id m.attention
                |> Attention.advance_past_in_flight
                     ~query:(active_attention_query m)
              in
              let cmd =
                Cmd.Http_post
                  {
                    epoch = m.epoch;
                    req =
                      Cmd.Post_gate_resolution
                        { id = g.id; approved = true; reason = None };
                  }
              in
              ({ m with attention }, [ cmd ]))
      | Attention.Payload_ask ask ->
          (* NEVER blindly submit choice #1 on Y / Alt+Y — open the dedicated
             Ask Answer Modal while preserving any composer draft. *)
          open_ask_modal m ask
      | Attention.Payload_goal_confirmation g ->
          (* Goal completion confirmation requires exact server-issued proof run
             and operator credentials; never fabricate tokens from the strip. *)
          let next, cmds = jump_to_goal ~zoomed:true m g.id in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"목표 상세에서 검증 증명을 확인한 뒤 완료 확정하세요"
                 ~en:"Review verified proof in Goal Detail before confirming completion")
              next
          , cmds ))

let fast_deny_top ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Single_user_role_admin with
  | Rbac.Denied reason ->
      (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
  | Rbac.Allowed ->
  match actionable_approval_item m with
  | None -> (m, [])
  | Some entry -> (
      match entry.payload with
      | Attention.Payload_tool_approval ta ->
          let attention =
            Attention.mark_in_flight ~id:entry.id m.attention
            |> Attention.advance_past_in_flight ~query:(active_attention_query m)
          in
          let cmd =
            Cmd.Http_post
              {
                epoch = m.epoch;
                req =
                  Cmd.Post_tool_approval
                    {
                      keeper = ta.keeper;
                      tool_call_id = ta.tool_call_id;
                      approval_id = ta.approval_id;
                      decision = Wire_work.Tool_deny;
                      expected_workspace = expected_workspace_of m;
                    };
              }
          in
          ({ m with attention }, [ cmd ])
      | Attention.Payload_gate g -> open_inline_modal m (Nav.Gate_reject g.id)
      | Attention.Payload_ask ask -> skip_all_ask_questions ~now ask m
      | Attention.Payload_goal_confirmation g ->
          let next, cmds = jump_to_goal ~zoomed:true m g.id in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"목표 상세에서 보류·중단·거절을 진행하세요"
                 ~en:"Open Goal Detail to pause, block, or reject completion")
              next
          , cmds ))

let focus_attention_entry_in_inbox (m : Model.t) (entry : Attention.entry) =
  let work0 = Work_store.set_tab Nav.Work_inbox m.work in
  let visible_under_filter =
    List.exists
      (fun (e : Attention.entry) -> String.equal e.id entry.id)
      (Attention.filtered_items ~query:work0.filter_query m.attention)
  in
  let work1 =
    if visible_under_filter then work0 else Work_store.set_filter "" work0
  in
  let filtered = Attention.filtered_items ~query:work1.filter_query m.attention in
  let rec find_idx i = function
    | [] -> None
    | (e : Attention.entry) :: rest ->
        if String.equal e.id entry.id then Some i else find_idx (i + 1) rest
  in
  let attention =
    match find_idx 0 filtered with
    | Some idx ->
        Attention.select_triage_index ~query:work1.filter_query idx m.attention
    | None -> m.attention
  in
  let work =
    match entry.payload with
    | Attention.Payload_ask ask ->
        let asks = Work_store.open_asks work1 in
        let rec find_ask i = function
          | [] -> None
          | (a : Wire_work.ask_row) :: rest ->
              if String.equal a.ask_id ask.ask_id then Some i
              else find_ask (i + 1) rest
        in
        (match find_ask 0 asks with
        | Some idx -> { work1 with selected_index = idx }
        | None -> work1)
    | Attention.Payload_tool_approval _
    | Attention.Payload_gate _
    | Attention.Payload_goal_confirmation _ ->
        work1
  in
  { m with work; attention }

let teleport_blocked ~now (m : Model.t) =
  let in_micro = Model.equal_breakpoint m.breakpoint Model.Micro in
  let target_opt =
    if
      (not in_micro)
      && Option.is_none m.nav.overlay
      && Option.is_none m.nav.inspector
      && Nav.equal_workspace m.nav.workspace Nav.Pulse
      && Model.equal_pulse_pane (Model.active_pulse_pane m)
           Model.Pulse_attention
    then Attention.current_filtered_item ~query:"" m.attention
    else Attention.top_fast_path m.attention
  in
  match target_opt with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"즉시 조치가 필요한 항목이 없습니다"
             ~en:"No items currently awaiting operator action")
          m
      , [] )
  | Some entry ->
      if in_micro then
        match entry.payload with
        | Attention.Payload_ask ask -> open_ask_modal m ask
        | Attention.Payload_tool_approval _
        | Attention.Payload_gate _
        | Attention.Payload_goal_confirmation _ ->
            open_overlay m (Nav.Queue_context Nav.Drawer_queue)
      else (
        match entry.payload with
        | Attention.Payload_ask ask ->
            let m0 = focus_attention_entry_in_inbox m entry in
            let m1, cmds1 = switch_workspace m0 Nav.Work in
            let m2, cmds2 = open_ask_modal m1 ask in
            (m2, cmds1 @ cmds2)
        | Attention.Payload_tool_approval _ | Attention.Payload_gate _ ->
            let m0 = focus_attention_entry_in_inbox m entry in
            switch_workspace m0 Nav.Work
        | Attention.Payload_goal_confirmation g ->
            jump_to_goal ~zoomed:true m g.id)

let toggle_voice ~now (m : Model.t) =
  match m.drafts.voice with
  | Drafts.Voice_off | Drafts.Voice_error _ -> (
      match Rbac.decide m.auth_session Rbac.Single_user_token_admin_only with
      | Rbac.Denied reason ->
          (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
      | Rbac.Allowed ->
          let device =
            match Observed.to_option m.config.preferences with
            | Some p -> p.audio_input_device
            | None -> None
          in
          let drafts = Drafts.voice_start_recording ~now m.drafts in
          ({ m with drafts }, [ Cmd.Voice_cmd (Cmd.Start_ptt { device }) ]))
  | Drafts.Voice_recording _ ->
      let drafts = Drafts.voice_set_transcribing m.drafts in
      ({ m with drafts }, [ Cmd.Voice_cmd Cmd.Stop_ptt ])
  | Drafts.Voice_transcribing ->
      let drafts = Drafts.voice_set_off m.drafts in
      ({ m with drafts }, [ Cmd.Voice_cmd Cmd.Cancel_ptt ])

let dive_attention_entry (m : Model.t) (entry : Attention.entry) =
  match entry.payload with
  | Attention.Payload_goal_confirmation g ->
      jump_to_goal ~zoomed:true m g.id
  | Attention.Payload_ask ask -> open_ask_modal m ask
  | Attention.Payload_tool_approval ta ->
      jump_to_keeper ~tab:Nav.Keeper_chat m ta.keeper
  | Attention.Payload_gate g ->
      jump_to_keeper ~tab:Nav.Keeper_chat m g.keeper

let keeper_facts_categories (facts : Wire_knowledge.keeper_memory_facts) :
    (string * Wire_knowledge.keeper_ordinary_fact list) list =
  let ordinary_facts =
    match facts.ordinary with
    | Wire_knowledge.Memory_store_present om -> om.facts
    | Wire_knowledge.Memory_store_absent
    | Wire_knowledge.Memory_store_read_error _ ->
        []
  in
  let tbl : (string, Wire_knowledge.keeper_ordinary_fact list) Hashtbl.t =
    Hashtbl.create 8
  in
  List.iter
    (fun (f : Wire_knowledge.keeper_ordinary_fact) ->
      let raw_cat = Wire_knowledge.memory_fact_category_to_string f.category in
      let cat =
        if String.equal (String.trim raw_cat) "" then "general" else raw_cat
      in
      let prev = Option.value ~default:[] (Hashtbl.find_opt tbl cat) in
      Hashtbl.replace tbl cat (f :: prev))
    ordinary_facts;
  Hashtbl.fold (fun cat xs acc -> (cat, List.rev xs) :: acc) tbl []
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

type diagram_launch_target =
  | Launch_event of {
      activity : Wire_knowledge.keeper_memory_activity;
      selected : Wire_knowledge.memory_activity_event;
    }
  | Launch_category_graph of {
      facts : Wire_knowledge.keeper_memory_facts;
      internals : Wire_knowledge.memory_os_internals option;
      focus_id : string option;
    }
  | Launch_merge_pipeline of {
      activity : Wire_knowledge.keeper_memory_activity;
      facts : Wire_knowledge.keeper_memory_facts option;
      selected_event_id : string option;
    }
  | Launch_merge_metrics of {
      chart_kind : Masc_tui_ui.Memory_lineage.merge_chart_kind;
      facts : Wire_knowledge.keeper_memory_facts option;
      activity : Wire_knowledge.keeper_memory_activity option;
    }
  | Launch_world_graph of Wire_knowledge.world_memory

let effective_activity_for ~keeper (k : Knowledge_store.t) =
  Observed.to_option (Knowledge_store.keeper_memory_activity_for ~keeper k)

let effective_facts_for ~keeper (k : Knowledge_store.t) =
  Observed.to_option (Knowledge_store.keeper_memory_facts_for ~keeper k)

let effective_internals_for ~keeper (k : Knowledge_store.t) =
  Observed.to_option (Knowledge_store.memory_os_internals_for ~keeper k)

let ordinary_fact_by_id ~keeper ~memory_id (k : Knowledge_store.t) =
  match effective_facts_for ~keeper k with
  | Some ({ ordinary = Wire_knowledge.Memory_store_present om; _ } as facts) ->
      List.find_opt
        (fun (f : Wire_knowledge.keeper_ordinary_fact) ->
          String.equal f.memory_id memory_id)
        om.facts
      |> Option.map (fun f -> (facts, f))
  | Some
      {
        ordinary =
          Wire_knowledge.Memory_store_absent
          | Wire_knowledge.Memory_store_read_error _;
        _;
      }
  | None ->
      None

let present_ordinary_facts_for ~keeper (k : Knowledge_store.t) =
  match effective_facts_for ~keeper k with
  | Some ({ ordinary = Wire_knowledge.Memory_store_present om; _ } as facts) ->
      if om.facts = [] then None else Some (facts, om)
  | Some
      {
        ordinary =
          Wire_knowledge.Memory_store_absent
          | Wire_knowledge.Memory_store_read_error _;
        _;
      }
  | None ->
      None

let selected_facts_tree_category_graph ~keeper (k : Knowledge_store.t) =
  match present_ordinary_facts_for ~keeper k with
  | Some (facts, _) ->
      let cats = keeper_facts_categories facts in
      let focus_id =
        match
          List.nth_opt cats (clamp_index (List.length cats) k.facts_selected_index)
        with
        | Some (_, (f : Wire_knowledge.keeper_ordinary_fact) :: _) ->
            Some f.memory_id
        | Some (_, []) | None -> None
      in
      Some
        (Launch_category_graph
           {
             facts;
             internals = effective_internals_for ~keeper k;
             focus_id;
           })
  | None -> None

let target_for_ordinary_fact ~keeper ~k ~act_opt ~facts
    (fact : Wire_knowledge.keeper_ordinary_fact) =
  match
    Option.bind act_opt (fun act ->
        Memory_diagram.find_latest_event_for_fact ~memory_id:fact.memory_id act
        |> Option.map (fun ev -> (act, ev)))
  with
  | Some (activity, selected) -> Launch_event { activity; selected }
  | None ->
      Launch_category_graph
        {
          facts;
          internals = effective_internals_for ~keeper k;
          focus_id = Some fact.memory_id;
        }

let selected_event_of_activity ~keeper (act : Wire_knowledge.keeper_memory_activity)
    (k : Knowledge_store.t) =
  match Knowledge_store.selected_activity_event_for ~keeper k with
  | Some ev -> Some ev
  | None -> (
      match act.events with
      | [] -> None
      | evs ->
          List.nth_opt evs
            (clamp_index (List.length evs) k.selected_activity_index))

let equal_merge_chart_kind a b =
  match a, b with
  | Masc_tui_ui.Memory_lineage.Chart_categories,
    Masc_tui_ui.Memory_lineage.Chart_categories
  | Masc_tui_ui.Memory_lineage.Chart_merge_velocity,
    Masc_tui_ui.Memory_lineage.Chart_merge_velocity ->
      true
  | Masc_tui_ui.Memory_lineage.Chart_categories,
    Masc_tui_ui.Memory_lineage.Chart_merge_velocity
  | Masc_tui_ui.Memory_lineage.Chart_merge_velocity,
    Masc_tui_ui.Memory_lineage.Chart_categories ->
      false

let max_activity_revision (act : Wire_knowledge.keeper_memory_activity) =
  List.fold_left
    (fun acc (ev : Wire_knowledge.memory_activity_event) ->
      Int.max acc ev.revision)
    0 act.events

let launch_memory_diagram_chart ~keeper ~(content_rect : Rect.t) ~kind
    ~mode ~source ~event_identity ~revision ~chart (m : Model.t) =
  let ko = Say.equal_lang m.lang Say.Lang_ko in
  let max_width = Int.max 24 content_rect.w in
  let now_unix = m.freshness.last_wall_unix in
  let copy_source =
    Memory_diagram.copy_source_of_chart ~tz_offset_sec:m.tz_offset_sec ~ko
      ~now:now_unix ~keeper_name:keeper ~max_width ~kind ~mode chart
  in
  let request_id =
    Knowledge_store.next_memory_diagram_request_id m.knowledge
  in
  let state : Knowledge_store.memory_diagram_state =
    {
      request_id;
      keeper;
      event_identity;
      source;
      revision;
      kind;
      mode;
      render = Knowledge_store.Diagram_rendering;
      scroll = 0;
      copy_source;
    }
  in
  let knowledge = Knowledge_store.open_memory_diagram state m.knowledge in
  let nav =
    match Model.active_inspector m, m.nav.workspace with
    | None, (Nav.Knowledge | Nav.Keepers)
      when (not (Model.is_zoomed_active m)) && Model.focusable_pane_count m > 1 ->
        { m.nav with pane_index = 1 }
    | ( None
      , ( Nav.Pulse
        | Nav.Work
        | Nav.Knowledge
        | Nav.Keepers
        | Nav.Runtime
        | Nav.Infra ) )
    | ( Some _
      , ( Nav.Pulse
        | Nav.Work
        | Nav.Knowledge
        | Nav.Keepers
        | Nav.Runtime
        | Nav.Infra ) ) ->
        m.nav
  in
  let cmd =
    Cmd.Render_memory_diagram
      {
        epoch = m.epoch;
        request_id;
        keeper;
        event_identity;
        kind;
        mode;
        theme_preset = m.theme_preset;
        ko;
        tz_offset_sec = m.tz_offset_sec;
        now_unix;
        max_width;
        chart;
      }
  in
  ({ m with nav; knowledge }, [ cmd ])

let launch_memory_diagram_target ~now ~keeper ~(content_rect : Rect.t) ~kind
    ~mode ~target (m : Model.t) =
  match target with
  | Launch_event { activity; selected } -> (
      let facts = effective_facts_for ~keeper m.knowledge in
      match Memory_diagram.chart_of_activity ~keeper ~activity ~facts ~selected with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"선택한 변천 이벤트의 기억 계보를 구성할 수 없습니다"
                 ~en:"Could not build lineage chart for selected evolution event")
              m
          , [] )
      | Some chart ->
          launch_memory_diagram_chart ~keeper ~content_rect ~kind ~mode
            ~source:(Knowledge_store.Diagram_source_event selected.identity)
            ~event_identity:selected.identity ~revision:selected.revision
            ~chart:(Masc_tui_ui.Memory_lineage.Single_lineage chart)
            m)
  | Launch_category_graph { facts; internals; focus_id } -> (
      match
        Memory_diagram.category_graph_of_facts ~keeper ~facts ?internals
          ?focus_id ()
      with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"카테고리 기억 그래프를 구성할 수 없습니다"
                 ~en:"Could not build category memory graph")
              m
          , [] )
      | Some cg ->
          let event_identity =
            match focus_id with
            | Some id -> "category:" ^ id
            | None -> "category:all"
          in
          launch_memory_diagram_chart ~keeper ~content_rect
            ~kind:Knowledge_store.Diagram_category_graph ~mode
            ~source:(Knowledge_store.Diagram_source_category_graph focus_id)
            ~event_identity ~revision:cg.revision
            ~chart:(Masc_tui_ui.Memory_lineage.Category_graph cg) m)
  | Launch_merge_pipeline { activity; facts; selected_event_id } -> (
      match
        Memory_diagram.merge_pipeline_of_activity ~keeper ~activity ?facts
          ?selected_event_id ()
      with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"기억 병합 파이프라인 그래프를 구성할 수 없습니다"
                 ~en:"Could not build memory merge pipeline graph")
              m
          , [] )
      | Some mg ->
          let event_identity =
            match selected_event_id with
            | Some id -> "merge:" ^ id
            | None -> "merge:all"
          in
          launch_memory_diagram_chart ~keeper ~content_rect
            ~kind:Knowledge_store.Diagram_merge_pipeline ~mode
            ~source:
              (Knowledge_store.Diagram_source_merge_pipeline selected_event_id)
            ~event_identity ~revision:(max_activity_revision activity)
            ~chart:(Masc_tui_ui.Memory_lineage.Merge_pipeline mg) m)
  | Launch_merge_metrics { chart_kind; facts; activity } -> (
      match
        Memory_diagram.merge_metrics_of_keeper ~keeper ~kind:chart_kind ~facts
          ~activity
      with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"기억 병합 지표 차트를 구성할 수 없습니다"
                 ~en:"Could not build memory merge metrics chart")
              m
          , [] )
      | Some mc ->
          let event_identity =
            match chart_kind with
            | Masc_tui_ui.Memory_lineage.Chart_categories ->
                "metrics:categories"
            | Masc_tui_ui.Memory_lineage.Chart_merge_velocity ->
                "metrics:velocity"
          in
          let revision =
            match facts with
            | Some { ordinary = Wire_knowledge.Memory_store_present om; _ } ->
                om.revision
            | Some
                {
                  ordinary =
                    Wire_knowledge.Memory_store_absent
                    | Wire_knowledge.Memory_store_read_error _;
                  _;
                }
            | None -> (
                match activity with
                | Some act -> max_activity_revision act
                | None -> 0)
          in
          launch_memory_diagram_chart ~keeper ~content_rect
            ~kind:Knowledge_store.Diagram_merge_metrics ~mode
            ~source:(Knowledge_store.Diagram_source_merge_metrics chart_kind)
            ~event_identity ~revision
            ~chart:(Masc_tui_ui.Memory_lineage.Merge_metrics_chart mc) m)
  | Launch_world_graph wm -> (
      match Memory_diagram.world_graph_of_world_memory wm with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:"월드 메모리 주장이 없어 그래프를 열 수 없습니다"
                 ~en:"No world memory claims available for graph")
              m
          , [] )
      | Some wg ->
          launch_memory_diagram_chart
            ~keeper:Knowledge_store.world_diagram_scope_key ~content_rect
            ~kind:Knowledge_store.Diagram_world_graph ~mode
            ~source:Knowledge_store.Diagram_source_world_graph
            ~event_identity:"world:graph" ~revision:(List.length wg.claims)
            ~chart:(Masc_tui_ui.Memory_lineage.World_graph wg) m)

let resolve_source_target ~keeper_opt ~source (m : Model.t) =
  match keeper_opt, source with
  | None, Knowledge_store.Diagram_source_world_graph -> (
      match Observed.to_option m.knowledge.world_memory with
      | Some wm when wm.claims <> [] -> Some (Launch_world_graph wm)
      | Some _ | None -> None)
  | ( None
    , ( Knowledge_store.Diagram_source_event _
      | Knowledge_store.Diagram_source_category_graph _
      | Knowledge_store.Diagram_source_merge_pipeline _
      | Knowledge_store.Diagram_source_merge_metrics _ ) ) ->
      None
  | Some _, Knowledge_store.Diagram_source_world_graph -> None
  | Some keeper, Knowledge_store.Diagram_source_event ev_id ->
      let act_opt = effective_activity_for ~keeper m.knowledge in
      Option.bind act_opt (fun activity ->
          List.find_opt
            (fun (ev : Wire_knowledge.memory_activity_event) ->
              String.equal ev.identity ev_id)
            activity.events
          |> Option.map (fun selected -> Launch_event { activity; selected }))
  | Some keeper, Knowledge_store.Diagram_source_category_graph focus_id -> (
      match present_ordinary_facts_for ~keeper m.knowledge with
      | Some (facts, _) ->
          Some
            (Launch_category_graph
               {
                 facts;
                 internals = effective_internals_for ~keeper m.knowledge;
                 focus_id;
               })
      | None -> None)
  | Some keeper, Knowledge_store.Diagram_source_merge_pipeline selected_event_id
    -> (
      match effective_activity_for ~keeper m.knowledge with
      | Some activity when activity.events <> [] ->
          Some
            (Launch_merge_pipeline
               {
                 activity;
                 facts = effective_facts_for ~keeper m.knowledge;
                 selected_event_id;
               })
      | Some _ | None -> None)
  | Some keeper, Knowledge_store.Diagram_source_merge_metrics chart_kind ->
      let facts = effective_facts_for ~keeper m.knowledge in
      let activity = effective_activity_for ~keeper m.knowledge in
      let has_facts =
        Option.is_some (present_ordinary_facts_for ~keeper m.knowledge)
      in
      let has_act =
        match activity with Some a -> a.events <> [] | None -> false
      in
      let available =
        match chart_kind with
        | Masc_tui_ui.Memory_lineage.Chart_categories -> has_facts
        | Masc_tui_ui.Memory_lineage.Chart_merge_velocity -> has_act
      in
      if available then
        Some (Launch_merge_metrics { chart_kind; facts; activity })
      else None

let open_memory_diagram ~now ~kind (m : Model.t) =
  let requested_mode_for_multi =
    match kind with
    | Knowledge_store.Diagram_formation_tree ->
        Knowledge_store.Diagram_mode_tree
    | Knowledge_store.Diagram_pele_card
    | Knowledge_store.Diagram_category_graph
    | Knowledge_store.Diagram_merge_pipeline
    | Knowledge_store.Diagram_merge_metrics
    | Knowledge_store.Diagram_world_graph ->
        Knowledge_store.Diagram_mode_auto
  in
  match Memory_diagram.active_memory_scope_rect m with
  | None -> (m, [])
  | Some (None, content_rect) -> (
      match Memory_diagram.active_diagram m with
      | Some d -> (
          match resolve_source_target ~keeper_opt:None ~source:d.source m with
          | Some target ->
              launch_memory_diagram_target ~now
                ~keeper:Knowledge_store.world_diagram_scope_key ~content_rect
                ~kind:d.kind ~mode:requested_mode_for_multi ~target m
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"월드 메모리 주장이 없어 그래프를 열 수 없습니다"
                     ~en:"No world memory claims available for graph")
                  m
              , [] ))
      | None -> (
          match Observed.to_option m.knowledge.world_memory with
          | Some wm when wm.claims <> [] ->
              launch_memory_diagram_target ~now
                ~keeper:Knowledge_store.world_diagram_scope_key ~content_rect
                ~kind:Knowledge_store.Diagram_world_graph
                ~mode:requested_mode_for_multi
                ~target:(Launch_world_graph wm) m
          | Some _ ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"월드 메모리 주장이 없어 그래프를 열 수 없습니다"
                     ~en:"No world memory claims available for graph")
                  m
              , [] )
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"월드 메모리를 불러오는 중입니다..."
                     ~en:"Loading world memory...")
                  m
              , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_world_memory } ] )))
  | Some (Some keeper, content_rect) -> (
      let act_opt = effective_activity_for ~keeper m.knowledge in
      let facts_opt = effective_facts_for ~keeper m.knowledge in
      let facts_loaded = Option.is_some facts_opt in
      let fetch_missing_cmds () =
        let act_cmd =
          if Option.is_none act_opt then
            [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req = Cmd.Get_keeper_memory_activity { keeper; limit = 50 };
                };
            ]
          else []
        in
        let facts_cmd =
          if not facts_loaded then
            [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req = Cmd.Get_keeper_memory_facts { keeper };
                };
            ]
          else []
        in
        act_cmd @ facts_cmd
      in
      (* [.] draws what the operator selected. With no selected journal
         event there is nothing to draw; the first stored fact is a memory
         nobody chose. *)
      let selected_event_target () =
        Option.bind act_opt (fun activity ->
            selected_event_of_activity ~keeper activity m.knowledge
            |> Option.map (fun selected -> Launch_event { activity; selected }))
      in
      let resolve_diff_flow () =
        match m.knowledge.memory_view_mode with
        | Knowledge_store.View_evolution ->
            ( selected_event_target ()
            , false
            , Say.make ~ko:"다이어그램을 열 기억 변천 이벤트가 없습니다"
                ~en:"No memory evolution event available for diagram" )
        | Knowledge_store.View_facts -> (
            match
              Knowledge_store.selected_memory_fact_row ~keeper m.knowledge,
              facts_opt
            with
            | Some (Knowledge_store.Fact_ordinary { fact; _ }), Some facts ->
                ( Some
                    (target_for_ordinary_fact ~keeper ~k:m.knowledge ~act_opt
                       ~facts fact)
                , false
                , Say.make ~ko:"다이어그램을 열 일반 기억 사실을 선택하세요"
                    ~en:"Select an ordinary memory fact to open its diagram" )
            | ( Some
                  ( Knowledge_store.Fact_source _
                  | Knowledge_store.Fact_source_invalidation _ )
              , (Some _ | None) ) ->
                ( None
                , true
                , Say.make ~ko:"다이어그램을 열 일반 기억 사실을 선택하세요"
                    ~en:"Select an ordinary memory fact to open its diagram" )
            | Some (Knowledge_store.Fact_ordinary _), None
            | None, (Some _ | None) ->
                ( None
                , facts_loaded
                , Say.make ~ko:"다이어그램을 열 일반 기억 사실을 선택하세요"
                    ~en:"Select an ordinary memory fact to open its diagram" ))
        | Knowledge_store.View_diff ->
            let diff_target =
              let by_id memory_id =
                match
                  Option.bind act_opt (fun activity ->
                      Memory_diagram.find_latest_event_for_fact ~memory_id
                        activity
                      |> Option.map (fun selected ->
                             Launch_event { activity; selected }))
                with
                | Some _ as t -> t
                | None ->
                    ordinary_fact_by_id ~keeper ~memory_id m.knowledge
                    |> Option.map
                         (fun (facts, (fact : Wire_knowledge.keeper_ordinary_fact)) ->
                           Launch_category_graph
                             {
                               facts;
                               internals =
                                 effective_internals_for ~keeper m.knowledge;
                               focus_id = Some fact.memory_id;
                             })
              in
              match
                Knowledge_store.selected_memory_diff_item_for
                  ~keeper_opt:(Some keeper) m.knowledge
              with
              | Some (Knowledge_store.Keeper_added f) -> by_id f.memory_id
              | Some (Knowledge_store.Keeper_updated u) -> (
                  match by_id u.after.memory_id with
                  | Some _ as t -> t
                  | None -> by_id u.before.memory_id)
              | Some (Knowledge_store.Keeper_retracted r) -> by_id r.memory_id
              | Some (Knowledge_store.Keeper_invalidated inv) ->
                  by_id inv.memory_id
              | Some
                  ( Knowledge_store.World_added _
                  | Knowledge_store.World_updated _
                  | Knowledge_store.World_retracted _ ) ->
                  None
              | None -> selected_event_target ()
            in
            ( diff_target
            , false
            , Say.make ~ko:"선택한 기억의 변천 이력이나 현재 사실을 찾을 수 없습니다"
                ~en:"No activity or current fact available for the selected memory" )
      in
      match Memory_diagram.active_diagram m with
      | Some d -> (
          match
            resolve_source_target ~keeper_opt:(Some keeper) ~source:d.source m
          with
          | Some target ->
              let next_kind, next_mode =
                match d.source with
                | Knowledge_store.Diagram_source_event _ -> (kind, d.mode)
                | Knowledge_store.Diagram_source_category_graph _
                | Knowledge_store.Diagram_source_merge_pipeline _
                | Knowledge_store.Diagram_source_merge_metrics _
                | Knowledge_store.Diagram_source_world_graph ->
                    (d.kind, requested_mode_for_multi)
              in
              launch_memory_diagram_target ~now ~keeper ~content_rect
                ~kind:next_kind ~mode:next_mode ~target m
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make ~ko:"선택한 기억 대상을 찾을 수 없습니다"
                     ~en:"Selected memory diagram subject is no longer available")
                  m
              , [] ))
      | None ->
          let is_keeper_surface =
            match Model.active_inspector m with
            | Some _ -> false
            | None -> Nav.equal_workspace m.nav.workspace Nav.Keepers
          in
          let target_opt, explicit_reject, empty_toast =
            if is_keeper_surface then
              match m.knowledge.keeper_memory_subview with
              | Knowledge_store.Kmem_diff_flow -> resolve_diff_flow ()
              | Knowledge_store.Kmem_facts_tree -> (
                  match selected_facts_tree_category_graph ~keeper m.knowledge with
                  | Some _ as target ->
                      ( target
                      , false
                      , Say.make ~ko:"다이어그램을 열 기억 사실이 없습니다"
                          ~en:"No ordinary memory fact available for diagram" )
                  | None ->
                      ( selected_event_target ()
                      , false
                      , Say.make ~ko:"다이어그램을 열 기억 사실이 없습니다"
                          ~en:"No ordinary memory fact available for diagram" ))
              | Knowledge_store.Kmem_health | Knowledge_store.Kmem_journal ->
                  ( selected_event_target ()
                  , false
                  , Say.make ~ko:"다이어그램을 열 기억 변천 이벤트가 없습니다"
                      ~en:"No memory evolution event available for diagram"
                  )
            else
              match m.knowledge.memory_subview with
              | Knowledge_store.Mem_diff_flow -> resolve_diff_flow ()
              | Knowledge_store.Mem_health_ledger | Knowledge_store.Mem_context
                ->
                  ( selected_event_target ()
                  , false
                  , Say.make ~ko:"다이어그램을 열 기억 변천 이벤트가 없습니다"
                      ~en:"No memory evolution event available for diagram"
                  )
          in
          match target_opt with
          | Some target ->
              let initial_mode =
                match target with
                | Launch_event _ -> Knowledge_store.Diagram_mode_auto
                | Launch_category_graph _
                | Launch_merge_pipeline _
                | Launch_merge_metrics _
                | Launch_world_graph _ ->
                    requested_mode_for_multi
              in
              launch_memory_diagram_target ~now ~keeper ~content_rect ~kind
                ~mode:initial_mode ~target m
          | None -> (
              if explicit_reject then
                (Model.with_toast ~now ~level:Model.Toast_info empty_toast m, [])
              else
                match fetch_missing_cmds () with
                | _ :: _ as cmds ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make
                           ~ko:"기억 변천 이력을 불러오는 중입니다..."
                           ~en:"Loading memory evolution activity...")
                        m
                    , cmds )
                | [] ->
                    ( Model.with_toast ~now ~level:Model.Toast_info empty_toast m
                    , [] )))

let cycle_memory_diagram_mode ~now (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (keeper_opt, content_rect)
    when Knowledge_store.memory_diagram_matches_scope ~keeper_opt d -> (
      match resolve_source_target ~keeper_opt ~source:d.source m with
      | Some target ->
          let keeper =
            match keeper_opt with
            | Some k -> k
            | None -> Knowledge_store.world_diagram_scope_key
          in
          let mode = Knowledge_store.next_memory_diagram_mode d.mode in
          launch_memory_diagram_target ~now ~keeper ~content_rect ~kind:d.kind
            ~mode ~target m
      | None -> (m, []))
  | (Some _ | None), (Some _ | None) -> (m, [])

let cycle_memory_diagram_kind ~now (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (Some keeper, content_rect)
    when Knowledge_store.memory_diagram_matches_scope
           ~keeper_opt:(Some keeper) d -> (
      let act_opt = effective_activity_for ~keeper m.knowledge in
      let facts_opt = effective_facts_for ~keeper m.knowledge in
      let internals = effective_internals_for ~keeper m.knowledge in
      let selected_ev_opt =
        match d.source, act_opt with
        | Knowledge_store.Diagram_source_event ev_id, Some activity
        | Knowledge_store.Diagram_source_merge_pipeline (Some ev_id), Some activity -> (
            match
              List.find_opt
                (fun (ev : Wire_knowledge.memory_activity_event) ->
                  String.equal ev.identity ev_id)
                activity.events
            with
            | Some ev -> Some (activity, ev)
            | None ->
                selected_event_of_activity ~keeper activity m.knowledge
                |> Option.map (fun ev -> (activity, ev)))
        | ( ( Knowledge_store.Diagram_source_category_graph _
            | Knowledge_store.Diagram_source_merge_pipeline None
            | Knowledge_store.Diagram_source_merge_metrics _
            | Knowledge_store.Diagram_source_world_graph )
          , Some activity ) ->
            selected_event_of_activity ~keeper activity m.knowledge
            |> Option.map (fun ev -> (activity, ev))
        | ( ( Knowledge_store.Diagram_source_event _
            | Knowledge_store.Diagram_source_category_graph _
            | Knowledge_store.Diagram_source_merge_pipeline _
            | Knowledge_store.Diagram_source_merge_metrics _
            | Knowledge_store.Diagram_source_world_graph )
          , None ) ->
            None
      in
      let focus_id =
        match d.source with
        | Knowledge_store.Diagram_source_category_graph fid -> fid
        | Knowledge_store.Diagram_source_event _
        | Knowledge_store.Diagram_source_merge_pipeline _
        | Knowledge_store.Diagram_source_merge_metrics _
        | Knowledge_store.Diagram_source_world_graph -> (
            match Knowledge_store.selected_memory_fact_row ~keeper m.knowledge with
            | Some (Knowledge_store.Fact_ordinary { fact; _ }) ->
                Some fact.memory_id
            | Some
                ( Knowledge_store.Fact_source _
                | Knowledge_store.Fact_source_invalidation _ )
            | None ->
                None)
      in
      let event_slots =
        match selected_ev_opt with
        | Some (activity, selected) ->
            [
              ( Knowledge_store.Diagram_pele_card
              , None
              , Launch_event { activity; selected } );
              ( Knowledge_store.Diagram_formation_tree
              , None
              , Launch_event { activity; selected } );
            ]
        | None -> []
      in
      let category_slots =
        match present_ordinary_facts_for ~keeper m.knowledge with
        | Some (facts, _) ->
            [
              ( Knowledge_store.Diagram_category_graph
              , None
              , Launch_category_graph { facts; internals; focus_id } );
            ]
        | None -> []
      in
      let merge_slots =
        match act_opt with
        | Some activity when activity.events <> [] ->
            let selected_event_id =
              Option.map
                (fun (_, (ev : Wire_knowledge.memory_activity_event)) ->
                  ev.identity)
                selected_ev_opt
            in
            [
              ( Knowledge_store.Diagram_merge_pipeline
              , None
              , Launch_merge_pipeline
                  { activity; facts = facts_opt; selected_event_id } );
            ]
        | Some _ | None -> []
      in
      let category_metrics_slots =
        if category_slots <> [] then
          [
            ( Knowledge_store.Diagram_merge_metrics
            , Some Masc_tui_ui.Memory_lineage.Chart_categories
            , Launch_merge_metrics
                {
                  chart_kind = Masc_tui_ui.Memory_lineage.Chart_categories;
                  facts = facts_opt;
                  activity = act_opt;
                } );
          ]
        else []
      in
      let velocity_metrics_slots =
        if merge_slots <> [] then
          [
            ( Knowledge_store.Diagram_merge_metrics
            , Some Masc_tui_ui.Memory_lineage.Chart_merge_velocity
            , Launch_merge_metrics
                {
                  chart_kind = Masc_tui_ui.Memory_lineage.Chart_merge_velocity;
                  facts = facts_opt;
                  activity = act_opt;
                } );
          ]
        else []
      in
      let metrics_slots = category_metrics_slots @ velocity_metrics_slots in
      let slots = event_slots @ category_slots @ merge_slots @ metrics_slots in
      match slots with
      | [] | [ _ ] -> (m, [])
      | _ :: _ :: _ ->
          let cur_chart_kind =
            match d.source with
            | Knowledge_store.Diagram_source_merge_metrics ck -> Some ck
            | Knowledge_store.Diagram_source_event _
            | Knowledge_store.Diagram_source_category_graph _
            | Knowledge_store.Diagram_source_merge_pipeline _
            | Knowledge_store.Diagram_source_world_graph ->
                None
          in
          let matches_current (slot_kind, slot_ck, _) =
            Knowledge_store.equal_memory_diagram_kind slot_kind d.kind
            && Option.equal equal_merge_chart_kind slot_ck cur_chart_kind
          in
          let rec find_idx i = function
            | [] -> None
            | hd :: tl -> if matches_current hd then Some i else find_idx (i + 1) tl
          in
          let next_idx =
            match find_idx 0 slots with
            | Some i -> (i + 1) mod List.length slots
            | None -> 0
          in
          let next_kind, _, next_target = List.nth slots next_idx in
          launch_memory_diagram_target ~now ~keeper ~content_rect
            ~kind:next_kind ~mode:d.mode ~target:next_target m)
  | (Some _ | None), (Some ((Some _ | None), _) | None) -> (m, [])

let refresh_open_memory_diagram ~now (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (keeper_opt, content_rect)
    when Knowledge_store.memory_diagram_matches_scope ~keeper_opt d -> (
      match resolve_source_target ~keeper_opt ~source:d.source m with
      | Some target ->
          let keeper =
            match keeper_opt with
            | Some k -> k
            | None -> Knowledge_store.world_diagram_scope_key
          in
          launch_memory_diagram_target ~now ~keeper ~content_rect ~kind:d.kind
            ~mode:d.mode ~target m
      | None -> (m, []))
  | (Some _ | None), (Some _ | None) -> (m, [])

(* The reading Enter opens on the selected memory row of [keeper_opt]'s
   scope: an activity event, a fact or a diff item. *)
let selected_memory_reading ?(force_diff = false) ~keeper_opt
    (k : Knowledge_store.t) =
  if force_diff then
    match Knowledge_store.selected_memory_diff_item_for ~keeper_opt k with
    | Some item ->
        Some (Knowledge_store.Reading_diff_item { keeper = keeper_opt; item })
    | None -> None
  else
    match keeper_opt, k.memory_view_mode with
    | Some kp, Knowledge_store.View_evolution -> (
        match Knowledge_store.selected_activity_event_for ~keeper:kp k with
        | None -> None
        | Some event ->
            let notes =
              match
                Observed.to_option
                  (Knowledge_store.keeper_memory_activity_for ~keeper:kp k)
              with
              | Some act -> act.notes
              | None -> []
            in
            Some (Knowledge_store.Reading_activity { keeper = kp; event; notes }))
    | Some kp, Knowledge_store.View_facts -> (
        match Knowledge_store.selected_memory_fact_row ~keeper:kp k with
        | None -> None
        | Some (Knowledge_store.Fact_ordinary { revision; fact }) ->
            Some
              (Knowledge_store.Reading_ordinary_fact
                 { keeper = kp; revision; fact })
        | Some (Knowledge_store.Fact_source fact) ->
            Some (Knowledge_store.Reading_source_fact { keeper = kp; fact })
        | Some (Knowledge_store.Fact_source_invalidation invalidation) ->
            Some
              (Knowledge_store.Reading_source_invalidation
                 { keeper = kp; invalidation }))
    | _, Knowledge_store.View_diff
    | None, (Knowledge_store.View_evolution | Knowledge_store.View_facts) -> (
        match Knowledge_store.selected_memory_diff_item_for ~keeper_opt k with
        | Some item ->
            Some
              (Knowledge_store.Reading_diff_item { keeper = keeper_opt; item })
        | None -> None)

let acting_keepers (m : Model.t) : string list =
  let turns =
    match Observed.to_option m.fleet.turns with Some xs -> xs | None -> []
  in
  let keepers =
    match Observed.to_option m.fleet.keepers with Some xs -> xs | None -> []
  in
  if turns = [] && keepers = [] then []
  else
    let acc = ref [] in
    let count = ref 0 in
    let seen_tbl = ref None in
    let add k =
      let k = String.trim k in
      if not (String.equal k "") then
        match !seen_tbl with
        | Some tbl ->
            if not (Hashtbl.mem tbl k) then (
              Hashtbl.add tbl k ();
              acc := k :: !acc)
        | None ->
            if not (List.exists (String.equal k) !acc) then (
              acc := k :: !acc;
              incr count;
              if !count >= 12 then (
                let tbl = Hashtbl.create 32 in
                List.iter (fun x -> Hashtbl.replace tbl x ()) !acc;
                seen_tbl := Some tbl))
    in
    List.iter (fun (t : Wire_fleet.keeper_turn_row) -> add t.keeper_name) turns;
    List.iter
      (fun (k : Wire_fleet.keeper_summary) ->
        match k.health with
        | Wire_fleet.Keeper_working | Wire_fleet.Keeper_recovering
        | Wire_fleet.Keeper_booting ->
            add k.name
        | Wire_fleet.Keeper_healthy
        | Wire_fleet.Keeper_idle
        | Wire_fleet.Keeper_degraded
        | Wire_fleet.Keeper_failing
        | Wire_fleet.Keeper_offline
        | Wire_fleet.Keeper_paused ->
            ())
      keepers;
    List.rev !acc

let code_fuzzy_matches ~query (m : Model.t) : string list =
  let files =
    match Observed.to_option m.infra.code.files_catalog with
    | Some (sc, cat) when Wire_infra.equal_workspace_scope sc m.infra.code.scope
      ->
        cat.files
    | Some _ | None -> []
  in
  let q = String.trim query in
  if String.equal q "" then take_n 20 files
  else
    files
    |> List.filter_map (fun path ->
           match fuzzy_score ~query:q path with
           | Some score -> Some (score, path)
           | None -> None)
    |> List.sort (fun (s1, p1) (s2, p2) ->
           let c = Int.compare s2 s1 in
           if c <> 0 then c else String.compare p1 p2)
    |> List.map snd

type keeper_identity_entry =
  | Identity_oauth of {
      provider : string;
      label : string;
      attached : bool;
      enabled : bool option;
    }
  | Identity_github

let keeper_identity_entries (m : Model.t) ~name : keeper_identity_entry list =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let attached_map :
      (string, Wire_keeper_context.oauth_attached_provider) Hashtbl.t =
    Hashtbl.create 8
  in
  (match Observed.to_option ks.oauth_attached with
  | Some snap ->
      List.iter
        (fun (p : Wire_keeper_context.oauth_attached_provider) ->
          Hashtbl.replace attached_map p.provider p)
        snap.providers
  | None -> ());
  let seen = Hashtbl.create 8 in
  let acc = ref [] in
  (match Observed.to_option m.keeper_context.oauth_providers with
  | Some snap ->
      List.iter
        (fun (p : Wire_keeper_context.oauth_provider_row) ->
          if not (Hashtbl.mem seen p.id) then (
            Hashtbl.add seen p.id ();
            let att = Hashtbl.find_opt attached_map p.id in
            let attached =
              match att with Some a -> a.attached | None -> false
            in
            let enabled = Option.bind att (fun a -> a.enabled) in
            acc :=
              Identity_oauth
                { provider = p.id; label = p.label; attached; enabled }
              :: !acc))
        snap.providers
  | None -> ());
  (match Observed.to_option ks.oauth_attached with
  | Some snap ->
      List.iter
        (fun (a : Wire_keeper_context.oauth_attached_provider) ->
          if not (Hashtbl.mem seen a.provider) then (
            Hashtbl.add seen a.provider ();
            acc :=
              Identity_oauth
                {
                  provider = a.provider;
                  label = a.provider_label;
                  attached = a.attached;
                  enabled = a.enabled;
                }
              :: !acc))
        snap.providers
  | None -> ());
  List.rev (Identity_github :: !acc)

(* What Enter does on the current unfocused view. [dive_selected] runs the
   plan and the footer reads [enter_hint], so the footer only offers Enter
   where the key does something. *)
type enter_plan =
  | Enter_noop
  | Enter_toggle_zoom
  | Enter_jump_keeper of {
      name : string;
      tab : Nav.keeper_tab option;
      trace_section : Keeper_context_store.trace_section option;
    }
  | Enter_jump_knowledge_thread of string
  | Enter_follow_wiki_link of { link : string; target : string }
  | Enter_jump_goal of string
  | Enter_jump_task of string
  | Enter_pin_memory_diff of {
      keeper : string option;
      from_rev : int;
      to_rev : int;
    }
  | Enter_expand_company of string
  | Enter_keeper_action of Cmd.t list
  | Enter_fetch_tool_result of {
      keeper : string;
      execution_id : string;
      params : Keeper_context_store.tool_result_fetch_params;
    }
  | Enter_dispatch of Cmd.t list
  | Enter_open_machine_stream of {
      source : Wire_machine_stream.source;
      instance_id : string;
    }
  | Enter_open_inspector of Nav.inspector
  | Enter_attention of Attention.entry
  | Enter_toggle_unreported_accounts
  | Enter_fetch_memory_diff
  | Enter_open_memory_reading of Knowledge_store.memory_reading_entry
  | Enter_scope_memory of string option
  | Enter_toggle_fact_category of string
  | Enter_code_toggle_dir of {
      scope : Wire_infra.workspace_scope;
      path : string;
    }
  | Enter_code_open_file of {
      scope : Wire_infra.workspace_scope;
      path : string;
    }
  | Enter_code_jump_match of {
      scope : Wire_infra.workspace_scope;
      path : string;
      line : int;
    }

(* Enter on a memory row opens its reading, unless a reading or a memory
   diagram is already open; with nothing selected it does [otherwise]. *)
let memory_reading_plan ?force_diff ~keeper_opt ~otherwise (m : Model.t) =
  if
    Option.is_some m.knowledge.memory_reading
    || Option.is_some (Memory_diagram.active_diagram m)
  then Enter_noop
  else
    match selected_memory_reading ?force_diff ~keeper_opt m.knowledge with
    | Some entry -> Enter_open_memory_reading entry
    | None -> otherwise ()

let keeper_enter_plan ~name ~tab (m : Model.t) : enter_plan =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  match tab with
  | Nav.Keeper_trace -> (
      match ks.trace_section with
      | Keeper_context_store.Trace_context
        when Keeper_context_store.equal_context_subtab ks.subtab
               Keeper_context_store.Ctx_exact_input -> (
          match
            Keeper_context_store.selected_turn_ref ks
          , Keeper_context_store.selected_provider_part ks
          with
          | Some turn_ref, Some part ->
              Enter_keeper_action
                [
                  Cmd.Http_get
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Get_keeper_provider_input_part
                          { keeper = name; turn_ref; index = part.part_index };
                    };
                ]
          | _ -> Enter_noop)
      | Keeper_context_store.Trace_tool_calls -> (
          match Keeper_context_store.selected_tool_call ks with
          | Some { execution_id = Some execution_id; _ } -> (
              match
                Keeper_context_store.next_tool_result_params
                  ~allow_non_retryable:true ~allow_next_page:true
                  ~refetch_when_eof:true ~execution_id ks
              with
              | Some params ->
                  Enter_fetch_tool_result
                    { keeper = name; execution_id; params }
              | None -> Enter_noop)
          | Some { execution_id = None; _ } | None -> Enter_noop)
      | Keeper_context_store.Trace_context
      | Keeper_context_store.Trace_metrics_logs
      | Keeper_context_store.Trace_runtime ->
          Enter_noop)
  | Nav.Keeper_memory
    when Knowledge_store.equal_keeper_memory_subview
           m.knowledge.keeper_memory_subview Knowledge_store.Kmem_facts_tree -> (
      match Knowledge_store.memory_facts_for_keeper ~keeper:name m.knowledge with
      | Some facts -> (
          let cats = keeper_facts_categories facts in
          match
            List.nth_opt cats
              (clamp_index (List.length cats) m.knowledge.facts_selected_index)
          with
          | Some (cat, _) -> Enter_toggle_fact_category cat
          | None -> Enter_noop)
      | None -> Enter_noop)
  | Nav.Keeper_identity -> (
      let entries = keeper_identity_entries m ~name in
      match
        List.nth_opt entries
          (clamp_index (List.length entries) ks.identity_selected_idx)
      with
      | Some (Identity_oauth { provider; enabled; _ }) ->
          let next_enabled = not (Option.value ~default:false enabled) in
          Enter_keeper_action
            [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_oauth_identity_switch
                      { keeper = name; provider; enabled = next_enabled };
                };
            ]
      | Some Identity_github | None -> Enter_noop)
  | Nav.Keeper_chat
  | Nav.Keeper_memory
  | Nav.Keeper_work_sandbox
  | Nav.Keeper_config ->
      Enter_noop

let dispatch_tool_result_fetch ~keeper ~execution_id
    ~(params : Keeper_context_store.tool_result_fetch_params) (m : Model.t) =
  let keeper_context =
    Keeper_context_store.mark_tool_result_inflight ~keeper ~execution_id
      m.keeper_context
  in
  ( { m with keeper_context }
  , [
      Cmd.Http_get
        {
          epoch = m.epoch;
          req =
            Cmd.Get_keeper_tool_result
              {
                keeper;
                execution_id;
                offset = Some params.offset;
                max_bytes = Some params.max_bytes;
                source_id = params.source_id;
              };
        };
    ] )

let keeper_enter_action ~name ~tab (m : Model.t) =
  match keeper_enter_plan ~name ~tab m with
  | Enter_keeper_action cmds -> (m, cmds)
  | Enter_fetch_tool_result { keeper; execution_id; params } ->
      dispatch_tool_result_fetch ~keeper ~execution_id ~params m
  | Enter_toggle_fact_category cat ->
      ( {
          m with
          knowledge = Knowledge_store.toggle_fact_category cat m.knowledge;
        }
      , [] )
  | Enter_noop
  | Enter_toggle_zoom
  | Enter_jump_keeper _
  | Enter_jump_knowledge_thread _
  | Enter_follow_wiki_link _
  | Enter_jump_goal _
  | Enter_jump_task _
  | Enter_pin_memory_diff _
  | Enter_expand_company _
  | Enter_dispatch _
  | Enter_open_machine_stream _
  | Enter_open_inspector _
  | Enter_attention _
  | Enter_toggle_unreported_accounts
  | Enter_fetch_memory_diff
  | Enter_open_memory_reading _
  | Enter_scope_memory _
  | Enter_code_toggle_dir _
  | Enter_code_open_file _
  | Enter_code_jump_match _ ->
      (m, [])

(* The page the selected body link of the shown wiki page goes to, when the
   server resolved that link to an existing page. *)
let wiki_selected_link_target (k : Knowledge_store.t) =
  match Knowledge_store.selected_wiki_slug k with
  | None -> None
  | Some slug -> (
      match
        ( Knowledge_store.selected_wiki_link ~slug k,
          Observed.to_option (Knowledge_store.wiki_page_for ~slug k) )
      with
      | Some link, Some detail ->
          List.find_map
            (fun (raw, target) ->
              if String.equal raw link then Some (link, target) else None)
            (Knowledge_store.wiki_page_links detail)
      | (Some _ | None), _ -> None)

let enter_plan (m : Model.t) : enter_plan =
  (* Never push duplicate or cross-workspace dives when already inside a dive,
     and never hijack Enter behind an open Memory Diagram. *)
  if Option.is_some (Memory_diagram.active_diagram m)
     || Option.is_some (Model.active_machine_view m)
  then Enter_noop
  else
  match Model.active_inspector m with
  | Some _ -> Enter_noop
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> (
          match Model.active_pulse_pane m with
          | Model.Pulse_attention -> (
              match Attention.current_triage_item m.attention with
              | Some entry -> Enter_attention entry
              | None -> Enter_noop)
          | Model.Pulse_companies -> (
              match Fleet_store.selected_company_keeper m.fleet with
              | Some k ->
                  Enter_jump_keeper
                    { name = k.name; tab = None; trace_section = None }
              | None -> Enter_noop)
          | Model.Pulse_goals -> (
              match Work_store.selected_pulse_goal m.work with
              | Some g -> Enter_jump_goal g.id
              | None -> Enter_noop)
          | Model.Pulse_world -> (
              match Knowledge_store.selected_pulse_thread m.knowledge with
              | Some p -> Enter_jump_knowledge_thread p.id
              | None -> Enter_noop))
      | Nav.Keepers -> (
          match m.fleet.selected_collapsed_company with
          | Some company
            when m.nav.pane_index = 0 && not (Model.is_zoomed_active m) ->
              Enter_expand_company company
          | Some _ | None ->
          match Model.selected_keeper_name m with
          | Some name
            when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                 && (Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                       Nav.Keeper_trace
                    || Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                         Nav.Keeper_identity
                    || (Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                          Nav.Keeper_memory
                       && Knowledge_store.equal_keeper_memory_subview
                            m.knowledge.keeper_memory_subview
                            Knowledge_store.Kmem_facts_tree)) ->
              keeper_enter_plan ~name ~tab:m.fleet.keeper_dive_tab m
          | Some name ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then
                if
                  Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
                  && Knowledge_store.equal_keeper_memory_subview
                       m.knowledge.keeper_memory_subview
                       Knowledge_store.Kmem_diff_flow
                then
                  memory_reading_plan ~keeper_opt:(Some name)
                    ~otherwise:(fun () -> Enter_noop)
                    m
                else Enter_noop
              else Enter_toggle_zoom
          | None -> Enter_noop)
      | Nav.Work -> (
          match m.work.active_tab with
          | Nav.Work_pipeline -> (
              if Model.is_work_goal_zoomed m then
                if
                  Option.equal Int.equal (Model.dive_work_json_pane_index m)
                    (Some m.nav.pane_index)
                then Enter_noop
                else
                  match Work_store.selected_goal m.work with
                  | None -> Enter_noop
                  | Some g ->
                      if m.nav.pane_index = 1 then
                        match
                          Work_store.selected_goal_dive_verification
                            ~goal_id:g.id m.work
                        with
                        | Some v ->
                            Enter_open_inspector
                              (Nav.Verification_inspector v.request_id)
                        | None -> Enter_noop
                      else
                        match
                          Work_store.selected_goal_dive_task ~goal_id:g.id
                            m.work
                        with
                        | Some tk -> Enter_jump_task tk.id
                        | None -> Enter_noop
              else
                match m.nav.pane_index with
                | 1 when Model.work_pipeline_has_linked_card m -> (
                    match Work_store.selected_verification m.work with
                    | Some v ->
                        Enter_open_inspector
                          (Nav.Verification_inspector v.request_id)
                    | None -> Enter_noop)
                | _ -> (
                    match Work_store.selected_goal m.work with
                    | Some _ -> Enter_toggle_zoom
                    | None -> Enter_noop))
          | Nav.Work_tasks -> (
              if Model.is_work_task_zoomed m then
                if
                  Option.equal Int.equal (Model.dive_work_json_pane_index m)
                    (Some m.nav.pane_index)
                then Enter_noop
                else
                  match Work_store.selected_task m.work with
                  | None -> Enter_noop
                  | Some tk ->
                      let on_verif_pane =
                        if Model.task_dive_has_two_main_panes m tk.id then
                          m.nav.pane_index = 1
                        else m.nav.pane_index = 0
                      in
                      if on_verif_pane then
                        match
                          Work_store.verification_for_task ~task_id:tk.id m.work
                        with
                        | Some v ->
                            Enter_open_inspector
                              (Nav.Verification_inspector v.request_id)
                        | None -> Enter_noop
                      else Enter_noop
              else
                match Work_store.selected_task m.work with
                | Some _ -> Enter_toggle_zoom
                | None -> Enter_noop)
          | Nav.Work_schedules ->
              if m.nav.zoomed || Option.is_some (Work_store.selected_schedule m.work)
              then Enter_toggle_zoom else Enter_noop
          | Nav.Work_inbox -> (
              if
                Work_store.equal_inbox_subview m.work.inbox_subview
                  Work_store.Inbox_queue
              then
                match
                  Attention.current_filtered_item ~query:m.work.filter_query
                    m.attention
                with
                | Some entry -> Enter_attention entry
                | None -> Enter_noop
              else Enter_noop)
          | Nav.Work_candle_scorecard | Nav.Work_harness -> Enter_noop)
      | Nav.Knowledge -> (
          match m.knowledge.active_tab with
          | Nav.Knowledge_board ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then Enter_noop
              else if
                Option.is_some
                  (Knowledge_store.board_detail_post m.knowledge)
              then Enter_toggle_zoom
              else Enter_noop
          | Nav.Knowledge_wiki ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then begin
                match wiki_selected_link_target m.knowledge with
                | Some (link, target) -> Enter_follow_wiki_link { link; target }
                | None -> Enter_noop
              end
              else if
                Option.is_some (Knowledge_store.selected_wiki_slug m.knowledge)
              then Enter_toggle_zoom
              else Enter_noop
          | Nav.Knowledge_artifacts ->
              if m.nav.pane_index >= 1 || Model.is_zoomed_active m then Enter_noop
              else if
                Option.is_some (Knowledge_store.selected_artifact m.knowledge)
              then Enter_toggle_zoom
              else Enter_noop
          | Nav.Knowledge_memory -> (
              let diff_plan () =
                let rev_bounds =
                  match
                    Observed.to_option
                      (Knowledge_store.current_memory_diff m.knowledge)
                  with
                  | None -> None
                  | Some diff -> (
                      match diff.range.from_rev, diff.range.to_rev with
                      | Some a, Some b when b >= a && b > 0 -> Some (a, b)
                      | Some _, Some _
                      | Some _, None
                      | None, Some _
                      | None, None -> (
                          match diff.body with
                          | Wire_knowledge.Keeper_diff { revisions = first :: rest; _ } ->
                              let last =
                                List.fold_left (fun _ r -> r) first rest
                              in
                              Some (min first.rev last.rev, max first.rev last.rev)
                          | Wire_knowledge.World_diff { revisions = first :: rest; _ } ->
                              let last =
                                List.fold_left (fun _ r -> r) first rest
                              in
                              Some (min first.rev last.rev, max first.rev last.rev)
                          | Wire_knowledge.Keeper_diff { revisions = []; _ }
                          | Wire_knowledge.World_diff { revisions = []; _ } ->
                              None))
                in
                match rev_bounds with
                | Some (from_rev, to_rev) ->
                    Enter_pin_memory_diff
                      {
                        keeper = m.knowledge.memory_diff_keeper;
                        from_rev;
                        to_rev;
                      }
                | None -> Enter_fetch_memory_diff
              in
              if
                not
                  (Knowledge_store.equal_memory_subview
                     m.knowledge.memory_subview Knowledge_store.Mem_diff_flow)
              then Enter_noop
              else if m.nav.pane_index = 1 || Model.is_zoomed_active m then
                memory_reading_plan ~keeper_opt:m.knowledge.memory_diff_keeper
                  ~otherwise:diff_plan m
              else
                match Knowledge_store.selected_memory_left_row m.knowledge with
                | Some (Knowledge_store.Left_writer w) ->
                    Enter_scope_memory (Some w.keeper)
                | Some Knowledge_store.Left_world_scope -> Enter_scope_memory None
                | Some (Knowledge_store.Left_conflict _) | None -> diff_plan ()))
      | Nav.Runtime -> (
          match m.runtime.active_tab with
          | Nav.Runtime_quotas_credits ->
              if
                m.nav.pane_index = 1
                && Runtime_store.is_unreported_toggle_row_selected m.runtime
              then Enter_toggle_unreported_accounts
              else Enter_noop
          | Nav.Runtime_failover_lanes -> (
              match Runtime_store.selected_lane m.runtime with
              | Some _ -> Enter_toggle_zoom
              | None -> Enter_noop)
          | Nav.Runtime_efficiency_spend -> (
              match Runtime_store.selected_keeper_spend_row m.runtime with
              | Some row ->
                  Enter_jump_keeper
                    {
                      name = row.keeper;
                      tab = Some Nav.Keeper_work_sandbox;
                      trace_section = None;
                    }
              | None -> Enter_noop)
          | Nav.Runtime_tools_usage -> (
              match m.runtime.tools_subview with
              | Runtime_store.Tools_catalog_tree -> (
                  match Runtime_store.selected_tool_catalog_entry m.runtime with
                  | Some entry ->
                      Enter_open_inspector (Nav.Tool_inspector entry.name)
                  | None -> Enter_noop)
              | Runtime_store.Tools_keeper_skills
                when Model.detail_pane_focused ~detail_index:1 m -> (
                  match Runtime_store.selected_skill_surface m.runtime with
                  | Some sf ->
                      Enter_open_inspector (Nav.Skill_inspector sf.reference)
                  | None -> Enter_noop)
              | Runtime_store.Tools_prompts_presets -> (
                  match m.runtime.pp_section with
                  | Runtime_store.Sec_presets -> (
                      match Runtime_store.selected_preset_manifest m.runtime with
                      | Some p ->
                          Enter_dispatch
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req = Cmd.Get_preset_show { name = p.name };
                                };
                            ]
                      | None -> Enter_noop)
                  | Runtime_store.Sec_prompts
                  | Runtime_store.Sec_params
                  | Runtime_store.Sec_async_requests ->
                      Enter_noop)
              | Runtime_store.Tools_usage_calls
              | Runtime_store.Tools_keeper_skills
              | Runtime_store.Tools_quality_gate ->
                  Enter_noop)
          | Nav.Runtime_fusion -> (
              match Runtime_store.selected_fusion_run m.runtime with
              | None -> Enter_noop
              | Some run ->
                  if Model.is_zoomed_active m then
                    let post_id_opt =
                      match
                        Runtime_store.fusion_detail_for ~run_id:run.run_id
                          m.runtime
                      with
                      | Some { evidence = Wire_runtime.Evidence_recorded p; _ } ->
                          Some p.post_id
                      | Some
                          {
                            evidence =
                              Wire_runtime.Evidence_pending
                              | Wire_runtime.Evidence_absent;
                            _;
                          }
                      | None -> (
                          match
                            Runtime_store.historical_evidence_for_run
                              ~run_id:run.run_id m.runtime
                          with
                          | Some ev -> Some ev.post_id
                          | None -> None)
                    in
                    match post_id_opt with
                    | Some post_id ->
                        Enter_dispatch
                          [
                            Cmd.Http_get
                              {
                                epoch = m.epoch;
                                req = Cmd.Get_fusion_board_evidence { post_id };
                              };
                          ]
                    | None -> Enter_toggle_zoom
                  else Enter_toggle_zoom)
          | Nav.Runtime_addons_browser when m.runtime.addon_catalog_mode -> (
              match Runtime_store.selected_addon_catalog_entry m.runtime with
              | Some (Wire_runtime.Catalog_folder { path }) ->
                  Enter_dispatch
                    [
                      Cmd.Http_get
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Get_addon_package_catalog
                              { directory = Some path };
                        };
                    ]
              | Some (Wire_runtime.Catalog_package { manifest_path; _ }) ->
                  Enter_dispatch
                    [
                      Cmd.Http_get
                        {
                          epoch = m.epoch;
                          req = Cmd.Get_addon_package_preview { manifest_path };
                        };
                    ]
              | Some (Wire_runtime.Catalog_issue _) | None -> Enter_noop)
          | Nav.Runtime_addons_browser
            when Model.pane_focused m 0
                 && Rbac.is_allowed m.auth_session Rbac.Machine_play ->
              (match Runtime_store.selected_live_machine m.runtime with
              | Some (source, instance_id) -> Enter_open_machine_stream { source; instance_id }
              | None -> Enter_noop)
          | Nav.Runtime_connectors | Nav.Runtime_addons_browser -> Enter_noop)
      | Nav.Infra -> (
          match m.infra.active_tab with
          | Nav.Infra_sandboxes -> (
              match Infra_store.selected_sandbox_keeper m.infra with
              | Some _ -> Enter_toggle_zoom
              | None -> Enter_noop)
          | Nav.Infra_code ->
              let scope = m.infra.code.scope in
              let review_jump ~scroll =
                match m.infra.code.active_file_path with
                | None -> Enter_noop
                | Some path ->
                    let left_ratio =
                      Model.effective_split_ratio_for_width
                        ~total_w:(Model.inner_body_width m) ~base:0.32 m
                    in
                    let diff_cols =
                      Code_review_layout.effective_diff_pane_width
                        ~zoomed:(Model.is_zoomed_active m)
                        ~viewport_rows:m.viewport.rows
                        ~sidebar_width:(Model.effective_sidebar_width m)
                        ~left_ratio
                        ~viewport_cols:m.viewport.cols
                        ~sidebar_docked:(Model.sidebar_docked m) ()
                    in
                    let rows =
                      Infra_store.review_diff_rows ~cols:diff_cols m.infra
                    in
                    Enter_code_jump_match
                      {
                        scope;
                        path;
                        line =
                          Option.value ~default:1
                            (Code_review_layout.jump_line ~scroll rows);
                      }
              in
              if Infra_store.code_review_active m.infra then
                (* The list opens the change at its first hunk; the diff
                   opens the line at the top of the view. *)
                review_jump
                  ~scroll:
                    (if m.nav.pane_index = 0
                        && not (Model.is_zoomed_active m)
                     then 0
                     else m.infra.code.git_scroll_offset)
              else if
                m.nav.pane_index = 0
                && not (Model.is_zoomed_active m)
              then
                match Infra_store.selected_code_tree_node m.infra with
                | None -> Enter_noop
                | Some node when node.has_children ->
                    Enter_code_toggle_dir { scope; path = node.path }
                | Some node -> Enter_code_open_file { scope; path = node.path }
              else (
                match m.infra.code.right_mode with
                | Infra_store.Code_search_results -> (
                    match Observed.to_option m.infra.code.search_result with
                    | Some (sc, res)
                      when Wire_infra.equal_workspace_scope sc scope -> (
                        match
                          List.nth_opt res.matches
                            m.infra.code.search_selected_index
                        with
                        | Some mt ->
                            Enter_code_jump_match
                              { scope; path = mt.path; line = max 1 mt.line }
                        | None -> Enter_noop)
                    | Some _ | None -> Enter_noop)
                | Infra_store.Code_file
                | Infra_store.Code_git_status
                | Infra_store.Code_git_branches
                | Infra_store.Code_git_worktrees
                | Infra_store.Code_git_blame
                | Infra_store.Code_git_log
                | Infra_store.Code_review ->
                    Enter_noop)
          | Nav.Infra_activity_logs ->
              if m.infra.acting_rail_open && m.nav.pane_index = 2 then
                let acting = acting_keepers m in
                match
                  List.nth_opt acting
                    (clamp_index (List.length acting)
                       m.infra.acting_selected_index)
                with
                | Some k ->
                    Enter_jump_keeper
                      {
                        name = k;
                        tab = Some Nav.Keeper_trace;
                        trace_section = Some Keeper_context_store.Trace_runtime;
                      }
                | None -> Enter_noop
              else (
                match Infra_store.selected_timeline_entry m.infra with
                | Some (Infra_store.Entry_log _) -> Enter_toggle_zoom
                | Some (Infra_store.Entry_event { keeper = Some k; _ }) ->
                    Enter_jump_keeper
                      {
                        name = k;
                        tab = Some Nav.Keeper_trace;
                        trace_section = Some Keeper_context_store.Trace_runtime;
                      }
                | Some (Infra_store.Entry_event { keeper = None; _ }) | None ->
                    Enter_noop)
          | Nav.Infra_repos_changes -> Enter_noop))

let reset_knowledge_zoom_transient (k : Knowledge_store.t) =
  k |> Knowledge_store.reset_thread_view |> Knowledge_store.clear_armed_vote
  |> Knowledge_store.clear_pending_wiki_edit
  |> Knowledge_store.set_artifact_search ""

let unzoom_view (m : Model.t) : Model.t =
  let knowledge =
    if Nav.equal_workspace m.nav.workspace Nav.Knowledge then
      reset_knowledge_zoom_transient m.knowledge
    else Knowledge_store.clear_armed_vote m.knowledge
  in
  let m0 =
    {
      m with
      knowledge;
      nav =
        {
          m.nav with
          zoomed = false;
          pre_zoom_pane_index = None;
          json_scroll_offset = 0;
        };
      infra = { m.infra with show_raw_json = false };
    }
  in
  let max_pane = max 0 (Model.focusable_pane_count m0 - 1) in
  let restored =
    match m.nav.pre_zoom_pane_index with
    | Some p -> max 0 (min max_pane p)
    | None -> max 0 (min max_pane m0.nav.pane_index)
  in
  { m0 with nav = { m0.nav with pane_index = restored } }

let toggle_zoom_view (m : Model.t) : Model.t * bool * Cmd.t list =
  let missing_schedule =
    Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_schedules
    && Option.is_none (Work_store.selected_schedule m.work)
  in
  if missing_schedule || not (Model.can_zoom_current_view m) then
    if m.nav.zoomed then (unzoom_view m, false, [])
    else (m, false, [])
  else if m.nav.zoomed then (unzoom_view m, false, [])
  else
    let z_pane =
      if
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Model.keeper_preview_has_inner_split m
        && m.nav.pane_index >= 2
      then 1
      else 0
    in
    let drafts =
      if Nav.equal_workspace m.nav.workspace Nav.Keepers then
        match Model.selected_keeper_name m with
        | Some name -> Drafts.set_active_keeper name m.drafts
        | None -> m.drafts
      else m.drafts
    in
    let work =
      if Nav.equal_workspace m.nav.workspace Nav.Work then
        match m.work.active_tab with
        | Nav.Work_pipeline -> Work_store.reset_goal_dive_state m.work
        | Nav.Work_tasks -> Work_store.reset_task_dive_scroll m.work
        | Nav.Work_schedules ->
            (match Work_store.selected_schedule m.work with
            | None -> m.work
            | Some row ->
                let read query =
                  Cmd.read_of_get ~epoch:m.epoch ~now:m.freshness.last_mono
                    (Cmd.Get_schedule_history query)
                in
                Work_store.start_schedule_history ~read row m.work)
        | Nav.Work_inbox
        | Nav.Work_candle_scorecard
        | Nav.Work_harness ->
            m.work
      else m.work
    in
    let next =
      {
        m with
        drafts;
        work;
        knowledge = Knowledge_store.clear_armed_vote m.knowledge;
        nav =
          {
            m.nav with
            zoomed = true;
            pre_zoom_pane_index = Some m.nav.pane_index;
            pane_index = z_pane;
            json_scroll_offset = 0;
          };
      }
    in
    (next, true, View_fetches.fetches_for_current_view next)

let follow_wiki_link ~link ~target (m : Model.t) =
  match Knowledge_store.selected_wiki_slug m.knowledge with
  | None -> (m, [])
  | Some from ->
      let knowledge = Knowledge_store.follow_wiki_link ~from ~link ~target m.knowledge in
      let next = { m with knowledge } in
      (next, View_fetches.fetches_for_current_view next)

let dive_selected (m : Model.t) =
  match enter_plan m with
  | Enter_noop -> (m, [])
  | Enter_toggle_zoom ->
      let next, _, cmds = toggle_zoom_view m in
      (next, cmds)
  | Enter_jump_keeper { name; tab; trace_section } ->
      jump_to_keeper ?tab ?trace_section m name
  | Enter_jump_knowledge_thread post_id ->
      jump_to_knowledge_thread ~return_from:m m post_id
  | Enter_follow_wiki_link { link; target } -> follow_wiki_link ~link ~target m
  | Enter_jump_goal goal_id ->
      jump_to_goal ~zoomed:true ~return_from:m m goal_id
  | Enter_jump_task task_id ->
      jump_to_task ~zoomed:true ~return_from:m m task_id
  | Enter_pin_memory_diff { keeper; from_rev; to_rev } ->
      let knowledge =
        Knowledge_store.pin_memory_diff_revs ~keeper ~from_rev ~to_rev
          m.knowledge
      in
      let m_pinned = { m with knowledge } in
      let next =
        if (not m_pinned.nav.zoomed) && Model.can_zoom_current_view m_pinned
        then
          {
            m_pinned with
            nav =
              {
                m_pinned.nav with
                zoomed = true;
                pre_zoom_pane_index = Some m_pinned.nav.pane_index;
                pane_index = 0;
              };
          }
        else m_pinned
      in
      (next, View_fetches.fetches_for_current_view next)
  | Enter_expand_company company ->
      ( {
          m with
          fleet = Fleet_store.toggle_company_collapsed company m.fleet;
        }
      , [] )
  | Enter_keeper_action cmds | Enter_dispatch cmds -> (m, cmds)
  | Enter_fetch_tool_result { keeper; execution_id; params } ->
      dispatch_tool_result_fetch ~keeper ~execution_id ~params m
  | Enter_open_machine_stream { source; instance_id } ->
      ({ m with runtime = Runtime_store.open_machine_view ~instance_id source m.runtime }, [])
  | Enter_open_inspector insp -> open_inspector m insp
  | Enter_attention entry -> dive_attention_entry m entry
  | Enter_toggle_unreported_accounts ->
      ( { m with runtime = Runtime_store.toggle_unreported_accounts m.runtime }
      , [] )
  | Enter_fetch_memory_diff ->
      ( m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_memory_diff
                  {
                    keeper = m.knowledge.memory_diff_keeper;
                    window = m.knowledge.memory_diff_window;
                  };
            };
        ] )
  | Enter_open_memory_reading entry ->
      ( {
          m with
          knowledge = Knowledge_store.open_memory_reading entry m.knowledge;
        }
      , [] )
  | Enter_scope_memory keeper ->
      let knowledge =
        Knowledge_store.set_memory_diff_keeper keeper m.knowledge
      in
      let next = { m with nav = { m.nav with pane_index = 1 }; knowledge } in
      (next, View_fetches.fetches_for_current_view next)
  | Enter_toggle_fact_category cat ->
      ( {
          m with
          knowledge = Knowledge_store.toggle_fact_category cat m.knowledge;
        }
      , [] )
  | Enter_code_toggle_dir { scope; path } ->
      let was_expanded =
        Infra_store.String_set.mem path m.infra.code.expanded_dirs
      in
      let infra = Infra_store.toggle_code_dir path m.infra in
      let needs_children =
        (not was_expanded)
        && not (Infra_store.String_map.mem path infra.code.children_by_dir)
      in
      let cmds =
        if needs_children then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req = Cmd.Get_workspace_children { scope; dir = path };
              };
          ]
        else []
      in
      ({ m with infra }, cmds)
  | Enter_code_open_file { scope; path } ->
      let infra =
        m.infra
        |> Infra_store.set_code_active_file (Some path)
        |> Infra_store.set_code_right_mode Infra_store.Code_file
      in
      let nav = { m.nav with pane_index = 1 } in
      ( { m with nav; infra }
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_workspace_file { scope; path } };
        ] )
  | Enter_code_jump_match { scope; path; line } ->
      let code =
        {
          m.infra.code with
          active_file_path = Some path;
          right_mode = Infra_store.Code_file;
          file_scroll_offset = max 0 (line - 1);
          pending_jump_line = Some (path, line);
        }
      in
      ( { m with infra = { m.infra with code } }
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_workspace_file { scope; path } };
        ] )

type enter_hint =
  | Enter_hint_hidden
  | Enter_hint_machine_stream
  | Enter_hint_dive
  | Enter_hint_memory_reading
  | Enter_hint_edit_field
  | Enter_hint_confirm_field

(* Keeper config takes Enter before the keymap does
   (Update_input.dispatch_keeper_config_key, behind the same condition): Enter
   starts editing the selected field, or confirms the edit in progress. *)
let enter_hint (m : Model.t) =
  if Model.sidebar_has_focus m then
    Enter_hint_dive
  else if Model.is_keeper_config_active m && not (Drafts.is_focused m.drafts) then
    if Config_store.is_editing_field m.config then Enter_hint_confirm_field
    else Enter_hint_edit_field
  else if
    Option.is_none (Memory_diagram.active_diagram m)
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Pulse
  then
    (* Fast existence checks for Pulse panes avoid full company grouping /
       thread sorting / goal sorting just to decide whether Enter dives. *)
    let has_target =
      match Model.active_pulse_pane m with
      | Model.Pulse_attention ->
          Option.is_some (Attention.current_triage_item m.attention)
      | Model.Pulse_companies ->
          if String.equal (String.trim m.fleet.filter_query) "" then
            match Observed.to_option m.fleet.keepers with
            | Some (_ :: _) -> true
            | Some [] | None -> false
          else Fleet_store.filtered_keepers m.fleet <> []
      | Model.Pulse_goals ->
          List.exists
            (fun (g : Wire_work.goal) ->
              match g.phase with
              | Wire_work.Awaiting_confirmation
              | Wire_work.Verifying
              | Wire_work.Executing ->
                  true
              | Wire_work.Completed
              | Wire_work.Dropped
              | Wire_work.Paused _
              | Wire_work.Blocked _ ->
                  false)
            (Work_store.goals m.work)
      | Model.Pulse_world -> (
          match Observed.to_option m.knowledge.board with
          | None -> false
          | Some feed ->
              List.exists
                (fun (p : Wire_knowledge.board_post) -> p.is_signal)
                feed.posts)
    in
    if has_target then Enter_hint_dive else Enter_hint_hidden
  else if
    Option.is_none (Memory_diagram.active_diagram m)
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
    && m.nav.pane_index = 0
    && (not (Model.is_zoomed_active m))
    && Option.is_none m.knowledge.active_thread_target
  then
    (* Avoid building succession-chain groups in [board_detail_post] just to
       decide whether Enter can zoom a board post. *)
    let has_post =
      match Observed.to_option m.knowledge.board with
      | None -> false
      | Some feed ->
          let k = m.knowledge in
          let q = String.trim k.filter_query in
          if
            (not k.board_signal_only)
            && Option.is_none k.board_hearth
            && String.equal q ""
          then feed.posts <> []
          else
            List.exists
              (fun (p : Wire_knowledge.board_post) ->
                (not k.board_signal_only || p.is_signal)
                && (match k.board_hearth with
                    | None -> true
                    | Some h ->
                        Option.equal String.equal
                          (Option.map String.lowercase_ascii p.hearth)
                          (Some (String.lowercase_ascii h)))
                && (String.equal q ""
                    || contains_ci ~needle:q p.title
                    || contains_ci ~needle:q p.author
                    || contains_ci ~needle:q p.body))
              feed.posts
    in
    if has_post then Enter_hint_dive else Enter_hint_hidden
  else
    match enter_plan m with
    | Enter_noop -> Enter_hint_hidden
    | Enter_open_machine_stream _ -> Enter_hint_machine_stream
    | Enter_open_memory_reading _ -> Enter_hint_memory_reading
    | Enter_toggle_zoom
    | Enter_jump_keeper _
    | Enter_jump_knowledge_thread _
    | Enter_follow_wiki_link _
    | Enter_jump_goal _
    | Enter_jump_task _
    | Enter_pin_memory_diff _
    | Enter_expand_company _
    | Enter_keeper_action _ | Enter_fetch_tool_result _ | Enter_dispatch _
    | Enter_open_inspector _ | Enter_attention _ | Enter_toggle_unreported_accounts
    | Enter_fetch_memory_diff
    | Enter_scope_memory _ | Enter_toggle_fact_category _
    | Enter_code_toggle_dir _ | Enter_code_open_file _
    | Enter_code_jump_match _ ->
        Enter_hint_dive

let check_verification_verdict_precondition (m : Model.t)
    (v : Wire_work.verification_request) : (unit, Say.t) result =
  let ( let* ) = Result.bind in
  let* () =
    match Rbac.decide m.auth_session Rbac.Single_user_token_admin_only with
    | Rbac.Allowed -> Ok ()
    | Rbac.Denied reason -> Error (Rbac.deny_reason_say reason)
  in
  let* () = Work_store.verification_read_allows_verdict m.work in
  let* v =
    List.find_opt
      (fun (current : Wire_work.verification_request) ->
        String.equal current.request_id v.request_id
        && String.equal current.task_id v.task_id)
      (Work_store.verifications_list m.work)
    |> Option.to_result
         ~none:(Say.make ~ko:"현재 검증 목록에 요청이 없습니다"
                  ~en:"Verification request is absent from the current list")
  in
  let review_check =
    match v.review_observation with
    | None -> Ok ()
    | Some obs -> (
        match obs.state with
        | Wire_work.Review_approved ->
            Error
              (Say.make ~ko:"이미 승인된 검증 요청입니다"
                 ~en:"Verification request is already approved")
        | Wire_work.Review_rejected ->
            Error
              (Say.make ~ko:"이미 반려된 검증 요청입니다"
                 ~en:"Verification request is already rejected")
        | Wire_work.Review_superseded ->
            Error
              (Say.make ~ko:"최신 제출로 대체(superseded)된 검증 요청입니다"
                 ~en:"Verification request was superseded by a newer submission")
        | Wire_work.Review_failed
        | Wire_work.Review_cancelled
        | Wire_work.Review_unobserved
        | Wire_work.Review_running
        | Wire_work.Review_unavailable
        | Wire_work.Review_not_reviewed
        | Wire_work.Review_execution_pending
        | Wire_work.Review_execution_repair_required
        | Wire_work.Review_commit_failed ->
            Ok ())
  in
  review_check

(* The Schedule form's operator text. A delay is a whole count and one unit,
   [90s], [10m], [2h] or [1d]; anything else is refused rather than read as
   a guess. *)
let seconds_per_delay_unit = function
  | 's' -> Some 1
  | 'm' -> Some 60
  | 'h' -> Some 3600
  | 'd' -> Some 86400
  | _ -> None

let parse_schedule_delay raw =
  let text = String.lowercase_ascii (String.trim raw) in
  let len = String.length text in
  let refused =
    Error
      (Printf.sprintf "\"%s\" is not a delay such as 90s, 10m, 2h or 1d" raw)
  in
  if len < 2 then refused
  else
    let digits = String.sub text 0 (len - 1) in
    let count =
      if String.for_all (fun c -> c >= '0' && c <= '9') digits then
        int_of_string_opt digits
      else None
    in
    match (count, seconds_per_delay_unit text.[len - 1]) with
    | Some n, Some unit_sec when n >= 1 && n <= max_int / unit_sec ->
        Ok (n * unit_sec)
    | Some _, Some _ | Some _, None | None, Some _ | None, None -> refused

let parse_schedule_repeat raw =
  let words =
    String.split_on_char ' ' (String.lowercase_ascii (String.trim raw))
    |> List.filter (fun w -> not (String.equal w ""))
  in
  match words with
  | [ "once" ] -> Ok Wire_work.Repeat_once
  | [ "every"; delay ] ->
      Result.map
        (fun interval_sec -> Wire_work.Repeat_every { interval_sec })
        (parse_schedule_delay delay)
  | _ ->
      Error
        (Printf.sprintf "\"%s\" is not a repeat such as once or every 1h"
           raw)

(* A blank kind is a channel, the only target a connector without servers has. *)
let parse_bind_target ~id raw =
  match String.lowercase_ascii (String.trim raw) with
  | "" | "channel" -> Ok (Wire_runtime.Channel_target id)
  | "server" -> Ok (Wire_runtime.Server_target id)
  | _ ->
      Error
        (Say.make
           ~ko:(Printf.sprintf "대상 종류 \"%s\" 를 읽을 수 없습니다. channel 또는 server" raw)
           ~en:(Printf.sprintf "\"%s\" is not a target kind: use channel or server" raw))

let parse_bind_unmentioned raw =
  match String.lowercase_ascii (String.trim raw) with
  | "" -> Ok None
  | "wake" -> Ok (Some Wire_runtime.Unmentioned_wake)
  | "passive" -> Ok (Some Wire_runtime.Unmentioned_passive)
  | "ignore" -> Ok (Some Wire_runtime.Unmentioned_ignore)
  | _ ->
      Error
        (Say.make
           ~ko:(Printf.sprintf "안 부른 글 설정 \"%s\" 를 읽을 수 없습니다. passive, wake 또는 ignore" raw)
           ~en:(Printf.sprintf "\"%s\" is not an unmentioned setting: use passive, wake or ignore" raw))

let post_keeper_operator_note ~keeper ~text ~modal_submission_id (m : Model.t) =
  let keeper_context = Keeper_context_store.start_operator_note_write ~keeper m.keeper_context in
  ( { m with keeper_context },
    [Cmd.Http_post { epoch = m.epoch;
                     req = Cmd.Post_keeper_operator_note { keeper; text; modal_submission_id } }] )

let submit_inline_modal ~now (m : Model.t) =
  match m.inline_modal with
  | None -> (m, [])
  | Some modal when modal.submitting || Option.is_some modal.note_prefill_id -> (m, [])
  | Some modal -> (
      match Rbac_policy.decide_inline_action m.auth_session modal.kind with
      | Rbac.Denied reason ->
          let nav = { m.nav with overlay = None; return_overlay = None } in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Rbac.deny_reason_say reason) { m with nav; inline_modal = None }
          , [] )
      | Rbac.Allowed ->
      let missing_required =
        List.find_opt
          (fun (f : Model.modal_form_field) ->
            f.required && String.equal (String.trim f.value) "")
          modal.fields
      in
      match missing_required with
      | Some fld ->
          let err =
            Printf.sprintf "%s is required" (Say.resolve m.lang fld.label)
          in
          ({ m with inline_modal = Some { modal with error = Some err } }, [])
      | None -> (
          let mark_submitting (m_in : Model.t) =
            {
              m_in with
              inline_modal = Some { modal with submitting = true; error = None };
            }
          in
          (* Mutations whose replies route through Reply_work_mutation,
             Reply_wiki_put, Reply_memory_act, or Reply_fusion_launch emit
             toasts in Update_http without clearing inline_modal, so close the
             modal immediately with an honest in-flight toast to prevent hang. *)
          let close_with_inflight_toast ~msg (m_in : Model.t) =
            let nav =
              {
                m_in.nav with
                overlay = m_in.nav.return_overlay;
                return_overlay = None;
                filter_focused = false;
              }
            in
            { m_in with nav; inline_modal = None }
            |> Model.with_toast ~now ~level:Model.Toast_info msg
          in
          let skill_write_reference reference =
            match Runtime_store.skill_mutation_target ~reference m.runtime with
            | Some (Runtime_store.Loaded_skill { access = Wire_runtime.Skill_read_write; reference_json; _ }
                   | Catalog_skill reference_json) -> Some reference_json
            | Some (Loaded_skill { access = Skill_read_only; _ }) | None -> None
          in
          let set_modal_error err =
            ({ m with inline_modal = Some { modal with error = Some err } }, [])
          in
          match modal.kind with
          | Nav.Btw_query ->
              let prompt = Model.modal_field_value ~key:"prompt" modal in
              start_btw_query ~now ~prompt m
          | Nav.Gate_reject id ->
              let reason = Model.modal_field_value ~key:"reason" modal in
              let attention =
                Attention.mark_in_flight ~id:("gate:" ^ id) m.attention
                |> Attention.advance_past_in_flight
                     ~query:
                       (active_attention_query
                          { m with nav = { m.nav with overlay = None } })
              in
              ( close_with_inflight_toast
                  ~msg:
                    (Say.make
                       ~ko:("게이트 거절 전송 중: " ^ id)
                       ~en:("Submitting gate rejection: " ^ id))
                  { m with attention }
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_gate_resolution
                          { id; approved = false; reason = Some reason };
                    };
                ] )
          | Nav.Verification_reject verification_id -> (
              let reason = Model.modal_field_value ~key:"reason" modal in
              let notes_raw = Model.modal_field_value ~key:"notes" modal in
              let notes =
                if String.equal notes_raw "" then None else Some notes_raw
              in
              match
                List.find_opt
                  (fun (v : Wire_work.verification_request) ->
                    String.equal v.request_id verification_id)
                  (Work_store.verifications_list m.work)
              with
              | None ->
                  set_modal_error
                    (Printf.sprintf "Verification request %s not found"
                       verification_id)
              | Some v -> (
                  match check_verification_verdict_precondition m v with
                  | Error reason -> set_modal_error (Say.resolve m.lang reason)
                  | Ok () ->
                      ( close_with_inflight_toast
                          ~msg:
                            (Say.make
                               ~ko:("검증 거절 전송 중: " ^ v.task_title)
                               ~en:("Submitting verification rejection: " ^ v.task_title))
                          m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_verification_verdict
                                  {
                                    task_id = v.task_id;
                                    verification_id;
                                    verdict = Wire_work.Verdict_reject { reason };
                                    notes;
                                  };
                            };
                        ] )))
          | Nav.Harness_overrule notes_hash -> (
              let verdict_raw =
                String.lowercase_ascii
                  (Model.modal_field_value ~key:"verdict" modal)
              in
              let reason = Model.modal_field_value ~key:"reason" modal in
              if not (Wire_work.is_valid_notes_hash notes_hash) then
                set_modal_error
                  "notes_hash must be 64 lowercase hex characters"
              else
                match verdict_raw with
                | "approve" | "reject" ->
                    let verdict =
                      if String.equal verdict_raw "reject" then `Reject
                      else `Approve
                    in
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_harness_overrule
                                { notes_hash; verdict; reason };
                          };
                      ] )
                | _ ->
                    set_modal_error "Verdict must be 'approve' or 'reject'")
          | Nav.Task_cancel task_id -> (
              let reason_raw = Model.modal_field_value ~key:"reason" modal in
              let reason =
                if String.equal reason_raw "" then None else Some reason_raw
              in
              match expected_workspace_of m with
              | None ->
                  set_modal_error
                    "Server workspace identity must be loaded before \
                     cancelling a task"
              | Some expected_workspace ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_task_cancel
                              { task_id; reason; expected_workspace };
                        };
                    ] ))
          | Nav.Goal_drop goal_id -> (
              let note = Model.modal_field_value ~key:"note" modal in
              match expected_workspace_of m with
              | None ->
                  set_modal_error
                    "Server workspace identity must be loaded before \
                     dropping a goal"
              | Some expected_workspace ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_goal_transition
                              {
                                goal_id;
                                action = Wire_work.Drop;
                                note = Some note;
                                expected_workspace;
                              };
                        };
                    ] ))
          | Nav.Schedule_form -> (
              let keeper_name = Model.modal_field_value ~key:"keeper" modal in
              let message = Model.modal_field_value ~key:"prompt" modal in
              match
                ( parse_schedule_repeat
                    (Model.modal_field_value ~key:"recurrence" modal),
                  parse_schedule_delay
                    (Model.modal_field_value ~key:"first_run_in" modal) )
              with
              | Error err, (Ok _ | Error _) | Ok _, Error err ->
                  set_modal_error err
              | Ok repeat, Ok first_due_in_sec ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_schedule_create
                              { keeper_name; message; first_due_in_sec; repeat };
                        };
                    ] ))
          | Nav.Connector_form -> (
              let connector = Model.modal_field_value ~key:"connector" modal in
              let target_id =
                let cid = Model.modal_field_value ~key:"channel_id" modal in
                if String.equal cid "" then
                  Model.modal_field_value ~key:"channel" modal
                else cid
              in
              let keeper_name =
                let kn = Model.modal_field_value ~key:"keeper_name" modal in
                if String.equal kn "" then
                  Model.modal_field_value ~key:"keeper" modal
                else kn
              in
              match
                ( parse_bind_target ~id:target_id
                    (Model.modal_field_value ~key:"kind" modal),
                  parse_bind_unmentioned
                    (Model.modal_field_value ~key:"unmentioned" modal) )
              with
              | Error err, (Ok _ | Error _) | Ok _, Error err ->
                  set_modal_error (Say.resolve m.lang err)
              | Ok target, Ok requested_unmentioned ->
                  let requested_trigger =
                    match
                      String.trim (Model.modal_field_value ~key:"trigger" modal)
                    with
                    | "" -> None
                    | trigger -> Some trigger
                  in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_connector_bind
                              {
                                connector;
                                target;
                                keeper_name;
                                stance =
                                  {
                                    Wire_runtime.requested_trigger;
                                    requested_unmentioned;
                                  };
                              };
                        };
                    ] ))
          | Nav.Board_comment { post_id; parent_id } ->
              let content = Model.modal_field_value ~key:"content" modal in
              ( mark_submitting m
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_board_comment { post_id; content; parent_id };
                    };
                ] )
          | Nav.Repo_add_form ->
              let url = Model.modal_field_value ~key:"url" modal in
              let branch_raw = Model.modal_field_value ~key:"branch" modal in
              let branch =
                if String.equal branch_raw "" then None else Some branch_raw
              in
              ( mark_submitting m
              , [
                  Cmd.Http_post
                    { epoch = m.epoch; req = Cmd.Post_repo_add { url; branch } };
                ] )
          | Nav.Board_new_post ->
              if m.drafts.board_uploading_count > 0 then
                let notice =
                  Say.make
                    ~ko:"첨부 파일 업로드가 완료될 때까지 기다려주세요…"
                    ~en:"Waiting for attachment upload to finish..."
                in
                let m_blocked =
                  {
                    m with
                    inline_modal =
                      Some
                        { modal with error = Some (Say.resolve m.lang notice) };
                  }
                  |> Model.with_toast ~now ~level:Model.Toast_warning notice
                in
                (m_blocked, [])
              else
                let title = Model.modal_field_value ~key:"title" modal in
                let body = Model.modal_field_value ~key:"body" modal in
                let hearth_raw = Model.modal_field_value ~key:"hearth" modal in
                let hearth =
                  if String.equal hearth_raw "" then None else Some hearth_raw
                in
                let attachment_ids =
                  List.map
                    (fun (a : Wire_attachment.t) -> a.attachment_id)
                    m.drafts.board_attachments
                in
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_board_create
                            { title; body; hearth; attachment_ids };
                      };
                  ] )
          | Nav.Board_goal_proposal -> (
              let title = Model.modal_field_value ~key:"proposal_title" modal in
              let measure =
                Model.modal_field_value ~key:"proposal_measure" modal
              in
              let proc =
                Model.modal_field_value ~key:"proposal_procedure" modal
              in
              let prio_raw =
                Model.modal_field_value ~key:"proposal_priority" modal
              in
              let prio_res =
                if String.equal prio_raw "" then Ok 2
                else
                  match int_of_string_opt prio_raw with
                  | Some p when p >= 1 && p <= 5 -> Ok p
                  | Some _ | None ->
                      Error "Priority must be an integer between 1 and 5"
              in
              match prio_res with
              | Error err -> set_modal_error err
              | Ok prio ->
                  let body =
                    if String.equal proc "" then
                      Printf.sprintf "Priority: P%d\nMeasure: %s" prio measure
                    else
                      Printf.sprintf
                        "Priority: P%d\nMeasure: %s\nProcedure: %s" prio measure
                        proc
                  in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_board_create
                              {
                                title = "[Goal Proposal] " ^ title;
                                body;
                                hearth = Some "goals";
                                attachment_ids = [];
                              };
                        };
                    ] ))
          | Nav.Goal_confirmation_proof -> (
              let goal_id =
                Model.modal_field_value ~key:"confirm_goal_id" modal
              in
              let criterion_revision =
                Model.modal_field_value ~key:"confirm_criterion_revision" modal
              in
              let request_id =
                Model.modal_field_value ~key:"confirm_request_id" modal
              in
              let verification_run_id =
                Model.modal_field_value ~key:"confirm_verification_run_id" modal
              in
              let expected_operator_id =
                Model.modal_field_value ~key:"confirm_operator_id" modal
              in
              match
                expected_workspace_of m, m.server_identity.observer_instance_id
              with
              | Some expected_workspace, Some inst_id
                when not (String.equal (String.trim inst_id) "") ->
                  let req : Wire_work.goal_confirmation_request =
                    {
                      goal_id;
                      criterion_revision;
                      request_id;
                      verification_run_id;
                      expected_workspace;
                      expected_operator_id;
                      expected_runtime_instance_id = String.trim inst_id;
                    }
                  in
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("목표 완료 확정 전송 중: " ^ goal_id)
                           ~en:("Submitting goal confirmation: " ^ goal_id))
                      m
                  , [
                      Cmd.Http_post
                        { epoch = m.epoch; req = Cmd.Post_goal_confirmation req };
                    ] )
              | _ ->
                  set_modal_error
                    "Server workspace and runtime instance identity must be \
                     loaded before confirming a goal")
          | Nav.Memory_act_form -> (
              let keeper =
                Model.modal_field_value ~key:"memory_keeper" modal
              in
              let act_raw =
                String.lowercase_ascii
                  (Model.modal_field_value ~key:"memory_act" modal)
              in
              let arg = Model.modal_field_value ~key:"memory_arg" modal in
              let parsed_act =
                match act_raw with
                | "resume" -> Ok Wire_knowledge.Act_resume
                | "adopt" ->
                    if String.equal arg "" then
                      Error "Observed value is required for adopt"
                    else Ok (Wire_knowledge.Act_adopt { observed = arg })
                | "restart_reading" ->
                    if String.equal arg "" then
                      Error "Observed value is required for restart_reading"
                    else
                      Ok
                        (Wire_knowledge.Act_restart_reading { observed = arg })
                | "skip_item" -> (
                    match String.rindex_opt arg ':' with
                    | None ->
                        Error "skip_item requires <turn_log>:<line> argument"
                    | Some idx -> (
                        let turn_log = String.trim (String.sub arg 0 idx) in
                        let line_s =
                          String.trim
                            (String.sub arg (idx + 1)
                               (String.length arg - idx - 1))
                        in
                        match int_of_string_opt line_s with
                        | Some line
                          when line >= 1 && not (String.equal turn_log "") ->
                            Ok (Wire_knowledge.Act_skip_item { turn_log; line })
                        | Some _ | None ->
                            Error
                              "skip_item requires <turn_log>:<positive_line>"))
                | "skip_line" -> (
                    match int_of_string_opt arg with
                    | Some offset when offset >= 0 ->
                        Ok (Wire_knowledge.Act_skip_line { offset })
                    | Some _ | None ->
                        Error "skip_line requires a non-negative byte offset")
                | _ ->
                    Error
                      "Unsupported act (use: resume | adopt | restart_reading \
                       | skip_item | skip_line)"
              in
              match parsed_act with
              | Error err -> set_modal_error err
              | Ok act ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("사서 기억 복구 전송 중: " ^ keeper)
                           ~en:("Submitting memory recovery act: " ^ keeper))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req = Cmd.Post_memory_act { keeper; act };
                        };
                    ] ))
          | Nav.Wiki_edit_form ->
              let slug = Model.modal_field_value ~key:"wiki_slug" modal in
              let title = Model.modal_field_value ~key:"wiki_title" modal in
              let summary = Model.modal_field_value ~key:"wiki_summary" modal in
              let body = Model.modal_field_value ~key:"wiki_body" modal in
              let note_raw = Model.modal_field_value ~key:"wiki_note" modal in
              let note =
                if String.equal note_raw "" then "TUI inline edit" else note_raw
              in
              (* The save names the revision the form opened on, not the
                 one the slot holds now: a page read again while the form is
                 open must not let the old text pass the server's check. A
                 slug typed over the base's creates a page, which the server
                 refuses if one exists. *)
              let expected_revision, expected_sha256, source, tags =
                match m.knowledge.wiki_edit_base with
                | Some base when String.equal base.slug slug ->
                    ( Some base.revision
                    , Some base.sha256
                    , base.source
                    , base.tags )
                | Some _ | None ->
                    (None, None, Wire_knowledge.Source_observation, [])
              in
              let request : Wire_knowledge.wiki_put_request =
                {
                  expected_revision;
                  expected_sha256;
                  title;
                  summary;
                  source;
                  tags;
                  body;
                  note;
                }
              in
              ( close_with_inflight_toast
                  ~msg:
                    (Say.make
                       ~ko:("위키 문서 저장 중: " ^ slug)
                       ~en:("Saving wiki page: " ^ slug))
                  {
                    m with
                    knowledge = Knowledge_store.end_wiki_edit m.knowledge;
                  }
              , [
                  Cmd.Http_put
                    {
                      epoch = m.epoch;
                      req = Cmd.Put_wiki_page { page = slug; request };
                    };
                ] )
          | Nav.Fusion_launch_form -> (
              let keeper =
                Model.modal_field_value ~key:"fusion_keeper" modal
              in
              let prompt =
                Model.modal_field_value ~key:"fusion_prompt" modal
              in
              let topo_raw =
                String.lowercase_ascii
                  (Model.modal_field_value ~key:"fusion_topology" modal)
              in
              let preset_raw =
                Model.modal_field_value ~key:"fusion_preset" modal
              in
              let topology_res =
                if String.equal topo_raw "" then Ok None
                else
                  match Wire_runtime.fusion_topology_of_string topo_raw with
                  | Some topo -> Ok (Some topo)
                  | None ->
                      Error
                        "Unknown topology (use: simple | refine | conditional \
                         | judge_of_judges | staged_judge_of_judges)"
              in
              match topology_res with
              | Error err -> set_modal_error err
              | Ok topology ->
                  let preset =
                    if String.equal preset_raw "" then None
                    else Some preset_raw
                  in
                  let request : Wire_runtime.fusion_launch_request =
                    { prompt; preset; topology; web_tools = false }
                  in
                  let runtime =
                    Runtime_store.set_fusion_submitting true m.runtime
                  in
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("퓨전 패널 실행 요청 중: " ^ keeper)
                           ~en:("Launching fusion run for " ^ keeper))
                      { m with runtime }
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req = Cmd.Post_fusion_launch { keeper; request };
                        };
                    ] ))
          | Nav.Runtime_assign_form -> (
              let keeper_raw =
                String.trim (Model.modal_field_value ~key:"assign_keeper" modal)
              in
              let runtime_raw =
                String.trim (Model.modal_field_value ~key:"assign_runtime_id" modal)
              in
              if String.equal keeper_raw "" || String.equal (String.lowercase_ascii keeper_raw) "default" then
                if String.equal runtime_raw "" then
                  set_modal_error "runtime_id is required when setting the default route"
                else
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("기본 런타임 변경 전송 중: " ^ runtime_raw)
                           ~en:("Updating default route: " ^ runtime_raw))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_runtime_default_route
                              { runtime_id = runtime_raw };
                        };
                    ] )
              else
                let runtime_id =
                  if String.equal runtime_raw "" then None else Some runtime_raw
                in
                let source_revision, previous_runtime_id =
                  match Observed.to_option m.runtime.runtime_config_raw with
                  | Some meta ->
                      ( Some meta.source_revision
                      , List.assoc_opt keeper_raw meta.assignments )
                  | None -> (None, None)
                in
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:
                           (Printf.sprintf "키퍼 런타임 배정 전송 중: %s -> %s"
                              keeper_raw
                              (Option.value runtime_id ~default:"(default)"))
                         ~en:
                           (Printf.sprintf "Assigning runtime for %s -> %s"
                              keeper_raw
                              (Option.value runtime_id ~default:"(default)")))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_runtime_assignment
                            {
                              keeper_name = keeper_raw;
                              runtime_id;
                              source_revision;
                              previous_runtime_id;
                            };
                      };
                  ] ))
          | Nav.Setup_account_key_form -> (
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"setup_key_integration" modal)
              in
              let key =
                String.trim (Model.modal_field_value ~key:"setup_key_secret" modal)
              in
              match Observed.to_option m.runtime.runtime_config_raw with
              | None ->
                  set_modal_error
                    "Runtime config revision not loaded yet — press [r] to refresh"
              | Some meta ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("API 키 등록 요청 중: " ^ integration_id)
                           ~en:("Registering API key for " ^ integration_id))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_setup_account_key
                              {
                                integration_id;
                                key;
                                source_revision = meta.source_revision;
                              };
                        };
                    ] ))
          | Nav.Github_token_form keeper ->
              let token = Model.modal_field_value ~key:"token" modal in
              let hostname_raw = Model.modal_field_value ~key:"hostname" modal in
              let hostname =
                if String.equal hostname_raw "" then None else Some hostname_raw
              in
              (* Security: close modal immediately and never echo/log PAT. *)
              ( close_with_inflight_toast
                  ~msg:
                    (Say.make
                       ~ko:("GitHub PAT 저장 요청 전송 중: " ^ keeper)
                       ~en:("Submitting masked GitHub PAT for " ^ keeper))
                  m
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req = Cmd.Post_github_token { keeper; token; hostname };
                    };
                ] )
          | Nav.Code_finder_form ->
              let query = Model.modal_field_value ~key:"query" modal in
              let scope = m.infra.code.scope in
              let path =
                match code_fuzzy_matches ~query m with
                | first :: _ -> first
                | [] -> query
              in
              let infra =
                m.infra
                |> Infra_store.set_code_active_file (Some path)
                |> Infra_store.set_code_right_mode Infra_store.Code_file
              in
              let nav =
                {
                  m.nav with
                  overlay = None;
                  filter_focused = false;
                  pane_index = 1;
                }
              in
              ( { m with nav; infra; inline_modal = None }
              , [
                  Cmd.Http_get
                    {
                      epoch = m.epoch;
                      req = Cmd.Get_workspace_file { scope; path };
                    };
                ] )
          | Nav.Code_search_form ->
              let query = Model.modal_field_value ~key:"query" modal in
              let qlen = String.length query in
              if qlen < 2 || qlen > 200 then
                set_modal_error "Query must be between 2 and 200 bytes"
              else
                let scope = m.infra.code.scope in
                let infra =
                  Infra_store.set_code_right_mode
                    Infra_store.Code_search_results m.infra
                in
                let nav =
                  {
                    m.nav with
                    overlay = None;
                    filter_focused = false;
                    pane_index = 1;
                  }
                in
                ( { m with nav; infra; inline_modal = None }
                , [
                    Cmd.Http_get
                      {
                        epoch = m.epoch;
                        req = Cmd.Get_workspace_search { scope; query };
                      };
                  ] )
          | Nav.Runtime_lane_create -> (
              let raw_lane_id =
                String.trim (Model.modal_field_value ~key:"lane_id" modal)
              in
              let raw_kind =
                String.trim (Model.modal_field_value ~key:"lane_kind" modal)
              in
              let raw_candidates =
                Model.modal_field_value ~key:"lane_candidates" modal
              in
              let runtime_ids =
                Wire_runtime.parse_candidate_runtime_ids raw_candidates
              in
              match Wire_runtime.lane_kind_of_string raw_kind with
              | None ->
                  set_modal_error
                    "Lane kind must be 'failover' or 'exact_output'"
              | Some kind -> (
                  if runtime_ids = [] then
                    set_modal_error
                      "At least one candidate runtime ID is required"
                  else
                    match kind with
                    | Wire_runtime.Lane_failover ->
                        if not (Wire_runtime.is_named_routing_lane raw_lane_id)
                        then
                          set_modal_error
                            "Reserved route name: choose a failover lane ID (not default or exact/*)"
                        else
                          ( mark_submitting m
                          , [
                              Cmd.Http_post
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Post_runtime_lane_create
                                      {
                                        lane_id = raw_lane_id;
                                        kind;
                                        runtime_ids;
                                      };
                                };
                            ] )
                    | Wire_runtime.Lane_exact_output ->
                        let bare_id =
                          match Wire_runtime.classify_routing_lane raw_lane_id with
                          | Wire_runtime.Route_exact bare -> bare
                          | Wire_runtime.Route_default
                          | Wire_runtime.Route_named _ ->
                              raw_lane_id
                        in
                        if not (Wire_runtime.is_known_exact_lane_id bare_id)
                        then
                          set_modal_error
                            ("Unknown exact-output lane ID (expected one of: "
                            ^ String.concat ", "
                                Wire_runtime.known_exact_lane_ids
                            ^ ")")
                        else
                          ( mark_submitting m
                          , [
                              Cmd.Http_post
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Post_runtime_lane_create
                                      {
                                        lane_id = bare_id;
                                        kind;
                                        runtime_ids;
                                      };
                                };
                            ] )))
          | Nav.Runtime_lane_edit { lane_id; exact_output; opened_revision }
            -> (
              let raw_candidates =
                Model.modal_field_value ~key:"lane_candidates" modal
              in
              let runtime_ids =
                Wire_runtime.parse_candidate_runtime_ids raw_candidates
              in
              if runtime_ids = [] then
                set_modal_error "At least one candidate runtime ID is required"
              else
                let kind =
                  if exact_output then Wire_runtime.Lane_exact_output
                  else Wire_runtime.Lane_failover
                in
                let current_rev =
                  Option.map
                    (fun (meta : Wire_runtime.runtime_config_raw_meta) ->
                      meta.source_revision)
                    (Observed.to_option m.runtime.runtime_config_raw)
                in
                let submit expected_source_revision =
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_runtime_lane_update
                              {
                                lane_id;
                                kind;
                                runtime_ids;
                                expected_source_revision;
                              };
                        };
                    ] )
                in
                if exact_output then submit None
                else
                  match opened_revision, current_rev with
                  | _, None ->
                      let m_err, _ =
                        set_modal_error
                          "Runtime config revision not loaded yet — refreshing config revision"
                      in
                      ( m_err,
                        [ Cmd.Http_get
                            { epoch = m.epoch; req = Cmd.Get_runtime_config_raw } ] )
                  | _, Some cur when not (Wire_runtime.is_lowercase_sha256_hex cur) ->
                      set_modal_error
                        "Observed runtime config revision is invalid; press [r] to reload"
                  | Some original, Some current when String.equal original current ->
                      submit (Some original)
                  | _, Some _ ->
                      set_modal_error
                        "Runtime configuration revision is unavailable or changed while editing; close and reopen [e]")
          | Nav.Runtime_lane_delete { lane_id; opened_revision } -> (
              let confirm =
                String.trim (Model.modal_field_value ~key:"confirm_lane_id" modal)
              in
              if not (String.equal confirm lane_id) then
                set_modal_error
                  (Printf.sprintf "Type exact lane ID '%s' to confirm deletion"
                     lane_id)
              else
                let current_rev =
                  Option.map
                    (fun (meta : Wire_runtime.runtime_config_raw_meta) ->
                      meta.source_revision)
                    (Observed.to_option m.runtime.runtime_config_raw)
                in
                match current_rev with
                | None ->
                    let m_err, _ =
                      set_modal_error
                        "Runtime config revision not loaded yet — refreshing config revision"
                    in
                    ( m_err
                    , [
                        Cmd.Http_get
                          { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
                      ] )
                | Some cur when not (Wire_runtime.is_lowercase_sha256_hex cur)
                  ->
                    set_modal_error
                      "Observed runtime config revision is invalid; press [r] to reload"
                | Some cur -> (
                    match opened_revision with
                    | Some orig when not (String.equal orig cur) ->
                        set_modal_error
                          "Runtime configuration changed since delete dialog opened (CAS revision mismatch); close and retry"
                    | Some _ | None ->
                        ( mark_submitting m
                        , [
                            Cmd.Http_post
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Post_runtime_lane_delete
                                    {
                                      lane_id;
                                      expected_source_revision = Some cur;
                                    };
                              };
                          ] )))
          | Nav.Task_create_form -> (
              let title =
                String.trim (Model.modal_field_value ~key:"task_title" modal)
              in
              let prio_raw =
                String.trim (Model.modal_field_value ~key:"task_priority" modal)
              in
              let goal_raw =
                String.trim (Model.modal_field_value ~key:"task_goal_id" modal)
              in
              let desc_raw =
                String.trim
                  (Model.modal_field_value ~key:"task_description" modal)
              in
              let prio_res =
                if String.equal prio_raw "" then Ok 3
                else
                  match int_of_string_opt prio_raw with
                  | Some p when p >= 1 && p <= 5 -> Ok p
                  | Some _ | None ->
                      Error "Priority must be an integer between 1 and 5"
              in
              match prio_res with
              | Error err -> set_modal_error err
              | Ok priority ->
                  let goal_id =
                    if String.equal goal_raw "" then None else Some goal_raw
                  in
                  let description =
                    if String.equal desc_raw "" then None else Some desc_raw
                  in
                  let expected_workspace = expected_workspace_of m in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_task_create
                              {
                                title;
                                priority;
                                description;
                                goal_id;
                                expected_workspace;
                              };
                        };
                    ] ))
          | Nav.Task_transition_form { task_id } -> (
              let action_raw =
                String.trim (Model.modal_field_value ~key:"task_action" modal)
              in
              let notes_raw =
                String.trim (Model.modal_field_value ~key:"task_notes" modal)
              in
              match Wire_work.task_transition_action_of_string action_raw with
              | None ->
                  set_modal_error
                    "Action must be one of: claim, start, release, submit_for_verification"
              | Some action -> (
                  match action with
                  | Wire_work.Task_submit_for_verification
                    when String.equal notes_raw "" ->
                      set_modal_error
                        "Notes are required when submitting a task for verification"
                  | Wire_work.Task_claim
                  | Wire_work.Task_start
                  | Wire_work.Task_release
                  | Wire_work.Task_submit_for_verification ->
                      let notes =
                        if String.equal notes_raw "" then None
                        else Some notes_raw
                      in
                      let expected_workspace = expected_workspace_of m in
                      ( mark_submitting m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_task_transition
                                  { task_id; action; notes; expected_workspace };
                            };
                        ] )))
          | Nav.Task_link_goal { task_id } -> (
              let goal_id =
                String.trim (Model.modal_field_value ~key:"link_goal_id" modal)
              in
              let assignable_res =
                match
                  List.find_opt
                    (fun (t : Wire_work.task) -> String.equal t.id task_id)
                    (Work_store.tasks m.work)
                with
                | Some tk -> (
                    match tk.status with
                    | Wire_work.Done _ | Wire_work.Cancelled _ ->
                        Error "Finished or cancelled tasks cannot be linked to a goal"
                    | Wire_work.Todo
                    | Wire_work.Claimed _
                    | Wire_work.InProgress _
                    | Wire_work.AwaitingVerification _ ->
                        Wire_work.check_goal_link_assignable tk)
                | None -> Ok ()
              in
              match assignable_res with
              | Error err -> set_modal_error err
              | Ok () -> (
                  match expected_workspace_of m with
                  | None ->
                      set_modal_error
                        "Server workspace identity must be loaded before linking a task to a goal"
                  | Some expected_workspace ->
                      ( mark_submitting m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_task_link_goal
                                  { task_id; goal_id; expected_workspace };
                            };
                        ] )))
          | Nav.Goal_upsert_form id_opt -> (
              let title =
                String.trim (Model.modal_field_value ~key:"goal_title" modal)
              in
              let measure_kind =
                String.trim
                  (Model.modal_field_value ~key:"goal_measure_kind" modal)
              in
              let measure_spec =
                String.trim
                  (Model.modal_field_value ~key:"goal_measure_spec" modal)
              in
              let procedure =
                String.trim
                  (Model.modal_field_value ~key:"goal_procedure" modal)
              in
              let prio_raw =
                String.trim (Model.modal_field_value ~key:"goal_priority" modal)
              in
              let due_raw =
                String.trim (Model.modal_field_value ~key:"goal_due_date" modal)
              in
              if String.equal procedure "" then
                set_modal_error
                  "Procedure is required (non-blank observable verification steps)"
              else
                let measure_res =
                  match id_opt with
                  | Some _ when String.equal measure_spec "" ->
                      if String.equal measure_kind "" then Ok None
                      else
                        Error
                          "Enter a measure spec or clear measure kind to preserve stored measure"
                  | Some _ | None ->
                      let effective_kind =
                        if String.equal measure_kind "" then "done_when"
                        else measure_kind
                      in
                      Result.map Option.some
                        (Wire_work.parse_goal_measure_input
                           ~kind:effective_kind ~spec:measure_spec)
                in
                match measure_res with
                | Error err -> set_modal_error err
                | Ok measure -> (
                    let prio_res =
                      if String.equal prio_raw "" then Ok None
                      else
                        match int_of_string_opt prio_raw with
                        | Some p when p >= 1 && p <= 5 -> Ok (Some p)
                        | Some _ | None ->
                            Error "Priority must be an integer between 1 and 5"
                    in
                    match prio_res with
                    | Error err -> set_modal_error err
                    | Ok priority ->
                        let due_date =
                          if String.equal due_raw "" then None else Some due_raw
                        in
                        let expected_workspace = expected_workspace_of m in
                        ( mark_submitting m
                        , [
                            Cmd.Http_post
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Post_goal_upsert
                                    {
                                      id = id_opt;
                                      title;
                                      measure;
                                      procedure;
                                      priority;
                                      due_date;
                                      expected_workspace;
                                    };
                              };
                          ] )))
          | Nav.Board_delete_post { post_id; _ } ->
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_post_delete" modal)
              in
              if
                not
                  (String.equal (String.lowercase_ascii confirm) "delete"
                  || String.equal confirm post_id)
              then
                set_modal_error
                  (Printf.sprintf
                     "Type 'delete' or exact post ID '%s' to confirm deletion"
                     post_id)
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_board_delete { post_id };
                      };
                  ] )
          | Nav.Keeper_lifecycle_form { keeper } -> (
              let action_raw =
                String.lowercase_ascii
                  (String.trim
                     (Model.modal_field_value ~key:"lifecycle_action" modal))
              in
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_keeper" modal)
              in
              let ws_pair =
                Option.map
                  (fun (ws : Wire_work.expected_workspace) ->
                    (ws.base_path, ws.masc_root))
                  (expected_workspace_of m)
              in
              let op_res =
                match action_raw with
                | "boot" -> Ok (Wire_fleet.Keeper_boot, m)
                | "pause" -> Ok (Wire_fleet.Keeper_pause, m)
                | "resume" ->
                    let operator_operation_id, m1 =
                      Model.get_or_create_resume_op_id ~keeper m
                    in
                    Ok
                      (Wire_fleet.Keeper_resume { operator_operation_id }, m1)
                | "shutdown" ->
                    if String.equal confirm keeper then
                      Ok (Wire_fleet.Keeper_shutdown, m)
                    else
                      Error
                        (Printf.sprintf
                           "Type exact keeper name '%s' to confirm shutdown"
                           keeper)
                | "reset" ->
                    if String.equal confirm keeper then
                      Ok (Wire_fleet.Keeper_reset, m)
                    else
                      Error
                        (Printf.sprintf
                           "Type exact keeper name '%s' to confirm reset" keeper)
                | _ ->
                    Error
                      "Action must be one of: boot, pause, resume, shutdown, reset"
              in
              match op_res with
              | Error err -> set_modal_error err
              | Ok (op, m1) ->
                  let sub_id, m2 =
                    Model.modal_mark_submitting_with_id modal m1
                  in
                  let req_seq, m3 = Model.next_keeper_lifecycle_seq m2 in
                  ( m3
                  , [
                      Cmd.Http_post
                        {
                          epoch = m3.epoch;
                          req =
                            Cmd.Post_keeper_lifecycle
                              {
                                keeper;
                                op;
                                expected_workspace = ws_pair;
                                req_seq;
                                modal_submission_id = Some sub_id;
                              };
                        };
                    ] ))
          | Nav.Keeper_purge_confirm { keeper } -> (
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_purge_keeper" modal)
              in
              if not (String.equal confirm keeper) then
                set_modal_error
                  (Printf.sprintf
                     "Type exact keeper name '%s' to confirm permanent purge"
                     keeper)
              else
                match expected_workspace_of m with
                | None ->
                    set_modal_error
                      "Server workspace identity must be loaded before purging a keeper"
                | Some ws ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_purge
                                {
                                  keeper;
                                  expected_workspace =
                                    (ws.base_path, ws.masc_root);
                                };
                          };
                      ] ))
          | Nav.Addon_attach_form -> (
              let manifest_path =
                String.trim
                  (Model.modal_field_value ~key:"addon_manifest_path" modal)
              in
              let run_id =
                String.trim (Model.modal_field_value ~key:"addon_run_id" modal)
              in
              let binding_raw =
                String.trim
                  (Model.modal_field_value ~key:"addon_binding_json" modal)
              in
              let binding_res =
                match Yojson.Safe.from_string binding_raw with
                | `Assoc _ as obj -> Ok obj
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
                | `List _ ->
                    Error "Binding must be a JSON object (e.g. {})"
                | exception Yojson.Json_error msg ->
                    Error ("Invalid binding JSON: " ^ msg)
              in
              match binding_res with
              | Error err -> set_modal_error err
              | Ok binding ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_lane_addon_attach
                              { manifest_path; run_id; binding; from_modal = true };
                        };
                    ] ))
          | Nav.Addon_detach_confirm { instance_id; _ } ->
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_addon_detach" modal)
              in
              if
                not
                  (String.equal confirm instance_id)
              then
                set_modal_error
                  (Printf.sprintf
                     "Type exact instance ID '%s' to confirm"
                     instance_id)
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_lane_addon_detach { instance_id };
                      };
                  ] )
          | Nav.Addon_invoke_action { instance_id; _ } -> (
              let action_name =
                String.trim
                  (Model.modal_field_value ~key:"addon_action_name" modal)
              in
              let payload_raw =
                String.trim
                  (Model.modal_field_value ~key:"addon_action_payload" modal)
              in
              let action_res =
                match Yojson.Safe.from_string payload_raw with
                | `Assoc fields ->
                    let fields =
                      if
                        String.equal action_name ""
                        || List.mem_assoc "action" fields
                      then fields
                      else ("action", `String action_name) :: fields
                    in
                    Ok (`Assoc fields)
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
                | `List _ ->
                    Error "Action payload must be a JSON object (e.g. {})"
                | exception Yojson.Json_error msg ->
                    Error ("Invalid action payload JSON: " ^ msg)
              in
              match action_res with
              | Error err -> set_modal_error err
              | Ok action ->
                  let request_id =
                    Printf.sprintf "tui-addon-act-%Ld" (Clock.Mono.to_ns now)
                  in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_lane_addon_action
                              {
                                instance_id;
                                expected_incarnation = instance_id;
                                request_id;
                                action;
                              };
                        };
                    ] ))
          | Nav.Setup_login_input_form { login_id } ->
              let trimmed =
                String.trim
                  (Model.modal_field_value ~key:"setup_login_input" modal)
              in
              let input =
                match String.lowercase_ascii trimmed with
                | "" | "key:enter" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_enter
                | "key:up" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_up
                | "key:down" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_down
                | "key:tab" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_tab
                | "key:eof" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_eof
                | _ -> Wire_runtime.Setup_login_text trimmed
              in
              let m1 =
                {
                  m with
                  runtime =
                    Runtime_store.mark_setup_login_input_ready false m.runtime;
                }
              in
              ( mark_submitting m1
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req = Cmd.Post_setup_login_input { login_id; input };
                    };
                ] )
          | Nav.Keeper_control_confirm { keeper; action } -> (
              let typed = String.trim (Model.modal_field_value ~key:"confirm" modal) in
              if not (String.equal typed keeper) then
                set_modal_error
                  (Printf.sprintf "Confirmation mismatch: type %S exactly" keeper)
              else
                match action with
                | Nav.Keeper_act_shutdown ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_control_lifecycle
                                {
                                  keeper;
                                  action = `Shutdown;
                                  expected_workspace = None;
                                };
                          };
                      ] )
                | Nav.Keeper_act_reset ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_control_lifecycle
                                {
                                  keeper;
                                  action = `Reset;
                                  expected_workspace = None;
                                };
                          };
                      ] )
                | Nav.Keeper_act_apply_purge ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_checkpoints
                                { keeper; action = `Apply_purge };
                          };
                      ] )
                | Nav.Keeper_act_delete_history ->
                    let raw_ids =
                      Model.modal_field_value ~key:"snapshot_ids" modal
                    in
                    let snapshot_ids =
                      String.split_on_char ',' raw_ids
                      |> List.map String.trim
                      |> List.filter (fun s -> not (String.equal s ""))
                    in
                    if snapshot_ids = [] then
                      set_modal_error "At least one snapshot_id is required"
                    else
                      ( mark_submitting m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_keeper_checkpoints
                                  { keeper; action = `Delete_history snapshot_ids };
                            };
                        ] ))
          | Nav.Keeper_clear_form keeper -> (
              let reason =
                String.trim (Model.modal_field_value ~key:"reason" modal)
              in
              let typed =
                String.trim (Model.modal_field_value ~key:"confirm" modal)
              in
              let pres_raw =
                String.lowercase_ascii
                  (String.trim
                     (Model.modal_field_value ~key:"preserve_system_prompt" modal))
              in
              if not (String.equal typed keeper) then
                set_modal_error
                  (Printf.sprintf "Confirmation mismatch: type %S exactly" keeper)
              else
                match pres_raw with
                | "true" | "false" ->
                    let preserve_system_prompt = String.equal pres_raw "true" in
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_clear
                                { keeper; reason; preserve_system_prompt };
                          };
                      ] )
                | _ ->
                    set_modal_error
                      "preserve_system_prompt must be 'true' or 'false'")
          | Nav.Discord_reply_form _ ->
              (match discord_reply_form m modal.kind with
               | Some (target, workspace) ->
                   let send (discord_replies, request) =
                     let inline_modal =
                       Some
                         { modal with
                           fields = []
                         ; active_field = 0
                         ; submitting = true
                         ; error = None
                         }
                     in
                     let nav = { m.nav with modal_edit_cursor = 0 } in
                     ({ m with discord_replies; inline_modal; nav },
                      [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_discord_reply { request; workspace } } ])
                   in
                   if Discord_reply_store.can_compose (discord_reply_attempt m modal.kind) then
                     let content =
                       Model.modal_field_raw_value
                         ~key:(Discord_reply_store.field_key Discord_reply_store.Content)
                         modal
                     in
                     (match
                        Discord_reply_store.delivery_of_value
                          (Model.modal_field_value
                             ~key:
                               (Discord_reply_store.field_key
                                  Discord_reply_store.Delivery)
                             modal)
                      with
                      | None ->
                          set_modal_error
                            (Say.resolve m.lang discord_reply_unknown_delivery)
                      | Some delivery ->
                          (match
                             Discord_reply_store.compose ~epoch:m.epoch ~workspace target
                               ~content ~delivery m.discord_replies
                           with
                           | Error held ->
                               set_modal_error
                                 (Say.resolve m.lang (discord_reply_held_back held))
                           | Ok composed -> send composed))
                   else
                     (match
                        Discord_reply_store.resume ~epoch:m.epoch ~workspace target
                          m.discord_replies
                      with
                      | Some resumed -> send resumed
                      | None -> (m, []))
               | None ->
                   set_modal_error
                     (Say.resolve m.lang
                        (Say.make ~ko:"워크스페이스 확인 후 다시 시도하세요"
                           ~en:"Retry after the workspace is identified")))
          | Nav.Keeper_operator_note_form keeper ->
              let text = String.trim (Model.modal_field_value ~key:"text" modal) in
              if String.length text > 4096 then
                set_modal_error "Operator note exceeds 4096-byte server cap"
              else
                let sub_id, submitting = Model.modal_mark_submitting_with_id modal m in
                post_keeper_operator_note ~keeper ~text ~modal_submission_id:(Some sub_id)
                  submitting
          | Nav.Tool_execute_form { tool_name; _ } -> (
              let tool_name =
                match tool_name with
                | Some name -> name
                | None -> Model.modal_field_value ~key:"tool_name" modal
              in
              let args_raw =
                String.trim (Model.modal_field_value ~key:"args_json" modal)
              in
              let args_str = if String.equal args_raw "" then "{}" else args_raw in
              if String.equal tool_name "" then
                set_modal_error "Tool name is required"
              else
                match Yojson.Safe.from_string args_str with
                | `Assoc _ as arguments ->
                    let runtime, rpc_id =
                      Runtime_store.next_mcp_rpc_id m.runtime
                    in
                    let req = Cmd.Post_mcp_tools_call { rpc_id; tool_name; arguments } in
                    let runtime =
                      {
                        runtime with
                        (* A new call: the previous call's result is not this one's. *)
                        mcp_call_result =
                          Observed.reserve (Cmd.read_of_post ~epoch:m.epoch ~now req)
                            Observed.unreported;
                        mcp_call_form = Some (rpc_id, modal.kind);
                      }
                    in
                    ( mark_submitting { m with runtime }
                    , [ Cmd.Http_post { epoch = m.epoch; req } ] )
                | `Null
                | `Bool _
                | `Int _
                | `Intlit _
                | `Float _
                | `String _
                | `List _ ->
                    set_modal_error "Arguments must be a JSON object ({ ... })"
                | exception Yojson.Json_error msg ->
                    set_modal_error ("Invalid JSON arguments: " ^ msg))
          | Nav.Skill_create_form -> (
              let source_id =
                String.trim (Model.modal_field_value ~key:"source_id" modal)
              in
              let package_id =
                String.trim (Model.modal_field_value ~key:"package_id" modal)
              in
              let kind_raw =
                String.lowercase_ascii
                  (String.trim (Model.modal_field_value ~key:"kind" modal))
              in
              let source_text =
                Model.modal_field_raw_value ~key:"source_text" modal
              in
              let kind_res =
                match kind_raw with
                | "instruction" -> Ok `Instruction
                | "composition" ->
                    Error
                      "Only 'instruction' skills are supported (composition skills are retired)"
                | _ -> Error "Kind must be 'instruction'"
              in
              if String.equal source_id "" then
                set_modal_error "source_id is required"
              else if String.equal package_id "" then
                set_modal_error "package_id is required"
              else if String.equal (String.trim source_text) "" then
                set_modal_error "source_text is required"
              else
                match kind_res with
                | Error msg -> set_modal_error msg
                | Ok kind ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_skill_editor_create
                                { source_id; package_id; kind; source_text };
                          };
                      ] ))
          | Nav.Skill_edit_form { reference } -> (
              let source_text =
                Model.modal_field_raw_value ~key:"source_text" modal
              in
              if String.equal (String.trim source_text) "" then
                set_modal_error "source_text is required"
              else
                match skill_write_reference reference with
                | None ->
                    set_modal_error
                      "Exact Skill reference JSON unavailable; refresh Skills first"
                | Some reference_json ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_skill_editor_save
                                { reference; reference_json; source_text };
                          };
                      ] ))
          | Nav.Skill_delete_confirm { reference } -> (
              let typed =
                String.trim (Model.modal_field_value ~key:"confirm" modal)
              in
              if not (String.equal (String.uppercase_ascii typed) "DELETE") then
                set_modal_error "Type DELETE to confirm skill deletion"
              else
                match skill_write_reference reference with
                | None ->
                    set_modal_error
                      "Exact Skill reference JSON unavailable; refresh Skills first"
                | Some reference_json ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_delete
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Delete_skill_editor
                                { reference; reference_json; confirmed = true };
                          };
                      ] ))
          | Nav.Prompt_override_form { key } ->
              let value =
                Model.modal_field_raw_value ~key:"value" modal
              in
              if String.equal (String.trim value) "" then
                set_modal_error "Prompt text is required (use [x] or /prompt clear to reset)"
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_prompt_override { key; value = Some value };
                      };
                  ] )
          | Nav.Preset_create_form ->
              let name =
                String.trim (Model.modal_field_value ~key:"name" modal)
              in
              let description =
                String.trim (Model.modal_field_value ~key:"description" modal)
              in
              if String.equal name "" then
                set_modal_error "Preset name is required"
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_preset_create { name; description };
                      };
                  ] )
          | Nav.Runtime_param_set_form { param_key } ->
              let raw =
                String.trim (Model.modal_field_value ~key:"value" modal)
              in
              if String.equal raw "" then
                set_modal_error "Parameter value is required"
              else
                let value =
                  try Yojson.Safe.from_string raw
                  with Yojson.Json_error _ -> `String raw
                in
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_runtime_param_set { param_key; value };
                      };
                  ] )
          | Nav.Default_route_edit -> (
              let runtime_ids = Model.modal_field_value ~key:"runtime_ids" modal
                                |> Wire_runtime.parse_candidate_runtime_ids in
              match runtime_ids with
              | [runtime_id] ->
                  ( mark_submitting m,
                    [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_runtime_routing_action
                        { action = Wire_runtime.Route_set_default { runtime_id };
                          label = Say.make ~ko:"기본 라우트 변경 완료" ~en:"Default route updated" } } ] )
              | [] | _ :: _ :: _ -> set_modal_error "Enter exactly one default runtime ID")
          | Nav.Lane_rename_form { lane } ->
              let to_lane = Model.modal_field_value ~key:"to_lane" modal in
              if String.equal to_lane "" then
                set_modal_error "New lane name is required"
              else if not (Wire_runtime.is_named_routing_lane lane && Wire_runtime.is_named_routing_lane to_lane) then
                set_modal_error "Renaming requires two named lane IDs"
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_runtime_routing_action
                            {
                              action = Wire_runtime.Route_rename { lane; to_lane };
                              label =
                                Say.make
                                  ~ko:(Printf.sprintf "레인 이름 변경: %s -> %s" lane to_lane)
                                  ~en:(Printf.sprintf "Lane renamed: %s -> %s" lane to_lane);
                            };
                      };
                  ] )
          | Nav.Addon_decl_form
                 { file_name = modal_fn; mode; expected_source_revision } ->
              let file_name =
                match mode with
                | `Save -> modal_fn
                | `Create -> Model.modal_field_value ~key:"file_name" modal
              in
              let source_text =
                Model.modal_field_raw_value ~key:"source_text" modal
              in
              let cas_ok =
                match mode with
                | `Create -> true
                | `Save -> (
                    match expected_source_revision with
                    | Some rev -> Wire_runtime.is_lowercase_sha256_hex rev
                    | None -> false)
              in
              if String.equal file_name "" || not (Filename.check_suffix file_name ".toml")
              then set_modal_error "file_name must end with .toml"
              else if String.equal (String.trim source_text) "" then
                set_modal_error "source_text is required"
              else if not cas_ok then
                set_modal_error
                  "Save requires a valid 64-hex expected_source_revision (reload declaration)"
              else
                let rev_to_send =
                  match mode with
                  | `Create -> None
                  | `Save -> expected_source_revision
                in
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_lane_addon_declaration_save
                            {
                              mode;
                              file_name;
                              source_text;
                              expected_source_revision = rev_to_send;
                            };
                      };
                  ] )
          | Nav.Addon_act_form { instance_id; expected_incarnation } -> (
              let raw = Model.modal_field_value ~key:"action" modal in
              match Yojson.Safe.from_string raw with
              | `Assoc _ as action ->
                  let runtime, request_id =
                    Runtime_store.next_addon_request_id m.runtime
                  in
                  ( mark_submitting { m with runtime }
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_lane_addon_act
                              {
                                instance_id;
                                expected_incarnation;
                                request_id;
                                action;
                              };
                        };
                    ] )
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
              | `List _ ->
                  set_modal_error "action must be a JSON object ({})"
              | exception Yojson.Json_error msg ->
                  set_modal_error
                    ("Invalid action JSON: "
                    ^ Chat_transcript.scrub_secrets_in_text msg))
          | Nav.Browser_interact_form { client_id; tab_id; expected_url } ->
              let action =
                String.lowercase_ascii (Model.modal_field_value ~key:"action" modal)
              in
              let raw_selector =
                let s = Model.modal_field_value ~key:"selector" modal in
                if String.equal s "" then None else Some s
              in
              let text =
                let t = Model.modal_field_raw_value ~key:"text" modal in
                if String.equal action "fill" then Some t
                else if String.equal (String.trim t) "" then None
                else Some t
              in
              let ys = Model.modal_field_value ~key:"y" modal in
              let y_parsed =
                if String.equal ys "" then Ok None
                else
                  match int_of_string_opt ys with
                  | Some v -> Ok (Some v)
                  | None -> Error "y must be an integer"
              in
              if String.equal action "" then
                set_modal_error "action is required"
              else (
                match y_parsed with
                | Error err -> set_modal_error err
                | Ok y_opt ->
                    let selector, y =
                      if String.equal action "scroll" then (None, y_opt)
                      else (raw_selector, None)
                    in
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_browser_interact
                                {
                                  client_id;
                                  tab_id;
                                  expected_url;
                                  action;
                                  selector;
                                  text;
                                  x = None;
                                  y;
                                };
                          };
                      ] ))
          | Nav.Setup_login_start_form -> (
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"setup_login_integration" modal)
              in
              let account_ref_raw =
                String.trim
                  (Model.modal_field_value ~key:"setup_login_account_ref" modal)
              in
              let account_ref =
                if String.equal account_ref_raw "" then None
                else Some account_ref_raw
              in
              if Rbac.is_multi_account m.auth_session && Option.is_some account_ref
              then
                set_modal_error
                  "Multi-Account mode does not accept account_ref — leave it blank"
              else
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("계정 로그인 시작 요청 중: " ^ integration_id)
                         ~en:("Starting official CLI login for " ^ integration_id))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_setup_login_start
                            {
                              integration_id;
                              account_ref =
                                (if Rbac.is_multi_account m.auth_session then None
                                 else account_ref);
                              terminal_size =
                                Wire_runtime.clamp_setup_login_terminal_size
                                  ~rows:m.viewport.rows ~columns:m.viewport.cols;
                            };
                      };
                  ] ))
          | Nav.Ma_provider_login_form ->
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"ma_login_integration" modal)
              in
              if String.equal integration_id "" then
                set_modal_error "Integration ID is required"
              else
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("다중 계정 CLI 로그인 시작 중: " ^ integration_id)
                         ~en:("Starting Multi-Account CLI login for " ^ integration_id))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_setup_login_start
                            {
                              integration_id;
                              account_ref = None;
                              terminal_size =
                                Wire_runtime.clamp_setup_login_terminal_size
                                  ~rows:m.viewport.rows ~columns:m.viewport.cols;
                            };
                      };
                  ] )
          | Nav.Ma_provider_key_add_form ->
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"ma_key_integration" modal)
              in
              let key =
                String.trim (Model.modal_field_value ~key:"ma_key_secret" modal)
              in
              if String.equal integration_id "" then
                set_modal_error "Integration ID is required"
              else if String.equal key "" then
                set_modal_error "API key is required"
              else
                (* Security: close immediately and never echo/log API key. *)
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("개인 API 키 계정 등록 중: " ^ integration_id)
                         ~en:("Registering personal API key for " ^ integration_id))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_ma_setup_account_key { integration_id; key };
                      };
                  ] )
          | Nav.Ma_provider_key_replace_form { provider_account_id; _ } ->
              let key =
                String.trim (Model.modal_field_value ~key:"ma_key_secret" modal)
              in
              if String.equal key "" then
                set_modal_error "API key is required"
              else
                (* Security: close immediately and never echo/log API key. *)
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("개인 API 키 교체 중: " ^ provider_account_id)
                         ~en:("Rotating personal API key for " ^ provider_account_id))
                    m
                , [
                    Cmd.Http_put
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Put_ma_setup_account_key { provider_account_id; key };
                      };
                  ] )
          | Nav.Ma_provider_key_remove_confirm { provider_account_id; _ } ->
              let typed =
                String.trim
                  (Model.modal_field_value ~key:"confirm_provider_account_id"
                     modal)
              in
              if not (String.equal typed provider_account_id) then
                set_modal_error
                  (Printf.sprintf "Type exact provider_account_id (%s) to confirm"
                     provider_account_id)
              else
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("개인 API 키 계정 삭제 중: " ^ provider_account_id)
                         ~en:("Removing personal key account: " ^ provider_account_id))
                    m
                , [
                    Cmd.Http_delete
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Delete_ma_setup_account_key { provider_account_id };
                      };
                  ] )
          | Nav.Ma_provider_verify_form { provider_account_id; _ } ->
              let model =
                String.trim
                  (Model.modal_field_value ~key:"ma_verify_model" modal)
              in
              if String.equal model "" then
                set_modal_error "Model name is required"
              else
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:
                           (Printf.sprintf "프로바이더 검증 요청 중 (%s · %s)..."
                              provider_account_id model)
                         ~en:
                           (Printf.sprintf "Verifying provider account (%s · %s)..."
                              provider_account_id model))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_setup_account_verify
                            { provider_account_id; model };
                      };
                  ] )
          | Nav.Ma_keeper_create_form -> (
              let raw_id = Model.modal_field_value ~key:"ma_keeper_id" modal in
              match Wire_personal_keepers.validate_keeper_id raw_id with
              | Error reason -> set_modal_error reason
              | Ok keeper_id ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("개인 키퍼 생성 중: " ^ keeper_id)
                           ~en:("Creating personal keeper: " ^ keeper_id))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req = Cmd.Post_auth_keeper_create { keeper_id };
                        };
                    ] ))
          | Nav.Ma_keeper_assign_form { keeper_id } -> (
              let raw_rt = Model.modal_field_value ~key:"ma_runtime_id" modal in
              match
                Wire_personal_keepers.validate_authz_id ~field:"runtime_id"
                  raw_rt
              with
              | Error reason -> set_modal_error reason
              | Ok runtime_id ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:
                             (Printf.sprintf "런타임 배정 중: %s -> %s" keeper_id
                                runtime_id)
                           ~en:
                             (Printf.sprintf "Assigning runtime: %s -> %s"
                                keeper_id runtime_id))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_auth_keeper_assign
                              { keeper_id; runtime_id };
                        };
                    ] ))
          | Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id } -> (
              match m.personal_keepers.turn_in_flight with
              | Some (tk, _) ->
                  let msg =
                    if String.equal tk keeper_id then
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "%s에 대한 턴이 이미 전송 중입니다 — 완료 후 다시 시도하세요"
                             keeper_id)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             keeper_id)
                    else
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "다른 키퍼(%s)의 턴이 전송 중입니다 — 완료 후 다시 시도하세요"
                             tk)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             tk)
                  in
                  ( Model.with_toast ~now ~level:Model.Toast_warning msg
                      {
                        m with
                        inline_modal =
                          Some { modal with error = Some (Say.resolve m.lang msg) };
                      }
                  , [] )
              | None -> (
                  let raw_msg =
                    Model.modal_field_raw_value ~key:"ma_turn_message" modal
                  in
                  match Wire_personal_keepers.validate_turn_message raw_msg with
                  | Error Wire_personal_keepers.Message_blank ->
                      set_modal_error "Message cannot be empty"
                  | Error
                      (Wire_personal_keepers.Message_too_long
                         { bytes; max_bytes }) ->
                      set_modal_error
                        (Printf.sprintf
                           "Message is too long (%d bytes; max %d bytes)" bytes
                           max_bytes)
                  | Ok message ->
                      let preview =
                        let s = Text_util.sanitize_single_line message in
                        Masc_tui_term.Grapheme.truncate_to_width ~max_width:60
                          ~ellipsis:"..." s
                      in
                      let personal_keepers =
                        Personal_keepers_store.start_turn_in_flight ~keeper_id
                          ~preview m.personal_keepers
                      in
                      ( close_with_inflight_toast
                          ~msg:
                            (Say.make
                               ~ko:("개인 키퍼에 전송 중: " ^ keeper_id)
                               ~en:("Sending turn to personal keeper: " ^ keeper_id))
                          { m with personal_keepers }
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_auth_keeper_turn
                                  { keeper_id; message;
                                    expected_conversation_id = Some expected_conversation_id };
                            };
                        ] ))) ))

let move_delta = function
  | Keymap.Up -> -1
  | Keymap.Down -> 1
  | Keymap.Page_up -> -10
  | Keymap.Page_down -> 10
  | Keymap.Home -> -100000
  | Keymap.End -> 100000
  | Keymap.Left | Keymap.Right -> 0

let estimated_viewport_rows (m : Model.t) =
  let rows = m.viewport.rows in
  match m.nav.overlay with
  | Some (Nav.Settings _) -> max 4 (rows - 10)
  | Some Nav.Incidents -> max 4 ((rows - 8) * 45 / 100)
  | Some
      ( Nav.Palette
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ ) ->
      max 4 (rows - 10)
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> max 4 (rows / 3)
      | Nav.Keepers -> max 4 (rows - 11)
      | Nav.Work -> (
          match m.work.active_tab with
          | Nav.Work_pipeline -> min 10 (max 4 (rows - 14))
          | Nav.Work_tasks | Nav.Work_schedules -> max 4 (rows - 14)
          | Nav.Work_inbox | Nav.Work_candle_scorecard | Nav.Work_harness ->
              max 4 (rows - 12))
      | Nav.Knowledge -> max 4 (rows - 14)
      | Nav.Runtime -> (
          match m.runtime.active_tab with
          | Nav.Runtime_efficiency_spend -> max 4 ((rows - 10) * 40 / 100)
          | Nav.Runtime_tools_usage -> max 4 (rows - 16)
          | Nav.Runtime_fusion
          | Nav.Runtime_connectors
          | Nav.Runtime_addons_browser ->
              max 4 (rows - 14)
          | Nav.Runtime_quotas_credits | Nav.Runtime_failover_lanes ->
              max 4 (rows - 11))
      | Nav.Infra -> max 4 (rows - 12))

let sync_runtime_companies_if_needed (m : Model.t) =
  match Observed.to_option m.fleet.keepers with
  | Some ks when ks <> [] -> Runtime_store.sync_keeper_companies ks m.runtime
  | Some _ | None -> m.runtime

let scroll_delta = function
  | Keymap.Up -> -1
  | Keymap.Down -> 1
  | Keymap.Page_up -> -10
  | Keymap.Page_down -> 10
  | Keymap.Home -> -100000
  | Keymap.End -> 100000
  | Keymap.Left | Keymap.Right -> 0

let ui_bp (m : Model.t) =
  Masc_tui_ui.Layout.classify_viewport ~cols:(max 0 m.viewport.cols)
    ~rows:(max 0 m.viewport.rows)

let ui_body_rect (m : Model.t) =
  Rect.make ~x:0 ~y:0 ~w:(Model.inner_body_width m)
    ~h:(Model.inner_body_height m)

let ui_card_inner (r : Rect.t) =
  if r.w >= 2 && r.h >= 2 then
    Rect.make ~x:(r.x + 1) ~y:(r.y + 1) ~w:(r.w - 2) ~h:(r.h - 2)
  else Rect.empty

let ui_pad_content ~bp ?(pad_y = 0) (r : Rect.t) =
  Masc_tui_ui.Card.pad_inner
    ~pad_x:(Masc_tui_ui.Layout.card_pad_x_for_width bp r.w)
    ~pad_y r

let markdown_max_scroll ~theme ~width ~height ?embeds text =
  if width <= 0 || height <= 0 then 0
  else
    let lines = Masc_tui_ui.Markdown.render_lines ~width ~theme ?embeds text in
    max 0 (List.length lines - height)

let parse_json_or_wrap_store ~key raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then `Assoc []
  else
    try Yojson.Safe.from_string trimmed
    with Yojson.Json_error _ -> `Assoc [ (key, `String raw) ]

let strip_trailing_colon_store s =
  let t = String.trim s in
  let len = String.length t in
  if len > 0 && Char.equal t.[len - 1] ':' then
    String.trim (String.sub t 0 (len - 1))
  else t

let max_embedded_json_bytes_store = 262_144
let max_embedded_json_attempts_store = 8

let extract_embedded_json_store s =
  let trimmed = String.trim s in
  let len = String.length trimmed in
  if len < 2 || len > max_embedded_json_bytes_store then None
  else
    let rec try_from attempts i =
      if i >= len || attempts >= max_embedded_json_attempts_store then None
      else if Char.equal trimmed.[i] '{' || Char.equal trimmed.[i] '[' then
        let candidate = String.sub trimmed i (len - i) in
        match Yojson.Safe.from_string candidate with
        | (`Assoc _ | `List _) as json ->
            let prefix =
              if i = 0 then ""
              else strip_trailing_colon_store (String.sub trimmed 0 i)
            in
            Some (prefix, json)
        | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
            try_from (attempts + 1) (i + 1)
        | exception Yojson.Json_error _ -> try_from (attempts + 1) (i + 1)
      else try_from attempts (i + 1)
    in
    try_from 0 0

let extract_embedded_json s =
  match extract_embedded_json_store s with
  | Some (prefix, json) ->
      let prefix_opt = if String.equal prefix "" then None else Some prefix in
      Some (prefix_opt, json)
  | None -> None

let ops_pad_content ~bp (r : Rect.t) =
  Masc_tui_ui.Card.pad_inner
    ~pad_x:(Masc_tui_ui.Layout.card_pad_x_for_width bp r.w)
    ~pad_y:0 r

let rejection_diff_row_count ~lang (v : Wire_work.verification_request) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let expected_lines =
    let c =
      List.map (fun s -> say ~ko:("계약: " ^ s) ~en:("Contract: " ^ s))
        v.completion_contract
    in
    let a =
      List.map (fun s -> say ~ko:("필수 산출물: " ^ s) ~en:("Required: " ^ s))
        v.required_artifacts
    in
    c @ a
  in
  let observed_lines =
    let ev =
      if v.submitted_evidence = [] then
        [ say ~ko:"제출된 증거: 없음" ~en:"Submitted evidence: none" ]
      else
        List.map (fun s -> say ~ko:("증거: " ^ s) ~en:("Evidence: " ^ s))
          v.submitted_evidence
    in
    let err =
      match v.evidence_projection_error with
      | Some e -> [ say ~ko:("증거 투영 오류: " ^ e) ~en:("Evidence gap: " ^ e) ]
      | None -> []
    in
    let critique =
      match v.review_observation with
      | Some obs when not (String.equal (String.trim obs.detail) "") ->
          [
            Printf.sprintf "%s (%s): %s"
              (say ~ko:"검증자 판정" ~en:"Verifier")
              obs.actor obs.detail;
          ]
      | Some _ | None -> []
    in
    ev @ err @ critique
  in
  let before = String.concat "\n" expected_lines in
  let after = String.concat "\n" observed_lines in
  List.length (Masc_tui_ui.Diff.rows ~before ~after)

let evidence_checklist_row_count (v : Wire_work.verification_request) =
  List.length v.required_artifacts
  + List.length v.submitted_evidence
  + if Option.is_some v.evidence_projection_error then 1 else 0

let json_of_goal_store (g : Wire_work.goal) : Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let crit =
    match g.criterion_verdict with
    | Wire_work.Criterion_pending -> `String "pending"
    | Wire_work.Criterion_valid -> `String "valid"
    | Wire_work.Criterion_invalid r -> `Assoc [ ("invalid", `String r) ]
    | Wire_work.Criterion_unavailable r -> `Assoc [ ("unavailable", `String r) ]
  in
  `Assoc
    [
      ("id", `String g.id);
      ("title", `String g.title);
      ("phase", `String (Wire_work.goal_phase_to_string g.phase));
      ("priority", `Int g.priority);
      ("due_date", opt_s g.due_date);
      ("measure", `String g.measure);
      ("procedure", `String g.procedure);
      ("criterion_revision", opt_s g.criterion_revision);
      ("criterion_verdict", crit);
      ("last_review_note", opt_s g.last_review_note);
    ]

let json_of_task_store (tk : Wire_work.task) : Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let st_json =
    match tk.status with
    | Wire_work.Todo -> `Assoc [ ("state", `String "Todo") ]
    | Wire_work.Claimed { assignee; claimed_at } ->
        `Assoc
          [
            ("state", `String "Claimed");
            ("assignee", `String assignee);
            ("claimed_at", `String claimed_at);
          ]
    | Wire_work.InProgress { assignee; started_at } ->
        `Assoc
          [
            ("state", `String "InProgress");
            ("assignee", `String assignee);
            ("started_at", `String started_at);
          ]
    | Wire_work.AwaitingVerification
        { assignee; started_at; submitted_at; verification_id } ->
        `Assoc
          [
            ("state", `String "AwaitingVerification");
            ("assignee", `String assignee);
            ("started_at", `String started_at);
            ("submitted_at", `String submitted_at);
            ("verification_id", `String verification_id);
          ]
    | Wire_work.Done { assignee; completed_at; notes } ->
        `Assoc
          [
            ("state", `String "Done");
            ("assignee", `String assignee);
            ("completed_at", `String completed_at);
            ("notes", opt_s notes);
          ]
    | Wire_work.Cancelled { cancelled_by; cancelled_at; reason } ->
        `Assoc
          [
            ("state", `String "Cancelled");
            ("cancelled_by", `String cancelled_by);
            ("cancelled_at", `String cancelled_at);
            ("reason", opt_s reason);
          ]
  in
  let gl_json =
    match tk.goal_link with
    | Wire_work.Unlinked -> `Null
    | Wire_work.Linked gid -> `String gid
  in
  `Assoc
    [
      ("id", `String tk.id);
      ("title", `String tk.title);
      ("priority", `Int tk.priority);
      ("goal_id", gl_json);
      ("status", st_json);
      ("description", opt_s tk.description);
    ]

let json_of_verification_store (v : Wire_work.verification_request) :
    Yojson.Safe.t =
  let opt_s = function Some s -> `String s | None -> `Null in
  let obs_json =
    match v.review_observation with
    | None -> `Null
    | Some obs ->
        `Assoc
          [
            ("state", `String "observed");
            ("actor", `String obs.actor);
            ("detail", `String obs.detail);
          ]
  in
  `Assoc
    [
      ("request_id", `String v.request_id);
      ("task_id", `String v.task_id);
      ("task_title", `String v.task_title);
      ("submitted_by", `String v.submitted_by);
      ( "completion_contract"
      , `List (List.map (fun s -> `String s) v.completion_contract) );
      ( "required_artifacts"
      , `List (List.map (fun s -> `String s) v.required_artifacts) );
      ( "submitted_evidence"
      , `List (List.map (fun s -> `String s) v.submitted_evidence) );
      ("evidence_projection_error", opt_s v.evidence_projection_error);
      ("review_observation", obs_json);
    ]

let split_dive_with_json_store ~bp ~(model : Model.t) ~(show_raw_json : bool)
    (rect : Rect.t) =
  if show_raw_json && rect.w >= 88 then
    let ratio =
      Model.effective_split_ratio_for_width ~total_w:rect.w ~base:0.58 model
    in
    match
      Masc_tui_ui.Layout.split_h_bp bp rect
        [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ l; r ] -> (l, r)
    | _ -> (rect, Rect.empty)
  else if show_raw_json then (Rect.empty, rect)
  else (rect, Rect.empty)

let json_card_max_scroll ~bp ~max_depth (json_card_rect : Rect.t)
    (json : Yojson.Safe.t) =
  let inner = ui_card_inner json_card_rect in
  if Rect.is_empty inner then 0
  else
    let content = ops_pad_content ~bp inner in
    if Rect.is_empty content then 0
    else
      let lines =
        Masc_tui_ui.Json_tree.flatten ~max_depth ~redact_secrets:true json
      in
      max 0 (List.length lines - content.h)

let json_of_metrics_store (m : Wire_infra.tool_metrics_24h) : Yojson.Safe.t =
  let opt_float obs =
    match Observed.to_option obs with Some f -> `Float f | None -> `Null
  in
  let fc = m.failure_classes in
  `Assoc
    [
      ("calls", `Int m.calls);
      ("failures", `Int m.failures);
      ("failure_unclassified", `Int m.failure_unclassified);
      ("p50_ms", opt_float m.p50_ms);
      ("p95_ms", opt_float m.p95_ms);
      ("max_ms", opt_float m.max_ms);
      ( "failure_classes"
      , `Assoc
          [
            ("dependency_unavailable", `Int fc.dependency_unavailable);
            ("runtime_failure", `Int fc.runtime_failure);
            ("policy_rejection", `Int fc.policy_rejection);
            ("workflow_rejection", `Int fc.workflow_rejection);
            ("operator_cancelled", `Int fc.operator_cancelled);
          ] );
    ]

type sandbox_entry_info = {
  backend_rows : int;
  json : Yojson.Safe.t;
}

let sandbox_entry_info_of_detail ~sandboxes
    (detail : Wire_infra.keeper_sandbox_detail) : sandbox_entry_info =
  match detail with
  | Wire_infra.Sandbox_microvm g ->
      {
        backend_rows = 5;
        json =
          `Assoc
            [
              ("keeper", `String g.keeper);
              ("backend", `String g.backend);
              ("guest_name", `String g.guest_name);
              ("presence", `String g.presence);
              ("socket", `String "socket");
              ("shim_parity", `String "shim");
              ("network_mode", `String "net");
              ("volume", `String "vol");
              ("metrics_24h", json_of_metrics_store g.metrics_24h);
            ];
      }
  | Wire_infra.Sandbox_ssh_keeper { session = ks; pool = embedded_pool } ->
      let pool_opt =
        match embedded_pool with
        | Some _ as p -> p
        | None -> (
            match sandboxes with
            | Some (s : Wire_infra.sandboxes_snapshot) ->
                List.find_opt
                  (fun (p : Wire_infra.ssh_pool) ->
                    List.exists
                      (fun (s_ks : Wire_infra.ssh_keeper_session) ->
                        String.equal s_ks.keeper ks.keeper)
                      p.keeper_sessions)
                  s.ssh_pools
            | None -> None)
      in
      let pool_name, host, port, unix_user, remote_root =
        match pool_opt with
        | Some p -> (p.pool_name, p.host, p.port, p.unix_user, p.remote_root)
        | None -> ("remote_ssh", "remote", 22, ks.keeper, "/")
      in
      let has_dispatch =
        match ks.last_dispatch with `Assoc (_ :: _) -> true | _ -> false
      in
      {
        backend_rows = 5 + if has_dispatch then 1 else 0;
        json =
          `Assoc
            [
              ("keeper", `String ks.keeper);
              ("pool", `String pool_name);
              ("host", `String host);
              ("port", `Int port);
              ("unix_user", `String unix_user);
              ("remote_root", `String remote_root);
              ("last_dispatch", ks.last_dispatch);
              ("metrics_24h", json_of_metrics_store ks.metrics_24h);
            ];
      }
  | Wire_infra.Sandbox_ssh_unbound u ->
      {
        backend_rows = 3 + if Option.is_some u.remote_endpoint then 1 else 0;
        json =
          `Assoc
            [
              ("keeper", `String u.keeper);
              ("backend", `String u.backend);
              ("binding_state", `String u.binding_state);
              ( "remote_endpoint"
              , match u.remote_endpoint with Some ep -> `String ep | None -> `Null );
              ("metrics_24h", json_of_metrics_store u.metrics_24h);
            ];
      }
  | Wire_infra.Sandbox_docker d ->
      {
        backend_rows = 2;
        json =
          `Assoc
            [
              ("keeper", `String d.keeper);
              ("backend", `String d.backend);
              ("network_mode", `String "net");
              ("metrics_24h", json_of_metrics_store d.metrics_24h);
            ];
      }

let sandbox_entry_info_for_keeper ~use_keeper_detail ~keeper
    (inf : Infra_store.t) : sandbox_entry_info option =
  let sandboxes = Observed.to_option inf.sandboxes in
  let from_detail =
    if not use_keeper_detail then None
    else
      Option.map
        (fun ((resp : Wire_infra.keeper_sandbox_response), _) ->
          sandbox_entry_info_of_detail ~sandboxes resp.sandbox)
        (Infra_store.keeper_sandbox_detail (Infra_store.keeper_sandbox_read_for ~keeper inf))
  in
  match from_detail with
  | Some _ as found -> found
  | None -> (
      match sandboxes with
      | None -> None
      | Some s -> (
          match
            List.find_opt
              (fun (g : Wire_infra.microvm_guest) -> String.equal g.keeper keeper)
              s.microvm_guests
          with
          | Some g ->
              Some
                (sandbox_entry_info_of_detail ~sandboxes
                   (Wire_infra.Sandbox_microvm g))
          | None -> (
              let ssh_bound =
                List.find_map
                  (fun (p : Wire_infra.ssh_pool) ->
                    List.find_map
                      (fun (ks : Wire_infra.ssh_keeper_session) ->
                        if String.equal ks.keeper keeper then Some (p, ks)
                        else None)
                      p.keeper_sessions)
                  s.ssh_pools
              in
              match ssh_bound with
              | Some (p, ks) ->
                  Some
                    (sandbox_entry_info_of_detail ~sandboxes
                       (Wire_infra.Sandbox_ssh_keeper
                          { session = ks; pool = Some p }))
              | None -> (
                      match
                        List.find_opt
                          (fun (u : Wire_infra.ssh_unbound_keeper) ->
                            String.equal u.keeper keeper)
                          s.ssh_unbound_keepers
                      with
                      | Some u ->
                          Some
                            (sandbox_entry_info_of_detail ~sandboxes
                               (Wire_infra.Sandbox_ssh_unbound u))
                      | None -> (
                          match
                            List.find_opt
                              (fun (d : Wire_infra.docker_keeper) ->
                                String.equal d.keeper keeper)
                              s.docker_keepers
                          with
                          | Some d ->
                              Some
                                (sandbox_entry_info_of_detail ~sandboxes
                                   (Wire_infra.Sandbox_docker d))
                          | None -> None)))))

let sandbox_inspector_rem_rows ~inner_h (info : sandbox_entry_info) =
  let band_h = if inner_h >= 8 then 2 else 1 in
  let content_h = max 0 (inner_h - band_h) in
  let spacer_rows = if content_h >= 17 then 3 else 0 in
  max 0 (content_h - (6 + spacer_rows + info.backend_rows))

let help_max_scroll (m : Model.t) =
  let modal_w = min (max 0 (m.viewport.cols - 4)) 128 in
  let modal_h = min (max 0 (m.viewport.rows - 4)) 28 in
  let inner_w = if modal_w >= 2 && modal_h >= 2 then modal_w - 2 else 0 in
  let inner_h = if modal_w >= 2 && modal_h >= 2 then modal_h - 2 else 0 in
  if inner_w <= 0 || inner_h <= 0 then 0
  else
    let pad_x = if inner_w >= 72 then 2 else 1 in
    let content_w = max 0 (inner_w - (2 * pad_x)) in
    let tui_lbl = Model.tui_build_label m in
    let server_lbl = Model.server_build_label m in
    let has_build_bar =
      ((not (String.equal tui_lbl "")) || Option.is_some server_lbl)
      && inner_h >= 4
    in
    let header_h =
      if not has_build_bar then 0 else if inner_h >= 6 then 2 else 1
    in
    let content_h = max 1 (inner_h - header_h) in
    let compact_count (grp : Keymap.help_group) =
      1 + List.length grp.entries + 1
    in
    let groups =
      Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang:m.lang
    in
    let is_left_cat = function
      | Keymap.Cat_navigation | Keymap.Cat_actions -> true
      | Keymap.Cat_overlays | Keymap.Cat_composer | Keymap.Cat_approval -> false
    in
    let left_lines =
      List.fold_left
        (fun acc (g : Keymap.help_group) ->
          if is_left_cat g.category then acc + compact_count g else acc)
        0 groups
    in
    let right_lines =
      List.fold_left
        (fun acc (g : Keymap.help_group) ->
          if not (is_left_cat g.category) then acc + compact_count g else acc)
        0 groups
    in
    let total =
      if content_w >= 72 then max left_lines right_lines
      else left_lines + right_lines
    in
    max 0 (total - content_h)

let btw_max_scroll (m : Model.t) =
  let body_opt =
    match m.drafts.btw with
    | Drafts.Btw_streaming { buffer; _ } -> Some buffer
    | Drafts.Btw_answered { reply; _ } -> Some reply
    | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_failed _ -> None
  in
  match body_opt with
  | None -> 0
  | Some body ->
      let overlay_h = max 0 (m.viewport.rows - 2) in
      let w = min (max 0 (m.viewport.cols - 4)) 84 in
      let desired_h =
        min (max 13 (overlay_h * 65 / 100)) (max 7 (overlay_h - 4))
      in
      let h = min (max 0 (overlay_h - 2)) desired_h in
      let inner_w = if w >= 2 && h >= 2 then w - 2 else 0 in
      let inner_h = if w >= 2 && h >= 2 then h - 2 else 0 in
      if inner_w <= 0 || inner_h < 3 then 0
      else
        let pad_x = if inner_w >= 48 then 2 else 1 in
        let padded_w = max 1 (inner_w - (2 * pad_x)) in
        let md_h = max 1 (inner_h - 2) in
        let theme = Theme.of_preset m.theme_preset in
        let scrubbed = Chat_transcript.scrub_secrets_in_text body in
        markdown_max_scroll ~theme ~width:padded_w ~height:md_h scrubbed

let queue_intro_rows (m : Model.t) ~keeper =
  let overview_rows =
    match Chat_transcript.keeper_work_overview ~model:m ~keeper with
    | [] -> 0
    | rows -> List.length rows + 2
  in
  let attention = Attention.count m.attention in
  let attention_rows = if attention > 0 then attention + 3 else 0 in
  overview_rows + attention_rows

type queue_run_next = {
  keeper : string;
  request_id : string;
  body : string;
  interrupt_token : string option;
}

let queue_run_next_target (m : Model.t) =
  if m.nav.queue_scroll_offset <> 0
     || Model.equal_breakpoint m.breakpoint Model.Micro
     || not (Option.equal Nav.equal_overlay m.nav.overlay
               (Some (Nav.Queue_context Nav.Drawer_queue)))
  then None
  else Option.bind (Model.target_keeper m) (fun keeper ->
      let queue = Fleet_store.chat_queue_for ~keeper m.fleet in
      let body_height = Int.min 24 (m.viewport.rows - 4) - 4 in
      let queue_header = if Option.is_some queue.running_batch then 2 else 1 in
      (* The convenience key applies exclusively to a confirmed queued row. *)
      (match queue.read, queue.operations with
       | Observed.Value { freshness = Observed.Fresh; _ },
         { id; state = Keeper_chat_operation.State_name.Queued; message = Some body; _ } :: _
         when queue_intro_rows m ~keeper + queue_header < body_height
              && not (String.equal (String.trim body) "") ->
           let request_id = Keeper_chat_operation.Operation_id.to_string id in
           let owns_request =
             Drafts.pending_txs_for_keeper ~keeper m.drafts
             |> List.exists (fun (tx : Drafts.pending_message) ->
                    match tx.state with
                    | Drafts.Queued ->
                        Option.equal String.equal tx.operation_id (Some request_id)
                        && String.equal tx.body body
                    | Drafts.Sending | Drafts.Pending_processing | Drafts.Confirming_delivery
                    | Drafts.Interrupting | Drafts.Delivered | Drafts.No_operation_record
                    | Drafts.Failed_retryable _ -> false)
           in
           if not owns_request then None
           else
             let interrupt_token =
               match m.fleet.turns with
               | Observed.Value { freshness = Observed.Fresh; data; _ } ->
                   List.find_map (fun (row : Wire_fleet.keeper_turn_row) ->
                     if not (String.equal keeper row.keeper_name) then None
                     else match row.state with
                       | Wire_fleet.Turn_active turn ->
                           if Fleet_store.is_turn_interrupting ~keeper
                                ~interrupt_token:turn.interrupt_token m.fleet
                           then None
                           else Some turn.interrupt_token
                       | Wire_fleet.Turn_idle | Wire_fleet.Turn_unavailable _ -> None)
                     data
               | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _
               | Observed.Absent | Observed.Unreported | Observed.Failed _ -> None
             in
             Some { keeper; request_id; body; interrupt_token }
       | _ -> None) [@warning "-4"])

let queue_context_max_scroll (m : Model.t) tab =
  let modal_h = min (max 0 (m.viewport.rows - 4)) 24 in
  let inner_h = if modal_h >= 2 then modal_h - 2 else 0 in
  let body_h = max 1 (inner_h - 2) in
  let keeper =
    match resolve_target_keeper m with
    | Some k -> k
    | None -> Drafts.target_keeper_key m.drafts
  in
  let total_rows =
    match tab with
    | Nav.Drawer_queue ->
        let queue, txs = Model.drawer_queue ~keeper m in
        let server_rows =
          List.fold_left (fun rows (op : Wire_fleet.chat_operation) ->
            rows + if Option.is_some op.batch_execution_id then 2 else 1)
            0 queue.operations
        in
        let local_rows =
          List.fold_left (fun rows (tx : Drafts.pending_message) ->
            rows + if Option.is_some tx.batch_execution_id then 2 else 1)
            0 txs
        in
        let others = Drafts.other_keepers_draft_count m.drafts in
        let running_rows = if Option.is_some queue.running_batch then 1 else 0 in
        queue_intro_rows m ~keeper + running_rows + 1 + server_rows
        + (if txs = [] then 0 else 1 + local_rows)
        + 3 + (if others > 0 then 1 else 0)
    | Nav.Drawer_schedules -> List.length (Work_store.schedules_list m.work)
    | Nav.Drawer_context ->
        let keeper_opt = Fleet_store.find_keeper ~name:keeper m.fleet in
        let ctx_st =
          Keeper_context_store.get_keeper ~keeper m.keeper_context
        in
        let eff_row =
          match Observed.to_option m.runtime.efficiency with
          | None -> None
          | Some eff ->
              List.find_opt
                (fun (r : Wire_runtime.keeper_efficiency_row) ->
                  String.equal r.keeper keeper)
                eff.keepers
        in
        let turn_entry = Keeper_context_store.selected_turn_entry ctx_st in
        let r = ref 0 in
        (match Observed.to_option ctx_st.turn_records, turn_entry with
        | Some _, Some _ -> r := !r + 1
        | _ -> ());
        (* Ratio gauge + spacer *)
        r := !r + 3;
        (* Cache bar / fallback turn composition *)
        (match eff_row with
        | Some _ -> r := !r + 4
        | None -> r := !r + (if Option.is_some turn_entry then 3 else 1));
        if Option.is_some keeper_opt then r := !r + 1;
        if Option.is_some eff_row && Option.is_some turn_entry then r := !r + 3;
        if Option.is_some (Keeper_context_store.cache_outcome_for_selected_turn ctx_st)
        then r := !r + 1;
        if Option.is_some (Observed.to_option ctx_st.next_request) then
          r := !r + 1;
        (* Spacer + turn history section *)
        r := !r + 1;
        (match Fleet_store.turn_records_for ~keeper m.fleet with
        | Observed.Value { data; _ } ->
            let measured =
              List.filter_map Wire_fleet.turn_record_context_fill data.rows
            in
            r := !r + 1 + (if measured = [] then 1 else 2)
            + if data.skipped_rows > 0 then 1 else 0
        | Observed.Loading _ | Observed.Failed _ | Observed.Absent
        | Observed.Unreported ->
            r := !r + 1);
        (* Spacer + compaction facts *)
        r := !r + 2;
        !r
  in
  max 0 (total_rows - body_h)

(* The Markdown area of the loaded page in the wiki card, where
   [Screen_knowledge.draw_wiki_preview] draws it; [None] when the title band
   fills the card. *)
let wiki_page_markdown_rect ~bp (frame : Wiki_card_layout.frame) =
  Wiki_card_layout.page bp ~inline_rail:frame.inline_rail
    (Masc_tui_ui.Card.inner_rect frame.preview)
  |> Wiki_card_layout.page_markdown

let wiki_preview_max_scroll ~bp ~theme ~lang (frame : Wiki_card_layout.frame)
    (k : Knowledge_store.t) =
  let inner = Masc_tui_ui.Card.inner_rect frame.preview in
  if Rect.is_empty inner then 0
  else
    let sel_summary = Knowledge_store.selected_wiki_page k in
    let page_detail =
      Option.bind (Knowledge_store.selected_wiki_slug k) (fun slug ->
        Observed.to_option (Knowledge_store.wiki_page_for ~slug k))
    in
    let max_scroll_in ?embeds (r : Rect.t) text =
      markdown_max_scroll ~theme ~width:r.w ~height:r.h ?embeds text
    in
    match page_detail with
    | Some d -> (
        match wiki_page_markdown_rect ~bp frame with
        | Some r ->
            max_scroll_in ~embeds:(Knowledge_store.wiki_markdown_embeds ~lang k d) r
              d.body_markdown
        | None -> 0)
    | None -> (
        match sel_summary with
        | Some s ->
            max_scroll_in (Wiki_card_layout.summary bp inner).markdown s.summary
        | None -> 0)

let wrap_lines ~width text =
  Chat_transcript.wrap_plain_lines ~width:(max 1 width) text

let wrap_prefixed_lines = Chat_transcript.wrap_prefixed_lines

type line_tone =
  | Line_plain
  | Line_selected
  | Line_section
  | Line_ok
  | Line_warn
  | Line_error
  | Line_accent

type styled_line = {
  tone : line_tone;
  text : string;
}

let styled_line ?(tone = Line_plain) text = { tone; text }

let fusion_detail_lines ~width (m : Model.t) ~run_id : styled_line list =
  let w = max 1 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_wrapped prefix text =
    List.iter push (wrap_prefixed_lines ~width:w ~prefix text)
  in
  let detail_opt = Runtime_store.fusion_detail_for ~run_id m.runtime in
  let registry_run =
    Option.bind (Observed.to_option m.runtime.fusion_runs)
      (List.find_opt
         (fun (r : Wire_runtime.fusion_run) -> String.equal r.run_id run_id))
  in
  let run_opt =
    let listed_run () =
      List.find_opt
        (fun (r : Wire_runtime.fusion_run) -> String.equal r.run_id run_id)
        (Runtime_store.filtered_fusion_runs m.runtime)
    in
    match registry_run with
    | Some ({ status = (Wire_runtime.Fusion_completed | Wire_runtime.Fusion_failed _); _ } as run) ->
        Some run
    | Some ({ status = Wire_runtime.Fusion_running; _ } as run) ->
        (match detail_opt with
        | Some { run = ({ status = (Wire_runtime.Fusion_completed | Wire_runtime.Fusion_failed _); _ } as terminal); _ } ->
            Some terminal
        | Some { run = { status = Wire_runtime.Fusion_running; _ }; _ }
        | None -> Some run)
    | None ->
        (match listed_run () with
        | Some _ as observed -> observed
        | None -> Option.map (fun (d : Wire_runtime.fusion_run_detail) -> d.run) detail_opt)
  in
  (match m.runtime.fusion_replay with
  | Some (Wire_runtime.Replay_incomplete { reason; lines_read; malformed_lines }) ->
      push ~tone:Line_warn
        (Printf.sprintf "[REPLAY WARNING] incomplete (%s) · %d lines · %d malformed"
           reason lines_read malformed_lines)
  | Some (Wire_runtime.Replay_complete { malformed_lines; dropped_running; _ })
    when malformed_lines > 0 || dropped_running > 0 ->
      push ~tone:Line_warn
        (Printf.sprintf "[REPLAY NOTICE] %d malformed · %d dropped running"
           malformed_lines dropped_running)
  | Some (Wire_runtime.Replay_complete _ | Wire_runtime.Replay_not_replayed | Wire_runtime.Replay_absent)
  | None -> ());
  (match run_opt with
  | None -> push ("Run " ^ run_id ^ " (loading...)")
  | Some r ->
      let st =
        match r.status with
        | Wire_runtime.Fusion_running ->
            (match (registry_run, m.freshness.observer) with
            | Some _, Health.Live _ when not (Observed.is_stale m.runtime.fusion_runs) ->
                "running"
            | None, Health.Live _
            | Some _, Health.Live _
            | (None | Some _),
              (Health.Connecting | Health.Reconnecting _ | Health.Stale _
              | Health.Disconnected _ | Health.Workspace_mismatch _) ->
                "running (last observed)")
        | Wire_runtime.Fusion_completed -> "completed"
        | Wire_runtime.Fusion_failed { code; error } ->
            Printf.sprintf "failed (%s: %s)" code
              (Chat_transcript.scrub_secrets_in_text error)
      in
      push
        (Printf.sprintf "Run: %s · Keeper: %s · Preset: %s · Topology: %s"
           r.run_id r.keeper r.preset
           (Wire_runtime.fusion_topology_to_string r.topology));
      (match r.status with
      | Wire_runtime.Fusion_running ->
          push (Printf.sprintf "Status: %s · Stage: %s" st r.stage)
      | Wire_runtime.Fusion_completed | Wire_runtime.Fusion_failed _ ->
          push_wrapped "Status: " st;
          Option.iter
            (fun finished ->
              if finished >= r.started_at_unix then
                push
                  ("Duration: "
                   ^ Format_val.format_duration_s (finished -. r.started_at_unix)))
            r.finished_at_unix);
      Option.iter
        (fun dec -> push ("Decision: " ^ Chat_transcript.scrub_secrets_in_text dec))
        r.decision;
      Option.iter
        (fun sum -> push_wrapped "Summary: " (Chat_transcript.scrub_secrets_in_text sum))
        r.summary);
  let evidence_post_opt, reloaded_board_post =
    let detail_post_opt =
      match detail_opt with
      | Some { evidence = Wire_runtime.Evidence_recorded p; _ } -> Some p
      | Some
          {
            evidence = Wire_runtime.Evidence_pending | Wire_runtime.Evidence_absent;
            _;
          }
      | None -> None
    in
    let linked_post_id_opt =
      match detail_post_opt with
      | Some p when not (String.equal (String.trim p.post_id) "") ->
          Some p.post_id
      | Some _ | None ->
          Option.map
            (fun (h : Wire_runtime.fusion_historical_evidence) -> h.post_id)
            (Runtime_store.historical_evidence_for_run ~run_id m.runtime)
    in
    let reloaded_opt =
      Option.bind linked_post_id_opt (fun post_id ->
          Runtime_store.fusion_board_evidence_for ~post_id m.runtime)
    in
    match reloaded_opt with
    | Some p -> (Some p, true)
    | None -> (detail_post_opt, false)
  in
  (match detail_opt, evidence_post_opt with
  | _, Some ev ->
      push ~tone:Line_section
        "Pipeline: Question -> Panel -> Judge -> Evidence";
      push
        (Printf.sprintf "Board Evidence: %s (%s)%s" ev.post_id ev.title
           (if reloaded_board_post then " [board]" else ""));
      Option.iter
        (fun q -> push_wrapped "Question: " (Chat_transcript.scrub_secrets_in_text q))
        ev.question;
      if ev.panel <> [] then (
        push ~tone:Line_section
          (Printf.sprintf "Panel (%d)" (List.length ev.panel));
        List.iter
          (fun (pe : Wire_runtime.fusion_panel_entry) ->
            let st, tone =
              match pe.status with
              | `Answered -> ("OK", Line_ok)
              | `Failed -> ("FAIL", Line_error)
            in
            let toks =
              match pe.input_tokens, pe.output_tokens with
              | Some i, Some o -> Printf.sprintf " (%di/%do tok)" i o
              | _ -> ""
            in
            push ~tone (Printf.sprintf "  [%s] %s%s" st pe.model toks);
            (match pe.answer with
            | Some a when not (String.equal (String.trim a) "") ->
                push_wrapped "    " (Chat_transcript.scrub_secrets_in_text a)
            | Some _ | None -> ());
            match pe.reason_code, pe.reason_detail with
            | Some c, Some d ->
                push_wrapped ("    err(" ^ c ^ "): ")
                  (Chat_transcript.scrub_secrets_in_text d)
            | Some c, None -> push ("    err: " ^ c)
            | None, Some d ->
                push_wrapped "    err: " (Chat_transcript.scrub_secrets_in_text d)
            | None, None -> ())
          ev.panel);
      if ev.seat_routes <> [] then (
        push ~tone:Line_section
          (Printf.sprintf "Seat Routing (%d)"
             (List.length ev.seat_routes));
        List.iter
          (fun (sr : Wire_runtime.fusion_seat_route) ->
            let ans = Option.value ~default:"-" sr.answered_by in
            let role =
              match sr.judge_role with Some r -> "/" ^ r | None -> ""
            in
            push
              (Printf.sprintf "  %s%s [%s] route=%s -> %s" sr.phase role sr.seat
                 sr.route ans);
            List.iter
              (fun (att : Wire_runtime.fusion_seat_attempt) ->
                push_wrapped
                  (Printf.sprintf "    fallback fail %s [%s]: " att.runtime
                     att.code)
                  (Chat_transcript.scrub_secrets_in_text att.detail))
              sr.failed_attempts)
          ev.seat_routes);
      push ~tone:Line_section "Judge Synthesis";
      (match ev.judge_status, ev.judge_decision with
      | Some st, Some dec ->
          push (Printf.sprintf "  status=%s · decision=%s" st dec)
      | Some st, None -> push ("  status=" ^ st)
      | None, Some dec -> push ("  decision=" ^ dec)
      | None, None -> ());
      Option.iter
        (fun f -> push_wrapped "  failure: " (Chat_transcript.scrub_secrets_in_text f))
        ev.judge_failure;
      Option.iter
        (fun s -> push_wrapped "  synthesis: " (Chat_transcript.scrub_secrets_in_text s))
        ev.judge_synthesis;
      Option.iter
        (fun a -> push_wrapped "  resolved: " (Chat_transcript.scrub_secrets_in_text a))
        ev.judge_resolved_answer;
      if ev.judges <> [] then
        List.iter
          (fun (j : Wire_runtime.fusion_judge_node) ->
            let el =
              match j.elapsed_s with
              | Some s -> Printf.sprintf " %.1fs" s
              | None -> ""
            in
            let to_s =
              match j.timed_out with Some true -> " TIMEOUT" | _ -> ""
            in
            push
              (Printf.sprintf "  judge[%s] %s: %s (%di/%do%s%s)" j.role
                 j.identity j.status j.input_tokens j.output_tokens el to_s);
            Option.iter
              (fun s -> push_wrapped "    " (Chat_transcript.scrub_secrets_in_text s))
              j.synthesis;
            Option.iter
              (fun e -> push_wrapped "    err: " (Chat_transcript.scrub_secrets_in_text e))
              j.error)
          ev.judges;
      (match ev.tool_trace with
      | Some tr ->
          push ~tone:Line_section
            (Printf.sprintf "Tool Trace (%s · %d events · %d dropped)"
               tr.status tr.events_count tr.dropped_events);
          if tr.observed_actors <> [] then
            push ("  actors: " ^ String.concat ", " tr.observed_actors);
          List.iter
            (fun g -> push ("  gap: " ^ Chat_transcript.scrub_secrets_in_text g))
            tr.gaps;
          List.iter
            (fun (event : Wire_runtime.fusion_tool_event_preview) ->
              push ("  · " ^ Chat_transcript.scrub_secrets_in_text event.summary);
              Option.iter
                (fun (output : Wire_runtime.fusion_tool_output_preview) ->
                  push_wrapped "    " (Chat_transcript.scrub_secrets_in_text output.text);
                  if output.truncated then push "    (output preview truncated)")
                event.output)
            tr.events_preview
      | None -> ());
      if
        ev.panel = []
        && Option.is_none ev.judge_synthesis
        && not (String.equal (String.trim ev.body) "")
      then (
        push ~tone:Line_section "Board Body";
        List.iter (fun ln -> push ln)
          (wrap_lines ~width:w (Chat_transcript.scrub_secrets_in_text ev.body)))
  | Some { evidence = Wire_runtime.Evidence_pending; _ }, None ->
      push "Evidence: Board publication pending"
  | Some { evidence = Wire_runtime.Evidence_absent; _ }, None -> (
      match Runtime_store.historical_evidence_for_run ~run_id m.runtime with
      | Some hist ->
          push
            (Printf.sprintf
               "Historical Board Evidence available: %s (%s) — press [e] or \
                [Enter] to load"
               hist.post_id hist.title)
      | None -> push "Evidence: absent")
  | Some { evidence = Wire_runtime.Evidence_recorded _; _ }, None
  | None, None ->
      ());
  List.rev !lines

let harness_verdict_detail_lines ~width (m : Model.t) : styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let say ~ko ~en = Say.resolve m.lang (Say.make ~ko ~en) in
  (match m.work.harness_read with
  | Observed.Failed { reason; _ } ->
      let reason = Chat_transcript.scrub_secrets_in_text reason in
      push_all
        (wrap_lines ~width:w
           (say ~ko:("조회 실패 · [r] 다시 읽기 · " ^ reason)
              ~en:("Read failed · [r] retry · " ^ reason)))
  | Observed.Loading _ | Observed.Value _ | Observed.Absent
  | Observed.Unreported -> ());
  let sample = Observed.to_option m.work.harness_health in
  Option.iter
    (fun (hh : Wire_work.harness_health) ->
      let old = Observed.is_stale m.work.harness_health in
      let label =
        if old then say ~ko:"이전 표본" ~en:"Last sample"
        else say ~ko:"최근 표본" ~en:"Recent sample"
      in
      let age =
        if hh.generated_at <= 0. || m.freshness.last_wall_unix <= 0. then
          say ~ko:"수집 시각 미보고" ~en:"sample time unavailable"
        else
          let elapsed =
            Float.max 0. (m.freshness.last_wall_unix -. hh.generated_at)
            |> Format_val.format_duration_s
          in
          say ~ko:(elapsed ^ " 전 수집") ~en:("collected " ^ elapsed ^ " ago")
      in
      let n = List.length hh.recent_verdicts in
      let unreadable = hh.unreadable_verdicts_count in
      let counts =
        say
          ~ko:(Printf.sprintf "%d건 수신 · %d건 읽기 실패" n unreadable)
          ~en:(Printf.sprintf "%d received · %d unreadable" n unreadable)
      in
      push_all (wrap_lines ~width:w (label ^ " · " ^ age ^ " · " ^ counts)))
    sample;
  (match Work_store.selected_harness_verdict m.work with
  | None -> push "No harness verdict selected."
  | Some v ->
      push (Printf.sprintf "Task: %s (%s)" v.task_title v.task_id);
      push (Printf.sprintf "Keeper: %s · Gate: %s" v.agent_name v.gate);
      push
        (Printf.sprintf "Verdict: %s · Evaluator: %s" v.verdict
           v.evaluator_runtime);
      (match v.fallback_reason with
      | Some r ->
          push_all
            (wrap_lines ~width:w
               ("Fallback reason: " ^ Chat_transcript.scrub_secrets_in_text r))
      | None -> push "Fallback reason: none");
      let hash_valid = Wire_work.is_valid_notes_hash v.notes_hash in
      push ~tone:(if hash_valid then Line_ok else Line_warn)
        (Printf.sprintf "notes_hash (%s): %s"
           (if hash_valid then "valid 64-hex" else "invalid/missing")
           (if String.equal v.notes_hash "" then "-" else v.notes_hash)));
  (match sample with
  | Some hh ->
      let c = hh.calibration in
      push ~tone:Line_section "Evaluator Calibration";
      push
        (Printf.sprintf "Evaluator at sample: %s · Fallback ratio: %.1f%%"
           hh.evaluator_status (hh.fallback_ratio *. 100.0));
      push
        (Printf.sprintf
           "Verdicts: %d (approve=%d reject=%d labeled=%d) · Agreement: %.1f%%"
           c.total_verdicts c.approve_count c.reject_count c.labeled_count
           (c.agreement_rate *. 100.0));
      push
        (Printf.sprintf "FP=%d · FN=%d · Fallbacks=%d · Calibration unreadable=%d"
           c.false_positive_count c.false_negative_count c.fallback_count
           c.unreadable_record_count);
      (match c.distinct_runtime_rate with
      | Some rate ->
          push
            (Printf.sprintf "Distinct runtime rate: %.1f%% (%d/%d)"
               (rate *. 100.0) c.distinct_runtime_count
               c.verdicts_with_generator_runtime)
      | None -> ());
      if c.recent_fallback_reasons <> [] then (
        push "Recent fallback reasons:";
        List.iter
          (fun r -> push ("  · " ^ Chat_transcript.scrub_secrets_in_text r))
          c.recent_fallback_reasons);
      if not (String.equal (String.trim hh.scope_note) "") then
        push_all
          (wrap_lines ~width:w
             ("Scope: " ^ Chat_transcript.scrub_secrets_in_text hh.scope_note))
  | None -> ());
  List.rev !lines

let addon_catalog_preview_lines ~width (p : Wire_runtime.addon_package_preview)
    : styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  push (Printf.sprintf "%s (%s @ %s)" p.title p.id p.revision);
  push ("Manifest: " ^ p.manifest_path);
  push
    (Printf.sprintf "Category: %s · Execution: %s"
       (Option.value ~default:"uncategorized" p.ui_category)
       p.execution_kind);
  (match p.image_name, p.image_state with
  | Some img, Some st ->
      push (Printf.sprintf "Image: %s [%s]" img st)
  | Some img, None -> push ("Image: " ^ img)
  | None, Some st -> push ("Image state: " ^ st)
  | None, None -> ());
  Option.iter (fun d -> push ("Directory: " ^ d)) p.directory;
  if p.command <> [] then
    List.iter (fun s -> push s)
      (wrap_lines ~width:w
         ("Command: "
          ^ Chat_transcript.scrub_secrets_in_text (String.concat " " p.command)));
  push ~tone:Line_accent
    (Printf.sprintf "Exported tools (%d):" (List.length p.exported_tools));
  List.iter (fun t -> push ("  · " ^ t)) p.exported_tools;
  if p.contributions <> [] then (
    push ~tone:Line_accent
      (Printf.sprintf "Contributions (%d):" (List.length p.contributions));
    List.iter (fun c -> push ("  · " ^ c)) p.contributions);
  List.rev !lines

let knowledge_memory_subview_lines ~width (k : Knowledge_store.t) :
    styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let alert_tone = function
    | Wire_knowledge.Alert_error -> Line_error
    | Wire_knowledge.Alert_warn -> Line_warn
  in
  match k.memory_subview with
  | Knowledge_store.Mem_diff_flow -> []
  | Knowledge_store.Mem_health_ledger ->
      push ~tone:Line_section "Fleet Keeper Memory Health";
      (match Observed.to_option k.keeper_memory_health with
      | None -> push "  (loading /api/v1/dashboard/keeper-memory-health...)"
      | Some fl ->
          let total_facts, total_invalidations, total_alerts, warn_alerts, error_alerts =
            Wire_knowledge.memory_health_fleet_totals fl
          in
          push
            (Printf.sprintf
               "  Facts: %d · Invalidations: %d · Alerts: %d (warn=%d err=%d)"
               total_facts total_invalidations total_alerts warn_alerts
               error_alerts);
          List.iter
            (fun (row : Wire_knowledge.keeper_memory_health_row) ->
              push
                (Printf.sprintf
                   "  %s r%d · facts=%d (obs=%d der=%d src=%d) inv=%d \
                    alerts=%d"
                   row.keeper_id row.revision row.facts row.observed_facts
                   row.derived_facts row.source_facts row.support_invalidations
                   (List.length row.alerts));
              List.iter
                (fun (al : Wire_knowledge.memory_health_alert) ->
                  push_all ~tone:(alert_tone al.severity)
                    (wrap_lines ~width:w
                       (Printf.sprintf "    [%s/%s] %s"
                          (Wire_knowledge.memory_health_alert_severity_to_string
                             al.severity)
                          al.code al.message)))
                row.alerts)
            fl.keepers);
      push ~tone:Line_section "Workspace Memory Ledger";
      (match k.workspace_memory_ledger with
      | Observed.Failed { reason; _ } ->
          push ~tone:Line_error
            ("  [auth/error] " ^ reason
            ^ (if k.workspace_memory_ledger_auth_denied then
                 " (requires CanReadState — press [r] to retry)"
               else ""))
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading /api/v1/dashboard/workspace-memory-ledger...)"
      | Observed.Value { data = led; _ } ->
          push
            (Printf.sprintf "  Status: %s · Claims: %d · Conflicts: %d · Facts: %d"
               led.status (List.length led.claims) (List.length led.conflicts)
               (List.length led.facts));
          Option.iter (fun sha -> push ("  SHA-256: " ^ sha)) led.ledger_sha256;
          List.iter
            (fun (cid, text) ->
              push_all
                (wrap_lines ~width:w (Printf.sprintf "  [claim %s] %s" cid text)))
            led.claims;
          List.iter
            (fun (cid, desc) ->
              push_all ~tone:Line_error
                (wrap_lines ~width:w
                   (Printf.sprintf "  [conflict %s] %s" cid desc)))
            led.conflicts;
          List.iter
            (fun (f : Wire_knowledge.workspace_ledger_fact) ->
              let txt = Option.value ~default:"-" f.claim_text in
              push_all
                (wrap_lines ~width:w
                   (Printf.sprintf "  [%s/%s] %s" f.disposition_kind
                      f.source_state txt)))
            led.facts);
      List.rev !lines
  | Knowledge_store.Mem_context ->
      push ~tone:Line_section "Workspace Memory Context";
      (match k.workspace_memory_context with
      | Observed.Failed { reason; _ } ->
          push ~tone:Line_error
            ("  [auth/error] " ^ reason
            ^ (if k.workspace_memory_context_auth_denied then
                 " (requires CanReadState — press [r] to retry)"
               else ""))
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading /api/v1/dashboard/workspace-memory-context...)"
      | Observed.Value { data = ctx; _ } ->
          push
            (Printf.sprintf "  Discovery: %s (%d keepers)" ctx.discovery_status
               (List.length ctx.keepers));
          Option.iter (fun d -> push ("  Detail: " ^ d)) ctx.discovery_detail;
          let obs_str = function
            | Wire_knowledge.Ctx_missing -> "missing"
            | Wire_knowledge.Ctx_unavailable r -> "unavailable(" ^ r ^ ")"
            | Wire_knowledge.Ctx_available { revision; fact_count } ->
                let r =
                  match revision with Some n -> Printf.sprintf "r%d " n | None -> ""
                in
                Printf.sprintf "%s%d facts" r fact_count
          in
          List.iter
            (fun (kp : Wire_knowledge.workspace_context_keeper) ->
              push
                (Printf.sprintf "  %-20s ordinary: %-18s source: %s"
                   kp.keeper_id (obs_str kp.ordinary)
                   (obs_str kp.source_bound)))
            ctx.keepers);
      List.rev !lines

let keeper_memory_subview_lines ~width ~name (k : Knowledge_store.t) :
    styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let alert_tone = function
    | Wire_knowledge.Alert_error -> Line_error
    | Wire_knowledge.Alert_warn -> Line_warn
  in
  match k.keeper_memory_subview with
  | Knowledge_store.Kmem_diff_flow -> []
  | Knowledge_store.Kmem_health ->
      push ~tone:Line_section ("Memory Health: " ^ name);
      (match Knowledge_store.memory_health_for_keeper ~keeper:name k with
      | None -> push "  (no health observation for this keeper yet)"
      | Some row ->
          push
            (Printf.sprintf
               "  Revision: r%d · Snapshot: %s (%d B)"
               row.revision
               (if row.snapshot_present then "present" else "absent")
               row.snapshot_bytes);
          push
            (Printf.sprintf
               "  Facts: %d (observed=%d · derived=%d · source=%d)"
               row.facts row.observed_facts row.derived_facts row.source_facts);
          push
            (Printf.sprintf
               "  Delta: +%d/-%d · Invalidations: %d (source=%d) · Failures: \
                lib=%d vis=%d"
               row.added row.removed row.support_invalidations
               row.source_invalidations row.librarian_failures
               row.vision_ingest_errors);
          Option.iter (fun e -> push ("  Read error: " ^ e)) row.read_error;
          Option.iter
            (fun e -> push ("  Source read error: " ^ e))
            row.source_read_error;
          if row.alerts = [] then push "  Alerts: none"
          else (
            push (Printf.sprintf "  Alerts (%d):" (List.length row.alerts));
            List.iter
              (fun (al : Wire_knowledge.memory_health_alert) ->
                push_all ~tone:(alert_tone al.severity)
                  (wrap_lines ~width:w
                     (Printf.sprintf "    [%s/%s] %s: %s"
                        (Wire_knowledge.memory_health_alert_severity_to_string
                           al.severity)
                        al.code al.label al.message)))
              row.alerts));
      (match Knowledge_store.memory_os_internals_for ~keeper:name k with
      | Observed.Value { data = internals; _ } when String.equal internals.keeper name ->
          let compaction = internals.compaction in
          let compaction_summary =
            match compaction.read_error with
            | Some reason -> "cmp:read error: " ^ reason
            | None when compaction.present ->
                Printf.sprintf "cmp:%dep/%dt/%dB" compaction.epoch_count
                  compaction.archived_turns_count compaction.anchor_bytes
            | None -> "cmp:none"
          in
          let turns = internals.canonical_turns in
          let turns_summary =
            match turns.read_error with
            | Some reason -> "turns:read error: " ^ reason
            | None when turns.present ->
                Printf.sprintf "turns:%d(%s,rst:%d)" turns.turn_count
                  (Option.value turns.latest_runtime_kind ~default:"?")
                  turns.history_resets_count
            | None -> "turns:none"
          in
          let digest = internals.memory_digest in
          let digest_summary =
            if digest.present then
              let revision =
                match digest.revision with Some r -> Printf.sprintf "r%d" r | None -> "r?"
              in
              Printf.sprintf "dig:%s/%df/%dB" revision digest.fact_count digest.bytes
            else "dig:none"
          in
          let molt = internals.librarian_molt in
          let molt_summary =
            match molt.pending_molt_kind with
            | None -> "molt:clear"
            | Some kind ->
                let categories =
                  match molt.pending_molt_categories with
                  | [] -> ""
                  | categories -> "(" ^ String.concat "," categories ^ ")"
                in
                "molt:" ^ kind ^ categories
          in
          push_all
            (wrap_lines ~width:w
               (Printf.sprintf "  OS %s · %s · %s · %s"
                  compaction_summary turns_summary digest_summary molt_summary))
      | Observed.Failed { reason; _ } ->
          push_all (wrap_lines ~width:w ("  OS read error: " ^ reason))
      | Observed.Value _ | Observed.Unreported | Observed.Absent | Observed.Loading _ -> ());
      List.rev !lines
  | Knowledge_store.Kmem_facts_tree ->
      push ~tone:Line_section
        ("Facts Tree: " ^ name ^ " ([Space/Enter] fold/expand)");
      (match Knowledge_store.memory_facts_for_keeper ~keeper:name k with
      | None -> (
          match Knowledge_store.keeper_memory_facts_for ~keeper:name k with
          | Observed.Failed { reason; _ } ->
              push ~tone:Line_error
                ("  [auth/error] " ^ reason
                ^ (if
                     Knowledge_store.String_set.mem name
                       k.keeper_memory_facts_auth_denied
                   then " (requires CanAdmin — press [r] to retry)"
                   else ""))
          | Observed.Loading _ | Observed.Unreported | Observed.Absent
          | Observed.Value _ ->
              push "  (loading /api/v1/keepers/:name/memory-facts...)")
      | Some facts ->
          let ord_rev, ord_facts, ord_invs, ord_err =
            match facts.ordinary with
            | Wire_knowledge.Memory_store_present om ->
                ( Some om.revision
                , om.facts
                , List.length om.support_invalidations
                , None )
            | Wire_knowledge.Memory_store_absent -> (None, [], 0, None)
            | Wire_knowledge.Memory_store_read_error e -> (None, [], 0, Some e)
          in
          let src_facts, src_invs, src_err =
            match facts.source_bound with
            | Wire_knowledge.Memory_store_present sm ->
                (sm.facts, List.length sm.invalidations, None)
            | Wire_knowledge.Memory_store_absent -> ([], 0, None)
            | Wire_knowledge.Memory_store_read_error e -> ([], 0, Some e)
          in
          let rev_s =
            match ord_rev with Some r -> Printf.sprintf "r%d" r | None -> "-"
          in
          push
            (Printf.sprintf
               "  Ordinary (%s): %d · Source-bound: %d · Invalidations: %d+%d"
               rev_s (List.length ord_facts) (List.length src_facts) ord_invs
               src_invs);
          Option.iter (fun e -> push ("  Ordinary error: " ^ e)) ord_err;
          Option.iter (fun e -> push ("  Source error: " ^ e)) src_err;
          let cats = keeper_facts_categories facts in
          let sel =
            clamp_index (List.length cats) k.facts_selected_index
          in
          List.iteri
            (fun idx (cat, items) ->
              let collapsed =
                Knowledge_store.String_set.mem cat k.collapsed_fact_categories
              in
              let mark = if idx = sel then ">" else " " in
              let arrow = if collapsed then "▸" else "▾" in
              push ~tone:(if idx = sel then Line_selected else Line_plain)
                (Printf.sprintf "%s %s %s (%d)" mark arrow cat
                   (List.length items));
              if not collapsed then
                List.iter
                  (fun (f : Wire_knowledge.keeper_ordinary_fact) ->
                    push_all
                      (wrap_lines ~width:w
                         (Printf.sprintf "    · [%s] %s"
                            (Wire_knowledge.memory_fact_origin_to_string f.origin)
                            f.claim)))
                  items)
            cats;
          if src_facts <> [] then (
            push ~tone:Line_section
              (Printf.sprintf "Source-Bound Facts (%d)"
                 (List.length src_facts));
            List.iter
              (fun (sf : Wire_knowledge.keeper_source_fact) ->
                push_all
                  (wrap_lines ~width:w
                     (Printf.sprintf "  · %s (%s)" sf.claim sf.path)))
              src_facts));
      List.rev !lines
  | Knowledge_store.Kmem_journal ->
      push ~tone:Line_section ("Memory Journal & Activity: " ^ name);
      (match Knowledge_store.memory_journal_for_keeper ~keeper:name k with
      | None -> (
          match k.keeper_memory_journal with
          | Observed.Failed { reason; _ } ->
              push ~tone:Line_error
                ("  [auth/error] " ^ reason
                ^ (if
                     Knowledge_store.String_set.mem name
                       k.keeper_memory_journal_auth_denied
                   then " (requires CanAdmin — press [r] to retry)"
                   else ""))
          | Observed.Loading _ | Observed.Unreported | Observed.Absent
          | Observed.Value _ ->
              push "  (loading /api/v1/keepers/:name/memory-journal...)")
      | Some j ->
          push
            (Printf.sprintf "  Entries: %d · Activity: %d · Undecodable: %d"
               (List.length j.entries) (List.length j.activity_events)
               j.undecodable_lines);
          List.iter
            (fun (e : Wire_knowledge.memory_journal_entry) ->
              let rev_s =
                match e.revision with Some r -> Printf.sprintf "r%d" r | None -> "-"
              in
              let st = if e.ok then "OK" else "ERR" in
              let out = Option.value ~default:"-" e.outcome in
              push
                (Printf.sprintf "  [%s] %s %s (+%d/-%d ret=%d inv=%d) %s" st
                   rev_s out e.added e.removed e.retained e.invalidated
                   e.structural_id);
              Option.iter (fun err -> push ("    err: " ^ err)) e.error)
            j.entries;
          if j.activity_events <> [] then (
            push ~tone:Line_section "Activity Stream";
            List.iter
              (fun (ev : Wire_knowledge.journal_activity_event) ->
                push
                  (Printf.sprintf "  r%d [%s] %s (before=%d after=%d)"
                     ev.revision ev.kind ev.identity
                     (List.length ev.before_claims)
                     (List.length ev.after_claims));
                Option.iter (fun r -> push ("    reason: " ^ r)) ev.reason)
              j.activity_events);
          List.iter (fun note -> push ("  note: " ^ note)) j.activity_notes);
      List.rev !lines

let keeper_logs_lines ~width ~name (ks : Keeper_context_store.keeper_state) :
    styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  match ks.logs_subview with
  | Keeper_context_store.Logs_metrics ->
      push ~tone:Line_section
        ("Keeper Metrics: " ^ name ^ " ([v] Sandbox Logs)");
      (match ks.metrics with
      | Observed.Failed { reason; _ } ->
          push ~tone:Line_error
            ("  [error] " ^ Chat_transcript.scrub_secrets_in_text reason)
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading /api/v1/keepers/:name/metrics...)"
      | Observed.Value { data = snap; _ } ->
          push
            (Printf.sprintf
               "  Samples: %d (turns=%d hb=%d proactive=%d) · Tool calls: %d"
               snap.sample_points snap.turn_points snap.heartbeat_points
               snap.proactive_points snap.tool_call_count);
          push
            (Printf.sprintf "  Scanned rows: %d · Skipped: %d" snap.scanned_rows
               snap.skipped_rows);
          if snap.top_tools <> [] then (
            push ~tone:Line_section "Top Tools";
            List.iter
              (fun (tool, cnt) ->
                push
                  (Printf.sprintf "  %s %d calls"
                     (Masc_tui_term.Grapheme.pad_right ~width:30 tool)
                     cnt))
              snap.top_tools);
          push ~tone:Line_section
            (Printf.sprintf "Recent Points (%d)" (List.length snap.series));
          List.iter
            (fun (pt : Wire_keeper_context.keeper_metrics_point) ->
              let cost_s =
                match pt.cost_usd with
                | Some c -> Printf.sprintf "$%.4f" c
                | None -> "-"
              in
              push
                (Printf.sprintf "  [%s/%s] %dms %s tools=%d trace=%s"
                   pt.work_kind pt.channel pt.latency_ms cost_s
                   pt.tool_call_count pt.trace_id))
            snap.series);
      List.rev !lines
  | Keeper_context_store.Logs_sandbox ->
      push ~tone:Line_section
        ("Remote Sandbox Logs: " ^ name ^ " ([v] Metrics)");
      (match ks.sandbox_logs with
      | Observed.Failed { reason; _ } ->
          push ~tone:Line_error
            ("  [error] " ^ Chat_transcript.scrub_secrets_in_text reason)
      | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          push "  (loading /api/v1/gate/keeper-sandbox-logs...)"
      | Observed.Value { data = sl; _ } ->
          push
            (Printf.sprintf "  State: %s · Backend: %s · Tail: %d" sl.state
               (Option.value ~default:"-" sl.backend)
               sl.tail);
          Option.iter
            (fun r ->
              push ("  Reason: " ^ Chat_transcript.scrub_secrets_in_text r))
            sl.reason;
          if sl.instances = [] then push "  (no sandbox instances reported)"
          else
            List.iter
              (fun (inst : Wire_keeper_context.sandbox_log_instance) ->
                let run_s =
                  match inst.running with
                  | Some true -> "running"
                  | Some false -> "stopped"
                  | None -> "unknown"
                in
                push ~tone:Line_section
                  (Printf.sprintf "Instance %s (%s · %s)"
                     inst.instance_name inst.instance_id run_s);
                Option.iter
                  (fun e ->
                    push ~tone:Line_error
                      ("  error: " ^ Chat_transcript.scrub_secrets_in_text e))
                  inst.error;
                let stdout_clean =
                  Chat_transcript.scrub_secrets_in_text inst.stdout
                in
                if not (String.equal (String.trim stdout_clean) "") then (
                  push ~tone:Line_ok "  [stdout]";
                  List.iter
                    (fun ln -> push_all (wrap_lines ~width:w ("  " ^ ln)))
                    (String.split_on_char '\n' stdout_clean));
                let stderr_clean =
                  Chat_transcript.scrub_secrets_in_text inst.stderr
                in
                if not (String.equal (String.trim stderr_clean) "") then (
                  push ~tone:Line_warn "  [stderr]";
                  List.iter
                    (fun ln -> push_all (wrap_lines ~width:w ("  " ^ ln)))
                    (String.split_on_char '\n' stderr_clean)))
              sl.instances);
      List.rev !lines

let keeper_identity_lines ~width ~name (m : Model.t) : styled_line list =
  let w = max 1 width in
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let entries = keeper_identity_entries m ~name in
  let sel = clamp_index (List.length entries) ks.identity_selected_idx in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  push ~tone:Line_section ("Keeper Identity: " ^ name);
  if ks.oauth_auth_denied then
    push_all ~tone:Line_warn
      (wrap_lines ~width:w
         "  [CanAdmin required] OAuth identity endpoints returned 401/403");
  (match Observed.to_option m.keeper_context.oauth_providers with
  | Some p ->
      Option.iter
        (fun u ->
          push_all (wrap_prefixed_lines ~width:w ~prefix:"  OAuth callback: " u))
        p.callback_url;
      Option.iter
        (fun pr ->
          push_all ~tone:Line_warn
            (wrap_prefixed_lines ~width:w ~prefix:"  Callback problem: " pr))
        p.callback_problem
  | None -> ());
  push ~tone:Line_section "Providers & GitHub";
  List.iteri
    (fun idx entry ->
      let is_sel = idx = sel in
      let mark = if is_sel then ">" else " " in
      let tone = if is_sel then Line_selected else Line_plain in
      match entry with
      | Identity_oauth { provider; label; attached; enabled } ->
          let st = if attached then "attached" else "unattached" in
          let en =
            match enabled with
            | Some true -> "enabled"
            | Some false -> "disabled"
            | None -> "-"
          in
          push ~tone
            (Printf.sprintf "%s [OAuth] %s (%s) · %s · %s" mark label provider st
               en)
      | Identity_github ->
          let gh_s =
            if ks.github_auth_denied then "CanAdmin required (401/403)"
            else
              match ks.github_identity with
              (* The read goes out when this tab opens: until its reply the
                 slot is unreported. *)
              | Observed.Loading _ | Observed.Unreported -> "loading..."
              | Observed.Absent -> "not reported"
              | Observed.Failed { reason; _ } -> "read error: " ^ reason
              | Observed.Value { data = g; _ } ->
                  let eff =
                    if g.effective.authenticated then
                      "@" ^ Option.value ~default:"ok" g.effective.login
                    else "unauthenticated"
                  in
                  Printf.sprintf "%s (%s)" eff g.hostname
          in
          push ~tone (Printf.sprintf "%s [GitHub] %s" mark gh_s))
    entries;
  (match ks.oauth_pending_login with
  | Some (Wire_keeper_context.Oauth_login_exchange ex) ->
      push ~tone:Line_section
        (Printf.sprintf "OAuth Login Pending (%s · attempt=%s)"
           ex.provider_label ex.attempt_id);
      push_all (wrap_lines ~width:w ("  URL: " ^ ex.authorize_url));
      push "  Press [y] to copy URL · [L] to poll attempt status"
  | Some (Wire_keeper_context.Oauth_login_direct d) ->
      push
        (Printf.sprintf "  OAuth direct (%s): %d tools · %s" d.provider_label
           d.tool_count d.message)
  | None -> ());
  (match ks.oauth_attempt_status with
  | Some st ->
      push
        (Printf.sprintf "  Attempt status: %s%s" st.kind
           (match st.detail with Some d -> " · " ^ d | None -> ""))
  | None -> ());
  (match Observed.to_option ks.oauth_attached with
  | Some att ->
      List.iter
        (fun (p : Wire_keeper_context.oauth_attached_provider) ->
          if p.tools <> [] then
            push_all
              (wrap_lines ~width:w
                 (Printf.sprintf "  [%s tools (%d)]: %s" p.provider
                    (List.length p.tools) (String.concat ", " p.tools)));
          Option.iter
            (fun pr ->
              push ~tone:Line_warn ("  [" ^ p.provider ^ " problem]: " ^ pr))
            p.problem)
        att.providers
  | None -> ());
  push ~tone:Line_section "GitHub Identity Detail";
  if ks.github_auth_denied then
    push ~tone:Line_warn
      "  [CanAdmin required] GitHub identity endpoint returned 401/403"
  else (
    match Observed.to_option ks.github_identity with
    | None -> push "  (loading /api/v1/keepers/:name/github-identity...)"
    | Some g ->
        push
          (Printf.sprintf "  Host: %s · Scope: %s" g.hostname
             g.effective_probe_scope);
        push
          (Printf.sprintf "  Stored: %s (%s) · Effective: %s (%s)"
             (if g.stored.authenticated then "auth" else "none")
             (Option.value ~default:"-" g.stored.login)
             (if g.effective.authenticated then "auth" else "none")
             (Option.value ~default:"-" g.effective.login));
        if g.effective.scopes <> [] then
          push ("  Scopes: " ^ String.concat ", " g.effective.scopes);
        Option.iter
          (fun e -> push ~tone:Line_warn ("  Effective error: " ^ e))
          g.effective.error);
  if
    ks.github_login.running
    || Option.is_some ks.github_login.device_url
    || Option.is_some ks.github_login.device_code
    || ks.github_login.output_lines <> []
    || Option.is_some ks.github_login.error
  then (
    push ~tone:Line_section
      (Printf.sprintf "GitHub Device Flow (%s)"
         (if ks.github_login.running then "running..." else "finished"));
    Option.iter
      (fun u ->
        push_all
          (wrap_prefixed_lines ~width:w ~prefix:"  Verification URL: " u))
      ks.github_login.device_url;
    Option.iter
      (fun c ->
        push_all ~tone:Line_ok
          (wrap_prefixed_lines ~width:w ~prefix:"  One-time code: "
             (c ^ "  ([y] copy code)")))
      ks.github_login.device_code;
    Option.iter
      (fun e ->
        push_all ~tone:Line_warn
          (wrap_prefixed_lines ~width:w ~prefix:"  Error: " e))
      ks.github_login.error;
    List.iter
      (fun ln -> push_all (wrap_lines ~width:w ("  | " ^ ln)))
      (take_n 12 (List.rev ks.github_login.output_lines)));
  List.rev !lines

let verification_dive_tab_lines ~width (m : Model.t)
    (v : Wire_work.verification_request) : styled_line list =
  let w = max 1 width in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let push_wrap ?(tone = Line_plain) s =
    push_all ~tone (wrap_lines ~width:w s)
  in
  let push_kv ?(tone = Line_plain) ~prefix s =
    push_all ~tone (wrap_prefixed_lines ~width:w ~prefix s)
  in
  match m.work.verification_dive_tab with
  | Work_store.Verif_tab_evidence -> (
      match
        Rbac_policy.decide_get m.auth_session
          (Cmd.Get_verification_evidence
             { task_id = v.task_id; verification_id = v.request_id })
      with
      | Rbac.Denied reason ->
          push_kv ~tone:Line_warn ~prefix:"[Access denied] "
            (Say.resolve m.lang (Rbac.deny_reason_say reason));
          push_wrap "Switch tabs with [v] for Summary / Specs / TLC.";
          List.rev !lines
      | Rbac.Allowed ->
          if m.work.verification_evidence_auth_denied then (
            push_wrap ~tone:Line_warn
              "[CanAdmin required] GET /api/v1/verification/evidence returned 401/403";
            push_wrap
              "Configure an admin token or switch tabs with [v] for Summary / Specs / TLC.")
          else (
            match m.work.verification_evidence with
            | Observed.Failed { reason; _ } ->
                push_kv ~tone:Line_error
                  ~prefix:"Error loading verification evidence: " reason
            | Observed.Absent ->
                push_wrap ~tone:Line_warn
                  "(verification evidence endpoint absent / 404)"
            | Observed.Unreported ->
                push_wrap
                  "(verification evidence not yet loaded — press [r] to refresh)"
            | Observed.Loading _ ->
                push_wrap "(loading /api/v1/verification/evidence...)"
            | Observed.Value { data = vid, _; _ }
              when not (String.equal vid v.request_id) ->
                push_wrap "(loading /api/v1/verification/evidence...)"
            | Observed.Value { data = _, bundle; _ } ->
                push_wrap
                  (Printf.sprintf
                     "Authority: %s (%s) · Producer: %s · Available: %s"
                     bundle.authority_kind bundle.authority_actor
                     (Option.value ~default:"-" bundle.producer)
                     (if bundle.available then "yes" else "no"));
                Option.iter
                  (fun r -> push_kv ~prefix:"Unavailable reason: " r)
                  bundle.unavailable_reason;
                if bundle.items = [] then push "(no evidence items recorded)"
                else
                  List.iter
                    (function
                      | Wire_work.Verif_ev_note txt -> (
                          match
                            wrap_prefixed_lines ~width:w ~prefix:"[note] " txt
                          with
                          | [] -> ()
                          | first :: rest ->
                              push ~tone:Line_accent first;
                              push_all rest)
                      | Wire_work.Verif_ev_artifact { reference; content; bytes } ->
                          push_kv ~tone:Line_accent ~prefix:"[artifact] "
                            (Printf.sprintf "%s (%dB)" reference bytes);
                          push_all (wrap_prefixed_lines ~width:w ~prefix:"  " content)
                      | Wire_work.Verif_ev_stored_body { reference; bytes; sha256 } ->
                          push_kv ~tone:Line_accent ~prefix:"[stored whole] "
                            (Printf.sprintf "%s (%dB sha=%s)" reference bytes
                               sha256)
                      | Wire_work.Verif_ev_binary
                          { reference; bytes; sha256; format; body } ->
                          push_kv ~tone:Line_accent
                            ~prefix:(Printf.sprintf "[binary:%s] " format)
                            (Printf.sprintf "%s (%dB sha=%s)" reference bytes
                               sha256);
                          Option.iter
                            (fun b ->
                              push_all (wrap_prefixed_lines ~width:w ~prefix:"  " b))
                            body
                      | Wire_work.Verif_ev_collab { reference; content; sha256 } ->
                          push_kv ~tone:Line_accent ~prefix:"[collab] "
                            (Printf.sprintf "%s (sha=%s)" reference sha256);
                          push_all (wrap_prefixed_lines ~width:w ~prefix:"  " content)
                      | Wire_work.Verif_ev_unreadable { reference; code; detail } ->
                          push_kv ~tone:Line_error
                            ~prefix:(Printf.sprintf "[unreadable:%s] " code)
                            (Printf.sprintf "%s%s"
                               (Option.value ~default:"-" reference)
                               (match detail with
                               | Some d -> " · " ^ d
                               | None -> "")))
                    bundle.items);
          List.rev !lines)
  | Work_store.Verif_tab_summary ->
      (match m.work.verification_summary with
      | Observed.Loading _ -> push_wrap "(loading /api/v1/verification/summary...)"
      | Observed.Failed { reason; _ } ->
          push_kv ~tone:Line_error
            ~prefix:"Error loading verification summary: " reason
      | Observed.Absent ->
          push_wrap ~tone:Line_warn
            "(verification summary endpoint absent / 404)"
      | Observed.Unreported ->
          push_wrap
            "(verification summary not yet reported — press [r] to refresh)"
      | Observed.Value { data = s; _ } ->
          let parts =
            [ "Updated: " ^ s.updated_at; Printf.sprintf "Total=%d" s.total ]
            @ (match s.pending with
              | Some n -> [ Printf.sprintf "Pending=%d" n ]
              | None -> [])
            @ (match s.approved with
              | Some n -> [ Printf.sprintf "Approved=%d" n ]
              | None -> [])
            @
            match s.rejected with
            | Some n -> [ Printf.sprintf "Rejected=%d" n ]
            | None -> []
          in
          push_wrap (String.concat " · " parts);
          let jlines =
            Masc_tui_ui.Json_tree.flatten ~max_depth:4 ~redact_secrets:true s.raw
          in
          let format_jval = function
            | Masc_tui_ui.Json_tree.Object_node { count } ->
                Printf.sprintf "{%d keys}" count
            | Masc_tui_ui.Json_tree.Array_node { count } ->
                Printf.sprintf "[%d items]" count
            | Masc_tui_ui.Json_tree.String_val s -> "\"" ^ s ^ "\""
            | Masc_tui_ui.Json_tree.Redacted_secret -> "[REDACTED]"
            | Masc_tui_ui.Json_tree.Int_val n -> Int.to_string n
            | Masc_tui_ui.Json_tree.Float_val f -> Printf.sprintf "%.4g" f
            | Masc_tui_ui.Json_tree.Bool_val b -> Bool.to_string b
            | Masc_tui_ui.Json_tree.Null_val -> "null"
          in
          List.iter
            (fun (jl : Masc_tui_ui.Json_tree.line) ->
              let indent_w = min (max 0 (w / 3)) (min 12 (jl.depth * 2)) in
              let indent = String.make indent_w ' ' in
              let k_s =
                match jl.key with Some k -> k ^ ": " | None -> ""
              in
              push_kv ~prefix:(indent ^ k_s) (format_jval jl.value))
            jlines);
      List.rev !lines
  | Work_store.Verif_tab_specs ->
      (match m.work.verification_specs with
      | Observed.Loading _ -> push_wrap "(loading /api/v1/verification/specs...)"
      | Observed.Failed { reason; _ } ->
          push_kv ~tone:Line_error
            ~prefix:"Error loading verification specs: " reason
      | Observed.Absent ->
          push_wrap ~tone:Line_warn "(verification specs endpoint absent / 404)"
      | Observed.Unreported ->
          push_wrap
            "(verification specs not yet reported — press [r] to refresh)"
      | Observed.Value { data = sp; _ } ->
          push_wrap
            (Printf.sprintf "Updated: %s · Dir: %s · Specs: %d" sp.updated_at
               (Option.value ~default:"-" sp.specs_dir)
               (List.length sp.entries));
          List.iter
            (fun (e : Wire_work.tla_spec_entry) ->
              push_kv
                ~prefix:(Printf.sprintf "  [%s] " e.category)
                (Printf.sprintf "%s (clean=%s buggy=%s) · %s" e.name
                   (if e.has_clean_cfg then "y" else "n")
                   (if e.has_buggy_cfg then "y" else "n")
                   e.path))
            sp.entries);
      List.rev !lines
  | Work_store.Verif_tab_tlc ->
      (match m.work.verification_tlc_results with
      | Observed.Loading _ -> push_wrap "(loading /api/v1/verification/tlc-results...)"
      | Observed.Failed { reason; _ } ->
          push_kv ~tone:Line_error ~prefix:"Error loading TLC results: " reason
      | Observed.Absent ->
          push_wrap ~tone:Line_warn "(TLC results endpoint absent / 404)"
      | Observed.Unreported ->
          push_wrap "(TLC results not yet reported — press [r] to refresh)"
      | Observed.Value { data = tlc; _ } ->
          push_wrap
            (Printf.sprintf "Updated: %s · Dir: %s · Results: %d" tlc.updated_at
               (Option.value ~default:"-" tlc.results_dir)
               (List.length tlc.entries));
          List.iter
            (fun (e : Wire_work.tlc_result_entry) ->
              let st_s =
                match e.states_explored, e.distinct_states with
                | Some tot, Some dist ->
                    Printf.sprintf " states=%d(%d)" tot dist
                | Some tot, None -> Printf.sprintf " states=%d" tot
                | _ -> ""
              in
              push_kv
                ~prefix:(Printf.sprintf "  [%s] " e.status)
                (Printf.sprintf "%s/%s (%s)%s" e.spec_name e.cfg_name e.category
                   st_s);
              Option.iter
                (fun viol ->
                  push_kv ~tone:Line_warn ~prefix:"    violation: " viol)
                e.violation)
            tlc.entries);
      List.rev !lines

let tool_inspector_lines ~width ~theme (m : Model.t) ~tool_name :
    styled_line list =
  let w = max 1 width in
  let rt = m.runtime in
  let lang = m.lang in
  let folded = Model.equal_fold_mode m.nav.inspector_fold Model.Fold_compact in
  let entry_opt =
    match Observed.to_option rt.tools_dashboard with
    | Some d ->
        List.find_opt
          (fun (e : Wire_runtime.tool_catalog_entry) ->
            String.equal e.name tool_name)
          d.entries
    | None -> None
  in
  let schema_opt = Runtime_store.mcp_tool_schema_for ~name:tool_name rt in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let push_kv ?(tone = Line_plain) ~prefix s =
    push_all ~tone (wrap_prefixed_lines ~width:w ~prefix s)
  in
  let access_unreadable (e : Wire_runtime.tool_catalog_entry) =
    let unreadable = function
      | Wire_runtime.Field_unreadable _ -> true
      | Wire_runtime.Field_reported _ | Wire_runtime.Field_not_reported -> false
    in
    unreadable e.required_permission || unreadable e.visibility
  in
  let push_access (e : Wire_runtime.tool_catalog_entry) =
    let field_s to_string = function
      | Wire_runtime.Field_reported value -> to_string value
      | Wire_runtime.Field_not_reported -> "—"
      | Wire_runtime.Field_unreadable message ->
          "ERR (" ^ Masc_tui_core.Text_util.sanitize_single_line message ^ ")"
    in
    let tone = if access_unreadable e then Line_warn else Line_plain in
    push_kv ~tone ~prefix:"Access: "
      (Printf.sprintf "Catalog permission=%s · Catalog visibility=%s"
         (field_s Masc_domain.permission_to_string e.required_permission)
         (field_s Wire_runtime.tool_visibility_to_wire e.visibility))
  in
  (match entry_opt with
  | None -> push_kv ~prefix:"Tool: " tool_name
  | Some e ->
      let direct_s =
        match e.direct_call_allowed with
        | Some true -> "yes"
        | Some false -> "no"
        | None -> "—"
      in
      let surf_s =
        if e.surfaces = [] then "—" else String.concat ", " e.surfaces
      in
      let pub_s =
        if e.public_names = [] then "—" else String.concat ", " e.public_names
      in
      push_kv ~prefix:"Surface: "
        (Printf.sprintf "%s · Direct=%s · Public: %s" surf_s direct_s pub_s);
      if e.doc_refs <> [] then
        push_kv ~prefix:"Docs: " (String.concat ", " e.doc_refs);
      if access_unreadable e then push_access e);
  (match schema_opt with
  | Some s ->
      let req_s =
        if s.required_params = [] then "none"
        else String.concat ", " s.required_params
      in
      let all_s =
        if s.param_names = [] then "{}"
        else String.concat ", " s.param_names
      in
      let full_s = Printf.sprintf "req=[%s] · params=[%s]" req_s all_s in
      let param_n = List.length s.param_names in
      let req_n = List.length s.required_params in
      let is_long_schema =
        param_n > 6
        || Masc_tui_term.Grapheme.display_width full_s > max 1 (w - 8)
      in
      if folded && is_long_schema then
        push_all ~tone:Line_accent
          (wrap_lines ~width:w
             (Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "▸ Schema: %d개 파라미터 (필수 %d개) — [Space] 펼치기"
                        param_n req_n)
                   ~en:
                     (Printf.sprintf
                        "▸ Schema: %d params (req: %d) — [Space] expand"
                        param_n req_n))))
      else (
        if is_long_schema then
          push ~tone:Line_section
            (Say.resolve lang
               (Say.make
                  ~ko:
                    (Printf.sprintf "▾ Schema (%d개 파라미터 · [Space] 접기)"
                       param_n)
                  ~en:
                    (Printf.sprintf "▾ Schema (%d params · [Space] fold)"
                       param_n)));
        push_kv ~prefix:"Schema: " full_s)
  | None -> ());
  (match rt.mcp_call_result with
  | Observed.Loading _ ->
      push_kv ~prefix:"MCP Run: "
        (Say.resolve lang (Say.make ~ko:"실행 중…" ~en:"Executing…"))
  | Observed.Failed { reason; _ } ->
      push_kv ~tone:Line_error ~prefix:"MCP Err: "
        (Chat_transcript.scrub_secrets_in_text reason)
  | Observed.Value { data = res; _ } when String.equal res.tool_name tool_name ->
      let out_body =
        match (res.raw_error, res.content_texts, res.structured_json) with
        | Some e, _, _ -> "ERR: " ^ Chat_transcript.scrub_secrets_in_text e
        | None, (_ :: _ as texts), _ ->
            let prefix = if res.is_error then "ERR: " else "OK: " in
            prefix
            ^ Chat_transcript.scrub_secrets_in_text (String.concat "\n" texts)
        | None, [], Some j ->
            let prefix = if res.is_error then "ERR: " else "OK: " in
            prefix
            ^ Chat_transcript.scrub_secrets_in_text
                (Yojson.Safe.pretty_to_string j)
        | None, [], None -> if res.is_error then "ERR" else "OK (empty)"
      in
      let wrapped_out =
        wrap_prefixed_lines ~width:w ~prefix:"MCP Out: " out_body
      in
      let total_out = List.length wrapped_out in
      let out_tone = if res.is_error then Line_error else Line_plain in
      if folded && total_out > 6 then (
        push_all ~tone:out_tone (take_n 6 wrapped_out);
        push_all ~tone:Line_accent
          (wrap_lines ~width:w
             (Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "  ▸ … +%d줄 더 있음 — [Space] 펼치기"
                        (total_out - 6))
                   ~en:
                     (Printf.sprintf
                        "  ▸ … +%d more lines — [Space] expand"
                        (total_out - 6))))))
      else (
        if total_out > 6 then
          push ~tone:Line_section
            (Say.resolve lang
               (Say.make
                  ~ko:(Printf.sprintf "▾ MCP Out (%d줄 · [Space] 접기)" total_out)
                  ~en:
                    (Printf.sprintf "▾ MCP Out (%d lines · [Space] fold)"
                       total_out)));
        push_all ~tone:out_tone wrapped_out)
  | Observed.Value _ | Observed.Absent | Observed.Unreported -> ());
  (match entry_opt with
  | Some e when not (access_unreadable e) -> push_access e
  | Some _ | None -> ());
  let desc_opt =
    match entry_opt with
    | Some e when Option.is_some e.description -> e.description
    | Some _ | None -> Option.bind schema_opt (fun s -> s.description)
  in
  (match desc_opt with
  | Some desc when not (String.equal (String.trim desc) "") ->
      let md_lines = Masc_tui_ui.Markdown.render_lines ~width:w ~theme desc in
      List.iter
        (fun (rl : Masc_tui_ui.Markdown.rendered_line) ->
          let txt =
            rl.spans
            |> List.map (fun (sp : Masc_tui_ui.Markdown.styled_span) -> sp.text)
            |> String.concat ""
          in
          push txt)
        md_lines
  | Some _ | None -> ());
  List.rev !lines

let skill_inspector_lines ~width (m : Model.t) ~reference : styled_line list =
  let w = max 1 width in
  let rt = m.runtime in
  let lang = m.lang in
  let folded = Model.equal_fold_mode m.nav.inspector_fold Model.Fold_compact in
  match Runtime_store.skill_editor_loaded_for ~reference rt with
  | None -> []
  | Some loaded ->
      let lines = ref [] in
      let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
      let push_all ?(tone = Line_plain) xs =
        List.iter (fun s -> push ~tone s) xs
      in
      let sources_s =
        match Observed.to_option rt.skill_editor_sources with
        | Some (_ :: _ as xs) -> String.concat ", " xs
        | Some [] | None -> "—"
      in
      let tools_n =
        match Observed.to_option rt.skill_editor_tools with
        | Some xs -> List.length xs
        | None -> 0
      in
      let access_s = Wire_runtime.skill_access_to_string loaded.access in
      if folded then
        push_all ~tone:Line_accent
          (wrap_lines ~width:w
             (Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "▸ %s · %s · rev=%s · 소스=%s · 도구 %d개 ([Space] 상세)"
                        loaded.reference access_s loaded.snapshot_revision
                        sources_s tools_n)
                   ~en:
                     (Printf.sprintf
                        "▸ %s · %s · rev=%s · sources=%s · %d tools ([Space] details)"
                        loaded.reference access_s loaded.snapshot_revision
                        sources_s tools_n))))
      else (
        push_all
          (wrap_prefixed_lines ~width:w ~prefix:"Reference: "
             (Printf.sprintf "%s · Access: %s · Rev: %s" loaded.reference
                access_s loaded.snapshot_revision));
        push_all
          (wrap_prefixed_lines ~width:w ~prefix:"Writable Sources: "
             (Printf.sprintf "%s · Authoring Tools: %d" sources_s tools_n)));
      (match Observed.to_option rt.skill_editor_preview with
      | None -> ()
      | Some pv ->
          push ~tone:Line_section "Preview";
          if pv.diagnostics = [] then
            push_all (wrap_lines ~width:w "  preview: valid (0 diagnostics)")
          else
            let diag_n = List.length pv.diagnostics in
            let shown_diags =
              if folded && diag_n > 6 then take_n 4 pv.diagnostics
              else pv.diagnostics
            in
            List.iter
              (fun d ->
                push_all ~tone:Line_warn
                  (wrap_prefixed_lines ~width:w ~prefix:"  [DIAG] "
                     (Chat_transcript.scrub_secrets_in_text d)))
              shown_diags;
            if folded && diag_n > 6 then
              push_all ~tone:Line_accent
                (wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf
                              "  ▸ … +%d개 진단 더 있음 — [Space] 펼치기"
                              (diag_n - 4))
                         ~en:
                           (Printf.sprintf
                              "  ▸ … +%d more diagnostics — [Space] expand"
                              (diag_n - 4))))));
      push ~tone:Line_section "SKILL.md Source";
      let clean_src = Chat_transcript.scrub_secrets_in_text loaded.source_text in
      List.iter
        (fun raw_ln -> push_all (wrap_lines ~width:w raw_ln))
        (String.split_on_char '\n' clean_src);
      List.rev !lines

let exact_run_inspector_lines ~width (m : Model.t) ~run_id : styled_line list =
  let w = max 1 width in
  let lang = m.lang in
  let folded = Model.equal_fold_mode m.nav.inspector_fold Model.Fold_compact in
  match Runtime_store.exact_run_detail_for ~run_id m.runtime with
  | None -> []
  | Some detail ->
      let lines = ref [] in
      let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
      let push_all ?(tone = Line_plain) xs =
        List.iter (fun s -> push ~tone s) xs
      in
      let opt_s = function Some s -> s | None -> "—" in
      let elapsed_s =
        match detail.elapsed_s with
        | Some e -> Printf.sprintf "%.2fs" e
        | None -> "—"
      in
      push_all
        (wrap_prefixed_lines ~width:w ~prefix:"Run ID: "
           (Printf.sprintf "%s · Kind: %s · Lane: %s" detail.run_id
              detail.run_kind detail.lane));
      push_all
        (wrap_prefixed_lines ~width:w ~prefix:"Status: "
           (Printf.sprintf "%s · Elapsed: %s · Slot: %s" detail.status elapsed_s
              (opt_s detail.selected_slot)));
      push_all
        (wrap_prefixed_lines ~width:w ~prefix:"Subject: "
           (Printf.sprintf "%s · Actor: %s · Skill Evidence: %s"
              (opt_s detail.subject_id) (opt_s detail.actor)
              (opt_s detail.skill_evidence_state)));
      let push_json_section ~always_fold_when_compact heading j_opt =
        match j_opt with
        | None -> ()
        | Some j ->
            let pretty =
              Chat_transcript.scrub_secrets_in_text
                (Yojson.Safe.pretty_to_string j)
            in
            let wrapped =
              String.split_on_char '\n' pretty
              |> List.concat_map (wrap_lines ~width:w)
            in
            let n = List.length wrapped in
            if always_fold_when_compact && folded then (
              push ~tone:Line_section heading;
              push_all ~tone:Line_accent
                (wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf
                              "▸ %s (%d줄 접힘) — [Space] 펼치기" heading n)
                         ~en:
                           (Printf.sprintf
                              "▸ %s (%d lines folded) — [Space] expand" heading
                              n)))))
            else if folded && n > 16 then (
              push ~tone:Line_section heading;
              push_all (take_n 12 wrapped);
              push_all ~tone:Line_accent
                (wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf
                              "▸ … +%d줄 더 있음 — [Space] 펼치기" (n - 12))
                         ~en:
                           (Printf.sprintf
                              "▸ … +%d more lines — [Space] expand" (n - 12))))))
            else (
              let hdr =
                if always_fold_when_compact || n > 16 then
                  Say.resolve lang
                    (Say.make
                       ~ko:(Printf.sprintf "▾ %s (%d줄 · [Space] 접기)" heading n)
                       ~en:
                         (Printf.sprintf "▾ %s (%d lines · [Space] fold)"
                            heading n))
                else heading
              in
              push ~tone:Line_section hdr;
              push_all wrapped)
      in
      push_json_section ~always_fold_when_compact:false "Input"
        detail.input_json;
      push_json_section ~always_fold_when_compact:false "Output"
        detail.output_json;
      push_json_section ~always_fold_when_compact:true "Raw Payload"
        (Some detail.raw_json);
      List.rev !lines

let file_peek_display_lines ~width ~wrapped (content : string) :
    (int option * string) list =
  let raw_lines = String.split_on_char '\n' content in
  if not wrapped then List.mapi (fun i ln -> (Some (i + 1), ln)) raw_lines
  else
    let body_w = max 0 (width - 2) in
    let lnum_w = min 6 body_w in
    let text_w = max 1 (body_w - lnum_w) in
    let acc = ref [] in
    List.iteri
      (fun i ln ->
        let num = i + 1 in
        match wrap_lines ~width:text_w ln with
        | [] -> acc := (Some num, "") :: !acc
        | first :: rest ->
            acc := (Some num, first) :: !acc;
            List.iter (fun r -> acc := (None, r) :: !acc) rest)
      raw_lines;
    List.rev !acc

let runtime_pp_detail_lines ~width (m : Model.t) : styled_line list =
  let w = max 1 width in
  let rt = m.runtime in
  let lang = m.lang in
  let folded =
    Model.equal_fold_mode m.nav.detail_payload_fold Model.Fold_compact
  in
  let lines = ref [] in
  let push ?(tone = Line_plain) s = lines := styled_line ~tone s :: !lines in
  let push_all ?(tone = Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let push_kv ?(tone = Line_plain) ~prefix s =
    push_all ~tone (wrap_prefixed_lines ~width:w ~prefix s)
  in
  (match rt.pp_section with
  | Runtime_store.Sec_prompts -> (
      match Runtime_store.selected_prompt_item rt with
      | None ->
          push
            (Say.resolve lang
               (Say.make ~ko:"선택된 프롬프트가 없습니다"
                  ~en:"No prompt selected"))
      | Some p ->
          let vars =
            if p.template_variables = [] then "none"
            else String.concat ", " p.template_variables
          in
          push_kv ~prefix:"Key: "
            (Printf.sprintf "%s · Source: %s%s" p.key p.source
               (if p.override_default_moved then " [DEFAULT MOVED]" else ""));
          push_kv ~prefix:"Category: "
            (Printf.sprintf "%s · Surface: %s · Vars: %s" p.category
               p.operator_surface vars);
          push_kv ~prefix:"Description: "
            (Chat_transcript.scrub_secrets_in_text p.description);
          let body_wrapped =
            String.split_on_char '\n'
              (Chat_transcript.scrub_secrets_in_text p.effective)
            |> List.concat_map (wrap_lines ~width:w)
          in
          let body_n = List.length body_wrapped in
          if folded && body_n > 20 then (
            push ~tone:Line_section "Effective Prompt Body";
            push_all (take_n 16 body_wrapped);
            push_all ~tone:Line_accent
              (wrap_lines ~width:w
                 (Say.resolve lang
                    (Say.make
                       ~ko:
                         (Printf.sprintf "▸ … +%d줄 더 있음 — [Space] 펼치기"
                            (body_n - 16))
                       ~en:
                         (Printf.sprintf "▸ … +%d more lines — [Space] expand"
                            (body_n - 16))))))
          else (
            push ~tone:Line_section
              (if body_n > 20 then
                 Say.resolve lang
                   (Say.make
                      ~ko:
                        (Printf.sprintf "▾ Effective Prompt Body (%d줄 · [Space] 접기)"
                           body_n)
                      ~en:
                        (Printf.sprintf
                           "▾ Effective Prompt Body (%d lines · [Space] fold)"
                           body_n))
               else "Effective Prompt Body");
            push_all body_wrapped))
  | Runtime_store.Sec_presets -> (
      match Runtime_store.selected_preset_manifest rt with
      | None ->
          push
            (Say.resolve lang
               (Say.make ~ko:"선택된 프리셋이 없습니다 ([n]으로 생성)"
                  ~en:"No preset selected (press [n] to create)"))
      | Some pm -> (
          push_kv ~prefix:"Preset: "
            (Printf.sprintf "%s (%s)" pm.name pm.created_at);
          push_kv ~prefix:"Description: "
            (Chat_transcript.scrub_secrets_in_text pm.description);
          push_all
            (wrap_lines ~width:w
               (Printf.sprintf
                  "Overrides: %d · Keepers: %d · Assignments: %d · Lanes: %d"
                  pm.override_count (List.length pm.keepers) pm.assignment_count
                  pm.lane_count));
          match Runtime_store.preset_detail_for ~name:pm.name rt with
          | None -> (
              push "";
              match rt.preset_detail with
              | Observed.Loading _ ->
                  push
                    (Say.resolve lang
                       (Say.make ~ko:"프리셋 상세 불러오는 중…"
                          ~en:"Loading preset detail…"))
              | Observed.Failed { reason; _ } ->
                  push_all ~tone:Line_error
                    (wrap_lines ~width:w
                       (Say.resolve lang
                          (Say.make
                             ~ko:
                               ("프리셋 상세 조회 실패: "
                               ^ Chat_transcript.scrub_secrets_in_text reason)
                             ~en:
                               ("Preset detail failed: "
                               ^ Chat_transcript.scrub_secrets_in_text reason))))
              | Observed.Value _ | Observed.Absent | Observed.Unreported ->
                  push
                    (Say.resolve lang
                       (Say.make ~ko:"[Enter]를 눌러 상세 diff 로드"
                          ~en:"Press [Enter] to load full preset diff")))
          | Some d ->
              push ~tone:Line_section "Saved Settings & Default Comparison";
              push_kv ~prefix:"  saved_settings: "
                (Printf.sprintf "%s%s" d.saved_settings_status
                   (match d.saved_settings_reason with
                   | Some r ->
                       " (" ^ Chat_transcript.scrub_secrets_in_text r ^ ")"
                   | None -> ""));
              push_kv ~prefix:"  default_prompts: "
                (Printf.sprintf "%s (%d changes)" d.default_prompts_status
                   d.default_prompts_changes_count);
              push_kv ~prefix:"  directory: " d.directory;
              push ~tone:Line_section "Prompt Overrides";
              push_all
                (wrap_lines ~width:w
                   (if d.override_keys = [] then "  none"
                    else "  " ^ String.concat ", " d.override_keys));
              push ~tone:Line_section "Keeper Instructions";
              push_all
                (wrap_lines ~width:w
                   (if d.keeper_files = [] then "  none"
                    else "  " ^ String.concat ", " d.keeper_files));
              push ~tone:Line_section "Exact Lanes";
              push_all
                (wrap_lines ~width:w
                   (if d.lane_ids = [] then "  none"
                    else "  " ^ String.concat ", " d.lane_ids));
              List.iter
                (fun (k, r) ->
                  push_kv ~prefix:"  assign " (Printf.sprintf "@%s -> %s" k r))
                (take_n 12 d.assignments)))
  | Runtime_store.Sec_params -> (
      match Runtime_store.selected_runtime_param rt with
      | None ->
          push
            (Say.resolve lang
               (Say.make ~ko:"선택된 파라미터가 없습니다"
                  ~en:"No runtime parameter selected"))
      | Some p ->
          push_kv ~prefix:"Param: "
            (Printf.sprintf "%s (%s)" p.key
               (if p.has_override then "overridden" else "default"));
          push_kv ~prefix:"Current: "
            (Chat_transcript.scrub_secrets_in_text
               (Yojson.Safe.to_string p.current));
          push_kv ~prefix:"Default: "
            (Chat_transcript.scrub_secrets_in_text
               (Yojson.Safe.to_string p.default));
          push_kv ~prefix:"Type: " (Option.value p.value_type ~default:"unknown");
          push_kv ~prefix:"Choices: "
            (if p.choices = [] then "free-form"
             else String.concat ", " p.choices);
          push_kv ~prefix:"Description: "
            (Chat_transcript.scrub_secrets_in_text
               (Option.value p.description ~default:"—")))
  | Runtime_store.Sec_async_requests -> (
      (match Observed.to_option rt.async_requests with
      | Some { state = Wire_runtime.Async_ready c; _ } ->
          push_all
            (wrap_lines ~width:w
               (Printf.sprintf
                  "Broker: ready · active=%d · runtime_owned=%d · unknown=%d · errors=%d"
                  c.active c.runtime_owned c.ownership_unknown
                  c.record_errors_count))
      | Some
          {
            state = Wire_runtime.Async_unavailable { status; error_detail };
            _;
          } ->
          push_all
            (wrap_lines ~width:w
               (Printf.sprintf "Broker: %s (counts unavailable)" status));
          Option.iter
            (fun e ->
              push_kv ~tone:Line_error ~prefix:"Error: "
                (Chat_transcript.scrub_secrets_in_text e))
            error_detail
      | None -> ());
      match Runtime_store.selected_async_request rt with
      | None -> (
          match Observed.to_option rt.async_requests with
          | Some { state = Wire_runtime.Async_unavailable _; _ } ->
              push_all
                (wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:"비동기 브로커 미가용 — 활성 요청 수 미보고"
                         ~en:
                           "Async broker unavailable — request counts not reported")))
          | Some { state = Wire_runtime.Async_ready _; _ } | None ->
              push
                (Say.resolve lang
                   (Say.make ~ko:"활성 비동기 요청 없음"
                      ~en:"No active async requests")))
      | Some r -> (
          push ~tone:Line_section "Request Detail";
          push_kv ~prefix:"Request ID: " r.request_id;
          push_kv ~prefix:"Keeper: "
            (Printf.sprintf "@%s · Submitted By: %s" r.keeper_name
               r.submitted_by);
          push_kv ~prefix:"Status: "
            (Printf.sprintf "%s · Ownership: %s" r.status
               (Option.value r.worker_ownership ~default:"—"));
          push_kv ~prefix:"Elapsed: "
            (Printf.sprintf "%s · Ok: %s"
               (match r.elapsed_sec with
               | Some s -> Printf.sprintf "%.1fs" s
               | None -> "—")
               (match r.ok with
               | Some true -> "true"
               | Some false -> "false"
               | None -> "pending"));
          match r.result_preview with
          | None -> ()
          | Some pv ->
              let pv_wrapped =
                String.split_on_char '\n'
                  (Chat_transcript.scrub_secrets_in_text pv)
                |> List.concat_map (wrap_lines ~width:w)
              in
              let pv_n = List.length pv_wrapped in
              if folded && pv_n > 16 then (
                push ~tone:Line_section "Result Preview";
                push_all (take_n 12 pv_wrapped);
                push_all ~tone:Line_accent
                  (wrap_lines ~width:w
                     (Say.resolve lang
                        (Say.make
                           ~ko:
                             (Printf.sprintf "▸ … +%d줄 더 있음 — [Space] 펼치기"
                                (pv_n - 12))
                           ~en:
                             (Printf.sprintf
                                "▸ … +%d more lines — [Space] expand" (pv_n - 12))))))
              else (
                push ~tone:Line_section
                  (if pv_n > 16 then
                     Say.resolve lang
                       (Say.make
                          ~ko:
                            (Printf.sprintf "▾ Result Preview (%d줄 · [Space] 접기)"
                               pv_n)
                          ~en:
                            (Printf.sprintf
                               "▾ Result Preview (%d lines · [Space] fold)" pv_n))
                   else "Result Preview");
                push_all pv_wrapped))));
  List.rev !lines

let artifact_json_wrapped_lines ~width raw_body : string list =
  let w = max 1 width in
  let pretty =
    match Yojson.Safe.from_string raw_body with
    | j -> Yojson.Safe.pretty_to_string j
    | exception Yojson.Json_error _ -> raw_body
  in
  String.split_on_char '\n' pretty |> List.concat_map (wrap_lines ~width:w)

let log_detail_visible_tree_lines ~fold (tree_lines : Masc_tui_ui.Json_tree.line list) =
  let total = List.length tree_lines in
  if Model.equal_fold_mode fold Model.Fold_compact && total > 12 then
    (take_n 8 tree_lines, total - 8)
  else (tree_lines, 0)

let code_right_pane_line_count (m : Model.t) : int =
  let c = m.infra.code in
  match c.right_mode with
  | Infra_store.Code_file -> (
      match Infra_store.open_file_for_current m.infra with
      | Some f -> List.length (String.split_on_char '\n' f.content)
      | None -> 0)
  | Infra_store.Code_search_results -> 0
  | Infra_store.Code_git_status -> (
      match Observed.to_option c.git_status with
      | Some (sc, st) when Wire_infra.equal_workspace_scope sc c.scope ->
          2 + List.length st.changes
      | Some _ | None -> 0)
  | Infra_store.Code_git_branches -> (
      match Observed.to_option c.git_branches with
      | Some (sc, bs) when Wire_infra.equal_workspace_scope sc c.scope ->
          List.length bs
      | Some _ | None -> 0)
  | Infra_store.Code_git_worktrees -> (
      match Observed.to_option c.git_worktrees with
      | Some (sc, ws) when Wire_infra.equal_workspace_scope sc c.scope ->
          List.length ws
      | Some _ | None -> 0)
  | Infra_store.Code_git_blame -> (
      let expected_path = Infra_store.active_code_file_path m.infra in
      match Observed.to_option c.git_blame with
      | Some (sc, path, bs)
        when Wire_infra.equal_workspace_scope sc c.scope
             && (match expected_path with
                | Some exp -> String.equal exp path
                | None -> true) ->
          List.length bs
      | Some _ | None -> 0)
  | Infra_store.Code_git_log -> (
      let expected_path = Infra_store.active_code_file_path m.infra in
      match Observed.to_option c.git_log with
      | Some (sc, path, cs)
        when Wire_infra.equal_workspace_scope sc c.scope
             && (match expected_path with
                | Some exp -> String.equal exp path
                | None -> true) ->
          List.length cs
      | Some _ | None -> 0)
  | Infra_store.Code_review ->
      let left_ratio =
        Model.effective_split_ratio_for_width
          ~total_w:(Model.inner_body_width m) ~base:0.32 m
      in
      let diff_cols =
        Code_review_layout.effective_diff_pane_width
          ~zoomed:(Model.is_zoomed_active m) ~viewport_rows:m.viewport.rows
          ~sidebar_width:(Model.effective_sidebar_width m)
          ~left_ratio
          ~viewport_cols:m.viewport.cols
          ~sidebar_docked:(Model.sidebar_docked m) ()
      in
      List.length (Infra_store.review_diff_rows ~cols:diff_cols m.infra)

let memory_right_pane_max_scroll ~bp ~(rect : Rect.t)
    (k : Knowledge_store.t) =
  let inner = ui_card_inner rect in
  let content = ui_pad_content ~bp inner in
  if Rect.is_empty content then 0
  else
    match Observed.to_option (Knowledge_store.current_memory_diff k) with
    | None -> 0
    | Some _ ->
        (* Matches draw_temporal_memory_diff (screen_knowledge.ml):
           Row 0 summary (1) + Stacked_bar (2 if y+1 < bottom, unconditionally
           for both Keeper_diff and World_diff) + OS line (1 if keeper matches)
           + Memory_flow Braille chart (chart_height_for ~avail_h:(bottom - y))
           + divider (1). *)
        let y = ref 0 in
        let bottom = content.h in
        if !y < bottom then incr y;
        if !y + 1 < bottom then y := !y + 2;
        (match
           Option.bind k.memory_diff_keeper (fun keeper ->
               Observed.to_option
                 (Knowledge_store.memory_os_internals_for ~keeper k))
         with
        | Some _ when !y < bottom -> incr y
        | Some _ | None -> ());
        let flow_h =
          Masc_tui_ui.Memory_flow.chart_height_for ~avail_h:(bottom - !y)
        in
        if flow_h > 0 then y := !y + flow_h;
        if !y < bottom then incr y;
        let avail_h = max 1 (bottom - !y) in
        max 0 (Knowledge_store.memory_diff_line_count k - avail_h)

(* The Wiki tab's cards, laid out as [Screen_knowledge.render_wiki] draws
   them. *)
let wiki_preview_frame (m : Model.t) =
  Wiki_card_layout.frame ~split_ratio_delta:m.nav.split_ratio_delta
    ~show_tab_strip:
      (Knowledge_store.has_open_doc_tabs_for Nav.Knowledge_wiki m.knowledge)
    ~zoomed:(Model.is_zoomed_active m) (ui_bp m) (ui_body_rect m)

let knowledge_detail_max_scroll (m : Model.t) =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let k = m.knowledge in
  let body_after_bar =
    match
      Masc_tui_ui.Layout.split_v br
        [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ _; b ] -> b
    | _ -> br
  in
  let zoomed = Model.is_zoomed_active m in
  match k.active_tab with
  | Nav.Knowledge_board -> (
      match Knowledge_store.board_detail_post k with
      | None -> 0
      | Some p ->
          let right_rect =
            if zoomed then body_after_bar
            else
              let left_ratio =
                Model.effective_split_ratio_for_width ~total_w:body_after_bar.w
                  ~base:0.48 m
              in
              snd
                (Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                   ~left_ratio ~top_ratio:0.54 bp body_after_bar)
          in
          match k.thread_view with
          | Knowledge_store.Thread_comments -> (
              let content =
                Knowledge_store.board_comment_reading_rect ~bp k right_rect
              in
              match Knowledge_store.selected_thread_comment ~post_id:p.id k with
              | None -> 0
              | Some tc ->
                  markdown_max_scroll ~theme ~width:content.w ~height:content.h
                    tc.comment.body)
          | Knowledge_store.Thread_post ->
              let inner = ui_card_inner right_rect in
              let band_h = if inner.h >= 7 then 2 else 1 in
              let content =
                Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
                  ~h:(max 0 (inner.h - band_h))
                |> ui_pad_content ~bp
              in
              let vote_used =
                match k.armed_vote with
                | Some (Knowledge_store.Vote_post pid, _)
                  when String.equal pid p.id && content.h > 0 ->
                    1
                | Some ((Knowledge_store.Vote_post _ | Knowledge_store.Vote_comment _), _)
                | None ->
                    0
              in
              let after_vote = max 0 (content.h - vote_used) in
              let header_used =
                match p.succession_chain_root_id, p.chain_depth with
                | Some _, Some d when d > 1 && after_vote > 0 ->
                    if after_vote >= 2 then 2 else 1
                | _ -> if after_vote >= 6 then 1 else 0
              in
              let rem = max 0 (after_vote - header_used) in
              let body_lines =
                if content.w <= 0 then 0
                else
                  List.length
                    (Masc_tui_ui.Markdown.render_lines ~width:content.w ~theme
                       p.body)
              in
              let comment_lines =
                let target_matches =
                  Option.equal String.equal k.active_thread_target (Some p.id)
                in
                match k.active_thread with
                | Observed.Value { data = tp, cs; _ }
                  when String.equal tp.id p.id ->
                    let threaded = Knowledge_store.order_comments_threaded cs in
                    if threaded = [] then 0
                    else
                      1
                      + Knowledge_store.wrapped_comment_lines_count ~theme
                          ~width:(max 8 (content.w - 2)) ~max_body_lines:12
                          threaded
                | Observed.Loading _ when target_matches -> 2
                | Observed.Failed _ when target_matches -> 2
                | Observed.Value _ | Observed.Loading _ | Observed.Failed _
                | Observed.Absent | Observed.Unreported ->
                    0
              in
              let total_lines = body_lines + comment_lines in
              let has_indicator = total_lines > rem && rem >= 2 in
              let eff_h = if has_indicator then rem - 1 else rem in
              max 0 (total_lines - max 1 eff_h))
  | Nav.Knowledge_wiki ->
      wiki_preview_max_scroll ~bp ~theme ~lang:m.lang (wiki_preview_frame m) k
  | Nav.Knowledge_artifacts -> (
      match Knowledge_store.selected_artifact k with
      | None -> 0
      | Some a ->
          let artifacts_body =
            if
              Knowledge_store.has_open_doc_tabs_for Nav.Knowledge_artifacts k
              && br.h >= Wiki_card_layout.doc_tab_strip_min_h
            then
              match
                Masc_tui_ui.Layout.split_v br
                  [
                    Masc_tui_ui.Layout.Fixed 1;
                    Masc_tui_ui.Layout.Fixed 1;
                    Masc_tui_ui.Layout.Flex 1;
                  ]
              with
              | [ _; _; b ] -> b
              | _ -> body_after_bar
            else body_after_bar
          in
          let right_rect =
            if zoomed then artifacts_body
            else
              let left_ratio =
                Model.effective_split_ratio_for_width ~total_w:artifacts_body.w
                  ~base:0.44 m
              in
              snd
                (Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                   ~left_ratio ~top_ratio:0.48 bp artifacts_body)
          in
          let inner = ui_card_inner right_rect in
          let band_h = if inner.h >= 7 then 2 else 1 in
          let content =
            Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
              ~h:(max 0 (inner.h - band_h))
            |> ui_pad_content ~bp
          in
          let fixed_hdr =
            if not (String.equal (String.trim k.artifact_search_query) "") then 3
            else 2
          in
          let doc_h = max 1 (content.h - fixed_hdr) in
          let detail_opt = Knowledge_store.artifact_detail_for_entry a k in
          let raw_body =
            match detail_opt with Some d -> d.content | None -> ""
          in
          let fmt = Wire_knowledge.artifact_format_of_entry a in
          let body_rows =
            if String.equal (String.trim raw_body) "" then 0
            else
              match (k.artifact_view_mode, fmt) with
              | `Raw_source, (`Html | `Markdown) ->
                  List.length (String.split_on_char '\n' raw_body)
              | `Document, `Html ->
                  List.length
                    (Masc_tui_ui.Html_doc.render_lines ~width:(max 1 content.w)
                       ~theme ~lang:m.lang raw_body)
              | `Document, `Markdown ->
                  let is_json = Knowledge_store.is_json_artifact a in
                  if is_json then
                    List.length
                      (artifact_json_wrapped_lines ~width:(max 1 content.w)
                         raw_body)
                  else
                    List.length
                      (Masc_tui_ui.Markdown.render_lines ~width:(max 1 content.w)
                         ~theme raw_body)
          in
          let rev_rows =
            match detail_opt with
            | Some d when d.revisions <> [] -> 1 + List.length d.revisions
            | Some _ ->
                if not zoomed then 0
                else (
                  match Observed.to_option k.artifacts with
                  | Some items when List.length items > 1 ->
                      1 + List.length items
                  | Some _ | None -> 0)
            | None -> 0
          in
          let total_rows =
            if rev_rows = 0 then body_rows
            else if body_rows = 0 then rev_rows
            else body_rows + 1 + rev_rows
          in
          max 0 (total_rows - doc_h))
  | Nav.Knowledge_memory -> (
      let right_rect =
        if zoomed then body_after_bar
        else
          let left_ratio =
            Model.effective_split_ratio_for_width ~total_w:body_after_bar.w
              ~base:0.48 m
          in
          snd
            (Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
               ~left_ratio ~top_ratio:0.48 bp body_after_bar)
      in
      match k.memory_subview with
      | Knowledge_store.Mem_diff_flow ->
          memory_right_pane_max_scroll ~bp ~rect:right_rect k
      | Knowledge_store.Mem_health_ledger | Knowledge_store.Mem_context ->
          let inner = ui_card_inner right_rect |> ui_pad_content ~bp in
          if Rect.is_empty inner then 0
          else
            let total =
              List.length (knowledge_memory_subview_lines ~width:inner.w k)
            in
            max 0 (total - max 1 inner.h))

(* Selects the next or previous body link to an existing wiki page, in the
   order the rendered page shows them. With no link selected, it starts from
   the links in view. The scroll moves only when the link is out of view. *)
let step_wiki_link ~now ~delta (m : Model.t) =
  let k = m.knowledge in
  let page =
    Option.bind (Knowledge_store.selected_wiki_slug k) (fun slug ->
      Option.map (fun detail -> slug, detail)
        (Observed.to_option (Knowledge_store.wiki_page_for ~slug k)))
  in
  let size =
    Option.map
      (fun (r : Rect.t) -> (r.w, r.h))
      (wiki_page_markdown_rect ~bp:(ui_bp m) (wiki_preview_frame m))
  in
  match (page, size) with
  | Some (slug, (detail : Wire_knowledge.wiki_page_detail)), Some (width, height)
    ->
      let theme = Theme.of_preset m.theme_preset in
      let lines =
        Masc_tui_ui.Markdown.render_lines ~theme ~width
          ~embeds:(Knowledge_store.wiki_markdown_embeds ~lang:m.lang k detail)
          detail.body_markdown
      in
      let page_links = Knowledge_store.wiki_page_links detail in
      let links =
        Masc_tui_ui.Markdown.link_first_lines lines
        |> List.filter (fun (uri, _) ->
               List.exists (fun (raw, _) -> String.equal raw uri) page_links)
        |> Array.of_list
      in
      let count = Array.length links in
      if count = 0 then
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:"이 쪽에는 다른 위키 쪽으로 가는 링크가 없어요"
               ~en:"No links to other wiki pages on this page")
            m,
          [] )
      else
        let max_scroll = Int.max 0 (List.length lines - height) in
        let scroll = Int.min max_scroll k.detail_scroll_offset in
        let current =
          Option.bind (Knowledge_store.selected_wiki_link ~slug k) (fun uri ->
              Array.find_index (fun (seen, _) -> String.equal seen uri) links)
        in
        let index =
          match current with
          | Some i -> Int.max 0 (Int.min (count - 1) (i + delta))
          | None when delta > 0 ->
              Option.value ~default:0
                (Array.find_index (fun (_, line) -> line >= scroll) links)
          | None ->
              let rec last_in_view i =
                if i < 0 then count - 1
                else if snd links.(i) < scroll + height then i
                else last_in_view (i - 1)
              in
              last_in_view (count - 1)
        in
        let uri, line = links.(index) in
        let detail_scroll_offset =
          if line >= scroll && line < scroll + height then scroll
          else Int.min max_scroll line
        in
        let knowledge =
          {
            (Knowledge_store.select_wiki_link ~slug (Some uri) k) with
            detail_scroll_offset;
          }
        in
        ({ m with knowledge }, [])
  | (Some _ | None), (Some _ | None) -> (m, [])

let wiki_link_back_knowledge (m : Model.t) =
  if not (Model.is_wiki_detail_active m) then None
  else
    Option.bind (Knowledge_store.selected_wiki_slug m.knowledge)
      (fun slug -> Knowledge_store.wiki_link_back ~slug m.knowledge)

let wiki_link_back_ready m = Option.is_some (wiki_link_back_knowledge m)

(* The restored scroll is clamped: the card may have been resized since. *)
let wiki_link_back (m : Model.t) =
  match wiki_link_back_knowledge m with
  | Some knowledge ->
      let next = { m with knowledge } in
      let detail_scroll_offset =
        Int.min
          (knowledge_detail_max_scroll next)
          knowledge.detail_scroll_offset
      in
      let next =
        { next with knowledge = { knowledge with detail_scroll_offset } }
      in
      (next, View_fetches.fetches_for_current_view next)
  | None -> (m, [])

let work_detail_max_scroll (m : Model.t) =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let zoomed = Model.is_zoomed_active m in
  match m.work.active_tab with
  | Nav.Work_pipeline -> (
      match Work_store.selected_goal m.work with
      | None -> 0
      | Some g ->
          let right_rect =
            if zoomed then br
            else if br.w >= 96 then
              let ratio =
                Model.effective_split_ratio_for_width ~total_w:br.w ~base:0.46 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp br
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              let goals_n = List.length (Work_store.filtered_goals m.work) in
              let top_h =
                min
                  (max 5 (br.h / 2))
                  (Masc_tui_ui.Layout.adaptive_list_height ~items:goals_n
                     ~overhead:4 ~min_h:5 ~max_h:10 ())
              in
              match
                Masc_tui_ui.Layout.split_v_bp bp br
                  [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let right_rect =
            if (zoomed || not (Model.work_pipeline_has_linked_card m))
               && not (Rect.is_empty right_rect) then
              let notices = Work_store.verification_notice_rows
                ~max_rows:(Int.min 3 (Int.max 1 (right_rect.h - 3))) m.work in
              { right_rect with y = right_rect.y + notices; h = right_rect.h - notices }
            else right_rect
          in
          let r_inner = ui_card_inner right_rect in
          let content = ops_pad_content ~bp r_inner in
          if Rect.is_empty content then 0
          else
            let y = ref r_inner.y in
            let bottom = Rect.bottom r_inner in
            if r_inner.h >= 8 then
              y := !y + 2 + if r_inner.h >= 16 then 1 else 0
            else if !y < bottom then incr y;
            let action_h =
              if bottom - !y >= 4 then 2
              else if bottom - !y >= 2 then 1
              else 0
            in
            let body_bot = bottom - action_h in
            if !y < body_bot then begin
              let step_avail = body_bot - !y in
              let step_used =
                match g.phase with
                | Wire_work.Paused _ | Wire_work.Blocked _
                  when min 2 step_avail >= 2 ->
                    2
                | Wire_work.Executing
                | Wire_work.Verifying
                | Wire_work.Awaiting_confirmation
                | Wire_work.Paused _
                | Wire_work.Blocked _
                | Wire_work.Completed
                | Wire_work.Dropped ->
                    1
              in
              y := !y + step_used + if step_avail >= 12 then 1 else 0
            end;
            let linked = Work_store.goal_linked_tasks ~goal_id:g.id m.work in
            if body_bot - !y >= 5
               && Option.is_some (Work_store.linked_task_completion m.work linked)
            then y := !y + 2;
            (match g.last_review_note with
            | Some note
              when !y < body_bot && not (String.equal (String.trim note) "") ->
                incr y
            | Some _ | None -> ());
            let all_tasks = Work_store.tasks m.work in
            let unlinked_n = Work_store.unlinked_task_count m.work in
            let unattrib_n =
              match Observed.to_option m.work.candle_ledger with
              | Some l -> l.diagnostics.unattributed_count
              | None -> 0
            in
            if
              (zoomed || not (Model.work_pipeline_has_linked_card m))
              && (unlinked_n > 0 || unattrib_n > 0)
              && !y < body_bot
            then incr y;
            let rem_h = max 0 (body_bot - !y) in
            let linked_ids =
              List.filter_map
                (fun (tk : Wire_work.task) ->
                  match tk.goal_link with
                  | Wire_work.Linked gid when String.equal gid g.id -> Some tk.id
                  | Wire_work.Linked _ | Wire_work.Unlinked -> None)
                all_tasks
            in
            let related_verifs =
              List.filter
                (fun (v : Wire_work.verification_request) ->
                  List.exists (String.equal v.task_id) linked_ids)
                (Work_store.verifications_list m.work)
            in
            let rejected_verif =
              List.find_opt
                (fun (v : Wire_work.verification_request) ->
                  match v.review_observation with
                  | Some obs -> (
                      match obs.state with
                      | Wire_work.Review_rejected | Wire_work.Review_failed ->
                          true
                      | Wire_work.Review_unobserved
                      | Wire_work.Review_running
                      | Wire_work.Review_approved
                      | Wire_work.Review_unavailable
                      | Wire_work.Review_not_reviewed
                      | Wire_work.Review_commit_failed
                      | Wire_work.Review_execution_pending
                      | Wire_work.Review_execution_repair_required
                      | Wire_work.Review_cancelled
                      | Wire_work.Review_superseded ->
                          false)
                  | None -> false)
                related_verifs
            in
            let diff_h =
              match rejected_verif with
              | Some _ when rem_h >= 10 -> min 6 (rem_h / 3)
              | Some _ | None -> 0
            in
            let ev_h =
              match rejected_verif, related_verifs with
              | None, _ :: _ when rem_h >= 9 -> min 4 (rem_h / 3)
              | _ -> 0
            in
            let md_avail = max 0 (rem_h - diff_h - ev_h) in
            let md_max =
              if md_avail >= 3 then begin
                incr y;
                let md_h = max 0 (md_avail - 1) in
                let md_src =
                  Printf.sprintf "**%s:** %s\n\n**%s:** %s"
                    (Say.resolve m.lang
                       (Say.make ~ko:"성공 조건" ~en:"Success Measure"))
                    (Chat_transcript.rewrite_masc_links_for_markdown g.measure)
                    (Say.resolve m.lang
                       (Say.make ~ko:"측정 절차" ~en:"Procedure"))
                    (Chat_transcript.rewrite_masc_links_for_markdown g.procedure)
                in
                y := !y + md_h;
                markdown_max_scroll ~theme ~width:content.w ~height:md_h md_src
              end
              else if md_avail >= 1 then begin
                let md_src =
                  Chat_transcript.rewrite_masc_links_for_markdown
                    (g.measure ^ " · " ^ g.procedure)
                in
                y := !y + md_avail;
                markdown_max_scroll ~theme ~width:content.w ~height:md_avail
                  md_src
              end
              else 0
            in
            let diff_max =
              match rejected_verif with
              | Some rv when diff_h >= 2 && !y < body_bot ->
                  incr y;
                  let drect_h = max 0 (min (diff_h - 1) (body_bot - !y)) in
                  if drect_h <= 0 then 0
                  else
                    max 0 (rejection_diff_row_count ~lang:m.lang rv - drect_h)
              | Some _ | None -> 0
            in
            max md_max diff_max)
  | Nav.Work_inbox -> (
      match m.work.inbox_subview with
      | Work_store.Inbox_history -> 0
      | Work_store.Inbox_rules ->
          let _, sub_br = Work_store.inbox_subview_rects br in
          let right_rect =
            if zoomed then sub_br
            else if sub_br.w >= 96 then
              let ratio =
                Model.effective_split_ratio_for_width ~total_w:sub_br.w
                  ~base:0.56 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp sub_br
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              match
                Masc_tui_ui.Layout.split_v_bp bp sub_br
                  [ Masc_tui_ui.Layout.Ratio 0.52; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let r_inner = ui_card_inner right_rect in
          if Rect.is_empty r_inner then 0
          else
            let rule_rows =
              if Option.is_some (Work_store.selected_gate_rule m.work) then 6
              else 0
            in
            let mode_rows =
              if Option.is_some (Work_store.hitl_status m.work) then 2 else 0
            in
            let ov_rows =
              if Option.is_some (Observed.to_option m.work.tool_approval_modes)
              then 1
              else 0
            in
            let total_rows = rule_rows + 1 + mode_rows + ov_rows in
            max 0 (total_rows - r_inner.h)
      | Work_store.Inbox_queue -> (
          match
            Attention.current_filtered_item ~query:m.work.filter_query m.attention
          with
      | None ->
          let audit_row_count =
            if m.work.recent_decisions_24h <> [] then
              List.length m.work.recent_decisions_24h
            else
              match Observed.to_option m.work.gate_snapshot with
              | Some gs -> List.length gs.recent_resolved
              | None -> 0
          in
          if Attention.is_empty m.attention && audit_row_count > 0 then
            let hero_h = if br.h >= 12 then 4 else 3 in
            let split_rect =
              Rect.make ~x:br.x ~y:(br.y + hero_h) ~w:br.w
                ~h:(max 0 (br.h - hero_h))
            in
            let left_rect =
              if split_rect.w >= 96 then
                let ratio =
                  Model.effective_split_ratio_for_width ~total_w:split_rect.w
                    ~base:0.56 m
                in
                match
                  Masc_tui_ui.Layout.split_h_bp bp split_rect
                    [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ l; _ ] -> l
                | _ -> split_rect
              else
                match
                  Masc_tui_ui.Layout.split_v_bp bp split_rect
                    [ Masc_tui_ui.Layout.Ratio 0.55; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ t; _ ] -> t
                | _ -> split_rect
            in
            let a_inner = ui_card_inner left_rect in
            let vis_rows = max 1 (a_inner.h - 2) in
            max 0 (audit_row_count - vis_rows)
          else 0
      | Some entry -> (
          let _, br = Work_store.inbox_subview_rects br in
          let _, br = Work_store.inbox_queue_rects br m.work in
          let right_rect =
            if zoomed then br
            else if br.w >= 96 then
              let ratio =
                Model.effective_split_ratio_for_width ~total_w:br.w ~base:0.42 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp br
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              match
                Masc_tui_ui.Layout.split_v_bp bp br
                  [ Masc_tui_ui.Layout.Ratio 0.38; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let r_inner = ui_card_inner right_rect in
          let pad_x = Masc_tui_ui.Layout.card_pad_x_for_width bp r_inner.w in
          let content_full = Masc_tui_ui.Card.pad_inner ~pad_x r_inner in
          if Rect.is_empty content_full then 0
          else
            let band_h =
              if r_inner.h >= 7 then 2 + if r_inner.h >= 12 then 1 else 0 else 0
            in
            let avail_h = max 0 (r_inner.h - band_h) in
            let w = content_full.w in
            match entry.payload with
            | Attention.Payload_tool_approval ta ->
                let rem = max 0 (avail_h - 1) in
                let q_h = if rem < 2 then 0 else min 4 (max 1 (rem - 4)) in
                let q_max =
                  if q_h >= 1 then
                    markdown_max_scroll ~theme ~width:w ~height:q_h
                      (Chat_transcript.rewrite_masc_links_for_markdown
                         (Model.tool_approval_markdown ~lang:m.lang ta))
                  else 0
                in
                let after_q = max 0 (rem - q_h) in
                let jt_max =
                  if after_q > 2 then
                    let jt_h = max 0 (after_q - 2) in
                    let json =
                      parse_json_or_wrap_store ~key:"args" ta.args_preview
                    in
                    let lines =
                      Masc_tui_ui.Json_tree.flatten ~max_depth:3
                        ~redact_secrets:true json
                    in
                    if jt_h <= 0 then 0 else max 0 (List.length lines - jt_h)
                  else 0
                in
                max q_max jt_max
            | Attention.Payload_gate g ->
                let meta_rows =
                  if Option.is_some (Work_store.retry_meta_for_id ~id:g.id m.work)
                  then 1 else 0
                in
                let jt_h = max 0 (avail_h - 2 - meta_rows) in
                if jt_h <= 0 then 0
                else
                  let raw_in = Option.value g.input_preview ~default:"{}" in
                  let lines =
                    Masc_tui_ui.Json_tree.flatten ~max_depth:3
                      ~redact_secrets:true
                      (parse_json_or_wrap_store ~key:"input" raw_in)
                  in
                  max 0 (List.length lines - jt_h)
            | Attention.Payload_ask ask ->
                let ctx_md =
                  match ask.context with
                  | Some c when not (String.equal (String.trim c) "") ->
                      c ^ "\n\n"
                  | Some _ | None -> ""
                in
                let q_opt =
                  match ask.questions with q :: _ -> Some q | [] -> None
                in
                let prompt_md =
                  match q_opt with
                  | Some q ->
                      Printf.sprintf "%s**%s**\n\n%s" ctx_md q.header
                        (Chat_transcript.rewrite_masc_links_for_markdown
                           q.prompt)
                  | None -> ctx_md
                in
                let after_meta = max 0 (avail_h - 1) in
                let keycap_h = if avail_h > 0 then 1 else 0 in
                let content_h = max 0 (after_meta - keycap_h) in
                let choices_h =
                  match q_opt with
                  | Some q ->
                      let desired = List.length q.choices + 2 in
                      min (max 3 (content_h / 2)) desired
                  | None -> 0
                in
                let md_h =
                  if content_h = 0 then 0
                  else min content_h (max 1 (content_h - choices_h))
                in
                markdown_max_scroll ~theme ~width:w ~height:md_h prompt_md
            | Attention.Payload_goal_confirmation g ->
                let md_h = max 0 (avail_h - 2) in
                if md_h <= 0 then 0
                else
                  markdown_max_scroll ~theme ~width:w ~height:md_h
                    (Chat_transcript.rewrite_masc_links_for_markdown
                       (g.measure ^ "\n\n" ^ g.procedure)))))
  | Nav.Work_harness ->
      let _, right_rect =
        if zoomed then (Rect.empty, br)
        else
          let left_ratio =
            Model.effective_split_ratio_for_width ~total_w:br.w ~base:0.48 m
          in
          Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
            ~left_ratio ~top_ratio:0.48 bp br
      in
      let content = ui_card_inner right_rect |> ops_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let total =
          List.length (harness_verdict_detail_lines ~width:content.w m)
        in
        max 0 (total - max 1 content.h)
  | Nav.Work_tasks -> (
      match Work_store.selected_task m.work with
      | None -> 0
      | Some tk -> (
          match tk.description with
          | None -> 0
          | Some desc ->
              let body_r =
                match
                  Masc_tui_ui.Layout.split_v br
                    [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ _; b ] -> b
                | _ -> br
              in
              let detail_rect =
                if zoomed then body_r
                else if body_r.w >= 96 then
                  let ratio =
                    Model.effective_split_ratio_for_width ~total_w:body_r.w
                      ~base:0.54 m
                  in
                  match
                    Masc_tui_ui.Layout.split_h_bp bp body_r
                      [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
                  with
                  | [ _; r ] -> r
                  | _ -> Rect.empty
                else
                  match
                    Masc_tui_ui.Layout.split_v_bp bp body_r
                      [ Masc_tui_ui.Layout.Ratio 0.52; Masc_tui_ui.Layout.Flex 1 ]
                  with
                  | [ _; b ] -> b
                  | _ -> Rect.empty
              in
              let d_inner = ui_card_inner detail_rect in
              let content = ops_pad_content ~bp d_inner in
              if Rect.is_empty content then 0
              else
                let band_rows =
                  if d_inner.h >= 7 then
                    2 + if d_inner.h >= 12 then 1 else 0
                  else 0
                in
                let status_extra =
                  match tk.status with
                  | Wire_work.AwaitingVerification _ | Wire_work.Done _ -> 1
                  | Wire_work.Todo
                  | Wire_work.Claimed _
                  | Wire_work.InProgress _
                  | Wire_work.Cancelled _ ->
                      0
                in
                let has_evidence_row =
                  List.exists
                    (fun (v : Wire_work.verification_request) ->
                      String.equal v.task_id tk.id)
                    (Work_store.verifications_list m.work)
                  || Work_store.verification_read_notices m.work <> []
                in
                let meta_rows =
                  band_rows + 2 + status_extra
                  + if has_evidence_row then 1 else 0
                in
                let rem = max 0 (content.h - meta_rows) in
                let hairline = if rem >= 3 then 1 else 0 in
                let md_h = max 0 (rem - hairline) in
                if md_h <= 0 then 0
                else
                  let theme = Theme.of_preset m.theme_preset in
                  markdown_max_scroll ~theme ~width:content.w ~height:md_h
                    (Chat_transcript.rewrite_masc_links_for_markdown desc)))
  | Nav.Work_schedules -> (
      match Work_store.schedule_detail_row ~history:zoomed m.work with
      | None -> 0
      | Some row ->
          let detail_rect =
            if zoomed then br
            else if br.w >= 96 then
              let ratio = Model.effective_split_ratio_for_width ~total_w:br.w ~base:0.60 m in
              match Masc_tui_ui.Layout.split_h_bp bp br
                      [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ] with
              | [ _; r ] -> r
              | _ -> Rect.empty
            else
              match Masc_tui_ui.Layout.split_v_bp bp br
                      [ Masc_tui_ui.Layout.Ratio 0.58; Masc_tui_ui.Layout.Flex 1 ] with
              | [ _; b ] -> b
              | _ -> Rect.empty
          in
          let content = ops_pad_content ~bp (ui_card_inner detail_rect) in
          if Rect.is_empty content then 0
          else
            let lines =
              Schedule_view_model.lines ~lang:m.lang ~tz_offset_sec:m.tz_offset_sec
                ~width:content.w ~show_history:zoomed row m.work
            in
            max 0 (List.length lines - content.h))
  | Nav.Work_candle_scorecard -> (
      match Observed.to_option m.work.candle_ledger with
      | None -> 0
      | Some ledger ->
          let kpi_h = if br.h >= 22 then 5 else 0 in
          let main_r =
            Rect.make ~x:br.x ~y:(br.y + kpi_h) ~w:br.w
              ~h:(max 0 (br.h - kpi_h))
          in
          let left_r =
            if main_r.w >= 96 then
              let ratio =
                Model.effective_split_ratio_for_width ~total_w:main_r.w
                  ~base:0.56 m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp main_r
                  [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
              with
              | [ l; _ ] -> l
              | _ -> main_r
            else main_r
          in
          let ev_rect =
            match
              Masc_tui_ui.Layout.split_v_bp bp left_r
                [ Masc_tui_ui.Layout.Ratio 0.54; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; b ] -> b
            | _ -> Rect.empty
          in
          let e_inner = ui_card_inner ev_rect in
          let table_rows = max 1 (e_inner.h - 2) in
          max 0 (List.length ledger.recent_events - table_rows))

let tool_series_buckets_max_scroll ~bp ~(model : Model.t) ~(rect : Rect.t)
    ~buckets_n =
  if buckets_n <= 0 || Rect.is_empty rect then 0
  else
    let main_rect =
      match
        Masc_tui_ui.Layout.split_v rect
          [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
      with
      | [ _; b ] -> b
      | _ -> rect
    in
    let charts_h =
      if main_rect.h >= 22 then 9 else if main_rect.h >= 14 then 6 else 0
    in
    let bottom_rect =
      if charts_h > 0 then
        match
          Masc_tui_ui.Layout.split_v_bp bp main_rect
            [ Masc_tui_ui.Layout.Fixed charts_h; Masc_tui_ui.Layout.Flex 1 ]
        with
        | [ _; b ] -> b
        | _ -> main_rect
      else main_rect
    in
    let tbl_rect =
      if bottom_rect.w >= 86 then
        let ratio =
          Model.effective_split_ratio_for_width ~total_w:bottom_rect.w
            ~base:0.62 model
        in
        match
          Masc_tui_ui.Layout.split_h_bp bp bottom_rect
            [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
        with
        | [ l; _ ] -> l
        | _ -> bottom_rect
      else bottom_rect
    in
    let tbl_inner = ui_card_inner tbl_rect in
    let vis_rows = max 1 (tbl_inner.h - 2) in
    max 0 (buckets_n - vis_rows)

let runtime_tools_keeper_pane0_max_scroll (m : Model.t) =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let body_rect =
    match
      Masc_tui_ui.Layout.split_v br
        [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ _; b ] -> b
    | _ -> br
  in
  let left_rect, _ =
    let left_ratio =
      Model.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.52 m
    in
    Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
      ~left_ratio ~top_ratio:0.50 bp body_rect
  in
  let lc = ui_card_inner left_rect |> ui_pad_content ~bp in
  if Rect.is_empty lc then 0
  else
    match Observed.to_option m.runtime.tools_dashboard with
    | Some
        ({
           effective_keeper_surface =
             Some (Wire_runtime.Keeper_surface_available s);
           _;
         } as dash) ->
        let hdr_rows =
          3
          + (if s.skills_left_out <> [] then 1 else 0)
          + (if s.lane_addon_conflicts <> [] then 1 else 0)
          + (if
               Option.is_some dash.volume_gc_summary
               || Option.is_some dash.keeper_cleanup_summary
             then 1
             else 0)
          + (if lc.h >= 8 then 1 else 0)
          + 1
        in
        let vis = max 1 (lc.h - hdr_rows) in
        max 0 (List.length s.tools - vis)
    | Some
        {
          effective_keeper_surface =
            Some (Wire_runtime.Keeper_surface_unavailable _) | None;
          _;
        }
    | None ->
        0

let runtime_tools_quality_pane0_max_scroll (m : Model.t) =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let body_rect =
    match
      Masc_tui_ui.Layout.split_v br
        [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ _; b ] -> b
    | _ -> br
  in
  let left_rect, _ =
    let left_ratio =
      Model.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.52 m
    in
    Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
      ~left_ratio ~top_ratio:0.50 bp body_rect
  in
  let lc = ui_card_inner left_rect |> ui_pad_content ~bp in
  if Rect.is_empty lc then 0
  else
    match Observed.to_option m.runtime.tool_quality with
    | None -> 0
    | Some tq ->
        let total_lines =
          4 + Int.min 20 (List.length tq.by_tool)
          + (if tq.failure_categories = [] then 0
             else 2 + Int.min 12 (List.length tq.failure_categories))
          + (if tq.by_keeper = [] then 0
             else 2 + Int.min 10 (List.length tq.by_keeper))
          + (if tq.by_runtime = [] then 0
             else 2 + Int.min 10 (List.length tq.by_runtime))
        in
        max 0 (total_lines - lc.h)

let runtime_preview_warning_lines ~width runtime =
  Runtime_store.raw_preview_warnings runtime
  |> List.concat_map (fun warning ->
       Chat_transcript.scrub_secrets_in_text warning
       |> Chat_transcript.wrap_plain_lines ~width:(max 1 width))

let runtime_detail_max_scroll (m : Model.t) =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let zoomed = Model.is_zoomed_active m in
  let body_rect =
    match
      Masc_tui_ui.Layout.split_v br
        [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
    with
    | [ _; b ] -> b
    | _ -> br
  in
  let detail_rect_for ~left_ratio ~top_ratio (r : Rect.t) =
    if zoomed then r
    else
      let eff_ratio =
        Model.effective_split_ratio_for_width ~total_w:r.w ~base:left_ratio m
      in
      snd
        (Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
           ~left_ratio:eff_ratio ~top_ratio bp r)
  in
  match m.runtime.active_tab with
  | Nav.Runtime_quotas_credits ->
      let left_rect, _ =
        let left_ratio =
          Model.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.46 m
        in
        Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
          ~left_ratio ~top_ratio:0.48 bp body_rect
      in
      let total = Runtime_store.subscription_window_count m.runtime in
      let top_sub_h =
        Masc_tui_ui.Layout.adaptive_list_height ~items:total ~overhead:4
          ~min_h:5
          ~max_h:(max 5 (left_rect.h * 52 / 100))
          ()
      in
      let sub_rect =
        if left_rect.h >= 11 then
          match
            Masc_tui_ui.Layout.split_v_bp bp left_rect
              [ Masc_tui_ui.Layout.Fixed top_sub_h; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ a; _ ] -> a
          | _ -> left_rect
        else left_rect
      in
      let content = ui_card_inner sub_rect |> ui_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let vis = content.h in
        let truncated = total > vis && vis >= 2 in
        let visible_limit = if truncated then vis - 1 else vis in
        max 0 (total - visible_limit)
  | Nav.Runtime_failover_lanes ->
      let right_rect =
        detail_rect_for ~left_ratio:0.56 ~top_ratio:0.54 body_rect
      in
      let insp_rect =
        match
          Masc_tui_ui.Layout.split_v_bp bp right_rect
            [ Masc_tui_ui.Layout.Ratio 0.52; Masc_tui_ui.Layout.Flex 1 ]
        with
        | [ a; _ ] -> a
        | _ -> right_rect
      in
      let insp_inner = ui_card_inner insp_rect in
      let content = ui_pad_content ~bp insp_inner in
      if Rect.is_empty insp_inner then 0
      else if Runtime_store.raw_preview_warnings m.runtime <> [] then
        if Rect.is_empty content then 0
        else
          let lines = runtime_preview_warning_lines ~width:content.w m.runtime in
          max 0 (List.length lines - content.h)
      else
        (match Runtime_store.selected_lane m.runtime with
         | None -> 0
         | Some lane when m.infra.show_raw_json ->
             if Rect.is_empty content then 0
             else max 0 (4 + List.length lane.runtime_ids - max 1 content.h)
         | Some lane ->
             let band_h = if insp_inner.h >= 6 then 2 else 1 in
             let body_area =
               Rect.make ~x:insp_inner.x ~y:(insp_inner.y + band_h)
                 ~w:insp_inner.w ~h:(max 0 (insp_inner.h - band_h))
               |> ui_pad_content ~bp
             in
             if Rect.is_empty body_area then 0
             else
               (* gauge (1) + optional spacer (0|1) + divider (1) before slot probes *)
               let spacer = if body_area.h >= 6 then 1 else 0 in
               let avail_slot_rows = max 1 (body_area.h - 2 - spacer) in
               max 0 (List.length lane.runtime_ids - avail_slot_rows))
  | Nav.Runtime_tools_usage -> (
      match m.runtime.tools_subview with
      | Runtime_store.Tools_keeper_skills -> (
          let right_rect =
            detail_rect_for ~left_ratio:0.52 ~top_ratio:0.50 body_rect
          in
          let rc = ui_card_inner right_rect |> ui_pad_content ~bp in
          if Rect.is_empty rc then 0
          else
            match Observed.to_option m.runtime.skills with
            | None -> 0
            | Some sk ->
                let hdr_rows =
                  1
                  + (if sk.rejections <> [] then 1 else 0)
                  + (if sk.shadows <> [] then 1 else 0)
                  + (if rc.h >= 8 then 1 else 0)
                  + 1
                in
                let vis = max 1 (rc.h - hdr_rows) in
                max 0 (List.length sk.surfaces - vis))
      | Runtime_store.Tools_quality_gate ->
          let right_rect =
            detail_rect_for ~left_ratio:0.52 ~top_ratio:0.50 body_rect
          in
          let rc = ui_card_inner right_rect |> ui_pad_content ~bp in
          let gate_n =
            match m.runtime.gate_tool_events with
            | Observed.Value { data = ev; _ } ->
                if ev.tool_rejections = [] then 2
                else 2 + Int.min 12 (List.length ev.tool_rejections)
            | Observed.Loading _ | Observed.Failed _ | Observed.Absent
            | Observed.Unreported ->
                1
          in
          let keeper_names =
            match Observed.to_option m.fleet.keepers with
            | Some ks ->
                List.map (fun (k : Wire_fleet.keeper_summary) -> k.name) ks
            | None -> []
          in
          let wait_n =
            match
              Runtime_store.selected_tools_surface_keeper ~keeper_names m.runtime
            with
            | None -> 0
            | Some keeper ->
                2
                +
                (match m.runtime.keeper_waiting_inventory with
                | Observed.Value { data = k, inv; _ }
                  when String.equal k keeper ->
                    if inv.rows = [] then 2
                    else 1 + Int.min 20 (List.length inv.rows)
                | Observed.Loading _ | Observed.Failed _ | Observed.Absent
                | Observed.Value _ | Observed.Unreported ->
                    1)
          in
          let total_lines = gate_n + wait_n in
          if Rect.is_empty rc then 0 else max 0 (total_lines - rc.h)
      | Runtime_store.Tools_prompts_presets ->
          let right_rect =
            detail_rect_for ~left_ratio:0.46 ~top_ratio:0.48 body_rect
          in
          let rc = ui_card_inner right_rect |> ui_pad_content ~bp in
          if Rect.is_empty rc then 0
          else
            let total_lines =
              List.length (runtime_pp_detail_lines ~width:rc.w m)
            in
            max 0 (total_lines - rc.h)
      | Runtime_store.Tools_usage_calls ->
          let buckets_n =
            match
              ( Observed.to_option m.runtime.tool_series_summary
              , Observed.to_option m.runtime.tool_series )
            with
            | Some s, _ -> List.length s.series.buckets
            | None, Some ts -> List.length ts.buckets
            | None, None -> 0
          in
          tool_series_buckets_max_scroll ~bp ~model:m ~rect:body_rect ~buckets_n
      | Runtime_store.Tools_catalog_tree -> 0)
  | Nav.Runtime_fusion -> (
      match Runtime_store.selected_fusion_run m.runtime with
      | None -> 0
      | Some run ->
          let right_rect =
            detail_rect_for ~left_ratio:0.44 ~top_ratio:0.46 body_rect
          in
          let rc = ui_card_inner right_rect |> ui_pad_content ~bp in
          if Rect.is_empty rc then 0
          else
            let total =
              List.length (fusion_detail_lines ~width:rc.w m ~run_id:run.run_id)
            in
            max 0 (total - max 1 rc.h))
  | Nav.Runtime_addons_browser when m.runtime.addon_catalog_mode -> (
      match Runtime_store.selected_addon_catalog_entry m.runtime with
      | Some (Wire_runtime.Catalog_package { manifest_path; _ }) -> (
          match Runtime_store.addon_preview_for ~manifest_path m.runtime with
          | None -> 0
          | Some preview ->
              let right_rect =
                detail_rect_for ~left_ratio:0.52 ~top_ratio:0.50 body_rect
              in
              let rc = ui_card_inner right_rect |> ui_pad_content ~bp in
              if Rect.is_empty rc then 0
              else
                let total =
                  List.length (addon_catalog_preview_lines ~width:rc.w preview)
                in
                max 0 (total - max 1 rc.h))
      | Some (Wire_runtime.Catalog_folder _ | Wire_runtime.Catalog_issue _)
      | None ->
          0)
  | Nav.Runtime_efficiency_spend
  | Nav.Runtime_connectors
  | Nav.Runtime_addons_browser ->
      0

let infra_detail_max_scroll (m : Model.t) =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let zoomed = Model.is_zoomed_active m in
  match m.infra.active_tab with
  | Nav.Infra_sandboxes -> (
      match Infra_store.selected_sandbox_keeper m.infra with
      | None -> 0
      | Some kp -> (
          let right_rect =
            if zoomed then br
            else
              let top_h = if br.w >= 100 then 6 else 4 in
              let body_rect =
                match
                  Masc_tui_ui.Layout.split_v_bp bp br
                    [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ _; b ] -> b
                | _ -> br
              in
              if body_rect.w < 100 then Rect.empty
              else
                let ratio =
                  Model.effective_split_ratio_for_width ~total_w:body_rect.w
                    ~base:0.60 m
                in
                match
                  Masc_tui_ui.Layout.split_h_bp bp body_rect
                    [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ _; r ] -> r
                | _ -> Rect.empty
          in
          let inner = ui_card_inner right_rect in
          if Rect.is_empty inner then 0
          else
            match
              sandbox_entry_info_for_keeper ~use_keeper_detail:true
                ~keeper:kp m.infra
            with
            | None -> 0
            | Some info ->
                let read = Infra_store.keeper_sandbox_read_for ~keeper:kp m.infra in
                let content = ui_pad_content ~bp inner in
                let notice_h =
                  if Rect.is_empty content then 0
                  else
                    min content.h
                      (Infra_store.keeper_sandbox_notice_rows ~has_displayed_rows:true read)
                in
                let _, inner = Rect.split_v inner ~top_h:notice_h in
                if m.infra.show_raw_json then
                  let content = ui_pad_content ~bp inner in
                  if Rect.is_empty content then 0
                  else
                    let lines =
                      Masc_tui_ui.Json_tree.flatten ~max_depth:5
                        ~redact_secrets:true info.json
                    in
                    max 0 (List.length lines - content.h)
                else
                  let eff_h =
                    if zoomed && inner.h >= 10 then max 0 (inner.h - 3)
                    else inner.h
                  in
                  let rem_rows =
                    sandbox_inspector_rem_rows ~inner_h:eff_h info
                  in
                  if rem_rows <= 0 then 0
                  else
                    max 0
                      (Infra_store.sandbox_inspector_event_count ~keeper:kp
                         m.infra
                      - rem_rows)))
  | Nav.Infra_repos_changes -> (
      match Infra_store.selected_change m.infra with
      | Some fc -> (
          match Infra_store.change_preview_rows fc with
          | [] -> 0
          | rows ->
              let _, right_rect =
                if zoomed then (Rect.empty, br)
                else
                  let left_ratio =
                    Model.effective_split_ratio_for_width ~total_w:br.w
                      ~base:0.42 m
                  in
                  Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                    ~left_ratio ~top_ratio:0.46 bp br
              in
              let inner = ui_card_inner right_rect in
              if Rect.is_empty inner then 0
              else
                let band_h = if inner.h >= 5 then 2 else 1 in
                let link_h, meta_rows =
                  match Infra_store.selected_repository m.infra with
                  | None -> (0, 0)
                  | Some r ->
                      let git_h =
                        match
                          Infra_store.repository_detail_for ~repo_id:r.id
                            m.infra
                        with
                        | Observed.Value { data = obs; _ }
                          when Option.is_some obs.git_status
                               || Option.is_some obs.sync_currency ->
                            1
                        | Observed.Failed _ -> 1
                        | Observed.Value _ | Observed.Loading _
                        | Observed.Absent | Observed.Unreported ->
                            0
                      in
                      let pr_h =
                        match m.infra.repository_pulls with
                        | Observed.Value { data = snap; _ } -> (
                            if Option.is_some snap.repositories_error then 1
                            else
                              match
                                Infra_store.pulls_entry_for ~repo_id:r.id
                                  m.infra
                              with
                              | Some entry -> (
                                  match
                                    Wire_infra.classify_pr_entry_state
                                      entry.state
                                  with
                                  | Wire_infra.Pr_entry_read ->
                                      if not zoomed then 1
                                      else
                                        let pr_n = List.length entry.pulls in
                                        let avail =
                                          max 0 (inner.h - band_h - 1 - git_h - 3)
                                        in
                                        if avail <= 0 || pr_n = 0 then 1
                                        else if pr_n <= min 3 avail then 1 + pr_n
                                        else if avail = 1 then 2
                                        else 2 + min 3 (avail - 1)
                                  | Wire_infra.Pr_entry_failed -> 1
                                  | Wire_infra.Pr_entry_other _ -> (
                                      match
                                        Wire_infra.classify_pulls_reader_state
                                          snap.reader_state
                                      with
                                      | Wire_infra.Reader_ready -> 0
                                      | Wire_infra.Reader_other _ -> 1))
                              | None -> (
                                  match
                                    Wire_infra.classify_pulls_reader_state
                                      snap.reader_state
                                  with
                                  | Wire_infra.Reader_ready -> 0
                                  | Wire_infra.Reader_other _ -> 1))
                        | Observed.Failed _ -> 1
                        | Observed.Loading _ | Observed.Absent
                        | Observed.Unreported ->
                            0
                      in
                      (1, git_h + pr_h)
                in
                let diff_h =
                  max 1 (inner.h - band_h - link_h - meta_rows - 1)
                in
                max 0 (List.length rows - diff_h))
      | None -> 0)
  | Nav.Infra_code ->
      let body_rect =
        match
          Masc_tui_ui.Layout.split_v br
            [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
        with
        | [ _; b ] -> b
        | _ -> br
      in
      let _, right_rect =
        if zoomed then (Rect.empty, body_rect)
        else
          let left_ratio =
            Model.effective_split_ratio_for_width ~total_w:body_rect.w
              ~base:0.32 m
          in
          Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
            ~left_ratio ~top_ratio:0.42 bp body_rect
      in
      let rc = ui_card_inner right_rect |> ui_pad_content ~bp in
      if Rect.is_empty rc then 0
      else
        let vis_h = max 1 (rc.h - 1) in
        max 0 (code_right_pane_line_count m - vis_h)
  | Nav.Infra_activity_logs -> (
      match Infra_store.selected_timeline_entry m.infra with
      | None -> 0
      | Some entry ->
          let body_rect =
            match
              Masc_tui_ui.Layout.split_v br
                [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; b ] -> b
            | _ -> br
          in
          let _, right_rect =
            if zoomed then (Rect.empty, body_rect)
            else if m.infra.acting_rail_open && body_rect.w >= 104 then
              let left_r, mid_r =
                Model.activity_logs_three_pane_ratios ~total_w:body_rect.w m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp body_rect
                  [
                    Masc_tui_ui.Layout.Ratio left_r;
                    Masc_tui_ui.Layout.Ratio mid_r;
                    Masc_tui_ui.Layout.Flex 1;
                  ]
              with
              | [ l; r; _ ] -> (l, r)
              | _ ->
                  let left_ratio =
                    Model.effective_split_ratio_for_width ~total_w:body_rect.w
                      ~base:0.62 m
                  in
                  Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                    ~left_ratio ~top_ratio:0.56 bp body_rect
            else
              let left_ratio =
                Model.effective_split_ratio_for_width ~total_w:body_rect.w
                  ~base:0.62 m
              in
              Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                ~left_ratio ~top_ratio:0.56 bp body_rect
          in
          let inner = ui_card_inner right_rect in
          if Rect.is_empty inner then 0
          else
            let band_h = if inner.h >= 6 then 2 else 1 in
            let content =
              Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
                ~h:(max 0 (inner.h - band_h))
              |> ui_pad_content ~bp
            in
            if Rect.is_empty content then 0
            else (
              match entry with
              | Infra_store.Entry_log e ->
                  let msg_lines =
                    Chat_transcript.wrap_plain_lines
                      ~width:(max 1 (content.w - 2))
                      e.message
                  in
                  let tree_lines =
                    Masc_tui_ui.Json_tree.flatten ~max_depth:5
                      ~redact_secrets:true e.details
                  in
                  let vis_tree, hidden_tree =
                    log_detail_visible_tree_lines ~fold:m.nav.detail_payload_fold
                      tree_lines
                  in
                  let tree_rows =
                    List.length vis_tree + if hidden_tree > 0 then 1 else 0
                  in
                  let total = List.length msg_lines + 2 + tree_rows in
                  max 0 (total - max 1 content.h)
              | Infra_store.Entry_event ev ->
                  let detail_lines =
                    match ev.detail with
                    | Some d when not (String.equal (String.trim d) "") ->
                        Chat_transcript.wrap_plain_lines
                          ~width:(max 1 (content.w - 2))
                          d
                    | Some _ | None -> []
                  in
                  let sum_lines =
                    Chat_transcript.wrap_plain_lines
                      ~width:(max 1 (content.w - 2))
                      ev.summary
                  in
                  let total =
                    List.length sum_lines + 4 + List.length detail_lines
                  in
                  max 0 (total - max 1 content.h)))

let keeper_tab_max_scroll ~embedded (m : Model.t) ~name ~tab =
  let content_w, content_h =
    Chat_transcript.keeper_content_rect_size ~embedded ~model:m
  in
  if content_w <= 0 || content_h <= 0 then 0
  else
    match tab with
    | Nav.Keeper_memory -> (
        let subbar_h = if content_h >= 4 then 1 else 0 in
        let body_h = max 0 (content_h - subbar_h) in
        match m.knowledge.keeper_memory_subview with
        | Knowledge_store.Kmem_diff_flow ->
            let footer_h = if body_h >= 7 then 2 else 0 in
            let inner_h = max 0 (body_h - footer_h) in
            let hdr_rows =
              match
                Observed.to_option
                  (Knowledge_store.memory_diff_for ~keeper:(Some name)
                     ~window:m.knowledge.memory_diff_window m.knowledge)
              with
              | Some
                  {
                    retrieval_heat = heat;
                    body = Wire_knowledge.Keeper_diff _;
                    _;
                  } ->
                  let has_os =
                    Option.is_some
                      (Observed.to_option
                         (Knowledge_store.memory_os_internals_for ~keeper:name
                            m.knowledge))
                  in
                  let base = 2 + if has_os then 1 else 0 in
                  let heat_rows =
                    match heat with
                    | Some h when h.hot + h.warm + h.cold + h.never_retrieved > 0
                                  && inner_h - base >= 4 -> 3
                    | None when inner_h > base -> 1
                    | Some _ | None -> 0
                  in
                  let y_after_heat = base + heat_rows in
                  let flow_h =
                    Masc_tui_ui.Memory_flow.chart_height_for
                      ~avail_h:(inner_h - y_after_heat)
                  in
                  let flow_rows =
                    if flow_h > 0 then
                      let rem_after = inner_h - (y_after_heat + flow_h) in
                      flow_h + if rem_after > 0 then 1 else 0
                    else 0
                  in
                  y_after_heat + flow_rows
              | Some { body = Wire_knowledge.World_diff _; _ } | None -> 0
            in
            let vis_h = max 1 (inner_h - hdr_rows) in
            let total =
              Knowledge_store.keeper_memory_diff_line_count ~name m.knowledge
            in
            max 0 (total - vis_h)
        | Knowledge_store.Kmem_health
        | Knowledge_store.Kmem_facts_tree
        | Knowledge_store.Kmem_journal ->
            let pad_x =
              if content_w < 20 then 0
              else if content_w < 44 then 1
              else Masc_tui_ui.Layout.card_pad_x (ui_bp m)
            in
            let inner_w = max 1 (content_w - (2 * pad_x)) in
            let total =
              List.length
                (keeper_memory_subview_lines ~width:inner_w ~name m.knowledge)
            in
            max 0 (total - max 1 body_h))
    | Nav.Keeper_trace -> (
        let trace_hdr_h =
          if content_h >= 6 then 2 else if content_h >= 2 then 1 else 0
        in
        let trace_body_h = max 1 (content_h - trace_hdr_h) in
        let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
        match ks.trace_section with
        | Keeper_context_store.Trace_metrics_logs ->
            let pad_x =
              if content_w < 20 then 0
              else if content_w < 44 then 1
              else Masc_tui_ui.Layout.card_pad_x (ui_bp m)
            in
            let inner_w = max 1 (content_w - (2 * pad_x)) in
            let total = List.length (keeper_logs_lines ~width:inner_w ~name ks) in
            max 0 (total - trace_body_h)
        | Keeper_context_store.Trace_runtime -> (
            match Infra_store.runtime_trace_for ~keeper:name m.infra with
            | None -> 0
            | Some tr ->
                let tree_h = max 1 (trace_body_h - 3) in
                let lines =
                  Masc_tui_ui.Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                    tr.raw
                in
                max 0 (List.length lines - tree_h))
        | Keeper_context_store.Trace_context
        | Keeper_context_store.Trace_tool_calls ->
            0)
    | Nav.Keeper_identity ->
        let pad_x =
          if content_w < 20 then 0
          else if content_w < 44 then 1
          else Masc_tui_ui.Layout.card_pad_x (ui_bp m)
        in
        let inner_w = max 1 (content_w - (2 * pad_x)) in
        let total =
          List.length (keeper_identity_lines ~width:inner_w ~name m)
        in
        max 0 (total - max 1 content_h)
    | Nav.Keeper_work_sandbox ->
        let left_h =
          if content_w >= 76 then content_h
          else
            match
              Masc_tui_ui.Layout.split_v ~gap:1
                (Rect.make ~x:0 ~y:0 ~w:content_w ~h:content_h)
                [ Masc_tui_ui.Layout.Ratio 0.56; Masc_tui_ui.Layout.Flex 1 ]
            with
            | t :: _ -> t.h
            | [] -> content_h
        in
        let n_tasks =
          List.length
            (List.filter
               (fun (tk : Wire_work.task) ->
                 match tk.status with
                 | Wire_work.Claimed { assignee; _ }
                 | Wire_work.InProgress { assignee; _ }
                 | Wire_work.AwaitingVerification { assignee; _ }
                 | Wire_work.Done { assignee; _ } ->
                     String.equal assignee name
                 | Wire_work.Cancelled { cancelled_by; _ } ->
                     String.equal cancelled_by name
                 | Wire_work.Todo -> false)
               (Work_store.tasks m.work))
        in
        let n_scheds =
          List.length
            (Keeper_cadence.keeper_schedules ~name (Work_store.schedules_list m.work))
        in
        let n_posts =
          List.length
            (List.filter
               (fun (p : Wire_knowledge.board_post) -> String.equal p.author name)
               (Knowledge_store.filtered_posts m.knowledge))
        in
        (* Fixed rows besides the cadence block: the Board recovery hint line,
           three section hairlines (tasks, schedules, posts), and three blank
           spacers separating them. *)
        let total_rows =
          Keeper_cadence.block_rows (Fleet_store.turn_pulse m.fleet name)
          + 7 + max 1 n_tasks + max 1 n_scheds + max 1 n_posts
        in
        max 0 (total_rows - max 1 left_h)
    | Nav.Keeper_chat
    | Nav.Keeper_config ->
        0

let memory_reading_max_scroll (m : Model.t) =
  match m.knowledge.memory_reading with
  | None -> 0
  | Some entry ->
      let bp = ui_bp m in
      let br = ui_body_rect m in
      let keeper_padded_w cw =
        let pad_x =
          if cw < 20 then 0
          else if cw < 44 then 1
          else Masc_tui_ui.Layout.card_pad_x bp
        in
        max 0 (cw - (2 * pad_x))
      in
      let rect_w, rect_h =
        match Model.active_inspector m with
        | Some _ -> (0, 0)
        | None -> (
            match m.nav.workspace with
            | Nav.Keepers
              when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
              ->
                let zoomed_keeper =
                  Model.is_zoomed_active m
                in
                let cw, ch =
                  Chat_transcript.keeper_content_rect_size
                    ~embedded:(not zoomed_keeper) ~model:m
                in
                let subbar_h = if ch >= 4 then 1 else 0 in
                let ch_after = max 0 (ch - subbar_h) in
                let footer_h = if ch_after >= 7 then 2 else 0 in
                (keeper_padded_w cw, max 0 (ch_after - footer_h))
            | Nav.Knowledge
              when Nav.equal_knowledge_tab m.knowledge.active_tab
                     Nav.Knowledge_memory ->
                let body_after_bar =
                  match
                    Masc_tui_ui.Layout.split_v br
                      [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
                  with
                  | [ _; b ] -> b
                  | _ -> br
                in
                let right_rect =
                  if Model.is_zoomed_active m then body_after_bar
                  else
                    let left_ratio =
                      Model.effective_split_ratio_for_width
                        ~total_w:body_after_bar.w ~base:0.48 m
                    in
                    snd
                      (Masc_tui_ui.Layout.adaptive_split_2
                         ~stack_on_compact:true ~left_ratio ~top_ratio:0.48
                         bp body_after_bar)
                in
                let content =
                  right_rect |> ui_card_inner |> ui_pad_content ~bp
                in
                (content.w, content.h)
            | Nav.Pulse
            | Nav.Work
            | Nav.Keepers
            | Nav.Knowledge
            | Nav.Runtime
            | Nav.Infra ->
                (0, 0))
      in
      if rect_w <= 0 || rect_h <= 1 then 0
      else
        (* [render_full_reading] reserves 1 row for the Full Reading header. *)
        let body_h = max 1 (rect_h - 1) in
        let total =
          List.length
            (Knowledge_store.project_memory_reading_lines ~width:rect_w
               ~theme:(Theme.of_preset m.theme_preset) ~lang:m.lang ~now_unix:m.freshness.last_wall_unix entry)
        in
        max 0 (total - body_h)

let memory_diagram_max_scroll (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (_, content_rect) ->
      let body_rect, _ = Memory_diagram.diagram_body_rect ~content_rect d in
      if Rect.is_empty body_rect then 0
      else
        let total =
          match Knowledge_store.memory_diagram_rendered d with
          | Some (Knowledge_store.Diagram_text { lines; _ }) ->
              List.length lines
          | Some (Knowledge_store.Diagram_pele_png { fallback_lines; _ }) ->
              if Memory_diagram.can_render_png_in_rect ~content_rect d then 0
              else List.length fallback_lines
          | None -> 0
        in
        max 0 (total - body_rect.h)
  | (Some _ | None), (Some _ | None) -> 0

let dive_max_scroll (m : Model.t) active =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  match active with
  | Nav.Tool_inspector tool_name ->
      let top_h = Model.tool_inspector_top_height ~body_h:br.h in
      let meta_rect =
        match
          Masc_tui_ui.Layout.split_v_bp bp br
            [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
        with
        | a :: _ -> a
        | [] -> br
      in
      let mc = ui_card_inner meta_rect |> ui_pad_content ~bp in
      if Rect.is_empty mc then 0
      else
        let lines = tool_inspector_lines ~width:mc.w ~theme m ~tool_name in
        max 0 (List.length lines - max 1 mc.h)
  | Nav.Skill_inspector ref_s ->
      let content = ui_card_inner br |> ui_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let lines = skill_inspector_lines ~width:content.w m ~reference:ref_s in
        max 0 (List.length lines - max 1 content.h)
  | Nav.Exact_run_inspector run_id ->
      let content = ui_card_inner br |> ui_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let lines = exact_run_inspector_lines ~width:content.w m ~run_id in
        max 0 (List.length lines - max 1 content.h)
  | Nav.File_inspector peek -> (
      let content = ui_card_inner br |> ui_pad_content ~bp in
      match
        Infra_store.file_peek_content ~keeper:peek.keeper ~path:peek.path m.infra
      with
      | Some c ->
          if Model.equal_fold_mode m.nav.inspector_fold Model.Fold_expanded
             && Masc_tui_ui.File_peek_mode.can_wrap_source
                  (Masc_tui_ui.File_peek_mode.classify ~line:peek.line
                     ~path:peek.path ~content:c.content)
          then
            let rows = file_peek_display_lines ~width:content.w ~wrapped:true c.content in
            max 0 (List.length rows - max 1 (content.h - 1))
          else
            (* One header row above the peek body; measure rendered rows for the active mode. *)
            Masc_tui_ui.File_peek_mode.max_scroll ~theme ~width:content.w
              ~height:(max 0 (content.h - 1))
              ~path:peek.path ~line:peek.line ~content:c.content
      (* Nothing to measure until the body arrives. Bounding by the current
         offset keeps the target line [o] chose. *)
      | None -> m.nav.inspector_scroll_offset)
  | Nav.Verification_inspector req_id -> (
      match
        List.find_opt
          (fun (v : Wire_work.verification_request) ->
            String.equal v.request_id req_id)
          (Work_store.verifications_list m.work)
      with
      | None -> 0
      | Some v ->
          let main_card_rect, json_card_rect =
            split_dive_with_json_store ~bp ~model:m
              ~show_raw_json:m.infra.show_raw_json br
          in
          let main_max =
            let inner = ui_card_inner main_card_rect in
            let notices = Work_store.verification_notice_rows ~max_rows:(Int.min 3 inner.h) m.work in
            let inner = { inner with y = inner.y + notices; h = inner.h - notices } in
            if Rect.is_empty inner then 0
            else
              let content = ops_pad_content ~bp inner in
              let y = ref inner.y in
              let bot = Rect.bottom inner in
              let has_header_band = inner.h >= 8 in
              if has_header_band then y := !y + 2;
              let action_h = if bot - !y >= 6 then 1 else 0 in
              let body_bot = bot - action_h in
              let kv_rows =
                (if not has_header_band then 1 else 0)
                + (if Option.is_some v.review_observation then 1 else 0)
                + 1
              in
              y := min body_bot (!y + kv_rows);
              let rest =
                Rect.make ~x:content.x ~y:!y ~w:content.w
                  ~h:(max 0 (body_bot - !y))
              in
              let tab_lines = verification_dive_tab_lines ~width:content.w m v in
              let tab_max = max 0 (List.length tab_lines - max 1 rest.h) in
              match m.work.verification_dive_tab with
              | Work_store.Verif_tab_summary
              | Work_store.Verif_tab_specs
              | Work_store.Verif_tab_tlc ->
                  tab_max
              | Work_store.Verif_tab_evidence ->
                  let split_gap = if rest.h >= 10 then 1 else 0 in
                  let chk_r, diff_r =
                    match
                      Masc_tui_ui.Layout.split_v ~gap:split_gap rest
                        [ Masc_tui_ui.Layout.Ratio 0.56; Masc_tui_ui.Layout.Flex 1 ]
                    with
                    | [ a; b ] -> (a, b)
                    | _ -> (rest, Rect.empty)
                  in
                  let ev_max =
                    if Rect.is_empty chk_r then 0
                    else
                      let ev_h = max 1 (chk_r.h - 1) in
                      max 0 (List.length tab_lines - ev_h)
                  in
                  let diff_max =
                    if Rect.is_empty diff_r then 0
                    else
                      let dr_h = max 0 (diff_r.h - 1) in
                      if dr_h <= 0 then 0
                      else max 0 (rejection_diff_row_count ~lang:m.lang v - dr_h)
                  in
                  max ev_max diff_max
          in
          let json_max =
            if Rect.is_empty json_card_rect then 0
            else
              json_card_max_scroll ~bp ~max_depth:4 json_card_rect
                (json_of_verification_store v)
          in
          max main_max json_max)

let move_keeper_config_selection ~embedded ~name ~delta (m : Model.t) =
  let _, content_h =
    Chat_transcript.keeper_content_rect_size ~embedded ~model:m
  in
  let viewport_rows = max 1 (content_h - 4) in
  let fallback_count =
    if Option.is_some (Fleet_store.find_keeper ~name m.fleet) then 5 else 0
  in
  let config =
    Config_store.move_keeper_selection ~viewport_rows ~lang:m.lang
      ~fallback_count ~delta m.config
  in
  ({ m with nav = { m.nav with keeper_detail_scroll_offset = 0 }; config }, [])

let runtime_pane_max_scroll ~pane_index (m : Model.t) =
  if pane_index <> 0 then runtime_detail_max_scroll m
  else
    match m.runtime.active_tab with
    | Nav.Runtime_tools_usage -> (
        match m.runtime.tools_subview with
        | Runtime_store.Tools_keeper_skills ->
            runtime_tools_keeper_pane0_max_scroll m
        | Runtime_store.Tools_quality_gate ->
            runtime_tools_quality_pane0_max_scroll m
        | Runtime_store.Tools_usage_calls
        | Runtime_store.Tools_catalog_tree
        | Runtime_store.Tools_prompts_presets ->
            runtime_detail_max_scroll m)
    | Nav.Runtime_quotas_credits
    | Nav.Runtime_efficiency_spend
    | Nav.Runtime_failover_lanes
    | Nav.Runtime_fusion
    | Nav.Runtime_connectors
    | Nav.Runtime_addons_browser ->
        runtime_detail_max_scroll m

let clamp_for_pane (m : Model.t) =
  let pane_count = Model.focusable_pane_count m in
  let clamped_pane =
    if pane_count <= 1 then 0
    else Int.max 0 (Int.min (pane_count - 1) m.nav.pane_index)
  in
  let m =
    if Int.equal clamped_pane m.nav.pane_index then m
    else { m with nav = { m.nav with pane_index = clamped_pane } }
  in
  let viewport_rows = estimated_viewport_rows m in
  let pane_index = m.nav.pane_index in
  match m.nav.overlay with
  | Some _ -> m
  | None -> (
      match Model.active_inspector m with
      | Some _ -> m
      | None -> (
          let zoomed = Model.is_zoomed_active m in
          match m.nav.workspace with
          | Nav.Work ->
              if Model.is_work_goal_zoomed m || Model.is_work_task_zoomed m then
                m
              else
              let eff_pane =
                if not zoomed then pane_index
                else
                  match m.work.active_tab with
                  | Nav.Work_pipeline when Model.work_pipeline_has_linked_card m ->
                      2
                  | Nav.Work_pipeline
                  | Nav.Work_tasks
                  | Nav.Work_schedules
                  | Nav.Work_inbox
                  | Nav.Work_candle_scorecard
                  | Nav.Work_harness ->
                      1
              in
              let max_detail_scroll = work_detail_max_scroll m in
              {
                m with
                work =
                  Work_store.move_selection ~pane_index:eff_pane
                    ~has_linked_card:(Model.work_pipeline_has_linked_card m)
                    ~viewport_rows ~max_detail_scroll ~delta:0 m.work;
              }
          | Nav.Runtime ->
              let rt = sync_runtime_companies_if_needed m in
              let eff_pane = if zoomed then 1 else pane_index in
              let max_detail_scroll =
                runtime_pane_max_scroll ~pane_index:eff_pane m
              in
              {
                m with
                runtime =
                  Runtime_store.move_selection ~pane_index:eff_pane
                    ~viewport_rows ~max_detail_scroll ~delta:0 rt;
              }
          | Nav.Knowledge ->
              let eff_pane = if zoomed then 1 else pane_index in
              let max_detail_scroll = knowledge_detail_max_scroll m in
              let knowledge =
                if
                  Nav.equal_knowledge_tab m.knowledge.active_tab
                    Nav.Knowledge_board
                  && eff_pane = 1
                  && m.knowledge.thread_view = Knowledge_store.Thread_comments
                then
                  {
                    m.knowledge with
                    thread_comment_scroll =
                      Store_scroll.clamp_scroll ~max_scroll:max_detail_scroll
                        m.knowledge.thread_comment_scroll;
                  }
                else
                  Knowledge_store.move_selection ~pane_index:eff_pane
                    ~viewport_rows ~max_detail_scroll ~delta:0 m.knowledge
              in
              { m with knowledge }
          | Nav.Infra ->
              let eff_pane =
                if not zoomed then pane_index
                else
                  match m.infra.active_tab with
                  | Nav.Infra_repos_changes
                    when Infra_store.repo_changes m.infra <> [] ->
                      2
                  | Nav.Infra_sandboxes
                  | Nav.Infra_repos_changes
                  | Nav.Infra_activity_logs
                  | Nav.Infra_code ->
                      1
              in
              let max_detail_scroll = infra_detail_max_scroll m in
              {
                m with
                infra =
                  Infra_store.move_selection ~pane_index:eff_pane ~viewport_rows
                    ~max_detail_scroll ~delta:0 m.infra;
              }
          | Nav.Pulse | Nav.Keepers -> m))

let jump_to_workspace ?(pane_index = 0) ?(zoomed = false) ?return_from
    (m : Model.t) ws =
  (* The return frame records where the user came from. A caller that
     retargets the destination tab before jumping passes the untouched model
     as [return_from] so the frame keeps the departure tab. *)
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = ws;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Model.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_store.unpin_memory_diff_revs
    |> Knowledge_store.close_memory_reading
    |> Knowledge_store.close_memory_diagram
    |> Knowledge_store.clear_pending_wiki_edit
    |> Knowledge_store.clear_armed_vote
    |> Knowledge_store.clear_pending_artifact_revision
    |> close_board_recovery
  in
  let attention =
    match ws with
    | Nav.Work when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox ->
        Attention.sync_selection ~query:m.work.filter_query m.attention
    | Nav.Pulse -> Attention.sync_selection ~query:"" m.attention
    | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
        m.attention
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      attention;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> sync_config_for_keeper_view
    |> Model.sync_sidebar_cursor
  in
  let eff_zoomed = zoomed && Model.can_zoom_current_view next0 in
  let max_pane = max 0 (Model.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane pane_index) in
  let next1 =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some clamped;
            pane_index = 0;
          };
      }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  let next = clamp_for_pane next1 in
  (next, View_fetches.fetches_for_current_view next)

let pop_workspace_return (m : Model.t) =
  match m.nav.workspace_return_stack with
  | [] -> None
  | frame :: rest ->
      let keep_ask =
        Option.equal Nav.equal_overlay frame.overlay (Some Nav.Ask_answer)
        || Model.has_preserved_ask_return
             {
               m.nav with
               inspector_return = frame.inspector_return;
               workspace_return_stack = rest;
             }
      in
      let restored_overlay, restored_ask_modal =
        match frame.overlay with
        | Some Nav.Ask_answer ->
            if Option.is_some m.ask_modal then (Some Nav.Ask_answer, m.ask_modal)
            else (None, None)
        | Some
            (( Nav.Incidents
             | Nav.Queue_context _
             | Nav.Palette
             | Nav.Settings _
             | Nav.Inline_action _
             | Nav.Account
             | Nav.Help
             | Nav.System_gate _ ) as ov) ->
            (Some ov, if keep_ask then m.ask_modal else None)
        | None -> (None, if keep_ask then m.ask_modal else None)
      in
      let work0 =
        if Nav.equal_work_tab m.work.active_tab frame.work_tab then m.work
        else Work_store.set_tab frame.work_tab m.work
      in
      (* [entity_listed = false] when the frame's goal or task is no longer
         listed: the tab is restored but not zoomed onto another entity. *)
      let work, entity_listed =
        match frame.work_return_entity_id with
        | None -> (work0, true)
        | Some id -> (
            let reselect selected select =
              if Option.equal String.equal selected (Some id) then (work0, true)
              else
                match select work0 with
                | Ok w -> (w, true)
                | Error `Not_listed -> (work0, false)
            in
            match frame.work_tab with
            | Nav.Work_pipeline ->
                reselect
                  (Option.map (fun (g : Wire_work.goal) -> g.id)
                     (Work_store.selected_goal work0))
                  (Work_store.select_goal_by_id ~goal_id:id)
            | Nav.Work_tasks ->
                reselect
                  (Option.map (fun (t : Wire_work.task) -> t.id)
                     (Work_store.selected_task work0))
                  (Work_store.select_task_by_id ~task_id:id)
            | Nav.Work_inbox
            | Nav.Work_harness
            | Nav.Work_schedules
            | Nav.Work_candle_scorecard ->
                (work0, true))
      in
      let knowledge0 =
        if Nav.equal_knowledge_tab m.knowledge.active_tab frame.knowledge_tab then
          m.knowledge
        else Knowledge_store.set_tab frame.knowledge_tab m.knowledge
      in
      let knowledge1 =
        knowledge0
        |> Knowledge_store.unpin_memory_diff_revs
        |> Knowledge_store.close_memory_reading
        |> Knowledge_store.clear_armed_vote
        |> Knowledge_store.clear_pending_artifact_revision
        |> Knowledge_store.close_memory_diagram
        |> Knowledge_store.clear_pending_wiki_edit
        |> close_board_recovery
      in
      (* The jump unpinned the revision range; the frame carries it back so
         [Esc] returns to the same comparison, not the pre-pin window. *)
      let knowledge =
        match frame.memory_diff_pin with
        | None -> knowledge1
        | Some { Model.pin_keeper; from_rev; to_rev } ->
            let keeper =
              if Option.equal String.equal knowledge1.memory_diff_keeper
                   pin_keeper
              then None
              else Some pin_keeper
            in
            Knowledge_store.pin_memory_diff_revs ?keeper ~from_rev ~to_rev
              knowledge1
      in
      let runtime0 =
        if Nav.equal_runtime_tab m.runtime.active_tab frame.runtime_tab then
          m.runtime
        else Runtime_store.set_tab frame.runtime_tab m.runtime
      in
      let runtime = { runtime0 with pending_addon_decl_path = None } in
      let infra0 =
        if Nav.equal_infra_tab m.infra.active_tab frame.infra_tab then m.infra
        else Infra_store.set_tab frame.infra_tab m.infra
      in
      let infra = { infra0 with show_raw_json = false } in
      let drafts =
        m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m
      in
      let config = Config_store.cancel_edit_field m.config in
      let attention =
        match frame.workspace with
        | Nav.Work when Nav.equal_work_tab work.active_tab Nav.Work_inbox ->
            Attention.sync_selection ~query:work.filter_query m.attention
        | Nav.Pulse -> Attention.sync_selection ~query:"" m.attention
        | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
            m.attention
      in
      let next0 =
        {
          m with
          nav =
            {
              m.nav with
              workspace = frame.workspace;
              inspector = frame.inspector;
              inspector_return = frame.inspector_return;
              workspace_return_stack = rest;
              overlay = None;
              pane_index = 0;
              pre_zoom_pane_index = None;
              zoomed = false;
              filter_focused = false;
              sidebar_focused = false;
              inspector_scroll_offset = 0;
              inspector_fold = Model.Fold_compact;
              keeper_detail_scroll_offset = 0;
              json_scroll_offset = 0;
            };
          drafts;
          config;
          attention;
          work;
          knowledge;
          runtime;
          infra;
          inline_modal = None;
          ask_modal = restored_ask_modal;
        }
      in
      let restored_zoom =
        frame.zoomed && entity_listed && Model.can_zoom_current_view next0
      in
      let next1 =
        {
          next0 with
          nav =
            {
              next0.nav with
              zoomed = restored_zoom;
              pre_zoom_pane_index =
                (if restored_zoom then frame.pre_zoom_pane_index else None);
              pane_index = frame.pane_index;
            };
        }
      in
      let max_pane = max 0 (Model.focusable_pane_count next1 - 1) in
      let clamped_pane = max 0 (min max_pane frame.pane_index) in
      let next2 =
        { next1 with nav = { next1.nav with pane_index = clamped_pane } }
        |> clamp_for_pane
      in
      let next =
        { next2 with nav = { next2.nav with overlay = restored_overlay } }
        |> sync_config_for_keeper_view
        |> Model.sync_sidebar_cursor
      in
      Some (next, View_fetches.fetches_for_current_view next)

let close_inspector ?(preserve_overlay = false) (m : Model.t) =
  match m.nav.inspector with
  | None -> (m, [])
  | Some _ ->
      let ret_pane, ret_zoom, ret_overlay =
        match m.nav.inspector_return with
        | Some frame -> frame
        | None -> (0, false, None)
      in
      let nav_cleared =
        { m.nav with inspector = None; inspector_return = None }
      in
      let keep_ask = Model.has_preserved_ask_return nav_cleared in
      let restored_overlay, restored_ask_modal =
        if preserve_overlay then (m.nav.overlay, m.ask_modal)
        else
          match ret_overlay with
          | Some Nav.Ask_answer ->
              if Option.is_some m.ask_modal then
                (Some Nav.Ask_answer, m.ask_modal)
              else (None, None)
          | Some
              (( Nav.Incidents
               | Nav.Queue_context _
               | Nav.Palette
               | Nav.Settings _
               | Nav.Inline_action _
               | Nav.Account
               | Nav.Help
               | Nav.System_gate _ ) as ov) ->
              (Some ov, if keep_ask then m.ask_modal else None)
          | None -> (None, if keep_ask then m.ask_modal else None)
      in
      let next0 =
        {
          m with
          nav =
            {
              nav_cleared with
              overlay = None;
              pane_index = 0;
              zoomed = false;
              inspector_scroll_offset = 0;
              inspector_fold = Model.Fold_compact;
              json_scroll_offset = 0;
            };
          ask_modal = restored_ask_modal;
          config = Config_store.cancel_edit_field m.config;
          knowledge =
            {
              (m.knowledge
              |> Knowledge_store.clear_armed_vote
              |> Knowledge_store.close_memory_reading
              |> Knowledge_store.clear_pending_artifact_revision
              |> Knowledge_store.close_memory_diagram
              |> Knowledge_store.clear_pending_wiki_edit)
              with
              board_recovery =
                Board_recovery.close m.knowledge.board_recovery;
            };
          infra = { m.infra with show_raw_json = false };
        }
      in
      let restored_zoom = ret_zoom && Model.can_zoom_current_view next0 in
      let next1 =
        {
          next0 with
          nav =
            {
              next0.nav with
              zoomed = restored_zoom;
              pre_zoom_pane_index =
                (if restored_zoom then next0.nav.pre_zoom_pane_index else None);
              pane_index = ret_pane;
            };
        }
      in
      let max_pane = max 0 (Model.focusable_pane_count next1 - 1) in
      let clamped_pane = max 0 (min max_pane ret_pane) in
      let next2 =
        { next1 with nav = { next1.nav with pane_index = clamped_pane } }
        |> clamp_for_pane
      in
      let next =
        { next2 with nav = { next2.nav with overlay = restored_overlay } }
        |> sync_config_for_keeper_view
      in
      (next, View_fetches.fetches_for_current_view next)

let task_dive_scroll_bounds (m : Model.t) (tk : Wire_work.task) : int * int =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let main_card_rect, _ =
    split_dive_with_json_store ~bp ~model:m ~show_raw_json:m.infra.show_raw_json br
  in
  let inner = ui_card_inner main_card_rect in
  if Rect.is_empty inner then (0, 0)
  else
    let content = ops_pad_content ~bp inner in
    let y = ref inner.y in
    let bot = Rect.bottom inner in
    if inner.h >= 8 then begin
      let has_who =
        match tk.status with
        | Wire_work.Todo -> false
        | Wire_work.Claimed _
        | Wire_work.InProgress _
        | Wire_work.AwaitingVerification _
        | Wire_work.Done _
        | Wire_work.Cancelled _ ->
            true
      in
      let band_h = if has_who then 2 else 1 in
      y := !y + band_h + if inner.h >= 14 then 1 else 0
    end;
    let action_h = if bot - !y >= 6 then 1 else 0 in
    let body_bot = bot - action_h in
    (* stepper + assignee + started_at + goal_link = 4 rows *)
    y := min body_bot (!y + 4);
    let v_opt = Work_store.verification_for_task ~task_id:tk.id m.work in
    let rest_h = max 0 (body_bot - !y) in
    let empty_v_notice_h =
      match v_opt with
      | Some _ -> 0
      | None ->
          Work_store.verification_notice_rows ~max_rows:(Int.min 2 rest_h) m.work
    in
    let desc_h =
      if rest_h <= 0 then 0
      else
        match tk.description, v_opt with
        | Some _, Some _ -> min rest_h (max 1 (rest_h / 2))
        | Some _, None -> max 0 (rest_h - empty_v_notice_h)
        | None, _ -> 0
    in
    let md_max =
      match tk.description with
      | Some d when desc_h > 0 ->
          let hdr = if desc_h >= 3 then 1 else 0 in
          y := !y + hdr;
          let actual_h = max 0 (min (desc_h - hdr) (body_bot - !y)) in
          y := !y + actual_h;
          markdown_max_scroll ~theme ~width:content.w ~height:actual_h
            (Chat_transcript.rewrite_masc_links_for_markdown d)
      | Some _ | None -> 0
    in
    let verif_max =
      match v_opt with
      | Some v when !y < body_bot ->
          y := !y + Work_store.verification_notice_rows
            ~max_rows:(Int.min 2 (body_bot - !y - 1)) m.work;
          incr y;
          let vr =
            Rect.make ~x:content.x ~y:!y ~w:content.w ~h:(max 0 (body_bot - !y))
          in
          let chk_r, diff_r =
            match
              Masc_tui_ui.Layout.split_v ~gap:0 vr
                [
                  Masc_tui_ui.Layout.Ratio 0.45;
                  Masc_tui_ui.Layout.Flex 1;
                ]
            with
            | [ a; b ] -> (a, b)
            | _ -> (vr, Rect.empty)
          in
          let cm =
            if Rect.is_empty chk_r then 0
            else max 0 (evidence_checklist_row_count v - max 1 chk_r.h)
          in
          let dm =
            if Rect.is_empty diff_r then 0
            else max 0 (rejection_diff_row_count ~lang:m.lang v - diff_r.h)
          in
          max cm dm
      | Some _ | None -> 0
    in
    (md_max, verif_max)

let hidden_verif_toast_msg (m : Model.t) =
  let unavailable =
    Say.make ~ko:"검증 목록을 읽을 수 없습니다" ~en:"Verifications unavailable"
  in
  let no_rows = Work_store.filtered_verifications m.work = [] in
  match m.work.verification_failure, m.work.verifications with
  | Some _, _ | None, Observed.Failed _ -> unavailable
  | None, Observed.Loading _ ->
      Say.make ~ko:"검증 목록을 불러오는 중입니다" ~en:"Loading verifications"
  | None, Observed.Unreported ->
      Say.make ~ko:"아직 검증 목록을 읽지 않았습니다" ~en:"Verifications not yet observed"
  | None, Observed.Absent -> Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows"
  | None, (Observed.Value { data = { coverage; _ }; _ } as obs) ->
      let stale = Observed.is_stale obs in
      (match coverage.backlog_issue with
      | Some (Backlog_recovered _) ->
          Say.make ~ko:"복구한 검증 기록입니다 · 읽기 전용" ~en:"Recovered verification records · read-only"
      | Some (Backlog_unreadable _) -> unavailable
      | None ->
          if not no_rows then
            Say.make ~ko:"검증 목록을 보려면 창 높이를 늘려주세요"
              ~en:"Increase terminal height to view verifications"
          else if stale then
            Say.make ~ko:"마지막으로 읽은 검증 목록에 표시할 항목이 없습니다"
              ~en:"No rows in the last verification read"
          else if coverage.truncated
                  || Option.exists (fun count -> count > 0) coverage.awaiting_unresolved_total
                  || Option.exists (fun count -> count > 0) coverage.unreadable_total then
            Say.make ~ko:"검증 목록 일부를 확인하지 못했습니다" ~en:"Verification coverage is incomplete"
          else Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows")

let goal_dive_measure_max_scroll ~goal_id (m : Model.t) =
  match
    List.find_opt
      (fun (g : Wire_work.goal) -> String.equal g.id goal_id)
      (Work_store.goals m.work)
  with
  | None -> 0
  | Some g ->
      let bp = ui_bp m in
      let br = ui_body_rect m in
      let theme = Theme.of_preset m.theme_preset in
      let main_card_rect, _ =
        split_dive_with_json_store ~bp ~model:m
          ~show_raw_json:m.infra.show_raw_json br
      in
      let inner = ui_card_inner main_card_rect in
      if Rect.is_empty inner then 0
      else
        let y = ref inner.y in
        let bot = Rect.bottom inner in
        if inner.h >= 8 then begin
          let has_sub =
            match g.last_review_note with
            | Some n when not (String.equal (String.trim n) "") -> true
            | Some _ | None -> Option.is_some g.criterion_revision
          in
          let band_h = if has_sub then 2 else 1 in
          y := !y + band_h + if inner.h >= 14 then 1 else 0
        end;
        let content = ops_pad_content ~bp inner in
        let action_h = if bot - !y >= 6 then 1 else 0 in
        let body_bot = bot - action_h in
        if !y < body_bot then begin
          let step_h =
            match g.phase with
            | Wire_work.Paused _ | Wire_work.Blocked _
              when min 2 (body_bot - !y) >= 2 ->
                2
            | Wire_work.Executing
            | Wire_work.Verifying
            | Wire_work.Awaiting_confirmation
            | Wire_work.Paused _
            | Wire_work.Blocked _
            | Wire_work.Completed
            | Wire_work.Dropped ->
                1
          in
          y := !y + step_h
        end;
        let rem_h = max 0 (body_bot - !y) in
        let md_h =
          if rem_h <= 0 then 0
          else
            min 7
              (min rem_h (if rem_h >= 2 then max 2 (rem_h / 3) else rem_h))
        in
        if md_h <= 0 || content.w <= 0 then 0
        else
          let md_src =
            Printf.sprintf "**%s:** %s\n\n**%s:** %s"
              (Say.resolve m.lang (Say.make ~ko:"성공 조건" ~en:"Measure"))
              (Chat_transcript.rewrite_masc_links_for_markdown g.measure)
              (Say.resolve m.lang (Say.make ~ko:"측정 절차" ~en:"Procedure"))
              (Chat_transcript.rewrite_masc_links_for_markdown g.procedure)
          in
          markdown_max_scroll ~theme ~width:content.w ~height:md_h md_src

let scroll_goal_dive_measure ~delta ~goal_id (m : Model.t) =
  let max_scroll = goal_dive_measure_max_scroll ~goal_id m in
  let detail_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll (m.work.detail_scroll_offset + delta)
  in
  { m with work = { m.work with detail_scroll_offset } }

let incidents_detail_max_scroll (m : Model.t) =
  match Incidents.selected_entry m.incidents with
  | None -> 0
  | Some inc ->
      let overlay_w = max 0 m.viewport.cols in
      let overlay_h = max 0 (m.viewport.rows - 2) in
      let drawer_w =
        if overlay_w >= 110 then min 94 (overlay_w * 2 / 3)
        else max 0 (overlay_w - 2)
      in
      let drawer_h = max 0 (overlay_h - 2) in
      let inner_w = if drawer_w >= 2 && drawer_h >= 2 then drawer_w - 2 else 0 in
      let inner_h = if drawer_w >= 2 && drawer_h >= 2 then drawer_h - 2 else 0 in
      let content_r =
        Rect.make ~x:0 ~y:0 ~w:inner_w ~h:(max 0 (inner_h - 1))
      in
      let pad_x = if inner_w >= 56 then 2 else 1 in
      let theme = Theme.of_preset m.theme_preset in
      if m.incidents.zoomed then
        let d_pad = Masc_tui_ui.Card.pad_inner ~pad_x content_r in
        if Rect.is_empty d_pad then 0
        else if m.incidents.show_raw_json then
          let detail_lines =
            match extract_embedded_json_store inc.detail with
            | Some (prefix, json) ->
                let pref = if String.equal prefix "" then 0 else 1 in
                pref
                + List.length
                    (Masc_tui_ui.Json_tree.flatten ~max_depth:4
                       ~redact_secrets:true json)
            | None -> 1
          in
          max 0 (6 + detail_lines - max 1 d_pad.h)
        else
          let payload_w = max 0 d_pad.w in
          let payload_h = max 0 (d_pad.h - 1) in
          if payload_w <= 0 || payload_h <= 0 then 0
          else
            let detail_h = max 0 (payload_h / 2) in
            let detail_max =
              if detail_h <= 0 then 0
              else
                match extract_embedded_json_store inc.detail with
                | Some (prefix, parsed_json) ->
                    let used =
                      if (not (String.equal prefix "")) && detail_h >= 2 then 1
                      else 0
                    in
                    let tree_h = max 1 (detail_h - used) in
                    let lines =
                      Masc_tui_ui.Json_tree.flatten ~max_depth:4
                        ~redact_secrets:true parsed_json
                    in
                    max 0 (List.length lines - tree_h)
                | None ->
                    markdown_max_scroll ~theme ~width:payload_w ~height:detail_h
                      inc.detail
            in
            let filter_opt =
              match inc.source with
              | Health.Source_keeper k -> Some k
              | Health.Source_sandbox s -> Some s
              | Health.Source_runtime _
              | Health.Source_client_http
              | Health.Source_stream ->
                  None
            in
            let filtered_logs =
              match filter_opt with
              | None -> m.infra.logs
              | Some kp ->
                  List.filter
                    (fun (e : Wire_infra.system_log_entry) ->
                      Option.equal String.equal e.keeper (Some kp)
                      || String.equal e.module_name kp)
                    m.infra.logs
            in
            let log_h = max 0 (payload_h - detail_h - 1) in
            let log_max =
              if log_h > 0 then max 0 (List.length filtered_logs - log_h)
              else 0
            in
            detail_max + log_max
      else if content_r.h < 10 then 0
      else
        let detail_r =
          match
            Masc_tui_ui.Layout.split_v ~gap:1 content_r
              [ Masc_tui_ui.Layout.Ratio 0.45; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ _; d ] -> d
          | _ -> Rect.empty
        in
        let d_pad = Masc_tui_ui.Card.pad_inner ~pad_x detail_r in
        let payload_w = max 0 d_pad.w in
        let payload_h = max 0 (d_pad.h - 1) in
        if payload_w <= 0 || payload_h <= 0 then 0
        else
          match extract_embedded_json_store inc.detail with
          | Some (prefix, json) ->
              let tree_h =
                if (not (String.equal prefix "")) && payload_h >= 2 then
                  payload_h - 1
                else payload_h
              in
              let lines =
                Masc_tui_ui.Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                  json
              in
              max 0 (List.length lines - tree_h)
          | None ->
              markdown_max_scroll ~theme ~width:payload_w ~height:payload_h
                inc.detail

let pin_memory_diff_range (m : Model.t) =
  let keeper_opt =
    match Model.active_inspector m with
    | Some _ ->
        m.knowledge.memory_diff_keeper
    | None ->
        if
          Nav.equal_workspace m.nav.workspace Nav.Keepers
          && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
        then Model.selected_keeper_name m
        else m.knowledge.memory_diff_keeper
  in
  let diff_obs =
    Knowledge_store.memory_diff_for ~keeper:keeper_opt
      ~window:m.knowledge.memory_diff_window m.knowledge
  in
  let rev_bounds =
    match Observed.to_option diff_obs with
    | None -> None
    | Some diff -> (
        match diff.range.from_rev, diff.range.to_rev with
        | Some a, Some b when b >= a && b > 0 -> Some (a, b)
        | Some _, Some _
        | Some _, None
        | None, Some _
        | None, None -> (
            match diff.body with
            | Wire_knowledge.Keeper_diff { revisions = first :: rest; _ } ->
                let last = List.fold_left (fun _ r -> r) first rest in
                Some (min first.rev last.rev, max first.rev last.rev)
            | Wire_knowledge.World_diff { revisions = first :: rest; _ } ->
                let last = List.fold_left (fun _ r -> r) first rest in
                Some (min first.rev last.rev, max first.rev last.rev)
            | Wire_knowledge.Keeper_diff { revisions = []; _ }
            | Wire_knowledge.World_diff { revisions = []; _ } ->
                None))
  in
  match rev_bounds with
  | Some (from_rev, to_rev) ->
      let knowledge =
        if
          Option.is_none (Model.active_inspector m)
          && Nav.equal_workspace m.nav.workspace Nav.Knowledge
        then
          Knowledge_store.pin_memory_diff_revs ~keeper:keeper_opt ~from_rev
            ~to_rev m.knowledge
        else
          Knowledge_store.pin_memory_diff_revs ~from_rev ~to_rev m.knowledge
      in
      let m_pinned =
        {
          m with
          nav =
            (if
               Option.is_none (Model.active_inspector m)
               && Nav.equal_workspace m.nav.workspace Nav.Keepers
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
             then { m.nav with keeper_detail_scroll_offset = 0 }
             else m.nav);
          knowledge;
        }
      in
      let next =
        if
          Option.is_none (Model.active_inspector m_pinned)
          && (Nav.equal_workspace m_pinned.nav.workspace Nav.Knowledge
             || (Nav.equal_workspace m_pinned.nav.workspace Nav.Keepers
                && Nav.equal_keeper_tab m_pinned.fleet.keeper_dive_tab
                     Nav.Keeper_memory))
          && (not m_pinned.nav.zoomed)
          && Model.can_zoom_current_view m_pinned
        then
          {
            m_pinned with
            nav =
              {
                m_pinned.nav with
                zoomed = true;
                pre_zoom_pane_index = Some m_pinned.nav.pane_index;
                pane_index = 0;
              };
          }
        else m_pinned
      in
      (next, View_fetches.fetches_for_current_view next)
  | None ->
      ( m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_memory_diff
                  {
                    keeper = keeper_opt;
                    window = m.knowledge.memory_diff_window;
                  };
            };
        ] )

let open_harness_overrule_for_context ~verdict ~now (m : Model.t) =
  if
    Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
    && m.nav.pane_index = 1
    && Model.work_pipeline_has_linked_card m
    && not (Model.work_pipeline_verifs_visible m)
  then
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (hidden_verif_toast_msg m)
        m
    , [] )
  else
  let valid_hash_of (v : Wire_work.harness_verdict_row) =
    if Wire_work.is_valid_notes_hash v.notes_hash then Some v.notes_hash
    else None
  in
  let find_hash_for_task_ids task_ids =
    if task_ids = [] then None
    else
      List.find_map
        (fun (hv : Wire_work.harness_verdict_row) ->
          if List.exists (String.equal hv.task_id) task_ids then
            valid_hash_of hv
          else None)
        (Work_store.harness_verdicts_list m.work)
  in
  let resolved_hash =
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector req_id) -> (
        match
          List.find_opt
            (fun (v : Wire_work.verification_request) ->
              String.equal v.request_id req_id)
            (Work_store.verifications_list m.work)
        with
        | Some v -> find_hash_for_task_ids [ v.task_id ]
        | None -> None)
    | Some
        ( Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
        None
    | None -> (
        match m.nav.workspace, m.work.active_tab with
        | Nav.Work, Nav.Work_harness -> (
            match Work_store.selected_harness_verdict m.work with
            | Some hv -> valid_hash_of hv
            | None -> None)
        | Nav.Work, Nav.Work_pipeline ->
            if Model.is_work_goal_zoomed m then (
              match Work_store.selected_goal m.work with
              | None -> None
              | Some g -> (
                  let goal_id = g.id in
                  let preferred_ids =
                    if m.nav.pane_index = 1 then
                      match
                        Work_store.selected_goal_dive_verification ~goal_id
                          m.work
                      with
                      | Some v -> [ v.task_id ]
                      | None -> []
                    else
                      match
                        Work_store.selected_goal_dive_task ~goal_id m.work
                      with
                      | Some tk -> [ tk.id ]
                      | None -> []
                  in
                  match find_hash_for_task_ids preferred_ids with
                  | Some _ as hit -> hit
                  | None ->
                      let tids =
                        Work_store.goal_linked_tasks ~goal_id m.work
                        |> List.map (fun (tk : Wire_work.task) -> tk.id)
                      in
                      find_hash_for_task_ids tids))
            else if m.nav.pane_index = 1 && Model.work_pipeline_verifs_visible m
            then
              match Work_store.selected_verification m.work with
              | Some v -> find_hash_for_task_ids [ v.task_id ]
              | None -> None
            else (
              match Work_store.selected_goal m.work with
              | Some g ->
                  let tids =
                    Work_store.goal_linked_tasks ~goal_id:g.id m.work
                    |> List.map (fun (tk : Wire_work.task) -> tk.id)
                  in
                  find_hash_for_task_ids tids
              | None -> None)
        | Nav.Work, Nav.Work_tasks -> (
            match Work_store.selected_task m.work with
            | Some tk -> find_hash_for_task_ids [ tk.id ]
            | None -> None)
        | ( Nav.Work
          , ( Nav.Work_schedules
            | Nav.Work_inbox
            | Nav.Work_candle_scorecard ) )
        | ( ( Nav.Pulse
            | Nav.Knowledge
            | Nav.Keepers
            | Nav.Runtime
            | Nav.Infra )
          , _ ) ->
            None)
  in
  match resolved_hash with
  | Some seed_hash ->
      let modal0 = Model.inline_modal_for (Nav.Harness_overrule seed_hash) in
      let fields =
        List.map
          (fun (f : Model.modal_form_field) ->
            if String.equal f.key "verdict" then { f with value = verdict }
            else f)
          modal0.fields
      in
      let modal = { modal0 with fields } in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.Inline_action (Nav.Harness_overrule seed_hash));
          return_overlay = None;
          filter_focused = false;
          sidebar_focused = false;
          sidebar_open = close_drawer_if_floating m;
          modal_edit_cursor = String.length (Model.modal_active_field_value modal);
        }
      in
      let drafts =
        m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m
      in
      let config = Config_store.cancel_edit_field m.config in
      let ask_modal =
        if Model.has_preserved_ask_return nav then m.ask_modal else None
      in
      ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])
  | None ->
      let msg =
        match m.work.harness_health with
        | Observed.Value _ ->
            Say.make
              ~ko:
                "이 항목에 연결된 유효한 64-hex 하네스 판정(notes_hash)이 없습니다"
              ~en:
                "No valid 64-hex harness verdict (notes_hash) is linked to this item"
        | Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            Say.make
              ~ko:
                "하네스 판정 데이터가 없어 재정의할 수 없습니다 (Work > 하네스 탭 확인)"
              ~en:
                "No harness verdict loaded to overrule (open Work > Harness first)"
      in
      (Model.with_toast ~now ~level:Model.Toast_warning msg m, [])

let open_schedule_form_populated (m : Model.t) =
  let modal0 = Model.inline_modal_for Nav.Schedule_form in
  let keeper_default = Option.value (resolve_target_keeper m) ~default:"" in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "keeper" then { f with value = keeper_default }
        else f)
      modal0.fields
  in
  let active_field =
    if String.equal (String.trim keeper_default) "" then 0 else 2
  in
  let modal = { modal0 with fields; active_field } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action Nav.Schedule_form);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = close_drawer_if_floating m;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let approve_verification_request ~now (m : Model.t)
    (v : Wire_work.verification_request) =
  match Rbac.decide m.auth_session Rbac.Single_user_token_admin_only with
  | Rbac.Denied reason ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Rbac.deny_reason_say reason) m
      , [] )
  | Rbac.Allowed -> (
      match check_verification_verdict_precondition m v with
      | Error msg -> (Model.with_toast ~now ~level:Model.Toast_info msg m, [])
      | Ok () ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("검증 승인 전송: " ^ v.task_title)
                 ~en:("Approving verification: " ^ v.task_title))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_verification_verdict
                      {
                        task_id = v.task_id;
                        verification_id = v.request_id;
                        verdict = Wire_work.Verdict_approve;
                        notes = None;
                      };
                };
            ] ))

let reject_verification_request ~now (m : Model.t)
    (v : Wire_work.verification_request) =
  match Rbac.decide m.auth_session Rbac.Single_user_token_admin_only with
  | Rbac.Denied reason ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Rbac.deny_reason_say reason) m
      , [] )
  | Rbac.Allowed -> (
      match check_verification_verdict_precondition m v with
      | Error msg -> (Model.with_toast ~now ~level:Model.Toast_info msg m, [])
      | Ok () -> open_inline_modal m (Nav.Verification_reject v.request_id))

let request_goal_complete_guarded ~now (m : Model.t) (g : Wire_work.goal) =
  match Rbac.decide m.auth_session Rbac.Single_user_write with
  | Rbac.Denied reason ->
      (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
  | Rbac.Allowed ->
  match g.phase with
  | Wire_work.Executing -> (
      match expected_workspace_of m with
      | Some expected_workspace ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("목표 완료 검증 요청: " ^ g.title)
                 ~en:("Requesting goal completion verification: " ^ g.title))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_goal_transition
                      {
                        goal_id = g.id;
                        action = Wire_work.Request_complete;
                        note = None;
                        expected_workspace;
                      };
                };
            ] )
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"목표 상태를 바꾸려면 서버 워크스페이스 정보가 필요합니다"
                 ~en:"Goal transitions need the server workspace identity")
              m
          , [] ))
  | Wire_work.Verifying ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"목표가 이미 검증 진행 중입니다"
             ~en:"Goal is already verifying")
          m
      , [] )
  | Wire_work.Awaiting_confirmation ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"검증 완료 — [a] 키로 최종 완료 확정하세요"
             ~en:"Verification passed — press [a] to confirm completion")
          m
      , [] )
  | Wire_work.Paused _ ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"일시정지된 목표입니다 — 먼저 [a]로 재개하세요"
             ~en:"Goal is paused — press [a] to resume first")
          m
      , [] )
  | Wire_work.Blocked _ ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"차단된 목표입니다 — 먼저 [a]로 차단 해제하세요"
             ~en:"Goal is blocked — press [a] to unblock first")
          m
      , [] )
  | Wire_work.Completed ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"이미 완료된 목표입니다 ([a] 다시 열기)"
             ~en:"Goal is already completed ([a] to reopen)")
          m
      , [] )
  | Wire_work.Dropped ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"이미 중단된 목표입니다 ([a] 다시 열기)"
             ~en:"Goal is already dropped ([a] to reopen)")
          m
      , [] )

let apply_move (m : Model.t) dir =
  let allow_in_filter =
    match dir with
    | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down -> true
    | Keymap.Left | Keymap.Right | Keymap.Home | Keymap.End -> false
  in
  let is_page_scroll =
    match dir with
    | Keymap.Page_up | Keymap.Page_down -> true
    | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
    | Keymap.Home | Keymap.End ->
        false
  in
  if m.nav.filter_focused && not allow_in_filter then (m, [])
  else if Option.is_none m.nav.overlay && Drafts.is_focused m.drafts then
    if not is_page_scroll then
      let drafts =
        match dir with
        | Keymap.Left -> Drafts.move_cursor `Left m.drafts
        | Keymap.Right -> Drafts.move_cursor `Right m.drafts
        | Keymap.Home -> Drafts.move_cursor `Home m.drafts
        | Keymap.End -> Drafts.move_cursor `End m.drafts
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down ->
            m.drafts
      in
      ({ m with drafts }, [])
    else
      let chat_delta = -(move_delta dir) in
      match Model.active_inspector m with
      | None
        when Nav.equal_workspace m.nav.workspace Nav.Keepers
             && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
             && (Model.focusable_pane_count m >= 2
                || (Model.is_zoomed_active m)) -> (
          let embedded = not (Model.is_zoomed_active m) in
          match Model.selected_keeper_name m with
          | Some name ->
              let max_scroll =
                Chat_transcript.max_scroll_for_model_in ~embedded ~model:m
                  ~keeper:name
              in
              ( {
                  m with
                  fleet =
                    Fleet_store.move_chat_scroll ~max_scroll ~delta:chat_delta
                      m.fleet;
                }
              , [] )
          | None -> (m, []))
      | Some _
      | None ->
          (m, [])
  else
    let viewport_rows = estimated_viewport_rows m in
    match m.nav.overlay with
    | Some Nav.Palette ->
        let delta = move_delta dir in
        let len = palette_len m in
        let selected = clamp_index len (m.palette.selected + delta) in
        let list_h =
          let modal_h = min (max 0 (m.viewport.rows - 4)) 22 in
          let inner_h = max 0 (modal_h - 2) in
          max 1 (inner_h - 3)
        in
        let palette_scroll_offset, _ =
          Masc_tui_ui.Table.compute_viewport ~total_rows:(max 1 len)
            ~viewport_rows:list_h ~scroll:m.nav.palette_scroll_offset
            ~selected:(Some selected)
        in
        ( {
            m with
            palette = { m.palette with selected };
            nav = { m.nav with palette_scroll_offset };
          }
        , [] )
    | Some (Nav.Settings _) ->
        let two_pane = Config_store.is_two_pane_width ~cols:m.viewport.cols in
        let cfg0 =
          if not two_pane then
            Config_store.set_pane Config_store.Pane_inspector m.config
          else m.config
        in
        let config =
          match dir with
          | Keymap.Left ->
              if
                two_pane
                && Config_store.equal_settings_pane cfg0.settings_pane
                     Config_store.Pane_tree
              then Config_store.collapse_or_leave cfg0
              else cfg0
          | Keymap.Right ->
              if
                two_pane
                && Config_store.equal_settings_pane cfg0.settings_pane
                     Config_store.Pane_tree
              then Config_store.expand_or_enter cfg0
              else cfg0
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
          | Keymap.Home | Keymap.End ->
              let delta = move_delta dir in
              Config_store.move_selection ~viewport_rows ~delta cfg0
        in
        let nav = { m.nav with overlay = Some (Nav.Settings config.active_tab) } in
        ({ m with nav; config }, [])
    | Some Nav.Incidents ->
        if m.incidents.zoomed then
          let max_scroll = incidents_detail_max_scroll m in
          ( {
              m with
              incidents =
                Incidents.move_detail_scroll ~max_scroll
                  ~delta:(scroll_delta dir) m.incidents;
            }
          , [] )
        else
          let delta = move_delta dir in
          ( {
              m with
              incidents =
                Incidents.move_selection ~viewport_rows ~delta m.incidents;
            }
          , [] )
    | Some (Nav.Inline_action _) -> (
        match m.inline_modal with
        | None -> (m, [])
        | Some modal ->
            let editable =
              (not modal.submitting)
              &&
              match modal.kind, m.drafts.btw with
              | Nav.Btw_query, Drafts.Btw_idle -> true
              | ( Nav.Btw_query
                , ( Drafts.Btw_sending _
                  | Drafts.Btw_streaming _
                  | Drafts.Btw_answered _
                  | Drafts.Btw_failed _ ) ) ->
                  false
              | ( ( Nav.Gate_reject _
                  | Nav.Verification_reject _
                  | Nav.Harness_overrule _
                  | Nav.Task_cancel _
                  | Nav.Goal_drop _
                  | Nav.Schedule_form
                  | Nav.Connector_form
                  | Nav.Repo_add_form
                  | Nav.Board_new_post
                  | Nav.Board_goal_proposal
                  | Nav.Goal_confirmation_proof
                  | Nav.Memory_act_form
                  | Nav.Wiki_edit_form
                  | Nav.Fusion_launch_form
                  | Nav.Runtime_assign_form
                  | Nav.Setup_account_key_form
                  | Nav.Setup_login_start_form
                  | Nav.Ma_provider_login_form
                  | Nav.Ma_provider_key_add_form
                  | Nav.Ma_provider_key_replace_form _
                  | Nav.Ma_provider_key_remove_confirm _
                  | Nav.Ma_provider_verify_form _
                  | Nav.Ma_keeper_create_form
                  | Nav.Ma_keeper_assign_form _
                  | Nav.Ma_keeper_turn_form _
                  | Nav.Board_comment _
                  | Nav.Github_token_form _
                  | Nav.Code_finder_form
                  | Nav.Code_search_form
                  | Nav.Keeper_control_confirm _
                  | Nav.Keeper_clear_form _
                  | Nav.Keeper_operator_note_form _
                  | Nav.Discord_reply_form _
                  | Nav.Tool_execute_form _
                  | Nav.Skill_create_form
                  | Nav.Skill_edit_form _
                  | Nav.Skill_delete_confirm _
                  | Nav.Prompt_override_form _
                  | Nav.Preset_create_form
                  | Nav.Runtime_param_set_form _
                  | Nav.Default_route_edit
                  | Nav.Lane_rename_form _
                  | Nav.Addon_decl_form _
                  | Nav.Addon_act_form _
                  | Nav.Browser_interact_form _
                  | Nav.Runtime_lane_create
                  | Nav.Runtime_lane_edit _
                  | Nav.Runtime_lane_delete _
                  | Nav.Task_create_form
                  | Nav.Task_transition_form _
                  | Nav.Task_link_goal _
                  | Nav.Goal_upsert_form _
                  | Nav.Board_delete_post _
                  | Nav.Keeper_lifecycle_form _
                  | Nav.Keeper_purge_confirm _
                  | Nav.Addon_attach_form
                  | Nav.Addon_detach_confirm _
                  | Nav.Addon_invoke_action _
                  | Nav.Setup_login_input_form _ )
                , _ ) ->
                  true
            in
            if not editable then
              match modal.kind with
              | Nav.Btw_query ->
                  let delta = scroll_delta dir in
                  let max_scroll = btw_max_scroll m in
                  let btw_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.btw_scroll_offset + delta)
                  in
                  ({ m with nav = { m.nav with btw_scroll_offset } }, [])
              | Nav.Gate_reject _
              | Nav.Verification_reject _
              | Nav.Harness_overrule _
              | Nav.Task_cancel _
              | Nav.Goal_drop _
              | Nav.Schedule_form
              | Nav.Connector_form
              | Nav.Repo_add_form
              | Nav.Board_new_post
              | Nav.Board_goal_proposal
              | Nav.Goal_confirmation_proof
              | Nav.Memory_act_form
              | Nav.Wiki_edit_form
              | Nav.Fusion_launch_form
              | Nav.Runtime_assign_form
              | Nav.Setup_account_key_form
              | Nav.Setup_login_start_form
              | Nav.Ma_provider_login_form
              | Nav.Ma_provider_key_add_form
              | Nav.Ma_provider_key_replace_form _
              | Nav.Ma_provider_key_remove_confirm _
              | Nav.Ma_provider_verify_form _
              | Nav.Ma_keeper_create_form
              | Nav.Ma_keeper_assign_form _
              | Nav.Ma_keeper_turn_form _
              | Nav.Board_comment _
              | Nav.Github_token_form _
              | Nav.Code_finder_form
              | Nav.Code_search_form
              | Nav.Keeper_control_confirm _
              | Nav.Keeper_clear_form _
              | Nav.Keeper_operator_note_form _
              | Nav.Discord_reply_form _
              | Nav.Tool_execute_form _
              | Nav.Skill_create_form
              | Nav.Skill_edit_form _
              | Nav.Skill_delete_confirm _
              | Nav.Prompt_override_form _
              | Nav.Preset_create_form
              | Nav.Runtime_param_set_form _
              | Nav.Default_route_edit
              | Nav.Lane_rename_form _
              | Nav.Addon_decl_form _
              | Nav.Addon_act_form _
              | Nav.Browser_interact_form _
              | Nav.Runtime_lane_create
              | Nav.Runtime_lane_edit _
              | Nav.Runtime_lane_delete _
              | Nav.Task_create_form
              | Nav.Task_transition_form _
              | Nav.Task_link_goal _
              | Nav.Goal_upsert_form _
              | Nav.Board_delete_post _
              | Nav.Keeper_lifecycle_form _
              | Nav.Keeper_purge_confirm _
              | Nav.Addon_attach_form
              | Nav.Addon_detach_confirm _
              | Nav.Addon_invoke_action _
              | Nav.Setup_login_input_form _ ->
                  (m, [])
            else
              let next_modal =
                match dir with
                | Keymap.Up -> Model.modal_cycle_field ~delta:(-1) modal
                | Keymap.Down -> Model.modal_cycle_field ~delta:1 modal
                | Keymap.Left
                | Keymap.Right
                | Keymap.Home
                | Keymap.End
                | Keymap.Page_up
                | Keymap.Page_down ->
                    modal
              in
              let modal_edit_cursor =
                match dir with
                | Keymap.Up | Keymap.Down ->
                    String.length (Model.modal_active_field_value next_modal)
                | Keymap.Left
                | Keymap.Right
                | Keymap.Home
                | Keymap.End
                | Keymap.Page_up
                | Keymap.Page_down ->
                    m.nav.modal_edit_cursor
              in
              ( {
                  m with
                  inline_modal = Some next_modal;
                  nav = { m.nav with modal_edit_cursor };
                }
              , [] ))
    | Some Nav.Ask_answer -> (
        match m.ask_modal with
        | None -> (m, [])
        | Some modal ->
            let next_modal =
              if modal.editing_free_text then
                match dir with
                | Keymap.Left -> Model.ask_modal_move_free_text_cursor `Left modal
                | Keymap.Right ->
                    Model.ask_modal_move_free_text_cursor `Right modal
                | Keymap.Home -> Model.ask_modal_move_free_text_cursor `Home modal
                | Keymap.End -> Model.ask_modal_move_free_text_cursor `End modal
                | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down ->
                    modal
              else
                match dir with
                | Keymap.Up -> Model.ask_modal_move_cursor ~delta:(-1) modal
                | Keymap.Down -> Model.ask_modal_move_cursor ~delta:1 modal
                | Keymap.Page_up -> Model.ask_modal_move_cursor ~delta:(-5) modal
                | Keymap.Page_down -> Model.ask_modal_move_cursor ~delta:5 modal
                | Keymap.Home -> Model.ask_modal_set_cursor 0 modal
                | Keymap.End -> Model.ask_modal_set_cursor 100000 modal
                | Keymap.Left | Keymap.Right -> modal
            in
            ({ m with ask_modal = Some next_modal }, []))
    | Some (Nav.Queue_context tab) -> (
        match dir with
        | Keymap.Left | Keymap.Right -> (m, [])
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
        | Keymap.Home | Keymap.End ->
            let delta = scroll_delta dir in
            let max_scroll = queue_context_max_scroll m tab in
            let queue_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (m.nav.queue_scroll_offset + delta)
            in
            ({ m with nav = { m.nav with queue_scroll_offset } }, []))
    | Some Nav.Account ->
        let delta = move_delta dir in
        ({ m with account = Account_store.move_selection ~delta m.account }, [])
    | Some Nav.Help ->
        let delta = scroll_delta dir in
        let max_scroll = help_max_scroll m in
        let help_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (m.nav.help_scroll_offset + delta)
        in
        ({ m with nav = { m.nav with help_scroll_offset } }, [])
    | Some (Nav.System_gate Nav.Media_viewer) -> (
        match dir with
        | Keymap.Left | Keymap.Right -> (m, [])
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
        | Keymap.Home | Keymap.End ->
            let delta = scroll_delta dir in
            let max_scroll =
              let w = min (max 0 (m.viewport.cols - 4)) 78 in
              let h = min (max 0 (m.viewport.rows - 2)) 15 in
              if w < 2 || h < 2 then 0
              else
                let inner_w = max 0 (w - 2) in
                let inner_h = max 0 (h - 2) in
                let pad_x = if inner_w >= 48 then 2 else 1 in
                let content_w = max 1 (inner_w - (2 * pad_x)) in
                let content_h = inner_h in
                let body_h = max 0 (content_h - 3) in
                if body_h <= 0 then 0
                else
                  let total_lines =
                    match Model.focused_artifact m with
                    | None -> 0
                    | Some art -> (
                        let detail_opt =
                          Knowledge_store.artifact_detail_for_entry art
                            m.knowledge
                        in
                        let raw_body =
                          match detail_opt with
                          | Some d -> d.content
                          | None -> ""
                        in
                        if String.equal (String.trim raw_body) "" then 0
                        else
                          let theme = Theme.of_preset m.theme_preset in
                          match
                            ( m.knowledge.artifact_view_mode
                            , Wire_knowledge.artifact_format_of_entry art )
                          with
                          | `Document, `Html ->
                              List.length
                                (Masc_tui_ui.Html_doc.render_lines ~theme
                                   ~width:content_w ~lang:m.lang raw_body)
                          | `Document, `Markdown ->
                              let is_json = Knowledge_store.is_json_artifact art in
                              if is_json then
                                let pretty =
                                  match Yojson.Safe.from_string raw_body with
                                  | j -> Yojson.Safe.pretty_to_string j
                                  | exception Yojson.Json_error _ -> raw_body
                                in
                                List.length (String.split_on_char '\n' pretty)
                              else
                                List.length
                                  (Masc_tui_ui.Markdown.render_lines ~theme
                                     ~width:content_w raw_body)
                          | `Raw_source, (`Html | `Markdown) ->
                              List.length (String.split_on_char '\n' raw_body))
                  in
                  max 0 (total_lines - body_h)
            in
            let detail_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (m.knowledge.detail_scroll_offset + delta)
            in
            ( { m with knowledge = { m.knowledge with detail_scroll_offset } }
            , [] ))
    | Some
        (Nav.System_gate
          (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport)) ->
        (m, [])
    | None ->
        if Model.sidebar_has_focus m then
          match dir with
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
          | Keymap.Home | Keymap.End ->
              move_sidebar m dir
          | Keymap.Right -> (
              match Nav.menu_item_of_index m.nav.sidebar_cursor with
              | Some it
                when (not (Nav.is_overlay_menu_target it.target))
                     && not
                          (Nav.equal_menu_target it.target
                             (Model.active_menu_target m)) ->
                  activate_sidebar_cursor m
              | Some it ->
                  let base = exit_sidebar_focus m in
                  let target_pane =
                    match it.target with
                    | Nav.Menu_keeper_tab _
                      when Option.is_none (Model.active_inspector base)
                           && (not base.nav.zoomed)
                           && Model.focusable_pane_count base >= 2 ->
                        if base.nav.pane_index >= 1 then base.nav.pane_index
                        else 0
                    | Nav.Menu_keeper_tab _
                    | Nav.Menu_pulse
                    | Nav.Menu_work _
                    | Nav.Menu_knowledge _
                    | Nav.Menu_keepers
                    | Nav.Menu_runtime _
                    | Nav.Menu_infra _
                    | Nav.Menu_account
                    | Nav.Menu_settings
                    | Nav.Menu_incidents
                    | Nav.Menu_queue_context
                    | Nav.Menu_help ->
                        0
                  in
                  ( clamp_for_pane
                      { base with nav = { base.nav with pane_index = target_pane } }
                  , [] )
              | None ->
                  let base = exit_sidebar_focus m in
                  ( clamp_for_pane
                      { base with nav = { base.nav with pane_index = 0 } }
                  , [] ))
          | Keymap.Left -> (m, [])
        else (
        let step_spatial_pane next_pane =
          let next =
            clamp_for_pane
              { m with nav = { m.nav with pane_index = next_pane } }
            |> sync_config_for_keeper_view
          in
          let cmds =
            if
              not
                (Config_store.equal_config_target m.config.target
                   next.config.target)
            then View_fetches.fetches_for_current_view next
            else []
          in
          (next, cmds)
        in
        match dir with
        | Keymap.Left ->
            if m.nav.pane_index > 0 then
              step_spatial_pane (m.nav.pane_index - 1)
            else if Model.sidebar_visible m then (enter_sidebar_focus m, [])
            else (m, [])
        | Keymap.Right ->
            let n = Model.focusable_pane_count m in
            if m.nav.pane_index + 1 < n then
              step_spatial_pane (m.nav.pane_index + 1)
            else (m, [])
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
        | Keymap.Home | Keymap.End -> (
            let move_keeper_context ~embedded ~name =
              let ks =
                Keeper_context_store.get_keeper ~keeper:name m.keeper_context
              in
              let cw, raw_ch =
                Chat_transcript.keeper_content_rect_size ~embedded ~model:m
              in
              let trace_hdr_h =
                if raw_ch >= 6 then 2 else if raw_ch >= 2 then 1 else 0
              in
              let ch = max 1 (raw_ch - trace_hdr_h) in
              let hdr_h = 2 + if ch >= 6 then 1 else 0 in
              let body_h = max 1 (ch - hdr_h) in
              let pad_x = Model.card_pad_x m ~width:cw in
              let inner_w = max 1 (cw - (2 * pad_x)) in
              let theme = Theme.of_preset m.theme_preset in
              let keeper_context =
                match ks.subtab with
                | Keeper_context_store.Ctx_exact_input ->
                    let scroll_part =
                      (if embedded then m.nav.pane_index = 2
                       else m.nav.pane_index = 1)
                      ||
                      match dir with
                      | Keymap.Page_up | Keymap.Page_down -> true
                      | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                      | Keymap.Home | Keymap.End ->
                          false
                    in
                    if scroll_part then
                      let max_scroll =
                        match
                          Keeper_context_store.part_content_for_selected ks
                        with
                        | None -> 0
                        | Some pc ->
                            let cache_rows =
                              match
                                Keeper_context_store.cache_outcome_for_selected_turn
                                  ks
                              with
                              | Some _ when body_h > 2 -> 4
                              | Some _ | None -> 0
                            in
                            let parts_h = max 1 (body_h - cache_rows) in
                            let parts_r =
                              Rect.make ~x:0 ~y:0 ~w:inner_w ~h:parts_h
                            in
                            let right_r =
                              if parts_r.w >= 72 then
                                match
                                  Masc_tui_ui.Layout.split_h ~gap:2 parts_r
                                    [
                                      Masc_tui_ui.Layout.Ratio 0.44;
                                      Masc_tui_ui.Layout.Flex 1;
                                    ]
                                with
                                | [ _; r ] -> r
                                | _ -> parts_r
                              else
                                match
                                  Masc_tui_ui.Layout.split_v ~gap:1 parts_r
                                    [
                                      Masc_tui_ui.Layout.Ratio 0.48;
                                      Masc_tui_ui.Layout.Flex 1;
                                    ]
                                with
                                | [ _; b ] -> b
                                | _ -> parts_r
                            in
                            let text_h = max 1 (right_r.h - 1) in
                            markdown_max_scroll ~theme ~width:(max 1 right_r.w)
                              ~height:text_h pc.text
                      in
                      Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                        ~delta:(scroll_delta dir) m.keeper_context
                    else
                      Keeper_context_store.move_part_selection ~keeper:name
                        ~delta:(move_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_prompt_blocks ->
                    let scroll_text =
                      (if embedded then m.nav.pane_index = 2
                       else m.nav.pane_index = 1)
                      ||
                      match dir with
                      | Keymap.Page_up | Keymap.Page_down -> true
                      | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                      | Keymap.Home | Keymap.End ->
                          false
                    in
                    if scroll_text then
                      let layout =
                        Keeper_context_store.prompt_blocks_layout
                          (Rect.make ~x:0 ~y:0 ~w:inner_w ~h:body_h)
                      in
                      let pane = layout.Keeper_context_store.pb_text in
                      let body_pane_h = max 1 (pane.h - 1) in
                      let max_scroll =
                        match ks.prompt_blocks_mode with
                        | Keeper_context_store.Prompt_mode_block_text -> (
                            match
                              ( Keeper_context_store.selected_turn_entry ks,
                                Keeper_context_store.selected_prompt_block ks,
                                Keeper_context_store.prompt_capture_for_selected_turn
                                  ks )
                            with
                            | Some entry, Some block, Some capture -> (
                                let block_text =
                                  Keeper_context_store.block_text_in_capture
                                    capture entry.record block
                                in
                                match block_text with
                                | Keeper_context_store.Block_text text
                                | Keeper_context_store.Block_text_rewritten text
                                  ->
                                    let text_r =
                                      Keeper_context_store.prompt_block_text_rect
                                        pane block_text
                                    in
                                    markdown_max_scroll ~theme
                                      ~width:(max 1 text_r.w)
                                      ~height:(max 1 text_r.h) text
                                | Keeper_context_store.Block_text_differs
                                | Keeper_context_store.Block_text_not_captured
                                  ->
                                    0)
                            | Some _, Some _, None
                            | Some _, None, _
                            | None, _, _ ->
                                0)
                        | Keeper_context_store.Prompt_mode_block_diff -> (
                            match
                              Keeper_context_store.prompt_diff_for_selected_turn
                                ks
                            with
                            | None -> 0
                            | Some diff ->
                                let selected_block =
                                  Option.map
                                    (fun (b : Turn_record.prompt_block) ->
                                      b.block)
                                    (Keeper_context_store.selected_prompt_block
                                       ks)
                                in
                                let rows =
                                  Chat_transcript.prompt_diff_rows ~width:pane.w
                                    ~lang:m.lang ~selected_block diff
                                in
                                max 0 (List.length rows - body_pane_h))
                        | Keeper_context_store.Prompt_mode_system_prompt -> (
                            match
                              Keeper_context_store.prompt_capture_for_selected_turn
                                ks
                            with
                            | Some { pc_system_prompt = Some text; _ } ->
                                markdown_max_scroll ~theme
                                  ~width:(max 1 pane.w) ~height:body_pane_h text
                            | Some { pc_system_prompt = None; _ } | None -> 0)
                        | Keeper_context_store.Prompt_mode_assembled -> (
                            match
                              Keeper_context_store.prompt_capture_for_selected_turn
                                ks
                            with
                            | Some { pc_assembled = Some text; _ } ->
                                markdown_max_scroll ~theme
                                  ~width:(max 1 pane.w) ~height:body_pane_h text
                            | Some { pc_assembled = None; _ } | None -> 0)
                      in
                      Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                        ~delta:(scroll_delta dir) m.keeper_context
                    else
                      Keeper_context_store.move_block_selection ~keeper:name
                        ~delta:(move_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_composition ->
                    let max_scroll =
                      match Keeper_context_store.selected_turn_entry ks with
                      | None -> 0
                      | Some entry ->
                          let r = entry.record in
                          let used = ref 0 in
                          if body_h > 1 then
                            used := !used + if body_h >= 14 then 2 else 1;
                          if !used < body_h then incr used;
                          (match Observed.to_option ks.turn_records with
                          | Some page
                            when List.length page.entries >= 2 && !used < body_h
                            ->
                              incr used
                          | Some _ | None -> ());
                          if Option.is_some r.model_input_window && !used < body_h
                          then incr used;
                          let has_comp =
                            match r.input_components with
                            | Some cs ->
                                List.exists
                                  (fun (c : Turn_record.input_component) ->
                                    c.bytes > 0)
                                  cs
                            | None ->
                                List.exists
                                  (fun (b : Turn_record.prompt_block) ->
                                    b.bytes > 0)
                                  r.blocks
                          in
                          if has_comp && !used + 1 < body_h then
                            used := !used + 2;
                          (match entry.diff_vs_prev with
                          | Some d
                            when (d.added <> [] || d.removed <> []
                                 || d.changed <> [])
                                 && !used < body_h ->
                              incr used
                          | Some _ | None -> ());
                          if !used + 1 < body_h then incr used;
                          let avail = max 1 (body_h - !used) in
                          let forecast_rows =
                            match ks.next_request with
                            | Observed.Value { data = fc; _ } ->
                                1
                                + List.fold_left
                                    (fun acc
                                         (c :
                                           Wire_keeper_context.forecast_candidate) ->
                                      let extra =
                                        match c.assembly with
                                        | Some (_ :: _) -> 1
                                        | Some [] | None -> 0
                                      in
                                      acc + 1 + extra)
                                    0 fc.candidates
                            | Observed.Loading _
                            | Observed.Absent
                            | Observed.Unreported
                            | Observed.Failed _ ->
                                1
                          in
                          max 0 (forecast_rows - avail)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_flow ->
                    let max_scroll =
                      max 0
                        (Keeper_context_store.flow_estimated_rows ks
                        - max 1 body_h)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_input_map ->
                    let max_scroll =
                      match Keeper_context_store.selected_turn_entry ks with
                      | None -> 0
                      | Some entry ->
                          let r = entry.record in
                          let n_rows =
                            match r.input_components with
                            | Some cs when cs <> [] -> List.length cs
                            | Some _ | None -> List.length r.blocks
                          in
                          let vis = max 1 (body_h - 2) in
                          max 0 (n_rows - vis)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_response ->
                    let max_scroll =
                      match Keeper_context_store.selected_turn_entry ks with
                      | None -> 0
                      | Some entry ->
                          let r = entry.record in
                          let wrap_w = max 12 (inner_w - 4) in
                          let tr_rows =
                            match
                              Keeper_context_store.transcript_for_selected_turn
                                ks
                            with
                            | Some tr when tr.found ->
                                let sum_lines xs =
                                  if xs = [] then 0
                                  else
                                    1
                                    + List.fold_left
                                        (fun acc
                                             (l :
                                               Wire_keeper_context.transcript_line) ->
                                          acc
                                          + List.length
                                              (Chat_transcript.wrap_plain_lines
                                                 ~width:wrap_w l.content))
                                        0 xs
                                in
                                sum_lines tr.user + sum_lines tr.assistant
                            | Some _ -> 1
                            | None -> (
                                match ks.turn_transcript with
                                | Observed.Loading _ | Observed.Failed _ -> 1
                                | Observed.Value _
                                | Observed.Absent
                                | Observed.Unreported ->
                                    0)
                          in
                          let ev_rows =
                            if r.execution_ids = [] then 0
                            else if ks.call_evidence_auth_denied then 2
                            else
                              let ev_tbl :
                                  ( string
                                  , Wire_keeper_context.tool_call_entry )
                                  Hashtbl.t =
                                Hashtbl.create 16
                              in
                              (match
                                 Keeper_context_store.call_evidence_for_selected_turn
                                   ks
                               with
                              | Some calls ->
                                  List.iter
                                    (fun (c :
                                           Wire_keeper_context.tool_call_entry) ->
                                      match c.execution_id with
                                      | Some eid -> Hashtbl.replace ev_tbl eid c
                                      | None -> ())
                                    calls
                              | None -> ());
                              1
                              + List.fold_left
                                  (fun acc eid_val ->
                                    let eid = Ids.Execution_id.to_string eid_val in
                                    match Hashtbl.find_opt ev_tbl eid with
                                    | Some c
                                      when not
                                             (String.equal (String.trim c.output)
                                                "") ->
                                        acc + 2
                                    | Some _ | None -> acc + 1)
                                  0 r.execution_ids
                          in
                          let total = 1 + tr_rows + ev_rows in
                          max 0 (total - body_h)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
              in
              ({ m with keeper_context }, [])
            in
            let move_keeper_tool_calls ~embedded ~name =
              let ks =
                Keeper_context_store.get_keeper ~keeper:name m.keeper_context
              in
              let cw, raw_ch =
                Chat_transcript.keeper_content_rect_size ~embedded ~model:m
              in
              let trace_hdr_h =
                if raw_ch >= 6 then 2 else if raw_ch >= 2 then 1 else 0
              in
              let ch = max 1 (raw_ch - trace_hdr_h) in
              let hdr_h = 1 + if ch >= 6 then 1 else 0 in
              let body_r = Rect.make ~x:0 ~y:0 ~w:cw ~h:(max 1 (ch - hdr_h)) in
              let left_r, right_r =
                if body_r.w >= 76 then
                  match
                    Masc_tui_ui.Layout.split_h ~gap:2 body_r
                      [
                        Masc_tui_ui.Layout.Ratio 0.50;
                        Masc_tui_ui.Layout.Flex 1;
                      ]
                  with
                  | [ l; r ] -> (l, r)
                  | _ -> (body_r, Rect.empty)
                else
                  match
                    Masc_tui_ui.Layout.split_v ~gap:1 body_r
                      [
                        Masc_tui_ui.Layout.Ratio 0.46;
                        Masc_tui_ui.Layout.Flex 1;
                      ]
                  with
                  | [ t; b ] -> (t, b)
                  | _ -> (body_r, Rect.empty)
              in
              let scroll_detail =
                (if embedded then m.nav.pane_index = 2 else m.nav.pane_index = 1)
                ||
                match dir with
                | Keymap.Page_up | Keymap.Page_down -> true
                | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                | Keymap.Home | Keymap.End ->
                    false
              in
              let keeper_context =
                if scroll_detail then
                  let max_scroll =
                    match Keeper_context_store.selected_tool_call ks with
                    | None -> 0
                    | Some call ->
                        let lines =
                          Chat_transcript.flattened_tool_call_lines ks call
                        in
                        let header_rows =
                          if
                            Option.is_some call.execution_id
                            || Option.is_some call.original_bytes
                          then 3
                          else 2
                        in
                        let tree_h = max 1 (right_r.h - header_rows) in
                        max 0 (List.length lines - tree_h)
                  in
                  Keeper_context_store.move_call_detail_scroll ~keeper:name
                    ~max_scroll ~delta:(scroll_delta dir) m.keeper_context
                else
                  let list_vis = max 1 (left_r.h - 2) in
                  Keeper_context_store.move_call_selection ~keeper:name
                    ~viewport_rows:list_vis ~delta:(move_delta dir)
                    m.keeper_context
              in
              ({ m with keeper_context }, [])
            in
            match Model.active_inspector m with
            | Some (Nav.Verification_inspector _ as active) ->
                let sd = scroll_delta dir in
                if
                  Option.equal Int.equal (Model.dive_work_json_pane_index m)
                    (Some m.nav.pane_index)
                then
                  let max_scroll = dive_max_scroll m active in
                  let json_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.json_scroll_offset + sd)
                  in
                  ({ m with nav = { m.nav with json_scroll_offset } }, [])
                else
                  let max_scroll = dive_max_scroll m active in
                  let inspector_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.inspector_scroll_offset + sd)
                  in
                  ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
            | Some (Nav.Tool_inspector tool_name as active) ->
                let sd = scroll_delta dir in
                if m.nav.pane_index = 1 then
                  let bp = ui_bp m in
                  let br = ui_body_rect m in
                  let top_h = Model.tool_inspector_top_height ~body_h:br.h in
                  let series_rect =
                    match
                      Masc_tui_ui.Layout.split_v_bp bp br
                        [
                          Masc_tui_ui.Layout.Fixed top_h;
                          Masc_tui_ui.Layout.Flex 1;
                        ]
                    with
                    | [ _; b ] -> b
                    | _ -> Rect.empty
                  in
                  let buckets_n =
                    match Observed.to_option m.runtime.tool_detail_series with
                    | Some (tn, s) when String.equal tn tool_name ->
                        List.length s.series.buckets
                    | Some _ | None -> 0
                  in
                  let max_scroll =
                    tool_series_buckets_max_scroll ~bp ~model:m
                      ~rect:series_rect ~buckets_n
                  in
                  let scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.runtime.scroll_offset + sd)
                  in
                  ({ m with runtime = { m.runtime with scroll_offset } }, [])
                else
                  let max_scroll = dive_max_scroll m active in
                  let inspector_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.inspector_scroll_offset + sd)
                  in
                  ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
            | Some
                ((Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) as active) ->
                let delta = scroll_delta dir in
                let max_scroll = dive_max_scroll m active in
                let inspector_scroll_offset =
                  Store_scroll.clamp_scroll ~max_scroll
                    (m.nav.inspector_scroll_offset + delta)
                in
                ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
            | None -> (
                let delta = move_delta dir in
                let pane_index = m.nav.pane_index in
                match m.nav.workspace with
                | Nav.Pulse -> (
                    match Model.active_pulse_pane m with
                    | Model.Pulse_attention ->
                        let attention =
                          Attention.move_triage ~viewport_rows ~delta m.attention
                        in
                        ({ m with attention }, [])
                    | Model.Pulse_companies ->
                        let fleet =
                          Fleet_store.move_company_selection ~viewport_rows
                            ~delta m.fleet
                        in
                        let drafts =
                          match fleet.selected_keeper with
                          | Some name -> Drafts.set_active_keeper name m.drafts
                          | None -> m.drafts
                        in
                        ({ m with fleet; drafts }, [])
                    | Model.Pulse_goals ->
                        let work = Work_store.move_pulse_goal ~delta m.work in
                        ({ m with work }, [])
                    | Model.Pulse_world ->
                        let knowledge =
                          Knowledge_store.move_pulse_thread ~delta m.knowledge
                        in
                        ({ m with knowledge }, []))
                | Nav.Keepers ->
                    if Option.is_some (Memory_diagram.active_diagram m) then
                      let sd = scroll_delta dir in
                      let max_scroll = memory_diagram_max_scroll m in
                      let knowledge =
                        Knowledge_store.scroll_memory_diagram ~max_scroll
                          ~delta:sd m.knowledge
                      in
                      ({ m with knowledge }, [])
                    else
                    let zoomed_keeper =
                      Model.is_zoomed_active m
                    in
                    if pane_index >= 1 || zoomed_keeper then
                      let embedded = not zoomed_keeper in
                      match Model.selected_keeper_name m with
                      | None -> (m, [])
                      | Some name -> (
                          match m.fleet.keeper_dive_tab with
                          | Nav.Keeper_chat ->
                              let chat_delta = -(move_delta dir) in
                              let max_scroll =
                                Chat_transcript.max_scroll_for_model_in
                                  ~embedded ~model:m ~keeper:name
                              in
                              ( {
                                  m with
                                  fleet =
                                    Fleet_store.move_chat_scroll ~max_scroll
                                      ~delta:chat_delta m.fleet;
                                }
                              , [] )
                          | Nav.Keeper_trace -> (
                              let ks =
                                Keeper_context_store.get_keeper ~keeper:name
                                  m.keeper_context
                              in
                              match ks.trace_section with
                              | Keeper_context_store.Trace_context ->
                                  move_keeper_context ~embedded ~name
                              | Keeper_context_store.Trace_tool_calls ->
                                  move_keeper_tool_calls ~embedded ~name
                              | Keeper_context_store.Trace_metrics_logs ->
                                  let max_scroll =
                                    keeper_tab_max_scroll ~embedded m ~name
                                      ~tab:Nav.Keeper_trace
                                  in
                                  let keeper_context =
                                    Keeper_context_store.move_logs_scroll
                                      ~keeper:name ~max_scroll
                                      ~delta:(scroll_delta dir) m.keeper_context
                                  in
                                  ({ m with keeper_context }, [])
                              | Keeper_context_store.Trace_runtime ->
                                  let max_scroll =
                                    keeper_tab_max_scroll ~embedded m ~name
                                      ~tab:Nav.Keeper_trace
                                  in
                                  let keeper_context =
                                    Keeper_context_store.move_runtime_trace_scroll
                                      ~keeper:name ~max_scroll
                                      ~delta:(scroll_delta dir) m.keeper_context
                                  in
                                  ({ m with keeper_context }, []))
                          | Nav.Keeper_config ->
                              move_keeper_config_selection ~embedded
                                ~name ~delta:(move_delta dir) m
                          | Nav.Keeper_identity ->
                              let entries_count =
                                List.length
                                  (keeper_identity_entries m ~name)
                              in
                              let max_scroll =
                                keeper_tab_max_scroll ~embedded m ~name
                                  ~tab:Nav.Keeper_identity
                              in
                              let keeper_context =
                                match dir with
                                | Keymap.Page_up | Keymap.Page_down ->
                                    Keeper_context_store.move_identity_scroll
                                      ~keeper:name ~max_scroll
                                      ~delta:(scroll_delta dir) m.keeper_context
                                | Keymap.Up | Keymap.Down | Keymap.Home
                                | Keymap.End | Keymap.Left | Keymap.Right ->
                                    m.keeper_context
                                    |> Keeper_context_store.move_identity_selection
                                         ~keeper:name ~count:entries_count
                                         ~delta:(move_delta dir)
                                    |> Keeper_context_store.move_identity_scroll
                                         ~keeper:name ~max_scroll
                                         ~delta:(scroll_delta dir)
                              in
                              ({ m with keeper_context }, [])
                          | Nav.Keeper_memory ->
                              if
                                not
                                  (Knowledge_store.equal_keeper_memory_subview
                                     m.knowledge.keeper_memory_subview
                                     Knowledge_store.Kmem_diff_flow)
                              then
                                let sd = scroll_delta dir in
                                let max_scroll =
                                  keeper_tab_max_scroll ~embedded m ~name
                                    ~tab:Nav.Keeper_memory
                                in
                                let knowledge =
                                  match m.knowledge.keeper_memory_subview with
                                  | Knowledge_store.Kmem_facts_tree -> (
                                      match
                                        Knowledge_store.memory_facts_for_keeper
                                          ~keeper:name m.knowledge
                                      with
                                      | Some facts ->
                                          let cnt =
                                            List.length
                                              (keeper_facts_categories facts)
                                          in
                                          Knowledge_store.move_facts_selection
                                            ~count:cnt ~delta:(move_delta dir)
                                            m.knowledge
                                      | None -> m.knowledge)
                                  | Knowledge_store.Kmem_diff_flow
                                  | Knowledge_store.Kmem_health
                                  | Knowledge_store.Kmem_journal ->
                                      m.knowledge
                                in
                                let keeper_detail_scroll_offset =
                                  Store_scroll.clamp_scroll ~max_scroll
                                    (m.nav.keeper_detail_scroll_offset + sd)
                                in
                                ( {
                                    m with
                                    nav = { m.nav with keeper_detail_scroll_offset };
                                    knowledge;
                                  }
                                , [] )
                              else
                                let has_matching_reading =
                                  match m.knowledge.memory_reading with
                                  | Some entry ->
                                      Knowledge_store.memory_reading_matches_scope
                                        ~keeper_opt:(Some name) entry
                                  | None -> false
                                in
                                if has_matching_reading then
                                  let sd = scroll_delta dir in
                                  let max_scroll = memory_reading_max_scroll m in
                                  let knowledge =
                                    Knowledge_store.scroll_memory_reading
                                      ~max_scroll ~delta:sd m.knowledge
                                  in
                                  ({ m with knowledge }, [])
                                else (
                                  match m.knowledge.memory_view_mode with
                                  | Knowledge_store.View_evolution ->
                                      let knowledge =
                                        Knowledge_store.move_memory_activity
                                          ~keeper:name ~viewport_rows
                                          ~delta:(move_delta dir) m.knowledge
                                      in
                                      ({ m with knowledge }, [])
                                  | Knowledge_store.View_facts ->
                                      let knowledge =
                                        Knowledge_store.move_memory_facts
                                          ~keeper:name ~viewport_rows
                                          ~delta:(move_delta dir) m.knowledge
                                      in
                                      ({ m with knowledge }, [])
                                  | Knowledge_store.View_diff ->
                                      let sd = scroll_delta dir in
                                      let max_scroll =
                                        keeper_tab_max_scroll ~embedded m
                                          ~name ~tab:Nav.Keeper_memory
                                      in
                                      let keeper_detail_scroll_offset =
                                        Store_scroll.clamp_scroll ~max_scroll
                                          (m.nav.keeper_detail_scroll_offset + sd)
                                      in
                                      let knowledge =
                                        Knowledge_store.move_memory_diff_cursor
                                          ~delta:(move_delta dir) m.knowledge
                                      in
                                      ( {
                                          m with
                                          nav = { m.nav with keeper_detail_scroll_offset };
                                          knowledge;
                                        }
                                      , [] ))
                          | Nav.Keeper_work_sandbox ->
                              let sd = scroll_delta dir in
                              let max_scroll =
                                keeper_tab_max_scroll ~embedded m ~name
                                  ~tab:Nav.Keeper_work_sandbox
                              in
                              let keeper_detail_scroll_offset =
                                Store_scroll.clamp_scroll ~max_scroll
                                  (m.nav.keeper_detail_scroll_offset + sd)
                              in
                              ( { m with nav = { m.nav with keeper_detail_scroll_offset } }
                              , [] ))
                    else
                      let prev_selected = m.fleet.selected_keeper in
                      let fleet =
                        Fleet_store.move_selection ~viewport_rows ~delta m.fleet
                      in
                      let drafts =
                        match fleet.selected_keeper with
                        | Some name -> Drafts.set_active_keeper name m.drafts
                        | None -> m.drafts
                      in
                      let selection_changed =
                        not
                          (Option.equal String.equal prev_selected
                             fleet.selected_keeper)
                      in
                      let nav =
                        if selection_changed then
                          { m.nav with keeper_detail_scroll_offset = 0 }
                        else m.nav
                      in
                      let knowledge =
                        if selection_changed then
                          Knowledge_store.unpin_memory_diff_revs m.knowledge
                        else m.knowledge
                      in
                      let next =
                        { m with nav; fleet; drafts; knowledge }
                        |> sync_config_for_keeper_view
                      in
                      let cmds =
                        if selection_changed then
                          View_fetches.fetches_for_current_view next
                        else []
                      in
                      (next, cmds)
                | Nav.Work -> (
                    let zoomed_work =
                      Model.is_zoomed_active m
                    in
                    match m.work.active_tab with
                    | Nav.Work_inbox ->
                        if pane_index = 1 || zoomed_work then
                          let sd = scroll_delta dir in
                          let max_detail_scroll = work_detail_max_scroll m in
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:1
                                  ~viewport_rows ~max_detail_scroll ~delta:sd
                                  m.work;
                            }
                          , [] )
                        else if
                          not
                            (Work_store.equal_inbox_subview m.work.inbox_subview
                               Work_store.Inbox_queue)
                        then
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:0
                                  ~viewport_rows ~delta m.work;
                            }
                          , [] )
                        else if
                          Attention.filtered_items ~query:m.work.filter_query
                            m.attention
                          <> []
                        then
                          let attention =
                            Attention.move_triage ~query:m.work.filter_query
                              ~viewport_rows ~delta m.attention
                          in
                          let work0 = Work_store.reset_detail_scroll m.work in
                          let work =
                            match
                              Attention.current_filtered_item
                                ~query:m.work.filter_query attention
                            with
                            | Some { payload = Attention.Payload_ask ask; _ } ->
                                let asks = Work_store.open_asks work0 in
                                let rec find i = function
                                  | [] -> None
                                  | (a : Wire_work.ask_row) :: rest ->
                                      if String.equal a.ask_id ask.ask_id then
                                        Some i
                                      else find (i + 1) rest
                                in
                                (match find 0 asks with
                                | Some idx -> { work0 with selected_index = idx }
                                | None -> work0)
                            | Some
                                {
                                  payload =
                                    ( Attention.Payload_tool_approval _
                                    | Attention.Payload_gate _
                                    | Attention.Payload_goal_confirmation _ );
                                  _;
                                }
                            | None ->
                                work0
                          in
                          ({ m with attention; work }, [])
                        else if
                          Attention.is_empty m.attention
                          && (m.work.recent_decisions_24h <> []
                              || match Observed.to_option m.work.gate_snapshot with
                                 | Some gs -> gs.recent_resolved <> []
                                 | None -> false)
                        then
                          let sd = scroll_delta dir in
                          let max_detail_scroll = work_detail_max_scroll m in
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:1
                                  ~viewport_rows ~max_detail_scroll ~delta:sd
                                  m.work;
                            }
                          , [] )
                        else
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:0
                                  ~viewport_rows ~delta m.work;
                            }
                          , [] )
                    | Nav.Work_tasks ->
                        if Model.is_work_task_zoomed m then (
                          let sd = scroll_delta dir in
                          if
                            Option.equal Int.equal
                              (Model.dive_work_json_pane_index m)
                              (Some pane_index)
                          then
                            let max_scroll =
                              match Work_store.selected_task m.work with
                              | None -> 0
                              | Some tk ->
                                  let bp = ui_bp m in
                                  let _, jr =
                                    split_dive_with_json_store ~bp ~model:m
                                      ~show_raw_json:true (ui_body_rect m)
                                  in
                                  if Rect.is_empty jr then 0
                                  else
                                    json_card_max_scroll ~bp ~max_depth:4 jr
                                      (json_of_task_store tk)
                            in
                            let json_scroll_offset =
                              Store_scroll.clamp_scroll ~max_scroll
                                (m.nav.json_scroll_offset + sd)
                            in
                            ({ m with nav = { m.nav with json_scroll_offset } }, [])
                          else
                            match Work_store.selected_task m.work with
                            | None -> (m, [])
                            | Some tk ->
                                let desc_max, verif_max =
                                  task_dive_scroll_bounds m tk
                                in
                                let has_verif =
                                  Option.is_some
                                    (Work_store.verification_for_task
                                       ~task_id:tk.id m.work)
                                in
                                let two_main =
                                  Model.task_dive_has_two_main_panes m tk.id
                                in
                                let scroll_verif =
                                  has_verif
                                  && ((two_main && pane_index = 1)
                                     || ((not two_main) && pane_index = 0))
                                in
                                let work =
                                  if scroll_verif then
                                    Work_store.scroll_task_dive_verif
                                      ~max_scroll:verif_max ~delta:sd m.work
                                  else
                                    Work_store.scroll_task_dive_desc
                                      ~max_scroll:desc_max ~delta:sd m.work
                                in
                                ({ m with work }, []))
                        else if m.infra.show_raw_json && pane_index = 1 then
                          let sd = scroll_delta dir in
                          let max_scroll =
                            match Work_store.selected_task m.work with
                            | None -> 0
                            | Some tk ->
                                let bp = ui_bp m in
                                let br = ui_body_rect m in
                                let _, body_r = Rect.split_v br ~top_h:1 in
                                let detail_r =
                                  if body_r.w >= 96 then
                                    let ratio =
                                      Model.effective_split_ratio_for_width
                                        ~total_w:body_r.w ~base:0.54 m
                                    in
                                    match
                                      Masc_tui_ui.Layout.split_h_bp bp body_r
                                        [
                                          Masc_tui_ui.Layout.Ratio ratio;
                                          Masc_tui_ui.Layout.Flex 1;
                                        ]
                                    with
                                    | [ _; r ] -> r
                                    | _ -> Rect.empty
                                  else
                                    match
                                      Masc_tui_ui.Layout.split_v_bp bp body_r
                                        [
                                          Masc_tui_ui.Layout.Ratio 0.52;
                                          Masc_tui_ui.Layout.Flex 1;
                                        ]
                                    with
                                    | [ _; b ] -> b
                                    | _ -> Rect.empty
                                in
                                if Rect.is_empty detail_r then 0
                                else
                                  json_card_max_scroll ~bp ~max_depth:4 detail_r
                                    (json_of_task_store tk)
                          in
                          let json_scroll_offset =
                            Store_scroll.clamp_scroll ~max_scroll
                              (m.nav.json_scroll_offset + sd)
                          in
                          ({ m with nav = { m.nav with json_scroll_offset } }, [])
                        else
                          let eff_delta =
                            if pane_index = 1 then scroll_delta dir else delta
                          in
                          let max_detail_scroll =
                            if pane_index = 1 then Some (work_detail_max_scroll m)
                            else None
                          in
                          let work =
                            Work_store.move_selection ~pane_index
                              ~viewport_rows ?max_detail_scroll ~delta:eff_delta
                              m.work
                          in
                          let nav =
                            if
                              pane_index = 0
                              && not (Int.equal work.selected_index m.work.selected_index)
                            then { m.nav with json_scroll_offset = 0 }
                            else m.nav
                          in
                          ({ m with work; nav }, [])
                    | Nav.Work_schedules ->
                        let eff_pane = if zoomed_work then 1 else pane_index in
                        let page =
                          if eff_pane <> 0 then None
                          else
                            match dir with
                            | Keymap.Page_up when m.work.selected_index <= 0 ->
                                Work_store.step_schedule_page `Previous m.work
                            | Keymap.Page_down
                              when m.work.selected_index >= List.length (Work_store.filtered_schedules m.work) - 1 ->
                                Work_store.step_schedule_page `Next m.work
                            | Keymap.Page_up | Keymap.Page_down
                            | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                            | Keymap.Home | Keymap.End -> None
                        in
                        (match page with
                        | Some work ->
                            let next = { m with work } in
                            (next, View_fetches.fetches_for_current_view next)
                        | None ->
                            let eff_delta = if eff_pane = 1 then scroll_delta dir else delta in
                            let max_detail_scroll =
                              if eff_pane = 1 then Some (work_detail_max_scroll m) else None
                            in
                            let work =
                              Work_store.move_selection ~pane_index:eff_pane
                                ~viewport_rows ?max_detail_scroll ~delta:eff_delta m.work
                            in
                            ({ m with work }, []))
                    | Nav.Work_pipeline ->
                        if Model.is_work_goal_zoomed m then (
                          if
                            Option.equal Int.equal
                              (Model.dive_work_json_pane_index m)
                              (Some pane_index)
                          then
                            let sd = scroll_delta dir in
                            let max_scroll =
                              match Work_store.selected_goal m.work with
                              | None -> 0
                              | Some g ->
                                  let bp = ui_bp m in
                                  let _, jr =
                                    split_dive_with_json_store ~bp ~model:m
                                      ~show_raw_json:true (ui_body_rect m)
                                  in
                                  if Rect.is_empty jr then 0
                                  else
                                    json_card_max_scroll ~bp ~max_depth:4 jr
                                      (json_of_goal_store g)
                            in
                            let json_scroll_offset =
                              Store_scroll.clamp_scroll ~max_scroll
                                (m.nav.json_scroll_offset + sd)
                            in
                            ({ m with nav = { m.nav with json_scroll_offset } }, [])
                          else
                            match Work_store.selected_goal m.work with
                            | None -> (m, [])
                            | Some g ->
                                let work =
                                  if pane_index = 1 then
                                    Work_store.move_goal_dive_verif ~goal_id:g.id
                                      ~viewport_rows ~delta m.work
                                  else
                                    Work_store.move_goal_dive_task ~goal_id:g.id
                                      ~viewport_rows ~delta m.work
                                in
                                ({ m with work }, []))
                        else
                          let has_linked_card =
                            Model.work_pipeline_has_linked_card m
                          in
                          let is_detail =
                            pane_index = 2
                            || (pane_index = 1 && not has_linked_card)
                          in
                          if m.infra.show_raw_json && is_detail then
                            let sd = scroll_delta dir in
                            let max_scroll =
                              match Work_store.selected_goal m.work with
                              | None -> 0
                              | Some g ->
                                  let bp = ui_bp m in
                                  let br = ui_body_rect m in
                                  let right_r =
                                    if br.w >= 96 then
                                      let ratio =
                                        Model.effective_split_ratio_for_width
                                          ~total_w:br.w ~base:0.46 m
                                      in
                                      match
                                        Masc_tui_ui.Layout.split_h_bp bp br
                                          [
                                            Masc_tui_ui.Layout.Ratio ratio;
                                            Masc_tui_ui.Layout.Flex 1;
                                          ]
                                      with
                                      | [ _; r ] -> r
                                      | _ -> Rect.empty
                                    else
                                      let goals_n =
                                        List.length
                                          (Work_store.filtered_goals m.work)
                                      in
                                      let top_h =
                                        min
                                          (max 5 (br.h / 2))
                                          (Masc_tui_ui.Layout.adaptive_list_height
                                             ~items:goals_n ~overhead:4 ~min_h:5
                                             ~max_h:10 ())
                                      in
                                      match
                                        Masc_tui_ui.Layout.split_v_bp bp br
                                          [
                                            Masc_tui_ui.Layout.Fixed top_h;
                                            Masc_tui_ui.Layout.Flex 1;
                                          ]
                                      with
                                      | [ _; b ] -> b
                                      | _ -> Rect.empty
                                  in
                                  if Rect.is_empty right_r then 0
                                  else
                                    json_card_max_scroll ~bp ~max_depth:4
                                      right_r (json_of_goal_store g)
                            in
                            let json_scroll_offset =
                              Store_scroll.clamp_scroll ~max_scroll
                                (m.nav.json_scroll_offset + sd)
                            in
                            ({ m with nav = { m.nav with json_scroll_offset } }, [])
                          else
                            let eff_delta =
                              if is_detail then scroll_delta dir else delta
                            in
                            let max_detail_scroll =
                              if is_detail then Some (work_detail_max_scroll m)
                              else None
                            in
                            let work =
                              Work_store.move_selection ~pane_index
                                ~has_linked_card ~viewport_rows
                                ?max_detail_scroll ~delta:eff_delta m.work
                            in
                            let nav =
                              if
                                pane_index = 0
                                && not
                                     (Int.equal work.selected_index
                                        m.work.selected_index)
                              then { m.nav with json_scroll_offset = 0 }
                              else m.nav
                            in
                            ({ m with work; nav }, [])
                    | Nav.Work_candle_scorecard ->
                        let eff_delta =
                          if pane_index = 1 then scroll_delta dir else delta
                        in
                        let max_detail_scroll =
                          if pane_index = 1 then Some (work_detail_max_scroll m)
                          else None
                        in
                        ( {
                            m with
                            work =
                              Work_store.move_selection ~pane_index
                                ~viewport_rows ?max_detail_scroll
                                ~delta:eff_delta m.work;
                          }
                        , [] )
                    | Nav.Work_harness ->
                        let eff_pane = if zoomed_work then 1 else pane_index in
                        let is_detail = eff_pane = 1 in
                        let eff_delta =
                          if is_detail then scroll_delta dir else delta
                        in
                        let max_detail_scroll =
                          if is_detail then Some (work_detail_max_scroll m)
                          else None
                        in
                        ( {
                            m with
                            work =
                              Work_store.move_selection ~pane_index:eff_pane
                                ~viewport_rows ?max_detail_scroll
                                ~delta:eff_delta m.work;
                          }
                        , [] ))
                | Nav.Knowledge ->
                    let eff_pane =
                      if Model.is_zoomed_active m then 1
                      else pane_index
                    in
                    let prev_mem_keeper = m.knowledge.memory_diff_keeper in
                    let has_matching_diagram =
                      Nav.equal_knowledge_tab m.knowledge.active_tab
                        Nav.Knowledge_memory
                      && Option.is_some (Memory_diagram.active_diagram m)
                    in
                    let has_matching_reading =
                      Nav.equal_knowledge_tab m.knowledge.active_tab
                        Nav.Knowledge_memory
                      &&
                      match m.knowledge.memory_reading with
                      | Some entry ->
                          Knowledge_store.memory_reading_matches_scope
                            ~keeper_opt:m.knowledge.memory_diff_keeper entry
                      | None -> false
                    in
                    let is_memory_list_cursor =
                      Nav.equal_knowledge_tab m.knowledge.active_tab
                        Nav.Knowledge_memory
                      && eff_pane = 1
                      && (not has_matching_diagram)
                      && (not has_matching_reading)
                      && Option.is_some m.knowledge.memory_diff_keeper
                      &&
                      match m.knowledge.memory_view_mode with
                      | Knowledge_store.View_evolution
                      | Knowledge_store.View_facts ->
                          true
                      | Knowledge_store.View_diff -> false
                    in
                    (* The Board post the detail shows: an uncached jump
                       target until the list selection moves off its row. *)
                    let prev_post_id =
                      Knowledge_store.board_detail_post_id m.knowledge
                    in
                    let prev_art_id =
                      match Knowledge_store.selected_artifact m.knowledge with
                      | Some a -> Some a.id
                      | None -> None
                    in
                    let eff_delta =
                      if eff_pane = 1 && not is_memory_list_cursor then
                        scroll_delta dir
                      else delta
                    in
                    let max_detail_scroll =
                      if eff_pane = 1 then
                        if has_matching_diagram then
                          Some (memory_diagram_max_scroll m)
                        else if has_matching_reading then
                          Some (memory_reading_max_scroll m)
                        else Some (knowledge_detail_max_scroll m)
                      else None
                    in
                    let knowledge =
                      if has_matching_diagram then
                        let max_scroll = memory_diagram_max_scroll m in
                        Knowledge_store.scroll_memory_diagram ~max_scroll
                          ~delta:(scroll_delta dir) m.knowledge
                      else if
                        Nav.equal_knowledge_tab m.knowledge.active_tab
                          Nav.Knowledge_board
                        && eff_pane = 1
                        && m.knowledge.thread_view
                           = Knowledge_store.Thread_comments
                      then
                        match Knowledge_store.board_detail_post_id m.knowledge with
                        | Some post_id -> (
                            match Observed.to_option m.knowledge.active_thread with
                            | Some (tp, _ :: _) when String.equal tp.id post_id ->
                                let max_scroll = knowledge_detail_max_scroll m in
                                let thread_comment_scroll =
                                  Store_scroll.clamp_scroll ~max_scroll
                                    (m.knowledge.thread_comment_scroll
                                   + scroll_delta dir)
                                in
                                { m.knowledge with thread_comment_scroll }
                            | Some _ | None -> m.knowledge)
                        | None -> m.knowledge
                      else if
                        Nav.equal_knowledge_tab m.knowledge.active_tab
                          Nav.Knowledge_memory
                        && eff_pane = 1
                        && not
                             (Knowledge_store.equal_memory_subview
                                m.knowledge.memory_subview
                                Knowledge_store.Mem_diff_flow)
                      then
                        let max_scroll = knowledge_detail_max_scroll m in
                        Knowledge_store.move_memory_subview_scroll ~max_scroll
                          ~delta:(scroll_delta dir) m.knowledge
                      else
                        Knowledge_store.move_selection ~pane_index:eff_pane
                          ~viewport_rows ?max_detail_scroll ~delta:eff_delta
                          m.knowledge
                    in
                    let next0 = { m with knowledge } in
                    let next, nav_cmds =
                      match knowledge.active_tab, eff_pane with
                      | Nav.Knowledge_wiki, 0 ->
                          (next0, View_fetches.selected_wiki_page_fetch next0)
                      | Nav.Knowledge_memory, 0 ->
                          let cmds =
                            if
                              not
                                (Option.equal String.equal prev_mem_keeper
                                   knowledge.memory_diff_keeper)
                            then View_fetches.fetches_for_current_view next0
                            else []
                          in
                          (next0, cmds)
                      | Nav.Knowledge_artifacts, 0 -> (
                          match Knowledge_store.selected_artifact knowledge with
                          | Some a ->
                              let loaded_matches =
                                Option.is_some
                                  (Knowledge_store.artifact_detail_for_entry a
                                     knowledge)
                              in
                              let cmds =
                                if
                                  (not
                                     (Option.equal String.equal prev_art_id
                                        (Some a.id)))
                                  || not loaded_matches
                                then
                                  [
                                    Cmd.Http_get
                                      {
                                        epoch = m.epoch;
                                        req =
                                          Cmd.Get_artifact_detail
                                            { id = a.id; revision = Some a.revision };
                                      };
                                  ]
                                else []
                              in
                              (next0, cmds)
                          | None -> (next0, []))
                      | Nav.Knowledge_board, 0 -> (
                          match Knowledge_store.board_detail_post_id knowledge with
                          | Some post_id ->
                              let thread_matches =
                                match knowledge.active_thread with
                                | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
                                    String.equal tp.id post_id
                                | Observed.Failed { retryable = false; _ }
                                | Observed.Loading _ ->
                                    Option.equal String.equal
                                      knowledge.active_thread_target (Some post_id)
                                | Observed.Value { freshness = Observed.Stale; _ }
                                | Observed.Absent
                                | Observed.Unreported
                                | Observed.Failed { retryable = true; _ } ->
                                    false
                              in
                              if
                                (not
                                   (Option.equal String.equal prev_post_id
                                      (Some post_id)))
                                || not thread_matches
                              then
                                let req =
                                  Cmd.Get_board_thread { post_id; comment_limit = Some 100 }
                                in
                                let knowledge' =
                                  Knowledge_store.mark_thread_loading
                                    ~post_id
                                    ~read:
                                      (Cmd.read_of_get ~epoch:m.epoch
                                         ~now:m.freshness.last_mono req)
                                    knowledge
                                in
                                ( { next0 with knowledge = knowledge' }
                                , [ Cmd.Http_get { epoch = m.epoch; req } ] )
                              else (next0, [])
                          | None -> (next0, []))
                      | Nav.Knowledge_wiki, _
                      | Nav.Knowledge_artifacts, _
                      | Nav.Knowledge_board, _
                      | Nav.Knowledge_memory, _ ->
                          (next0, [])
                    in
                    (next, nav_cmds)
                | Nav.Runtime ->
                    let pane_index =
                      if Model.is_zoomed_active m then 1
                      else pane_index
                    in
                    let rt = sync_runtime_companies_if_needed m in
                    let prev_browser_cid =
                      Option.map
                        (fun (c : Wire_runtime.browser_client_row) -> c.client_id)
                        (Runtime_store.selected_browser_client rt)
                    in
                    let prev_fusion_id =
                      Option.map
                        (fun (r : Wire_runtime.fusion_run) -> r.run_id)
                        (Runtime_store.selected_fusion_run rt)
                    in
                    let prev_catalog_manifest =
                      match Runtime_store.selected_addon_catalog_entry rt with
                      | Some (Wire_runtime.Catalog_package { manifest_path; _ })
                        ->
                          Some manifest_path
                      | Some
                          ( Wire_runtime.Catalog_folder _
                          | Wire_runtime.Catalog_issue _ )
                      | None ->
                          None
                    in
                    let prev_connector_id =
                      Option.map
                        (fun (c : Wire_runtime.connector_row) -> c.connector_id)
                        (Runtime_store.selected_connector rt)
                    in
                    let is_detail_scroll =
                      match rt.active_tab, pane_index with
                      | Nav.Runtime_quotas_credits, 0
                      | Nav.Runtime_failover_lanes, 1
                      | Nav.Runtime_fusion, 1 ->
                          true
                      | Nav.Runtime_addons_browser, 1 when rt.addon_catalog_mode
                        ->
                          true
                      | Nav.Runtime_tools_usage, _
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_usage_calls ->
                          true
                      | Nav.Runtime_tools_usage, 0
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_keeper_skills ->
                          true
                      | Nav.Runtime_tools_usage, (0 | 1)
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_quality_gate ->
                          true
                      | Nav.Runtime_tools_usage, 1
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_prompts_presets ->
                          true
                      | ( ( Nav.Runtime_quotas_credits
                          | Nav.Runtime_efficiency_spend
                          | Nav.Runtime_failover_lanes
                          | Nav.Runtime_fusion
                          | Nav.Runtime_tools_usage
                          | Nav.Runtime_connectors
                          | Nav.Runtime_addons_browser )
                        , _ ) ->
                          false
                    in
                    let eff_delta =
                      if is_detail_scroll then scroll_delta dir else delta
                    in
                    let max_detail_scroll =
                      if not is_detail_scroll then None
                      else Some (runtime_pane_max_scroll ~pane_index m)
                    in
                    let eff_viewport_rows =
                      match rt.active_tab, pane_index with
                      | Nav.Runtime_failover_lanes, 0 ->
                          let bp = ui_bp m in
                          let br = ui_body_rect m in
                          let body_rect =
                            match
                              Masc_tui_ui.Layout.split_v br
                                [
                                  Masc_tui_ui.Layout.Fixed 1;
                                  Masc_tui_ui.Layout.Flex 1;
                                ]
                            with
                            | [ _; b ] -> b
                            | _ -> br
                          in
                          let left_rect, _ =
                            let left_ratio =
                              Model.effective_split_ratio_for_width
                                ~total_w:body_rect.w ~base:0.56 m
                            in
                            Masc_tui_ui.Layout.adaptive_split_2
                              ~stack_on_compact:true ~left_ratio
                              ~top_ratio:0.54 bp body_rect
                          in
                          let inner = ui_card_inner left_rect in
                          let _, outside =
                            Runtime_store.active_and_outside_probes rt
                          in
                          let reserve_ext =
                            if rt.show_outside_lane_probes && outside <> [] then
                              min 5 (1 + List.length outside)
                            else 0
                          in
                          max 1 (inner.h - reserve_ext)
                      | Nav.Runtime_addons_browser, pane ->
                          let bp = ui_bp m in
                          let br = ui_body_rect m in
                          let body_rect =
                            match
                              Masc_tui_ui.Layout.split_v br
                                [
                                  Masc_tui_ui.Layout.Fixed 1;
                                  Masc_tui_ui.Layout.Flex 1;
                                ]
                            with
                            | [ _; b ] -> b
                            | _ -> br
                          in
                          let left_rect, right_rect =
                            let left_ratio =
                              Model.effective_split_ratio_for_width
                                ~total_w:body_rect.w ~base:0.52 m
                            in
                            Masc_tui_ui.Layout.adaptive_split_2
                              ~stack_on_compact:true ~left_ratio
                              ~top_ratio:0.50 bp body_rect
                          in
                          let table_data_rows ~(rect : Rect.t)
                              (columns : Masc_tui_ui.Table.column list) =
                            if rect.w <= 0 || rect.h <= 0 then 1
                            else
                              let col_gap =
                                Masc_tui_ui.Layout.table_col_gap bp
                              in
                              let _, dropped =
                                Masc_tui_ui.Table.resolve_columns ~col_gap
                                  ~avail_w:rect.w columns
                              in
                              let has_hidden_notice =
                                dropped <> [] && rect.h >= 3
                              in
                              let header_rows = if rect.h >= 2 then 1 else 0 in
                              let footer_rows =
                                if has_hidden_notice then 1 else 0
                              in
                              let sep_rows =
                                if
                                  header_rows = 1
                                  && rect.h - header_rows - footer_rows >= 3
                                then 1
                                else 0
                              in
                              max 1
                                (rect.h - header_rows - sep_rows - footer_rows)
                          in
                          let col ~id ~priority ~min_width ?max_width ~weight
                              ~align () : Masc_tui_ui.Table.column =
                            {
                              id;
                              header = Say.literal id;
                              priority;
                              min_width;
                              max_width;
                              weight;
                              align;
                            }
                          in
                          if pane = 0 then
                            let left_inner = ui_card_inner left_rect in
                            let detail_h =
                              if
                                left_inner.h >= 10
                                && Option.is_some
                                     (Runtime_store.selected_addon_instance rt)
                              then 4
                              else 0
                            in
                            let tbl_rect =
                              Rect.make ~x:left_inner.x ~y:left_inner.y
                                ~w:left_inner.w
                                ~h:(max 0 (left_inner.h - detail_h))
                            in
                            table_data_rows ~rect:tbl_rect
                              [
                                col ~id:"addon" ~priority:0 ~min_width:14
                                  ~weight:3 ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"pres" ~priority:1 ~min_width:5
                                  ~max_width:8 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"phase" ~priority:1 ~min_width:5
                                  ~max_width:7 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"exec" ~priority:2 ~min_width:6
                                  ~max_width:10 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"obs" ~priority:2 ~min_width:8
                                  ~max_width:12 ~weight:1
                                  ~align:Masc_tui_ui.Table.Right ();
                                col ~id:"decl" ~priority:3 ~min_width:7
                                  ~max_width:12 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                              ]
                          else
                            let right_inner = ui_card_inner right_rect in
                            let browser_issues =
                              match Observed.to_option rt.browser_lane with
                              | Some bl -> bl.issues
                              | None -> []
                            in
                            let issues_h =
                              if browser_issues <> [] && right_inner.h >= 12
                              then min 3 (List.length browser_issues)
                              else 0
                            in
                            let main_h = max 0 (right_inner.h - issues_h) in
                            let clients_h =
                              if main_h <= 0 then 0
                              else min main_h (max 4 ((main_h * 45) / 100))
                            in
                            let tabs_h = max 0 (main_h - clients_h) in
                            (match rt.browser_right_focus with
                            | `Clients ->
                                let clients_rect =
                                  Rect.make ~x:right_inner.x ~y:right_inner.y
                                    ~w:right_inner.w ~h:clients_h
                                in
                                table_data_rows ~rect:clients_rect
                                  [
                                    col ~id:"client" ~priority:0 ~min_width:14
                                      ~weight:3 ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"browser" ~priority:1 ~min_width:10
                                      ~max_width:18 ~weight:2
                                      ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"presence" ~priority:1 ~min_width:10
                                      ~max_width:16 ~weight:1
                                      ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"activity" ~priority:2 ~min_width:12
                                      ~weight:2 ~align:Masc_tui_ui.Table.Left ();
                                  ]
                            | `Tabs ->
                                let tabs_body =
                                  Rect.make ~x:right_inner.x
                                    ~y:(right_inner.y + clients_h + issues_h + 1)
                                    ~w:right_inner.w
                                    ~h:(max 0 (tabs_h - 1))
                                in
                                table_data_rows ~rect:tabs_body
                                  [
                                    col ~id:"id" ~priority:1 ~min_width:4
                                      ~max_width:6 ~weight:1
                                      ~align:Masc_tui_ui.Table.Right ();
                                    col ~id:"act" ~priority:1 ~min_width:2
                                      ~max_width:3 ~weight:1
                                      ~align:Masc_tui_ui.Table.Center ();
                                    col ~id:"origin" ~priority:2 ~min_width:5
                                      ~max_width:8 ~weight:1
                                      ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"title" ~priority:0 ~min_width:12
                                      ~weight:2 ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"url" ~priority:0 ~min_width:16
                                      ~weight:3 ~align:Masc_tui_ui.Table.Left ();
                                  ])
                      | Nav.Runtime_tools_usage, pane -> (
                          let bp = ui_bp m in
                          let br = ui_body_rect m in
                          let body_rect =
                            match
                              Masc_tui_ui.Layout.split_v br
                                [
                                  Masc_tui_ui.Layout.Fixed 1;
                                  Masc_tui_ui.Layout.Flex 1;
                                ]
                            with
                            | [ _; b ] -> b
                            | _ -> br
                          in
                          match rt.tools_subview with
                          | Runtime_store.Tools_usage_calls ->
                              let main_rect =
                                match
                                  Masc_tui_ui.Layout.split_v body_rect
                                    [
                                      Masc_tui_ui.Layout.Fixed 1;
                                      Masc_tui_ui.Layout.Flex 1;
                                    ]
                                with
                                | [ _; b ] -> b
                                | _ -> body_rect
                              in
                              let charts_h =
                                if main_rect.h >= 22 then 9
                                else if main_rect.h >= 14 then 6
                                else 0
                              in
                              let bottom_rect =
                                if charts_h > 0 then
                                  match
                                    Masc_tui_ui.Layout.split_v_bp bp main_rect
                                      [
                                        Masc_tui_ui.Layout.Fixed charts_h;
                                        Masc_tui_ui.Layout.Flex 1;
                                      ]
                                  with
                                  | [ _; b ] -> b
                                  | _ -> main_rect
                                else main_rect
                              in
                              let tbl_rect =
                                if bottom_rect.w >= 86 then
                                  let ratio =
                                    Model.effective_split_ratio_for_width
                                      ~total_w:bottom_rect.w ~base:0.62 m
                                  in
                                  match
                                    Masc_tui_ui.Layout.split_h_bp bp bottom_rect
                                      [
                                        Masc_tui_ui.Layout.Ratio ratio;
                                        Masc_tui_ui.Layout.Flex 1;
                                      ]
                                  with
                                  | l :: _ -> l
                                  | [] -> bottom_rect
                                else bottom_rect
                              in
                              let tbl_inner = ui_card_inner tbl_rect in
                              max 1 (tbl_inner.h - 2)
                          | Runtime_store.Tools_catalog_tree ->
                              let inner = ui_card_inner body_rect in
                              max 1 (inner.h - 2)
                          | Runtime_store.Tools_keeper_skills ->
                              let left_ratio =
                                Model.effective_split_ratio_for_width
                                  ~total_w:body_rect.w ~base:0.52 m
                              in
                              let left_rect, right_rect =
                                Masc_tui_ui.Layout.adaptive_split_2
                                  ~stack_on_compact:true ~left_ratio
                                  ~top_ratio:0.50 bp body_rect
                              in
                              let target_r =
                                if pane = 1 then right_rect else left_rect
                              in
                              let c =
                                ui_card_inner target_r |> ui_pad_content ~bp
                              in
                              max 1 (c.h - 5)
                          | Runtime_store.Tools_quality_gate ->
                              let left_ratio =
                                Model.effective_split_ratio_for_width
                                  ~total_w:body_rect.w ~base:0.52 m
                              in
                              let left_rect, right_rect =
                                Masc_tui_ui.Layout.adaptive_split_2
                                  ~stack_on_compact:true ~left_ratio
                                  ~top_ratio:0.50 bp body_rect
                              in
                              let target_r =
                                if pane = 1 then right_rect else left_rect
                              in
                              let c =
                                ui_card_inner target_r |> ui_pad_content ~bp
                              in
                              max 1 c.h
                          | Runtime_store.Tools_prompts_presets ->
                              let left_ratio =
                                Model.effective_split_ratio_for_width
                                  ~total_w:body_rect.w ~base:0.46 m
                              in
                              let left_rect, right_rect =
                                Masc_tui_ui.Layout.adaptive_split_2
                                  ~stack_on_compact:true ~left_ratio
                                  ~top_ratio:0.48 bp body_rect
                              in
                              let target_r =
                                if pane = 1 then right_rect else left_rect
                              in
                              let c =
                                ui_card_inner target_r |> ui_pad_content ~bp
                              in
                              max 1 (c.h - 2))
                      | ( ( Nav.Runtime_quotas_credits
                          | Nav.Runtime_efficiency_spend
                          | Nav.Runtime_failover_lanes
                          | Nav.Runtime_fusion
                          | Nav.Runtime_connectors )
                        , _ ) ->
                          viewport_rows
                    in
                    let next_rt =
                      Runtime_store.move_selection ~pane_index
                        ~viewport_rows:eff_viewport_rows ?max_detail_scroll
                        ~delta:eff_delta rt
                    in
                    let tab_cmds =
                      if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_addons_browser
                        && (not next_rt.addon_catalog_mode)
                        && pane_index = 1
                        && next_rt.browser_right_focus = `Clients
                      then
                        match Runtime_store.selected_browser_client next_rt with
                        | Some cl
                          when not
                                 (Option.equal String.equal prev_browser_cid
                                    (Some cl.client_id)) -> (
                            match
                              Runtime_store.browser_tabs_for
                                ~client_id:cl.client_id next_rt
                            with
                            | Observed.Value { freshness = Observed.Fresh; _ }
                            | Observed.Failed { retryable = false; _ } ->
                                []
                            | Observed.Loading _
                            | Observed.Value { freshness = Observed.Stale; _ }
                            | Observed.Absent
                            | Observed.Unreported
                            | Observed.Failed { retryable = true; _ } ->
                                [
                                  Cmd.Http_post
                                    {
                                      epoch = m.epoch;
                                      req =
                                        Cmd.Post_browser_tabs
                                          { client_id = cl.client_id };
                                    };
                                ])
                        | Some _ | None -> []
                      else if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_addons_browser
                        && next_rt.addon_catalog_mode && pane_index = 0
                      then
                        match
                          Runtime_store.selected_addon_catalog_entry next_rt
                        with
                        | Some
                            (Wire_runtime.Catalog_package { manifest_path; _ })
                          when not
                                 (Option.equal String.equal
                                    prev_catalog_manifest (Some manifest_path))
                          ->
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Get_addon_package_preview
                                      { manifest_path };
                                };
                            ]
                        | Some
                            ( Wire_runtime.Catalog_package _
                            | Wire_runtime.Catalog_folder _
                            | Wire_runtime.Catalog_issue _ )
                        | None ->
                            []
                      else if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_fusion
                        && pane_index = 0
                      then
                        match Runtime_store.selected_fusion_run next_rt with
                        | Some run
                          when not
                                 (Option.equal String.equal prev_fusion_id
                                    (Some run.run_id)) ->
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Get_fusion_run_detail
                                      { run_id = run.run_id };
                                };
                            ]
                        | Some _ | None -> []
                      else if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_connectors
                        && pane_index = 0
                      then
                        match Runtime_store.selected_connector next_rt with
                        | Some conn
                          when (not
                                  (Option.equal String.equal prev_connector_id
                                     (Some conn.connector_id)))
                               && not
                                    (Runtime_store.String_map.mem
                                       conn.connector_id next_rt.connector_names)
                          ->
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Get_connector_names
                                      {
                                        connector = conn.connector_id;
                                        scope = "channel";
                                      };
                                };
                            ]
                        | Some _ | None -> []
                      else []
                    in
                    ({ m with runtime = next_rt }, tab_cmds)
                | Nav.Infra ->
                    let pane_index =
                      if Model.is_zoomed_active m then
                        match m.infra.active_tab with
                        | Nav.Infra_repos_changes
                          when Infra_store.repo_changes m.infra <> [] ->
                            2
                        | Nav.Infra_sandboxes
                        | Nav.Infra_repos_changes
                        | Nav.Infra_activity_logs
                        | Nav.Infra_code ->
                            1
                      else pane_index
                    in
                    if
                      Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_activity_logs
                      && m.infra.acting_rail_open && pane_index = 2
                    then
                      let count = List.length (acting_keepers m) in
                      let infra =
                        Infra_store.move_acting_selection ~count ~delta m.infra
                      in
                      ({ m with infra }, [])
                    else
                    let is_code_search_select =
                      Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
                      && pane_index = 1
                      && Infra_store.equal_code_right_mode
                           m.infra.code.right_mode
                           Infra_store.Code_search_results
                    in
                    let is_repos_diff_pane =
                      Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_repos_changes
                      &&
                      let has_ch = Infra_store.repo_changes m.infra <> [] in
                      if has_ch then pane_index = 2 else pane_index = 1
                    in
                    let is_repos_changes_pane =
                      Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_repos_changes
                      && pane_index = 1
                      && Infra_store.repo_changes m.infra <> []
                    in
                    let is_infra_detail_scroll =
                      is_repos_diff_pane
                      || (pane_index = 1
                         && (not is_code_search_select)
                         && not is_repos_changes_pane)
                    in
                    let eff_delta =
                      if is_infra_detail_scroll then scroll_delta dir else delta
                    in
                    let max_detail_scroll =
                      if is_infra_detail_scroll then
                        Some (infra_detail_max_scroll m)
                      else None
                    in
                    let prev_code_path =
                      Infra_store.active_code_file_path m.infra
                    in
                    let prev_sandbox_keeper =
                      Infra_store.selected_sandbox_keeper m.infra
                    in
                    let infra0 =
                      Infra_store.move_selection ~pane_index ~viewport_rows
                        ?max_detail_scroll ~delta:eff_delta m.infra
                    in
                    if
                      Nav.equal_infra_tab infra0.active_tab Nav.Infra_code
                      && pane_index = 0
                      && not
                           (Option.equal String.equal prev_code_path
                              (Infra_store.active_code_file_path infra0))
                    then
                      let next_m = { m with infra = infra0 } in
                      (next_m, View_fetches.fetches_for_current_view next_m)
                    else if
                      Nav.equal_infra_tab infra0.active_tab Nav.Infra_sandboxes
                      && pane_index = 0
                      && not
                           (Option.equal String.equal prev_sandbox_keeper
                              (Infra_store.selected_sandbox_keeper infra0))
                    then
                      let next_m = { m with infra = infra0 } in
                      (next_m, View_fetches.fetches_for_current_view next_m)
                    else
                      follow_selected_repository { m with infra = infra0 })))

let can_operate_knowledge_doc_tabs (m : Model.t) =
  Option.is_none m.nav.overlay
  && Option.is_none (Model.active_inspector m)
  && (not (Model.sidebar_has_focus m))
  && (ui_body_rect m).h >= Wiki_card_layout.doc_tab_strip_min_h
  && Nav.equal_workspace m.nav.workspace Nav.Knowledge
  &&
  match m.knowledge.active_tab with
  | Nav.Knowledge_wiki | Nav.Knowledge_artifacts -> true
  | Nav.Knowledge_board | Nav.Knowledge_memory -> false

let finish_knowledge_doc_tab_change ~(prev : Model.t)
    (knowledge : Knowledge_store.t) =
  let next0 = { prev with knowledge } in
  let detail_scroll_offset =
    Int.min (knowledge_detail_max_scroll next0) knowledge.detail_scroll_offset
  in
  let next =
    if Int.equal detail_scroll_offset knowledge.detail_scroll_offset then next0
    else { next0 with knowledge = { knowledge with detail_scroll_offset } }
  in
  let cmds =
    match next.knowledge.active_tab with
    | Nav.Knowledge_wiki ->
        let prev_slug =
          Knowledge_store.selected_wiki_slug prev.knowledge
        in
        let next_slug =
          Knowledge_store.selected_wiki_slug next.knowledge
        in
        if not (Option.equal String.equal prev_slug next_slug) then
          View_fetches.selected_wiki_page_fetch next
        else []
    | Nav.Knowledge_artifacts -> (
        let prev_art_id =
          Option.map
            (fun (a : Wire_knowledge.artifact_entry) -> a.id)
            (Knowledge_store.selected_artifact prev.knowledge)
        in
        match Knowledge_store.selected_artifact next.knowledge with
        | Some a ->
            let changed =
              not (Option.equal String.equal prev_art_id (Some a.id))
            in
            let loaded_matches =
              Option.is_some
                (Knowledge_store.artifact_detail_for_entry a next.knowledge)
            in
            if changed && not loaded_matches then
              [
                Cmd.Http_get
                  {
                    epoch = next.epoch;
                    req =
                      Cmd.Get_artifact_detail
                        { id = a.id; revision = Some a.revision };
                  };
              ]
              |> Rbac_policy.filter_cmds next.auth_session
            else []
        | None -> [])
    | Nav.Knowledge_board | Nav.Knowledge_memory -> []
  in
  (next, cmds)

let cycle_knowledge_doc_tab dir (m : Model.t) =
  if not (can_operate_knowledge_doc_tabs m) then (m, [])
  else
    let knowledge = Knowledge_store.cycle_doc_tab dir m.knowledge in
    if knowledge == m.knowledge then (m, [])
    else finish_knowledge_doc_tab_change ~prev:m knowledge

let close_knowledge_doc_tab (m : Model.t) =
  if not (can_operate_knowledge_doc_tabs m) then (m, [])
  else
    let knowledge = Knowledge_store.close_active_doc_tab m.knowledge in
    if knowledge == m.knowledge then (m, [])
    else finish_knowledge_doc_tab_change ~prev:m knowledge
