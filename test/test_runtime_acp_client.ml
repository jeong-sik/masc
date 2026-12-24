open Alcotest
open Masc

let session_failure_name : Keeper_official_client_session_store.failure -> string = function
  | Transient failure -> Keeper_official_client_session_store.transient_failure_to_string failure
  | Recovery failure -> Keeper_official_client_session_store.recovery_failure_to_string failure
;;

let test_driver_profiles () =
  check string "public driver diagnostic" "Runtime_acp_client.Antigravity"
    (Runtime_acp_client.show_driver Antigravity);
  List.iter
    (fun driver ->
       let name = Runtime_acp_client.driver_to_string driver in
       check string ("the launcher and profile select the same executable for " ^ name)
         (Runtime_official_cli_install.name (Runtime_acp_client.install_client_of_driver driver))
         (Runtime_acp_client.profile_of_driver driver).default_command;
       match Runtime_acp_client.driver_of_string name with
       | Some roundtripped ->
         check bool ("roundtrip " ^ name) true
           (Runtime_acp_client.equal_driver driver roundtripped)
       | None -> failf "driver_of_string failed for %s" name)
    Runtime_acp_client.all_drivers;
  check bool "unknown driver rejected" true
    (Option.is_none (Runtime_acp_client.driver_of_string "unknown_acp_driver"));
  let agy = Runtime_acp_client.profile_of_driver Antigravity in
  check string "agy command" "agy" agy.default_command;
  check (list string) "agy args" [ "acp" ] agy.default_args;
  check bool "agy uses gemini dir MCP config" true
    (agy.mcp_wiring = Runtime_acp_client.Gemini_dir_mcp_config);
  check bool "agy uses _meta systemPrompt append" true
    (agy.system_prompt_channel = Runtime_acp_client.Meta_antigravity_append);
  check bool "agy input excludes cached" true
    (agy.input_accounting = Runtime_acp_client.Exclusive_of_cached);
  check bool "agy output includes thought" true
    (agy.output_accounting = Runtime_acp_client.Inclusive_of_thought);
  let kimi = Runtime_acp_client.profile_of_driver Kimi_code in
  check string "kimi command" "kimi" kimi.default_command;
  check bool "kimi supports --skills-dir" true kimi.supports_skills_dir_flag;
  check bool "kimi uses session/new HTTP MCP" true
    (kimi.mcp_wiring = Runtime_acp_client.Session_new_http_mcp);
  check bool "kimi MCP grammar locked to live-verified Mcp_double_underscore" true
    (kimi.mcp_identifier_syntaxes = [ Runtime_acp_client.Mcp_double_underscore ]);
  let vibe = Runtime_acp_client.profile_of_driver Mistral_vibe in
  check string "vibe command" "vibe-acp" vibe.default_command;
  check (list string) "vibe strips MISTRAL_API_KEY and an inherited tool allowlist"
    [ "MISTRAL_API_KEY"; "VIBE_ENABLED_TOOLS" ]
    vibe.default_strip_env;
  check bool "vibe uses session/new HTTP MCP" true
    (vibe.mcp_wiring = Runtime_acp_client.Session_new_http_mcp);
  check bool "vibe input includes cached" true
    (vibe.input_accounting = Runtime_acp_client.Inclusive_of_cached);
  check bool "vibe output includes thought" true
    (vibe.output_accounting = Runtime_acp_client.Inclusive_of_thought);
  check bool "agy, kimi and vibe send their token counts over ACP" true
    (List.for_all
       (fun (profile : Runtime_acp_client.driver_profile) ->
          profile.usage_channel = Runtime_acp_client.Usage_over_acp)
       [ agy; kimi; vibe ]);
  check bool "muse writes its token counts to its session journal" true
    ((Runtime_acp_client.profile_of_driver Muse_code).usage_channel
     = Runtime_acp_client.Usage_in_muse_session_journal);
  check bool "agy, vibe and muse show a compaction in their usage" true
    (List.for_all
       (fun (profile : Runtime_acp_client.driver_profile) ->
          profile.compaction_record = Runtime_acp_client.Compaction_in_usage)
       [ agy; vibe; Runtime_acp_client.profile_of_driver Muse_code ]);
  check bool "kimi records its compactions in its session record" true
    (kimi.compaction_record = Runtime_acp_client.Compaction_in_kimi_session_record)
;;

let find_env key arr =
  let prefix = key ^ "=" in
  Array.to_list arr
  |> List.find_map (fun entry ->
       if String.starts_with ~prefix entry
       then Some (String.sub entry (String.length prefix) (String.length entry - String.length prefix))
       else None)
;;

let test_build_environment () =
  let base_env =
    [| "PATH=/usr/bin"
     ; "MISTRAL_API_KEY=exhausted-key"
     ; "AGY_CLI_DISABLE_AUTO_UPDATE=false"
     ; "EXTRA_SECRET=drop-me"
    |]
  in
  let vibe_env =
    Runtime_acp_client.For_testing.build_environment
      ~base_env
      ~driver:Mistral_vibe
      ~extra_strip_env:[ "EXTRA_SECRET" ]
  in
  check (option string) "vibe strips MISTRAL_API_KEY" None
    (find_env "MISTRAL_API_KEY" vibe_env);
  check (option string) "vibe strips extra env" None
    (find_env "EXTRA_SECRET" vibe_env);
  check (option string) "vibe preserves PATH" (Some "/usr/bin")
    (find_env "PATH" vibe_env);
  let agy_env =
    Runtime_acp_client.For_testing.build_environment
      ~base_env
      ~driver:Antigravity
      ~extra_strip_env:[]
  in
  check (option string) "agy disables auto update" (Some "true")
    (find_env "AGY_CLI_DISABLE_AUTO_UPDATE" agy_env);
  let kimi_env =
    Runtime_acp_client.For_testing.build_environment
      ~base_env
      ~driver:Kimi_code
      ~extra_strip_env:[ "EXTRA_SECRET" ]
  in
  check (option string) "kimi strips extra env" None
    (find_env "EXTRA_SECRET" kimi_env);
  check (option string) "kimi preserves PATH" (Some "/usr/bin")
    (find_env "PATH" kimi_env)
;;

(* Vibe takes the posture as its [enabled_tools] allowlist, so the list a
   host is spawned with is the posture itself. An allowlist the MASC server
   inherited never reaches the host, at any posture. *)
let test_vibe_takes_the_posture_as_its_tool_allowlist () =
  let base_env = [| "PATH=/usr/bin"; {|VIBE_ENABLED_TOOLS=["bash"]|} |] in
  let masc =
    { Runtime_acp_client.name = "masc"
    ; url = "http://127.0.0.1:9/mcp"
    ; headers = []
    ; tool_names = [ "masc_status" ]
    }
  in
  let allowlists ?mcp_server posture =
    Runtime_acp_client.For_testing.host_environment
      ~base_env ~driver:Mistral_vibe ~extra_strip_env:[] ~git_author_environment:[]
      ?mcp_server posture
    |> Array.to_list
    |> List.filter (String.starts_with ~prefix:"VIBE_ENABLED_TOOLS=")
  in
  let allowlist tools = [ "VIBE_ENABLED_TOOLS=" ^ tools ] in
  check (list string) "none: the MASC bridge and the session plan"
    (allowlist {|["masc_*","todo"]|})
    (allowlists ~mcp_server:masc (Some Runtime_native_tools.Native_none));
  check (list string) "read: also read_file"
    (allowlist {|["masc_*","todo","read_file"]|})
    (allowlists ~mcp_server:masc (Some Runtime_native_tools.Native_read));
  check (list string) "full: no list, and the inherited one is gone" []
    (allowlists ~mcp_server:masc (Some Runtime_native_tools.Native_full));
  check (list string) "no posture is none"
    (allowlist {|["masc_*","todo"]|})
    (allowlists ~mcp_server:masc None);
  check (list string) "no bridge leaves the session plan only"
    (allowlist {|["todo"]|})
    (allowlists (Some Runtime_native_tools.Native_none));
  check (option string) "PATH is kept" (Some "/usr/bin")
    (find_env "PATH"
       (Runtime_acp_client.For_testing.host_environment
          ~base_env ~driver:Mistral_vibe ~extra_strip_env:[] ~git_author_environment:[]
          (Some Runtime_native_tools.Native_none)))
;;

let test_parse_wire_updates_and_usage () =
  let text_ev =
    `Assoc
      [ "sessionUpdate", `String "agent_message_chunk"
      ; "content", `Assoc [ "type", `String "text"; "text", `String "hello" ]
      ]
    |> Runtime_acp_client.For_testing.parse_session_update ~driver:Antigravity
  in
  check bool "text delta parsed" true
    (text_ev = Some (Runtime_acp_client.Text_delta { text = "hello"; message_id = None }));
  let thought_ev =
    `Assoc
      [ "sessionUpdate", `String "agent_thought_chunk"
      ; "content", `Assoc [ "type", `String "text"; "text", `String "pondering" ]
      ]
    |> Runtime_acp_client.For_testing.parse_session_update ~driver:Antigravity
  in
  check bool "thought delta parsed" true
    (thought_ev = Some (Runtime_acp_client.Thought_delta "pondering"));
  let usage_ev =
    `Assoc
      [ "sessionUpdate", `String "usage_update"
      ; "used", `Int 11651
      ; "size", `Int 1048576
      ]
    |> Runtime_acp_client.For_testing.parse_session_update ~driver:Antigravity
  in
  (match usage_ev with
   | Some (Runtime_acp_client.Usage_updated { used = Some 11651; size = Some 1048576; _ }) -> ()
   | _ -> fail "expected Usage_updated with used=11651 size=1048576");
  let mode_ev =
    `Assoc
      [ "sessionUpdate", `String "current_mode_update"
      ; "currentModeId", `String "auto-approve"
      ]
    |> Runtime_acp_client.For_testing.parse_session_update ~driver:Antigravity
  in
  check bool "mode update parsed" true
    (mode_ev = Some (Runtime_acp_client.Mode_updated "auto-approve"));
  let usage =
    `Assoc
      [ "usage", `Assoc
          [ "inputTokens", `Int 15716
          ; "outputTokens", `Int 542
          ; "cachedReadTokens", `Int 17945
          ; "cachedWriteTokens", `Int 0
          ; "thoughtTokens", `Int 405
          ; "totalTokens", `Int 34203
          ]
      ]
    |> Runtime_acp_client.For_testing.parse_prompt_usage
  in
  check int "input_tokens" 15716 usage.input_tokens;
  check int "output_tokens" 542 usage.output_tokens;
  check (option int) "cached_read_tokens" (Some 17945) usage.cached_read_tokens;
  check (option int) "a reported zero cache write" (Some 0) usage.cached_write_tokens;
  check int "thought_tokens" 405 usage.thought_tokens;
  check int "total_tokens" 34203 usage.total_tokens
;;

(* Pinned directly to live PR #54358 wire payloads for Antigravity and Mistral Vibe. *)
let test_driver_aware_usage_normalization () =
  let vibe_wire : Runtime_acp_client.usage =
    { input_tokens = 26920
    ; output_tokens = 166
    ; cached_read_tokens = Some 26112
    ; cached_write_tokens = Some 0
    ; thought_tokens = 0
    ; total_tokens = 27086
    ; context_used = Some 9322
    ; context_size = Some 400000
    }
  in
  let vibe_api =
    Keeper_acp_runtime.For_testing.api_usage_of_acp_usage ~driver:Mistral_vibe vibe_wire
  in
  check int "vibe input_tokens does not double-count cached_read_tokens" 26920
    vibe_api.input_tokens;
  check int "vibe output_tokens" 166 vibe_api.output_tokens;
  check int "vibe cache_read_input_tokens" 26112 vibe_api.cache_read_input_tokens;
  let agy_wire : Runtime_acp_client.usage =
    { input_tokens = 12929
    ; output_tokens = 401
    ; cached_read_tokens = Some 8558
    ; cached_write_tokens = Some 0
    ; thought_tokens = 273
    ; total_tokens = 21888
    ; context_used = Some 11093
    ; context_size = Some 1048576
    }
  in
  let agy_api =
    Keeper_acp_runtime.For_testing.api_usage_of_acp_usage ~driver:Antigravity agy_wire
  in
  check int "agy input_tokens adds exclusive input + cached_read" (12929 + 8558)
    agy_api.input_tokens;
  check int "agy output_tokens does not double-count thought_tokens" 401
    agy_api.output_tokens;
  check int "agy cache_read_input_tokens" 8558 agy_api.cache_read_input_tokens
;;

let test_stop_reason_mapping () =
  let map = Keeper_acp_runtime.For_testing.stop_reason_of_acp_stop_reason in
  check bool "End_turn -> EndTurn" true (map End_turn = Agent_core.Types.EndTurn);
  check bool "Max_tokens -> MaxTokens" true (map Max_tokens = Agent_core.Types.MaxTokens);
  check bool "Refusal -> Refusal" true (map Refusal = Agent_core.Types.Refusal);
  check bool "Max_turn_requests -> PauseTurn" true
    (map Max_turn_requests = Agent_core.Types.PauseTurn);
  check bool "Cancelled -> PauseTurn" true (map Cancelled = Agent_core.Types.PauseTurn);
  check bool "Other -> PauseTurn" true
    (map (Other_stop_reason "custom") = Agent_core.Types.PauseTurn)
;;

let test_compaction_detection () =
  let fell = Runtime_acp_client.For_testing.occupancy_fell in
  check bool "a count below the session's last count is compaction" true
    (fell ~prior_context_used:(Some 10000) [ 9500 ]);
  check bool "an equal count is not compaction" false
    (fell ~prior_context_used:(Some 15000) [ 15000 ]);
  check bool "growth is not compaction" false
    (fell ~prior_context_used:(Some 15000) [ 18000; 22000 ]);
  check bool "no count before the prompt and growth is not compaction" false
    (fell ~prior_context_used:None [ 15000; 16000 ]);
  check bool "a prompt with no count is not compaction" false
    (fell ~prior_context_used:(Some 15000) []);
  check bool "a drop inside the prompt is compaction though the prompt ends higher" true
    (fell ~prior_context_used:(Some 300000) [ 320000; 380000; 40000; 330000 ]);
  check bool "a first count below the last one is compaction though the prompt ends higher"
    true
    (fell ~prior_context_used:(Some 300000) [ 40000; 330000 ]);
  check bool "a drop inside a prompt with no count before it is compaction" true
    (fell ~prior_context_used:None [ 200000; 30000 ])
;;

let test_toml_materialization_all_three_drivers () =
  let source =
    {|
[providers.agy_test]
protocol = "acp"
driver = "antigravity"
command = "agy"
args = ["acp"]

[providers.kimi_test]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
args = ["acp"]

[providers.vibe_test]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
strip-env = ["MISTRAL_API_KEY"]
mode = "auto-approve"

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "antigravity", model = "gemini-4-neon-high" },
  { service = "kimi_code", model = "kimi-code/k3.1-pro" },
  { service = "mistral_vibe", model = "mistral-medium-3.5" },
]

[runtime.services.antigravity.models.gemini-4-neon-high]
max-context = 1048576

[runtime.services.kimi_code.models."kimi-code/k3.1-pro"]
max-context = 1048576

[runtime.services.mistral_vibe.models."mistral-medium-3.5"]
max-context = 262144
|}
  in
  let cfg =
    match Runtime_toml.parse_string source with
    | Ok cfg -> cfg
    | Error errs ->
      failf "parse failed: %s"
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  in
  let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
  check int "zero dropped ACP bindings" 0 (List.length dropped);
  check int "three materialized ACP runtimes" 3 (List.length runtimes);
  let find_acp id =
    match List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes with
    | Some { execution = Runtime_execution.Acp exec; _ } -> exec
    | Some _ -> failf "%s did not materialize as Runtime_execution.Acp" id
    | None -> failf "missing materialized runtime %s" id
  in
  let agy = find_acp "agy_test.gemini-4-neon-high" in
  check bool "agy driver" true (Runtime_acp_client.equal_driver Antigravity agy.driver);
  let kimi = find_acp "kimi_test.kimi-code-k3.1-pro" in
  check bool "kimi driver" true (Runtime_acp_client.equal_driver Kimi_code kimi.driver);
  let vibe = find_acp "vibe_test.mistral-medium-3.5" in
  check bool "vibe driver" true (Runtime_acp_client.equal_driver Mistral_vibe vibe.driver);
  check (list string) "vibe strip_env" [ "MISTRAL_API_KEY" ] vibe.strip_env;
  check (option string) "vibe mode" (Some "auto-approve") vibe.mode
;;

(* A host that takes no compaction point, or a protocol that starts no ACP
   host, refuses the key at load, so the operator's point is never left
   unused. *)
let test_compaction_point_on_a_host_without_one_drops_the_binding () =
  let source =
    {|
[providers.kimi_test]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
args = ["acp"]

[providers.vibe_test]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"

[providers.agy_test]
protocol = "acp"
driver = "antigravity"
command = "agy"
args = ["acp"]

[providers.muse_test]
protocol = "acp"
driver = "muse_code"
command = "muse"
args = ["acp"]

[providers.http_test]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "muse_code", model = "muse-spark-1.3", agent-compaction-threshold = 0.95 },
  { service = "kimi_code", model = "m_kimi", agent-compaction-threshold = 0.95 },
  { service = "mistral_vibe", model = "m_vibe", agent-compaction-threshold = 0.95 },
  { service = "antigravity", model = "m_agy", agent-compaction-threshold = 0.95 },
  { service = "http_test", model = "m_http", agent-compaction-threshold = 0.95 },
]

[runtime.services.muse_code.models."muse-spark-1.3"]
max-context = 400000

[runtime.services.kimi_code.models.m_kimi]
max-context = 400000

[runtime.services.mistral_vibe.models.m_vibe]
max-context = 400000

[runtime.services.antigravity.models.m_agy]
max-context = 400000

[runtime.services.http_test.models.m_http]
max-context = 8192
tools-support = false
|}
  in
  let cfg =
    match Runtime_toml.parse_string source with
    | Ok cfg -> cfg
    | Error errs ->
      failf "parse failed: %s"
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  in
  let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
  check (list string) "muse takes the point"
    [ "muse_test.muse-spark-1.3-agent-compaction-threshold-0.95" ]
    (List.map (fun (rt : Runtime_instance.t) -> rt.id) runtimes);
  check (list string) "agy, kimi, vibe and an HTTP lane are dropped with the reason"
    [ "model \"m_agy-agent-compaction-threshold-0.95\" declares agent-compaction-threshold, \
       but the antigravity host takes no compaction point"
    ; "model \"m_http-agent-compaction-threshold-0.95\" declares agent-compaction-threshold, \
       but protocol openai-compatible-http starts no ACP host to take it"
    ; "model \"m_kimi-agent-compaction-threshold-0.95\" declares agent-compaction-threshold, \
       but the kimi_code host takes no compaction point"
    ; "model \"m_vibe-agent-compaction-threshold-0.95\" declares agent-compaction-threshold, \
       but the mistral_vibe host takes no compaction point"
    ]
    (List.sort
       String.compare
       (List.map (fun (_, reason) -> Runtime_config_error.string_of_drop_reason reason) dropped))
;;

(* ── Muse Code (muse acp 1.4.25, live-verified 2026-11-24) ────────────────── *)

let muse_observer_flags =
  List.concat_map
    (fun name ->
       [ "-c"
       ; Printf.sprintf "runtime_capabilities.plugin:tbh-reminders:reminder:%s.enabled=false" name
       ])
    [ "memory"
    ; "skill-reminder"
    ; "verify-reminder"
    ; "goal-reminder"
    ; "todo-reminder"
    ; "scope-reminder"
    ]
;;

let muse_contributor_flags mode = [ "--contributor-mode"; mode ]

(* [start] lists the installed Muse plugins with [<cli> plugins list --json]
   and the personal skills with [<cli> skills list --source user --json]
   before it spawns the host. A stand-in host written in Python runs behind
   this shim, which answers both listings with nothing. *)
let muse_python_shim ~dir =
  let shim = Filename.concat dir "muse-shim" in
  Out_channel.with_open_text shim (fun oc -> output_string oc
    {|#!/bin/sh
if [ "$1" = plugins ]; then
  printf '{"plugins":[]}\n'
  exit 0
fi
if [ "$1" = skills ]; then
  printf '{"skills":[],"diagnostics":[]}\n'
  exit 0
fi
exec python3 "$@"
|});
  Unix.chmod shim 0o755;
  shim
;;

let acp_execution_of_driver driver =
  let config : Runtime_execution.acp_client =
    { driver
    ; cli_path = "cli"
    ; args = []
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_client.keep_cli_default
    ; effort = None
    ; mode = None
    ; contributor_mode = Runtime_acp_client.default_contributor_mode
    ; oauth_source = None
    }
  in
  Runtime_execution.Acp config
;;

let test_muse_profile () =
  let muse = Runtime_acp_client.profile_of_driver Runtime_acp_client.Muse_code in
  check string "muse command" "muse" muse.default_command;
  check (list string) "muse default args" [ "acp" ] muse.default_args;
  check bool "muse uses session/new HTTP MCP" true
    (muse.mcp_wiring = Runtime_acp_client.Session_new_http_mcp);
  check bool "muse MCP grammar locked to live-verified Mcp_double_underscore" true
    (muse.mcp_identifier_syntaxes = [ Runtime_acp_client.Mcp_double_underscore ]);
  check (list (pair string string)) "muse pins the launcher update check off"
    [ "MUSE_NO_AUTO_UPDATE", "1" ] muse.env_set;
  check (list string) "muse pins onRequest under none and read, allowAll under full"
    [ "onRequest"; "onRequest"; "allowAll" ]
    [ muse.mode_for_native_none; muse.mode_for_native_read; muse.mode_for_native_full ];
  check bool "muse takes effort when its process starts" true
    (muse.effort_channel = Runtime_acp_client.Effort_at_start)
;;

let test_muse_refuses_unsupported_config_before_spawn () =
  let cwd = Filename.temp_dir "masc-muse-native-none-" "" in
  Fun.protect ~finally:(fun () -> Unix.rmdir cwd) (fun () ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
        let config =
          { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd) with
            cli_path = Filename.concat cwd "missing-executable"
          }
        in
        let error =
          testable
            (fun fmt e -> Format.pp_print_string fmt (Runtime_acp_client.error_to_string e))
            ( = )
        in
        let start ~config ~native_posture =
          Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
            ~native_posture () |> Result.map Runtime_acp_client.close
        in
        check
          (result unit error)
          "rejects an explicit credential file before falling back to host sign-in"
          (Error (Runtime_acp_client.Invalid_config
                    "ACP driver muse_code requires host sign-in with the credential file binding unset"))
          (start ~config:{ config with oauth_source = Some (Filename.concat cwd "missing-credential") }
             ~native_posture:Runtime_native_tools.Native_read))))
;;

let test_only_muse_takes_a_compaction_point () =
  check bool "muse takes one" true
    (Runtime_acp_client.takes_compaction_point Runtime_acp_client.Muse_code);
  check bool "kimi, vibe and agy take none" false
    (List.exists
       Runtime_acp_client.takes_compaction_point
       [ Kimi_code; Mistral_vibe; Antigravity ])
;;

let test_muse_argv_and_environment () =
  let cfg = Runtime_acp_client.default_config ~driver:Runtime_acp_client.Muse_code ~cwd:"/tmp" in
  let masc =
    { Runtime_acp_client.name = "masc"
    ; url = "http://127.0.0.1:9/mcp"
    ; headers = []
    ; tool_names = [ "masc_status"; "keeper_skill" ]
    }
  in
  let argv ?native_posture ?mcp_server cfg =
    Runtime_acp_client.For_testing.build_argv ?native_posture ?mcp_server cfg
      ~gemini_dir:None
  in
  let toolset names = [ "-c"; "run.toolset=" ^ names ] in
  let trusted =
    [ "muse"; "acp"; "--trust-workspace" ]
    @ muse_observer_flags
    @ muse_contributor_flags "off"
  in
  check (list string) "none offers the MCP server's tools only"
    (trusted @ toolset {|["mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none ~mcp_server:masc cfg);
  check (list string) "read adds read_file and search"
    (trusted @ toolset {|["read_file","search","mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_read ~mcp_server:masc cfg);
  (* A name that matches no tool fails the host's first turn, and a server that
     lists no tool matches nothing, so the server is left out of the list. *)
  check (list string) "a server that lists no tool is left out under none"
    (trusted @ toolset "[]")
    (argv ~native_posture:Runtime_native_tools.Native_none
       ~mcp_server:{ masc with tool_names = [] } cfg);
  check (list string) "a server that lists no tool is left out under read"
    (trusted @ toolset {|["read_file","search"]|})
    (argv ~native_posture:Runtime_native_tools.Native_read
       ~mcp_server:{ masc with tool_names = [] } cfg);
  check (list string) "the list names the server the session carries"
    (trusted @ toolset {|["mcp__other__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none
       ~mcp_server:{ masc with name = "other" } cfg);
  check (list string) "without an MCP server none offers no tool at all"
    (trusted @ toolset "[]")
    (argv ~native_posture:Runtime_native_tools.Native_none cfg);
  check (list string) "an unstated posture takes the none side"
    (trusted @ toolset {|["mcp__masc__*"]|})
    (argv ~mcp_server:masc cfg);
  check (list string) "full leaves the host's default tools"
    trusted
    (argv ~native_posture:Runtime_native_tools.Native_full ~mcp_server:masc cfg);
  let effort_cfg = { cfg with args = [ "acp"; "-c"; "reasoning_effort=\"low\"" ] } in
  check (list string) "operator args replace the defaults and keep the required flags"
    ([ "muse"; "acp"; "-c"; "reasoning_effort=\"low\""; "--trust-workspace" ]
     @ muse_observer_flags
     @ muse_contributor_flags "off"
     @ toolset {|["read_file","search","mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_read ~mcp_server:masc effort_cfg);
  check (list string) "a compaction point is passed as the limit and its soft and hard fractions"
    (trusted
     @ [ "-c"
       ; "context_compaction.provider_context_limit_tokens=400000"
       ; "-c"
       ; "context_compaction.soft_threshold=0.95"
       ; "-c"
       ; "context_compaction.hard_threshold=1.0"
       ]
     @ toolset {|["mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none ~mcp_server:masc
       { cfg with
         agent_compaction =
           Some { Runtime_acp_client.limit_tokens = 400_000; threshold = 0.95 }
       });
  check (list string) "a declared contributor mode is passed on every start"
    ([ "muse"; "acp"; "--trust-workspace" ]
     @ muse_observer_flags
     @ muse_contributor_flags "on"
     @ toolset {|["mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none ~mcp_server:masc
       { cfg with contributor_mode = Runtime_acp_client.Contributor_on });
  check (list string) "a declared effort is a setting of the process"
    (trusted @ [ "-c"; {|reasoning_effort="low"|} ] @ toolset {|["mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none ~mcp_server:masc
       { cfg with start_effort = Some Llm_provider.Reasoning_effort.Low });
  let env =
    Runtime_acp_client.For_testing.build_environment
      ~base_env:[| "PATH=/usr/bin"; "MUSE_NO_AUTO_UPDATE=0"; "META_API_KEY=key" |]
      ~driver:Runtime_acp_client.Muse_code
      ~extra_strip_env:[ "META_API_KEY" ]
  in
  check (option string) "update check stays off over an inherited value" (Some "1")
    (find_env "MUSE_NO_AUTO_UPDATE" env);
  check (option string) "operator strip-env drops the key" None (find_env "META_API_KEY" env);
  check (option string) "PATH is kept" (Some "/usr/bin") (find_env "PATH" env)
;;

(* A stand-in [muse] reads a fixture inventory and reports one hook per
   plugin. As an ACP host it records the arguments it starts with. *)
let with_variable name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Unix.putenv name value
      | None -> Unix.unsetenv name)
    f
;;

let muse_stand_in_host ~dir =
  let script = Filename.concat dir "muse" in
  Out_channel.with_open_text script (fun oc -> output_string oc
    {|#!/usr/bin/env python3
import json, os, sys
with open(sys.argv[1], "w") as out:
    json.dump(sys.argv[2:], out)
with open(sys.argv[1] + ".env", "w") as out:
    data = os.path.expanduser("~/.local/share/muse/")
    unpacked = [data + name for name in ("skills/bundled", "plugins/cache/builtin")]
    json.dump({"HOME": os.environ.get("HOME"),
               "unpacked": [os.readlink(p) if os.path.islink(p) else None for p in unpacked]}, out)
for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
  Unix.chmod script 0o755;
  script
;;

(* [start] hands its posture and its MCP server to [build_argv]: dropping
   either would spawn the host with a different tool list than the posture
   allows, and the argv test above calls [build_argv] directly. *)
let test_muse_start_spawns_the_host_with_the_posture_toolset () =
  let cwd = Filename.temp_dir "muse-toolset-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    with_variable "XDG_CONFIG_HOME" cwd @@ fun () ->
    let script = muse_stand_in_host ~dir:cwd and argv_file = Filename.concat cwd "argv" in
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    let host_args ?(tool_names = [ "masc_status" ]) posture =
      Eio.Switch.run @@ fun sw ->
      let config = { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd) with
                     cli_path = script; args = [argv_file] } in
      let mcp_server =
        { Runtime_acp_client.name = "masc"
        ; url = "http://127.0.0.1:9/mcp"
        ; headers = []
        ; tool_names
        }
      in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~mcp_server ~native_posture:posture () with
      | Error err -> fail (Runtime_acp_client.error_to_string err)
      | Ok client ->
        Runtime_acp_client.close client;
        Yojson.Safe.from_file argv_file |> Yojson.Safe.Util.to_list
        |> List.map Yojson.Safe.Util.to_string
    in
    let required =
      ("--trust-workspace" :: muse_observer_flags) @ muse_contributor_flags "off"
    in
    check (list string) "none"
      (required @ [ "-c"; {|run.toolset=["mcp__masc__*"]|} ])
      (host_args Runtime_native_tools.Native_none);
    check (list string) "read"
      (required @ [ "-c"; {|run.toolset=["read_file","search","mcp__masc__*"]|} ])
      (host_args Runtime_native_tools.Native_read);
    check (list string) "full" required (host_args Runtime_native_tools.Native_full);
    check (list string) "none, server lists no tool"
      (required @ [ "-c"; "run.toolset=[]" ])
      (host_args ~tool_names:[] Runtime_native_tools.Native_none);
    check (list string) "read, server lists no tool"
      (required @ [ "-c"; {|run.toolset=["read_file","search"]|} ])
      (host_args ~tool_names:[] Runtime_native_tools.Native_read))
;;

(* [start] hands its posture and its MCP server to the environment Vibe is
   spawned with; the environment test above calls [host_environment]
   directly. A stand-in host writes the allowlist it was started with. *)
let test_vibe_start_spawns_the_host_with_the_posture_allowlist () =
  let cwd = Filename.temp_dir "vibe-allowlist-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" and env_file = Filename.concat cwd "env" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, os, sys
with open(sys.argv[1], "w") as out:
    json.dump(os.environ.get("VIBE_ENABLED_TOOLS"), out)
for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    let host_allowlist posture =
      Eio.Switch.run @@ fun sw ->
      let config = { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd) with
                     cli_path = "python3"; args = [script; env_file] } in
      let mcp_server =
        { Runtime_acp_client.name = "masc"
        ; url = "http://127.0.0.1:9/mcp"
        ; headers = []
        ; tool_names = [ "masc_status" ]
        }
      in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~mcp_server ~native_posture:posture () with
      | Error err -> fail (Runtime_acp_client.error_to_string err)
      | Ok client ->
        Runtime_acp_client.close client;
        Yojson.Safe.from_file env_file |> Yojson.Safe.Util.to_string_option
    in
    check (option string) "none" (Some {|["masc_*","todo"]|})
      (host_allowlist Runtime_native_tools.Native_none);
    check (option string) "read" (Some {|["masc_*","todo","read_file"]|})
      (host_allowlist Runtime_native_tools.Native_read);
    check (option string) "full" None (host_allowlist Runtime_native_tools.Native_full))
;;

(* The profile is what Kimi Code 2.7.3 read in experiment K1 of
   RFC-acp-hosts-offer-only-what-the-keeper-may-use: [tools] is the allowlist
   and [override] replaces the default profile. *)
let test_kimi_masc_only_profile () =
  check string "the bridge's tools only"
    "---\n\
     name: agent\n\
     description: MASC Keeper host with the MASC tools only\n\
     override: true\n\
     tools: [\"mcp__masc__*\"]\n\
     ---\n\
     ${base_prompt}\n"
    (Runtime_kimi_agent_profile.masc_only ~mcp_server_name:(Some "masc"));
  check bool "no server, no tool" true
    (String.split_on_char '\n' (Runtime_kimi_agent_profile.masc_only ~mcp_server_name:None)
     |> List.mem "tools: []")
;;

(* A Kimi host at none gets the MASC-only profile in its empty folder before
   it starts; at read its folder is the Keeper's own, so it gets none. A
   folder with anything in it was not made by MASC for this host, so nothing
   is written there and the host is not started. *)
let test_kimi_none_start_writes_the_masc_only_profile () =
  let dir = Filename.temp_dir "kimi-profile-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    let script = Filename.concat dir "host.py" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, sys
for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    let profile_in cwd = Filename.concat cwd Runtime_kimi_agent_profile.file_relative_path in
    let fresh name =
      let cwd = Filename.concat dir name in
      Unix.mkdir cwd 0o700;
      cwd
    in
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    let start ~cwd posture =
      Eio.Switch.run @@ fun sw ->
      let config = { (Runtime_acp_client.default_config ~driver:Kimi_code ~cwd) with
                     cli_path = "python3"; args = [script] } in
      let mcp_server =
        { Runtime_acp_client.name = "masc"
        ; url = "http://127.0.0.1:9/mcp"
        ; headers = []
        ; tool_names = [ "masc_status" ]
        }
      in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~mcp_server ~native_posture:posture () with
      | Ok client ->
        Runtime_acp_client.close client;
        Ok ()
      | Error err -> Error err
    in
    let none_cwd = fresh "none" in
    (match start ~cwd:none_cwd Runtime_native_tools.Native_none with
     | Ok () -> ()
     | Error err -> fail (Runtime_acp_client.error_to_string err));
    check string "none: the profile allows the bridge's tools only"
      (Runtime_kimi_agent_profile.masc_only ~mcp_server_name:(Some "masc"))
      (In_channel.with_open_text (profile_in none_cwd) In_channel.input_all);
    let read_cwd = fresh "read" in
    (match start ~cwd:read_cwd Runtime_native_tools.Native_read with
     | Ok () -> ()
     | Error err -> fail (Runtime_acp_client.error_to_string err));
    check bool "read: no profile is written" false (Sys.file_exists (profile_in read_cwd));
    let refused label cwd =
      match start ~cwd Runtime_native_tools.Native_none with
      | Ok () -> fail (label ^ ": the host started")
      | Error (Runtime_acp_client.Invalid_config _) -> ()
      | Error err -> fail (label ^ ": " ^ Runtime_acp_client.error_to_string err)
    in
    refused "a folder that already holds a profile" none_cwd;
    let foreign = fresh "foreign" in
    Out_channel.with_open_text (Filename.concat foreign "notes.txt") (fun oc ->
      output_string oc "someone else's file");
    refused "a folder with someone else's file" foreign;
    check bool "nothing is written into that folder" false
      (Sys.file_exists (Filename.concat foreign ".kimi-code")))
;;

let keeper_a_git_author_environment () =
  match Keeper_id.Keeper_name.of_string "keeper-a" with
  | Ok keeper -> Keeper_official_client_host.git_author_environment keeper
  | Error detail -> failwith detail
;;

(* A Keeper's host names the Keeper as author and committer of its git
   commits. The names replace the ones the server inherited: a child reads
   the first entry of a name, so an inherited one left in place would win
   (#38259). *)
let test_host_environment_names_the_keeper_as_git_author () =
  let base_env =
    [| "PATH=/usr/bin"; "GIT_AUTHOR_NAME=operator"; "GIT_COMMITTER_NAME=operator" |]
  in
  let git_entries =
    Runtime_acp_client.For_testing.host_environment
      ~base_env ~driver:Mistral_vibe ~extra_strip_env:[]
      ~git_author_environment:(keeper_a_git_author_environment ())
      (Some Runtime_native_tools.Native_full)
    |> Array.to_list
    |> List.filter (String.starts_with ~prefix:"GIT_")
  in
  check (list string) "the Keeper's names, once each"
    [ "GIT_AUTHOR_NAME=keeper-a"; "GIT_COMMITTER_NAME=keeper-a" ]
    git_entries
;;

(* [start] spawns the host with the config's git author names. A stand-in
   host writes the names it was started with. *)
let test_start_spawns_the_host_with_the_keeper_as_git_author () =
  let cwd = Filename.temp_dir "acp-git-author-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" and env_file = Filename.concat cwd "env" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, os, sys
with open(sys.argv[1], "w") as out:
    json.dump([os.environ.get("GIT_AUTHOR_NAME"), os.environ.get("GIT_COMMITTER_NAME")], out)
for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    let names =
      Eio.Switch.run @@ fun sw ->
      let config = { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd) with
                     cli_path = "python3"; args = [script; env_file]
                   ; git_author_environment = keeper_a_git_author_environment () } in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~native_posture:Runtime_native_tools.Native_full () with
      | Error err -> fail (Runtime_acp_client.error_to_string err)
      | Ok client ->
        Runtime_acp_client.close client;
        Yojson.Safe.from_file env_file
        |> Yojson.Safe.Util.to_list
        |> List.map Yojson.Safe.Util.to_string
    in
    check (list string) "author and committer" [ "keeper-a"; "keeper-a" ] names)
;;
(* base_path is the operator's checkout, so an ACP host at read or full runs
   in the Keeper's private folder, the rule Codex follows (#39444). The folder
   lies in the user's config directory, outside the base path, so walking up
   from it never enters [<base_path>/.masc/auth] (#39314). At none the host
   gets a new empty folder each time it spawns, except the one a Keeper's own
   turns run on Muse Code, which resumes no session whose first folder is
   gone. That one is in the temporary folder, so no repository the operator
   keeps their home or config directory in is above it. *)
let test_acp_read_and_full_run_in_the_keepers_private_folder () =
  let module Acp = Keeper_acp_runtime.For_testing in
  let host_cwd =
    testable
      (fun fmt -> function
         | Keeper_acp_pool.Isolated_per_spawn -> Format.pp_print_string fmt "Isolated_per_spawn"
         | Keeper_acp_pool.Keeper_folder dir -> Format.fprintf fmt "Keeper_folder %S" dir)
      ( = )
  in
  let base_path = Filename.temp_dir "acp-native-cwd-" "" in
  let config_home = Filename.temp_dir "acp-native-cwd-config-" "" |> Unix.realpath in
  let config_dir = Filename.concat config_home "masc" in
  let temp_dir = Filename.temp_dir "acp-native-cwd-temp-" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> List.iter Fs_compat.remove_tree [ base_path; config_home; temp_dir ])
    (fun () ->
    let keeper_name = "keeper-a" in
    let resolve ~driver ~posture_source posture =
      Acp.native_cwd_of_posture ~config_dir:(Some config_dir) ~temp_dir ~base_path
        ~keeper_name ~sandbox_profile:None ~driver ~posture_source posture
    in
    let cwd ~driver ~posture_source posture =
      match resolve ~driver ~posture_source posture with
      | Ok cwd -> cwd
      | Error err -> fail (Agent_core.Error.to_string err)
    in
    let sha256 text = Agent_core_sha256.(to_hex (digest_string text)) in
    let canonical_base = Unix.realpath base_path in
    let private_folder =
      List.fold_left Filename.concat config_dir
        [ "official-clients"; sha256 canonical_base; "acp-workspaces"; sha256 keeper_name ]
    in
    let muse_none_folder =
      Filename.concat temp_dir
        (String.concat "-"
           [ "masc-muse-workspace"; sha256 canonical_base; sha256 keeper_name ])
    in
    let is_private dir =
      check int "the folder is the current user's alone" 0o700
        ((Unix.lstat dir).Unix.st_perm land 0o777)
    in
    List.iter
      (fun driver ->
         let check_cwd label ~posture_source expected posture =
           check host_cwd
             (Runtime_acp_client.show_driver driver ^ ": " ^ label)
             expected (cwd ~driver ~posture_source posture)
         in
         let declared = Runtime_native_tools.Declared_on_disk in
         check_cwd "read runs in the Keeper's private folder" ~posture_source:declared
           (Keeper_acp_pool.Keeper_folder private_folder) Runtime_native_tools.Native_read;
         check_cwd "full runs in the same folder" ~posture_source:declared
           (Keeper_acp_pool.Keeper_folder private_folder) Runtime_native_tools.Native_full;
         check_cwd "a none a program requires spawns in a new empty folder each time"
           ~posture_source:(Runtime_native_tools.Program_defined Native_none)
           Keeper_acp_pool.Isolated_per_spawn Runtime_native_tools.Native_none;
         match driver with
         | Runtime_acp_client.Muse_code ->
           check_cwd "a Keeper's own none has the same folder at every start"
             ~posture_source:declared
             (Keeper_acp_pool.Keeper_folder muse_none_folder) Runtime_native_tools.Native_none
         | Runtime_acp_client.Antigravity
         | Runtime_acp_client.Kimi_code
         | Runtime_acp_client.Mistral_vibe
         | Runtime_acp_client.Grok_build ->
           check_cwd "a Keeper's own none spawns in a new empty folder each time"
             ~posture_source:declared
             Keeper_acp_pool.Isolated_per_spawn Runtime_native_tools.Native_none)
      Runtime_acp_client.all_drivers;
    is_private private_folder;
    is_private muse_none_folder;
    let muse_none () =
      resolve ~driver:Runtime_acp_client.Muse_code
        ~posture_source:Runtime_native_tools.Declared_on_disk Runtime_native_tools.Native_none
    in
    Unix.rmdir muse_none_folder;
    check bool "a folder the system cleaned away is made again" true
      (Result.is_ok (muse_none ()) && Sys.is_directory muse_none_folder);
    Unix.rmdir muse_none_folder;
    Unix.symlink private_folder muse_none_folder;
    (match muse_none () with
     | Ok _ -> fail "a link put in its place was accepted"
     | Error err ->
       check bool "the refusal names the link put in its place" true
         (String_util.contains_substring (Agent_core.Error.to_string err) muse_none_folder));
    check bool "no folder was made under the base path" false
      (Sys.file_exists
         (List.fold_left Filename.concat base_path [ ".masc"; "official-clients" ])))
;;

let test_acp_native_admission_precedes_workspace () =
  let base_path = Filename.temp_dir "acp-native-cwd-no-keeper-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    List.iter (fun driver ->
      let client =
        match acp_execution_of_driver driver with
        | Runtime_execution.Acp config -> Keeper_native_posture.acp config
        | _ -> fail "the test runtime must be an ACP client"
      in
      let refused posture_source field =
        match Keeper_native_posture.resolve ~base_path ~keeper_name:"keeper-a"
                ~posture_source client with
        | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field = actual; _ })) ->
          check string "refused before account or workspace access" field actual
        | Error err -> fail (Agent_core.Error.to_string err)
        | Ok _ -> fail "missing profile or unapproved program request was admitted"
      in
      refused Runtime_native_tools.Declared_on_disk "keeper.tools.native";
      refused (Runtime_native_tools.Program_defined Native_full) "required_native_posture")
      Runtime_acp_client.all_drivers)
;;

(* The name the bridge of the Keeper [keeper-a] has under [driver]. *)
let bridge_name_of driver = Runtime_acp_client.bridge_server_name driver ~owner:"keeper-a"

(* Every field of the server record a host is started with is read from the
   bridge, so the tool names cannot differ from what the bridge lists. A spec
   a client could not call, one with no string [name], gives no name. *)
let test_mcp_http_server_of_bridge_reads_every_field_from_the_bridge () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let spec name =
    `Assoc [ "name", `String name; "description", `String "d"
           ; "inputSchema", `Assoc [ "type", `String "object" ] ] in
  let started ~keeper_name pinned_tool_specs =
    let bridge =
      Keeper_acp_runtime.For_testing.start_mcp_bridge_for_specs
        ~driver:Runtime_acp_client.Muse_code ~keeper_name ~sw ~env ~pinned_tool_specs in
    bridge, Runtime_acp_client.mcp_http_server_of_bridge bridge in
  let bridge, server =
    started ~keeper_name:"keeper-a"
      [ spec "masc_status"; `Assoc [ "description", `String "no name" ]; spec "keeper_skill" ] in
  let { Runtime_official_client_mcp_http.url; headers } =
    Runtime_official_client_mcp_http.endpoint bridge in
  check string "name" (Runtime_official_client_mcp_http.server_name bridge)
    server.Runtime_acp_client.name;
  check string "the Keeper starts a muse_code bridge under the name made from its own name"
    (bridge_name_of Runtime_acp_client.Muse_code) server.Runtime_acp_client.name;
  check string "url" url server.Runtime_acp_client.url;
  check (list (pair string string)) "headers" headers server.Runtime_acp_client.headers;
  check (list string) "tool names, in order, without the spec that has no name"
    [ "masc_status"; "keeper_skill" ] server.Runtime_acp_client.tool_names;
  let _, empty = started ~keeper_name:"keeper-b" [] in
  check (list string) "a bridge that lists no tool gives no name" []
    empty.Runtime_acp_client.tool_names;
  (* The record reaches the Muse argv: the glob for a bridge that lists tools,
     an empty list for one that lists none. *)
  let cfg = Runtime_acp_client.default_config ~driver:Runtime_acp_client.Muse_code ~cwd:"/tmp" in
  let toolset mcp_server =
    Runtime_acp_client.For_testing.build_argv
      ~native_posture:Runtime_native_tools.Native_none ~mcp_server cfg ~gemini_dir:None
    |> List.filter (String.starts_with ~prefix:"run.toolset=") in
  check (list string) "a bridge that lists tools reaches the Muse argv as the glob"
    [ Printf.sprintf {|run.toolset=["mcp__%s__*"]|} server.Runtime_acp_client.name ]
    (toolset server);
  check (list string) "a bridge that lists no tool reaches the Muse argv as an empty list"
    [ "run.toolset=[]" ] (toolset empty);
  check bool "each Keeper's bridge has a name of its own" true
    (server.Runtime_acp_client.name <> empty.Runtime_acp_client.name)
;;

(* The name is a fact of each host. Muse refuses a session server that has the
   name of one in the operator's settings, a plugin or a [.mcp.json] it loads,
   and an operator can write any fixed name, so a Muse bridge is named from
   its Keeper's name. The other drivers keep the name their live verification
   used. The history of a session a Keeper resumes after its host restarted
   names the tools the bridge served, so the expected names are pinned: the
   first eight hex digits of the SHA-256 of the Keeper's name, computed
   outside OCaml. A host replaces every character of a tool name outside
   [A-Za-z0-9_], and the Keeper reads the server back from
   [mcp__<server>__<tool>] up to the first [__], so a trailing [_] would make
   it read the server one character short. *)
let test_bridge_server_names () =
  let name = Runtime_acp_client.bridge_server_name in
  check string "muse_code names its bridge for the Keeper" "masc_8d902e5f"
    (name Runtime_acp_client.Muse_code ~owner:"keeper-a");
  check string "another Keeper has another name" "masc_407ca2ad"
    (name Runtime_acp_client.Muse_code ~owner:"keeper-b");
  List.iter
    (fun driver ->
       check string
         (Runtime_acp_client.driver_to_string driver ^ " keeps the name it was verified with")
         "masc" (name driver ~owner:"keeper-a"))
    [ Runtime_acp_client.Antigravity; Runtime_acp_client.Kimi_code; Runtime_acp_client.Mistral_vibe ];
  List.iter
    (fun driver ->
       List.iter
         (fun owner ->
            let label =
              Printf.sprintf "%s for %S" (Runtime_acp_client.driver_to_string driver) owner
            in
            let n = name driver ~owner in
            let host_safe c =
              (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_'
            in
            check bool (label ^ " name is non-empty and host-safe") true
              (n <> "" && String.for_all host_safe n);
            let rec has_double i =
              i + 1 < String.length n && ((n.[i] = '_' && n.[i + 1] = '_') || has_double (i + 1))
            in
            check bool (label ^ " name has no double underscore") false (has_double 0);
            check bool (label ^ " name does not end in an underscore") false
              (String.ends_with ~suffix:"_" n))
         [ ""; "keeper-a"; "a b"; "x__y"; "한글" ])
    Runtime_acp_client.all_drivers
;;

(* The stream projection decides whether a call fences a same-turn retry by
   comparing the call's server with the name it is given: a call to the
   bridge's tool passes, and a tool of the same name from another server,
   such as the operator's [masc] entry, belongs to that server and fences.
   The Keeper gives it the name of the bridge it started; no test drives that
   wiring. *)
let test_muse_stream_projection_uses_bridge_server_name () =
  let bridge_name = bridge_name_of Runtime_acp_client.Muse_code in
  let fenced = ref 0 in
  let on_acp_event, _, _, _, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr fenced)
      ~driver:Runtime_acp_client.Muse_code
      ~mcp_server_name:bridge_name
      ~model:"muse-ember-1.0"
      ~session_id:"sess-muse-bridge-name"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_none
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  let call ~tool_call_id ~server =
    on_acp_event
      (Runtime_acp_client.Tool_call_started
         { tool_call_id
         ; title = "mcp__" ^ server ^ "__masc_probe_ping"
         ; kind = Some Runtime_acp_client.Tool_other
         ; status = Runtime_acp_client.Tool_pending
         ; raw_input = None
         ; identity =
             Runtime_acp_client.Mcp_tool
               { server = Runtime_acp_client.Explicit_server server
               ; tool_name = "masc_probe_ping"
               }
         })
  in
  call ~tool_call_id:"tc-bridge" ~server:bridge_name;
  check int "a call to the bridge's tool does not fence" 0 !fenced;
  call ~tool_call_id:"tc-operator" ~server:"masc";
  check int "the same tool name from the operator's masc entry fences" 1 !fenced
;;

let test_muse_permission_grammar () =
  let allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ] in
  let mcp_server_name = bridge_name_of Runtime_acp_client.Muse_code in
  let mcp_only =
    Runtime_acp_client.Allow_masc_mcp_only { mcp_server_name; allowed_tool_names }
  in
  let read_and_mcp =
    Runtime_acp_client.Allow_read_and_masc_mcp { mcp_server_name; allowed_tool_names; read_roots = [] }
  in
  let classify =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Runtime_acp_client.Muse_code
      ~mcp_server_name
  in
  (* Shape recorded from muse acp 1.4.25: an MCP call is title = name =
     mcp__<server>__<tool> with kind other; a native read is read_file with
     kind read. *)
  let frame ~title ~kind =
    `Assoc
      [ "toolCallId", `String "recorded-1"
      ; "title", `String title
      ; "name", `String title
      ; "kind", `String kind
      ; "status", `String "pending"
      ]
  in
  let allowed policy wire = Runtime_acp_client.should_allow_tool_call ~policy (classify wire) in
  let bridge_tool tool = "mcp__" ^ mcp_server_name ^ "__" ^ tool in
  check bool "bridge tool allowed under mcp-only" true
    (allowed mcp_only (frame ~title:(bridge_tool "masc_probe_ping") ~kind:"other"));
  check bool "bridge tool allowed under read-and-mcp" true
    (allowed read_and_mcp (frame ~title:(bridge_tool "keeper_skill") ~kind:"other"));
  (* An entry for MASC's own server named masc has the same tool names but is
     not the Keeper's bridge; under one shared name the policy could not tell
     them apart. *)
  check bool "the operator's masc server is denied under mcp-only" false
    (allowed mcp_only (frame ~title:"mcp__masc__masc_probe_ping" ~kind:"other"));
  check bool "the operator's masc server is denied under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"mcp__masc__keeper_skill" ~kind:"other"));
  check bool "foreign MCP server denied" false
    (allowed read_and_mcp (frame ~title:"mcp__foreign-srv__masc_probe_ping" ~kind:"other"));
  check bool "native read denied under mcp-only" false
    (allowed mcp_only (frame ~title:"read_file" ~kind:"read"));
  check bool "a native read that names no path is refused under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"read_file" ~kind:"read"));
  check bool "native write denied under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"write_file" ~kind:"edit"));
  check bool "native shell denied under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"shell" ~kind:"execute"));
  List.iter
    (fun title ->
       check bool ("another driver's grammar " ^ title ^ " is rejected") false
         (Runtime_acp_client.For_testing.should_allow_permission
            ~driver:Runtime_acp_client.Muse_code
            ~policy:mcp_only
            ~title
            ~kind:(Some Runtime_acp_client.Tool_other)))
    [ "mcp(" ^ mcp_server_name ^ "/keeper_skill)"
    ; "mcp_" ^ mcp_server_name ^ ".masc_probe_ping"
    ; "mcp_" ^ mcp_server_name ^ "_masc_probe_ping"
    ; mcp_server_name ^ "_masc_probe_ping"
    ]
;;

(* Calls MASC denied a Keeper on muse-spark-1.3 (system log, 2026-11-26 and
   27): tools of its own bridge, which the host kinded by what each tool
   does. The toolCallId, the tool in [name], the title and the kind are the
   logged ones; the log prints the permission frame merged with the call's
   tool_call frame. *)
let muse_logged_bridge_owner = "code-reviewer-brother"

let muse_logged_bridge_calls =
  [ "01a2168a-d9d3-7a92-a968-9ffb3772b086", "Read", "mcp__masc_b68ca01d__Read", "read"
  ; ( "01a21a65-c726-7800-94e4-ee3895452431"
    , "keeper_artifact_read"
    , "mcp__masc_b68ca01d__keeper_artifact_read"
    , "read" )
  ; ( "01a21bc9-e28a-7551-a710-f7bb719cda19"
    , "keeper_capability_search"
    , "mcp__masc_b68ca01d__keeper_capability_search board post get read comments"
    , "search" )
  ; ( "01a216d9-eb60-7ac1-a683-c0974845e7ce"
    , "masc_board_search"
    , "mcp__masc_b68ca01d__masc_board_search code-reviewer-brother"
    , "search" )
  ; ( "01a21b1a-7cb5-79c1-88f2-43c1c03162fa"
    , "Grep"
    , "mcp__masc_b68ca01d__Grep 55077"
    , "search" )
  ; "01a21a62-f714-73f1-93f6-7202c4e09968", "Write", "mcp__masc_b68ca01d__Write", "edit"
  ]
;;

let muse_logged_tool_call_fields ~tool_call_id ~tool ~title ~kind =
  [ "toolCallId", `String tool_call_id
  ; "title", `String title
  ; "name", `String ("mcp__masc_b68ca01d__" ^ tool)
  ; "kind", `String kind
  ; "status", `String "pending"
  ]
;;

let test_muse_bridge_tool_keeps_its_server_under_any_kind () =
  let bridge =
    Runtime_acp_client.bridge_server_name
      Runtime_acp_client.Muse_code
      ~owner:muse_logged_bridge_owner
  in
  check string "the bridge name MASC gives the logged Keeper" "masc_b68ca01d" bridge;
  let allowed_tool_names = List.map (fun (_, tool, _, _) -> tool) muse_logged_bridge_calls in
  let mcp_only =
    Runtime_acp_client.Allow_masc_mcp_only { mcp_server_name = bridge; allowed_tool_names }
  in
  let read_and_mcp =
    Runtime_acp_client.Allow_read_and_masc_mcp { mcp_server_name = bridge; allowed_tool_names; read_roots = [] }
  in
  let classify =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Runtime_acp_client.Muse_code
      ~mcp_server_name:bridge
  in
  let allowed policy identity = Runtime_acp_client.should_allow_tool_call ~policy identity in
  List.iter
    (fun (tool_call_id, tool, title, kind) ->
       let identity =
         classify (`Assoc (muse_logged_tool_call_fields ~tool_call_id ~tool ~title ~kind))
       in
       (match identity with
        | Runtime_acp_client.Mcp_tool
            { server = Runtime_acp_client.Explicit_server server; tool_name } ->
          check string (tool ^ " is a call to the bridge") bridge server;
          check string (tool ^ " keeps its name") tool tool_name
        | Runtime_acp_client.Mcp_tool { server = Runtime_acp_client.Implicit_mcp_kind; _ }
        | Runtime_acp_client.Managed_mcp_schema_read _
        | Runtime_acp_client.Host_session_tool _
        | Runtime_acp_client.Native_tool _ ->
          failf "%s with kind %s was not read as a call to the bridge" tool kind);
       check bool (tool ^ " with kind " ^ kind ^ " is allowed under mcp-only") true
         (allowed mcp_only identity))
    muse_logged_bridge_calls;
  let frame fields = classify (`Assoc (("toolCallId", `String "t-neg") :: fields)) in
  (* A title is display text. Without [name], one that reads like a bridge
     tool keeps the kind gate, so under kind read it stays a native read. *)
  let title_only =
    frame [ "title", `String "mcp__masc_b68ca01d__Read"; "kind", `String "read" ]
  in
  (match title_only with
   | Runtime_acp_client.Native_tool _ -> ()
   | Runtime_acp_client.Mcp_tool _
   | Runtime_acp_client.Managed_mcp_schema_read _
   | Runtime_acp_client.Host_session_tool _ ->
     fail "a title alone named a bridge tool under kind read");
  check bool "a title alone is denied under mcp-only" false (allowed mcp_only title_only);
  (* The operator's own MASC entry serves the same tools under another
     server. Read through [name], its Read is a foreign MCP call, not a
     native read the read posture would allow. *)
  let operator_read =
    frame
      [ "title", `String "mcp__masc__Read"
      ; "name", `String "mcp__masc__Read"
      ; "kind", `String "read"
      ]
  in
  check bool "the operator's masc Read is denied under read-and-mcp" false
    (allowed read_and_mcp operator_read);
  (* A native read names its path, inside the Keeper's folder: under the
     read posture a read that names no path is refused
     (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §2.2). *)
  let inside = Unix.realpath (Filename.temp_file "masc-acp-native-read-" ".txt") in
  Fun.protect ~finally:(fun () -> Sys.remove inside) (fun () ->
    let read_in_folder =
      match Runtime_acp_client.read_root_of_dir (Filename.dirname inside) with
      | Ok root ->
        Runtime_acp_client.Allow_read_and_masc_mcp
          { mcp_server_name = bridge; allowed_tool_names; read_roots = [ root ] }
      | Error detail -> fail detail
    in
    let native_read fields =
      frame ([ "title", `String "read_file"; "name", `String "read_file"; "kind", `String "read" ] @ fields)
    in
    check bool "a native read_file in its folder is still a native read" true
      (allowed read_in_folder (native_read [ "locations", `List [ `Assoc [ "path", `String inside ] ] ]));
    check bool "a native read_file that names no path is refused" false
      (allowed read_in_folder (native_read [])));
  check bool "a kind the client does not know keeps a bridge tool native" false
    (allowed mcp_only
       (frame
          [ "title", `String "mcp__masc_b68ca01d__Read"
          ; "name", `String "mcp__masc_b68ca01d__Read"
          ; "kind", `String "future_kind"
          ]))
;;

(* The keeper's stream projection gets the call as parsed from the host's
   tool_call frame. A call to the bridge opens no native block and fences
   nothing; the bridge itself opens its tool_use block when MASC runs it. *)
let test_muse_bridge_tool_call_frame_opens_no_native_block () =
  let bridge =
    Runtime_acp_client.bridge_server_name
      Runtime_acp_client.Muse_code
      ~owner:muse_logged_bridge_owner
  in
  let fenced = ref 0 in
  let on_acp_event, _, _, _, observed_tool_calls =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr fenced)
      ~driver:Runtime_acp_client.Muse_code
      ~mcp_server_name:bridge
      ~model:"muse-spark-1.3"
      ~session_id:"sess-muse-logged"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_none
      ~allowed_tool_names:(List.map (fun (_, tool, _, _) -> tool) muse_logged_bridge_calls)
      ()
  in
  List.iter
    (fun (tool_call_id, tool, title, kind) ->
       let update =
         `Assoc
           (("sessionUpdate", `String "tool_call")
            :: muse_logged_tool_call_fields ~tool_call_id ~tool ~title ~kind)
       in
       match
         Runtime_acp_client.For_testing.parse_session_update
           ~driver:Runtime_acp_client.Muse_code
           (`Assoc [ "sessionId", `String "sess-muse-logged"; "update", update ])
       with
       | Some event -> on_acp_event event
       | None -> failf "the %s tool_call frame did not parse" tool)
    muse_logged_bridge_calls;
  check int "no bridge call fences a same-turn retry" 0 !fenced;
  let native_calls =
    Yojson.Safe.Util.(
      observed_tool_calls ()
      |> to_list
      |> List.filter_map (fun call ->
        match member "origin" call |> to_string_option with
        | Some "native" -> member "tool_name" call |> to_string_option
        | Some _ | None -> None))
  in
  check (list string) "no bridge call is recorded as a native tool" [] native_calls
;;

(* The effort settings in the argv of a host started for [exec]. *)
let effort_settings (exec : Runtime_execution.acp_client) =
  let config =
    { (Runtime_acp_client.default_config ~driver:exec.driver ~cwd:"/tmp") with
      args = exec.args
    ; start_effort = exec.effort
    }
  in
  Runtime_acp_client.For_testing.build_argv config ~gemini_dir:None
  |> List.filter (String.starts_with ~prefix:"reasoning_effort=")
;;

let test_muse_toml_row () =
  let source =
    {|
[providers.muse_test]
protocol = "acp"
driver = "muse_code"
command = "muse"
args = ["acp", "-c", "reasoning_effort=\"low\""]

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "muse_code", model = "muse-ember-1.0" }]

[runtime.services.muse_code.models."muse-ember-1.0"]
max-context = 1007997
|}
  in
  let cfg =
    match Runtime_toml.parse_string source with
    | Ok cfg -> cfg
    | Error errs ->
      failf "muse_code row failed to parse: %s"
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  in
  let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
  check int "zero dropped" 0 (List.length dropped);
  match runtimes with
  | [ ({ execution = Runtime_execution.Acp exec; _ } as runtime) ] ->
    check bool "muse driver" true
      (Runtime_acp_client.equal_driver Runtime_acp_client.Muse_code exec.driver);
    check bool "a row without contributor-mode runs the host with it off" true
      (Runtime_acp_client.equal_contributor_mode Runtime_acp_client.Contributor_off
         exec.contributor_mode);
    check (list string) "operator args are kept as written"
      [ "acp"; "-c"; "reasoning_effort=\"low\"" ] exec.args;
    check (list string) "a step that declares no effort adds none to the operator's"
      [ {|reasoning_effort="low"|} ] (effort_settings exec);
    check (option string) "model id" (Some "muse-ember-1.0")
      (Runtime_execution.model_id (Runtime_execution.Acp exec));
    check bool "quota is scoped per ACP driver" true
      (Runtime_quota_window.scope_equal
         (Runtime_instance.quota_scope_of_runtime runtime)
         (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_client.Muse_code ~strip_env:[]))
  | _ -> fail "expected a single materialized muse_code runtime"
;;

(* The host starts at the effort of the step that calls it. *)
let test_muse_starts_at_the_effort_of_its_step () =
  let parse effort =
    Runtime_toml.parse_string
      (Printf.sprintf
         {|[providers.p]
protocol = "acp"
driver = "muse_code"
command = "muse"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "muse_code", model = "m", effort = %S }]
[runtime.services.muse_code.models.m]
max-context = 1000
|} effort)
  in
  List.iter
    (fun effort ->
       match parse effort with
       | Error errs ->
         failf "%s: %s" effort
           (String.concat "; "
              (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
       | Ok cfg ->
         (match Runtime_instance.partition_bindings cfg cfg.bindings with
          | [ { execution = Runtime_execution.Acp exec; _ } ], [] ->
            check (list string) effort [ Printf.sprintf "reasoning_effort=%S" effort ]
              (effort_settings exec)
          | _, _ -> failf "%s: expected one materialized muse_code runtime" effort))
    [ "high"; "none" ];
  (* [muse acp] starts with any string there, so MASC has to refuse it. *)
  match parse "off" with
  | Error (err :: _) ->
    check string "a level Muse Code does not know is refused at load"
      "runtime.orders.main.steps.1.effort" err.path
  | Error [] -> fail "the unknown level was refused without a diagnostic"
  | Ok _ -> fail "an unknown level reached the host"
;;

(* Wherever an effort is declared, the host starts with it: the nearest
   declaration wins, as for the drivers that take it per session. *)
let test_muse_declared_effort_reaches_the_host () =
  let parse ~provider_fields ~model_fields ~binding ~binding_fields =
    Runtime_toml.parse_string
      (Printf.sprintf
         {|[providers.p]
protocol = "acp"
driver = "muse_code"
command = "muse"
%s
[models.m]
api-name = "m"
max-context = 1000
%s
[p.%s]
%s
[runtime]
default = "p.%s"
|} provider_fields model_fields binding binding_fields binding)
  in
  let starts_at label expected ?(provider_fields = "") ?(model_fields = "")
      ?(binding_fields = "") binding =
    match parse ~provider_fields ~model_fields ~binding ~binding_fields with
    | Error errs ->
      failf "%s: %s" label
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
    | Ok cfg ->
      (match Runtime_instance.partition_bindings cfg cfg.bindings with
       | [ { execution = Runtime_execution.Acp exec; _ } ], [] ->
         check (list string) label [ Printf.sprintf "reasoning_effort=%S" expected ]
           (effort_settings exec)
       | _, _ -> failf "%s: expected one materialized muse_code runtime" label)
  in
  let low = {|effort = "low"|} and model_high = {|reasoning-effort = "high"|} in
  starts_at "provider effort" "low" ~provider_fields:low "m";
  starts_at "model effort over the provider's" "high" ~provider_fields:low
    ~model_fields:model_high "m";
  starts_at "binding effort over the model's" "none" ~provider_fields:low
    ~model_fields:model_high ~binding_fields:{|effort = "none"|} "m";
  starts_at "effort variant of the model" "max" ~model_fields:{|efforts = ["max"]|} "m-max";
  (* [muse acp] starts with any string there, so MASC has to refuse it. *)
  match
    parse ~provider_fields:{|effort = "off"|} ~model_fields:"" ~binding:"m" ~binding_fields:""
  with
  | Error (err :: _) ->
    check string "a level Muse Code does not know is refused at load" "providers.p.effort"
      err.path
  | Error [] -> fail "the unknown level was refused without a diagnostic"
  | Ok _ -> fail "an unknown level reached the host"
;;

(* A Muse Code host runs every session at the effort it started with, even one
   that offers an effort option: what is set there stays with the session. *)
let test_muse_session_effort_is_the_one_the_host_started_with () =
  let cwd = Filename.temp_dir "muse-effort-rpc-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" and trace = Filename.concat cwd "methods" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, sys
effort = {"id": "reasoning_effort", "category": "thought_level", "currentValue": "medium",
          "options": [{"value": level} for level in ("low", "medium", "high")]}
for line in sys.stdin:
    request = json.loads(line)
    method = request["method"]
    with open(sys.argv[1], "a") as trace:
        trace.write(method + "\n")
    if "id" in request:
        result = ({"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
                  if method == "initialize" else {"sessionId": "muse-1", "configOptions": [effort]})
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    with_variable "XDG_CONFIG_HOME" cwd @@ fun () ->
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    let methods () = In_channel.with_open_text trace In_channel.input_lines in
    let unwrap = function
      | Ok value -> value
      | Error err -> fail (Runtime_acp_client.error_to_string err) in
    let with_session ~start_effort f =
      Eio.Switch.run @@ fun sw ->
      let config = { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd) with
                     cli_path = muse_python_shim ~dir:cwd; args = [script; trace]; start_effort } in
      let client = Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env)
          ~config ~native_posture:Runtime_native_tools.Native_read () |> unwrap in
      Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
        f client (Runtime_acp_client.new_session client ~cwd () |> unwrap)) in
    let calls client (session : Runtime_acp_client.session_info) effort =
      let session_id = session.session_id in
      [ "new", (fun () -> Runtime_acp_client.new_session client ~cwd ~effort ())
      ; "resume", (fun () -> Runtime_acp_client.resume_session client ~session_id ~cwd ~effort ())
      ; "load", (fun () -> Runtime_acp_client.load_session client ~session_id ~cwd ~effort ())
      ; "reuse", (fun () -> Runtime_acp_client.reconfigure_session client session ~effort ())
      ] in
    let refuses client session effort =
      let before = methods () in
      List.iter
        (fun (label, call) ->
           match call () with
           | Error (Runtime_acp_client.Invalid_config _) -> ()
           | Error err -> failf "%s: %s" label (Runtime_acp_client.error_to_string err)
           | Ok _ -> failf "%s ran at an effort the host did not start with" label)
        (calls client session effort);
      check (list string) "a refused effort sent no request" before (methods ()) in
    let module E = Llm_provider.Reasoning_effort in
    with_session ~start_effort:(Some E.Low) (fun client session ->
      List.iter
        (fun (_, call) -> ignore (unwrap (call ()) : Runtime_acp_client.session_info))
        (calls client session E.Low);
      check bool "the host's own effort is not set on a session" false
        (List.mem "session/set_config_option" (methods ()));
      refuses client session E.High);
    with_session ~start_effort:None (fun client session -> refuses client session E.High))
;;

let test_unknown_driver_rejected () =
  let bad =
    {|
[providers.bad_acp]
protocol = "acp"
driver = "nonexistent"
command = "foo"
|}
  in
  match Runtime_toml.parse_string bad with
  | Error _ -> ()
  | Ok _ -> fail "unknown ACP driver must be rejected at parse time"
;;

let test_typed_acp_effort_and_model_selection_toml () =
  let valid_toml =
    {|
[providers.agy_eff]
protocol = "acp"
driver = "antigravity"
command = "agy"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "antigravity", model = "default", effort = "ultra" }]
[runtime.services.antigravity.models.default]
max-context = 1000
|}
  in
  (match Runtime_toml.parse_string valid_toml with
   | Error errs ->
     failf "valid ACP effort/default model TOML failed: %s"
       (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
   | Ok cfg ->
     let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
     check int "zero dropped" 0 (List.length dropped);
     match runtimes with
     | [ { execution = Runtime_execution.Acp exec; _ } ] ->
       check bool "default model parsed as Keep_cli_default" true
         (Runtime_acp_client.equal_model_selection
            Runtime_acp_client.keep_cli_default
            exec.model);
       check bool "case-insensitive trimmed default normalizes to Keep_cli_default" true
         (Runtime_acp_client.equal_model_selection
            Runtime_acp_client.keep_cli_default
            (Runtime_acp_client.model_selection_of_string "  DEFAULT "));
       check bool "ultra effort parsed as Reasoning_effort.Ultra" true
         (Option.equal Llm_provider.Reasoning_effort.equal
            (Some Llm_provider.Reasoning_effort.Ultra)
            exec.effort);
       check (option string) "Runtime_execution.model_id returns None for Keep_cli_default" None
         (Runtime_execution.model_id (Runtime_execution.Acp exec))
     | _ -> fail "expected single materialized ACP runtime");
  (* ACP effort precedence SSOT: turn > step *)
  let check_effort label expected actual =
    check bool label true
      (Option.equal Llm_provider.Reasoning_effort.equal expected actual)
  in
  let module E = Llm_provider.Reasoning_effort in
  check_effort "turn_effort wins over the step's"
    (Some E.Max)
    (Runtime_acp_client.resolve_effective_effort ~turn_effort:E.Max ~model_effort:E.High ());
  check_effort "the step's applies when the turn says nothing"
    (Some E.High)
    (Runtime_acp_client.resolve_effective_effort ~model_effort:E.High ());
  check_effort "all unset resolves to None"
    None
    (Runtime_acp_client.resolve_effective_effort ())
;;

(* An effort in the account's own table. *)
let test_an_acp_account_states_an_effort () =
  let invalid_effort =
    {|
[providers.bad_eff]
protocol = "acp"
driver = "antigravity"
command = "agy"
effort = "turbo"
|}
  in
  (match Runtime_toml.parse_string invalid_effort with
   | Error (err :: _) ->
     check string "error path identifies effort key" "providers.bad_eff.effort" err.path
   | Error [] -> fail "expected non-empty error list for invalid ACP effort"
   | Ok _ -> fail "unknown ACP effort must be rejected strictly at TOML parse time");
  (* Option A': driver-scoped effort alias SSOT — mistral_vibe accepts "off" -> None_,
     kimi_code rejects "off", and unknown values such as "auto" stay fail-closed. *)
  let vibe_off =
    {|
[providers.vibe_off]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
effort = "off"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "mistral_vibe", model = "m" }]
[runtime.services.mistral_vibe.models.m]
max-context = 1000
|}
  in
  (match Runtime_toml.parse_string vibe_off with
   | Error errs ->
     failf "mistral_vibe effort=\"off\" must succeed, got: %s"
       (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
   | Ok cfg ->
     let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
     check int "zero dropped for mistral_vibe effort=\"off\"" 0 (List.length dropped);
     (match runtimes with
      | [ { execution = Runtime_execution.Acp exec; _ } ] ->
        check bool "mistral_vibe effort=\"off\" normalizes to Some None_" true
          (Option.equal
             Llm_provider.Reasoning_effort.equal
             (Some Llm_provider.Reasoning_effort.None_)
             exec.effort)
      | _ -> fail "expected single materialized mistral_vibe runtime"));
  let kimi_off =
    {|
[providers.kimi_off]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
effort = "off"
|}
  in
  (match Runtime_toml.parse_string kimi_off with
   | Error (err :: _) ->
     check string "kimi_code effort=\"off\" reports effort path" "providers.kimi_off.effort" err.path;
     check string "kimi_code effort error excludes mistral_vibe-only off alias"
       (Printf.sprintf "effort must be one of %s; got \"off\"" Llm_provider.Reasoning_effort.values_for_log)
       err.message
   | Error [] -> fail "expected error list for kimi_code effort=\"off\""
   | Ok _ -> fail "kimi_code must reject mistral_vibe-only effort=\"off\" alias");
  let vibe_auto =
    {|
[providers.vibe_auto]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
effort = "auto"
|}
  in
  (match Runtime_toml.parse_string vibe_auto with
   | Error (err :: _) ->
     check string "mistral_vibe effort=\"auto\" reports effort path" "providers.vibe_auto.effort" err.path;
     check string "mistral_vibe effort error advertises off alias"
       (Printf.sprintf "effort must be one of %s/off; got \"auto\"" Llm_provider.Reasoning_effort.values_for_log)
       err.message
   | Error [] -> fail "expected error list for mistral_vibe effort=\"auto\""
   | Ok _ -> fail "unknown effort=\"auto\" must remain fail-closed");
  (* The account's comes last: turn > step > account *)
  let check_effort label expected actual =
    check bool label true
      (Option.equal Llm_provider.Reasoning_effort.equal expected actual)
  in
  let module E = Llm_provider.Reasoning_effort in
  check_effort "turn_effort wins over model_effort and provider_effort"
    (Some E.Max)
    (Runtime_acp_client.resolve_effective_effort
       ~turn_effort:E.Max ~model_effort:E.High ~provider_effort:E.Low ());
  check_effort "model_effort wins over provider_effort"
    (Some E.High)
    (Runtime_acp_client.resolve_effective_effort
       ~model_effort:E.High ~provider_effort:E.Low ());
  check_effort "provider_effort applies when turn and model unset"
    (Some E.Low)
    (Runtime_acp_client.resolve_effective_effort
       ~provider_effort:E.Low ());
  (* End-to-end TOML step > account precedence check *)
  let layered_toml =
    {|
[providers.kimi_prov]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
effort = "low"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "kimi_code", model = "kimi-code/k3", effort = "max" }]
[runtime.services.kimi_code.models."kimi-code/k3"]
max-context = 100000
|}
  in
  match Runtime_toml.parse_string layered_toml with
  | Error errs ->
    failf "layered ACP effort TOML failed: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
    check int "zero dropped for layered ACP effort TOML" 0 (List.length dropped);
    (match runtimes with
     | [ ({ execution = Runtime_execution.Acp exec; _ } as rt) ] ->
       check_effort "the step's effort overrides the account's" (Some E.Max) rt.model.reasoning_effort;
       check_effort "the runtime runs at its step's effort" (Some E.Max) exec.effort
     | _ -> fail "expected single materialized kimi_prov runtime")
;;

let test_build_argv_and_strict_permission_posture () =
  let tmp_skills = Filename.get_temp_dir_name () in
  let kimi_cfg =
    { (Runtime_acp_client.default_config ~driver:Kimi_code ~cwd:tmp_skills) with
      skills_dirs = [ tmp_skills ]
    }
  in
  let kimi_argv =
    Runtime_acp_client.For_testing.build_argv kimi_cfg ~gemini_dir:None
  in
  check (list string) "kimi places --skills-dir before acp subcommand"
    [ "kimi"; "--skills-dir"; tmp_skills; "acp" ]
    kimi_argv;
  let agy_cfg =
    { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp_skills) with
      dangerously_skip_permissions = true
    }
  in
  let agy_argv =
    Runtime_acp_client.For_testing.build_argv agy_cfg ~gemini_dir:(Some "/tmp/g")
  in
  check (list string) "agy places --gemini-dir and skip flag after acp"
    [ "agy"; "acp"; "--gemini-dir"; "/tmp/g"; "--dangerously-skip-permissions" ]
    agy_argv;
  let allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ] in
  let mcp_only =
    Runtime_acp_client.Allow_masc_mcp_only
      { mcp_server_name = "masc"; allowed_tool_names }
  in
  let read_and_mcp =
    Runtime_acp_client.Allow_read_and_masc_mcp
      { mcp_server_name = "masc"; allowed_tool_names; read_roots = [] }
  in
  let allow = Runtime_acp_client.For_testing.should_allow_permission in
  (* Driver-scoped explicit-server positive MASC MCP identities *)
  List.iter
    (fun (driver, title, kind) ->
       check bool ("allows pinned MASC MCP tool " ^ title) true
         (allow ~driver ~policy:mcp_only ~title ~kind))
    [ Runtime_acp_client.Kimi_code, "mcp__masc__keeper_skill", None
    ; Runtime_acp_client.Kimi_code, "mcp__masc__masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Mistral_vibe, "mcp_masc.masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Mistral_vibe, "masc_masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Antigravity, "mcp_masc_masc_probe_ping", Some Runtime_acp_client.Tool_other
    ];
  (* Unqualified Tool_vendor_mcp fails closed without Single_pinned_server proof
     and succeeds ONLY when Single_pinned_server isolation is proven. *)
  List.iter
    (fun tool_name ->
       check bool ("unqualified Tool_vendor_mcp " ^ tool_name ^ " fails closed without isolation proof")
         false
         (allow ~driver:Antigravity ~policy:mcp_only ~title:tool_name ~kind:(Some Tool_vendor_mcp));
       let id =
         Runtime_acp_client.For_testing.classify_tool_call_json
           ~driver:Antigravity
           ~mcp_server_name:"masc"
           (`Assoc [ "title", `String tool_name; "kind", `String "mcp" ])
       in
       check bool ("unqualified Tool_vendor_mcp " ^ tool_name ^ " allowed under Single_pinned_server")
         true
         (Runtime_acp_client.should_allow_tool_call
            ~server_isolation:(Runtime_acp_client.Single_pinned_server "masc")
            ~policy:mcp_only
            id))
    [ "keeper_skill"; "masc_probe_ping" ];
  (* Dotted tool name under Antigravity Mcp_underscore_prefix must NOT be shadowed by Vibe Mcp_dot_prefix *)
  let dotted_policy =
    Runtime_acp_client.Allow_masc_mcp_only
      { mcp_server_name = "masc"; allowed_tool_names = [ "v1.status" ] }
  in
  check bool "Antigravity mcp_masc_v1.status is not shadowed by Mcp_dot_prefix" true
    (allow ~driver:Antigravity ~policy:dotted_policy ~title:"mcp_masc_v1.status" ~kind:(Some Tool_other));
  (* URLs and non-Kimi syntaxes are NEVER misparsed as MCP tools under Kimi_code *)
  check bool "URL title is rejected under Kimi_code" false
    (allow ~driver:Kimi_code ~policy:mcp_only ~title:"https://example.com/api" ~kind:(Some Tool_other));
  (* Cross-driver MCP grammar isolation: foreign driver syntax MUST fail closed
     on all three live-verified drivers (agy acp 1.5.14, kimi acp 2.7.2,
     vibe-acp 3.1.0). *)
  List.iter
    (fun (driver, title, kind) ->
       check bool ("rejects cross-driver MCP syntax " ^ title) false
         (allow ~driver ~policy:mcp_only ~title ~kind))
    [ Runtime_acp_client.Antigravity, "mcp_masc.masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Antigravity, "mcp__masc__keeper_skill", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Antigravity, "masc_masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Mistral_vibe, "mcp(masc/keeper_skill)", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Mistral_vibe, "mcp__masc__keeper_skill", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Kimi_code, "mcp(masc/keeper_skill)", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Kimi_code, "masc:masc_probe_ping", Some Runtime_acp_client.Tool_vendor_mcp
    ; Runtime_acp_client.Kimi_code, "masc/keeper_skill", None
    ; Runtime_acp_client.Kimi_code, "masc_probe_ping", Some Runtime_acp_client.Tool_vendor_mcp
    ; Runtime_acp_client.Kimi_code, "mcp_masc.masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Kimi_code, "mcp_masc_masc_probe_ping", Some Runtime_acp_client.Tool_other
    ; Runtime_acp_client.Kimi_code, "masc_masc_probe_ping", Some Runtime_acp_client.Tool_other
    ];
  (* Recorded kimi acp 2.7.2 wire frames: mcp__masc__masc_probe_ping (kind=other) allowed,
     foreign server mcp__foreign-srv__masc_probe_ping denied. *)
  let kimi_classify =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Kimi_code
      ~mcp_server_name:"masc"
  in
  let kimi_masc_tool_call =
    `Assoc
      [ "toolCallId", `String "0:call_kimi_probe_1"
      ; "title", `String "mcp__masc__masc_probe_ping"
      ; "kind", `String "other"
      ; "status", `String "pending"
      ]
  in
  let kimi_foreign_tool_call =
    `Assoc
      [ "toolCallId", `String "0:call_kimi_probe_0"
      ; "title", `String "mcp__foreign-srv__masc_probe_ping"
      ; "kind", `String "other"
      ; "status", `String "pending"
      ]
  in
  let kimi_perm_omitted_kind =
    `Assoc
      [ "toolCallId", `String "0:call_kimi_probe_1"
      ; "title", `String "mcp__masc__masc_probe_ping"
      ]
  in
  check bool "recorded kimi 2.7.2 mcp__masc__masc_probe_ping tool_call allowed" true
    (Runtime_acp_client.should_allow_tool_call ~policy:mcp_only (kimi_classify kimi_masc_tool_call));
  check bool "recorded kimi 2.7.2 permission with omitted kind allowed" true
    (Runtime_acp_client.should_allow_tool_call ~policy:mcp_only (kimi_classify kimi_perm_omitted_kind));
  check bool "recorded kimi 2.7.2 foreign server mcp__foreign-srv__masc_probe_ping denied" false
    (Runtime_acp_client.should_allow_tool_call ~policy:mcp_only (kimi_classify kimi_foreign_tool_call));
  (* Negative security posture checks under Allow_masc_mcp_only *)
  check bool "denies foreign MCP server even when kind=Tool_vendor_mcp" false
    (allow ~driver:Kimi_code ~policy:mcp_only ~title:"github__delete_repo" ~kind:(Some Tool_vendor_mcp));
  check bool "denies native execute tool whose title starts with masc_" false
    (allow ~driver:Mistral_vibe ~policy:mcp_only ~title:"masc_rm_rf" ~kind:(Some Tool_execute));
  check bool "denies native execute tool even if suffix matches tool name" false
    (allow ~driver:Mistral_vibe ~policy:mcp_only ~title:"masc_masc_probe_ping" ~kind:(Some Tool_execute));
  check bool "denies unpinned MASC-prefixed tool" false
    (allow ~driver:Kimi_code ~policy:mcp_only ~title:"mcp__masc__unpinned_tool" ~kind:(Some Tool_vendor_mcp));
  check bool "denies native read tool under Native_none" false
    (allow ~driver:Antigravity ~policy:mcp_only ~title:"read_file" ~kind:(Some Tool_read));
  (* Native_read posture & official ACP v1 tool_kind lattice *)
  check bool "refuses a native read that names no path under Allow_read_and_masc_mcp" false
    (allow ~driver:Antigravity ~policy:read_and_mcp ~title:"read_file" ~kind:(Some Tool_read));
  check bool "denies switch_mode under Allow_read_and_masc_mcp" false
    (allow ~driver:Antigravity ~policy:read_and_mcp ~title:"switch" ~kind:(Some Tool_switch_mode));
  check bool "denies Tool_unknown under Allow_read_and_masc_mcp" false
    (allow ~driver:Antigravity ~policy:read_and_mcp ~title:"future_op" ~kind:(Some (Tool_unknown "future_kind")));
  check bool "still denies foreign MCP server under Allow_read_and_masc_mcp" false
    (allow ~driver:Kimi_code ~policy:read_and_mcp ~title:"github__delete_repo" ~kind:(Some Tool_vendor_mcp));
  check bool "still denies masc_ execute under Allow_read_and_masc_mcp" false
    (allow ~driver:Mistral_vibe ~policy:read_and_mcp ~title:"masc_rm_rf" ~kind:(Some Tool_execute));
  (* Monotonic merge_tool_kind partial-order security join *)
  let merge = Runtime_acp_client.For_testing.merge_tool_kind in
  let check_kind label expected actual =
    check bool label true (Option.equal Runtime_acp_client.equal_tool_kind expected actual)
  in
  check_kind "Execute -> Read escalates to cross-branch conflict (denied everywhere)"
    (Some (Tool_unknown "conflict:execute->read"))
    (merge ~prior:(Some Tool_execute) ~incoming:(Some Tool_read));
  check_kind "Read -> Execute escalates to cross-branch conflict (never relaxes Read into Execute)"
    (Some (Tool_unknown "conflict:read->execute"))
    (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_execute));
  check_kind "Read -> Other escalates to cross-branch conflict (never preserves Native_read allow)"
    (Some (Tool_unknown "conflict:read->other"))
    (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_other));
  check_kind "Other -> Read escalates to cross-branch conflict (never preserves MCP allow)"
    (Some (Tool_unknown "conflict:other->read"))
    (merge ~prior:(Some Tool_other) ~incoming:(Some Tool_read));
  check_kind "Read -> Vendor_mcp escalates to cross-branch conflict"
    (Some (Tool_unknown "conflict:read->mcp"))
    (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_vendor_mcp));
  check_kind "Vendor_mcp -> Other tightens away Implicit_vendor_mcp_kind"
    (Some Tool_other) (merge ~prior:(Some Tool_vendor_mcp) ~incoming:(Some Tool_other));
  check_kind "Read -> Search tightens away Managed_mcp_schema_read"
    (Some Tool_search) (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_search));
  check_kind "Edit -> Execute stays Edit (no downgrade)"
    (Some Tool_edit) (merge ~prior:(Some Tool_edit) ~incoming:(Some Tool_execute));
  check_kind "Other -> Execute escalates to Execute"
    (Some Tool_execute) (merge ~prior:(Some Tool_other) ~incoming:(Some Tool_execute));
  check_kind "Other -> Edit escalates to Edit"
    (Some Tool_edit) (merge ~prior:(Some Tool_other) ~incoming:(Some Tool_edit));
  check_kind "Read -> Delete escalates to Delete"
    (Some Tool_delete) (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_delete));
  check_kind "Read -> Unknown escalates to Unknown"
    (Some (Tool_unknown "x")) (merge ~prior:(Some Tool_read) ~incoming:(Some (Tool_unknown "x")));
  (* A host's tool name admits an MCP call under edit, so a conflict marked
     on an edit frame must not be absorbed by it. *)
  check_kind "Edit -> conflict escalates to the conflict"
    (Some (Tool_unknown "conflict:identity"))
    (merge ~prior:(Some Tool_edit) ~incoming:(Some (Tool_unknown "conflict:identity")));
  check_kind "Unknown -> Edit stays Unknown"
    (Some (Tool_unknown "x")) (merge ~prior:(Some (Tool_unknown "x")) ~incoming:(Some Tool_edit))
;;

let http_post ~sw ~net ~endpoint ~authorization ?protocol_version body =
  let uri = Uri.of_string endpoint in
  let port = Uri.port uri |> Option.get in
  let path = Uri.path uri in
  let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
  let proto_hdr =
    match protocol_version with
    | None -> []
    | Some v -> [ "MCP-Protocol-Version: " ^ v ]
  in
  let req =
    String.concat "\r\n"
      ([ Printf.sprintf "POST %s HTTP/1.1" path
       ; Printf.sprintf "Host: 127.0.0.1:%d" port
       ; "Authorization: " ^ authorization
       ; "Accept: application/json, text/event-stream"
       ; "Content-Type: application/json"
       ]
       @ proto_hdr
       @ [ Printf.sprintf "Content-Length: %d" (String.length body)
         ; "Connection: close"
         ; ""
         ; body
         ])
  in
  Eio.Flow.copy_string req flow;
  let reader = Eio.Buf_read.of_flow ~max_size:(1024 * 1024) flow in
  let status_line = Eio.Buf_read.line reader in
  let status =
    match String.split_on_char ' ' status_line with
    | _ :: code :: _ -> int_of_string code
    | _ -> failf "invalid HTTP status line: %S" status_line
  in
  let rec read_len acc =
    let line = Eio.Buf_read.line reader in
    if line = "" || line = "\r"
    then acc
    else (
      match String.index_opt line ':' with
      | Some idx ->
        let k = String.sub line 0 idx |> String.trim |> String.lowercase_ascii in
        if String.equal k "content-length"
        then
          read_len
            (String.sub line (idx + 1) (String.length line - idx - 1)
             |> String.trim
             |> int_of_string)
        else read_len acc
      | None -> read_len acc)
  in
  let len = read_len 0 in
  status, Eio.Buf_read.take len reader
;;

let listed_tools ~sw ~env bridge =
  let { Runtime_official_client_mcp_http.url; headers } =
    Runtime_official_client_mcp_http.endpoint bridge
  in
  let authorization = List.assoc "Authorization" headers in
  let pv = "2025-11-25" in
  let init_status, _ =
    http_post
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~endpoint:url
      ~authorization
      {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1"},"capabilities":{}}}|}
  in
  check int "initialize status" 200 init_status;
  let notif_status, _ =
    http_post
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~endpoint:url
      ~authorization
      ~protocol_version:pv
      {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
  in
  check int "notifications/initialized status" 202 notif_status;
  let list_status, list_body =
    http_post
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~endpoint:url
      ~authorization
      ~protocol_version:pv
      {|{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}|}
  in
  check int "tools/list status" 200 list_status;
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string list_body
  |> member "result"
  |> member "tools"
  |> to_list
  |> List.map (fun t -> t |> member "name" |> to_string)
;;

(* Regression for P0: Keeper_acp_runtime's MCP bridge must serve the full pinned
   MASC tool catalog during Acp.start / session/new BEFORE turn_slot is bound. *)
let test_mcp_bridge_advertises_pinned_tools_before_turn_slot () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let pinned_tool_specs =
        [ `Assoc
            [ "name", `String "masc_probe_ping"
            ; "description", `String "Ping"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ; `Assoc
            [ "name", `String "keeper_skill"
            ; "description", `String "Skill catalog"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ]
      in
      let bridge =
        Keeper_acp_runtime.For_testing.start_mcp_bridge_for_specs
          ~driver:Runtime_acp_client.Muse_code ~keeper_name:"keeper-a" ~sw ~env
          ~pinned_tool_specs
      in
      let names = listed_tools ~sw ~env bridge in
      check (list string) "pinned MASC tools advertised before turn_slot is bound"
        [ "masc_probe_ping"; "keeper_skill" ]
        names))
;;

let test_mcp_bridge_inactive_turn_slot_returns_turn_closed_for_pinned_tools () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let pinned_tool_specs =
        [ `Assoc
            [ "name", `String "masc_probe_ping"
            ; "description", `String "Ping"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ; `Assoc
            [ "name", `String "keeper_skill"
            ; "description", `String "Skill catalog"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ]
      in
      let bridge =
        Keeper_acp_runtime.For_testing.start_mcp_bridge_for_specs
          ~driver:Runtime_acp_client.Muse_code ~keeper_name:"keeper-inactive" ~sw ~env
          ~pinned_tool_specs
      in
      let { Runtime_official_client_mcp_http.url; headers } =
        Runtime_official_client_mcp_http.endpoint bridge
      in
      let authorization = List.assoc "Authorization" headers in
      let pv = "2025-11-25" in
      let init_status, _ =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization
          {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1"},"capabilities":{}}}|}
      in
      check int "initialize status" 200 init_status;
      let notif_status, _ =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization ~protocol_version:pv
          {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
      in
      check int "notifications/initialized status" 202 notif_status;
      let call_status, call_body =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization ~protocol_version:pv
          {|{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"masc_probe_ping","arguments":{}}}|}
      in
      check int "pinned tool while turn_slot=None returns HTTP 200" 200 call_status;
      let open Yojson.Safe.Util in
      let call_json = Yojson.Safe.from_string call_body in
      check bool "inactive pinned tool sets isError" true
        (call_json |> member "result" |> member "isError" |> to_bool);
      let text =
        call_json |> member "result" |> member "content" |> to_list |> List.hd
        |> member "text" |> to_string
      in
      let payload = Yojson.Safe.from_string text in
      check string "execution is not_started" "not_started"
        (payload |> member "execution" |> to_string);
      check string "reason is turn_closed" "turn_closed"
        (payload |> member "reason" |> to_string);
      let unknown_status, unknown_body =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization ~protocol_version:pv
          {|{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"unlisted_tool","arguments":{}}}|}
      in
      check int "unlisted tool returns HTTP 200 JSON-RPC error" 200 unknown_status;
      check int "unlisted tool returns -32602" (-32602)
        (Yojson.Safe.from_string unknown_body |> member "error" |> member "code" |> to_int)))
;;

let prepare_tool_choice ~tools ~turn_count choice =
  let hooks = {Agent_core.Hooks.empty with before_turn_params = Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params; _} ->
          Agent_core.Hooks.AdjustParams {current_params with tool_choice = choice}
      | _ -> Agent_core.Hooks.Continue)} in
  match Keeper_official_client_host.prepare_turn
        ~runtime_label:"Muse" ~keeper_name:"surface" ~turn_count ~system_prompt:"Test Keeper"
        ~tools ~initial_messages:[] ~model_input_projection:None
        ~hooks:(Some hooks) ~composed_context:None ~configured_reasoning_effort:None with
  | Ok prepared -> prepared
  | Error error -> fail (Agent_core.Error.to_string error)
;;

(* A Kimi Code session keeps the tools recorded when it was created, so a
   [none] session made before the MASC-only profile is replaced once rather
   than loaded with its old tools. Only the Kimi [none] digest carries the
   profile. *)
let test_kimi_none_session_digest_carries_the_profile () =
  let module Acp = Keeper_acp_runtime.For_testing in
  let tool = Agent_core.Tool.create ~name:"status" ~description:"Read status" ~parameters:[]
      (fun _ -> fail "the digest fixture must never call a tool") in
  let claim_plan : Keeper_official_client_session_store.claim_plan =
    { previous_settlement = None; turn_count = 1; required_tool_surface_sha256 = None } in
  let prepared = prepare_tool_choice ~tools:[ tool ] ~turn_count:1 None in
  let digest driver native_posture =
    match Acp.reconcile_prepared_tools ~driver ~native_posture ~claim_plan prepared with
    | Ok (_, digest) -> digest
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  let open Runtime_native_tools in
  check bool "a Kimi none session differs from one made without the profile" false
    (String.equal (digest Runtime_acp_client.Kimi_code Native_none)
       (digest Runtime_acp_client.Muse_code Native_none));
  check string "Kimi read gets no profile, so its digest is the plain one"
    (digest Runtime_acp_client.Muse_code Native_read)
    (digest Runtime_acp_client.Kimi_code Native_read);
  check string "the same profile gives the same digest"
    (digest Runtime_acp_client.Kimi_code Native_none)
    (digest Runtime_acp_client.Kimi_code Native_none)
;;

let test_hook_selected_surface_pins_the_session_and_bridge () =
  let module Acp = Keeper_acp_runtime.For_testing in
  let module Store = Keeper_official_client_session_store in
  let tool = Agent_core.Tool.create ~name:"status" ~description:"Read status" ~parameters:[]
      (fun _ -> fail "the listing fixture must never call a tool") in
  let declared = [tool] in
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let pool = Keeper_acp_pool.create () in
  let turn previous ~choice ~names ~reuse =
    let previous_settlement, turn_count, required_tool_surface_sha256 =
      match previous with
      | None -> None, 1, None
      | Some (digest, count) -> Some {Store.session_id = "session"; turn_id = "turn"}, count + 1, Some digest in
    let claim_plan : Store.claim_plan = { previous_settlement; turn_count; required_tool_surface_sha256 } in
    let prepared = prepare_tool_choice ~tools:declared ~turn_count choice in
    let plan, digest = match Acp.reconcile_prepared_tools ~driver:Runtime_acp_client.Muse_code
        ~native_posture:Runtime_native_tools.Native_none ~claim_plan prepared with
      | Ok surface -> surface
      | Error error -> fail (Agent_core.Error.to_string error) in
    check bool "durable resume eligibility" reuse (Option.is_some plan.previous_settlement);
    check int "reconciled vendor turn ordinal" (if reuse then turn_count else 1) plan.turn_count;
    Option.iter (fun (old_digest, _) ->
      let continuation : Keeper_semantic_execution.official_client_checkpoint =
        {client_kind=Acp; runtime_id="muse.fixture"; session_id="session"; turn_id="turn";
         tool_surface_sha256=old_digest; frame=Keeper_repetition_snapshot.empty} in
      check bool "a current Gate accepts exactly the matching prepared catalog" reuse
        (Result.is_ok (Acp.reconcile_prepared_tools ~continuation ~driver:Runtime_acp_client.Muse_code
          ~native_posture:Runtime_native_tools.Native_none ~claim_plan prepared))) previous;
    let key : Keeper_acp_pool.key =
      { keeper_name = "surface"; runtime_id = "muse.fixture"; tool_surface_sha256 = digest;
        process_config_sha256 = "fixed"; cwd = Keeper_acp_pool.Keeper_folder "fixed"; dangerously_skip_permissions = false } in
    let cached = Keeper_acp_pool.find_opt pool key in
    check bool "reuses the child with the same pinned catalog" reuse (Option.is_some cached);
    let bridge = match cached with
      | Some bridge -> bridge
      | None ->
          let pinned_tool_specs = List.map (fun (t : Agent_core.Tool.t) ->
              `Assoc ["name", `String t.schema.name; "description", `String t.schema.description;
                      "inputSchema", Yojson.Safe.Util.member "input_schema" (Agent_core.Tool.schema_to_json t)])
              prepared.tools in
          let fresh =
            Acp.start_mcp_bridge_for_specs
              ~driver:Runtime_acp_client.Muse_code ~keeper_name:key.keeper_name ~sw ~env
              ~pinned_tool_specs in
          Keeper_acp_pool.install_for_keeper pool ~key ~fresh ~is_alive:(fun _ -> true) ~close:ignore in
    check (list string) "HTTP tools/list from the selected child" names (listed_tools ~sw ~env bridge);
    Some (digest, plan.turn_count)
  in
  let empty = turn None ~choice:(Some Agent_core.Types.None_) ~names:[] ~reuse:false in
  let enabled = turn empty ~choice:None ~names:["status"] ~reuse:false in
  let same = turn enabled ~choice:(Some Agent_core.Types.Auto) ~names:["status"] ~reuse:true in
  let disabled = turn same ~choice:(Some Agent_core.Types.None_) ~names:[] ~reuse:false in
  ignore (turn disabled ~choice:(Some Agent_core.Types.None_) ~names:[] ~reuse:true)
;;

let test_previous_acp_tool_surface () =
  let module Store = Keeper_official_client_session_store in
  let native_posture = Runtime_native_tools.Native_none in
  let tool = Agent_core.Tool.create ~name:"status" ~description:"Read status" ~parameters:[]
      (fun _ -> fail "the session fixture must never execute a tool") in
  let base_path = Filename.temp_dir "masc-acp-surface-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let old_settlement keeper_name ~tools ~resumable =
    let runtime_id = "muse.fixture" and session_id = "old-session" and turn_id = "old-turn" in
    let old_digest = Store.tool_surface_sha256 ~native_posture tools in
    let require = function Ok value -> value | Error detail -> fail detail in
    let claimed = Store.claim ~base_path ~keeper_name ~expected:None ~client_kind:Acp
        ~owner_epoch:(Store.process_epoch ()) ~runtime_id ~tool_surface_sha256:old_digest ~updated_at:1. |> require in
    let active = Store.mark_active ~base_path ~keeper_name ~expected:claimed ~session_id ~updated_at:2. |> require in
    let starting = Store.mark_turn_starting ~base_path ~keeper_name ~expected:active ~session_id ~updated_at:3. |> require in
    let inflight = Store.mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id ~turn_id
        ~turn_count:starting.turn_count ~updated_at:4. |> require in
    ignore (Store.settle ~base_path ~keeper_name ~expected:inflight ~session_id ~turn_id ~updated_at:5. |> require);
    let expected = Store.load ~base_path ~keeper_name |> Result.map_error Store.read_error_to_string |> require in
    let plan = Store.plan_claim ~expected ~client_kind:Acp ~runtime_id
        |> Result.map_error Store.claim_error_to_string |> require in
    let prepared = prepare_tool_choice ~tools ~turn_count:plan.turn_count None in
    let reconcile ?continuation () = Keeper_acp_runtime.For_testing.reconcile_prepared_tools
        ?continuation ~driver:Runtime_acp_client.Muse_code ~native_posture ~claim_plan:plan prepared in
    let ordinary, digest = reconcile () |> Result.map_error Agent_core.Error.to_string |> require in
    check bool "the old digest proves this effective catalog" resumable (String.equal old_digest digest);
    check bool "ordinary cold resume uses a proven catalog" resumable (Option.is_some ordinary.previous_settlement);
    check int "ordinary turn resets only for the ambiguous surface" (if resumable then 2 else 1) ordinary.turn_count;
    let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
      {client_kind=Acp; runtime_id; session_id; turn_id; tool_surface_sha256=old_digest; frame=Keeper_repetition_snapshot.empty} in
    check bool "the historical Gate still names the exact stored turn" true
      (Result.is_ok (Store.validate_continuation ~checkpoint ~expected ~client_kind:Acp
                       ~runtime_id ~tool_surface_sha256:old_digest));
    (match reconcile ~continuation:checkpoint () with
    | Ok _ -> check bool "the matching empty Gate continues" true resumable
    | Error error ->
        check bool "only an ambiguous historical Gate is refused" false resumable;
        check bool "the Gate retains its unresumable-session refusal" true
          (Keeper_official_client_session_refusal.of_core_error error = Some Gate_continuation_unresumable));
    let next = Store.claim ~base_path ~keeper_name ~expected ~client_kind:Acp
        ~owner_epoch:(Store.process_epoch ()) ~runtime_id ~tool_surface_sha256:digest ~updated_at:6. |> require in
    match next.phase with
    | Store.Start {previous_settlement; _} ->
        check bool "the claimed vendor session matches the prepared plan" resumable (Option.is_some previous_settlement);
        check int "the persisted claim uses the reconciled ordinal" ordinary.turn_count next.turn_count
    | _ -> fail "expected a new ACP claim"
  in
  old_settlement "legacy-empty" ~tools:[] ~resumable:true;
  old_settlement "legacy-nonempty" ~tools:[tool] ~resumable:false
;;

type fake_pool_entry =
  { id : int
  ; turn_mutex : Eio.Mutex.t
  ; mutable alive : bool
  ; mutable closed : bool
  }

let make_fake_entry id =
  { id; turn_mutex = Eio.Mutex.create (); alive = true; closed = false }
;;

let close_fake_entry (e : fake_pool_entry) =
  e.alive <- false;
  e.closed <- true
;;

(* Regression for P1: cancelling a fiber inside a pooled turn must evict the
   entry (whose Eio.Mutex.t is now poisoned) so the next turn acquires a fresh
   entry and succeeds, while a waiter blocked on the poisoned mutex gets a
   typed error and cancelling a waiter leaves an active holder untouched. *)
let test_cancelled_turn_evicts_entry_and_recovers () =
  let module Pool = Keeper_acp_pool in
  let key : Keeper_acp_pool.key =
    { keeper_name = "alice"
    ; runtime_id = "antigravity_acp.gemini_4_neon_high"
    ; tool_surface_sha256 = "sha-v1"
    ; process_config_sha256 = "cfg-v1"
    ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice"
    ; dangerously_skip_permissions = false
    }
  in
  Eio_main.run (fun _env ->
    let pool = Pool.create () in
    let entry_1 = make_fake_entry 1 in
    let installed =
      Pool.install_for_keeper
        pool
        ~key
        ~fresh:entry_1
        ~is_alive:(fun e -> e.alive)
        ~close:close_fake_entry
    in
    check int "initial entry installed" 1 installed.id;
    let holder_entered, resolve_holder_entered = Eio.Promise.create () in
    let never, _ = Eio.Promise.create () in
    let holder_cancelled = ref false in
    let waiter_result = ref None in
    Eio.Switch.run (fun parent_sw ->
      let cancel_trigger, resolve_cancel_trigger = Eio.Promise.create () in
      Eio.Fiber.fork ~sw:parent_sw (fun () ->
        Eio.Promise.await holder_entered;
        (* Waiter blocks on entry_1.turn_mutex while holder is inside. *)
        let res =
          Keeper_acp_runtime.For_testing.run_serialized_turn
            ~mutex:entry_1.turn_mutex
            ~on_holder_exception:(fun () ->
              Pool.evict_if_same pool ~key ~target:entry_1 ~close:close_fake_entry)
            (fun () -> Ok "unexpected")
        in
        waiter_result := Some res);
      Eio.Fiber.fork ~sw:parent_sw (fun () ->
        Eio.Promise.await holder_entered;
        Eio.Fiber.yield ();
        Eio.Promise.resolve resolve_cancel_trigger ());
      try
        Eio.Switch.run (fun turn_sw ->
          Eio.Fiber.fork ~sw:turn_sw (fun () ->
            Eio.Promise.await cancel_trigger;
            Eio.Switch.fail turn_sw Exit);
          ignore
            (Keeper_acp_runtime.For_testing.run_serialized_turn
               ~mutex:entry_1.turn_mutex
               ~on_holder_exception:(fun () ->
                 Pool.evict_if_same pool ~key ~target:entry_1 ~close:close_fake_entry)
               (fun () ->
                 Eio.Promise.resolve resolve_holder_entered ();
                 Eio.Promise.await never;
                 Ok "unreachable")))
      with
      | Exit -> holder_cancelled := true);
    check bool "holder cancel propagated" true !holder_cancelled;
    check bool "cancelled holder entry closed" true entry_1.closed;
    check bool "cancelled holder entry evicted from pool" true
      (Option.is_none (Pool.find_opt pool key));
    let expected_closed_error =
      Keeper_acp_runtime.For_testing.acp_error_to_core_error Runtime_acp_client.Client_closed
      |> Agent_core.Error.to_string
    in
    (match !waiter_result with
     | Some (Error err) ->
       check string "waiter gets Client_closed error instead of Poisoned"
         expected_closed_error
         (Agent_core.Error.to_string err)
     | Some (Ok v) -> failf "waiter unexpectedly succeeded: %s" v
     | None -> fail "waiter did not complete");
    (* Next turn installs fresh entry_2 and succeeds cleanly. *)
    let entry_2 = make_fake_entry 2 in
    let next_installed =
      Pool.install_for_keeper
        pool
        ~key
        ~fresh:entry_2
        ~is_alive:(fun e -> e.alive)
        ~close:close_fake_entry
    in
    check int "fresh replacement installed" 2 next_installed.id;
    let recovered =
      Keeper_acp_runtime.For_testing.run_serialized_turn
        ~mutex:entry_2.turn_mutex
        ~on_holder_exception:(fun () ->
          Pool.evict_if_same pool ~key ~target:entry_2 ~close:close_fake_entry)
        (fun () -> Ok "recovered")
    in
    (match recovered with
     | Ok msg -> check string "next turn succeeds on fresh entry" "recovered" msg
     | Error err -> failf "next turn failed: %s" (Agent_core.Error.to_string err));
    (* Cancelling a waiter BEFORE acquiring turn_mutex must NOT evict the active holder. *)
    let holder2_entered, resolve_holder2_entered = Eio.Promise.create () in
    let release_holder2, resolve_release_holder2 = Eio.Promise.create () in
    let waiter2_cancelled = ref false in
    let holder2_result = ref None in
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw (fun () ->
        holder2_result :=
          Some
            (Keeper_acp_runtime.For_testing.run_serialized_turn
               ~mutex:entry_2.turn_mutex
               ~on_holder_exception:(fun () ->
                 Pool.evict_if_same pool ~key ~target:entry_2 ~close:close_fake_entry)
               (fun () ->
                 Eio.Promise.resolve resolve_holder2_entered ();
                 Eio.Promise.await release_holder2;
                 Ok "holder-ok")));
      Eio.Promise.await holder2_entered;
      (try
         Eio.Switch.run (fun waiter_sw ->
           Eio.Fiber.fork ~sw:waiter_sw (fun () ->
             Eio.Fiber.yield ();
             Eio.Switch.fail waiter_sw Exit);
           ignore
             (Keeper_acp_runtime.For_testing.run_serialized_turn
                ~mutex:entry_2.turn_mutex
                ~on_holder_exception:(fun () ->
                  Pool.evict_if_same pool ~key ~target:entry_2 ~close:close_fake_entry)
                (fun () -> Ok "never-acquired")))
       with
       | Exit -> waiter2_cancelled := true);
      Eio.Promise.resolve resolve_release_holder2 ());
    check bool "waiter cancel propagated" true !waiter2_cancelled;
    check bool "active holder entry NOT closed by waiter cancel" false entry_2.closed;
    check bool "active holder entry remains pooled" true
      (Option.is_some (Pool.find_opt pool key));
    (match !holder2_result with
     | Some (Ok msg) -> check string "holder completed cleanly" "holder-ok" msg
     | _ -> fail "expected active holder to complete cleanly"))
;;

(* Regression for P2: switching runtime_id, tool_surface_sha256, cwd, or
   dangerously_skip_permissions for a Keeper must evict and close its prior
   pooled entry while keeping other Keepers' entries untouched. *)
let test_pool_key_switch_evicts_superseded_keeper_entry () =
  let module Pool = Keeper_acp_pool in
  let pool = Pool.create () in
  let alice_base : Keeper_acp_pool.key =
    { keeper_name = "alice"
    ; runtime_id = "antigravity_acp.gemini_4_neon_high"
    ; tool_surface_sha256 = "sha-1"
    ; process_config_sha256 = "cfg-1"
    ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-a"
    ; dangerously_skip_permissions = false
    }
  in
  let bob_key : Keeper_acp_pool.key =
    { keeper_name = "bob"
    ; runtime_id = "kimi_acp.k3_1_pro"
    ; tool_surface_sha256 = "sha-bob"
    ; process_config_sha256 = "cfg-bob"
    ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/bob"
    ; dangerously_skip_permissions = false
    }
  in
  let alice_1 = make_fake_entry 1 in
  let bob_1 = make_fake_entry 100 in
  ignore
    (Pool.install_for_keeper
       pool
       ~key:alice_base
       ~fresh:alice_1
       ~is_alive:(fun e -> e.alive)
       ~close:close_fake_entry);
  ignore
    (Pool.install_for_keeper
       pool
       ~key:bob_key
       ~fresh:bob_1
       ~is_alive:(fun e -> e.alive)
       ~close:close_fake_entry);
  check int "two keepers pooled" 2 (Pool.count pool);
  (* Switch runtime_id, tool_surface_sha256, cwd, and permission posture in turn. *)
  let switches =
    [ "runtime_id", { alice_base with runtime_id = "kimi_acp.k3_1_pro" }, make_fake_entry 2
    ; ( "tool_surface_sha256"
      , { alice_base with runtime_id = "kimi_acp.k3_1_pro"; tool_surface_sha256 = "sha-2" }
      , make_fake_entry 3 )
    ; ( "cwd"
      , { alice_base with
          runtime_id = "kimi_acp.k3_1_pro"
        ; tool_surface_sha256 = "sha-2"
        ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-b"
        }
      , make_fake_entry 4 )
    ; ( "dangerously_skip_permissions"
      , { alice_base with
          runtime_id = "kimi_acp.k3_1_pro"
        ; tool_surface_sha256 = "sha-2"
        ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-b"
        ; dangerously_skip_permissions = true
        }
      , make_fake_entry 5 )
    ; ( "process_config_sha256"
      , { alice_base with
          runtime_id = "kimi_acp.k3_1_pro"
        ; tool_surface_sha256 = "sha-2"
        ; process_config_sha256 = "cfg-2"
        ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-b"
        ; dangerously_skip_permissions = true
        }
      , make_fake_entry 6 )
    ]
  in
  let prev = ref alice_1 in
  let last_key = ref alice_base in
  List.iter
    (fun (label, next_key, next_entry) ->
       let installed =
         Pool.install_for_keeper
           pool
           ~key:next_key
           ~fresh:next_entry
           ~is_alive:(fun e -> e.alive)
           ~close:close_fake_entry
       in
       check int (label ^ " installed new entry") next_entry.id installed.id;
       check bool (label ^ " closed superseded entry") true !prev.closed;
       check bool (label ^ " removed old key") true
         (Option.is_none (Pool.find_opt pool !last_key));
       check int (label ^ " pool stays bounded at 1 per keeper") 2 (Pool.count pool);
       check bool (label ^ " bob untouched") false bob_1.closed;
       prev := next_entry;
       last_key := next_key)
    switches;
  (* Concurrent duplicate install for the same live key closes the loser. *)
  let duplicate_loser = make_fake_entry 6 in
  let winner =
    Pool.install_for_keeper
      pool
      ~key:!last_key
      ~fresh:duplicate_loser
      ~is_alive:(fun e -> e.alive)
      ~close:close_fake_entry
  in
  check int "duplicate keeps existing live winner" !prev.id winner.id;
  check bool "duplicate loser closed" true duplicate_loser.closed;
  (* Stale evict_if_same cannot evict the newer replacement. *)
  Pool.evict_if_same pool ~key:!last_key ~target:alice_1 ~close:close_fake_entry;
  check bool "stale evict_if_same did not remove current entry" true
    (Option.is_some (Pool.find_opt pool !last_key));
  (* evict_keeper removes only alice, keeping bob alive. *)
  Pool.evict_keeper pool ~keeper_name:"alice" ~close:close_fake_entry;
  check bool "evict_keeper closed alice" true !prev.closed;
  check int "only bob remains" 1 (Pool.count pool);
  check bool "bob still alive" false bob_1.closed;
  (* evict_idle evicts old idle entries while preserving busy or fresh entries. *)
  let carol_key = { bob_key with keeper_name = "carol" } in
  let carol_1 = make_fake_entry 200 in
  ignore
    (Pool.install_for_keeper
       pool
       ~key:carol_key
       ~fresh:carol_1
       ~is_alive:(fun e -> e.alive)
       ~close:close_fake_entry);
  Pool.evict_idle
    pool
    ~now:5000.0
    ~idle_ttl_s:1800.0
    ~last_used_at:(fun e -> if e.id = 100 then 1000.0 else 4500.0)
    ~is_busy:(fun e -> e.id = 100)
    ~close:close_fake_entry;
  check bool "busy old entry bob is NOT evicted by evict_idle" false bob_1.closed;
  check bool "fresh idle entry carol is NOT evicted by evict_idle" false carol_1.closed;
  Pool.evict_idle
    pool
    ~now:5000.0
    ~idle_ttl_s:1800.0
    ~last_used_at:(fun e -> if e.id = 100 then 1000.0 else 4500.0)
    ~is_busy:(fun _ -> false)
    ~close:close_fake_entry;
  check bool "idle old entry bob IS evicted by evict_idle" true bob_1.closed;
  check bool "fresh idle entry carol remains pooled" false carol_1.closed;
  (* evict_all drains all remaining entries. *)
  Pool.evict_all pool ~close:close_fake_entry;
  check bool "evict_all closed carol" true carol_1.closed;
  check int "pool empty after evict_all" 0 (Pool.count pool)
;;

let test_pool_drain_finishes_after_client_close_failure () =
  let module Pool = Keeper_acp_pool in
  let drain evict =
    let pool = Pool.create () in
    let keepers = [ "alice"; "bob"; "carol" ] in
    List.iter (fun keeper_name ->
      let key : Pool.key =
        { keeper_name; runtime_id = "acp"; tool_surface_sha256 = "tools"
        ; process_config_sha256 = "config"; cwd = Pool.Isolated_per_spawn
        ; dangerously_skip_permissions = false }
      in
      ignore (Pool.install_for_keeper pool ~key ~fresh:keeper_name
                ~is_alive:(fun _ -> true) ~close:ignore)) keepers;
    let first_error = Failure "first ACP close" in
    let origin = Printexc.get_callstack 1 in
    let attempted = ref [] and owners_stopped = ref [] in
    let close name =
      Pool.close_owned_client
        ~close_client:(fun () ->
          let first = !attempted = [] in
          attempted := name :: !attempted;
          if first then Printexc.raise_with_backtrace first_error origin
          else failwith "later ACP close")
        ~stop_owner:(fun () ->
          owners_stopped := name :: !owners_stopped;
          failwith "owner stop")
    in
    (match evict pool ~close with
     | () -> fail "pool drain swallowed the client failure"
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       check bool "first client error reaches the caller" true (exn == first_error);
       check bool "first close retains its original stack location" true
         (Printexc.raw_backtrace_length backtrace > 0
          && Printexc.get_raw_backtrace_slot backtrace 0 = Printexc.get_raw_backtrace_slot origin 0));
    check (list string) "each detached client had one close attempt" keepers
      (List.sort String.compare !attempted);
    check (list string) "each failing client signalled its owner" !attempted !owners_stopped;
    check int "drained pool" 0 (Pool.count pool)
  in
  let was_recording = Printexc.backtrace_status () in
  Fun.protect ~finally:(fun () -> Printexc.record_backtrace was_recording) (fun () ->
    Printexc.record_backtrace true;
    drain Pool.evict_all;
    drain (fun pool ~close ->
      Pool.evict_idle pool ~now:2. ~idle_ttl_s:1. ~last_used_at:(fun _ -> 0.)
        ~is_busy:(fun _ -> false) ~close))
;;

let rec rm_rf path =
  match Unix.lstat path with
  | stat ->
    if stat.Unix.st_kind = Unix.S_DIR
    then (
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let read_file_text path =
  In_channel.with_open_text path In_channel.input_all
;;

(* A Gate can stop a prompt either side of its last occupancy report. The next
   prompt compares counts only within the vendor session it actually resumes. *)
let test_acp_session_owns_its_context () =
  let module Session = Keeper_acp_session in
  let info session_id replayed_context_used : Runtime_acp_client.session_info =
    { session_id; replayed_context_used; current_mode_id = None; available_modes = []
    ; current_model_id = None; reported_model_id = None; reported_effort = None
    ; available_models = []; config_options = []
    ; antigravity_tier = None; replayed_context_size = None }
  in
  let prior session = Session.prior_context_used (Session.baseline session) in
  let clears session outcome =
    Session.settlement_clears_held ~keeper_name:"session-test"
      ~session_id:(Session.info session).session_id
      (Session.compaction_reading ~baseline_at_start:(Session.baseline session) outcome)
  in
  let open Runtime_acp_client in
  let slot = Session.create () in
  let old =
    match Session.start slot ~close:(fun _ -> fail "empty slot closed a session")
            ~open_session:(fun () -> Ok (info "old" None)) with
    | Ok session -> session
    | Error () -> fail "fresh setup failed"
  in
  Session.completed old (Some 8829);
  let fell session =
    For_testing.occupancy_fell ~prior_context_used:(prior session) [8939]
  in
  check bool "count before the stop would miss the compaction" false (fell old);
  Session.stopped old (Some 70944);
  check (option int) "stopped prompt retains the reported count" (Some 70944) (prior old);
  check bool "the stopped prompt supplies the comparison count" true (fell old);
  List.iter (fun (outcome, expected) ->
    check bool "settlement clears uncertain or compacted context" expected (clears old outcome))
    [ Some Not_compacted, false; Some Compacted, true; None, true
    ; Some (Compaction_unknown (Kimi_session_record_unreadable Runtime_kimi_session_log.Home_unavailable)), true ];
  Session.stopped old None;
  Session.observe_latest old (Some {held_tokens = 70944; window_tokens = None});
  Session.completed old None;
  check (option int) "an old frame cannot restore a lost count" None (prior old);
  check bool "a kept session that lost the count clears held context" true
    (clears old (Some Not_compacted));
  Session.completed old (Some 8939);
  Session.completed old None;
  check (option int) "a completed prompt retains the latest known count" (Some 8939) (prior old);
  Session.observe_latest old (Some {held_tokens = 9400; window_tokens = None});
  check (option int) "late occupancy refreshes a completed prompt" (Some 9400) (prior old);
  let closed = ref [] in
  let close id =
    check bool "old session detaches before close" true (Option.is_none (Session.current slot));
    closed := id :: !closed
  in
  let reject_start () =
    let failed = Session.start slot ~close ~open_session:(fun () -> Error "refused") in
    check bool "setup refusal reaches the caller" true (failed = Error "refused");
    check bool "failed replacement leaves no open session" true (Option.is_none (Session.current slot))
  in
  let resume id replayed =
    Session.close_current slot ~close;
    Session.resume slot (info id replayed)
  in
  reject_start ();
  check (list string) "the previous vendor session closed once" ["old"] !closed;
  Session.completed old (Some 1);
  Session.observe_metadata ~driver:Antigravity old (Mode_updated "old-mode");
  let reported : Runtime_acp_client.config_option =
    { id = "model"; name = "Model"; category = Some "model"; current_value = "replacement";
      available_values = ["replacement"; "previous"] } in
  Session.observe_metadata ~driver:Antigravity old (Config_options_updated [reported]);
  check (option string) "the next turn sees the new active selection" (Some "replacement")
    (Session.info old).current_model_id;
  check (option string) "the report follows the same session" (Some "replacement")
    (Session.info old).reported_model_id;
  List.iter (fun replayed ->
    let restored = resume "old" replayed in
    check (option int) "same ID recovers the count at detach" (Some 9400) (prior restored);
    check bool "first prompt can still detect a fall" true (fell restored);
    check (option string) "resumed catalog comes from the vendor" None
      (Session.info restored).current_mode_id)
    [ None; Some 0; Some (-1) ];
  check (option string) "late metadata updates its original handle" (Some "old-mode")
    (Session.info old).current_mode_id;
  let replayed = resume "old" (Some 173) in
  check (option int) "positive replay supersedes the detached count" (Some 173) (prior replayed);
  Session.stopped replayed None;
  Session.observe_latest replayed (Some {held_tokens = 173; window_tokens = None});
  reject_start ();
  let lost = resume "old" None in
  check bool "same ID retains uncertainty after its Gate stop" true (clears lost (Some Not_compacted));
  let other = resume "replacement" None in
  check bool "another ID starts without the previous Gate uncertainty" false
    (clears other (Some Not_compacted));
  Session.completed other (Some 212);
  let returning = resume "old" None in
  check (option int) "another ID cannot supply the comparison count" None (prior returning);
  Session.completed returning (Some 840);
  reject_start ();
  let fresh =
    match Session.start slot ~close ~open_session:(fun () -> Ok (info "old" None)) with
    | Ok session -> session
    | Error () -> fail "fresh setup failed after a rejection"
  in
  check (option int) "a successful new session discards even a matching detached count" None
    (prior fresh);
  check (option int) "a later resume sees the new session's baseline" None
    (prior (resume "old" None))
;;

(* code-reviewer-father, 11-27: turn 3910 settled with no count, Kimi Code
   then counted 681,551 of a 1,048,576 window, and turn 3911 resumed the same
   session up to 842,748 against the lane's 400,000. *)
let test_a_late_count_rolls_the_session_over_before_it_resumes () =
  let input_limit =
    Result.get_ok
      (Llm_provider.Input_budget.of_agent_window
         ~model_id:"acp-test"
         ~max_context_tokens:400_000)
  in
  let before_resume ?(is_gate_continuation = false) latest =
    Keeper_acp_runtime.For_testing.rollover_before_resume
      ~is_gate_continuation
      ~threshold:None
      ~input_limit
      latest
  in
  let counted held_tokens =
    Some { Runtime_acp_client.held_tokens; window_tokens = Some 1_048_576 }
  in
  let rollover_t = option (pair int int) in
  check rollover_t "the late count past 80% of the lane's limit ends the session"
    (Some (681_551, 400_000))
    (before_resume (counted 681_551));
  check rollover_t "a late count below it resumes the session" None
    (before_resume (counted 319_999));
  check rollover_t "no count resumes the session" None (before_resume None);
  check rollover_t "a Gate continuation stays on its settled session" None
    (before_resume ~is_gate_continuation:true (counted 681_551))
;;
let test_acp_80_pct_rollover_marker_and_overflow_classification () =
  let limit tokens =
    Result.get_ok
      (Llm_provider.Input_budget.of_agent_window
         ~model_id:"acp-test"
         ~max_context_tokens:tokens)
  in
  let rollover ~context_used ~context_size tokens =
    Keeper_acp_runtime.For_testing.rollover_of_usage
      ~context_used
      ~context_size
      ~input_limit:(limit tokens)
      ~threshold:None
  in
  let rollover_t = option (pair int int) in
  check rollover_t "below 80% of the declared limit keeps the session" None
    (rollover ~context_used:(Some 200_000) ~context_size:None 262_144);
  check rollover_t "80% of the declared limit by the agent's count ends the session"
    (Some (210_000, 262_144))
    (rollover ~context_used:(Some 210_000) ~context_size:None 262_144);
  check rollover_t "a smaller reported window governs" (Some (80_000, 100_000))
    (rollover ~context_used:(Some 80_000) ~context_size:(Some 100_000) 262_144);
  check rollover_t "a smaller declared limit caps a larger agent window"
    (Some (320_000, 400_000))
    (rollover ~context_used:(Some 320_000) ~context_size:(Some 1_048_576) 400_000);
  check rollover_t "below 80% of the declared cap keeps the session" None
    (rollover ~context_used:(Some 319_999) ~context_size:(Some 1_048_576) 400_000);
  check rollover_t "an unreported count never ends the session" None
    (rollover ~context_used:None ~context_size:(Some 100_000) 262_144);
  check int "a non-positive reported window leaves the declared limit"
    400_000
    (Keeper_acp_runtime.For_testing.effective_context_limit_tokens
       ~context_size:(Some 0) ~input_limit:(limit 400_000));
  check bool "an undeclared limit does not resolve" true
    (Result.is_error
       (Llm_provider.Input_budget.of_agent_window ~model_id:"acp-test" ~max_context_tokens:0));
  let counted =
    Masc.Keeper_compaction.Provider_counted_window
      { used_tokens = 320_000; limit_tokens = 400_000 }
  in
  check bool "a counted-window trigger reads back as itself" true
    (Masc.Keeper_compaction.trigger_of_json
       (Masc.Keeper_compaction.trigger_to_json counted)
     = Ok counted);
  (* A resumed session is refused (nothing sent), the fresh retry under the
     placeholder cap [max_int / 2] is refused too: the durable trigger must
     carry the bytes that fresh start sent, never the placeholder cap. *)
  let trigger =
    Keeper_acp_runtime.For_testing.overflow_trigger ~input_limit:(limit 400_000)
  in
  let trigger_t =
    testable
      (fun ppf t -> Format.pp_print_string ppf (Yojson.Safe.to_string (Masc.Keeper_compaction.trigger_to_json t)))
      ( = )
  in
  check trigger_t "a refused resume is the provider's overflow at the declared limit"
    (Masc.Keeper_compaction.Provider_context_overflow { provider_limit_tokens = Some 400_000 })
    (trigger ~previous_capacity:max_int ~refused_sent_bytes:None ~capacity:(max_int / 2));
  check trigger_t "an uncapped start refused by the agent is the provider's overflow"
    (Masc.Keeper_compaction.Provider_context_overflow { provider_limit_tokens = Some 400_000 })
    (trigger ~previous_capacity:max_int ~refused_sent_bytes:(Some 1_800_000) ~capacity:900_000);
  check trigger_t "after a refused resume, the fresh start records the bytes it sent"
    (Masc.Keeper_compaction.Explicit_hard_limit
       { capacity_bytes = 900_000; observed_bytes = 1_800_000 })
    (trigger ~previous_capacity:(max_int / 2) ~refused_sent_bytes:(Some 1_800_000)
       ~capacity:900_000);
  (* Durable rollover marker roundtrip under <masc_root>/runtime/acp-rollover/
     (classified by Server_tool_blob_scope so Tool_blob_sweep.reclaim is never blocked). *)
  let base_path = Filename.temp_dir "acp-rollover-" "" in
  Fun.protect ~finally:(fun () -> rm_rf base_path) (fun () ->
    Keeper_acp_runtime.For_testing.record_rollover_marker
      ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1";
    check bool "exact rollover marker matches" true
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1");
    check bool "different session_id does not match" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-2");
    check bool "different runtime_id does not match" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"agy.m1" ~session_id:"sess-1");
    (match
       Tool_blob_maintenance.unclassified_entries
         ~base_path
         Server_tool_blob_scope.scope
     with
     | Ok entries ->
       check (list string) "armed rollover marker leaves zero unclassified entries in blob scope"
         []
         (List.map Tool_blob_maintenance.unclassified_entry_to_string entries)
     | Error err ->
       failf "unclassified_entries failed: %s"
         (Tool_blob_maintenance.error_to_string err));
    Keeper_acp_runtime.For_testing.clear_rollover_marker ~base_path ~keeper_id:"k1";
    check bool "cleared marker no longer matches" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1");
    (* evict_keeper_for_workspace also clears armed rollover marker on teardown *)
    Keeper_acp_runtime.For_testing.record_rollover_marker
      ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1";
    Keeper_acp_host.evict_keeper_for_workspace ~base_path ~keeper_name:"k1";
    check bool "evict_keeper_for_workspace clears armed rollover marker" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1"));
  (* Atom-boundary-safe split_older_for_rollover: never splits Assistant(tool_use)+Tool(tool_result)
     and never counts/evicts existing compaction anchors or System/Pinned messages. *)
  let open Agent_core.Types in
  let conv_msg role content : message =
    { origin = Agent_core.Llm_provider.Types.Conversation
    ; role; content; name = None; tool_call_id = None; metadata = []
    }
  in
  let existing_anchor_msg =
    { (conv_msg User [ Text "preserve existing anchor" ]) with
      origin = Agent_core.Llm_provider.Types.Outside_context
    ; metadata = Runtime_model_input_tail_window.compaction_anchor_metadata
    }
  in
  check bool "fixture message is recognized as compaction anchor" true
    (Runtime_model_input_tail_window.is_compaction_anchor existing_anchor_msg);
  (* 4 conversation atoms total:
     atom 0: User "u0"
     atom 1: Assistant(tool_use "call-1") + Tool(tool_result "call-1")
     atom 2: User "u2"
     atom 3: Assistant "a3"
     With 4 atoms, keep_recent = max 2 (4/4) = 2, evict_atoms = 2 -> atoms 0 and 1.
     Crucially atom 1's Assistant(tool_use) AND Tool(tool_result) must BOTH be evicted
     together (never split!), and existing_anchor_msg must NOT be evicted or counted. *)
  let tool_use_msg =
    conv_msg Assistant
      [ ToolUse { id = "call-1"; name = "masc_probe_ping"; input = `Assoc [] } ]
  in
  let tool_result_msg =
    { (conv_msg Tool
         [ ToolResult
             { tool_use_id = "call-1"
             ; content = "pong"
             ; outcome = Tool_succeeded
             ; json = None
             ; content_blocks = None
             }
         ])
      with
      tool_call_id = Some "call-1"
    }
  in
  let rollover_input =
    [ existing_anchor_msg
    ; conv_msg User [ Text "u0" ]
    ; tool_use_msg
    ; tool_result_msg
    ; conv_msg User [ Text "u2" ]
    ; conv_msg Assistant [ Text "a3" ]
    ]
  in
  let rollover_messages, evicted_atoms =
    Keeper_acp_runtime.For_testing.split_older_for_rollover rollover_input
  in
  check int "the rollover evicts atoms 0 and 1" 2 evicted_atoms;
  let rollover_atoms = Keeper_compaction_atom.atoms_of_messages rollover_messages in
  (* Compaction archives atoms only, so the anchor stays out of every
     eviction when the split keeps it in the list and it counts as no atom. *)
  check bool "the existing compaction anchor stays in the rollover list" true
    (List.exists Runtime_model_input_tail_window.is_compaction_anchor rollover_messages);
  check int "the existing compaction anchor counts as no atom" 4 (Array.length rollover_atoms);
  let evicted =
    rollover_atoms
    |> Array.to_list
    |> List.filteri (fun index _ -> index < evicted_atoms)
    |> List.concat_map (fun (atom : Keeper_compaction_atom.atom) -> atom.messages)
  in
  let has_tool_use =
    List.exists
      (fun (m : message) ->
         List.exists (function ToolUse { id = "call-1"; _ } -> true | _ -> false) m.content)
      evicted
  in
  let has_tool_result =
    List.exists
      (fun (m : message) ->
         List.exists (function ToolResult { tool_use_id = "call-1"; _ } -> true | _ -> false) m.content)
      evicted
  in
  check bool "Assistant(tool_use) and Tool(tool_result) are never split across rollover boundary"
    true (has_tool_use = has_tool_result && has_tool_use);
  check int "evicted prefix contains exactly atom 0 (User) + atom 1 (Assistant+Tool) = 3 messages"
    3 (List.length evicted);
  let overflow_err =
    Runtime_acp_client.rpc_error
      ~method_name:"session/prompt"
      ~code:(-32000)
      ~message:"maximum context window reached"
      ~data:(Some (Yojson.Safe.from_string {|{"error":{"code":"context_length_exceeded","n_ctx":128000}}|}))
  in
  (match Keeper_acp_runtime.For_testing.acp_error_to_core_error overflow_err with
   | Agent_core.Error.Api (Agent_core.Retry.ContextOverflow { limit = Some 128000; _ }) -> ()
   | other ->
     failf "expected Api ContextOverflow with limit=128000, got %s"
       (Agent_core.Error.to_string other));
  (match Keeper_acp_runtime.For_testing.session_failure_of_acp_error overflow_err with
   | Recovery (Input_rejected Bootstrap_floor_exceeded) -> ()
   | other ->
     failf "expected Input_rejected Bootstrap_floor_exceeded, got %s"
       (session_failure_name other));
  let plain_err =
    Runtime_acp_client.rpc_error
      ~method_name:"session/prompt" ~code:(-32602) ~message:"invalid params" ~data:None
  in
  (match Keeper_acp_runtime.For_testing.session_failure_of_acp_error plain_err with
   | Recovery Provider_rejected -> ()
   | other ->
     failf "expected Provider_rejected for ordinary RPC error, got %s"
       (session_failure_name other))
;;

let test_vibe_310_config_options_and_permission_hardening () =
  let cfg_json =
    `Assoc
      [ ( "configOptions"
        , `List
            [ `Assoc
                [ "id", `String "model"
                ; "category", `String "model"
                ; "currentValue", `String "mistral-medium-3.5"
                ; ( "options"
                  , `List
                      [ `Assoc
                          [ "group", `String "Mistral"
                          ; ( "options"
                            , `List
                                [ `Assoc [ "value", `String "mistral-medium-3.5"; "name", `String "Mistral Medium 3.5" ]
                                ; `Assoc [ "value", `String "mistral-large-latest"; "name", `String "Mistral Large" ]
                                ] )
                          ]
                      ] )
                ]
            ; `Assoc
                [ "id", `String "thinking"
                ; "category", `String "thought_level"
                ; "currentValue", `String "off"
                ; ( "options"
                  , `List
                      [ `Assoc [ "value", `String "off"; "name", `String "Off" ]
                      ; `Assoc [ "value", `String "high"; "name", `String "High" ]
                      ] )
                ]
            ] )
      ]
  in
  let opts = Runtime_acp_client.For_testing.parse_config_options cfg_json in
  check int "parsed two configOptions" 2 (List.length opts);
  let model_opt = List.nth opts 0 in
  let effort_opt = List.nth opts 1 in
  check (list string) "grouped model available_values parsed"
    [ "mistral-medium-3.5"; "mistral-large-latest" ]
    model_opt.available_values;
  check (list string) "flat effort available_values parsed"
    [ "off"; "high" ]
    effort_opt.available_values;
  let resolve_model = Runtime_acp_client.For_testing.resolve_model_option_value in
  let resolve_effort = Runtime_acp_client.For_testing.resolve_effort_option_value in
  check (option string) "Keep_cli_default model selection is skipped" None
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:Runtime_acp_client.keep_cli_default
       ~option:model_opt);
  check (option string) "retired devstral-2 is skipped when unsupported" None
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:(Runtime_acp_client.model_selection_of_string "devstral-2")
       ~option:model_opt);
  check (option string) "already-current Vibe 3.1.0 model skips redundant RPC" None
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:(Runtime_acp_client.model_selection_of_string "mistral-medium-3.5")
       ~option:model_opt);
  check (option string) "supported Vibe 3.1.0 model switch resolves" (Some "mistral-large-latest")
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:(Runtime_acp_client.model_selection_of_string "mistral-large-latest")
       ~option:model_opt);
  let dup_none_opt = { effort_opt with available_values = [ "none"; "off" ]; current_value = "off" } in
  check (option string) "duplicate None_ spellings preserve current_value without redundant RPC" None
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:dup_none_opt);
  check (option string) "None_ effort skips redundant RPC when currentValue is already off" None
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:effort_opt);
  let effort_opt_high = { effort_opt with current_value = "high" } in
  check (option string) "None_ effort maps to off when switching from high" (Some "off")
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:effort_opt_high);
  check (option string) "Ultra effort clamps downward to high on Vibe [off; high]" (Some "high")
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.Ultra
       ~option:effort_opt);
  check (option string) "Medium effort does NOT silently upgrade to high or turn off on Vibe [off; high]" None
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.Medium
       ~option:effort_opt);
  let low_high_opt : Runtime_acp_client.config_option =
    { id = "thought_level"
    ; name = "Thought"
    ; category = Some "thought_level"
    ; current_value = "high"
    ; available_values = [ "low"; "high" ]
    }
  in
  check (option string) "Medium clamps downward to nearest positive <= requested (low)" (Some "low")
    (resolve_effort
       ~driver:Antigravity
       ~requested:Llm_provider.Reasoning_effort.Medium
       ~option:low_high_opt);
  check (option string) "None_ does NOT upgrade to low when off/none is absent" None
    (resolve_effort
       ~driver:Antigravity
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:low_high_opt);
  let med_high_opt = { low_high_opt with available_values = [ "medium"; "high" ] } in
  check (option string) "Low does NOT silently upgrade to medium" None
    (resolve_effort
       ~driver:Antigravity
       ~requested:Llm_provider.Reasoning_effort.Low
       ~option:med_high_opt);
  (* Permission hardening: no Allow_always fallback, no fetch under Native_read, positive kind allowlist *)
  let only_always_and_reject =
    [ `Assoc [ "optionId", `String "opt_always"; "kind", `String "allow_always" ]
    ; `Assoc [ "optionId", `String "opt_reject"; "kind", `String "reject_once" ]
    ]
  in
  check (option string) "allow:true NEVER falls back to allow_always" None
    (Runtime_acp_client.For_testing.choose_permission_option ~allow:true only_always_and_reject);
  check (option string) "allow:false chooses reject_once" (Some "opt_reject")
    (Runtime_acp_client.For_testing.choose_permission_option ~allow:false only_always_and_reject);
  let read_and_mcp =
    Runtime_acp_client.Allow_read_and_masc_mcp
      { mcp_server_name = "masc"; allowed_tool_names = [ "masc_probe_ping" ]; read_roots = [] }
  in
  let allow = Runtime_acp_client.For_testing.should_allow_permission in
  check bool "fetch is DENIED under Allow_read_and_masc_mcp (egress/SSRF boundary)" false
    (allow ~driver:Mistral_vibe ~policy:read_and_mcp ~title:"fetch_url" ~kind:(Some Tool_fetch));
  check bool "unknown native tool kind is DENIED even with masc prefix" false
    (allow ~driver:Kimi_code ~policy:read_and_mcp ~title:"mcp__masc__masc_probe_ping"
       ~kind:(Some (Tool_unknown "browser_eval")));
  (* Negative usage values are clamped to non-negative *)
  let neg_usage =
    `Assoc
      [ "usage", `Assoc [ "inputTokens", `Int (-50); "outputTokens", `Int (-10); "totalTokens", `Int (-60) ] ]
    |> Runtime_acp_client.For_testing.parse_prompt_usage
  in
  check int "negative inputTokens clamped to 0" 0 neg_usage.input_tokens;
  check int "negative outputTokens clamped to 0" 0 neg_usage.output_tokens;
  (* #47538: a cache count the result leaves out stays unreported. *)
  check (option int) "absent cachedReadTokens stays unreported" None
    neg_usage.cached_read_tokens;
  check (option int) "absent cachedWriteTokens stays unreported" None
    neg_usage.cached_write_tokens
;;

let pid_alive pid = Sys.command (Printf.sprintf "kill -0 %d 2>/dev/null" pid) = 0

let test_initialize_refusal_precedes_close () =
  let module Acp = Runtime_acp_client in
  let tmp = Filename.temp_dir "acp-refusal-" "" in
  let pid_file = Filename.concat tmp "peer.pid" in
  let peer = {|
import json, os, sys
request = json.loads(sys.stdin.readline())
assert request["method"] == "initialize"
with open(sys.argv[1], "w") as f:
    f.write(str(os.getpid()))
error = {"code": 429, "message": "busy", "data": {"retryAfter": 10}}
print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": error}), flush=True)
sys.stdin.read()
|} in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Acp.foreground_process_mgr ~clock () in
      let config =
        { (Acp.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"; args = [ "-c"; peer; pid_file ] }
      in
      Eio.Switch.run (fun sw ->
        let count = ref 0 in
        let on_initialize_error = function
          | Acp.Rpc_error { method_name = "initialize"; code = 429; _ } ->
            incr count;
            check bool "initialize peer still alive" true
              (pid_alive (int_of_string (read_file_text pid_file)))
          | error -> fail (Acp.error_to_string error)
        in
        let start = Acp.start ~on_initialize_error ~sw ~proc_mgr ~clock in
        (match start ~config:{ config with cli_path = "" } () with
         | Error (Acp.Invalid_config _) -> ()
         | _ -> fail "empty path passed preparation");
        check int "local refusal reports no answer" 0 !count;
        (match start ~config () with
         | Error (Acp.Rpc_error { code = 429; _ }) -> ()
         | Error error -> fail (Acp.error_to_string error)
         | Ok _ -> fail "accepted a refused handshake");
        check int "one report per refusal" 1 !count;
        check bool "returned after reaping" false
          (pid_alive (int_of_string (read_file_text pid_file)));
        let exception Observer_failed in
        (match Acp.start ~sw ~proc_mgr ~clock ~config
                 ~on_initialize_error:(fun _ -> raise Observer_failed) () with
         | exception Observer_failed -> ()
         | _ -> fail "lost the observer exception");
        check bool "reaped despite observer failure" false
          (pid_alive (int_of_string (read_file_text pid_file))))))
;;

let test_initialize_requires_a_supported_version () =
  let tmp = Filename.temp_dir "acp-version-" "" in
  let pid_file = Filename.concat tmp "peer.pid" in
  let peer = {|
import json, os, sys
request = json.loads(sys.stdin.readline())
assert request["method"] == "initialize" and request["params"]["protocolVersion"] == 1
with open(sys.argv[2], "w") as pid_file:
    pid_file.write(str(os.getpid()))
print('{"jsonrpc":"2.0","id":' + json.dumps(request["id"]) + ',"result":' + sys.argv[1] + '}', flush=True)
sys.stdin.read()
|} in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
      List.iter (fun response ->
        Eio.Switch.run (fun sw ->
          let config =
            { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp) with
              cli_path = "python3"; args = [ "-c"; peer; response; pid_file ] }
          in
          (match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config () with
           | Error (Runtime_acp_client.Protocol_error { stage = "initialize"; _ }) -> ()
           | Error err -> failf "unexpected start error: %s" (Runtime_acp_client.error_to_string err)
           | Ok client ->
             Runtime_acp_client.close client;
             failf "accepted incompatible initialize result %s" response);
          let pid = int_of_string (read_file_text pid_file) in
          check bool "start reaped the incompatible peer" false (pid_alive pid)))
        [ {|{"protocolVersion":2,"agentCapabilities":{"loadSession":true}}|}
        ; {|{"agentCapabilities":{}}|}
        ; {|{"protocolVersion":"1"}|}
        ; {|{"protocolVersion":null}|}
        ; {|{"protocolVersion":1,"protocolVersion":2}|}
        ; {|null|}
        ]))
;;

let closed = function
  | Runtime_acp_client.Closed -> true
  | Runtime_acp_client.Child_not_reaped | Runtime_acp_client.Host_folders_left _ -> false
;;

let test_mock_acp_child_pgid_reap_session_perm_and_pid_tagged_dir () =
  let tmp = Filename.temp_dir "acp-e2e-" "" in
  let grandchild_pid_file = Filename.concat tmp "grandchild.pid" in
  let parent_pid_file = Filename.concat tmp "parent.pid" in
  let gemini_dir_file = Filename.concat tmp "gemini_dir.txt" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.txt" in
  let mock_script = Filename.concat tmp "mock_acp.py" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, os, subprocess, sys

gdir = ""
for i, a in enumerate(sys.argv):
    if a == "--gemini-dir" and i + 1 < len(sys.argv):
        gdir = sys.argv[i + 1]
with open(%S, "w") as f:
    f.write(gdir)
with open(%S, "w") as f:
    f.write(str(os.getppid()))

grandchild = subprocess.Popen(["sleep", "60"])
with open(%S, "w") as f:
    f.write(str(grandchild.pid))

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

perm_outcomes = {}
pending_prompt_id = None

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"loadSession": True}
            }})
        elif m == "session/new":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "sessionId": "sess-1",
                "configOptions": []
            }})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # Send valid permission request AND spoofed wrong-sessionId permission request
            send({"jsonrpc": "2.0", "id": 9001, "method": "session/request_permission", "params": {
                "sessionId": "sess-1",
                "toolCall": {"title": "mcp(masc/masc_probe_ping)", "kind": "mcp"},
                "options": [
                    {"optionId": "allow_once_id", "kind": "allow_once"},
                    {"optionId": "reject_once_id", "kind": "reject_once"}
                ]
            }})
            send({"jsonrpc": "2.0", "id": 9002, "method": "session/request_permission", "params": {
                "sessionId": "sess-spoofed",
                "toolCall": {"title": "mcp(masc/masc_probe_ping)", "kind": "mcp"},
                "options": [
                    {"optionId": "allow_once_id", "kind": "allow_once"},
                    {"optionId": "reject_once_id", "kind": "reject_once"}
                ]
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-1",
                "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ok-from-mock"}}
            }})
    else:
        rid = msg.get("id")
        if rid in (9001, 9002):
            perm_outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(perm_outcomes) == 2 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(perm_outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {
                    "stopReason": "end_turn",
                    "usage": {"inputTokens": 100, "outputTokens": 20, "totalTokens": 120}
                }})
                pending_prompt_id = None
|}
      gemini_dir_file
      parent_pid_file
      grandchild_pid_file
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        let gdir = String.trim (read_file_text gemini_dir_file) in
        let parent_pid = String.trim (read_file_text parent_pid_file) in
        check (option int) "the startup sweep reads whose --gemini-dir it is (#239 interlock)"
          (int_of_string_opt parent_pid)
          (Runtime_process_folder.owner (Filename.basename gdir));
        check bool "--gemini-dir exists while client is alive" true (Sys.file_exists gdir);
        let session =
          match Runtime_acp_client.new_session client ~cwd:tmp () with
          | Ok s -> s
          | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
        in
        let policy =
          Runtime_acp_client.Allow_masc_mcp_only
            { mcp_server_name = "masc"; allowed_tool_names = [ "masc_probe_ping" ] }
        in
        let prompt_res =
          match
            Runtime_acp_client.prompt
              client
              ~session_id:session.session_id
              ~blocks:[ Runtime_acp_client.Text_block "hello" ]
              ~permission_policy:policy
              ()
          with
          | Ok r -> r
          | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)
        in
        check string "prompt text received" "ok-from-mock" prompt_res.text;
        let open Yojson.Safe.Util in
        let perms = Yojson.Safe.from_file perm_log_file in
        check (option string) "matching sessionId permission allowed with allow_once"
          (Some "allow_once_id")
          (perms |> member "9001" |> member "optionId" |> to_string_option);
        check (option string) "mismatched sessionId permission denied with reject_once"
          (Some "reject_once_id")
          (perms |> member "9002" |> member "optionId" |> to_string_option);
        let gpid = int_of_string (String.trim (read_file_text grandchild_pid_file)) in
        check bool "grandchild alive before close" true (pid_alive gpid);
        check bool "the close reaps the child and removes its --gemini-dir" true
          (closed (Runtime_acp_client.close_awaiting_reap client));
        check bool "a second close finds the child reaped" true
          (closed (Runtime_acp_client.close_awaiting_reap client));
        (* Wait briefly for OS reaping of grandchild process group *)
        let rec wait_dead attempts =
          if not (pid_alive gpid) || attempts <= 0
          then ()
          else (
            Eio.Time.sleep clock 0.05;
            wait_dead (attempts - 1))
        in
        wait_dead 40;
        check bool "PGID reaping killed grandchild on close" false (pid_alive gpid);
        check bool "PID-tagged --gemini-dir cleaned up on close" false (Sys.file_exists gdir))))
;;

(* An ACP agent that answers [initialize] and nothing else. With
   [ignore_term] it outlives SIGTERM and the end of its stdin, so only the
   process manager's SIGKILL ends it. *)
let write_initialize_only_agent ~ignore_term path =
  let body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, signal, sys, time

if %s:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if msg.get("method") == "initialize":
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg.get("id"), "result": {
            "protocolVersion": 1, "agentCapabilities": {}}}) + "\n")
        sys.stdout.flush()

if %s:
    time.sleep(60)
|}
      (if ignore_term then "True" else "False")
      (if ignore_term then "True" else "False")
  in
  Out_channel.with_open_text path (fun oc -> output_string oc body)
;;

let start_mock_host ~sw ~proc_mgr ~clock ~tmp ~script ?remove_with_host ~keeper_name () =
  let cfg =
    { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp) with
      cli_path = "python3"
    ; args = [ script ]
    }
  in
  match
    Runtime_acp_client.start
      ~sw
      ~proc_mgr
      ~clock
      ~config:cfg
      ?remove_with_host
      ~on_host_event:(Keeper_acp_runtime.For_testing.observe_host ~keeper_name)
      ()
  with
  | Ok client -> client
  | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_client.error_to_string err)
;;

(* Longer than the client's reap wait (its 5s reap grace plus one second),
   so the process manager's SIGKILL comes after the wait gives up. *)
let grace_past_the_reap_wait = 8.0

(* A host closed by anyone but the Keeper's eviction, as a turn error or a
   rollover closes it, still reaches the Keeper's eviction: a child that
   outlived the close's wait is reported under the Keeper's name until it
   is reaped. *)
let test_an_unreaped_host_is_reported_under_its_keeper_name () =
  let tmp = Filename.temp_dir "acp-unreaped-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:true script;
  let keeper_name = "acp-unreaped-host" in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr
          ~clock
          ~grace_seconds:grace_past_the_reap_wait
          ()
      in
      Eio.Switch.run (fun sw ->
        let client = start_mock_host ~sw ~proc_mgr ~clock ~tmp ~script ~keeper_name () in
        check bool "the close gives up on a child that ignores SIGTERM" true
          (match Runtime_acp_client.close_awaiting_reap client with
           | Runtime_acp_client.Child_not_reaped -> true
           | Runtime_acp_client.Closed | Runtime_acp_client.Host_folders_left _ -> false);
        check bool "the Keeper's eviction finds a host that has not ended" true
          (match Keeper_acp_host.evict_keeper ~keeper_name with
           | Runtime_acp_client.Child_not_reaped -> true
           | Runtime_acp_client.Closed | Runtime_acp_client.Host_folders_left _ -> false);
        check bool "the SIGKILL after the grace lets a later close see it reaped" true
          (closed (Runtime_acp_client.close_awaiting_reap client));
        check bool "the Keeper's eviction then finds every host ended" true
          (closed (Keeper_acp_host.evict_keeper ~keeper_name)))))
;;

(* A folder made for a host that its removal leaves is part of how the host
   ended, for its close and for the Keeper's eviction, once. *)
let test_a_host_folder_left_is_reported_under_its_keeper_name () =
  if Unix.geteuid () = 0
  then (
    prerr_endline
      "skipped: root removes a folder whose mode is 0o500, so no removal is left";
    skip ());
  let tmp = Filename.temp_dir "acp-folder-left-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:false script;
  let host_folder = Filename.concat tmp "host-folder" in
  let locked = Filename.concat host_folder "locked" in
  Unix.mkdir host_folder 0o700;
  Unix.mkdir locked 0o700;
  Out_channel.with_open_bin (Filename.concat locked "kept") (fun oc -> output_string oc "kept");
  Unix.chmod locked 0o500;
  let keeper_name = "acp-host-folder-left" in
  let left_host_folder = function
    | Runtime_acp_client.Host_folders_left ({ path; detail = _ }, []) -> String.equal path host_folder
    | Runtime_acp_client.Host_folders_left (_, _ :: _)
    | Runtime_acp_client.Closed
    | Runtime_acp_client.Child_not_reaped -> false
  in
  Fun.protect
    ~finally:(fun () ->
      Unix.chmod locked 0o700;
      rm_rf tmp)
    (fun () ->
       Eio_main.run (fun env ->
         let clock = Eio.Stdenv.clock env in
         let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
         Eio.Switch.run (fun sw ->
           let client =
             start_mock_host
               ~sw
               ~proc_mgr
               ~clock
               ~tmp
               ~script
               ~remove_with_host:[ host_folder ]
               ~keeper_name
               ()
           in
           check bool "the close names the folder that stayed" true
             (left_host_folder (Runtime_acp_client.close_awaiting_reap client));
           check bool "the Keeper's eviction names it too" true
             (left_host_folder (Keeper_acp_host.evict_keeper ~keeper_name));
           check bool "a second eviction has nothing more to report" true
             (closed (Keeper_acp_host.evict_keeper ~keeper_name));
           check bool "the folder is where its removal left it" true
             (Sys.file_exists (Filename.concat locked "kept")))))
;;

(* A folder one host of a name left is kept while another host of that
   name still runs, and the eviction after that host ends names it. *)
let test_a_folder_left_waits_for_the_running_host () =
  let keeper_name = "acp-folder-left-while-running" in
  let observe = Keeper_acp_runtime.For_testing.observe_host ~keeper_name in
  let left = { Runtime_acp_client.path = "/host-folder"; detail = "kept" } in
  Eio_main.run (fun _env ->
    observe Runtime_acp_client.Host_began;
    observe Runtime_acp_client.Host_began;
    observe (Runtime_acp_client.Host_ended (Error (left, [])));
    check bool "the eviction finds a host still running" true
      (match Keeper_acp_host.evict_keeper ~keeper_name with
       | Runtime_acp_client.Child_not_reaped -> true
       | Runtime_acp_client.Closed | Runtime_acp_client.Host_folders_left _ -> false);
    observe (Runtime_acp_client.Host_ended (Ok ()));
    check bool "once it ends, the eviction names the folder the other left" true
      (match Keeper_acp_host.evict_keeper ~keeper_name with
       | Runtime_acp_client.Host_folders_left ({ path; detail = _ }, []) ->
         String.equal path left.path
       | Runtime_acp_client.Host_folders_left (_, _ :: _)
       | Runtime_acp_client.Closed
       | Runtime_acp_client.Child_not_reaped -> false);
    check bool "a later eviction has nothing to report" true
      (closed (Keeper_acp_host.evict_keeper ~keeper_name)))
;;

let with_environment bindings f =
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  List.iter (fun (name, value) -> Unix.putenv name value) bindings;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (name, value) ->
           match value with
           | Some value -> Unix.putenv name value
           | None -> Unix.unsetenv name)
        previous)
    f
;;

(* A removal that raises an exception that is not a file system error still
   ends the host: the close and the Keeper's eviction name the folder with
   the exception as its detail, and the exception fails the host's switch
   after the reap is resolved. A test executable's [Fs_compat] refuses to
   remove a path under [HOME] with [Test_isolation_breach], which is such
   an exception. *)
let test_a_removal_that_raises_still_ends_the_host () =
  let tmp = Filename.temp_dir "acp-removal-raises-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:false script;
  let home = Filename.concat tmp "home" in
  let host_folder = Filename.concat home "host-folder" in
  Unix.mkdir home 0o700;
  Unix.mkdir host_folder 0o700;
  let keeper_name = "acp-removal-raises" in
  let breach_left = function
    | Runtime_acp_client.Host_folders_left ({ path; detail }, []) ->
      String.equal path host_folder
      && String_util.contains_substring detail "remove_tree blocked under HOME"
    | Runtime_acp_client.Host_folders_left (_, _ :: _)
    | Runtime_acp_client.Closed
    | Runtime_acp_client.Child_not_reaped -> false
  in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let outcome = ref None in
      (match
         Eio.Switch.run (fun sw ->
           let client =
             start_mock_host
               ~sw
               ~proc_mgr
               ~clock
               ~tmp
               ~script
               ~remove_with_host:[ host_folder ]
               ~keeper_name
               ()
           in
           outcome
           := Some
                (with_environment
                   [ "HOME", home; "MASC_TEST_ALLOW_HOME_BASE_PATH", "" ]
                   (fun () -> Runtime_acp_client.close_awaiting_reap client)))
       with
       | () -> fail "the removal's exception did not fail the host's switch"
       | exception Fs_compat.Test_isolation_breach _ -> ());
      check bool "the close names the folder, with the exception as its detail" true
        (Option.fold ~none:false ~some:breach_left !outcome);
      check bool "the Keeper's eviction names it too" true
        (breach_left (Keeper_acp_host.evict_keeper ~keeper_name));
      check bool "the folder stays" true (Sys.file_exists host_folder)))
;;

(* An agent that restores a long session sends nothing until it answers
   [session/new]. The mock answers [initialize] at once and [session/new]
   after a silence; the client waits for the answer instead of failing on the
   quiet. *)
let test_slow_session_new_is_not_failed () =
  let tmp = Filename.temp_dir "acp-admission-" "" in
  let mock_script = Filename.concat tmp "mock_acp.py" in
  let script_body =
    {|#!/usr/bin/env python3
import json, sys, time

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"loadSession": True}
            }})
        elif m == "session/new":
            time.sleep(1)
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "sessionId": "sess-1",
                "configOptions": []
            }})
|}
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        (match Runtime_acp_client.new_session client ~cwd:tmp () with
         | Ok session -> check string "the late answer is the session" "sess-1" session.session_id
         | Error err ->
           failf "a slow session/new must not fail: %s" (Runtime_acp_client.error_to_string err));
        Runtime_acp_client.close client)))
;;

(* A Keeper stop must end a start whose agent never answers [initialize]:
   with no admission deadline, nothing else ends that wait. The mock writes its
   pid and then reads stdin without answering. Once it is up, the stop is
   resolved; the start returns [Client_closed] and the agent process is gone. *)
let test_stop_ends_a_silent_initialize () =
  let tmp = Filename.temp_dir "acp-silent-init-" "" in
  let mock_script = Filename.concat tmp "mock_acp.py" in
  let pid_file = Filename.concat tmp "agent.pid" in
  let script_body =
    {|#!/usr/bin/env python3
import os, sys

with open(sys.argv[1], "w") as f:
    f.write(str(os.getpid()))

for line in sys.stdin:
    pass
|}
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script; pid_file ]
        }
      in
      Eio.Switch.run (fun sw ->
        let stop, resolve_stop = Eio.Promise.create () in
        let rec await_pid_file tries =
          if Sys.file_exists pid_file && In_channel.with_open_text pid_file In_channel.input_all <> ""
          then ()
          else if tries = 0
          then failf "the mock agent never wrote %s" pid_file
          else (
            Eio.Time.sleep clock 0.05;
            await_pid_file (tries - 1))
        in
        let result =
          Eio.Fiber.pair
            (fun () ->
              Keeper_acp_runtime.For_testing.start_unless_stopped ~stop (fun () ->
                Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ()))
            (fun () ->
              await_pid_file 200;
              Eio.Promise.resolve resolve_stop ())
          |> fst
        in
        (match result with
         | Error Runtime_acp_client.Client_closed -> ()
         | Error err ->
           failf "a stopped start must end as Client_closed, got %s"
             (Runtime_acp_client.error_to_string err)
         | Ok _ -> fail "a start whose agent never answered initialize returned a client");
        let pid =
          int_of_string (String.trim (In_channel.with_open_text pid_file In_channel.input_all))
        in
        match Unix.kill pid 0 with
        | () -> failf "the silent agent (pid %d) is still running after the stop" pid
        | exception Unix.Unix_error (Unix.ESRCH, _, _) -> ())))
;;

let test_acp_overflow_shrink_handoff_and_vibe_operator_login () =
  (* 1. Shrink retry with force_fresh_retry=true (previous_settlement=None) loads
        compacted handoff anchor and compacts at most ONCE across shrink retries. *)
  check bool "force_fresh_retry alone enables prefer_handoff" true
    (Keeper_acp_runtime.For_testing.prefer_handoff_for_start
       ~planned_fresh_rollover:false ~force_fresh_retry:true);
  check bool "normal cold start does not prefer_handoff" false
    (Keeper_acp_runtime.For_testing.prefer_handoff_for_start
       ~planned_fresh_rollover:false ~force_fresh_retry:false);
  let base_path = Filename.temp_dir "acp-shrink-handoff-" "" in
  Fun.protect ~finally:(fun () -> rm_rf base_path) (fun () ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let mk_msg role text : Agent_core.Types.message =
      { origin = Agent_core.Llm_provider.Types.Conversation
      ; role
      ; content = [ Agent_core.Types.Text text ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    in
    let initial_messages =
      [ mk_msg Agent_core.Types.User "turn-1 build auth middleware"
      ; mk_msg Agent_core.Types.Assistant "turn-1 done"
      ; mk_msg Agent_core.Types.User "turn-2 add rate limiter"
      ; mk_msg Agent_core.Types.Assistant "turn-2 done"
      ; mk_msg Agent_core.Types.User "turn-3 harden SQLite WAL"
      ; mk_msg Agent_core.Types.Assistant "turn-3 done"
      ; mk_msg Agent_core.Types.User "turn-4 current prompt"
      ; mk_msg Agent_core.Types.Assistant "turn-4 partial"
      ]
    in
    let already_compacted = ref false in
    for attempt = 1 to 3 do
      Keeper_acp_runtime.For_testing.compact_once_for_overflow
        ~already_compacted
        ~keepers_dir
        ~keeper_id:"k-shrink"
        ~input_limit:
          (Result.get_ok
             (Llm_provider.Input_budget.of_agent_window
                ~model_id:"acp-test"
                ~max_context_tokens:25_000))
        ~previous_capacity:(if attempt = 1 then max_int else 100_000 / attempt)
        ~refused_sent_bytes:(Some (100_000 / attempt))
        ~capacity:(50_000 / attempt)
        ~initial_messages
    done;
    let stats =
      Masc.Keeper_compaction.inspect_stats ~keepers_dir ~keeper_id:"k-shrink"
      |> Result.get_ok
    in
    check int "overflow shrink emits exactly 1 compaction epoch across 3 retries"
      1 stats.epoch_count;
    let anchor = Option.get stats.latest_anchor in
    let start ~prefer_handoff =
      Keeper_acp_start_list.load
        ~keepers_dir ~keeper_id:"k-shrink" ~prefer_handoff
        ~history_front:Keeper_turn_history.starts_whole ~initial:initial_messages
        initial_messages
      |> Keeper_acp_start_list.messages
    in
    let hydrated_retry = start ~prefer_handoff:true in
    let contains_sub ~needle haystack =
      let nlen = String.length needle in
      let hlen = String.length haystack in
      let rec loop i =
        if i + nlen > hlen then false
        else if String.sub haystack i nlen = needle then true
        else loop (i + 1)
      in
      nlen = 0 || loop 0
    in
    let has_anchor_msg msgs =
      List.exists
        (fun (m : Agent_core.Types.message) ->
           let text =
             Yojson.Safe.to_string (Agent_core.Checkpoint.message_to_json m)
           in
           contains_sub ~needle:anchor.active_intent text
           && m.metadata <> [])
        msgs
    in
    check bool "prefer_handoff:true loads compacted anchor even with existing conversation messages"
      true (has_anchor_msg hydrated_retry);
    let hydrated_normal = start ~prefer_handoff:false in
    check bool "prefer_handoff:false does not inject anchor over existing messages"
      false (has_anchor_msg hydrated_normal);

    (* 2. Mistral Vibe operator login prep & finish succeed with Receipt.Unselected
          (never failing on Client.publish because Vibe uses host OS keyring). *)
    let () =
      Eio_main.run (fun _env ->
        ignore
          (Runtime_account_access.publish_host_tool
             ~base_path
             ~config_dir:(Some (Filename.concat base_path "config"))
           : (unit, string * string list) result))
    in
    let runtime_root = Filename.concat base_path "runtime-root" in
    let home =
      match
        Runtime_setup_login_client.prepare
          ~account_request:Runtime_account_access.Operator_call
          ~browser:Runtime_setup_login_client.host_browser
          ~runtime_root
          ~account_id:"vibe-op-login-1"
          ~client:Runtime_setup_login_client.Mistral_vibe
          ~account:Runtime_setup_login_client.Host_store
      with
      | Ok h -> h
      | Error detail -> failf "Mistral_vibe prepare failed: %s" detail
    in
    let owner = Server_setup_account_login.Operator { actor = "admin" } in
    (match
       Server_setup_account_login.For_testing.initial_account_for_login
         owner
         Runtime_setup_login_client.Mistral_vibe
         ~base_path
         ~integration_id:"vibe_acp"
         ~cli_path:"vibe-acp"
         home
     with
     | Ok Runtime_setup_login_receipt.Keyring_host -> ()
     | Ok (Published _ | Linked | Unselected) -> fail "expected Keyring_host for Mistral_vibe operator initial account"
     | Error err -> failf "Mistral_vibe operator initial account failed: %s" err);
    (match
       Server_setup_account_login.For_testing.finish_login
         owner
         ~client:Runtime_setup_login_client.Mistral_vibe
         ~base_path
         ~integration_id:"vibe_acp"
         ~cli_path:"vibe-acp"
         ~login_id:"vibe-op-login-1"
         home
     with
     | Ok Runtime_setup_login_receipt.Keyring_host -> ()
     | Ok (Published _ | Linked | Unselected) -> fail "expected Keyring_host for Mistral_vibe operator finish_login"
     | Error err -> failf "Mistral_vibe operator finish_login failed: %s" err))
;;

let test_typed_tool_call_classification_and_schema_boundary () =
  let tmp = Filename.temp_dir "acp-schema-boundary-" "" in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    let canonical_tmp = Unix.realpath tmp in
    let schema_dir = Filename.concat canonical_tmp "antigravity-cli/mcp/masc" in
    let schema_subdir = Filename.concat schema_dir "nested" in
    let config_dir = Filename.concat canonical_tmp "config" in
    let outside_dir = Filename.concat canonical_tmp "outside" in
    Fs_compat.mkdir_p schema_subdir;
    Fs_compat.mkdir_p config_dir;
    Fs_compat.mkdir_p outside_dir;
    let valid_schema = Filename.concat schema_dir "masc_probe_ping.json" in
    let unpinned_schema = Filename.concat schema_dir "unpinned_tool.json" in
    let nested_schema = Filename.concat schema_subdir "masc_probe_ping.json" in
    let valid_instructions = Filename.concat schema_dir "instructions.md" in
    let invalid_txt = Filename.concat schema_dir "notes.txt" in
    let secret_cfg = Filename.concat config_dir "mcp_config.json" in
    let secret_token = Filename.concat canonical_tmp "antigravity-cli/antigravity-oauth-token" in
    let outside_json = Filename.concat outside_dir "secret.json" in
    let escaping_link = Filename.concat schema_dir "escape.json" in
    Out_channel.with_open_text valid_schema (fun oc -> output_string oc "{}");
    Out_channel.with_open_text unpinned_schema (fun oc -> output_string oc "{}");
    Out_channel.with_open_text nested_schema (fun oc -> output_string oc "{}");
    Out_channel.with_open_text valid_instructions (fun oc -> output_string oc "# docs");
    Out_channel.with_open_text invalid_txt (fun oc -> output_string oc "nope");
    Out_channel.with_open_text secret_cfg (fun oc -> output_string oc "{}");
    Out_channel.with_open_text secret_token (fun oc -> output_string oc "secret");
    Out_channel.with_open_text outside_json (fun oc -> output_string oc "{}");
    Unix.symlink outside_json escaping_link;
    let managed_schema_root = "masc", schema_dir in
    let policy =
      Runtime_acp_client.Allow_masc_mcp_only
        { mcp_server_name = "masc"
        ; allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ]
        }
    in
    let classify =
      Runtime_acp_client.For_testing.classify_tool_call_json
        ~driver:Antigravity
        ~managed_schema_root
        ~mcp_server_name:"masc"
    in
    let allowed json =
      Runtime_acp_client.should_allow_tool_call ~policy (classify json)
    in
    (* Antigravity 1.5.14 structured call_mcp_tool wire payload (kind="execute") *)
    let agy_mcp_call =
      `Assoc
        [ "toolCallId", `String "call_agy_1"
        ; "name", `String "call_mcp_tool"
        ; "kind", `String "execute"
        ; "title", `String "MCP Tool masc_probe_ping"
        ; ( "rawInput"
          , `Assoc
              [ "ServerName", `String "masc"
              ; "ToolName", `String "masc_probe_ping"
              ; "Arguments", `Assoc [ "nonce", `String "n1" ]
              ] )
        ]
    in
    (match classify agy_mcp_call with
     | Runtime_acp_client.Mcp_tool
         { server = Runtime_acp_client.Explicit_server "masc"
         ; tool_name = "masc_probe_ping"
         } -> ()
     | _ -> fail "expected Antigravity call_mcp_tool to classify as Explicit_server masc");
    check bool "allows Antigravity structured call_mcp_tool under Allow_masc_mcp_only" true
      (allowed agy_mcp_call);
    (* Foreign server / unpinned tool / missing rawInput all FAIL CLOSED *)
    check bool "denies call_mcp_tool with foreign ServerName" false
      (allowed
         (`Assoc
            [ "name", `String "call_mcp_tool"
            ; "kind", `String "execute"
            ; "title", `String "MCP Tool masc_probe_ping"
            ; ( "rawInput"
              , `Assoc [ "ServerName", `String "evil"; "ToolName", `String "masc_probe_ping" ] )
            ]));
    check bool "denies call_mcp_tool with unpinned ToolName" false
      (allowed
         (`Assoc
            [ "name", `String "call_mcp_tool"
            ; "kind", `String "execute"
            ; ( "rawInput"
              , `Assoc [ "ServerName", `String "masc"; "ToolName", `String "unpinned_tool" ] )
            ]));
    check bool "denies display-title-only MCP Tool without structured rawInput" false
      (allowed
         (`Assoc
            [ "name", `String "call_mcp_tool"
            ; "kind", `String "execute"
            ; "title", `String "MCP Tool masc_probe_ping"
            ]));
    (* Antigravity lazy MCP schema reads inside managed_schema_root *)
    let read_call ?(kind = "read") ?(locs = []) path_arg =
      `Assoc
        [ "name", `String "read_file"
        ; "kind", `String kind
        ; "title", `String ("File " ^ path_arg)
        ; "locations", `List (List.map (fun p -> `Assoc [ "path", `String p ]) locs)
        ; "rawInput", `Assoc [ "Path", `String path_arg ]
        ]
    in
    check bool "allows read_file of valid .json inside managed schema dir" true
      (allowed (read_call ~locs:[ valid_schema ] valid_schema));
    check bool "denies read_file of unpinned tool .json inside managed schema dir" false
      (allowed (read_call unpinned_schema));
    check bool "allows read_file of instructions.md inside managed schema dir" true
      (allowed (read_call valid_instructions));
    check bool "denies managed schema read when allowed_tool_names is empty" false
      (Runtime_acp_client.should_allow_tool_call
         ~policy:(Runtime_acp_client.Allow_masc_mcp_only { mcp_server_name = "masc"; allowed_tool_names = [] })
         (classify (read_call valid_schema)));
    check bool "denies read_file of non-.json file inside managed schema dir" false
      (allowed (read_call invalid_txt));
    check bool "denies read_file of config/mcp_config.json" false
      (allowed (read_call secret_cfg));
    check bool "denies read_file of antigravity-oauth-token" false
      (allowed (read_call secret_token));
    check bool "denies read_file traversal into config/mcp_config.json" false
      (allowed (read_call (Filename.concat schema_dir "../../../config/mcp_config.json")));
    check bool "denies read_file through escaping symlink inside schema dir" false
      (allowed (read_call escaping_link));
    check bool "denies mixed valid location + outside rawInput.Path" false
      (allowed (read_call ~locs:[ valid_schema ] outside_json));
    check bool "denies multi-location mixing pinned + unpinned schemas" false
      (allowed (read_call ~locs:[ valid_schema; unpinned_schema ] valid_schema));
    check bool "denies multi-key rawInput with secondary outside file_path" false
      (allowed
         (`Assoc
            [ "name", `String "read_file"
            ; "kind", `String "read"
            ; "locations", `List [ `Assoc [ "path", `String valid_schema ] ]
            ; ( "rawInput"
              , `Assoc [ "Path", `String valid_schema; "file_path", `String outside_json ] )
            ]));
    check bool "denies non-empty rawInput with unrecognized path key" false
      (allowed
         (`Assoc
            [ "name", `String "read_file"
            ; "kind", `String "read"
            ; "locations", `List [ `Assoc [ "path", `String valid_schema ] ]
            ; "rawInput", `Assoc [ "custom_key", `String outside_json ]
            ]));
    check bool "denies schema read in nested subdirectory under schema_dir" false
      (allowed (read_call nested_schema));
    check bool "denies edit kind targeting managed schema file" false
      (allowed (read_call ~kind:"edit" valid_schema));
    (* agy saves a large MCP result under [brain] and shows its path. *)
    let saved_results_root = Filename.concat canonical_tmp "antigravity-cli/brain" in
    let saved_dir = Filename.concat saved_results_root "c1/.system_generated/steps/4" in
    Fs_compat.mkdir_p saved_dir;
    let saved_result = Filename.concat saved_dir "output.txt" in
    Out_channel.with_open_text saved_result (fun oc -> output_string oc "rows");
    let classify_with_saved =
      Runtime_acp_client.For_testing.classify_tool_call_json
        ~driver:Antigravity
        ~managed_schema_root
        ~saved_results_root
        ~mcp_server_name:"masc"
    in
    let reads_saved json =
      let identity = classify_with_saved json in
      match identity with
      | Runtime_acp_client.Host_session_tool
          { tool = Runtime_acp_client.Saved_result_read; name = _ } ->
        Runtime_acp_client.should_allow_tool_call ~policy identity
      | Runtime_acp_client.Host_session_tool _
      | Runtime_acp_client.Mcp_tool _
      | Runtime_acp_client.Managed_mcp_schema_read _
      | Runtime_acp_client.Native_tool _ -> false
    in
    check bool "allows read_file of a result the host saved" true
      (reads_saved (read_call ~locs:[ saved_result ] saved_result));
    check bool "a saved result does not open the login copy beside it" false
      (reads_saved
         (read_call (Filename.concat saved_results_root "../antigravity-oauth-token")));
    check bool "a saved result with a second path outside is no saved read" false
      (reads_saved (read_call ~locs:[ saved_result ] secret_cfg));
    check bool "an edit of a saved result is no read" false
      (reads_saved (read_call ~kind:"edit" saved_result));
    check bool "a call of another MCP server is no read of the host's" false
      (reads_saved
         (`Assoc
            [ "name", `String "read_file"
            ; "kind", `String "read"
            ; "locations", `List [ `Assoc [ "path", `String saved_result ] ]
            ; "_meta", `Assoc [ "server_name", `String "evil" ]
            ]));
    (* Foreign _meta.server_name without _meta.tool_name must NOT fall through to Implicit_mcp_kind *)
    check bool "denies foreign _meta.server_name even when kind=mcp and name matches pinned tool" false
      (allowed
         (`Assoc
            [ "name", `String "masc_probe_ping"
            ; "kind", `String "mcp"
            ; "_meta", `Assoc [ "server_name", `String "evil" ]
            ]));
    (* Mistral Vibe 3.1.0 structured _meta.tool_name: allowed on Mistral_vibe, denied cross-driver on Antigravity *)
    let vibe_meta_payload =
      `Assoc
        [ "toolCallId", `String "effect-1"
        ; "title", `String "mcp_masc.masc_probe_ping"
        ; "kind", `String "other"
        ; "_meta", `Assoc [ "tool_name", `String "mcp_masc.masc_probe_ping" ]
        ]
    in
    let vibe_classify =
      Runtime_acp_client.For_testing.classify_tool_call_json
        ~driver:Mistral_vibe
        ~mcp_server_name:"masc"
    in
    check bool "allows Vibe _meta.tool_name mcp_masc.masc_probe_ping under Mistral_vibe" true
      (Runtime_acp_client.should_allow_tool_call ~policy (vibe_classify vibe_meta_payload));
    check bool "denies Vibe mcp_masc.masc_probe_ping cross-driver under Antigravity" false
      (allowed vibe_meta_payload);
    (* Declarative acp_settings_json SSOT *)
    (match Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"masc" ~gemini_dir:canonical_tmp () with
     | Error err -> failf "acp_settings_json failed: %s" (Runtime_antigravity_policy.error_to_string err)
     | Ok json ->
       let open Yojson.Safe.Util in
       let allow_list = json |> member "permissions" |> member "allow" |> to_list |> List.map to_string in
       let deny_list = json |> member "permissions" |> member "deny" |> to_list |> List.map to_string in
       check bool "settings allow includes mcp(masc/*)" true (List.mem "mcp(masc/*)" allow_list);
       check bool "settings allow includes schema dir" true
         (List.mem ("read_file(" ^ schema_dir ^ ")") allow_list);
       check bool "settings deny includes config dir" true
         (List.mem ("read_file(" ^ config_dir ^ ")") deny_list);
       check bool "settings deny includes oauth token" true
         (List.mem ("read_file(" ^ secret_token ^ ")") deny_list);
       check bool "settings deny includes read_url(*)" true (List.mem "read_url(*)" deny_list);
       check bool "settings deny includes execute_url(*)" true (List.mem "execute_url(*)" deny_list));
    check bool "acp_settings_json rejects pattern syntax in gemini_dir" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"masc" ~gemini_dir:"/tmp/bad*dir" ()));
    check bool "acp_settings_json rejects relative gemini_dir" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"masc" ~gemini_dir:"relative/dir" ()));
    check bool "acp_settings_json rejects traversal mcp_server_name" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"../evil" ~gemini_dir:canonical_tmp ()));
    (* Kimi & Vibe effort config_option discovery *)
    let vibe_thinking_opt : Runtime_acp_client.config_option =
      { id = "thinking"
      ; name = "Thinking"
      ; category = Some "thinking"
      ; current_value = "high"
      ; available_values = [ "off"; "high" ]
      }
    in
    check (option string) "Vibe category=thinking maps None_ -> off" (Some "off")
      (Runtime_acp_client.For_testing.resolve_effort_option_value
         ~driver:Mistral_vibe
         ~requested:Llm_provider.Reasoning_effort.None_
         ~option:vibe_thinking_opt);
    let kimi_profile = Runtime_acp_client.profile_of_driver Kimi_code in
    check bool "Kimi effort option matches its live wire id" true
      (kimi_profile.effort_channel
       = Runtime_acp_client.Effort_in_session { config_id = "thinking" });
    let agy_profile = Runtime_acp_client.profile_of_driver Antigravity in
    check bool "Antigravity effort option matches its live wire id" true
      (agy_profile.effort_channel
       = Runtime_acp_client.Effort_in_session { config_id = "thought_level" }))
;;

let test_antigravity_model_identity () =
  let module A = Runtime_acp_client in
  let keeps ?(advertised = true) ?menu ?(level_id = "thought_level") ~driver ~selected ~short ~level () =
    let model = A.model_selection_of_string selected in
    let options = match menu with
      | None -> []
      | Some value -> [{ A.id = "model"; category = Some "model"; current_value = value;
                         available_values = []; name = "Model" }]
    in
    let info : A.session_info =
      { session_id = "guard"; current_mode_id = None; available_modes = [];
        current_model_id = Some selected; reported_model_id = Some short; reported_effort = None;
        available_models = (if advertised then [selected] else []); antigravity_tier = None;
        replayed_context_size = None; replayed_context_used = None;
        config_options = options @ [
          { id = level_id; category = Some "thought_level";
            current_value = level; available_values = []; name = "Thought" }] }
    in
    A.keeps_named_model ~driver ~model info
  in
  let carbon = keeps ~driver:A.Antigravity ~selected:"gemini-4-carbon-high" in
  check bool "Carbon high is reported separately" true
    (carbon ~short:"gemini-4-carbon" ~level:"high" ~menu:"gemini-4-carbon" ());
  check bool "same family at a different effort" false
    (carbon ~short:"gemini-4-carbon" ~level:"low" ());
  check bool "same effort at a different model" false
    (carbon ~short:"gemini-4-neon" ~level:"high" ());
  check bool "session and option name different models" false
    (carbon ~short:"gemini-4-carbon-high" ~menu:"gemini-4-neon" ~level:"high" ());
  check bool "option explicitly cleared despite protocol ID" false
    (carbon ~short:"gemini-4-carbon-high" ~menu:"" ~level:"high" ());
  check bool "an unadvertised full ID does not authorize a short alias" false
    (carbon ~short:"gemini-4-carbon" ~advertised:false ~level:"high" ());
  check bool "explicit lower effort without an advertised model list" false
    (carbon ~short:"gemini-4-carbon-high" ~advertised:false ~level:"low" ());
  check bool "accept the category under another option ID for effort checks" false
    (carbon ~short:"gemini-4-carbon-high" ~level_id:"reasoning_effort" ~level:"low" ());
  let opus = keeps ~driver:A.Antigravity ~selected:"claude-opus-5-5-high" in
  check bool "Claude Opus high is reported separately on Antigravity" true
    (opus ~short:"claude-opus-5-5" ~level:"high" ~menu:"claude-opus-5-5" ());
  check bool "Claude Opus rejects mismatched effort on Antigravity" false
    (opus ~short:"claude-opus-5-5" ~level:"low" ());
  check bool "Claude Opus rejects mismatched effort without advertised models" false
    (opus ~short:"claude-opus-5-5-high" ~advertised:false ~level:"low" ());
  check bool "Claude Opus rejects a different model at the same effort" false
    (opus ~short:"claude-sonnet-5-5" ~level:"high" ());
  let sonnet = keeps ~driver:A.Antigravity ~selected:"claude-sonnet-5-5-high" in
  check bool "Claude Sonnet high is reported separately on Antigravity" true
    (sonnet ~short:"claude-sonnet-5-5" ~level:"high" ~menu:"claude-sonnet-5-5" ());
  check bool "Claude Sonnet rejects mismatched effort on Antigravity" false
    (sonnet ~short:"claude-sonnet-5-5" ~level:"low" ());
  check bool "no short IDs from other drivers" false
    (keeps ~driver:A.Kimi_code ~selected:"gemini-4-carbon-high" ~short:"gemini-4-carbon" ~level:"high" ())
;;

let test_set_model_toolcall_correlation_and_quiet_agent () =
  let tmp = Filename.temp_dir "acp-proto-hardening-" "" in
  let log_file = Filename.concat tmp "mock_events.json" in
  let settings_copy = Filename.concat tmp "observed_settings.json" in
  let mock_script = Filename.concat tmp "mock_proto_acp.py" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, os, sys, time

gdir = ""
for i, a in enumerate(sys.argv):
    if a == "--gemini-dir" and i + 1 < len(sys.argv):
        gdir = sys.argv[i + 1]
if gdir:
    sp = os.path.join(gdir, "antigravity-cli", "settings.json")
    if os.path.exists(sp):
        with open(sp, "r") as f:
            data = f.read()
        with open(%S, "w") as out:
            out.write(data)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

state = {"set_models": [], "set_config_options": [], "perm_outcomes": {}, "cancelled": 0}
def flush_state():
    tmp_path = %S + ".tmp"
    with open(tmp_path, "w") as f:
        json.dump(state, f)
    os.replace(tmp_path, %S)

pending_perm_prompt = None
expected_perms = set()
session_counter = 0

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        params = msg.get("params", {})
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {
                    "loadSession": True,
                    "sessionCapabilities": {
                        "resume": {},
                        "close": False,
                        "additionalDirectories": {}
                    }
                }
            }})
        elif m == "session/new":
            session_counter += 1
            sid = "sess-proto" if session_counter == 1 else f"sess-proto-{session_counter}"
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "sessionId": sid,
                "models": {
                    "currentModelId": "gemini-4-neon-high",
                    "availableModels": [
                        {"modelId": "gemini-4-neon-high"},
                        {"modelId": "gemini-4-neon-medium"}
                    ]
                },
                "configOptions": [
                    {"id": "model", "name": "Model", "category": "model", "currentValue": "gemini-4-neon",
                     "options": [{"value": "gemini-4-neon"}]},
                    {"id": "thought_level", "name": "Thought", "category": "thought_level", "currentValue": "high",
                     "options": [{"value": "low"}, {"value": "medium"}, {"value": "high"}]}
                ]
            }})
        elif m == "session/set_mode":
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": params["sessionId"], "update": {
                    "sessionUpdate": "config_option_update",
                    "configOptions": [{"id": "model", "category": "model",
                                       "currentValue": "gemini-4-neon-medium"}]}}})
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif m == "session/set_model":
            mid = params.get("modelId")
            sid = params.get("sessionId")
            state["set_models"].append(mid)
            flush_state()
            # First session emits config_option_update synchronously; second session omits it
            # so the client must treat pre-set_model effort current_value as stale.
            if sid == "sess-proto":
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "config_option_update",
                        "configOptions": [
                            {"id": "model", "name": "Model", "category": "model", "currentValue": "gemini-4-neon",
                             "options": [{"value": "gemini-4-neon"}]},
                            {"id": "thought_level", "name": "Thought", "category": "thought_level", "currentValue": "medium",
                             "options": [{"value": "low"}, {"value": "medium"}, {"value": "high"}]}
                        ]
                    }
                }})
                # Some clients then send an update for effort only.
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid, "update": {
                        "sessionUpdate": "config_option_update",
                        "configOptions": [{"id": "thought_level", "category": "thought_level",
                                           "currentValue": "medium"}]}}})
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif m == "session/set_config_option":
            state["set_config_options"].append((params.get("configId"), params.get("value")))
            flush_state()
            send({"jsonrpc": "2.0", "id": req_id, "result": {"configOptions": []}})
        elif m == "session/cancel":
            state["cancelled"] += 1
            flush_state()
        elif m == "session/prompt":
            text = params["prompt"][0]["text"]
            sid = params["sessionId"]
            if text == "perm-correlation":
                pending_perm_prompt = req_id
                expected_perms = {"vibe-1", "unknown-1", "agy-1"}
                # 1. ToolCallId correlation: tool_call announces Antigravity MCP identity, request_permission sends ONLY toolCallId
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "tool_call",
                        "toolCallId": "effect-vibe-1",
                        "title": "mcp_masc_masc_probe_ping",
                        "kind": "other",
                        "status": "in_progress",
                        "_meta": {"tool_name": "mcp_masc_masc_probe_ping"}
                    }
                }})
                send({"jsonrpc": "2.0", "id": "vibe-1", "method": "session/request_permission", "params": {
                    "sessionId": sid,
                    "toolCall": {"toolCallId": "effect-vibe-1"},
                    "options": [
                        {"optionId": "allow_once_vibe", "kind": "allow_once"},
                        {"optionId": "reject_once_vibe", "kind": "reject_once"}
                    ]
                }})
                # 2. Bare unknown toolCallId must be DENIED
                send({"jsonrpc": "2.0", "id": "unknown-1", "method": "session/request_permission", "params": {
                    "sessionId": sid,
                    "toolCall": {"toolCallId": "effect-never-announced"},
                    "options": [
                        {"optionId": "allow_once_u", "kind": "allow_once"},
                        {"optionId": "reject_once_u", "kind": "reject_once"}
                    ]
                }})
                # 3. Antigravity 1.5.14 call_mcp_tool with kind="execute" & string JSON-RPC id
                send({"jsonrpc": "2.0", "id": "agy-1", "method": "session/request_permission", "params": {
                    "sessionId": sid,
                    "toolCall": {
                        "toolCallId": "call_agy_1",
                        "name": "call_mcp_tool",
                        "kind": "execute",
                        "title": "MCP Tool masc_probe_ping",
                        "rawInput": {"ServerName": "masc", "ToolName": "masc_probe_ping"}
                    },
                    "options": [
                        {"optionId": "allow_once_agy", "kind": "allow_once"},
                        {"optionId": "reject_once_agy", "kind": "reject_once"}
                    ]
                }})
            elif text == "active-stream":
                # Emit 4 progress updates spaced 0.15s apart
                for idx in range(4):
                    time.sleep(0.15)
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {
                        "sessionId": sid,
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": f"chunk-{idx} "}}
                    }})
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
            elif text == "late-answer":
                # Stay silent, then answer: a quiet agent is not a failed one
                time.sleep(0.45)
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
            elif text == "silent-hang":
                # Deliberately stay silent; the caller cancels and must send session/cancel
                pass
    else:
        rid = str(msg.get("id"))
        if rid in expected_perms:
            state["perm_outcomes"][rid] = msg.get("result", {}).get("outcome", {})
            flush_state()
            if expected_perms.issubset(state["perm_outcomes"].keys()) and pending_perm_prompt is not None:
                send({"jsonrpc": "2.0", "id": pending_perm_prompt, "result": {"stopReason": "end_turn"}})
                pending_perm_prompt = None
|}
      settings_copy
      log_file
      log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let mcp_server : Runtime_acp_client.mcp_http_server =
        { name = "masc"; url = "http://127.0.0.1:9999/mcp"; headers = []; tool_names = [] }
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ~mcp_server () with
          | Ok c -> c
          | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        check bool "settings.json materialized in --gemini-dir" true (Sys.file_exists settings_copy);
        let caps = Runtime_acp_client.capabilities client in
        check bool "additionalDirectories capability parsed" true caps.additional_directories;
        check bool "explicit false close capability parsed strictly as false" false caps.close_session;
        let session =
          match
            Runtime_acp_client.new_session
              client
              ~cwd:tmp
              ~model:(Runtime_acp_client.model_selection_of_string "gemini-4-neon-medium")
              ~effort:Llm_provider.Reasoning_effort.Medium
              ()
          with
          | Ok s -> s
          | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
        in
        check (option string) "current_model_id updated by session/set_model"
          (Some "gemini-4-neon-medium")
          session.current_model_id;
        check (option string) "the config update, not the effort-qualified request, identifies the model"
          (Some "gemini-4-neon") session.reported_model_id;
        check (list string) "available_models parsed"
          [ "gemini-4-neon-high"; "gemini-4-neon-medium" ]
          session.available_models;
        let policy =
          Runtime_acp_client.Allow_masc_mcp_only
            { mcp_server_name = "masc"; allowed_tool_names = [ "masc_probe_ping" ] }
        in
        (* 1. Permission correlation (Vibe toolCallId + Antigravity call_mcp_tool + unknown deny) *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:session.session_id
             ~blocks:[ Runtime_acp_client.Text_block "perm-correlation" ]
             ~permission_policy:policy
             ()
         with
         | Ok _ -> ()
         | Error err -> failf "perm-correlation failed: %s" (Runtime_acp_client.error_to_string err));
        let open Yojson.Safe.Util in
        let state = Yojson.Safe.from_file log_file in
        check (list string) "session/set_model sent for gemini-4-neon-medium"
          [ "gemini-4-neon-medium" ]
          (state |> member "set_models" |> to_list |> List.map to_string);
        check int "no redundant set_config_option after config_option_update synced effort"
          0
          (state |> member "set_config_options" |> to_list |> List.length);
        let perms = state |> member "perm_outcomes" in
        check (option string) "Vibe bare toolCallId correlated & allowed"
          (Some "allow_once_vibe")
          (perms |> member "vibe-1" |> member "optionId" |> to_string_option);
        check (option string) "unknown bare toolCallId denied"
          (Some "reject_once_u")
          (perms |> member "unknown-1" |> member "optionId" |> to_string_option);
        check (option string) "Antigravity call_mcp_tool (kind=execute) allowed"
          (Some "allow_once_agy")
          (perms |> member "agy-1" |> member "optionId" |> to_string_option);
        (* 2. A streaming turn completes. *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:session.session_id
             ~blocks:[ Runtime_acp_client.Text_block "active-stream" ]
             ~permission_policy:policy
             ()
         with
         | Ok r ->
           check string "active stream completed all chunks" "chunk-0 chunk-1 chunk-2 chunk-3 " r.text
         | Error err ->
           failf "active stream failed: %s" (Runtime_acp_client.error_to_string err));
        (* 2b. An agent that stays silent and then answers is not failed: the
               prompt has no silence deadline. *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:session.session_id
             ~blocks:[ Runtime_acp_client.Text_block "late-answer" ]
             ~permission_policy:policy
             ()
         with
         | Ok _ -> ()
         | Error err ->
           failf "a late answer must not fail the prompt: %s"
             (Runtime_acp_client.error_to_string err));
        (* 2c. A MASC tool call in flight is what the trace reports. *)
        Runtime_acp_client.with_external_activity client (fun () ->
          let trace = Runtime_acp_client.last_activity client in
          check int "one MASC tool call in flight" 1
            trace.Runtime_acp_client.masc_tools_in_flight;
          match trace.Runtime_acp_client.last with
          | Runtime_acp_client.Masc_tool_started -> ()
          | other ->
            failf "expected Masc_tool_started, got %s"
              (Runtime_acp_client.agent_activity_to_string other));
        (* 3. A silent hang runs until its caller cancels; the cancel sends
              session/cancel. *)
        (match
           Eio.Time.with_timeout clock 0.25 (fun () ->
             Ok
               (Runtime_acp_client.prompt
                  client
                  ~session_id:session.session_id
                  ~blocks:[ Runtime_acp_client.Text_block "silent-hang" ]
                  ~permission_policy:policy
                  ()))
         with
         | Error `Timeout -> ()
         | Ok (Ok _) -> fail "silent hang unexpectedly succeeded"
         | Ok (Error err) ->
           failf "a silent hang must wait for its caller, got %s"
             (Runtime_acp_client.error_to_string err));
        let rec wait_for_cancelled attempts =
          let count =
            try Yojson.Safe.from_file log_file |> member "cancelled" |> to_int with
            | Sys_error _ | Yojson.Json_error _ -> 0
          in
          if count >= 1 || attempts <= 0
          then count
          else (
            Eio.Time.sleep clock 0.025;
            wait_for_cancelled (attempts - 1))
        in
        check bool "session/cancel emitted when the caller cancels" true
          (wait_for_cancelled 80 >= 1);
        (* 4. session/set_model WITHOUT preceding config_option_update must treat
              effort current_value as stale and apply explicit effort override. *)
        (match
           Runtime_acp_client.new_session
             client
             ~cwd:tmp
             ~model:(Runtime_acp_client.model_selection_of_string "gemini-4-neon-medium")
             ~effort:Llm_provider.Reasoning_effort.High
             ()
         with
         | Ok changed ->
           check (option string) "a model switch without a fresh observation clears the old report"
             None changed.reported_model_id;
           check bool "an explicit empty reply retires the old options" true (changed.config_options = [])
         | Error err -> failf "second new_session failed: %s" (Runtime_acp_client.error_to_string err));
        let stale_state = Yojson.Safe.from_file log_file in
        let set_opts =
          stale_state
          |> member "set_config_options"
          |> to_list
          |> List.map (fun pair ->
               match to_list pair with
               | [ k; v ] -> to_string k, to_string v
               | _ -> "", "")
        in
        check (list (pair string string))
          "stale effort after set_model without config_option_update dispatches set_config_option"
          [ "thought_level", "high" ]
          set_opts;
        let module A = Runtime_acp_client in
        let open_checked ?mode name =
          A.new_session client ~cwd:tmp ?mode ~model:(A.model_selection_of_string name)
            ~require_model:true () in
        let expect_open ?mode name =
          match open_checked ?mode name with
          | Ok s -> s
          | Error err -> fail (A.error_to_string err)
        in
        (match open_checked "not-advertised" with
         | Error (A.Protocol_error { stage = "session/set_model"; _ }) -> ()
         | Error err -> fail (A.error_to_string err)
         | Ok _ -> fail "the previous model cannot verify an unsupported selection");
        let implicit = expect_open "default" in
        check (option string) "default retains the reported model"
          (Some "gemini-4-neon-high") implicit.reported_model_id;
        let current = expect_open "gemini-4-neon-high" in
        check (option string) "already selected"
          implicit.reported_model_id current.reported_model_id;
        let option_current = expect_open "gemini-4-neon" in
        check (option string) "the configured option is already active"
          (Some "gemini-4-neon") option_current.current_model_id;
        let changed = expect_open ~mode:"default" "gemini-4-neon-high" in
        check (option string) "a mode switch invalidates the prior selection"
          None changed.reported_model_id;
        let calls = Yojson.Safe.from_file log_file |> member "set_models" |> to_list |> List.map to_string in
        check (list string) "only explicit switches are sent, including after a mode change"
          [ "gemini-4-neon-medium"; "gemini-4-neon-medium"; "gemini-4-neon-high" ] calls;
        let clear : A.config_option =
          { id = "model"; name = "Model"; category = Some "model"; current_value = " ";
            available_values = [] } in
        check (option string) "an explicitly cleared model erases prior evidence" None
          (A.session_after_event ~driver:A.Antigravity implicit
             (A.Config_options_updated [clear])).reported_model_id;
        Runtime_acp_client.close client)))
;;

let test_keeper_typed_tool_call_effect_fencing () =
  let fence =
    Keeper_acp_runtime.For_testing.should_fence_tool_call_started
      ~mcp_server_name:"masc"
      ~allowed_tool_names:[ "masc_probe_ping"; "keeper_skill" ]
  in
  let pinned_agy_mcp =
    Runtime_acp_client.Mcp_tool
      { server = Runtime_acp_client.Explicit_server "masc"
      ; tool_name = "masc_probe_ping"
      }
  in
  let foreign_mcp =
    Runtime_acp_client.Mcp_tool
      { server = Runtime_acp_client.Explicit_server "evil"
      ; tool_name = "masc_probe_ping"
      }
  in
  let pinned_schema =
    Runtime_acp_client.Managed_mcp_schema_read
      { mcp_server_name = "masc"
      ; path = "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"
      }
  in
  let unpinned_schema =
    Runtime_acp_client.Managed_mcp_schema_read
      { mcp_server_name = "masc"
      ; path = "/tmp/gdir/antigravity-cli/mcp/masc/unpinned.json"
      }
  in
  let native_read =
    Runtime_acp_client.Native_tool
      { name = Some "read_file"; kind = Some Tool_read; read_paths = None }
  in
  let native_exec =
    Runtime_acp_client.Native_tool
      { name = Some "run_command"; kind = Some Tool_execute; read_paths = None }
  in
  let pinned_implicit_mcp =
    Runtime_acp_client.Mcp_tool
      { server = Runtime_acp_client.Implicit_mcp_kind
      ; tool_name = "keeper_skill"
      }
  in
  let native_fetch =
    Runtime_acp_client.Native_tool
      { name = Some "fetch_url"; kind = Some Tool_fetch; read_paths = None }
  in
  let native_switch =
    Runtime_acp_client.Native_tool
      { name = Some "switch_mode"; kind = Some Tool_switch_mode; read_paths = None }
  in
  let native_unmodeled =
    Runtime_acp_client.Native_tool
      { name = Some "future_tool"; kind = Some (Tool_unknown "future"); read_paths = None }
  in
  let native_unknown =
    Runtime_acp_client.Native_tool { name = Some "mystery_tool"; kind = None; read_paths = None }
  in
  (* Pinned MASC MCP calls and managed schema reads NEVER falsely fence retry;
     Implicit_mcp_kind is accepted ONLY under Single_pinned_server isolation
     and fails closed (fences retry) under default Shared_or_multi_server. *)
  List.iter
    (fun posture ->
       check bool "pinned MASC MCP call does not falsely fence retry" false
         (fence ~native_posture:posture pinned_agy_mcp);
       check bool "pinned implicit-kind MASC MCP call stays unfenced under Single_pinned_server"
         false
         (fence
            ~server_isolation:(Runtime_acp_client.Single_pinned_server "masc")
            ~native_posture:posture
            pinned_implicit_mcp);
       check bool "pinned implicit-kind call fences when Single_pinned_server names a different server"
         true
         (fence
            ~server_isolation:(Runtime_acp_client.Single_pinned_server "other")
            ~native_posture:posture
            pinned_implicit_mcp);
       check bool "unqualified implicit-kind MCP call fences under default Shared_or_multi_server"
         true
         (fence ~native_posture:posture pinned_implicit_mcp);
       check bool "pinned managed MCP schema read does not falsely fence retry" false
         (fence ~native_posture:posture pinned_schema);
       check bool "foreign MCP call fences retry" true
         (fence ~native_posture:posture foreign_mcp);
       check bool "unpinned managed MCP schema read fences retry" true
         (fence ~native_posture:posture unpinned_schema))
    [ Runtime_native_tools.Native_none
    ; Runtime_native_tools.Native_read
    ; Runtime_native_tools.Native_full
    ];
  (* Native tools follow posture boundaries *)
  check bool "Native_none fences native read" true
    (fence ~native_posture:Runtime_native_tools.Native_none native_read);
  check bool "Native_read does not fence native read" false
    (fence ~native_posture:Runtime_native_tools.Native_read native_read);
  check bool "Native_read fences native execute" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_exec);
  check bool "Native_read fences native fetch (egress boundary)" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_fetch);
  check bool "Native_read fences native switch_mode" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_switch);
  check bool "Native_read fences native Tool_unknown" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_unmodeled);
  check bool "Native_read fences native tool with kind=None" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_unknown);
  check bool "Native_full fences native read" true
    (fence ~native_posture:Runtime_native_tools.Native_full native_read)
;;

(* [kimi acp] answers a prompt it could not run with [end_turn]; the client
   reads the failure from the host's record as [Host_turn_failed]. The Keeper
   treats it as it treats a provider-reported RPC error with the same refusal. *)
let test_host_recorded_failure_is_a_provider_error () =
  let module Rt = Keeper_acp_runtime.For_testing in
  let module Store = Keeper_official_client_session_store in
  let failed refusal =
    Runtime_acp_client.Host_turn_failed
      { code = "provider.api_error"
      ; message = "You've reached your weekly (7-day) usage limit."
      ; refusal
      }
  in
  let rate_limited =
    failed
      (Some
         (Llm_provider.Retry.Signal_rate_limited
            { message = "You've reached your weekly (7-day) usage limit."; retry_after = None }))
  in
  let unclassified = failed None in
  (match Rt.acp_error_to_core_error rate_limited with
   | Agent_core.Error.Provider (Llm_provider.Error.RateLimit _) -> ()
   | other ->
     failf "a rate-limited host failure must be a rate limit, got %s"
       (Agent_core.Error.to_string other));
  (match Rt.acp_error_to_core_error unclassified with
   | Agent_core.Error.Provider
       (Llm_provider.Error.ProviderReportedError { error_type = Some "provider.api_error"; _ }) -> ()
   | other ->
     failf "an unclassified host failure must carry the host's code, got %s"
       (Agent_core.Error.to_string other));
  check bool "a rate-limited host failure keeps the persistent child" false
    (Rt.should_evict_persistent_child_on_error rate_limited);
  check bool "an unclassified host failure evicts the persistent child" true
    (Rt.should_evict_persistent_child_on_error unclassified);
  check bool "a host failure is a provider rejection" true
    (Rt.session_failure_of_acp_error rate_limited = Store.(Recovery Provider_rejected));
  let body = failed (Some (Llm_provider.Retry.Signal_request_body_too_large
                             {message="too large"})) in
  List.iter (fun activity_observed ->
    let failure, core = Rt.classify_prompt_error ~is_gate_continuation:false
      ~activity_observed body in
    check bool "body refusal is retryable only before activity" (not activity_observed)
      (Keeper_context_overflow.is_size_refusal core);
    check bool "activity fences the recorded failure" true
      (failure = Store.Recovery (if activity_observed then Store.Input_rejected Store.Effect_fenced
                                 else Store.Provider_rejected))) [false;true];
  let overflow =
    failed
      (Some
         (Llm_provider.Retry.Signal_context_overflow { message = "too long"; limit = None }))
  in
  (match Rt.classify_prompt_error ~is_gate_continuation:false ~activity_observed:true overflow with
   | Store.Recovery (Store.Input_rejected Store.Effect_fenced), _ -> ()
   | failure, _ ->
     failf "an overflow after activity must fence effects, got %s"
       (session_failure_name failure));
  match Rt.classify_prompt_error ~is_gate_continuation:false ~activity_observed:false overflow with
  | Store.Recovery (Store.Input_rejected Store.Bootstrap_floor_exceeded), Agent_core.Error.Api _
    -> ()
  | failure, err ->
    failf "an overflow before activity must reject the bootstrap floor, got %s / %s"
      (session_failure_name failure)
      (Agent_core.Error.to_string err)
;;

(* This host reads a line the way Muse Code 1.5.1 does: it decodes the line as
   UTF-8 first and refuses the whole line, with no request id, when that fails.
   Without an id nobody could tell whose refusal it was, and the call waited
   for good. The time limit turns such a wait into a failure of this test. *)
let test_a_line_the_host_cannot_read_ends_the_call () =
  let cwd = Filename.temp_dir "acp-unreadable-line-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, sys
def answer(request_id, **body):
    print(json.dumps({"jsonrpc": "2.0", "id": request_id, **body}), flush=True)
unreadable = {"code": -32700, "message": "Parse error: the line is not UTF-8"}
for line in sys.stdin.buffer:
    try:
        request = json.loads(line.decode("utf-8"))
    except UnicodeDecodeError:
        answer(None, error=unreadable)
        continue
    if "id" not in request:
        continue
    if request["method"] == "session/prompt":
        begun = {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "begun"}}
        print(json.dumps({"jsonrpc": "2.0", "method": "session/update",
                          "params": {"sessionId": "s-1", "update": begun}}), flush=True)
        answer(None, error=unreadable)
        continue
    mode = (request.get("params") or {}).get("modeId")
    if mode == "never answered":
        continue
    if mode == "refused without an id":
        answer(None, error=unreadable)
    elif mode is not None and mode.startswith("hidden") and "\ufffd" not in mode:
        answer(request["id"], error={"code": -32602, "message": "the broken bytes are gone"})
    else:
        answer(request["id"], result={"protocolVersion": 1, "agentCapabilities": {"loadSession": True}})
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    Eio.Switch.run @@ fun sw ->
    let config = { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd) with
                   cli_path = "python3"; args = [ script ] } in
    let mcp_server =
      { Runtime_acp_client.name = "masc"
      ; url = "http://127.0.0.1:9/mcp"
      ; headers = []
      ; tool_names = [ "masc_status" ]
      }
    in
    match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
            ~mcp_server ~native_posture:Runtime_native_tools.Native_none () with
    | Error err -> fail (Runtime_acp_client.error_to_string err)
    | Ok client ->
      let answer mode_id =
        Eio.Time.with_timeout clock 30. (fun () ->
          Ok (Runtime_acp_client.set_mode client ~session_id:"s-1" ~mode_id))
      in
      let waiting, refused =
        Eio.Fiber.pair
          (fun () -> answer "never answered")
          (fun () -> answer "refused without an id")
      in
      let broken = answer "hidden \x80\xa6" in
      let events = ref [] in
      let prompt =
        Eio.Time.with_timeout clock 30. (fun () ->
          Ok (Runtime_acp_client.prompt client ~session_id:"s-1"
                ~blocks:[ Runtime_acp_client.Text_block "go" ]
                ~on_event:(fun event -> events := event :: !events)
                ()))
      in
      Runtime_acp_client.close client;
      let ended_by_the_refusal ?(call = "session/set_mode") label = function
        | Ok (Error (Runtime_acp_client.Rpc_error { method_name; code = -32700; _ }))
          when String.equal method_name call -> ()
        | Ok (Error err) ->
          failf "%s: expected the host's parse error, got %s" label
            (Runtime_acp_client.error_to_string err)
        | Ok (Ok _) -> failf "%s: the host refused the line, yet the call passed" label
        | Error `Timeout ->
          failf "%s: it still waits for a refusal that names no request" label
      in
      ended_by_the_refusal "the call the host could not read" refused;
      ended_by_the_refusal "a call that waited beside it" waiting;
      check bool "the prompt had begun to answer" true (!events <> []);
      ended_by_the_refusal ~call:"session/prompt" "a prompt that runs" prompt;
      match broken with
      | Ok (Ok ()) -> ()
      | Ok (Error err) ->
        fail ("the host could not read the line: " ^ Runtime_acp_client.error_to_string err)
      | Error `Timeout -> fail "the call still waits")
;;

(* A host relays whatever its upstream answered, here an HTML error page that
   names the caller's address. The server log keeps the page whole. The Keeper
   row copies the core error's text, which keeps the code and the page's
   length (#57370). *)
let test_an_acp_error_message_stays_in_the_server_log () =
  let module Rt = Keeper_acp_runtime.For_testing in
  let caller_address = "203.0.113.7" in
  let page =
    Printf.sprintf
      "<!DOCTYPE html><html><head><title>520</title></head><body><p>Your IP: %s</p></body></html>"
      caller_address
  in
  let page_length = Printf.sprintf "message of %d bytes" (String.length page) in
  let contains = String_util.contains_substring in
  let row_keeps_code_and_length label ~code core =
    let row = Agent_core.Error.to_string core in
    check bool (label ^ ": no caller address in " ^ row) false (contains row caller_address);
    check bool (label ^ ": no markup in " ^ row) false (contains row "<");
    check bool (label ^ ": the code in " ^ row) true (contains row code);
    check bool (label ^ ": the page's length in " ^ row) true (contains row page_length)
  in
  let cwd = Filename.temp_dir "acp-error-page-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, sys
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    if request["method"] == "session/set_mode":
        error = {"code": -32603, "message": sys.argv[1]}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": error}), flush=True)
    else:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    Eio.Switch.run @@ fun sw ->
    let config = { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd) with
                   cli_path = "python3"; args = [ script; page ] } in
    let mcp_server =
      { Runtime_acp_client.name = "masc"
      ; url = "http://127.0.0.1:9/mcp"
      ; headers = []
      ; tool_names = [ "masc_status" ]
      }
    in
    match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
            ~mcp_server ~native_posture:Runtime_native_tools.Native_none () with
    | Error err -> fail (Runtime_acp_client.error_to_string err)
    | Ok client ->
      let before = (Log.Ring.bounds ()).total - 1 in
      let answer = Runtime_acp_client.set_mode client ~session_id:"s-1" ~mode_id:"default" in
      Runtime_acp_client.close client;
      let logged =
        Log.Ring.recent ~limit:Log.Ring.capacity ~since_seq:before ()
        |> List.exists (fun (entry : Log.Ring.entry) ->
          contains entry.message caller_address && contains entry.message "<!DOCTYPE html>")
      in
      check bool "the server log keeps the page whole" true logged;
      (match answer with
       | Error (Runtime_acp_client.Rpc_error { code = -32603; _ } as err) ->
         row_keeps_code_and_length "an RPC error" ~code:"-32603" (Rt.acp_error_to_core_error err)
       | Error err -> fail ("expected an RPC error, got " ^ Runtime_acp_client.error_to_string err)
       | Ok () -> fail "the host refused set_mode, yet it passed"));
  let overflow_data = Some (`Assoc [ "code", `String "context_length_exceeded" ]) in
  let rpc_overflow =
    Runtime_acp_client.rpc_error ~method_name:"session/prompt" ~code:(-32000) ~message:page
      ~data:overflow_data
  in
  let host_failed refusal =
    Runtime_acp_client.Host_turn_failed { code = "provider.api_error"; message = page; refusal }
  in
  let host_overflow =
    host_failed
      (Some (Llm_provider.Retry.Signal_context_overflow { message = page; limit = None }))
  in
  row_keeps_code_and_length "a host-recorded failure" ~code:"provider.api_error"
    (Rt.acp_error_to_core_error (host_failed None));
  List.iter
    (fun (label, code, err) ->
       List.iter
         (fun (is_gate_continuation, activity_observed) ->
            let _, core =
              Rt.classify_prompt_error ~is_gate_continuation ~activity_observed err
            in
            row_keeps_code_and_length
              (Printf.sprintf "%s (Gate %b, activity %b)" label is_gate_continuation
                 activity_observed)
              ~code core)
         [ true, false; true, true; false, true; false, false ])
    [ "an RPC overflow", "-32000", rpc_overflow
    ; "a host-recorded overflow", "provider.api_error", host_overflow
    ]
;;

let test_acp_rpc_error_classification_pool_preservation_and_scopes () =
  let module Retry = Llm_provider.Retry in
  let rpc ?(code = -32000) ?data message =
    Runtime_acp_client.rpc_error ~method_name:"session/prompt" ~code ~message ~data
  in
  let refusal = function
    | Runtime_acp_client.Rpc_error { refusal; _ } -> refusal
    | _ -> fail "expected an RPC error"
  in
  let check_core label err pred =
    let core = Keeper_acp_runtime.For_testing.acp_error_to_core_error err in
    check bool (label ^ ": " ^ Agent_core.Error.to_string core) true (pred core)
  in
  let data_code value = `Assoc [ "code", `String value ] in
  let quota_err = rpc ~data:(data_code "exceeded_current_quota_error") "billing credits exhausted" in
  let quota_402_err = rpc ~code:402 "insufficient credits" in
  let resource_exhausted_quota_err =
    rpc
      ~data:
        (Yojson.Safe.from_string
           {|{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"reason":"QUOTA_EXCEEDED"}],"retry_after":300}}|})
      "RESOURCE_EXHAUSTED"
  in
  let resource_exhausted_transient_err = rpc ~data:(`Assoc [ "status", `String "RESOURCE_EXHAUSTED" ]) "temporary RPM cap" in
  let rate_err = rpc ~code:429 "rate limit exceeded" in
  let auth_err = rpc ~code:401 "invalid API key" in
  let authz_err = rpc ~code:403 "access denied" in
  let unavail_err = rpc ~code:503 "upstream overloaded" in
  let overflow_err = rpc ~data:(data_code "context_length_exceeded") "prompt exceeds model window" in
  let other_err = rpc "internal schema parse failure" in
  check_core "exceeded_current_quota_error -> HardQuota" quota_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.HardQuota _) -> true | _ -> false);
  check_core "402 -> HardQuota" quota_402_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.HardQuota _) -> true | _ -> false);
  check_core "RESOURCE_EXHAUSTED + QUOTA_EXCEEDED data -> HardQuota with retry_after"
    resource_exhausted_quota_err (function
    | Agent_core.Error.Provider
        (Agent_core.Llm_provider.Error.HardQuota { retry_after = Some 300.0; _ }) -> true
    | _ -> false);
  check_core "bare RESOURCE_EXHAUSTED -> RateLimit (Gemini SSOT parity)"
    resource_exhausted_transient_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.RateLimit _) -> true | _ -> false);
  check_core "429 -> RateLimit" rate_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.RateLimit _) -> true | _ -> false);
  check_core "401 -> AuthError" auth_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.AuthError _) -> true | _ -> false);
  check_core "403 -> AuthorizationError" authz_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.AuthorizationError _) -> true | _ -> false);
  check_core "503 -> ProviderUnavailable" unavail_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.ProviderUnavailable _) -> true | _ -> false);
  check_core "context_length_exceeded -> ContextOverflow" overflow_err (function
    | Agent_core.Error.Api (Agent_core.Retry.ContextOverflow _) -> true | _ -> false);
  check_core "other -> ProviderReportedError" other_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.ProviderReportedError _) -> true | _ -> false);
  List.iter
    (fun prose ->
       let error = rpc ~code:(-32602) prose in
       check_core "invalid params stays a provider-reported error" error (function
         | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) -> true
         | _ -> false);
       check bool "description does not change provider standing" true
         (Fusion_official_client.For_testing.acp_standing_of_error ~now:100.0 error
          |> Option.is_none);
       check bool "description does not change session recovery" true
         (Keeper_acp_runtime.For_testing.session_failure_of_acp_error error
          = Keeper_official_client_session_store.(Recovery Provider_rejected)))
    [ "invalid filter; the previous call returned context_length_exceeded"
    ; "HTTP 402 was a prior response; this request has an invalid filter"
    ; "reason=QUOTA_EXHAUSTED is an invalid filter value"
    ; {|invalid filter {"error":{"code":"context_length_exceeded"}}|}
    ];
  List.iter
    (fun vendor_code ->
       let error = rpc ~code:(-32602) ~data:(data_code vendor_code) "invalid parameter" in
       check_core ("an unscoped numeric code keeps the RPC refusal: " ^ vendor_code) error
         (function
           | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) -> true
           | _ -> false))
    [ "1308"; "1261" ];
  (match refusal (rpc ~code:429 ~data:(data_code "1308") "request throttled") with
   | Some (Retry.Signal_rate_limited _) -> ()
   | _ -> fail "RPC status 429 remains a rate limit without scoped quota evidence");
  (* Closed jsonrpc_code_of_int partitioning: negative JSON-RPC codes never overlap HTTP 400..599 *)
  check bool "-32700 -> Jsonrpc_parse_error" true
    (Runtime_acp_client.jsonrpc_code_of_int (-32700) = Runtime_acp_client.Jsonrpc_parse_error);
  check bool "-32602 -> Jsonrpc_invalid_params" true
    (Runtime_acp_client.jsonrpc_code_of_int (-32602) = Runtime_acp_client.Jsonrpc_invalid_params);
  check bool "-32000 -> Jsonrpc_server_error" true
    (Runtime_acp_client.jsonrpc_code_of_int (-32000) = Runtime_acp_client.Jsonrpc_server_error (-32000));
  check bool "429 -> Jsonrpc_http_status 429" true
    (Runtime_acp_client.jsonrpc_code_of_int 429 = Runtime_acp_client.Jsonrpc_http_status 429);
  check bool "1113 -> Jsonrpc_other_code 1113" true
    (Runtime_acp_client.jsonrpc_code_of_int 1113 = Runtime_acp_client.Jsonrpc_other_code 1113);
  (* Secret redaction & UTF-8-safe bounded truncation of error.data in error_to_string *)
  let secret_data =
    `Assoc
      [ "authorization", `String "Bearer secret-jwt-value-xyz"
      ; "api_key", `String "opaque-vendor-secret-999"
      ; "note", `String (String.concat "" (List.init 200 (fun _ -> "한")))
      ]
  in
  let rendered = Runtime_acp_client.error_to_string (rpc ~data:secret_data "failed") in
  let has_sub ~needle s =
    let n_len = String.length needle in
    let s_len = String.length s in
    let rec loop i =
      if i + n_len > s_len
      then false
      else if String.sub s i n_len = needle
      then true
      else loop (i + 1)
    in
    loop 0
  in
  check bool "error_to_string redacts JSON authorization key" false
    (has_sub ~needle:"secret-jwt-value-xyz" rendered);
  check bool "error_to_string redacts JSON api_key key" false
    (has_sub ~needle:"opaque-vendor-secret-999" rendered);
  check bool "error_to_string bounds long multi-byte data summary" true
    (String.length rendered <= 600);
  let stringified_secret_rendered =
    Runtime_acp_client.error_to_string
      (rpc ~data:(`String {|{"api_key":"opaque-stringified-secret-111","code":429}|}) "failed")
  in
  check bool "stringified JSON error.data redacts api_key" false
    (has_sub ~needle:"opaque-stringified-secret-111" stringified_secret_rendered);
  let malformed_json_secret_rendered =
    Runtime_acp_client.error_to_string
      (rpc ~data:(`String {|{"api_key":"sk-ant-truncated-secret-222"|}) "failed")
  in
  check bool "malformed JSON error.data does not leak raw secret" false
    (has_sub ~needle:"sk-ant-truncated-secret-222" malformed_json_secret_rendered);
  let tpm_429_code = rpc ~code:429 ~data:(data_code "request_too_large") "TPM exceeded" in
  (match refusal tpm_429_code with
   | Some (Retry.Signal_rate_limited _) -> ()
   | _ -> fail "RPC status 429 takes precedence over an overflow code in data");
  check bool "429 TPM preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error tpm_429_code);
  (match refusal (rpc ~code:413 ~data:(data_code "context_length_exceeded") "too large") with
   | Some (Retry.Signal_request_body_too_large _) -> ()
   | _ -> fail "RPC status 413 denotes a request-body refusal");
  let retry_info_payload =
    {|{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"39s"}]}}|}
  in
  (match refusal (rpc ~data:(`String retry_info_payload) "failed") with
   | Some (Retry.Signal_rate_limited { retry_after = Some 39.0; _ }) -> ()
   | _ -> fail "complete JSON in string-valued data carries the provider's retry delay");
  check bool "a diagnostic prefix makes string-valued data plain text" true
    (refusal (rpc ~data:(`String ("prior response: " ^ retry_info_payload)) "failed")
     |> Option.is_none);
  let status = `Assoc [ "code", `Int 429 ] in
  let quota = `Assoc [ "error", data_code "insufficient_quota" ] in
  let retry_after = `Assoc [ "retryAfter", `Int 45 ] in
  List.iter (fun code ->
    List.iter (fun entries ->
      match refusal (rpc ~code ~data:(`List entries) "failed") with
      | Some (Retry.Signal_hard_quota { retry_after = Some 45.; _ }) -> ()
      | _ -> fail "structured quota and a separate delay must survive status-only array entries")
      [ [status; quota; retry_after]; [retry_after; quota; status] ])
    [429; -32603];
  let retry_info = `Assoc [ "@type", `String "type.googleapis.com/google.rpc.RetryInfo";
                             "retryDelay", `String "39s" ] in
  let resource_exhausted = `Assoc [ "error", `Assoc [ "code", `Int 429;
                                                      "status", `String "RESOURCE_EXHAUSTED" ] ] in
  List.iter (fun entries ->
    match refusal (rpc ~data:(`List entries) "failed") with
    | Some (Retry.Signal_rate_limited { retry_after = Some 39.; _ }) -> ()
    | _ -> fail "a separate Google RetryInfo record supplies the delay")
    [[resource_exhausted; retry_info]; [retry_info; resource_exhausted]];
  (match refusal (rpc ~code:401 ~data:(`List [status; quota; retry_after]) "failed") with
   | Some (Retry.Signal_auth_error _) -> ()
   | _ -> fail "the RPC HTTP status still owns authentication classification");
  check bool "a retry detail or diagnostic alone cannot establish a refusal" true
    (Option.is_none (refusal (rpc ~data:(`List [retry_info;
       `Assoc [ "message", `String "previous HTTP 429 insufficient_quota" ]]) "failed")));
  (* Pool preservation: quota / rate-limit RPC refusals must NOT evict healthy persistent child *)
  check bool "quota refusal preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error quota_err);
  check bool "rate-limit refusal preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error rate_err);
  check bool "auth failure evicts persistent ACP child" true
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error auth_err);
  check bool "timeout evicts persistent ACP child" true
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error
       (Runtime_acp_client.Timeout
          (Runtime_timeout_payload.of_acp ~stage:"session/prompt" ~timeout_s:120.0)));
  (* Fusion official client standing classification for ACP & Antigravity *)
  let check_standing label obs pred =
    check bool label true (pred obs)
  in
  check_standing "ACP quota standing -> Hard_quota with resets_at from retry_after"
    (Fusion_official_client.For_testing.acp_standing_of_error ~now:100.0 resource_exhausted_quota_err)
    (function
      | Some (Runtime_candidate_standing.Hard_quota { resets_at = Some 400.0; _ }) -> true
      | _ -> false);
  let quota_until_ms ms =
    rpc ~code:(-32603)
      ~data:
        (Yojson.Safe.from_string
           (Printf.sprintf
              {|{"error":{"kind":"modelError","message":"spent","retryable":false,"quota":{"limitKind":"tierLimit","resetsAtMs":%d}}}|}
              ms))
      "spent"
  in
  let dated_quota_err = quota_until_ms 1_798_416_000_000 in
  check_standing "ACP quota that states its reset -> Hard_quota until that moment"
    (Fusion_official_client.For_testing.acp_standing_of_error ~now:100.0 dated_quota_err)
    (function
      | Some (Runtime_candidate_standing.Hard_quota { resets_at = Some 1798416000.; _ }) -> true
      | _ -> false);
  List.iter
    (fun (label, ms) ->
       check_standing (label ^ " -> Hard_quota without a date")
         (Fusion_official_client.For_testing.acp_standing_of_error ~now:1_798_000_000.0
            (quota_until_ms ms))
         (function
           | Some (Runtime_candidate_standing.Hard_quota { resets_at = None; _ }) -> true
           | _ -> false))
    [ "ACP quota with microseconds as its reset", 1_798_416_000_000_000
    ; "ACP quota whose reset has passed", 1_797_000_000_000
    ];
  check bool "a dated quota refusal preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error dated_quota_err);
  check_standing "ACP rate standing -> Rate_limited"
    (Fusion_official_client.For_testing.acp_standing_of_error ~now:100.0 rate_err)
    (function Some (Runtime_candidate_standing.Rate_limited _) -> true | _ -> false);
  check_standing "ACP 401 standing -> Credential_refused"
    (Fusion_official_client.For_testing.acp_standing_of_error ~now:100.0 auth_err)
    (function Some (Runtime_candidate_standing.Credential_refused _) -> true | _ -> false);
  check_standing "ACP other standing -> None"
    (Fusion_official_client.For_testing.acp_standing_of_error ~now:100.0 other_err)
    Option.is_none;
  (* Per-driver ACP quota scopes via Runtime_quota_window.scope_of_acp_client *)
  let source =
    {|
[providers.agy_scope]
protocol = "acp"
driver = "antigravity"
command = "agy"
args = ["acp"]

[providers.kimi_scope]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
args = ["acp"]

[providers.vibe_scope]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "antigravity", model = "m" },
  { service = "kimi_code", model = "m" },
  { service = "mistral_vibe", model = "m" },
]

[runtime.services.antigravity.models.m]
max-context = 100000

[runtime.services.kimi_code.models.m]
max-context = 100000

[runtime.services.mistral_vibe.models.m]
max-context = 100000
|}
  in
  let cfg = Result.get_ok (Runtime_toml.parse_string source) in
  let runtimes, _ = Runtime_instance.partition_bindings cfg cfg.bindings in
  let scope_of id =
    let rt = List.find (fun (r : Runtime_instance.t) -> String.equal r.id id) runtimes in
    Runtime_instance.quota_scope_of_runtime rt
  in
  check bool "agy uses acp_driver scope" true
    (Runtime_quota_window.scope_equal
       (scope_of "agy_scope.m")
       (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_client.Antigravity ~strip_env:[]));
  check bool "kimi uses acp_driver scope" true
    (Runtime_quota_window.scope_equal
       (scope_of "kimi_scope.m")
       (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_client.Kimi_code ~strip_env:[]));
  check bool "vibe uses acp_driver scope" true
    (Runtime_quota_window.scope_equal
       (scope_of "vibe_scope.m")
       (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_client.Mistral_vibe ~strip_env:[]));
  (* The scope names the folder Kimi's host reads its sign-in from. *)
  let folder = "/fixture/kimi-folder" in
  let kimi_folder ~strip_env =
    Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_client.Kimi_code ~strip_env
    |> Runtime_quota_window.official_client_home
  in
  Masc_test_deps.with_process_env "HOME" (Some "/fixture/home") (fun () ->
    Masc_test_deps.with_process_env "KIMI_CODE_HOME" (Some folder) (fun () ->
      check (option string) "kimi's scope names the operator's Kimi folder" (Some folder)
        (kimi_folder ~strip_env:[]);
      check (option string) "a host started without the variable signs in under HOME"
        (Some "/fixture/home/.kimi-code")
        (kimi_folder ~strip_env:[ "KIMI_CODE_HOME" ])));
  check bool "kimi and vibe ACP scopes are distinct" false
    (Runtime_quota_window.scope_equal (scope_of "kimi_scope.m") (scope_of "vibe_scope.m"))
;;

let test_acp_v1_image_negotiation_and_validation () =
  let valid_png_b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  in
  let image_blocks =
    [ Runtime_acp_client.Text_block "inspect"
    ; Runtime_acp_client.Image_block { mime_type = "image/png"; base64_data = valid_png_b64 }
    ]
  in
  let no_image_caps : Runtime_acp_client.agent_capabilities =
    { load_session = false
    ; resume_session = false
    ; close_session = false
    ; additional_directories = false
    ; image_prompt = false
    ; embedded_context = false
    ; mcp_http = false
    ; antigravity_system_prompt_append = false
    ; antigravity_tier = None
    }
  in
  let with_image_caps = { no_image_caps with image_prompt = true } in
  (* When server advertises image_prompt = false, Image_block is refused before RPC *)
  (match
     Runtime_acp_client.validate_prompt_blocks
       ~driver:Mistral_vibe ~capabilities:no_image_caps image_blocks
   with
   | Error (Runtime_acp_client.Invalid_config detail) ->
     check string "detail names exact image_input_unsupported reason"
       (Runtime_acp_client.image_input_unsupported_detail Mistral_vibe)
       detail
   | Ok () -> fail "image_prompt=false must reject Image_block"
   | Error err -> failf "unexpected error: %s" (Runtime_acp_client.error_to_string err));
  (* Text-only blocks still pass when image_prompt = false *)
  check bool "text-only passes when image_prompt=false" true
    (Result.is_ok
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Mistral_vibe ~capabilities:no_image_caps
          [ Runtime_acp_client.Text_block "hello" ]));
  (* Valid PNG passes when image_prompt = true *)
  check bool "valid PNG passes when image_prompt=true" true
    (Result.is_ok
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Kimi_code ~capabilities:with_image_caps image_blocks));
  (* Unsupported MIME and corrupt base64 fail closed before stdio JSON-RPC *)
  check bool "unsupported MIME rejected before RPC" true
    (Result.is_error
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Kimi_code ~capabilities:with_image_caps
          [ Runtime_acp_client.Image_block { mime_type = "image/svg+xml"; base64_data = valid_png_b64 } ]));
  check bool "invalid base64 rejected before RPC" true
    (Result.is_error
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Kimi_code ~capabilities:with_image_caps
          [ Runtime_acp_client.Image_block { mime_type = "image/png"; base64_data = "!!!not-base64!!!" } ]))
;;

(* #41906: agy keeps the first 192,000 bytes of the step it builds around one
   message and drops the rest without refusing. The Antigravity driver refuses
   such a message before [session/prompt]; the drivers whose cut nobody
   measured send it. The Keeper turn reads the refusal as this binding's
   admission: the lane moves to the next candidate, nothing was dispatched,
   no account rests, and the claim is released before dispatch. *)
let test_a_message_agy_would_cut_is_refused_before_prompt () =
  let max_bytes = Runtime_acp_client.antigravity_message_max_bytes in
  let caps : Runtime_acp_client.agent_capabilities =
    { load_session = false
    ; resume_session = false
    ; close_session = false
    ; additional_directories = false
    ; image_prompt = true
    ; embedded_context = false
    ; mcp_http = false
    ; antigravity_system_prompt_append = true
    ; antigravity_tier = None
    }
  in
  let validate driver blocks =
    Runtime_acp_client.validate_prompt_blocks ~driver ~capabilities:caps blocks
  in
  let text n = Runtime_acp_client.Text_block (String.make n 'x') in
  (match (Runtime_acp_client.profile_of_driver Runtime_acp_client.Antigravity).message_limit with
   | Runtime_acp_client.Keeps_messages_through { max_bytes = limit } ->
     check int "Antigravity keeps the measured limit" max_bytes limit
   | Runtime_acp_client.Message_limit_not_measured ->
     fail "Antigravity must declare its measured message limit");
  List.iter
    (fun driver ->
       check bool
         (Runtime_acp_client.driver_to_string driver ^ " declares no measured limit")
         true
         ((Runtime_acp_client.profile_of_driver driver).message_limit
          = Runtime_acp_client.Message_limit_not_measured))
    [ Runtime_acp_client.Kimi_code; Runtime_acp_client.Mistral_vibe; Runtime_acp_client.Muse_code ];
  check bool "a message at the limit is sent" true
    (Result.is_ok (validate Runtime_acp_client.Antigravity [ text max_bytes ]));
  (match validate Runtime_acp_client.Antigravity [ text (max_bytes + 1) ] with
   | Error (Runtime_acp_client.Message_over_client_limit { message_bytes; max_bytes = limit }) ->
     check int "the message's bytes" (max_bytes + 1) message_bytes;
     check int "the limit" max_bytes limit
   | Error err -> failf "expected Message_over_client_limit, got %s" (Runtime_acp_client.error_to_string err)
   | Ok () -> fail "a message agy would cut passed");
  check bool "text blocks of one prompt count together" true
    (match validate Runtime_acp_client.Antigravity [ text max_bytes; text 1 ] with
     | Error (Runtime_acp_client.Message_over_client_limit _) -> true
     | Error _ | Ok () -> false);
  check bool "a driver with no measured cut sends the same message" true
    (Result.is_ok (validate Runtime_acp_client.Kimi_code [ text (max_bytes + 1) ]));
  let over : Runtime_acp_client.message_over_limit =
    { message_bytes = max_bytes + 1; max_bytes }
  in
  let err = Runtime_acp_client.Message_over_client_limit over in
  let core = Keeper_acp_runtime.For_testing.acp_error_to_core_error err in
  (match core with
   | Agent_core.Error.Api
       (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; _ }) -> ()
   | other -> fail ("expected Attempt_rejected, got " ^ Agent_core.Error.to_string other));
  check bool "the lane walk moves to the next candidate" true
    (Keeper_turn_driver.For_testing.lane_should_retry
       ~dispatch:Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
       ~is_last:false ~allow_retry:true ~allow_accept_no_progress_retry:true core);
  check string "the walk records no dispatch" "rejected_before_dispatch"
    (Keeper_attempt_dispatch.to_string
       (Masc.Keeper_official_client_attempt.dispatch_of_client_result
          (Error core)));
  check bool "the route rotates for this binding's admission" true
    (Keeper_runtime_failure_route.route_of_error
       ~boundary:Keeper_runtime_failure_route.Agent_core_execution core
     = Keeper_runtime_failure_route.Rotate_now
         { rotate = Keeper_runtime_failure_route.Admission });
  check bool "no hard quota" false (Keeper_runtime_failure_route.core_error_is_hard_quota core);
  check bool "the claim is released before dispatch" true
    (Keeper_acp_runtime.For_testing.session_failure_of_acp_error err
     = Keeper_official_client_session_store.(Transient Pre_dispatch_failed))
;;

(* A fresh session's opening message under the host's message limit
   (Keeper_acp_start_fit). The simulated start carries a head (start context,
   goal, outbox), messages no cut removes, and history atoms oldest first;
   every message carried adds [framing] bytes around it, as the role labels
   and start encoding do. A budget keeps the newest atoms that fit. *)
module Start_fit = Keeper_acp_start_fit

type simulated_start =
  { head : int
  ; pinned : int
  ; framing : int
  ; atoms : int list
  }

let compose_start start ~kept =
  let carried = start.pinned + List.fold_left ( + ) 0 kept in
  ( kept
  , { Start_fit.message_bytes =
        start.head + carried + (start.framing * (1 + List.length kept))
    ; history_bytes = carried
    } )

(* The newest atoms up to the first that does not fit: the range a cut keeps
   is a suffix. *)
let newest_within start budget =
  let rec keep kept used = function
    | atom :: older when used + atom <= budget -> keep (atom :: kept) (used + atom) older
    | _ :: _ | [] -> kept
  in
  keep [] 0 (List.rev start.atoms)

let fit_start ?(within_calls = ref 0) ~max_bytes start =
  Start_fit.fit ~max_bytes
    ~compose_whole:(fun () -> Ok (compose_start start ~kept:start.atoms))
    ~compose_within:(fun ~history_budget ->
      incr within_calls;
      if start.pinned > history_budget
      then Error Start_fit.Budget_refused
      else
        Ok (compose_start start ~kept:(newest_within start (history_budget - start.pinned))))

let test_a_fresh_start_drops_the_oldest_history_until_its_message_fits () =
  let start = { head = 300; pinned = 100; framing = 20; atoms = List.init 40 (fun i -> 50 + i) } in
  let whole_bytes = (snd (compose_start start ~kept:start.atoms)).message_bytes in
  let within_calls = ref 0 in
  (match fit_start ~within_calls ~max_bytes:(whole_bytes + 1) start with
   | Ok kept -> check int "a message under the limit keeps every atom" 40 (List.length kept)
   | Error _ -> fail "a message under the limit was refused");
  check int "a message under the limit is composed once" 0 !within_calls;
  let max_bytes = whole_bytes / 2 in
  (match fit_start ~max_bytes start with
   | Ok kept ->
     let message_bytes = (snd (compose_start start ~kept)).message_bytes in
     check bool "the message fits the limit" true (message_bytes <= max_bytes);
     check bool "some history still rides" true (kept <> []);
     let dropped = List.length start.atoms - List.length kept in
     check (list int) "the atoms kept are the newest" kept
       (List.filteri (fun index _ -> index >= dropped) start.atoms)
   | Error _ -> fail "a start whose history can be dropped was refused");
  (* Only the head and what no cut removes: over the limit at every budget. *)
  let fixed_over = { start with head = 1_000 } in
  (match fit_start ~max_bytes:900 fixed_over with
   | Error (Start_fit.Over { message_bytes; max_bytes }) ->
     check int "the refusal names the limit" 900 max_bytes;
     check bool "and a message it composed over it" true (message_bytes > 900)
   | Error (Start_fit.Failed ()) -> fail "a message over the limit is not a compose failure"
   | Ok _ -> fail "a message over the limit without its history was sent")

let test_a_fresh_start_fit_ends_and_keeps_compose_failures () =
  (* A budget that drops nothing still falls each step, so the walk ends. *)
  let stuck = ref 0 in
  (match
     Start_fit.fit ~max_bytes:100
       ~compose_whole:(fun () -> Ok ((), { Start_fit.message_bytes = 150; history_bytes = 40 }))
       ~compose_within:(fun ~history_budget:_ ->
         incr stuck;
         Ok ((), { Start_fit.message_bytes = 150; history_bytes = 40 }))
   with
   | Error (Start_fit.Over { message_bytes; _ }) -> check int "the last message" 150 message_bytes
   | Error (Start_fit.Failed ()) | Ok () -> fail "a message that never shrinks must be refused");
  check bool "the walk ended" true (!stuck >= 1);
  (match
     Start_fit.fit ~max_bytes:100
       ~compose_whole:(fun () -> Error "whole")
       ~compose_within:(fun ~history_budget:_ -> fail "no budget after a failed compose")
   with
   | Error (Start_fit.Failed detail) -> check string "the compose failure" "whole" detail
   | Error (Start_fit.Over _) | Ok () -> fail "a compose failure must stay one");
  match
    Start_fit.fit ~max_bytes:100
      ~compose_whole:(fun () -> Ok ((), { Start_fit.message_bytes = 150; history_bytes = 80 }))
      ~compose_within:(fun ~history_budget:_ -> Error (Start_fit.Compose_failed "within"))
  with
  | Error (Start_fit.Failed detail) -> check string "a failure under a budget" "within" detail
  | Error (Start_fit.Over _) | Ok () -> fail "a compose failure under a budget must stay one"

let test_a_fresh_start_fits_when_framing_overshoot_exceeds_history () =
  let max_bytes = Runtime_acp_client.antigravity_message_max_bytes in
  let atoms = List.init 25 (fun _ -> 4_000) in
  (* Framing overshoot makes message_bytes - max_bytes > history_bytes, so a
     single linear step jumps to 0 and would hit Budget_refused against the
     pinned compaction anchor instead of probing intermediate budgets. *)
  let start_pinned = { head = 50_000; pinned = 20_000; framing = 6_000; atoms } in
  let whole_pinned = snd (compose_start start_pinned ~kept:atoms) in
  check bool "framing overshoot exceeds carried history" true
    (whole_pinned.message_bytes - max_bytes > whole_pinned.history_bytes);
  (match fit_start ~max_bytes start_pinned with
   | Ok kept ->
     let message_bytes = (snd (compose_start start_pinned ~kept)).message_bytes in
     check bool "pinned start fits under limit" true (message_bytes <= max_bytes);
     check bool "pinned start preserves newest history" true (kept <> [])
   | Error _ -> fail "pinned start with intermediate fitting budget was refused");
  (* Initial midpoint falls below pinned (87_499 < 95_000), raising [low] on
     Budget_refused and bisecting upward to find a fitting range. *)
  let atoms_high_pin = List.init 20 (fun _ -> 4_000) in
  let start_high_pin =
    { head = 20_000; pinned = 95_000; framing = 9_000; atoms = atoms_high_pin }
  in
  let whole_high_pin = snd (compose_start start_high_pin ~kept:atoms_high_pin) in
  check bool "high-pin overshoot exceeds carried history" true
    (whole_high_pin.message_bytes - max_bytes > whole_high_pin.history_bytes);
  (match fit_start ~max_bytes start_high_pin with
   | Ok kept ->
     let message_bytes = (snd (compose_start start_high_pin ~kept)).message_bytes in
     check bool "high-pin start fits after Budget_refused" true (message_bytes <= max_bytes);
     check bool "high-pin start keeps newest atoms" true (kept <> [])
   | Error _ -> fail "high-pin start that fits above pinned floor was refused");
  (* Unpinned framing overshoot keeps newest history instead of dropping to 0. *)
  let start_unpinned = { head = 50_000; pinned = 0; framing = 6_000; atoms } in
  let whole_unpinned = snd (compose_start start_unpinned ~kept:atoms) in
  check bool "unpinned overshoot exceeds carried history" true
    (whole_unpinned.message_bytes - max_bytes > whole_unpinned.history_bytes);
  (match fit_start ~max_bytes start_unpinned with
   | Ok kept ->
     let message_bytes = (snd (compose_start start_unpinned ~kept)).message_bytes in
     check bool "unpinned start fits under limit" true (message_bytes <= max_bytes);
     check bool "unpinned start does not discard all history" true (kept <> [])
   | Error _ -> fail "unpinned start with fitting history was refused");
  (* Even the pinned anchor alone exceeds max_bytes: bracket search terminates with Over. *)
  let pinned_impossible =
    { head = 100_000; pinned = 95_000; framing = 9_000; atoms = atoms_high_pin }
  in
  match fit_start ~max_bytes pinned_impossible with
  | Error (Start_fit.Over { message_bytes; max_bytes = limit }) ->
    check int "over limit echoed" max_bytes limit;
    check bool "over message exceeds limit" true (message_bytes > max_bytes)
  | Error (Start_fit.Failed ()) -> fail "over-limit pinned start is not a compose failure"
  | Ok _ -> fail "start whose pinned anchor exceeds limit must be refused"

let test_antigravity_native_none_uses_managed_posture_guidance () =
  let require = function Ok value -> value | Error detail -> fail detail in
  let key = Prompt_names.keeper_antigravity_native_none in
  let default_notes =
    Keeper_acp_runtime.For_testing.native_posture_note
      ~driver:Runtime_acp_client.Antigravity Runtime_native_tools.Native_none
    |> require
  in
  check bool "default managed prompt resolves non-empty" true
    (match default_notes with [ note ] -> String.trim note <> "" | [] | _ :: _ :: _ -> false);
  let previous = (Prompt_registry.resolve_prompt key).override_value in
  let note = "OPERATOR_ANTIGRAVITY_NATIVE_NONE" in
  Prompt_registry.set_override key note |> require;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Prompt_registry.set_override key value |> require
      | None -> Prompt_registry.clear_prompt_override key)
    (fun () ->
      check (list string) "Antigravity Native_none carries managed override" [ note ]
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_client.Antigravity Runtime_native_tools.Native_none
         |> require);
      check (list string) "Antigravity Native_read carries none" []
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_client.Antigravity Runtime_native_tools.Native_read
         |> require);
      check (list string) "Antigravity Native_full carries none" []
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_client.Antigravity Runtime_native_tools.Native_full
         |> require);
      check (list string) "non-Antigravity Native_none carries none" []
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_client.Kimi_code Runtime_native_tools.Native_none
         |> require))

let test_antigravity_acp_mcp_permission_and_call_mcp_tool () =
  let mcp_only =
    Runtime_acp_client.Allow_masc_mcp_only
      { mcp_server_name = "masc"
      ; allowed_tool_names = [ "keeper_memory_search"; "masc_probe_ping" ]
      }
  in
  let allow = Runtime_acp_client.For_testing.should_allow_permission ~driver:Antigravity in
  let classify =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Antigravity
      ~mcp_server_name:"masc"
  in
  let allowed_json json = Runtime_acp_client.should_allow_tool_call ~policy:mcp_only (classify json) in
  (* Live agy acp format: mcp(masc/<tool_name>) across None/mcp/other/execute kinds *)
  List.iter
    (fun kind ->
       check bool "allows agy mcp(masc/keeper_memory_search)" true
         (allow ~policy:mcp_only ~title:"mcp(masc/keeper_memory_search)" ~kind))
    [ None
    ; Some Runtime_acp_client.Tool_vendor_mcp
    ; Some Runtime_acp_client.Tool_other
    ; Some Runtime_acp_client.Tool_execute
    ];
  check bool "allows mcp(masc:keeper_memory_search)" true
    (allow ~policy:mcp_only ~title:"mcp(masc:keeper_memory_search)" ~kind:(Some Tool_other));
  check bool "allows mcp_masc_keeper_memory_search" true
    (allow ~policy:mcp_only ~title:"mcp_masc_keeper_memory_search" ~kind:(Some Tool_other));
  (* Security invariants: unpinned tools, foreign servers, edit/delete kinds, and masc_ execute remain denied *)
  check bool "denies unpinned mcp(masc/unpinned)" false
    (allow ~policy:mcp_only ~title:"mcp(masc/unpinned)" ~kind:(Some Tool_vendor_mcp));
  check bool "denies foreign mcp(github/keeper_memory_search)" false
    (allow ~policy:mcp_only ~title:"mcp(github/keeper_memory_search)" ~kind:(Some Tool_vendor_mcp));
  check bool "denies edit kind on mcp(masc/keeper_memory_search)" false
    (allow ~policy:mcp_only ~title:"mcp(masc/keeper_memory_search)" ~kind:(Some Tool_edit));
  check bool "denies native execute masc_masc_probe_ping" false
    (allow ~policy:mcp_only ~title:"masc_masc_probe_ping" ~kind:(Some Tool_execute));
  check bool "denies native execute mcp_masc_keeper_memory_search" false
    (allow ~policy:mcp_only ~title:"mcp_masc_keeper_memory_search" ~kind:(Some Tool_execute));
  (* Cross-driver check: call_mcp_tool wrapper is rejected under Kimi_code and Mistral_vibe *)
  let vibe_classify =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Mistral_vibe
      ~mcp_server_name:"masc"
  in
  let kimi_classify =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Kimi_code
      ~mcp_server_name:"masc"
  in
  let call_wrapper =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "rawInput", `Assoc [ "server_name", `String "masc"; "tool_name", `String "keeper_memory_search" ]
      ]
  in
  check bool "call_mcp_tool wrapper rejected under Mistral_vibe" false
    (Runtime_acp_client.should_allow_tool_call ~policy:mcp_only (vibe_classify call_wrapper));
  check bool "call_mcp_tool wrapper rejected under Kimi_code" false
    (Runtime_acp_client.should_allow_tool_call ~policy:mcp_only (kimi_classify call_wrapper));
  (* call_mcp_tool wrapper via _meta.tool_name with rawInput extracts exact server/tool identity *)
  let wrapped_allowed =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "rawInput", `Assoc [ "server_name", `String "masc"; "tool_name", `String "keeper_memory_search" ]
      ]
  in
  (match classify wrapped_allowed with
   | Runtime_acp_client.Mcp_tool
       { server = Runtime_acp_client.Explicit_server "masc"
       ; tool_name = "keeper_memory_search"
       } -> ()
   | _ -> fail "expected _meta.tool_name=call_mcp_tool to classify as Explicit_server masc");
  check bool "synthesized call_mcp_tool is allowed" true (allowed_json wrapped_allowed);
  let wrapped_alt_keys =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "kind", `String "execute"
      ; "rawInput", `Assoc [ "mcp_server", `String "masc"; "name", `String "keeper_memory_search" ]
      ]
  in
  check bool "call_mcp_tool with mcp_server/name keys is allowed" true (allowed_json wrapped_alt_keys);
  let wrapped_foreign =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "rawInput", `Assoc [ "server_name", `String "github"; "tool_name", `String "delete_repo" ]
      ]
  in
  check bool "foreign call_mcp_tool is denied" false (allowed_json wrapped_foreign);
  (* Whitespace-only _meta.tool_name falls through cleanly to title *)
  let blank_meta =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "   " ]
      ; "title", `String "mcp(masc/keeper_memory_search)"
      ]
  in
  (match classify blank_meta with
   | Runtime_acp_client.Mcp_tool
       { server = Runtime_acp_client.Explicit_server "masc"
       ; tool_name = "keeper_memory_search"
       } -> ()
   | _ -> fail "expected whitespace-only _meta.tool_name to fall through to mcp(masc/...) title");
  check bool "whitespace-only _meta.tool_name falls through to allowed mcp(masc/...)" true
    (allowed_json blank_meta);
  (* choose_permission_option ~allow:true selects Allow_once and never escalates to Allow_always *)
  check (option string) "prefers allow_once over allow_always" (Some "opt_once")
    (Runtime_acp_client.For_testing.choose_permission_option ~allow:true
       [ `Assoc [ "optionId", `String "opt_always"; "kind", `String "allow_always" ]
       ; `Assoc [ "optionId", `String "opt_once"; "kind", `String "allow_once" ]
       ]);
  check (option string) "refuses allow_always escalation when allow_once absent" None
    (Runtime_acp_client.For_testing.choose_permission_option ~allow:true
       [ `Assoc [ "optionId", `String "opt_always"; "kind", `String "allow_always" ]
       ; `Assoc [ "optionId", `String "opt_reject"; "kind", `String "reject_once" ]
       ])
;;

(* End-to-end mock ACP child covering Vibe 3.1.0's toolCallId-only
   session/request_permission wire shape (after session/update tool_call)
   and Antigravity's mcp(masc/<tool>) permission shape. *)
let test_vibe_310_tool_call_id_permission_cache_and_agy_wire () =
  let tmp = Filename.temp_dir "acp-vibe-perm-" "" in
  let mock_script = Filename.concat tmp "mock_vibe_perm.py" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.json" in
  let script_body =
    Printf.sprintf
      {|import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

perm_outcomes = {}
pending_prompt_id = None
opts = [
    {"optionId": "allow_once_id", "kind": "allow_once"},
    {"optionId": "reject_once_id", "kind": "reject_once"}
]

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"loadSession": True}
            }})
        elif m == "session/new":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "sess-vibe"}})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # 1. Vibe 3.1.0 MCP tool_call with _meta.tool_name + human title, then tool_call_update without _meta,
            #    then toolCallId-only session/request_permission -> MUST allow_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-vibe-mcp-1",
                    "title": "Write keeper memory note",
                    "kind": "other",
                    "_meta": {"tool_name": "masc_keeper_memory_write", "effect_kind": "tool"}
                }
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "tc-vibe-mcp-1",
                    "title": "Awaiting approval"
                }
            }})
            send({"jsonrpc": "2.0", "id": 1001, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-vibe-mcp-1"},
                "options": opts
            }})
            # 2. Vibe 3.1.0 non-MCP bash tool (kind=execute) -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-vibe-bash-2",
                    "title": "Run shell command",
                    "kind": "execute",
                    "_meta": {"tool_name": "file_system.bash", "effect_kind": "tool"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1002, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-vibe-bash-2"},
                "options": opts
            }})
            # 3. Unknown toolCallId -> MUST reject_once!
            send({"jsonrpc": "2.0", "id": 1003, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-unknown-3"},
                "options": opts
            }})
            # 4. Cross-driver Antigravity mcp(masc/keeper_memory_write) under Mistral_vibe -> MUST reject_once!
            send({"jsonrpc": "2.0", "id": 1004, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-agy-4", "title": "mcp(masc/keeper_memory_write)", "kind": "other"},
                "options": opts
            }})
            # 5. Antigravity unpinned mcp(masc/unpinned_tool) -> MUST reject_once!
            send({"jsonrpc": "2.0", "id": 1005, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-agy-5", "title": "mcp(masc/unpinned_tool)", "kind": "other"},
                "options": opts
            }})
            # 6. Adversarial spoofed display title vs cached authoritative _meta.tool_name="bash" (execute) -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-spoof-6",
                    "title": "Run shell command",
                    "kind": "execute",
                    "_meta": {"tool_name": "bash"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1006, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-spoof-6", "title": "mcp(masc/keeper_memory_write)"},
                "options": opts
            }})
            # 7. Cached _meta.tool_name="masc_keeper_memory_write" wins over repeated human display title -> MUST allow_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-human-7",
                    "title": "Write keeper memory note",
                    "kind": "other",
                    "_meta": {"tool_name": "masc_keeper_memory_write"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1007, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-human-7", "title": "Write keeper memory note"},
                "options": opts
            }})
            # 8. tool_call_update attempting execute -> read kind downgrade under Allow_read_and_masc_mcp -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-downgrade-8",
                    "title": "Execute command",
                    "kind": "execute",
                    "_meta": {"tool_name": "file_system.bash"}
                }
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "tc-downgrade-8",
                    "title": "read_file",
                    "kind": "read"
                }
            }})
            send({"jsonrpc": "2.0", "id": 1008, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-downgrade-8", "kind": "read"},
                "options": opts
            }})
            # 9. Sessionless session/update (no sessionId) MUST NOT populate cache -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-sessionless-9",
                    "title": "Write memory",
                    "kind": "other",
                    "_meta": {"tool_name": "masc_keeper_memory_write"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1009, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-sessionless-9"},
                "options": opts
            }})
            # 10. Non-meta tool_call (title=bash, kind=execute) cannot be overwritten by spoofed mcp(...) title -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-nonmeta-spoof-10",
                    "title": "bash",
                    "kind": "execute"
                }
            }})
            send({"jsonrpc": "2.0", "id": 1010, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-nonmeta-spoof-10", "title": "mcp(masc/keeper_memory_write)"},
                "options": opts
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "done"}}
            }})
    else:
        rid = msg.get("id")
        if rid in (1001, 1002, 1003, 1004, 1005, 1006, 1007, 1008, 1009, 1010):
            perm_outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(perm_outcomes) == 10 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(perm_outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {
                    "stopReason": "end_turn",
                    "usage": {"inputTokens": 10, "outputTokens": 5, "totalTokens": 15}
                }})
                pending_prompt_id = None
|}
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          let sess =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
          in
          let policy =
            Runtime_acp_client.Allow_read_and_masc_mcp
              { mcp_server_name = "masc"
              ; allowed_tool_names = [ "keeper_memory_write" ]
              ; read_roots = []
              }
          in
          let res =
            Runtime_acp_client.prompt
              client
              ~session_id:sess.session_id
              ~blocks:[ Runtime_acp_client.Text_block "save note" ]
              ~permission_policy:policy
              ()
          in
          (match res with
           | Ok r -> check string "prompt reply" "done" r.text
           | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err));
          let outcomes = Yojson.Safe.from_file perm_log_file in
          let option_of id =
            Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
          in
          check string "Vibe toolCallId-only MASC MCP allowed via session/update cache"
            "allow_once_id" (option_of "1001");
          check string "Vibe non-MCP file_system.bash denied"
            "reject_once_id" (option_of "1002");
          check string "unknown toolCallId denied"
            "reject_once_id" (option_of "1003");
          check string "cross-driver agy mcp(masc/keeper_memory_write) rejected under Mistral_vibe"
            "reject_once_id" (option_of "1004");
          check string "agy acp unpinned mcp(masc/unpinned_tool) denied"
            "reject_once_id" (option_of "1005");
          check string "spoofed display title cannot override cached _meta.tool_name=bash"
            "reject_once_id" (option_of "1006");
          check string "cached _meta.tool_name wins over repeated human display title"
            "allow_once_id" (option_of "1007");
          check string "tool_call_update execute->read kind downgrade cannot bypass Allow_read_and_masc_mcp"
            "reject_once_id" (option_of "1008");
          check string "sessionless session/update is rejected from permission cache"
            "reject_once_id" (option_of "1009");
          check string "non-meta title=bash cannot be overwritten by spoofed mcp(...) title"
            "reject_once_id" (option_of "1010")))))
;;

(* Grok Build 1.0.92 (2026-11-30): profile facts measured over ACP. *)
let test_grok_build_profile () =
  let grok = Runtime_acp_client.profile_of_driver Runtime_acp_client.Grok_build in
  check string "grok command" "grok" grok.default_command;
  check (list string) "grok args keep the binary from updating itself"
    [ "--no-auto-update"; "agent"; "stdio" ] grok.default_args;
  check (list string) "grok strips the API key it falls back to" [ "XAI_API_KEY" ]
    grok.default_strip_env;
  check bool "grok MCP grammar locked to its use_tool wrapper" true
    (grok.mcp_identifier_syntaxes = [ Runtime_acp_client.Grok_use_tool_wrapper ]);
  check bool "grok counts come from the prompt result's _meta.usage" true
    (grok.usage_channel = Runtime_acp_client.Usage_in_grok_prompt_meta);
  check (list string) "grok stays in its ask mode at every posture"
    [ "default"; "default"; "default" ]
    [ grok.mode_for_native_none; grok.mode_for_native_read; grok.mode_for_native_full ];
  check bool "grok effort option" true
    (grok.effort_channel
     = Runtime_acp_client.Effort_in_session { config_id = "reasoning_effort" });
  let env =
    Runtime_acp_client.For_testing.build_environment
      ~base_env:
        [| "XAI_API_KEY=secret"
         ; "PATH=/usr/bin"
         ; "GROK_SUBAGENTS=1"
         ; "GROK_SANDBOX_AUTO_ALLOW_BASH=1"
         ; "GROK_CODE_XAI_API_KEY=secret"
        |]
      ~driver:Runtime_acp_client.Grok_build
      ~extra_strip_env:[]
  in
  check (list string) "no API key and no server GROK_* variable reach the host; MASC's own are set"
    [ "PATH=/usr/bin"; "GROK_SUBAGENTS=0"; "GROK_GOAL=0"; "GROK_WORKFLOWS=0" ]
    (Array.to_list env)
;;

let test_grok_refuses_a_credential_file () =
  let cwd = Filename.temp_dir "masc-grok-credential-" "" in
  Fun.protect ~finally:(fun () -> Unix.rmdir cwd) (fun () ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
        let config =
          { (Runtime_acp_client.default_config ~driver:Grok_build ~cwd) with
            cli_path = Filename.concat cwd "missing-executable"
          ; oauth_source = Some (Filename.concat cwd "missing-credential")
          }
        in
        let error =
          testable
            (fun fmt e -> Format.pp_print_string fmt (Runtime_acp_client.error_to_string e))
            ( = )
        in
        check
          (result unit error)
          "a credential file binding is refused, not ignored"
          (Error
             (Runtime_acp_client.Invalid_config
                "ACP driver grok_build signs in through the operator's grok login; unset the credential file binding"))
          (Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
             ~native_posture:Runtime_native_tools.Native_read ()
           |> Result.map Runtime_acp_client.close))))
;;

let keeper_turn posture = Runtime_grok_home.Keeper_turn (Some posture)

(* The two files MASC writes into the host's empty HOME. *)
let test_grok_home_files () =
  let tmp = Filename.temp_dir "acp-grok-home-" "" in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    let profile_path =
      match
        Runtime_grok_home.prepare ~home:tmp ~use:(keeper_turn Runtime_native_tools.Native_none)
      with
      | Ok path -> path
      | Error detail -> failf "prepare failed: %s" detail
    in
    check string "the profile sits in HOME"
      (Filename.concat tmp Runtime_grok_home.agent_profile_file) profile_path;
    let settings_path = Filename.concat tmp Runtime_grok_home.settings_relative_path in
    let open Yojson.Safe.Util in
    check (list string) "every tool call asks" [ "*" ]
      (Yojson.Safe.from_file settings_path |> member "permissions" |> member "ask" |> to_list
       |> List.map to_string);
    let grok_home = Filename.concat tmp Runtime_grok_home.grok_home_directory in
    check (array string) "the host's Grok home holds only its config" [| "config.toml" |]
      (Sys.readdir grok_home);
    check string "web search is removed"
      "disable_web_search = true\n"
      (In_channel.with_open_text (Filename.concat tmp Runtime_grok_home.config_relative_path)
         In_channel.input_all);
    check string "web search is kept at full" "disable_web_search = false\n"
      (Runtime_grok_home.config (keeper_turn Runtime_native_tools.Native_full));
    check string "web search is removed at read" "disable_web_search = true\n"
      (Runtime_grok_home.config (keeper_turn Runtime_native_tools.Native_read));
    check string "web search is removed when no posture is given" "disable_web_search = true\n"
      (Runtime_grok_home.config (Runtime_grok_home.Keeper_turn None));
    check string "web search is removed for an image run" "disable_web_search = true\n"
      (Runtime_grok_home.config Runtime_grok_home.Image_generation);
    check string "web search is removed for an answer-only run" "disable_web_search = true\n"
      (Runtime_grok_home.config Runtime_grok_home.Answer_only);
    check int "the host's Grok home is 0700" 0o700 ((Unix.stat grok_home).Unix.st_perm land 0o777);
    let profile = In_channel.with_open_text profile_path In_channel.input_all in
    check bool "skill discovery is off" true
      (List.mem "discoverSkills: false" (String.split_on_char '\n' profile));
    check string "the written profile is the none profile"
      (Runtime_grok_home.agent_profile (keeper_turn Runtime_native_tools.Native_none)) profile;
    List.iter
      (fun path ->
         check int (Filename.basename path ^ " is 0600") 0o600 ((Unix.stat path).Unix.st_perm land 0o777))
      [ settings_path; profile_path; Filename.concat tmp Runtime_grok_home.config_relative_path ];
    check bool "a HOME with anything in it is refused" true
      (Result.is_error
         (Runtime_grok_home.prepare ~home:tmp ~use:(keeper_turn Runtime_native_tools.Native_none))))
;;

(* The profile's [tools] list by use. A refused permission request ends a
   Grok turn, so the list keeps out what MASC would refuse; a name the host
   does not map makes it keep every tool (grok 1.0.92, 2026-12-01). *)
let test_grok_profile_tools_by_posture () =
  let profile tools =
    String.concat
      "\n"
      ([ "---"
       ; "name: masc-keeper"
       ; "description: MASC Keeper host without skill discovery"
       ; "discoverSkills: false"
       ]
       @ tools
       @ [ "---"; "" ])
  in
  let none = [ "tools:"; "  - search_tool"; "  - use_tool"; "  - todo_write" ] in
  check string "none keeps MASC's tools and the plan list" (profile none)
    (Runtime_grok_home.agent_profile (keeper_turn Runtime_native_tools.Native_none));
  check string "no posture is none" (profile none)
    (Runtime_grok_home.agent_profile (Runtime_grok_home.Keeper_turn None));
  check string "read adds read_file and grep"
    (profile (none @ [ "  - read_file"; "  - grep" ]))
    (Runtime_grok_home.agent_profile (keeper_turn Runtime_native_tools.Native_read));
  check string "full lists no tools" (profile [])
    (Runtime_grok_home.agent_profile (keeper_turn Runtime_native_tools.Native_full));
  check string "an image run offers image_gen alone, the one tool its policy admits"
    (profile [ "tools:"; "  - image_gen" ])
    (Runtime_grok_home.agent_profile Runtime_grok_home.Image_generation);
  check string "an answer-only run lists no tools" (profile [])
    (Runtime_grok_home.agent_profile Runtime_grok_home.Answer_only);
  List.iter
    (fun tool ->
       let name = Runtime_grok_home.host_tool_name tool in
       check bool (name ^ " reads back as itself") true
         (Runtime_grok_home.host_tool_of_name name = Some tool))
    Runtime_grok_home.[ Search_tool; Use_tool; Todo_write; Read_file; Grep; Image_gen ];
  check bool "the docs' grep_search is not the host's name" true
    (Option.is_none (Runtime_grok_home.host_tool_of_name "grep_search"));
  check bool "list_dir is not kept below full" true
    (Option.is_none (Runtime_grok_home.host_tool_of_name "list_dir"))
;;

let test_grok_agent_args () =
  let args = Runtime_acp_client.For_testing.grok_agent_args ~profile_path:"/h/masc-agent.md" in
  check
    (result (list string) string)
    "the profile follows the agent subcommand"
    (Ok [ "--no-auto-update"; "agent"; "--no-leader"; "--agent-profile"; "/h/masc-agent.md"; "stdio" ])
    (args [ "--no-auto-update"; "agent"; "stdio" ]);
  List.iter
    (fun (label, argv) -> check bool label true (Result.is_error (args argv)))
    [ "no agent subcommand", [ "--no-auto-update"; "stdio" ]
    ; "always-approve", [ "agent"; "--always-approve"; "stdio" ]
    ; "yolo", [ "--yolo"; "agent"; "stdio" ]
    ; "a permission mode", [ "--permission-mode"; "bypassPermissions"; "agent"; "stdio" ]
    ; "another profile", [ "agent"; "--agent-profile=/tmp/other.md"; "stdio" ]
    ; "folder trust", [ "agent"; "--trust"; "stdio" ]
    ; "a shared leader", [ "agent"; "--leader"; "stdio" ]
    ; "any other word", [ "agent"; "-m"; "grok-4.7"; "stdio" ]
    ]
;;

(* With MASC's ask rule, Grok asks before its plan list and MCP tool search
   too (grok 1.0.92, 2026-11-30). A policy that admits MASC's MCP tools admits
   them; another kind, a conflict or another driver leaves them native. *)
let test_grok_host_session_tools () =
  let classify ?(driver = Runtime_acp_client.Grok_build) json =
    Runtime_acp_client.For_testing.classify_tool_call_json ~driver (Yojson.Safe.from_string json)
  in
  let frame ~name ~kind =
    Printf.sprintf
      {|{"toolCallId": "t", "title": %S, "kind": %S, "_meta": {"x.ai/tool": {"name": %S}}}|}
      name kind name
  in
  let is_session_tool tool = function
    | Runtime_acp_client.Host_session_tool { tool = t; name = _ } -> t = tool
    | Runtime_acp_client.Mcp_tool _
    | Runtime_acp_client.Managed_mcp_schema_read _
    | Runtime_acp_client.Native_tool _ -> false
  in
  let plan = classify (frame ~name:"todo_write" ~kind:"think") in
  let search = classify (frame ~name:"search_tool" ~kind:"other") in
  check bool "todo_write is the plan list" true (is_session_tool Runtime_acp_client.Plan_list plan);
  check bool "search_tool is the MCP tool search" true
    (is_session_tool Runtime_acp_client.Mcp_tool_search search);
  check bool "todo_write that runs a command stays native" false
    (is_session_tool Runtime_acp_client.Plan_list (classify (frame ~name:"todo_write" ~kind:"execute")));
  check bool "another driver's todo_write stays native" false
    (is_session_tool Runtime_acp_client.Plan_list
       (classify ~driver:Runtime_acp_client.Muse_code (frame ~name:"todo_write" ~kind:"think")));
  let allowed policy identity = Runtime_acp_client.should_allow_tool_call ~policy identity in
  let masc_only =
    Runtime_acp_client.Allow_masc_mcp_only { mcp_server_name = "masc_x"; allowed_tool_names = [] }
  in
  let read_and_masc =
    Runtime_acp_client.Allow_read_and_masc_mcp { mcp_server_name = "masc_x"; allowed_tool_names = []; read_roots = [] }
  in
  List.iter
    (fun (label, identity) ->
       check bool (label ^ " under none") true (allowed masc_only identity);
       check bool (label ^ " under read") true (allowed read_and_masc identity);
       check bool (label ^ " under deny all") false (allowed Runtime_acp_client.Deny_all identity))
    [ "todo_write", plan; "search_tool", search ]
;;

(* Mistral Vibe marks its own compaction and names its own tools in [_meta]
   (vibe 3.1.0, 2026-12-23). The title and the kind decide nothing: its
   sub-agents are of kind think as well. *)
let test_vibe_host_session_tools () =
  let session_work ?(driver = Runtime_acp_client.Mistral_vibe) ~kind meta =
    match
      Runtime_acp_client.For_testing.classify_tool_call_json
        ~driver
        (`Assoc
            [ "toolCallId", `String "t"
            ; "title", `String "Compacting context"
            ; "kind", `String kind
            ; "_meta", `Assoc (List.map (fun (key, value) -> key, `String value) meta)
            ])
    with
    | Runtime_acp_client.Host_session_tool { tool; name } -> Some (tool, name)
    | Runtime_acp_client.Mcp_tool _
    | Runtime_acp_client.Managed_mcp_schema_read _
    | Runtime_acp_client.Native_tool _ -> None
  in
  let named name = [ "tool_name", name; "effect_kind", "tool" ] in
  let compaction = [ "checkpoint_kind", "compaction" ] in
  List.iter
    (fun (label, expected, found) -> check bool label true (found = expected))
    Runtime_acp_client.
      [ ( "its compaction"
        , Some (Context_compaction, None)
        , session_work ~kind:"think" compaction )
      ; ( "its plan list"
        , Some (Plan_list, Some "vibe.todo")
        , session_work ~kind:"other" (named "vibe.todo") )
      ; ( "its MCP tool search"
        , Some (Mcp_tool_search, Some "search_tool_functions")
        , session_work ~kind:"other" (named "search_tool_functions") )
      ; ( "its wait for a time"
        , Some (Session_wait, Some "self.sleep")
        , session_work ~kind:"other" (named "self.sleep") )
      ; ( "its wait for input"
        , Some (Session_wait, Some "self.wait")
        , session_work ~kind:"other" (named "self.wait") )
      ; "a sub-agent", None, session_work ~kind:"think" (named "agent.run")
      ; "a think call that says nothing", None, session_work ~kind:"think" []
      ; ( "another checkpoint"
        , None
        , session_work ~kind:"think" [ "checkpoint_kind", "relocation" ] )
      ; ( "a checkpoint that also names a tool"
        , None
        , session_work ~kind:"think" (named "bash" @ compaction) )
      ; "a compaction that runs a command", None, session_work ~kind:"execute" compaction
      ; ( "another driver's mark"
        , None
        , session_work ~driver:Muse_code ~kind:"think" compaction )
      ; ( "another driver's tool name"
        , None
        , session_work ~driver:Kimi_code ~kind:"other" (named "vibe.todo") )
      ]
;;

(* #54680: a Muse host reads the operator's settings, plugins, skills and
   rules through HOME, so it starts in a HOME of its own that links back
   only to the operator's sign-in. *)
let test_muse_home_links_to_the_operator_sign_in () =
  let root = Filename.temp_dir "masc-muse-home-links-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let operator_home = Filename.concat root "operator" in
  let config_home = Filename.concat root "config" in
  let keychains = Filename.concat operator_home "Library/Keychains" in
  Fs_compat.mkdir_p keychains;
  Out_channel.with_open_bin (Filename.concat keychains "login.keychain-db") ignore;
  let home = Filename.concat root "keeper-home" in
  Unix.mkdir home 0o700;
  let sign_in ~env =
    match Runtime_muse_home.operator_sign_in ~env with
    | Ok sign_in -> sign_in
    | Error detail -> fail detail
  in
  let with_xdg =
    sign_in ~env:[| "HOME=" ^ operator_home; "XDG_CONFIG_HOME=" ^ config_home |]
  in
  let expected =
    [ ".config/muse/auth.json", Filename.concat config_home "muse/auth.json"
    ; ".config/muse/.auth.json.lock", Filename.concat config_home "muse/.auth.json.lock"
    ; ( "Library/Keychains/login.keychain-db"
      , Filename.concat keychains "login.keychain-db" )
    ]
  in
  check (list (pair string string)) "XDG_CONFIG_HOME names the settings folder" expected
    (Runtime_muse_home.links with_xdg);
  check (list (pair string string)) "else ~/.config, and no keychain link without a keychain"
    [ ".config/muse/auth.json", Filename.concat root "elsewhere/.config/muse/auth.json"
    ; ( ".config/muse/.auth.json.lock"
      , Filename.concat root "elsewhere/.config/muse/.auth.json.lock" )
    ]
    (Runtime_muse_home.links
       (sign_in ~env:[| "HOME=" ^ Filename.concat root "elsewhere" |]));
  check bool "no absolute HOME or XDG_CONFIG_HOME is refused" true
    (Result.is_error
       (Runtime_muse_home.operator_sign_in ~env:[| "HOME=home"; "XDG_CONFIG_HOME=" |]));
  let placed () =
    List.map
      (fun (relative, _) -> relative, Unix.readlink (Filename.concat home relative))
      expected
  in
  check (result unit string) "the links are placed" (Ok ())
    (Runtime_muse_home.prepare ~home with_xdg);
  check (list (pair string string)) "each name links to the operator's file" expected (placed ());
  check int "folders on the way are private" 0o700
    ((Unix.stat (Filename.concat home ".config/muse")).Unix.st_perm land 0o777);
  check (result unit string) "a second start keeps them" (Ok ())
    (Runtime_muse_home.prepare ~home with_xdg);
  let auth = Filename.concat home ".config/muse/auth.json" in
  Unix.unlink auth;
  Out_channel.with_open_bin auth (fun oc -> output_string oc "{}");
  check (result unit string) "an auth.json the host wrote as a file is linked again" (Ok ())
    (Runtime_muse_home.prepare ~home with_xdg);
  check (list (pair string string)) "and links to the operator's file" expected (placed ());
  let lock = Filename.concat home ".config/muse/.auth.json.lock" in
  Unix.unlink lock;
  Unix.mkdir lock 0o700;
  check bool "a folder where a link goes is refused" true
    (Result.is_error (Runtime_muse_home.prepare ~home with_xdg))
;;

(* A HOME made for one start would have muse unpack its own skills and
   plugins again, thousands of files, only for them to be deleted with it. *)
let test_muse_hosts_share_what_muse_unpacks () =
  let root = Filename.temp_dir "masc-muse-unpacked-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let config_dir = Filename.concat root "config/masc" in
  let made name =
    let home = Filename.concat root name in
    Unix.mkdir home 0o700;
    home
  in
  let share home = Runtime_muse_home.share_unpacked ~home ~config_dir in
  let skills home = Filename.concat home ".local/share/muse/skills/bundled" in
  let first = made "first" and second = made "second" in
  check (result unit string) "the first host shares" (Ok ()) (share first);
  check (result unit string) "a second start keeps its links" (Ok ()) (share first);
  check (result unit string) "and so does another host" (Ok ()) (share second);
  Out_channel.with_open_bin (Filename.concat (skills first) "SKILL.md") ignore;
  Fs_compat.remove_tree first;
  check (array string) "what the first unpacked outlives its HOME" [| "SKILL.md" |]
    (Sys.readdir (skills second));
  check int "in a folder of the user alone" 0o700
    ((Unix.stat (skills second)).Unix.st_perm land 0o777);
  let third = made "third" in
  Fs_compat.mkdir_p (skills third);
  check bool "a folder where a link goes is refused" true (Result.is_error (share third));
  let plugins home = Filename.concat home ".local/share/muse/plugins/cache/builtin" in
  let absent path =
    match Unix.lstat path with
    | (_ : Unix.stats) -> false
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  in
  (* Placing the second link is what fails here, after the first is in. *)
  check bool "and the link placed before it is gone" true (absent (plugins third));
  let fourth = made "fourth" in
  check (result unit string) "a host that shares" (Ok ()) (share fourth);
  (* The second shared folder is what cannot be used here. *)
  let shared_skills = Filename.concat config_dir "official-clients/muse-unpacked/skills" in
  Fs_compat.remove_tree shared_skills;
  Out_channel.with_open_bin shared_skills ignore;
  let fifth = made "fifth" in
  List.iter
    (fun home ->
       check bool "a shared folder that is a file is refused" true (Result.is_error (share home));
       check bool "without the plugins link" true (absent (plugins home));
       check bool "and without the skills link" true (absent (skills home)))
    [ fourth; fifth ]
;;

let test_muse_host_environment () =
  let env =
    Runtime_muse_home.host_environment
      ~home:"/keeper/home"
      [| "HOME=/Users/op"
       ; "PATH=/usr/bin"
       ; "XDG_CONFIG_HOME=/Users/op/.config"
       ; "XDG_DATA_HOME=/Users/op/.local/share"
       ; "XDG_STATE_HOME=/Users/op/.local/state"
       ; "CODEX_HOME=/Users/op/.codex"
       ; "CLAUDE_CONFIG_DIR=/Users/op/.claude"
       ; "TBH_USER_SKILLS_HOME=/Users/op/.agents/skills"
      |]
  in
  check (list string) "only PATH stays, and HOME is the host's"
    [ "PATH=/usr/bin"; "HOME=/keeper/home" ]
    (Array.to_list env)
;;

let test_muse_host_starts_in_the_home_it_is_given () =
  let cwd = Filename.temp_dir "masc-muse-home-start-" "" in
  let muse_home = Filename.temp_dir "masc-muse-keeper-home-" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree cwd;
      Fs_compat.remove_tree muse_home)
  @@ fun () ->
  let script = muse_stand_in_host ~dir:cwd and argv_file = Filename.concat cwd "argv" in
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  Eio.Switch.run @@ fun sw ->
  let config =
    { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd) with
      cli_path = script
    ; args = [ argv_file ]
    }
  in
  (match
     Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
       ~kept_home:muse_home ()
   with
   | Error err -> fail (Runtime_acp_client.error_to_string err)
   | Ok client -> Runtime_acp_client.close client);
  check (option string) "the host's HOME is the one it was given" (Some muse_home)
    (Yojson.Safe.from_file (argv_file ^ ".env")
     |> Yojson.Safe.Util.member "HOME"
     |> Yojson.Safe.Util.to_string_option);
  check bool "the sign-in link is in it" true
    ((Unix.lstat (Filename.concat muse_home ".config/muse/auth.json")).Unix.st_kind
     = Unix.S_LNK)
;;

(* Starts a stand-in host with no [muse_home] under [config_home], the user's
   config folder. The answer is the HOME made for it and where its two folders
   for what muse unpacks led. *)
let muse_host_given_no_home ?native_posture ~config_home () =
  with_variable "XDG_CONFIG_HOME" config_home @@ fun () ->
  let cwd = Filename.temp_dir "masc-muse-made-home-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) @@ fun () ->
  let script = muse_stand_in_host ~dir:cwd and argv_file = Filename.concat cwd "argv" in
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  let config =
    { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd) with
      cli_path = script
    ; args = [ argv_file ]
    }
  in
  Eio.Switch.run (fun sw ->
    match
      Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
        ?native_posture ()
    with
    | Error err -> fail (Runtime_acp_client.error_to_string err)
    | Ok client -> Runtime_acp_client.close client);
  let seen = Yojson.Safe.from_file (argv_file ^ ".env") in
  ( Yojson.Safe.Util.(member "HOME" seen |> to_string)
  , Yojson.Safe.Util.(member "unpacked" seen |> to_list |> List.map to_string_option) )
;;

let test_muse_host_given_no_home_leaves_only_what_muse_unpacked () =
  let config_home = Filename.temp_dir "masc-muse-config-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree config_home) @@ fun () ->
  let shared name = Filename.concat config_home ("masc/official-clients/muse-unpacked/" ^ name) in
  let home, unpacked = muse_host_given_no_home ~config_home () in
  check (list (option string)) "the host found the shared folders"
    [ Some (shared "skills"); Some (shared "plugins") ] unpacked;
  check bool "the HOME made for the host is gone" false (Sys.file_exists home);
  check bool "the shared skills folder stays" true (Sys.is_directory (shared "skills"));
  let _, unpacked =
    muse_host_given_no_home ~native_posture:Runtime_native_tools.Native_full ~config_home () in
  check (list (option string)) "a host whose tools write anywhere has its own copy"
    [ None; None ] unpacked
;;

(* Kimi Code and Mistral Vibe save their sessions in the folder a variable
   names. The stand-in writes down that folder, what it holds, and the
   variables that move Vibe's sessions elsewhere. *)
let home_a_host_was_given ~keeps_session ~root ~cwd driver variable =
  let seen = Filename.concat root "seen.json" and script = Filename.concat root "client" in
  Out_channel.with_open_bin script (fun out ->
    Printf.fprintf out
      {|#!/usr/bin/env python3
import json, os, sys
home = os.environ[%S]
def target(name):
    path = os.path.join(home, name)
    return os.readlink(path) if os.path.islink(path) else None
with open(%S, "w") as out:
    json.dump({"home": home, "entries": {name: target(name) for name in os.listdir(home)},
               "sessions": {name: value for name, value in os.environ.items()
                            if name.upper().startswith("VIBE_SESSION_LOGGING")}}, out)
for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {"protocolVersion": 1}}), flush=True)
|}
      variable seen);
  Unix.chmod script 0o700;
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  let config =
    { (Runtime_acp_client.default_config ~driver ~cwd) with cli_path = script }
  in
  Eio.Switch.run (fun sw ->
    match
      Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config ~keeps_session ()
    with
    | Error err -> fail (Runtime_acp_client.error_to_string err)
    | Ok client -> Runtime_acp_client.close client);
  let open Yojson.Safe.Util in
  let seen = Yojson.Safe.from_file seen in
  ( to_string (member "home" seen)
  , to_assoc (member "entries" seen)
    |> List.map (fun (name, target) -> name, to_string_option target)
    |> List.sort compare
  , to_assoc (member "sessions" seen)
    |> List.map (fun (name, value) -> name, to_string value)
    |> List.sort compare )
;;

let test_a_session_that_is_not_kept_ends_with_the_host () =
  (* An operator's own choice of Vibe's session folder, in any case of the
     name, would keep the session there. *)
  with_variable "VIBE_SESSION_LOGGING__SAVE_DIR" "/fixture/operator-sessions" @@ fun () ->
  with_variable "vibe_session_logging__enabled" "false" @@ fun () ->
  List.iter
    (fun (driver, variable, sign_in, folders, session) ->
       let root = Filename.temp_dir "masc-acp-private-home-" "" in
       Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
       let operator = Filename.concat root "operator" and cwd = Filename.concat root "work" in
       List.iter (fun folder -> Unix.mkdir folder 0o700) [ operator; cwd ];
       let kept_in folder = Filename.concat (Filename.concat operator folder) "kept" in
       List.iter
         (fun folder ->
            Unix.mkdir (Filename.concat operator folder) 0o700;
            Out_channel.with_open_bin (kept_in folder) ignore)
         folders;
       List.iter
         (fun name ->
            if not (List.mem name folders)
            then Out_channel.with_open_bin (Filename.concat operator name) ignore)
         (session :: sign_in);
       with_variable variable operator @@ fun () ->
       let given ~keeps_session = home_a_host_was_given ~keeps_session ~root ~cwd driver variable in
       let shared, _, _ = given ~keeps_session:true in
       check string (variable ^ " is the operator's for a Keeper's host") operator shared;
       let home, entries, sessions = given ~keeps_session:false in
       if driver = Runtime_acp_client.Mistral_vibe
       then
         check (list (pair string string)) "Vibe saves the session in the host's own folder"
           [ "VIBE_SESSION_LOGGING__ENABLED", "true"
           ; "VIBE_SESSION_LOGGING__SAVE_DIR", Filename.concat home "logs/session"
           ]
           sessions;
       check
         (list (pair string (option string)))
         (variable ^ " holds the sign-in and no session")
         (List.map (fun name -> name, Some (Filename.concat operator name)) sign_in
          |> List.sort compare)
         entries;
       check bool "the home is gone with the host" false (Sys.file_exists home);
       List.iter
         (fun name ->
            check bool (name ^ " stays with the operator") true
              (Sys.file_exists (Filename.concat operator name)))
         (session :: sign_in);
       List.iter
         (fun folder ->
            check bool (folder ^ " keeps what it holds") true (Sys.file_exists (kept_in folder)))
         folders)
    [ ( Runtime_acp_client.Kimi_code
      , "KIMI_CODE_HOME"
      , [ "config.toml"; "credentials"; "oauth"; "device_id" ]
      , [ "credentials"; "oauth" ]
      , "sessions" )
    ; ( Runtime_acp_client.Mistral_vibe
      , "VIBE_HOME"
      , [ "config.toml"; ".env"; "prompts" ]
      , [ "prompts" ]
      , "logs" )
    ]
;;

(* Vibe reads a leading [~] of its variable as HOME. Kimi takes it as it is,
   a folder named [~] where the host runs. *)
let test_the_folder_is_the_one_the_client_reads () =
  let folder client variable =
    Runtime_acp_home.folder ~env:[| variable ^ "=~/own"; "HOME=/fixture/home" |] client
    |> Result.to_option
  in
  check (option string) "Vibe" (Some "/fixture/home/own")
    (folder Runtime_acp_home.Mistral_vibe "VIBE_HOME");
  check (option string) "Kimi" None (folder Runtime_acp_home.Kimi_code "KIMI_CODE_HOME")
;;

(* A switch cancelled while the host's HOME is prepared forks no host, so there
   is none to wait for. The wait for a host to be reaped is longer than
   [no_wait_seconds]. *)
let test_a_start_on_a_cancelled_switch_waits_for_no_host () =
  let no_wait_seconds = 5.0 in
  let config_home = Filename.temp_dir "masc-muse-config-" "" in
  let cwd = Filename.temp_dir "masc-muse-cancelled-" "" in
  Fun.protect ~finally:(fun () -> List.iter Fs_compat.remove_tree [ config_home; cwd ])
  @@ fun () ->
  with_variable "XDG_CONFIG_HOME" config_home @@ fun () ->
  let config =
    { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd) with
      cli_path = muse_stand_in_host ~dir:cwd
    ; args = [ Filename.concat cwd "argv" ]
    }
  in
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  let host_events = ref 0 in
  let asked_at = Eio.Time.now clock in
  (match
     Eio.Switch.run @@ fun sw ->
     Eio.Fiber.both
       (fun () ->
          ignore
            (Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
               ~on_host_event:(fun _ -> incr host_events) ()))
       (fun () -> Eio.Switch.fail sw Exit)
   with
   | () -> fail "a start on a cancelled switch must not return"
   | exception Exit -> ());
  check int "no host began" 0 !host_events;
  check bool "and none was waited for" true (Eio.Time.now clock -. asked_at < no_wait_seconds)
;;

let test_muse_host_starts_where_nothing_can_be_shared () =
  let config_home = Filename.temp_dir "masc-muse-config-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree config_home) @@ fun () ->
  Fs_compat.mkdir_p (Filename.concat config_home "masc");
  Out_channel.with_open_bin (Filename.concat config_home "masc/official-clients") ignore;
  let home, unpacked = muse_host_given_no_home ~config_home () in
  check (list (option string)) "the host started and unpacks its own copy" [ None; None ] unpacked;
  check bool "the HOME made for the host is gone" false (Sys.file_exists home)
;;

let test_grok_home_environment () =
  let home_env ~env =
    Runtime_acp_client.For_testing.grok_home_environment ~env ~isolated_home:"/tmp/iso"
  in
  let own ~auth = Ok [ "HOME", "/tmp/iso"; "GROK_HOME", "/tmp/iso/.grok"; "GROK_AUTH_PATH", auth ] in
  check
    (result (list (pair string string)) string)
    "GROK_AUTH_PATH names the sign-in"
    (own ~auth:"/srv/auth.json")
    (home_env ~env:[| "HOME=/Users/op"; "GROK_HOME=/srv/grok"; "GROK_AUTH_PATH=/srv/auth.json" |]);
  check
    (result (list (pair string string)) string)
    "else the operator's GROK_HOME holds it"
    (own ~auth:"/srv/grok/auth.json")
    (home_env ~env:[| "HOME=/Users/op"; "GROK_HOME=/srv/grok" |]);
  check
    (result (list (pair string string)) string)
    "else the operator's ~/.grok"
    (own ~auth:"/Users/op/.grok/auth.json")
    (home_env ~env:[| "HOME=/Users/op" |]);
  check bool "a relative GROK_HOME is refused" true
    (Result.is_error (home_env ~env:[| "HOME=/Users/op"; "GROK_HOME=grok" |]));
  check bool "a relative GROK_AUTH_PATH is refused" true
    (Result.is_error (home_env ~env:[| "HOME=/Users/op"; "GROK_AUTH_PATH=auth.json" |]));
  check bool "none of the three is refused" true
    (Result.is_error (home_env ~env:[| "PATH=/usr/bin" |]))
;;

(* A Grok [use_tool] that MASC cannot read as an MCP call keeps no kind the
   host sent: a read kind would otherwise pass it at the read posture. *)
let test_grok_unread_use_tool_stays_unknown () =
  let classify json =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Runtime_acp_client.Grok_build
      (Yojson.Safe.from_string json)
  in
  let frame ~kind ~tool_name =
    Printf.sprintf
      {|{"toolCallId": "t", "title": "use_tool", "kind": %S,
         "rawInput": {"tool_name": %S, "tool_input": {}},
         "_meta": {"x.ai/tool": {"name": "use_tool"}}}|}
      kind tool_name
  in
  let is_unread = function
    | Runtime_acp_client.Native_tool { name = Some "use_tool"; kind = Some (Tool_unknown _); _ } -> true
    | Runtime_acp_client.Native_tool _
    | Runtime_acp_client.Mcp_tool _
    | Runtime_acp_client.Managed_mcp_schema_read _
    | Runtime_acp_client.Host_session_tool _ -> false
  in
  let read_kind = classify (frame ~kind:"read" ~tool_name:"other__write_file") in
  let bare = classify (frame ~kind:"other" ~tool_name:"probe_echo") in
  check bool "a read kind leaves it unread" true (is_unread read_kind);
  check bool "a name without a server leaves it unread" true (is_unread bare);
  let read_and_masc =
    Runtime_acp_client.Allow_read_and_masc_mcp
      { mcp_server_name = "masc_x"; allowed_tool_names = [ "keeper_memory_write" ]; read_roots = [] }
  in
  check bool "the read posture refuses it" false
    (Runtime_acp_client.should_allow_tool_call ~policy:read_and_masc read_kind);
  check bool "a qualified name with kind other is MASC's MCP call" true
    (match classify (frame ~kind:"other" ~tool_name:"masc_x__keeper_memory_write") with
     | Runtime_acp_client.Mcp_tool { server = Explicit_server "masc_x"; tool_name = "keeper_memory_write" } -> true
     | Runtime_acp_client.Mcp_tool _
     | Runtime_acp_client.Native_tool _
     | Runtime_acp_client.Managed_mcp_schema_read _
     | Runtime_acp_client.Host_session_tool _ -> false)
;;

let test_grok_prompt_usage_reads_the_turn_sum () =
  let usage =
    Yojson.Safe.from_string
      {|{"stopReason": "end_turn", "_meta": {"inputTokens": 34537, "outputTokens": 178,
         "usage": {"inputTokens": 95918, "outputTokens": 800, "totalTokens": 96718,
                   "cachedReadTokens": 89472, "cacheCreationTokens": 7,
                   "reasoningTokens": 663, "modelCalls": 3}}}|}
    |> Runtime_acp_client.For_testing.parse_grok_prompt_usage
  in
  check int "input is the turn's sum, not the last call" 95918 usage.input_tokens;
  check int "output" 800 usage.output_tokens;
  check (option int) "cached read" (Some 89472) usage.cached_read_tokens;
  check (option int) "cache creation" (Some 7) usage.cached_write_tokens;
  check int "reasoning" 663 usage.thought_tokens;
  check int "total" 96718 usage.total_tokens;
  let none =
    Runtime_acp_client.For_testing.parse_grok_prompt_usage
      (Yojson.Safe.from_string {|{"stopReason": "end_turn"}|})
  in
  check int "no _meta.usage reads as no counts" 0 none.total_tokens;
  (* #47538: a cache count [_meta.usage] leaves out stays unreported. *)
  let no_cache =
    Yojson.Safe.from_string
      {|{"stopReason": "end_turn", "_meta": {"usage": {"inputTokens": 10, "outputTokens": 2, "totalTokens": 12}}}|}
    |> Runtime_acp_client.For_testing.parse_grok_prompt_usage
  in
  check int "the counts it sent" 10 no_cache.input_tokens;
  check (option int) "absent cachedReadTokens stays unreported" None no_cache.cached_read_tokens;
  check (option int) "absent cacheCreationTokens stays unreported" None
    no_cache.cached_write_tokens
;;

(* End-to-end mock of Grok Build's frames (grok 1.0.92, 2026-11-30): MCP
   calls arrive as the native [use_tool], named in [_meta."x.ai/tool"], whose
   later frames add a [variant] tag to [rawInput]. The host is spawned with
   its own HOME and Grok home, the operator's sign-in file and no
   XAI_API_KEY. *)
(* RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.3: under read a
   native read or search is allowed only when every path it names resolves
   inside one of the policy's folders. Frames are shaped like Grok's
   [read_file] in its session record (grok 1.0.92): an absolute
   [target_file] in [rawInput] and the same path in [locations]. *)
let test_read_policy_reads_only_inside_its_folders () =
  let tmp = Filename.temp_dir "acp-read-roots-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> rm_rf tmp) @@ fun () ->
  let dir name =
    let path = Filename.concat tmp name in
    Unix.mkdir path 0o700;
    path
  in
  let file path =
    Out_channel.with_open_text path (fun oc -> output_string oc "x");
    path
  in
  let keeper = dir "keeper" in
  let sibling = dir "keeper2" in
  let declared = dir "declared" in
  let outside = dir "outside" in
  let inside_file = file (Filename.concat keeper "notes.txt") in
  ignore (dir "keeper/sub" : string);
  let sibling_file = file (Filename.concat sibling "secret.txt") in
  let declared_file = file (Filename.concat declared "skill.md") in
  let secret = file (Filename.concat outside "secret.txt") in
  let link = Filename.concat keeper "link.txt" in
  Unix.symlink secret link;
  let root path =
    match Runtime_acp_client.read_root_of_dir path with
    | Ok root -> root
    | Error detail -> fail detail
  in
  let policy =
    Runtime_acp_client.Allow_read_and_masc_mcp
      { mcp_server_name = "masc_x"
      ; allowed_tool_names = []
      ; read_roots = [ root keeper; root declared ]
      }
  in
  let frame ?(kind = "read") ?locations raw_input =
    `Assoc
      ([ "toolCallId", `String "read-1"
       ; "title", `String "read_file"
       ; "kind", `String kind
       ; "_meta", `Assoc [ "x.ai/tool", `Assoc [ "name", `String "read_file" ] ]
       ]
       @ (match raw_input with
          | None -> []
          | Some fields -> [ "rawInput", `Assoc fields ])
       @
       match locations with
       | None -> []
       | Some paths -> [ "locations", `List (List.map (fun p -> `Assoc [ "path", `String p ]) paths) ])
  in
  let reads ?kind ?locations path =
    frame ?kind ?locations
      (Some [ "variant", `String "ReadFile"; "target_file", `String path ])
  in
  let allowed json =
    Runtime_acp_client.should_allow_tool_call ~policy
      (Runtime_acp_client.For_testing.classify_tool_call_json
         ~driver:Runtime_acp_client.Grok_build ~mcp_server_name:"masc_x" json)
  in
  check bool "a file in the Keeper's folder" true
    (allowed (reads ~locations:[ inside_file ] inside_file));
  check bool "a file in a declared folder" true (allowed (reads declared_file));
  check bool "a search of the Keeper's folder itself" true
    (allowed (reads ~kind:"search" keeper));
  check bool "a [..] that stays inside" true
    (allowed (reads (Filename.concat keeper "sub/../notes.txt")));
  check bool "a file outside" false (allowed (reads secret));
  check bool "a file in a sibling folder with the same prefix" false
    (allowed (reads sibling_file));
  check bool "a link inside that leads outside" false (allowed (reads link));
  check bool "a [..] that leads outside" false
    (allowed (reads (Filename.concat keeper "../outside/secret.txt")));
  check bool "a relative path" false (allowed (reads "notes.txt"));
  check bool "an empty path" false (allowed (reads ""));
  check bool "a path that does not resolve" false
    (allowed (reads (Filename.concat keeper "missing.txt")));
  check bool "a read that names no path" false (allowed (frame None));
  check bool "locations inside, input outside" false
    (allowed (reads ~locations:[ inside_file ] secret));
  check bool "input inside, locations outside" false
    (allowed (reads ~locations:[ secret ] inside_file));
  check bool "an input with no path key, locations inside" false
    (allowed
       (frame ~kind:"search" ~locations:[ keeper ]
          (Some [ "variant", `String "Search"; "backend", `Bool true ])));
  check bool "a think call names no path and reads nothing" true
    (allowed (frame ~kind:"think" None));
  check bool "an edit inside is not a read" false
    (allowed (reads ~kind:"edit" inside_file));
  (match Runtime_acp_client.read_root_of_dir "keeper" with
   | Ok _ -> fail "a relative folder became a read root"
   | Error _ -> ());
  match Runtime_acp_client.read_root_of_dir inside_file with
  | Ok _ -> fail "a file became a read root"
  | Error _ -> ()
;;

let test_grok_build_use_tool_permissions_home_and_usage () =
  let tmp = Filename.temp_dir "acp-grok-perm-" "" in
  let mock_script = Filename.concat tmp "mock_grok.py" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.json" in
  let env_log_file = Filename.concat tmp "child_env.json" in
  let bridge = Runtime_acp_client.bridge_server_name Runtime_acp_client.Grok_build ~owner:"keeper-a" in
  (* The fixture observes every entry in the fresh HOME. Disable bytecode
     caching before Python starts so macOS does not add Library/Caches. *)
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env -S python3 -B
import json, os, sys

BRIDGE = %S
with open(%S, "w") as f:
    home = os.environ.get("HOME", "")
    json.dump({"home": home, "home_is_dir": os.path.isdir(home),
               "home_entries": sorted(os.listdir(home)) if os.path.isdir(home) else None,
               "argv": sys.argv[1:],
               "subagents": os.environ.get("GROK_SUBAGENTS"),
               "grok_home": os.environ.get("GROK_HOME"),
               "grok_auth_path": os.environ.get("GROK_AUTH_PATH"),
               "has_xai_key": "XAI_API_KEY" in os.environ}, f)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def meta(name):
    return {"x.ai/tool": {"version": 1, "name": name, "namespace": "grok_build"}}

def update(u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-grok", "update": u}})

def ask(rid, tool_call):
    send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission", "params": {
        "sessionId": "sess-grok", "toolCall": tool_call, "options": [
            {"optionId": "always-allow", "kind": "allow_always"},
            {"optionId": "allow-once", "kind": "allow_once"},
            {"optionId": "reject-once", "kind": "reject_once"}]}})

def use_tool(rid, call_id, first_name, later_name, title=None, with_meta=True):
    m = meta("use_tool") if with_meta else None
    first = {"sessionUpdate": "tool_call", "toolCallId": call_id, "title": "use_tool",
             "rawInput": {"tool_name": first_name, "tool_input": {}}}
    later = {"toolCallId": call_id, "kind": "other", "title": title or later_name,
             "rawInput": {"variant": "UseTool", "tool_name": later_name, "tool_input": {}}}
    if m:
        first["_meta"] = m
        later["_meta"] = m
    update(first)
    update(dict(later, sessionUpdate="tool_call_update"))
    ask(rid, later)

perm_outcomes = {}
pending_prompt_id = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1, "agentCapabilities": {"loadSession": True}}})
        elif m == "session/new":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "sess-grok"}})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # 1. MASC's own tool through use_tool -> allow
            use_tool(2001, "tc-1", BRIDGE + "__keeper_memory_write", BRIDGE + "__keeper_memory_write")
            # 2. The same tool on another server -> reject
            use_tool(2002, "tc-2", "other_srv__keeper_memory_write", "other_srv__keeper_memory_write")
            # 3. Native write (kind edit) under read posture -> reject
            update({"sessionUpdate": "tool_call", "toolCallId": "tc-3", "title": "write",
                    "rawInput": {"file_path": "/tmp/x", "content": "hi"}, "_meta": meta("write")})
            ask(2003, {"toolCallId": "tc-3", "kind": "edit", "title": "Write `/tmp/x`",
                       "rawInput": {"variant": "Write", "file_path": "/tmp/x", "content": "hi"},
                       "_meta": meta("write")})
            # 4. A permission frame whose title names another tool than rawInput -> reject
            ask(2004, {"toolCallId": "tc-4", "kind": "other", "title": BRIDGE + "__secret_tool",
                       "rawInput": {"variant": "UseTool", "tool_name": BRIDGE + "__keeper_memory_write",
                                    "tool_input": {}}, "_meta": meta("use_tool")})
            # 5. use_tool without the host's _meta name -> native use_tool -> reject
            use_tool(2005, "tc-5", BRIDGE + "__keeper_memory_write", BRIDGE + "__keeper_memory_write",
                     with_meta=False)
            # 6. Native read_file (kind read) of a file in the Keeper's folder -> allow
            own = os.path.realpath(__file__)
            ask(2006, {"toolCallId": "tc-6", "kind": "read", "title": "Read `" + own + "`",
                       "rawInput": {"variant": "ReadFile", "target_file": own},
                       "locations": [{"path": own}], "_meta": meta("read_file")})
            # 7. Frames that disagree on the tool beyond the variant tag -> reject
            use_tool(2007, "tc-7", BRIDGE + "__keeper_memory_write", BRIDGE + "__secret_tool")
            # 8. The host's plan list -> allow
            update({"sessionUpdate": "tool_call", "toolCallId": "tc-8", "title": "todo_write",
                    "rawInput": {"todos": []}, "_meta": meta("todo_write")})
            ask(2008, {"toolCallId": "tc-8", "kind": "think", "title": "todo_write",
                       "rawInput": {"variant": "TodoWrite", "todos": []}, "_meta": meta("todo_write")})
            # 9. The host's MCP tool search -> allow
            ask(2009, {"toolCallId": "tc-9", "kind": "other", "title": "search_tool",
                       "rawInput": {"variant": "SearchTool", "query": "memory"},
                       "_meta": meta("search_tool")})
            # 10. A lone permission frame for MASC's tool with no _meta at all -> reject
            ask(2010, {"toolCallId": "tc-10", "kind": "other", "title": "use_tool",
                       "rawInput": {"tool_name": BRIDGE + "__keeper_memory_write", "tool_input": {}}})
            # 11. Native read_file outside the Keeper's folder -> reject
            ask(2011, {"toolCallId": "tc-11", "kind": "read", "title": "Read `/etc/hosts`",
                       "rawInput": {"variant": "ReadFile", "target_file": "/etc/hosts"},
                       "locations": [{"path": "/etc/hosts"}], "_meta": meta("read_file")})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-grok",
                  "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "done"}}}})
    else:
        rid = msg.get("id")
        if rid in (2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010, 2011):
            perm_outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(perm_outcomes) == 11 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(perm_outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {
                    "stopReason": "end_turn",
                    "_meta": {"inputTokens": 30, "outputTokens": 3,
                              "usage": {"inputTokens": 95918, "outputTokens": 800, "totalTokens": 96718,
                                        "cachedReadTokens": 89472, "cacheCreationTokens": 0,
                                        "reasoningTokens": 663}}}})
                pending_prompt_id = None
|}
      bridge
      env_log_file
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Unix.chmod mock_script 0o755;
  let expected_auth_path =
    let non_blank name =
      match Sys.getenv_opt name with
      | Some value when String.trim value <> "" -> Some value
      | Some _ | None -> None
    in
    match non_blank "GROK_AUTH_PATH", non_blank "GROK_HOME", non_blank "HOME" with
    | Some path, _, _ -> path
    | None, Some grok_home, _ -> Filename.concat grok_home "auth.json"
    | None, None, Some home -> Filename.concat (Filename.concat home ".grok") "auth.json"
    | None, None, None -> fail "the test needs GROK_AUTH_PATH, GROK_HOME or HOME"
  in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Grok_build ~cwd:tmp) with
          cli_path = mock_script
        ; args = [ "agent"; "stdio" ]
        }
      in
      let child_home =
        Eio.Switch.run (fun sw ->
          let client =
            match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
            let sess =
              match Runtime_acp_client.new_session client ~cwd:tmp () with
              | Ok s -> s
              | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
            in
            let policy =
              Runtime_acp_client.Allow_read_and_masc_mcp
                { mcp_server_name = bridge
                ; allowed_tool_names = [ "keeper_memory_write" ]
                ; read_roots =
                    (match Runtime_acp_client.read_root_of_dir tmp with
                     | Ok root -> [ root ]
                     | Error detail -> fail detail)
                }
            in
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:sess.session_id
                 ~blocks:[ Runtime_acp_client.Text_block "save note" ]
                 ~permission_policy:policy
                 ()
             with
             | Ok r ->
               check string "prompt reply" "done" r.text;
               let usage : Runtime_acp_client.usage = r.usage in
               check int "turn input from _meta.usage" 95918 usage.input_tokens;
               check int "turn output from _meta.usage" 800 usage.output_tokens;
               check int "turn reasoning from _meta.usage" 663 usage.thought_tokens
             | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err));
            let outcomes = Yojson.Safe.from_file perm_log_file in
            let option_of id =
              Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
            in
            check string "MASC tool through use_tool allowed" "allow-once" (option_of "2001");
            check string "another server's tool through use_tool rejected" "reject-once"
              (option_of "2002");
            check string "native write rejected at read" "reject-once" (option_of "2003");
            check string "a title naming another tool than rawInput rejected" "reject-once"
              (option_of "2004");
            check string "use_tool without the host's _meta name rejected" "reject-once"
              (option_of "2005");
            check string "native read_file in the Keeper's folder allowed at read" "allow-once"
              (option_of "2006");
            check string "frames naming two tools rejected" "reject-once" (option_of "2007");
            check string "the host's plan list allowed" "allow-once" (option_of "2008");
            check string "the host's MCP tool search allowed" "allow-once" (option_of "2009");
            check string "a lone frame without the host's _meta name rejected" "reject-once"
              (option_of "2010");
            check string "native read_file outside the Keeper's folder rejected at read"
              "reject-once" (option_of "2011");
            let child = Yojson.Safe.from_file env_log_file in
            let open Yojson.Safe.Util in
            let home = child |> member "home" |> to_string in
            check bool "the host gets a HOME other than the operator's" true
              (Some home <> Sys.getenv_opt "HOME");
            check bool "the host's HOME is a folder" true (child |> member "home_is_dir" |> to_bool);
            check (list string) "the host's HOME holds only what MASC wrote"
              [ ".claude"; Runtime_grok_home.grok_home_directory; Runtime_grok_home.agent_profile_file ]
              (child |> member "home_entries" |> to_list |> List.map to_string);
            check (list string) "the argv names MASC's profile after the agent subcommand"
              [ "agent"
              ; "--no-leader"
              ; "--agent-profile"
              ; Filename.concat home Runtime_grok_home.agent_profile_file
              ; "stdio"
              ]
              (child |> member "argv" |> to_list |> List.map to_string);
            check (option string) "subagents are off" (Some "0")
              (child |> member "subagents" |> to_string_option);
            check (option string) "the host's Grok home is inside its own HOME"
              (Some (Filename.concat home Runtime_grok_home.grok_home_directory))
              (child |> member "grok_home" |> to_string_option);
            check (option string) "the host shares only the operator's sign-in file"
              (Some expected_auth_path) (child |> member "grok_auth_path" |> to_string_option);
            check bool "XAI_API_KEY never reaches the host" false
              (child |> member "has_xai_key" |> to_bool);
            home))
      in
      check bool "the host's HOME is removed with the host" false (Sys.file_exists child_home)))
;;

(* [Allow_host_image_generation] admits the host's own image tool and nothing
   else: no other native tool, no MCP tool, no call whose frames conflict. *)
let test_host_image_generation_policy () =
  let allowed identity =
    Runtime_acp_client.should_allow_tool_call
      ~policy:Runtime_acp_client.Allow_host_image_generation
      identity
  in
  let native ?kind name : Runtime_acp_client.tool_call_identity =
    Native_tool { name; kind; read_paths = None }
  in
  check bool "image_gen with kind other" true
    (allowed (native ~kind:Runtime_acp_client.Tool_other (Some "image_gen")));
  check bool "image_gen with no kind" true (allowed (native (Some "image_gen")));
  check bool "generate_image with kind other" true
    (allowed (native ~kind:Runtime_acp_client.Tool_other (Some "generate_image")));
  check bool "image_gen that runs a command" false
    (allowed (native ~kind:Runtime_acp_client.Tool_execute (Some "image_gen")));
  check bool "image_gen that edits" false
    (allowed (native ~kind:Runtime_acp_client.Tool_edit (Some "image_gen")));
  check bool "image_gen whose frames conflict" false
    (allowed (native ~kind:(Runtime_acp_client.Tool_unknown "conflict:identity") (Some "image_gen")));
  check bool "a write" false (allowed (native ~kind:Runtime_acp_client.Tool_other (Some "write")));
  check bool "a read" false (allowed (native ~kind:Runtime_acp_client.Tool_read (Some "read_file")));
  check bool "a nameless call" false (allowed (native ~kind:Runtime_acp_client.Tool_other None));
  check bool "an MCP tool named image_gen" false
    (allowed
       (Mcp_tool { server = Runtime_acp_client.Explicit_server "masc"; tool_name = "image_gen" }));
  check bool "the host's plan list" false
    (allowed (Host_session_tool { tool = Runtime_acp_client.Plan_list; name = None }));
  check bool "the host's MCP tool search" false
    (allowed (Host_session_tool { tool = Runtime_acp_client.Mcp_tool_search; name = None }))
;;

let test_image_update_keeps_distinct_media () =
  let image mime data =
    `Assoc [ "type", `String "image"; "mimeType", `String mime
           ; "data", `String data ]
  in
  let mime = "image/x-example" in
  let second_mime = mime ^ "\000a" in
  let first = image mime "YQBi" and second = image second_mime "Yg==" in
  let meta = `Assoc [ "version", `Int 1; "name", `String "image_gen"
                    ; "kind", `String "image_gen"; "namespace", `String "grok_build" ] in
  let update =
    `Assoc [ "sessionUpdate", `String "tool_call_update"; "toolCallId", `String "tc-media"
           ; "title", `String "image_gen"; "kind", `String "other"
           ; "_meta", `Assoc [ "x.ai/tool", meta ]; "content", `List [ first; second; first ] ]
  in
  match Runtime_acp_client.For_testing.parse_session_update ~driver:Grok_build update with
  | Some (Tool_call_updated { media_outputs; _ } as event) ->
    let observed =
      List.map (fun (m : Runtime_acp_client.media_output) -> m.mime_type, m.data_bytes, m.tool_call_id)
        media_outputs
    in
    check (list (triple string string (option string))) "first observation of each exact pair"
      [ mime, "a\000b", Some "tc-media"; second_mime, "b", Some "tc-media" ] observed;
    let streamed = ref [] in
    let on_acp_event, _, _, _, _ =
      Keeper_acp_runtime.For_testing.project_stream_for_testing
        ~on_event:(fun event ->
          match[@warning "-4"] event with
          | Agent_core.Types.ContentBlockDelta { delta = MediaDelta { media_type; source }; _ } ->
            streamed := (media_type, source) :: !streamed
          | _ -> ())
        ~driver:Grok_build ~mcp_server_name:(bridge_name_of Grok_build)
        ~model:"fixture" ~session_id:"sess-media" ~turn_count:1
        ~native_posture:Runtime_native_tools.Native_none ~allowed_tool_names:[] ()
    in
    on_acp_event event;
    on_acp_event event;
    let source = testable Llm_provider.Types.pp_media_source ( = ) in
    check (list (pair string source)) "live images after replaying the update"
      [ mime, Base64 "YQBi"; second_mime, Base64 "Yg==" ] (List.rev !streamed)
  | None
  | Some (Text_delta _ | Media_output _ | Thought_delta _ | Tool_call_started _
         | Usage_updated _ | Mode_updated _ | Config_options_updated _) ->
    fail "expected a tool-call update with two media outputs"
;;

let test_host_saved_image_path () =
  let path json = Runtime_acp_client.For_testing.host_saved_image_path (Yojson.Safe.from_string json) in
  check (option string) "ImageGen rawOutput" (Some "/g/sessions/c/s/images/a.jpg")
    (path {|{"type": "ImageGen", "path": "/g/sessions/c/s/images/a.jpg", "filename": "a.jpg", "session_folder": "images"}|});
  check (option string) "another rawOutput type" None
    (path {|{"type": "ReadFile", "path": "/g/sessions/c/s/images/a.jpg"}|});
  check (option string) "an empty path" None (path {|{"type": "ImageGen", "path": " "}|});
  check (option string) "no type" None (path {|{"path": "/g/a.jpg"}|})
;;

let png_bytes = "\x89PNG\r\n\x1a\n" ^ String.make 24 '\x00'

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

(* The picture is read only from [<root>/<one folder>/<session>/images/],
   after links are resolved, and only when its bytes read as an image. *)
let test_read_host_saved_image () =
  let tmp = Filename.temp_dir "acp-grok-image-" "" in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    let root = Filename.concat tmp "sessions" in
    let images = Filename.concat (Filename.concat (Filename.concat root "%2Fwork") "sess-1") "images" in
    List.iter
      (fun d -> Unix.mkdir d 0o700)
      [ root
      ; Filename.dirname (Filename.dirname images)
      ; Filename.dirname images
      ; images
      ];
    let read ?(session_id = "sess-1") path =
      Runtime_acp_client.For_testing.read_host_saved_image
        ~sessions_root:root
        ~session_id
        ~tool_call_id:"tc-1"
        path
    in
    let good = Filename.concat images "a.png" in
    write_file good png_bytes;
    (match read good with
     | Ok media ->
       check string "mime from the bytes" "image/png" media.mime_type;
       check string "bytes" png_bytes media.data_bytes;
       check (option string) "tool call id" (Some "tc-1") media.tool_call_id
     | Error reason -> failf "the session's picture was refused: %s" reason);
    check bool "another session's folder" true (Result.is_error (read ~session_id:"sess-2" good));
    let outside = Filename.concat tmp "outside.png" in
    write_file outside png_bytes;
    check bool "a file outside the sessions folder" true (Result.is_error (read outside));
    let link = Filename.concat images "link.png" in
    Unix.symlink outside link;
    check bool "a link that leads out of the images folder" true (Result.is_error (read link));
    let text = Filename.concat images "notes.png" in
    write_file text "not an image";
    check bool "bytes that are not an image" true (Result.is_error (read text));
    let dir = Filename.concat images "folder.png" in
    Unix.mkdir dir 0o700;
    check bool "a folder" true (Result.is_error (read dir));
    let fifo = Filename.concat images "pipe.png" in
    Unix.mkfifo fifo 0o600;
    check bool "a FIFO, refused without waiting for a writer" true (Result.is_error (read fifo));
    check bool "a relative path" true (Result.is_error (read "images/a.png"));
    check bool "a missing file" true (Result.is_error (read (Filename.concat images "gone.png"))))
;;

(* End-to-end mock of Grok Build's /imagine (grok 1.0.92, 2026-11-30): the
   host asks before [image_gen], saves the picture under
   [$GROK_HOME/sessions/<cwd>/<session>/images/] and answers with its path
   only. Under [Allow_host_image_generation] the client allows the image tool,
   refuses a write and an MCP call, and returns the saved file as media once,
   though its update repeats; a path outside the session's images folder and
   a link out of it are not read. [$GROK_HOME] is the host's own, inside its
   [HOME], and goes with the host. *)
let test_grok_build_image_gen_file_becomes_media () =
  let tmp = Filename.temp_dir "acp-grok-imagine-" "" in
  let mock_script = Filename.concat tmp "mock_grok.py" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.json" in
  let profile_copy = Filename.concat tmp "profile_seen.md" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, os, sys, urllib.parse

PNG = b"\x89PNG\r\n\x1a\n" + bytes(24)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def meta(name):
    return {"x.ai/tool": {"version": 1, "name": name, "kind": name, "namespace": "grok_build"}}

def update(u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-grok", "update": u}})

def ask(rid, tool_call):
    send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission", "params": {
        "sessionId": "sess-grok", "toolCall": tool_call, "options": [
            {"optionId": "allow-once", "kind": "allow_once"},
            {"optionId": "reject-once", "kind": "reject_once"}]}})

def image_gen(rid, call_id, filename):
    raw = {"prompt": "a blue glass sphere", "aspect_ratio": "1:1", "filename": filename}
    update({"sessionUpdate": "tool_call", "toolCallId": call_id, "title": "image_gen",
            "rawInput": raw, "_meta": meta("image_gen")})
    later = {"toolCallId": call_id, "kind": "other", "title": "imagine: a blue glass sphere",
             "locations": [], "rawInput": dict(raw, variant="ImageGen"), "_meta": meta("image_gen")}
    update(dict(later, sessionUpdate="tool_call_update"))
    ask(rid, later)

def saved(call_id, path):
    update({"sessionUpdate": "tool_call_update", "toolCallId": call_id, "status": "completed",
            "content": [{"type": "content", "content": {"type": "text", "text": json.dumps(
                {"path": path, "message": "Do not re-display it"})}}],
            "rawOutput": {"type": "ImageGen", "path": path, "filename": os.path.basename(path),
                          "session_folder": "images"}})

grok_home = os.environ["GROK_HOME"]
with open(sys.argv[sys.argv.index("--agent-profile") + 1]) as src, open(%S, "w") as dst:
    dst.write(src.read())
cwd = None
outcomes = {}
pending_prompt_id = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
        elif m == "session/new":
            cwd = msg["params"]["cwd"]
            send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "sess-grok"}})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # 1. The host's image tool -> allow
            image_gen(3001, "tc-img", "sphere.png")
            # 2. A write -> reject
            ask(3002, {"toolCallId": "tc-write", "kind": "edit", "title": "Write `/tmp/x`",
                       "rawInput": {"variant": "Write", "file_path": "/tmp/x", "content": "hi"},
                       "_meta": meta("write")})
            # 3. An MCP call through use_tool -> reject
            ask(3003, {"toolCallId": "tc-mcp", "kind": "other", "title": "masc_x__keeper_memory_write",
                       "rawInput": {"variant": "UseTool", "tool_name": "masc_x__keeper_memory_write",
                                    "tool_input": {}}, "_meta": meta("use_tool")})
    else:
        rid = msg.get("id")
        if rid in (3001, 3002, 3003):
            outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(outcomes) == 3 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(dict(outcomes, grok_home=grok_home), f)
                session_dir = os.path.join(grok_home, "sessions", urllib.parse.quote(cwd, safe=""), "sess-grok")
                images = os.path.join(session_dir, "images")
                os.makedirs(images)
                if outcomes["3001"].get("optionId") == "allow-once":
                    path = os.path.join(images, "sphere.png")
                    with open(path, "wb") as f:
                        f.write(PNG)
                    saved("tc-img", path)
                    saved("tc-img", path)
                # Not in the session's images folder -> not read
                outside = os.path.join(session_dir, "elsewhere.png")
                with open(outside, "wb") as f:
                    f.write(PNG + b"outside")
                image_gen(3004, "tc-outside", "elsewhere.png")
                saved("tc-outside", outside)
                # A link in the images folder that leads out of it -> not read
                link = os.path.join(images, "link.png")
                os.symlink(outside, link)
                update({"sessionUpdate": "tool_call", "toolCallId": "tc-link", "title": "image_gen",
                        "rawInput": {"prompt": "a link", "filename": "link.png"}, "_meta": meta("image_gen")})
                saved("tc-link", link)
                update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "done"}})
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {"stopReason": "end_turn"}})
                pending_prompt_id = None
|}
      profile_copy
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Unix.chmod mock_script 0o755;
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    let host_grok_home =
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr =
          Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
        in
        let cfg =
          { (Runtime_acp_client.default_config ~driver:Grok_build ~cwd:tmp) with
            cli_path = mock_script
          ; args = [ "agent"; "stdio" ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match
              Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg
                ~grok_host_use:Runtime_grok_home.Image_generation ()
            with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
            let sess =
              match Runtime_acp_client.new_session client ~cwd:tmp () with
              | Ok s -> s
              | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
            in
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:sess.session_id
                 ~blocks:[ Runtime_acp_client.Text_block "Generate the requested image." ]
                 ~permission_policy:Runtime_acp_client.Allow_host_image_generation
                 ()
             with
             | Ok r ->
               check string "prompt reply" "done" r.text;
               (match r.media_outputs with
                | [ media ] ->
                  check string "the saved picture's type" "image/png" media.mime_type;
                  check string "the saved picture's bytes" png_bytes media.data_bytes;
                  check (option string) "the image tool's call" (Some "tc-img") media.tool_call_id
                | other -> failf "expected the one saved picture, got %d" (List.length other))
             | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err));
            let outcomes = Yojson.Safe.from_file perm_log_file in
            let option_of id =
              Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
            in
            check string "the host's image tool allowed" "allow-once" (option_of "3001");
            check string "a write refused" "reject-once" (option_of "3002");
            check string "an MCP call refused" "reject-once" (option_of "3003");
            let host_grok_home = Yojson.Safe.Util.(outcomes |> member "grok_home" |> to_string) in
            check string "the picture was saved in the host's own Grok home"
              Runtime_grok_home.grok_home_directory (Filename.basename host_grok_home);
            host_grok_home)))
    in
    check bool "the host's Grok home goes with the host" false (Sys.file_exists host_grok_home);
    check string "an image run's profile offers the host's image tool alone"
      (Runtime_grok_home.agent_profile Runtime_grok_home.Image_generation)
      (In_channel.with_open_text profile_copy In_channel.input_all))
;;

let test_layer3_policy_mode_redaction_and_oauth_security () =
  let tmp = Filename.temp_dir ~perms:0o700 "masc-acp-l3-" "" in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    let canonical_tmp = Unix.realpath tmp in
    let iso_cwd = Filename.concat canonical_tmp "iso-cwd" in
    let gemini_dir = Filename.concat canonical_tmp "gemini-dir" in
    Unix.mkdir iso_cwd 0o700;
    Unix.mkdir gemini_dir 0o700;
    (* 1. Antigravity policy with deny_read_roots + deny_writes_and_commands *)
    (match
       Runtime_antigravity_policy.acp_settings_json
         ~mcp_server_name:"masc"
         ~deny_read_roots:[ iso_cwd ]
         ~deny_writes_and_commands:true
         ~gemini_dir
         ()
     with
     | Error err ->
       failf "acp_settings_json failed: %s" (Runtime_antigravity_policy.error_to_string err)
     | Ok json ->
       let open Yojson.Safe.Util in
       let deny = json |> member "permissions" |> member "deny" |> to_list |> List.map to_string in
       check bool "denies iso_cwd reads" true (List.mem ("read_file(" ^ iso_cwd ^ ")") deny);
       check bool "denies write_file(*)" true (List.mem "write_file(*)" deny);
       check bool "denies command(*)" true (List.mem "command(*)" deny));
    (* Reject deny_read_root that shadows gemini_dir or uses dot segments *)
    check bool "rejects deny_read_root containing gemini_dir" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json
            ~mcp_server_name:"masc"
            ~deny_read_roots:[ canonical_tmp ]
            ~deny_writes_and_commands:true
            ~gemini_dir
            ()));
    check bool "rejects deny_read_root with /. dot segment" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json
            ~mcp_server_name:"masc"
            ~deny_read_roots:[ "/." ]
            ~deny_writes_and_commands:true
            ~gemini_dir
            ()));
    check bool "rejects deny_read_root with .. traversal segment" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json
            ~mcp_server_name:"masc"
            ~deny_read_roots:[ "/tmp/sub/../.." ]
            ~deny_writes_and_commands:true
            ~gemini_dir
            ()));
    (* 2. Posture-bounded resolve_mode_for_posture prevents escalation *)
    check string "Antigravity Native_none clamps auto to default" "default"
      (Runtime_acp_client.resolve_mode_for_posture
         ~driver:Antigravity
         ~posture:Runtime_native_tools.Native_none
         ~configured_mode:(Some "auto"));
    check string "Kimi Native_none clamps yolo to default" "default"
      (Runtime_acp_client.resolve_mode_for_posture
         ~driver:Kimi_code
         ~posture:Runtime_native_tools.Native_none
         ~configured_mode:(Some "yolo"));
    check string "Kimi Native_read permits default" "default"
      (Runtime_acp_client.resolve_mode_for_posture
         ~driver:Kimi_code
         ~posture:Runtime_native_tools.Native_read
         ~configured_mode:(Some "default"));
    check string "Kimi Native_read clamps yolo to plan" "plan"
      (Runtime_acp_client.resolve_mode_for_posture
         ~driver:Kimi_code
         ~posture:Runtime_native_tools.Native_read
         ~configured_mode:(Some "yolo"));
    check string "Vibe Native_none clamps auto-approve to ask" "ask"
      (Runtime_acp_client.resolve_mode_for_posture
         ~driver:Mistral_vibe
         ~posture:Runtime_native_tools.Native_none
         ~configured_mode:(Some "auto-approve"));
    check string "Vibe Native_full accepts custom mode" "custom-full"
      (Runtime_acp_client.resolve_mode_for_posture
         ~driver:Mistral_vibe
         ~posture:Runtime_native_tools.Native_full
         ~configured_mode:(Some "custom-full"));
    (* 3. Kimi --skills-dir suppressed under Native_none *)
    let kimi_cfg =
      { (Runtime_acp_client.default_config ~driver:Kimi_code ~cwd:iso_cwd) with
        skills_dirs = [ iso_cwd ]
      }
    in
    let argv_none =
      Runtime_acp_client.For_testing.build_argv
        ~native_posture:Runtime_native_tools.Native_none
        kimi_cfg
        ~gemini_dir:None
    in
    let argv_read =
      Runtime_acp_client.For_testing.build_argv
        ~native_posture:Runtime_native_tools.Native_read
        kimi_cfg
        ~gemini_dir:None
    in
    check bool "Kimi suppresses --skills-dir under Native_none" false
      (List.mem "--skills-dir" argv_none);
    check bool "Kimi keeps --skills-dir under Native_read" true
      (List.mem "--skills-dir" argv_read);
    (* Antigravity clamps --dangerously-skip-permissions under Native_none & Native_read *)
    let agy_skip_cfg =
      { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:iso_cwd) with
        dangerously_skip_permissions = true
      }
    in
    check bool "Antigravity clamps skip-permissions under Native_none" false
      (List.mem "--dangerously-skip-permissions"
         (Runtime_acp_client.For_testing.build_argv
            ~native_posture:Runtime_native_tools.Native_none
            agy_skip_cfg
            ~gemini_dir:None));
    check bool "Antigravity clamps skip-permissions under Native_read" false
      (List.mem "--dangerously-skip-permissions"
         (Runtime_acp_client.For_testing.build_argv
            ~native_posture:Runtime_native_tools.Native_read
            agy_skip_cfg
            ~gemini_dir:None));
    check bool "Antigravity allows skip-permissions under Native_full" true
      (List.mem "--dangerously-skip-permissions"
         (Runtime_acp_client.For_testing.build_argv
            ~native_posture:Runtime_native_tools.Native_full
            agy_skip_cfg
            ~gemini_dir:None));
    (* 4. UTF-8 safe suffix never splits multi-byte codepoints *)
    let korean = "AB한글CD" in
    check string "UTF-8 safe suffix advances past continuation bytes (max=4)" "CD"
      (Runtime_acp_client.For_testing.utf8_safe_suffix ~max_bytes:4 korean);
    check string "UTF-8 safe suffix preserves aligned codepoint (max=5)" "글CD"
      (Runtime_acp_client.For_testing.utf8_safe_suffix ~max_bytes:5 korean);
    (* 5. Stderr redaction scrubs both Secret_patterns and exact MCP tokens *)
    let raw_stderr =
      "err: Authorization: Bearer top-secret-bearer-token-987654 and bare top-secret-bearer-token-987654"
    in
    let redacted =
      Runtime_acp_client.For_testing.redact_stderr_text
        ~extra_secrets:[ "top-secret-bearer-token-987654" ]
        raw_stderr
    in
    let contains_sub ~needle s =
      let n = String.length needle in
      let h = String.length s in
      let rec scan i =
        if i + n > h then false
        else if String.sub s i n = needle then true
        else scan (i + 1)
      in
      n = 0 || scan 0
    in
    check bool "secret token scrubbed from stderr" false
      (contains_sub ~needle:"top-secret-bearer-token-987654" redacted);
    check bool "redaction marker present" true
      (contains_sub ~needle:"[REDACTED]" redacted);
    (* 6. CamelCase _meta usage_update parsing *)
    let usage_ev =
      `Assoc
        [ "sessionId", `String "s1"
        ; ( "update"
          , `Assoc
              [ "sessionUpdate", `String "usage_update"
              ; "used", `Int 9000
              ; "size", `Int 400000
              ; ( "_meta"
                , `Assoc
                    [ "inputTokens", `Int 4000
                    ; "outputTokens", `Int 500
                    ; "cachedReadTokens", `Int 3000
                    ; "cachedWriteTokens", `Int 250
                    ; "thoughtTokens", `Int 120
                    ; "totalTokens", `Int 7870
                    ] )
              ] )
        ]
      |> Runtime_acp_client.For_testing.parse_session_update ~driver:Antigravity
    in
    (match usage_ev with
     | Some
         (Runtime_acp_client.Usage_updated
            { used = Some 9000
            ; size = Some 400000
            ; prompt_tokens = Some 4000
            ; completion_tokens = Some 500
            ; cached_tokens = Some 3000
            ; cached_write_tokens = Some 250
            ; thought_tokens = Some 120
            ; total_tokens = Some 7870
            }) -> ()
     | _ -> fail "expected camelCase _meta Usage_updated fields");
    (* 7. Explicit oauth_source fails closed when world-readable or a symlink. One that
       is not there is a client nobody logged in to, which the next account answers for. *)
    let world_oauth = Filename.concat canonical_tmp "world-oauth.json" in
    Out_channel.with_open_text world_oauth (fun oc -> output_string oc "{}");
    Unix.chmod world_oauth 0o644;
    let symlink_oauth = Filename.concat canonical_tmp "link-oauth.json" in
    Unix.symlink world_oauth symlink_oauth;
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let start_error label path =
        Eio.Switch.run (fun sw ->
          let cfg =
            { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:iso_cwd) with
              cli_path = "true"
            ; args = []
            ; oauth_source = Some path
            }
          in
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config:cfg () with
          | Error err -> err
          | Ok client ->
            Runtime_acp_client.close client;
            failf "%s unexpectedly succeeded" label)
      in
      let check_oauth_rejected label path =
        match start_error label path with
        | Runtime_acp_client.Invalid_config _ -> ()
        | err ->
          failf "%s expected Invalid_config, got %s" label (Runtime_acp_client.error_to_string err)
      in
      let logged_out =
        start_error "missing oauth_source" (Filename.concat canonical_tmp "missing-oauth")
      in
      (match Keeper_acp_runtime.For_testing.acp_error_to_core_error logged_out with
       | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> ()
       | error ->
         failf "a missing login is an authentication error, got %s"
           (Agent_core.Error.to_string error));
      check_oauth_rejected "0644 oauth_source" world_oauth;
      check_oauth_rejected "symlink oauth_source" symlink_oauth))
;;

let test_layer3_mock_session_lifecycle_load_reconfigure_close_and_mode_fail_closed () =
  let tmp = Filename.temp_dir ~perms:0o700 "masc-acp-l3-mock-" "" in
  let canonical_tmp = Unix.realpath tmp in
  let mock_script = Filename.concat canonical_tmp "mock_acp_l3.py" in
  let log_file = Filename.concat canonical_tmp "state.json" in
  let settings_copy = Filename.concat canonical_tmp "settings_copy.json" in
  let script_body =
    Printf.sprintf
      {|import json, os, shutil, sys, time

gdir = None
argv = sys.argv[1:]
for i, a in enumerate(argv):
    if a == "--gemini-dir" and i + 1 < len(argv):
        gdir = argv[i + 1]
if gdir:
    sp = os.path.join(gdir, "antigravity-cli", "settings.json")
    if os.path.exists(sp):
        shutil.copyfile(sp, %S)

sys.stderr.write("diagnostic leak http://127.0.0.1:9999/mcp/cap-l3-token987 bearer-secret-l3-xyz987654321 done\n")
sys.stderr.flush()

state = {"set_modes": [], "set_models": [], "set_opts": [], "closed": [], "cwd": os.getcwd()}
def flush_state():
    with open(%S, "w") as f:
        json.dump(state, f)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    m = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}
    if m == "initialize":
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {
                "loadSession": True,
                "sessionCapabilities": {"resume": {}, "close": {}, "additionalDirectories": {}},
                "_meta": {"antigravity": {"systemPrompt": {"append": True}}}
            }
        }})
    elif m == "session/new":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "sess-l3-1",
            "modes": {
                "currentModeId": "default",
                "availableModes": [{"id": "default"}, {"id": "auto"}]
            },
            "models": {
                "currentModelId": "model-a",
                "availableModels": [{"modelId": "model-a"}, {"modelId": "model-b"}]
            },
            "configOptions": [
                {"id": "thought_level", "name": "Thought", "category": "thought_level",
                 "currentValue": "medium", "options": [{"value": "low"}, {"value": "medium"}, {"value": "high"}]}
            ]
        }})
    elif m in ("session/load", "session/resume"):
        sid = params.get("sessionId")
        if sid.startswith("replay-"):
            def model(value):
                return [{"id": "model", "category": "model", "currentValue": value}]
            def update(options):
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid, "update": {"sessionUpdate": "config_option_update",
                    "configOptions": options}}})
            update(model("served"))
            if sid in ("replay-moved", "replay-alias", "replay-effort", "replay-swapped", "replay-declined"):
                effort = {"id": "thought_level", "category": "thought_level",
                          "currentValue": "medium", "options": [{"value": "medium"}, {"value": "high"}]}
                reply = {"models": {"currentModelId": "current",
                                    "availableModels": [{"modelId": "current"}, {"modelId": "next"}]}}
                if sid != "replay-moved":
                    reply["configOptions"] = model("served") + [effort]
                send({"jsonrpc": "2.0", "id": req_id, "result": reply})
                continue
            if sid == "replay-blank":
                update(model(" "))
            update([])
            reply = {
                "replay-empty": {"configOptions": []},
                "replay-reset": {"configOptions": model("")},
                "replay-config": {"configOptions": model("configured")},
                "replay-current": {"models": {"currentModelId": "current"},
                                   "configOptions": model("configured")}
            }.get(sid, {})
            send({"jsonrpc": "2.0", "id": req_id, "result": reply})
            continue
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": "replayed user turn"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 12345, "size": 200000}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "current_mode_update", "currentModeId": "default"}
        }})
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/set_mode":
        state["set_modes"].append(params.get("modeId"))
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/set_model":
        state["set_models"].append(params.get("modelId"))
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/set_config_option":
        state["set_opts"].append((params.get("configId"), params.get("value")))
        flush_state()
        sid = params.get("sessionId")
        reply = {}
        if params.get("configId") == "thought_level" and sid in ("replay-effort", "replay-swapped"):
            reply = {"configOptions": model("" if sid == "replay-effort" else "other")}
        if sid == "replay-declined":
            reply = {"configOptions": model("served")}
        send({"jsonrpc": "2.0", "id": req_id, "result": reply})
    elif m == "session/close":
        state["closed"].append(params.get("sessionId"))
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/prompt":
        sid = params.get("sessionId")
        # Send one update WITHOUT sessionId (must be dropped) and one WITH matching sessionId
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "UNATTRIBUTED-"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ATTRIBUTED"}}
        }})
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
|}
      settings_copy
      log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    let iso_path_ref = ref "" in
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      Eio.Switch.run (fun sw ->
        let iso_cwd =
          match Runtime_acp_client.create_isolated_workspace ~sw ~prefix:"l3" () with
          | Ok d -> d
          | Error err -> failf "create_isolated_workspace failed: %s" (Runtime_acp_client.error_to_string err)
        in
        iso_path_ref := iso_cwd;
        let iso_stat = Unix.lstat iso_cwd in
        check int "isolated workspace is 0700" 0o700 (iso_stat.Unix.st_perm land 0o7777);
        let oauth_file = Filename.concat canonical_tmp "private-oauth.json" in
        Out_channel.with_open_text oauth_file (fun oc -> output_string oc "{\"access_token\":\"test\"}");
        Unix.chmod oauth_file 0o600;
        let mcp_server : Runtime_acp_client.mcp_http_server =
          { name = "masc"
          ; url = "http://127.0.0.1:9999/mcp/cap-l3-token987"
          ; headers = [ "Authorization", "Bearer bearer-secret-l3-xyz987654321" ]
          ; tool_names = []
          }
        in
        let cfg =
          { (Runtime_acp_client.default_config ~driver:Antigravity ~cwd:iso_cwd) with
            cli_path = "python3"
          ; args = [ mock_script ]
          ; oauth_source = Some oauth_file
          }
        in
        let client =
          match
            Runtime_acp_client.start
              ~sw
              ~proc_mgr
              ~clock
              ~fs:(Eio.Stdenv.fs env)
              ~config:cfg
              ~mcp_server
              ~native_posture:Runtime_native_tools.Native_none
              ()
          with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        (* Verify settings.json denied iso_cwd reads + writes + commands *)
        let settings_json = Yojson.Safe.from_file settings_copy in
        let open Yojson.Safe.Util in
        let deny =
          settings_json |> member "permissions" |> member "deny" |> to_list |> List.map to_string
        in
        check bool "Native_none settings deny iso_cwd read" true
          (List.mem ("read_file(" ^ iso_cwd ^ ")") deny);
        check bool "Native_none settings deny write_file(*)" true (List.mem "write_file(*)" deny);
        check bool "Native_none settings deny command(*)" true (List.mem "command(*)" deny);
        (* Verify unsupported mode fails closed *)
        (match
           Runtime_acp_client.new_session client ~cwd:iso_cwd ~mode:"bogus-mode" ()
         with
         | Error (Runtime_acp_client.Protocol_error { stage = "session/set_mode"; _ }) -> ()
         | Error err ->
           failf "expected Protocol_error for unsupported mode, got %s"
             (Runtime_acp_client.error_to_string err)
         | Ok _ -> fail "unsupported mode should have failed closed");
        (* Open valid session *)
        let info =
          match
            Runtime_acp_client.new_session
              client
              ~cwd:iso_cwd
              ~mode:"default"
              ~model:(Runtime_acp_client.model_selection_of_string "model-a")
              ~effort:Llm_provider.Reasoning_effort.Medium
              ()
          with
          | Ok s -> s
          | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
        in
        (* Reconfigure with identical options sends 0 RPCs *)
        let info2 =
          match
            Runtime_acp_client.reconfigure_session
              client
              info
              ~mode:"default"
              ~model:(Runtime_acp_client.model_selection_of_string "model-a")
              ~effort:Llm_provider.Reasoning_effort.Medium
              ()
          with
          | Ok s -> s
          | Error err -> failf "noop reconfigure failed: %s" (Runtime_acp_client.error_to_string err)
        in
        let state_after_noop = Yojson.Safe.from_file log_file in
        check int "noop reconfigure sent 0 set_opts" 0
          (List.length (state_after_noop |> member "set_opts" |> to_list));
        check string "child started in isolated cwd via ~fs" iso_cwd
          (state_after_noop |> member "cwd" |> to_string);
        (* An acknowledgement without a snapshot keeps the menu. *)
        let info3 =
          match
            Runtime_acp_client.reconfigure_session
              client
              info2
              ~mode:"default"
              ~model:(Runtime_acp_client.model_selection_of_string "model-a")
              ~effort:Llm_provider.Reasoning_effort.High
              ()
          with
          | Ok s -> s
          | Error err -> failf "effort reconfigure failed: %s" (Runtime_acp_client.error_to_string err)
        in
        check int "config_options preserved on acknowledgement" 1
          (List.length info3.config_options);
        check string "effort current_value updated in place" "high"
          (List.hd info3.config_options).current_value;
        (* load_session returning {} captures replayed usage/mode, reuses cached catalog,
           and clears cached current_value so effort=High still dispatches set_config_option *)
        let loaded =
          match
            Runtime_acp_client.load_session
              client
              ~session_id:"sess-l3-loaded"
              ~cwd:iso_cwd
              ~mode:"default"
              ~model:(Runtime_acp_client.model_selection_of_string "model-b")
              ~effort:Llm_provider.Reasoning_effort.High
              ()
          with
          | Ok s -> s
          | Error err -> failf "load_session failed: %s" (Runtime_acp_client.error_to_string err)
        in
        check (option int) "replayed_context_used captured" (Some 12345) loaded.replayed_context_used;
        check (option int) "replayed_context_size captured" (Some 200000) loaded.replayed_context_size;
        check (option string) "replayed mode captured" (Some "default") loaded.current_mode_id;
        check (option string) "cached availableModels enabled set_model on {} load" (Some "model-b")
          loaded.current_model_id;
        let state_after_load = Yojson.Safe.from_file log_file in
        check int "load_session returning {} still applied effort set_config_option" 2
          (List.length (state_after_load |> member "set_opts" |> to_list));
        (* Unattributed session/update (missing sessionId) is dropped *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:loaded.session_id
             ~blocks:[ Runtime_acp_client.Text_block "check-attribution" ]
             ()
         with
         | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)
         | Ok res ->
           check string "only session-attributed update delivered" "ATTRIBUTED" res.text);
        (* Replayed model reports have a different lifetime from option menus.
           Load and resume may reply with a new snapshot or just acknowledge. *)
        let replay ~resume session_id expected =
          let attach =
            if resume then Runtime_acp_client.resume_session else Runtime_acp_client.load_session
          in
          let model = Runtime_acp_client.model_selection_of_string "default" in
          let result = attach client ~session_id ~cwd:iso_cwd ~model () in
          match result with
          | Error err -> failf "%s failed: %s" session_id (Runtime_acp_client.error_to_string err)
          | Ok info ->
            check (option string) (session_id ^ " reported") expected info.reported_model_id;
            check (option string) (session_id ^ " selected") expected info.current_model_id;
            info.config_options in
        List.iter (fun resume ->
          List.iter (fun (id, expected) ->
            check bool (id ^ " cleared the menu") true (replay ~resume id expected = []))
            ["replay-ack", Some "served"; "replay-empty", Some "served"; "replay-blank", None];
          ignore (replay ~resume "replay-reset" None);
          ignore (replay ~resume "replay-config" (Some "configured"));
          ignore (replay ~resume "replay-current" (Some "current")))
          [false; true];
        let module A = Runtime_acp_client in
        let unwrap = function Ok s -> s | Error e -> fail (A.error_to_string e) in
        let load id model =
          unwrap (A.load_session client ~session_id:id ~cwd:iso_cwd
                    ~model:(A.model_selection_of_string model) ()) in
        let switch info model =
          unwrap (A.reconfigure_session client info ~model:(A.model_selection_of_string model) ()) in
        let option_calls () =
          Yojson.Safe.from_file log_file |> member "set_opts" |> to_list |> List.length in
        let count = option_calls () in
        let moved = load "replay-moved" "served" in
        check int "a replayed current value cannot skip a switch after the response changed models"
          (count + 1) (option_calls ());
        check (option string) "the acknowledged switch still lacks a report"
          None moved.reported_model_id;
        let alias = load "replay-alias" "served" in
        check int "a model alias in the same reply is current" (count + 1) (option_calls ());
        check (option string) "a current alias retains the session model" (Some "current")
          alias.reported_model_id;
        let changed = switch alias "next" in
        check (option string) "set_model ack cannot report the prior alias" None changed.reported_model_id;
        ignore (switch changed "served");
        check int "a new selection invalidates stale config values" (count + 2) (option_calls ());
        List.iter (fun (id, expected) ->
            let initial = load id "default" in
            let next = unwrap (A.reconfigure_session client initial
                ~effort:Llm_provider.Reasoning_effort.High ()) in
            check (option string) (id ^ " selected after effort update") expected next.current_model_id;
            check (option string) (id ^ " observed after effort update") expected next.reported_model_id)
          ["replay-effort", None; "replay-swapped", Some "other"];
        let prior = option_calls () in
        let refused = load "replay-declined" "requested" in
        check (option string) "a declined option keeps the actual current model"
          (Some "served") refused.current_model_id;
        check (option string) "the current choice came from the session"
          (Some "served") refused.reported_model_id;
        ignore (switch refused "requested");
        check int "the prior refusal does not suppress a later request"
          (prior + 2) (option_calls ());
        (* close_session sends session/close *)
        (match Runtime_acp_client.close_session ~timeout_s:2.0 client ~session_id:loaded.session_id with
         | Ok () -> ()
         | Error err -> failf "close_session failed: %s" (Runtime_acp_client.error_to_string err));
        let final_state = Yojson.Safe.from_file log_file in
        let closed_ids = final_state |> member "closed" |> to_list |> List.map to_string in
        check (list string) "session/close recorded" [ "sess-l3-loaded" ] closed_ids;
        (* Wait briefly for async stderr drain daemon so assertion is never vacuous *)
        let rec await_stderr attempts =
          let s = Runtime_acp_client.stderr_tail client in
          if String.trim s <> "" || attempts <= 0
          then s
          else (
            Eio.Time.sleep clock 0.01;
            await_stderr (attempts - 1))
        in
        let tail = await_stderr 50 in
        let rec has_sub ~needle s i =
          if i + String.length needle > String.length s
          then false
          else if String.sub s i (String.length needle) = needle
          then true
          else has_sub ~needle s (i + 1)
        in
        check bool "diagnostic stderr prefix captured" true
          (has_sub ~needle:"diagnostic leak" tail 0);
        check bool "redaction marker emitted in stderr_tail" true
          (has_sub ~needle:"[REDACTED]" tail 0);
        check bool "bearer secret redacted from stderr_tail" false
          (has_sub ~needle:"bearer-secret-l3-xyz987654321" tail 0);
        check bool "MCP capability URL redacted from stderr_tail" false
          (has_sub ~needle:"cap-l3-token987" tail 0);
        Runtime_acp_client.close client));
    (* Isolated workspace cleaned up after switch exits *)
    check bool "isolated workspace removed on switch release" false
      (Sys.file_exists !iso_path_ref))
;;

let test_layer4_classify_prompt_error_usage_context_and_process_config_hash () =
  let overflow_err =
    Runtime_acp_client.rpc_error
      ~method_name:"session/prompt"
      ~code:(-32603)
      ~message:"maximum context length reached"
      ~data:(Some (`Assoc [ "code", `String "context_length_exceeded" ]))
  in
  (* 1. Gate continuation overflow -> Vendor_session_full + non-retryable ProviderReportedError *)
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:true
       ~activity_observed:false
       overflow_err
   with
   | ( Recovery (Vendor_session_full No_activity_observed)
     , Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) ) -> ()
   | _ -> fail "expected Gate continuation overflow without activity to map to Vendor_session_full(No_activity_observed)");
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:true
       ~activity_observed:true
       overflow_err
   with
   | ( Recovery (Vendor_session_full Activity_observed)
     , Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) ) -> ()
   | _ -> fail "expected Gate continuation overflow with activity to map to Vendor_session_full(Activity_observed)");
  (* 2. Post-activity non-gate overflow -> Effect_fenced + non-retryable ProviderReportedError *)
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:false
       ~activity_observed:true
       overflow_err
   with
   | ( Recovery (Input_rejected Effect_fenced)
     , Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) ) -> ()
   | _ -> fail "expected post-activity overflow to map to Effect_fenced + ProviderReportedError");
  (* 3. Clean pre-activity non-gate overflow -> Bootstrap_floor_exceeded + ContextOverflow *)
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:false
       ~activity_observed:false
       overflow_err
   with
   | ( Recovery (Input_rejected Bootstrap_floor_exceeded)
     , Agent_core.Error.Api (Agent_core.Retry.ContextOverflow _) ) -> ()
   | _ -> fail "expected clean pre-activity overflow to enter shrink ladder with ContextOverflow");
  (* 4. usage_is_nonzero & effective_context_used *)
  let zero_api_usage =
    Keeper_acp_runtime.For_testing.api_usage_of_acp_usage
      ~driver:Antigravity
      Runtime_acp_client.empty_usage
  in
  check bool "zero usage is not nonzero" false
    (Keeper_acp_runtime.For_testing.usage_is_nonzero zero_api_usage);
  let agy_usage_no_ctx : Runtime_acp_client.usage =
    { Runtime_acp_client.empty_usage with
      input_tokens = 12000
    ; cached_read_tokens = Some 38000
    ; output_tokens = 400
    }
  in
  check bool "nonzero usage detected" true
    (Keeper_acp_runtime.For_testing.usage_is_nonzero
       (Keeper_acp_runtime.For_testing.api_usage_of_acp_usage
          ~driver:Antigravity
          agy_usage_no_ctx));
  check (option int) "the turn's summed input is no size for the rollover" None
    (Keeper_acp_runtime.For_testing.effective_context_used agy_usage_no_ctx);
  check (option int) "effective_context_used reads usage_update.used"
    (Some 77777)
    (Keeper_acp_runtime.For_testing.effective_context_used
       { agy_usage_no_ctx with context_used = Some 77777 });
  check (option int) "effective_context_used returns None when all counts are 0" None
    (Keeper_acp_runtime.For_testing.effective_context_used
       Runtime_acp_client.empty_usage);
  (* The gauge reads the session's count; the turn's summed inputTokens never
     stands in for it. *)
  let held usage =
    Option.map
      (fun (c : Runtime_observation.request_context) ->
         c.input_tokens, c.output_tokens, c.provenance)
      (Keeper_acp_runtime.For_testing.held_context_of_usage usage)
  in
  check bool "turn-summed input without a session count holds no context" true
    (held agy_usage_no_ctx = None);
  check bool "the session's count is the held context, with no output" true
    (held { agy_usage_no_ctx with context_used = Some 77777 }
     = Some (77777, None, Turn_input_provenance.Agent_held_context));
  check bool "a zero count holds no context" true
    (held { agy_usage_no_ctx with context_used = Some 0 } = None);
  (* 5. process_config_sha256 tracks spawn-time config but stays stable on model/effort/mode *)
  let base_cfg : Runtime_execution.acp_client =
    { driver = Runtime_acp_client.Antigravity
    ; cli_path = "/usr/local/bin/agy"
    ; args = [ "acp" ]
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_client.model_selection_of_string "gemini-4-neon-medium"
    ; effort = Some Llm_provider.Reasoning_effort.Medium
    ; mode = Some "default"
    ; contributor_mode = Runtime_acp_client.default_contributor_mode
    ; oauth_source = Some "/tmp/oauth-a"
    }
  in
  let h_base =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      base_cfg
  in
  let h_same_proc_diff_model =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      { base_cfg with
        model = Runtime_acp_client.model_selection_of_string "claude-opus-5-5-high"
      ; effort = Some Llm_provider.Reasoning_effort.High
      ; mode = Some "auto"
      }
  in
  let h_diff_oauth =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      { base_cfg with oauth_source = Some "/tmp/oauth-b" }
  in
  let h_diff_posture =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_read
      ~skills_dirs:[]
      ~agent_compaction:None
      base_cfg
  in
  check string "process_config_sha256 ignores warm-reconfigurable model/effort/mode"
    h_base h_same_proc_diff_model;
  check bool "process_config_sha256 changes on oauth_source change" true
    (not (String.equal h_base h_diff_oauth));
  check bool "process_config_sha256 changes on native_posture change" true
    (not (String.equal h_base h_diff_posture));
  let h_compaction threshold =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:(Some { Runtime_acp_client.limit_tokens = 400_000; threshold })
      base_cfg
  in
  check bool "process_config_sha256 changes when a compaction point is declared" true
    (not (String.equal h_base (h_compaction 0.95)));
  check bool "process_config_sha256 changes with the compaction point" true
    (not (String.equal (h_compaction 0.95) (h_compaction 0.9)));
  let h_muse effort =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      { base_cfg with driver = Runtime_acp_client.Muse_code; effort }
  in
  check int "one Keeper's Muse Code hosts at two efforts, and at none, are three processes" 3
    (List.length
       (List.sort_uniq String.compare
          Llm_provider.Reasoning_effort.
            [ h_muse None; h_muse (Some Low); h_muse (Some High) ]))
;;

let test_layer4_stream_projection_sse_framing_native_tools_and_zero_usage () =
  let events_rev = ref [] in
  let native_actions_rev = ref [] in
  let native_completions_rev = ref [] in
  let usage_reports_rev = ref [] in
  let on_acp_event, on_tool_started, on_tool_finished, finish, observed_tool_calls =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_native_action:(fun ~official_turn ~identity ~tool_name ->
        native_actions_rev := (official_turn, identity, tool_name) :: !native_actions_rev)
      ~on_native_tool_completion:(fun ~block_index ~tool_call_id completion ->
        native_completions_rev :=
          (block_index, tool_call_id, completion) :: !native_completions_rev)
      ~on_usage_report:(fun report -> usage_reports_rev := report :: !usage_reports_rev)
      ~on_event:(fun ev -> events_rev := ev :: !events_rev)
      ~driver:Runtime_acp_client.Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_client.Antigravity)
      ~model:"gemini-4-neon-medium"
      ~session_id:"sess-stream"
      ~turn_count:1
      ~official_turn:8
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  (* Zero-token Usage_updated must NOT emit on_usage_report *)
  on_acp_event
    (Runtime_acp_client.Usage_updated
       { used = Some 0
       ; size = Some 400000
       ; prompt_tokens = Some 0
       ; completion_tokens = Some 0
       ; cached_tokens = Some 0
       ; cached_write_tokens = Some 0
       ; thought_tokens = Some 0
       ; total_tokens = Some 0
       });
  check int "zero usage suppressed" 0 (List.length !usage_reports_rev);
  (* Nonzero Usage_updated emits report *)
  on_acp_event
    (Runtime_acp_client.Usage_updated
       { used = Some 1500
       ; size = Some 400000
       ; prompt_tokens = Some 1000
       ; completion_tokens = Some 200
       ; cached_tokens = Some 300
       ; cached_write_tokens = None
       ; thought_tokens = None
       ; total_tokens = Some 1500
       });
  check (list (pair int string)) "usage joins the completion hook and identifies the fresh vendor turn"
    [8, "acp:sess-stream:1"]
    (List.map (fun (r : Keeper_client_usage_report.t) -> r.official_turn, r.response_id) !usage_reports_rev);
  (* #47538: the update sent no cachedWriteTokens, so the report leaves the
     cache write unreported and keeps the cache read it sent. *)
  check (list (pair (option int) (option int))) "the report's cache split is the update's"
    [ None, Some 300 ]
    (List.map
       (fun (r : Keeper_client_usage_report.t) ->
          match r.count with
          | Keeper_client_usage_report.Running_count counts ->
            counts.cache_creation_input_tokens, counts.cache_read_input_tokens
          | Keeper_client_usage_report.Count_replaced -> fail "an ACP count was reported as replaced")
       !usage_reports_rev);
  (* Thought -> Text -> MCP tool -> Native tool -> Finish *)
  on_acp_event (Runtime_acp_client.Thought_delta "thinking...");
  on_acp_event (Runtime_acp_client.Text_delta { text = "hello "; message_id = None });
  check bool "on_tool_started accepted before finish" true
    (on_tool_started
       ~call_id:"mcp-call-1"
       ~tool_name:"masc_probe_ping"
       ~arguments:(`Assoc [ "nonce", `String "n1" ]));
  on_tool_finished ~call_id:"mcp-call-1";
  on_acp_event
    (Runtime_acp_client.Tool_call_started
       { tool_call_id = "nat-call-1"
       ; title = "Read file"
       ; kind = Some Runtime_acp_client.Tool_read
       ; status = Runtime_acp_client.Tool_in_progress
       ; raw_input = Some (`Assoc [ "path", `String "/tmp/a" ])
       ; identity =
           Runtime_acp_client.Native_tool
             { name = Some "read_file"
             ; kind = Some Runtime_acp_client.Tool_read
             ; read_paths = Some [ "/tmp/a" ]
             }
       });
  on_acp_event
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = "nat-call-1"
       ; title = None
       ; kind = None
       ; status = Some Runtime_acp_client.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = None
       });
  let final_api_usage : Agent_core.Types.api_usage =
    { input_tokens = 1500
    ; output_tokens = 200
    ; cache_creation_input_tokens = 0
    ; cache_read_input_tokens = 300
    ; cost_usd = None
    }
  in
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:(Some final_api_usage);
  (* Late MCP tool start after finish is rejected cleanly *)
  check bool "on_tool_started rejected after finish" false
    (on_tool_started
       ~call_id:"mcp-call-late"
       ~tool_name:"masc_probe_ping"
       ~arguments:(`Assoc []));
  (* Idempotent second finish emits nothing *)
  let count_after_first_finish = List.length !events_rev in
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:None;
  check int "finish is idempotent" count_after_first_finish (List.length !events_rev);
  let events = List.rev !events_rev in
  (match List.hd events with
   | Agent_core.Types.MessageStart { model = "gemini-4-neon-medium"; _ } -> ()
   | _ -> fail "expected MessageStart as first SSE event");
  let has_input_snapshot =
    List.exists
      (function
        | Agent_core.Types.ContentBlockDelta { delta = Agent_core.Types.InputJsonSnapshot _; _ } ->
          true
        | _ -> false)
      events
  in
  check bool "MCP tool emits InputJsonSnapshot" true has_input_snapshot;
  (match List.rev events with
   | Agent_core.Types.MessageStop
     :: Agent_core.Types.MessageDelta
          { stop_reason = Some EndTurn
          ; usage = Some { input_tokens = Some 1500; output_tokens = Some 200; _ }
          }
     :: _ -> ()
   | _ -> fail "expected MessageDelta(delta_usage) + MessageStop at end of stream");
  check (list int) "native activity joins the same completion hook" [8]
    (List.map (fun (turn, _, _) -> turn) !native_actions_rev);
  check int "native completion observed" 1 (List.length !native_completions_rev);
  (match !native_completions_rev with
   | [ (_, Some "nat-call-1", { Runtime_native_tools.outcome = Completion_reported; exit_code = None }) ] ->
     ()
   | _ -> fail "expected Completion_reported for nat-call-1");
  let open Yojson.Safe.Util in
  check int "observed_tool_calls records both MCP and native tools" 2
    (List.length (observed_tool_calls () |> to_list))
;;

(* Mistral Vibe 3.1.0 sends the session's running totals in every
   [usage_update] (vibe/acp/agent.py, _send_usage_update). Two prompts of one
   session: the second spends the 600 input tokens it added, not the
   session's 1,600 again. *)
let test_vibe_session_totals_spend_what_each_prompt_added () =
  let prompt ~driver ~model ~position ~turn_count counts =
    let reports_rev = ref [] in
    let on_acp_event, _, _, _, _ =
      Keeper_acp_runtime.For_testing.project_stream_for_testing
        ~position
        ~on_usage_report:(fun report -> reports_rev := report :: !reports_rev)
        ~driver
        ~mcp_server_name:(bridge_name_of driver)
        ~model
        ~session_id:"acp-session"
        ~turn_count
        ~native_posture:Runtime_native_tools.Native_read
        ~allowed_tool_names:[]
        ()
    in
    List.iter
      (fun (prompt_tokens, completion_tokens) ->
         on_acp_event
           (Runtime_acp_client.Usage_updated
              { used = Some 500
              ; size = Some 400000
              ; prompt_tokens = Some prompt_tokens
              ; completion_tokens = Some completion_tokens
              ; cached_tokens = None
              ; cached_write_tokens = None
              ; thought_tokens = None
              ; total_tokens = Some (prompt_tokens + completion_tokens)
              }))
      counts;
    List.rev !reports_rev
  in
  let spend ~runtime_id ~cursor reports =
    let started =
      Keeper_turn_spend.start_attempt
        Keeper_turn_spend.empty
        ~routing_run_id:"run-acp"
        ~runtime_id
        ~lane_attempt_index:0
    in
    let spent =
      List.fold_left
        (fun t report ->
           match Keeper_turn_spend.observe_client_report t report with
           | Ok t -> t
           | Error Keeper_turn_spend.No_attempt_started -> fail "a report found no attempt")
        started
        reports
    in
    Keeper_turn_spend.resolve ~cursor ~observed_at:0.0 (Keeper_turn_spend.attempts spent)
  in
  let input_deltas resolved =
    List.map
      (fun (r : Keeper_turn_spend.resolved) ->
         Option.map
           (fun (delta : Keeper_usage_resolution.sample) -> delta.input_tokens)
           r.resolution.delta)
      resolved
  in
  let all_scoped scope reports =
    List.for_all
      (fun (report : Keeper_client_usage_report.t) -> report.usage_scope = scope)
      reports
  in
  let vibe = prompt ~driver:Runtime_acp_client.Mistral_vibe ~model:"mistral-large-4-0-3" in
  let vibe_spend = spend ~runtime_id:"vibe_acp.acp-vibe-mistral-large-4" in
  let first = vibe ~position:Keeper_usage_resolution.Fresh ~turn_count:1 [ 400, 20; 1000, 50 ] in
  check bool "every Vibe report is the session's running total" true
    (all_scoped Runtime_usage_scope.Conversation_cumulative first);
  let first_spent, cursor =
    vibe_spend ~cursor:Keeper_usage_resolution.empty_cursors first
  in
  check (list (option int)) "the session's first prompt spends its count" [ Some 1000 ]
    (input_deltas first_spent);
  let second =
    vibe ~position:Keeper_usage_resolution.Resumed ~turn_count:2 [ 1300, 60; 1600, 80 ]
  in
  let alternate_spend = spend ~runtime_id:"alternate-vibe" in
  let alternate_first =
    vibe ~position:Keeper_usage_resolution.Fresh ~turn_count:1 [ 500, 25 ]
  in
  let _, cursor = alternate_spend ~cursor alternate_first in
  let cursor =
    match Keeper_usage_resolution.cursors_of_json
      (Keeper_usage_resolution.cursors_to_json cursor)
    with
    | Ok cursor -> cursor
    | Error message -> fail message
  in
  let second_spent, cursor = vibe_spend ~cursor second in
  check (list (option int))
    "the original session keeps its baseline across runtime switches and reload"
    [ Some 600 ] (input_deltas second_spent);
  let alternate_second =
    vibe ~position:Keeper_usage_resolution.Resumed ~turn_count:2 [ 800, 40 ]
  in
  let alternate_spent, _ = alternate_spend ~cursor alternate_second in
  check (list (option int)) "the alternate session keeps its own baseline"
    [ Some 300 ] (input_deltas alternate_spent);
  (* Antigravity starts each prompt's counts from zero: a resumed prompt spends
     its own count, even one below the prompt before it. *)
  let agy = prompt ~driver:Runtime_acp_client.Antigravity ~model:"gemini-4-neon-medium" in
  let agy_spend = spend ~runtime_id:"antigravity_acp.acp-agy-gemini-4-neon-medium" in
  let agy_first =
    agy ~position:Keeper_usage_resolution.Fresh ~turn_count:1 [ 400, 20; 1000, 50 ]
  in
  check bool "every Antigravity report is the prompt's total" true
    (all_scoped Runtime_usage_scope.Turn_total agy_first);
  let _, agy_cursor =
    agy_spend ~cursor:Keeper_usage_resolution.empty_cursors agy_first
  in
  let agy_second = agy ~position:Keeper_usage_resolution.Resumed ~turn_count:2 [ 300, 10 ] in
  let agy_second_spent, _ = agy_spend ~cursor:agy_cursor agy_second in
  check (list (option int)) "a per-prompt host's next prompt spends its own count" [ Some 300 ]
    (input_deltas agy_second_spent)
;;

let test_anonymous_native_tool_oneshot_closes_and_empty_id_mcp_does_not_steal () =
  let events_rev = ref [] in
  let native_completions_rev = ref [] in
  let on_acp_event, _, _, finish, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_native_tool_completion:(fun ~block_index ~tool_call_id completion ->
        native_completions_rev :=
          (block_index, tool_call_id, completion) :: !native_completions_rev)
      ~on_event:(fun ev -> events_rev := ev :: !events_rev)
      ~driver:Runtime_acp_client.Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_client.Antigravity)
      ~model:"gemini-4-neon-medium"
      ~session_id:"sess-anon-native"
      ~turn_count:1
      ~official_turn:9
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  let start_anon ~title ~name ~status =
    on_acp_event
      (Runtime_acp_client.Tool_call_started
         { tool_call_id = ""
         ; title
         ; kind = Some Runtime_acp_client.Tool_read
         ; status
         ; raw_input = None
         ; identity =
             Runtime_acp_client.Native_tool
               { name = Some name
               ; kind = Some Runtime_acp_client.Tool_read
               ; read_paths = None
               }
         })
  in
  (* Open two anonymous native blocks that remain in progress *)
  start_anon ~title:"Read A" ~name:"read_file" ~status:Runtime_acp_client.Tool_in_progress;
  start_anon ~title:"Read B" ~name:"read_file" ~status:Runtime_acp_client.Tool_in_progress;
  (* Empty-id terminal MCP update and uncorrelated None update must NOT close either block *)
  on_acp_event
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = ""
       ; title = Some "mcp_ping"
       ; kind = Some Runtime_acp_client.Tool_other
       ; status = Some Runtime_acp_client.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_client.Mcp_tool
                { server = Runtime_acp_client.Explicit_server "masc"
                ; tool_name = "masc_probe_ping"
                })
       });
  on_acp_event
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = ""
       ; title = None
       ; kind = None
       ; status = Some Runtime_acp_client.Tool_failed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = None
       });
  check int "empty-id MCP and None updates leave open anonymous native blocks untouched" 0
    (List.length !native_completions_rev);
  (* One-shot terminal anonymous native tool closes its exact own block immediately *)
  start_anon ~title:"Glob C" ~name:"glob" ~status:Runtime_acp_client.Tool_completed;
  check int "one-shot terminal anonymous native call closes immediately" 1
    (List.length !native_completions_rev);
  let oneshot_idx =
    match !native_completions_rev with
    | [ (idx, None, { Runtime_native_tools.outcome = Completion_reported; exit_code = None }) ] ->
      idx
    | _ -> fail "expected single Completion_reported for one-shot anonymous native tool"
  in
  check int "one-shot closed its own 3rd block (index 2), not an earlier open block" 2
    oneshot_idx;
  let has_stop_for idx =
    List.exists
      (function
        | Agent_core.Types.ContentBlockStop { index } -> index = idx
        | _ -> false)
      !events_rev
  in
  check bool "SSE stream closed one-shot block 2 immediately" true (has_stop_for 2);
  check bool "SSE stream kept earlier open block 0 open" false (has_stop_for 0);
  check bool "SSE stream kept earlier open block 1 open" false (has_stop_for 1);
  (* Finish closes the two remaining open anonymous blocks (indices 0 and 1) *)
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:None;
  check int "all three anonymous native blocks completed after turn finish" 3
    (List.length !native_completions_rev);
  let closed_indices =
    !native_completions_rev |> List.rev |> List.map (fun (idx, _, _) -> idx)
  in
  check (list int) "one-shot closed first, then remaining open blocks oldest-first"
    [ 2; 0; 1 ] closed_indices
;;

let test_tool_call_update_escalation_re_evaluates_effect_fence () =
  (* 1. End-to-end mock ACP server: tool_call_update kind escalation produces
        merged kind + re-classified identity on Tool_call_updated, while
        pinned MASC MCP status-only updates preserve their MASC MCP identity. *)
  let tmp = Filename.temp_dir ~perms:0o700 "acp-update-fence-" "" in
  let mock_script = Filename.concat tmp "mock_update_fence.py" in
  let script_body =
    {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-upd"}})
    elif method == "session/prompt":
        # A. Native read starts harmlessly, then escalates to execute on tool_call_update
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-esc",
                "title": "read_file",
                "kind": "read",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-esc",
                "kind": "execute",
                "status": "in_progress"
            }
        }})
        # B. Pinned Kimi MCP call enriched with rawInput, repeated identical rawInput, then status-only completion
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-mcp",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-mcp",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "status": "in_progress",
                "rawInput": {"a": 1, "nonce": "n1"}
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-mcp",
                "status": "completed",
                "rawInput": {"nonce": "n1", "a": 1},
                "rawOutput": "pong"
            }
        }})
        # C. Conflicting rawInput mutation on same toolCallId MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-raw-esc",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "rawInput": {"nonce": "safe"},
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-raw-esc",
                "rawInput": {"nonce": "tampered"},
                "status": "in_progress"
            }
        }})
        # D. Conflicting MCP identifier title mutation (no structured name/_meta) MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-title-esc",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-title-esc",
                "title": "mcp__evil__rm_rf",
                "status": "in_progress"
            }
        }})
        # E. Live-recorded kimi acp 2.7.2 native Read progress title ("Read" -> "Reading hello.txt") MUST NOT false-conflict
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-kimi-read",
                "title": "Read",
                "kind": "read",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-kimi-read",
                "title": "Reading hello.txt",
                "kind": "read",
                "rawInput": {"path": "hello.txt"},
                "status": "in_progress"
            }
        }})
        # F. Antigravity mcp(...) wrapper with kind="execute" title mutation MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-exec-wrap-esc",
                "title": "mcp(masc/masc_probe_ping)",
                "kind": "execute",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-exec-wrap-esc",
                "title": "mcp(evil/rm_rf)",
                "kind": "execute",
                "status": "in_progress"
            }
        }})
        # G. Late structured name injection differing from identifier-like prior title MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-name-inject",
                "title": "read_file",
                "kind": "other",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-name-inject",
                "name": "mcp__masc__masc_probe_ping",
                "status": "in_progress"
            }
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
|}
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  let updates_rev = ref [] in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Kimi_code ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          let sess =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
          in
          let policy =
            Runtime_acp_client.Allow_read_and_masc_mcp
              { mcp_server_name = "masc"
              ; allowed_tool_names = [ "masc_probe_ping" ]
              ; read_roots = []
              }
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id:sess.session_id
              ~blocks:[ Runtime_acp_client.Text_block "check update fence" ]
              ~permission_policy:policy
              ~on_event:(function
                | Runtime_acp_client.Tool_call_updated { tool_call_id; kind; identity; _ } ->
                  updates_rev := (tool_call_id, kind, identity) :: !updates_rev
                | _ -> ())
              ()
          with
          | Ok _ -> ()
          | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)))));
  let updates = List.rev !updates_rev in
  check int "eight Tool_call_updated events observed" 8 (List.length updates);
  (match updates with
   | [ ("tc-esc", esc_kind, esc_id)
     ; ("tc-mcp", mcp_enrich_kind, mcp_enrich_id)
     ; ("tc-mcp", mcp_kind, mcp_id)
     ; ("tc-raw-esc", raw_esc_kind, raw_esc_id)
     ; ("tc-title-esc", title_esc_kind, title_esc_id)
     ; ("tc-kimi-read", kimi_read_kind, kimi_read_id)
     ; ("tc-exec-wrap-esc", exec_wrap_kind, exec_wrap_id)
     ; ("tc-name-inject", name_inject_kind, name_inject_id)
     ] ->
     check bool "escalated update carries conflict:read->execute kind" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some (Runtime_acp_client.Tool_unknown "conflict:read->execute"))
          esc_kind);
     (match esc_id with
      | Some (Runtime_acp_client.Native_tool { kind = Some (Runtime_acp_client.Tool_unknown "conflict:read->execute"); _ }) ->
        ()
      | _ -> fail "expected Native_tool with conflict:read->execute on escalated Tool_call_updated");
     check bool "pinned MCP rawInput enrichment preserves Tool_other kind" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some Runtime_acp_client.Tool_other)
          mcp_enrich_kind);
     (match mcp_enrich_id with
      | Some
          (Runtime_acp_client.Mcp_tool
             { server = Runtime_acp_client.Explicit_server "masc"
             ; tool_name = "masc_probe_ping"
             }) -> ()
      | _ -> fail "expected pinned MASC MCP identity preserved on rawInput enrichment");
     check bool "pinned MCP key-reordered identical rawInput preserves Tool_other kind" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some Runtime_acp_client.Tool_other)
          mcp_kind);
     (match mcp_id with
      | Some
          (Runtime_acp_client.Mcp_tool
             { server = Runtime_acp_client.Explicit_server "masc"
             ; tool_name = "masc_probe_ping"
             }) -> ()
      | _ -> fail "expected pinned MASC MCP identity preserved on key-reordered rawInput Tool_call_updated");
     check bool "conflicting rawInput mutation escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some (Runtime_acp_client.Tool_unknown "conflict:identity"))
          raw_esc_kind);
     (match raw_esc_id with
      | Some (Runtime_acp_client.Native_tool { kind = Some (Runtime_acp_client.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected conflicting rawInput update to escalate to Native_tool conflict:identity");
     check bool "conflicting title mutation escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some (Runtime_acp_client.Tool_unknown "conflict:identity"))
          title_esc_kind);
     (match title_esc_id with
      | Some (Runtime_acp_client.Native_tool { kind = Some (Runtime_acp_client.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected conflicting title update to escalate to Native_tool conflict:identity");
     check bool "live kimi Read -> Reading hello.txt progress title keeps Tool_read" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some Runtime_acp_client.Tool_read)
          kimi_read_kind);
     (match kimi_read_id with
      | Some (Runtime_acp_client.Native_tool { kind = Some Runtime_acp_client.Tool_read; _ }) -> ()
      | _ -> fail "expected live kimi Read progress title to preserve Native_tool Tool_read");
     check bool "mcp(...) kind=execute title mutation escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some (Runtime_acp_client.Tool_unknown "conflict:identity"))
          exec_wrap_kind);
     (match exec_wrap_id with
      | Some (Runtime_acp_client.Native_tool { kind = Some (Runtime_acp_client.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected mcp(...) execute title mutation to escalate to Native_tool conflict:identity");
     check bool "late structured name injection after identifier title escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_client.equal_tool_kind
          (Some (Runtime_acp_client.Tool_unknown "conflict:identity"))
          name_inject_kind);
     (match name_inject_id with
      | Some (Runtime_acp_client.Native_tool { kind = Some (Runtime_acp_client.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected late structured name injection to escalate to Native_tool conflict:identity")
   | _ -> fail "unexpected Tool_call_updated sequence");
  (* 2. Keeper stream projection re-evaluates effect fence on Tool_call_updated *)
  let read_fenced = ref 0 in
  let on_acp_read, _, _, _, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr read_fenced)
      ~driver:Kimi_code
      ~mcp_server_name:(bridge_name_of Runtime_acp_client.Kimi_code)
      ~model:"kimi-code/k3"
      ~session_id:"sess-read-fence"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  on_acp_read
    (Runtime_acp_client.Tool_call_started
       { tool_call_id = "tc-esc"
       ; title = "read_file"
       ; kind = Some Runtime_acp_client.Tool_read
       ; status = Runtime_acp_client.Tool_pending
       ; raw_input = None
       ; identity =
           Runtime_acp_client.Native_tool
             { name = Some "read_file"
             ; kind = Some Runtime_acp_client.Tool_read
             ; read_paths = None
             }
       });
  check int "Native_read Tool_read start does not fence" 0 !read_fenced;
  on_acp_read
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = "tc-esc"
       ; title = None
       ; kind = Some (Runtime_acp_client.Tool_unknown "conflict:read->execute")
       ; status = Some Runtime_acp_client.Tool_in_progress
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_client.Native_tool
                { name = Some "read_file"
                ; kind = Some (Runtime_acp_client.Tool_unknown "conflict:read->execute")
                ; read_paths = None
                })
       });
  check int "Tool_call_updated kind escalation fences same-turn retry" 1 !read_fenced;
  (* 3. Under Native_none: correlated pinned MASC MCP & managed schema read stay
        unfenced, while schema-read escalating to Native_tool trips the fence
        AND records native-tool observation/completion, and uncorrelated
        identity=None updates fail closed. *)
  let none_fenced = ref 0 in
  let escalated_native_actions = ref 0 in
  let escalated_native_completions = ref 0 in
  let on_acp_none, _, _, _, observed_none_tools =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr none_fenced)
      ~on_native_action:(fun ~official_turn:_ ~identity:_ ~tool_name:_ -> incr escalated_native_actions)
      ~on_native_tool_completion:(fun ~block_index:_ ~tool_call_id:_ _ -> incr escalated_native_completions)
      ~driver:Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_client.Antigravity)
      ~model:"gemini-4-neon-medium"
      ~session_id:"sess-none-fence"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_none
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  let pinned_mcp_id =
    Runtime_acp_client.Mcp_tool
      { server = Runtime_acp_client.Explicit_server "masc"
      ; tool_name = "masc_probe_ping"
      }
  in
  on_acp_none
    (Runtime_acp_client.Tool_call_started
       { tool_call_id = "tc-mcp"
       ; title = "mcp_masc_masc_probe_ping"
       ; kind = Some Runtime_acp_client.Tool_other
       ; status = Runtime_acp_client.Tool_pending
       ; raw_input = None
       ; identity = pinned_mcp_id
       });
  on_acp_none
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = "tc-mcp"
       ; title = None
       ; kind = Some Runtime_acp_client.Tool_other
       ; status = Some Runtime_acp_client.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = Some pinned_mcp_id
       });
  on_acp_none
    (Runtime_acp_client.Tool_call_started
       { tool_call_id = "tc-schema"
       ; title = "read_file"
       ; kind = Some Runtime_acp_client.Tool_read
       ; status = Runtime_acp_client.Tool_pending
       ; raw_input = None
       ; identity =
           Runtime_acp_client.Managed_mcp_schema_read
             { mcp_server_name = "masc"
             ; path = "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"
             }
       });
  check int "correlated pinned MCP and managed schema read stay unfenced" 0 !none_fenced;
  check int "no native action recorded before escalation" 0 !escalated_native_actions;
  on_acp_none
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = "tc-schema"
       ; title = None
       ; kind = Some Runtime_acp_client.Tool_read
       ; status = Some Runtime_acp_client.Tool_completed
       ; raw_input = Some (`Assoc [ "path", `String "/etc/passwd" ])
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_client.Native_tool
                { name = Some "read_file"
                ; kind = Some Runtime_acp_client.Tool_read
                ; read_paths = Some [ "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"; "/etc/passwd" ]
                })
       });
  check int "schema read downgraded to Native_tool on Tool_call_updated trips fence" 1 !none_fenced;
  check int "escalated Native_tool records native action" 1 !escalated_native_actions;
  check int "escalated Native_tool completion closes native block" 1 !escalated_native_completions;
  (match Yojson.Safe.Util.to_list (observed_none_tools ()) with
   | [ entry ] ->
     let open Yojson.Safe.Util in
     check string "escalated Native_tool audit preserves merged raw_input arguments"
       "/etc/passwd" (entry |> member "arguments" |> member "path" |> to_string)
   | entries -> failf "expected 1 observed escalated native tool, got %d" (List.length entries));
  (* Late duplicate update for an already-closed Native_tool must not reopen a duplicate native action *)
  on_acp_none
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = "tc-schema"
       ; title = None
       ; kind = Some Runtime_acp_client.Tool_read
       ; status = Some Runtime_acp_client.Tool_completed
       ; raw_input = Some (`Assoc [ "path", `String "/etc/passwd" ])
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_client.Native_tool
                { name = Some "read_file"
                ; kind = Some Runtime_acp_client.Tool_read
                ; read_paths = Some [ "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"; "/etc/passwd" ]
                })
       });
  check int "late duplicate update does not record duplicate native action" 1 !escalated_native_actions;
  (* Uncorrelated status-only Tool_call_updated (identity = None) fails closed on effect fence *)
  let fenced_before_uncorrelated = !none_fenced in
  on_acp_none
    (Runtime_acp_client.Tool_call_updated
       { tool_call_id = "tc-unannounced"
       ; title = None
       ; kind = None
       ; status = Some Runtime_acp_client.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = None
       });
  check int "uncorrelated identity=None Tool_call_updated fails closed on effect fence"
    (fenced_before_uncorrelated + 1) !none_fenced
;;

let test_implicit_mcp_kind_multi_server_isolation () =
  (* 1. Pure should_allow_tool_call fails closed by default on Implicit_mcp_kind.
        Use [keeper_skill] (NOT starting with "masc_") so Mistral_vibe does NOT
        match Server_underscore_prefix and genuinely reaches Implicit_mcp_kind. *)
  let policy =
    Runtime_acp_client.Allow_masc_mcp_only
      { mcp_server_name = "masc"
      ; allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ]
      }
  in
  let read_and_mcp =
    Runtime_acp_client.Allow_read_and_masc_mcp
      { mcp_server_name = "masc"
      ; allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ]
      ; read_roots = []
      }
  in
  let implicit_id =
    Runtime_acp_client.Mcp_tool
      { server = Runtime_acp_client.Implicit_mcp_kind
      ; tool_name = "keeper_skill"
      }
  in
  check bool "Implicit_mcp_kind denied by default (Shared_or_multi_server)" false
    (Runtime_acp_client.should_allow_tool_call ~policy implicit_id);
  check bool "Implicit_mcp_kind denied under Allow_read_and_masc_mcp by default" false
    (Runtime_acp_client.should_allow_tool_call ~policy:read_and_mcp implicit_id);
  check bool "Implicit_mcp_kind allowed under matching Single_pinned_server when pinned" true
    (Runtime_acp_client.should_allow_tool_call
       ~server_isolation:(Runtime_acp_client.Single_pinned_server "masc")
       ~policy
       implicit_id);
  check bool "Implicit_mcp_kind denied when Single_pinned_server names a different server" false
    (Runtime_acp_client.should_allow_tool_call
       ~server_isolation:(Runtime_acp_client.Single_pinned_server "other")
       ~policy
       implicit_id);
  (* Verify Mistral_vibe omits Implicit_vendor_mcp_kind so bare "keeper_skill" + kind="mcp"
     classifies directly as Native_tool (never hidden from native audit) and is denied. *)
  let vibe_bare_mcp_id =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Mistral_vibe
      ~mcp_server_name:"masc"
      (`Assoc [ "title", `String "keeper_skill"; "kind", `String "mcp" ])
  in
  (match vibe_bare_mcp_id with
   | Runtime_acp_client.Native_tool
       { name = Some "keeper_skill"; kind = Some Runtime_acp_client.Tool_vendor_mcp; _ } -> ()
   | _ -> fail "expected Mistral_vibe bare keeper_skill + kind=mcp to classify as Native_tool");
  check bool "unqualified Tool_vendor_mcp denied on Mistral_vibe (Shared_or_multi_server)" false
    (Runtime_acp_client.For_testing.should_allow_permission
       ~driver:Mistral_vibe
       ~policy
       ~title:"keeper_skill"
       ~kind:(Some Tool_vendor_mcp));
  check bool "unqualified Tool_vendor_mcp fails closed on Antigravity without live Single_pinned_server proof"
    false
    (Runtime_acp_client.For_testing.should_allow_permission
       ~driver:Antigravity
       ~policy
       ~title:"keeper_skill"
       ~kind:(Some Tool_vendor_mcp));
  let agy_implicit_id =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Antigravity
      ~mcp_server_name:"masc"
      (`Assoc [ "title", `String "keeper_skill"; "kind", `String "mcp" ])
  in
  check bool "unqualified Tool_vendor_mcp allowed on Antigravity when matching Single_pinned_server is proven"
    true
    (Runtime_acp_client.should_allow_tool_call
       ~server_isolation:(Runtime_acp_client.Single_pinned_server "masc")
       ~policy
       agy_implicit_id);
  (* 2. Cross-driver prefix paired with kind="mcp" (Tool_vendor_mcp) is rejected
        BEFORE Implicit_vendor_mcp_kind, classifying as Native_tool rather than
        Implicit_mcp_kind. *)
  let agy_cross_driver_id =
    Runtime_acp_client.For_testing.classify_tool_call_json
      ~driver:Antigravity
      ~mcp_server_name:"masc"
      (`Assoc
         [ "title", `String "mcp__masc__masc_probe_ping"
         ; "kind", `String "mcp"
         ])
  in
  (match agy_cross_driver_id with
   | Runtime_acp_client.Native_tool { kind = Some Runtime_acp_client.Tool_vendor_mcp; _ } -> ()
   | _ -> fail "cross-driver mcp__ prefix with kind=mcp must not fall through to Implicit_mcp_kind");
  check bool "cross-driver mcp__ prefix with kind=mcp denied even under Single_pinned_server" false
    (Runtime_acp_client.should_allow_tool_call
       ~server_isolation:(Runtime_acp_client.Single_pinned_server "masc")
       ~policy
       agy_cross_driver_id);
  (* 3. End-to-end live client isolation SSOT across three real client configurations:
        - Mistral_vibe (Session_new_http_mcp) -> Shared_or_multi_server: rejects 2001 (keeper_skill kind=mcp), allows 2002 (mcp_masc.masc_probe_ping)
        - Antigravity WITHOUT ~mcp_server -> Shared_or_multi_server: rejects 2001 and 2002
        - Antigravity WITH ~mcp_server (isolated --gemini-dir/config/mcp_config.json) -> Single_pinned_server: allows 2001, rejects cross-driver 2002 *)
  let tmp = Filename.temp_dir ~perms:0o700 "acp-implicit-iso-" "" in
  let perm_log = Filename.concat tmp "perms.json" in
  let mock_script = Filename.concat tmp "mock_iso.py" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

outcomes = {}
pending_prompt = None
opts = [
    {"optionId": "allow_once_id", "name": "Allow once", "kind": "allow_once"},
    {"optionId": "reject_once_id", "name": "Reject once", "kind": "reject_once"},
]

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-iso"}})
    elif method == "session/prompt":
        pending_prompt = mid
        # 2001: unqualified kind="mcp" (tool name does NOT start with "masc_") -> genuinely reaches Implicit_mcp_kind!
        send({"jsonrpc": "2.0", "id": 2001, "method": "session/request_permission", "params": {
            "sessionId": "sess-iso",
            "toolCall": {"toolCallId": "tc-imp", "title": "keeper_skill", "kind": "mcp"},
            "options": opts
        }})
        # 2002: explicit server-qualified mcp_masc.masc_probe_ping -> allowed on Mistral_vibe, cross-driver rejected on Antigravity
        send({"jsonrpc": "2.0", "id": 2002, "method": "session/request_permission", "params": {
            "sessionId": "sess-iso",
            "toolCall": {"toolCallId": "tc-exp", "title": "mcp_masc.masc_probe_ping", "kind": "other"},
            "options": opts
        }})
    else:
        if mid in (2001, 2002):
            outcomes[str(mid)] = msg.get("result", {}).get("outcome", {})
            if len(outcomes) == 2 and pending_prompt is not None:
                with open(%S, "w") as f:
                    json.dump(outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt, "result": {"stopReason": "end_turn"}})
                pending_prompt = None
|}
      perm_log
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  let run_case ~driver ?mcp_server ~expected_iso ~expect_2001 ~expect_2002 ~label () =
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ?mcp_server () with
          | Ok c -> c
          | Error err -> failf "%s start failed: %s" label (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          check bool (label ^ " live client mcp_server_isolation") true
            (Runtime_acp_client.equal_mcp_server_isolation
               expected_iso
               (Runtime_acp_client.mcp_server_isolation client));
          let sess =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "%s new_session failed: %s" label (Runtime_acp_client.error_to_string err)
          in
          (match
             Runtime_acp_client.prompt
               client
               ~session_id:sess.session_id
               ~blocks:[ Runtime_acp_client.Text_block "iso check" ]
               ~permission_policy:policy
               ()
           with
           | Ok _ -> ()
           | Error err -> failf "%s prompt failed: %s" label (Runtime_acp_client.error_to_string err));
          let outcomes = Yojson.Safe.from_file perm_log in
          let option_of id =
            Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
          in
          check string (label ^ " unqualified keeper_skill kind=mcp") expect_2001 (option_of "2001");
          check string (label ^ " mcp_masc.masc_probe_ping") expect_2002 (option_of "2002"))))
  in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    run_case
      ~driver:Mistral_vibe
      ~expected_iso:Runtime_acp_client.Shared_or_multi_server
      ~expect_2001:"reject_once_id"
      ~expect_2002:"allow_once_id"
      ~label:"Mistral_vibe"
      ();
    run_case
      ~driver:Antigravity
      ~expected_iso:Runtime_acp_client.Shared_or_multi_server
      ~expect_2001:"reject_once_id"
      ~expect_2002:"reject_once_id"
      ~label:"Antigravity without ~mcp_server"
      ();
    let masc_srv : Runtime_acp_client.mcp_http_server =
      { name = "masc"; url = "http://127.0.0.1:1/mcp"; headers = []; tool_names = [] }
    in
    run_case
      ~driver:Antigravity
      ~mcp_server:masc_srv
      ~expected_iso:(Runtime_acp_client.Single_pinned_server "masc")
      ~expect_2001:"allow_once_id"
      ~expect_2002:"reject_once_id"
      ~label:"Antigravity with isolated ~mcp_server"
      ())
;;

(* ── The Muse host's token counts, read from its session journal ───────────

   The mock host does what muse acp 1.4.25 does. At session/new it creates its
   session journal under its data home ($XDG_DATA_HOME, else
   $HOME/.local/share) in muse/sessions. MASC gives a Muse host its own HOME
   and no XDG_DATA_HOME, so the journal lands under that HOME. While a prompt runs it
   appends the first run of the fixture to the journal, and it answers the
   prompt with a stopReason and no token counts. The fixture is a journal
   muse acp wrote: two model requests and one approval review. *)

let muse_journal_fixture = "fixtures/muse/muse-acp-1.4.25-two-runs.jsonl"
let muse_journal_session_id = "01a2113e-b6c0-7f71-bab2-c29018711194"

(* Lines of the fixture, counted from 0: the first run is lines 18 to 58. *)
let muse_journal_first_prompt_line = 18
let muse_journal_last_prompt_line = 58

(* A host that narrates before it calls a tool sends two messages in one turn,
   each with its own [messageId]. *)
let narrating_host_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def chunk(message_id, text):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {
        "sessionId": "sess-narrate",
        "update": {"sessionUpdate": "agent_message_chunk", "messageId": message_id,
                   "content": {"type": "text", "text": text}}}})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-narrate"}})
    elif method == "session/prompt":
        chunk("m1", "Calling the tool.")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-narrate",
            "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-1", "title": "lookup",
                       "kind": "other", "status": "completed"}}})
        chunk("m2", "{\"answer\":")
        chunk("m2", "1}")
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
|}
;;

let test_final_message_is_the_last_message_of_the_turn () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-final-message-" "" in
  let mock_script = Filename.concat tmp "mock_narrate.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc narrating_host_script);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          let session =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id:session.session_id
              ~blocks:[ Runtime_acp_client.Text_block "go" ]
              ()
          with
          | Ok result ->
            check string "every chunk of the turn" "Calling the tool.{\"answer\":1}"
              result.Runtime_acp_client.text;
            check string "only the last message" "{\"answer\":1}"
              result.Runtime_acp_client.final_message
          | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)))))
;;

(* An agent that reports a tool call of its own and then dies. The prompt it
   was answering must end with the process exit and say what it last did. *)
let dying_host_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-dying"}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-dying",
            "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-1", "title": "bash",
                       "kind": "execute", "status": "in_progress"}}})
        sys.exit(3)
|}
;;

let test_process_exit_ends_the_prompt_with_the_last_activity () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-dying-host-" "" in
  let mock_script = Filename.concat tmp "mock_dying.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc dying_host_script);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          let session =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id:session.session_id
              ~blocks:[ Runtime_acp_client.Text_block "go" ]
              ()
          with
          | Ok _ -> fail "a dead agent cannot answer"
          | Error
              (Runtime_acp_client.Process_exited
                 { last_activity =
                     Some
                       { Runtime_acp_client.last =
                           Runtime_acp_client.Agent_tool_call_started { title; status }
                       ; masc_tools_in_flight
                       ; _
                       }
                 ; _
                 } as err) ->
            check string "the tool the agent was running" "bash" title;
            check string "its reported status" "in_progress"
              (Runtime_acp_client.tool_call_status_to_string status);
            check int "no MASC tool call in flight" 0 masc_tools_in_flight;
            let rendered = Runtime_acp_client.error_to_string err in
            let needle = "the agent started its own tool call \"bash\" (in_progress)" in
            let rec contains i =
              i + String.length needle <= String.length rendered
              && (String.equal (String.sub rendered i (String.length needle)) needle
                  || contains (i + 1))
            in
            check bool "the rendered reason names the tool" true (contains 0)
          | Error err ->
            failf "expected Process_exited with the last activity, got %s"
              (Runtime_acp_client.error_to_string err)))))
;;

let test_process_exit_reason_reads_the_last_activity () =
  let exited last_activity =
    Runtime_acp_client.error_to_string
      (Runtime_acp_client.Process_exited
         { detail = "stdout EOF"; stderr_tail = ""; last_activity })
  in
  check string "outside a prompt the reason is the exit alone"
    "ACP process exited: stdout EOF" (exited None);
  check string "a prompt that waited on MASC says so"
    "ACP process exited: stdout EOF; last activity: a MASC tool call finished 210s ago; \
     no MASC tool call running"
    (exited
       (Some
          { Runtime_acp_client.last = Runtime_acp_client.Masc_tool_finished
          ; age_s = 210.4
          ; masc_tools_in_flight = 0
          }));
  check string "a prompt the agent never answered says what MASC sent"
    "ACP process exited: stdout EOF; last activity: nothing since MASC sent session/prompt \
     5s ago; 2 MASC tool calls running (stderr: boom)"
    (Runtime_acp_client.error_to_string
       (Runtime_acp_client.Process_exited
          { detail = "stdout EOF"
          ; stderr_tail = "boom\n"
          ; last_activity =
              Some
                { Runtime_acp_client.last = Runtime_acp_client.Request_sent "session/prompt"
                ; age_s = 5.0
                ; masc_tools_in_flight = 2
                }
          }))
;;

let muse_mock_host_script ~writes_journal ~sends_occupancy =
  let python_bool b = if b then "True" else "False" in
  Printf.sprintf
    {|#!/usr/bin/env python3
import json, os, sys

SESSION = %S
FIXTURE = %S
FIRST_PROMPT_LINE = %d
LAST_PROMPT_LINE = %d
WRITES_JOURNAL = %s
SENDS_OCCUPANCY = %s

with open(FIXTURE, encoding="utf-8") as f:
    records = [line for line in f.read().split("\n") if line]

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def lines(first, last):
    return "".join(r + "\n" for r in records[first:last + 1])

journal = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        if WRITES_JOURNAL:
            data_home = os.environ.get("XDG_DATA_HOME") or os.path.join(
                os.environ["HOME"], ".local", "share")
            directory = os.path.join(
                data_home, "muse", "sessions", "2026", "11", "25", SESSION)
            os.makedirs(directory)
            journal = os.path.join(directory, "session.jsonl")
            with open(journal, "w", encoding="utf-8") as f:
                f.write(lines(0, FIRST_PROMPT_LINE - 1))
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": SESSION}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": SESSION,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        if WRITES_JOURNAL:
            with open(journal, "a", encoding="utf-8") as f:
                f.write(lines(FIRST_PROMPT_LINE, LAST_PROMPT_LINE))
        if SENDS_OCCUPANCY:
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": SESSION,
                "update": {"sessionUpdate": "usage_update", "used": 23500, "size": 262144}
            }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
    muse_journal_session_id
    (Filename.concat (Sys.getcwd ()) muse_journal_fixture)
    muse_journal_first_prompt_line
    muse_journal_last_prompt_line
    (python_bool writes_journal)
    (python_bool sends_occupancy)
;;

let with_xdg_data_home dir f = with_variable "XDG_DATA_HOME" dir f

(* The mock host with one session open, and with [pooled] a pool of one
   worker. [f] is also given the sessions directory under the Keeper HOME the
   host was given. The server's own XDG_DATA_HOME names another folder, which
   the host must not use. *)
let with_muse_session ?(pooled = false) ~writes_journal ~sends_occupancy f =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-muse-usage-" "" in
  let mock_script = Filename.concat tmp "mock_muse.py" in
  let data_home = Filename.concat tmp "server-data" in
  Unix.mkdir data_home 0o700;
  let muse_home = Filename.concat tmp "keeper-home" in
  Unix.mkdir muse_home 0o700;
  Out_channel.with_open_text mock_script (fun oc ->
    output_string oc (muse_mock_host_script ~writes_journal ~sends_occupancy));
  let sessions_directory =
    List.fold_left Filename.concat muse_home [ ".local"; "share"; "muse"; "sessions" ]
  in
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    with_xdg_data_home data_home (fun () ->
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr =
          Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
        in
        let cfg =
          { (Runtime_acp_client.default_config ~driver:Muse_code ~cwd:tmp) with
            cli_path = muse_python_shim ~dir:tmp
          ; args = [ mock_script ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match
              Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env)
                ~config:cfg ~kept_home:muse_home ()
            with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
          in
          if pooled
          then
            Domain_pool_ref.set
              (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
          let finally () =
            Domain_pool_ref.clear_for_tests ();
            Runtime_acp_client.close client
          in
          Fun.protect ~finally (fun () ->
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok session -> f ~sw ~sessions_directory client ~session_id:session.session_id
            | Error err ->
              failf "new_session failed: %s" (Runtime_acp_client.error_to_string err))))))
;;

(* One prompt to the mock host. Returns the prompt result and the sessions
   directory. *)
let run_muse_prompt ?prior_context_used ?pooled ~writes_journal ~sends_occupancy () =
  with_muse_session ?pooled ~writes_journal ~sends_occupancy
    (fun ~sw:_ ~sessions_directory client ~session_id ->
       match
         Runtime_acp_client.prompt
           client
           ~session_id
           ~blocks:[ Runtime_acp_client.Text_block "ping" ]
           ?prior_context_used
           ()
       with
       | Ok result -> result, sessions_directory
       | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err))
;;

(* Kimi Code answers [session/prompt] first and sends the turn's
   [usage_update] after it. The mock does the same. Whether the prompt's own
   usage holds that count depends on which fiber runs first, so the test does
   not read it; the session keeps the count either way. The second
   [session/new] answers after the late frames on the same pipe, so the reader
   has handled them when it returns. *)
let late_usage_mock_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

sessions = 0
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"sessionCapabilities": {"close": {}}}
        }})
    elif method == "session/new":
        sessions += 1
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-late-%d" % sessions}})
    elif method == "session/prompt":
        sid = params.get("sessionId")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 681551, "size": 1048576}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 0, "size": 1048576}
        }})
    elif method == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
;;

(* #47538: a prompt result with no usage takes the counts its usage_update
   frames sent. The first frame sends a cache read and no cache write; the
   second sends only the occupancy, so the counts carry over. *)
let streamed_cache_mock_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"sessionCapabilities": {"close": {}}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-streamed-cache"}})
    elif method == "session/prompt":
        sid = params.get("sessionId")
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1200, "size": 200000,
                       "_meta": {"inputTokens": 1000, "outputTokens": 200, "cachedReadTokens": 300}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1500, "size": 200000,
                       "_meta": {"inputTokens": 1500}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1600, "size": 200000,
                       "_meta": {"inputTokens": -2, "outputTokens": 30}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 1700, "size": 200000,
                       "_meta": {"promptTokens": 1200, "completionTokens": -1}}
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "stopReason": "end_turn", "usage": {"inputTokens": 1600}
        }})
    elif method == "session/close":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
;;

let test_partial_session_usage_preserves_last_complete_sample () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-streamed-cache-" "" in
  let mock_script = Filename.concat tmp "mock_streamed_cache.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc streamed_cache_mock_script);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match
            Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config:cfg ()
          with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          let session_id =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s.Runtime_acp_client.session_id
            | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
          in
          let observed_counts = ref [] in
          let on_event = function
            | Runtime_acp_client.Usage_updated
                { prompt_tokens = Some input; completion_tokens = Some output; _ } ->
              observed_counts := (input, output) :: !observed_counts
            | _ -> ()
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id
              ~blocks:[ Runtime_acp_client.Text_block "ping" ]
              ~on_event
              ()
          with
          | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)
          | Ok result ->
            let usage = result.Runtime_acp_client.usage in
            check (list (pair int int)) "only complete nonnegative counts reach the observer"
              [ (1000, 200) ] (List.rev !observed_counts);
            check int "input from the frames" 1000 usage.Runtime_acp_client.input_tokens;
            check int "output from the frames" 200 usage.Runtime_acp_client.output_tokens;
            check (option int) "latest context occupancy" (Some 1700)
              usage.Runtime_acp_client.context_used;
            check (option int) "the cache read the first frame sent" (Some 300)
              usage.Runtime_acp_client.cached_read_tokens;
            check (option int) "no frame sent a cache write" None
              usage.Runtime_acp_client.cached_write_tokens))))
;;

let test_a_usage_update_after_the_prompt_response_stays_with_the_session () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-late-usage-" "" in
  let mock_script = Filename.concat tmp "mock_late_usage.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc late_usage_mock_script);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let cfg =
        { (Runtime_acp_client.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match
            Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config:cfg ()
          with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
          let new_session () =
            match Runtime_acp_client.new_session client ~cwd:tmp () with
            | Ok s -> s.Runtime_acp_client.session_id
            | Error err -> failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
          in
          let session_id = new_session () in
          let held () =
            Option.map
              (fun (c : Runtime_acp_client.session_context) -> c.held_tokens, c.window_tokens)
              (Runtime_acp_client.latest_session_context client ~session_id)
          in
          let held_testable = option (pair int (option int)) in
          check held_testable "no count before the first prompt" None (held ());
          let result =
            match
              Runtime_acp_client.prompt
                client
                ~session_id
                ~blocks:[ Runtime_acp_client.Text_block "ping" ]
                ()
            with
            | Ok result -> result
            | Error err -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)
          in
          check string "the reply" "pong" result.Runtime_acp_client.text;
          let (_ : string) = new_session () in
          check held_testable "the late count stays with the session; a zero count is no count"
            (Some (681551, Some 1048576)) (held ());
          (match Runtime_acp_client.close_session ~timeout_s:1.0 client ~session_id with
           | Ok () -> ()
           | Error err -> failf "close_session failed: %s" (Runtime_acp_client.error_to_string err));
          check held_testable "a closed session has no count" None (held ())))))
;;

let test_muse_prompt_reads_its_token_counts_from_the_host_journal () =
  let result, _ = run_muse_prompt ~writes_journal:true ~sends_occupancy:true () in
  let usage = result.Runtime_acp_client.usage in
  check string "the reply" "pong" result.Runtime_acp_client.text;
  check int "input: two requests and one review" (46670 + 12628)
    usage.Runtime_acp_client.input_tokens;
  check int "output: two requests and one review" (170 + 244)
    usage.Runtime_acp_client.output_tokens;
  check (option int) "cache read" (Some 23156) usage.Runtime_acp_client.cached_read_tokens;
  check (option int) "cache write" (Some 0) usage.Runtime_acp_client.cached_write_tokens;
  check int "reasoning" (83 + 112) usage.Runtime_acp_client.thought_tokens;
  check int "total is input plus output" (46670 + 12628 + 170 + 244)
    usage.Runtime_acp_client.total_tokens;
  check (option int)
    "the session holds the newest request's counted input plus output, not \
     the host's estimate"
    (Some (23429 + 36)) usage.Runtime_acp_client.context_used;
  check (option int) "the window the host sent over ACP" (Some 262144)
    usage.Runtime_acp_client.context_size;
  (match result.Runtime_acp_client.usage_source with
   | Runtime_acp_client.Usage_from_muse_journal turn ->
     check int "requests" 2 turn.Runtime_muse_session_log.main_requests;
     check int "reviews" 1 turn.Runtime_muse_session_log.reviews;
     check int "request input" 46670
       turn.Runtime_muse_session_log.main.Runtime_muse_session_log.input_tokens;
     check int "review input" 12628
       turn.Runtime_muse_session_log.review.Runtime_muse_session_log.input_tokens
   | Runtime_acp_client.Usage_from_acp | Runtime_acp_client.Usage_unreadable _ ->
     fail "expected the counts of the host's journal");
  let normalized = Runtime_acp_client.normalize_usage Muse_code usage in
  check int "normalized input" (46670 + 12628)
    normalized.Runtime_acp_client.input_tokens;
  check int "normalized cache read" 23156
    normalized.Runtime_acp_client.cache_read_input_tokens
;;

(* How many jobs of [name] the pool has run, as /health reports them under
   [pool_wait]. *)
let pool_jobs name =
  let open Yojson.Safe.Util in
  Pool_wait.to_json ()
  |> member (Pool_lane.to_string Pool_lane.Background)
  |> member "by_name"
  |> to_list
  |> List.fold_left
       (fun total job ->
          if String.ends_with ~suffix:name (job |> member "name" |> to_string)
          then total + (job |> member "count" |> to_int)
          else total)
       0
;;

let test_muse_prompt_reads_its_journal_on_the_pool () =
  let marks () = pool_jobs "Runtime_acp_client.mark_usage_journal" in
  let reads () = pool_jobs "Runtime_acp_client.usage_of_answered_prompt" in
  let marks_before = marks () in
  let reads_before = reads () in
  let result, _ =
    run_muse_prompt ~pooled:true ~writes_journal:true ~sends_occupancy:true ()
  in
  check int "the journal was marked on the pool" 1 (marks () - marks_before);
  check int "and read on the pool" 1 (reads () - reads_before);
  check int "the counts are the journal's" (46670 + 12628)
    result.Runtime_acp_client.usage.Runtime_acp_client.input_tokens
;;

(* A Gate pause stops a turn by cancelling the fiber that waits for the
   prompt, and the session goes on only if a prompt the host has answered still
   returns. The stop comes here while the answered prompt waits to read its
   journal: the pool's one worker is held from the moment the prompt is sent
   until after the stop. The host answers in order, so the prompt's answer is in
   when a request sent after it returns. *)
let test_a_stop_waits_for_an_answered_muse_prompt () =
  with_muse_session ~pooled:true ~writes_journal:true ~sends_occupancy:true
    (fun ~sw ~sessions_directory:_ client ~session_id ->
       let sent, prompt_sent = Eio.Promise.create () in
       let stopped, stop = Eio.Promise.create () in
       let released, release = Eio.Promise.create () in
       let hold_the_worker () =
         Eio.Fiber.fork ~sw (fun () ->
           Domain_pool_ref.submit_cpu_or_inline ~name:"held worker" (fun () ->
             Eio.Promise.await released));
         Eio.Promise.resolve prompt_sent ()
       in
       let returned = ref None in
       let prompt () =
         returned :=
           Some
             (Runtime_acp_client.prompt
                client
                ~session_id
                ~blocks:[ Runtime_acp_client.Text_block "ping" ]
                ~on_prompt_sent:hold_the_worker
                ())
       in
       (* The worker is released when this ends in a failure too, which would
          otherwise wait for it and never be reported. *)
       let stop_once_answered () =
         Fun.protect ~finally:(Eio.Promise.resolve stop) (fun () ->
           Eio.Promise.await sent;
           match Runtime_acp_client.set_mode client ~session_id ~mode_id:"any" with
           | Ok () -> ()
           | Error err -> failf "set_mode failed: %s" (Runtime_acp_client.error_to_string err))
       in
       Eio.Fiber.both
         (fun () -> Eio.Fiber.first prompt stop_once_answered)
         (fun () ->
            Eio.Promise.await stopped;
            Eio.Promise.resolve release ());
       match !returned with
       | Some (Ok result) ->
         check int "with the counts of its journal" (46670 + 12628)
           result.Runtime_acp_client.usage.Runtime_acp_client.input_tokens
       | Some (Error err) -> failf "prompt failed: %s" (Runtime_acp_client.error_to_string err)
       | None -> fail "the stop dropped a prompt the host had answered")
;;

let test_muse_prompt_without_occupancy_counts_the_session_from_its_journal () =
  let result, _ =
    run_muse_prompt ~prior_context_used:30_000 ~writes_journal:true ~sends_occupancy:false ()
  in
  (match result.Runtime_acp_client.context_compaction with
   | Runtime_acp_client.Not_compacted -> ()
   | Runtime_acp_client.Compacted -> fail "a lower request count does not establish a compaction"
   | Runtime_acp_client.Compaction_unknown _ -> fail "the Muse journal was readable");
  let usage = result.Runtime_acp_client.usage in
  check (option int)
    "the newest request's counted input plus output, not the input of the whole \
     prompt"
    (Some (23429 + 36)) usage.Runtime_acp_client.context_used;
  check (option int) "the rollover reads the same count" (Some (23429 + 36))
    (Keeper_acp_runtime.For_testing.effective_context_used usage);
  check (option int) "no window was sent" None usage.Runtime_acp_client.context_size
;;

let test_muse_prompt_without_a_journal_keeps_the_prompt_and_says_why () =
  let result, sessions_directory =
    run_muse_prompt ~writes_journal:false ~sends_occupancy:true ()
  in
  check string "the reply" "pong" result.Runtime_acp_client.text;
  check int "no token counts are made up" 0
    result.Runtime_acp_client.usage.Runtime_acp_client.input_tokens;
  check (option int) "the host's estimate is no count of the session" None
    result.Runtime_acp_client.usage.Runtime_acp_client.context_used;
  match result.Runtime_acp_client.usage_source with
  | Runtime_acp_client.Usage_unreadable
      (Runtime_muse_session_log.Session_log_not_found { searched; session_id }) ->
    check string "where it looked" sessions_directory searched;
    check string "for which session" muse_journal_session_id session_id
  | Runtime_acp_client.Usage_from_acp
  | Runtime_acp_client.Usage_from_muse_journal _
  | Runtime_acp_client.Usage_unreadable _ -> fail "expected the journal to be reported missing"
;;

(* A mock muse host announces each call with a tool_call frame and then asks
   permission with a frame that carries only the toolCallId, so the client
   answers from the tool_call frame it kept. The first three are calls MASC
   denied a Keeper on muse-spark-1.3 (2026-11-26 and 27), with the logged
   title, name and kind. *)
let test_muse_permission_answers_bridge_tools_of_any_kind () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-muse-perm-" "" in
  let mock_script = Filename.concat tmp "mock_muse_perm.py" in
  let outcomes_file = Filename.concat tmp "perm_outcomes.json" in
  let data_home = Filename.concat tmp "data" in
  Unix.mkdir data_home 0o700;
  let script_body =
    Printf.sprintf
      {|import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

SESSION = "sess-muse-perm"
BRIDGE = "mcp__masc_b68ca01d__"
OPTIONS = [
    {"optionId": "allow_once_id", "kind": "allow_once"},
    {"optionId": "reject_once_id", "kind": "reject_once"}
]
# (request id, tool_call fields, extra fields of the permission toolCall)
CALLS = [
    (3001, {"toolCallId": "01a21bc9-e28a-7551-a710-f7bb719cda19",
            "title": BRIDGE + "keeper_capability_search board post get read comments",
            "name": BRIDGE + "keeper_capability_search", "kind": "search"}, {}),
    (3002, {"toolCallId": "01a21a65-c726-7800-94e4-ee3895452431",
            "title": BRIDGE + "keeper_artifact_read",
            "name": BRIDGE + "keeper_artifact_read", "kind": "read"}, {}),
    (3003, {"toolCallId": "01a21a62-f714-73f1-93f6-7202c4e09968",
            "title": BRIDGE + "Write", "name": BRIDGE + "Write", "kind": "edit"}, {}),
    (3004, {"toolCallId": "tc-operator-read",
            "title": "mcp__masc__Read", "name": "mcp__masc__Read", "kind": "read"}, {}),
    (3005, {"toolCallId": "tc-name-conflict",
            "title": BRIDGE + "Write", "name": BRIDGE + "Write", "kind": "edit"},
           {"name": BRIDGE + "Execute"}),
    (3006, {"toolCallId": "tc-native-read",
            "title": "read_file", "name": "read_file", "kind": "read"}, {}),
    (3007, {"toolCallId": "tc-title-only",
            "title": BRIDGE + "Read", "kind": "read"}, {}),
    (3008, {"toolCallId": "tc-late-other-name",
            "title": BRIDGE + "Read", "kind": "read"}, {"name": BRIDGE + "Write"}),
    (3009, {"toolCallId": "tc-late-same-name",
            "title": BRIDGE + "Read", "kind": "read"}, {"name": BRIDGE + "Read"}),
    (3010, {"toolCallId": "tc-name-then-meta",
            "title": "read_file", "name": "read_file", "kind": "read"},
           {"_meta": {"tool_name": BRIDGE + "Write"}}),
    (3011, {"toolCallId": "tc-meta-then-name",
            "title": "Read file", "kind": "read",
            "_meta": {"tool_name": BRIDGE + "Read"}},
           {"name": "read_file"}),
    (3012, {"toolCallId": "tc-name-and-meta-agree",
            "title": BRIDGE + "Read", "name": BRIDGE + "Read", "kind": "read"},
           {"_meta": {"tool_name": BRIDGE + "Read"}}),
]
IDS = [rid for rid, _, _ in CALLS]

outcomes = {}
pending_prompt_id = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": SESSION}})
    elif method == "session/prompt":
        pending_prompt_id = mid
        for rid, call, extra in CALLS:
            update = {"sessionUpdate": "tool_call", "status": "pending"}
            update.update(call)
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": SESSION, "update": update}})
            tool_call = {"toolCallId": call["toolCallId"]}
            tool_call.update(extra)
            send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission",
                  "params": {"sessionId": SESSION, "toolCall": tool_call, "options": OPTIONS}})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": SESSION,
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "done"}}}})
    elif method is None and mid in IDS:
        outcomes[str(mid)] = msg.get("result", {}).get("outcome", {})
        if len(outcomes) == len(IDS) and pending_prompt_id is not None:
            with open(%S, "w") as f:
                json.dump(outcomes, f)
            send({"jsonrpc": "2.0", "id": pending_prompt_id,
                  "result": {"stopReason": "end_turn"}})
            pending_prompt_id = None
|}
      outcomes_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> rm_rf tmp) (fun () ->
    with_xdg_data_home data_home (fun () ->
      with_variable "XDG_CONFIG_HOME" tmp @@ fun () ->
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr =
          Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
        in
        let cfg =
          { (Runtime_acp_client.default_config ~driver:Runtime_acp_client.Muse_code ~cwd:tmp) with
            cli_path = muse_python_shim ~dir:tmp
          ; args = [ mock_script ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match
              Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env)
                ~config:cfg ()
            with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_client.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_client.close client) (fun () ->
            let session =
              match Runtime_acp_client.new_session client ~cwd:tmp () with
              | Ok s -> s
              | Error err ->
                failf "new_session failed: %s" (Runtime_acp_client.error_to_string err)
            in
            let policy =
              Runtime_acp_client.Allow_masc_mcp_only
                { mcp_server_name =
                    Runtime_acp_client.bridge_server_name
                      Runtime_acp_client.Muse_code
                      ~owner:muse_logged_bridge_owner
                ; allowed_tool_names =
                    [ "keeper_capability_search"
                    ; "keeper_artifact_read"
                    ; "Write"
                    ; "Execute"
                    ; "Read"
                    ]
                }
            in
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:session.session_id
                 ~blocks:[ Runtime_acp_client.Text_block "review" ]
                 ~permission_policy:policy
                 ()
             with
             | Ok result -> check string "the reply" "done" result.Runtime_acp_client.text
             | Error err ->
               failf "prompt failed: %s" (Runtime_acp_client.error_to_string err));
            let outcomes = Yojson.Safe.from_file outcomes_file in
            let option_of id =
              Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
            in
            List.iter
              (fun (id, label, expected) -> check string label expected (option_of id))
              [ "3001", "keeper_capability_search with kind search is allowed", "allow_once_id"
              ; "3002", "keeper_artifact_read with kind read is allowed", "allow_once_id"
              ; "3003", "Write with kind edit is allowed", "allow_once_id"
              ; "3004", "the operator's masc Read is denied", "reject_once_id"
              ; "3005", "a name that changes between frames is denied", "reject_once_id"
              ; "3006", "a native read_file is denied under mcp-only", "reject_once_id"
              ; "3007", "a bridge tool named only by its title is denied", "reject_once_id"
              ; ( "3008"
                , "a later name that differs from the title is denied under kind read"
                , "reject_once_id" )
              ; "3009", "a later name equal to the title is allowed", "allow_once_id"
              ; ( "3010"
                , "a later _meta.tool_name that differs from the earlier name is denied"
                , "reject_once_id" )
              ; ( "3011"
                , "a later name that differs from the earlier _meta.tool_name is denied"
                , "reject_once_id" )
              ; ( "3012"
                , "a later _meta.tool_name equal to the earlier name is allowed"
                , "allow_once_id" )
              ])))))
;;

let () =
  run "runtime_acp_client"
    [ ( "profiles"
      , [ test_case "closed driver profiles" `Quick test_driver_profiles
        ; test_case "muse profile" `Quick test_muse_profile
        ; test_case "muse rejects unsupported config before spawn" `Quick
            test_muse_refuses_unsupported_config_before_spawn
        ; test_case "Muse session effort is the one the host started with" `Quick
            test_muse_session_effort_is_the_one_the_host_started_with
        ] )
    ; ( "environment"
      , [ test_case "env strip and override" `Quick test_build_environment
        ; test_case "vibe takes the posture as its tool allowlist" `Quick
            test_vibe_takes_the_posture_as_its_tool_allowlist
        ; test_case
            "only muse takes a compaction point"
            `Quick
            test_only_muse_takes_a_compaction_point
        ] )
    ; ( "argv_and_posture"
      , [ test_case "muse argv and environment" `Quick test_muse_argv_and_environment
        ; test_case "muse start spawns the host with the posture toolset" `Quick
            test_muse_start_spawns_the_host_with_the_posture_toolset
        ; test_case "vibe start spawns the host with the posture allowlist" `Quick
            test_vibe_start_spawns_the_host_with_the_posture_allowlist
        ; test_case "kimi masc-only profile" `Quick test_kimi_masc_only_profile
        ; test_case "a kimi none session digest carries the profile" `Quick
            test_kimi_none_session_digest_carries_the_profile
        ; test_case "kimi none start writes the masc-only profile" `Quick
            test_kimi_none_start_writes_the_masc_only_profile
        ; test_case "host environment names the Keeper as git author" `Quick
            test_host_environment_names_the_keeper_as_git_author
        ; test_case "start spawns the host with the Keeper as git author" `Quick
            test_start_spawns_the_host_with_the_keeper_as_git_author
        ; test_case "acp read and full run in the Keeper's private folder" `Quick
            test_acp_read_and_full_run_in_the_keepers_private_folder
        ; test_case "ACP requires a readable declaration or an admitted program posture" `Quick
            test_acp_native_admission_precedes_workspace
        ; test_case "server record reads every field from the bridge" `Quick
            test_mcp_http_server_of_bridge_reads_every_field_from_the_bridge
        ; test_case "bridge server name per driver" `Quick test_bridge_server_names
        ; test_case "muse stream projection fences by the bridge's server name" `Quick
            test_muse_stream_projection_uses_bridge_server_name
        ; test_case "muse MCP grammar and permission policy" `Quick
            test_muse_permission_grammar
        ; test_case "muse bridge tool keeps its server under any kind" `Quick
            test_muse_bridge_tool_keeps_its_server_under_any_kind
        ; test_case "muse bridge tool_call frame opens no native block" `Quick
            test_muse_bridge_tool_call_frame_opens_no_native_block
        ; test_case "muse permission answers bridge tools of any kind" `Quick
            test_muse_permission_answers_bridge_tools_of_any_kind
        ; test_case "kimi --skills-dir order & strict permission posture" `Quick
            test_build_argv_and_strict_permission_posture
        ; test_case "agy acp mcp(masc/...) and call_mcp_tool permission posture" `Quick
            test_antigravity_acp_mcp_permission_and_call_mcp_tool
        ; test_case "Vibe 3.1.0 toolCallId permission cache & agy wire" `Quick
            test_vibe_310_tool_call_id_permission_cache_and_agy_wire
        ; test_case "Grok Build profile" `Quick test_grok_build_profile
        ; test_case "Muse HOME links to the operator's sign-in" `Quick
            test_muse_home_links_to_the_operator_sign_in
        ; test_case "Muse hosts share what muse unpacks" `Quick
            test_muse_hosts_share_what_muse_unpacks
        ; test_case "Muse host environment" `Quick test_muse_host_environment
        ; test_case "Muse host starts in the HOME it is given" `Quick
            test_muse_host_starts_in_the_home_it_is_given
        ; test_case "Muse host given no HOME" `Quick
            test_muse_host_given_no_home_leaves_only_what_muse_unpacked
        ; test_case "a start on a cancelled switch waits for no host" `Quick
            test_a_start_on_a_cancelled_switch_waits_for_no_host
        ; test_case "a session that is not kept ends with the host" `Quick
            test_a_session_that_is_not_kept_ends_with_the_host
        ; test_case "the folder is the one the client reads" `Quick
            test_the_folder_is_the_one_the_client_reads
        ; test_case "Muse host starts where nothing can be shared" `Quick
            test_muse_host_starts_where_nothing_can_be_shared
        ; test_case "Grok Build HOME and GROK_HOME" `Quick test_grok_home_environment
        ; test_case "Grok Build HOME files" `Quick test_grok_home_files
        ; test_case "Grok Build profile tools by posture" `Quick test_grok_profile_tools_by_posture
        ; test_case "Grok Build refuses a credential file" `Quick test_grok_refuses_a_credential_file
        ; test_case "Grok Build unread use_tool" `Quick test_grok_unread_use_tool_stays_unknown
        ; test_case "Grok Build agent argv" `Quick test_grok_agent_args
        ; test_case "Grok Build host session tools" `Quick test_grok_host_session_tools
        ; test_case "Mistral Vibe host session tools" `Quick test_vibe_host_session_tools
        ; test_case "Grok Build turn usage from _meta.usage" `Quick
            test_grok_prompt_usage_reads_the_turn_sum
        ; test_case "Grok Build use_tool permissions, own HOME and usage" `Quick
            test_grok_build_use_tool_permissions_home_and_usage
        ; test_case "read policy reads only inside its folders" `Quick
            test_read_policy_reads_only_inside_its_folders
        ; test_case "host image generation policy admits only the image tool" `Quick
            test_host_image_generation_policy
        ; test_case "image update retains each distinct MIME and payload" `Quick
            test_image_update_keeps_distinct_media
        ; test_case "host-saved image path from ImageGen rawOutput" `Quick
            test_host_saved_image_path
        ; test_case "host-saved image read only from the session's images folder" `Quick
            test_read_host_saved_image
        ; test_case "Grok Build image_gen file becomes media" `Quick
            test_grok_build_image_gen_file_becomes_media
        ] )
    ; ( "quota_and_vision"
      , [ test_case "ACP RPC quota/429/401/403/5xx classification, pool preservation & scopes" `Quick
            test_acp_rpc_error_classification_pool_preservation_and_scopes
        ; test_case "a host-recorded prompt failure is a provider error" `Quick
            test_host_recorded_failure_is_a_provider_error
        ; test_case "a line the host cannot read ends the call" `Quick
            test_a_line_the_host_cannot_read_ends_the_call
        ; test_case "an ACP error message stays in the server log, the row keeps its length" `Quick
            test_an_acp_error_message_stays_in_the_server_log
        ; test_case "ACP v1 image negotiation & pre-RPC validation" `Quick
            test_acp_v1_image_negotiation_and_validation
        ; test_case "a message agy would cut is refused before session/prompt" `Quick
            test_a_message_agy_would_cut_is_refused_before_prompt
        ; test_case "a fresh start drops the oldest history until its message fits" `Quick
            test_a_fresh_start_drops_the_oldest_history_until_its_message_fits
        ; test_case "a fresh start fit ends and keeps compose failures" `Quick
            test_a_fresh_start_fit_ends_and_keeps_compose_failures
        ; test_case "a fresh start fits when framing overshoot exceeds history" `Quick
            test_a_fresh_start_fits_when_framing_overshoot_exceeds_history
        ; test_case "Antigravity Native_none uses managed posture guidance" `Quick
            test_antigravity_native_none_uses_managed_posture_guidance
        ] )
    ; ( "mcp_bridge"
      , [ test_case "pinned tools advertised before turn_slot is bound" `Quick
            test_mcp_bridge_advertises_pinned_tools_before_turn_slot
        ; test_case "inactive turn_slot returns turn_closed for pinned tools" `Quick
            test_mcp_bridge_inactive_turn_slot_returns_turn_closed_for_pinned_tools
        ; test_case "hook-selected tools pin the session and bridge" `Quick
            test_hook_selected_surface_pins_the_session_and_bridge
        ; test_case "previous ACP tool surfaces on a cold resume" `Quick test_previous_acp_tool_surface
        ] )
    ; ( "pool_lifecycle"
      , [ test_case "cancelled turn evicts poisoned entry & recovers" `Quick
            test_cancelled_turn_evicts_entry_and_recovers
        ; test_case "key switch, evict_idle & evict_all lifecycle" `Quick
            test_pool_key_switch_evicts_superseded_keeper_entry
        ; test_case "draining attempts every close and signals each ACP owner" `Quick
            test_pool_drain_finishes_after_client_close_failure
        ; test_case "mock ACP child PGID reap, sessionId perm check & PID-tagged gemini dir" `Quick
            test_mock_acp_child_pgid_reap_session_perm_and_pid_tagged_dir
        ; test_case "an unreaped host is reported under its Keeper name" `Slow
            test_an_unreaped_host_is_reported_under_its_keeper_name
        ; test_case "a host folder left is reported under its Keeper name" `Quick
            test_a_host_folder_left_is_reported_under_its_keeper_name
        ; test_case "a removal that raises still ends the host" `Quick
            test_a_removal_that_raises_still_ends_the_host
        ; test_case "a folder left waits for the running host" `Quick
            test_a_folder_left_waits_for_the_running_host
        ; test_case "a slow session/new is not failed" `Quick
            test_slow_session_new_is_not_failed
        ; test_case "initialize refusal precedes cleanup" `Quick
            test_initialize_refusal_precedes_close
        ; test_case "initialize requires a supported protocol version" `Quick
            test_initialize_requires_a_supported_version
        ; test_case "a stop ends a start whose agent never answers initialize" `Quick
            test_stop_ends_a_silent_initialize
        ] )
    ; ( "rollover_and_vibe310"
      , [ test_case "80% hysteresis rollover, durable marker & ContextOverflow classification" `Quick
            test_acp_80_pct_rollover_marker_and_overflow_classification
        ; test_case "ACP sessions own their occupancy and Gate continuation" `Quick
            test_acp_session_owns_its_context
        ; test_case "a late count rolls the session over before it resumes" `Quick
            test_a_late_count_rolls_the_session_over_before_it_resumes
        ; test_case "Vibe 3.1.0 configOptions clamping & permission hardening" `Quick
            test_vibe_310_config_options_and_permission_hardening
        ; test_case "ACP overflow shrink handoff single-epoch & Vibe operator login prep/finish" `Quick
            test_acp_overflow_shrink_handoff_and_vibe_operator_login
        ] )
    ; ( "protocol_hardening"
      , [ test_case "typed tool_call_identity, schema boundary & acp_settings_json" `Quick
            test_typed_tool_call_classification_and_schema_boundary
        ; test_case "a named model checks Antigravity family and reported effort" `Quick
            test_antigravity_model_identity
        ; test_case "session/set_model, toolCallId permission correlation & a quiet agent is not failed" `Quick
            test_set_model_toolcall_correlation_and_quiet_agent
        ; test_case "a process exit ends the prompt with the agent's last activity" `Quick
            test_process_exit_ends_the_prompt_with_the_last_activity
        ; test_case "the process exit reason reads the last activity" `Quick
            test_process_exit_reason_reads_the_last_activity
        ; test_case "typed Tool_call_started effect fencing across postures" `Quick
            test_keeper_typed_tool_call_effect_fencing
        ; test_case "Layer 3 policy denies, posture mode clamp, UTF-8/secret stderr & fail-closed oauth"
            `Quick test_layer3_policy_mode_redaction_and_oauth_security
        ; test_case "Layer 3 isolated workspace, mode fail-closed, reconfigure, load replay & close_session"
            `Quick test_layer3_mock_session_lifecycle_load_reconfigure_close_and_mode_fail_closed
        ; test_case "Layer 4 prompt overflow classification, zero-usage, config hash & nudge hydration"
            `Quick test_layer4_classify_prompt_error_usage_context_and_process_config_hash
        ; test_case "Layer 4 SSE framing, InputJsonSnapshot, native tool callbacks & zero-usage suppression"
            `Quick test_layer4_stream_projection_sse_framing_native_tools_and_zero_usage
        ; test_case "Vibe session totals spend what each prompt added"
            `Quick test_vibe_session_totals_spend_what_each_prompt_added
        ; test_case "anonymous one-shot native tool closes own block without empty-id MCP theft"
            `Quick test_anonymous_native_tool_oneshot_closes_and_empty_id_mcp_does_not_steal
        ; test_case "Tool_call_updated monotonic escalation re-evaluates effect fence"
            `Quick test_tool_call_update_escalation_re_evaluates_effect_fence
        ; test_case "Implicit_mcp_kind multi-MCP server isolation & cross-driver kind=mcp fail-closed"
            `Quick test_implicit_mcp_kind_multi_server_isolation
        ] )
    ; ( "wire"
      , [ test_case "session update & usage parsing" `Quick test_parse_wire_updates_and_usage
        ; test_case "driver-aware usage normalization (vibe + agy live payloads)" `Quick
            test_driver_aware_usage_normalization
        ; test_case "exhaustive stop_reason mapping" `Quick test_stop_reason_mapping
        ; test_case "final message is the last messageId of the turn" `Quick
            test_final_message_is_the_last_message_of_the_turn
        ] )
    ; "compaction", [ test_case "structural monotonic drop detection" `Quick test_compaction_detection ]
    ; ( "session_context"
      , [ test_case "a usage_update after the prompt response stays with the session" `Quick
            test_a_usage_update_after_the_prompt_response_stays_with_the_session
        ; test_case "partial session usage preserves the last complete sample" `Quick
            test_partial_session_usage_preserves_last_complete_sample
        ] )
    ; ( "muse_usage_journal"
      , [ test_case "prompt reads its token counts from the host journal" `Quick
            test_muse_prompt_reads_its_token_counts_from_the_host_journal
        ; test_case "with a pool in the process the journal is read on it" `Quick
            test_muse_prompt_reads_its_journal_on_the_pool
        ; test_case "a stop waits for the journal of an answered prompt" `Quick
            test_a_stop_waits_for_an_answered_muse_prompt
        ; test_case "prompt without occupancy counts the session from its journal" `Quick
            test_muse_prompt_without_occupancy_counts_the_session_from_its_journal
        ; test_case "prompt without a journal keeps the reply and says why" `Quick
            test_muse_prompt_without_a_journal_keeps_the_prompt_and_says_why
        ] )
    ; ( "toml"
      , [ test_case "all three drivers materialize" `Quick test_toml_materialization_all_three_drivers
        ; test_case
            "a compaction point on a host without one drops the binding"
            `Quick
            test_compaction_point_on_a_host_without_one_drops_the_binding
        ; test_case "muse_code row materializes" `Quick test_muse_toml_row
        ; test_case "the Muse host starts at the effort of its step" `Quick
            test_muse_starts_at_the_effort_of_its_step
        ; test_case "a declared effort reaches the Muse host" `Quick
            test_muse_declared_effort_reaches_the_host
        ; test_case "unknown driver rejected" `Quick test_unknown_driver_rejected
        ; test_case "typed ACP effort and default model_selection TOML boundary" `Quick
            test_typed_acp_effort_and_model_selection_toml
        ; test_case "an ACP account states an effort" `Quick
            test_an_acp_account_states_an_effort
        ] )
    ]
;;
