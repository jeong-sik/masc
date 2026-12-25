open Alcotest
open Masc
open Test_runtime_claude_code_fixture

let test_selected_account_home_reaches_claude_child () =
  with_fixture [ Emit assistant; Emit result ] (fun fixture ->
    let wrapper = Filename.temp_file "masc-claude-account-" ".sh" in
    Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
      let output = open_out_bin wrapper in
      output_string output "#!/bin/sh\nset -eu\n";
      output_string output "[ \"$CLAUDE_CONFIG_DIR\" = /tmp/claude-account-one ] || exit 71\n";
      output_string output "[ -z \"${ANTHROPIC_API_KEY:-}\" ] || exit 72\n";
      output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
      close_out output;
      Unix.chmod wrapper 0o700;
      match run_fixture ~account_home:"/tmp/claude-account-one" wrapper with
      | Ok _ -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)))
;;

(* What the client reads of a prompt by itself follows the turn
   ([Runtime_claude_command.prompt_notations]). A [Native_none] turn has
   [@path] mentions off; an account a native read is refused to, here an
   operator's while a person left a file under .masc/accounts, has the
   commands of the client off too; a [Native_read] turn keeps both. The checks
   skip
   [auth status], which takes no prompt. *)
let test_prompt_notations_follow_the_turn () =
  let base_path = Filename.temp_dir "masc-claude-notations-" "" in
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let accounts = Filename.concat masc_dir Runtime_account_home_layout.accounts_dir in
  let login = Filename.concat accounts "login" in
  let mentions_off = "[ \"${CLAUDE_CODE_DISABLE_FILE_MENTIONS-}\" = 1 ] || exit 73\n" in
  let mentions_on = "[ -z \"${CLAUDE_CODE_DISABLE_FILE_MENTIONS+x}\" ] || exit 74\n" in
  let commands_off =
    "case \" $* \" in *\" --disable-slash-commands \"*) ;; *) exit 75 ;; esac\n"
  in
  let commands_on = "case \" $* \" in *\" --disable-slash-commands \"*) exit 76 ;; esac\n" in
  let turn_with ~native checks =
    with_fixture [ Emit assistant; Emit result ] (fun fixture ->
      let wrapper = Filename.temp_file "masc-claude-notations-" ".sh" in
      Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
        let output = open_out_bin wrapper in
        output_string output "#!/bin/sh\nset -eu\n";
        output_string
          output
          ("case \" $* \" in *\" auth \"*) exec " ^ shell_quote fixture ^ " \"$@\" ;; esac\n");
        List.iter (output_string output) checks;
        output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
        close_out output;
        Unix.chmod wrapper 0o700;
        Runtime_account_access.For_testing.with_published
          (Runtime_account_access.Host_tool { base_path })
          (fun () ->
             match run_fixture ~native wrapper with
             | Ok _ -> ()
             | Error error -> fail (Runtime_claude_error.error_to_string error))))
  in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists login then Sys.remove login;
      List.iter
        (fun dir -> if Sys.file_exists dir then Unix.rmdir dir)
        [ accounts; masc_dir; base_path ])
    (fun () ->
       turn_with ~native:Runtime_native_tools.Native_read [ mentions_on; commands_on ];
       turn_with ~native:Runtime_native_tools.Native_none [ mentions_off; commands_on ];
       Unix.mkdir masc_dir 0o700;
       Unix.mkdir accounts 0o700;
       turn_with ~native:Runtime_native_tools.Native_none [ mentions_off; commands_on ];
       Out_channel.with_open_bin login (fun (_ : Out_channel.t) -> ());
       turn_with ~native:Runtime_native_tools.Native_none [ mentions_off; commands_off ])
;;

(* The client gives the masc SDK server the admission window in place of its
   own 30 s start-up default: [MCP_TIMEOUT] carries it in milliseconds
   (#59455). The check skips [auth status], which loads no MCP server. *)
let test_client_waits_for_masc_server_the_admission_window () =
  with_fixture [ Emit assistant; Emit result ] (fun fixture ->
    let wrapper = Filename.temp_file "masc-claude-mcp-timeout-" ".sh" in
    Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
      let output = open_out_bin wrapper in
      output_string output "#!/bin/sh\nset -eu\n";
      output_string
        output
        ("case \" $* \" in *\" auth \"*) exec " ^ shell_quote fixture ^ " \"$@\" ;; esac\n");
      output_string output "[ \"${MCP_TIMEOUT-}\" = 2500 ] || exit 77\n";
      output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
      close_out output;
      Unix.chmod wrapper 0o700;
      match run_fixture ~admission_timeout_s:2.5 wrapper with
      | Ok _ -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)))
;;

let test_relative_inherited_home_keeps_auth_environment () =
  Masc_test_deps.with_process_env "CLAUDE_CONFIG_DIR" (Some "relative-claude-account") (fun () ->
    Masc_test_deps.with_process_env "ANTHROPIC_API_KEY" (Some "fixture-inherited-key") (fun () ->
      let expected = Filename.concat (Sys.getcwd ()) "relative-claude-account" in
      check (option string) "selected inherited home is absolute"
        (Some expected) (Runtime_official_account.resolve_home ~client:Claude_code ~declaration:None
          |> Result.to_option);
      let scope = Runtime_quota_window.scope_of_claude_code_home
          (Runtime_official_account.resolve_home ~client:Claude_code ~declaration:None
            |> Result.to_option) in
      check string "quota owns the same selected home"
        ("official:claude-code:home:" ^ expected)
        (Runtime_quota_window.scope_to_string scope);
      with_fixture [ Emit assistant; Emit result ] (fun fixture ->
        let wrapper = Filename.temp_file "masc-claude-relative-home-" ".sh" in
        Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
          let output = open_out_bin wrapper in
          output_string output "#!/bin/sh\nset -eu\n";
          output_string output
            ("[ \"$CLAUDE_CONFIG_DIR\" = " ^ shell_quote expected ^ " ] || exit 81\n");
          output_string output
            "[ \"$ANTHROPIC_API_KEY\" = fixture-inherited-key ] || exit 82\n";
          output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
          close_out output;
          Unix.chmod wrapper 0o700;
          match run_fixture wrapper with
          | Ok _ -> ()
          | Error error -> fail (Runtime_claude_error.error_to_string error)))))
;;

(* A Keeper's turn names the Keeper as author and committer of the commits its
   CLI makes, over the names the server inherited (#38259). The [auth status]
   probe makes no commit and is not checked. *)
let test_keeper_names_the_git_author_of_the_turn () =
  let keeper =
    match Keeper_id.Keeper_name.of_string "keeper-a" with
    | Ok keeper -> keeper
    | Error detail -> failwith detail
  in
  Masc_test_deps.with_process_env "GIT_AUTHOR_NAME" (Some "operator") (fun () ->
    Masc_test_deps.with_process_env "GIT_COMMITTER_NAME" (Some "operator") (fun () ->
      with_fixture [ Emit assistant; Emit result ] (fun fixture ->
        let wrapper = Filename.temp_file "masc-claude-git-author-" ".sh" in
        Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
          let output = open_out_bin wrapper in
          output_string output "#!/bin/sh\nset -eu\n";
          output_string output "if [ \"${2-}\" != auth ]; then\n";
          output_string output "  [ \"${GIT_AUTHOR_NAME-}\" = keeper-a ] || exit 73\n";
          output_string output "  [ \"${GIT_COMMITTER_NAME-}\" = keeper-a ] || exit 74\n";
          output_string output "fi\n";
          output_string output ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
          close_out output;
          Unix.chmod wrapper 0o700;
          match
            run_fixture
              ~git_author_environment:
                (Keeper_official_client_host.git_author_environment keeper)
              wrapper
          with
          | Ok _ -> ()
          | Error error -> fail (Runtime_claude_error.error_to_string error)))))
;;

let test_validation_is_process_free () =
  let config =
    { (Runtime_claude_command.default_config ~cwd:"/tmp") with cli_path = "" }
  in
  match Runtime_claude_code.validate_turn config ~prompt:"fixture" ~images:[] with
  | Error (Runtime_claude_error.Invalid_config "cli_path must not be empty") -> ()
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok () -> fail "invalid Claude Code config passed admission"
;;

let test_subscription_turn_and_env_scrub () =
  Unix.putenv "MASC_CLAUDE_SECRET_CANARY" "must-not-reach-child";
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    match run_fixture path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check string "text" "MASC_CLAUDE_OK" turn.text;
      check string "turn" "turn-fixture-1" turn.turn_id;
      check string "model" "claude-fixture" turn.model;
      check (option string) "subscription" (Some "team") turn.subscription.subscription_type;
      check bool "new session" false turn.resumed;
      check bool "no assistant usage yields none" true
        (Option.is_none turn.usage.latest_request_input);
      check bool "no result usage yields none" true (Option.is_none turn.usage.turn_total))
;;

(* A turn that runs many built-in tools carries hundreds of tool_progress and
   user frames. The runtime used to stop consuming them after 256 and report
   the next one as an unsupported message type, turning a healthy long turn
   into a protocol error. 300 is past that removed cap. *)
let long_turn_progress_messages = 300

let test_long_turn_with_many_progress_messages_completes () =
  with_fixture
    (List.init long_turn_progress_messages (fun _ -> Emit tool_progress)
     @ [ Emit assistant; Emit result ])
    (fun path ->
       match run_fixture ~admission_timeout_s:window_outlasting_process_start_s path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn -> check string "text" "MASC_CLAUDE_OK" turn.text)
;;

(* Admission ends once the user message is written. The fixture then says
   nothing for longer than the admission window, and the turn still ends on
   its answer. *)
let admission_shorter_than_the_silence_s = 2.0

let silence_after_the_user_message_s = 2.5

let test_silence_after_admission_does_not_end_the_turn () =
  with_fixture
    [ Pause silence_after_the_user_message_s; Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~admission_timeout_s:admission_shorter_than_the_silence_s path with
       | Ok turn -> check string "the turn outlasts the admission window" "MASC_CLAUDE_OK" turn.text
       | Error error -> fail (Runtime_claude_error.error_to_string error))
;;

(* Before the control response the runtime used to stop consuming system and
   rate-limit frames after 32 and report the next one as unexpected. 40 is
   past that removed cap; the admission deadline is the only bound. *)
let pre_admission_frames_beyond_the_old_cap = 40

let pre_admission_system_frame =
  {|{"type":"system","subtype":"init","session_id":"__SESSION__"}|}
;;

let test_many_informational_frames_before_admission_complete () =
  with_fixture
    ~before_initialize_response:
      (List.init pre_admission_frames_beyond_the_old_cap (fun _ ->
         Emit pre_admission_system_frame))
    [ Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~admission_timeout_s:window_outlasting_process_start_s path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn -> check string "text" "MASC_CLAUDE_OK" turn.text)
;;

(* The stderr drain used to be an ordinary fiber of the process switch, so a
   served turn waited for a background child to release stderr: unbounded for
   an orphaned MCP server. The holder starts before the result so the race
   with the CLI's termination cannot skip it. [turn_return_window_s] bounds
   the whole measured run, not a fixture deadline like
   [window_outlasting_process_start_s]; the regression it guards against
   takes the holder's full 20 s. *)
let pipe_holder_outliving_the_turn_s = 20.0

let turn_return_window_s = 5.0

let test_result_returns_before_a_background_child_releases_the_pipes () =
  with_fixture
    [ Emit assistant; Leave_pipe_holder pipe_holder_outliving_the_turn_s; Emit result ]
    (fun path ->
       let started = Unix.gettimeofday () in
       match run_fixture path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         let elapsed = Unix.gettimeofday () -. started in
         check string "text" "MASC_CLAUDE_OK" turn.text;
         check bool
           (Printf.sprintf "turn returned in %.3fs, before the holder released the pipes" elapsed)
           true
           (elapsed < turn_return_window_s))
;;

let test_routed_credentials_reach_probe_and_turn () =
  let bindings = [ "ANTHROPIC_AUTH_TOKEN", "fixture-token";
    "ANTHROPIC_BASE_URL", "https://gateway.example.test/anthropic";
    "MASC_CLAUDE_SECRET_CANARY", "not-cli-auth" ] in
  let previous = List.map (fun (key, _) -> key, Sys.getenv_opt key) bindings in
  List.iter (fun (key, value) -> Unix.putenv key value) bindings;
  Fun.protect ~finally:(fun () -> List.iter (fun (key, value) ->
    Unix.putenv key (Option.value value ~default:"")) previous) (fun () ->
    with_fixture [ Emit assistant; Emit result ] (fun fixture ->
      let wrapper = Filename.temp_file "claude-auth-environment-" ".sh" in
      Fun.protect ~finally:(fun () -> Sys.remove wrapper) (fun () ->
        let out = open_out wrapper in
        output_string out "#!/bin/sh\nset -eu\n";
        output_string out "[ \"$ANTHROPIC_AUTH_TOKEN\" = fixture-token ] || exit 71\n";
        output_string out "[ \"$ANTHROPIC_BASE_URL\" = https://gateway.example.test/anthropic ] || exit 72\n";
        (* A routed base URL would otherwise turn the client's tool search
           off and send every masc schema inline. *)
        output_string out "[ \"$ENABLE_TOOL_SEARCH\" = true ] || exit 74\n";
        output_string out "if [ \"${2-}\" = auth ]; then [ \"$1\" = --setting-sources= ] || exit 73; fi\n";
        output_string out ("exec " ^ shell_quote fixture ^ " \"$@\"\n");
        close_out out; Unix.chmod wrapper 0o700;
        match run_fixture wrapper with
        | Error error -> fail (Runtime_claude_error.error_to_string error)
        | Ok turn -> check string "turn completed" "MASC_CLAUDE_OK" turn.text)))
;;

let test_prompt_transmission_boundary () =
  let sent = ref 0 in
  let report () = incr sent in
  let missing = Filename.temp_file "missing-claude-" ".sh" in
  Sys.remove missing;
  check bool "missing client fails" true
    (Result.is_error (run_fixture ~on_prompt_sent:report missing));
  check int "spawn failure emits no input" 0 !sent;
  with_fixture [ Expect_user_message_contains "must-stay-local"; Emit assistant; Emit result ]
    (fun path ->
       let spawned = ref false and checks = ref [] and writes = ref [] in
       let authorize_input () =
         checks := !spawned :: !checks;
         if !spawned then Error "retired" else Ok () in
       let on_input_observation (o : Runtime_claude_input_attribution.observation) =
         writes := o.phase :: !writes in
       (match run_fixture path ~prompt:"must-stay-local" ~authorize_input
                ~on_spawned:(fun () -> spawned := true) ~on_input_observation ~on_prompt_sent:report with
        | Error (Runtime_claude_error.Protocol_error {stage="client input admission"; _}) -> ()
        | Error error -> fail (Runtime_claude_error.error_to_string error)
        | Ok _ -> fail "a retired request reached the client");
       check (list bool) "check at spawn and at the user line" [false; true] (List.rev !checks);
       check bool "prepared without a write" true (!writes = [Runtime_claude_input_attribution.Prepared]);
       check int "refusal emits no input" 0 !sent);
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    let started = ref false and writes = ref [] in
    let authorize_input () = if !started then raise Eio.Time.Timeout else Ok () in
    let on_input_observation (o : Runtime_claude_input_attribution.observation) =
      writes := o.phase :: !writes in
    check_raises "interrupted authorization" Eio.Time.Timeout (fun () ->
      ignore (run_fixture ~authorize_input ~on_prompt_sent:report
        ~on_spawned:(fun () -> started := true) ~on_input_observation path));
    check bool "interrupted authorization still predates the write" true
      (!writes = [Runtime_claude_input_attribution.Prepared]);
    check int "timeout emits no input" 0 !sent);
  let input_writes = ref [] in
  with_fixture ~close_before_user:true [] (fun path ->
    (match run_fixture ~prompt:(String.make 1_100_000 'x') ~on_prompt_sent:report
        ~on_input_observation:(fun (o : Runtime_claude_input_attribution.observation) ->
          input_writes := o.phase :: !input_writes) path with
     | Error (Runtime_claude_error.Turn_transport_interrupted
         { stage = "user message write"; _ }) -> ()
     | Error error -> fail (Runtime_claude_error.error_to_string error)
     | Ok _ -> fail "incomplete user message completed");
    check int "incomplete write emits no input" 0 !sent;
    check bool "incomplete write keeps unknown-delivery evidence" true
      (List.rev !input_writes = [Runtime_claude_input_attribution.Prepared; Write_unknown]));
  with_fixture [ Expect_user_message_contains "transmission-marker";
                 Emit assistant; Emit result ] (fun path ->
    check bool "complete turn succeeds" true
      (Result.is_ok (run_fixture ~prompt:"transmission-marker" ~on_prompt_sent:report path));
    check int "complete write emits once" 1 !sent);
  let rejection =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"rejected-turn","result":"fixture rejected","errors":["fixture rejected"]}|}
  in
  with_fixture [ Emit rejection ] (fun path ->
    (match run_fixture ~on_prompt_sent:report path with
     | Error (Runtime_claude_error.Turn_failed_with_observation _) -> ()
     | Error error -> fail (Runtime_claude_error.error_to_string error)
     | Ok _ -> fail "provider rejection became success");
    check int "provider rejection keeps transmitted evidence" 2 !sent);
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    match run_fixture ~on_prompt_sent:(fun () -> failwith "fixture observer failure") path with
    | Error (Runtime_claude_error.Protocol_error { stage = "prompt sent callback"; _ }) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "observation failure silently continued")
;;

(* #39768: an exception raised where the runtime expects none -- the spawn
   observer here -- leaves [run_turn] as [Unhandled_exception]. As a protocol
   error it read as a misread client reply. *)
let test_unexpected_exception_is_unhandled () =
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    match
      run_fixture ~on_spawned:(fun () -> failwith "fixture spawn observer") path
    with
    | Error (Runtime_claude_error.Unhandled_exception detail) ->
      check bool "names the exception" true
        (String_util.contains_substring detail "fixture spawn observer")
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "an observer exception was admitted as a successful turn")
;;

(* #39824: the exceptions [Reserved_exn] names belong to the process, not to
   the runtime to type. Raised where the test above raises its [Failure], they
   reach the outermost catch-all, which re-raises them. *)
let test_reserved_exceptions_leave_run_turn () =
  List.iter
    (fun exn ->
       with_fixture [ Emit assistant; Emit result ] (fun path ->
         check_raises
           (Printexc.to_string exn ^ " leaves run_turn untyped")
           exn
           (fun () ->
              ignore (run_fixture ~on_spawned:(fun () -> raise exn) path))))
    [ Out_of_memory; Stack_overflow; Sys.Break ]
;;

let test_initialize_is_bounded_by_admission () =
  with_fixture
    ~before_initialize_response:[ Pause 0.2 ]
    [ Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~admission_timeout_s:0.05 path with
       | Error (Runtime_claude_error.Timeout { seconds; _ }) ->
         check (float 0.001) "admission timeout" 0.05 seconds
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> fail "Claude initialization ran past its admission window")
;;

let test_turn_started_callback_is_bounded_by_admission () =
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    match
      run_fixture
        ~admission_timeout_s:0.05
        ~on_turn_started_delay_s:0.2
        path
    with
    | Error (Runtime_claude_error.Timeout { seconds; _ }) ->
      check (float 0.001) "host callback timeout" 0.05 seconds
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "the host state callback ran past its admission window")
;;

let test_state_callback_timeout_is_typed () =
  with_fixture [] (fun path ->
    match
      run_fixture
        ~admission_timeout_s:0.05
        ~on_session_ready_delay_s:0.2
        path
    with
    | Error (Runtime_claude_error.Timeout { seconds; _ }) ->
      check (float 0.001) "exact callback timeout" 0.05 seconds
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "blocking Claude callback ignored its timeout")
;;

let test_callback_timeout_origin_is_preserved () =
  with_fixture [] (fun path ->
    check_raises
      "callback-origin timeout escapes unchanged"
      Eio.Time.Timeout
      (fun () ->
         Eio_main.run (fun env ->
           let config =
             { (Runtime_claude_command.default_config ~cwd:"/tmp") with
               cli_path = path
             }
           in
           Runtime_claude_code.run_turn
             ~mgr:(Eio.Stdenv.process_mgr env)
             ~clock:(Eio.Stdenv.clock env)
             ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
             ~on_session_ready:(fun ~session_id:_ -> raise Eio.Time.Timeout)
             ~account:(fixture_account ())
             config
             ~prompt:"fixture"
             ~images:[]
           |> ignore)))
;;

let test_operator_interrupt_callback_keeps_typed_cause () =
  with_fixture [] (fun path ->
    let interrupt = Keeper_registry_types.Operator_interrupt in
    let backtrace = Printexc.get_callstack 0 in
    let combined = Eio.Exn.Multiple
      [ (Eio.Cancel.Cancelled interrupt, backtrace)
      ; (Stdlib.Fun.Finally_raised (Eio.Cancel.Cancelled interrupt), backtrace) ] in
    let raised =
      try
        Eio_main.run (fun env ->
          let config = { (Runtime_claude_command.default_config ~cwd:"/tmp") with
            cli_path = path } in
          Runtime_claude_code.run_turn
            ~mgr:(Eio.Stdenv.process_mgr env)
            ~clock:(Eio.Stdenv.clock env)
            ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
            ~on_session_ready:(fun ~session_id:_ -> raise combined)
            ~account:(fixture_account ())
            config ~prompt:"fixture" ~images:[] |> ignore);
        None
      with exn -> Some exn in
    check bool "combined operator interrupt survives the Claude transport" true
      (Option.fold ~none:false ~some:Keeper_registry_types.is_operator_interrupt raised))
;;

let test_supported_authentication_modes () =
  List.iter (fun (method_name, provider, api_provider) ->
    let auth_json = Yojson.Safe.to_string (`Assoc
      [ "loggedIn", `Bool true; "authMethod", `String method_name
      ; "subscriptionType", `Null; "apiProvider", `String provider ]) in
    with_fixture ~auth_json [ Emit assistant; Emit result ] (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
        check string "actual turn completed" "MASC_CLAUDE_OK" turn.text;
        check string "authentication" method_name
          (Runtime_claude_account.authentication_to_string turn.subscription.authentication);
        check bool "provider" true (turn.subscription.api_provider = api_provider);
        check (option string) "optional plan" None turn.subscription.subscription_type))
    [ "claude.ai", "firstParty", Runtime_claude_account.First_party
    ; "api_key", "firstParty", First_party
    ; "oauth_token", "firstParty", First_party
    ; "third_party", "bedrock", Bedrock
    ; "third_party", "vertex", Vertex
    ; "third_party", "foundry", Foundry
    ; "third_party", "mantle", Mantle ];
  with_fixture ~auth_json:{|{"loggedIn":true,"authMethod":"unknown","apiProvider":"firstParty"}|} []
    (fun path -> match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "unknown authentication admitted")
;;

let test_logged_out_status_exit_one () =
  with_fixture ~auth_json:{|{"loggedIn":false,"authMethod":"none","apiProvider":"firstParty"}|} []
    (fun path -> match run_fixture path with
      | Error (Runtime_claude_error.Subscription_required _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "logged-out CLI admitted")
;;

let test_missing_cli_is_not_reported_as_logout () =
  let outcome =
    Eio_main.run (fun env ->
      let config =
        { (Runtime_claude_command.default_config ~cwd:"/tmp") with
          cli_path = "/definitely/missing/masc-claude-fixture"
        }
      in
      Runtime_claude_auth_status.probe_subscription
        ~mgr:(Eio.Stdenv.process_mgr env)
        ~clock:(Eio.Stdenv.clock env)
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
        ~account:(fixture_account ())
        config)
  in
  (* #28072: a missing executable is the typed spawn refusal every runtime
     reports, not a configuration error and not a logout. *)
  match outcome with
  | Error (Runtime_claude_error.Spawn_refused (Process_eio.Executable_not_found _)) -> ()
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok _ -> fail "missing Claude CLI was reported as a valid login"
;;

(* Claude Code exits before a non-blocking pipe write drains, so a pipe
   stdout received the first 512 bytes of a longer auth status document
   (159 probes retried on 2026-11-05). The stand-in answers only when
   its stdout is a regular file, the one sink that takes the CLI's
   writes whole. *)
let test_auth_status_reaches_a_regular_file () =
  let path = Filename.temp_file "masc-claude-auth-file-" ".sh" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun output ->
      output_string output "#!/bin/sh\n";
      output_string output "[ \"${2-}\" = auth ] || exit 80\n";
      output_string output "[ -f /dev/stdout ] || exit 81\n";
      output_string output ("printf '%s\\n' " ^ shell_quote auth_subscription ^ "\n"));
    Unix.chmod path 0o700;
    let outcome =
      Eio_main.run (fun env ->
        let config =
          { (Runtime_claude_command.default_config ~cwd:"/tmp") with cli_path = path }
        in
        Runtime_claude_auth_status.probe_subscription
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~account:(fixture_account ())
          config)
    in
    match outcome with
    | Ok subscription ->
      check string "the whole document was read" "claude.ai"
        (Runtime_claude_account.authentication_to_string subscription.authentication)
    | Error error -> fail (Runtime_claude_error.error_to_string error))
;;

(* [purge_project] runs [--version] and then [purge]. A stand-in that warns
   on [--version] and fails [purge] shows whose stderr the failure carries
   (#51877). *)
let test_failed_purge_reports_only_purge_stderr () =
  let path = Filename.temp_file "masc-claude-purge-" ".sh" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun output ->
      output_string output "#!/bin/sh\n";
      output_string output "case \"$*\" in\n";
      output_string output
        "  --version) echo '2.1.322 (Claude Code)'; echo version-warning >&2; exit 0 ;;\n";
      output_string output "  *purge*) echo purge-refused >&2; exit 1 ;;\n";
      output_string output "esac\n";
      output_string output "exit 80\n");
    Unix.chmod path 0o700;
    let outcome =
      Eio_main.run (fun env ->
        Runtime_claude_code.purge_project
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~account:(fixture_account ())
          ~cli_path:path
          ~timeout_s:10.0
          ~project:"/tmp/masc-purge-fixture-project")
    in
    match outcome with
    | Runtime_claude_project_purge.Project_purged -> fail "a purge that exited 1 was reported as done"
    | Runtime_claude_project_purge.Project_not_purged detail ->
      let has needle = String_util.contains_substring detail needle in
      check bool ("purge's stderr is in: " ^ detail) true (has "purge-refused");
      check bool ("--version's stderr is not: " ^ detail) false (has "version-warning"))
;;

(* The budget is one for [--version] and [purge] together, and the detail of a
   run that outlived it names the run still going (#58132). Each stand-in ends
   one run and outlives the budget on the other. [sleep] ends by itself, so a
   stand-in that outlives the budget on purpose leaves nothing behind for
   long. *)
let purge_with_stand_in ~timeout_s ~script =
  let path = Filename.temp_file "masc-claude-purge-timeout-" ".sh" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
      Out_channel.with_open_bin path (fun output ->
        output_string output "#!/bin/sh\n";
        output_string output script);
      Unix.chmod path 0o700;
      Eio_main.run (fun env ->
        Runtime_claude_code.purge_project
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~account:(fixture_account ())
          ~cli_path:path
          ~timeout_s
          ~project:"/tmp/masc-purge-fixture-project"))
;;

let test_purge_timeout_detail_names_a_version_run_that_did_not_end () =
  match purge_with_stand_in ~timeout_s:2.0 ~script:"exec sleep 8\n" with
  | Runtime_claude_project_purge.Project_purged -> fail "a CLI that never ended was reported as purged"
  | Runtime_claude_project_purge.Project_not_purged detail ->
    check string
      "the run still going is named"
      "claude --version did not end within the 2 s budget"
      detail
;;

let test_purge_timeout_detail_names_a_purge_run_that_did_not_end () =
  let script =
    "case \"$1\" in --version) echo '2.1.322 (Claude Code)'; exit 0 ;; esac\nexec sleep 12\n"
  in
  match purge_with_stand_in ~timeout_s:4.0 ~script with
  | Runtime_claude_project_purge.Project_purged -> fail "a CLI that never ended was reported as purged"
  | Runtime_claude_project_purge.Project_not_purged detail ->
    (* How long [--version] took is a measurement, so only its frame is
       pinned. *)
    let prefix =
      "claude purge did not end within the 4 s budget (--version ended "
    in
    let suffix = " s in)" in
    let between =
      String.length detail - String.length prefix - String.length suffix
    in
    check bool
      ("the run still going is named: " ^ detail)
      true
      (Astring.String.is_prefix ~affix:prefix detail);
    check bool
      ("the run before it is timed: " ^ detail)
      true
      (Astring.String.is_suffix ~affix:suffix detail && between > 0)
;;

let test_partial_delta_after_stop_is_rejected () =
  let frame event = "{\"type\":\"stream_event\",\"session_id\":\"__SESSION__\",\"event\":" ^ event ^ "}" in
  with_fixture [
    Emit (frame {|{"type":"message_start","message":{"id":"closed","model":"claude-fixture"}}|});
    Emit (frame {|{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"before"}}|});
    Emit (frame {|{"type":"content_block_stop","index":0}|});
    Emit (frame {|{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"late"}}|});
    Emit assistant; Emit result]
    (fun path -> match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "a closed partial block accepted a provider delta")
;;

let test_provider_retry_observes_exact_session_without_changing_reply () =
  let reports = ref [] in
  let on_stream_event = function
    | Runtime_claude_stream_event.Provider_retry_observed retry -> reports := retry :: !reports
    | _ -> () in
  let retry session attempt uuid =
    Yojson.Safe.to_string (`Assoc [
      "type",`String "system";"subtype",`String "api_retry";
      "session_id",`String session;"uuid",`String uuid;
      "attempt",`Int attempt;"max_retries",`Int 10;
      "retry_delay_ms",`Int 615;"error_status",`Null;
      "error",`String "PRIVATE_RETRY_DIAGNOSTIC"])
  in
  with_fixture [Emit (retry "__SESSION__" 1 "retry-1");
    Emit (retry "other-session" 2 "foreign-retry");
    Emit (retry "__SESSION__" (-1) "malformed-retry");
    Emit assistant;Emit result] (fun path ->
    match run_fixture ~on_stream_event path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check string "retry notice does not replace model reply" "MASC_CLAUDE_OK" turn.text;
      match !reports with
      | [{Runtime_claude_api_retry.observation_id;attempt;max_retries;retry_delay_ms;error_status}] ->
          check string "literal observation identity" "retry-1" observation_id;
          check int "reported attempt" 1 attempt;
          check int "provider retry policy observation" 10 max_retries;
          check int "reported delay" 615 retry_delay_ms;
          check (option int) "unknown HTTP status remains unknown" None error_status
      | reports -> failf "expected one owned retry, got %d" (List.length reports))
;;

(* A retry notice with a duplicate field is malformed telemetry, not a turn
   error: it must reach the tolerant retry decoder and be dropped, while the
   model reply stays intact. *)
let test_provider_retry_with_duplicate_field_is_ignored_without_failing_turn () =
  let reports = ref [] in
  let on_stream_event = function
    | Runtime_claude_stream_event.Provider_retry_observed retry -> reports := retry :: !reports
    | _ -> () in
  let malformed =
    Yojson.Safe.to_string (`Assoc [
      "type",`String "system";"subtype",`String "api_retry";
      "session_id",`String "__SESSION__";"uuid",`String "dupe-retry";
      "attempt",`Int 1;"attempt",`Int 1;"max_retries",`Int 10;
      "retry_delay_ms",`Int 615;"error_status",`Null;
      "error",`String "PRIVATE_RETRY_DIAGNOSTIC"])
  in
  with_fixture [Emit malformed; Emit assistant; Emit result] (fun path ->
    match run_fixture ~on_stream_event path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check string "malformed retry notice does not replace model reply" "MASC_CLAUDE_OK" turn.text;
      check int "malformed retry notice is dropped" 0 (List.length !reports))
;;

let suites =
  [ ( "provider retry"
    , [ test_case "owned retry preserves healthy reply" `Quick
            test_provider_retry_observes_exact_session_without_changing_reply
      ; test_case "duplicate-field retry is dropped without failing turn" `Quick
            test_provider_retry_with_duplicate_field_is_ignored_without_failing_turn
      ] )
  ; ( "admission"
    , [ test_case "partial delta after stop rejected" `Quick test_partial_delta_after_stop_is_rejected
      ; test_case "validation is process-free" `Quick test_validation_is_process_free
      ; test_case "prompt transmission boundary" `Quick test_prompt_transmission_boundary
      ; test_case
            "subscription auth and env scrub"
            `Quick
            test_subscription_turn_and_env_scrub
      ; test_case "selected account home reaches CLI" `Quick
            test_selected_account_home_reaches_claude_child
      ; test_case "prompt notations follow the turn" `Quick
            test_prompt_notations_follow_the_turn
      ; test_case "client waits for the masc server the admission window" `Quick
            test_client_waits_for_masc_server_the_admission_window
      ; test_case "relative inherited home keeps authentication environment" `Quick
            test_relative_inherited_home_keeps_auth_environment
      ; test_case "Keeper names the git author of the turn" `Quick
            test_keeper_names_the_git_author_of_the_turn
      ; test_case
            "long turn with many progress messages completes"
            `Quick
            test_long_turn_with_many_progress_messages_completes
      ; test_case
            "silence after admission does not end the turn"
            `Quick
            test_silence_after_admission_does_not_end_the_turn
      ; test_case
            "many informational frames before admission complete"
            `Quick
            test_many_informational_frames_before_admission_complete
      ; test_case
            "result returns before a background child releases the pipes"
            `Quick
            test_result_returns_before_a_background_child_releases_the_pipes
      ; test_case "routed credentials reach probe and turn" `Quick test_routed_credentials_reach_probe_and_turn
      ; test_case
            "an unexpected exception is unhandled, not a protocol error"
            `Quick
            test_unexpected_exception_is_unhandled
      ; test_case
            "reserved exceptions leave run_turn untyped"
            `Quick
            test_reserved_exceptions_leave_run_turn
      ; test_case
            "initialize is bounded by admission"
            `Quick
            test_initialize_is_bounded_by_admission
      ; test_case
            "turn-started callback is bounded by admission"
            `Quick
            test_turn_started_callback_is_bounded_by_admission
      ; test_case
            "state callback timeout is typed"
            `Quick
            test_state_callback_timeout_is_typed
      ; test_case
            "callback timeout origin is preserved"
            `Quick
            test_callback_timeout_origin_is_preserved
      ; test_case "operator interrupt callback keeps typed cause" `Quick
            test_operator_interrupt_callback_keeps_typed_cause
      ; test_case
            "supported CLI authentication modes"
            `Quick
            test_supported_authentication_modes
      ; test_case "logged-out status exit one" `Quick test_logged_out_status_exit_one
      ; test_case
            "missing CLI differs from logout"
            `Quick
            test_missing_cli_is_not_reported_as_logout
      ; test_case
            "auth status reaches a regular file"
            `Quick
            test_auth_status_reaches_a_regular_file
      ; test_case
            "a failed purge reports only purge's stderr"
            `Quick
            test_failed_purge_reports_only_purge_stderr
      ; test_case
            "a purge timeout names a version run that did not end"
            `Quick
            test_purge_timeout_detail_names_a_version_run_that_did_not_end
      ; test_case
            "a purge timeout names a purge run that did not end"
            `Quick
            test_purge_timeout_detail_names_a_purge_run_that_did_not_end
      ] )
  ]
