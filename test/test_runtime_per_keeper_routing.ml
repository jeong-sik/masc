(* Per-keeper LLM runtime routing via runtime.toml [[runtime.assignments]].

   runtime.toml is the sole SSOT for keeper→runtime
   assignment, keyed by keeper name.  [Keeper_meta_contract.runtime_id_of_meta]
   resolves a keeper's assignment via [Runtime.runtime_id_for_keeper] so it
   reaches the turn driver; an unassigned keeper falls through to
   [[runtime].default]; and the driver's [Runtime.get_runtime_by_id] returns
   [None] for an id that does not materialize, so dispatch fails fast (no silent
   substitution).

   This is the SAME runtime source as
   [Keeper_runtime.effective_declarative_runtime_id] (declare/status), which
   delegates to [runtime_id_of_meta], so there is one surface — the dispatcher
   and the reconcile change-detector cannot disagree by construction. *)

open Alcotest
open Masc

let execution_for_binding config binding =
  Runtime_adapter.materialize_execution
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.execution_materialization) -> selected.execution)
;;


let set_runtime_lane_candidates ?runtime_config_path ?expected_source_revision
    ~lane_id ~runtime_ids () =
  Runtime.set_runtime_lane_candidates ?runtime_config_path ?expected_source_revision
    ~lane_id ~runtime_ids ()
  |> Result.map_error Runtime.lane_set_error_to_string
;;

(* These tests assert on the operator-facing wording, so the typed failure is
   rendered once here instead of at every call below. *)
let load_list_text ~config_path =
  Runtime.load_list ~config_path
  |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path)
;;

module J = Yojson.Safe.Util
module KMC = Keeper_meta_contract

(* ---- temp config-dir + keeper TOML fixtures
   (helper shape mirrors test_keeper_runtime_denylist.ml) ---- *)

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then begin
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path
    end
    else Sys.remove path
;;

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)
;;

let write_file path content =
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)
;;

let read_file path = In_channel.with_open_text path In_channel.input_all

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

let with_model_catalog_content content f =
  let path = Filename.temp_file "runtime-thinking-agent_core-models" ".toml" in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous;
      try Sys.remove path with
      | _ -> ())
    (fun () ->
      write_file path content;
      match Llm_provider.Model_catalog.load_file path with
      | Error msg -> Alcotest.failf "test AGENT_CORE model catalog should load: %s" msg
      | Ok catalog ->
        (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
        f ())
;;

let string_contains haystack needle =
  let haystack_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then true
  else
    let rec loop index =
      index + needle_len <= haystack_len
      &&
      (String.equal (String.sub haystack index needle_len) needle
       || loop (index + 1))
    in
    loop 0
;;

(* Adopt an empty temp workspace, so its config root holds no keeper
   declaration; the previous workspace comes back on exit. *)
let with_empty_workspace f =
  with_temp_dir "runtime-per-keeper-routing-config" @@ fun root ->
  Masc_test_deps.with_workspace root f
;;

let make_meta name : KMC.keeper_meta =
  let json =
    `Assoc
      [ "name", `String name
      ; "trace_id", `String ("test-trace-" ^ name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok m -> m
  | Error e -> failwith ("meta_of_json failed: " ^ e)
;;

(* Two HTTP accounts. Both declare [exact-body-timeout-s]: the first-run and
   exact-lane writers below put their runtimes in exact-output slots, and a
   save adding a slot whose provider declares none is refused (#38779). *)
let account_tables =
  {|
[providers.runpod_mtp]
display-name = "RunPod"
protocol = "openai-compatible-http"
endpoint = "https://runpod.example/v1"
exact-body-timeout-s = 120.0
max-concurrent = 4

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
exact-body-timeout-s = 120.0
max-concurrent = 1
|}
;;

(* The models the two accounts serve. *)
let model_tables =
  {|
[runtime.services.runpod_mtp.models.qwen]
max-context = 128000
tools-support = true
streaming = true

[runtime.services.openai.models.gpt]
max-context = 64000
tools-support = true
streaming = true

[runtime.services.openai.models.small]
max-context = 32000
tools-support = true
streaming = true

[runtime.services.openai.models.gpt.capabilities]
max-output-tokens = 32000
supports-tool-choice = true
supports-required-tool-choice = true
supports-named-tool-choice = true
supports-parallel-tool-calls = true
supports-response-format-json = true
supports-structured-output = true
supports-audio-input = true
supports-video-input = true
supports-system-prompt = true
supports-prompt-caching = true
supports-top-k = true
supports-min-p = true
supports-seed = true
emits-usage-tokens = true
|}
;;

let order_tables =
  {|
[runtime.orders.main]
steps = [{ service = "runpod_mtp", model = "qwen" }]

[runtime.orders.gpt]
steps = [{ service = "openai", model = "gpt" }]

[runtime.orders.small]
steps = [{ service = "openai", model = "small" }]
|}
;;

(* Runtime config of three orders of one step: the default [main] calls
   ["runpod_mtp.qwen"], [gpt] calls ["openai.gpt"] (used to prove
   [get_runtime_by_id] resolution) and [small] calls ["openai.small"].

   Per-keeper routing is declared in
   [[runtime.assignments]] (runtime.toml SSOT), keyed by keeper name — NOT in
   keeper TOML.  [routingtest]/[budgettest] name the non-default order
   [gpt]; an unassigned keeper falls to [runtime].default. *)
let runtime_config =
  {|
[runtime]
default = "main"

[runtime.assignments]
routingtest = "gpt"
budgettest = "gpt"
|}
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

(* The same runtimes as binding tables. The lane writers and the first-run
   writer write tables beside these. *)
let binding_tables =
  {|
[providers.runpod_mtp]
display-name = "RunPod"
protocol = "openai-compatible-http"
endpoint = "https://runpod.example/v1"
exact-body-timeout-s = 120.0

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
exact-body-timeout-s = 120.0

[models.qwen]
api-name = "qwen"
max-context = 128000
tools-support = true
streaming = true

[models.gpt]
api-name = "gpt"
max-context = 64000
tools-support = true
streaming = true

[models.small]
api-name = "small"
max-context = 32000
tools-support = true
streaming = true

[models.gpt.capabilities]
max-output-tokens = 32000
supports-tool-choice = true
supports-required-tool-choice = true
supports-named-tool-choice = true
supports-parallel-tool-calls = true
supports-response-format-json = true
supports-structured-output = true
supports-audio-input = true
supports-video-input = true
supports-system-prompt = true
supports-prompt-caching = true
supports-top-k = true
supports-min-p = true
supports-seed = true
emits-usage-tokens = true

[runpod_mtp.qwen]
is-default = true
max-concurrent = 4

[openai.gpt]
is-default = true
max-concurrent = 1

[openai.small]
max-concurrent = 1
|}
;;

let binding_table_config =
  {|
[runtime]
default = "runpod_mtp.qwen"

[runtime.assignments]
routingtest = "openai.gpt"
budgettest = "openai.gpt"
|}
  ^ binding_tables
;;

let runtime_config_openai_default =
  {|
[runtime]
default = "gpt"
|}
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

let runtime_config_missing_openai_env_credential =
  runtime_config
  ^ {|

[providers.openai.credentials]
type = "env"
key = "MASC_TEST_RUNTIME_RUNNER_MISSING_CREDENTIAL_9C8B1A72"
|}
;;

let runtime_config_messages_http =
  {|
[runtime]
default = "main"

[runtime.assignments]
nu = "main"

[runtime.orders.main]
steps = [{ service = "kimi", model = "kimi-for-coding" }]

[providers.kimi]
display-name = "Kimi Code Plan"
protocol = "messages-http"
endpoint = "https://example.invalid/kimi"

[providers.kimi.credentials]
type = "inline"
value = "test-kimi-key"

[runtime.services.kimi.models.kimi-for-coding]
max-context = 256000
tools-support = true
streaming = true
|}
;;

let runtime_route_model_catalog =
  {|
[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
base = "openai_chat"
max_context_tokens = 128000
supports_tools = true

[[models]]
model_id = "gpt"
provider_name = "openai"
base = "openai_chat"
max_context_tokens = 64000
supports_tools = true
supports_response_format_json = true
supports_structured_output = true

[[models]]
model_id = "small"
provider_name = "openai"
base = "openai_chat"
max_context_tokens = 32000
supports_tools = true

[[providers]]
id = "kimi"
kind = "kimi"
identity_kinds = ["kimi", "openai_compat"]
base_url = "https://api.kimi.com/coding"
request_path = "/v1/messages"
auth = "api-key"
capabilities_base = "kimi"
|}
;;

let with_runtime_text ?(catalog = runtime_route_model_catalog) content f =
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
    (fun () ->
       with_model_catalog_content catalog @@ fun () ->
       with_temp_dir "runtime-per-keeper-routing-runtime" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path content;
       (match Runtime.init_default ~config_path:path with
        | Ok () -> ()
        | Error msg -> Alcotest.failf "the server must load this file as written: %s" msg);
       f path)
;;

let with_runtime_file f = with_runtime_text runtime_config f
let with_binding_table_file ?catalog f = with_runtime_text ?catalog binding_table_config f

(* The runtime a route calls first. *)
let entry_runtime route =
  match Runtime.entry_runtime_id_of_route route with
  | Some runtime_id -> runtime_id
  | None -> Alcotest.failf "no runtime answers for the route %S" route
;;

let with_runtime_initialized f =
  with_runtime_file (fun _path -> f ())
;;

let codex_runtime_config =
  {|[providers.codex]
protocol = "codex-app-server"
command = "codex"
max-concurrent = 2

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "codex", model = "codex" }]

[runtime.services.codex.models.codex]
max-context = 400000
|}
;;

let with_codex_runtime_initialized f =
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
    (fun () ->
       with_temp_dir "runtime-codex-dashboard" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path codex_runtime_config;
       match Runtime.init_default ~config_path:path with
       | Error msg -> Alcotest.failf "Codex runtime init failed: %s" msg
       | Ok () -> f ())
;;

let test_messages_http_runtime_loads_and_assignment_resolves () =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content runtime_route_model_catalog @@ fun () ->
       with_temp_dir "runtime-messages-http" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path runtime_config_messages_http;
       match Runtime.init_default ~config_path:path with
       | Error msg ->
         Alcotest.failf "messages-http runtime init_default failed: %s" msg
       | Ok () ->
         Alcotest.(check string)
           "nu assignment resolves to kimi.kimi-for-coding"
           "kimi.kimi-for-coding"
           (entry_runtime (KMC.runtime_id_of_meta (make_meta "nu")));
         Alcotest.(check bool)
           "messages-http runtime is materialized"
           true
           (List.mem "kimi.kimi-for-coding" (Runtime.get_runtime_ids ())))
;;

(* ---- the per-keeper selection actually reaches the dispatcher ---- *)

let test_assignment_drives_runtime_id_of_meta () =
  with_runtime_initialized (fun () ->
    (* [routingtest] is assigned the order [gpt] in [[runtime.assignments]]. *)
    Alcotest.(check string)
      "assigned keeper dispatches to its runtime.toml assignment, not the global default"
      "gpt"
      (KMC.runtime_id_of_meta (make_meta "routingtest")))
;;

let test_runtime_assignment_writer_updates_runtime_toml () =
  with_runtime_file (fun path ->
    (match
       Runtime.set_runtime_id_for_keeper
         ~runtime_config_path:path
         ~keeper_name:"routingtest"
         ~runtime_id:"main"
         ()
     with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "set_runtime_id_for_keeper failed: %s" msg);
    let config =
      match Runtime_toml.parse_file path with
      | Ok config -> config
      | Error _ -> Alcotest.fail "assignment write produced invalid runtime.toml"
    in
    Alcotest.(check (option string))
      "runtime.toml stores the new assignment"
      (Some "main")
      (List.assoc_opt "routingtest" config.keeper_assignments);
    Alcotest.(check (option string))
      "runtime.toml preserves the other keeper's assignment"
      (Some "gpt")
      (List.assoc_opt "budgettest" config.keeper_assignments);
    Alcotest.(check (option string))
      "in-process assignment cache refreshed"
      (Some "main")
      (Runtime.runtime_id_for_keeper "routingtest");
    Alcotest.(check string)
      "meta runtime resolver sees updated assignment"
      "main"
      (KMC.runtime_id_of_meta (make_meta "routingtest")))
;;

(* The inventory reports two kind fields per provider: [runtime_kind] is the
   transport as classified, [kind] is the operator-facing bucket. A
   non-loopback HTTP endpoint is "http" / "cloud". The mapping used to reach
   "cloud" through a wildcard over the serialized name, so this pair was the
   wildcard's only live input and nothing asserted it. *)
let test_runtime_inventory_reports_transport_kind () =
  with_runtime_initialized (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let field runtime_id key =
      providers
      |> List.find (fun p ->
           String.equal runtime_id (p |> J.member "runtime_id" |> J.to_string))
      |> J.member key
      |> J.to_string
    in
    List.iter
      (fun runtime_id ->
         Alcotest.(check string)
           (Printf.sprintf "%s runtime_kind" runtime_id)
           "http"
           (field runtime_id "runtime_kind");
         Alcotest.(check string)
           (Printf.sprintf "%s dashboard kind" runtime_id)
           "cloud"
           (field runtime_id "kind"))
      [ "runpod_mtp.qwen"; "openai.gpt" ])
;;

(* /api/v1/providers is a member read, so a provider row says which kind of
   credential it has and never where it lives (RFC
   operator-quota-under-accounts §4.2): the variable name and the key file
   path are on the admin route only. *)
let test_runtime_inventory_hides_where_credentials_live () =
  let env_key = "MASC_TEST_INVENTORY_HIDDEN_ENV_5E1C" in
  Masc_test_deps.with_process_env env_key (Some "fixture-inventory-key") @@ fun () ->
  with_temp_dir "runtime-inventory-hidden-key" @@ fun key_dir ->
  let key_file = Filename.concat (Unix.realpath key_dir) "inventory-hidden.key" in
  write_file key_file "fixture-file-key";
  Unix.chmod key_file 0o600;
  with_runtime_file (fun path ->
    (match
       Runtime.save_config_text ~runtime_config_path:path
         (runtime_config
          ^ Printf.sprintf
              {|

[providers.openai.credentials]
type = "env"
key = %S

[providers.runpod_mtp.credentials]
type = "file"
path = %S
|}
              env_key key_file)
     with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "credential fixture reload failed: %s" msg);
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let auth_kind runtime_id =
      providers
      |> List.find (fun p ->
           String.equal runtime_id (p |> J.member "runtime_id" |> J.to_string))
      |> J.member "auth_kind"
      |> J.to_string
    in
    Alcotest.(check string) "an env credential is named by kind" "env"
      (auth_kind "openai.gpt");
    Alcotest.(check string) "a file credential is named by kind" "file"
      (auth_kind "runpod_mtp.qwen");
    let text = Yojson.Safe.to_string json in
    Alcotest.(check bool) "the variable name stays off the member read" false
      (string_contains text env_key);
    Alcotest.(check bool) "the key file path stays off the member read" false
      (string_contains text key_file))
;;

(* What a step asks of its model is part of the id of the runtime it calls,
   so the order that asks for a temperature has a runtime of its own. *)
let test_runtime_inventory_surfaces_assignment_status () =
  with_runtime_text
    (runtime_config
     ^ {|
[runtime.orders.warm]
steps = [{ service = "runpod_mtp", model = "qwen", temperature = 0.65 }]
|})
    (fun _path ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let assignment_status = J.member "assignment_status" json in
    let providers = json |> J.member "providers" |> J.to_list in
    let provider_by_runtime_id runtime_id =
      List.find
        (fun provider ->
           String.equal
             runtime_id
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let warm = provider_by_runtime_id (entry_runtime "warm") in
    let gpt = provider_by_runtime_id "openai.gpt" in
    Alcotest.(check string)
      "schema"
      "masc.runtime_assignment_status.v1"
      (assignment_status |> J.member "schema" |> J.to_string);
    Alcotest.(check string)
      "status"
      "degraded"
      (assignment_status |> J.member "status" |> J.to_string);
    Alcotest.(check int)
      "assignment count"
      2
      (assignment_status |> J.member "assignment_count" |> J.to_int);
    Alcotest.(check int)
      "assigned runtime count"
      1
      (assignment_status |> J.member "assigned_runtime_count" |> J.to_int);
    Alcotest.(check int)
      "default assignment count"
      0
      (assignment_status |> J.member "default_assignment_count" |> J.to_int);
    Alcotest.(check bool)
      "operator action required"
      true
      (assignment_status |> J.member "operator_action_required" |> J.to_bool);
    Alcotest.(check bool)
      "single runtime warning"
      true
      (string_contains
         (Yojson.Safe.to_string assignment_status)
         "single_runtime_assignment_pin");
    Alcotest.(check (float 0.0001))
      "model temperature override"
      0.65
      (warm |> J.member "temperature" |> J.to_float);
    Alcotest.(check bool)
      "absent model temperature is null"
      true
      (match gpt |> J.member "temperature" with
       | `Null -> true
       | _ -> false))
;;

let test_codex_runtime_inventory_is_unverified_until_measured () =
  with_codex_runtime_initialized (fun () ->
    let entry =
      Server_dashboard_http_runtime_info.runtime_inventory_json ()
      |> J.member "providers"
      |> J.to_list
      |> List.find (fun entry ->
        String.equal
          "codex.codex"
          (entry |> J.member "runtime_id" |> J.to_string))
    in
    Alcotest.(check string)
      "status"
      "configured_unverified"
      (entry |> J.member "status" |> J.to_string);
    Alcotest.(check bool)
      "not available without runtime evidence"
      false
      (entry |> J.member "available" |> J.to_bool);
    let verification = entry |> J.member "verification" in
    Alcotest.(check bool)
      "not measured"
      false
      (verification |> J.member "measured" |> J.to_bool);
    Alcotest.(check string)
      "reason"
      "no_successful_runtime_observation"
      (verification |> J.member "reason" |> J.to_string))
;;

(* The inventory decides "official client" from the runtime's checkpoint
   owner, so an Agent_core runtime is the other side of the Codex case above:
   configured, available, and with nothing to verify. *)
let test_agent_core_runtime_inventory_is_configured () =
  with_runtime_initialized (fun () ->
    let entry =
      Server_dashboard_http_runtime_info.runtime_inventory_json ()
      |> J.member "providers"
      |> J.to_list
      |> List.find (fun entry ->
        String.equal
          "openai.gpt"
          (entry |> J.member "runtime_id" |> J.to_string))
    in
    Alcotest.(check string)
      "status"
      "configured"
      (entry |> J.member "status" |> J.to_string);
    Alcotest.(check bool)
      "available"
      true
      (entry |> J.member "available" |> J.to_bool);
    Alcotest.(check bool)
      "nothing to verify"
      true
      (match entry |> J.member "verification" with
       | `Null -> true
       | _ -> false))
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
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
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
  match Runtime.load_list ~config_path:path with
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

(* The old tables: a model row decides by what it says of the model. One that
   thinks is asked to and one that does not is told not to, unless the row says
   its thinking is not MASC's to control. *)
let model_row_thinking_runtime_config =
  {|
[runtime]
default = "openai.asks"

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
exact-body-timeout-s = 120.0

[models.asks]
api-name = "gpt"
max-context = 64000
tools-support = true
thinking-support = true

[models.asks.capabilities]
thinking-control-format = "reasoning-enabled"

[models.free]
api-name = "small"
max-context = 32000
tools-support = true
thinking-support = true
reasoning-uncontrolled = true

[models.plain]
api-name = "plain"
max-context = 32000
tools-support = true
thinking-support = false

[openai.asks]
is-default = true
max-concurrent = 1

[openai.free]
max-concurrent = 1

[openai.plain]
max-concurrent = 1
|}
;;

let test_uncontrolled_row_sends_no_thinking_request () =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content runtime_route_model_catalog @@ fun () ->
       with_temp_dir "runtime-uncontrolled-thinking" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path model_row_thinking_runtime_config;
       match Runtime.init_default ~config_path:path with
       | Error msg -> Alcotest.failf "uncontrolled runtime init failed: %s" msg
       | Ok () ->
         let seed name = (Runtime_inference.for_runtime ~name).Runtime_thinking_seed.thinking_enabled in
         let model name = match Runtime.get_runtime_by_id name with
           | Some runtime -> runtime.Runtime_instance.model
           | None -> Alcotest.failf "runtime %s is not materialized" name in
         let request name = Runtime_schema.thinking_request (model name) in
         Alcotest.(check (option bool))
           "a row with thinking-support asks for thinking" (Some true) (seed "openai.asks");
         Alcotest.(check (option bool))
           "the shared rule agrees for that row" (Some true) (request "openai.asks");
         Alcotest.(check (option bool))
           "a row whose model does not think turns it off" (Some false) (seed "openai.plain");
         Alcotest.(check (option bool))
           "a reasoning-uncontrolled row asks for nothing" None (seed "openai.free");
         Alcotest.(check (option bool))
           "the shared rule agrees for the uncontrolled row" None (request "openai.free");
         Alcotest.(check (option bool))
           "the uncontrolled row still says the model thinks" (Some true)
           (model "openai.free").Runtime_schema.thinking_support)
;;

(* A row's request that admission refuses is refused at load as well, under a
   refusal of its own. *)
let unencodable_model_row_runtime_config =
  {|
[runtime]
default = "openai.plain"

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
exact-body-timeout-s = 120.0

[models.plain]
api-name = "small"
max-context = 32000
tools-support = true

[models.effortless]
api-name = "effortless-thinker"
max-context = 32000
tools-support = true
thinking-support = true

[models.effortless.capabilities]
thinking-control-format = "reasoning-effort"

[openai.plain]
is-default = true
max-concurrent = 1

[openai.effortless]
max-concurrent = 1
|}
;;

let test_row_whose_thinking_request_admission_refuses_is_refused_at_load () =
  with_model_catalog_content runtime_route_model_catalog @@ fun () ->
  with_temp_dir "runtime-unencodable-thinking" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path unencodable_model_row_runtime_config;
  match Runtime.load_list ~config_path:path with
  | Error (Runtime_config_error.Thinking_requests_inadmissible refusals) ->
    Alcotest.(check (list string))
      "the refused runtimes"
      [ "openai.effortless" ]
      (List.map
         (fun (refusal : Runtime_config_error.thinking_request_refusal) -> refusal.runtime_id)
         refusals)
  | Error failure ->
    Alcotest.failf
      "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> Alcotest.fail "a row whose thinking request admission refuses loaded"
;;

let test_runtime_inventory_surfaces_declared_model_capabilities () =
  with_runtime_initialized (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let gpt =
      List.find
        (fun provider ->
           String.equal
             "openai.gpt"
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let caps =
      gpt
      |> J.member "declared_spec"
      |> J.member "model"
      |> J.member "capabilities"
    in
    (match caps with
     | `Assoc _ -> ()
     | _ -> Alcotest.fail "declared model capabilities must be an object");
    Alcotest.(check string)
      "declared capability source"
      "runtime.toml"
      (caps |> J.member "source" |> J.to_string);
    Alcotest.(check bool)
      "declared required tool choice"
      true
      (caps |> J.member "supports_required_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "declared named tool choice"
      true
      (caps |> J.member "supports_named_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "top-level audio input"
      true
      (gpt |> J.member "supports_audio_input" |> J.to_bool);
    Alcotest.(check bool)
      "top-level video input"
      true
      (gpt |> J.member "supports_video_input" |> J.to_bool);
    Alcotest.(check int)
      "top-level max output tokens"
      32000
      (gpt |> J.member "max_output_tokens" |> J.to_int);
    Alcotest.(check bool)
      "top-level required tool choice"
      true
      (gpt |> J.member "supports_required_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "top-level named tool choice"
      true
      (gpt |> J.member "supports_named_tool_choice" |> J.to_bool);
    Alcotest.(check bool)
      "top-level parallel tool calls"
      true
      (gpt |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    Alcotest.(check bool)
      "top-level response format json"
      true
      (gpt |> J.member "supports_response_format_json" |> J.to_bool);
    Alcotest.(check bool)
      "top-level structured output"
      true
      (gpt |> J.member "supports_structured_output" |> J.to_bool);
    Alcotest.(check bool)
      "top-level streaming"
      true
      (gpt |> J.member "streaming" |> J.to_bool);
    Alcotest.(check bool)
      "top-level system prompt"
      true
      (gpt |> J.member "supports_system_prompt" |> J.to_bool);
    Alcotest.(check bool)
      "top-level prompt caching"
      true
      (gpt |> J.member "supports_prompt_caching" |> J.to_bool);
    Alcotest.(check bool)
      "top-level top_k"
      true
      (gpt |> J.member "supports_top_k" |> J.to_bool);
    Alcotest.(check bool)
      "top-level min_p"
      true
      (gpt |> J.member "supports_min_p" |> J.to_bool);
    Alcotest.(check bool)
      "top-level seed"
      true
      (gpt |> J.member "supports_seed" |> J.to_bool);
    Alcotest.(check bool)
      "top-level usage tokens"
      true
      (gpt |> J.member "emits_usage_tokens" |> J.to_bool);
    Alcotest.(check bool)
      "declared audio input"
      true
      (caps |> J.member "supports_audio_input" |> J.to_bool);
    Alcotest.(check bool)
      "declared video input"
      true
      (caps |> J.member "supports_video_input" |> J.to_bool);
    Alcotest.(check bool)
      "declared parallel tool calls"
      true
      (caps |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    Alcotest.(check bool)
      "declared system prompt"
      true
      (caps |> J.member "supports_system_prompt" |> J.to_bool))
;;

let test_runtime_assignment_writer_rejects_unknown_runtime_without_write () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match
       Runtime.set_runtime_id_for_keeper
         ~runtime_config_path:path
         ~keeper_name:"routingtest"
         ~runtime_id:"missing.runtime"
         ()
     with
     | Ok _receipt -> Alcotest.fail "expected unknown runtime assignment to fail"
     | Error msg ->
       Alcotest.(check bool)
         "error mentions unresolved assignment"
         true
         (string_contains msg "missing.runtime"));
    Alcotest.(check string)
      "runtime.toml unchanged after validation failure"
      before
      (Fs_compat.load_file path);
    Alcotest.(check (option string))
      "in-process assignment cache unchanged"
      (Some "gpt")
      (Runtime.runtime_id_for_keeper "routingtest"))
;;

let test_runtime_assignment_writer_clears_assignment () =
  with_runtime_file (fun path ->
    (match Runtime.clear_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name:"routingtest" () with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "clear_runtime_id_for_keeper failed: %s" msg);
    Alcotest.(check bool)
      "runtime.toml assignment removed"
      false
      (string_contains (Fs_compat.load_file path) "routingtest");
    Alcotest.(check (option string))
      "in-process assignment cache cleared"
      None
      (Runtime.runtime_id_for_keeper "routingtest"))
;;

(* RFC operator-keeper-runtime-over-mcp D2: the MCP tool checks the value
   with the owner-scoped resolver, then writes through the same transaction
   and commit as masc_keeper_up, reading the previous entry inside it. *)
module Assign = Keeper_runtime_assign

let assignments_line path keeper =
  Fs_compat.load_file path
  |> String.split_on_char '\n'
  |> List.find_opt (fun line -> String.starts_with ~prefix:(keeper ^ " = ") line)
;;

let outcome_name = function
  | Assign.Committed _ -> "committed"
  | Assign.Unchanged _ -> "unchanged"
  | Assign.Unknown_runtime _ -> "unknown_runtime"
  | Assign.Runtime_unavailable _ -> "runtime_unavailable"
  | Assign.Not_read _ -> "not_read"
  | Assign.Write_failed _ -> "write_failed"
;;

let unexpected label outcome = Alcotest.failf "%s: got %s" label (outcome_name outcome)

let test_assign_tool_moves_one_keeper_and_keeps_the_others () =
  with_runtime_file (fun path ->
    (match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:"main" with
     | Assign.Committed { previous; runtime_id; warnings = _ } ->
       Alcotest.(check (option string)) "previous read in the transaction" (Some "gpt") previous;
       Alcotest.(check string) "order written" "main" runtime_id
     | other -> unexpected "expected the assignment to commit" other);
    Alcotest.(check (option string))
      "the keeper's line moved"
      (Some {|routingtest = "main"|})
      (assignments_line path "routingtest");
    Alcotest.(check (option string))
      "another keeper's line stays"
      (Some {|budgettest = "gpt"|})
      (assignments_line path "budgettest");
    Alcotest.(check (option string))
      "in-process assignment cache follows"
      (Some "main")
      (Runtime.runtime_id_for_keeper "routingtest"))
;;

let test_assign_tool_gives_a_keeper_its_first_entry () =
  with_runtime_file (fun path ->
    match Assign.assign ~runtime_config_path:path ~keeper_name:"newkeeper" ~runtime_id:"gpt" with
    | Assign.Committed { previous; _ } ->
      Alcotest.(check (option string)) "no entry before" None previous;
      Alcotest.(check (option string))
        "entry written"
        (Some {|newkeeper = "gpt"|})
        (assignments_line path "newkeeper")
    | other -> unexpected "expected the first entry to commit" other)
;;

let test_assign_tool_leaves_the_same_runtime_unwritten () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:"gpt" with
     | Assign.Unchanged { runtime_id; warnings = _ } ->
       Alcotest.(check string) "the order it already had" "gpt" runtime_id
     | other -> unexpected "expected no change" other);
    Alcotest.(check string) "runtime.toml untouched" before (Fs_compat.load_file path))
;;

let test_assign_tool_refuses_an_unknown_runtime_with_the_choices () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:"missing.runtime" with
     | Assign.Unknown_runtime { previous; runtime_id; choices } ->
       Alcotest.(check (option string)) "the entry it keeps" (Some "gpt") previous;
       Alcotest.(check string) "the id asked for" "missing.runtime" runtime_id;
       Alcotest.(check bool) "the default is a choice" true (List.mem "main" choices);
       Alcotest.(check bool) "the other order is a choice" true (List.mem "gpt" choices);
       Alcotest.(check bool) "the unknown id is not" false (List.mem "missing.runtime" choices)
     | other -> unexpected "expected unknown_runtime" other);
    Alcotest.(check string) "runtime.toml untouched" before (Fs_compat.load_file path))
;;

(* [openai.small] is declared in runtime.toml, but this catalog has no row for
   its model. Loaded the way the server boots, the runtime leaves the active
   set and resolves as Unavailable, and the tool refuses it. *)
let catalog_without_small =
  {|
[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
base = "openai_chat"
max_context_tokens = 128000
supports_tools = true

[[models]]
model_id = "gpt"
provider_name = "openai"
base = "openai_chat"
max_context_tokens = 64000
supports_tools = true
supports_response_format_json = true
supports_structured_output = true
|}
;;

let test_assign_tool_refuses_a_runtime_whose_model_is_not_in_the_catalog () =
  with_binding_table_file ~catalog:catalog_without_small (fun path ->
    (match Runtime.init_default_degraded_report ~config_path:path with
     | Ok (Runtime.Initialized_degraded _) -> ()
     | Ok Runtime.Initialized -> Alcotest.fail "openai.small should leave the active set"
     | Error error ->
       Alcotest.failf "degraded boot failed: %s" (Runtime.strict_init_error_to_string error));
    let before = Fs_compat.load_file path in
    (match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:"openai.small" with
     | Assign.Runtime_unavailable { previous; runtime_id } ->
       Alcotest.(check (option string)) "the entry it keeps" (Some "openai.gpt") previous;
       Alcotest.(check string) "the id asked for" "openai.small" runtime_id
     | other -> unexpected "expected runtime_unavailable" other);
    Alcotest.(check string) "runtime.toml untouched" before (Fs_compat.load_file path))
;;

(* RFC operator-keeper-runtime-over-mcp D3: the tool leaves one
   runtime_config_write row for every answer it gives, the refusals too. *)
let test_assign_tool_answers_and_leaves_one_audit_row_per_answer () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot) @@ fun () ->
  with_model_catalog_content runtime_route_model_catalog @@ fun () ->
  with_temp_dir "runtime-assign-audit" @@ fun root ->
  Masc_test_deps.with_workspace root @@ fun () ->
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:root in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path runtime_config;
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
  let config = Workspace.default_config root in
  let keeper =
    match Keeper_id.Keeper_name.of_string "routingtest" with
    | Ok name -> name
    | Error msg -> Alcotest.failf "keeper name: %s" msg
  in
  let call runtime_id =
    Keeper_runtime_assign.handle
      ~judged_keeper:(Some keeper)
      ~config
      ~agent_name:"operator-mcp"
      (`Assoc [ "name", `String "routingtest"; "runtime_id", `String runtime_id ])
  in
  let answer result =
    let data = Tool_result.data result in
    ( Tool_result.is_success result
    , J.(data |> member "applied" |> to_bool_option)
    , J.(data |> member "previous" |> to_string_option) )
  in
  let committed = answer (call "main") in
  let unchanged = answer (call "main") in
  let unknown = answer (call "missing.runtime") in
  let shape = Alcotest.(triple bool (option bool) (option string)) in
  Alcotest.check shape "commit" (true, Some true, Some "gpt") committed;
  Alcotest.check shape "same again" (true, Some false, Some "main") unchanged;
  Alcotest.check shape "unknown id" (false, None, Some "main") unknown;
  let outcomes =
    Audit_log.read_entries ~n:50 config
    |> List.filter (fun (entry : Audit_log.audit_entry) ->
      entry.action = Audit_log.RuntimeConfigWrite
      && String.equal entry.agent_id "operator-mcp")
    |> List.map (fun (entry : Audit_log.audit_entry) ->
      J.(entry.details |> member "outcome" |> to_string))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "one row per answer"
    [ "committed"; "unchanged"; "unknown_runtime" ]
    outcomes
;;

(* #46981 -- [runtime] written as an inline table, the way an operator may
   write it by hand. A closed table takes no header, so its orders and the
   models of its services are written in it as well. *)
let inline_runtime_table =
  "runtime = { default = \"main\", orders = { main = { steps = [{ service = \"runpod_mtp\", \
   model = \"qwen\" }] }, gpt = { steps = [{ service = \"openai\", model = \"gpt\" }] } }, \
   services = { runpod_mtp = { models = { qwen = { max-context = 128000, tools-support = \
   true } } }, openai = { models = { gpt = { max-context = 64000, tools-support = true } } } \
   } }\n"
;;

(* What a strict TOML 1.0 reader makes of the file, which is the reader the
   issue's offline collector was. *)
let check_no_table_is_defined_twice label path =
  match Toml_table_redefinition.violations (read_file path) with
  | Ok [] -> ()
  | Ok (_ :: _ as found) ->
    Alcotest.failf "%s: %s" label
      (String.concat "; " (List.map Toml_table_redefinition.to_string found))
  | Error unreadable ->
    Alcotest.failf "%s: %s" label (Toml_table_redefinition.unreadable_to_string unreadable)
;;

let test_an_assignment_under_an_inline_runtime_table_is_edited_in_place () =
  with_runtime_text
    (inline_runtime_table ^ account_tables)
    (fun path ->
       (match
          Runtime.set_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name:"routingtest"
            ~runtime_id:"gpt" ()
        with
        | Ok { value = Assignment_committed _; _ } -> ()
        | Ok { value = Assignment_unchanged _; _ } -> Alcotest.fail "the assignment must commit"
        | Error detail -> Alcotest.fail detail);
       Alcotest.(check (option string)) "the running process reads the new assignment"
         (Some "gpt") (Runtime.runtime_id_for_keeper "routingtest");
       check_no_table_is_defined_twice "the file a strict reader gets" path)
;;

(* A removal that lets go of nothing when an endpoint leaves the registry. *)
let no_release (_ : Exec_ssh_endpoint.t) ~remaining:(_ : Exec_ssh_endpoint.t list) = Ok ()

let test_an_assignment_held_in_an_inline_table_can_be_removed () =
  List.iter (fun remove ->
    with_runtime_text
      ("\n[runtime]\ndefault = \"main\"\nassignments = { routingtest = \"gpt\", budgettest = \"gpt\" }\n"
       ^ order_tables ^ account_tables ^ model_tables)
      (fun path ->
         Alcotest.(check (option string)) "the loader reads the inline assignment"
           (Some "gpt") (Runtime.runtime_id_for_keeper "routingtest");
         (match remove path with
          | Ok (Runtime.Assignment_committed _) -> ()
          | Ok (Runtime.Assignment_unchanged _) -> Alcotest.fail "the removal must commit"
          | Error detail -> Alcotest.fail detail);
         Alcotest.(check (option string)) "the running process drops the route"
           None (Runtime.runtime_id_for_keeper "routingtest");
         Alcotest.(check (option string)) "the neighbour's route is preserved"
           (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest");
         check_no_table_is_defined_twice "the file a strict reader gets" path))
    [ (fun path ->
         Runtime.clear_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name:"routingtest" ()
         |> Result.map (fun receipt -> receipt.Runtime.value))
    ; (fun path ->
         match Runtime.with_keeper_assignment_transaction ~runtime_config_path:path
           ~keeper_name:"routingtest"
           (Runtime.commit_keeper_removal ~own_endpoint:None ~release_endpoint:no_release) with
         | Error detail -> Error detail
         | Ok receipt ->
           Result.map
             (fun (removal : Runtime.keeper_removal) -> removal.assignment_write)
             receipt.value)
    ]
;;

(* The save judges what it adds. A file that already carries the header an
   older build appended keeps accepting edits under that header, and dotted
   keys for [runtime] leave [runtime.assignments] free to be opened. *)
let test_a_save_is_not_refused_for_what_the_file_already_has () =
  let assign path =
    match
      Runtime.set_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name:"budgettest"
        ~runtime_id:"gpt" ()
    with
    | Ok _ -> ()
    | Error detail -> Alcotest.failf "the assignment must be saved: %s" detail
  in
  with_runtime_text
    (inline_runtime_table ^ "\n[runtime.assignments]\nroutingtest = \"gpt\"\n" ^ account_tables)
    (fun path ->
       assign path;
       Alcotest.(check (option string)) "an edit under the header the file already has"
         (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest"));
  with_runtime_text
    ("runtime.default = \"main\"\n" ^ order_tables ^ account_tables ^ model_tables)
    (fun path ->
       assign path;
       Alcotest.(check (option string)) "a sub-table of a table dotted keys define"
         (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest");
       check_no_table_is_defined_twice "the file a strict reader gets" path)
;;

let test_runtime_and_egress_change_share_the_published_revision () =
  with_runtime_file (fun path ->
    let written = match Runtime.with_keeper_assignment_transaction ~runtime_config_path:path
      ~keeper_name:"routingtest" (fun transaction ->
        Runtime.commit_keeper_assignment ~egress_allow:["example.com"] transaction
          ~runtime_id:(Some "main")) with
      | Ok {value=Ok (Runtime.Assignment_committed write); _} -> write.revision
      | Ok {value=Ok (Runtime.Assignment_unchanged _); _} -> fail "changed settings were reported unchanged"
      | Ok {value=Error error; _} | Error error -> fail error in
    check (option string) "egress write did not undo runtime assignment"
      (Some "main") (Runtime.runtime_id_for_keeper "routingtest");
    let loaded = match Runtime_toml.parse_string (Fs_compat.load_file path) with
      | Ok config -> config | Error _ -> fail "combined write produced invalid runtime configuration" in
    let allow = Option.map Egress_allowlist.allow_strings
      (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"routingtest") in
    check (option (list string)) "runtime and egress both survived" (Some ["example.com"]) allow;
    let observed = match Runtime.observe_keeper_assignment ~runtime_config_path:path
      ~keeper_name:"routingtest" () with
      | Ok observation -> observation.value | Error error -> fail error in
    check string "returned revision is the final file revision"
      (Yojson.Safe.to_string (Runtime.keeper_assignment_revision_to_yojson written))
      (Yojson.Safe.to_string (Runtime.keeper_assignment_revision_to_yojson observed)))
;;

let test_deleted_keeper_loses_assignment_and_egress_together () =
  with_runtime_file (fun path ->
    let source = Fs_compat.load_file path
      |> fun text -> Runtime_config_text.update_egress_allow_text text ~keeper_name:"routingtest" ~allow:["api.github.com"]
      |> Result.get_ok
      |> fun text -> Runtime_config_text.update_egress_allow_text text ~keeper_name:"other" ~allow:["example.com"]
      |> Result.get_ok in
    write_file path source;
    (match Runtime.with_keeper_assignment_transaction ~runtime_config_path:path
       ~keeper_name:"routingtest"
       (Runtime.commit_keeper_removal ~own_endpoint:None ~release_endpoint:no_release) with
     | Ok { value = Ok _; _ } -> ()
     | Ok { value = Error detail; _ } | Error detail -> fail detail);
    check (option string) "deleted Keeper is no longer assigned in the running process"
      None (Runtime.runtime_id_for_keeper "routingtest");
    let loaded = match Runtime_toml.parse_string (Fs_compat.load_file path) with
      | Ok config -> config | Error _ -> fail "cleanup wrote invalid runtime configuration" in
    check bool "deleted Keeper egress override is absent" true
      (Option.is_none (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"routingtest"));
    check bool "other Keeper egress override survives" true
      (Option.is_some (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"other")))
;;

(* A Keeper's removal also takes the SSH endpoint its declaration named, in
   the commit that removes its assignment, when the registry says the account
   is that Keeper's alone. Which endpoint that is, and that no other Keeper's
   declaration names it, is the caller's knowledge; the registry decides the
   rest. An endpoint that stays never fails the removal. *)
let ssh_endpoint_table ?(private_home = true) ?(host = "solo.example") ?(user = "k-routingtest") name =
  Printf.sprintf
    "\n[exec.ssh.endpoints.%s]\nhost = %S\nuser = %S\nport = 22268\nremote_root = \"/masc-work\"\nprivate_home = %b\n"
    name host user private_home
;;

let remove_routingtest ?(release_endpoint = no_release) path ~own_endpoint =
  match Runtime.with_keeper_assignment_transaction ~runtime_config_path:path
    ~keeper_name:"routingtest"
    (Runtime.commit_keeper_removal ~own_endpoint ~release_endpoint) with
  | Ok { value = Ok removal; _ } -> removal
  | Ok { value = Error detail; _ } | Error detail -> fail detail
;;

let declared_ssh_endpoint_names path =
  match Runtime_toml.parse_string (read_file path) with
  | Ok config ->
    config.exec_ssh_endpoints
    |> List.map (fun (endpoint : Exec_ssh_endpoint.t) -> endpoint.name)
    |> List.sort String.compare
  | Error _ -> fail "the removal wrote a runtime configuration that does not parse"
;;

let endpoint_removal : Runtime.keeper_endpoint_removal Alcotest.testable =
  Alcotest.testable
    (fun ppf removal ->
       Format.pp_print_string ppf (Runtime.keeper_endpoint_removal_to_string removal))
    ( = )
;;

let test_deleted_keeper_private_endpoint_goes_with_its_assignment () =
  with_runtime_text
    (runtime_config
     ^ ssh_endpoint_table "solo-routingtest"
     ^ ssh_endpoint_table ~host:"other.example" ~user:"k-other" "solo-other")
    (fun path ->
       write_file path
         (Runtime_config_text.update_egress_allow_text (read_file path)
            ~keeper_name:"routingtest" ~allow:[ "api.github.com" ]
          |> Result.get_ok);
       let removal = remove_routingtest path ~own_endpoint:(Some "solo-routingtest") in
       check endpoint_removal "the private endpoint goes"
         (Runtime.Keeper_endpoint_removed "solo-routingtest") removal.endpoint_removal;
       (match removal.assignment_write with
        | Runtime.Assignment_committed _ -> ()
        | Runtime.Assignment_unchanged _ -> fail "the removal must commit");
       check (list string) "only the removed Keeper's endpoint left the registry"
         [ "solo-other" ] (declared_ssh_endpoint_names path);
       check (option string) "the assignment went in the same commit"
         None (Runtime.runtime_id_for_keeper "routingtest");
       check (option string) "the neighbour's route is preserved"
         (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest");
       (match Runtime_toml.parse_string (read_file path) with
        | Ok loaded ->
          check bool "the egress override went in the same commit" true
            (Option.is_none
               (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"routingtest"))
        | Error _ -> fail "the removal wrote a runtime configuration that does not parse");
       check_no_table_is_defined_twice "the file a strict reader gets" path;
       (* A repeated removal finds nothing left and changes nothing. *)
       let before_repeat = read_file path in
       let repeat = remove_routingtest path ~own_endpoint:(Some "solo-routingtest") in
       check endpoint_removal "a repeat finds the endpoint gone"
         (Runtime.Keeper_endpoint_undeclared "solo-routingtest") repeat.endpoint_removal;
       (match repeat.assignment_write with
        | Runtime.Assignment_unchanged _ -> ()
        | Runtime.Assignment_committed _ -> fail "a repeat must not commit");
       check string "a repeat leaves the file as it is" before_repeat (read_file path))
;;

(* With no runtime.toml there is no registry to declare the endpoint. *)
let test_deleted_keeper_endpoint_without_a_runtime_config () =
  with_temp_dir "runtime-per-keeper-routing-absent" @@ fun dir ->
  let removal =
    remove_routingtest (Filename.concat dir "runtime.toml")
      ~own_endpoint:(Some "solo-routingtest")
  in
  check endpoint_removal "no registry declares it"
    (Runtime.Keeper_endpoint_undeclared "solo-routingtest") removal.endpoint_removal
;;

(* The endpoint went though the Keeper had no assignment or egress override
   left to remove: the registry edit alone is a commit. *)
let test_deleted_keeper_private_endpoint_goes_without_an_assignment () =
  with_runtime_text
    (runtime_config ^ ssh_endpoint_table ~user:"k-unassigned" "solo-unassigned")
    (fun path ->
       match Runtime.with_keeper_assignment_transaction ~runtime_config_path:path
         ~keeper_name:"unassigned"
         (Runtime.commit_keeper_removal ~own_endpoint:(Some "solo-unassigned")
            ~release_endpoint:no_release) with
       | Ok { value = Ok removal; _ } ->
         check endpoint_removal "the private endpoint goes"
           (Runtime.Keeper_endpoint_removed "solo-unassigned") removal.endpoint_removal;
         (match removal.assignment_write with
          | Runtime.Assignment_committed _ -> ()
          | Runtime.Assignment_unchanged _ -> fail "the registry edit must commit");
         check (list string) "the registry is empty" [] (declared_ssh_endpoint_names path);
         check (option string) "the neighbour's route is preserved"
           (Some "gpt") (Runtime.runtime_id_for_keeper "routingtest")
       | Ok { value = Error detail; _ } | Error detail -> fail detail)
;;

(* The caller lets go of what only the leaving entry used, and is asked
   before the commit, while the entry is still in the file. A release that
   fails keeps the entry and does not hold the rest of the removal back. *)
let test_deleted_keeper_endpoint_is_released_before_it_leaves () =
  with_runtime_text
    (runtime_config
     ^ ssh_endpoint_table "solo-routingtest"
     ^ ssh_endpoint_table ~host:"other.example" ~user:"k-other" "solo-other")
    (fun path ->
       let kept =
         remove_routingtest path ~own_endpoint:(Some "solo-routingtest")
           ~release_endpoint:(fun _ ~remaining:_ -> Error "the key is still there")
       in
       check endpoint_removal "a release that fails keeps the entry"
         (Runtime.Keeper_endpoint_not_released
            { endpoint = "solo-routingtest"; detail = "the key is still there" })
         kept.endpoint_removal;
       check (list string) "the entry is still declared"
         [ "solo-other"; "solo-routingtest" ] (declared_ssh_endpoint_names path);
       check (option string) "and the assignment still goes"
         None (Runtime.runtime_id_for_keeper "routingtest");
       let asked = ref [] in
       let removal =
         remove_routingtest path ~own_endpoint:(Some "solo-routingtest")
           ~release_endpoint:(fun (endpoint : Exec_ssh_endpoint.t) ~remaining ->
             asked :=
               ( endpoint.name
               , List.map (fun (other : Exec_ssh_endpoint.t) -> other.name) remaining
               , declared_ssh_endpoint_names path )
               :: !asked;
             Ok ())
       in
       check endpoint_removal "a removal that can release takes the entry"
         (Runtime.Keeper_endpoint_removed "solo-routingtest") removal.endpoint_removal;
       check
         (list (triple string (list string) (list string)))
         "asked once, with the entries that stay, while the entry is still declared"
         [ "solo-routingtest", [ "solo-other" ], [ "solo-other"; "solo-routingtest" ] ]
         !asked;
       check (list string) "then the entry is gone" [ "solo-other" ]
         (declared_ssh_endpoint_names path))
;;

let test_deleted_keeper_endpoint_stays_unless_the_registry_says_it_was_its_alone () =
  let kept reason = Runtime.Keeper_endpoint_kept { endpoint = "solo-routingtest"; reason } in
  List.iter
    (fun (label, tables, own_endpoint, expected, names) ->
       with_runtime_text (runtime_config ^ String.concat "" tables) (fun path ->
         let released = ref 0 in
         let release_endpoint endpoint ~remaining =
           incr released;
           no_release endpoint ~remaining
         in
         let removal = remove_routingtest ~release_endpoint path ~own_endpoint in
         check endpoint_removal label expected removal.endpoint_removal;
         check int (label ^ ": nothing is released for an entry that stays") 0 !released;
         check (list string) (label ^ ": the registry is as it was")
           names (declared_ssh_endpoint_names path);
         check (option string) (label ^ ": the assignment still goes")
           None (Runtime.runtime_id_for_keeper "routingtest")))
    [ ( "a shared account"
      , [ ssh_endpoint_table ~private_home:false "solo-routingtest" ]
      , Some "solo-routingtest"
      , kept Runtime_config_text.Endpoint_account_shared
      , [ "solo-routingtest" ] )
    ; ( "a second name for the account"
      , [ ssh_endpoint_table "solo-routingtest"
        ; ssh_endpoint_table ~private_home:false ~host:"SOLO.EXAMPLE" "solo-alias"
        ]
      , Some "solo-routingtest"
      , kept (Runtime_config_text.Endpoint_account_named_again "solo-alias")
      , [ "solo-alias"; "solo-routingtest" ] )
    ; ( "a name the registry does not declare"
      , [ ssh_endpoint_table ~user:"k-other" "solo-other" ]
      , Some "solo-routingtest"
      , Runtime.Keeper_endpoint_undeclared "solo-routingtest"
      , [ "solo-other" ] )
    ; ( "an endpoint written inline in its parent"
      , [ "\n[exec.ssh.endpoints]\nsolo-routingtest = { host = \"solo.example\", user = \"k-routingtest\", port = 22268, remote_root = \"/masc-work\", private_home = true }\n"
        ]
      , Some "solo-routingtest"
      , kept Runtime_config_text.Endpoint_without_table_header
      , [ "solo-routingtest" ] )
    ; ( "no endpoint named"
      , [ ssh_endpoint_table "solo-routingtest" ]
      , None
      , Runtime.Keeper_endpoint_not_named
      , [ "solo-routingtest" ] )
    ]
;;

let test_runtime_assignment_cas_admits_exactly_one_concurrent_writer () =
  with_runtime_file (fun path ->
    (* Both writers must change the observed assignment. Otherwise the writer
       reasserting the fixture's initial gpt can legitimately finish as
       Assignment_unchanged before the other writer commits, with no conflict. *)
    (match Runtime.clear_runtime_id_for_keeper ~runtime_config_path:path
             ~keeper_name:"routingtest" () with
     | Ok _ -> ()
     | Error detail -> Alcotest.failf "clear initial assignment failed: %s" detail);
    let expected =
      match Runtime.observe_keeper_assignment ~runtime_config_path:path
              ~keeper_name:"routingtest" () with
      | Ok receipt -> receipt.value
      | Error detail -> Alcotest.failf "assignment observation failed: %s" detail
    in
    let write runtime_id =
      Runtime.set_keeper_assignment_if_revision
        ~runtime_config_path:path
        ~keeper_name:"routingtest"
        ~runtime_id:(Some runtime_id)
        ~expected
        ()
    in
    let left = Domain.spawn (fun () -> write "main") in
    let right = Domain.spawn (fun () -> write "gpt") in
    let outcomes = [ Domain.join left; Domain.join right ] in
    let committed =
      List.filter
        (function
          | Ok receipt ->
            (match receipt.Runtime.value with
             | Runtime.Assignment_committed _ -> true
             | Runtime.Assignment_unchanged _ -> false)
          | _ -> false)
        outcomes
      |> List.length
    in
    let conflicted =
      List.filter
        (function
          | Error (Runtime.Assignment_revision_conflict _) -> true
          | _ -> false)
        outcomes
      |> List.length
    in
    Alcotest.(check int) "one writer committed" 1 committed;
    Alcotest.(check int) "one writer observed a typed conflict" 1 conflicted)
;;

let test_missing_runtime_config_is_typed_without_fabricated_revision () =
  with_temp_dir "runtime-assignment-missing" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  match
    Runtime.observe_keeper_assignment ~runtime_config_path:path
      ~keeper_name:"routingtest" ()
  with
  | Error detail -> Alcotest.failf "missing observation failed: %s" detail
  | Ok receipt ->
    (match receipt.Runtime.value with
     | Runtime.Runtime_config_missing ->
       Alcotest.(check bool) "runtime.toml remains absent" false (Sys.file_exists path)
     | Runtime.Runtime_config_present _ ->
       Alcotest.fail "missing runtime config received a fabricated source revision")
;;

let test_runtime_assignment_release_warning_reaches_commit_receipt () =
  with_runtime_file (fun path ->
    let expected =
      match Runtime.observe_keeper_assignment ~runtime_config_path:path
              ~keeper_name:"routingtest" () with
      | Ok receipt -> receipt.value
      | Error detail -> Alcotest.fail detail
    in
    let lock_path = path ^ ".lock" in
    let release_failure =
      { File_lock_eio.lock_path
      ; phase = File_lock_eio.Release_process_lock
      ; cause =
          { File_lock_eio.error = Unix.EIO
          ; operation = "injected_runtime_release_after_commit"
          ; argument = lock_path
          }
      ; cleanup_failure = None
      }
    in
    match
      Runtime.Assignment_for_testing.set_with_release_failure
        ~release_failure
        ~runtime_config_path:path
        ~keeper_name:"routingtest"
        ~runtime_id:(Some "main")
        ~expected
        ()
    with
    | Error _ -> Alcotest.fail "release uncertainty discarded the committed value"
    | Ok locked ->
      Alcotest.(check int) "transaction carries one release warning" 1
        (List.length locked.warnings);
      (match locked.value with
       | Runtime.Assignment_unchanged _ ->
         Alcotest.fail "assignment update unexpectedly became a no-op"
       | Runtime.Assignment_committed { receipt; _ } ->
         Alcotest.(check int) "commit receipt preserves one release warning" 1
           (List.length receipt.lock_warnings)))
;;

let test_runtime_route_writer_updates_default () =
  with_runtime_file (fun path ->
    (match Runtime.set_runtime_default ~runtime_config_path:path ~runtime_id:"gpt" () with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "set_runtime_default failed: %s" msg);
    Alcotest.(check bool)
      "runtime.toml default rewritten"
      true
      (string_contains (Fs_compat.load_file path) "default = \"gpt\"");
    Alcotest.(check string)
      "runtime cache default refreshed"
      "openai.gpt"
      (Runtime.get_default_runtime_id ()))
;;

(* [judges] is whether the selected runtime can judge a completion review.
   verifier_exact dispatches each of its slots as a judge, so setup leaves that
   lane alone when the selection cannot: writing it would provision a judge
   that refuses every review, and a lane with neither transport is a
   publication error (#37179). Every other lane still takes the selection. *)
let check_first_run_lanes path runtime_id ~judges =
  match Runtime_toml.parse_string (read_file path) with
  | Error _ -> Alcotest.fail "first-run configuration must parse"
  | Ok config ->
    Alcotest.(check (option string)) "selected default" (Some runtime_id) config.default_runtime_id;
    List.iter (fun exact_lane ->
      let id = Standalone_lane.to_id exact_lane in
      let is_verifier =
        match exact_lane with
        | Runtime.Verifier -> true
        | Runtime.Librarian | Runtime.Hitl_auto_judge | Runtime.Board_attention
        | Runtime.Candle_appraiser | Runtime.Librarian_memory
        | Runtime.Workspace_memory_curator -> false
      in
      let expected = if is_verifier && not judges then None else Some [ runtime_id ] in
      match
        List.find_opt (fun (lane : Runtime_schema.exact_output_lane_decl) -> String.equal (Runtime_schema.exact_lane_key lane.owner) id)
          config.exact_output_lane_decls,
        expected
      with
      | None, None -> ()
      | Some lane, None ->
        Alcotest.failf
          "%s must not be provisioned for a selection that cannot judge (slots=[%s])"
          id (String.concat ", " lane.slot_ids)
      | None, Some _ -> Alcotest.failf "missing first-run lane %s" id
      | Some lane, Some expected ->
        Alcotest.(check (list string)) (id ^ " slots") expected lane.slot_ids)
      (List.filter
         (function
           | Runtime.Candle_appraiser | Runtime.Librarian_memory
           | Runtime.Workspace_memory_curator -> false
           | Runtime.Librarian | Runtime.Hitl_auto_judge | Runtime.Board_attention
           | Runtime.Verifier -> true)
         Standalone_lane.all);
    List.iter
      (fun (lane, what) ->
         Alcotest.(check bool) (what ^ " is explicitly configured") false
           (List.exists (fun (decl : Runtime_schema.exact_output_lane_decl) ->
              String.equal (Runtime_schema.exact_lane_key decl.owner) (Standalone_lane.to_id lane))
              config.exact_output_lane_decls))
      [ Standalone_lane.Candle_appraiser, "Candle appraisal"
      ; Standalone_lane.Librarian_memory, "The Librarian's Memory lane"
      ; Standalone_lane.Workspace_memory_curator, "The World Memory curator's lane"
      ]
;;

let test_first_run_runtime_binds_supporting_lanes () =
  with_binding_table_file (fun path ->
    (match Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:"openai.gpt" () with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    check_first_run_lanes path "openai.gpt" ~judges:true;
    let before = read_file path in
    (match Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:"missing.runtime" () with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "unknown setup runtime must fail");
    Alcotest.(check string) "failed setup does not change any lane" before (read_file path))
;;

(* A command saving through the running server applies the text edit to the
   server's text (RFC-0482 §3.2); it has to be the edit the local write
   commits, or the two writers disagree. *)
let test_text_edits_are_what_the_writers_commit () =
  with_runtime_file (fun path ->
    let original = read_file path in
    let expected_default =
      match Runtime.runtime_default_text ~runtime_id:"gpt" original with
      | Ok text -> text
      | Error detail -> Alcotest.failf "default: %s" detail
    in
    Alcotest.(check bool) "the default edit changes the text" false
      (String.equal expected_default original);
    (match Runtime.set_runtime_default ~runtime_config_path:path ~runtime_id:"gpt" () with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    Alcotest.(check string) "default" expected_default (read_file path);
    match Runtime.runtime_default_text ~runtime_id:" " (read_file path) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "a blank runtime id is refused")
;;

let test_the_first_run_text_is_what_its_writer_commits () =
  with_binding_table_file (fun path ->
    let current = read_file path in
    let expected_first_run =
      match Runtime.first_run_runtime_text ~runtime_id:"openai.gpt" current with
      | Ok text -> text
      | Error detail -> Alcotest.failf "first run: %s" detail
    in
    Alcotest.(check bool) "the first-run edit changes the text" false
      (String.equal expected_first_run current);
    (match Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:"openai.gpt" () with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    Alcotest.(check string) "first run" expected_first_run (read_file path);
    match Runtime.first_run_runtime_text ~runtime_id:"missing.runtime" current with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "an unknown runtime is refused by the text edit too")
;;

(* A connection an older setup wrote declares no [exact-body-timeout-s], and
   rendering it again yields the same id, so the setup batch keeps its table
   as it is. Selecting it again points the exact lanes at it; setup writes the
   key on that provider instead of leaving a file no save would accept
   (#38779). *)
let runtime_config_without_exact_deadline =
  {|
[runtime]
default = "openai.gpt"

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"

[models.gpt]
api-name = "gpt"
max-context = 64000
tools-support = true
streaming = true

[openai.gpt]
|}
;;

let test_first_run_writes_the_exact_deadline_on_a_provider_without_one () =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) @@ fun () ->
  with_model_catalog_content runtime_route_model_catalog @@ fun () ->
  with_temp_dir "runtime-first-run-exact-deadline" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path runtime_config_without_exact_deadline;
  (match Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:"openai.gpt" () with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "setup must add the missing key, got: %s" detail);
  match Runtime_toml.parse_string (read_file path) with
  | Error _ -> Alcotest.fail "the config setup wrote must parse"
  | Ok config ->
    Alcotest.(check (option (list string))) "setup pointed the Librarian lane at it"
      (Some [ "openai.gpt" ])
      (List.find_map
         (fun (lane : Runtime_schema.exact_output_lane_decl) ->
            if String.equal (Runtime_schema.exact_lane_key lane.owner) (Standalone_lane.to_id Runtime.Librarian)
            then Some lane.slot_ids
            else None)
         config.exact_output_lane_decls);
    (match
       List.find_opt
         (fun (provider : Runtime_schema.provider) -> String.equal provider.id "openai")
         config.providers
     with
     | None -> Alcotest.fail "setup dropped the provider"
     | Some provider ->
       Alcotest.(check (option (float 0.0))) "setup declared the value a new connection gets"
         (Some 1200.0) provider.exact_body_timeout_s)
;;

let codex_binding_table_config =
  {|[providers.codex]
protocol = "codex-app-server"
command = "codex"

[models.codex]
api-name = "gpt-5.6-sol"
max-context = 400000

[codex.codex]
max-concurrent = 2

[runtime]
default = "codex.codex"
|}
;;

let test_first_run_cli_runtime_binds_supporting_lanes () =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) (fun () ->
    with_temp_dir "runtime-cli-first-run" (fun dir ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path codex_binding_table_config;
      (match Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:"codex.codex" () with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      check_first_run_lanes path "codex.codex" ~judges:false;
      (* This is the offline first-run writer. The runtime registry is a
         server-bootstrap publication, not a side effect of saving a file.
         test_verifier_official_client exercises that publication through the
         default selector and a real managed client process. *)
      (match Runtime_exact_output_registry.current () with
       | Error Runtime_exact_output_registry.Registry_not_published -> ()
       | Error error -> Alcotest.fail
           (Runtime_exact_output_registry.publication_error_to_string error)
       | Ok _ -> Alcotest.fail "offline setup unexpectedly published a live registry")))
;;

(* A cli slot runs within the seats its binding declares, and setup does not
   know how many client processes the account takes. An official client with
   no [max-concurrent] becomes the default and is written into no
   exact-output list, so the file setup saves still loads; the operator
   declares the seats and runs setup again. *)
let test_first_run_writes_an_official_client_without_declared_seats_into_no_slot () =
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot) (fun () ->
    with_temp_dir "runtime-cli-first-run-no-seats" (fun dir ->
      let path = Filename.concat dir "runtime.toml" in
      let undeclared =
        String.concat "" (String.split_on_char '\n' codex_binding_table_config
          |> List.filter (fun line -> not (String.equal line "max-concurrent = 2"))
          |> List.map (fun line -> line ^ "\n"))
      in
      write_file path undeclared;
      (match Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:"codex.codex" () with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      match Runtime_toml.parse_string (read_file path) with
      | Error _ -> Alcotest.fail "first-run configuration must parse"
      | Ok config ->
        Alcotest.(check (option string)) "selected default" (Some "codex.codex")
          config.default_runtime_id;
        List.iter
          (fun (lane : Runtime_schema.exact_output_lane_decl) ->
             Alcotest.(check bool)
               (Runtime_schema.exact_lane_key lane.owner ^ " does not list the undeclared client")
               false
               (List.mem "codex.codex" lane.slot_ids))
          config.exact_output_lane_decls))
;;

let test_first_run_fallback_order_and_preservation () =
  with_binding_table_file (fun path ->
    let extra = {|
[providers.codex]
protocol = "codex-app-server"
command = "codex"

[models.codex]
api-name = "gpt-5.6-sol"
max-context = 400000

[codex.codex]

[models.disabled]
api-name = "small"
max-context = 32000

[openai.disabled]
enabled = false
|} in
    write_file path (read_file path ^ extra);
    let select fallbacks = Runtime.set_first_run_runtime ~runtime_config_path:path
      ~runtime_id:"openai.gpt" ~fallback_runtime_ids:fallbacks () in
    let candidates = [ "openai.gpt"; "codex.codex"; "runpod_mtp.qwen" ] in
    (match select [ "codex.codex"; "runpod_mtp.qwen" ] with
     | Ok _ -> () | Error detail -> Alcotest.fail detail);
    check_first_run_lanes path "openai.gpt" ~judges:true;
    (match Runtime.resolve_assignment "openai.gpt" with
     | `Lane lane -> Alcotest.(check (list string)) "mixed transport order" candidates
         (Runtime_lane.ordered_candidates lane)
     | `Missing | `Unavailable _ -> Alcotest.fail "primary lane must resolve");
    Alcotest.(check (option string)) "other Keeper assignment preserved"
      (Some "openai.gpt") (Runtime.runtime_id_for_keeper "routingtest");
    let committed = read_file path in
    List.iter (fun invalid ->
      (match select invalid with
       | Error _ -> () | Ok _ -> Alcotest.fail "invalid fallback accepted");
      Alcotest.(check string) "invalid fallback leaves every config byte unchanged"
        committed (read_file path))
      [ [ "missing.runtime" ]; [ "openai.disabled" ]; [ "openai.gpt" ];
        [ "codex.codex"; "codex.codex" ]; [ "" ]; [ "bad\nvalue" ] ];
    (match select [] with
     | Ok _ -> () | Error detail -> Alcotest.fail detail);
    match Runtime.resolve_assignment "openai.gpt" with
    | `Lane lane -> Alcotest.(check (list string)) "reselection removes stale fallbacks"
        [ "openai.gpt" ] (Runtime_lane.ordered_candidates lane)
    | `Missing | `Unavailable _ -> Alcotest.fail "reselected primary lane must resolve")
;;

let test_first_run_preserves_keeper_assignments () =
  with_binding_table_file (fun path ->
    write_file path (Runtime_config_text.edit_runtime_assignment_text (read_file path)
      ~keeper_name:"imp" ~runtime_id:(Some "runpod_mtp.qwen") |> Result.get_ok);
    (match Runtime.set_first_run_runtime ~runtime_config_path:path
             ~runtime_id:"openai.gpt" ~fallback_runtime_ids:[ "runpod_mtp.qwen" ] () with
     | Ok _ -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check (option string)) "a Keeper's own assignment is preserved"
      (Some "runpod_mtp.qwen") (Runtime.runtime_id_for_keeper "imp");
    Alcotest.(check (option string)) "unrelated Keeper assignment preserved"
      (Some "openai.gpt") (Runtime.runtime_id_for_keeper "routingtest"))
;;

let test_runtime_route_writer_rejects_unknown_default_without_write () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match Runtime.set_runtime_default ~runtime_config_path:path ~runtime_id:"missing.runtime" () with
     | Ok _receipt -> Alcotest.fail "expected unknown default runtime to fail"
     | Error msg ->
       Alcotest.(check bool)
         "error mentions unresolved default"
         true
         (string_contains msg "missing.runtime"));
    Alcotest.(check string)
      "runtime.toml unchanged after validation failure"
      before
      (Fs_compat.load_file path);
    Alcotest.(check string)
      "runtime cache unchanged"
      "runpod_mtp.qwen"
      (Runtime.get_default_runtime_id ()))
;;

(* The Runtime screen's failover picker names the lane under the cursor, and
   those names are runtime ids. Before this writer existed the picker had
   nowhere to post: the route parser admitted only "default" and
   "media_failover", so every pick came back "unknown runtime routing lane". *)
(* A lane created under a name of its own takes a keeper assignment, and while
   one names it the lane cannot be removed: the assignment would otherwise point
   at nothing and the next load would fail. Once no keeper names it, removal
   takes the table out of the file and the resolver forgets it. *)
let find_lane id =
  List.find_opt (fun (lane : Runtime_lane.t) -> String.equal lane.id id) (Runtime.lanes ())
;;

let test_a_created_lane_is_assigned_then_removed () =
  with_binding_table_file (fun path ->
    let ok label = function
      | Ok _ -> ()
      | Error msg -> Alcotest.failf "%s: %s" label msg
    in
    Runtime.create_runtime_lane ~runtime_config_path:path ~lane_id:"coding"
      ~runtime_ids:[ "openai.gpt"; "runpod_mtp.qwen" ] ()
    |> ok "create";
    (match find_lane "coding" with
     | None -> Alcotest.fail "the created lane does not resolve"
     | Some lane ->
       Alcotest.(check (list string)) "the created lane walks what it was given"
         [ "openai.gpt"; "runpod_mtp.qwen" ] (Runtime_lane.ordered_candidates lane));
    (match
       Runtime.create_runtime_lane ~runtime_config_path:path ~lane_id:"coding"
         ~runtime_ids:[ "openai.gpt" ] ()
     with
     | Ok _ -> Alcotest.fail "a second create replaced an existing lane"
     | Error _ -> ());
    Runtime.set_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name:"routingtest"
      ~runtime_id:"coding" ()
    |> ok "assign the lane";
    Alcotest.(check (option string)) "the keeper is assigned the lane"
      (Some "coding") (Runtime.runtime_id_for_keeper "routingtest");
    (match Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"coding" () with
     | Ok _ -> Alcotest.fail "an assigned lane was removed"
     | Error msg ->
       Alcotest.(check bool) "the refusal names the keeper" true
         (string_contains msg "routingtest"));
    Runtime.set_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name:"routingtest"
      ~runtime_id:"openai.gpt" ()
    |> ok "assign a runtime";
    Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"coding" ()
    |> ok "remove";
    Alcotest.(check bool) "the table left the file" false
      (string_contains (Fs_compat.load_file path) "[runtime.lanes.coding]");
    Alcotest.(check bool) "the resolver forgot the lane" true
      (Option.is_none (find_lane "coding"));
    match Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"coding" () with
    | Ok _ -> Alcotest.fail "removing an undeclared lane reported success"
    | Error _ -> ())
;;

(* A provider the operator turned off ([enabled = false]) is left out of the
   lanes that name it, and each lane walks the candidates that still run. A lane
   left with none is refused, naming the provider, as a typo would be. *)
let turned_off_provider_config ~lanes =
  String.trim binding_table_config
  ^ {|

[providers.spare]
enabled = false
display-name = "Spare"
protocol = "openai-compatible-http"
endpoint = "https://spare.example/v1"
exact-body-timeout-s = 120.0

[spare.small]
max-concurrent = 1
|}
  ^ lanes
;;

let load_turned_off_provider_config ~lanes f =
  with_model_catalog_content runtime_route_model_catalog @@ fun () ->
  with_temp_dir "runtime-turned-off-candidate" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path (turned_off_provider_config ~lanes);
  f path (Runtime.load_list ~config_path:path)
;;

let test_a_lane_walks_without_a_turned_off_candidate () =
  load_turned_off_provider_config
    ~lanes:"\n[runtime.lanes.coding]\ncandidates = [\"spare.small\", \"openai.gpt\"]\n"
  @@ fun path -> function
  | Ok (_, _, _, _, lanes) ->
    (match
       List.find_opt (fun (lane : Runtime_lane.t) -> String.equal lane.id "coding") lanes
     with
     | Some lane ->
       Alcotest.(check (list string)) "the lane walks what still runs" [ "openai.gpt" ]
         (Runtime_lane.ordered_candidates lane)
     | None -> Alcotest.fail "the lane did not load")
  | Error failure ->
    Alcotest.failf "a lane naming a turned-off provider was refused: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
;;

let test_a_lane_of_turned_off_candidates_only_is_refused () =
  load_turned_off_provider_config
    ~lanes:"\n[runtime.lanes.solo]\ncandidates = [\"spare.small\"]\n"
  @@ fun path -> function
  | Error (Runtime_config_error.Lane_candidate_unresolved { lane_id; resolution }) ->
    Alcotest.(check string) "the refused lane" "solo" lane_id;
    Alcotest.(check bool) "the refusal names the turned-off provider" true
      (resolution.Runtime_config_error.declared_drop = Some (Runtime_config_error.Provider_disabled "spare"))
  | Error failure ->
    Alcotest.failf "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> Alcotest.fail "a lane with no candidate that runs loaded"
;;

let lane_write_ok label = function
  | Ok _ -> ()
  | Error msg -> Alcotest.failf "%s: %s" label msg
;;

(* A refused write names what refused it, and leaves the file as it was. *)
let lane_write_refused label ~path ~names result =
  let before = Fs_compat.load_file path in
  (match result () with
   | Ok _ -> Alcotest.failf "%s: the write went through" label
   | Error msg ->
     List.iter
       (fun needle ->
          if not (string_contains msg needle)
          then Alcotest.failf "%s: %S does not name %S" label msg needle)
       names);
  Alcotest.(check string) (label ^ ": the file is unchanged") before
    (Fs_compat.load_file path)
;;

(* Every keeper without an assignment walks [runtime].default, and a lane of
   that id is read before the runtime. Removing it would move all of them onto
   the bare runtime with nothing in the refusal to say so. *)
let test_a_lane_the_default_walks_is_not_removed () =
  with_binding_table_file (fun path ->
    set_runtime_lane_candidates ~runtime_config_path:path
      ~lane_id:"runpod_mtp.qwen" ~runtime_ids:[ "runpod_mtp.qwen"; "openai.gpt" ] ()
    |> lane_write_ok "write the default's lane";
    lane_write_refused "remove" ~path ~names:[ "[runtime].default" ] (fun () ->
      Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"runpod_mtp.qwen" ()))
;;

(* A lane named after a runtime takes that runtime over for every keeper that
   names it, which is the shape [set_first_run_runtime] writes at install and
   the one [set_runtime_lane_candidates] has always produced. [create] used to
   be the only writer refusing it. *)
let test_a_new_lane_under_a_runtime_id_is_declared () =
  with_binding_table_file (fun path ->
    lane_write_ok "create under a runtime id"
      (Runtime.create_runtime_lane ~runtime_config_path:path ~lane_id:"openai.small"
         ~runtime_ids:[ "openai.small"; "openai.gpt" ] ());
    match find_lane "openai.small" with
    | None -> Alcotest.fail "the lane was not declared"
    | Some lane -> (
      Alcotest.(check (list string))
        "the lane shadows the runtime with its own candidates"
        [ "openai.small"; "openai.gpt" ]
        (Runtime_lane.ordered_candidates lane);
      (* The point of allowing it: a keeper that names the runtime now walks
         the lane, which is what [resolve_assignment] reads first. *)
      (match Runtime.resolve_assignment "openai.small" with
       | `Lane resolved ->
         Alcotest.(check (list string))
           "the assignment resolves through the lane"
           [ "openai.small"; "openai.gpt" ]
           (Runtime_lane.ordered_candidates resolved)
       | `Missing | `Unavailable _ ->
         Alcotest.fail "the runtime id no longer resolves")))
;;

(* A lane is a table of its own, and no header can extend a [runtime] written
   as a closed inline table. *)
let test_a_lane_is_not_created_under_an_inline_runtime_table () =
  with_runtime_text
    ("runtime = { default = \"runpod_mtp.qwen\" }\n" ^ binding_tables)
    (fun path ->
       lane_write_refused "create a lane" ~path ~names:[ "inline table" ] (fun () ->
         Runtime.create_runtime_lane ~runtime_config_path:path ~lane_id:"coding"
           ~runtime_ids:[ "openai.gpt" ] ());
       check_no_table_is_defined_twice "the file a strict reader gets" path)
;;

(* A lane written inline has no header for the line editor to remove. With no
   final newline, comparing the edited text with the input used to call that a
   removal, and the lane stayed. *)
let test_an_inline_lane_is_not_reported_removed () =
  with_binding_table_file (fun path ->
    write_file path
      (String.trim binding_table_config
       ^ "\n\n[runtime.lanes]\ncoding = { candidates = [\"openai.gpt\"] }");
    lane_write_refused "remove" ~path ~names:[ "not written as its own" ] (fun () ->
      Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"coding" ()))
;;

(* An inline exact-output lane still has no structural header even if a
   multiline string contains the header text on its own line. *)
let test_an_inline_exact_lane_with_multiline_string_lookalike_is_refused () =
  with_runtime_file (fun path ->
    write_file path
      (String.trim runtime_config
       ^ "\n\n[turn]\n\
          wake_prompt = \"\"\"\n\
          [runtime.exact_output_lanes.verifier_exact]\n\
          \"\"\"\n\n\
          [runtime.exact_output_lanes]\n\
          verifier_exact = { slots = [\"openai.gpt\"] }\n");
    lane_write_refused "edit inline exact lane" ~path
      ~names:[ "not written as its own [runtime.exact_output_lanes.verifier_exact] table" ]
      (fun () ->
         Runtime.set_exact_output_lane_slots ~runtime_config_path:path
           ~lane:Runtime.Verifier ~slots:[ "openai.small" ] ()))
;;

(* Judgement admits a verifier_exact slot as a direct runtime
   ([Runtime.verifier_exact_slot_admission]) and dispatches that id alone. A
   slot naming an order that is no runtime used to load and then fail at every
   judgement; the load refuses it now. *)
let test_a_verifier_slot_naming_a_lane_is_refused () =
  with_runtime_file (fun path ->
    lane_write_refused "name an order in a verifier slot" ~path
      ~names:[ {|[runtime.exact_output_lanes.verifier_exact].slots entry "gpt"|} ]
      (fun () ->
         Runtime.set_exact_output_lane_slots ~runtime_config_path:path
           ~lane:Runtime.Verifier ~slots:[ "gpt" ] ()))
;;

let test_lane_candidates_create_the_lane_table () =
  with_binding_table_file (fun path ->
    (match
       set_runtime_lane_candidates
         ~runtime_config_path:path
         ~lane_id:"openai.gpt"
         ~runtime_ids:[ "openai.gpt"; "runpod_mtp.qwen" ]
         ()
     with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "set_runtime_lane_candidates failed: %s" msg);
    let written = Fs_compat.load_file path in
    Alcotest.(check bool)
      "the dotted id is quoted, which is the header the file already uses"
      true
      (string_contains written {|[runtime.lanes."openai.gpt"]|});
    Alcotest.(check bool)
      "both candidates are written in order"
      true
      (string_contains written {|"openai.gpt"|}
       && string_contains written {|"runpod_mtp.qwen"|});
    match Runtime.resolve_assignment "openai.gpt" with
    | `Missing | `Unavailable _ -> Alcotest.fail "the lane disappeared after being written"
    | `Lane lane ->
      Alcotest.(check (list string))
        "the resolver reads back the failover order it was given"
        [ "openai.gpt"; "runpod_mtp.qwen" ]
        (Runtime_lane.ordered_candidates lane))
;;

let test_lane_candidates_replace_rather_than_append () =
  with_binding_table_file (fun path ->
    let write ids =
      match
        set_runtime_lane_candidates
          ~runtime_config_path:path
          ~lane_id:"openai.gpt"
          ~runtime_ids:ids
          ()
      with
      | Ok _ -> ()
      | Error msg -> Alcotest.failf "write failed: %s" msg
    in
    write [ "openai.gpt"; "runpod_mtp.qwen" ];
    write [ "openai.gpt" ];
    let written = Fs_compat.load_file path in
    let headers =
      String.split_on_char '\n' written
      |> List.filter (fun l ->
        String.equal (String.trim l) {|[runtime.lanes."openai.gpt"]|})
    in
    Alcotest.(check int) "one lane table, not two" 1 (List.length headers);
    match Runtime.resolve_assignment "openai.gpt" with
    | `Missing | `Unavailable _ -> Alcotest.fail "the lane disappeared"
    | `Lane lane ->
      Alcotest.(check (list string))
        "the second write replaced the first"
        [ "openai.gpt" ]
        (Runtime_lane.ordered_candidates lane))
;;

let test_lane_set_revision_refuses_an_intervening_write () =
  with_binding_table_file (fun path ->
    let revision () =
      match Runtime.load_config_observation ~runtime_config_path:path () with
      | Ok observed -> Runtime.config_source_revision_to_string observed.source_revision
      | Error detail -> Alcotest.fail detail
    in
    let first_revision = revision () in
    let write expected ids =
      Runtime.set_runtime_lane_candidates ~runtime_config_path:path
        ~expected_source_revision:expected ~lane_id:"coding" ~runtime_ids:ids ()
    in
    (match write first_revision [ "openai.gpt" ] with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Runtime.lane_set_error_to_string error));
    let after_first = Fs_compat.load_file path in
    (match write first_revision [ "openai.small" ] with
     | Ok _ -> Alcotest.fail "stale whole-order write overwrote another writer"
     | Error (Runtime.Lane_set_revision_conflict { expected; observed }) ->
       Alcotest.(check string) "expected revision" first_revision expected;
       Alcotest.(check string) "observed revision" (revision ()) observed
     | Error (Runtime.Lane_set_invalid detail) ->
       Alcotest.failf "stale source revision was not a conflict: %s" detail);
    Alcotest.(check string) "stale write leaves the file intact" after_first
      (Fs_compat.load_file path);
    (match write (revision ()) [ "openai.small" ] with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Runtime.lane_set_error_to_string error));
    let lane_id = "unassigned-remove-check" in
    (match Runtime.create_runtime_lane ~runtime_config_path:path ~lane_id
             ~runtime_ids:[ "openai.gpt" ] () with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    let selected_revision = revision () in
    (match write selected_revision [ "openai.gpt" ] with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Runtime.lane_set_error_to_string error));
    let latest_revision = revision () in
    let latest_source = Fs_compat.load_file path in
    let remove expected_source_revision =
      Runtime.remove_runtime_lane_if_revision ~runtime_config_path:path
        ~expected_source_revision ~lane_id ()
    in
    (match remove selected_revision with
     | Error (Runtime.Lane_set_revision_conflict { expected; observed }) ->
       Alcotest.(check string) "stale delete expected revision" selected_revision expected;
       Alcotest.(check string) "stale delete observed revision" latest_revision observed
     | Error (Runtime.Lane_set_invalid message) -> Alcotest.fail message
     | Ok _ -> Alcotest.fail "stale delete wrote the file");
    Alcotest.(check string) "stale delete preserves intervening source" latest_source
      (Fs_compat.load_file path);
    (match remove latest_revision with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Runtime.lane_set_error_to_string error)))
;;

(* The routing API's exact/ prefix names [runtime.exact_output_lanes.<name>]
   walk orders; the writer is the same SSOT path the conversation-lane picker
   uses, so the Runtime screen can edit both lane kinds the same way. *)
let test_exact_lane_slots_writer () =
  with_runtime_file (fun path ->
    (match
       Runtime.set_exact_output_lane_slots
         ~runtime_config_path:path
         ~lane:Runtime.Verifier
         ~slots:[ "openai.gpt"; "runpod_mtp.qwen" ]
         ()
     with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "set_exact_output_lane_slots failed: %s" msg);
    let written = Fs_compat.load_file path in
    Alcotest.(check bool)
      "the exact-output lane table header is written"
      true
      (string_contains written {|[runtime.exact_output_lanes.verifier_exact]|});
    Alcotest.(check bool)
      "both slots are written in order"
      true
      (string_contains written {|"openai.gpt"|}
       && string_contains written {|"runpod_mtp.qwen"|});
    let headers =
      String.split_on_char '\n' written
      |> List.filter (fun l ->
        String.equal (String.trim l) {|[runtime.exact_output_lanes.verifier_exact]|})
    in
    Alcotest.(check int) "one exact lane table, not two" 1 (List.length headers);
    match
      Runtime.set_exact_output_lane_slots
        ~runtime_config_path:path
        ~lane:Runtime.Verifier
        ~slots:[]
        ()
    with
    | Ok _ -> Alcotest.fail "empty slots must not be written"
    | Error msg ->
      Alcotest.(check bool)
        "the refusal names the empty-slot rule"
        true
        (string_contains msg "at least one slot"))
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

(* The base file, loaded, with the official clients and [lane] written after
   it, as [test_first_run_fallback_order_and_preservation] extends it: the lane
   writers read the file and validate the whole text they commit. *)
let with_official_client_runtime_file ?lane f =
  with_runtime_file (fun path ->
    write_file path
      (String.concat "\n\n"
         ([ String.trim (read_file path); String.trim official_client_tables ]
          @ Option.to_list lane));
    f path)
;;

(* The slots the file declares for an exact lane, read by the parser the
   server loads it with. *)
let exact_lane_slots path lane =
  match Runtime_toml.parse_string (Fs_compat.load_file path) with
  | Error _ -> Alcotest.failf "the written %s does not parse" path
  | Ok config ->
    (match
       List.find_opt
         (fun (decl : Runtime_schema.exact_output_lane_decl) -> String.equal (Runtime_schema.exact_lane_key decl.owner) lane)
         config.Runtime_schema.exact_output_lane_decls
     with
     | Some decl -> decl.slot_ids
     | None -> Alcotest.failf "the file declares no exact lane %s" lane)
;;

(* An exact lane lists only the slots the registry admitted, so a pick that
   rewrote the whole order from that list deleted every declared slot the
   registry dropped. [append] reads the declaration under the write lock and
   adds to its end. The default of this file is no order, so nothing answers a
   lane it does not declare. *)
let test_an_exact_slot_append_keeps_the_declared_order () =
  with_binding_table_file (fun path ->
    Runtime.set_exact_output_lane_slots ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slots:[ "openai.small"; "openai.gpt" ] ()
    |> lane_write_ok "declare the lane";
    Runtime.append_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ()
    |> lane_write_ok "append a slot";
    Alcotest.(check (list string)) "the declared slots stay in front, in order"
      [ "openai.small"; "openai.gpt"; "runpod_mtp.qwen" ]
      (exact_lane_slots path "board_attention_exact");
    lane_write_refused "append a declared slot" ~path
      ~names:[ "runpod_mtp.qwen is already a slot of board_attention_exact" ]
      (fun () ->
         Runtime.append_exact_output_lane_slot ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ());
    Runtime.append_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Hitl_auto_judge ~slot:"openai.gpt" ()
    |> lane_write_ok "append to an undeclared lane";
    Alcotest.(check (list string)) "an undeclared lane starts with the slot"
      [ "openai.gpt" ] (exact_lane_slots path "hitl_auto_judge"))
;;

let test_an_exact_slot_append_reads_after_lock_admission () =
  Eio_main.run @@ fun _env ->
  with_official_client_runtime_file (fun path ->
    let original = read_file path in
    Runtime.set_exact_output_lane_slots ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slots:["openai.small"; "openai.gpt"] ()
    |> lane_write_ok "declare the original order";
    Eio.Switch.run @@ fun sw ->
    let completed, publish_completed = Eio.Promise.create () in
    let lock_path = path ^ ".lock" in
    let rec await_waiter () =
      if File_lock_eio.For_testing.holders_and_waiters ~lock_path >= 2 then ()
      else match Eio.Promise.peek completed with
        | Some _ -> Alcotest.fail "the append bypassed the held configuration lock"
        | None -> Eio.Fiber.yield (); await_waiter ()
    in
    Runtime.with_config_lock ~runtime_config_path:path (fun () ->
      Eio.Fiber.fork ~sw (fun () ->
        Eio.Promise.resolve publish_completed
          (Runtime.append_exact_output_lane_slot ~runtime_config_path:path
             ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ()));
      await_waiter ();
      (* The prior writer changes the file after the append is waiting. The
         published runtime view still holds the old order at this point. *)
      let intervening = original
          ^ "\n[runtime.exact_output_lanes.board_attention_exact]\n\
             slots = [\"openai.small\", \"codex.codex\", \"openai.gpt\"]\n" in
      write_file path intervening;
      Ok ())
    |> lane_write_ok "the preceding writer releases its committed declaration";
    Eio.Promise.await completed |> lane_write_ok "the waiting append commits";
    Alcotest.(check (list string)) "the append keeps the latest declaration and its order"
      ["openai.small"; "codex.codex"; "openai.gpt"; "runpod_mtp.qwen"]
      (exact_lane_slots path "board_attention_exact"))
;;

(* A lane's name is its routing key, so a rename is the table header and every
   reference to it -- assignments, and [runtime].default when it names the lane
   -- in the one write. A file written with a reference missed would route
   those keepers to a lane that is no longer declared. *)
let test_a_rename_carries_the_references_with_it () =
  with_binding_table_file (fun path ->
    set_runtime_lane_candidates ~runtime_config_path:path
      ~lane_id:"coding" ~runtime_ids:[ "openai.gpt"; "openai.small" ] ()
    |> lane_write_ok "declare the lane";
    Runtime.set_runtime_id_for_keeper ~runtime_config_path:path
      ~keeper_name:"routingtest" ~runtime_id:"coding" ()
    |> lane_write_ok "route a keeper through it";
    Runtime.rename_runtime_lane ~runtime_config_path:path ~lane_id:"coding"
      ~new_lane_id:"pairing" ()
    |> lane_write_ok "rename it";
    let text = Fs_compat.load_file path in
    Alcotest.(check bool) "the table took the new name" true
      (String_util.contains_substring text "[runtime.lanes.pairing]");
    Alcotest.(check bool) "the old table is gone" false
      (String_util.contains_substring text "[runtime.lanes.coding]");
    Alcotest.(check bool) "no reference is left on the old name" false
      (String_util.contains_substring text "\"coding\"");
    Alcotest.(check (option (list string))) "the candidates came with it"
      (Some [ "openai.gpt"; "openai.small" ])
      (Option.map Runtime_lane.ordered_candidates (find_lane "pairing"));
    Alcotest.(check (option string)) "the keeper routes to the new name"
      (Some "pairing") (Runtime.runtime_id_for_keeper "routingtest");
    (* The reference the rename rewrote is the one [remove] refuses on, so
       reading it back through that refusal proves both ends moved. *)
    lane_write_refused "remove the renamed lane" ~path
      ~names:[ "lane \"pairing\" is in use by" ]
      (fun () ->
         Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"pairing" ()))
;;

(* The name the rename takes has to be free, and the lane it renames has to be
   a table this editor wrote. *)
let test_a_rename_refuses_a_name_in_use_and_an_absent_table () =
  with_binding_table_file (fun path ->
    set_runtime_lane_candidates ~runtime_config_path:path
      ~lane_id:"coding" ~runtime_ids:[ "openai.gpt" ] ()
    |> lane_write_ok "declare one";
    set_runtime_lane_candidates ~runtime_config_path:path
      ~lane_id:"pairing" ~runtime_ids:[ "openai.small" ] ()
    |> lane_write_ok "declare another";
    lane_write_refused "rename onto a declared lane" ~path
      ~names:[ "lane \"pairing\" already exists" ]
      (fun () ->
         Runtime.rename_runtime_lane ~runtime_config_path:path ~lane_id:"coding"
           ~new_lane_id:"pairing" ());
    lane_write_refused "rename a lane the file does not declare" ~path
      ~names:[ "lane \"absent\" is not declared in [runtime.lanes]" ]
      (fun () ->
         Runtime.rename_runtime_lane ~runtime_config_path:path ~lane_id:"absent"
           ~new_lane_id:"present" ());
    lane_write_refused "rename to the name it has" ~path
      ~names:[ "already has that name" ]
      (fun () ->
         Runtime.rename_runtime_lane ~runtime_config_path:path ~lane_id:"coding"
           ~new_lane_id:"coding" ());
    ())
;;

(* [\[runtime\].default] holds a route, so the rename takes it with the rest.
   While the entry resolved against runtimes alone, a lane the default reached
   had to carry that runtime's own id and could not be renamed at all. *)
let test_a_rename_carries_the_default_route_too () =
  with_binding_table_file (fun path ->
    set_runtime_lane_candidates ~runtime_config_path:path
      ~lane_id:"runpod_mtp.qwen" ~runtime_ids:[ "runpod_mtp.qwen"; "openai.gpt" ] ()
    |> lane_write_ok "declare the lane the default reaches";
    Runtime.rename_runtime_lane ~runtime_config_path:path
      ~lane_id:"runpod_mtp.qwen" ~new_lane_id:"primary" ()
    |> lane_write_ok "rename it";
    Alcotest.(check string) "the default follows the lane" "primary"
      (Runtime.get_default_route ());
    Alcotest.(check string) "and still enters on the lane's head" "runpod_mtp.qwen"
      (Runtime.get_default_runtime_id ());
    (* A keeper with no assignment walks the renamed lane, candidates and all. *)
    match Runtime.resolve_assignment (Runtime.get_default_route ()) with
    | `Lane lane ->
      Alcotest.(check (list string)) "the default walks the lane"
        [ "runpod_mtp.qwen"; "openai.gpt" ]
        (Runtime_lane.ordered_candidates lane)
    | `Missing | `Unavailable _ -> Alcotest.fail "the renamed default resolves to nothing")
;;

(* An order of two steps, both of the [openai] account. *)
let coding_order =
  {|
[runtime.orders.coding]
steps = [{ service = "openai", model = "gpt" }, { service = "openai", model = "small" }]
|}
;;

(* The default names an order, and the runtime it enters on is another fact. *)
let test_the_default_names_an_order () =
  with_runtime_text (runtime_config ^ coding_order) (fun path ->
    Runtime.set_runtime_default ~runtime_config_path:path ~runtime_id:"coding" ()
    |> lane_write_ok "point the default at it";
    Alcotest.(check string) "the route is the order" "coding" (Runtime.get_default_route ());
    Alcotest.(check string) "the runtime it enters on is the order's head" "openai.gpt"
      (Runtime.get_default_runtime_id ());
    let projection = Server_dashboard_runtime_resolved_json.build
        ~generated_at_iso:"2026-10-02T00:00:00Z"
        ~config:(Workspace.default_config (Filename.dirname path)) in
    Alcotest.(check string) "resolved document keeps the configured route"
      "coding" (projection |> J.member "default_route" |> J.to_string);
    Alcotest.(check string) "resolved document names its separate entry runtime"
      "openai.gpt" (projection |> J.member "default_runtime" |> J.member "id" |> J.to_string))
;;

let test_the_lane_the_default_names_is_not_removed () =
  with_binding_table_file (fun path ->
    set_runtime_lane_candidates ~runtime_config_path:path
      ~lane_id:"coding" ~runtime_ids:[ "openai.gpt"; "openai.small" ] ()
    |> lane_write_ok "declare a lane with its own name";
    Runtime.set_runtime_default ~runtime_config_path:path ~runtime_id:"coding" ()
    |> lane_write_ok "point the default at it";
    lane_write_refused "remove the lane the default names" ~path
      ~names:[ "[runtime].default" ]
      (fun () ->
         Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"coding" ()))
;;

(* [drop] and [move] read the same declaration under the same lock, for the
   same reason: the caller sees the admitted slots and an order rebuilt from
   them would delete the rest. Each names one slot and the file's order
   decides where it goes. *)
let test_exact_candidate_replacement_and_first_preserve_other_slots () =
  with_official_client_runtime_file (fun path ->
    Runtime.set_exact_output_lane_slots ~runtime_config_path:path
      ~lane:Runtime.Board_attention
      ~slots:["codex.codex"; "openai.gpt"; "runpod_mtp.qwen"] ()
    |> lane_write_ok "declare candidates of both kinds";
    Runtime.replace_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:" openai.gpt " ~replacement:"openai.small" ()
    |> lane_write_ok "replace at the existing position";
    Alcotest.(check (list string)) "the other candidates remain"
      ["codex.codex"; "openai.small"; "runpod_mtp.qwen"]
      (exact_lane_slots path "board_attention_exact");
    Runtime.move_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ~move:Runtime.Move_slot_first ()
    |> lane_write_ok "make the selected candidate first";
    Alcotest.(check (list string)) "remaining candidates retain their relative order"
      ["runpod_mtp.qwen"; "codex.codex"; "openai.small"]
      (exact_lane_slots path "board_attention_exact");
    lane_write_refused "refuse promoting an already first candidate" ~path
      ~names:["already first"]
      (fun () -> Runtime.move_exact_output_lane_slot ~runtime_config_path:path
        ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ~move:Runtime.Move_slot_first ());
    lane_write_refused "reject a duplicate replacement" ~path ~names:["already declared"]
      (fun () -> Runtime.replace_exact_output_lane_slot ~runtime_config_path:path
        ~lane:Runtime.Board_attention ~slot:"openai.small" ~replacement:"runpod_mtp.qwen" ()))
;;

let test_an_exact_slot_drop_and_move_read_the_declaration () =
  with_runtime_file (fun path ->
    Runtime.set_exact_output_lane_slots ~runtime_config_path:path
      ~lane:Runtime.Board_attention
      ~slots:[ "openai.small"; "openai.gpt"; "runpod_mtp.qwen" ] ()
    |> lane_write_ok "declare the lane";
    Runtime.move_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen"
      ~move:Runtime.Move_slot_up ()
    |> lane_write_ok "move a slot up";
    Alcotest.(check (list string)) "the slot swapped with the one above it"
      [ "openai.small"; "runpod_mtp.qwen"; "openai.gpt" ]
      (exact_lane_slots path "board_attention_exact");
    Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:"openai.small" ()
    |> lane_write_ok "drop the head";
    Alcotest.(check (list string)) "the rest keep their order"
      [ "runpod_mtp.qwen"; "openai.gpt" ]
      (exact_lane_slots path "board_attention_exact");
    lane_write_refused "move past the head" ~path
      ~names:[ "runpod_mtp.qwen is already first in board_attention_exact" ]
      (fun () ->
         Runtime.move_exact_output_lane_slot ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen"
           ~move:Runtime.Move_slot_up ());
    lane_write_refused "drop a slot the lane does not declare" ~path
      ~names:[ "is not a slot of board_attention_exact"; "runpod_mtp.qwen, openai.gpt" ]
      (fun () ->
         Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slot:"openai.small" ());
    Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:"openai.gpt" ()
    |> lane_write_ok "drop down to one";
    (* A lane that resolves to nothing fails the boot fail-closed, so the last
       slot stays; removing the lane is the other edit. *)
    lane_write_refused "drop the last slot" ~path
      ~names:[ "is the last slot of board_attention_exact" ]
      (fun () ->
         Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ()))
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


(* An exact lane writes every slot in one list, and the runtime table says
   which kind each is, so an append puts an official client at the end like
   any other slot and a set may name both kinds in any order. *)
let test_an_exact_append_puts_either_kind_at_the_end () =
  with_official_client_runtime_file
    ~lane:"[runtime.exact_output_lanes.board_attention_exact]\nslots = [\"openai.small\"]"
    (fun path ->
       Runtime.append_exact_output_lane_slot ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slot:"codex.codex" ()
       |> lane_write_ok "append an official client";
       Runtime.append_exact_output_lane_slot ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slot:"openai.gpt" ()
       |> lane_write_ok "append an HTTP runtime";
       Alcotest.(check (list string)) "both kinds join the one list at its end"
         [ "openai.small"; "codex.codex"; "openai.gpt" ]
         (exact_lane_slots path "board_attention_exact");
       Runtime.set_exact_output_lane_slots ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slots:[ "codex.mini"; "openai.gpt" ] ()
       |> lane_write_ok "set a CLI slot ahead of an HTTP slot";
       Alcotest.(check (list string)) "the set order is the file order"
         [ "codex.mini"; "openai.gpt" ]
         (exact_lane_slots path "board_attention_exact");
       Alcotest.(check bool) "no cli_slots key is written" false
         (string_contains (read_file path) "cli_slots"))
;;

let test_an_exact_replacement_may_cross_kinds () =
  with_official_client_runtime_file
    ~lane:"[runtime.exact_output_lanes.board_attention_exact]\n\
         slots = [\"openai.small\", \"openai.gpt\", \"codex.codex\"]\n\
         enabled = true\nthinking = false\nmax_output_tokens = 512\n"
    (fun path ->
      let declaration () =
        match Runtime_toml.parse_string (read_file path) with
        | Error _ -> Alcotest.fail "replacement fixture must parse"
        | Ok config ->
          match List.find_opt (fun (lane : Runtime_schema.exact_output_lane_decl) ->
              (Runtime_schema.exact_lane_key lane.owner) = "board_attention_exact") config.exact_output_lane_decls with
          | Some lane -> lane
          | None -> Alcotest.fail "replacement lost the declared exact lane"
      in
      let before = declaration () in
      Runtime.replace_exact_output_lane_slot ~runtime_config_path:path
        ~lane:Runtime.Board_attention ~slot:" codex.codex " ~replacement:" codex.mini " ()
      |> lane_write_ok "replace a CLI slot at its position";
      Alcotest.(check bool) "replacement keeps every other slot and lane field" true
        (declaration ()
         = { before with slot_ids = [ "openai.small"; "openai.gpt"; "codex.mini" ] });
      Runtime.replace_exact_output_lane_slot ~runtime_config_path:path
        ~lane:Runtime.Board_attention ~slot:"codex.mini" ~replacement:"runpod_mtp.qwen" ()
      |> lane_write_ok "a replacement may cross kinds";
      Alcotest.(check (list string)) "the HTTP slot took the CLI slot's place"
        [ "openai.small"; "openai.gpt"; "runpod_mtp.qwen" ]
        (exact_lane_slots path "board_attention_exact");
      lane_write_refused "a replacement cannot duplicate its own declaration" ~path
        ~names:["openai.gpt is already declared"] (fun () ->
          Runtime.replace_exact_output_lane_slot ~runtime_config_path:path
            ~lane:Runtime.Board_attention ~slot:"runpod_mtp.qwen" ~replacement:"openai.gpt" ());
      lane_write_refused "an original the lane does not declare is named as absent" ~path
        ~names:["absent is not a slot of board_attention_exact"] (fun () ->
          Runtime.replace_exact_output_lane_slot ~runtime_config_path:path
            ~lane:Runtime.Board_attention ~slot:"absent" ~replacement:"codex.codex" ()))
;;

let test_candle_appraiser_is_explicitly_configured_with_both_transports () =
  with_official_client_runtime_file (fun path ->
    let lane = Standalone_lane.Candle_appraiser in
    let lane_id = Standalone_lane.to_id lane in
    Alcotest.(check bool) "appraisal does not block startup when absent" true
      (Standalone_lane.obligation lane = Standalone_lane.Optional);
    Runtime.set_exact_output_lane_slots ~runtime_config_path:path
      ~lane ~slots:[ "openai.gpt" ] ()
    |> lane_write_ok "configure Candle HTTP slot";
    Runtime.append_exact_output_lane_slot ~runtime_config_path:path
      ~lane ~slot:"codex.codex" ()
    |> lane_write_ok "append Candle CLI fallback";
    Alcotest.(check (list string)) "appraisal order survives the save"
      [ "openai.gpt"; "codex.codex" ] (exact_lane_slots path lane_id))
;;

(* An official client's append to an undeclared lane creates the lane with
   that one slot, written under [slots] like any other. The default is no order,
   so nothing answers the lane before. *)
let test_a_cli_append_to_an_undeclared_lane_writes_slots () =
  with_binding_table_file (fun path ->
    write_file path (String.trim (read_file path) ^ "\n\n" ^ official_client_tables);
    Runtime.append_exact_output_lane_slot ~runtime_config_path:path
      ~lane:Runtime.Board_attention ~slot:"codex.codex" ()
    |> lane_write_ok "append to an undeclared lane";
    Alcotest.(check (list string)) "the new lane declares the one slot"
      [ "codex.codex" ] (exact_lane_slots path "board_attention_exact"))
;;

(* The lane editor writes the slot and the whole file is validated before it
   is saved, so an official client whose account declares no seats is refused
   there, naming the key to add, and the file stays as it was. *)
let test_a_cli_append_whose_binding_declares_no_seats_is_refused () =
  with_runtime_file (fun path ->
    write_file path
      (String.concat "\n\n"
         [ String.trim (read_file path); claude_code_tables () ]);
    lane_write_refused "append an undeclared official client" ~path
      ~names:[ "claude_cli.sonnet"; "max-concurrent" ]
      (fun () ->
         Runtime.append_exact_output_lane_slot ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slot:"claude_cli.sonnet" ()))
;;

(* The file order is the walk order, whatever the kinds, so moving a CLI slot
   above an HTTP slot is a write the next load reads back in that order
   (RFC exact-lane-walks-one-slot-list section 8). The floor is one slot. *)
let test_moving_a_cli_slot_above_an_http_slot_persists () =
  with_official_client_runtime_file
    ~lane:
      "[runtime.exact_output_lanes.board_attention_exact]\n\
       slots = [\"openai.gpt\", \"codex.codex\", \"codex.mini\"]"
    (fun path ->
       Runtime.move_exact_output_lane_slot ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slot:"codex.codex"
         ~move:Runtime.Move_slot_up ()
       |> lane_write_ok "move a CLI slot above the HTTP slot";
       Alcotest.(check (list string)) "the CLI slot now walks first"
         [ "codex.codex"; "openai.gpt"; "codex.mini" ]
         (exact_lane_slots path "board_attention_exact");
       (match Runtime.load_list ~config_path:path with
        | Ok _ -> ()
        | Error failure ->
          Alcotest.failf "the moved file must load: %s"
            (Runtime_config_error.to_diagnostic_text ~config_path:path failure));
       Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slot:"openai.gpt" ()
       |> lane_write_ok "drop the only HTTP slot";
       Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slot:"codex.mini" ()
       |> lane_write_ok "drop a CLI slot";
       Alcotest.(check (list string)) "one CLI slot remains"
         [ "codex.codex" ] (exact_lane_slots path "board_attention_exact");
       lane_write_refused "drop the lane's last slot" ~path
         ~names:[ "codex.codex is the last slot of board_attention_exact" ]
         (fun () ->
            Runtime.drop_exact_output_lane_slot ~runtime_config_path:path
              ~lane:Runtime.Board_attention ~slot:"codex.codex" ()))
;;

(* The editor writes an exact lane as its own table. A lane declared inline has
   no header to write under, and a second table would declare it twice and fail
   the file, so both writers refuse it. *)
let test_an_inline_exact_lane_is_refused () =
  with_runtime_file (fun path ->
    write_file path
      (String.trim runtime_config
       ^ "\n\n[runtime.exact_output_lanes]\n\
          board_attention_exact = { slots = [\"openai.small\"] }");
    lane_write_refused "append to an inline lane" ~path
      ~names:[ "board_attention_exact is not written as its own" ]
      (fun () ->
         Runtime.append_exact_output_lane_slot ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slot:"openai.gpt" ());
    lane_write_refused "set an inline lane" ~path
      ~names:[ "board_attention_exact is not written as its own" ]
      (fun () ->
         Runtime.set_exact_output_lane_slots ~runtime_config_path:path
           ~lane:Runtime.Board_attention ~slots:[ "openai.gpt" ] ()))
;;

let test_lane_candidates_reject_an_empty_ladder () =
  with_binding_table_file (fun path ->
    let before = Fs_compat.load_file path in
    (match
       set_runtime_lane_candidates
         ~runtime_config_path:path
         ~lane_id:"openai.gpt"
         ~runtime_ids:[]
         ()
     with
     | Ok _ -> Alcotest.fail "an empty candidate list must not be written"
     | Error msg ->
       Alcotest.(check bool)
         "the refusal says a lane needs a candidate"
         true
         (string_contains msg "at least one candidate"));
    Alcotest.(check string)
      "runtime.toml is untouched by the refusal"
      before
      (Fs_compat.load_file path))
;;

let test_lane_candidates_reject_an_unknown_candidate () =
  with_binding_table_file (fun path ->
    let before = Fs_compat.load_file path in
    (match
       set_runtime_lane_candidates
         ~runtime_config_path:path
         ~lane_id:"openai.gpt"
         ~runtime_ids:[ "openai.gpt"; "missing.runtime" ]
         ()
     with
     | Ok _ -> Alcotest.fail "a candidate that resolves to nothing must not be written"
     | Error msg ->
       Alcotest.(check bool)
         "the refusal names the id it could not find"
         true
         (string_contains msg "missing.runtime"));
    Alcotest.(check string)
      "runtime.toml is untouched by the refusal"
      before
      (Fs_compat.load_file path))
;;

let test_runtime_config_text_loads_runtime_toml () =
  with_runtime_file (fun path ->
    match Runtime.load_config_observation ~runtime_config_path:path () with
    | Error msg -> Alcotest.failf "load_config_observation failed: %s" msg
    | Ok observation ->
      Alcotest.(check string) "loaded path" path observation.path;
      Alcotest.(check string)
        "loaded source text"
        runtime_config
        observation.source_text)
;;

let test_runtime_config_text_save_reloads_runtime_cache () =
  with_runtime_file (fun path ->
    let receipt =
      match
        Runtime.save_config_text
          ~runtime_config_path:path
          runtime_config_openai_default
      with
      | Ok receipt -> receipt
      | Error msg -> Alcotest.failf "save_config_text failed: %s" msg
    in
    Alcotest.(check string) "receipt path" path receipt.observation.path;
    Alcotest.(check string)
      "receipt exact source"
      runtime_config_openai_default
      receipt.observation.source_text;
    (match receipt.durability with
     | Runtime.Durable -> ()
     | Durability_unconfirmed _ ->
       Alcotest.fail "ordinary save unexpectedly reported uncertain durability");
    let loaded_observation =
      match Runtime.load_config_observation ~runtime_config_path:path () with
      | Ok observation -> observation
      | Error msg -> Alcotest.failf "load_config_observation failed: %s" msg
    in
    Alcotest.(check string)
      "receipt revision equals reloaded revision"
      (Runtime.config_source_revision_to_string receipt.observation.source_revision)
      (Runtime.config_source_revision_to_string loaded_observation.source_revision);
    Alcotest.(check string)
      "runtime.toml raw source saved exactly"
      runtime_config_openai_default
      (Fs_compat.load_file path);
    Alcotest.(check string)
      "runtime cache reloaded"
      "openai.gpt"
      (Runtime.get_default_runtime_id ()))
;;

let test_runtime_config_text_save_rejects_invalid_without_write () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match
       Runtime.save_config_text
         ~runtime_config_path:path
         "[runtime]\ndefault = \"missing.runtime\"\n"
     with
     | Ok _receipt -> Alcotest.fail "expected invalid raw runtime.toml to fail"
     | Error msg ->
       Alcotest.(check bool)
         "error mentions unresolved default"
         true
         (string_contains msg "missing.runtime"));
    Alcotest.(check string)
      "runtime.toml unchanged after raw validation failure"
      before
      (Fs_compat.load_file path);
    Alcotest.(check string)
      "runtime cache unchanged"
      "runpod_mtp.qwen"
      (Runtime.get_default_runtime_id ()))
;;

(* A save must not put a broken [fusion] on disk: a bad table refuses every
   Fusion run until the file is fixed by hand. The same text with a valid
   quorum saves, so the rejection is the fusion check and not something else in
   the fixture. *)
let fusion_section ~min_answered =
  Printf.sprintf
    {|
[fusion]
enabled = true
default_preset = "pair"

[fusion.presets.pair]
panel = ["gpt", "main"]
judge = "gpt"
panel_system_prompt = "Answer."
judge_system_prompt = "Judge."
min_answered = %d
|}
    min_answered
;;

let test_runtime_config_text_save_rejects_invalid_fusion_without_write () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    let broken = runtime_config_openai_default ^ fusion_section ~min_answered:3 in
    (match Runtime.validate_config_text ~runtime_config_path:path broken with
     | Ok () -> Alcotest.fail "preview must refuse a quorum above the panel seat count"
     | Error msg ->
       Alcotest.(check bool) "preview names min_answered" true
         (string_contains msg "min_answered"));
    (match Runtime.save_config_text ~runtime_config_path:path broken with
     | Ok _receipt -> Alcotest.fail "save must refuse a quorum above the panel seat count"
     | Error msg ->
       Alcotest.(check bool) "save names the preset" true (string_contains msg "pair"));
    Alcotest.(check string)
      "runtime.toml unchanged after fusion validation failure"
      before
      (Fs_compat.load_file path);
    match
      Runtime.save_config_text
        ~runtime_config_path:path
        (runtime_config_openai_default ^ fusion_section ~min_answered:2)
    with
    | Ok _receipt -> ()
    | Error msg -> Alcotest.failf "a valid fusion section must save: %s" msg)
;;

(* A broken [fusion] can already be on disk: boot tolerates it and a hand edit
   can write it. A save that leaves [fusion] as the file has it is not judged on
   it, so an unrelated write such as a keeper purge still goes through. A save
   that changes the table is judged, even from broken to still broken. *)
let test_runtime_config_text_save_judges_fusion_only_when_changed () =
  with_runtime_file (fun path ->
    let broken = fusion_section ~min_answered:3 in
    write_file path (runtime_config ^ broken);
    (match Runtime.init_default ~config_path:path with
     | Ok () -> ()
     | Error msg -> Alcotest.failf "boot must not refuse a broken [fusion]: %s" msg);
    (match Runtime.save_config_text ~runtime_config_path:path (runtime_config_openai_default ^ broken) with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "a save that keeps [fusion] as it is must pass: %s" msg);
    Alcotest.(check string) "the unrelated change is on disk" "openai.gpt"
      (Runtime.get_default_runtime_id ());
    let still_broken = runtime_config_openai_default ^ fusion_section ~min_answered:4 in
    (match Runtime.validate_config_text ~runtime_config_path:path still_broken with
     | Ok () -> Alcotest.fail "preview must judge a [fusion] the save changes"
     | Error msg ->
       Alcotest.(check bool) "preview names min_answered" true (string_contains msg "min_answered"));
    match Runtime.save_config_text ~runtime_config_path:path still_broken with
    | Ok _receipt -> Alcotest.fail "a save that changes [fusion] must leave it loadable"
    | Error msg ->
      Alcotest.(check bool) "save names min_answered" true (string_contains msg "min_answered"))
;;

let test_undeclared_keeper_falls_to_default () =
  with_empty_workspace (fun () ->
    with_runtime_initialized (fun () ->
      (* no keepers/nobody.toml → runtime_id = None → [runtime].default *)
      Alcotest.(check string)
        "undeclared keeper dispatches to [runtime].default"
        (Runtime.get_default_route ())
        (KMC.runtime_id_of_meta (make_meta "nobody"))))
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
           Runtime.save_config_text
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
        ~route:(KMC.runtime_id_of_meta m)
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

let test_route_context_budget_resolves_declared_lane_and_direct_runtime () =
  with_runtime_file (fun path ->
    (match Runtime.save_config_text ~runtime_config_path:path (runtime_config ^ coding_order) with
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
         ~requested_override:None ~route:"openai.small"
     with
     | Ok (resolved_runtime_id, resolution) ->
       Alcotest.(check string) "direct runtime id preserved"
         "openai.small" resolved_runtime_id;
       Alcotest.(check int) "direct runtime budget resolved"
         32000 resolution.effective_budget
     | Error err ->
       Alcotest.failf "direct runtime route must resolve: %s"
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

(* ---- per-step thinking gate: a step's [thinking] drives the keeper
   thinking seed via [Runtime_inference.for_runtime] ----

   The keeper turn loop ([Keeper_run_tools_hooks]) treats the seed's
   [thinking_enabled] as the runtime's explicit policy: [Some false]
   forces thinking off, [Some true] enables thinking even when the global
   default is off, and [None] leaves the caller policy unchanged. *)

let runtime_config_thinking =
  {|
[runtime]
default = "think"

[providers.ollama_cloud]
display-name = "Ollama Cloud"
protocol = "openai-compatible-http"
endpoint = "https://ollama.example/v1"
max-concurrent = 1

# The catalog of these tests has no row for [think] and [nothink]. The other
# models are the catalog's to describe.
[runtime.services.ollama_cloud.models.think]
max-context = 128000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.ollama_cloud.models.think.capabilities]
thinking-control-format = "reasoning-enabled"

[runtime.services.ollama_cloud.models.nothink]
max-context = 128000
tools-support = true
thinking-support = false
streaming = true

[runtime.orders.think]
steps = [{ service = "ollama_cloud", model = "think", thinking = true, preserve-thinking = true }]

[runtime.orders.nothink]
steps = [{ service = "ollama_cloud", model = "nothink", thinking = false }]

[runtime.orders.thinkdefault]
max-context = 128000
steps = [{ service = "ollama_cloud", model = "qwen36-35b-a3b-mtp", thinking = true, top-p = 0.91, top-k = 42, min-p = 0.07, disable-parallel-tool-use = true }]

[runtime.orders.thinkexplicitoff]
max-context = 128000
steps = [{ service = "ollama_cloud", model = "qwen36-35b-a3b-mtp", thinking = true, preserve-thinking = false }]

[runtime.orders.bigout]
steps = [{ service = "ollama_cloud", model = "reasoning-big-out" }]

[runtime.orders.stalecontext]
max-context = 524288
steps = [{ service = "ollama_cloud", model = "qwen36-35b-a3b-mtp" }]
|}
;;

let runtime_thinking_model_catalog =
  {|
# This isolated inventory fixture declares its own provider contract; the
# shipped Ollama provider remains undeclared and refuses suppression.
[[providers]]
capabilities_base = "ollama_cloud"
id = "ollama_cloud"
kind = "openai_compat"
base_url = "https://ollama.example/v1"
request_path = "/chat/completions"
auth = "none"
supports_parallel_tool_suppression = true

[[models]]
model_id = "qwen36-35b-a3b-mtp"
provider_name = "ollama_cloud"
base = "openai_chat"
max_context_tokens = 131072
max_output_tokens = 65536
supports_tools = true
supports_tool_choice = true
supports_required_tool_choice = true
supports_named_tool_choice = true
supports_parallel_tool_calls = true
assistant_tool_content_format = "empty_string"
supports_reasoning = true
accepted_reasoning_efforts = ["low", "medium", "high"]
thinking_control_format = "chat_template_kwargs"
preserve_thinking_control_format = "chat_template_kwargs_preserve_thinking"
reasoning_output_format = "split_reasoning_fields"
reasoning_streaming_format = "delta:reasoning_content"
reasoning_replay = "preserve_always"
supports_response_format_json = true
supports_structured_output = true
modality_priority = "visual_first"
task = "transcription"
supports_audio_input = true
supports_video_input = true
supports_system_prompt = true
supports_prompt_caching = true
supports_top_k = true
supports_min_p = true
supports_seed = true
ignored_sampling_parameters = ["temperature", "top_p", "presence_penalty", "frequency_penalty"]

[[models]]
model_id = "reasoning-small-out"
provider_name = "ollama_cloud"
base = "openai_chat"
max_context_tokens = 131072
max_output_tokens = 4096
supports_tools = true
supports_reasoning = true

[[models]]
model_id = "reasoning-big-out"
provider_name = "ollama_cloud"
base = "openai_chat"
max_context_tokens = 1000000
max_output_tokens = 200000
supports_tools = true
supports_reasoning = true
|}
;;

let with_runtime_thinking f =
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  with_temp_dir "runtime-thinking-gate" @@ fun dir ->
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
    (fun () ->
      with_model_catalog_content runtime_thinking_model_catalog @@ fun () ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path runtime_config_thinking;
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
      f ())
;;

let seed_of_route route = Runtime_inference.for_runtime ~name:(entry_runtime route)

let test_thinking_on_enables_thinking_and_preserves () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "think" in
    Alcotest.(check (option bool))
      "thinking = true emits Some true"
      (Some true)
      seed.Runtime_thinking_seed.thinking_enabled;
    Alcotest.(check (option bool))
      "preserve-thinking true emits Some true"
      (Some true)
      seed.Runtime_thinking_seed.preserve_thinking)
;;

let test_thinking_on_leaves_preserve_unset () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "thinkdefault" in
    Alcotest.(check (option bool))
      "AGENT_CORE request-side preserve capability does not auto-enable preserve"
      None
      seed.Runtime_thinking_seed.preserve_thinking)
;;

let test_explicit_preserve_false_overrides_capability_default () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "thinkexplicitoff" in
    Alcotest.(check (option bool))
      "explicit preserve-thinking=false remains Some false"
      (Some false)
      seed.Runtime_thinking_seed.preserve_thinking)
;;

let test_thinking_off_forces_off () =
  with_runtime_thinking (fun () ->
    let seed = seed_of_route "nothink" in
    Alcotest.(check (option bool))
      "thinking = false emits Some false"
      (Some false)
      seed.Runtime_thinking_seed.thinking_enabled)
;;

let test_runtime_inventory_surfaces_parameter_policy () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let thinkdefault =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime "thinkdefault")
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let policy = thinkdefault |> J.member "parameter_policy" in
    Alcotest.(check string)
      "reasoning toggle wire"
      "chat_template_kwargs"
      (policy |> J.member "reasoning_toggle_wire" |> J.to_string);
    Alcotest.(check string)
      "reasoning replay policy"
      "preserve_always"
      (policy |> J.member "reasoning_replay_policy" |> J.to_string);
    let json_string_list field =
      policy |> J.member field |> J.to_list |> List.map J.to_string
    in
    let expected_ignored_sampling_params =
      [ "temperature"; "top_p"; "presence_penalty"; "frequency_penalty" ]
    in
    Alcotest.(check (list string))
      "ignored sampling params surface model-catalog policy"
      expected_ignored_sampling_params
      (json_string_list "ignored_sampling_params");
    Alcotest.(check (list string))
      "always ignored sampling params surface model-catalog policy"
      expected_ignored_sampling_params
      (json_string_list "always_ignored_sampling_params"))
;;

let test_runtime_inventory_surfaces_effective_capabilities () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let thinkdefault =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime "thinkdefault")
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let caps = thinkdefault |> J.member "effective_capabilities" in
    Alcotest.(check string)
      "effective capability source"
      "agent_core-provider-config-model"
      (caps |> J.member "source" |> J.to_string);
    Alcotest.(check int)
      "effective max output"
      65536
      (caps |> J.member "max_output_tokens" |> J.to_int);
    Alcotest.(check bool)
      "parallel tool calls"
      true
      (caps |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    Alcotest.(check bool)
      "named tool choice"
      true
      (caps |> J.member "supports_named_tool_choice" |> J.to_bool);
    Alcotest.(check string)
      "assistant tool content format"
      "empty-string"
      (caps |> J.member "assistant_tool_content_format" |> J.to_string);
    Alcotest.(check (list string))
      "accepted reasoning efforts"
      [ "low"; "medium"; "high" ]
      (caps
       |> J.member "accepted_reasoning_efforts"
       |> J.to_list
       |> List.map J.to_string);
    Alcotest.(check string)
      "reasoning streaming field"
      "reasoning_content"
      (caps |> J.member "reasoning_streaming_format" |> J.member "field" |> J.to_string);
    Alcotest.(check string)
      "reasoning replay override"
      "preserve-always"
      (caps |> J.member "reasoning_replay_override" |> J.to_string);
    Alcotest.(check string)
      "task"
      "transcription"
      (caps |> J.member "task" |> J.to_string);
    Alcotest.(check bool)
      "audio input"
      true
      (caps |> J.member "supports_audio_input" |> J.to_bool);
    Alcotest.(check bool)
      "video input"
      true
      (caps |> J.member "supports_video_input" |> J.to_bool);
    Alcotest.(check bool)
      "system prompt"
      true
      (caps |> J.member "supports_system_prompt" |> J.to_bool);
    Alcotest.(check bool)
      "top_k"
      true
      (caps |> J.member "supports_top_k" |> J.to_bool);
    Alcotest.(check (list string))
      "ignored sampling parameters"
      [ "temperature"; "top_p"; "presence_penalty"; "frequency_penalty" ]
      (caps
       |> J.member "ignored_sampling_parameters"
       |> J.to_list
       |> List.map J.to_string);
    Alcotest.(check string)
      "effective modality priority"
      "visual-first"
      (caps |> J.member "modality_priority" |> J.to_string))
;;

let test_runtime_inventory_single_sources_vision_and_cli_capabilities () =
  let toml =
    {|
[runtime]
default = "claude"

[providers.claude]
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
credentials = { type = "inline", value = "synthetic-no-network" }

[providers.deepseek]
protocol = "openai-compatible-http"
endpoint = "https://api.deepseek.com/v1"
credentials = { type = "inline", value = "synthetic-no-network" }

[providers.codex]
protocol = "codex-app-server"
command = "/usr/bin/true"

[providers.kimi_acp]
protocol = "acp"
driver = "kimi_code"
command = "/usr/bin/true"
args = ["acp"]

[runtime.orders.claude]
steps = [{ service = "claude", model = "claude-sonnet-5" }]

[runtime.orders.deepseek]
steps = [{ service = "deepseek", model = "deepseek-v4-flash" }]

[runtime.orders.codex]
steps = [{ service = "codex", model = "gpt-5.6" }]

[runtime.orders.kimi]
steps = [{ service = "kimi_code", model = "k3" }]

[runtime.services.codex.models."gpt-5.6"]
max-context = 400000
[runtime.services.codex.models."gpt-5.6".capabilities]
supports-image-input = true

[runtime.services.kimi_code.models.k3]
max-context = 262144
[runtime.services.kimi_code.models.k3.capabilities]
supports-image-input = true
|}
  in
  with_temp_dir "runtime-info-vision-ssot-" (fun dir ->
    let path = Filename.concat dir "runtime.toml" in
    write_file path toml;
    let saved = Runtime.For_testing.snapshot () in
    Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved) (fun () ->
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      let inv = Server_dashboard_http_runtime_info.runtime_inventory_json () in
      let providers = inv |> J.member "providers" |> J.to_list in
      let find_entry id =
        List.find
          (fun p -> String.equal id (p |> J.member "runtime_id" |> J.to_string))
          providers
      in
      let check_vision_parity id expected =
        let rt = Option.get (Runtime.get_runtime_by_id id) in
        let entry = find_entry id in
        let eff = entry |> J.member "effective_capabilities" in
        Alcotest.(check bool) (id ^ " Runtime_agent.runtime_accepts_image_input")
          expected (Runtime_agent.runtime_accepts_image_input ~runtime:rt);
        Alcotest.(check bool) (id ^ " inventory supports_image_input")
          expected (entry |> J.member "supports_image_input" |> J.to_bool);
        Alcotest.(check bool) (id ^ " effective_capabilities supports_image_input")
          expected (eff |> J.member "supports_image_input" |> J.to_bool)
      in
      check_vision_parity "claude.claude-sonnet-5" true;
      check_vision_parity "deepseek.deepseek-v4-flash" false;
      check_vision_parity "codex.gpt-5.6" true;
      check_vision_parity "kimi_acp.k3" true;
      (* Official clients / ACP expose real capability booleans while unverified stays available=false *)
      List.iter
        (fun id ->
           let entry = find_entry id in
           let eff = entry |> J.member "effective_capabilities" in
           Alcotest.(check bool) (id ^ " tools_support") true
             (entry |> J.member "tools_support" |> J.to_bool);
           Alcotest.(check bool) (id ^ " streaming") true
             (entry |> J.member "streaming" |> J.to_bool);
           Alcotest.(check bool) (id ^ " effective_capabilities supports_tools") true
             (eff |> J.member "supports_tools" |> J.to_bool);
           Alcotest.(check bool) (id ^ " unverified official client keeps available=false") false
             (entry |> J.member "available" |> J.to_bool))
        [ "codex.gpt-5.6"; "kimi_acp.k3" ]))
;;

(* Only a [models] table says that the model of an official client thinks. *)
let test_runtime_inventory_shows_the_thinking_an_official_client_declares () =
  with_runtime_text
    {|
[runtime]
default = "codex.codex-vis"

[providers.codex]
protocol = "codex-app-server"
command = "/usr/bin/true"

[providers.kimi_acp]
protocol = "acp"
driver = "kimi_code"
command = "/usr/bin/true"
args = ["acp"]

[models.codex-vis]
api-name = "gpt-5.6"
max-context = 400000
thinking-support = true

[models.acp-kimi-vis]
api-name = "k3"
max-context = 262144
thinking-support = true

[codex.codex-vis]
[kimi_acp.acp-kimi-vis]
|}
    (fun _path ->
       let rows =
         Server_dashboard_http_runtime_info.runtime_inventory_json ()
         |> J.member "providers"
         |> J.to_list
       in
       Alcotest.(check (list (pair string bool)))
         "thinking_support"
         [ "codex.codex-vis", true; "kimi_acp.acp-kimi-vis", true ]
         (List.map
            (fun row ->
               ( row |> J.member "runtime_id" |> J.to_string
               , row |> J.member "thinking_support" |> J.to_bool ))
            rows
          |> List.sort compare))
;;

let test_runtime_inventory_surfaces_request_config () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let thinkdefault =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime "thinkdefault")
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let request = thinkdefault |> J.member "request_config" in
    Alcotest.(check string)
      "request config source"
      "agent_core-provider-config"
      (request |> J.member "source" |> J.to_string);
    Alcotest.(check string)
      "provider kind"
      "openai_compat"
      (request |> J.member "provider_kind" |> J.to_string);
    Alcotest.(check string)
      "request path"
      "/chat/completions"
      (request |> J.member "request_path" |> J.to_string);
    Alcotest.(check bool)
      "not responses api"
      false
      (request |> J.member "request_path_targets_responses_api" |> J.to_bool);
    Alcotest.(check int)
      "request max context"
      128000
      (request |> J.member "max_context" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "request top_p"
      0.91
      (request |> J.member "top_p" |> J.to_float);
    Alcotest.(check int)
      "request top_k"
      42
      (request |> J.member "top_k" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "request min_p"
      0.07
      (request |> J.member "min_p" |> J.to_float);
    Alcotest.(check string)
      "response format kind"
      "off"
      (request |> J.member "response_format" |> J.member "kind" |> J.to_string);
    Alcotest.(check bool)
      "response format carries no schema"
      false
      (request |> J.member "response_format" |> J.member "has_schema" |> J.to_bool);
    Alcotest.(check bool)
      "no model capabilities override on provider_config"
      false
      (request |> J.member "has_model_capabilities_override" |> J.to_bool);
    (match request with
     | `Assoc fields ->
       List.iter
         (fun secret_key ->
            Alcotest.(check bool)
              ("secret key omitted: " ^ secret_key)
              false
              (List.mem_assoc secret_key fields))
         [ "api_key"; "headers"; "system_prompt"; "previous_response_id" ]
     | _ -> Alcotest.fail "request_config must be an object"))
;;

let test_runtime_inventory_surfaces_declared_spec () =
  with_runtime_thinking (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let row_of route =
      List.find
        (fun provider ->
           String.equal
             (entry_runtime route)
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let thinkdefault = row_of "thinkdefault" in
    let spec = thinkdefault |> J.member "declared_spec" in
    let provider = spec |> J.member "provider" in
    let model = spec |> J.member "model" in
    let binding = spec |> J.member "binding" in
    Alcotest.(check (float 0.0001))
      "snapshot top_p"
      0.91
      (thinkdefault |> J.member "top_p" |> J.to_float);
    Alcotest.(check int)
      "snapshot top_k"
      42
      (thinkdefault |> J.member "top_k" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "snapshot min_p"
      0.07
      (thinkdefault |> J.member "min_p" |> J.to_float);
    Alcotest.(check string)
      "declared spec source"
      "runtime.toml"
      (spec |> J.member "source" |> J.to_string);
    Alcotest.(check string)
      "provider id"
      "ollama_cloud"
      (provider |> J.member "id" |> J.to_string);
    Alcotest.(check string)
      "api format"
      "chat-completions"
      (provider |> J.member "api_format" |> J.to_string);
    Alcotest.(check string)
      "transport"
      "http"
      (provider |> J.member "transport" |> J.to_string);
    Alcotest.(check bool)
      "provider capabilities absent"
      false
      (provider |> J.member "has_capabilities" |> J.to_bool);
    (match provider |> J.member "behavior_capabilities" with
     | `Null -> ()
     | _ -> Alcotest.fail "absent provider capabilities must remain null");
    Alcotest.(check int)
      "custom header count"
      0
      (provider |> J.member "custom_header_count" |> J.to_int);
    Alcotest.(check string)
      "model id"
      (entry_runtime "thinkdefault")
      ("ollama_cloud." ^ (model |> J.member "id" |> J.to_string));
    Alcotest.(check string)
      "model api name"
      "qwen36-35b-a3b-mtp"
      (model |> J.member "api_name" |> J.to_string);
    Alcotest.(check int)
      "the window the order states"
      128000
      (binding |> J.member "max_context" |> J.to_int);
    (let described = row_of "think" |> J.member "declared_spec" |> J.member "model" in
     Alcotest.(check int)
       "declared max context"
       128000
       (described |> J.member "max_context" |> J.to_int);
     Alcotest.(check bool)
       "declared thinking support"
       true
       (described |> J.member "thinking_support" |> J.to_bool));
    Alcotest.(check (float 0.0001))
      "declared top_p"
      0.91
      (model |> J.member "top_p" |> J.to_float);
    Alcotest.(check int)
      "declared top_k"
      42
      (model |> J.member "top_k" |> J.to_int);
    Alcotest.(check (float 0.0001))
      "declared min_p"
      0.07
      (model |> J.member "min_p" |> J.to_float);
    (match model |> J.member "capabilities" with
     | `Null -> ()
     | _ -> Alcotest.fail "absent model capabilities must remain null");
    Alcotest.(check string)
      "binding provider id"
      "ollama_cloud"
      (binding |> J.member "provider_id" |> J.to_string);
    Alcotest.(check string)
      "binding model id"
      (entry_runtime "thinkdefault")
      ("ollama_cloud." ^ (binding |> J.member "model_id" |> J.to_string));
    Alcotest.(check int)
      "binding max concurrency"
      1
      (binding |> J.member "max_concurrent" |> J.to_int);
    Alcotest.(check bool) "declared parallel suppression" true
      (binding |> J.member "disable_parallel_tool_use" |> J.to_bool);
    Alcotest.(check bool) "effective request carries parallel suppression" true
      (thinkdefault |> J.member "request_config"
       |> J.member "disable_parallel_tool_use" |> J.to_bool);
    Alcotest.(check bool) "model still supports parallel calls" true
      (thinkdefault |> J.member "effective_capabilities"
       |> J.member "supports_parallel_tool_calls" |> J.to_bool);
    (match binding |> J.member "keep_alive", binding |> J.member "num_ctx" with
     | `Null, `Null -> ()
     | _ -> Alcotest.fail "unset binding keep_alive/num_ctx must remain null");
    (match provider with
     | `Assoc fields ->
       List.iter
         (fun secret_key ->
            Alcotest.(check bool)
              ("declared provider secret omitted: " ^ secret_key)
              false
              (List.mem_assoc secret_key fields))
         [ "credentials"; "headers"; "endpoint_url" ]
     | _ -> Alcotest.fail "declared_spec provider must be an object"))
;;

let test_thinking_unknown_runtime_defers () =
  with_runtime_thinking (fun () ->
    let seed = Runtime_inference.for_runtime ~name:"bogus.binding" in
    Alcotest.(check (option bool))
      "unknown runtime id emits None (no per-model signal)"
      None
      seed.Runtime_thinking_seed.thinking_enabled)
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
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  with_temp_dir "runtime-resolved-rows" @@ fun dir ->
  (* [Workspace.default_config] points the process at [dir], and the config
     directory resolver keeps what it found there. Both go back after this
     case, because [dir] is removed. *)
  Masc_test_deps.with_workspace dir
  @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore runtime_snapshot;
      Config_dir_resolver.reset ())
    (fun () ->
      with_model_catalog_content runtime_thinking_model_catalog @@ fun () ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path runtime_config_resolved_rows;
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
      let json =
        Server_dashboard_runtime_resolved_json.build
          ~generated_at_iso:"2026-09-30T00:00:00Z"
          ~config:(Workspace.default_config dir)
      in
      let row id =
        match
          List.find_opt
            (fun row -> String.equal (row |> J.member "id" |> J.to_string) id)
            (json |> J.member "runtimes" |> J.to_list)
        with
        | Some row -> row
        | None -> Alcotest.failf "no resolved row for %s" id
      in
      let fields row =
        ( Yojson.Safe.to_string (J.member "max_output_tokens" row)
        , Yojson.Safe.to_string (J.member "declared_reasoning_effort" row) )
      in
      Alcotest.(check (list (triple string string string)))
        "each row's ceiling and declared effort come from its own binding"
        [ "effortful", "65536", {|"high"|}; "bigout", "200000", "null"; "think", "null", "null" ]
        (List.map
           (fun route ->
              let ceiling, effort = fields (row (entry_runtime route)) in
              route, ceiling, effort)
           [ "effortful"; "bigout"; "think" ]);
      Alcotest.(check (pair string string))
        "the default runtime's row carries its own binding"
        ("65536", {|"high"|})
        (fields (J.member "default_runtime" json)))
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
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  with_temp_dir "runtime-uncatalogued-context" @@ fun dir ->
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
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

(* ---- materialize-failure diagnostics ----

   Regression guard for messages-http boot diagnostics (2026-07-03): an
   unregistered [messages-http] provider binding cannot be materialized into a
   provider_config, so it is dropped from the runtime list. An assignment
   targeting it used to report the misleading "[runtime.assignments].nu =
   ... not found among N runtimes" — pointing the operator at a typo that does
   not exist — when the real cause is that the binding was defined but failed to
   materialize. Behavior is unchanged (the binding is still excluded,
   fail-closed); only the diagnostic must name the materialize failure. A
   genuine typo (an id that is not a defined binding at all) must still report
   "not found among N runtimes". Registered providers such as Kimi keep using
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

(* [nu] is assigned [bogus.binding], which names no order and no runtime at
   all — the genuine operator-typo case whose "not found among N runtimes"
   message must be preserved. *)
let runtime_config_typo_assignment =
  {|
[runtime]
default = "gpt"

[runtime.assignments]
nu = "bogus.binding"

[runtime.orders.gpt]
steps = [{ service = "openai", model = "gpt" }]

[providers.openai]
display-name = "OpenAI"
protocol = "openai-compatible-http"
endpoint = "https://api.openai.example/v1"
max-concurrent = 1

[runtime.services.openai.models.gpt]
max-context = 64000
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
    "error names the assignment target binding"
    true
    (string_contains msg "local.kimi-for-coding");
  Alcotest.(check bool)
    "error states the binding was defined but not materialized"
    true
    (string_contains msg "could not be materialized as a runtime");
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

let test_assignment_typo_keeps_not_found () =
  let msg = load_list_error runtime_config_typo_assignment in
  Alcotest.(check bool)
    "genuine typo names the unresolved id"
    true
    (string_contains msg "bogus.binding");
  Alcotest.(check bool)
    "genuine typo keeps the original not-found-among-runtimes wording"
    true
    (string_contains msg "not found among");
  Alcotest.(check bool)
    "genuine typo is not mislabeled as a materialize failure"
    false
    (string_contains msg "could not be materialized")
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

(* The order the assignment names is not declared: the load must refuse instead
   of walking [coding] as a runtime id or falling back to the default. *)
let runtime_config_assignment_names_no_order =
  {|
[runtime]
default = "main"

[runtime.assignments]
nu = "coding"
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
  match Runtime.load_list ~config_path:path with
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

(* verifier_exact admits every slot through the direct-runtime admission, and
   one unknown id fails the whole lane at every judgement, so the load
   refuses a slot that names an order rather than a runtime. *)
let test_a_verifier_slot_naming_a_lane_is_refused_at_load () =
  let config =
    String.trim runtime_config
    ^ "\n\n[runtime.exact_output_lanes.verifier_exact]\n\
       slots = [\"openai.gpt\", \"gpt\"]\n"
  in
  match load_lane_config config with
  | Ok _ -> Alcotest.fail "a verifier slot naming an order loaded"
  | Error msg ->
    let needle = {|[runtime.exact_output_lanes.verifier_exact].slots entry "gpt"|} in
    if not (string_contains msg needle)
    then Alcotest.failf "the refusal %S does not name %S" msg needle
;;

(* RFC exact-lane-walks-one-slot-list section 3.2, row "names nothing": under
   the runtime bindings a slot is admitted only as a runtime, so an id that
   names none would be admitted nowhere. Every lane refuses it at load,
   naming the lane, the key and the id (Q4). Regression for the 2026-09-24
   typo that loaded and then failed 192 calls on [librarian_exact]. *)
let test_a_slot_naming_nothing_is_refused_under_the_runtime_bindings () =
  List.iter
    (fun lane_id ->
       let config =
         String.trim runtime_config
         ^ Printf.sprintf
             "\n\n[runtime.exact_output_lanes.%s]\n\
              slots = [\"openai.gpt\", \"codex_subscription.gpt-6-luna-xhigh\"]\n"
             lane_id
       in
       match load_lane_config config with
       | Ok _ -> Alcotest.failf "%s: a slot naming nothing loaded" lane_id
       | Error msg ->
         let needle =
           Printf.sprintf
             {|[runtime.exact_output_lanes.%s].slots entry "codex_subscription.gpt-6-luna-xhigh"|}
             lane_id
         in
         Alcotest.(check bool)
           (lane_id ^ ": the refusal names the lane, the key and the id")
           true
           (string_contains msg needle);
         Alcotest.(check bool)
           (lane_id ^ ": the refusal keeps the not-found-among-runtimes wording")
           true
           (string_contains msg "not found among"))
    [ "librarian_exact"; "hitl_auto_judge"; "board_attention_exact" ]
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
      (List.sort String.compare (Runtime.exact_output_cli_runtime_ids runtimes))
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

(* The one list is the only slot key: a [cli_slots] key is refused at load,
   naming the table and the key, not read as an older spelling. *)
let test_a_cli_slots_key_is_refused () =
  let config =
    String.concat
      "\n\n"
      [ String.trim runtime_config
      ; String.trim official_client_tables
      ; "[runtime.exact_output_lanes.librarian_exact]\n\
         slots = [\"openai.gpt\"]\ncli_slots = [\"codex.codex\"]"
      ]
  in
  match load_lane_config config with
  | Ok _ -> Alcotest.fail "a cli_slots key loaded"
  | Error msg ->
    Alcotest.(check bool) "the refusal names the table" true
      (string_contains msg "exact_output_lanes.librarian_exact");
    Alcotest.(check bool) "the refusal names the key" true
      (string_contains msg "\"cli_slots\"")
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
       match Runtime.load_list ~config_path:path with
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
      (List.mem "muse_acp.ember" (Runtime.exact_output_cli_runtime_ids runtimes))
;;

(* The lane editor appends an ACP client to the slots of a lane like any other. *)
let test_an_acp_client_joins_the_end_of_a_slot_list () =
  with_official_client_runtime_file
    ~lane:(acp_client_tables
           ^ "\n\n[runtime.exact_output_lanes.board_attention_exact]\nslots = [\"openai.gpt\"]")
    (fun path ->
       Runtime.append_exact_output_lane_slot ~runtime_config_path:path
         ~lane:Runtime.Board_attention ~slot:"muse_acp.ember" ()
       |> lane_write_ok "append an ACP client";
       Alcotest.(check (list string)) "the ACP client joins the end of the list"
         [ "openai.gpt"; "muse_acp.ember" ]
         (exact_lane_slots path "board_attention_exact"))
;;

(* One official client account runs its client processes under one number,
   so its runtimes declare the same [max-concurrent] (RFC
   exact-lane-walks-one-slot-list section 3.6). Two numbers on one account
   are refused, naming each runtime; the same number on both loads. Only
   binding tables can write two: the runtimes of an order carry the number of
   their account. *)
let official_client_account_with_seats ~sonnet ~haiku =
  String.concat
    "\n\n"
    [ String.trim runtime_config
    ; {|[providers.claude_cli]
protocol = "claude-code"
command = "claude"

[models.sonnet]
api-name = "claude-sonnet-5-5"
max-context = 400000

[models.haiku]
api-name = "claude-haiku-5-5"
max-context = 400000|}
    ; Printf.sprintf "[claude_cli.sonnet]\nmax-concurrent = %d" sonnet
    ; Printf.sprintf "[claude_cli.haiku]\nmax-concurrent = %d" haiku
    ]
;;

let test_official_client_runtimes_of_one_account_declaring_two_numbers_are_refused () =
  with_temp_dir "runtime-official-client-seats" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path (official_client_account_with_seats ~sonnet:2 ~haiku:4);
  match Runtime.load_list ~config_path:path with
  | Error (Runtime_config_error.Official_client_seats_disagree [ disagreement ]) ->
    Alcotest.(check string) "the account" "claude_cli" disagreement.account;
    Alcotest.(check (list (pair string int)))
      "each runtime with its number"
      [ "claude_cli.haiku", 4; "claude_cli.sonnet", 2 ]
      (List.sort compare disagreement.declarations);
    let text =
      Runtime_config_error.to_diagnostic_text ~config_path:path
        (Runtime_config_error.Official_client_seats_disagree [ disagreement ])
    in
    Alcotest.(check bool) "the refusal names the key" true
      (string_contains text "max-concurrent")
  | Error failure ->
    Alcotest.failf "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> Alcotest.fail "one official client account declaring two numbers loaded"
;;

let test_official_client_runtimes_of_one_account_declaring_one_number_load () =
  match load_lane_config (official_client_account_with_seats ~sonnet:2 ~haiku:2) with
  | Error msg -> Alcotest.failf "one number on one account must load: %s" msg
  | Ok _ -> ()
;;

(* [librarian_memory] reads each slot's window from its runtime, so a
   id that names no runtime refuses to load there. *)
let test_a_librarian_memory_slots_entry_must_name_a_runtime () =
  let config =
    String.trim runtime_config
    ^ "\n\n[runtime.exact_output_lanes.librarian_memory]\n\
       slots = [\"catalog.only\"]\n\
       max_output_tokens = 4096\n"
  in
  match load_lane_config config with
  | Ok _ -> Alcotest.fail "a catalog-only slots id on librarian_memory loaded"
  | Error msg ->
    Alcotest.(check bool) "the refusal names the lane's slots" true
      (string_contains msg "[runtime.exact_output_lanes.librarian_memory].slots");
    Alcotest.(check bool) "the refusal names the id" true (string_contains msg "catalog.only")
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
  | Ok (_runtimes, _default, assignments, _media_failover, lanes) ->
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
  | Ok (_runtimes, _default, _assignments, _media_failover, lanes) ->
    Alcotest.(check (list string))
      "[fast] keeps its own tail"
      [ "openai.gpt"; "openai.small" ]
      (candidates_of lanes "fast");
    Alcotest.(check (list string))
      "[careful] keeps a different tail from the same head"
      [ "openai.gpt"; "runpod_mtp.qwen" ]
      (candidates_of lanes "careful")
;;

let test_an_assignment_naming_no_order_is_refused () =
  match load_lane_config runtime_config_assignment_names_no_order with
  | Ok _ -> Alcotest.fail "an assignment naming neither an order nor a runtime must be refused"
  | Error msg ->
    Alcotest.(check bool)
      "the refusal names the unresolved assignment target"
      true
      (string_contains msg "coding");
    Alcotest.(check bool)
      "the refusal keeps the not-found-among-runtimes wording"
      true
      (string_contains msg "not found among")
;;

let test_an_order_named_after_its_head_wins () =
  match load_lane_config runtime_config_order_named_after_its_head with
  | Error msg -> Alcotest.failf "an order named like its head must load: %s" msg
  | Ok (_runtimes, _default, _assignments, _media_failover, lanes) ->
    Alcotest.(check (list string))
      "the order is taken over the same-named runtime"
      [ "openai.gpt"; "openai.small" ]
      (candidates_of lanes "openai.gpt")
;;

(* [runtime].spare names the order an operator Keeper turn walks after its own
   route. *)
let runtime_config_with_spare spare =
  Printf.sprintf
    {|
[runtime]
default = "main"
spare = %S

[runtime.orders.reserve]
steps = [{ service = "openai", model = "gpt" }, { service = "openai", model = "small" }]
|}
    spare
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

(* The same spare as a lane table, which the lane writers edit. *)
let runtime_config_with_spare_lane =
  {|
[runtime]
default = "runpod_mtp.qwen"
spare = "reserve"

[runtime.lanes.reserve]
candidates = ["openai.gpt", "openai.small"]
|}
  ^ binding_tables
;;

(* A name no order has is refused when the file is read, and the refusal says
   which kind of id it is. *)
let test_a_spare_naming_no_lane_is_refused () =
  List.iter
    (fun (spare, expected) ->
       with_temp_dir "runtime-spare-lane" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path (runtime_config_with_spare spare);
       match Runtime.load_list ~config_path:path with
       | Error (Runtime_config_error.Spare_lane_refused { lane_id; refusal }) ->
         Alcotest.(check string) "the refusal names the spare" spare lane_id;
         if refusal <> expected
         then Alcotest.failf "spare = %S was refused for another reason" spare
       | Error failure ->
         Alcotest.failf "spare = %S failed elsewhere: %s" spare
           (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
       | Ok _ -> Alcotest.failf "spare = %S loaded" spare)
    Runtime_config_error.
      [ "nowhere", Spare_not_declared
      ; "verifier_exact", Spare_names_exact_lane
      ; "openai.gpt", Spare_names_runtime
      ]
;;

let spare_lane_now () =
  match (Runtime.dashboard_runtime_resolved_snapshot ()).Runtime.rs_spare_lane with
  | None -> Alcotest.fail "no spare lane is loaded"
  | Some lane -> Runtime_lane.id lane, Runtime_lane.ordered_candidates lane
;;

let test_a_rename_carries_the_spare_too () =
  with_runtime_text runtime_config_with_spare_lane (fun path ->
    Alcotest.(check (pair string (list string)))
      "the spare is the declared lane"
      ("reserve", [ "openai.gpt"; "openai.small" ])
      (spare_lane_now ());
    Runtime.rename_runtime_lane ~runtime_config_path:path ~lane_id:"reserve"
      ~new_lane_id:"overflow" ()
    |> lane_write_ok "rename the spare's lane";
    Alcotest.(check (pair string (list string)))
      "the spare follows the lane"
      ("overflow", [ "openai.gpt"; "openai.small" ])
      (spare_lane_now ()))
;;

(* No assignment names [reserve]; the refusal names the spare that holds it. *)
let test_the_lane_the_spare_names_is_not_removed () =
  with_runtime_text runtime_config_with_spare_lane (fun path ->
    lane_write_refused "remove the spare's lane" ~path ~names:[ "[runtime].spare" ] (fun () ->
      Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id:"reserve" ()))
;;

(* The settings screen removes the spare with null and sets it back by name;
   a write naming a runtime instead of an order is refused and changes nothing. *)
let test_the_writer_sets_and_removes_the_spare () =
  with_runtime_text (runtime_config_with_spare "reserve") (fun path ->
    let write lane_id = Runtime.set_runtime_spare ~runtime_config_path:path ~lane_id () in
    (match write None with
     | Ok _ -> ()
     | Error detail -> Alcotest.failf "remove the spare: %s" detail);
    Alcotest.(check bool) "no spare is loaded" true
      (Option.is_none (Runtime.dashboard_runtime_resolved_snapshot ()).Runtime.rs_spare_lane);
    (match write (Some "openai.gpt") with
     | Ok _ -> Alcotest.fail "a runtime id was saved as the spare"
     | Error _ -> ());
    Alcotest.(check bool) "the refused write left no spare" true
      (Option.is_none (Runtime.dashboard_runtime_resolved_snapshot ()).Runtime.rs_spare_lane);
    (match write (Some "reserve") with
     | Ok _ -> ()
     | Error detail -> Alcotest.failf "set the spare: %s" detail);
    Alcotest.(check (pair string (list string)))
      "the spare is the named order again"
      ("reserve", [ "openai.gpt"; "openai.small" ])
      (spare_lane_now ()))
;;

let () =
  (match Llm_provider.Model_catalog.load_default () with
   | Error msg -> Alcotest.failf "packaged AGENT_CORE models.toml should load: %s" msg
   | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None))));
  Alcotest.run
    "runtime_per_keeper_routing"
    [ ( "runtime-assignment routing"
      , [ Alcotest.test_case
            "[runtime.assignments] drives runtime_id_of_meta"
            `Quick
            test_assignment_drives_runtime_id_of_meta
        ; Alcotest.test_case
            "unassigned keeper falls to [runtime].default"
            `Quick
            test_undeclared_keeper_falls_to_default
        ; Alcotest.test_case
            "dashboard runtime assignment writes runtime.toml and refreshes cache"
            `Quick
            test_runtime_assignment_writer_updates_runtime_toml
        ; Alcotest.test_case
            "dashboard runtime inventory exposes assignment status"
            `Quick
            test_runtime_inventory_surfaces_assignment_status
        ; Alcotest.test_case
            "dashboard Codex runtime stays unavailable until measured"
            `Quick
            test_codex_runtime_inventory_is_unverified_until_measured
        ; Alcotest.test_case
            "dashboard agent_core runtime is configured and available"
            `Quick
            test_agent_core_runtime_inventory_is_configured
        ; Alcotest.test_case
            "dashboard runtime inventory reports transport kind"
            `Quick
            test_runtime_inventory_reports_transport_kind
        ; Alcotest.test_case
            "dashboard runtime inventory hides where credentials live"
            `Quick
            test_runtime_inventory_hides_where_credentials_live
        ; Alcotest.test_case
            "unknown assignment is rejected before runtime.toml write"
            `Quick
            test_runtime_assignment_writer_rejects_unknown_runtime_without_write
        ; Alcotest.test_case
            "dashboard runtime assignment clear validates and refreshes cache"
            `Quick
            test_runtime_assignment_writer_clears_assignment
        ; test_case "the assign tool moves one keeper and keeps the others" `Quick
            test_assign_tool_moves_one_keeper_and_keeps_the_others
        ; test_case "the assign tool gives a keeper its first entry" `Quick
            test_assign_tool_gives_a_keeper_its_first_entry
        ; test_case "the assign tool leaves the same runtime unwritten" `Quick
            test_assign_tool_leaves_the_same_runtime_unwritten
        ; test_case "the assign tool refuses an unknown runtime with the choices" `Quick
            test_assign_tool_refuses_an_unknown_runtime_with_the_choices
        ; test_case "the assign tool refuses a runtime whose model is not in the catalog" `Quick
            test_assign_tool_refuses_a_runtime_whose_model_is_not_in_the_catalog
        ; test_case "the assign tool answers and leaves one audit row per answer" `Quick
            test_assign_tool_answers_and_leaves_one_audit_row_per_answer
        ; test_case "runtime and egress publish one final revision" `Quick
            test_runtime_and_egress_change_share_the_published_revision
        ; test_case "an assignment under an inline runtime table is edited in place"
            `Quick test_an_assignment_under_an_inline_runtime_table_is_edited_in_place
        ; test_case "an assignment held in an inline table can be removed" `Quick
            test_an_assignment_held_in_an_inline_table_can_be_removed
        ; test_case "a save is not refused for what the file already has" `Quick
            test_a_save_is_not_refused_for_what_the_file_already_has
        ; test_case "deleted Keeper loses assignment and egress together" `Quick
            test_deleted_keeper_loses_assignment_and_egress_together
        ; test_case "deleted Keeper's private endpoint goes with its assignment" `Quick
            test_deleted_keeper_private_endpoint_goes_with_its_assignment
        ; test_case "deleted Keeper's private endpoint goes without an assignment" `Quick
            test_deleted_keeper_private_endpoint_goes_without_an_assignment
        ; test_case "deleted Keeper's endpoint without a runtime config" `Quick
            test_deleted_keeper_endpoint_without_a_runtime_config
        ; test_case "deleted Keeper's endpoint is released before it leaves" `Quick
            test_deleted_keeper_endpoint_is_released_before_it_leaves
        ; test_case "deleted Keeper's endpoint stays unless it was its alone" `Quick
            test_deleted_keeper_endpoint_stays_unless_the_registry_says_it_was_its_alone
        ; Alcotest.test_case
            "concurrent assignment CAS admits exactly one writer"
            `Quick
            test_runtime_assignment_cas_admits_exactly_one_concurrent_writer
        ; Alcotest.test_case
            "missing runtime config has a typed revision state"
            `Quick
            test_missing_runtime_config_is_typed_without_fabricated_revision
        ; Alcotest.test_case
            "runtime assignment release warning reaches commit receipt"
            `Quick
            test_runtime_assignment_release_warning_reaches_commit_receipt
        ; Alcotest.test_case
            "dashboard runtime route writer updates default"
            `Quick
            test_runtime_route_writer_updates_default
        ; Alcotest.test_case "first-run HTTP runtime owns supporting lanes" `Quick
            test_first_run_runtime_binds_supporting_lanes
        ; Alcotest.test_case "text edits are what the writers commit" `Quick
            test_text_edits_are_what_the_writers_commit
        ; Alcotest.test_case "the first-run text is what its writer commits" `Quick
            test_the_first_run_text_is_what_its_writer_commits
        ; Alcotest.test_case "first run writes the exact deadline on a provider without one" `Quick
            test_first_run_writes_the_exact_deadline_on_a_provider_without_one
        ; Alcotest.test_case "first-run fallback ordering and atomic preservation" `Quick
            test_first_run_fallback_order_and_preservation
        ; Alcotest.test_case "first run preserves Keeper assignments" `Quick
            test_first_run_preserves_keeper_assignments
        ; Alcotest.test_case "first-run CLI runtime owns supporting lanes" `Quick
            test_first_run_cli_runtime_binds_supporting_lanes
        ; Alcotest.test_case
            "first run writes an official client without declared seats into no slot" `Quick
            test_first_run_writes_an_official_client_without_declared_seats_into_no_slot
        ; Alcotest.test_case
            "unknown default route is rejected before runtime.toml write"
            `Quick
            test_runtime_route_writer_rejects_unknown_default_without_write
        ; Alcotest.test_case
            "dashboard raw runtime.toml load returns full source"
            `Quick
            test_runtime_config_text_loads_runtime_toml
        ; Alcotest.test_case
            "dashboard raw runtime.toml save validates and reloads cache"
            `Quick
            test_runtime_config_text_save_reloads_runtime_cache
        ; Alcotest.test_case
            "dashboard raw runtime.toml save rejects invalid source before write"
            `Quick
            test_runtime_config_text_save_rejects_invalid_without_write
        ; Alcotest.test_case
            "runtime.toml save rejects an invalid [fusion] before write"
            `Quick
            test_runtime_config_text_save_rejects_invalid_fusion_without_write
        ; Alcotest.test_case
            "runtime config save judges fusion only when changed"
            `Quick
            test_runtime_config_text_save_judges_fusion_only_when_changed
        ; Alcotest.test_case
            "messages-http provider loads and keeper assignment resolves"
            `Quick
            test_messages_http_runtime_loads_and_assignment_resolves
        ] )
    ; ( "driver lookup"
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
            "route context budget resolves declared lane and direct runtime"
            `Quick
            test_route_context_budget_resolves_declared_lane_and_direct_runtime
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
        ; Alcotest.test_case
            "a reasoning-uncontrolled row sends no thinking request"
            `Quick
            test_uncontrolled_row_sends_no_thinking_request
        ; Alcotest.test_case
            "a row whose thinking request admission refuses is refused at load"
            `Quick
            test_row_whose_thinking_request_admission_refuses_is_refused_at_load
        ] )
    ; ( "per-model thinking gate"
      , [ Alcotest.test_case
            "thinking=true enables thinking and preserve-thinking"
            `Quick
            test_thinking_on_enables_thinking_and_preserves
        ; Alcotest.test_case
            "request-side preserve capability stays policy-neutral"
            `Quick
            test_thinking_on_leaves_preserve_unset
        ; Alcotest.test_case
            "explicit preserve-thinking=false stays explicit"
            `Quick
            test_explicit_preserve_false_overrides_capability_default
        ; Alcotest.test_case
            "thinking=false forces thinking off (Some false)"
            `Quick
            test_thinking_off_forces_off
        ; Alcotest.test_case
            "runtime inventory surfaces AGENT_CORE parameter policy"
            `Quick
            test_runtime_inventory_surfaces_parameter_policy
        ; Alcotest.test_case
            "runtime inventory surfaces AGENT_CORE effective capabilities"
            `Quick
            test_runtime_inventory_surfaces_effective_capabilities
        ; Alcotest.test_case
            "runtime inventory single-sources vision and CLI/ACP capabilities"
            `Quick
            test_runtime_inventory_single_sources_vision_and_cli_capabilities
        ; Alcotest.test_case
            "runtime inventory shows the thinking an official client declares"
            `Quick
            test_runtime_inventory_shows_the_thinking_an_official_client_declares
        ; Alcotest.test_case
            "runtime inventory surfaces AGENT_CORE request config"
            `Quick
            test_runtime_inventory_surfaces_request_config
        ; Alcotest.test_case
            "runtime inventory surfaces declared spec"
            `Quick
            test_runtime_inventory_surfaces_declared_spec
        ; Alcotest.test_case
            "runtime inventory surfaces declared model capabilities"
            `Quick
            test_runtime_inventory_surfaces_declared_model_capabilities
        ; Alcotest.test_case
            "unknown runtime id defers (None)"
            `Quick
            test_thinking_unknown_runtime_defers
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
    ; ( "lane candidate writer"
      , [ Alcotest.test_case
            "a picked lane gets its own table"
            `Quick
            test_lane_candidates_create_the_lane_table
        ; Alcotest.test_case
            "a created lane is assigned, then removed once no keeper names it"
            `Quick
            test_a_created_lane_is_assigned_then_removed
        ; Alcotest.test_case
            "a lane walks without a candidate the operator turned off"
            `Quick
            test_a_lane_walks_without_a_turned_off_candidate
        ; Alcotest.test_case
            "a lane of turned-off candidates only is refused"
            `Quick
            test_a_lane_of_turned_off_candidates_only_is_refused
        ; Alcotest.test_case
            "a lane the default walks is not removed"
            `Quick
            test_a_lane_the_default_walks_is_not_removed
        ; Alcotest.test_case
            "a new lane under a runtime id is refused"
            `Quick
            test_a_new_lane_under_a_runtime_id_is_declared
        ; Alcotest.test_case
            "a lane is not created under an inline runtime table"
            `Quick
            test_a_lane_is_not_created_under_an_inline_runtime_table
        ; Alcotest.test_case
            "an inline lane is not reported removed"
            `Quick
            test_an_inline_lane_is_not_reported_removed
        ; Alcotest.test_case
            "an inline exact lane with a multiline-string lookalike is refused"
            `Quick
            test_an_inline_exact_lane_with_multiline_string_lookalike_is_refused
        ; Alcotest.test_case
            "a verifier slot naming a lane is refused"
            `Quick
            test_a_verifier_slot_naming_a_lane_is_refused
        ; Alcotest.test_case
            "an exact slot append keeps the declared order"
            `Quick
            test_an_exact_slot_append_keeps_the_declared_order
        ; Alcotest.test_case
            "a waiting exact append reads the preceding writer's declaration"
            `Quick
            test_an_exact_slot_append_reads_after_lock_admission
        ; Alcotest.test_case
            "a rename carries the references with it"
            `Quick
            test_a_rename_carries_the_references_with_it
        ; Alcotest.test_case
            "a rename refuses a name in use and an absent table"
            `Quick
            test_a_rename_refuses_a_name_in_use_and_an_absent_table
        ; Alcotest.test_case
            "a rename carries the default route too"
            `Quick
            test_a_rename_carries_the_default_route_too
        ; Alcotest.test_case
            "the default names an order"
            `Quick
            test_the_default_names_an_order
        ; Alcotest.test_case
            "the lane the default names is not removed"
            `Quick
            test_the_lane_the_default_names_is_not_removed
        ; Alcotest.test_case
            "an exact slot drop and move read the declaration"
            `Quick
            test_an_exact_slot_drop_and_move_read_the_declaration
        ; Alcotest.test_case "replace and promote preserve other declared candidates"
            `Quick test_exact_candidate_replacement_and_first_preserve_other_slots
        ; Alcotest.test_case
            "an exact append puts either kind at the end"
            `Quick
            test_an_exact_append_puts_either_kind_at_the_end
        ; Alcotest.test_case
            "an exact replacement may cross kinds" `Quick
            test_an_exact_replacement_may_cross_kinds
        ; Alcotest.test_case
            "multiple official client accounts stay distinct"
            `Quick
            test_multiple_official_client_accounts_are_distinct_runtimes
        ; Alcotest.test_case
            "Candle appraisal is explicitly configured with both transports"
            `Quick
            test_candle_appraiser_is_explicitly_configured_with_both_transports
        ; Alcotest.test_case
            "a CLI append to an undeclared lane writes slots"
            `Quick
            test_a_cli_append_to_an_undeclared_lane_writes_slots
        ; Alcotest.test_case
            "a CLI append whose binding declares no seats is refused" `Quick
            test_a_cli_append_whose_binding_declares_no_seats_is_refused
        ; Alcotest.test_case
            "moving a CLI slot above an HTTP slot persists"
            `Quick
            test_moving_a_cli_slot_above_an_http_slot_persists
        ; Alcotest.test_case
            "an inline exact lane is refused"
            `Quick
            test_an_inline_exact_lane_is_refused
        ; Alcotest.test_case
            "a verifier slot naming a lane is refused at load"
            `Quick
            test_a_verifier_slot_naming_a_lane_is_refused_at_load
        ; Alcotest.test_case
            "a slot naming nothing is refused under the runtime bindings"
            `Quick
            test_a_slot_naming_nothing_is_refused_under_the_runtime_bindings
        ; Alcotest.test_case
            "the kind of a step comes from its account" `Quick
            test_the_kind_of_a_step_comes_from_its_account
        ; Alcotest.test_case "a step of a turned-off account loads" `Quick
            test_a_step_of_a_turned_off_account_loads
        ; Alcotest.test_case "a cli_slots key is refused" `Quick test_a_cli_slots_key_is_refused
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
            "an ACP client joins the end of a slot list" `Quick
            test_an_acp_client_joins_the_end_of_a_slot_list
        ; Alcotest.test_case
            "official client runtimes of one account declaring two numbers are refused"
            `Quick
            test_official_client_runtimes_of_one_account_declaring_two_numbers_are_refused
        ; Alcotest.test_case
            "official client runtimes of one account declaring one number load" `Quick
            test_official_client_runtimes_of_one_account_declaring_one_number_load
        ; Alcotest.test_case
            "a librarian_memory slots entry must name a runtime"
            `Quick
            test_a_librarian_memory_slots_entry_must_name_a_runtime
        ; Alcotest.test_case
            "a librarian_memory table must declare its reserve"
            `Quick
            test_a_librarian_memory_table_must_declare_its_reserve
        ; Alcotest.test_case
            "a second write replaces the ladder"
            `Quick
            test_lane_candidates_replace_rather_than_append
        ; Alcotest.test_case
            "a stale lane source revision cannot replace another write"
            `Quick
            test_lane_set_revision_refuses_an_intervening_write
        ; Alcotest.test_case
            "an exact-output lane writes its walk order"
            `Quick
            test_exact_lane_slots_writer
        ; Alcotest.test_case
            "an empty ladder is refused"
            `Quick
            test_lane_candidates_reject_an_empty_ladder
        ; Alcotest.test_case
            "an unresolvable candidate is refused"
            `Quick
            test_lane_candidates_reject_an_unknown_candidate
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

        ; Alcotest.test_case
            "assignment typo keeps the not-found-among-runtimes message"
            `Quick
            test_assignment_typo_keeps_not_found
        ] )
    ; ( "order names"
      , [ Alcotest.test_case
            "an assignment names an order of its own name"
            `Quick
            test_an_assignment_names_an_order_of_its_own_name
        ; Alcotest.test_case
            "two orders may start at the same runtime"
            `Quick
            test_two_orders_may_start_at_the_same_runtime
        ; Alcotest.test_case
            "an assignment naming no order and no runtime is refused"
            `Quick
            test_an_assignment_naming_no_order_is_refused
        ; Alcotest.test_case
            "an order named after its head wins over that runtime"
            `Quick
            test_an_order_named_after_its_head_wins
        ] )
    ; ( "spare lane"
      , [ Alcotest.test_case
            "a spare naming no conversation lane is refused at load"
            `Quick
            test_a_spare_naming_no_lane_is_refused
        ; Alcotest.test_case "a lane rename carries the spare" `Quick
            test_a_rename_carries_the_spare_too
        ; Alcotest.test_case "the lane the spare names is not removed" `Quick
            test_the_lane_the_spare_names_is_not_removed
        ; Alcotest.test_case "the writer sets and removes the spare" `Quick
            test_the_writer_sets_and_removes_the_spare
        ] )
    ]
;;
