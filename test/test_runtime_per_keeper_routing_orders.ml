open Alcotest
open Test_runtime_per_keeper_routing_fixture

let execution_for_binding config binding =
  Runtime_adapter.materialize_execution
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.execution_materialization) -> selected.execution)
;;

(* These tests assert on the operator-facing wording, so the typed failure is
   rendered once here instead of at every call below. *)
let load_list_text ~config_path =
  Runtime_config_load.load_list ~config_path
  |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path)
;;

let official_client_tables =
  {|[providers.codex]
protocol = "codex-app-server"
command = "codex"
max-concurrent = 2

[runtime.orders.codex]
steps = [{ service = "codex", model = "codex" }]

[runtime.orders.mini]
steps = [{ service = "codex", model = "mini" }]

[runtime.services.codex.models.codex]
max-context = 400000

[runtime.services.codex.models.mini]
max-context = 400000
|}
;;

(* The default names an order, and the runtime it enters on is another fact. *)
let test_the_default_names_an_order () =
  let content =
    "[runtime]\ndefault = \"coding\"\n" ^ coding_order ^ account_tables ^ model_tables
  in
  with_runtime_text content (fun _path ->
    let route, _, _ = Runtime.get_default_route_and_runtimes () in
    Alcotest.(check (option string)) "the route is the order" (Some "coding") route;
    Alcotest.(check string) "the runtime it enters on is the order's head" "openai.gpt"
      (Runtime.get_default_runtime_id ()))
;;

(* An official client whose account declares [seats], or no [max-concurrent]. *)
let claude_code_tables ?seats () =
  Printf.sprintf
    {|[providers.claude_cli]
protocol = "claude-code"
command = "claude"
%s
[runtime.orders.sonnet]
steps = [{ service = "claude-code", model = "sonnet" }]

[runtime.services.claude-code.models.sonnet]
max-context = 400000|}
    (match seats with
     | Some seats -> Printf.sprintf "max-concurrent = %d\n" seats
     | None -> "")
;;

(* Two official-client bindings beside the HTTP ones the base file declares. *)
let test_multiple_official_client_accounts_are_distinct_runtimes () =
  let source = {|[providers.claude_one]
protocol = "claude-code"
command = "claude"
account-home = "/tmp/claude-one"

[providers.claude_two]
protocol = "claude-code"
command = "claude"
account-home = "/tmp/claude-two"

[providers.codex_one]
protocol = "codex-app-server"
command = "codex"
account-home = "/tmp/codex-one"

[providers.codex_two]
protocol = "codex-app-server"
command = "codex"
account-home = "/tmp/codex-two"

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "shared-model" },
  { service = "codex", model = "shared-model" },
]

[runtime.services.claude-code]
accounts = ["claude_one", "claude_two"]
[runtime.services.claude-code.models.shared-model]
max-context = 100000

[runtime.services.codex]
accounts = ["codex_one", "codex_two"]
[runtime.services.codex.models.shared-model]
max-context = 100000
|} in
  let config = match Runtime_toml.parse_string source with
    | Ok config -> config
    | Error errors -> Alcotest.failf "multi-account TOML refused: %s"
        (String.concat "; " (List.map (fun e -> e.Runtime_toml.message) errors)) in
  let homes = List.map (fun binding ->
    match execution_for_binding config binding with
    | Ok (Runtime_execution.Claude_code execution) -> Some (Runtime_account_access.home execution.account_home)
    | Ok (Runtime_execution.Codex_app_server execution) -> Some (Runtime_account_access.home execution.account_home)
    | Ok _ -> Alcotest.fail "expected an official client"
    | Error detail -> Alcotest.fail detail) config.Runtime_schema.bindings in
  Alcotest.(check (list (option string))) "each binding keeps its login home"
    [Some "/tmp/claude-one"; Some "/tmp/claude-two";
     Some "/tmp/codex-one"; Some "/tmp/codex-two"]
    (List.sort compare homes);
  let admission_waits () = List.map (fun binding ->
    match execution_for_binding config binding with
    | Ok (Runtime_execution.Claude_code execution) -> execution.timeout_s
    | Ok (Runtime_execution.Codex_app_server execution) -> execution.timeout_s
    | Ok _ -> Alcotest.fail "expected an official client"
    | Error detail -> Alcotest.fail detail) config.Runtime_schema.bindings in
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
    Config_boot_overrides.set
      Env_config_runtime.Official_clients.admission_timeout_env "12.5";
    Alcotest.(check (list (float 0.))) "a turn of each account waits as the settings say"
      [12.5; 12.5; 12.5; 12.5] (admission_waits ()));
  (match Runtime_toml.parse_string
      {|[providers.bad]
protocol = "codex-app-server"
command = "codex"
account-home = "relative/codex-two"
[runtime.orders.main]
steps = [{ service = "codex", model = "shared-model" }]
[runtime.services.codex.models.shared-model]
max-context = 100000
|} with
     | Error errors ->
       Alcotest.(check bool) "the account path is refused" true
         (List.exists (fun e -> e.Runtime_toml.path = "providers.bad.account-home") errors)
     | Ok _ -> Alcotest.fail "relative account home was accepted");
  Masc_test_deps.with_process_env "CLAUDE_CONFIG_DIR" (Some "relative-claude-account") (fun () ->
    let source = {|[providers.claude]
protocol = "claude-code"
command = "claude"
[runtime.orders.main]
steps = [{ service = "claude-code", model = "shared-model" }]
[runtime.services.claude-code.models.shared-model]
max-context = 100000
|} in
    match Runtime_toml.parse_string source with
    | Error errors -> Alcotest.failf "inherited CLI home config refused: %s"
        (String.concat "; " (List.map (fun e -> e.Runtime_toml.message) errors))
    | Ok config ->
      let binding = List.hd config.Runtime_schema.bindings in
      (match Runtime_instance.of_binding config binding with
       | Error reason -> Alcotest.failf "relative inherited home dropped runtime: %s"
           (Runtime_config_error.string_of_drop_reason reason)
       | Ok runtime ->
         let expected = Filename.concat (Sys.getcwd ()) "relative-claude-account" in
         Alcotest.(check string) "runtime quota uses the selected child home"
           ("official:claude-code:home:" ^ expected)
           (Runtime_quota_window.scope_to_string (Runtime_instance.quota_scope_of_runtime runtime))));
  Masc_test_deps.with_process_env "HOME" (Some "") (fun () ->
    Masc_test_deps.with_process_env "CODEX_HOME" (Some "") (fun () ->
      match Runtime_toml.parse_string
        {|[providers.codex]
protocol = "codex-app-server"
command = "codex"
[providers.http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime.orders.main]
steps = [{ service = "codex", model = "shared-model" }, { service = "http", model = "shared-model" }]
[runtime.services.codex.models.shared-model]
max-context = 100000
[runtime.services.http.models.shared-model]
max-context = 100000
tools-support = true
|} with
      | Error errors ->
        Alcotest.failf "an unselected provider should still parse: %s"
          (String.concat "; " (List.map (fun e -> e.Runtime_toml.message) errors))
      | Ok config ->
        let binding id =
          match List.find_opt
                  (fun b -> String.equal b.Runtime_schema.provider_id id)
                  config.Runtime_schema.bindings with
          | Some b -> b
          | None -> Alcotest.fail ("missing binding " ^ id)
        in
        (match Runtime_instance.of_binding config (binding "codex") with
            | Error (Runtime_config_error.Execution_unbuildable _) -> ()
            | Error _ | Ok _ ->
              Alcotest.fail "selected official client without HOME gained a shared scope");
        (match Runtime_instance.of_binding config (binding "http") with
         | Ok _ -> ()
         | Error reason ->
           Alcotest.failf "unrelated HTTP binding was rejected: %s"
             (Runtime_config_error.string_of_drop_reason reason))))
;;

(* ---- materialize-failure diagnostics ----

   Regression guard for messages-http boot diagnostics (2026-07-03): an
   unregistered [messages-http] provider binding cannot be materialized into a
   provider_config, so it is dropped from the runtime list. An assignment
   targeting it used to report the misleading "[runtime.assignments].nu =
   ... not found among N runtimes" — pointing the operator at a typo that does
   not exist — when the real cause is that the binding was defined but failed to
   materialize. Behavior is unchanged (the binding is still excluded,
   fail-closed); only the diagnostic must name the materialize failure.
   Registered providers such as Kimi keep using
   the provider registry SSOT to materialize their messages-compatible kind. *)

(* [nu] is assigned the order [coding], which calls [local.kimi-for-coding]: its
   provider uses protocol messages-http but has no provider-registry entry. The
   default calls [openai.gpt], which materializes. *)
let runtime_config_messages_http_assignment =
  {|
[runtime]
default = "gpt"

[runtime.assignments]
nu = "coding"

[runtime.orders.gpt]
steps = [{ service = "openai", model = "gpt" }]

[runtime.orders.coding]
steps = [{ service = "local", model = "kimi-for-coding" }]

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
max-concurrent = 1

[providers.local]
display-name = "Local Messages API"
protocol = "messages-http"
endpoint = "https://api.moonshot.example/anthropic"
max-concurrent = 1

[runtime.services.openai.models.gpt]
max-context = 64000
tools-support = true
streaming = true

[runtime.services.local.models.kimi-for-coding]
max-context = 128000
tools-support = true
streaming = true
|}
;;

let load_list_error content =
  with_temp_dir "runtime-materialize-diag" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path content;
  match load_list_text ~config_path:path with
  | Ok _ ->
    Alcotest.fail "expected load_list to reject the assignment; got Ok"
  | Error msg -> msg
;;

let test_assignment_materialize_failure_surfaces_reason () =
  let msg = load_list_error runtime_config_messages_http_assignment in
  Alcotest.(check bool)
    "error names the step of the order"
    true
    (string_contains msg "runtime.orders.coding.steps.1: ");
  Alcotest.(check bool)
    "error names the account that cannot be called"
    true
    (string_contains msg "account \"local\"");
  Alcotest.(check bool)
    "error names the unmapped protocol (messages-http)"
    true
    (string_contains msg "messages-http");
  Alcotest.(check bool)
    "error explains that neither authority answered"
    true
    (string_contains msg "nor a declared kind exists");
  Alcotest.(check bool)
    "error names the key the operator can set"
    true
    (string_contains msg "kind = \"anthropic\"");
  Alcotest.(check bool)
    "error does NOT fall back to the misleading bare not-found wording"
    false
    (string_contains msg "not found among")
;;

(* An endpoint AGENT_CORE has no provider row for is exactly what the install
   wizard builds — its provider id is a hash of the operator's answers. Nothing
   can name the dialect for it, and messages-http has no safe default, so the
   deployment says it. These three cases fix where that value is read: once
   where it is the only answer, and twice where declaring it would be a second
   authority the loader must refuse rather than quietly ignore. *)
let with_declared_kind ~provider ~kind content =
  let needle = Printf.sprintf "[providers.%s]\n" provider in
  let width = String.length needle in
  let rec insert_after index =
    if index + width > String.length content
    then Alcotest.fail ("fixture has no " ^ needle)
    else if String.equal (String.sub content index width) needle
    then
      String.sub content 0 (index + width)
      ^ Printf.sprintf "kind = %S\n" kind
      ^ String.sub content (index + width) (String.length content - index - width)
    else insert_after (index + 1)
  in
  insert_after 0
;;

let test_messages_http_materializes_on_a_declared_kind () =
  let content =
    with_declared_kind
      ~provider:"local"
      ~kind:"anthropic"
      runtime_config_messages_http_assignment
  in
  with_temp_dir "runtime-declared-kind" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path content;
  match load_list_text ~config_path:path with
  | Ok _ -> ()
  | Error msg -> Alcotest.fail ("declared kind should materialize the binding: " ^ msg)
;;

let test_declared_kind_is_refused_when_the_catalog_owns_the_fact () =
  (* [openrouter] is a shipped catalog provider, so the catalog already states
     its dialect; a deployment restating it would be a second authority. *)
  let msg =
    load_list_error
      {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "openrouter", model = "model" }]

[providers.openrouter]
display-name = "OpenRouter"
protocol = "openai-compatible-http"
kind = "glm"
endpoint = "https://openrouter.ai/api/v1"
max-concurrent = 1

[runtime.services.openrouter.models.model]
max-context = 8000
tools-support = true
streaming = true
|}
  in
  Alcotest.(check bool)
    "refusal names the provider that restated the dialect"
    true
    (string_contains msg "provider \"openrouter\" declares kind");
  Alcotest.(check bool)
    "refusal says the catalog owns that fact"
    true
    (string_contains msg "owns that fact")
;;

let test_declared_kind_is_refused_where_the_protocol_fixes_it () =
  let msg =
    load_list_error
      {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "local", model = "model" }]

[providers.local]
display-name = "Local Ollama"
protocol = "ollama-http"
kind = "ollama"
endpoint = "https://ollama.example"
max-concurrent = 1

[runtime.services.local.models.model]
max-context = 8000
tools-support = true
streaming = true
|}
  in
  Alcotest.(check bool)
    "refusal explains that the protocol already fixes the dialect"
    true
    (string_contains msg "already fixes the dialect")
;;

(* ---- an order is reached by its name ----

   [[runtime.assignments]] admits the name of an order or a runtime id, and an
   order of that name is taken first. When an assignment was validated as a
   runtime id only, a ladder was reachable only by carrying the id of its own
   head binding: ladders could not be named, two of them could not start at the
   same runtime, and deleting one left the assignment silently walking
   [head; [runtime].default] with nothing reported. *)

(* The name of the order carries no runtime id. Nothing but the assignment
   reaches it. *)
let runtime_config_order_named_freely =
  {|
[runtime]
default = "main"

[runtime.assignments]
nu = "coding"
|}
  ^ coding_order
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

(* Two ladders start at the same runtime under names of their own and keep
   their own tails. *)
let runtime_config_two_orders_one_head =
  {|
[runtime]
default = "main"

[runtime.assignments]
nu = "fast"
mu = "careful"

[runtime.orders.fast]
steps = [{ service = "openai", model = "gpt" }, { service = "openai", model = "small" }]

[runtime.orders.careful]
steps = [{ service = "openai", model = "gpt" }, { service = "runpod_mtp", model = "qwen" }]
|}
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

(* An order may carry its head's runtime id: the order is looked up before the
   runtime. *)
let runtime_config_order_named_after_its_head =
  {|
[runtime]
default = "main"

[runtime.assignments]
nu = "openai.gpt"

[runtime.orders."openai.gpt"]
steps = [{ service = "openai", model = "gpt" }, { service = "openai", model = "small" }]
|}
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

let load_lane_config content =
  with_temp_dir "runtime-lane-name" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path content;
  match Runtime_config_load.load_list ~config_path:path with
  | Ok loaded -> Ok loaded
  | Error failure -> Error (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
;;

let lane_named lanes name =
  List.find_opt (fun lane -> String.equal (Runtime_lane.id lane) name) lanes
;;

let candidates_of lanes name =
  match lane_named lanes name with
  | None -> Alcotest.failf "no lane named %S survived the load" name
  | Some lane -> Runtime_lane.ordered_candidates lane
;;

(* An HTTP account the catalog describes; a job calls no other. *)
let catalogued_account_tables =
  {|[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
exact-body-timeout-s = 120.0
credentials = { type = "inline", value = "synthetic-no-network" }|}
;;

let catalogued_step = {|{ service = "openai-responses", model = "gpt-5.6-luna" }|}

let librarian_steps steps =
  Printf.sprintf
    "[runtime.exact_output_lanes.librarian_exact]\nsteps = [%s]"
    (String.concat ", " steps)
;;

(* The steps of a job name an official client and an HTTP model alike. The
   account of each says which it is, and the CLI set the registry is handed is
   the official clients alone. *)
let test_the_kind_of_a_step_comes_from_its_account () =
  let config =
    String.concat
      "\n\n"
      [ String.trim runtime_config
      ; String.trim official_client_tables
      ; catalogued_account_tables
      ; librarian_steps [ {|{ service = "codex", model = "codex" }|}; catalogued_step ]
      ]
  in
  match load_lane_config config with
  | Error msg -> Alcotest.failf "a lane of both kinds must load: %s" msg
  | Ok (runtimes, _, _, _, _) ->
    Alcotest.(check (list string))
      "the official clients are the CLI set; the Agent Core runtimes are not"
      [ "codex.codex"; "codex.mini" ]
      (List.sort String.compare (Runtime_exact_output_publication.exact_output_cli_runtime_ids runtimes))
;;

(* A step whose account says [enabled = false] loads and is left to the registry
   to drop, so turning one account off does not refuse the whole file. *)
let test_a_step_of_a_turned_off_account_loads () =
  let config =
    String.concat
      "\n\n"
      [ String.trim runtime_config
      ; catalogued_account_tables
      ; {|[providers.dormant]
enabled = false
protocol = "openai-compatible-http"
endpoint = "https://dormant.example/v1"
exact-body-timeout-s = 120.0
max-concurrent = 1

[runtime.services.dormant.models.qwen]
max-context = 128000
tools-support = true|}
      ; librarian_steps
          [ catalogued_step
          ; {|{ service = "dormant", model = "qwen", accounts = ["dormant"] }|}
          ]
      ]
  in
  match load_lane_config config with
  | Error msg -> Alcotest.failf "a turned-off account must not refuse the file: %s" msg
  | Ok _ -> ()
;;

(* RFC exact-request-waits-only-for-a-seat section 3.2: a step at an official
   client is a client process on this machine and no provider stops an overflow,
   so its account declares the seats the lane may take. A builtin and an add-on
   lane are held to it alike, and the refusal names the lane table and the
   runtime to fix. *)
let test_a_client_step_whose_account_declares_no_seats_is_refused () =
  List.iter
    (fun table ->
       let config =
         String.concat
           "\n\n"
           [ String.trim runtime_config
           ; claude_code_tables ()
           ; Printf.sprintf
               "[%s]\nsteps = [{ service = \"claude-code\", model = \"sonnet\" }]"
               table
           ]
       in
       with_temp_dir "runtime-cli-slot-seats" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path config;
       match Runtime_config_load.load_list ~config_path:path with
       | Error
           (Runtime_config_error.Exact_lane_cli_slot_seats_undeclared undeclared as failure) ->
         Alcotest.(check string) "the refusal names the lane" table
           (Runtime_schema.exact_lane_table_name undeclared.owner);
         Alcotest.(check string) "the offending entry" "claude_cli.sonnet" undeclared.slot_id;
         let text = Runtime_config_error.to_diagnostic_text ~config_path:path failure in
         Alcotest.(check bool) "the refusal names the table" true
           (string_contains text (Printf.sprintf "[%s]" table));
         Alcotest.(check bool) "the refusal names the key to add" true
           (string_contains text "max-concurrent = <seats>")
       | Error failure ->
         Alcotest.failf "%s refused for another reason: %s" table
           (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
       | Ok _ -> Alcotest.failf "%s loaded a client with no declared seats" table)
    [ "runtime.exact_output_lanes.librarian_exact"
    ; "runtime.addon_exact_lanes.operator-quiz.author"
    ]
;;

let test_a_client_step_whose_account_declares_seats_loads () =
  let config =
    String.concat
      "\n\n"
      [ String.trim runtime_config
      ; claude_code_tables ~seats:2 ()
      ; librarian_steps [ {|{ service = "claude-code", model = "sonnet" }|} ]
      ]
  in
  match load_lane_config config with
  | Error msg -> Alcotest.failf "a client with declared seats must load: %s" msg
  | Ok _ -> ()
;;

let acp_client_tables =
  {|[providers.muse_acp]
protocol = "acp"
driver = "muse_code"
command = "/usr/bin/true"
args = ["acp"]
max-concurrent = 2

[runtime.orders.ember]
steps = [{ service = "muse_code", model = "ember" }]

[runtime.services.muse_code.models.ember]
max-context = 400000|}
;;

(* An ACP client has no output-schema channel. The CLI runner puts the schema
   in the prompt and parses the reply strictly, so the client answers a step of
   an exact lane like any official client whose account declares seats. *)
let test_an_acp_client_with_declared_seats_answers_an_exact_lane () =
  let config =
    String.concat
      "\n\n"
      [ String.trim runtime_config
      ; acp_client_tables
      ; librarian_steps [ {|{ service = "muse_code", model = "ember" }|} ]
      ]
  in
  match load_lane_config config with
  | Error msg -> Alcotest.failf "an ACP client with declared seats must load: %s" msg
  | Ok (runtimes, _, _, _, _) ->
    Alcotest.(check bool) "the ACP client is in the CLI set" true
      (List.mem "muse_acp.ember" (Runtime_exact_output_publication.exact_output_cli_runtime_ids runtimes))
;;

(* The size fact of each runtime holds for the output reserve its requests
   carry, so an enabled [librarian_memory] table must declare one. *)
let test_a_librarian_memory_table_must_declare_its_reserve () =
  let config =
    String.trim runtime_config
    ^ "\n\n[runtime.exact_output_lanes.librarian_memory]\n\
       steps = [{ service = \"runpod_mtp\", model = \"qwen\" }]\n"
  in
  match load_lane_config config with
  | Ok _ -> Alcotest.fail "librarian_memory without max_output_tokens loaded"
  | Error msg ->
    let names text = Alcotest.(check bool) (Printf.sprintf "%S names %S" msg text) true (string_contains msg text) in
    names "runtime.exact_output_lanes.librarian_memory.max_output_tokens";
    names "librarian_memory must declare max_output_tokens"
;;

let test_an_assignment_names_an_order_of_its_own_name () =
  match load_lane_config runtime_config_order_named_freely with
  | Error msg -> Alcotest.failf "a freely named order must load: %s" msg
  | Ok (_runtimes, _default, assignments, _media, lanes) ->
    Alcotest.(check (option string))
      "the assignment keeps the order name it was written with"
      (Some "coding")
      (List.assoc_opt "nu" assignments);
    Alcotest.(check (list string))
      "the order walks exactly its own candidates"
      [ "openai.gpt"; "openai.small" ]
      (candidates_of lanes "coding")

    (* The dispatch-reachability projection this test also consulted was the
       local request-cap validation's; #36828 removed both when body size
       became the server's judgement. The candidate walk above is the
       surviving surface: the assignment resolves to the order, and the order's
       candidates are the dispatch walk. *)
;;

let test_two_orders_may_start_at_the_same_runtime () =
  match load_lane_config runtime_config_two_orders_one_head with
  | Error msg -> Alcotest.failf "two orders sharing a head must load: %s" msg
  | Ok (_runtimes, _default, _assignments, _media, lanes) ->
    Alcotest.(check (list string))
      "[fast] keeps its own tail"
      [ "openai.gpt"; "openai.small" ]
      (candidates_of lanes "fast");
    Alcotest.(check (list string))
      "[careful] keeps a different tail from the same head"
      [ "openai.gpt"; "runpod_mtp.qwen" ]
      (candidates_of lanes "careful")
;;

let test_an_order_named_after_its_head_wins () =
  match load_lane_config runtime_config_order_named_after_its_head with
  | Error msg -> Alcotest.failf "an order named like its head must load: %s" msg
  | Ok (_runtimes, _default, _assignments, _media, lanes) ->
    Alcotest.(check (list string))
      "the order is taken over the same-named runtime"
      [ "openai.gpt"; "openai.small" ]
      (candidates_of lanes "openai.gpt")
;;

(* Whatever names an order names one of the file. The id of a runtime and the
   name of a job are no order's. *)
let test_a_name_no_order_has_is_refused () =
  let file ?(default = "main") ?(spare = "reserve") ?(assigned = "gpt") () =
    Printf.sprintf
      "[runtime]\ndefault = %S\nspare = %S\n\n[runtime.assignments]\nnu = %S\n"
      default
      spare
      assigned
    ^ order_tables
    ^ "\n[runtime.orders.reserve]\nsteps = [{ service = \"openai\", model = \"small\" }]\n"
    ^ account_tables
    ^ model_tables
  in
  (match load_lane_config (file ()) with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "the names of its orders are taken: %s" msg);
  List.iter
    (fun name ->
       List.iter
         (fun (sites, text) ->
            with_temp_dir "runtime-order-names" @@ fun dir ->
            let path = Filename.concat dir "runtime.toml" in
            write_file path text;
            match Runtime_config_load.load_list ~config_path:path with
            | Error (Runtime_config_error.Order_not_declared refused) ->
              Alcotest.(check (list (pair string string))) "every place, with the name"
                (List.map (fun site -> site, name) sites)
                refused.named;
              Alcotest.(check bool) "with the orders there are" true
                (List.mem "reserve" refused.orders)
            | Error failure ->
              Alcotest.failf "%s = %S failed elsewhere: %s" (String.concat ", " sites) name
                (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
            | Ok _ -> Alcotest.failf "%s = %S loaded" (String.concat ", " sites) name)
         [ [ "[runtime].default" ], file ~default:name ()
         ; [ "[runtime].spare" ], file ~spare:name ()
         ; [ "[runtime.assignments].nu" ], file ~assigned:name ()
         ; ( [ "[runtime].default"; "[runtime].spare"; "[runtime.assignments].nu" ]
           , file ~default:name ~spare:name ~assigned:name () )
         ])
    [ "nowhere"; "openai.gpt"; "verifier_exact" ]
;;

let suites =
  [ ( "lanes and accounts"
    , [ Alcotest.test_case
            "the default names an order"
            `Quick
            test_the_default_names_an_order
      ; Alcotest.test_case
            "multiple official client accounts stay distinct"
            `Quick
            test_multiple_official_client_accounts_are_distinct_runtimes
      ; Alcotest.test_case
            "the kind of a step comes from its account" `Quick
            test_the_kind_of_a_step_comes_from_its_account
      ; Alcotest.test_case "a step of a turned-off account loads" `Quick
            test_a_step_of_a_turned_off_account_loads
      ; Alcotest.test_case
            "a client step whose account declares no seats is refused" `Quick
            test_a_client_step_whose_account_declares_no_seats_is_refused
      ; Alcotest.test_case
            "a client step whose account declares seats loads" `Quick
            test_a_client_step_whose_account_declares_seats_loads
      ; Alcotest.test_case
            "an ACP client with declared seats answers an exact lane" `Quick
            test_an_acp_client_with_declared_seats_answers_an_exact_lane
      ; Alcotest.test_case
            "a librarian_memory table must declare its reserve"
            `Quick
            test_a_librarian_memory_table_must_declare_its_reserve
      ] )
  ; ( "materialize-failure diagnostics"
    , [ Alcotest.test_case
            "assignment to an unmaterializable binding surfaces the reason"
            `Quick
            test_assignment_materialize_failure_surfaces_reason
      ; Alcotest.test_case
            "messages-http materializes once the deployment declares the dialect"
            `Quick
            test_messages_http_materializes_on_a_declared_kind
      ; Alcotest.test_case
            "a dialect the catalog already owns is refused, not ignored"
            `Quick
            test_declared_kind_is_refused_when_the_catalog_owns_the_fact
      ; Alcotest.test_case
            "a dialect the protocol already fixes is refused, not ignored"
            `Quick
            test_declared_kind_is_refused_where_the_protocol_fixes_it
      ] )
  ; ( "order names"
    , [ Alcotest.test_case
            "an assignment names an order of its own name"
            `Quick
            test_an_assignment_names_an_order_of_its_own_name
      ; Alcotest.test_case
            "a name no order has is refused"
            `Quick
            test_a_name_no_order_has_is_refused
      ; Alcotest.test_case
            "two orders may start at the same runtime"
            `Quick
            test_two_orders_may_start_at_the_same_runtime
      ; Alcotest.test_case
            "an order named after its head wins over that runtime"
            `Quick
            test_an_order_named_after_its_head_wins
      ] )
  ]
