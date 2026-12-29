open Alcotest
open Masc
open Test_runtime_acp_client_fixture

let test_driver_profiles () =
  List.iter
    (fun driver ->
       let name = Runtime_acp_driver.driver_to_string driver in
       check string ("the launcher and profile select the same executable for " ^ name)
         (Runtime_official_cli_install.name (Runtime_acp_driver.install_client_of_driver driver))
         (Runtime_acp_profile.profile_of_driver driver).default_command;
       match Runtime_acp_driver.driver_of_string name with
       | Some roundtripped ->
         check bool ("roundtrip " ^ name) true
           (Runtime_acp_driver.equal_driver driver roundtripped)
       | None -> failf "driver_of_string failed for %s" name)
    Runtime_acp_driver.all_drivers;
  check bool "unknown driver rejected" true
    (Option.is_none (Runtime_acp_driver.driver_of_string "unknown_acp_driver"));
  let agy = Runtime_acp_profile.profile_of_driver Antigravity in
  check string "agy command" "agy" agy.default_command;
  check (list string) "agy args" [ "acp" ] agy.default_args;
  check bool "agy uses gemini dir MCP config" true
    (agy.mcp_wiring = Runtime_acp_driver.Gemini_dir_mcp_config);
  check bool "agy uses _meta systemPrompt append" true
    (agy.system_prompt_channel = Runtime_acp_driver.Meta_antigravity_append);
  check bool "agy input excludes cached" true
    (agy.input_accounting = Runtime_acp_driver.Exclusive_of_cached);
  check bool "agy output includes thought" true
    (agy.output_accounting = Runtime_acp_driver.Inclusive_of_thought);
  let kimi = Runtime_acp_profile.profile_of_driver Kimi_code in
  check string "kimi command" "kimi" kimi.default_command;
  check bool "kimi supports --skills-dir" true kimi.supports_skills_dir_flag;
  check bool "kimi uses session/new HTTP MCP" true
    (kimi.mcp_wiring = Runtime_acp_driver.Session_new_http_mcp);
  check bool "kimi MCP grammar locked to live-verified Mcp_double_underscore" true
    (kimi.mcp_identifier_syntaxes = [ Runtime_acp_driver.Mcp_double_underscore ]);
  let vibe = Runtime_acp_profile.profile_of_driver Mistral_vibe in
  check string "vibe command" "vibe-acp" vibe.default_command;
  check (list string) "vibe strips MISTRAL_API_KEY and an inherited tool allowlist"
    [ "MISTRAL_API_KEY"; "VIBE_ENABLED_TOOLS" ]
    vibe.default_strip_env;
  check bool "vibe uses session/new HTTP MCP" true
    (vibe.mcp_wiring = Runtime_acp_driver.Session_new_http_mcp);
  check bool "vibe input includes cached" true
    (vibe.input_accounting = Runtime_acp_driver.Inclusive_of_cached);
  check bool "vibe output includes thought" true
    (vibe.output_accounting = Runtime_acp_driver.Inclusive_of_thought);
  check bool "agy, kimi and vibe send their token counts over ACP" true
    (List.for_all
       (fun (profile : Runtime_acp_driver.driver_profile) ->
          profile.usage_channel = Runtime_acp_driver.Usage_over_acp)
       [ agy; kimi; vibe ]);
  check bool "muse writes its token counts to its session journal" true
    ((Runtime_acp_profile.profile_of_driver Muse_code).usage_channel
     = Runtime_acp_driver.Usage_in_muse_session_journal);
  check bool "agy, vibe and muse show a compaction in their usage" true
    (List.for_all
       (fun (profile : Runtime_acp_driver.driver_profile) ->
          profile.compaction_record = Runtime_acp_driver.Compaction_in_usage)
       [ agy; vibe; Runtime_acp_profile.profile_of_driver Muse_code ]);
  check bool "kimi records its compactions in its session record" true
    (kimi.compaction_record = Runtime_acp_driver.Compaction_in_kimi_session_record)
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
    Runtime_acp_host_command.build_environment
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
    Runtime_acp_host_command.build_environment
      ~base_env
      ~driver:Antigravity
      ~extra_strip_env:[]
  in
  check (option string) "agy disables auto update" (Some "true")
    (find_env "AGY_CLI_DISABLE_AUTO_UPDATE" agy_env);
  let kimi_env =
    Runtime_acp_host_command.build_environment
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
    { Runtime_acp_protocol.name = "masc"
    ; url = "http://127.0.0.1:9/mcp"
    ; headers = []
    ; tool_names = [ "masc_status" ]
    }
  in
  let allowlists ?mcp_server posture =
    Runtime_acp_host_command.host_environment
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
       (Runtime_acp_host_command.host_environment
          ~base_env ~driver:Mistral_vibe ~extra_strip_env:[] ~git_author_environment:[]
          (Some Runtime_native_tools.Native_none)))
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
credentials = { type = "file", path = "/fixture/unused-kimi.json" }

[providers.vibe_test]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
credentials = { type = "file", path = "/fixture/unused-vibe.json" }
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
  check bool "agy driver" true (Runtime_acp_driver.equal_driver Antigravity agy.driver);
  let kimi = find_acp "kimi_test.kimi-code-k3.1-pro" in
  check bool "kimi driver" true (Runtime_acp_driver.equal_driver Kimi_code kimi.driver);
  let vibe = find_acp "vibe_test.mistral-medium-3.5" in
  check bool "vibe driver" true (Runtime_acp_driver.equal_driver Mistral_vibe vibe.driver);
  check (option string) "Kimi uses the client login" None kimi.oauth_source;
  check (option string) "Vibe uses the client login" None vibe.oauth_source;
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

let test_muse_profile () =
  let muse = Runtime_acp_profile.profile_of_driver Runtime_acp_driver.Muse_code in
  check string "muse command" "muse" muse.default_command;
  check (list string) "muse default args" [ "acp" ] muse.default_args;
  check bool "muse uses session/new HTTP MCP" true
    (muse.mcp_wiring = Runtime_acp_driver.Session_new_http_mcp);
  check bool "muse MCP grammar locked to live-verified Mcp_double_underscore" true
    (muse.mcp_identifier_syntaxes = [ Runtime_acp_driver.Mcp_double_underscore ]);
  check (list (pair string string)) "muse pins the launcher update check off"
    [ "MUSE_NO_AUTO_UPDATE", "1" ] muse.env_set;
  check (list string) "muse pins onRequest under none and read, allowAll under full"
    [ "onRequest"; "onRequest"; "allowAll" ]
    [ muse.mode_for_native_none; muse.mode_for_native_read; muse.mode_for_native_full ];
  check bool "muse takes effort when its process starts" true
    (muse.effort_channel = Runtime_acp_driver.Effort_at_start)
;;

let test_only_muse_takes_a_compaction_point () =
  check bool "muse takes one" true
    (Runtime_acp_host_command.takes_compaction_point Runtime_acp_driver.Muse_code);
  check bool "kimi, vibe and agy take none" false
    (List.exists
       Runtime_acp_host_command.takes_compaction_point
       [ Kimi_code; Mistral_vibe; Antigravity ])
;;

let test_muse_argv_and_environment () =
  let cfg = Runtime_acp_protocol.default_config ~driver:Runtime_acp_driver.Muse_code ~cwd:"/tmp" in
  let masc =
    { Runtime_acp_protocol.name = "masc"
    ; url = "http://127.0.0.1:9/mcp"
    ; headers = []
    ; tool_names = [ "masc_status"; "keeper_skill" ]
    }
  in
  let argv ?native_posture ?mcp_server cfg =
    Runtime_acp_host_command.build_argv ?native_posture ?mcp_server cfg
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
           Some { Runtime_acp_protocol.limit_tokens = 400_000; threshold = 0.95 }
       });
  check (list string) "a declared contributor mode is passed on every start"
    ([ "muse"; "acp"; "--trust-workspace" ]
     @ muse_observer_flags
     @ muse_contributor_flags "on"
     @ toolset {|["mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none ~mcp_server:masc
       { cfg with contributor_mode = Runtime_acp_driver.Contributor_on });
  check (list string) "a declared effort is a setting of the process"
    (trusted @ [ "-c"; {|reasoning_effort="low"|} ] @ toolset {|["mcp__masc__*"]|})
    (argv ~native_posture:Runtime_native_tools.Native_none ~mcp_server:masc
       { cfg with start_effort = Some Llm_provider.Reasoning_effort.Low });
  let env =
    Runtime_acp_host_command.build_environment
      ~base_env:[| "PATH=/usr/bin"; "MUSE_NO_AUTO_UPDATE=0"; "META_API_KEY=key" |]
      ~driver:Runtime_acp_driver.Muse_code
      ~extra_strip_env:[ "META_API_KEY" ]
  in
  check (option string) "update check stays off over an inherited value" (Some "1")
    (find_env "MUSE_NO_AUTO_UPDATE" env);
  check (option string) "operator strip-env drops the key" None (find_env "META_API_KEY" env);
  check (option string) "PATH is kept" (Some "/usr/bin") (find_env "PATH" env)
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
      let config = { (Runtime_acp_protocol.default_config ~driver:Muse_code ~cwd) with
                     cli_path = script; args = [argv_file] } in
      let mcp_server =
        { Runtime_acp_protocol.name = "masc"
        ; url = "http://127.0.0.1:9/mcp"
        ; headers = []
        ; tool_names
        }
      in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~mcp_server ~native_posture:posture () with
      | Error err -> fail (Runtime_acp_error.error_to_string err)
      | Ok client ->
        Runtime_acp_connection.close client;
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
      let config = { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd) with
                     cli_path = "python3"; args = [script; env_file] } in
      let mcp_server =
        { Runtime_acp_protocol.name = "masc"
        ; url = "http://127.0.0.1:9/mcp"
        ; headers = []
        ; tool_names = [ "masc_status" ]
        }
      in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~mcp_server ~native_posture:posture () with
      | Error err -> fail (Runtime_acp_error.error_to_string err)
      | Ok client ->
        Runtime_acp_connection.close client;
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
      let config = { (Runtime_acp_protocol.default_config ~driver:Kimi_code ~cwd) with
                     cli_path = "python3"; args = [script] } in
      let mcp_server =
        { Runtime_acp_protocol.name = "masc"
        ; url = "http://127.0.0.1:9/mcp"
        ; headers = []
        ; tool_names = [ "masc_status" ]
        }
      in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~mcp_server ~native_posture:posture () with
      | Ok client ->
        Runtime_acp_connection.close client;
        Ok ()
      | Error err -> Error err
    in
    let none_cwd = fresh "none" in
    (match start ~cwd:none_cwd Runtime_native_tools.Native_none with
     | Ok () -> ()
     | Error err -> fail (Runtime_acp_error.error_to_string err));
    check string "none: the profile allows the bridge's tools only"
      (Runtime_kimi_agent_profile.masc_only ~mcp_server_name:(Some "masc"))
      (In_channel.with_open_text (profile_in none_cwd) In_channel.input_all);
    let read_cwd = fresh "read" in
    (match start ~cwd:read_cwd Runtime_native_tools.Native_read with
     | Ok () -> ()
     | Error err -> fail (Runtime_acp_error.error_to_string err));
    check bool "read: no profile is written" false (Sys.file_exists (profile_in read_cwd));
    let refused label cwd =
      match start ~cwd Runtime_native_tools.Native_none with
      | Ok () -> fail (label ^ ": the host started")
      | Error (Runtime_acp_error.Invalid_config _) -> ()
      | Error err -> fail (label ^ ": " ^ Runtime_acp_error.error_to_string err)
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
    Runtime_acp_host_command.host_environment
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
      let config = { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd) with
                     cli_path = "python3"; args = [script; env_file]
                   ; git_author_environment = keeper_a_git_author_environment () } in
      match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
              ~native_posture:Runtime_native_tools.Native_full () with
      | Error err -> fail (Runtime_acp_error.error_to_string err)
      | Ok client ->
        Runtime_acp_connection.close client;
        Yojson.Safe.from_file env_file
        |> Yojson.Safe.Util.to_list
        |> List.map Yojson.Safe.Util.to_string
    in
    check (list string) "author and committer" [ "keeper-a"; "keeper-a" ] names)
;;

(* Kimi installs and starts what it unpacked in its temporary folder, so that
   one is not the folder in which the commands of a Codex Keeper write. *)
let test_start_gives_a_kimi_host_the_private_temporary_folder () =
  let cwd = Filename.temp_dir "acp-kimi-temporary-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" and seen = Filename.concat cwd "seen" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, os, sys
with open(sys.argv[1], "w") as out:
    out.write(os.environ["TMPDIR"])
for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    Eio.Switch.run @@ fun sw ->
    let config = { (Runtime_acp_protocol.default_config ~driver:Kimi_code ~cwd) with
                   cli_path = "python3"; args = [script; seen] } in
    match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
            ~native_posture:Runtime_native_tools.Native_read () with
    | Error err -> fail (Runtime_acp_error.error_to_string err)
    | Ok client ->
      Runtime_acp_connection.close client;
      check (result string string) "its temporary folder" (Runtime_process_folder.private_dir ())
        (Ok (In_channel.with_open_text seen In_channel.input_all)))
;;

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
        ~driver:Runtime_acp_driver.Muse_code ~keeper_name ~sw ~env ~pinned_tool_specs in
    bridge, Runtime_acp_protocol.mcp_http_server_of_bridge bridge in
  let bridge, server =
    started ~keeper_name:"keeper-a"
      [ spec "masc_status"; `Assoc [ "description", `String "no name" ]; spec "keeper_skill" ] in
  let { Runtime_official_client_mcp_http.url; headers } =
    Runtime_official_client_mcp_http.endpoint bridge in
  check string "name" (Runtime_official_client_mcp_http.server_name bridge)
    server.Runtime_acp_protocol.name;
  check string "the Keeper starts a muse_code bridge under the name made from its own name"
    (bridge_name_of Runtime_acp_driver.Muse_code) server.Runtime_acp_protocol.name;
  check string "url" url server.Runtime_acp_protocol.url;
  check (list (pair string string)) "headers" headers server.Runtime_acp_protocol.headers;
  check (list string) "tool names, in order, without the spec that has no name"
    [ "masc_status"; "keeper_skill" ] server.Runtime_acp_protocol.tool_names;
  let _, empty = started ~keeper_name:"keeper-b" [] in
  check (list string) "a bridge that lists no tool gives no name" []
    empty.Runtime_acp_protocol.tool_names;
  (* The record reaches the Muse argv: the glob for a bridge that lists tools,
     an empty list for one that lists none. *)
  let cfg = Runtime_acp_protocol.default_config ~driver:Runtime_acp_driver.Muse_code ~cwd:"/tmp" in
  let toolset mcp_server =
    Runtime_acp_host_command.build_argv
      ~native_posture:Runtime_native_tools.Native_none ~mcp_server cfg ~gemini_dir:None
    |> List.filter (String.starts_with ~prefix:"run.toolset=") in
  check (list string) "a bridge that lists tools reaches the Muse argv as the glob"
    [ Printf.sprintf {|run.toolset=["mcp__%s__*"]|} server.Runtime_acp_protocol.name ]
    (toolset server);
  check (list string) "a bridge that lists no tool reaches the Muse argv as an empty list"
    [ "run.toolset=[]" ] (toolset empty);
  check bool "each Keeper's bridge has a name of its own" true
    (server.Runtime_acp_protocol.name <> empty.Runtime_acp_protocol.name)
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
  let name = Runtime_acp_profile.bridge_server_name in
  check string "muse_code names its bridge for the Keeper" "masc_8d902e5f"
    (name Runtime_acp_driver.Muse_code ~owner:"keeper-a");
  check string "another Keeper has another name" "masc_407ca2ad"
    (name Runtime_acp_driver.Muse_code ~owner:"keeper-b");
  List.iter
    (fun driver ->
       check string
         (Runtime_acp_driver.driver_to_string driver ^ " keeps the name it was verified with")
         "masc" (name driver ~owner:"keeper-a"))
    [ Runtime_acp_driver.Antigravity; Runtime_acp_driver.Kimi_code; Runtime_acp_driver.Mistral_vibe ];
  List.iter
    (fun driver ->
       List.iter
         (fun owner ->
            let label =
              Printf.sprintf "%s for %S" (Runtime_acp_driver.driver_to_string driver) owner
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
    Runtime_acp_driver.all_drivers
;;

(* The effort settings in the argv of a host started for [exec]. *)
let effort_settings (exec : Runtime_execution.acp_client) =
  let config =
    { (Runtime_acp_protocol.default_config ~driver:exec.driver ~cwd:"/tmp") with
      args = exec.args
    ; start_effort = exec.effort
    }
  in
  Runtime_acp_host_command.build_argv config ~gemini_dir:None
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
      (Runtime_acp_driver.equal_driver Runtime_acp_driver.Muse_code exec.driver);
    check bool "a row without contributor-mode runs the host with it off" true
      (Runtime_acp_driver.equal_contributor_mode Runtime_acp_driver.Contributor_off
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
         (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_driver.Muse_code ~strip_env:[]))
  | _ -> fail "expected a single materialized muse_code runtime"
;;

(* A client that keeps its own login reads no file, and its usage must not be
   booked under one: the account beside it is on the same login. *)
let test_only_antigravity_takes_a_credential_file () =
  let file = "/nowhere/login" in
  let login ~ignored_file driver credentials =
    let source =
      Printf.sprintf
        {|[providers.p]
protocol = "acp"
driver = %S
command = "cli"
credentials = { %s }
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = %S, model = "m" }]
[runtime.services.%s.models.m]
max-context = 1000
|} driver credentials driver driver
    in
    match Runtime_toml.parse_string source with
    | Error errs ->
      failf "%s: %s" driver
        (String.concat "; "
           (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
    | Ok cfg ->
      (match Runtime_schema.provider_of_id cfg "p" with
       | None -> failf "%s: missing provider p" driver
       | Some provider ->
         check bool (driver ^ " warns only when a declared file is ignored") ignored_file
           (Runtime_adapter.ignored_acp_file_credential provider));
      (match Runtime_instance.partition_bindings cfg cfg.bindings with
       | [ ({ execution = Runtime_execution.Acp exec; _ } as runtime) ], [] ->
         if Option.is_none exec.oauth_source then
           check bool (driver ^ " charges the client's quota") true
             (Runtime_quota_window.scope_equal
                (Runtime_instance.quota_scope_of_runtime runtime)
                (Runtime_quota_window.scope_of_acp_client
                   ~driver:exec.driver ~strip_env:exec.strip_env));
         Some exec.oauth_source
       | [], [ _ ] -> None
       | _, _ -> failf "%s: expected one account" driver)
  in
  let from_file path = Printf.sprintf {|type = "file", path = %S|} path in
  List.iter
    (fun (driver, expected) ->
       let check_login label expected credentials =
         let ignored_file =
           match expected with Some None -> true | None | Some (Some _) -> false
         in
         check (option (option string)) (driver ^ " " ^ label) expected
           (login ~ignored_file driver credentials)
       in
       check_login "absolute file" expected (from_file file);
       check_login "relative file" None (from_file "relative/login");
       check_login "environment" None {|type = "env", key = "UNUSED_ACP_KEY"|};
       check_login "inline" None {|type = "inline", value = "unused"|})
    [ "antigravity", Some (Some file)
    ; "kimi_code", Some None
    ; "mistral_vibe", Some None
    ; "muse_code", None
    ; "grok_build", None
    ]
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
      | Error err -> fail (Runtime_acp_error.error_to_string err) in
    let with_session ~start_effort f =
      Eio.Switch.run @@ fun sw ->
      let config = { (Runtime_acp_protocol.default_config ~driver:Muse_code ~cwd) with
                     cli_path = muse_python_shim ~dir:cwd; args = [script; trace]; start_effort } in
      let client = Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env)
          ~config ~native_posture:Runtime_native_tools.Native_read () |> unwrap in
      Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
        f client (Runtime_acp_session.new_session client ~cwd () |> unwrap)) in
    let calls client (session : Runtime_acp_protocol.session_info) effort =
      let session_id = session.session_id in
      [ "new", (fun () -> Runtime_acp_session.new_session client ~cwd ~effort ())
      ; "resume", (fun () -> Runtime_acp_session.resume_session client ~session_id ~cwd ~effort ())
      ; "load", (fun () -> Runtime_acp_session.load_session client ~session_id ~cwd ~effort ())
      ; "reuse", (fun () -> Runtime_acp_session.reconfigure_session client session ~effort ())
      ] in
    let refuses client session effort =
      let before = methods () in
      List.iter
        (fun (label, call) ->
           match call () with
           | Error (Runtime_acp_error.Invalid_config _) -> ()
           | Error err -> failf "%s: %s" label (Runtime_acp_error.error_to_string err)
           | Ok _ -> failf "%s ran at an effort the host did not start with" label)
        (calls client session effort);
      check (list string) "a refused effort sent no request" before (methods ()) in
    let module E = Llm_provider.Reasoning_effort in
    with_session ~start_effort:(Some E.Low) (fun client session ->
      List.iter
        (fun (_, call) -> ignore (unwrap (call ()) : Runtime_acp_protocol.session_info))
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
         (Runtime_acp_driver.equal_model_selection
            Runtime_acp_driver.keep_cli_default
            exec.model);
       check bool "case-insensitive trimmed default normalizes to Keep_cli_default" true
         (Runtime_acp_driver.equal_model_selection
            Runtime_acp_driver.keep_cli_default
            (Runtime_acp_driver.model_selection_of_string "  DEFAULT "));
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
    (Runtime_acp_driver.resolve_effective_effort ~turn_effort:E.Max ~model_effort:E.High ());
  check_effort "the step's applies when the turn says nothing"
    (Some E.High)
    (Runtime_acp_driver.resolve_effective_effort ~model_effort:E.High ());
  check_effort "all unset resolves to None"
    None
    (Runtime_acp_driver.resolve_effective_effort ())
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
    match Acp.reconcile_prepared_tools ~driver ~native_posture
            ~cwd:Keeper_acp_pool.Isolated_per_spawn ~claim_plan prepared with
    | Ok (_, digest) -> Agent_core_sha256.to_hex digest
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  let open Runtime_native_tools in
  check bool "a Kimi none session differs from one made without the profile" false
    (String.equal (digest Runtime_acp_driver.Kimi_code Native_none)
       (digest Runtime_acp_driver.Muse_code Native_none));
  check string "Kimi read gets no profile, so its digest is the plain one"
    (digest Runtime_acp_driver.Muse_code Native_read)
    (digest Runtime_acp_driver.Kimi_code Native_read);
  check string "the same profile gives the same digest"
    (digest Runtime_acp_driver.Kimi_code Native_none)
    (digest Runtime_acp_driver.Kimi_code Native_none)
;;

let keeper_turn posture = Runtime_grok_home.Keeper_turn (Some posture)

(* The two files MASC writes into the host's empty HOME. *)
let test_grok_home_files () =
  let tmp = Filename.temp_dir "acp-grok-home-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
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
  let args = Runtime_acp_host_command.grok_agent_args ~profile_path:"/h/masc-agent.md" in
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

let test_muse_home_keeps_only_the_named_sessions () =
  let root = Filename.temp_dir "masc-muse-named-sessions-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let home = Filename.concat root "keeper-home" in
  let data = Filename.concat home ".local/share/muse" in
  let named = "01a2113e-b6c0-7f71-bab2-c29018711194"
  and other = "01a20c17-4e5a-7d02-9b11-5a1f0c3d7e21"
  and older = "01a0f3d8-92cd-7a64-8c35-0e9b7a64d1f3" in
  let stays =
    [ Printf.sprintf "sessions/2026/12/24/%s/session.jsonl" named
    ; "sessions/2026/12/24/no-session/session.jsonl"
    ; "sessions/.msp-maintenance-owner.lock"
    ; "skills/bundled/SKILL.md"
    ]
  and goes =
    [ Printf.sprintf "sessions/2026/12/24/%s/session.jsonl" other
    ; Printf.sprintf "sessions/2026/11/02/%s/session.jsonl" older
    ; Printf.sprintf "sessions/.msp-view-g20/%s/view" other
    ; "session-index.db"
    ; "session-index.db-wal"
    ; "rewind-progress-v2/6b1d7c52-0f0e-4c86-9f5e-8f5b0e6d2a10.log"
    ]
  in
  List.iter
    (fun file ->
       let path = Filename.concat data file in
       Fs_compat.mkdir_p (Filename.dirname path);
       Out_channel.with_open_bin path ignore)
    (stays @ goes);
  let left files = List.filter (fun file -> Sys.file_exists (Filename.concat data file)) files in
  let cleanup ~named ~resumed_session =
    Runtime_muse_home.remove_unnamed_sessions ~home ~named ~resumed_session
  in
  let expect_counts expected = function
    | Runtime_muse_home.Cleaned { removed; kept; failures = [] } ->
      check (pair int int) "removed and kept session folders" expected (removed, kept)
    | Cleaned _ | Listing_failed _ | Resume_folder_missing -> fail "cleanup did not finish"
  in
  let missing = "01a2113e-b6c0-7f71-bab2-c29018711195" in
  (match cleanup ~named:[ named; missing ] ~resumed_session:(Some missing) with
   | Runtime_muse_home.Resume_folder_missing -> ()
   | Listing_failed _ | Cleaned _ -> fail "another binding cannot prove the resume folder");
  check (list string) "all folders and views stay" (stays @ goes) (left (stays @ goes));
  expect_counts (0, 3) (cleanup ~named:[ named; other; older ] ~resumed_session:(Some named));
  check (list string) "with every session named, what muse made from them stays too" goes
    (left goes);
  expect_counts (2, 1) (cleanup ~named:[ named; missing ] ~resumed_session:None);
  check (list string) "the others go, and what muse made from the sessions" [] (left goes);
  check (list string) "the named one stays, and so does all that is no session" stays (left stays)
;;

(* A link in the HOME can lead to the operator's own sessions. *)
let test_muse_sessions_behind_a_link_stay () =
  let root = Filename.temp_dir "masc-muse-linked-sessions-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let operator = Filename.concat root "operator" in
  let day = ".local/share/muse/sessions/2026/12/24" in
  let session = Filename.concat day "01a20c17-4e5a-7d02-9b11-5a1f0c3d7e21" in
  Fs_compat.mkdir_p (Filename.concat operator session);
  List.iter
    (fun linked ->
       let home = Filename.concat root ("home-of-" ^ Filename.basename linked) in
       let link = Filename.concat home linked in
       Fs_compat.mkdir_p (Filename.dirname link);
       Unix.symlink (Filename.concat operator linked) link;
       (match Runtime_muse_home.remove_unnamed_sessions ~home ~named:[] ~resumed_session:None with
        | Cleaned { removed = 0; kept = 0; failures = [] } -> ()
        | Cleaned _ | Listing_failed _ | Resume_folder_missing -> failf "unexpected cleanup: %s" linked);
       check bool ("the session behind " ^ linked ^ " stays") true
         (Sys.file_exists (Filename.concat operator session)))
    [ ".local"; ".local/share/muse/sessions"; day; session ]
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
    { (Runtime_acp_protocol.default_config ~driver:Muse_code ~cwd) with
      cli_path = script
    ; args = [ argv_file ]
    }
  in
  (match
     Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
       ~kept_home:muse_home ()
   with
   | Error err -> fail (Runtime_acp_error.error_to_string err)
   | Ok client -> Runtime_acp_connection.close client);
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
    { (Runtime_acp_protocol.default_config ~driver:Muse_code ~cwd) with
      cli_path = script
    ; args = [ argv_file ]
    }
  in
  Eio.Switch.run (fun sw ->
    match
      Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
        ?native_posture ()
    with
    | Error err -> fail (Runtime_acp_error.error_to_string err)
    | Ok client -> Runtime_acp_connection.close client);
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
    { (Runtime_acp_protocol.default_config ~driver ~cwd) with cli_path = script }
  in
  Eio.Switch.run (fun sw ->
    match
      Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config ~keeps_session ()
    with
    | Error err -> fail (Runtime_acp_error.error_to_string err)
    | Ok client -> Runtime_acp_connection.close client);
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
       if driver = Runtime_acp_driver.Mistral_vibe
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
    [ ( Runtime_acp_driver.Kimi_code
      , "KIMI_CODE_HOME"
      , [ "config.toml"; "credentials"; "oauth"; "device_id" ]
      , [ "credentials"; "oauth" ]
      , "sessions" )
    ; ( Runtime_acp_driver.Mistral_vibe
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
    { (Runtime_acp_protocol.default_config ~driver:Muse_code ~cwd) with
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
    Runtime_acp_host_command.grok_home_environment ~env ~isolated_home:"/tmp/iso"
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

(* All five ACP drivers project host variables through the shared allowlist SSOT
   rather than inheriting raw [Unix.environment ()]. Server secrets, provider
   API keys, SSH agent sockets, dynamic-linker hooks, runtime injection knobs,
   and malformed entries are dropped even when [extra_strip_env = []], while
   safe OS/runtime base keys, per-driver allowlist keys, and driver overrides
   are preserved. *)
let test_child_env_allowlist_strips_secrets_for_all_drivers () =
  let module Names = Set.Make (String) in
  let safe_base =
    [ "COLORTERM", "truecolor"
    ; "HOME", "/Users/operator"
    ; "LANG", "en_US.UTF-8"
    ; "LC_ALL", "en_US.UTF-8"
    ; "LC_CTYPE", "UTF-8"
    ; "LOGNAME", "operator"
    ; "NO_COLOR", "1"
    ; "PATH", "/usr/bin:/bin"
    ; "SHELL", "/bin/zsh"
    ; "SSL_CERT_DIR", "/etc/ssl/certs"
    ; "SSL_CERT_FILE", "/etc/ssl/cert.pem"
    ; "TEMP", "/tmp/op"
    ; "TERM", "xterm-256color"
    ; "TMP", "/tmp/op"
    ; "TMPDIR", "/tmp/op"
    ; "TZ", "UTC"
    ; "USER", "operator"
    ; "XDG_CACHE_HOME", "/Users/operator/.cache"
    ; "XDG_CONFIG_HOME", "/Users/operator/.config"
    ; "XDG_DATA_HOME", "/Users/operator/.local/share"
    ; "XDG_RUNTIME_DIR", "/run/user/501"
    ]
  in
  check (list string) "fixture covers every key of Runtime_child_environment.base_allowlist"
    (List.sort String.compare Runtime_child_environment.base_allowlist)
    (List.sort String.compare (List.map fst safe_base));
  let secrets =
    [ "SLACK_BOT_TOKEN", "xoxb-secret"
    ; "DISCORD_BOT_TOKEN", "discord-secret"
    ; "MASC_ADMIN_TOKEN", "masc-admin-secret"
    ; "MASC_TOKEN", "masc-operator-pat"
    ; "GH_TOKEN", "ghp-secret"
    ; "GITHUB_TOKEN", "github-pat-secret"
    ; "OPENAI_API_KEY", "sk-openai-secret"
    ; "ANTHROPIC_API_KEY", "sk-ant-secret"
    ; "AWS_SECRET_ACCESS_KEY", "aws-secret"
    ; "AWS_ACCESS_KEY_ID", "AKIA-secret"
    ; "MISTRAL_API_KEY", "mistral-secret"
    ; "XAI_API_KEY", "xai-secret"
    ; "KIMI_API_KEY", "kimi-secret"
    ; "META_API_KEY", "meta-secret"
    ; "DYLD_INSERT_LIBRARIES", "/tmp/evil.dylib"
    ; "LD_PRELOAD", "/tmp/evil.so"
    ; "NODE_OPTIONS", "--require=/tmp/evil.js"
    ; "BASH_ENV", "/tmp/evil.sh"
    ; "SSH_AUTH_SOCK", "/tmp/ssh-agent.sock"
    ; "EXTRA_SECRET", "must-not-leak"
    ; "HTTP_PROXY", "http://user:pass@proxy.internal:8080"
    ; "HTTPS_PROXY", "https://user:pass@proxy.internal:8443"
    ; "GROK_SANDBOX_AUTO_ALLOW_BASH", "1"
    ; "GROK_AUTH", "grok-auth-secret"
    ; "VIBE_SESSION_LOGGING__SAVE_DIR", "/tmp/operator-sessions"
    ; "vibe_session_logging__enabled", "false"
    ]
  in
  List.iter
    (fun (key, _) ->
       check bool ("secret is not on base_allowlist: " ^ key) false
         (Runtime_child_environment.is_base_allowed key))
    secrets;
  let driver_homes =
    [ "KIMI_CODE_HOME", "/Users/operator/.kimi-custom"
    ; "VIBE_HOME", "/Users/operator/.vibe-custom"
    ]
  in
  let overridden =
    [ "AGY_CLI_DISABLE_AUTO_UPDATE", "false"
    ; "MUSE_NO_AUTO_UPDATE", "0"
    ; "GROK_SUBAGENTS", "1"
    ; "VIBE_ENABLED_TOOLS", {|["bash"]|}
    ]
  in
  let base_env =
    ((safe_base @ secrets @ driver_homes @ overridden)
     |> List.map (fun (k, v) -> k ^ "=" ^ v))
    @ [ "MALFORMED_NO_EQUALS"; "=EMPTY_KEY" ]
    |> Array.of_list
  in
  let check_unique_keys label env =
    let keys =
      Array.to_list env
      |> List.map (fun entry ->
        match String.index_opt entry '=' with
        | Some idx when idx > 0 -> String.sub entry 0 idx
        | Some _ | None -> failf "%s produced malformed entry %S" label entry)
    in
    check int (label ^ " has no duplicate env keys")
      (List.length keys) (Names.cardinal (Names.of_list keys))
  in
  check int "covers all five ACP drivers" 5 (List.length Runtime_acp_driver.all_drivers);
  List.iter
    (fun driver ->
       let name = Runtime_acp_driver.driver_to_string driver in
       let built =
         Runtime_acp_host_command.build_environment ~base_env ~driver ~extra_strip_env:[]
       in
       let hosted =
         Runtime_acp_host_command.host_environment
           ~base_env
           ~driver
           ~extra_strip_env:[]
           ~git_author_environment:(keeper_a_git_author_environment ())
           (Some Runtime_native_tools.Native_none)
       in
       List.iter
         (fun (stage, env) ->
            let tag = name ^ " " ^ stage in
            check_unique_keys tag env;
            List.iter
              (fun (secret, _) ->
                 check (option string) (tag ^ " strips " ^ secret) None (find_env secret env))
              secrets;
            List.iter
              (fun (key, value) ->
                 check (option string) (tag ^ " keeps " ^ key) (Some value) (find_env key env))
              safe_base;
            let expected_kimi_home =
              match driver with
              | Runtime_acp_driver.Kimi_code -> Some "/Users/operator/.kimi-custom"
              | Runtime_acp_driver.Antigravity
              | Runtime_acp_driver.Mistral_vibe
              | Runtime_acp_driver.Muse_code
              | Runtime_acp_driver.Grok_build -> None
            in
            check (option string) (tag ^ " KIMI_CODE_HOME scoping") expected_kimi_home
              (find_env "KIMI_CODE_HOME" env);
            let expected_vibe_home =
              match driver with
              | Runtime_acp_driver.Mistral_vibe -> Some "/Users/operator/.vibe-custom"
              | Runtime_acp_driver.Antigravity
              | Runtime_acp_driver.Kimi_code
              | Runtime_acp_driver.Muse_code
              | Runtime_acp_driver.Grok_build -> None
            in
            check (option string) (tag ^ " VIBE_HOME scoping") expected_vibe_home
              (find_env "VIBE_HOME" env);
            (match driver with
             | Runtime_acp_driver.Antigravity ->
               check (option string) (tag ^ " disables auto update") (Some "true")
                 (find_env "AGY_CLI_DISABLE_AUTO_UPDATE" env);
               check (option string) (tag ^ " drops MUSE_NO_AUTO_UPDATE") None
                 (find_env "MUSE_NO_AUTO_UPDATE" env)
             | Runtime_acp_driver.Muse_code ->
               check (option string) (tag ^ " disables auto update") (Some "1")
                 (find_env "MUSE_NO_AUTO_UPDATE" env);
               check (option string) (tag ^ " drops AGY_CLI_DISABLE_AUTO_UPDATE") None
                 (find_env "AGY_CLI_DISABLE_AUTO_UPDATE" env)
             | Runtime_acp_driver.Grok_build ->
               check (option string) (tag ^ " disables subagents") (Some "0")
                 (find_env "GROK_SUBAGENTS" env);
               check (option string) (tag ^ " disables goal") (Some "0")
                 (find_env "GROK_GOAL" env);
               check (option string) (tag ^ " disables workflows") (Some "0")
                 (find_env "GROK_WORKFLOWS" env)
             | Runtime_acp_driver.Kimi_code | Runtime_acp_driver.Mistral_vibe ->
               check (option string) (tag ^ " drops AGY_CLI_DISABLE_AUTO_UPDATE") None
                 (find_env "AGY_CLI_DISABLE_AUTO_UPDATE" env);
               check (option string) (tag ^ " drops MUSE_NO_AUTO_UPDATE") None
                 (find_env "MUSE_NO_AUTO_UPDATE" env)))
         [ "build_environment", built; "host_environment", hosted ];
       check (option string) (name ^ " build_environment drops inherited VIBE_ENABLED_TOOLS") None
         (find_env "VIBE_ENABLED_TOOLS" built);
       (match driver with
        | Runtime_acp_driver.Mistral_vibe ->
          check (option string) (name ^ " host_environment sets posture VIBE_ENABLED_TOOLS")
            (Some {|["todo"]|}) (find_env "VIBE_ENABLED_TOOLS" hosted)
        | Runtime_acp_driver.Antigravity
        | Runtime_acp_driver.Kimi_code
        | Runtime_acp_driver.Muse_code
        | Runtime_acp_driver.Grok_build ->
          check (option string) (name ^ " host_environment drops VIBE_ENABLED_TOOLS") None
            (find_env "VIBE_ENABLED_TOOLS" hosted));
       check (option string) (name ^ " host_environment sets GIT_AUTHOR_NAME") (Some "keeper-a")
         (find_env "GIT_AUTHOR_NAME" hosted);
       check (option string) (name ^ " host_environment sets GIT_COMMITTER_NAME") (Some "keeper-a")
         (find_env "GIT_COMMITTER_NAME" hosted);
       let stripped =
         Runtime_acp_host_command.build_environment
           ~base_env
           ~driver
           ~extra_strip_env:[ "XDG_CONFIG_HOME"; "KIMI_CODE_HOME"; "VIBE_HOME" ]
       in
       check (option string) (name ^ " extra_strip_env strips XDG_CONFIG_HOME") None
         (find_env "XDG_CONFIG_HOME" stripped);
       check (option string) (name ^ " extra_strip_env strips KIMI_CODE_HOME") None
         (find_env "KIMI_CODE_HOME" stripped);
       check (option string) (name ^ " extra_strip_env strips VIBE_HOME") None
         (find_env "VIBE_HOME" stripped))
    Runtime_acp_driver.all_drivers
;;

let test_official_client_environment_strips_live_process_secrets () =
  let secrets =
    [ "SLACK_BOT_TOKEN", "parent-only-slack-value"
    ; "MASC_ADMIN_TOKEN", "masc-live-admin-secret"
    ; "GH_TOKEN", "ghp-live-secret"
    ; "OPENAI_API_KEY", "sk-openai-live-secret"
    ; "ANTHROPIC_API_KEY", "sk-ant-live-secret"
    ; "AWS_SECRET_ACCESS_KEY", "aws-live-secret"
    ; "DYLD_INSERT_LIBRARIES", "/tmp/live-evil.dylib"
    ; "NODE_OPTIONS", "--require=/tmp/live-evil.js"
    ; "BASH_ENV", "/tmp/live-evil.sh"
    ; "SSH_AUTH_SOCK", "/tmp/live-ssh.sock"
    ]
  in
  let with_all bindings f =
    List.fold_right (fun (k, v) next () -> with_variable k v next) bindings f ()
  in
  with_all (("PATH", "/usr/bin:/bin") :: secrets) (fun () ->
    List.iter
      (fun driver ->
         let name = Runtime_acp_driver.driver_to_string driver in
         let env =
           Runtime_acp_host_command.official_client_environment ~driver ~extra_strip_env:[]
         in
         check (option string) (name ^ " preserves live PATH") (Some "/usr/bin:/bin")
           (find_env "PATH" env);
         List.iter
           (fun (secret, _) ->
              check (option string) (name ^ " official_client_environment strips " ^ secret) None
                (find_env secret env))
           secrets)
      Runtime_acp_driver.all_drivers)
;;

let test_probe_requires_a_delivered_read () =
  let module P = Runtime_acp_probe in
  let skills_root = Filename.temp_dir "probe-skills" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree skills_root) @@ fun () ->
  let install name body =
    let dir = Filename.concat skills_root name in
    Unix.mkdir dir 0o700;
    Out_channel.with_open_text (Filename.concat dir "SKILL.md") (fun out -> output_string out body)
  in
  install "selected" "A live skill with no language version";
  install "other" "A live skill with no language version";
  install "empty" "";
  let fresh skill = P.create ~skills_root ~skill in
  let p = fresh "selected" in
  let invoke p name call_id fields =
    match P.call_tool p ~name ~call_id ~arguments:(`Assoc fields) with
    | Some result -> result
    | None -> fail "unrecognised probe tool"
  in
  let send (result : Runtime_official_client_mcp_http.tool_response) =
    result.delivery_observer () ();
    result.outcome.content
  in
  let read p name =
    invoke p "keeper_skill" name ["action", `String "read"; "skill_name", `String name]
  in
  let receipt content = String.split_on_char '\n' content |> List.rev |> List.hd in
  let accepted p turn final_message =
    P.verified p turn ~stop_reason:Runtime_acp_protocol.End_turn ~final_message
  in
  let pong = P.with_turn p Ping (fun () ->
    ignore (send (read p "selected"));
    send (invoke p "masc_probe_ping" "first" ["nonce", `String (P.nonce p)])) in
  check bool "exact, delivered ping" true (accepted p Ping pong);
  check bool "a quote inside a response does not qualify" false (accepted p Ping ("prefix " ^ pong));
  let late, verified = P.with_turn p Skill (fun () ->
    ignore (send (invoke p "keeper_skill" "list" ["action", `String "list"]));
    check bool "listing and guessing cannot verify a read" false (accepted p Skill "ocaml-coding 5.5");
    let other = send (read p "other") in
    check bool "other successful read cannot qualify" false (accepted p Skill other);
    let missing = invoke p "keeper_skill" "missing" ["action", `String "read"] in
    check bool "read requires explicit name" false missing.outcome.success;
    let late = read p "selected" in
    let call = read p "selected" in
    let answer = receipt call.outcome.content in
    check bool "success without HTTP delivery" false (accepted p Skill answer);
    ignore (send call);
    late, answer)
  in
  check bool "receipt crosses both boundaries" true (accepted p Skill verified);
  check bool "other probe cannot reuse it" false (accepted (fresh "selected") Skill verified);
  check bool "cancelled turn does not verify" false
    (P.verified p Skill ~stop_reason:Runtime_acp_protocol.Cancelled ~final_message:verified);
  check bool "late delivery belongs to no active turn" false (accepted p Skill (receipt (send late)));
  List.iter (fun name ->
      let failed = fresh name in
      let reply = P.with_turn failed Skill (fun () ->
        let response = read failed name in
        check bool "unavailable content fails" false response.outcome.success;
        send response)
      in
      check bool "even a delivered failure is not a verified read" false (accepted failed Skill reply))
    ["missing";"empty"];
  check bool "equal replies from the wrong session" false
    (P.same_session ~opened:"one" ~first:"other" ~second:"other");
  check bool "one opened session" true (P.same_session ~opened:"one" ~first:"one" ~second:"one")
;;

let suites =
  [ ( "profiles"
    , [ test_case "probe requires an exact delivered skill receipt" `Quick test_probe_requires_a_delivered_read
      ; test_case "closed driver profiles" `Quick test_driver_profiles
      ; test_case "muse profile" `Quick test_muse_profile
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
      ; test_case
            "child env allowlist strips secrets across all five ACP drivers"
            `Quick
            test_child_env_allowlist_strips_secrets_for_all_drivers
      ; test_case
            "official_client_environment strips live process secrets for all five ACP drivers"
            `Quick
            test_official_client_environment_strips_live_process_secrets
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
      ; test_case "unknown driver rejected" `Quick test_unknown_driver_rejected
      ; test_case "typed ACP effort and default model_selection TOML boundary" `Quick
            test_typed_acp_effort_and_model_selection_toml
      ] )
  ; ( "compaction"
    , [ test_case "structural monotonic drop detection" `Quick test_compaction_detection
      ] )
  ; ( "hosts and homes"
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
      ; test_case "start gives a Kimi host the private temporary folder" `Quick
            test_start_gives_a_kimi_host_the_private_temporary_folder
      ; test_case "server record reads every field from the bridge" `Quick
            test_mcp_http_server_of_bridge_reads_every_field_from_the_bridge
      ; test_case "bridge server name per driver" `Quick test_bridge_server_names
      ; test_case "Muse HOME links to the operator's sign-in" `Quick
            test_muse_home_links_to_the_operator_sign_in
      ; test_case "Muse hosts share what muse unpacks" `Quick
            test_muse_hosts_share_what_muse_unpacks
      ; test_case "a Muse HOME keeps only the named sessions" `Quick
            test_muse_home_keeps_only_the_named_sessions
      ; test_case "Muse sessions behind a link stay" `Quick
            test_muse_sessions_behind_a_link_stay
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
      ; test_case "only Antigravity takes a credential file" `Quick
            test_only_antigravity_takes_a_credential_file
      ; test_case "Grok Build agent argv" `Quick test_grok_agent_args
      ] )
  ]
