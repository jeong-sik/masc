open Alcotest
open Test_runtime_config_validity_fixture

let described_probe_config accepted_efforts =
  Printf.sprintf
    {|
[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[runtime.services.local.models.probe]
tools-support = true

[runtime.services.local.models.probe.capabilities]
accepted-reasoning-efforts = %s
|}
    accepted_efforts

(* [accepted-reasoning-efforts] answers the pre-dispatch refusal an
   uncatalogued model on a categorical effort wire otherwise gets: the list
   is what the dispatch check reads, so it has to reach the capabilities
   block as the typed ladder rather than as loose strings. *)
let test_model_accepted_reasoning_efforts_parse_into_the_typed_list () =
  let config = described_probe_config {|["low", "high", "max"]|} in
  match Runtime_toml.parse_string config with
  | Error _ -> fail "a capabilities block declaring accepted efforts must parse"
  | Ok parsed ->
    (match (described_model_spec parsed).Runtime_schema.capabilities with
     | None -> fail "the capabilities block must parse"
     | Some caps ->
       check
         bool
         "accepted-reasoning-efforts reaches the capabilities as the typed ladder"
         true
         (caps.Runtime_schema.accepted_reasoning_efforts
          = Some
              [ Llm_provider.Reasoning_effort.Low
              ; Llm_provider.Reasoning_effort.High
              ; Llm_provider.Reasoning_effort.Max ]))

let test_model_accepted_reasoning_efforts_reject_unknown_value_at_load () =
  let config = described_probe_config {|["low", "turbo"]|} in
  match Runtime_toml.parse_string config with
  | Ok _ -> fail "an unknown accepted effort must be rejected at load"
  | Error errors ->
    check
      bool
      "the rejection names the offending value"
      true
      (List.exists
         (fun (e : Runtime_toml.parse_error) ->
            let contains needle =
              let n = String.length needle in
              let rec scan i =
                i + n <= String.length e.message
                && (String.sub e.message i n = needle || scan (i + 1))
              in
              scan 0
            in
            contains "turbo")
         errors)

(* The capability probe on 2026-08-13 sent 36 requests to the kimi_coding
   models and all 36 came back carrying thinking while nothing declared it, so
   every one logged Thinking_returned_but_declared_unsupported (#28457). Two of
   those three models have since left the catalog entirely; this is the one
   that remains, and the declaration is what stops the drift from returning.
   The label is the one runtime.toml binds. *)
let test_kimi_for_coding_declares_the_reasoning_it_returns () =
  with_deployment_agent_core_model_catalog @@ fun _catalog ->
  match
    Llm_provider.Capabilities.for_provider_model_id
      ~wire:None
      ~provider:(Llm_provider.Model_catalog.Declared_provider "kimi_coding")
      ~model_id:"kimi-for-coding"
  with
  | None -> fail "kimi-for-coding missing from the deployment catalog"
  | Some caps ->
    check bool "declares reasoning" true
      caps.Llm_provider.Capabilities.supports_reasoning

(* An official-client runtime loads with only its window declared. *)
let test_runtime_config_validation_admits_official_client_runtime () =
  with_config_save_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:1/v1\"\n\
       \n\
       [providers.subscription]\n\
       protocol = \"claude-code\"\n\
       command = \"/usr/bin/true\"\n\
       \n\
       [runtime]\n\
       default = \"main\"\n\
       \n\
       [runtime.assignments]\n\
       \"probe\" = \"seeded\"\n\
       \n\
       [runtime.orders.main]\n\
       steps = [{ service = \"local\", model = \"sample\" }]\n\
       \n\
       [runtime.orders.seeded]\n\
       steps = [{ service = \"claude-code\", model = \"seeded\" }]\n\
       \n\
       [runtime.services.local.models.sample]\n\
       max-context = 1024\n\
       tools-support = false\n\
       \n\
       [runtime.services.claude-code.models.seeded]\n\
       max-context = 200000\n"
  in
  let attempt text =
    let snapshot = Runtime_config_commit.For_testing.snapshot () in
    let path = Filename.temp_file "official_seed_" ".toml" in
    let oc = open_out path in
    output_string oc text;
    close_out oc;
    Fun.protect
      ~finally:(fun () ->
        Runtime_config_commit.For_testing.restore snapshot;
        try Sys.remove path with
        | Sys_error _ -> ())
      (fun () -> Runtime_config_commit.save_config_text ~runtime_config_path:path text)
  in
  match attempt content with
  | Ok _receipt -> ()
  | Error detail ->
    failf "an official-client Keeper runtime with only a window must load: %s" detail
;;

(* Without the official clients of this machine and their homes, which a case
   about the configuration should not read. A blank CODEX_INSTALL_DIR reads as
   unset, which is what {!Runtime_official_cli_install.locate} asks. *)
let without_an_installed_client f =
  let home = Filename.temp_dir "masc-no-client-" "" in
  Fun.protect
    ~finally:(fun () -> Unix.rmdir home)
    (fun () ->
       Masc_test_deps.with_process_env "PATH" (Some "") (fun () ->
         Masc_test_deps.with_process_env "HOME" (Some home) (fun () ->
           Masc_test_deps.with_process_env "CODEX_INSTALL_DIR" (Some "") f)))
;;

let test_runtime_toml_enabled_defaults_true () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string runtime_toml with
  | Error errors ->
    failf "enabled defaults should parse: %s"
      (errors
       |> List.map (fun (error : Runtime_toml.parse_error) -> error.message)
       |> String.concat "; ")
  | Ok cfg ->
    (match cfg.Runtime_schema.providers, cfg.Runtime_schema.bindings with
     | [ provider ], [ (_ : Runtime_schema.binding) ] ->
       check bool "provider enabled by default" true provider.enabled
     | providers, bindings ->
       failf
         "expected one provider and one binding, got %d and %d"
         (List.length providers)
         (List.length bindings))
;;

let test_runtime_provider_disable_excludes_its_bindings () =
  let runtime_toml =
    "[providers.active]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.dormant]\n\
     enabled = false\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:2/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [\n\
     \  { service = \"active\", model = \"sample\" },\n\
     \  { service = \"dormant\", model = \"sample\", accounts = [\"dormant\"] },\n\
     ]\n\
     \n\
     [runtime.services.active.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.dormant.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "disabled provider should not block active runtime: %s" msg
    | Ok (runtimes, _, _, _, _) ->
      check (list string) "materialized runtime ids" [ "active.sample" ]
        (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes))
;;

(* The other half of masc#28403: the binding namespace is now the set of
   declared providers, not "every top-level table that is not reserved". Both
   tables below exist in the live runtime.toml and are read by other parsers;
   under the old exclusion rule each parsed as a binding whose provider did not
   exist, which is why an unresolved binding had to be dropped quietly for boot
   to survive at all. If this test fails with a dangling-binding error, the
   namespace has been re-opened and the check above is load-bearing for config
   sections it was never meant to judge. *)
let test_non_provider_namespaces_are_not_bindings () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [voice.local_playback]\n\
     enabled = true\n\
     \n\
     [fusion.presets]\n\
     quorum = \"three\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"good\" }]\n\
     \n\
     [runtime.services.local.models.good]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  with_temp_runtime_toml runtime_toml (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "non-provider namespaces must not be bindings: %s" msg
    | Ok (runtimes, _, _, _, _) ->
      check (list string) "only the declared provider binds a runtime"
        [ "local.good" ]
        (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes))
;;

(* The parser makes a runtime only of an account the file has, so
   [Provider_not_declared] is exercised at its own boundary. *)
let test_of_binding_reports_an_undeclared_provider () =
  match
    Runtime_toml.parse_string (run_limit_config ~run_limit:"1" ~max_concurrent:"max-concurrent = 1")
  with
  | Error _ -> fail "the settings must parse"
  | Ok config ->
    (match Runtime_instance.of_binding { config with providers = [] } (List.hd config.bindings) with
     | Ok _ -> fail "binding with an undeclared provider must not materialize"
     | Error (Runtime_config_error.Provider_not_declared id) ->
       check string "reports the provider it could not find" "local" id
     | Error other ->
       failf
         "expected Provider_not_declared, got %s"
         (Runtime_config_error.string_of_drop_reason other))
;;

let test_runtime_toml_rejects_non_boolean_enabled () =
  let runtime_toml =
    "[providers.local]\n\
     enabled = \"no\"\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string runtime_toml with
  | Ok _ -> failf "a non-boolean enabled field should be rejected"
  | Error errors ->
    check bool "provider enabled path" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "providers.local.enabled")
         errors)
;;

let test_runtime_assignment_default_rider_resolves_to_default_runtime () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"good\" }]\n\
     \n\
     [runtime.services.local.models.good]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "runtime init_default should load: %s" msg
         | Ok () ->
           (* Bug #14: a keeper absent from [runtime.assignments] is not
              "unrouted" — it rides [runtime].default. The assignments of
              [Runtime_resolved_view] depend on exactly this fallback pair. *)
           check (option string) "unassigned keeper has no explicit assignment"
             None
             (Runtime.runtime_id_for_keeper "keeper_with_no_assignment");
           check string
             "unassigned keeper's default rider resolves to [runtime].default"
             "local.good"
             (Runtime.get_default_runtime_id ())))

let codex_app_server_runtime_toml ?credential ?(options = "") () =
  let credential = Option.value credential ~default:"" in
  Printf.sprintf
    "[providers.codex]\n\
     protocol = \"codex-app-server\"\n\
     command = \"codex\"\n\
     %s\n\
     %s\n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"codex\", model = \"gpt-5.6-sol\" }]\n\
     \n\
     [runtime.services.codex.models.\"gpt-5.6-sol\"]\n\
     max-context = 400000\n"
    options
    credential
;;

let test_codex_app_server_materializes_as_turn_runtime () =
  with_temp_runtime_toml (codex_app_server_runtime_toml ()) (fun path ->
    without_an_installed_client @@ fun () ->
    match load_list_text ~config_path:path with
    | Error error -> failf "codex-app-server runtime should load: %s" error
    | Ok (runtimes, default, _, _, _) ->
      check int "one runtime" 1 (List.length runtimes);
      check string "default id" "codex.gpt-5.6-sol" default.id;
      let kind = testable Runtime_schema.pp_exact_slot_kind Runtime_schema.equal_exact_slot_kind in
      let check_kind label expected api_format =
        check kind label expected (Runtime_schema.exact_slot_kind_of_api_format api_format)
      in
      check_kind "a Codex binding is a CLI slot" Runtime_schema.Exact_cli
        default.provider.api_format;
      check_kind "an HTTP binding is an HTTP slot" Runtime_schema.Exact_http
        Runtime_schema.Chat_completions_api;
      check_kind "an ACP client is a CLI slot" Runtime_schema.Exact_cli
        Runtime_schema.Acp_runtime;
      (match default.execution with
       | Runtime_execution.Agent_core _
       | Runtime_execution.Claude_code _ ->
         fail "codex-app-server was incorrectly materialized as agent_core"
       | Runtime_execution.Codex_app_server config ->
         check string "cli path, as configured" "codex" config.cli_path;
         check (option string) "model" (Some "gpt-5.6-sol") config.model
       | Runtime_execution.Acp _ ->
         fail "codex-app-server was incorrectly materialized as acp"))
;;

let antigravity_acp_runtime_toml ~credential =
  Printf.sprintf
    "[providers.antigravity]\n\
     protocol = \"acp\"\n\
     driver = \"antigravity\"\n\
     command = \"agy\"\n\
     args = [\"acp\"]\n\
     %s\n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"antigravity\", model = \"gemini\" }]\n\
     \n\
     [runtime.services.antigravity.models.gemini]\n\
     max-context = 128000\n"
    credential
;;

(* A "~/" credential path is the operator's home at read time. The seed
   config ships the Antigravity token that way, one file for every workspace
   on a machine, and [Runtime_adapter]'s absolute-path rule sees the expanded
   value rather than the tilde. *)
let test_file_credential_path_expands_home () =
  with_temp_runtime_toml
    (antigravity_acp_runtime_toml
       ~credential:
         "[providers.antigravity.credentials]\n\
          type = \"file\"\n\
          path = \"~/.gemini/antigravity-cli/antigravity-oauth-token\"")
    (fun path ->
       without_an_installed_client @@ fun () ->
       (* Read after the client is hidden: that step moves HOME. *)
       let home =
         match Sys.getenv_opt "HOME" with
         | Some home when home <> "" -> home
         | Some _ | None -> fail "HOME must be set for this case"
       in
       match load_list_text ~config_path:path with
       | Error error -> failf "ACP Antigravity runtime should load: %s" error
       | Ok (_, default, _, _, _) ->
         (match default.execution with
          | Runtime_execution.Acp config ->
            check
              (option string)
              "OAuth source is the home-expanded path"
              (Some (Filename.concat home ".gemini/antigravity-cli/antigravity-oauth-token"))
              config.oauth_source
          | Runtime_execution.Agent_core _
          | Runtime_execution.Claude_code _
          | Runtime_execution.Codex_app_server _ ->
            fail "ACP Antigravity runtime expected"))
;;

let test_acp_options_are_protocol_scoped () =
  with_temp_runtime_toml
    (codex_app_server_runtime_toml
       ~options:"strip-env = [\"EXAMPLE\"]"
       ())
    (fun path ->
       match load_list_text ~config_path:path with
       | Ok _ -> fail "codex-app-server silently admitted an ACP option"
       | Error error ->
         check bool "diagnostic names scoped option" true
           (String_util.contains_substring
              error
              "strip-env is valid only for protocol acp"))
;;

let test_codex_app_server_rejects_declared_credentials () =
  let credential =
    "[providers.codex.credentials]\n\
     type = \"env\"\n\
     key = \"OPENAI_API_KEY\""
  in
  with_temp_runtime_toml
    (codex_app_server_runtime_toml ~credential ())
    (fun path ->
       match load_list_text ~config_path:path with
       | Ok _ -> fail "codex-app-server incorrectly admitted declared credentials"
       | Error error ->
         check bool "diagnostic names official subscription ownership" true
           (String_util.contains_substring
              error
              "official Codex client owns subscription login"))
;;

let acp_runtime_toml ?(options = "") () =
  Printf.sprintf
    "[providers.vibe_acp]\n\
     protocol = \"acp\"\n\
     driver = \"mistral_vibe\"\n\
     command = \"vibe-acp\"\n\
     %s\n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"mistral_vibe\", model = \"vibe\" }]\n\
     \n\
     [runtime.services.mistral_vibe.models.vibe]\n\
     max-context = 262144\n"
    options
;;

(* A person moves a client, or takes it away, while the server runs. The settings
   are not read again. *)
let test_a_client_that_moves_is_still_found () =
  let computer = Filename.temp_dir "masc-client-moves-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree computer) @@ fun () ->
  let first = Filename.concat computer "first" in
  let second = Filename.concat computer "second" in
  List.iter (fun folder -> Unix.mkdir folder 0o700) [ first; second ];
  without_an_installed_client @@ fun () ->
  Masc_test_deps.with_process_env "PATH" (Some (first ^ ":" ^ second)) @@ fun () ->
  List.iter
    (fun (command, settings) ->
       let at folder = Filename.concat folder command in
       Unix.symlink "/usr/bin/true" (at first);
       with_temp_runtime_toml settings @@ fun path ->
       match load_list_text ~config_path:path with
       | Error error -> failf "%s should load: %s" command error
       | Ok (_, runtime, _, _, _) ->
         let is_here () = Runtime_credential_state.look_for_programs () runtime in
         check bool (command ^ " is where the settings found it") true (is_here ());
         Unix.rename (at first) (at second);
         check bool (command ^ " is found where it went") true (is_here ());
         Sys.remove (at second);
         check bool (command ^ " is gone") false (is_here ()))
    [ "codex", codex_app_server_runtime_toml (); "vibe-acp", acp_runtime_toml () ]
;;

(* An ACP provider has no silence deadline: none of its requests ends on
   quiet. A config written before carries [timeout-s] or
   [admission-timeout-s]; it fails to load and names the key, so the operator
   deletes it rather than believing it still bounds anything. *)
let test_acp_loads_without_timeout_keys () =
  with_temp_runtime_toml (acp_runtime_toml ()) (fun path ->
    without_an_installed_client @@ fun () ->
    match load_list_text ~config_path:path with
    | Error error -> failf "acp runtime should load: %s" error
    | Ok (_, default, _, _, _) ->
      (match default.execution with
       | Runtime_execution.Acp _ -> ()
       | Runtime_execution.Agent_core _
       | Runtime_execution.Claude_code _
       | Runtime_execution.Codex_app_server _ ->
         fail "acp was materialized through the wrong execution owner"));;

let test_acp_refuses_timeout_keys () =
  List.iter
    (fun key ->
       with_temp_runtime_toml
         (acp_runtime_toml ~options:(Printf.sprintf "%s = 180.0" key) ())
         (fun path ->
            match load_list_text ~config_path:path with
            | Ok _ -> failf "an ACP provider with %s must not load" key
            | Error error ->
              check bool (key ^ " is named in the refusal") true
                (String_util.contains_substring error ("vibe_acp." ^ key))))
    [ "timeout-s"; "admission-timeout-s" ];;

let suites =
  [ ( "clients and providers"
    , [ test_case "codex app-server is a distinct turn runtime" `Quick
            test_codex_app_server_materializes_as_turn_runtime
      ; test_case "codex app-server rejects declared credentials" `Quick
            test_codex_app_server_rejects_declared_credentials
      ; test_case "a file credential path expands a leading ~/" `Quick
            test_file_credential_path_expands_home
      ; test_case "acp options are protocol-scoped" `Quick
            test_acp_options_are_protocol_scoped
      ; test_case "a client that moves is still found" `Quick
            test_a_client_that_moves_is_still_found
      ; test_case "acp loads without timeout keys" `Quick
            test_acp_loads_without_timeout_keys
      ; test_case "acp refuses timeout keys" `Quick test_acp_refuses_timeout_keys
      ; test_case "kimi-for-coding declares the reasoning it returns" `Quick
            test_kimi_for_coding_declares_the_reasoning_it_returns
      ; test_case "runtime enabled defaults true" `Quick
            test_runtime_toml_enabled_defaults_true
      ; test_case "disabled provider excludes all of its bindings" `Quick
            test_runtime_provider_disable_excludes_its_bindings
      ; test_case "non-provider top-level namespaces are not bindings" `Quick
            test_non_provider_namespaces_are_not_bindings
      ; test_case "of_binding reports an undeclared provider" `Quick
            test_of_binding_reports_an_undeclared_provider
      ; test_case "runtime enabled fields require booleans" `Quick
            test_runtime_toml_rejects_non_boolean_enabled
      ; test_case
            "runtime config admits an official-client runtime"
            `Quick
            test_runtime_config_validation_admits_official_client_runtime
      ; test_case
            "assignments: unassigned keeper rides [runtime].default"
            `Quick test_runtime_assignment_default_rider_resolves_to_default_runtime
      ; test_case
            "accepted-reasoning-efforts parse into the typed ladder"
            `Quick test_model_accepted_reasoning_efforts_parse_into_the_typed_list
      ; test_case
            "accepted-reasoning-efforts reject an unknown value at load"
            `Quick
            test_model_accepted_reasoning_efforts_reject_unknown_value_at_load
      ] )
  ]
