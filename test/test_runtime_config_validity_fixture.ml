open Alcotest

let provider_config_for_binding config binding =
  Runtime_adapter.materialize_provider_binding
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.provider_materialization) -> selected.provider_config)
;;

(* These tests assert on the operator-facing wording, so the typed failure is
   rendered once here instead of at every call below. *)
let load_list_text ~config_path =
  Runtime_config_load.load_list ~config_path
  |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path)
;;

module Exact_output = Agent_core.Exact_output

let agent_core_provider_config (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ ->
    failf "runtime %s is not an agent_core provider" runtime.id
;;

let rec repo_root_from dir =
  let dune_project = Filename.concat dir "dune-project" in
  if Sys.file_exists dune_project then dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then
      failf "unable to locate repo root from cwd=%s" (Sys.getcwd ())
    else repo_root_from parent

let repo_root () = repo_root_from (Sys.getcwd ())

(* Every binding this repo's runtime.toml names has to be answered by the
   embedded catalog, because nothing else answers. *)
let with_deployment_agent_core_model_catalog f =
  Fun.protect
    ~finally:Llm_provider.Catalog_snapshot.reset
    (fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       match (Llm_provider.Catalog_snapshot.models (Llm_provider.Catalog_snapshot.current ())) with
       | None -> fail "embedded catalog should load"
       | Some catalog -> f catalog)

(* The bindings a config loads, read while they are the process's runtimes
   and put back after. *)
let with_config_runtimes ?(environment = []) ~label path read =
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let startup_state = Runtime_startup_state.get () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      Runtime_startup_state.set startup_state)
  @@ fun () ->
  (* A binding's key is read here, once, when the runtime loads it, and the
     exact slot carries that key rather than reading the name again. So the
     credentials a scenario has are the process environment around this load.
     [None] unsets a name the suite's shell may have exported. *)
  let rec with_environment = function
    | [] -> fun f -> f ()
    | (name, value) :: rest ->
      fun f -> Masc_test_deps.with_process_env name value (fun () -> with_environment rest f)
  in
  with_environment environment @@ fun () ->
  match Runtime.init_default ~config_path:path with
  | Error detail -> failf "%s: runtime bindings should initialize: %s" label detail
  | Ok () -> read (Runtime.get_runtimes ())
;;

(* A lane slot names a runtime binding, so the slots a config declares are its
   bindings. The server's own derivation answers which, and this asks it
   instead of keeping a second copy beside it: the copy is how a slot came to
   run on a different wire than the Keeper requests of the same binding
   (#37674). Loading the bindings is what makes them targets, so a binding
   this config disables has no slot here -- the same answer the server
   gives. *)
let declared_targets_of_config_path ?environment ~label path =
  with_config_runtimes ?environment ~label path (fun runtimes ->
    match Runtime_exact_output_publication.exact_output_targets runtimes with
    | Ok targets -> targets
    | Error refusal -> failf "%s: %s" label (Runtime_account_access.refusal_to_string refusal))
;;

let snapshot_of_config ?environment ~label path =
  match
    Exact_output.load_resolver_snapshot
      ~target_binding_policy:Exact_output.Exclude_unbound_targets
      ~catalog:
        (Exact_output.Embedded_with_targets
           (declared_targets_of_config_path ?environment ~label path))
      ()
  with
  | Ok snapshot -> snapshot
  | Error _ -> failf "%s: embedded catalog plus runtime bindings should load" label
;;

(* What the one service of a text says of its one model. *)
let described_model_spec (config : Runtime_schema.config) =
  match config.orders.services with
  | [ { Runtime_schema.models = [ { Runtime_schema.spec; _ } ]; _ } ] -> spec
  | _ -> fail "exactly one service must describe exactly one model"

let with_model_catalog_content content f =
  let path = Filename.temp_file "agent_core-provider-qualified-models" ".toml" in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       (try Sys.remove path with
        | _ -> ())
       )
    (fun () ->
       match Llm_provider.Model_catalog.load_file path with
       | Error msg -> failf "provider-qualified AGENT_CORE model catalog should load: %s" msg
       | Ok catalog ->
         (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
         f ())

(* Config edits now publish the same catalog-validated state as bootstrap.
   These cap/official-client cases declare their synthetic HTTP models too. *)
let with_config_save_model_catalog f =
  let row id = Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"local\"\nbase = \"openai_chat\"\nmax_context_tokens = 1024\n" id in
  with_model_catalog_content (String.concat "\n" (List.map row ["sample"; "lane"; "dormant"])) f

let render_parse_errors errs =
  errs
  |> List.map (fun (err : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" err.path err.message)
  |> String.concat "\n"
;;

(* [admission-priority-run-limit] is declared on the provider and orders the
   permit queue its [max-concurrent] makes. *)
let run_limit_config ~run_limit ~max_concurrent =
  Printf.sprintf
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     admission-priority-run-limit = %s\n\
     %s\n\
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
    run_limit
    max_concurrent
;;

let with_temp_runtime_toml content f =
  let path = Filename.temp_file "runtime" ".toml" in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
       (try Sys.remove path with
        | _ -> ())
       )
    (fun () -> f path)

let with_fake_runtime_model_catalog f =
  let content =
    "[[models]]\n\
     model_id = \"chat\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"libr\"\n\
     base = \"ollama\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"no-cap\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 1024\n\
     \n\
     [[models]]\n\
     model_id = \"capped\"\n\
     base = \"openai_chat\"\n\
     max_context_tokens = 1024\n"
  in
  let path = Filename.temp_file "agent_core-models" ".toml" in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       (try Sys.remove path with
        | _ -> ())
       )
    (fun () ->
       match Llm_provider.Model_catalog.load_file path with
       | Error msg -> failf "fake AGENT_CORE model catalog should load: %s" msg
       | Ok catalog ->
         (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
         f ())

(* The catalog answers for a model no table describes, once it has a row for
   the service. *)
let ollama_cloud_provider_row =
  "[[providers]]\n\
   id = \"ollama_cloud\"\n\
   kind = \"openai_compat\"\n\
   base_url = \"https://ollama.com/v1\"\n\
   request_path = \"/chat/completions\"\n\
   auth = \"none\"\n\
   capabilities_base = \"openai_chat\"\n\
   \n"

let scoped_account ~http =
  if http then "protocol = \"openai-compatible-http\"\nkind = \"openai_compat\"\nendpoint = \"http://127.0.0.1:1/v1\"\ncredentials = { type = \"inline\", value = \"fixture\" }"
  else "protocol = \"codex-app-server\"\ncommand = \"codex\"\naccount-home = \"/tmp/context-fixture-account\""
;;

let scoped_context_config ?(provider_context = "") ?(order_context = "")
    ?(model_context = "max-context = 272000") ?(http = false) () =
  let service, tools = if http then "scoped", "tools-support = false" else "codex", "" in
  Printf.sprintf
    {|[providers.scoped]
%s
%s
[runtime]
default = "main"
[runtime.orders.main]
%s
steps = [{ service = "%s", model = "scoped-context-fixture" }]
[runtime.services.%s.models.scoped-context-fixture]
%s
%s
[runtime.services.%s.models.scoped-context-fixture.capabilities]
supports-tool-choice = true
|}
    (scoped_account ~http) provider_context order_context service service model_context tools service
;;
