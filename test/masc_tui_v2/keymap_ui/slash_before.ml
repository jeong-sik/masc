module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
open Masc_tui_keymap.Slash

let theme_names ~sep =
  String.concat sep (List.map Theme.preset_name Theme.all_presets)

let tools_mode_of_string s =
  match String.lowercase_ascii (String.trim s) with
  | "compact" -> Some Tools_compact
  | "results" -> Some Tools_results
  | "full" -> Some Tools_full
  | _ -> None

let keeper_ctl_action_names =
  [
    "boot";
    "up";
    "shutdown";
    "pause";
    "resume";
    "wakeup";
    "reset";
    "clear";
    "checkpoints";
    "purge-preview";
    "purge-apply";
    "delete-history";
    "note";
    "run-next";
  ]

let keeper_ctl_action_of_string s =
  match String.lowercase_ascii (String.trim s) with
  | "boot" -> Some Ctl_boot
  | "up" -> Some Ctl_up
  | "shutdown" -> Some Ctl_shutdown
  | "pause" -> Some Ctl_pause
  | "resume" -> Some Ctl_resume
  | "wakeup" -> Some Ctl_wakeup
  | "reset" -> Some Ctl_reset
  | "clear" -> Some Ctl_clear
  | "checkpoints" -> Some Ctl_checkpoints
  | "purge-preview" -> Some Ctl_purge_preview
  | "purge-apply" -> Some Ctl_purge_apply
  | "delete-history" -> Some Ctl_delete_history
  | "note" -> Some Ctl_note
  | "run-next" -> Some Ctl_run_next
  | _ -> None

let no_arg cmd value rest =
  match rest with
  | None -> Ok value
  | Some arg -> Error (Unexpected_argument { command = cmd; arg })

let split_first_token trimmed =
  let len = String.length trimmed in
  let rec find_ws i =
    if i >= len then len
    else
      match trimmed.[i] with
      | ' ' | '\t' | '\n' | '\r' -> i
      | _ -> find_ws (i + 1)
  in
  let ws = find_ws 0 in
  let first = String.sub trimmed 0 ws in
  let arg =
    if ws >= len then None
    else
      let rest = String.trim (String.sub trimmed ws (len - ws)) in
      if String.length rest = 0 then None else Some rest
  in
  (first, arg)

let split_command_and_arg trimmed =
  let first, arg = split_first_token trimmed in
  (String.lowercase_ascii first, arg)

(* The commands [parse] accepts and [all] does not list. This is the one place
   that names them; [parse] and [filter] both go through it. *)
type unlisted_word = Score_word

let unlisted_word_of_command = function
  | "/score" -> Some Score_word
  | _ -> None

let parse_music ~cmd arg =
  match arg with
  | None -> Ok (Music Music_workbench)
  | Some raw_arg -> (
      match split_command_and_arg raw_arg with
      | "open", Some path -> Ok (Music (Music_open_file path))
      | "midi", Some path -> Ok (Music (Music_import_midi path))
      | _ ->
          Error
            (Invalid_argument
               {
                 command = cmd;
                 expected =
                   Say.make ~ko:"인자 없음 | open <파일 경로> | midi <파일 경로>"
                     ~en:"no argument | open <file path> | midi <file path>";
                 got = raw_arg;
               }))

(* Digits only: int_of_string_opt would also take 0x10 and 1_0. *)
let positive_int_of_string raw =
  let digits = String.trim raw in
  if
    String.length digits > 0
    && String.for_all (function '0' .. '9' -> true | _ -> false) digits
  then
    match int_of_string_opt digits with
    | Some n when n > 0 -> Some n
    | Some _ | None -> None
  else None

let parse_score ~cmd arg =
  match arg with
  | None -> Ok (Score 1)
  | Some raw_arg -> (
      match positive_int_of_string raw_arg with
      | Some index -> Ok (Score index)
      | None ->
          Error
            (Invalid_argument
               {
                 command = cmd;
                 expected =
                   Say.make ~ko:"1 이상의 정수 (최신순)"
                     ~en:"positive integer (newest first)";
                 got = raw_arg;
               }))

let parse raw =
  let trimmed = String.trim raw in
  if String.length trimmed = 0 || not (Char.equal trimmed.[0] '/') then
    Error Not_a_slash_command
  else if String.length trimmed = 1 then Error Empty_command
  else
    let cmd, arg = split_command_and_arg trimmed in
    match cmd with
    | "/pulse" -> no_arg cmd Pulse arg
    | "/work" -> no_arg cmd Work arg
    | "/knowledge" -> no_arg cmd Knowledge arg
    | "/keepers" -> no_arg cmd Keepers arg
    | "/runtime" -> no_arg cmd Runtime arg
    | "/infra" -> no_arg cmd Infra arg
    | "/keeper" -> Ok (Keeper arg)
    | "/model" -> no_arg cmd Model arg
    | "/config" -> Ok (Config arg)
    | "/incidents" -> no_arg cmd Incidents arg
    | "/jump" -> no_arg cmd Jump arg
    | "/voice" -> no_arg cmd Voice arg
    | "/discord-reply" -> no_arg cmd Discord_reply arg
    | "/btw" -> (
        match arg with
        | Some q -> Ok (Btw q)
        | None ->
            Error
              (Invalid_argument
                 {
                   command = cmd;
                   expected = Say.make ~ko:"비어 있지 않은 질문" ~en:"non-empty question";
                   got = "";
                 }))
    | "/wake" -> Ok (Wake arg)
    | "/up" | "/boot" -> Ok (Up arg)
    | "/resume" -> Ok (Resume arg)
    | "/pause" -> Ok (Pause arg)
    | "/down" -> Ok (Down arg)
    | "/queue" -> no_arg cmd Queue arg
    | "/context" -> no_arg cmd Context arg
    | "/ctl" -> (
        match arg with
        | None ->
            Error
              (Invalid_argument
                 {
                   command = cmd;
                   expected =
                     Say.make
                       ~ko:"boot|up|shutdown|pause|resume|wakeup|reset|clear|checkpoints|purge-preview|purge-apply|delete-history|note|run-next"
                       ~en:"boot|up|shutdown|pause|resume|wakeup|reset|clear|checkpoints|purge-preview|purge-apply|delete-history|note|run-next";
                   got = "";
                 })
        | Some raw_arg -> (
            let act_raw, target = split_command_and_arg raw_arg in
            match keeper_ctl_action_of_string act_raw with
            | Some action -> Ok (Ctl { action; target })
            | None ->
                Error
                  (Invalid_argument
                     {
                       command = cmd;
                       expected =
                         Say.make
                           ~ko:"boot|up|shutdown|pause|resume|wakeup|reset|clear|checkpoints|purge-preview|purge-apply|delete-history|note|run-next"
                           ~en:"boot|up|shutdown|pause|resume|wakeup|reset|clear|checkpoints|purge-preview|purge-apply|delete-history|note|run-next";
                       got = act_raw;
                     })))
    | "/gate" -> (
        let valid_gate_mode s =
          match String.lowercase_ascii (String.trim s) with
          | ("manual" | "auto_judge" | "always_allow") as m -> Some m
          | _ -> None
        in
        let valid_keeper_mode s =
          match String.lowercase_ascii (String.trim s) with
          | ("auto" | "yolo") as m -> Some m
          | _ -> None
        in
        let invalid ~expected got =
          Error (Invalid_argument { command = cmd; expected; got })
        in
        match arg with
        | None ->
            invalid
              ~expected:
                (Say.literal
                   "mode|external-mode|del-rule|approve-always|retry|keeper-mode|ack-uncertain|restore-late")
              ""
        | Some raw_arg -> (
            let sub_raw, rest = split_command_and_arg raw_arg in
            let sub = String.lowercase_ascii sub_raw in
            let require_single_token ~cmd_label value =
              let first, extra = split_first_token value in
              match extra with
              | None -> Ok first
              | Some tok ->
                  Error (Unexpected_argument { command = cmd_label; arg = tok })
            in
            match (sub, rest) with
            | "mode", Some m -> (
                match valid_gate_mode m with
                | Some mode -> Ok (Gate (Gate_mode_set mode))
                | None ->
                    invalid
                      ~expected:(Say.literal "manual | auto_judge | always_allow")
                      m)
            | "mode", None ->
                invalid
                  ~expected:(Say.literal "manual | auto_judge | always_allow")
                  ""
            | "external-mode", Some m -> (
                match valid_gate_mode m with
                | Some mode -> Ok (Gate (Gate_external_mode_set mode))
                | None ->
                    invalid
                      ~expected:(Say.literal "manual | auto_judge | always_allow")
                      m)
            | "external-mode", None ->
                invalid
                  ~expected:(Say.literal "manual | auto_judge | always_allow")
                  ""
            | "del-rule", Some rid_raw -> (
                match require_single_token ~cmd_label:"/gate del-rule" rid_raw with
                | Ok rid -> Ok (Gate (Gate_rule_delete rid))
                | Error _ as err -> err)
            | "del-rule", None ->
                invalid ~expected:(Say.literal "<rule_id>") ""
            | "approve-always", Some aid_raw -> (
                match
                  require_single_token ~cmd_label:"/gate approve-always" aid_raw
                with
                | Ok aid -> Ok (Gate (Gate_approve_always aid))
                | Error _ as err -> err)
            | "approve-always", None ->
                invalid ~expected:(Say.literal "<approval_id>") ""
            | "retry", Some aid_raw -> (
                match require_single_token ~cmd_label:"/gate retry" aid_raw with
                | Ok aid -> Ok (Gate (Gate_retry aid))
                | Error _ as err -> err)
            | "retry", None ->
                invalid ~expected:(Say.literal "<approval_id>") ""
            | "keeper-mode", Some km_arg -> (
                let k, m_opt = split_first_token km_arg in
                match m_opt with
                | Some m -> (
                    match valid_keeper_mode m with
                    | Some mode ->
                        Ok (Gate (Gate_keeper_mode_set { keeper = k; mode }))
                    | None ->
                        invalid ~expected:(Say.literal "auto | yolo") m)
                | None ->
                    invalid ~expected:(Say.literal "<keeper> <auto|yolo>") km_arg)
            | "keeper-mode", None ->
                invalid ~expected:(Say.literal "<keeper> <auto|yolo>") ""
            | "ack-uncertain", Some ack_arg -> (
                let k, cid_opt = split_first_token ack_arg in
                match cid_opt with
                | Some cid_raw -> (
                    match
                      require_single_token ~cmd_label:"/gate ack-uncertain"
                        cid_raw
                    with
                    | Ok cid ->
                        Ok
                          (Gate
                             (Gate_ack_uncertain { keeper = k; consume_id = cid }))
                    | Error _ as err -> err)
                | None ->
                    invalid ~expected:(Say.literal "<keeper> <consume_id>")
                      ack_arg)
            | "ack-uncertain", None ->
                invalid ~expected:(Say.literal "<keeper> <consume_id>") ""
            | "restore-late", None -> Ok (Gate Gate_restore_late)
            | "restore-late", Some extra ->
                Error (Unexpected_argument { command = "/gate restore-late"; arg = extra })
            | other, _ ->
                invalid
                  ~expected:
                    (Say.literal
                       "mode|external-mode|del-rule|approve-always|retry|keeper-mode|ack-uncertain|restore-late")
                  other))
    | "/exec" -> (
        match arg with
        | None ->
            Error
              (Invalid_argument
                 {
                   command = cmd;
                   expected = Say.literal "<tool_name> [json_args]";
                   got = "";
                 })
        | Some raw_arg ->
            let tool_name, args_json = split_first_token raw_arg in
            Ok (Exec { tool_name; args_json }))
    | "/skill" -> (
        let invalid ~expected got =
          Error (Invalid_argument { command = cmd; expected; got })
        in
        match arg with
        | None ->
            invalid ~expected:(Say.literal "refresh|new|read|edit|delete") ""
        | Some raw_arg -> (
            let sub_raw, rest = split_command_and_arg raw_arg in
            let sub = String.lowercase_ascii sub_raw in
            match (sub, rest) with
            | "refresh", None -> Ok (Skill Skill_refresh)
            | "refresh", Some extra ->
                Error
                  (Unexpected_argument { command = "/skill refresh"; arg = extra })
            | "new", None -> Ok (Skill Skill_new)
            | "new", Some extra ->
                Error (Unexpected_argument { command = "/skill new"; arg = extra })
            | "read", Some r -> Ok (Skill (Skill_read r))
            | "read", None -> invalid ~expected:(Say.literal "<skill_ref>") ""
            | "edit", Some r -> Ok (Skill (Skill_edit r))
            | "edit", None -> invalid ~expected:(Say.literal "<skill_ref>") ""
            | "delete", Some r -> Ok (Skill (Skill_delete r))
            | "delete", None -> invalid ~expected:(Say.literal "<skill_ref>") ""
            | other, _ ->
                invalid ~expected:(Say.literal "refresh|new|read|edit|delete")
                  other))
    | "/prompt" -> (
        let invalid ~expected got =
          Error (Invalid_argument { command = cmd; expected; got })
        in
        match arg with
        | None ->
            invalid ~expected:(Say.literal "set|clear") ""
        | Some raw_arg -> (
            let sub_raw, rest = split_command_and_arg raw_arg in
            let sub = String.lowercase_ascii sub_raw in
            match (sub, rest) with
            | "set", Some a ->
                let k, v = split_first_token a in
                Ok (Prompt (Prompt_set { key = k; value = v }))
            | "set", None ->
                invalid ~expected:(Say.literal "<key> [value]") ""
            | "clear", Some a -> (
                let k, extra = split_first_token a in
                match extra with
                | None -> Ok (Prompt (Prompt_clear k))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/prompt clear"; arg = tok }))
            | "clear", None -> invalid ~expected:(Say.literal "<key>") ""
            | other, _ ->
                invalid ~expected:(Say.literal "set|clear") other))
    | "/preset" -> (
        let invalid ~expected got =
          Error (Invalid_argument { command = cmd; expected; got })
        in
        match arg with
        | None -> Ok (Preset Preset_list)
        | Some raw_arg -> (
            let sub_raw, rest = split_command_and_arg raw_arg in
            let sub = String.lowercase_ascii sub_raw in
            match (sub, rest) with
            | "list", None -> Ok (Preset Preset_list)
            | "list", Some extra ->
                Error
                  (Unexpected_argument { command = "/preset list"; arg = extra })
            | "show", Some a -> (
                let name, extra = split_first_token a in
                match extra with
                | None -> Ok (Preset (Preset_show name))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/preset show"; arg = tok }))
            | "show", None -> invalid ~expected:(Say.literal "<name>") ""
            | "save", Some a ->
                let name, desc_opt = split_first_token a in
                Ok
                  (Preset
                     (Preset_save
                        { name; description = Option.value desc_opt ~default:"" }))
            | "save", None ->
                invalid ~expected:(Say.literal "<name> [description]") ""
            | "create", None ->
                Ok (Preset (Preset_create { name = None; description = "" }))
            | "create", Some a ->
                let name, desc_opt = split_first_token a in
                Ok
                  (Preset
                     (Preset_create
                        {
                          name = Some name;
                          description = Option.value desc_opt ~default:"";
                        }))
            | "restore", Some a -> (
                let name, extra = split_first_token a in
                match extra with
                | None -> Ok (Preset (Preset_restore name))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/preset restore"; arg = tok }))
            | "restore", None -> invalid ~expected:(Say.literal "<name>") ""
            | "delete", Some a -> (
                let name, extra = split_first_token a in
                match extra with
                | None -> Ok (Preset (Preset_delete name))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/preset delete"; arg = tok }))
            | "delete", None -> invalid ~expected:(Say.literal "<name>") ""
            | other, _ ->
                invalid
                  ~expected:(Say.literal "list|show|save|create|restore|delete")
                  other))
    | "/addon" -> (
        let invalid ~expected got =
          Error (Invalid_argument { command = cmd; expected; got })
        in
        let split_csv s =
          String.split_on_char ',' s
          |> List.map String.trim
          |> List.filter (fun x -> not (String.equal x ""))
        in
        match arg with
        | None ->
            invalid
              ~expected:
                (Say.literal
                   "attach|detach|observe|retain|act|evidence|decl-read|decl-new|slice|asks|answer|operator|status")
              ""
        | Some raw_arg -> (
            let sub_raw, rest = split_command_and_arg raw_arg in
            let sub = String.lowercase_ascii sub_raw in
            match (sub, rest) with
            | "attach", Some a ->
                let manifest_path, r1 = split_first_token a in
                let run_id, binding_json =
                  match r1 with
                  | None -> ("operator-run", None)
                  | Some s1 -> split_first_token s1
                in
                Ok
                  (Addon
                     (Addon_attach { manifest_path; run_id; binding_json }))
            | "attach", None ->
                invalid
                  ~expected:
                    (Say.literal "<manifest_path> [run_id] [binding_json]")
                  ""
            | "detach", Some a -> (
                let id, extra = split_first_token a in
                match extra with
                | None -> Ok (Addon (Addon_detach id))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/addon detach"; arg = tok }))
            | "detach", None -> invalid ~expected:(Say.literal "<instance_id>") ""
            | "observe", Some a -> (
                let id, extra = split_first_token a in
                match extra with
                | None -> Ok (Addon (Addon_observe id))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/addon observe"; arg = tok }))
            | "observe", None ->
                invalid ~expected:(Say.literal "<instance_id>") ""
            | "retain", Some a -> (
                let id, extra = split_first_token a in
                match extra with
                | None -> Ok (Addon (Addon_retain id))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/addon retain"; arg = tok }))
            | "retain", None -> invalid ~expected:(Say.literal "<instance_id>") ""
            | "act", Some a ->
                let instance_id, action_json = split_first_token a in
                Ok (Addon (Addon_act { instance_id; action_json }))
            | "act", None ->
                invalid ~expected:(Say.literal "<instance_id> [action_json]") ""
            | "evidence", Some a -> (
                let instance_id, r1 = split_first_token a in
                match r1 with
                | Some s1 ->
                    let rows_s, keeper_raw = split_first_token s1 in
                    let row_ids = split_csv rows_s in
                    if row_ids = [] then
                      invalid
                        ~expected:
                          (Say.literal "<instance_id> <row1,row2> [keeper]")
                        a
                    else (
                      match keeper_raw with
                      | None ->
                          Ok
                            (Addon
                               (Addon_evidence
                                  { instance_id; row_ids; keeper_name = None }))
                      | Some kr -> (
                          let kp, extra = split_first_token kr in
                          match extra with
                          | None ->
                              Ok
                                (Addon
                                   (Addon_evidence
                                      {
                                        instance_id;
                                        row_ids;
                                        keeper_name = Some kp;
                                      }))
                          | Some tok ->
                              Error
                                (Unexpected_argument
                                   { command = "/addon evidence"; arg = tok })))
                | None ->
                    invalid
                      ~expected:
                        (Say.literal "<instance_id> <row1,row2> [keeper]")
                      a)
            | "evidence", None ->
                invalid
                  ~expected:(Say.literal "<instance_id> <row1,row2> [keeper]")
                  ""
            | "decl-read", Some a -> Ok (Addon (Addon_decl_read a))
            | "decl-read", None ->
                invalid ~expected:(Say.literal "<source_path>") ""
            | "decl-new", Some a -> (
                let fn, extra = split_first_token a in
                match extra with
                | None -> Ok (Addon (Addon_decl_new fn))
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/addon decl-new"; arg = tok }))
            | "decl-new", None ->
                invalid ~expected:(Say.literal "<file_name.toml>") ""
            | "slice", None ->
                Ok (Addon (Addon_slice { run_id = None; lane_id = None }))
            | "slice", Some a -> (
                let lane_id, run_raw = split_first_token a in
                match run_raw with
                | None ->
                    Ok
                      (Addon
                         (Addon_slice
                            { run_id = None; lane_id = Some lane_id }))
                | Some rr -> (
                    let rid, extra = split_first_token rr in
                    match extra with
                    | None ->
                        Ok
                          (Addon
                             (Addon_slice
                                { run_id = Some rid; lane_id = Some lane_id }))
                    | Some tok ->
                        Error
                          (Unexpected_argument
                             { command = "/addon slice"; arg = tok })))
            | "asks", None -> Ok (Addon (Addon_asks { include_resolved = false }))
            | "asks", Some a -> (
                match String.lowercase_ascii (String.trim a) with
                | "all" | "true" ->
                    Ok (Addon (Addon_asks { include_resolved = true }))
                | "open" | "false" ->
                    Ok (Addon (Addon_asks { include_resolved = false }))
                | other -> invalid ~expected:(Say.literal "open|all") other)
            | "answer", Some a -> (
                let declaration_id, r1 = split_first_token a in
                match r1 with
                | Some s1 -> (
                    let ask_id, r2 = split_first_token s1 in
                    match r2 with
                    | Some answers_json ->
                        Ok
                          (Addon
                             (Addon_ask_answer
                                { declaration_id; ask_id; answers_json }))
                    | None ->
                        invalid
                          ~expected:
                            (Say.literal
                               "<declaration_id> <ask_id> <answers_json>")
                          a)
                | None ->
                    invalid
                      ~expected:
                        (Say.literal "<declaration_id> <ask_id> <answers_json>")
                      a)
            | "answer", None ->
                invalid
                  ~expected:
                    (Say.literal "<declaration_id> <ask_id> <answers_json>")
                  ""
            | "operator", Some a ->
                let instance_id, args_json = split_first_token a in
                Ok (Addon (Addon_operator { instance_id; args_json }))
            | "operator", None ->
                invalid ~expected:(Say.literal "<instance_id> [args_json]") ""
            | "status", Some a -> (
                let instance_id, r1 = split_first_token a in
                match r1 with
                | Some s1 -> (
                    let request_id, extra = split_first_token s1 in
                    match extra with
                    | None ->
                        Ok (Addon (Addon_status { instance_id; request_id }))
                    | Some tok ->
                        Error
                          (Unexpected_argument
                             { command = "/addon status"; arg = tok }))
                | None ->
                    invalid
                      ~expected:(Say.literal "<instance_id> <request_id>")
                      a)
            | "status", None ->
                invalid ~expected:(Say.literal "<instance_id> <request_id>") ""
            | other, _ ->
                invalid
                  ~expected:
                    (Say.literal
                       "attach|detach|observe|retain|act|evidence|decl-read|decl-new|slice|asks|answer|operator|status")
                  other))
    | "/browser" -> (
        let invalid ~expected got =
          Error (Invalid_argument { command = cmd; expected; got })
        in
        match arg with
        | None ->
            invalid ~expected:(Say.literal "scene|screenshot|interact|command")
              ""
        | Some raw_arg -> (
            let sub_raw, rest = split_command_and_arg raw_arg in
            let sub = String.lowercase_ascii sub_raw in
            match (sub, rest) with
            | "scene", None ->
                Ok
                  (Browser
                     (Browser_scene
                        { tab_id = None; view = `Content }))
            | "scene", Some a -> (
                let first, second = split_first_token a in
                match String.lowercase_ascii first with
                | "content" -> (
                    match second with
                    | None ->
                        Ok
                          (Browser
                             (Browser_scene
                                {
                                  tab_id = None;
                                  view = `Content;
                                }))
                    | Some tok ->
                        Error
                          (Unexpected_argument
                             { command = "/browser scene"; arg = tok }))
                | "regions" -> (
                    match second with
                    | None ->
                        Ok
                          (Browser
                             (Browser_scene
                                {
                                  tab_id = None;
                                  view = `Regions;
                                }))
                    | Some tok ->
                        Error
                          (Unexpected_argument
                             { command = "/browser scene"; arg = tok }))
                | _ -> (
                    match int_of_string_opt first with
                    | Some tid -> (
                        match second with
                        | None ->
                            Ok
                              (Browser
                                 (Browser_scene
                                    {
                                      tab_id = Some tid;
                                      view = `Content;
                                    }))
                        | Some v -> (
                            let v_tok, extra = split_first_token v in
                            match extra with
                            | Some tok ->
                                Error
                                  (Unexpected_argument
                                     { command = "/browser scene"; arg = tok })
                            | None -> (
                                match String.lowercase_ascii v_tok with
                                | "content" ->
                                    Ok
                                      (Browser
                                         (Browser_scene
                                            {
                                              tab_id = Some tid;
                                              view = `Content;
                                            }))
                                | "regions" ->
                                    Ok
                                      (Browser
                                         (Browser_scene
                                            {
                                              tab_id = Some tid;
                                              view = `Regions;
                                            }))
                                | other ->
                                    invalid
                                      ~expected:(Say.literal "content|regions")
                                      other)))
                    | None ->
                        invalid
                          ~expected:
                            (Say.literal "[tab_id] [content|regions]")
                          first))
            | "screenshot", None ->
                Ok
                  (Browser
                     (Browser_screenshot { tab_id = None }))
            | "screenshot", Some a -> (
                let tid_s, extra = split_first_token a in
                match extra with
                | Some tok ->
                    Error
                      (Unexpected_argument
                         { command = "/browser screenshot"; arg = tok })
                | None -> (
                    match int_of_string_opt tid_s with
                    | Some tid ->
                        Ok
                          (Browser
                             (Browser_screenshot
                                { tab_id = Some tid }))
                    | None -> invalid ~expected:(Say.literal "<tab_id>") tid_s))
            | "interact", None ->
                Ok
                  (Browser
                     (Browser_interact
                        {
                          tab_id = None;
                          action = None;
                          selector = None;
                          text = None;
                        }))
            | "interact", Some a ->
                let act, r1 = split_first_token a in
                let selector, text =
                  match r1 with
                  | None -> (None, None)
                  | Some s1 ->
                      let sel, txt = split_first_token s1 in
                      (Some sel, txt)
                in
                Ok
                  (Browser
                     (Browser_interact
                        {
                          tab_id = None;
                          action = Some (String.lowercase_ascii act);
                          selector;
                          text;
                        }))
            | "command", Some a -> Ok (Browser (Browser_command a))
            | "command", None ->
                invalid ~expected:(Say.literal "<json_object>") ""
            | other, _ ->
                invalid
                  ~expected:(Say.literal "scene|screenshot|interact|command")
                  other))
    | "/tools" -> (
        match arg with
        | None -> Ok (Tools None)
        | Some raw_mode -> (
            match tools_mode_of_string raw_mode with
            | Some mode -> Ok (Tools (Some mode))
            | None ->
                Error
                  (Invalid_argument
                     {
                       command = cmd;
                       expected =
                         Say.make ~ko:"compact | results | full"
                           ~en:"compact | results | full";
                       got = raw_mode;
                     })))
    | "/clear" -> no_arg cmd Clear arg
    | "/theme" -> (
        match arg with
        | None -> Ok (Theme None)
        | Some raw_theme -> (
            match Theme.preset_of_name raw_theme with
            | Some preset -> Ok (Theme (Some preset))
            | None ->
                Error
                  (Invalid_argument
                     {
                       command = cmd;
                       expected =
                         (let names = theme_names ~sep:" | " in
                          Say.make ~ko:names ~en:names);
                       got = raw_theme;
                     })))
    | "/lang" -> (
        match arg with
        | None -> Ok (Lang None)
        | Some raw_lang -> (
            match Say.lang_of_code raw_lang with
            | Some lang -> Ok (Lang (Some lang))
            | None ->
                Error
                  (Invalid_argument
                     {
                       command = cmd;
                       expected = Say.make ~ko:"ko | en" ~en:"ko | en";
                       got = raw_lang;
                     })))
    | "/account" -> no_arg cmd Account arg
    | "/help" -> no_arg cmd Help arg
    | "/restart" -> no_arg cmd Restart arg
    | "/quit" -> no_arg cmd Quit arg
    | "/attach" -> (
        match arg with
        | Some path when not (String.equal (String.trim path) "") ->
            Ok (Attach (String.trim path))
        | Some _ | None ->
            Error
              (Invalid_argument
                 {
                   command = cmd;
                   expected = Say.make ~ko:"<파일 경로>" ~en:"<file path>";
                   got = "";
                 }))
    | "/detach" -> (
        match arg with
        | None -> Ok (Detach `Last)
        | Some raw -> (
            let low = String.lowercase_ascii (String.trim raw) in
            if String.equal low "" || String.equal low "last" then
              Ok (Detach `Last)
            else if String.equal low "all" then Ok (Detach `All)
            else
              match int_of_string_opt low with
              | Some n when n >= 1 -> Ok (Detach (`Index n))
              | Some _ | None ->
                  Error
                    (Invalid_argument
                       {
                         command = cmd;
                         expected =
                           Say.make ~ko:"all | <1부터 시작하는 번호>"
                             ~en:"all | <1-based index>";
                         got = raw;
                       })))
    | "/paste-image" | "/paste-img" -> no_arg cmd Paste_image arg
    | "/play" -> Ok (Play arg)
    | "/stop" -> no_arg cmd Stop arg
    | "/page" -> (
        let invalid got =
          Error
            (Invalid_argument
               {
                 command = cmd;
                 expected =
                   Say.make ~ko:"<1 이상의 쪽 번호> [번호|ID|파일명]"
                     ~en:"<page >= 1> [index|att_id|name]";
                 got;
               })
        in
        match arg with
        | None -> invalid ""
        | Some raw -> (
            let trimmed = String.trim raw in
            if String.equal trimmed "" then invalid ""
            else
              let len = String.length trimmed in
              let split_at =
                let rec scan i =
                  if i >= len then len
                  else if
                    Char.equal trimmed.[i] ' ' || Char.equal trimmed.[i] '\t'
                  then i
                  else scan (i + 1)
                in
                scan 0
              in
              let page_tok = String.sub trimmed 0 split_at in
              let target =
                if split_at >= len then None
                else
                  let rest =
                    String.trim (String.sub trimmed split_at (len - split_at))
                  in
                  if String.equal rest "" then None else Some rest
              in
              match int_of_string_opt page_tok with
              | Some page
                when page >= 1 && String.equal (Int.to_string page) page_tok ->
                  Ok (Page { page; target })
              | Some _ | None -> invalid raw))
    | "/music" -> parse_music ~cmd arg
    | other -> (
        match unlisted_word_of_command other with
        | Some Score_word -> parse_score ~cmd arg
        | None -> Error (Unknown_command other))

