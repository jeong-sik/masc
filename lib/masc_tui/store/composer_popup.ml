open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let contains_ci = Text_util.contains_ci

let trim_left s =
  let len = String.length s in
  let rec skip i =
    if i < len && (Char.equal s.[i] ' ' || Char.equal s.[i] '\t') then
      skip (i + 1)
    else i
  in
  let start = skip 0 in
  if start = 0 then s else String.sub s start (len - start)

type candidate_kind =
  | Popup_slash_cmd of Slash.spec
  | Popup_slash_arg of {
      spec : Slash.spec;
      arg : string;
      full_text : string;
    }
  | Popup_mention of Wire_fleet.keeper_summary

type candidate = {
  kind : candidate_kind;
  trigger : string;
  label : string;
  detail : string option;
}

type menu = {
  query : string;
  items : candidate list;
  context : Drafts.popup_context;
  selected : int option;
  navigated : bool;
}

type t =
  | Composer_popup_none
  | Composer_popup_slash of menu
  | Composer_popup_mention of menu

let slash_spec_takes_arg (spec : Slash.spec) = Option.is_some spec.arg_hint

let slash_draft_arguments trimmed =
  match Slash.completion_prefix trimmed with
  | Slash.Command_word _ | Slash.Command_argument { argument = ""; _ } -> None
  | Slash.Command_argument { argument; _ } -> Some argument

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

let argument_popup_enter (menu : menu) ~trimmed ~full_text =
  if menu.navigated then full_text
  else
    match Slash.completion_prefix trimmed with
    | Slash.Command_word _ ->
        if Result.is_ok (Slash.parse trimmed) then trimmed else full_text
    | Slash.Command_argument { argument; _ } ->
        (* The menu only saw the text before the caret. Enter keeps the
           rest of the draft unless the operator moved the highlight. *)
        if not (String.equal argument menu.query) then trimmed
        else
          let folded = String.lowercase_ascii argument in
          let exact item =
            match item.kind with
            | Popup_slash_arg { arg; _ } ->
                String.equal (String.lowercase_ascii arg) folded
            | Popup_slash_cmd _ | Popup_mention _ -> false
          in
          if List.exists exact menu.items then trimmed else full_text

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

let order_name_matches ?preferred ~query ~name rows =
  match String.lowercase_ascii (String.trim query), preferred with
  | "", None -> rows
  | "", Some preferred ->
      let first, rest =
        List.partition (fun row -> String.equal (name row) preferred) rows
      in
      first @ rest
  | query, _ ->
      let with_rank row =
        let folded = String.lowercase_ascii (name row) in
        let rank =
          if String.equal folded query then 0
          else if String.starts_with ~prefix:query folded then 1
          else if contains_ci ~needle:query folded then 2
          else 3
        in
        (rank, row)
      in
      rows
      |> List.map with_rank
      |> List.stable_sort (fun (left, _) (right, _) -> Int.compare left right)
      |> List.map snd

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
      Fleet_store.keepers_list m.fleet
      |> List.filter (fun (k : Wire_fleet.keeper_summary) ->
             contains_ci ~needle:arg_raw k.name
             || contains_ci ~needle:arg_raw k.company)
      |> order_name_matches ?preferred:preferred_keeper ~query:arg_raw
           ~name:(fun (k : Wire_fleet.keeper_summary) -> k.name)
      |> List.map (fun (k : Wire_fleet.keeper_summary) ->
             let full_text = cmd_prefix ^ " " ^ k.name in
             {
               kind = Popup_slash_arg { spec; arg = k.name; full_text };
               trigger = full_text;
               label = k.company;
               detail = Some k.runtime_id;
             })
  | Slash.Cmd_model ->
      Runtime_store.runtime_options m.runtime
      |> List.filter (fun (r : Wire_runtime.runtime_option) ->
             contains_ci ~needle:arg_raw r.id
             || contains_ci ~needle:arg_raw r.provider
             ||
             match r.model with
             | Some mdl -> contains_ci ~needle:arg_raw mdl
             | None -> false)
      |> order_name_matches ~query:arg_raw
           ~name:(fun (r : Wire_runtime.runtime_option) -> r.id)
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

let resolve (m : Model.t) : t =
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
      match Slash.completion_prefix prefix with
      | Slash.Command_word word ->
          let query = String.sub word 1 (String.length word - 1) in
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
      | Slash.Command_argument { command = cmd_tok; argument = arg_raw } -> (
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
            let keepers =
              Fleet_store.filtered_keepers { m.fleet with filter_query = "" }
              |> List.filter (fun (k : Wire_fleet.keeper_summary) ->
                     contains_ci ~needle:after k.name
                     || contains_ci ~needle:after k.company)
              |> order_name_matches ~query:after
                   ~name:(fun (k : Wire_fleet.keeper_summary) -> k.name)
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

let apply (cand : candidate) (m : Model.t) : Model.t =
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
