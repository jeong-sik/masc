(* One provider row, two wires. ollama_cloud declares
   [identity_kinds = ["ollama"; "openai_compat"]], so the row alone cannot say
   which surface a deployment reaches — only its binding can. The exact-output
   slot used to read the row and ran on the native /api/chat surface while the
   same binding's Keeper requests ran on the OpenAI-compatible one, which is
   what refused the Librarian's first slot on every run from 2026-09-19
   (#37674). These cases declare the same model once per protocol, and once
   per reasoning stance, and watch where each one lands. *)
open Alcotest
open Masc
module EO = Agent_core.Exact_output
module Resolver = Llm_provider.Exact_output_resolver
module Plan = Llm_provider.Exact_output_plan
module PC = Llm_provider.Provider_config
module Registry = Runtime_exact_output_registry

let lane_id = "librarian_exact"
let messages = [ Llm_provider.Types.user_msg "Return one JSON object." ]

let requirement =
  EO.make_output_requirement
    ~schema:(`Assoc [ "type", `String "object" ])
    ~minimum_guarantee:EO.Json_syntax
;;

let require_ok label = function
  | Ok value -> value
  | Error _ -> fail label
;;

(* The live shape of the binding this defect was found on: the Librarian's
   cheap HTTP slot. [stance] is how its step answers a wire that turns
   reasoning on by itself — the two answers such a wire accepts. *)
(* Plan admission refuses an Exact target without a body deadline
   (Missing_deadline), so the fixture provider declares one. No request
   leaves the process, so the value only has to be positive and finite. *)
let exact_body_timeout_s = 180.0

(* What the step asks of reasoning, and the thinking control the service's
   table states for the model. *)
type stance =
  { effort : string option
  ; thinking_control_format : string
  }

let runtime_id stance =
  String.concat "-" ("ollama_cloud.deepseek-v4.1-flash" :: Option.to_list stance.effort)
;;

let runtime_toml ~provider_headers ~protocol ~endpoint ~stance ~lane_slot =
  let provider_headers =
    match provider_headers with
    | [] -> ""
    | headers ->
      "[providers.ollama_cloud.headers]\n"
      ^ String.concat
          ""
          (List.map (fun (name, value) -> Printf.sprintf "%S = %S\n" name value) headers)
  in
  Printf.sprintf
    {|[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "ollama_cloud", model = "deepseek-v4.1-flash"%s }]
[runtime.services.ollama_cloud.models."deepseek-v4.1-flash"]
tools-support = true
thinking-support = true
[runtime.services.ollama_cloud.models."deepseek-v4.1-flash".capabilities]
thinking-control-format = %S
%s
[providers.ollama_cloud]
protocol = %S
endpoint = %S
connect-timeout-s = 180.0
exact-body-timeout-s = %.1f
[providers.ollama_cloud.credentials]
type = "env"
key = "OLLAMA_CLOUD_API_KEY"
%s|}
    (Option.fold ~none:"" ~some:(Printf.sprintf ", effort = %S") stance.effort)
    stance.thinking_control_format
    (String.concat
       "\n"
       (List.map
          (fun lane ->
             Printf.sprintf
               "[runtime.exact_output_lanes.%s]\nslots = [%S]\nmax_output_tokens = 4096"
               lane lane_slot)
          (List.sort_uniq
             String.compare
             (lane_id :: Standalone_lane.required_ids))))
    protocol
    endpoint
    exact_body_timeout_s
    provider_headers
;;

(* A named depth, plus the capability block every slot in the shipped seed
   carries — which is what makes the binding hold a capability override, the
   branch a deployment actually takes. *)
let declared_effort = { effort = Some "low"; thinking_control_format = "reasoning-effort" }

(* The other answer: a step that names no depth, so the provider's own default
   carries the request. The model's table then states that its request axis
   carries no thinking control, because the effort field is the only one this
   wire has and the step is declining to use it. *)
let rides_provider_default = { effort = None; thinking_control_format = "none" }

type publication = Boot_config | Explicit_file | Captured_observation

(* What every case reads its runtime.toml under: no ambient base path,
   config directory or model catalog, the embedded catalog published, and a
   key for the binding's credential that no request carries off the
   process. *)
let with_fixture_root f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OLLAMA_CLOUD_API_KEY" (Some "synthetic-no-network")
  @@ fun () ->
  let root = Filename.temp_dir "exact-binding-wire-" "" in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      (Llm_provider.Catalog_snapshot.publish previous_catalog);
      Fs_compat.remove_tree root)
    (fun () ->
       (Llm_provider.Catalog_snapshot.reset ());
       f root)
;;

let with_runtime ?(publication = Boot_config) ?(provider_headers = []) f =
  with_fixture_root @@ fun root ->
  let previous_runtime = Runtime.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  Fun.protect
    ~finally:(fun () ->
      Registry.unpublish () |> require_ok "unpublish fixture registry";
      Runtime.For_testing.restore previous_runtime;
      Runtime_startup_state.set previous_startup)
    (fun () ->
       let ambient_runtime =
         Filename.concat (Config_dir_resolver.base_path_config_root ~cwd:root root)
           "runtime.toml" in
       let load ~protocol ~endpoint ~stance =
         let path = Filename.concat root
             (match publication with Boot_config -> "runtime.toml"
               | Explicit_file | Captured_observation -> "manual-probe.toml") in
         Fs_compat.save_file path
           (runtime_toml ~provider_headers ~protocol ~endpoint ~stance
              ~lane_slot:(runtime_id stance));
         (match publication with
          | Boot_config -> ()
          | Explicit_file | Captured_observation ->
            Fs_compat.mkdir_p (Filename.dirname ambient_runtime);
            Fs_compat.save_file ambient_runtime
              (runtime_toml ~provider_headers ~protocol ~endpoint ~stance
                 ~lane_slot:"ambient.missing"));
         let observation = match publication with
           | Boot_config | Explicit_file ->
             Runtime.init_default ~config_path:path |> require_ok "runtime initialization";
             None
           | Captured_observation ->
             let observation=Runtime.load_config_observation ~runtime_config_path:path ()
               |> require_ok "observe explicit configuration" in
             ignore (Runtime.init_default_degraded_observation observation
               |> Result.map_error Runtime.strict_init_error_to_string
               |> require_ok "initialize captured configuration");
             Some observation in
         let keeper_config =
           match Runtime.get_runtimes () with
           | [ runtime ] ->
             (match runtime.Runtime_instance.execution with
              | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
              | Runtime_execution.Codex_app_server _
              | Runtime_execution.Claude_code _
              | Runtime_execution.Acp _ -> fail "expected the HTTP runtime")
           | _ -> fail "expected one runtime"
         in
         (match publication,observation with
          | Explicit_file,None ->
            Masc_test_deps.with_workspace root (fun () ->
              check (option string) "ambient resolver points to conflicting file"
                (Some ambient_runtime) (Runtime.config_path ());
              Server_runtime_bootstrap.publish_exact_output_registry_from_file
                ~config_path:path)
          | Boot_config,None ->
            Server_runtime_bootstrap.For_testing.configure_exact_output_registry ~config_root:root ()
          | Captured_observation,Some observation ->
            (* The path no longer contains the observed lane table. Reopening
               it would either admit the wrong lane or reject the experiment. *)
            Fs_compat.save_file path "this is deliberately invalid TOML [";
            Server_runtime_bootstrap.publish_exact_output_registry_from_observation observation
          | (Boot_config | Explicit_file),Some _ | Captured_observation,None ->
            fail "publication fixture lost its configuration observation");
         let registry = Registry.current () |> require_ok "published registry" in
         let admitted =
           match Registry.resolve_lane registry ~lane_id with
           | Ok { slots = [ Registry.Http slot ] } -> slot.admitted_target
           | Ok _ | Error _ -> fail "expected one admitted Librarian slot"
         in
         keeper_config, admitted
       in
       f load)
;;

(* The frozen exact target for this binding, read through the resolver's own
   types so the wire and the typed preflight verdict are both visible. The
   slot declaration is the one the server builds at boot and on every config
   commit ([Runtime.exact_output_targets]): the binding,
   carrying the thinking support its model row declares. *)
let exact_view (keeper : PC.t) =
  let declared : Resolver.declared_target =
    { target_ref = "ollama_cloud.deepseek-v4.1-flash"
    ; binding = { keeper with PC.enable_thinking = Some true }
    ; credential = Resolver.Credential_resolved keeper.PC.api_key
    ; body_timeout_s = Some exact_body_timeout_s
    ; model_declaration = Resolver.No_model_declaration
    }
  in
  let snapshot =
    Resolver.load_resolver_snapshot
      ~catalog:(Resolver.Embedded_with_targets [ declared ])
      ()
    |> require_ok "resolver snapshot"
  in
  Resolver.admit_target_ref snapshot declared.target_ref
  |> require_ok "admitted target"
  |> Resolver.projection_target
;;

let check_wire label ~(keeper : PC.t) ~(exact : PC.t) =
  check
    string
    (label ^ ": the exact slot speaks the Keeper's wire")
    (PC.string_of_provider_kind keeper.kind)
    (PC.string_of_provider_kind exact.kind);
  check string (label ^ ": same endpoint") keeper.base_url exact.base_url;
  check string (label ^ ": same request path") keeper.request_path exact.request_path
;;

let preflight (projected : Resolver.projection_target) =
  Plan.preflight
    ~config:projected.config
    ~declared_headers:projected.declared_headers
    ~messages
    ~body_timeout_s:projected.body_timeout_s
    ~anthropic_thinking_control:projected.anthropic_thinking_control
;;

(* ollama.com/v1 takes the categorical effort this row declares, so the slot
   both matches its Keeper's wire and passes the preflight the native surface
   refuses. *)
let test_openai_compatible_binding_reaches_its_own_wire () =
  with_runtime
  @@ fun load ->
  let keeper, admitted =
    load
      ~protocol:"openai-compatible-http"
      ~endpoint:"https://ollama.com/v1"
      ~stance:declared_effort
  in
  let projected = exact_view keeper in
  check_wire "openai-compatible" ~keeper ~exact:projected.config;
  check
    string
    "the binding's wire is the OpenAI-compatible one"
    "openai_compat"
    (PC.string_of_provider_kind projected.config.kind);
  check
    bool
    "the declared effort is admitted on that wire"
    true
    (List.mem
       Llm_provider.Reasoning_effort.Low
       (Option.value
          projected.capabilities.Llm_provider.Capabilities.accepted_reasoning_efforts
          ~default:[]));
  (match preflight projected with
   | Ok _ -> ()
   | Error _ -> fail "the compatible wire should build this request");
  match EO.project_request_body ~target:admitted ~messages requirement with
  | Ok (_ : EO.request_body_projection) -> ()
  | Error error -> failf "exact projection refused: %s" (EO.admission_error_reason error)
;;

(* The native binding of the same model. Its wire carries the thinking state
   in a control with no effort ladder, so the declared effort cannot be sent —
   the outcome the OpenAI-compatible binding above must not inherit. Every
   Keeper turn and every exact request on this binding would be refused
   before dispatch, so the configuration is refused when it is read and names
   the step (#48276); no slot is ever built on it. *)
let test_native_binding_cannot_load_the_effort_its_wire_lacks () =
  with_fixture_root
  @@ fun root ->
  let path = Filename.concat root "runtime.toml" in
  Fs_compat.save_file
    path
    (runtime_toml
       ~provider_headers:[]
       ~protocol:"ollama-http"
       ~endpoint:"https://ollama.com"
       ~stance:declared_effort
       ~lane_slot:(runtime_id declared_effort));
  match Runtime.load_list ~config_path:path with
  | Error
      (Runtime_config_error.Orders_refused
        [ Runtime_config_error.Step_refused
            { order; index; fault = Runtime_config_error.Request_refused _; step = _ }
        ]) ->
    check (pair string int) "the step on the native wire is the refused one" ("main", 0)
      (order, index)
  | Error failure ->
    failf
      "refused for another reason: %s"
      (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
  | Ok _ -> fail "the native wire has no effort ladder, so this binding cannot load"
;;

(* The steps that ride the provider's default instead of naming a depth. The
   OpenAI-compatible wire turns reasoning on when a request carries no
   control, so it takes this stance as the answer — but only if the stance
   survives the trip from the binding into the exact request (#37674). *)
let test_a_row_that_rides_the_provider_default_still_projects () =
  with_runtime
  @@ fun load ->
  let keeper, admitted =
    load
      ~protocol:"openai-compatible-http"
      ~endpoint:"https://ollama.com/v1"
      ~stance:rides_provider_default
  in
  let projected = exact_view keeper in
  check_wire "rides-provider-default" ~keeper ~exact:projected.config;
  check
    bool
    "the binding's reasoning stance reaches the exact request"
    true
    projected.config.reasoning_uncontrolled;
  (match preflight projected with
   | Ok _ -> ()
   | Error _ -> fail "a stated stance is an answer this wire accepts");
  match EO.project_request_body ~target:admitted ~messages requirement with
  | Ok (_ : EO.request_body_projection) -> ()
  | Error error -> failf "exact projection refused: %s" (EO.admission_error_reason error)
;;

let test_explicit_file_wins_over_ambient_config () =
  with_runtime ~publication:Explicit_file @@ fun load ->
  let keeper, admitted =
    load ~protocol:"openai-compatible-http" ~endpoint:"https://ollama.com/v1"
      ~stance:declared_effort
  in
  let projected = EO.projection_target admitted in
  check_wire "explicit file" ~keeper ~exact:projected.config
;;

let test_observation_survives_source_file_change () =
  with_runtime ~publication:Captured_observation @@ fun load ->
  let keeper, admitted =
    load ~protocol:"openai-compatible-http" ~endpoint:"https://ollama.com/v1"
      ~stance:declared_effort in
  let projected = EO.projection_target admitted in
  check_wire "captured observation after path corruption" ~keeper ~exact:projected.config
;;

(* OpenCode Go answers 400 MissingSessionID to a request without its
   [x-opencode-session] header. The Keeper requests on such a binding carried
   it, but the exact slot was built with no headers at all, so every
   Librarian and Board call on that slot was refused (11-04). The exact
   request now carries what the binding declares; the plan keeps writing the
   entity headers itself. *)
let test_declared_provider_headers_reach_the_exact_request () =
  with_runtime ~provider_headers:[ "x-opencode-session", "masc-keeper-fleet" ]
  @@ fun load ->
  let keeper, admitted =
    load
      ~protocol:"openai-compatible-http"
      ~endpoint:"https://ollama.com/v1"
      ~stance:declared_effort
  in
  check
    (option string)
    "the Keeper request carries the declared header"
    (Some "masc-keeper-fleet")
    (List.assoc_opt "x-opencode-session" keeper.PC.headers);
  let projected = EO.projection_target admitted in
  check
    (list (pair string string))
    "the exact slot carries the same declared header and no entity header"
    [ "x-opencode-session", "masc-keeper-fleet" ]
    (projected.declared_headers :> (string * string) list);
  match preflight (exact_view keeper) with
  | Ok _ -> ()
  | Error _ -> fail "declared headers are not caller-supplied headers"
;;

let () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  run
    "Exact binding wire"
    [ ( "wire"
      , [ test_case
            "a binding's declared headers reach its exact request"
            `Quick test_declared_provider_headers_reach_the_exact_request
        ; test_case
            "captured configuration still publishes its lane after the path changes"
            `Quick test_observation_survives_source_file_change
        ; test_case
            "an explicit noncanonical file overrides conflicting ambient lanes"
            `Quick test_explicit_file_wins_over_ambient_config
        ; test_case
            "an OpenAI-compatible binding runs its exact slot on that wire"
            `Quick
            test_openai_compatible_binding_reaches_its_own_wire
        ; test_case
            "a native binding of the same model cannot load an effort its wire lacks"
            `Quick
            test_native_binding_cannot_load_the_effort_its_wire_lacks
        ; test_case
            "a row that rides the provider's reasoning default still projects"
            `Quick
            test_a_row_that_rides_the_provider_default_still_projects
        ] )
    ]
;;
