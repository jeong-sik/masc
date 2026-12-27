open Alcotest
open Test_hitl_summary_worker_fixture

module EO = Agent_core.Exact_output
module F = Exact_output_fixture

module Q = Masc.Keeper_approval_queue
module QT = Keeper_approval_queue_rules_types
module Schema = Masc.Keeper_structured_output_schema
module Worker = Masc.Hitl_summary_worker
module Request = Masc.Hitl_summary_request
module Original = Masc.Hitl_judge_original
module Declared = Masc.Keeper_declared_instructions

let request_message_texts entry =
  let system_prompt =
    match
      Original.system_prompt ~tells_place:false ~tells_instructions:false ~tells_results:false
    with
    | Ok prompt -> prompt
    | Error detail -> fail detail
  in
  Original.messages_of
    ~system_prompt
    ~output_contract:(Original.canonical_output_contract ())
    ~context_bundle:(context_bundle entry)
  |> List.map (fun (message : Llm_provider.Types.message) ->
    match message.content with
    | [ Llm_provider.Types.Text text ] -> text
    | _ -> fail "a judgment request message is not one text block")
;;

let test_parse_typed_judgments () =
  List.iter
    (fun (wire, expected) ->
       let summary =
         match
           Request.parse_summary
             ~generated_at:1780587600.0
             ~model_run_id:"run"
             (judgment_json wire)
         with
         | Ok summary -> summary
         | Error reason -> fail reason
       in
       check bool wire true (summary.judgment = expected))
    [ "approve", QT.Approve; "deny", QT.Deny; "require_human", QT.Require_human ]
;;

let test_invalid_judgment_fails_loud () =
  match
    Request.parse_summary
      ~generated_at:1780587600.0
      ~model_run_id:"run"
      (judgment_json "maybe")
  with
  | Ok _ -> fail "unknown judgment unexpectedly parsed"
  | Error reason ->
    check bool "unknown judgment is explicit" true
      (Astring.String.is_infix ~affix:"maybe" reason)
;;

(* The live shape, 2026-08-27: request_context.initial.history_messages[] with
   content_blocks[] carrying a Keeper's own reasoning beside what it did. *)
let context_with_thinking =
  `Assoc
    [ ( "initial"
      , `Assoc
          [ ( "history_messages"
            , `List
                [ `Assoc
                    [ "role", `String "assistant"
                    ; ( "content_blocks"
                      , `List
                          [ `Assoc
                              [ "type", `String "thinking"
                              ; "thinking", `String "I MUST STOP this immediately"
                              ]
                          ; `Assoc
                              [ "type", `String "text"; "text", `String "posting" ]
                          ] )
                    ]
                ; `Assoc
                    [ "role", `String "tool"
                    ; ( "content_blocks"
                      , `List
                          [ `Assoc
                              [ "type", `String "tool_result"
                              ; "content", `String "ok"
                              ]
                          ] )
                    ]
                ] )
          ; "user_message", `String "go"
          ] )
    ; "completed_tool_calls", `List []
    ]

let block_types bundle =
  let open Yojson.Safe.Util in
  bundle
  |> member "request_context"
  |> member "initial"
  |> member "history_messages"
  |> to_list
  |> List.concat_map (fun message ->
       match message |> member "content_blocks" with
       | `List blocks ->
         List.map (fun block -> block |> member "type" |> to_string) blocks
       | _ -> [])

let test_the_judge_is_not_shown_the_keepers_reasoning () =
  with_temp_dir "hitl-thinking" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle =
    captured { entry with request_context = Some context_with_thinking }
  in
  let open Yojson.Safe.Util in
  check (list string) "what the Keeper did survives; what it told itself does not"
    [ "text"; "tool_result" ] (block_types bundle);
  (* Reported, so a judge reading a thin bundle can tell trimming from a turn
     that never reasoned. *)
  check yojson "and the judge is told how much was cut" (`Int 1)
    (bundle |> member "thinking_blocks_omitted")

(* A provider reads from its cache what the start of a question has in common with the
   question before. For two calls of one turn that is all but the later of the calls. *)
let test_the_questions_of_a_turn_share_their_start () =
  with_temp_dir "hitl-shared-start" @@ fun base_path ->
  install_queue base_path;
  let instructions = "You look after the release notes." in
  declare_keeper ~base_path ~instructions "keeper";
  let entry = pending_entry ~base_path () in
  let bundle ~input ~ended =
    let ended = List.map (fun text -> `Assoc [ "returned", `String text ]) ended in
    let request_context =
      `Assoc
        [ "initial", `Assoc [ "user_message", `String "write this week's notes" ]
        ; "completed_tool_calls", `List ended
        ]
    in
    context_bundle
      ~reads_results:true
      { entry with input; request_context = Some request_context }
  in
  let earlier = bundle ~input:(`Assoc [ "a", `Int 1 ]) ~ended:[ "the merged list" ] in
  let later =
    bundle ~input:(`Assoc [ "z", `Int 2 ]) ~ended:[ "the merged list"; "the old notes" ]
  in
  let asked bundle = Yojson.Safe.to_string (Request.shared_first bundle) in
  let first = asked earlier in
  let second = asked later in
  let rec shared n =
    if n < Int.min (String.length first) (String.length second)
       && Char.equal first.[n] second.[n]
    then shared (n + 1)
    else n
  in
  let start = String.sub second 0 (shared 0) in
  List.iter
    (fun text ->
       check bool (text ^ " is in the shared start") true
         (Astring.String.is_infix ~affix:text start))
    [ instructions; "write this week's notes"; "the merged list" ];
  check yojson "the judge reads the same content" later (Yojson.Safe.from_string second)
;;

let test_the_judge_uses_the_approval_display_policy () =
  with_temp_dir "hitl-display-policy" @@ fun base_path ->
  install_queue base_path;
  let fixture = "synthetic-projected-value-for-display-policy" in
  let entry = pending_entry ~base_path ~input_tag:fixture () in
  let env_dir = Filename.concat base_path
      (Filename.concat Common.masc_dirname
         (Filename.concat "secrets" (Filename.concat entry.keeper_name "env"))) in
  Fs_compat.mkdir_p env_dir;
  Out_channel.with_open_bin (Filename.concat env_dir "TEST_TOKEN") (fun file ->
    output_string file (fixture ^ "\n"));
  let numeric_fixture = 741852963 in
  Out_channel.with_open_bin (Filename.concat env_dir "NUMERIC_TOKEN") (fun file ->
    output_string file (string_of_int numeric_fixture ^ "\n"));
  let request_context =
    `Assoc
      [ "initial", `Assoc [ "user_message", `String ("current " ^ fixture) ]
      ; "completed_tool_calls",
        `List
          [ `Assoc
              [ "input",
                `Assoc
                  [ "note", `String ("earlier " ^ fixture)
                  ; "db_password", `String "plain fixture phrase"
                  ; "numeric_value", `Int numeric_fixture
                  ; "input_tokens", `Int 24
                  ; "max_tokens", `Int 120
                  ; ("label \"" ^ fixture ^ "\""), `Int 7
                  ; "label \"[REDACTED]\"", `Int 8
                  ]
              ]
          ]
      ]
  in
  let messages = request_message_texts { entry with request_context = Some request_context } in
  let body = List.hd (List.rev messages) in
  let bundle = Yojson.Safe.from_string body in
  let open Yojson.Safe.Util in
  check string "request input uses display form" "[REDACTED]"
    (bundle |> member "input" |> member "input_tag" |> to_string);
  check string "current message uses display form" "current [REDACTED]"
    (bundle |> member "request_context" |> member "initial" |> member "user_message" |> to_string);
  check string "earlier input uses display form" "earlier [REDACTED]"
    (bundle |> member "request_context" |> member "completed_tool_calls" |> index 0
     |> member "input" |> member "note" |> to_string);
  let earlier_input =
    bundle |> member "request_context" |> member "completed_tool_calls" |> index 0
    |> member "input"
  in
  check string "a secret field's ordinary value is masked" "[REDACTED]"
    (earlier_input |> member "db_password" |> to_string);
  check string "a numeric secret is masked" "[REDACTED]"
    (earlier_input |> member "numeric_value" |> to_string);
  check int "input token count remains numeric" 24
    (earlier_input |> member "input_tokens" |> to_int);
  check int "max token count remains numeric" 120
    (earlier_input |> member "max_tokens" |> to_int);
  check (list int) "both labels survive masking and JSON serialization" [ 7; 8 ]
    (earlier_input |> to_assoc
     |> List.filter_map (fun (name, value) ->
       if String.starts_with ~prefix:"label \"[REDACTED]\"" name
       then Some (to_int value)
       else None)
     |> List.sort Int.compare);
  check bool "projection metadata survives masking" false
    (bundle |> member "partial_context" |> to_bool);
  let stored =
    match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
    | Some stored -> stored
    | None -> fail "pending approval disappeared"
  in
  check string "original input stays available for matching" fixture
    (stored.input |> member "input_tag" |> to_string);
  check string "approval matching still uses the original input" entry.input_hash stored.input_hash
;;

let test_a_turn_without_reasoning_reports_nothing_cut () =
  with_temp_dir "hitl-no-thinking" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle = captured entry in
  let open Yojson.Safe.Util in
  check yojson "nothing was cut" (`Int 0)
    (bundle |> member "thinking_blocks_omitted")

(* What the box refused reaches the judge whole, and only when
   a box ran -- so a judge can tell "nothing was tried" from "it was tried". *)
let test_the_judge_sees_what_the_box_refused () =
  with_temp_dir "hitl-observation" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let refusal : QT.observed_refusal =
    { observed_refusal_kind = QT.Setup_failed
    ; observed_status = QT.Observed_exit 127
    ; observed_stderr = "masc-exec-shim: Unix.Unix_error(Unix.ENOENT, \"chdir\", \"/w\")"
    ; observed_stderr_omitted_bytes = 0
    }
  in
  let open Yojson.Safe.Util in
  let boxed =
    captured { entry with observation = Some refusal }
  in
  check yojson "the refusal travels whole"
    (QT.observed_refusal_to_yojson refusal)
    (boxed |> member "observation");
  let unboxed = captured entry in
  check yojson "no box run, no field" `Null (unboxed |> member "observation")
;;

let test_a_context_of_another_shape_is_carried_through () =
  (* Guessing at the shape is how a field nobody meant to touch gets
     rewritten. A context without the one path this knows is left alone. *)
  with_temp_dir "hitl-other-shape" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let foreign = `Assoc [ "something_else", `List [ `String "kept" ] ] in
  let bundle =
    captured { entry with request_context = Some foreign }
  in
  let open Yojson.Safe.Util in
  check yojson "carried through unchanged" foreign
    (bundle |> member "request_context")

let with_thinking_blocks_kept n f = with_saved_int File_setting.judge_thinking_blocks n f

let test_the_newest_reasoning_can_be_kept () =
  (* The knob exists because the two sides pull opposite ways: the bundle is
     smaller without reasoning, and the judge's deny rationales cite the
     constraints a Keeper wrote for itself. Newest, because that is where a
     self-imposed constraint is. *)
  with_temp_dir "hitl-thinking-keep" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  with_thinking_blocks_kept 1 @@ fun () ->
  let bundle =
    captured { entry with request_context = Some context_with_thinking }
  in
  let open Yojson.Safe.Util in
  check (list string) "the reasoning survives beside what was done"
    [ "thinking"; "text"; "tool_result" ] (block_types bundle);
  check yojson "and nothing is reported as cut" (`Int 0)
    (bundle |> member "thinking_blocks_omitted")

let test_the_budget_keeps_the_newest_not_the_first () =
  with_temp_dir "hitl-thinking-newest" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let thinking text =
    `Assoc [ "type", `String "thinking"; "thinking", `String text ]
  in
  let context =
    `Assoc
      [ ( "initial"
        , `Assoc
            [ ( "history_messages"
              , `List
                  [ `Assoc
                      [ "role", `String "assistant"
                      ; "content_blocks", `List [ thinking "old" ]
                      ]
                  ; `Assoc
                      [ "role", `String "assistant"
                      ; "content_blocks", `List [ thinking "newest" ]
                      ]
                  ] )
            ] )
      ]
  in
  with_thinking_blocks_kept 1 @@ fun () ->
  let bundle =
    captured { entry with request_context = Some context }
  in
  let open Yojson.Safe.Util in
  let kept =
    bundle
    |> member "request_context"
    |> member "initial"
    |> member "history_messages"
    |> to_list
    |> List.concat_map (fun m ->
         match m |> member "content_blocks" with
         | `List blocks -> List.map (fun b -> b |> member "thinking" |> to_string) blocks
         | _ -> [])
  in
  check (list string) "the one it just wrote down" [ "newest" ] kept;
  check yojson "and the older one is reported as cut" (`Int 1)
    (bundle |> member "thinking_blocks_omitted")

let test_context_bundle_is_exact () =
  with_temp_dir "hitl-context" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle = captured entry in
  let open Yojson.Safe.Util in
  check yojson "exact input" entry.input (bundle |> member "input");
  check yojson
    "exact outer-turn context"
    (Option.get entry.request_context)
    (bundle |> member "request_context");
  check yojson "context is whole" (`Bool false) (bundle |> member "partial_context");
  check yojson "no derived classification" `Null (bundle |> member "classification")
;;

(* An approval can wait while the operator edits the files, so the judge hears
   the text of now, not one the row kept. *)
let test_the_judge_is_told_what_the_keeper_is_there_to_do () =
  with_temp_dir "hitl-instructions" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let declare ?group instructions =
    declare_keeper ?group ~base_path ~instructions entry.keeper_name
  in
  let told label expected =
    check (option yojson) label expected
      (Request.instructions_told (captured ~reads_results:true entry))
  in
  let untold label =
    let newest = (Log.Ring.bounds ()).total - 1 in
    told label None;
    let why =
      match Declared.read ~base_path ~keeper_name:entry.keeper_name with
      | Ok (_ : Declared.t) -> fail (label ^ ": both texts read")
      | Error detail -> detail
    in
    check bool (label ^ ": the operator can read why") true
      (List.exists
         (fun (line : Log.Ring.entry) ->
            Option.equal String.equal line.keeper_name (Some entry.keeper_name)
            && Astring.String.is_infix ~affix:why line.message)
         (Log.Ring.recent ~min_level:(Log.level_to_int Log.Warn) ~since_seq:newest ()))
  in
  untold "nothing is said of a declaration that is not there";
  declare "Host the evening show.";
  told "its own instructions" (Some (`Assoc [ "keeper", `String "Host the evening show." ]));
  save_in_masc ~base_path "config/groups/radio.toml"
    "[group]\nname = \"Radio\"\ninstructions = \"Read the queue first.\"\n";
  save_in_masc ~base_path (Printf.sprintf "secrets/%s/env/STUDIO_TOKEN" entry.keeper_name)
    "synthetic-value-of-the-studio-door\n";
  declare ~group:"radio"
    "Host the late show. The door opens with synthetic-value-of-the-studio-door.";
  told "the edited text, its group's, and no secret"
    (Some
       (`Assoc
         [ "keeper", `String "Host the late show. The door opens with [REDACTED]."
         ; "group", `String "Read the queue first."
         ]));
  save_in_masc ~base_path "config/groups/radio.toml" "[group\n";
  untold "no half of it while the group's file does not read";
  declare ~group:"nobody" "Host the late show.";
  untold "nor while its group has no file";
  declare ~group:"Not a group id" "Host the show at noon.";
  untold "nor while what it names is no group id"
;;

(* The model of a judge can belong to another provider than the Keeper's. What a turn holds
   besides the calls and the conversation goes there when the operator says so, and a waiting
   row can still hold it from a time when that was the case. *)
let test_a_row_shows_more_only_where_the_operator_allows_it () =
  with_temp_dir "hitl-told-more" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  declare_keeper ~base_path ~instructions:"Host the evening show." entry.keeper_name;
  let row ~returned ~described =
    let call =
      `Assoc ([ "operation", `String "WebFetch"; "disposition", `String "completed" ] @ returned)
    in
    let context =
      `Assoc
        ([ "initial", `Assoc [ "user_message", `String "what is on tonight?" ]
         ; Masc.Keeper_gate.completed_calls_key, `List [ call ]
         ]
         @ described)
    in
    { entry with request_context = Some context }
  in
  let plain = row ~returned:[] ~described:[] in
  let more =
    row
      ~returned:[ Masc.Keeper_gate.returned_key, `String "the page of the day" ]
      ~described:[ Masc.Keeper_gate.tool_description_key, `String "Starts a show." ]
  in
  check yojson "asked as about a row that never held it" (captured plain) (captured more);
  check (option yojson) "without the instructions" None
    (Request.instructions_told (captured more));
  let told = captured ~reads_results:true more in
  check yojson "what the calls gave back and what the tool says of itself"
    (Option.get more.request_context)
    (Yojson.Safe.Util.member "request_context" told);
  check (option yojson) "and the instructions"
    (Some (`Assoc [ "keeper", `String "Host the evening show." ]))
    (Request.instructions_told told)
;;

let test_result_notice_survives_redaction_of_the_turn () =
  with_temp_dir "hitl-result-notice" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  (* This fixture spans a JSON field boundary, so the last masking pass
     changes the serialized turn even though its individual atoms did not. *)
  save_in_masc ~base_path (Printf.sprintf "secrets/%s/env/TEST_TOKEN" entry.keeper_name)
    ({|"returned":"fixture prefix|} ^ "\n");
  let request_context =
    `Assoc
      [ "completed_tool_calls",
        `List [ `Assoc [ "returned", `String "fixture prefix remaining result" ] ]
      ]
  in
  let entry = { entry with request_context = Some request_context } in
  let masked, tells_results = Request.capture_context_bundle ~reads_results:true ~entry in
  (match Request.request_context_told masked with
   | Some (`String text) ->
     check bool "part of the result is still sent" true
       (Astring.String.is_infix ~affix:"remaining result" text)
   | Some _ | None -> fail "final masking should serialize the turn as text");
  check bool "the prompt explains the result" true tells_results;
  let _, tells_results = Request.capture_context_bundle ~reads_results:false ~entry in
  check bool "the prompt omits the explanation when results are disabled" false tells_results
;;

let write_registered_masc_catalog base_path =
  let config_dir = Filename.concat base_path ".masc/config" in
  Fs_compat.mkdir_p config_dir;
  Fs_compat.save_file
    (Filename.concat config_dir "repositories.toml")
    "[repository.masc]\nname = \"MASC\"\nurl = \"https://github.com/jeong-sik/masc.git\"\nlocal_path = \"workspace/yousleepwhen/masc\"\naliases = []\ndefault_branch = \"main\"\nkeepers = []\nstatus = \"Active\"\nauto_sync = false\nsync_interval = 300\ncreated_at = 1700000000\nupdated_at = 1700000000\n"
;;

let execute_gate_input ~cwd argv =
  Masc.Keeper_tool_execute_runtime.execute_gate_input
    ~stdin:None
    ~input:(`Assoc [ "argv", `List (List.map (fun value -> `String value) argv) ])
    ~cwd
    ~sandbox_profile:"docker"
    ~sandbox_target:"docker:masc-keeper-sandbox:local"
    ~ssh_endpoint:None
    ~network_mode:Keeper_types_profile_sandbox.Network_none
;;

let test_host_context_identifies_registered_clone_and_destination_state () =
  with_temp_dir "hitl-host-context" @@ fun base_path ->
  install_queue base_path;
  write_registered_masc_catalog base_path;
  let entry = pending_entry ~base_path () in
  let cwd = Filename.concat base_path ".masc/playground/docker/fixture" in
  Fs_compat.mkdir_p cwd;
  let input =
    execute_gate_input
      ~cwd
      [ "git"
      ; "clone"
      ; "--depth"
      ; "1"
      ; "https://github.com/jeong-sik/masc.git"
      ; "repos/masc"
      ]
  in
  let entry =
    { entry with
      tool_name = "tool_execute"
    ; input
    ; task_id = Some "task-636"
    ; goal_id = Some "goal-keeper-can-work"
    }
  in
  let open Yojson.Safe.Util in
  let host_context bundle = bundle |> member "host_context" in
  let catalog_match bundle =
    host_context bundle
    |> member "execution"
    |> member "repository_references"
    |> member "items"
    |> to_list
    |> List.hd
    |> member "catalog_match"
  in
  let first = captured entry in
  check string "host provenance" "host_observed"
    (host_context first |> member "provenance" |> to_string);
  check string "durable task link" "task-636"
    (host_context first
     |> member "task_link"
     |> member "request"
     |> member "task_id"
     |> to_string);
  check string "durable goal link" "goal-keeper-can-work"
    (host_context first
     |> member "task_link"
     |> member "request"
     |> member "goal_id"
     |> to_string);
  check string "canonical repository id" "github.com_jeong-sik_masc"
    (host_context first
     |> member "execution"
     |> member "repository_references"
     |> member "items"
     |> to_list
     |> List.hd
     |> member "canonical_id"
     |> to_string);
  check string "catalog identity" "registered"
    (catalog_match first |> member "state" |> to_string);
  check string "catalog repository id" "masc"
    (catalog_match first |> member "repository_id" |> to_string);
  check string "resolved destination is initially absent" "absent"
    (host_context first
     |> member "execution"
     |> member "git_clone_destination"
     |> member "state"
     |> to_string);
  Fs_compat.mkdir_p (Filename.concat cwd "repos/masc");
  let after_create = captured entry in
  check string "the same resolved destination is now present" "present"
    (host_context after_create
     |> member "execution"
     |> member "git_clone_destination"
     |> member "state"
     |> to_string)
;;

(* #34401: the judge was told [jeong-sik/masc] was unregistered while the
   catalog held [https://github.com/jeong-sik/masc.git], because every argv
   token was canonicalised as a remote. Only tokens written as a remote and
   gh's repo flag name a repository; paths, API endpoints and refspecs do
   not. *)
let test_host_context_reads_repositories_from_remote_syntax_and_gh_repo_flag () =
  with_temp_dir "hitl-host-context-references" @@ fun base_path ->
  install_queue base_path;
  write_registered_masc_catalog base_path;
  let cwd = Filename.concat base_path ".masc/playground/docker/fixture" in
  Fs_compat.mkdir_p cwd;
  let open Yojson.Safe.Util in
  (* One queue entry per argv: the queue deduplicates an identical
     submission and the fixture then fails to enter summary-pending twice. *)
  let references argv =
    let entry =
      { (pending_entry ~base_path ~input_tag:(String.concat " " argv) ()) with
        tool_name = "tool_execute"
      ; input = execute_gate_input ~cwd argv
      }
    in
    captured entry
    |> member "host_context"
    |> member "execution"
    |> member "repository_references"
  in
  let state argv = references argv |> member "state" |> to_string in
  let single argv =
    match references argv |> member "items" |> to_list with
    | [ item ] -> item
    | items -> Alcotest.failf "expected one reference, got %d" (List.length items)
  in
  let gh_edit =
    single
      [ "gh"; "pr"; "edit"; "34378"; "-R"; "jeong-sik/masc"; "--add-assignee"; "jeong-sik" ]
  in
  check string "gh -R shorthand canonicalises on github.com" "github.com_jeong-sik_masc"
    (gh_edit |> member "canonical_id" |> to_string);
  check string "gh -R shorthand matches the catalog" "registered"
    (gh_edit |> member "catalog_match" |> member "state" |> to_string);
  check string "the reference is the flag value as written" "jeong-sik/masc"
    (gh_edit |> member "raw" |> to_string);
  check int "the reference indexes the flag value" 5
    (gh_edit |> member "argument_index" |> to_int);
  check string "gh --repo=HOST/OWNER/REPO keeps its host" "ghe.example.com_team_repo"
    (single [ "gh"; "pr"; "view"; "1"; "--repo=ghe.example.com/team/repo" ]
     |> member "canonical_id"
     |> to_string);
  check string "attached -Rowner/repo is the same flag" "github.com_jeong-sik_masc"
    (single [ "gh"; "issue"; "list"; "-Rjeong-sik/masc" ] |> member "canonical_id" |> to_string);
  check string "an attached scp remote reports the value without its -R prefix"
    "git@github.com:jeong-sik/masc.git"
    (single [ "gh"; "pr"; "list"; "-Rgit@github.com:jeong-sik/masc.git" ]
     |> member "raw"
     |> to_string);
  let repo_clone = single [ "gh"; "repo"; "clone"; "jeong-sik/masc"; "repos/masc" ] in
  check string "gh repo clone names its repository positionally" "registered"
    (repo_clone |> member "catalog_match" |> member "state" |> to_string);
  check int "the positional is the token after the verb" 3
    (repo_clone |> member "argument_index" |> to_int);
  check string "a full URL handed to --repo is one reference" "registered"
    (single [ "gh"; "pr"; "view"; "1"; "--repo"; "https://github.com/jeong-sik/masc" ]
     |> member "catalog_match"
     |> member "state"
     |> to_string);
  check string "an scp remote is a reference" "registered"
    (single [ "git"; "remote"; "add"; "origin"; "git@github.com:jeong-sik/masc.git" ]
     |> member "catalog_match"
     |> member "state"
     |> to_string);
  check string "an API endpoint path is not a repository" "no_references"
    (state [ "gh"; "api"; "-X"; "PUT"; "repos/jeong-sik/masc/pulls/34356/update-branch" ]);
  check string "a -C path and a refspec are not repositories" "no_references"
    (state
       [ "git"; "-C"; "tmp/pr34356"; "-c"; "credential.helper=!gh auth git-credential"
       ; "push"; "origin"; "work34378:fix/the-compose-footer" ]);
  check string "owner/repo outside gh's repo flag is not a repository" "no_references"
    (state [ "echo"; "jeong-sik/masc" ])
;;

let test_host_context_reports_a_missing_durable_task_link () =
  run_eio @@ fun ~sw:_ ~net:_ ~clock:_ ->
  with_temp_dir "hitl-host-task-link" @@ fun base_path ->
  install_queue base_path;
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "fixture-keeper"));
  Fun.protect
    ~finally:(fun () -> ignore (Masc.Workspace.reset config))
    (fun () ->
       ignore
         (Masc_test_deps.add_task
            config
            ~title:"Context task"
            ~priority:1
            ~description:"");
       ignore
         (Masc.Workspace.claim_task_r
            config
            ~agent_name:"fixture-keeper"
            ~task_id:"task-001" ());
       let entry = pending_entry ~base_path ~keeper_name:"fixture-keeper" () in
       let open Yojson.Safe.Util in
       let read_task_link () =
         captured entry
         |> member "host_context"
         |> member "task_link"
       in
       let task_link = read_task_link () in
       check string "request/backlog disagreement is explicit" "request_link_missing"
         (task_link |> member "state" |> to_string);
       check (list string) "the authoritative active task is still visible"
         [ "task-001" ]
         (task_link |> member "active_task_ids" |> to_list |> List.map to_string);
       let goals task_link =
         ( task_link |> member "linked_goal_ids" |> to_option (convert_each to_string)
         , task_link |> member "goal_links_unread" |> to_option (fun _ -> ()) )
       in
       let answer = Alcotest.(pair (option (list string)) (option unit)) in
       check answer "a Task with no Goal" (Some [], None) (goals task_link);
       Workspace_utils.write_json config (Workspace_goal_index.goal_task_links_path config)
         (`Assoc [ "links", `Int 7 ]);
       check answer "links that cannot be read are not no links" (None, Some ())
         (goals (read_task_link ())))
;;

let test_missing_context_is_reported_as_partial () =
  with_temp_dir "hitl-missing-context" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle =
    captured { entry with request_context = None }
  in
  let open Yojson.Safe.Util in
  check yojson "context is partial" (`Bool true) (bundle |> member "partial_context");
  check yojson "no fabricated context" `Null (bundle |> member "request_context");
  check yojson "request identity survives" entry.input (bundle |> member "input");
  check yojson
    "keeper identity survives"
    (`String entry.keeper_name)
    (bundle |> member "keeper_name");
  check yojson
    "tool identity survives"
    (`String entry.tool_name)
    (bundle |> member "tool_name")
;;

let test_missing_context_does_not_change_flow_admission () =
  with_temp_dir "hitl-context-admission" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let outcome candidate =
    match Worker.For_testing.prepare_flow ~entry:candidate with
    | Ok _ -> Ok ()
    | Error detail -> Error detail
  in
  check
    (result unit string)
    "outer-turn context presence does not decide admission"
    (outcome entry)
    (outcome { entry with request_context = None })
;;

let test_schema_is_closed_nonhierarchical_contract () =
  let open Yojson.Safe.Util in
  let schema = Schema.hitl_context_summary_schema in
  let required = schema |> member "required" |> to_list |> List.map to_string in
  check
    (list string)
    "required fields"
    [ "context_summary"; "key_questions"; "judgment"; "rationale" ]
    required;
  check bool "additional properties disabled" false
    (schema |> member "additionalProperties" |> to_bool)
;;

(* The HITL judge's flow waits for a permit as a [Standard] request: an
   interactive turn that queues after it takes the freed permit first, and
   background work that queued before it still waits for it. The queue order
   is background, judge, interactive; the grant order must be interactive,
   judge, background. Each of the two other requests, once it holds the
   permit, reads how many requests the server has received: the interactive
   one sees none, the background one sees the judge's. A judge queued as
   [Priority] would let the interactive turn see one; a judge queued as
   [Background] would let the background work see none. *)
let test_hitl_flow_takes_a_freed_permit_between_an_interactive_turn_and_background_work () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-priority-admission" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let api_key = "hitl-priority-admission" in
       let binding =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"deepseek"
           ~model_id:"deepseek-v4-pro"
           ~base_url:server.base_url
           ~api_key
           ~request_path:"/chat/completions"
           ~max_concurrent_requests:1
           ~admission_priority_run_limit:3
           ()
       in
       let snapshot =
         match
           EO.load_resolver_snapshot
             ~catalog:
               (EO.Embedded_with_targets
                  [ { EO.target_ref = "hitl-priority"
                    ; binding
                    ; credential = EO.Credential_resolved (Llm_provider.Secret.of_string api_key)
                    ; body_timeout_s = Some F.fixture_post_body_timeout_seconds
                    ; model_declaration = EO.No_model_declaration
                    }
                  ])
             ()
         with
         | Ok snapshot -> snapshot
         | Error _ -> fail "the bound HITL target should load"
       in
       publish_lane [ "hitl-priority" ] snapshot;
       let prepared = prepare_exn (pending_entry ~base_path ()) in
       let queued_as admission_class =
         { binding with Llm_provider.Provider_config.admission_class }
       in
       let occupied, occupied_resolver = Eio.Promise.create () in
       let release, release_resolver = Eio.Promise.create () in
       let seen_by_interactive = ref None in
       let seen_by_background = ref None in
       let run_and_count admission_class seen =
         Llm_provider.Provider_admission.with_admission
           ~config:(queued_as admission_class)
           (fun () -> seen := Some (List.length (F.request_bodies server)))
       in
       (* Steps on the permit queue itself, so the arrival order does not
          depend on how fast the machine runs the fibers. *)
       let await_queued count =
         let deadline = Eio.Time.now clock +. F.fixture_wait_seconds in
         let rec loop () =
           match Llm_provider.Provider_admission.snapshot_for ~config:binding with
           | Some snapshot when snapshot.queue_length >= count -> ()
           | Some _ | None ->
             if Eio.Time.now clock > deadline
             then failf "%d requests never queued for the permit" count
             else (
               Eio.Time.sleep clock 0.001;
               loop ())
         in
         loop ()
       in
       Eio.Fiber.all
         [ (fun () ->
             Llm_provider.Provider_admission.with_admission ~config:binding (fun () ->
               Eio.Promise.resolve occupied_resolver ();
               Eio.Promise.await release))
         ; (fun () ->
             Eio.Promise.await occupied;
             run_and_count Llm_provider.Admission_class.Background seen_by_background)
         ; (fun () ->
             Eio.Promise.await occupied;
             await_queued 1;
             Worker.For_testing.execute_prepared_flow
               ~net
               ~clock
               ~on_summary:(fun _ -> ())
               prepared
             |> require_executed)
         ; (fun () ->
             Eio.Promise.await occupied;
             await_queued 2;
             run_and_count Llm_provider.Admission_class.Priority seen_by_interactive)
         ; (fun () ->
             Eio.Promise.await occupied;
             await_queued 3;
             Eio.Promise.resolve release_resolver ())
         ];
       check (option int) "the interactive turn ran before the judge sent its request"
         (Some 0) !seen_by_interactive;
       check (option int) "the judge's request was sent before the background work ran"
         (Some 1) !seen_by_background;
       check int "the judge sent one request" 1 (List.length (F.request_bodies server)))
;;

let test_json_syntax_request_is_prompt_only_and_carries_canonical_domain_schema () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-json-syntax-contract" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-json-syntax-contract" ]
         (F.resolver_snapshot
            ~supports_response_format_json:false
            ~supports_structured_output:false
            ~source:"hitl-json-syntax-contract"
            [ { id = "hitl-json-syntax-contract"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       let expected_texts = request_message_texts entry in
       (* The sink is what carries the branch to the run registry. Running the
          real flow inside one proves the worker's own [record_outcome] calls
          reach it -- a direct call to the codec would not. *)
       let observed_branch = ref None in
       Worker.For_testing.with_outcome_sink observed_branch (fun () ->
         Worker.For_testing.execute_prepared_flow
           ~net
           ~clock
           ~on_summary:(fun _ -> ())
           (prepare_exn entry)
         |> require_executed);
       check bool
         "the flow recorded which branch it took"
         true
         (!observed_branch <> None);
       let request_body =
         match F.request_bodies server with
         | [ body ] -> Yojson.Safe.from_string body
         | bodies ->
           failf "expected one prompt-only request, got %d" (List.length bodies)
       in
       let open Yojson.Safe.Util in
       (match request_body with
        | `Assoc fields ->
          check
            bool
            "JSON syntax request has no provider response_format"
            false
            (List.mem_assoc "response_format" fields)
        | _ -> fail "prompt-only request body is not an object");
       let message_texts =
         request_body
         |> member "messages"
         |> to_list
         |> List.map (fun message -> message |> member "content" |> to_string)
       in
       check (list string)
         "HTTP request carries the judgment messages plus the Core schema contract"
         (expected_texts @ [ judge_schema_instruction () ])
         message_texts;
       let message_text = String.concat "\n" message_texts in
       List.iter
         (fun field ->
            check bool
              ("request contains canonical field " ^ field)
              true
              (Astring.String.is_infix ~affix:field message_text))
         [ "context_summary"; "key_questions"; "judgment"; "rationale" ];
       check bool
         "request contains closed-schema constraint"
         true
         (Astring.String.is_infix
            ~affix:{|"additionalProperties":false|}
            message_text))
;;

let test_judge_effect_prompt_comes_from_registry () =
  Prompt_registry.set_markdown_dir
    (Masc_test_deps.source_path "config/prompts");
  match
    Worker.For_testing.system_prompt
      ~tells_place:false
      ~tells_instructions:false
      ~tells_results:false
  with
  | Error detail -> fail ("Gate judgment prompt unavailable: " ^ detail)
  | Ok prompt ->
    check bool "prompt is non-empty" true (String.trim prompt <> "");
    (* Registry ownership is a fact about where the text came from, not
       about which words it contains: the shipped prompt is edited (it
       moved to Korean on 2026-09-01) and a sentence pinned here goes stale
       without saying so. The resolution names the file the slot was read
       from and whether an override replaced it. *)
    let resolution = Prompt_registry.resolve_prompt Prompt_names.judge_effect in
    check (option string)
      "the slot resolves against its group file"
      (Some "judge.md")
      (Option.map Filename.basename resolution.file_path);
    check bool "no override stands in for the shipped text" false
      (Option.is_some resolution.override_value);
    check (result string string) "the worker renders the registry's text"
      (Prompt_registry.render_prompt_template Prompt_names.judge_effect
         [ "input_speaker", Prompt_registry.get_prompt Prompt_names.judge_input_speaker
         ; "destination", ""
         ; "keeper_instructions", ""
         ; "results", Prompt_registry.get_prompt Prompt_names.judge_effect_results_unseen
         ; "read_text", Prompt_registry.get_prompt Prompt_names.judge_effect_read_text_unseen
         ])
      (Ok prompt);
    (* A field name, not wording: the judge reads who sent a message under
       this key, so a renamed key must reach the prompt. *)
    check bool "the prompt names the field that says who sent a message" true
      (String_util.contains_substring prompt Agent_core.Types.Input_speaker.key);
    (* The other names the judge reads who sent a message by: where the message
       that opened the turn has the same mark, and each kind the host writes. *)
    let module Speaker = Masc.Keeper_input_speaker in
    let account = { Speaker.channel = "slack"; user_id = Some "U1"; user_name = None } in
    let keeper =
      match Masc.Keeper_identity.Keeper_id.of_string "beta" with
      | Some id -> id
      | None -> fail "keeper id fixture"
    in
    (* A kind added to the type does not compile here until it is in the chain,
       so none is left out of the prompt unseen. *)
    let after : Speaker.t -> Speaker.t option = function
      | Person Owner -> Some (Person (Owner_account account))
      | Person (Owner_account _) -> Some (Person (External account))
      | Person (External _) -> Some (Person (Guest account))
      | Person (Guest _) -> Some (Person (Keeper keeper))
      | Person (Keeper _) -> Some (Person (Agent_session "client"))
      | Person (Agent_session _) -> Some (Host_prompt (Autonomous_wake { answered_asks = [] }))
      | Host_prompt (Autonomous_wake _) -> Some (Host_prompt Official_client_resume)
      | Host_prompt Official_client_resume ->
        Some (Speaker.sent_again ~requested_by:Speaker.Owner ~request:"ask")
      | Host_prompt (Request_sent_again _) -> None
    in
    let rec from speaker = speaker :: Option.fold ~none:[] ~some:from (after speaker) in
    let words speaker =
      let json = Speaker.to_json speaker in
      List.filter_map
        (fun key -> Yojson.Safe.Util.(member key json |> to_string_option))
        [ "kind"; "host_prompt" ]
    in
    List.iter
      (fun name ->
        check bool ("the prompt names " ^ name) true
          (String_util.contains_substring prompt ("`" ^ name ^ "`")))
      ("request_context.initial.user_message_metadata"
       :: "answered_asks"
       :: "requested_by"
       :: List.concat_map words (from (Speaker.Person Speaker.Owner)))
;;

let suites =
  [ ( "domain"
    , [ test_case "typed judgments" `Quick test_parse_typed_judgments
      ; test_case "invalid judgment fails loud" `Quick test_invalid_judgment_fails_loud
      ; test_case "exact context bundle" `Quick test_context_bundle_is_exact
      ; test_case "the judge is told what the Keeper is there to do" `Quick
            test_the_judge_is_told_what_the_keeper_is_there_to_do
      ; test_case "a row shows more only where the operator allows it" `Quick
          test_a_row_shows_more_only_where_the_operator_allows_it
      ; test_case "the result notice survives redaction of the turn" `Quick
          test_result_notice_survives_redaction_of_the_turn
      ; test_case "host context identifies registered clone" `Quick
            test_host_context_identifies_registered_clone_and_destination_state
      ; test_case "host context reads repositories from remote syntax and gh --repo" `Quick
            test_host_context_reads_repositories_from_remote_syntax_and_gh_repo_flag
      ; test_case "host context reports missing task link" `Quick
            test_host_context_reports_a_missing_durable_task_link
      ; test_case "the judge is not shown the Keeper's reasoning" `Quick
            test_the_judge_is_not_shown_the_keepers_reasoning
      ; test_case "the judge sees what the box refused" `Quick
            test_the_judge_sees_what_the_box_refused
      ; test_case "the questions of a turn share their start" `Quick
          test_the_questions_of_a_turn_share_their_start
      ; test_case "the judge uses the approval display policy" `Quick
            test_the_judge_uses_the_approval_display_policy
      ; test_case "a turn without reasoning reports nothing cut" `Quick
            test_a_turn_without_reasoning_reports_nothing_cut
      ; test_case "a context of another shape is carried through" `Quick
            test_a_context_of_another_shape_is_carried_through
      ; test_case "the newest reasoning can be kept" `Quick
            test_the_newest_reasoning_can_be_kept
      ; test_case "the budget keeps the newest, not the first" `Quick
            test_the_budget_keeps_the_newest_not_the_first
      ; test_case
            "missing context is reported as partial"
            `Quick
            test_missing_context_is_reported_as_partial
      ; test_case
            "missing context does not change flow admission"
            `Quick
            test_missing_context_does_not_change_flow_admission
      ; test_case
            "closed nonhierarchical schema"
            `Quick
            test_schema_is_closed_nonhierarchical_contract
      ; test_case
            "JSON-syntax request is prompt-only and carries canonical schema"
            `Quick
            test_json_syntax_request_is_prompt_only_and_carries_canonical_domain_schema
      ; test_case
            "HITL flow takes a freed permit between an interactive turn and background work"
            `Quick
            test_hitl_flow_takes_a_freed_permit_between_an_interactive_turn_and_background_work
      ; test_case
            "prompt is registry-owned"
            `Quick
            test_judge_effect_prompt_comes_from_registry
      ] )
  ]
