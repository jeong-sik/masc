module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme

type command_id =
  | Cmd_pulse
  | Cmd_work
  | Cmd_knowledge
  | Cmd_keepers
  | Cmd_runtime
  | Cmd_infra
  | Cmd_keeper
  | Cmd_model
  | Cmd_config
  | Cmd_incidents
  | Cmd_jump
  | Cmd_voice
  | Cmd_attach
  | Cmd_detach
  | Cmd_paste_image
  | Cmd_play
  | Cmd_stop
  | Cmd_page
  | Cmd_music
  | Cmd_btw
  | Cmd_discord_reply
  | Cmd_wake
  | Cmd_up
  | Cmd_resume
  | Cmd_pause
  | Cmd_down
  | Cmd_queue
  | Cmd_context
  | Cmd_ctl
  | Cmd_gate
  | Cmd_exec
  | Cmd_skill
  | Cmd_prompt
  | Cmd_preset
  | Cmd_addon
  | Cmd_browser
  | Cmd_tools
  | Cmd_clear
  | Cmd_theme
  | Cmd_lang
  | Cmd_account
  | Cmd_help
  | Cmd_restart
  | Cmd_quit

type tools_mode =
  | Tools_compact
  | Tools_results
  | Tools_full

type keeper_ctl_action =
  | Ctl_boot
  | Ctl_up
  | Ctl_shutdown
  | Ctl_pause
  | Ctl_resume
  | Ctl_wakeup
  | Ctl_reset
  | Ctl_clear
  | Ctl_checkpoints
  | Ctl_purge_preview
  | Ctl_purge_apply
  | Ctl_delete_history
  | Ctl_note
  | Ctl_run_next

type gate_action =
  | Gate_mode_set of string
  | Gate_external_mode_set of string
  | Gate_rule_delete of string
  | Gate_approve_always of string
  | Gate_retry of string
  | Gate_keeper_mode_set of { keeper : string; mode : string }
  | Gate_ack_uncertain of { keeper : string; consume_id : string }
  | Gate_restore_late

type skill_action =
  | Skill_refresh
  | Skill_new
  | Skill_read of string
  | Skill_edit of string
  | Skill_delete of string

type prompt_action =
  | Prompt_set of { key : string; value : string option }
  | Prompt_clear of string

type preset_action =
  | Preset_list
  | Preset_show of string
  | Preset_save of { name : string; description : string }
  | Preset_create of { name : string option; description : string }
  | Preset_restore of string
  | Preset_delete of string

type addon_action =
  | Addon_attach of {
      manifest_path : string;
      run_id : string;
      binding_json : string option;
    }
  | Addon_detach of string
  | Addon_observe of string
  | Addon_retain of string
  | Addon_act of { instance_id : string; action_json : string option }
  | Addon_evidence of {
      instance_id : string;
      row_ids : string list;
      keeper_name : string option;
    }
  | Addon_decl_read of string
  | Addon_decl_new of string
  | Addon_slice of { run_id : string option; lane_id : string option }
  | Addon_asks of { include_resolved : bool }
  | Addon_ask_answer of {
      declaration_id : string;
      ask_id : string;
      answers_json : string;
    }
  | Addon_operator of { instance_id : string; args_json : string option }
  | Addon_status of { instance_id : string; request_id : string }
  | Addon_forget of { instance_id : string; request_id : string }

type browser_action =
  | Browser_scene of {
      tab_id : int option;
      view : [ `Content | `Regions ];
    }
  | Browser_screenshot of { tab_id : int option }
  | Browser_interact of {
      tab_id : int option;
      action : string option;
      selector : string option;
      text : string option;
    }
  | Browser_command of string

type music_action =
  | Music_workbench
  | Music_open_file of string
  | Music_import_midi of string

type parsed =
  | Pulse
  | Work
  | Knowledge
  | Keepers
  | Runtime
  | Infra
  | Keeper of string option
  | Model
  | Config of string option
  | Incidents
  | Jump
  | Voice
  | Attach of string
  | Detach of [ `Last | `All | `Index of int ]
  | Paste_image
  | Play of string option
  | Stop
  | Page of { page : int; target : string option }
  | Btw of string
  | Discord_reply
  | Wake of string option
  | Up of string option
  | Resume of string option
  | Pause of string option
  | Down of string option
  | Queue
  | Context
  | Ctl of { action : keeper_ctl_action; target : string option }
  | Gate of gate_action
  | Exec of { tool_name : string; args_json : string option }
  | Skill of skill_action
  | Prompt of prompt_action
  | Preset of preset_action
  | Addon of addon_action
  | Browser of browser_action
  | Tools of tools_mode option
  | Clear
  | Theme of Theme.preset option
  | Lang of Say.lang option
  | Account
  | Help
  | Restart
  | Quit
  | Music of music_action
  | Score of int

type parse_error =
  | Not_a_slash_command
  | Empty_command
  | Unknown_command of string
  | Unexpected_argument of { command : string; arg : string }
  | Invalid_argument of { command : string; expected : Say.t; got : string }

type spec = {
  id : command_id;
  name : string;
  arg_hint : Say.t option;
  description : Say.t;
}

let equal_command_id (a : command_id) b = a = b
let equal_tools_mode (a : tools_mode) b = a = b

(* How the text after a command is read. The refusals, the hints and the
   completion all take their words from here. *)
type grammar =
  | Argument of parsed Slash_args.reader
  | Subcommands of {
      alone : parsed option;  (** The command with nothing after it. *)
      table : (string * parsed Slash_args.reader) list;
    }
  | Choice of {
      alone : parsed;
      names : string list;
      find : string -> parsed option;
    }

let words = function
  | Argument _ -> []
  | Subcommands { table; _ } -> List.map fst table
  | Choice { names; _ } -> names

open Slash_args

let subcommands ?alone wrap table =
  let wrapped (word, read) = (word, fun arg -> Result.map wrap (read arg)) in
  Subcommands { alone; table = List.map wrapped table }

let file_path = Say.make ~ko:"<파일 경로>" ~en:"<file path>"

(* Digits only: int_of_string_opt would also take 0x10 and 1_0. *)
let positive_int digits =
  if String.for_all (function '0' .. '9' -> true | _ -> false) digits then
    Option.bind (int_of_string_opt digits) (fun n -> if n > 0 then Some n else None)
  else None

let ctl =
  let on_target (word, action) = (word, fun target -> Ok (Ctl { action; target })) in
  subcommands Fun.id
    (List.map on_target
       [
         ("boot", Ctl_boot);
         ("up", Ctl_up);
         ("shutdown", Ctl_shutdown);
         ("pause", Ctl_pause);
         ("resume", Ctl_resume);
         ("wakeup", Ctl_wakeup);
         ("reset", Ctl_reset);
         ("clear", Ctl_clear);
         ("checkpoints", Ctl_checkpoints);
         ("purge-preview", Ctl_purge_preview);
         ("purge-apply", Ctl_purge_apply);
         ("delete-history", Ctl_delete_history);
         ("note", Ctl_note);
         ("run-next", Ctl_run_next);
       ])

let gate_keeper_mode arg =
  match pieces 2 arg with
  | [ keeper; mode ] ->
      one_of [ "auto"; "yolo" ] (fun mode -> Gate_keeper_mode_set { keeper; mode }) (Some mode)
  | _ -> expected (Say.literal "<keeper> <auto|yolo>") arg

let gate_ack_uncertain arg =
  match pieces 3 arg with
  | [ keeper; consume_id ] -> Ok (Gate_ack_uncertain { keeper; consume_id })
  | [ _; _; left_over ] -> Error (Left_over left_over)
  | _ -> expected (Say.literal "<keeper> <consume_id>") arg

let gate =
  let mode make = one_of [ "manual"; "auto_judge"; "always_allow" ] make in
  let approval_id = Say.literal "<approval_id>" in
  subcommands
    (fun action -> Gate action)
    [
      ("mode", mode (fun mode -> Gate_mode_set mode));
      ("external-mode", mode (fun mode -> Gate_external_mode_set mode));
      ("del-rule", word (Say.literal "<rule_id>") (fun id -> Gate_rule_delete id));
      ("approve-always", word approval_id (fun id -> Gate_approve_always id));
      ("retry", word approval_id (fun id -> Gate_retry id));
      ("keeper-mode", gate_keeper_mode);
      ("ack-uncertain", gate_ack_uncertain);
      ("restore-late", nothing Gate_restore_late);
    ]

let skill =
  let skill_ref = Say.literal "<skill_ref>" in
  subcommands
    (fun action -> Skill action)
    [
      ("refresh", nothing Skill_refresh);
      ("new", nothing Skill_new);
      ("read", text skill_ref (fun skill -> Skill_read skill));
      ("edit", text skill_ref (fun skill -> Skill_edit skill));
      ("delete", text skill_ref (fun skill -> Skill_delete skill));
    ]

let prompt =
  subcommands
    (fun action -> Prompt action)
    [
      ( "set"
      , word_and_rest (Say.literal "<key> [value]") (fun key value -> Prompt_set { key; value }) );
      ("clear", word (Say.literal "<key>") (fun key -> Prompt_clear key));
    ]

let preset_create arg =
  let name, description =
    match Option.map first_word arg with
    | None -> (None, None)
    | Some (name, description) -> (Some name, description)
  in
  Ok (Preset_create { name; description = Option.value description ~default:"" })

let preset =
  let name = Say.literal "<name>" in
  subcommands ~alone:(Preset Preset_list)
    (fun action -> Preset action)
    [
      ("list", nothing Preset_list);
      ("show", word name (fun name -> Preset_show name));
      ( "save"
      , word_and_rest (Say.literal "<name> [description]") (fun name description ->
            Preset_save { name; description = Option.value description ~default:"" }) );
      ("create", preset_create);
      ("restore", word name (fun name -> Preset_restore name));
      ("delete", word name (fun name -> Preset_delete name));
    ]

let addon_attach arg =
  let attach ?(run_id = "operator-run") ?binding_json manifest_path =
    Ok (Addon_attach { manifest_path; run_id; binding_json })
  in
  match pieces 3 arg with
  | [ manifest_path ] -> attach manifest_path
  | [ manifest_path; run_id ] -> attach manifest_path ~run_id
  | [ manifest_path; run_id; binding_json ] -> attach manifest_path ~run_id ~binding_json
  | _ -> expected (Say.literal "<manifest_path> [run_id] [binding_json]") arg

let addon_evidence arg =
  let usage = Say.literal "<instance_id> <row1,row2> [keeper]" in
  let evidence instance_id rows keeper_name =
    let named row = not (String.equal row "") in
    match String.split_on_char ',' rows |> List.map String.trim |> List.filter named with
    | [] -> expected usage arg
    | row_ids -> Ok (Addon_evidence { instance_id; row_ids; keeper_name })
  in
  match pieces 4 arg with
  | [ instance_id; rows ] -> evidence instance_id rows None
  | [ instance_id; rows; keeper ] -> evidence instance_id rows (Some keeper)
  | [ _; _; _; left_over ] -> Error (Left_over left_over)
  | _ -> expected usage arg

let addon_slice arg =
  match pieces 3 arg with
  | [ _; _; left_over ] -> Error (Left_over left_over)
  | named -> Ok (Addon_slice { lane_id = List.nth_opt named 0; run_id = List.nth_opt named 1 })

let addon_asks arg =
  match Option.map String.lowercase_ascii arg with
  | None | Some ("open" | "false") -> Ok (Addon_asks { include_resolved = false })
  | Some ("all" | "true") -> Ok (Addon_asks { include_resolved = true })
  | Some _ -> expected (Say.literal "open|all") arg

let addon_answer arg =
  match pieces 3 arg with
  | [ declaration_id; ask_id; answers_json ] ->
      Ok (Addon_ask_answer { declaration_id; ask_id; answers_json })
  | _ -> expected (Say.literal "<declaration_id> <ask_id> <answers_json>") arg

let addon_status arg =
  match pieces 3 arg with
  | [ instance_id; request_id ] -> Ok (Addon_status { instance_id; request_id })
  | [ _; _; left_over ] -> Error (Left_over left_over)
  | _ -> expected (Say.literal "<instance_id> <request_id>") arg

let addon_forget arg =
  match pieces 4 arg with
  | [ instance_id; request_id; "--allow-duplicate" ] -> Ok (Addon_forget { instance_id; request_id })
  | _ -> expected (Say.literal "<instance_id> <request_id> --allow-duplicate") arg

let addon =
  let instance_id = Say.literal "<instance_id>" in
  subcommands
    (fun action -> Addon action)
    [
      ("attach", addon_attach);
      ("detach", word instance_id (fun id -> Addon_detach id));
      ("observe", word instance_id (fun id -> Addon_observe id));
      ("retain", word instance_id (fun id -> Addon_retain id));
      ( "act"
      , word_and_rest (Say.literal "<instance_id> [action_json]") (fun instance_id action_json ->
            Addon_act { instance_id; action_json }) );
      ("evidence", addon_evidence);
      ("decl-read", text (Say.literal "<source_path>") (fun path -> Addon_decl_read path));
      ("decl-new", word (Say.literal "<file_name.toml>") (fun name -> Addon_decl_new name));
      ("slice", addon_slice);
      ("asks", addon_asks);
      ("answer", addon_answer);
      ( "operator"
      , word_and_rest (Say.literal "<instance_id> [args_json]") (fun instance_id args_json ->
            Addon_operator { instance_id; args_json }) );
      ("status", addon_status);
      ("forget", addon_forget);
    ]

let browser_scene arg =
  let scene tab_id view = Ok (Browser_scene { tab_id; view }) in
  let view_of word =
    match String.lowercase_ascii word with
    | "content" -> Some `Content
    | "regions" -> Some `Regions
    | _ -> None
  in
  let refused () = expected (Say.literal "[tab_id] [content|regions]") arg in
  match pieces 3 arg with
  | [] -> scene None `Content
  | [ word ] -> (
      match (view_of word, int_of_string_opt word) with
      | Some view, _ -> scene None view
      | None, Some tab_id -> scene (Some tab_id) `Content
      | None, None -> refused ())
  | [ tab; view ] -> (
      match (int_of_string_opt tab, view_of view) with
      | Some tab_id, Some view -> scene (Some tab_id) view
      | Some _, None | None, _ -> refused ())
  | _ :: _ :: left_over :: _ -> Error (Left_over left_over)

let browser_screenshot arg =
  match pieces 2 arg with
  | [] -> Ok (Browser_screenshot { tab_id = None })
  | [ tab ] -> (
      match int_of_string_opt tab with
      | Some tab_id -> Ok (Browser_screenshot { tab_id = Some tab_id })
      | None -> expected (Say.literal "<tab_id>") arg)
  | _ :: left_over :: _ -> Error (Left_over left_over)

let browser_interact arg =
  let typed = List.nth_opt (pieces 3 arg) in
  Ok
    (Browser_interact
       {
         tab_id = None;
         action = Option.map String.lowercase_ascii (typed 0);
         selector = typed 1;
         text = typed 2;
       })

let browser =
  subcommands
    (fun action -> Browser action)
    [
      ("scene", browser_scene);
      ("screenshot", browser_screenshot);
      ("interact", browser_interact);
      ("command", text (Say.literal "<json_object>") (fun json -> Browser_command json));
    ]

let music =
  subcommands ~alone:(Music Music_workbench)
    (fun action -> Music action)
    [
      ("open", text file_path (fun path -> Music_open_file path));
      ("midi", text file_path (fun path -> Music_import_midi path));
    ]

let tools =
  let modes =
    [ ("compact", Tools_compact); ("results", Tools_results); ("full", Tools_full) ]
  in
  Choice
    {
      alone = Tools None;
      names = List.map fst modes;
      find = (fun name -> List.assoc_opt name modes |> Option.map (fun mode -> Tools (Some mode)));
    }

let theme =
  Choice
    {
      alone = Theme None;
      names = List.map Theme.preset_name Theme.all_presets;
      find = (fun name -> Theme.preset_of_name name |> Option.map (fun p -> Theme (Some p)));
    }

let lang =
  Choice
    {
      alone = Lang None;
      names = List.map Say.lang_code [ Say.Lang_ko; Say.Lang_en ];
      find = (fun code -> Say.lang_of_code code |> Option.map (fun lang -> Lang (Some lang)));
    }

let detach arg =
  match Option.map String.lowercase_ascii arg with
  | None | Some "last" -> Ok (Detach `Last)
  | Some "all" -> Ok (Detach `All)
  | Some number -> (
      match positive_int number with
      | Some n -> Ok (Detach (`Index n))
      | None ->
          let usage =
            Say.make ~ko:"all | <1부터 시작하는 번호>" ~en:"all | <1-based index>"
          in
          expected usage arg)

let page arg =
  let numbered (number, target) =
    Option.map (fun page -> Page { page; target }) (positive_int number)
  in
  match Option.bind (Option.map first_word arg) numbered with
  | Some page -> Ok page
  | None ->
      let usage =
        Say.make ~ko:"<1 이상의 쪽 번호> [번호|ID|파일명]"
          ~en:"<page >= 1> [index|att_id|name]"
      in
      expected usage arg

let score arg =
  match Option.fold arg ~none:(Some 1) ~some:positive_int with
  | Some index -> Ok (Score index)
  | None ->
      let usage =
        Say.make ~ko:"1 이상의 정수 (최신순)" ~en:"positive integer (newest first)"
      in
      expected usage arg

let grammar : command_id -> grammar = function
  | Cmd_pulse -> Argument (nothing Pulse)
  | Cmd_work -> Argument (nothing Work)
  | Cmd_knowledge -> Argument (nothing Knowledge)
  | Cmd_keepers -> Argument (nothing Keepers)
  | Cmd_runtime -> Argument (nothing Runtime)
  | Cmd_infra -> Argument (nothing Infra)
  | Cmd_keeper -> Argument (fun name -> Ok (Keeper name))
  | Cmd_model -> Argument (nothing Model)
  | Cmd_config -> Argument (fun query -> Ok (Config query))
  | Cmd_incidents -> Argument (nothing Incidents)
  | Cmd_jump -> Argument (nothing Jump)
  | Cmd_voice -> Argument (nothing Voice)
  | Cmd_attach -> Argument (text file_path (fun path -> Attach path))
  | Cmd_detach -> Argument detach
  | Cmd_paste_image -> Argument (nothing Paste_image)
  | Cmd_play -> Argument (fun which -> Ok (Play which))
  | Cmd_stop -> Argument (nothing Stop)
  | Cmd_page -> Argument page
  | Cmd_music -> music
  | Cmd_btw ->
      let question = Say.make ~ko:"비어 있지 않은 질문" ~en:"non-empty question" in
      Argument (text question (fun question -> Btw question))
  | Cmd_discord_reply -> Argument (nothing Discord_reply)
  | Cmd_wake -> Argument (fun name -> Ok (Wake name))
  | Cmd_up -> Argument (fun name -> Ok (Up name))
  | Cmd_resume -> Argument (fun name -> Ok (Resume name))
  | Cmd_pause -> Argument (fun name -> Ok (Pause name))
  | Cmd_down -> Argument (fun name -> Ok (Down name))
  | Cmd_queue -> Argument (nothing Queue)
  | Cmd_context -> Argument (nothing Context)
  | Cmd_ctl -> ctl
  | Cmd_gate -> gate
  | Cmd_exec ->
      Argument
        (word_and_rest (Say.literal "<tool_name> [json_args]") (fun tool_name args_json ->
             Exec { tool_name; args_json }))
  | Cmd_skill -> skill
  | Cmd_prompt -> prompt
  | Cmd_preset -> preset
  | Cmd_addon -> addon
  | Cmd_browser -> browser
  | Cmd_tools -> tools
  | Cmd_clear -> Argument (nothing Clear)
  | Cmd_theme -> theme
  | Cmd_lang -> lang
  | Cmd_account -> Argument (nothing Account)
  | Cmd_help -> Argument (nothing Help)
  | Cmd_restart -> Argument (nothing Restart)
  | Cmd_quit -> Argument (nothing Quit)

let mk id name ?arg_hint ~ko ~en () =
  { id; name; arg_hint; description = Say.make ~ko ~en }

(* The words the command accepts first, then what goes after them. *)
let subcommand_hint id after =
  Say.map (fun after -> "<" ^ String.concat "|" (words (grammar id)) ^ "> " ^ after) after

let choice_hint id = Say.literal ("[" ^ String.concat "|" (words (grammar id)) ^ "]")

let all : spec list =
  [
    mk Cmd_pulse "/pulse" ~ko:"Pulse 화면 열기" ~en:"Jump to Pulse cockpit" ();
    mk Cmd_work "/work" ~ko:"작업(Goal·Task·승인·Candle) 열기"
      ~en:"Jump to Work workspace" ();
    mk Cmd_knowledge "/knowledge" ~ko:"지식(Board·Wiki·기억 Diff) 열기"
      ~en:"Jump to Knowledge workspace" ();
    mk Cmd_keepers "/keepers" ~ko:"Keeper 플릿 및 실시간 대화 열기"
      ~en:"Jump to Keepers workspace" ();
    mk Cmd_runtime "/runtime" ~ko:"런타임(모델·비용·도구·Add-on) 열기"
      ~en:"Jump to Runtime workspace" ();
    mk Cmd_infra "/infra" ~ko:"인프라(샌드박스·리포·로그) 열기"
      ~en:"Jump to Infra workspace" ();
    mk Cmd_keeper "/keeper"
      ~arg_hint:(Say.make ~ko:"[이름]" ~en:"[name]")
      ~ko:"Keeper 전환기 열기 또는 지정 Keeper로 바로 진입"
      ~en:"Open Keeper switcher or jump to named keeper" ();
    mk Cmd_model "/model"
      ~ko:"모델 화면 열기 (Keeper를 보고 있으면 그 Keeper의 모델)"
      ~en:"Open Models (of the Keeper on screen, when there is one)" ();
    mk Cmd_config "/config"
      ~arg_hint:(Say.make ~ko:"[검색어]" ~en:"[query]")
      ~ko:"설정 열기"
      ~en:"Open Settings" ();
    mk Cmd_incidents "/incidents" ~ko:"과거 장애·진단 이력 서랍 열기"
      ~en:"Open Historical Incidents drawer" ();
    mk Cmd_jump "/jump" ~ko:"가장 긴급한 대기/차단 항목으로 점프"
      ~en:"Teleport to highest-priority blocked item" ();
    mk Cmd_voice "/voice" ~ko:"음성 입력(PTT) 토글"
      ~en:"Toggle Voice Push-to-Talk" ();
    mk Cmd_attach "/attach"
      ~arg_hint:(Say.make ~ko:"<경로>" ~en:"<path>")
      ~ko:"로컬 이미지·문서(PDF·HWP·Office)·오디오·MIDI·비디오 파일 첨부"
      ~en:"Attach a local image, document (PDF/HWP/Office), audio, MIDI, or video file" ();
    mk Cmd_detach "/detach"
      ~arg_hint:(Say.make ~ko:"[번호|all]" ~en:"[index|all]")
      ~ko:"작성 중인 첨부 제거"
      ~en:"Remove draft attachment(s)" ();
    mk Cmd_paste_image "/paste-image"
      ~ko:"클립보드 이미지 첨부 (Ctrl+V)"
      ~en:"Attach image from system clipboard (Ctrl+V)" ();
    mk Cmd_play "/play"
      ~arg_hint:(Say.make ~ko:"[번호|ID|경로]" ~en:"[index|att_id|path]")
      ~ko:"대화 오디오·MIDI·비디오 첨부 또는 로컬 파일 재생"
      ~en:"Play latest chat audio/MIDI/video attachment or local media file" ();
    mk Cmd_stop "/stop"
      ~ko:"재생 중인 오디오·MIDI 중지"
      ~en:"Stop active audio/MIDI playback" ();
    mk Cmd_page "/page"
      ~arg_hint:(Say.make ~ko:"<쪽> [번호|ID|파일명]" ~en:"<page> [index|att_id|name]")
      ~ko:"대화 문서 미리보기 페이지 전환"
      ~en:"Switch rendered page of a chat document preview" ();
    mk Cmd_music "/music"
      ~arg_hint:(Say.make ~ko:"[open|midi <경로>]" ~en:"[open|midi <path>]")
      ~ko:"이 작업 공간의 Music Studio Lane에서 프로젝트나 악보 열기"
      ~en:"Open the workspace Music Studio Lane, a score or MIDI file" ();
    mk Cmd_discord_reply "/discord-reply"
      ~ko:"Keeper 대화에서 Discord 원본을 선택해 답장"
      ~en:"Select a Discord message in Keeper chat and reply" ();
    mk Cmd_btw "/btw"
      ~arg_hint:(Say.make ~ko:"<질문>" ~en:"<question>")
      ~ko:"현재 대화 흐름에 영향을 주지 않는 일회성 질문"
      ~en:"Ask an ephemeral side-query without polluting thread" ();
    mk Cmd_wake "/wake"
      ~arg_hint:(Say.make ~ko:"[이름]" ~en:"[name]")
      ~ko:"Keeper 깨우기 · 온라인 전환 · 일시정지 해제"
      ~en:"Wake, bring online, or resume a keeper" ();
    mk Cmd_up "/up"
      ~arg_hint:(Say.make ~ko:"[이름]" ~en:"[name]")
      ~ko:"Keeper 온라인 부팅 (/boot 별칭 · 일시정지 시 자동 재개)"
      ~en:"Bring keeper online (alias /boot; auto-resumes if paused)" ();
    mk Cmd_resume "/resume"
      ~arg_hint:(Say.make ~ko:"[이름]" ~en:"[name]")
      ~ko:"일시정지·중지된 Keeper 재개"
      ~en:"Resume a paused or stopped keeper" ();
    mk Cmd_pause "/pause"
      ~arg_hint:(Say.make ~ko:"[이름]" ~en:"[name]")
      ~ko:"Keeper 일시정지"
      ~en:"Pause a keeper" ();
    mk Cmd_down "/down"
      ~arg_hint:(Say.make ~ko:"[이름]" ~en:"[name]")
      ~ko:"Keeper 중지 (오프라인)"
      ~en:"Shut down a keeper (offline)" ();
    mk Cmd_queue "/queue" ~ko:"Keeper 대기열 서랍 열기"
      ~en:"Open Keeper Queue drawer" ();
    mk Cmd_context "/context" ~ko:"Keeper 컨텍스트 윈도우 및 캐시 서랍 열기"
      ~en:"Open Keeper Context & Cache drawer" ();
    mk Cmd_ctl "/ctl"
      ~arg_hint:(subcommand_hint Cmd_ctl (Say.make ~ko:"[대상]" ~en:"[target]"))
      ~ko:"Keeper 수명주기·체크포인트·다음 턴에 전할 말·우선실행 제어"
      ~en:"Keeper lifecycle, checkpoints, words for the next turn, and run-next control" ();
    mk Cmd_gate "/gate"
      ~arg_hint:(subcommand_hint Cmd_gate (Say.literal "..."))
      ~ko:"승인 게이트 모드·규칙·재시도·Keeper 승인모드·지연승인 복구"
      ~en:"HITL gate mode, always-approve rules, retry, keeper approval mode & recovery" ();
    mk Cmd_exec "/exec"
      ~arg_hint:(Say.literal "<tool_name> [json_args]")
      ~ko:"MCP 도구 대화형 실행 (POST /mcp tools/call)"
      ~en:"Execute MCP tool interactively via POST /mcp tools/call" ();
    mk Cmd_skill "/skill"
      ~arg_hint:(subcommand_hint Cmd_skill (Say.literal "[ref]"))
      ~ko:"스킬 카탈로그 새로고침 · 생성 · 열람 · 편집 · 삭제"
      ~en:"Refresh, create, read, edit, or delete Skill packages" ();
    mk Cmd_prompt "/prompt"
      ~arg_hint:(subcommand_hint Cmd_prompt (Say.literal "<key> [value]"))
      ~ko:"프롬프트 오버라이드 설정/해제"
      ~en:"Override or clear prompts" ();
    mk Cmd_preset "/preset"
      ~arg_hint:(subcommand_hint Cmd_preset (Say.literal "[name]"))
      ~ko:"프롬프트 프리셋 조회 · 저장 · 생성 · 복원 · 삭제"
      ~en:"List, inspect, save, create, restore, or delete prompt presets" ();
    mk Cmd_addon "/addon"
      ~arg_hint:(subcommand_hint Cmd_addon (Say.literal "..."))
      ~ko:"Lane Add-on 운영 제어 (attach/detach/observe/act/선언/질문 응답)"
      ~en:"Lane Add-ons operator control (attach, detach, observe, act, decl, asks)" ();
    mk Cmd_browser "/browser"
      ~arg_hint:(subcommand_hint Cmd_browser (Say.literal "..."))
      ~ko:"브라우저 레인 제어 (장면 조회 · 스크린샷 · 인터랙션 · 명령)"
      ~en:"Browser lane control (scene, screenshot, interact, command)" ();
    mk Cmd_tools "/tools"
      ~arg_hint:(choice_hint Cmd_tools)
      ~ko:"도구 상세 표시 모드 전환"
      ~en:"Toggle or set tool call detail mode" ();
    mk Cmd_clear "/clear" ~ko:"현재 컴포저 초안 또는 화면 필터 초기화"
      ~en:"Clear active composer draft or filter" ();
    mk Cmd_theme "/theme"
      ~arg_hint:(choice_hint Cmd_theme)
      ~ko:"테마 프리셋 변경"
      ~en:"Switch color theme preset" ();
    mk Cmd_lang "/lang"
      ~arg_hint:(choice_hint Cmd_lang)
      ~ko:"UI 언어 전환 (한국어/English)"
      ~en:"Switch UI language (ko/en)" ();
    mk Cmd_account "/account"
      ~ko:"계정·세션·토큰 전환 및 다중 계정 제공자 오버레이 열기"
      ~en:"Open Account, Session, Token & Multi-Account Provider overlay" ();
    mk Cmd_help "/help" ~ko:"동적 단축키 및 명령 도움말 열기"
      ~en:"Open dynamic keymap & command help" ();
    mk Cmd_restart "/restart" ~ko:"TUI 세션 안전 재시작 요청"
      ~en:"Request graceful TUI restart" ();
    mk Cmd_quit "/quit" ~ko:"MASC TUI 안전 종료"
      ~en:"Quit MASC TUI cleanly" ();
  ]

(* The one command [parse] accepts and [all] does not list. *)
let unlisted_word = "/score"

let command_of_word = function
  | "/boot" -> Some Cmd_up
  | "/paste-img" -> Some Cmd_paste_image
  | word ->
      List.find_opt (fun spec -> String.equal spec.name word) all
      |> Option.map (fun spec -> spec.id)

let grammar_of_word word =
  if String.equal word unlisted_word then Some (Argument score)
  else Option.map grammar (command_of_word word)

let command_and_argument text =
  let word, arg = first_word text in
  (String.lowercase_ascii word, arg)

let read ~command reader arg =
  match reader arg with
  | Ok parsed -> Ok parsed
  | Error (Left_over arg) -> Error (Unexpected_argument { command; arg })
  | Error (Expected { expected; got }) -> Error (Invalid_argument { command; expected; got })

let read_subcommand ~command table arg =
  let word, rest =
    Option.fold arg ~none:("", None) ~some:command_and_argument
  in
  match List.assoc_opt word table with
  | Some reader -> read ~command:(command ^ " " ^ word) reader rest
  | None ->
      let expected = Say.literal (String.concat "|" (List.map fst table)) in
      Error (Invalid_argument { command; expected; got = word })

let parse raw =
  let trimmed = String.trim raw in
  if not (String.starts_with ~prefix:"/" trimmed) then Error Not_a_slash_command
  else if String.equal trimmed "/" then Error Empty_command
  else
    let command, arg = command_and_argument trimmed in
    match (grammar_of_word command, arg) with
    | None, _ -> Error (Unknown_command command)
    | Some (Argument reader), _ -> read ~command reader arg
    | Some (Subcommands { alone = Some parsed; _ }), None -> Ok parsed
    | Some (Subcommands { table; _ }), _ -> read_subcommand ~command table arg
    | Some (Choice { alone; _ }), None -> Ok alone
    | Some (Choice { names; find; _ }), Some typed -> (
        match find (String.lowercase_ascii typed) with
        | Some parsed -> Ok parsed
        | None -> read ~command (expected (Say.literal (String.concat " | " names))) arg)

(* UTF-8 Unicode scalar decomposition with ASCII case-folding so multi-byte
   Hangul/CJK syllables never produce byte-prefix false positives. *)
let utf8_scalars_lower s =
  let len = String.length s in
  let acc = ref [] in
  let i = ref 0 in
  while !i < len do
    let d = String.get_utf_8_uchar s !i in
    let step = Uchar.utf_decode_length d in
    let u = Uchar.utf_decode_uchar d in
    let code = Uchar.to_int u in
    let folded =
      if code >= 65 && code <= 90 then code + 32 else code
    in
    acc := folded :: !acc;
    i := !i + Int.max 1 step
  done;
  Array.of_list (List.rev !acc)

(* Deterministic Unicode-scalar subsequence score: lower is better; [None] means no match. *)
let fuzzy_score ~needle ~haystack =
  let n_arr = utf8_scalars_lower needle in
  let h_arr = utf8_scalars_lower haystack in
  let n_len = Array.length n_arr in
  let h_len = Array.length h_arr in
  if n_len = 0 then Some 0
  else if n_len > h_len then None
  else
    let starts =
      let rec chk i =
        if i >= n_len then true
        else if Int.equal n_arr.(i) h_arr.(i) then chk (i + 1)
        else false
      in
      chk 0
    in
    if starts then Some (h_len - n_len)
    else
      let rec walk ni hi score last_match =
        if ni >= n_len then Some (100 + score + (h_len - hi))
        else if hi >= h_len then None
        else if Int.equal n_arr.(ni) h_arr.(hi) then
          let gap = if last_match < 0 then hi else hi - last_match - 1 in
          walk (ni + 1) (hi + 1) (score + (gap * 3)) hi
        else walk ni (hi + 1) score last_match
      in
      walk 0 0 0 (-1)

let strip_leading_slash s =
  let trimmed = String.trim s in
  if String.length trimmed > 0 && Char.equal trimmed.[0] '/' then
    String.sub trimmed 1 (String.length trimmed - 1)
  else trimmed

(* An exactly typed unlisted command must not fuzzy-match a listed one. The
   letters of "score" appear in order in the name "discord-reply", and Enter on
   that popup would run /discord-reply instead. Only the first word names the
   command, so the arguments after it do not matter. *)
let names_unlisted_command text =
  let command, _ = command_and_argument (String.trim text) in
  String.equal command unlisted_word

let filter ~query ~lang =
  let needle = String.lowercase_ascii (strip_leading_slash query) in
  if String.length needle = 0 then all
  else if names_unlisted_command ("/" ^ needle) then []
  else
    let scored =
      List.filter_map
        (fun spec ->
          let cmd_body =
            String.lowercase_ascii (strip_leading_slash spec.name)
          in
          let desc_lower =
            String.lowercase_ascii (Say.resolve lang spec.description)
          in
          let name_score = fuzzy_score ~needle ~haystack:cmd_body in
          let desc_score =
            Option.map (fun s -> s + 500)
              (fuzzy_score ~needle ~haystack:desc_lower)
          in
          match (name_score, desc_score) with
          | Some a, Some b -> Some (Int.min a b, spec)
          | Some a, None -> Some (a, spec)
          | None, Some b -> Some (b, spec)
          | None, None -> None)
        all
    in
    scored
    |> List.stable_sort (fun (sa, _) (sb, _) -> Int.compare sa sb)
    |> List.map snd

let complete_args ~cmd ~arg_prefix candidates =
  let needle = String.lowercase_ascii (String.trim arg_prefix) in
  candidates
  |> List.filter (fun cand -> String.starts_with ~prefix:needle cand)
  |> List.map (fun cand -> cmd ^ " " ^ cand)

let trim_leading s =
  let len = String.length s in
  let rec skip i =
    if i >= len then len
    else
      match s.[i] with
      | ' ' | '\t' | '\n' | '\r' -> skip (i + 1)
      | _ -> i
  in
  let start = skip 0 in
  String.sub s start (len - start)

type completion_prefix =
  | Command_word of string
  | Command_argument of { command : string; argument : string }

let completion_prefix prefix =
  let text = trim_leading prefix in
  if String.contains text ' ' || String.contains text '\t' then
    let command, argument = command_and_argument text in
    Command_argument { command; argument = Option.value ~default:"" argument }
  else Command_word text

let complete ~prefix =
  match completion_prefix prefix with
  | Command_word word ->
      let lower = String.lowercase_ascii (String.trim word) in
      let needle =
        if String.length lower > 0 && Char.equal lower.[0] '/' then lower
        else "/" ^ lower
      in
      all
      |> List.filter (fun spec -> String.starts_with ~prefix:needle spec.name)
      |> List.map (fun spec -> spec.name)
  | Command_argument { command = cmd; argument = arg_prefix } ->
      command_of_word cmd
      |> Option.fold ~none:[] ~some:(fun id -> words (grammar id))
      |> complete_args ~cmd ~arg_prefix
