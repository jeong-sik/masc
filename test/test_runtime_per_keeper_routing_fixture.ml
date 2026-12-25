open Masc

module KMC = Keeper_meta_contract

(* ---- temp config-dir + keeper TOML fixtures
   (helper shape mirrors test_keeper_runtime_denylist.ml) ---- *)

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let write_file path content =
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)
;;

let read_file path = In_channel.with_open_text path In_channel.input_all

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
        (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog))));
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

let with_runtime_text content f =
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       with_model_catalog_content runtime_route_model_catalog @@ fun () ->
       with_temp_dir "runtime-per-keeper-routing-runtime" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path content;
       (match Runtime.init_default ~config_path:path with
        | Ok () -> ()
        | Error msg -> Alcotest.failf "the server must load this file as written: %s" msg);
       f path)
;;

let with_runtime_file f = with_runtime_text runtime_config f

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
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       with_temp_dir "runtime-codex-dashboard" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path codex_runtime_config;
       match Runtime.init_default ~config_path:path with
       | Error msg -> Alcotest.failf "Codex runtime init failed: %s" msg
       | Ok () -> f ())
;;

(* An order of two steps, both of the [openai] account. *)
let coding_order =
  {|
[runtime.orders.coding]
steps = [{ service = "openai", model = "gpt" }, { service = "openai", model = "small" }]
|}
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
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  with_temp_dir "runtime-thinking-gate" @@ fun dir ->
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
      with_model_catalog_content runtime_thinking_model_catalog @@ fun () ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path runtime_config_thinking;
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
      f ())
;;
