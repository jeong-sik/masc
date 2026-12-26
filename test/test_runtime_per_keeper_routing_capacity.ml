open Alcotest
open Masc
open Test_runtime_per_keeper_routing_fixture

module KMC = Keeper_meta_contract

let fixture_path rel = Masc_test_deps.source_path rel

let parse_key_value_fixture path =
  read_file path
  |> String.split_on_char '\n'
  |> List.filter_map (fun line ->
    match String.split_on_char '=' line with
    | [ key; value ] ->
      let key = String.trim key in
      if String.equal key "" then None else Some (key, String.trim value)
    | _ -> None)

let fixture_field fields key =
  match List.assoc_opt key fields with
  | Some value -> value
  | None -> Alcotest.failf "fixture field %S missing" key

let fixture_int_field fields key =
  match int_of_string_opt (fixture_field fields key) with
  | Some value -> value
  | None -> Alcotest.failf "fixture field %S is not an int" key

let runtime_config_missing_openai_env_credential =
  runtime_config
  ^ {|

[providers.openai.credentials]
type = "env"
key = "MASC_TEST_RUNTIME_RUNNER_MISSING_CREDENTIAL_9C8B1A72"
|}
;;

let test_codex_runtime_cannot_enter_agent_core_runner () =
  with_codex_runtime_initialized (fun () ->
    match Runtime_agent_core_runner.For_testing.resolve_runtime_providers ~runtime_id:"codex.codex" () with
    | Ok _ -> Alcotest.fail "Codex official-client runtime entered the AGENT_CORE runner"
    | Error detail ->
      Alcotest.(check bool)
        "typed ownership diagnostic"
          true
          (* Matches provider_config_of_runtime's Codex_app_server arm verbatim
             minus the runtime id, so the assertion pins both the ownership
             claim and which owner is denied. *)
          (string_contains detail "is owned by an official client, not Agent Core"))
;;

let test_codex_runtime_has_no_agent_core_thinking_seed () =
  with_codex_runtime_initialized (fun () ->
    let seed = Runtime_inference.for_runtime ~name:(entry_runtime "main") in
    Alcotest.(check (option bool))
      "thinking enabled"
      None
      seed.Runtime_thinking_seed.thinking_enabled;
    Alcotest.(check (option bool))
      "preserve thinking"
      None
      seed.Runtime_thinking_seed.preserve_thinking)
;;

(* Two models of one OpenAI-compatible provider, both described as thinking.
   Only the step of the first asks for it. The first model names the control it
   turns thinking on with, because loading refuses a step whose thinking
   request the wire cannot carry. *)
let uncontrolled_thinking_runtime_config =
  {|
[runtime]
default = "asks"

[runtime.orders.asks]
steps = [{ service = "openai", model = "gpt", thinking = true }]

[runtime.orders.free]
steps = [{ service = "openai", model = "small" }]

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
exact-body-timeout-s = 120.0
max-concurrent = 1

[runtime.services.openai.models.gpt]
max-context = 64000
tools-support = true
thinking-support = true

[runtime.services.openai.models.gpt.capabilities]
thinking-control-format = "reasoning-enabled"

[runtime.services.openai.models.small]
max-context = 32000
tools-support = true
thinking-support = true
|}
;;

let test_a_step_that_says_nothing_sends_no_thinking_request () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content runtime_route_model_catalog @@ fun () ->
       with_temp_dir "runtime-uncontrolled-thinking" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path uncontrolled_thinking_runtime_config;
       match Runtime.init_default ~config_path:path with
       | Error msg -> Alcotest.failf "uncontrolled runtime init failed: %s" msg
       | Ok () ->
         let seed name = (Runtime_inference.for_runtime ~name).Runtime_thinking_seed.thinking_enabled in
         let model name = match Runtime.get_runtime_by_id name with
           | Some runtime -> runtime.Runtime_instance.model
           | None -> Alcotest.failf "runtime %s is not materialized" name in
         let request name = Runtime_schema.thinking_request (model name) in
         let asks = entry_runtime "asks" and free = entry_runtime "free" in
         Alcotest.(check (option bool))
           "a step that turns thinking on asks for it" (Some true) (seed asks);
         Alcotest.(check (option bool))
           "the shared rule agrees for that step" (Some true) (request asks);
         Alcotest.(check (option bool))
           "a step that says nothing asks for nothing" None (seed free);
         Alcotest.(check (option bool))
           "the shared rule agrees for the silent step" None (request free);
         Alcotest.(check (option bool))
           "the model of the silent step is still one that thinks" (Some true)
           (model free).Runtime_schema.thinking_support)
;;

(* A step that turns thinking on over a reasoning_effort wire with no effort to
   send asks for a request admission refuses, so every turn on it would fail at
   its first request (#28447). Loading refuses it and names it; the order next
   to it, which decides nothing, is not named. *)
let unencodable_thinking_runtime_config =
  {|
[runtime]
default = "plain"

[runtime.orders.plain]
steps = [{ service = "openai", model = "small" }]

[runtime.orders.effortless]
steps = [{ service = "openai", model = "effortless-thinker", thinking = true }]

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
exact-body-timeout-s = 120.0
max-concurrent = 1

[runtime.services.openai.models.small]
max-context = 32000
tools-support = true

[runtime.services.openai.models.effortless-thinker]
max-context = 32000
tools-support = true
thinking-support = true

[runtime.services.openai.models.effortless-thinker.capabilities]
thinking-control-format = "reasoning-effort"
|}
;;

let test_step_whose_thinking_request_admission_refuses_is_refused_at_load () =
  with_model_catalog_content runtime_route_model_catalog @@ fun () ->
  with_temp_dir "runtime-unencodable-thinking" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path unencodable_thinking_runtime_config;
  match Runtime_config_load.load_list ~config_path:path with
  | Error
      (Runtime_config_error.Orders_refused
         [ Runtime_config_error.Step_refused
             { place = Runtime_schema.Order order
             ; index
             ; step = _
             ; fault = Runtime_config_error.Request_refused _
             }
         ]) ->
    Alcotest.(check (pair string int)) "the refused step" ("effortless", 0) (order, index)
  | Error failure ->
    Alcotest.failf
      "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> Alcotest.fail "a step whose thinking request admission refuses loaded"
;;

(* ---- driver dispatch lookup: resolve, or fail fast ---- *)

let test_get_runtime_by_id_resolves_and_fails_fast () =
  with_runtime_initialized (fun () ->
    Alcotest.(check (option string))
      "known id resolves to its runtime"
      (Some "openai.gpt")
      (Option.map
         (fun (rt : Runtime_instance.t) -> rt.Runtime_instance.id)
         (Runtime.get_runtime_by_id "openai.gpt"));
    Alcotest.(check (option string))
      "unknown id resolves to None (driver fails fast, no default substitution)"
      None
      (Option.map
         (fun (rt : Runtime_instance.t) -> rt.Runtime_instance.id)
         (Runtime.get_runtime_by_id "bogus.binding")))
;;

(* ---- rerank resolver: resolve the requested runtime, or fail fast ----

   Audit F8: [Runtime_agent_core_runner.resolve_runtime_providers] used to discard
   [runtime_id] and always return the default runtime, silently substituting
   an operator-selected runtime id.  It must resolve the requested id via the runtime catalog
   and return [Error] on an unknown id — never the default runtime. *)

let provider_base_url_of_runtime_id runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | Some { Runtime_instance.execution = Runtime_execution.Agent_core sealed; _ } ->
    (Runtime_account_access.api_declaration sealed).Llm_provider.Provider_config.base_url
  | Some rt ->
    Alcotest.failf "fixture runtime %s is not agent_core" rt.Runtime_instance.id
  | None -> Alcotest.failf "fixture runtime %s missing from catalog" runtime_id
;;

let test_rerank_resolver_resolves_requested_runtime () =
  with_runtime_initialized (fun () ->
    (* Known non-default id resolves to that runtime's provider, not the
       default's. *)
    (match
       Runtime_agent_core_runner.For_testing.resolve_runtime_providers ~runtime_id:"openai.gpt" ()
     with
     | Error msg -> Alcotest.failf "expected openai.gpt to resolve: %s" msg
     | Ok [ provider ] ->
       Alcotest.(check string)
         "resolved provider belongs to the requested runtime"
         (provider_base_url_of_runtime_id "openai.gpt")
         provider.Llm_provider.Provider_config.base_url
     | Ok providers ->
       Alcotest.failf "expected exactly one provider, got %d" (List.length providers));
    (* Empty id resolves the default runtime. *)
    match Runtime_agent_core_runner.For_testing.resolve_runtime_providers ~runtime_id:"" () with
    | Error msg -> Alcotest.failf "expected empty id to resolve default: %s" msg
    | Ok [ provider ] ->
      Alcotest.(check string)
        "empty id resolves the default runtime's provider"
        (provider_base_url_of_runtime_id (Runtime.get_default_runtime_id ()))
        provider.Llm_provider.Provider_config.base_url
    | Ok providers ->
      Alcotest.failf "expected exactly one provider, got %d" (List.length providers))
;;

let test_rerank_resolver_errors_on_unknown_runtime_id () =
  with_runtime_initialized (fun () ->
    match
      Runtime_agent_core_runner.For_testing.resolve_runtime_providers ~runtime_id:"bogus.binding" ()
    with
    | Ok _ ->
      Alcotest.fail
        "unknown runtime id must return Error, not the default runtime \
         (silent substitution)"
    | Error msg ->
      Alcotest.(check bool)
        "error names the unknown runtime id"
        true
      (string_contains msg "bogus.binding"))
;;

let test_rerank_resolver_rejects_missing_declared_env_credential () =
  let env_key = "MASC_TEST_RUNTIME_RUNNER_MISSING_CREDENTIAL_9C8B1A72" in
  let original = Sys.getenv_opt env_key in
  Fun.protect
    ~finally:(fun () ->
      match original with
      | Some value -> Unix.putenv env_key value
      | None -> Unix.putenv env_key "")
    (fun () ->
      Unix.putenv env_key "";
      with_runtime_file (fun path ->
        (match
           Runtime_config_commit.save_config_text
             ~runtime_config_path:path
             runtime_config_missing_openai_env_credential
         with
         | Ok _ -> ()
         | Error msg -> Alcotest.failf "credential fixture reload failed: %s" msg);
        match
          Runtime_agent_core_runner.For_testing.resolve_runtime_providers
            ~runtime_id:"openai.gpt"
            ()
        with
        | Ok _ -> Alcotest.fail "missing declared credential reached Agent Core runner"
        | Error detail ->
          Alcotest.(check bool)
            "error names the required env credential"
            true
            (string_contains detail env_key)))
;;

let resolve_budget ~requested_override runtime_id =
  match
    Keeper_context_runtime.resolve_max_context_resolution_for_runtime_id
      ~requested_override
      ~runtime_id
  with
  | Ok resolution -> resolution
  | Error error ->
    Alcotest.failf
      "%s must resolve a context budget: %s"
      runtime_id
      (Keeper_context_runtime.max_context_resolution_error_to_string error)
;;

let test_context_budget_uses_selected_runtime () =
  with_runtime_initialized (fun () ->
    let default_budget =
      resolve_budget ~requested_override:None "runpod_mtp.qwen"
    in
    let selected_budget = resolve_budget ~requested_override:None "openai.gpt" in
    let small_budget = resolve_budget ~requested_override:None "openai.small" in
    let oversized_override =
      resolve_budget ~requested_override:(Some 128_001) "openai.small"
    in
    Alcotest.(check int)
      "default runtime budget"
      128000
      default_budget.Keeper_context_runtime.effective_budget;
    Alcotest.(check int)
      "selected runtime budget"
      64000
      selected_budget.Keeper_context_runtime.effective_budget;
    Alcotest.(check int)
      "provider capacity below 64k is not enlarged"
      32000
      small_budget.Keeper_context_runtime.effective_budget;
    Alcotest.(check int)
      "override cannot enlarge provider capacity"
      32000
      oversized_override.Keeper_context_runtime.effective_budget)
;;

let test_strict_context_budget_rejects_unavailable_and_invalid_override () =
  with_runtime_initialized (fun () ->
    (match
       Keeper_context_runtime.resolve_max_context_resolution_for_runtime_id
         ~requested_override:None
         ~runtime_id:"missing.runtime"
     with
     | Error
         (Keeper_context_runtime.Runtime_context_window_unavailable
            { runtime_id }) ->
       Alcotest.(check string)
         "typed error retains the exact unresolved runtime id"
         "missing.runtime"
         runtime_id
     | Error _ -> Alcotest.fail "unexpected strict context resolution error"
     | Ok _ -> Alcotest.fail "unknown runtime must not receive a default capacity");
    match
      Keeper_context_runtime.resolve_max_context_resolution_for_runtime_id
        ~requested_override:(Some 0)
        ~runtime_id:"openai.gpt"
    with
    | Error (Keeper_context_runtime.Invalid_requested_context_override 0) -> ()
    | Error _ -> Alcotest.fail "unexpected invalid override error"
    | Ok _ -> Alcotest.fail "non-positive override must not be silently ignored")
;;

let test_context_budget_source_is_shared_ssot () =
  with_runtime_initialized (fun () ->
    let source requested_override =
      resolve_budget ~requested_override "openai.gpt"
      |> Keeper_context_runtime.context_budget_source_of_resolution
      |> Keeper_context_runtime.context_budget_source_to_string
    in
    Alcotest.(check string)
      "runtime cap source"
      "runtime_provider_cap"
      (source None);
    Alcotest.(check string)
      "requested override source"
      "requested_override"
      (source (Some 32_000));
    Alcotest.(check string)
      "provider-clamped requested override source"
      "requested_override_clamped_to_provider"
      (source (Some 1_000_000)))
;;

(* The runtime budget's own provenance must survive to the status surface.
   Collapsing it rendered a runtime.toml max-context override as
   budget_source=runtime_provider_cap under the provider_context_window JSON
   key, which disguised the #25463 live config drift (deepseek-v4-flash
   262144 vs catalog 1048576) as a provider fact. The fixture states the
   window of [openai.gpt] in runtime.toml, and the binding a step makes
   carries what the file states, so its budget is a binding override. *)
let test_runtime_budget_source_survives_to_status_json () =
  with_runtime_initialized (fun () ->
    match
      Keeper_context_runtime.resolve_max_context_resolution_for_runtime_id
        ~requested_override:None
        ~runtime_id:"openai.gpt"
    with
    | Error error ->
      Alcotest.failf
        "openai.gpt must resolve: %s"
        (Keeper_context_runtime.max_context_resolution_error_to_string error)
    | Ok resolution ->
      (match resolution.Keeper_context_runtime.runtime_budget_source with
       | Runtime_instance.Binding_override -> ()
       | (Runtime_instance.Capability | Runtime_instance.Override_clamped_by_capability
         | Runtime_instance.Provider_override | Runtime_instance.Override
         | Runtime_instance.Provider_override_clamped_by_capability
         | Runtime_instance.Binding_override_clamped_by_capability) as other ->
         Alcotest.failf
           "expected the runtime.toml override source, got %s"
           (Runtime_instance.max_context_source_to_string other));
      let json =
        Keeper_context_runtime.context_budget_json_of_resolution resolution
      in
      (match json with
       | `Assoc fields ->
         (match List.assoc_opt "runtime_budget_source" fields with
          | Some (`String "binding_override") -> ()
          | Some other ->
            Alcotest.failf
              "runtime_budget_source rendered %s"
              (Yojson.Safe.to_string other)
          | None -> Alcotest.fail "runtime_budget_source missing from budget JSON")
       | _ -> Alcotest.fail "context budget JSON must be an object"))
;;

(* The keeper's routed runtime (openai.gpt = 64000) must be preferred over
   the one of [runtime].default (runpod_mtp.qwen = 128000). The route names an
   order, and its budget is that of the runtime it calls first. *)
let test_of_meta_projection_budgets_against_routed_runtime () =
  with_runtime_initialized (fun () ->
    (* [budgettest] is assigned the order [gpt] in [[runtime.assignments]]. *)
    let m = make_meta "budgettest" in
    match
      Keeper_context_runtime.resolve_max_context_resolution_for_route
        ~requested_override:m.max_context_override
        ~route:(Option.get (KMC.runtime_route_of_keeper_name m.name))
    with
    | Error error ->
        Alcotest.failf
          "budgettest routed runtime must resolve: %s"
          (Keeper_context_runtime.max_context_resolution_error_to_string error)
    | Ok (runtime_id, res) ->
        Alcotest.(check string) "the routed runtime" "openai.gpt" runtime_id;
        Alcotest.(check int)
          "of_meta budgets against routed runtime (openai.gpt=64000), not default (128000)"
          64000
          res.Keeper_context_runtime.effective_budget)
;;

let test_route_context_budget_resolves_an_order () =
  with_runtime_file (fun path ->
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path (runtime_config ^ coding_order) with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "order fixture reload failed: %s" msg);
    (match
       Keeper_context_runtime.resolve_max_context_resolution_for_route
         ~requested_override:None ~route:"coding"
     with
     | Ok (resolved_runtime_id, resolution) ->
       Alcotest.(check string) "order resolves to its first candidate"
         "openai.gpt" resolved_runtime_id;
       Alcotest.(check int) "order resolves first candidate's budget"
         64000 resolution.effective_budget
     | Error err ->
       Alcotest.failf "declared order route must resolve: %s"
         (Keeper_context_runtime.max_context_resolution_error_to_string err));
    (match
       Keeper_context_runtime.resolve_max_context_resolution_for_route
         ~requested_override:None ~route:"missing.route"
     with
     | Error (Keeper_context_runtime.Runtime_context_window_unavailable { runtime_id }) ->
       Alcotest.(check string) "missing route keeps unresolved id"
         "missing.route" runtime_id
     | Error err ->
       Alcotest.failf "unexpected error for missing route: %s"
         (Keeper_context_runtime.max_context_resolution_error_to_string err)
     | Ok _ -> Alcotest.fail "missing route must not resolve");
    match
      Keeper_context_runtime.resolve_max_context_resolution_for_route
        ~requested_override:(Some 0) ~route:"coding"
    with
    | Error (Keeper_context_runtime.Invalid_requested_context_override 0) -> ()
    | Error err ->
      Alcotest.failf "unexpected error for invalid override: %s"
        (Keeper_context_runtime.max_context_resolution_error_to_string err)
    | Ok _ -> Alcotest.fail "non-positive override must be rejected on lane route")
;;

let test_max_output_tokens_accessor_projects_catalog () =
  let max_output_tokens id =
    Option.bind (Runtime.get_runtime_by_id id) Runtime_instance.max_output_tokens_of_runtime
  in
  with_runtime_thinking (fun () ->
    Alcotest.(check (option int))
      "explicitly declared catalog ceiling is projected verbatim"
      (Some 200000)
      (max_output_tokens (entry_runtime "bigout"));
    Alcotest.(check (option int))
      "catalog row projects its declared max_output_tokens"
      (Some 65536)
      (max_output_tokens (entry_runtime "thinkdefault"));
    Alcotest.(check (option int))
      "reasoning runtime whose model is absent from the catalog projects None"
      None
      (max_output_tokens (entry_runtime "think"));
    Alcotest.(check (option int))
      "unknown runtime id projects None (no capability record)"
      None
      (max_output_tokens "bogus.binding"))
;;

(* Three runtimes of the fixture catalog's provider that differ in output
   ceiling and declared effort. The default has both, so its row is
   checked against values that are not null. *)
let runtime_config_resolved_rows =
  {|
[runtime]
default = "effortful"

[providers.ollama_cloud]
display-name = "Ollama Cloud"
protocol = "openai-compatible-http"
endpoint = "https://ollama.example/v1"
max-concurrent = 1

[runtime.orders.effortful]
steps = [{ service = "ollama_cloud", model = "qwen36-35b-a3b-mtp", effort = "high" }]

[runtime.orders.bigout]
steps = [{ service = "ollama_cloud", model = "reasoning-big-out" }]

[runtime.orders.think]
steps = [{ service = "ollama_cloud", model = "think", thinking = true }]

[runtime.services.ollama_cloud.models.qwen36-35b-a3b-mtp]
max-context = 128000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.ollama_cloud.models.qwen36-35b-a3b-mtp.capabilities]
thinking-control-format = "reasoning-effort"

[runtime.services.ollama_cloud.models.think]
max-context = 128000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.ollama_cloud.models.think.capabilities]
thinking-control-format = "reasoning-enabled"
|}
;;

let test_resolved_rows_carry_their_own_binding () =
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  with_temp_dir "runtime-resolved-rows" @@ fun dir ->
  (* [Workspace.default_config] points the process at [dir], and the config
     directory resolver keeps what it found there. Both go back after this
     case, because [dir] is removed. *)
  Masc_test_deps.with_workspace dir
  @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      Config_dir_resolver.reset ())
    (fun () ->
      with_model_catalog_content runtime_thinking_model_catalog @@ fun () ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path runtime_config_resolved_rows;
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
      let view = Runtime_resolved_view.load ~now:0. ~config:(Workspace.default_config dir) in
      let row id =
        match
          List.find_opt
            (fun (row : Runtime_resolved_view.runtime) -> String.equal row.runtime_id id)
            view.runtimes
        with
        | Some row -> row
        | None -> Alcotest.failf "no resolved row for %s" id
      in
      let fields (row : Runtime_resolved_view.runtime) =
        row.max_output_tokens, row.declared_reasoning_effort
      in
      Alcotest.(check (list (triple string (option int) (option string))))
        "each row's ceiling and declared effort come from its own binding"
        [ "effortful", Some 65536, Some "high"; "bigout", Some 200000, None; "think", None, None ]
        (List.map
           (fun route ->
              let ceiling, effort = fields (row (entry_runtime route)) in
              route, ceiling, effort)
           [ "effortful"; "bigout"; "think" ]))
;;

let test_max_context_accessor_clamps_to_provider_cap () =
  with_runtime_thinking (fun () ->
    Alcotest.(check (option int))
      "runtime TOML 524288 is clamped to provider/AGENT_CORE qwen36 cap 131072"
      (Some 131072)
      (Runtime.get_runtime_by_id (entry_runtime "stalecontext")
       |> Option.map Runtime_instance.max_context_of_runtime);
    let resolution =
      resolve_budget ~requested_override:None (entry_runtime "stalecontext")
    in
    Alcotest.(check int)
      "keeper context budget uses provider-effective cap"
      131072
      resolution.Keeper_context_runtime.effective_budget)
;;

(* #36540: the [Provider_config] handed to AGENT_CORE must carry the same
   effective window the keeper budget uses. The adapter used to forward the
   raw runtime.toml override, so AGENT_CORE's exact-fit admission and response
   telemetry ([Provider_config.context_window]) sized against 524288 while the
   keeper budget was 131072. *)
let test_agent_core_provider_config_carries_effective_context_window () =
  with_runtime_thinking (fun () ->
    let provider_config_of runtime_id =
      match Runtime.get_runtime_by_id runtime_id with
      | Some (rt : Runtime_instance.t) ->
        (match rt.execution with
         | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
         | Runtime_execution.Codex_app_server _
         | Runtime_execution.Claude_code _
         | Runtime_execution.Acp _ ->
           Alcotest.failf "%s must materialize as an agent_core runtime" runtime_id)
      | None -> Alcotest.failf "expected %s runtime" runtime_id
    in
    let stalecontext = provider_config_of (entry_runtime "stalecontext") in
    Alcotest.(check (option int))
      "over-catalog override is clamped in the AGENT_CORE-facing config"
      (Some 131072)
      stalecontext.Llm_provider.Provider_config.max_context;
    Alcotest.(check (option int))
      "context_window (exact-fit admission, response telemetry) reads the clamped window"
      (Some 131072)
      (Llm_provider.Provider_config.context_window stalecontext);
    let thinkdefault = provider_config_of (entry_runtime "thinkdefault") in
    Alcotest.(check (option int))
      "in-catalog override passes through untouched"
      (Some 128000)
      thinkdefault.Llm_provider.Provider_config.max_context;
    Alcotest.(check (option int))
      "context_window reads the declared window under the cap"
      (Some 128000)
      (Llm_provider.Provider_config.context_window thinkdefault);
    let think = provider_config_of (entry_runtime "think") in
    Alcotest.(check (option int))
      "uncatalogued model keeps its runtime.toml window"
      (Some 128000)
      (Llm_provider.Provider_config.context_window think))
;;

(* A model the embedded catalog has no row for, served over ollama_cloud's
   OpenAI-compatible wire. Its only window is the runtime.toml declaration, so
   that value must stand: the provider preset has no window to clamp it with.
   Live 2026-09-15: glm-5.3-flash declared 1048576 (ollama.com /api/show) was
   clamped to a 128000 preset guess and pulled its lanes' turn budget down. *)
let runtime_config_uncatalogued_wide_context =
  {|
[runtime]
default = "wide"

[providers.ollama_cloud]
display-name = "Ollama Cloud"
protocol = "openai-compatible-http"
endpoint = "https://ollama.example/v1"
max-concurrent = 1

[runtime.orders.wide]
steps = [{ service = "ollama_cloud", model = "not-yet-catalogued-wide-model" }]

[runtime.services.ollama_cloud.models.not-yet-catalogued-wide-model]
max-context = 1048576
tools-support = true
streaming = true
|}
;;

let test_max_context_of_uncatalogued_model_keeps_runtime_declaration () =
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  with_temp_dir "runtime-uncatalogued-context" @@ fun dir ->
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path runtime_config_uncatalogued_wide_context;
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
      match
        Option.bind
          (Runtime.get_runtime_by_id (entry_runtime "wide"))
          Runtime_instance.resolve_max_context_of_runtime
      with
      | None -> Alcotest.fail "the wide model must resolve a context window"
      | Some (window, source) ->
        Alcotest.(check int) "runtime.toml window stands" 1048576 window;
        Alcotest.(check string)
          "source is the runtime.toml override, not a preset clamp"
          "binding_override"
          (Runtime_instance.max_context_source_to_string source))
;;

let test_historical_qwen36_context_overflow_fixture_replays_provider_cap () =
  let fields =
    parse_key_value_fixture
      (fixture_path "test/fixtures/context-overflow-qwen36-2026-06-29.env")
  in
  let runtime_id = fixture_field fields "runtime_id" in
  let provider_model = fixture_field fields "provider_model" in
  let keeper_logged_max_context =
    fixture_int_field fields "keeper_logged_max_context"
  in
  let agent_core_provider_limit = fixture_int_field fields "agent_core_provider_limit" in
  Alcotest.(check string)
    "fixture runtime id"
    "ollama_cloud.stalecontext"
    runtime_id;
  Alcotest.(check int)
    "fixture captures historical keeper-side oversized budget"
    524288
    keeper_logged_max_context;
  Alcotest.(check int)
    "fixture captures AGENT_CORE provider cap"
    131072
    agent_core_provider_limit;
  with_runtime_thinking (fun () ->
    let current = Runtime.get_runtime_by_id (entry_runtime "stalecontext") in
    Alcotest.(check (option string))
      "the order calls the model of the fixture"
      (Some provider_model)
      (Option.map (fun (runtime : Runtime_instance.t) -> runtime.model.api_name) current);
    Alcotest.(check (option int))
      "current runtime accessor replays fixture through provider cap"
      (Some agent_core_provider_limit)
      (Option.map Runtime_instance.max_context_of_runtime current);
    let resolution =
      resolve_budget ~requested_override:None (entry_runtime "stalecontext")
    in
    Alcotest.(check int)
      "current keeper budget no longer reproduces historical oversized value"
      agent_core_provider_limit
      resolution.Keeper_context_runtime.effective_budget;
    Alcotest.(check bool)
      "historical oversized keeper budget is not current effective budget"
      false
      (resolution.Keeper_context_runtime.effective_budget
       = keeper_logged_max_context))
;;

let suites =
  [ ( "driver lookup"
    , [ Alcotest.test_case
            "get_runtime_by_id resolves known / fails fast on unknown"
            `Quick
            test_get_runtime_by_id_resolves_and_fails_fast
      ; Alcotest.test_case
            "rerank resolver resolves the requested runtime (audit F8)"
            `Quick
            test_rerank_resolver_resolves_requested_runtime
      ; Alcotest.test_case
            "rerank resolver errors on unknown runtime id, no default substitution"
            `Quick
            test_rerank_resolver_errors_on_unknown_runtime_id
      ; Alcotest.test_case
            "rerank resolver rejects a missing declared env credential"
            `Quick
            test_rerank_resolver_rejects_missing_declared_env_credential
      ; Alcotest.test_case
            "context budget uses selected runtime max-context"
            `Quick
            test_context_budget_uses_selected_runtime
      ; Alcotest.test_case
            "context budget source uses shared SSOT"
            `Quick
            test_context_budget_source_is_shared_ssot
      ; Alcotest.test_case
            "runtime budget source survives to status JSON"
            `Quick
            test_runtime_budget_source_survives_to_status_json
      ; Alcotest.test_case
            "strict context budget rejects unavailable capacity and invalid override"
            `Quick
            test_strict_context_budget_rejects_unavailable_and_invalid_override
      ; Alcotest.test_case
            "of_meta projection prefers the routed runtime"
            `Quick
            test_of_meta_projection_budgets_against_routed_runtime
      ; Alcotest.test_case
            "route context budget resolves an order"
            `Quick
            test_route_context_budget_resolves_an_order
      ; Alcotest.test_case
            "Codex official-client runtime cannot enter AGENT_CORE runner"
            `Quick
            test_codex_runtime_cannot_enter_agent_core_runner
      ; Alcotest.test_case
            "Codex official-client runtime has no AGENT_CORE thinking seed"
            `Quick
            test_codex_runtime_has_no_agent_core_thinking_seed
      ; Alcotest.test_case
            "a step that says nothing sends no thinking request"
            `Quick
            test_a_step_that_says_nothing_sends_no_thinking_request
      ; Alcotest.test_case
            "a step whose thinking request admission refuses is refused at load"
            `Quick
            test_step_whose_thinking_request_admission_refuses_is_refused_at_load
      ] )
  ; ( "runtime token capacity projection"
    , [ Alcotest.test_case
            "max_output_tokens_of_runtime projects catalog ceiling"
            `Quick
            test_max_output_tokens_accessor_projects_catalog
      ; Alcotest.test_case
            "resolved rows carry their own binding"
            `Quick
            test_resolved_rows_carry_their_own_binding
      ; Alcotest.test_case
            "max_context_of_runtime clamps runtime TOML to provider cap"
            `Quick
            test_max_context_accessor_clamps_to_provider_cap
      ; Alcotest.test_case
            "AGENT_CORE provider config carries the effective window"
            `Quick
            test_agent_core_provider_config_carries_effective_context_window
      ; Alcotest.test_case
            "uncatalogued model keeps its runtime.toml window"
            `Quick
            test_max_context_of_uncatalogued_model_keeps_runtime_declaration
      ; Alcotest.test_case
            "historical qwen36 overflow fixture replays provider cap"
            `Quick
            test_historical_qwen36_context_overflow_fixture_replays_provider_cap
      ] )
  ]
