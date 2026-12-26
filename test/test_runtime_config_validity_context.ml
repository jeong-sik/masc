open Alcotest
open Masc
open Test_runtime_config_validity_fixture

(* PR-6 (bugs #14/#15/#36): a model's [max-context] is optional — a runtime
   can resolve its effective context window from the runtime.toml override,
   the AGENT_CORE capability catalog, or the override clamped by the catalog cap.
   The four cases below cover [Runtime_instance.resolve_max_context_of_runtime]'s
   full match; the fifth covers the assignment-document default-rider join
   (bug #14) that the assignments of [Runtime_resolved_view] depend on. *)

let test_runtime_max_context_capability_only_uses_catalog_cap () =
  let catalog =
    ollama_cloud_provider_row
    ^ "[[models]]\n\
     model_id = \"cap-only-model\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 4096\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"cap-only-model\" }]\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "capability-only max-context should load: %s" msg
         | Ok () ->
           (match Runtime.get_runtime_by_id "ollama_cloud.cap-only-model" with
            | None -> fail "expected ollama_cloud.cap-only-model runtime"
            | Some rt ->
              check (option (pair int string)) "capability-derived max-context"
                (Some (4096, "capability"))
                (Runtime_instance.resolve_max_context_of_runtime rt
                 |> Option.map (fun (n, source) ->
                   n, Runtime_instance.max_context_source_to_string source)))))

let test_runtime_max_context_override_below_cap_wins_as_override () =
  let catalog =
    "[[models]]\n\
     model_id = \"override-under-cap\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 8192\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"override-under-cap\" }]\n\
     \n\
     [runtime.services.ollama_cloud.models.override-under-cap]\n\
     max-context = 2048\n\
     tools-support = false\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "override-below-cap should load: %s" msg
         | Ok () ->
           (match Runtime.get_runtime_by_id "ollama_cloud.override-under-cap" with
            | None -> fail "expected ollama_cloud.override-under-cap runtime"
            | Some rt ->
              check (option (pair int string)) "override wins under the catalog cap"
                (Some (2048, "binding_override"))
                (Runtime_instance.resolve_max_context_of_runtime rt
                 |> Option.map (fun (n, source) ->
                   n, Runtime_instance.max_context_source_to_string source)))))

let test_runtime_max_context_override_above_cap_is_clamped () =
  let catalog =
    "[[models]]\n\
     model_id = \"override-over-cap\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 8192\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"override-over-cap\" }]\n\
     \n\
     [runtime.services.ollama_cloud.models.override-over-cap]\n\
     max-context = 16384\n\
     tools-support = false\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "override-above-cap should load (clamped): %s" msg
         | Ok () ->
           (match Runtime.get_runtime_by_id "ollama_cloud.override-over-cap" with
            | None -> fail "expected ollama_cloud.override-over-cap runtime"
            | Some rt ->
              check (option (pair int string))
                "override above the catalog cap is clamped to the cap"
                (Some (8192, "binding_override_clamped_by_capability"))
                (Runtime_instance.resolve_max_context_of_runtime rt
                 |> Option.map (fun (n, source) ->
                   n, Runtime_instance.max_context_source_to_string source)));
           let meta =
             match
               Masc_test_deps.meta_of_json_fixture
                 (`Assoc
                    [ "name", `String "direct-cap-clamp"
                    ; "trace_id", `String "test-direct-cap-clamp"
                    ])
             with
             | Ok meta -> { meta with max_context_override = Some 128000 }
             | Error detail -> failf "direct meta fixture failed: %s" detail
           in
           match
             Result.bind
               (Keeper_unified_turn_pre_dispatch.turn_route ~keeper_name:meta.name)
               (fun runtime_id ->
                  Keeper_unified_turn_pre_dispatch.build_runtime_execution
                    ~meta
                    ~runtime_id
                    ~deferred_runtime_lane:None)
           with
           | Error error ->
             failf
               "direct runtime execution should resolve: %s"
               (Agent_core.Error.to_string error)
           | Ok execution ->
             check int
               "direct first attempt receives the provider-effective budget"
               8192
               execution.max_context;
             check int
               "direct execution preserves the resolved effective budget"
               8192
               execution.max_context_resolution.effective_budget;
             check (option int)
               "direct execution retains the requested override for diagnostics"
               (Some 128000)
               execution.max_context_resolution.requested_override))

(* #28765: the observed incident shape — a 1,048,576-window lane entry
   point whose sibling has a 203,000 window. The turn
   budget must be the smallest candidate window, because the prompt is
   shaped once and any candidate can serve it. *)
let test_lane_budget_is_bound_by_smallest_candidate_window () =
  let catalog =
    "[[models]]\n\
     model_id = \"lane-big\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 1048576\n\
     \n\
     [[models]]\n\
     model_id = \"lane-small\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 203000\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"ollama_cloud.lane-big\"\n\
     \n\
     [runtime.orders.\"ollama_cloud.lane-big\"]\n\
     steps = [\n\
     \  { service = \"ollama_cloud\", model = \"lane-big\" },\n\
     \  { service = \"ollama_cloud\", model = \"lane-small\" },\n\
     ]\n\
     \n\
     [runtime.services.ollama_cloud.models.lane-big]\n\
     max-context = 1048576\n\
     tools-support = false\n\
     \n\
     [runtime.services.ollama_cloud.models.lane-small]\n\
     max-context = 203000\n\
     tools-support = false\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "lane fixture should load: %s" msg
         | Ok () ->
           let meta =
             match
               Masc_test_deps.meta_of_json_fixture
                 (`Assoc
                    [ "name", `String "lane-min-budget"
                    ; "trace_id", `String "test-lane-min-budget"
                    ])
             with
             | Ok meta -> meta
             | Error detail -> failf "lane meta fixture failed: %s" detail
           in
           match
             Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta
               ~runtime_id:"ollama_cloud.lane-big"
               ~deferred_runtime_lane:None
           with
           | Error error ->
             failf
               "lane execution should resolve: %s"
               (Agent_core.Error.to_string error)
           | Ok execution ->
             check int
               "turn budget is the smallest lane candidate window"
               203000
               execution.max_context;
             check int
               "stored resolution is the binding candidate's"
               203000
               execution.max_context_resolution.effective_budget;
             check string "budget identifies the limiting binding"
               "ollama_cloud.lane-small" execution.max_context_resolution.budget_runtime_id;
             let visited = ref [] in
             let lookup id =
               visited := id :: !visited;
               Runtime.get_runtime_by_id id
             in
             let narrowed =
               Keeper_context_runtime.resolve_lane_budget
                 ~lookup ~entry_runtime_id:"ollama_cloud.lane-big"
                 ~remaining_ids:
                   [ "gone.a"; "ollama_cloud.lane-small"; "gone.a"
                   ; "ollama_cloud.lane-big"; "gone.b"; "ollama_cloud.lane-small" ]
                 ~requested_override:(Some 120000)
             in
             (match narrowed with
              | Error err -> fail (Keeper_context_runtime.max_context_resolution_error_to_string err)
              | Ok budget ->
                check (list string) "overlapping deferred and entry walks read each binding once"
                  [ "ollama_cloud.lane-big"; "gone.a"; "ollama_cloud.lane-small"; "gone.b" ]
                  (List.rev !visited);
                check (list string) "missing siblings retain first-seen order"
                  [ "gone.a"; "gone.b" ] budget.unresolved_candidates;
                check int "operator request bounds both windows" 120000 budget.limiting.effective_budget;
                check string "on equal effective budgets the entry remains the witness"
                  "ollama_cloud.lane-big" budget.limiting.budget_runtime_id);
             check string
               "execution keeps the entry-point runtime id"
               "ollama_cloud.lane-big"
               execution.runtime_id))

(* #38503: a deferred walk resumes at [next_runtime_id] and then rotates
   through [later_runtime_ids]. The prompt is shaped once, so the budget is the
   smallest window among all of them, not the next candidate's alone. *)
let test_deferred_budget_is_bound_by_a_later_candidate_window () =
  let catalog =
    "[[models]]\n\
     model_id = \"deferred-big\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 1048576\n\
     \n\
     [[models]]\n\
     model_id = \"deferred-mid\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 300000\n\
     \n\
     [[models]]\n\
     model_id = \"deferred-small\"\n\
     provider_name = \"ollama_cloud\"\n\
     base = \"ollama_cloud\"\n\
     max_context_tokens = 203000\n"
  in
  let runtime_toml =
    "[providers.ollama_cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://ollama.com/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"ollama_cloud\", model = \"deferred-big\" }]\n\
     \n\
     [runtime.orders.mid]\n\
     steps = [{ service = \"ollama_cloud\", model = \"deferred-mid\", temperature = 0.35 }]\n\
     \n\
     [runtime.orders.\"ollama_cloud.deferred-mid-temperature-0.35\"]\n\
     steps = [{ service = \"ollama_cloud\", model = \"deferred-small\", temperature = 0.15 }]\n\
     \n\
     [runtime.services.ollama_cloud.models.deferred-big]\n\
     max-context = 1048576\n\
     tools-support = false\n\
     \n\
     [runtime.services.ollama_cloud.models.deferred-mid]\n\
     max-context = 300000\n\
     tools-support = false\n\
     \n\
     [runtime.services.ollama_cloud.models.deferred-small]\n\
     max-context = 203000\n\
     tools-support = false\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match Runtime.init_default ~config_path:path with
         | Error msg -> failf "deferred fixture should load: %s" msg
         | Ok () ->
           let meta =
             match
               Masc_test_deps.meta_of_json_fixture
                 (`Assoc
                    [ "name", `String "deferred-min-budget"
                    ; "trace_id", `String "test-deferred-min-budget"
                    ])
             with
             | Ok meta -> meta
             | Error detail -> failf "deferred meta fixture failed: %s" detail
           in
           let hint =
             Keeper_walk_order.restore_deferred_runtime_lane
               ~assignment_id:"ollama_cloud.deferred-big"
               ~failed_runtime_id:"ollama_cloud.deferred-big"
               ~next_runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
               ~later_runtime_ids:[ "ollama_cloud.deferred-small-temperature-0.15" ]
               ~failure:(Agent_core.Error.Internal "first candidate failed")
           in
           let hint_with_unknown_later =
             Keeper_walk_order.restore_deferred_runtime_lane
               ~assignment_id:"ollama_cloud.deferred-big"
               ~failed_runtime_id:"ollama_cloud.deferred-big"
               ~next_runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
               ~later_runtime_ids:[ "ollama_cloud.absent" ]
               ~failure:(Agent_core.Error.Internal "first candidate failed")
           in
           let execution ~runtime_id ~deferred_runtime_lane =
             Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta
               ~runtime_id
               ~deferred_runtime_lane
           in
           let max_context ~runtime_id ~deferred_runtime_lane =
             match execution ~runtime_id ~deferred_runtime_lane with
             | Error error ->
               failf
                 "deferred execution should resolve: %s"
                 (Agent_core.Error.to_string error)
             | Ok execution -> execution.max_context
           in
           check int
             "a fresh request uses the same-named lane"
             203000
             (max_context ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35" ~deferred_runtime_lane:None);
           check int
             "the budget is the smallest window of the resumed suffix"
             203000
             (max_context
                ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
                ~deferred_runtime_lane:(Some hint));
           (match execution ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
                    ~deferred_runtime_lane:(Some hint_with_unknown_later) with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok execution ->
              check string "a resumed binding is never reinterpreted as a lane"
                "ollama_cloud.deferred-mid-temperature-0.35" execution.max_context_resolution.budget_runtime_id;
              check (float 0.) "the resumed head sets temperature"
                0.35 execution.temperature);
           (match execution ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35" ~deferred_runtime_lane:(Some hint) with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok execution ->
              check string "resumed suffix shares its limit and witness"
                "ollama_cloud.deferred-small-temperature-0.15" execution.max_context_resolution.budget_runtime_id);
           check int
             "a later candidate with no resolvable window does not bound the turn"
             300000
             (max_context
                ~runtime_id:"ollama_cloud.deferred-mid-temperature-0.35"
                ~deferred_runtime_lane:(Some hint_with_unknown_later));
           match execution ~runtime_id:"ollama_cloud.deferred-big" ~deferred_runtime_lane:(Some hint) with
           | Error _ -> ()
           | Ok _ -> fail "a hint that resumes at another runtime was accepted"))

let test_runtime_max_context_missing_both_sources_rejected_at_load () =
  let runtime_toml =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"nocap\" }]\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_temp_runtime_toml runtime_toml (fun path ->
         match load_list_text ~config_path:path with
         | Ok _ ->
           fail
             "runtime with no max-context override and no capability catalog \
              row should be rejected at load (fail-closed, no silent \
              default)"
         | Error msg ->
           check bool "load error names the max-context field" true
             (String_util.contains_substring msg "max-context")))

let parse_scoped_context text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors -> failf "scoped context parse: %s" (render_parse_errors errors)
;;

let materialize_scoped_context (config : Runtime_schema.config) =
  match Runtime_instance.of_binding config (List.hd config.bindings) with
  | Ok runtime -> runtime
  | Error reason -> failf "scoped context binding must materialize: %s"
      (Runtime_config_error.string_of_drop_reason reason)
;;

let scoped_context_runtime text = materialize_scoped_context (parse_scoped_context text)

(* The narrowest of the windows that the model's table, its account and the
   order state is the one that holds. *)
let test_the_narrowest_declared_context_reaches_admission () =
  List.iter (fun http ->
    List.iter (fun (provider_context, order_context, expected) ->
      let runtime = scoped_context_runtime
        (scoped_context_config ~http ~provider_context ~order_context ()) in
      check (option (pair int string)) "resolved scoped declaration"
        (Some (expected, "binding_override"))
        (Runtime_instance.resolve_max_context_of_runtime runtime
         |> Option.map (fun (tokens, source) -> tokens, Runtime_instance.max_context_source_to_string source));
      match runtime.execution with
      | Runtime_execution.Agent_core sealed ->
        let config = Masc_test_deps.api_config sealed in
        check (option int) "HTTP admission uses the same window" (Some expected) config.max_context;
        check (option int) "custom capability uses selected window, not the model's own" (Some expected)
          (Option.bind (Llm_provider.Provider_config.capabilities_for_config_model config)
             (fun caps -> caps.Llm_provider.Capabilities.max_context_tokens))
      | Runtime_execution.Codex_app_server _ -> ()
      | _ -> fail "unexpected fixture execution owner")
      ["", "", 272000;
       "max-context = 400000", "", 272000;
       "max-context = 128000", "", 128000;
       "max-context = 400000", "max-context = 100000", 100000;
       "max-context = 128000", "max-context = 200000", 128000])
    [false; true]
;;

let context_account id extra = Printf.sprintf
  "[providers.%s]\nprotocol = \"codex-app-server\"\ncommand = \"codex\"\naccount-home = \"/tmp/shared-context-account\"\n%s\n" id extra
;;

(* One model, served by three accounts that each hold it to another window. *)
let check_three_windows (cfg : Runtime_schema.config) =
  List.iter (fun (provider_id, expected) ->
    let binding = List.find (fun (binding : Runtime_schema.binding) -> binding.provider_id = provider_id) cfg.bindings in
    let runtime = match Runtime_instance.of_binding cfg binding with
      | Ok runtime -> runtime
      | Error reason -> failf "coexisting binding must materialize: %s"
          (Runtime_config_error.string_of_drop_reason reason) in
    check string "shared provider API model" "gpt-6.1-sol" runtime.model.api_name;
    check int "independent served window" expected (Runtime_instance.max_context_of_runtime runtime))
    ["standard", 272000; "medium", 400000; "large", 1000000]
;;

let test_same_model_context_windows_coexist () =
  let text = String.concat "\n"
    [context_account "standard" "max-context = 272000"; context_account "medium" "max-context = 400000";
     context_account "large" "";
     "[runtime]\ndefault = \"main\"";
     "[runtime.orders.main]\nsteps = [{ service = \"codex\", model = \"gpt-6.1-sol\" }]";
     "[runtime.services.codex]\naccounts = [\"standard\", \"medium\", \"large\"]";
     "[runtime.services.codex.models.\"gpt-6.1-sol\"]\nmax-context = 1000000"] in
  let cfg = match Runtime_toml.parse_string text with
    | Ok cfg -> cfg | Error errs -> failf "coexisting config: %s" (render_parse_errors errs) in
  check string "one model definition" "gpt-6.1-sol" (described_model_spec cfg).api_name;
  check_three_windows cfg
;;

let test_context_declarations_reject_nonpositive_and_wrong_type () =
  List.iter (fun value ->
    List.iter (fun provider ->
      let field = "max-context = " ^ value in
      let text = if provider then scoped_context_config ~provider_context:field ()
        else scoped_context_config ~order_context:field () in
      match Runtime_toml.parse_string text with
      | Error _ -> ()
      | Ok _ -> fail "invalid scoped max-context was accepted") [false; true])
    ["0"; "-1"; "\"400000\""; "400000.0"; "true"]
;;

let scoped_context_catalog =
  "[[models]]\nmodel_id = \"scoped-context-fixture\"\nprovider_name = \"scoped\"\nbase = \"openai_chat\"\nmax_context_tokens = 500000\n"
;;

let check_effective_window config ~effective ~provenance =
  let runtime = materialize_scoped_context config in
  check (option (pair int string)) "the runtime reports the effective value and its source"
    (Some (effective, provenance))
    (Runtime_instance.resolve_max_context_of_runtime runtime
     |> Option.map (fun (tokens, source) -> tokens, Runtime_instance.max_context_source_to_string source));
  check (option int) "HTTP admission agrees with runtime resolution" (Some effective)
    (agent_core_provider_config runtime).max_context
;;

let test_context_scopes_preserve_genuine_catalog_cap () =
  with_model_catalog_content scoped_context_catalog
    (fun () ->
      (* A direct caller can supply an OCaml record without the TOML parser.
         A malformed binding must not silently acquire the catalog window. *)
      let cfg = parse_scoped_context (scoped_context_config ~http:true ()) in
      let binding = List.hd cfg.bindings in
      List.iter (fun value ->
        match provider_config_for_binding cfg { binding with max_context = Some value } with
        | Error _ -> ()
        | Ok config ->
          failf "override %d reached admission with context %s" value
            (match Llm_provider.Provider_config.context_window config with
             | Some n -> string_of_int n
             | None -> "unknown"))
        [0; -1];
      List.iter (fun (model_context, provider_context, order_context, effective, provenance) ->
        let config = parse_scoped_context
          (scoped_context_config ~http:true ~model_context ~provider_context ~order_context ()) in
        check_effective_window config ~effective ~provenance)
        [ "max-context = 272000", "", "", 272000, "binding_override"
        ; "max-context = 1000000", "", "", 500000, "binding_override_clamped_by_capability"
        ; "max-context = 1000000", "max-context = 800000", "", 500000, "binding_override_clamped_by_capability"
        ; "max-context = 1000000", "", "max-context = 500000", 500000, "binding_override"
        ; "max-context = 1000000", "max-context = 800000", "max-context = 128000", 128000, "binding_override" ])
;;

let test_context_scope_survives_config_edit () =
  let text = scoped_context_config ~provider_context:"max-context = 200000"
      ~order_context:"max-context = 128000" () in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot) (fun () ->
    with_temp_runtime_toml text (fun path ->
      (match Runtime_config_commit.edit_config_text ~runtime_config_path:path (fun current ->
         current ^ "\n[tui]\ntheme = \"gruvbox-dark\"\n") with
       | Ok _ -> () | Error detail -> failf "scoped config edit: %s" detail);
      let runtime = scoped_context_runtime (Fs_compat.load_file path) in
      check (option int) "provider declaration survives saving" (Some 200000) runtime.provider.max_context;
      check (option int) "order declaration survives saving" (Some 128000) runtime.binding.max_context;
      check int "saved resolution remains scoped" 128000 (Runtime_instance.max_context_of_runtime runtime)))
;;

let suites =
  [ ( "context window"
    , [ test_case "same model serves three context windows concurrently" `Quick
            test_same_model_context_windows_coexist
      ; test_case "the narrowest declared context reaches admission" `Quick
            test_the_narrowest_declared_context_reaches_admission
      ; test_case "scoped context declarations reject invalid values" `Quick
            test_context_declarations_reject_nonpositive_and_wrong_type
      ; test_case "scoped declarations retain real catalog context caps" `Quick
            test_context_scopes_preserve_genuine_catalog_cap
      ; test_case "scoped context declarations survive config edits" `Quick
            test_context_scope_survives_config_edit
      ; test_case
            "max-context: capability-only source uses the catalog cap"
            `Quick test_runtime_max_context_capability_only_uses_catalog_cap
      ; test_case
            "max-context: override below the catalog cap wins as override"
            `Quick test_runtime_max_context_override_below_cap_wins_as_override
      ; test_case
            "max-context: override above the catalog cap is clamped"
            `Quick test_runtime_max_context_override_above_cap_is_clamped
      ; test_case
            "max-context: lane budget is bound by the smallest candidate window"
            `Quick test_lane_budget_is_bound_by_smallest_candidate_window
      ; test_case
            "max-context: deferred budget is bound by a later candidate window"
            `Quick test_deferred_budget_is_bound_by_a_later_candidate_window
      ; test_case
            "max-context: missing both sources is rejected at load"
            `Quick test_runtime_max_context_missing_both_sources_rejected_at_load
      ] )
  ]
