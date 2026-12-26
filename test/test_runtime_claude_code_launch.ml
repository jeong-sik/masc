open Alcotest
open Test_runtime_claude_code_fixture

(* The image has to reach the CLI's stdin, not merely be accepted by the caller.
   The fixture greps the line it read and exits 97 when the block is absent, so
   a projection that quietly drops the image fails here instead of returning the
   reply the fixture would have emitted regardless. *)
let test_image_reaches_the_cli_user_message () =
  let image =
    { Runtime_claude_turn.media_type = "image/png"
    ; base64_data = Base64.encode_string "\x89PNG\r\n\x1a\nfixture"
    }
  in
  with_fixture
    [ Expect_user_message_contains {|"type":"image"|}
    ; Expect_user_message_contains {|"media_type":"image/png"|}
    ; Emit assistant
    ; Emit_after_closing_input result
    ]
    (fun path ->
      match run_fixture ~images:[ image ] path with
      | Ok _ -> ()
      | Error error ->
        failwith
          ("image turn failed: " ^ Runtime_claude_error.error_to_string error))
;;

(* A media type the block cannot carry is rejected before the CLI is spawned,
   so the caller learns which image is wrong instead of reading a provider 400
   attributed to the model several seconds later. *)
let test_unsupported_image_media_type_is_rejected ?(media_type="image/tiff") ?(base64_data="AAAA") ?(expected="image/tiff") () =
  let config = Runtime_claude_command.default_config ~cwd:"/tmp" in
  let image =
    { Runtime_claude_turn.media_type; base64_data }
  in
  match Runtime_claude_code.validate_turn config ~prompt:"x" ~images:[ image ] with
  | Ok () -> failwith "an unsupported media type must not validate"
  | Error (Runtime_claude_error.Invalid_config detail) ->
    if not (String_util.contains_substring detail expected)
    then failwith ("error should name the rejected media type: " ^ detail)
  | Error other ->
    failwith
      ("expected Invalid_config, got " ^ Runtime_claude_error.error_to_string other)
;;

let test_resume_preserves_session_identity () =
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    match
      run_fixture
        ~session_mode:
          (Runtime_claude_turn.Resume { session_id = "fixture-session-resume" })
        path
    with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check string "session" "fixture-session-resume" turn.session_id;
      check bool "resumed" true turn.resumed)
;;

let test_live_subscription () =
  if Sys.getenv_opt "MASC_CLAUDE_CODE_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let outcome =
      Eio_main.run (fun env ->
        let config =
          Runtime_claude_command.default_config ~cwd:"/tmp"
        in
        Runtime_claude_code.run_turn
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~account:(fixture_account ())
          config
          ~prompt:"Reply with exactly MASC_CLAUDE_LIVE_OK"
          ~images:[])
    in
    match outcome with
    | Ok turn -> check string "live response" "MASC_CLAUDE_LIVE_OK" turn.text
    | Error error -> fail (Runtime_claude_error.error_to_string error)
;;

(* The argv is the contract with the installed CLI. These pin how
   [config.native] selects [--tools] and what [--allowedTools] pre-approves. *)
let flag_value argv flag =
  let rec walk = function
    | name :: value :: _ when String.equal name flag -> Some value
    | _ :: rest -> walk rest
    | [] -> None
  in
  walk argv
;;

let native_argv ~native ~dynamic_tools =
  let config =
    { (Runtime_claude_command.default_config ~cwd:"/tmp") with native }
  in
  match
    Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands
      config
      ~dynamic_tools
      ~reasoning_effort:None
      ~session_mode:Runtime_claude_turn.Start
      ~session_id:"11111111-1111-4111-8111-111111111111"
  with
  | Ok argv -> argv
  | Error error -> fail (Runtime_claude_error.error_to_string error)
;;

let stub_dynamic_tool =
  { Runtime_claude_turn.name = "masc_status"
  ; description = "fixture"
  ; input_schema = `Assoc []
  ; loading = Runtime_official_client_tool.On_demand
  ; result_bound = Runtime_official_client_tool.Unbounded
  ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
  ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
      (fun ~call_id:_ _ ->
        { Runtime_claude_turn.success = true
        ; content = "{}"
        ; content_blocks = None; abort_turn = None; on_response_sent = None
        })
  }
;;

(* The CLI loads no settings layer: the argv always carries the bare
   [--setting-sources=] token. *)
let test_command_loads_no_settings_layer () =
  match
    Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands
      (Runtime_claude_command.default_config ~cwd:"/tmp")
      ~dynamic_tools:[]
      ~reasoning_effort:None
      ~session_mode:Runtime_claude_turn.Start
      ~session_id:"11111111-1111-4111-8111-111111111111"
  with
  | Ok argv ->
    check bool "argv carries the bare no-layer token" true
      (List.mem "--setting-sources=" argv)
  | Error error -> fail (Runtime_claude_error.error_to_string error)
;;

(* The MCP server set masc names is the launch's whole set. Without
   [--strict-mcp-config] the client also loads the servers and claude.ai
   connectors of its account, so a launch with no masc tool (a person's
   Keeper turn) still passes the set, empty. *)
let test_toolless_launch_passes_a_strict_empty_mcp_set () =
  let servers argv =
    match flag_value argv "--mcp-config" with
    | None -> fail "argv carries no --mcp-config"
    | Some value -> Yojson.Safe.Util.member "mcpServers" (Yojson.Safe.from_string value)
  in
  let toolless = native_argv ~native:Runtime_native_tools.Native_none ~dynamic_tools:[] in
  check bool "a launch with no tool is strict" true
    (List.mem "--strict-mcp-config" toolless);
  check bool "a launch with no tool names no server" true
    (Yojson.Safe.equal (`Assoc []) (servers toolless));
  let with_tool =
    native_argv ~native:Runtime_native_tools.Native_none ~dynamic_tools:[ stub_dynamic_tool ]
  in
  check bool "a launch with a tool is strict" true
    (List.mem "--strict-mcp-config" with_tool);
  check bool "a launch with a tool names only the masc server" true
    (Yojson.Safe.equal
       (`Assoc [ "masc", `Assoc [ "type", `String "sdk"; "name", `String "masc" ] ])
       (servers with_tool))
;;

(* A start that is never resumed keeps no transcript in the account home: a
   sessionless walk's would hold its input there. It still names its
   session, which the result frames carry. A saved start and a resume keep
   theirs, so a later launch can resume them. *)
let test_unsaved_start_passes_no_session_persistence () =
  let session_id = "11111111-1111-4111-8111-111111111111" in
  let argv session_mode =
    match
      Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands
        (Runtime_claude_command.default_config ~cwd:"/tmp")
        ~dynamic_tools:[]
        ~reasoning_effort:None
        ~session_mode
        ~session_id
    with
    | Ok argv -> argv
    | Error error -> fail (Runtime_claude_error.error_to_string error)
  in
  let unsaved = argv Runtime_claude_turn.Start_unsaved in
  check bool "an unsaved start saves no session" true
    (List.mem "--no-session-persistence" unsaved);
  check bool "an unsaved start names its session" true
    (List.mem ("--session-id=" ^ session_id) unsaved);
  check bool "an unsaved start resumes nothing" false
    (List.exists (String.starts_with ~prefix:"--resume") unsaved);
  check bool "a saved start keeps its session" false
    (List.mem "--no-session-persistence" (argv Runtime_claude_turn.Start));
  check bool "a resume keeps its session" false
    (List.mem "--no-session-persistence"
       (argv (Runtime_claude_turn.Resume { session_id })))
;;

(* A Resume leaves out carried context the session already holds, which
   holds only while the session keeps the system prompt it recorded at its
   first launch; the argv pins that instead of relying on the client default. *)
let test_system_prompt_snapshot_is_pinned_on () =
  let argv session_mode =
    match
      Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands
        (Runtime_claude_command.default_config ~cwd:"/tmp")
        ~dynamic_tools:[]
        ~reasoning_effort:None
        ~session_mode
        ~session_id:"11111111-1111-4111-8111-111111111111"
    with
    | Ok argv -> argv
    | Error error -> fail (Runtime_claude_error.error_to_string error)
  in
  let rec pinned = function
    | "--system-prompt-snapshot" :: value :: _ -> Some value
    | _ :: rest -> pinned rest
    | [] -> None
  in
  List.iter
    (fun (label, session_mode) ->
       check (option string) (label ^ " pins the snapshot on") (Some "on")
         (pinned (argv session_mode)))
    [ "a start", Runtime_claude_turn.Start
    ; ( "a resume"
      , Runtime_claude_turn.Resume
          { session_id = "11111111-1111-4111-8111-111111111111" } )
    ]
;;

(* The declared window reaches the client on every launch: [--autocompact]
   holds for one launch, so a resume without it would compact near the
   model's full window again. Below the client's floor the value is refused
   rather than passed for the client to raise. *)
let test_declared_window_sets_autocompact_on_every_launch () =
  let window =
    match Runtime_claude_command.autocompact_window 400_000 with
    | Ok window -> window
    | Error detail -> fail detail
  in
  let argv autocompact_window session_mode =
    let config =
      { (Runtime_claude_command.default_config ~cwd:"/tmp") with autocompact_window }
    in
    match
      Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands config
        ~dynamic_tools:[] ~reasoning_effort:None ~session_mode
        ~session_id:"11111111-1111-4111-8111-111111111111"
    with
    | Ok argv -> argv
    | Error error -> fail (Runtime_claude_error.error_to_string error)
  in
  let rec flag = function
    | "--autocompact" :: value :: _ -> Some value
    | _ :: rest -> flag rest
    | [] -> None
  in
  List.iter
    (fun (label, session_mode) ->
       check (option string) (label ^ " carries the declared window")
         (Some "400000") (flag (argv (Some window) session_mode));
       check (option string) (label ^ " without a declaration leaves the flag out")
         None (flag (argv None session_mode)))
    [ "a start", Runtime_claude_turn.Start
    ; ( "a resume"
      , Runtime_claude_turn.Resume
          { session_id = "11111111-1111-4111-8111-111111111111" } )
    ];
  check bool "the floor itself is taken" true
    (Result.is_ok
       (Runtime_claude_command.autocompact_window
          Runtime_claude_command.autocompact_window_floor_tokens));
  check bool "a window below the floor is refused" true
    (Result.is_error
       (Runtime_claude_command.autocompact_window
          (Runtime_claude_command.autocompact_window_floor_tokens - 1)))
;;

(* A window the client cannot take is refused when the config is read,
   before any Keeper turn launches the client with it. The Claude Code
   runtime is the default because an official client needs no catalog row. *)
let test_config_refuses_a_window_below_the_autocompact_floor () =
  let config_text order_window =
    Printf.sprintf
      {|
[runtime]
default = "main"

[providers.claude_code]
protocol = "claude-code"
command = "/usr/bin/true"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]
max-context = %d

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
|}
      order_window
  in
  let validate order_window =
    let path = Filename.temp_file "claude-autocompact-window" ".toml" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
      (fun () ->
         Out_channel.with_open_bin path (fun channel ->
           Out_channel.output_string channel (config_text 400_000));
         Runtime_config_commit.validate_config_text ~runtime_config_path:path
           (config_text order_window))
  in
  (match validate 400_000 with
   | Ok () -> ()
   | Error detail -> failf "a window at or above the floor must load: %s" detail);
  match validate 50_000 with
  | Ok () -> fail "a window below the autocompact floor must not load"
  | Error detail ->
    let names fragment =
      let rec at i =
        i + String.length fragment <= String.length detail
        && (String.sub detail i (String.length fragment) = fragment || at (i + 1))
      in
      at 0
    in
    check bool "names the order" true (names "runtime.orders.main.");
    check bool "names the client floor" true
      (names (string_of_int Runtime_claude_command.autocompact_window_floor_tokens))
;;

let test_system_prompt_flag_is_omitted_when_unset () =
  let argv system_prompt =
    let config = {(Runtime_claude_command.default_config ~cwd:"/tmp") with system_prompt} in
    match Runtime_claude_command.command
      ~system_prompt_file:(Option.map (fun _ -> "/tmp/private-system.txt") system_prompt) ~prompt_notations:Runtime_claude_command.Mentions_and_commands
      config ~dynamic_tools:[] ~reasoning_effort:None ~session_mode:Runtime_claude_turn.Start
      ~session_id:"11111111-1111-4111-8111-111111111111" with
    | Ok argv -> argv
    | Error error -> fail (Runtime_claude_error.error_to_string error)
  in
  check (option string) "unset prompt has no replacement file" None
    (flag_value (argv None) "--system-prompt-file");
  check (option string) "configured prompt uses its prepared file"
    (Some "/tmp/private-system.txt")
    (flag_value (argv (Some (Runtime_claude_command.Replace_for_session "keeper instructions")))
       "--system-prompt-file")
;;

let test_system_file_keeps_large_context_off_argv () =
  let prompt = String.make (256 * 1024) 'x' in
  let config =
    { (Runtime_claude_command.default_config ~cwd:"/tmp") with
      system_prompt = Some (Runtime_claude_command.Replace_for_session prompt)
    }
  in
  (match Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands config
      ~dynamic_tools:[] ~reasoning_effort:None ~session_mode:Start
      ~session_id:"11111111-1111-4111-8111-111111111111" with
   | Error (Invalid_config _) -> ()
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "configured context silently fell back to inline argv");
  match Runtime_claude_command.command ~system_prompt_file:(Some "/tmp/private-system.txt") ~prompt_notations:Runtime_claude_command.Mentions_and_commands
      config ~dynamic_tools:[] ~reasoning_effort:None ~session_mode:Start
      ~session_id:"11111111-1111-4111-8111-111111111111" with
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok argv ->
    check (option string) "the engine keeps the session prompt" (Some "on")
      (flag_value argv "--system-prompt-snapshot");
    check (option string) "replacement file flag" (Some "/tmp/private-system.txt")
      (flag_value argv "--system-prompt-file");
    check (option string) "prompt bytes are absent from argv" None
      (flag_value argv "--system-prompt");
    check bool "no argument contains the large context" false (List.mem prompt argv)
;;

let test_native_posture_selects_tools_flag () =
  let argv posture = native_argv ~native:posture ~dynamic_tools:[] in
  (* Every posture names ToolSearch (#36798): a --tools list without it also
     turns off the CLI's deferred MCP schema loading. [none] still disables
     every built-in that touches the machine; the lookup observes nothing. *)
  check (option string) "none keeps only the schema lookup" (Some "ToolSearch")
    (flag_value (argv Runtime_native_tools.Native_none) "--tools");
  check (option string) "read adds the schema lookup to the read set" (Some "Read,Glob,Grep,ToolSearch")
    (flag_value (argv Runtime_native_tools.Native_read) "--tools");
  check (option string) "full enables the default set" (Some "default")
    (flag_value (argv Runtime_native_tools.Native_full) "--tools")
;;

let test_no_built_in_is_preapproved_and_reads_stay_in_the_cwd () =
  check (option string)
    "read with no MCP tools passes no allowlist"
    None
    (flag_value
       (native_argv ~native:Runtime_native_tools.Native_read ~dynamic_tools:[])
       "--allowedTools");
  check (option string)
    "read allows only the MCP names"
    (Some "mcp__masc__masc_status")
    (flag_value
       (native_argv
          ~native:Runtime_native_tools.Native_read
          ~dynamic_tools:[ stub_dynamic_tool ])
       "--allowedTools");
  let blocks native =
    match flag_value (native_argv ~native ~dynamic_tools:[]) "--settings" with
    | None -> false
    | Some settings ->
      Yojson.Safe.Util.(
        Yojson.Safe.from_string settings
        |> member "permissions"
        |> member "blockReadsOutsideWorkingDirectories")
      = `Bool true
  in
  List.iter
    (fun (label, native) ->
       check bool (label ^ " refuses reads outside the cwd") true (blocks native))
    [ "none", Runtime_native_tools.Native_none
    ; "read", Runtime_native_tools.Native_read
    ; "full", Runtime_native_tools.Native_full
    ]
;;

let test_system_prompt_file_is_written_on_the_pool_and_never_stays () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let contents = String.make 100_000 'p' in
  let prompt_files () =
    Sys.readdir (Runtime_process_folder.temp_dir ())
    |> Array.to_list
    |> List.filter (String.starts_with ~prefix:"claude-system-")
    |> List.sort String.compare
  in
  let with_file use =
    Runtime_claude_code.with_system_prompt_file
      ~with_admission_timeout:(fun write -> write ())
      (Some contents)
      (function
      | None -> fail "a prompt was given but no file was made"
      | Some path -> use path)
  in
  let finished =
    with_file (fun path ->
      check bool "absolute path" false (Filename.is_relative path);
      check int "owner only" 0o600 ((Unix.stat path).st_perm land 0o777);
      check string "in the folder of this process" (Runtime_process_folder.temp_dir ())
        (Filename.dirname path);
      check string "the whole prompt" contents
        (In_channel.with_open_bin path In_channel.input_all);
      path)
  in
  check bool "removed after use" false (Sys.file_exists finished);
  let raised = ref None in
  (match with_file (fun path -> raised := Some path; raise Exit) with
   | () -> fail "the exception was lost"
   | exception Exit -> ());
  check (option bool) "removed after an exception" (Some false)
    (Option.map Sys.file_exists !raised);
  let cancelled = ref None in
  Eio.Fiber.first
    (fun () -> with_file (fun path -> cancelled := Some path; Eio.Fiber.await_cancel ()))
    (fun () -> while Option.is_none !cancelled do Eio.Fiber.yield () done);
  check (option bool) "removed after a cancellation" (Some false)
    (Option.map Sys.file_exists !cancelled);
  (* The turn ends while the only worker is busy: the job that waits its turn
     never writes, and the turn does not wait for the worker. *)
  let busy = Atomic.make false and release = Atomic.make false in
  let named_before = prompt_files () in
  Eio.Fiber.both
    (fun () ->
      Domain_pool_ref.submit_cpu_or_inline ~name:"busy-worker" (fun () ->
        Atomic.set busy true;
        while not (Atomic.get release) do Domain.cpu_relax () done))
    (fun () ->
      Fun.protect ~finally:(fun () -> Atomic.set release true)
      @@ fun () ->
      while not (Atomic.get busy) do Eio.Fiber.yield () done;
      Eio.Fiber.first
        (fun () -> with_file (fun _ -> fail "the client was launched"))
        Eio.Fiber.yield);
  check (list string) "a waiting job writes nothing" named_before (prompt_files ());
  check bool "written on the pool" true
    (String_util.contains_substring (Yojson.Safe.to_string (Pool_wait.to_json ()))
       "write_system_prompt_file_on_pool")
;;

(* The first wait of a turn with native tools is the look for a person's
   account folder. A turn without them skips that and waits for the client's
   program. *)
let test_a_wait_for_a_worker_is_bounded () =
  with_fixture [ Emit assistant; Emit result ] (fun path ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Domain_pool_ref.set pool;
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests
    @@ fun () ->
    let started, announce_started = Eio.Promise.create () in
    let release, release_worker = Eio.Promise.create () in
    let held =
      Domain_pool.submit_cpu_async ~name:__FUNCTION__ ~sw pool (fun () ->
        Eio.Promise.resolve announce_started ();
        Eio.Promise.await release)
    in
    (* Release before the switch joins the held job, also on a failed check. *)
    Fun.protect ~finally:(fun () -> Eio.Promise.resolve release_worker ()) (fun () ->
      Eio.Time.with_timeout_exn clock 10.0 (fun () ->
        Eio.Promise.await started;
        List.iter
          (fun (name, native) ->
            let config =
              { (Runtime_claude_command.default_config ~cwd:"/tmp") with
                cli_path = path
              ; native
              ; admission_timeout_s = 0.3
              }
            in
            match
              Runtime_claude_code.run_turn
                ~mgr:(Eio.Stdenv.process_mgr env)
                ~clock
                ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
                ~on_spawned:(fun () -> fail (name ^ ": the client was started"))
                ~account:(fixture_account ())
                config
                ~prompt:"fixture"
                ~images:[]
            with
            | Error (Runtime_claude_error.Timeout { seconds; _ }) ->
              check (float 0.001) (name ^ ": admission bound") 0.3 seconds
            | Error error -> fail (Runtime_claude_error.error_to_string error)
            | Ok _ -> fail (name ^ ": an occupied worker admitted a turn"))
          [ "native tools", Runtime_native_tools.Native_read
          ; "no native tools", Runtime_native_tools.Native_none
          ]));
    Eio.Promise.await_exn held)
;;

let suites =
  [ ( "native posture argv (RFC-0390)"
    , [ test_case
            "posture selects --tools"
            `Quick
            test_native_posture_selects_tools_flag
      ; Alcotest.test_case
            "command loads no settings layer"
            `Quick
            test_command_loads_no_settings_layer
      ; test_case "a tool-less launch passes a strict empty MCP set" `Quick
            test_toolless_launch_passes_a_strict_empty_mcp_set
      ; test_case "an unsaved start passes --no-session-persistence" `Quick
            test_unsaved_start_passes_no_session_persistence
      ; test_case "system prompt snapshot is pinned on" `Quick
            test_system_prompt_snapshot_is_pinned_on
      ; test_case "declared window sets autocompact on every launch" `Quick
            test_declared_window_sets_autocompact_on_every_launch
      ; test_case "config refuses a window below the autocompact floor" `Quick
            test_config_refuses_a_window_below_the_autocompact_floor
      ; test_case "large system context uses file argv" `Quick test_system_file_keeps_large_context_off_argv
      ; test_case
            "an unset system prompt omits the flag"
            `Quick
            test_system_prompt_flag_is_omitted_when_unset
      ; test_case
            "no built-in is pre-approved and reads stay in the cwd"
            `Quick
            test_no_built_in_is_preapproved_and_reads_stay_in_the_cwd
      ] )
  ; ( "system prompt file"
    , [ test_case "written on the pool, never left behind" `Quick
          test_system_prompt_file_is_written_on_the_pool_and_never_stays
      ] )
  ; ( "worker wait"
    , [ test_case "a busy worker does not hold a turn past admission" `Quick
          test_a_wait_for_a_worker_is_bounded
      ] )
  ; ( "session"
    , [ test_case "resume identity" `Quick test_resume_preserves_session_identity
      ] )
  ; ( "images"
    , [ test_case "image reaches the CLI user message" `Quick
            test_image_reaches_the_cli_user_message
      ; test_case "unsupported media type is rejected" `Quick
            (fun () -> test_unsupported_image_media_type_is_rejected ())
      ; test_case "malformed Base64 image is rejected before client dispatch" `Quick
            (fun () -> test_unsupported_image_media_type_is_rejected
              ~media_type:"image/png" ~base64_data:"%%%" ~expected:"valid Base64" ())
      ] )
  ; ( "live"
    , [ test_case "subscription turn" `Slow test_live_subscription
      ] )
  ]
