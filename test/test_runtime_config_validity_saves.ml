open Alcotest
open Test_runtime_config_validity_fixture

let empty_env _name = None

let parse_or_fail content =
  match Keeper_toml_loader.parse_toml content with
  | Ok doc -> doc
  | Error msg -> failf "TOML parse failed: %s" msg

let test_runtime_json_not_in_repo_config () =
  let path = Filename.concat (repo_root ()) "config/runtime.json" in
  check bool "retired runtime.json absent" false (Sys.file_exists path)

(* The Slack poll lane is gone (#60624). An operator's runtime.toml that still
   has its two keys loads, as the Slack Keeper app guide tells them. *)
let test_a_runtime_toml_with_the_slack_poll_keys_loads () =
  let config =
    "[slack]\n\
     enabled = true\n\
     trigger_policy = \"mention_or_thread\"\n\
     poll_enabled = false\n\
     poll_interval_sec = 900\n"
  in
  match Runtime_toml.parse_string config with
  | Ok _ -> ()
  | Error errors ->
    fail
      (String.concat
         ", "
         (List.map (fun (error : Runtime_toml.parse_error) -> error.path) errors))

let test_toml_catalog_resolves_web_search_keys () =
  let doc =
    parse_or_fail
      "[web_search]\n\
       searxng_url = \"http://localhost:8888\"\n\
       provider_order = \"searxng,brave,tavily\"\n\
       timeout_sec = 12\n\
       cache_ttl_sec = 45.5\n"
  in
  let count, overrides =
    Keeper_runtime_config.resolve_overrides ~env_lookup:empty_env doc
  in
  check int "applied web search overrides" 4 count;
  check (option string) "searxng url" (Some "http://localhost:8888")
    (List.assoc_opt "MASC_WEB_SEARCH_SEARXNG_URL" overrides);
  check (option string) "provider order" (Some "searxng,brave,tavily")
    (List.assoc_opt "MASC_WEB_SEARCH_PROVIDER_ORDER" overrides);
  check (option string) "timeout" (Some "12")
    (List.assoc_opt "MASC_WEB_SEARCH_TIMEOUT_SEC" overrides);
  check (option string) "cache ttl" (Some "45.5")
    (List.assoc_opt "MASC_WEB_SEARCH_CACHE_TTL_SEC" overrides);
  (* No [web_search] key reads the environment: a shell that exports the
     store name, or the variable SearXNG's address once came from, changes
     nothing. *)
  let exported name =
    if List.mem name [ "MASC_WEB_SEARCH_SEARXNG_URL"; "MASC_SEARXNG_URL" ]
    then Some "http://operator.example"
    else None
  in
  let count, overrides =
    Keeper_runtime_config.resolve_overrides ~env_lookup:exported doc
  in
  check int "the environment preempts no web search key" 4 count;
  check (option string) "searxng url still comes from the file"
    (Some "http://localhost:8888")
    (List.assoc_opt "MASC_WEB_SEARCH_SEARXNG_URL" overrides)

let test_runtime_toml_reserves_web_search_namespace () =
  let content =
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
     tools-support = false\n\
     \n\
     [web_search]\n\
     searxng_url = \"http://localhost:8888\"\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse with [web_search]:\n%s" rendered
  | Ok cfg ->
    check int "web_search is not a provider binding" 1
      (List.length cfg.Runtime_schema.bindings);
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "missing max-concurrent means no static cap" None
         binding.Runtime_schema.max_concurrent
     | _ -> ());
    check (option string) "default route" (Some "main")
      cfg.Runtime_schema.default_runtime_id

let test_runtime_toml_rejects_unknown_runtime_key () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     defualt = \"local.typo\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "unknown [runtime] key should fail parse"
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    check bool "error mentions runtime.defualt" true
      (String_util.contains_substring rendered "runtime.defualt");
    check bool "error explains unknown runtime key" true
      (String_util.contains_substring rendered "unknown [runtime] key")

let test_runtime_toml_parses_optional_media_table () =
  let content =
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
     tools-support = false\n\
     \n\
     [runtime.media]\n\
     vision_reader = { service = \"local\", model = \"sample\" }\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse [runtime.media]:\n%s" rendered
  | Ok cfg ->
    check (option string) "vision_reader" (Some "local.sample")
      cfg.Runtime_schema.media.vision_reader;
    check (option string) "image_generator" None
      cfg.Runtime_schema.media.image_generator

(** The runtime singletons were migrated from plain [ref]s to [Atomic.t] so
    that reads from worker domains on OCaml 5 see published writes.  This test
    exercises the public getter surface after [init_default] to ensure the
    atomic reads return consistent, repeatable values. *)
let test_runtime_atomic_getters_are_consistent_after_init () =
  (* The file shipped to new workspaces has no default to publish. *)
  with_temp_runtime_toml (scoped_context_config ~http:true ()) (fun path ->
    with_config_runtimes ~label:"configured workspace" path @@ fun _ ->
    check bool "the configured runtime keeps its parsed source" true
      (Option.is_some (Runtime.source_config ()));
    let default1 = Runtime.get_default_runtime () in
    let default2 = Runtime.get_default_runtime () in
    check
      (option string)
      "get_default_runtime is stable"
      (Option.map (fun (rt : Runtime_instance.t) -> rt.id) default1)
      (Option.map (fun (rt : Runtime_instance.t) -> rt.id) default2);
    let ids1 = Runtime.get_runtime_ids () in
    let ids2 = Runtime.get_runtime_ids () in
    check (list string) "get_runtime_ids is stable" ids1 ids2;
    check bool "default runtime resolves through atomic cache"
      true
      (match Runtime.get_default_runtime () with
       | Some rt -> Option.is_some (Runtime.get_runtime_by_id rt.id)
       | None -> false))

(* [edit_config_text] exists so a caller does not have to load runtime.toml
   itself: loading outside the lock and then committing loses any write that
   landed in between, and the server and the TUI edit different tables of this
   one file. What that buys is only real if the edit is handed the file's
   current text, which is what the first check reads.

   The fixture is the repo's own runtime.toml rather than a hand-written
   minimal one, because the second thing this has to answer is whether the
   [\[tui\]] table the TUI writes there makes the config invalid. The schema
   models no such table; a hand-made fixture would not prove that the file the
   write actually lands on still loads. *)
let test_edit_config_text_reads_the_file_and_commits_the_edit () =
  let source =
    Fs_compat.load_file (Filename.concat (repo_root ()) "config/runtime.toml")
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "edit_config_text_" ".toml" in
  let oc = open_out path in
  output_string oc source;
  close_out oc;
  let handed = ref None in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       match
         Runtime_config_commit.edit_config_text ~runtime_config_path:path (fun content ->
           handed := Some content;
           content ^ "\n[tui]\ntheme = \"gruvbox-dark\"\n")
       with
       | Error detail ->
         failf "a [tui] table must not make runtime.toml invalid: %s" detail
       | Ok _receipt ->
         check bool "the edit was handed the file's own text" true
           (match !handed with
            | Some seen -> String.equal seen source
            | None -> false);
         check bool "the committed file carries the edit" true
           (String_util.contains_substring
              (Fs_compat.load_file path)
              "theme = \"gruvbox-dark\""))
;;

let test_structured_judge_runtime_key_is_rejected () =
  match
    Runtime_toml.parse_string
      "[runtime]\ndefault = \"local.chat\"\nstructured_judge = \"local.judge\"\n"
  with
  | Ok _ -> fail "[runtime].structured_judge must be rejected as an unknown key"
  | Error errors ->
    check bool "removed key is named in the parse error" true
      (List.exists
         (fun (error : Runtime_toml.parse_error) ->
            String.equal error.path "runtime.structured_judge"
            && String_util.contains_substring error.message "unknown [runtime] key")
         errors)

(* A commit rebuilds the registry from the bindings of the text it writes. The
   registry only has to be published before it, so that the commit replaces
   it. *)
let with_a_published_registry f =
  Masc_test_deps.with_process_env "OPENAI_API_KEY" (Some "synthetic-no-network") @@ fun () ->
  let targets : Exact_output_fixture.target_fixture list =
    [ { id = "slot-a"; base_url = "http://127.0.0.1:9" } ]
  in
  ignore
    (Exact_output_fixture.publish_registry
       ~lane_id:"librarian_exact"
       ~slot_ids:[ "slot-a" ]
       (Exact_output_fixture.resolver_snapshot
          ~source:"runtime raw-save exact replacement"
          targets)
      : Runtime_exact_output_registry.t);
  f ()
;;

let chat_step = {|{ service = "openai-responses", model = "gpt-5.6-luna" }|}

let libr_step = {|{ service = "openai-responses", model = "gpt-5.6-sol" }|}

(* [librarian] names what answers the Librarian. The HITL judge has no table, so
   it follows the default order. *)
let two_order_runtime_toml ?(extra = "") ~default librarian =
  Printf.sprintf
    {|[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
exact-body-timeout-s = 120.0

[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"

[runtime]
default = "%s"

[runtime.orders.chat]
steps = [%s]

[runtime.orders.libr]
steps = [%s]
%s
[runtime.exact_output_lanes.librarian_exact]
%s
max_output_tokens = 4096
|}
    default
    chat_step
    libr_step
    extra
    librarian
;;

let current_registry () =
  match Runtime_exact_output_registry.current () with
  | Ok registry -> registry
  | Error error ->
    failf
      "exact-output registry must be published: %s"
      (Runtime_exact_output_registry.publication_error_to_string error)
;;

let test_save_config_text_commits_exact_registry_with_runtime_state () =
  with_a_published_registry @@ fun () ->
  let chat = "openai-responses.gpt-5.6-luna" and libr = "openai-responses.gpt-5.6-sol" in
  let module Decisions = Masc.System_one_config in
  let content ~default steps =
    two_order_runtime_toml ~default
      ~extra:(Printf.sprintf "[system_one]\norder = %S\nexcluded_keepers = [%S]" default default)
      (Printf.sprintf "steps = [%s]" (String.concat ", " steps))
  in
  let check_decision policy ~order =
    check bool "the new exclusion is in force" true
      (Decisions.for_keeper policy Board_attention ~keeper_id:order = Error Decisions.Keeper_excluded);
    check bool "the Board route follows the committed order" true
      (Decisions.configured_route policy Board_attention = Some (Runtime_schema.Model_order order));
    match Decisions.for_keeper policy Board_attention ~keeper_id:"active" with
    | Ok { Masc.System_one_client.route = Order targets; _ } -> targets
    | Ok { Masc.System_one_client.route = Servers _; _ } -> fail "the named order reverted to direct servers"
    | Error reason -> failf "effective decision order unavailable: %s" (Decisions.unavailable_reason_to_string reason)
  in
  let check_slots label registry ~librarian ~judge =
    let slots lane_id =
      match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
      | Ok resolved -> List.map Runtime_exact_output_registry.lane_slot_id resolved.slots
      | Error error ->
        failf
          "%s: exact-output lane %S must exist: %s"
          label
          lane_id
          (Runtime_exact_output_registry.lane_resolution_error_to_string error)
    in
    check (list string) (label ^ " commits the steps of the Librarian") librarian
      (slots "librarian_exact");
    check (list string) (label ^ " commits its default order for the judge") judge
      (slots "hitl_auto_judge")
  in
  let baseline = content ~default:"chat" [ chat_step ] in
  with_temp_runtime_toml baseline (fun path ->
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path baseline with
     | Error detail -> failf "baseline exact save failed: %s" detail
     | Ok _receipt -> ());
    let stable_registry = current_registry () in
    let old_policy = Decisions.current () in
    let original = check_decision old_policy ~order:"chat" in
    check_slots "the baseline" stable_registry ~librarian:[ chat ] ~judge:[ chat ];
    let intervening = content ~default:"libr" [ libr_step ] in
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path intervening with
     | Error detail -> failf "intervening exact save failed: %s" detail
     | Ok _receipt -> ());
    check string "intervening save commits file" intervening (Fs_compat.load_file path);
    check string "intervening save commits runtime cache" libr
      (Runtime.get_default_runtime_id ());
    let after_intervening = current_registry () in
    check bool "an old batch cannot resolve against the new publication" true
      (Decisions.for_keeper old_policy Board_attention ~keeper_id:"libr" = Error Decisions.Policy_changed);
    let active_policy = Decisions.current () in
    let active = check_decision active_policy ~order:"libr" in
    check bool "a new decision model cannot take a pending question" false
      (Masc.System_one_order.same_targets original active);
    check bool "intervening save republishes the registry" true
      (not (after_intervening == stable_registry));
    check_slots "the intervening save" after_intervening ~librarian:[ libr ] ~judge:[ libr ];
    let replacement = content ~default:"chat" [ libr_step; chat_step ] in
    let original_revision =
      (Runtime_config_projection.config_observation ~path baseline).source_revision
    in
    let current_observation = Runtime_config_projection.config_observation ~path intervening in
    let stale_state = Runtime.exact_output_registry_stale () in
    (match Runtime_config_commit.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
             ~expected_source_revision:original_revision replacement with
     | Error (Runtime_config_projection.Config_source_conflict current) ->
       check string "conflict carries current path" path current.path;
       check string "conflict carries intervening source" intervening current.source_text;
       check string "conflict revision identifies intervening source"
         (Runtime_config_projection.config_source_revision_to_string current_observation.source_revision)
         (Runtime_config_projection.config_source_revision_to_string current.source_revision)
     | Error (Runtime_config_projection.Config_edit_failed detail) -> failf "expected source conflict: %s" detail
     | Ok _ -> fail "a stale editor must not overwrite the intervening commit");
    check string "source conflict preserves file" intervening (Fs_compat.load_file path);
    check string "source conflict preserves runtime cache" libr
      (Runtime.get_default_runtime_id ());
    check bool "source conflict leaves the active decisions in place" true
      (Decisions.is_current active_policy);
    check bool "source conflict preserves registry identity" true
      (current_registry () == after_intervening);
    check bool "source conflict preserves registry staleness" true
      (Runtime.exact_output_registry_stale () = stale_state);
    let failed_path = path ^ ".directory" in
    Unix.mkdir failed_path 0o755;
    Fun.protect
      ~finally:(fun () -> Unix.rmdir failed_path)
      (fun () ->
         (match Runtime_config_commit.save_config_text ~runtime_config_path:failed_path replacement with
          | Ok _receipt -> fail "directory target must reject atomic runtime save"
          | Error detail ->
            check bool "write failure is surfaced" true
              (String_util.contains_substring detail "save_file_atomic"));
         check string "write failure preserves runtime cache" libr
           (Runtime.get_default_runtime_id ());
         check bool "write failure leaves the active decisions in place" true
           (Decisions.is_current active_policy);
         check bool "write failure preserves the published registry" true
           (current_registry () == after_intervening));
    (match Runtime_config_commit.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
             ~expected_source_revision:current_observation.source_revision
             replacement with
     | Error (Runtime_config_projection.Config_edit_failed detail) -> failf "valid exact replacement failed: %s" detail
     | Error (Runtime_config_projection.Config_source_conflict _) -> fail "fresh revision must commit"
     | Ok _receipt -> ());
    check string "valid save commits file" replacement (Fs_compat.load_file path);
    check string "valid save commits runtime cache" chat
      (Runtime.get_default_runtime_id ());
    let replaced = current_registry () in
    check bool "valid save republishes the registry" true
      (not (replaced == after_intervening));
    let again = check_decision (Decisions.current ()) ~order:"chat" in
    check_slots "the valid save" replaced ~librarian:[ libr; chat ] ~judge:[ chat ];
    let save_for_decision text =
      match Runtime_config_commit.save_config_text ~runtime_config_path:path text with
      | Error detail -> failf "could not save the provider: %s" detail
      | Ok _ -> check_decision (Decisions.current ()) ~order:"chat"
    in
    let unrelated = content ~default:"chat" [ libr_step ] in
    let unchanged = save_for_decision unrelated in
    check bool "editing the Librarian leaves the same chat account and model" true
      (Masc.System_one_order.same_targets again unchanged);
    let moved = String_util.replace_substring
        ~needle:"https://api.openai.com" ~by:"https://replacement.invalid" unrelated in
    let redirected = save_for_decision moved in
    check bool "the same slot id at a different endpoint cannot take a pending question" false
      (Masc.System_one_order.same_targets unchanged redirected))

let test_unknown_capability_key_rejected_at_load () =
  let content =
    "[providers.capcheck]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.capcheck.capabilities]\n\
     supports-teleport = true\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"capcheck\", model = \"sample\" }]\n\
     \n\
     [runtime.services.capcheck.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> fail "an unknown capabilities key must be rejected at load"
  | Error errors ->
    check
      bool
      "the rejection names the offending key path"
      true
      (List.exists
         (fun (e : Runtime_toml.parse_error) ->
            String.equal
              e.path
              "providers.capcheck.capabilities.supports-teleport")
         errors)

let test_resolved_routing_snapshot_survives_lane_reload () =
  let original = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore original) (fun () ->
    let config models = Printf.sprintf {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "primary"
[runtime.orders.primary]
steps = [%s]
[runtime.assignments]
reviewer = "primary"
[runtime.services.local.models.a]
max-context = 1024
tools-support = false
[runtime.services.local.models.b]
max-context = 1024
tools-support = false
|} (String.concat ", "
      (List.map (Printf.sprintf {|{ service = "local", model = %S }|}) models)) in
    with_temp_runtime_toml (config ["a"; "b"]) (fun before_path ->
      (match Runtime.init_default ~config_path:before_path with
       | Ok () -> () | Error message -> fail message);
      let saved = Runtime_config_commit.For_testing.snapshot () in
      let before = Runtime.dashboard_runtime_resolved_snapshot () in
      let routing = Runtime.Routing.capture () in
      let assignment = Runtime.Routing.resolve_assignment routing "primary" in
      let lookup = Runtime.Routing.get_runtime_by_id routing in
      let initial_binding = Option.get (lookup "local.a") in
      let check_published snapshot =
        let rows = snapshot.Runtime.rs_runtimes in
        check (list string) "declaration order survives indexed lookup"
          (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) rows) (Runtime.get_runtime_ids ());
        List.iter (fun (runtime : Runtime_instance.t) ->
          check bool "lookup and ordered view share the published binding" true
            (match Runtime.get_runtime_by_id runtime.id with
             | Some selected -> selected == runtime
             | None -> false)) rows;
        check (option string) "assignment uses the same publication"
          (List.assoc_opt "reviewer" snapshot.rs_assignments)
          (Runtime.runtime_id_for_keeper "reviewer");
        check bool "an unknown binding is still missing" true
          (Option.is_none (Runtime.get_runtime_by_id "local.absent"))
      in
      check_published before;
      with_temp_runtime_toml (config ["b"; "a"]) (fun after_path ->
        (match Runtime.init_default ~config_path:after_path with
         | Ok () -> () | Error message -> fail message);
        let after = Runtime.dashboard_runtime_resolved_snapshot () in
        check_published after;
        let first =
          match assignment with
          | `Lane lane -> List.hd (Runtime_lane.ordered_candidates lane)
          | `Missing -> fail "initial route did not resolve"
        in
        check string "the budget starts from the captured lane" "local.a" first;
        check bool "concurrent reload cannot substitute a different binding" true
          (Option.get (lookup first) == initial_binding);
        check bool "the new publication really changed" true
          (Option.get (Runtime.get_runtime_by_id first) != initial_binding);
        Runtime_config_commit.For_testing.restore saved;
        check_published before;
        let candidates snapshot = match snapshot.Runtime.rs_resolve_assignment "primary" with
          | `Lane lane -> Runtime_lane.ordered_candidates lane
          | `Missing -> fail "declared primary lane did not resolve" in
        check (list string) "captured resolver retains the old lane order"
          ["local.a"; "local.b"] (candidates before);
        check (list string) "new resolver follows the reloaded lane order"
          ["local.b"; "local.a"] (candidates after);
        check (option string) "old default agrees with old lane head"
          (Some "local.a") (Option.map (fun (rt : Runtime_instance.t) -> rt.id) before.rs_default_runtime);
        check (option string) "new default agrees with new lane head"
          (Some "local.b") (Option.map (fun (rt : Runtime_instance.t) -> rt.id) after.rs_default_runtime))))

let test_runtime_save_refuses_invalid_stream_timeouts () =
  let source = scoped_context_config ~provider_context:"max-context = 400000" () in
  with_temp_runtime_toml source (fun path ->
    let revision = Runtime_config_projection.config_observation ~path source in
    let save = Runtime_config_commit.save_config_text_if_current ~runtime_config_path:path
        ~expected_source_path:path
        ~expected_source_revision:revision.source_revision
    in
    List.iter (fun timeout ->
      let candidate = source ^ "\n[turn]\n" ^ timeout ^ "\n" in
      check bool "preview refuses" true
        (Result.is_error (Runtime_config_commit.validate_config_text ~runtime_config_path:path candidate));
      (match save candidate with
       | Error (Runtime_config_projection.Config_edit_failed _) -> ()
       | Error (Runtime_config_projection.Config_source_conflict _) | Ok _ -> fail "invalid timeouts reached the writer");
      check string "source survives refusal" source (Fs_compat.load_file path))
      [ "first_event_timeout_sec = 1801\nprovider_call_deadline_sec = 1800";
        {|first_event_timeout_sec = "1801"|};
        "provider_call_deadline_sec = 0" ])
;;

let test_browser_config_publication_follows_visible_file () =
  with_config_save_model_catalog @@ fun () ->
  let saved_state = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved_state) @@ fun () ->
  let content enabled = Printf.sprintf {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
[browser.live.ego]
command = "/fixture/ego-browser"
space = { name = "fixture", profile = "fixture-profile" }
[machines.msx]
enabled = %b
[machines.dos]
enabled = %b
|} enabled enabled in
  let on = content true and off = content false in
  let expected text = match Runtime_toml.parse_string text with
    | Ok config -> config
    | Error errors -> failf "browser fixture: %s" (render_parse_errors errors) in
  let check_published label text =
    check bool label true (match Runtime.browser_configuration (), Runtime.machine_configuration () with
      | Some browser, Some machines ->
        let expected = expected text in
        Browser_configuration.equal expected.Runtime_schema.browser browser
        && Machine_configuration.equal expected.machines machines
      | None, _ | _, None -> false) in
  with_temp_runtime_toml on (fun path ->
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> failf "browser boot: %s" detail);
    check_published "boot publishes browser settings from the same parsed file" on;
    let on_state = Runtime_config_commit.For_testing.snapshot () in
    let revision = (Runtime_config_projection.config_observation ~path on).source_revision in
    (match Runtime_config_commit.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
        ~expected_source_revision:revision off with
     | Ok _ -> () | Error _ -> fail "fresh Browser save refused");
    check_published "visible save publishes off with retained paths" off;
    check string "same off bytes on disk" off (Fs_compat.load_file path);
    (match Runtime_config_commit.save_config_text_if_current ~runtime_config_path:path ~expected_source_path:path
        ~expected_source_revision:revision on with
     | Error (Runtime_config_projection.Config_source_conflict _) -> ()
     | Ok _ | Error (Runtime_config_projection.Config_edit_failed _) -> fail "stale Browser save must conflict");
    check_published "conflict preserves published activity" off;
    let malformed = off ^ "\n[browser]\nunknown = '/fixture/other'\n" in
    check bool "an unsupported browser setting is rejected before saving" true
      (Result.is_error (Runtime_config_commit.save_config_text ~runtime_config_path:path malformed));
    check string "invalid browser configuration leaves file intact" off (Fs_compat.load_file path);
    check_published "invalid save leaves published activity intact" off;
    let directory = path ^ ".directory" in
    Unix.mkdir directory 0o700;
    Fun.protect ~finally:(fun () -> Unix.rmdir directory) (fun () ->
      check bool "write failure is reported" true
        (Result.is_error (Runtime_config_commit.save_config_text ~runtime_config_path:directory on)));
    check_published "pre-rename failure leaves activity intact" off;
    (match Runtime_config_commit.For_testing.save_config_text_with_sync_parent ~runtime_config_path:path
        ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "browser fixture"))) on with
     | Ok { durability = Runtime_config_projection.Durability_unconfirmed _; _ } -> ()
     | Ok _ -> fail "injected directory sync failure must be unconfirmed"
     | Error detail -> failf "visible rename must publish despite sync failure: %s" detail);
    check_published "after-rename uncertainty follows visible new activity" on;
    check string "uncertain durability still has the new visible file" on (Fs_compat.load_file path);
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path off with
     | Ok _ -> () | Error detail -> failf "second Browser save: %s" detail);
    Runtime_config_commit.For_testing.restore on_state;
    check_published "snapshot restore includes Browser state" on;
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> failf "Browser reload: %s" detail);
    check_published "restart loads saved off instead of restored old state" off)
;;

let suites =
  [ ( "files and saves"
    , [ test_case "runtime preview and save reject invalid stream timeouts" `Quick
            test_runtime_save_refuses_invalid_stream_timeouts
      ; test_case "Browser settings and machine activity follow the visible config across save failure and reload" `Quick
            test_browser_config_publication_follows_visible_file
      ; test_case "runtime.json is not a repo config source" `Quick
            test_runtime_json_not_in_repo_config
      ; test_case "a runtime.toml with the Slack poll keys loads" `Quick
            test_a_runtime_toml_with_the_slack_poll_keys_loads
      ; test_case
            "removed [runtime].structured_judge key is unknown"
            `Quick test_structured_judge_runtime_key_is_rejected
      ; test_case
            "raw saves commit exact state and refuse stale editor revisions"
            `Quick test_save_config_text_commits_exact_registry_with_runtime_state
      ; test_case
            "web_search TOML keys resolve through the declarative catalog"
            `Quick test_toml_catalog_resolves_web_search_keys
      ; test_case "web_search is a reserved runtime TOML namespace" `Quick
            test_runtime_toml_reserves_web_search_namespace
      ; test_case "runtime table rejects unknown keys" `Quick
            test_runtime_toml_rejects_unknown_runtime_key
      ; test_case "runtime table parses optional [runtime.media]" `Quick
            test_runtime_toml_parses_optional_media_table
      ; test_case "atomic runtime getters are consistent after init" `Quick
            test_runtime_atomic_getters_are_consistent_after_init
      ; test_case
            "unknown capabilities key is rejected at load"
            `Quick test_unknown_capability_key_rejected_at_load
      ; test_case "resolved routing snapshot survives lane reload" `Quick
            test_resolved_routing_snapshot_survives_lane_reload
      ; test_case
            "edit_config_text edits the file's own text and commits it"
            `Quick test_edit_config_text_reads_the_file_and_commits_the_edit
      ] )
  ]
