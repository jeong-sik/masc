(** Every tool a keeper is handed must be one the approval policy can
    classify.

    [Keeper_tool_approval_policy.verdict_for] resolves a name through
    [Keeper_tool_descriptor] and asks when nothing owns it. That reject is the
    right answer for a name this build genuinely cannot classify, and the
    wrong one for a tool the bundle hands the model on purpose — the operator
    is asked about a call the policy simply failed to recognise, with a reason
    that tells them nothing they can act on.

    A tool built outside the descriptor registry is such a tool. The nearest
    test partitions [Descriptor.public_names ()]
    — the seven LLM-native names — against a hard-coded answer, and never
    looks at the bundle. So this walks the bundle the keeper actually gets and
    fails on any name the policy cannot place, whatever the reason it was
    added.

    The same bundle is walked once more for a rule a provider applies to the
    whole tool list: no input schema holds [$ref] or [$defs]. *)

open Alcotest
open Masc

module Policy = Keeper_tool_approval_policy

let with_publication_recovery_registry
      ?(install_eio_context = false)
      ?(http_pool = false)
      ~registry_root
      f
  =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let use_registry () =
    Masc_test_deps.with_publication_recovery_registry
      ~sw
      ~fs:(Eio.Stdenv.fs env)
      ~registry_root
      (fun registry -> f registry (Eio.Stdenv.net env) sw)
  in
  let use_registry =
    if http_pool
    then fun () -> Masc_http_client.with_scoped_pool ~sw ~env use_registry
    else use_registry
  in
  if install_eio_context then
    Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
      ~mono_clock:env#mono_clock use_registry
  else use_registry ()
;;

let publication_recovery_turn_context ~registry ~keeper_name =
  Keeper_publication_recovery_availability.
    { provider = Masc_test_deps.publication_recovery_provider registry
    ; keeper_name
    }
;;

(* agent_name is not free-form: keeper_meta_json_parse rejects a meta whose
   agent_name is not "keeper-<name>-agent". Derived the way production does. *)
let make_meta ~name () : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
          [ "name", `String name
          ; "trace_id", `String "test-trace-bundle-classifiable"
          ])
  with
  | Ok meta -> meta
  | Error e -> failf "make_meta failed: %s" e
;;

let instruction_document =
  "---\nname: gate-instruction\ndescription: what the gate reads\n---\n\ndistinctive gate-instruction body\n"
;;

let skill_snapshot_documents =
  [ "gate-instruction", instruction_document
  ; "gate-other", "---\nname: gate-other\ndescription: another Skill\n---\n\nother body\n"
  ]
;;

let build_skill_snapshot ?(skills_lines = "") documents =
  let source_config =
    match
      Skill_source_config.parse_text
        (Printf.sprintf
           "[skills]\nresource-read-max-bytes = 16384\n%s[[skills.sources]]\nid = \"bundle-fixture\"\nanchor = \"base-path\"\npath = \"skills\"\naccess = \"read-only\"\n"
           skills_lines)
    with
    | Ok config -> config
    | Error _ -> fail "bundle Skill source config was rejected"
  in
  let source =
    match source_config.sources with
    | [ source ] -> source
    | _ -> fail "bundle Skill source count changed"
  in
  let resolved =
    Skill_source_config.resolve ~base_path:"/workspace" ~user_home:None source
  in
  let scan : Skill_catalog_snapshot.source_scan =
    { source = resolved
    ; observation =
        Skill_catalog_snapshot.Source_ready
          { resolved_path = "/workspace/skills"
          ; candidates = List.length documents
          }
    ; candidates =
        List.map
          (fun (directory, source_text) ->
             Skill_catalog_snapshot.Candidate_document { directory; source_text })
          documents
    }
  in
  match Skill_catalog_snapshot.configured ~config:source_config [ scan ] with
  | Ok snapshot -> snapshot
  | Error _ -> fail "bundle Skill snapshot was rejected"
;;

(* [skills_lines] are written under [skills], above the source table. *)
let skill_snapshot_and_catalog ?(skills_lines = "") () =
  let snapshot = build_skill_snapshot ~skills_lines skill_snapshot_documents in
  match Keeper_skill_catalog.of_snapshot snapshot with
  | catalog, [] -> snapshot, catalog
  | _, _ :: _ -> fail "bundle Skill snapshot projection was rejected"
;;

let instruction_reference () =
  let source_id =
    match Skill_source_config.source_id_of_string "bundle-fixture" with
    | Ok source_id -> source_id
    | Error detail -> fail detail
  in
  let package_id =
    match Skill_reference.package_id_of_directory "gate-instruction" with
    | Ok package_id -> package_id
    | Error _ -> fail "invalid instruction fixture package"
  in
  Skill_reference.make
    ~identity:
      (Skill_reference.make_identity
         ~source_id
         ~package_id
         ~name:"gate-instruction")
    ~content_revision:
      (Skill_reference.content_revision_of_source_text instruction_document)
;;

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  n = 0 || scan 0
;;

(* An attached work service's tools reach the bundle from outside the
   descriptor registry, and the policy places them from what the service said
   about each. Included here rather than only where they are built: this is
   the gate that walks what the model is actually handed, and a later path
   that hands one out without recording its annotation would make every call
   ask with a reason nobody can act on. *)
let identity_tools ?(extra_reads = []) () =
  let declaration =
    {|
id = "atlassian"
label = "Atlassian"
mcp_url = "https://mcp.atlassian.com/v2/mcp"
access_token_env = "ATLASSIAN_ACCESS_TOKEN"
expires_at_env = "ATLASSIAN_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.atlassian/refresh_token"
renew_before_sec = 600

[authorize_params]
audience = "api.atlassian.com"
|}
  in
  let provider =
    match Keeper_oauth_provider.load ~file_name:"atlassian" ~contents:declaration with
    | Ok provider -> provider
    | Error e ->
      failf "the gate's own declaration must parse: %s"
        (Keeper_oauth_provider.error_to_string e)
  in
  let schema =
    `Assoc [ "type", `String "object"; "properties", `Assoc [] ]
  in
  let catalog =
    { Keeper_identity_tools.provider_id = "atlassian"
    ; provider_label = "Atlassian"
    ; discovered_at = 0.0
    ; tools =
        (* One of each thing a service can say, so the gate covers all three
           arms rather than the convenient one. *)
        [ { Mcp_client.name = "readsOnly"; output = Mcp_output_contract.empty; description = "reads"
          ; input_schema = schema; read_only = Some true }
        ; { Mcp_client.name = "mayWrite"; output = Mcp_output_contract.empty; description = "writes"
          ; input_schema = schema; read_only = Some false }
        ; { Mcp_client.name = "saidNothing"; output = Mcp_output_contract.empty; description = "unannotated"
          ; input_schema = schema; read_only = None }
        ]
        @ List.map (fun name ->
            { Mcp_client.name = name; output = Mcp_output_contract.empty; description = "reads"
            ; input_schema = schema; read_only = Some true }) extra_reads
    }
  in
  (Keeper_identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider catalog)
    .Keeper_identity_tools.offered
;;

(* [turn_context] is the turn's evidence for a judge. A bundle built with it
   also has the clock and the HTTP pool a turn has. *)
let with_bundle_tools
      ?turn_context
      ?(agent_core = false)
      ?skills_lines
      ?(extra_inventory_documents = [])
      ?(skill_names = None)
      ?(current_task_id = None)
      ?(tool_deny = [])
      ?(addon_exports = [])
      ?agent_cell
      ?(with_identity_surface = true)
      ?(extra_reads = [])
      ?attached_tool_allow
      ?(install_eio_context = false)
      ?(check_bundle = fun _config _bundle _net _sw -> ())
      ?(check_on_demand = fun _ -> ())
      f
  =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc_test_bundle_classifiable_%d" (Random.int 1_000_000))
  in
  (try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists dir then Fs_compat.remove_tree dir)
    (fun () ->
       let config = Workspace.default_config dir in
       let meta = make_meta ~name:"bundle-classifiable" () in
       let current_task_id = Option.map (fun task_id ->
         match Keeper_id.Task_id.of_string task_id with
         | Ok task_id -> task_id | Error detail -> fail detail) current_task_id in
       let meta = {meta with current_task_id} in
       let skill_snapshot, skill_catalog =
         skill_snapshot_and_catalog ?skills_lines ()
       in
       let inventory_snapshot =
         match extra_inventory_documents with
         | [] -> skill_snapshot
         | extra ->
           build_skill_snapshot ?skills_lines
             (skill_snapshot_documents @ extra)
       in
       let trace_id = meta.runtime.trace_id in
       let session_dir =
         Keeper_fs.keeper_session_dir
           config
           (Keeper_id.Trace_id.to_string trace_id)
       in
       Unix.mkdir session_dir 0o700;
       let ctx_snapshot =
         Keeper_context_runtime.create ~eio:false ~system_prompt:"test"
       in
       with_publication_recovery_registry ~install_eio_context
         ~http_pool:(Option.is_some turn_context) ~registry_root:dir
       @@ fun publication_recovery_registry net sw ->
       Option.iter (fun _ ->
         (* Load receipts read the current Task from the same Owner projection
            as a running Keeper, rather than from the frozen bundle metadata. *)
         (match Keeper_owner_registry.install_from_store
                  ~sw ~operation_runner:None config with
          | Ok 0 -> ()
          | Ok count -> failf "expected an empty Keeper inventory, got %d owners" count
          | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
         match Keeper_owner_registry.create_meta ~base_path:config.base_path meta with
         | Ok (Some _) -> ()
         | Ok None -> fail "fixture Owner did not persist its Keeper metadata"
         | Error error -> fail (Keeper_owner_registry.command_error_to_string error))
         agent_cell;
       let publication_recovery =
         publication_recovery_turn_context
           ~registry:publication_recovery_registry
           ~keeper_name:meta.name
       in
       let capability_surface =
         Keeper_capability_surface.create_with_descriptors
           ~tool_descriptors:(Keeper_tool_descriptor.all_descriptors ()
             @ List.map Keeper_lane_addon_descriptor.create addon_exports)
           ~tool_deny
           ~skill_names
           ~global_skill_catalog:skill_catalog
           ~skill_inventory:(Keeper_skill_inventory.of_snapshot inventory_snapshot)
       in
       let receipt_context = Keeper_context_core.agent_core_context_of_context ctx_snapshot in
       let load_receipts =
         match Keeper_tool_load_receipts.restore
                 ~source:receipt_context ~target:receipt_context with
         | Ok restored -> restored
         | Error error -> fail (Keeper_tool_load_receipts.error_to_string error)
       in
       let bundle =
         Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface ~principal:None
           ~release_post:(fun _ ~draft:_ -> Ok ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot
           ?clock:(Option.bind turn_context (fun _ -> Eio_context.get_clock_opt ()))
           ?gate_context:turn_context
           ~turn_sandbox_factory:(Keeper_sandbox_factory.create ~config ~meta ())
           ~capability_surface
           ?identity_surface:
             (if with_identity_surface then Some
             { Masc.Keeper_tools_agent_core.offered =
                 (Masc.Keeper_identity_tool_allow.apply ~allow:attached_tool_allow
                    (identity_tools ~extra_reads ())).kept
             ; agent_cell = Option.value ~default:(ref None) agent_cell
             ; history = []
             ; load_receipts
             ; keeper_turn_id = 1
             } else None)
           () |> Result.get_ok
       in
       Option.iter (fun cell -> cell := Some (Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
         ~config:(Agent_core.Types.default_config ~model:"fixture-model")
         ~net ~tools:bundle.agent_core_tools ())) agent_cell;
       Fun.protect ~finally:bundle.cleanup (fun () ->
         check_bundle config bundle net sw;
         check_on_demand bundle.on_demand_tool_names;
         f
           config
           meta
           skill_snapshot
           ()
           capability_surface
           (if agent_core then bundle.agent_core_tools else bundle.tools)))
;;

let with_bundle f =
  with_bundle_tools
  @@ fun _config _meta _skill_snapshot () _surface tools ->
  f ()
    (List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) tools)
;;


let test_the_bundle_is_the_model_visible_surface () =
  with_bundle_tools
  @@ fun _config _meta _skill_snapshot () _surface tools ->
  let names =
    List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) tools
  in
  check bool "board Tool remains executable" true (List.mem "masc_board_list" names);
  check bool "Read is in the bundle, like every model-visible Tool" true
    (List.mem "Read" names)
;;

let check_stored_image_reader_is_callable_with_read_authority ~agent_core ~name ~input ~handler =
  (* This authority oracle exercises the eager fallback. Deferred loading is
     exercised with the real Agent and loader in the projection tests below. *)
  with_bundle_tools ~agent_core ~with_identity_surface:false
  @@ fun _config _meta _snapshot _plan_index surface tools ->
  let tool =
    match
      List.find_opt (fun (tool : Agent_core.Tool.t) -> tool.schema.name = name) tools
    with
    | Some tool -> tool
    | None -> fail "the stored-image reader is absent from the production bundle"
  in
  let descriptor =
    match Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
            ~tool_name:tool.schema.name ~input with
    | Some (Ok (descriptor, prepared)) ->
      check bool "artifact and query reach the reader unchanged" true (prepared = input);
      descriptor
    | Some (Error _) | None -> fail "the model-visible reader call does not resolve"
  in
  check bool "the model call reaches the existing vision handler" true
    (descriptor.runtime_handler = handler);
  check bool "the reader is active in the frozen turn surface" true
    (List.exists
       (fun (capability : Keeper_capability_surface.tool_capability) ->
          capability.descriptor.id = descriptor.id
          && capability.availability = Keeper_capability_surface.Active)
       (Keeper_capability_surface.tool_capabilities surface));
  check (option bool) "image analysis retains read-only authority" (Some true)
    (Keeper_tool_descriptor.readonly_static_hint descriptor);
  check bool "catalog requires read-state permission only" true
    ((Tool_catalog.metadata name).required_permission = Masc_domain.CanReadState);
  match Policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty ~tool_name:name ~input with
  | Policy.Run -> ()
  | Policy.Ask { because } -> failf "stored-image reading asks for approval: %s" because
;;

let test_stored_image_reader_is_callable_with_read_authority () =
  List.iter (fun agent_core ->
    check_stored_image_reader_is_callable_with_read_authority ~agent_core
      ~name:"keeper_analyze_image"
      ~input:(`Assoc [ "artifact", `String "image-handle"; "query", `String "Read the chart" ])
      ~handler:Keeper_tool_descriptor.Tool_analyze_image;
    check_stored_image_reader_is_callable_with_read_authority ~agent_core
      ~name:"keeper_image_read"
      ~input:(`Assoc [ "artifact", `String "image-handle" ])
      ~handler:Keeper_tool_descriptor.Tool_read_image)
    [true; false]
;;

(* The handler is the tool. Reading only its schema would let a tool that
   answers nothing pass for one that works. *)
let tool_invocation ~tool_use_id (tool : Agent_core.Tool.t) =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id
      ~turn:0
      ~schedule:
        { planned_index = 0
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Agent_core.Tool_contract.Serial
        }
      ~completion:(Agent_core.Tool.completion tool)
;;

let run_tool ?(tool_use_id = "bundle-instruction-activation")
      (tool : Agent_core.Tool.t) input =
  let invocation = tool_invocation ~tool_use_id tool in
  match
    tool.handler
      (Agent_core.Tool.Execution_env.create ~invocation ())
      input
  with
  | Ok output -> output.Agent_core.Llm_provider.Types.content
  | Error err -> err.Agent_core.Llm_provider.Types.message
;;

let test_addon_exports_load_into_the_running_agent () =
  let name = "fixture_addon_command" in
  let tool = match Mcp_protocol.Mcp_types.tool_of_yojson
      (`Assoc ["name", `String name; "description", `String "Call the attached fixture";
        "inputSchema", `Assoc ["type", `String "object";
          "properties", `Assoc ["value", `Assoc ["type", `String "string"]];
          "required", `List [`String "value"]; "additionalProperties", `Bool false]]) with
    | Ok tool -> tool | Error detail -> fail detail in
  let export = Lane_addon_tool_export.create
      ~owner:(Lane_addon_tool_export.create_owner ~installation_id:"fixture"
        ~package_id:"fixture" ~instance_id:"deferred-fixture") ~tool in
  let cell = ref None in
  with_bundle_tools ~agent_core:true ~addon_exports:[export] ~agent_cell:cell
    (fun _config _meta _snapshot _index _surface tools ->
      let agent = match !cell with Some agent -> agent | None -> fail "agent was not installed" in
      let callable name = Agent_core.Tool_set.mem name (Agent_core.Agent.tools agent) in
      check bool "unrequested Addon schema is absent from provider tools" false (callable name);
      let loader = match List.find_opt (fun (tool : Agent_core.Tool.t) ->
          tool.schema.name = Keeper_identity_tool_search.tool_name) tools with
        | Some tool -> tool | None -> fail "deferred Addon has no loader" in
      let invocation = tool_invocation ~tool_use_id:"bundle-addon-load" loader in
      (match Agent_core.Tool.execute ~invocation loader (`Assoc ["names", `List [`String name]]) with
       | Ok _ -> () | Error error -> fail error.Agent_core.Types.message);
      check bool "requested Addon becomes callable in the same agent" true (callable name);
      let loaded = match Agent_core.Tool_set.find name (Agent_core.Agent.tools agent) with
        | Some tool -> tool | None -> fail "loaded Addon disappeared" in
      check bool "loading keeps the original exported schema" true
        (loaded.schema.input_schema = Some tool.input_schema));
  with_bundle_tools ~agent_core:false ~addon_exports:[export]
    ~check_on_demand:(fun names ->
      check bool "official-client metadata defers the exported Addon tool" true
        (List.mem name names))
    (fun _config _meta _snapshot _index _surface tools ->
      check bool "fixed-tool runtimes retain the complete Addon schema" true
        (List.exists (fun (tool : Agent_core.Tool.t) -> tool.schema.name = name) tools));
  let cell = ref None in
  with_bundle_tools ~agent_core:true ~addon_exports:[export] ~agent_cell:cell
    ~tool_deny:["addon:" ^ name]
    (fun _config _meta _snapshot _index _surface tools ->
      let agent = match !cell with Some agent -> agent | None -> fail "agent was not installed" in
      let loader = match List.find_opt (fun (tool : Agent_core.Tool.t) ->
          tool.schema.name = Keeper_identity_tool_search.tool_name) tools with
        | Some tool -> tool | None -> fail "fixture has no loader" in
      ignore (run_tool loader (`Assoc ["names", `List [`String name]]));
      check bool "loader cannot expose a denied Addon export" false
        (Agent_core.Tool_set.mem name (Agent_core.Agent.tools agent)))
;;

(* Exercise the real bundle and real deferred loader with an injected LLM
   transport. The separate HTTP test exercises the production Keeper driver.
   No external provider is contacted. *)
let image_projection_runtime ~declared =
  let source = {|[runtime]
default = "main"
[providers.image_projection_fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime.orders.main]
steps = [{ service = "image_projection_fixture", model = "image-projection-uncatalogued" }]
|} ^ (if declared then {|[runtime.services.image_projection_fixture.models.image-projection-uncatalogued]
max-context = 4096
tools-support = true
[runtime.services.image_projection_fixture.models.image-projection-uncatalogued.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|} else "") in
  let config = match Runtime_toml.parse_string source with
    | Ok config -> config
    | Error errors -> fail (String.concat "; "
        (List.map (fun (error : Runtime_toml.parse_error) -> error.message) errors)) in
  match config.bindings with
  | [binding] ->
    (match Runtime_instance.of_binding config binding with
     | Ok runtime ->
       (* An explicit endpoint capability override makes this fixture's broad
          provider premise real. Its model declaration remains unchanged:
          an unknown explicit provider otherwise has conservative defaults. *)
       (match runtime.Runtime_instance.execution with
        | Runtime_execution.Agent_core sealed ->
          let provider = Masc_test_deps.api_config sealed in
          let provider = {provider with
            Llm_provider.Provider_config.model_capabilities_override =
              Some (Llm_provider.Capabilities.capabilities_of_kind provider.kind)} in
          {runtime with Runtime_instance.execution =
             Runtime_execution.Agent_core (Runtime_account_access.seal_api provider)}
        | Codex_app_server _ | Claude_code _ | Acp _ ->
          fail "fixture must materialize an Agent Core runtime")
     | Error reason -> fail (Runtime_config_error.string_of_drop_reason reason))
  | [] | _::_::_ -> fail "fixture must materialize exactly one selected runtime"
;;

let test_per_candidate_image_projection () =
  let image_name = "keeper_image_read" in
  let has_image tools = List.exists
      (fun (tool : Agent_core.Tool.t) -> tool.schema.name = image_name) tools in
  let tool_named tools name = match List.find_opt
      (fun (tool : Agent_core.Tool.t) -> tool.schema.name = name) tools with
    | Some tool -> tool | None -> fail ("missing projected tool " ^ name) in
  let text_runtime = image_projection_runtime ~declared:false in
  let image_runtime = image_projection_runtime ~declared:true in
  check string "the same runtime id can carry different immutable declarations"
    text_runtime.id image_runtime.id;
  let provider = match text_runtime.execution with
    | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
    | Codex_app_server _ | Claude_code _ | Acp _ ->
      fail "fixture must use the Agent Core transport" in
  check bool "the provider preset alone advertises images" true
    (Runtime_agent.provider_caps_of_config provider).supports_image_input;
  check bool "the model has no image capability declaration" true
    (Option.is_none text_runtime.model.capabilities);
  check bool "absent model declaration withholds admission" false
    (Runtime_agent.runtime_accepts_image_input ~runtime:text_runtime);
  let cell = ref None in
  with_bundle_tools ~agent_cell:cell
    ~check_bundle:(fun _config bundle net sw ->
      let allowed = bundle.Keeper_tools_agent_core.project_for_runtime
          ~runtime:image_runtime ~carried:[] in
      let denied = bundle.project_for_runtime ~runtime:text_runtime ~carried:[] in
      let check_denied (view : Keeper_tools_agent_core.model_tool_surface) =
        check bool "fixed and official-client schemas omit native pixels" false (has_image view.tools);
        check bool "Agent Core schemas omit native pixels" false (has_image view.agent_core_tools);
        check bool "official-client deferred names omit native pixels" false
          (List.mem image_name view.on_demand_tool_names);
        check bool "official-client bounds omit the withheld tool" false
          (List.mem_assoc image_name view.result_bounds);
        let loader = tool_named view.agent_core_tools Keeper_identity_tool_search.tool_name in
        check bool "the deferred listing omits native pixels" false
          (contains ~needle:image_name loader.schema.description);
        check bool "delegated analysis remains available" true
          (List.mem "keeper_analyze_image" view.on_demand_tool_names)
      in
      check_denied denied;
      check bool "declared image input keeps the official schema" true (has_image allowed.tools);
      check bool "delegated vision fallback is hidden on vision-capable runtimes" false
        (List.exists (fun (tool : Agent_core.Tool.t) -> tool.schema.name = "keeper_analyze_image")
           allowed.tools);
      check bool "unrelated handlers are shared across views" true
        (tool_named allowed.tools "keeper_context_status"
         == tool_named denied.tools "keeper_context_status");
      let run_view ~accepted (view : Keeper_tools_agent_core.model_tool_surface) =
        let requests = ref 0 and read_dispatches = ref 0 in
        let response content stop_reason : Agent_core.Types.api_response =
          {id="projection-fixture";model="image-projection-uncatalogued";
           unreadable_tool_uses = [];
           stop_reason;content;usage=None;telemetry=None} in
        let complete (request : Llm_provider.Llm_transport.completion_request) =
          incr requests;
          check bool "every actual completion uses the projected image schemas"
            (accepted && !requests > 1)
            (List.exists (fun schema -> Yojson.Safe.Util.member "name" schema = `String image_name)
               request.tools);
          match !requests with
          | 1 -> response [Llm_provider.Types.ToolUse {
              id="load-native-image";name=Keeper_identity_tool_search.tool_name;
              input=`Assoc ["names",`List [`String image_name]]}] Agent_core.Types.StopToolUse
          | 2 -> response [Llm_provider.Types.Text "projection checked"] Agent_core.Types.EndTurn
          | _ -> fail "projection fixture must finish after one loader result" in
        let transport = Llm_provider.Llm_transport.custom {
          complete_sync=(fun request -> {response=Ok (complete request);latency_ms=None});
          complete_stream=(fun ?on_telemetry:_ ~on_event:_ request -> Ok (complete request))} in
        let accepts_image_input = match view.image_admission with
          | Image_input_admitted -> true | Image_input_unavailable -> false in
        let hooks = {Agent_core.Hooks.empty with pre_tool_use=Some (fun event ->
          (match event with
           | Agent_core.Hooks.PreToolUse {tool_name;_} ->
             if tool_name=image_name then incr read_dispatches
           | BeforeTurn _ | BeforeTurnParams _ | AfterTurn _ | AfterRestoredTurn _ | PostToolUse _
           | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ -> ());
          Keeper_image_read.admission_hook ~accepts_image_input event)} in
        let options = {Agent_core.Agent.default_options with provider_config=Some provider;
          transport=Some transport;hooks} in
        let agent = Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
            ~config:(Agent_core.Types.default_config ~model:"image-projection-uncatalogued")
            ~net ~tools:view.agent_core_tools ~options () in
        cell := Some agent;
        (
          (match Agent_core.Agent.run ~sw agent "Load the native image tool once." with
           | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
          check int "only injected completion callbacks ran" 2 !requests;
          check int "loading or refusing a schema never dispatches an image read" 0 !read_dispatches;
          let messages = (Agent_core.Agent.checkpoint ~session_id:"projection" agent).messages in
          let outcomes = List.concat_map (fun (message : Agent_core.Types.message) -> message.content)
              messages |> List.filter_map (function
                | Agent_core.Types.ToolResult {tool_use_id;outcome;_} ->
                  if tool_use_id="load-native-image"
                  then Some (Agent_core.Types.tool_result_outcome_is_error outcome) else None
                | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
                | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _ -> None) in
          check (list bool) "the actual loader result distinguishes load from refusal"
            [not accepted] outcomes;
          let carried = Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent) in
          if accepted then begin
            let next = bundle.project_for_runtime ~runtime:text_runtime ~carried in
            check_denied next;
            (* Even before replacing the previous, broader agent in the cell,
               its held image tool cannot escape through the new listing. *)
            let loader = tool_named next.agent_core_tools Keeper_identity_tool_search.tool_name in
            let invocation = tool_invocation ~tool_use_id:"refuse-held-image" loader in
            (match Agent_core.Tool.execute ~invocation loader
                (`Assoc ["names",`List [`String image_name]]) with
             | Error _ -> () | Ok _ -> fail "prior held image tool escaped the projected loader");
            let invocation = tool_invocation ~tool_use_id:"retain-held-listing" loader in
            (match Agent_core.Tool.execute ~invocation loader
                (`Assoc ["names",`List [`String Keeper_identity_tool_search.tool_name]]) with
             | Ok _ -> () | Error _ -> fail "the admitted listing must remain acknowledged as callable");
            let restored = bundle.project_for_runtime ~runtime:image_runtime ~carried:[] in
            check bool "withholding a view preserves the pending canonical load receipt" true
              (has_image restored.agent_core_tools)
          end;
          carried) in
      let carried = run_view ~accepted:true allowed in
      let next = bundle.project_for_runtime ~runtime:text_runtime ~carried in
      ignore (run_view ~accepted:false next);
      check bool "a later candidate cannot mutate the saved admitted view" true (has_image allowed.tools);
      check bool "a later candidate cannot mutate the saved withheld view" false (has_image denied.tools))
    (fun _ _ _ _ _ _ -> ());
  with_bundle_tools ~with_identity_surface:false
    ~check_bundle:(fun _config bundle _net _sw ->
      let view = bundle.Keeper_tools_agent_core.project_for_runtime ~runtime:text_runtime ~carried:[] in
      check bool "eager fallback also omits native pixels" false (has_image view.agent_core_tools);
      check bool "eager fallback retains delegated analysis" true
        (List.exists (fun (tool : Agent_core.Tool.t) -> tool.schema.name="keeper_analyze_image")
           view.agent_core_tools))
    (fun _ _ _ _ _ _ -> ())
;;

(* One account makes images and its key file is gone. The seat names the
   account, or an order does. Either way a Keeper has the tool, and the answer
   names the account and says why it makes no image. *)
let test_an_image_account_without_its_key_says_why () =
  let settings = {|[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "writer", model = "words" }]
[providers.writer]
protocol = "openai-compatible-http"
endpoint = "https://writer.example/v1"
[runtime.services.writer.models.words]
max-context = 4096
tools-support = true
[providers.painter]
protocol = "openai-compatible-http"
endpoint = "https://painter.example/v1"
[providers.painter.credentials]
type = "file"
path = "/nowhere/no-such-key"
|} in
  with_bundle_tools ~install_eio_context:true
    ~check_bundle:(fun config bundle _net _sw ->
      let previous = Runtime_config_commit.For_testing.snapshot () in
      let path = Filename.concat config.Workspace.base_path "image-account-runtime.toml" in
      let offered source =
        Out_channel.with_open_text path (fun out -> output_string out source);
        (match Runtime.init_default_degraded_report ~config_path:path with
         | Ok () -> ()
         | Error error -> fail error);
        let runtime = match Runtime.get_runtime_by_id "writer.words" with
          | Some runtime -> runtime | None -> fail "the account of the Keeper is not loaded" in
        let view = bundle.Keeper_tools_agent_core.project_for_runtime ~runtime ~carried:[] in
        List.find_opt (fun (tool : Agent_core.Tool.t) ->
          tool.schema.name = "keeper_generate_image") view.tools in
      Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore previous) (fun () ->
        check bool "without a model that makes images there is no tool" true
          (Option.is_none (offered settings));
        List.iter (fun (place, model) ->
          match offered (settings ^ model) with
          | None -> failf "%s: the tool is not offered" place
          | Some tool ->
            List.iter (fun (asked_for, said) ->
              let answer =
                run_tool tool (`Assoc (("prompt", `String "a lighthouse") :: asked_for)) in
              check bool (Printf.sprintf "%s: %s" place answer) true
                (contains ~needle:(said ^ " painter.paint: the API key file is missing") answer))
              [ [], "No account that makes images can be called:"
              ; ["runtime_id", `String "painter.paint"], "The requested runtime cannot be called:" ])
          [ ( "the seat names it"
            , {|[runtime.media]
image_generator = { service = "painter", model = "paint" }
[runtime.services.painter.models.paint]
max-context = 4096
tools-support = false
[runtime.services.painter.models.paint.capabilities]
supports-image-output = true
|} )
          ; ( "only an order names it"
            , {|[runtime.orders.pictures]
steps = [{ service = "painter", model = "paint" }]
[runtime.services.painter.models.paint]
max-context = 4096
tools-support = false
[runtime.services.painter.models.paint.capabilities]
supports-image-output = true
|} ) ]))
    (fun _ _ _ _ _ _ -> ())
;;

(* Two legal completed run_named requests over the real HTTP transport, using
   one bundle/Agent cell. A tool checkpoint forbids same-run failover, so this
   tests a candidate change between fresh requests without replaying pending
   work on a different runtime. Both endpoints are owned loopback fixtures. *)
let test_driver_image_projection_candidate_change () =
  let cell = ref None in
  with_bundle_tools ~agent_cell:cell ~install_eio_context:true
    ~check_bundle:(fun config bundle net sw ->
      let image = "keeper_image_read" in
      let clock = match Eio_context.get_clock () with Ok clock -> clock | Error detail -> fail detail in
      let wire_schemas body = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "tools" |> to_list) in
      let has_image body = List.exists (fun schema ->
        Yojson.Safe.Util.(schema |> member "function" |> member "name") = `String image)
          (wire_schemas body) in
      let reply ~tool = Yojson.Safe.to_string (`Assoc [
        "id",`String "projection-driver";"model",`String "projection-driver-model";
        "choices",`List [`Assoc ["index",`Int 0;
          "finish_reason",`String (if tool then "tool_calls" else "stop");
          "message",`Assoc (if tool then ["role",`String "assistant";"content",`Null;
            "tool_calls",`List [`Assoc ["id",`String "driver-load-image";"type",`String "function";
              "function",`Assoc ["name",`String Keeper_identity_tool_search.tool_name;
                "arguments",`String (Yojson.Safe.to_string (`Assoc ["names",`List [`String image]]))]]]]
            else ["role",`String "assistant";"content",`String "driver projection completed"])]]]) in
      let vision_views = ref [] in
      let vision = Exact_output_fixture.start_server ~sw ~net ~clock
          (Exact_output_fixture.Reply_with (fun index body ->
            vision_views := has_image body :: !vision_views;
            check bool "the vision attempt loads pixels only after its loader result"
              (index > 0) (has_image body);
            if index=0 then `OK,reply ~tool:true
            else if index=1 then `OK,reply ~tool:false
            else fail "vision fixture received an unexpected extra provider round")) in
      let text = Exact_output_fixture.start_server ~sw ~net ~clock
          (Exact_output_fixture.Reply_with (fun index body ->
            check bool "the text attempt never transmits the carried image schema" false (has_image body);
            List.iter (fun schema ->
              let fn=Yojson.Safe.Util.member "function" schema in
              if Yojson.Safe.Util.member "name" fn = `String Keeper_identity_tool_search.tool_name then
                check bool "the text attempt's loader does not advertise native pixels" false
                  (contains ~needle:image Yojson.Safe.Util.(fn |> member "description" |> to_string)))
              (wire_schemas body);
            if index=0 then `OK,reply ~tool:true
            else if index=1 then begin
              check bool "the actual HTTP transcript retains the deferred refusal" true
                (contains ~needle:("not in the list: " ^ image) body);
              `OK,reply ~tool:false
            end else fail "text fixture received an unexpected extra provider round")) in
      let vision_runtime = "projection_vision.projection-driver-model"
      and text_runtime = "projection_text.projection-driver-model" in
      let config_source ~text_declared = Printf.sprintf {|[runtime]
default = "main"
[runtime.orders.main]
steps = [
  { service = "projection_vision", model = "projection-driver-model" },
  { service = "projection_text", model = "projection-driver-model" },
]
[providers.projection_vision]
protocol = "openai-compatible-http"
endpoint = %S
[providers.projection_text]
protocol = "openai-compatible-http"
endpoint = %S
[runtime.services.projection_vision.models.projection-driver-model]
max-context = 100000
tools-support = true
[runtime.services.projection_vision.models.projection-driver-model.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
[runtime.services.projection_text.models.projection-driver-model]
max-context = 100000
tools-support = true
%s|} vision.base_url text.base_url
        (if text_declared then "[runtime.services.projection_text.models.projection-driver-model.capabilities]\nsupports-image-input = true\nsupports-multimodal-inputs = true\n" else "") in
      let previous=Runtime_config_commit.For_testing.snapshot () in
      let path=Filename.concat config.Workspace.base_path "image-driver-runtime.toml" in
      let load text_declared =
        Out_channel.with_open_text path (fun out -> output_string out (config_source ~text_declared));
        match Runtime.init_default ~config_path:path with Ok () -> () | Error detail -> fail detail in
      Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore previous;Sys.remove path) (fun () ->
        load false;
        let captured=ref [] and attempts=ref [] and native_reads=ref 0 in
        let project_for_runtime ~runtime ~carried =
          if runtime.Runtime_instance.id=text_runtime then
            check bool "the real driver carries the completed request's loaded image for narrowing" true
              (List.exists (fun (tool : Agent_core.Tool.t) -> tool.schema.name=image) carried);
          let view=bundle.Keeper_tools_agent_core.project_for_runtime ~runtime ~carried in
          captured := (runtime.Runtime_instance.id,view) :: !captured;view in
        let hooks={Agent_core.Hooks.empty with pre_tool_use=Some (fun event ->
          (match event with Agent_core.Hooks.PreToolUse {tool_name;_} when tool_name=image -> incr native_reads
           | _ -> ());Agent_core.Hooks.Continue)} in
        let run_request runtime_id goal =
          Eio.Time.with_timeout_exn clock Exact_output_fixture.fixture_wait_seconds (fun () ->
          Keeper_turn_driver.run_named
            ~input_source:(Keeper_request_source.Keeper_history {trace_id="projection-driver"})
            ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
            ~base_path:config.base_path ~media_store:(Agent_core.History.Memory_store.create ())
            ~runtime_id ~keeper_name:"projection-driver"
            ~system_prompt:"Exercise only the owned image-tool projection fixture."
            ~goal ~tools:bundle.tools
            ~agent_core_tools:bundle.agent_core_tools ~project_for_runtime ~agent_ref:cell ~hooks
            ~on_runtime_attempt:(fun attempt ->
              attempts := attempt.Keeper_turn_driver.runtime_id :: !attempts;
              if attempt.runtime_id=text_runtime then load true)
            ~sw ~net ())
        in
        let assert_completed runtime_id = function
          | Ok selected ->
            check string "real driver used the requested candidate" runtime_id
              selected.Keeper_turn_driver.selected_runtime_id;
            (match selected.run_result.stop_reason with
             | Runtime_agent.Completed _ -> ()
             | Yielded_to_durable_stimulus _
             | Rolled_over _
             | InputRequired _ -> fail "candidate did not complete its own request")
          | Error error -> fail (Agent_core.Error.to_string error)
        in
        assert_completed vision_runtime
          (run_request vision_runtime "Load the native image tool once.");
        let image_agent = match !cell with Some agent -> agent | None -> fail "image Agent missing" in
        check bool "the completed image request really loaded its image schema" true
          (Agent_core.Tool_set.mem image (Agent_core.Agent.tools image_agent));
        assert_completed text_runtime
          (run_request text_runtime "Try loading the image tool in this new request.");
        check (list string) "the actual fresh requests use both candidate snapshots"
          [vision_runtime;text_runtime] (List.rev !attempts);
        (match List.rev !vision_views with
         | false :: true :: rest when List.for_all Fun.id rest -> ()
         | _ -> fail "the completed vision request must load and transmit the image schema");
        check int "neither loading nor refusing dispatches a native image read" 0 !native_reads;
        check int "image candidate completes after its actual loader success" 2 (Atomic.get vision.posts);
        check int "text candidate finishes after its actual loader refusal" 2 (Atomic.get text.posts);
        let final_agent=match !cell with Some agent -> agent | None -> fail "driver did not retain its Agent" in
        check bool "the text Agent cannot carry the old native image tool" false
          (Agent_core.Tool_set.mem image (Agent_core.Agent.tools final_agent));
        let selected=match Runtime.get_runtime_by_id text_runtime with
          | Some runtime -> runtime | None -> fail "replacement fixture runtime is missing" in
        check bool "the private fixture catalog changed after candidate capture" true
          (Runtime_agent.runtime_accepts_image_input ~runtime:selected);
        let loader=match Agent_core.Tool_set.find Keeper_identity_tool_search.tool_name
            (Agent_core.Agent.tools final_agent) with Some loader -> loader | None -> fail "loader missing" in
        let invocation=tool_invocation ~tool_use_id:"captured-image-defense" loader in
        let defense=(Agent_core.Agent.options final_agent).hooks.pre_tool_use in
        let event=Agent_core.Hooks.PreToolUse {
          invocation;tool_name=image;input=`Assoc ["artifact",`String "never-read"];usage=None} in
        check bool "the actual host hook retains the exact captured false admission" true
          (Option.map (fun hook -> hook event) defense
           = Some (Keeper_image_read.admission_hook ~accepts_image_input:false event));
        check (list bool) "saved candidate views retain their original admissions"
          [true;false]
          (List.rev_map (fun (_,view) -> match view.Keeper_tools_agent_core.image_admission with
             | Image_input_admitted -> true | Image_input_unavailable -> false) !captured)))
    (fun _ _ _ _ _ _ -> ())
;;

let fetch_blob_exn ~base_path reference =
  match
    Tool_blob_store.fetch
      (Tool_blob_store.create ~base_path)
      ~sha256:reference.Tool_output.sha256
  with
  | Ok (Some payload) -> payload
  | Ok None -> fail "capability output blob is absent"
  | Error error -> fail (Tool_blob_store.fetch_error_to_string error)
;;

let decode_tool_json ~base_path content =
  match Tool_output.decode_from_agent_core content with
  | Tool_output.Not_marker -> Yojson.Safe.from_string content
  | Tool_output.Invalid_marker { detail } -> fail detail
  | Tool_output.Decoded reference ->
    let stored = fetch_blob_exn ~base_path reference |> Yojson.Safe.from_string in
    if String.equal reference.mime Tool_output.artifact_manifest_mime
    then
      (match Tool_output.artifact_manifest_of_json stored with
       | Tool_output.Decoded_artifact_manifest { structured_content; _ } ->
         structured_content
       | Tool_output.Not_artifact_manifest ->
         fail "capability output artifact is not a typed result manifest"
       | Tool_output.Invalid_artifact_manifest { detail } -> fail detail)
    else stored
;;

let task_batch_name = "masc_batch_add_tasks"
let task_create_name = "keeper_task_create"

let with_task_batch ~tool_deny f =
  let cell = ref None in
  with_bundle_tools ~agent_core:true ~install_eio_context:true ~agent_cell:cell ~tool_deny
    ~check_bundle:(fun _ bundle _ _ ->
      let visible name =
        List.exists (fun (tool : Agent_core.Tool.t) -> tool.schema.name = name) bundle.tools
      in
      check bool "fixed tools respect the creation policy"
        (not (List.mem task_create_name tool_deny)) (visible task_create_name);
      check bool "fixed tools offer the batch only when creation and batching are allowed"
        (tool_deny = []) (visible task_batch_name))
  @@ fun config meta _ () surface _ ->
  let agent = match !cell with Some agent -> agent | None -> fail "no running agent" in
  let find name = Agent_core.Tool_set.find name (Agent_core.Agent.tools agent) in
  check bool "batch schema is deferred on a new turn" true (Option.is_none (find task_batch_name));
  let loader = match find Keeper_identity_tool_search.tool_name with
    | Some tool -> tool | None -> fail "missing loader" in
  let invocation = tool_invocation ~tool_use_id:"load-task-batch" loader in
  let loaded = Agent_core.Tool.execute ~invocation loader
      (`Assoc ["names", `List [`String task_batch_name]]) in
  match tool_deny, find task_batch_name with
  | [], Some tool -> f config meta tool
  | [], None ->
    (match loaded with
     | Error error -> fail error.Agent_core.Types.message
     | Ok _ -> fail "agent could not load the task batch")
  | _ :: _, Some _ -> fail "search installed a denied batch operation"
  | _ :: _, None ->
    check bool "the inventory explains the refusal" true
      (Keeper_capability_surface.tool_row_availability_for_name surface task_batch_name
       = Some Keeper_capability_surface.Denied_by_profile)
;;

let test_batch_creation_respects_the_profile () =
  List.iter (fun name ->
    with_task_batch ~tool_deny:[name] (fun _ _ _ -> fail "unexpected batch access"))
    [task_create_name; task_batch_name];
  let snapshot, catalog = skill_snapshot_and_catalog () in
  List.iter (fun masc_tools ->
    let surface = Keeper_capability_surface.create_with_policy ~masc_tools
        ~tool_deny:[] ~skill_names:None ~global_skill_catalog:catalog
        ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot) in
    check bool "restricted Keepers cannot batch-create tasks" true
      (Keeper_capability_surface.tool_row_availability_for_name surface task_batch_name
       = Some Keeper_capability_surface.Denied_by_profile))
    Keeper_masc_tools.[Board_reads; No_tools]
;;

let test_batch_creation_from_the_loaded_tool () =
  with_task_batch ~tool_deny:[] @@ fun config meta tool ->
  ignore (Workspace.init config ~agent_name:(Some meta.name));
  let goal_id =
    match Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "operator")
            ~title:"Inspect every warehouse" ~measure:Goal_measure_fixture.measure
            ~procedure:"Record one inspection per warehouse" () with
    | Ok (goal, _, _) -> goal.id
    | Error error -> fail (Goal_store.write_error_to_string error)
  in
  let submit id items =
    let invocation = tool_invocation ~tool_use_id:id tool in
    Agent_core.Tool.execute ~invocation tool (`Assoc ["tasks", `List items])
  in
  let backlog () = match Workspace_backlog.read_backlog_r config with
    | Ok backlog -> backlog | Error detail -> fail detail in
  let links () = match Workspace_goal_index.read_goal_task_links_authoritative_r config with
    | Ok links -> links | Error detail -> fail detail in
  let item title =
    `Assoc ["title", `String title; "priority", `Int 2; "goal_id", `String goal_id] in
  let limit = 20 in
  let titles = List.init limit (fun i -> Printf.sprintf "Inspect warehouse %d" i) in
  let receipt = match submit "create-checklist" (List.map item titles) with
    | Error error -> fail error.Agent_core.Types.message
    | Ok output -> decode_tool_json ~base_path:config.base_path output.Agent_core.Types.content in
  let ids = Yojson.Safe.Util.(member "task_ids" receipt |> to_list |> List.map to_string) in
  let saved = backlog () in
  let saved_links = links () in
  check int "receipt count" limit Yojson.Safe.Util.(member "count" receipt |> to_int);
  check int "each item has a different ID" limit (List.length (List.sort_uniq String.compare ids));
  check (list string) "the goal links exactly the returned IDs"
    (List.sort String.compare ids)
    (match List.assoc_opt goal_id saved_links with
     | Some attached -> List.sort String.compare attached
     | None -> fail "goal has no links to its new tasks");
  check (list string) "IDs match the saved rows in request order" ids
    (List.map (fun (task : Masc_domain.task) -> task.id) saved.tasks);
  check (list string) "all titles saved" titles
    (List.map (fun (task : Masc_domain.task) -> task.title) saved.tasks);
  List.iter (fun (task : Masc_domain.task) ->
      check (option string) "Keeper is the author" (Some meta.name) task.created_by;
      check int "item priority" 2 task.priority) saved.tasks;
  let reject id items =
    (match submit id items with Error _ -> () | Ok _ -> failf "%s accepted" id);
    let after = backlog () in
    check int "refusal does not advance the backlog" saved.version after.version;
    check bool "refusal leaves existing tasks intact" true (saved.tasks = after.tasks);
    check bool "refusal leaves goal links intact" true (saved_links = links ())
  in
  let first = item "Would have been the first task" in
  reject "invalid-title" [first; item "  "];
  reject "forged-author"
    [first; `Assoc ["title", `String "Forged"; "created_by", `String "somebody-else"]];
  reject "missing-goal" [first; `Assoc ["title", `String "Bad link"; "goal_id", `String "missing-goal"]];
  reject "too-many" (first :: List.map item titles)
;;

let tools_list_inline tools =
  let tool =
    match List.find_opt
            (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name "keeper_tools_list")
            tools with
    | Some tool -> tool
    | None -> fail "keeper_tools_list is absent from the supplied surface"
  in
  let content = run_tool ~tool_use_id:"bundle-capability-surface" tool (`Assoc []) in
  (* Fetching the blob here would conceal the model losing the list. *)
  match Tool_output.decode_from_agent_core content with
  | Tool_output.Invalid_marker { detail } -> fail detail
  | Tool_output.Decoded _ -> fail "model received a blob marker instead of the inventory"
  | Tool_output.Not_marker ->
    check bool "the inventory fits the smallest lane inline ceiling" true
      (String.length content <= Common.max_tool_result_wire_bytes);
    Yojson.Safe.from_string content
;;

let check_tools_list_surface ~with_identity_surface =
  with_bundle_tools ~with_identity_surface
  @@ fun config _meta _snapshot () capability_surface tools ->
  let attached =
    if with_identity_surface then
      List.map (fun (tool : Keeper_identity_tools.offered_tool) -> tool.schema) (identity_tools ())
    else []
  in
  let capability_surface =
    Keeper_capability_surface.with_attached_tools capability_surface attached
  in
  let observed = tools_list_inline tools in
  let expected_text =
    Keeper_tool_shared_runtime.keeper_tools_list_json_for_surface
      ~capability_surface
  in
  check bool "production bundle uses the supplied surface with its attached tools" true
    (Yojson.Safe.equal (Yojson.Safe.from_string expected_text) observed);
  let active_tool_names =
    Yojson.Safe.Util.(observed |> member "tools" |> member "active"
      |> member "names" |> to_list |> List.map to_string)
  in
  List.iter
    (fun (schema : Agent_core.Types.tool_schema) ->
       check bool "the attached name is active on the fixed surface" true
         (List.mem schema.name active_tool_names))
    attached;
  if not (List.mem "Read" active_tool_names)
  then fail "complete inventory omitted Read from the active Tools"
  else (
    check string "the inventory names the frozen surface it was built from"
      (Keeper_capability_surface.digest capability_surface)
      Yojson.Safe.Util.(observed |> member "surface_digest" |> to_string);
    let search_tool =
      match
        List.find_opt
          (fun (tool : Agent_core.Tool.t) ->
             String.equal tool.schema.name "keeper_capability_search")
          tools
      with
      | Some tool -> tool
      | None -> fail "keeper_capability_search is absent from the supplied surface"
    in
    let search =
      run_tool
        ~tool_use_id:"bundle-capability-search-scope"
        search_tool
        (`Assoc [ "query", `String "tool_read_file" ])
      |> decode_tool_json ~base_path:config.base_path
    in
    check string "search uses the frozen capability authority"
      "frozen_capability_surface"
      Yojson.Safe.Util.(search |> member "search_scope" |> to_string);
    check string "search reports the supplied surface digest"
      (Keeper_capability_surface.digest capability_surface)
      Yojson.Safe.Util.(search |> member "surface_digest" |> to_string);
    let matches = Yojson.Safe.Util.(search |> member "matches" |> to_list) in
    check bool "search answers from the frozen surface" true
      (List.exists
         (fun row ->
            String.equal
              "active"
              Yojson.Safe.Util.(
                row
                |> member "candidate"
                |> member "capability"
                |> member "availability"
                |> to_string))
         matches);
    let search_names id input =
      run_tool ~tool_use_id:id search_tool input
      |> decode_tool_json ~base_path:config.base_path
      |> Yojson.Safe.Util.member "matches"
      |> Yojson.Safe.Util.to_list
      |> List.map (fun row ->
        Yojson.Safe.Util.(row |> member "matched_name" |> to_string),
        Yojson.Safe.Util.(row |> member "invocation_name")) in
    let services = search_names "bundle-capability-service" (`Assoc ["query", `String "atlassian"]) in
    let has_schema name =
      List.exists (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name name) tools
    in
    check bool "the fixed bundle has no schema loader" false
      (has_schema Keeper_identity_tool_search.tool_name);
    List.iter
      (fun (t : Keeper_identity_tools.offered_tool) ->
        check bool "only this bundle's attached names are discoverable" with_identity_surface
          (List.mem (t.schema.name, `String t.schema.name) services);
        check bool "a fixed bundle already carries each discovered service schema"
          with_identity_surface (has_schema t.schema.name))
      (identity_tools ());
    let literal = search_names "bundle-capability-literal-skill"
        (`Assoc ["query",`String "gate-instruction"]) in
    check bool "a plain hyphenated Skill name returns its real callable name" true
      (List.mem ("gate-instruction",`String "keeper_skill") literal))
;;

let test_tools_list_reads_the_supplied_capability_surface () =
  check_tools_list_surface ~with_identity_surface:false;
  check_tools_list_surface ~with_identity_surface:true
;;

let test_large_tools_list_stays_inline () =
  (* The observed turn had 96 service tools and 109 Skill documents.
     The fixture already has three service tools and two documents. *)
  let extra_reads = List.init (96 - 3) (Printf.sprintf "getProjectIssue%02d") in
  let extra_inventory_documents =
    List.init (109 - List.length skill_snapshot_documents) (fun i ->
      let name = Printf.sprintf "project-release-review-%03d" i in
      name, Printf.sprintf "---\nname: %s\ndescription: Release review\n---\n\nReview.\n" name)
  in
  with_bundle_tools ~extra_reads ~extra_inventory_documents
  @@ fun _config _meta _snapshot () _surface tools ->
  let inventory = tools_list_inline tools in
  let active =
    Yojson.Safe.Util.(inventory |> member "tools" |> member "active" |> member "names"
      |> to_list |> List.map to_string)
  in
  let service_names =
    identity_tools ~extra_reads ()
    |> List.map (fun (t : Keeper_identity_tools.offered_tool) -> t.schema.name)
  in
  check int "all fixture services are offered" 96 (List.length service_names);
  check (list string) "every selected service name reaches the model" service_names
    (List.filter (fun name -> List.mem name service_names) active);
  let listed_skills =
    Yojson.Safe.Util.(inventory |> member "skills" |> values
      |> List.concat_map values |> List.concat_map to_list |> List.map to_string)
  in
  check (list string) "every Skill name survives, including entries outside the catalog"
    (List.map fst (skill_snapshot_documents @ extra_inventory_documents) |> List.sort String.compare)
    (List.sort String.compare listed_skills)
;;

let test_attached_discovery_does_not_load_or_widen () =
  let cell = ref None in
  let allowed = "atlassian_readsOnly" and omitted = "atlassian_mayWrite" in
  with_bundle_tools ~agent_core:true ~agent_cell:cell ~attached_tool_allow:[allowed]
  @@ fun config _meta _snapshot () base _tools ->
  let agent = match !cell with Some a -> a | None -> fail "no running agent" in
  let find name = Agent_core.Tool_set.find name (Agent_core.Agent.tools agent) in
  let tool name = match find name with Some t -> t | None -> failf "missing %s" name in
  let open Yojson.Safe.Util in
  let search = tool "keeper_capability_search" in
  let lookup id query =
    (* Which services can be found is asked here, not which come first. *)
    run_tool ~tool_use_id:id search (`Assoc ["query", `String query; "limit", `Int 100])
    |> decode_tool_json ~base_path:config.base_path
  in
  let names result =
    result |> member "matches" |> to_list
    |> List.filter_map (fun row ->
         let candidate = member "candidate" row in
         if member "candidate_kind" candidate = `String "attached_tool" then
           Some (row |> member "invocation_name" |> to_string)
         else None)
  in
  let result = lookup "bundle-attached-service" "atlassian" in
  let discovered =
    match names result with
    | [name] -> name
    | [] | _ :: _ :: _ -> fail "expected the one service tool allowed by the profile"
  in
  check string "the provider search finds the tool kept by the profile" allowed discovered;
  check (list string) "the service description is searchable"
    [allowed] (names (lookup "bundle-attached-description" "reads"));
  check (list string) "an exact name cannot discover an excluded operation"
    [] (names (lookup "bundle-attached-omitted" omitted));
  check bool "the discovery digest binds the selected service" false
    (String.equal (Keeper_capability_surface.digest base)
       (result |> member "surface_digest" |> to_string));
  check bool "search alone loads nothing" true
    (Option.is_none (find allowed) && Option.is_none (find omitted));
  let loader = tool Keeper_identity_tool_search.tool_name in
  let load tool_use_id name =
    let invocation = tool_invocation ~tool_use_id loader in
    Agent_core.Tool.execute ~invocation loader (`Assoc ["names", `List [`String name]])
  in
  (match load "bundle-attached-load" discovered with
   | Ok _ -> ()
   | Error error -> fail error.Agent_core.Types.message);
  check bool "the returned invocation name loads the real schema" true (Option.is_some (find allowed));
  (match load "bundle-attached-excluded" omitted with
   | Error { recoverable = true; error_class = Some Agent_core.Types.Deterministic; _ } -> ()
   | Error error -> fail error.Agent_core.Types.message
   | Ok _ -> fail "the loader accepted an excluded tool");
  check bool "the loader still excludes the unselected tool" true (Option.is_none (find omitted))
;;

let test_restricted_discovery_excludes_attached_tools () =
  let snapshot, catalog = skill_snapshot_and_catalog () in
  let attached =
    List.map (fun (tool : Keeper_identity_tools.offered_tool) -> tool.schema) (identity_tools ())
  in
  List.iter
    (fun masc_tools ->
       let base =
         Keeper_capability_surface.create_with_policy ~masc_tools ~tool_deny:[]
           ~skill_names:None ~global_skill_catalog:catalog
           ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot)
       in
       let surface = Keeper_capability_surface.with_attached_tools base attached in
       let candidates = Keeper_capability_surface.candidates surface in
       List.iter
         (fun (schema : Agent_core.Types.tool_schema) ->
            check bool "restricted discovery has no service invocation" false
              (List.exists
                 (fun candidate ->
                    Keeper_capability_surface.candidate_invocation_name candidate = Some schema.name)
                 candidates))
         attached)
    Keeper_masc_tools.[Board_reads; No_tools]
;;


(* Guards against an empty-list false pass: a bundle that produced nothing
   would satisfy every assertion below by vacuity. *)
let test_the_bundle_is_not_empty () =
  with_bundle (fun () names ->
    check bool "the keeper is handed tools at all" true (names <> []);
    check bool "keeper_skill is in the bundle" true
      (List.mem Keeper_instruction_skill.skill_tool_name names))
;;


let install_prompts () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts")
;;

(* What a request of this turn says about the Skills it sees, from the same
   frozen snapshot and surface the bundle was built from. *)
let skill_list ~snapshot ~skill_names ~surface =
  install_prompts ();
  let (_ : Keeper_skill_catalog.t), projection_diagnostics =
    Keeper_skill_catalog.of_snapshot snapshot
  in
  match
    Keeper_skill_catalog_block.of_turn
      ~snapshot ~projection_diagnostics ~skill_names ~withheld_sources:[] ~surface
  with
  | Error error -> fail (Tool_bridge.schema_error_to_string error)
  | Ok block ->
    (match
       Keeper_skill_catalog_block.carried
         ~checkpoint_owner:Runtime_execution.Masc_agent_core block
     with
     | Some carried -> carried.text
     | None -> fail "the turn carries no Skill list")
;;

(* The list reads the row shape from the frozen capability surface, which got
   it from the published Skill snapshot's [skills] table. *)
let check_listed_row ?skills_lines ~expected_row () =
  with_bundle_tools ?skills_lines
  @@ fun _config _meta snapshot () surface _tools ->
  check bool
    (Printf.sprintf "the list has the row %S" expected_row)
    true
    (List.mem expected_row
       (String.split_on_char '\n' (skill_list ~snapshot ~skill_names:None ~surface)))
;;

let test_the_skill_tool_lists_rows_as_the_workspace_chose () =
  check_listed_row
    ~skills_lines:"available-list = \"names\"\n"
    ~expected_row:"gate-instruction"
    ();
  check_listed_row
    ~skills_lines:"available-list = \"names-and-descriptions\"\n"
    ~expected_row:"gate-instruction: what the gate reads"
    ()
;;

(* Exercise the same resident tools the agent receives. A denied discovery
   handler still permits the selection to be found by its listed names. *)
let test_discovery_without_search_lists_only_selected_names () =
  let skill_names = Some [ "gate-instruction" ] in
  with_bundle_tools ~agent_core:true ~tool_deny:[ "keeper_capability_search" ] ~skill_names
  @@ fun _ _ snapshot () surface tools ->
  let find name =
    List.find_opt (fun (tool : Agent_core.Tool.t) -> String.equal name tool.schema.name) tools
  in
  check bool "the denied tool stays out of the agent" true
    (Option.is_none (find "keeper_capability_search"));
  match find Keeper_instruction_skill.skill_tool_name with
  | None -> fail "denying search also removed the reader"
  | Some reader ->
    let listed = skill_list ~snapshot ~skill_names ~surface in
    check bool "the selected name is discoverable without search" true
      (contains ~needle:"gate-instruction" listed);
    check bool "the fallback respects the Keeper selection" false
      (contains ~needle:"gate-other" listed);
    let served =
      run_tool reader (`Assoc [ "identity", `Assoc [ "name", `String "gate-instruction" ] ])
    in
    check bool "the visible name is directly readable" true
      (contains ~needle:"distinctive gate-instruction body" served)
;;

(* The point of the tool is that a body reaches the keeper. A tool that is on
   the surface and classifiable but answers nothing would pass every other
   assertion here. *)
let test_the_skill_tool_serves_the_body () =
  with_bundle_tools ~agent_core:true (fun config _meta _snapshot () _surface tools ->
    let find name =
      match List.find_opt (fun (t : Agent_core.Tool.t) -> String.equal t.schema.name name) tools with
      | None -> failf "missing resident tool %s" name
      | Some tool -> tool
    in
    let tool = find Keeper_instruction_skill.skill_tool_name in
    let search = find "keeper_capability_search" in
    let no_inventory message =
      List.iter
        (fun needle ->
           check bool ("not sent before discovery: " ^ needle) false (contains ~needle message))
        [ "gate-instruction"; "gate-other"; "what the gate reads"; "distinctive gate-instruction body" ]
    in
    no_inventory tool.schema.description;
    let typo =
      run_tool ~tool_use_id:"unknown-skill" tool
        (`Assoc [ "identity", `Assoc [ "name", `String "absent-skill" ] ])
    in
    no_inventory typo;
    check bool "an unknown name points back to the resident search tool" true
      (contains ~needle:search.schema.name typo);
    let found =
      run_tool ~tool_use_id:"find-skill-by-purpose" search
        (`Assoc [ "query", `String "what the gate reads" ])
      |> decode_tool_json ~base_path:config.base_path
    in
    let row =
      Yojson.Safe.Util.(found |> member "matches" |> to_list)
      |> List.find_opt (fun hit ->
           Yojson.Safe.Util.member "invocation_name" hit = `String tool.schema.name)
    in
    let reference = instruction_reference () in
    let discovered =
      match row with
      | None -> fail "the description no longer discovers the callable Skill"
      | Some hit ->
        Yojson.Safe.Util.(hit |> member "candidate" |> member "capability" |> member "reference")
    in
    check bool "search returns the exact frozen reference" true
      (Yojson.Safe.equal discovered (Skill_reference.to_yojson reference));
    check bool "search does not deliver the body" false
      (contains ~needle:"distinctive gate-instruction body" (Yojson.Safe.to_string found));
    let served = run_tool tool discovered in
    check bool "the discovered reference returns the body" true
      (contains ~needle:"distinctive gate-instruction body" served);
    let served_again =
      run_tool
        ~tool_use_id:"bundle-instruction-activation-second"
        tool
        (`Assoc [ "identity", `Assoc [ "name", `String "gate-instruction" ] ])
    in
    check bool "a known name reads directly without a pin" true
      (contains ~needle:"distinctive gate-instruction body" served_again);
    let stale =
      Skill_reference.make
        ~identity:reference.identity
        ~content_revision:
          (Skill_reference.content_revision_of_source_text "stale body")
    in
    let missing = run_tool tool (Skill_reference.to_yojson stale) in
    check bool "a revision the turn does not carry under that name is refused" true
      (contains ~needle:"it does not have every field the call wrote" missing);
    check bool "and the refusal prints the revision it does carry" true
      (contains
         ~needle:
           (Skill_reference.content_revision_to_string reference.content_revision)
         missing))
;;

(* The production bundle hands [keeper_skill] the Skills a [skills] names
   selection leaves out (#60628). The unit tests build the tool themselves;
   this one goes through [make_tool_bundle_for_capability_surface], so a
   bundle that stops passing them fails here. *)
let test_the_bundle_reads_a_skill_outside_the_selection_by_name () =
  let skill_names = Some [ "gate-other" ] in
  with_bundle_tools
    ~skills_lines:"available-list = \"names\"\n"
    ~skill_names
    (fun _config _meta snapshot () surface tools ->
       match
         List.find_opt
           (fun (tool : Agent_core.Tool.t) ->
              String.equal tool.schema.name Keeper_instruction_skill.skill_tool_name)
           tools
       with
       | None -> fail "the selected Skills put no keeper_skill tool on the surface"
       | Some tool ->
         let rows = String.split_on_char '\n' (skill_list ~snapshot ~skill_names ~surface) in
         check (pair bool bool) "only the selection is listed" (true, false)
           (List.mem "gate-other" rows, List.mem "gate-instruction" rows);
         let served =
           run_tool tool (`Assoc [ "identity", `Assoc [ "name", `String "gate-instruction" ] ])
         in
         check bool "the bundle tool reads it by its exact name" true
           (contains ~needle:"distinctive gate-instruction body" served);
         check bool "and does not refuse it" false
           (contains ~needle:"outside this keeper" served);
         let absent =
           run_tool tool (`Assoc [ "identity", `Assoc [ "name", `String "gate-absent" ] ])
         in
         check bool "a name no Skill holds is still refused" true
           (contains ~needle:"no Skill of the catalog is named" absent))
;;

(* The unit tests of the applicability question build the tool with the question
   already in it. This one reads through [make_tool_bundle_for_capability_surface],
   so a bundle that stops passing the question fails here. *)
let test_the_bundle_asks_once_whether_a_read_skill_applies () =
  let current_work = "inspect the current task" in
  let secret = "synthetic-turn-secret" in
  let turn_context =
    Keeper_gate_causal_context.create
      ~origin:Keeper_approval_origin.unavailable
      ~turn_id:(Some 1)
      ~initial:(`Assoc [ "user_message", `String current_work; "password", `String secret ])
  in
  Keeper_gate_causal_context.(
    record turn_context
      (completed_call ~operation:"read_notes" ~input:`Null ~returned:"ordinary result"
         (Tool_result.Completed ())));
  with_bundle_tools ~turn_context ~install_eio_context:true
    ~check_bundle:(fun _config bundle net sw ->
      let clock =
        match Eio_context.get_clock () with
        | Ok clock -> clock
        | Error detail -> fail detail
      in
      let server =
        Exact_output_fixture.start_server ~sw ~net ~clock
          (Exact_output_fixture.Reply
             {|{"model":"fixture-reviewer","answers":{"applicability":{"type":"choice","choice":"not_applicable","confidence":1,"probabilities":{"applicable":0,"not_applicable":1,"insufficient_context":0}}}}|})
      in
      let shipped = Masc_test_deps.shipped_system_one () in
      let destination : Runtime_schema.system_one_destination =
        { endpoint = server.base_url; model = "skill-review"; api_key_env = "SKILL_REVIEW_TEST_KEY" }
      in
      let policy =
        { shipped with
          routes = [ Skill_applicability, Decision_servers (destination, []) ] }
      in
      let tool =
        match
          List.find_opt
            (fun (tool : Agent_core.Tool.t) ->
               String.equal tool.schema.name Keeper_instruction_skill.skill_tool_name)
            bundle.Keeper_tools_agent_core.tools
        with
        | Some tool -> tool
        | None -> fail "the instruction skill put no tool on the surface"
      in
      let read ~skill_applicability =
        Masc_test_deps.with_system_one_policy { policy with skill_applicability } (fun () ->
          run_tool tool (`Assoc [ "identity", `Assoc [ "name", `String "gate-instruction" ] ]))
      in
      let body = "distinctive gate-instruction body" in
      Masc_test_deps.with_process_env destination.api_key_env (Some "synthetic-skill-key")
      @@ fun () ->
      check bool "with the setting off the body is served" true
        (contains ~needle:body (read ~skill_applicability:false));
      check int "and nobody is asked" 0 (Exact_output_fixture.post_count server);
      let served =
        Masc_test_deps.with_judges_told_more (fun () -> read ~skill_applicability:true)
      in
      check bool "the answer reaches the Keeper" true (contains ~needle:"not_applicable" served);
      check bool "and does not withhold the body" true (contains ~needle:body served);
      match Atomic.get server.requests with
      | [ request ] ->
        let state = Yojson.Safe.(from_string request |> Util.member "state") in
        check string "the one request carries the Skill that was read"
          (Yojson.Safe.to_string (Skill_reference.to_yojson (instruction_reference ())))
          Yojson.Safe.(Util.(state |> member "skill" |> member "reference") |> to_string);
        check string "and the current work" current_work
          Yojson.Safe.Util.(
            state
            |> member "turn_context"
            |> member "initial"
            |> member "user_message"
            |> to_string);
        check bool "but no secret of the turn" false (contains ~needle:secret request);
        check (list string) "judge opt-in does not extend the applicability request"
          [ "read_notes" ]
          Yojson.Safe.Util.(
            state |> member "turn_context" |> member "completed_tool_calls" |> to_list
            |> List.map (fun call -> call |> member "operation" |> to_string));
        check bool "and not of what that gave back" false
          Yojson.Safe.(contains ~needle:body (to_string (Util.member "turn_context" state)))
      | requests -> failf "one read asked %d times" (List.length requests))
    (fun _ _ _ _ _ _ -> ())
;;

(* The Skill reader and the listing answer the model without the handler of the
   other tools. Their inputs and results are additional evidence. *)
let test_the_judge_reads_the_calls_of_the_reader_and_the_listing () =
  let turn_context =
    Keeper_gate_causal_context.create
      ~origin:Keeper_approval_origin.unavailable ~turn_id:(Some 1) ~initial:`Null
  in
  with_bundle_tools ~turn_context ~install_eio_context:true
    ~check_bundle:(fun config bundle _net _sw ->
      let calls =
        [ Keeper_instruction_skill.skill_tool_name
        , `Assoc [ "identity", `Assoc [ "name", `String "gate-instruction" ] ]
        ; Keeper_identity_tool_search.tool_name, `Assoc [ "names", `List [ `String "no_such_tool" ] ]
        ]
      in
      let told =
        List.map
          (fun (name, input) ->
             let named (tool : Agent_core.Tool.t) = String.equal tool.schema.name name in
             match
               List.find_opt named
                 (bundle.Keeper_tools_agent_core.tools @ bundle.agent_core_tools)
             with
             | Some tool -> name, run_tool tool input
             | None -> failf "the bundle offers no %s" name)
          calls
      in
      let context =
        Keeper_gate_causal_context.for_judge
          ~base_path:config.Workspace.base_path ~keeper_name:"bundle-classifiable" turn_context
      in
      let evidence = context.snapshot () in
      let shown reads_results =
        (Hitl_summary_request.shown_to_judge ~reads_results ~keep_newest:0 evidence).shown
        |> Yojson.Safe.Util.member "completed_tool_calls" |> Yojson.Safe.Util.to_list
      in
      check (list (testable Yojson.Safe.pp Yojson.Safe.equal))
        "no Skill or listing inputs after opt-out" [] (shown false);
      check (list (pair string string)) "each call and what the model was told" told
        Yojson.Safe.Util.(
          shown true
          |> List.map (fun call ->
               call |> member "operation" |> to_string, call |> member "returned" |> to_string)))
    (fun _ _ _ _ _ _ -> ())
;;

let test_every_bundle_tool_is_classifiable () =
  with_bundle (fun () names ->
    let identity_tool_index =
      Masc.Keeper_identity_tool_index.of_tools ~descriptors:[] (identity_tools ())
    in
    let unclassifiable =
      List.filter
        (fun tool_name ->
           not (Policy.classifies ~identity_tool_index ~tool_name))
        names
    in
    match unclassifiable with
    | [] -> ()
    | names ->
      failf
        "the approval policy cannot classify %d tool(s) the bundle hands the \
         model: %s."
        (List.length names)
        (String.concat ", " names))
;;

let test_bundle_names_are_unique () =
  with_bundle (fun () names ->
    check
      int
      "bundle model names are unique"
      (List.length names)
      (List.length (List.sort_uniq String.compare names)))
;;

let test_bundle_matches_expected_projection () =
  with_bundle_tools (fun _config _meta snapshot () _surface tools ->
    let names = List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) tools in
    let skill_catalog =
      match Keeper_skill_catalog.of_snapshot snapshot with
      | catalog, [] -> catalog
      | _, _ :: _ -> fail "bundle Skill snapshot projection was rejected"
    in
    let identity_names =
      List.map
        (fun (offered : Keeper_identity_tools.offered_tool) ->
           offered.Keeper_identity_tools.schema.name)
        (identity_tools ())
    in
    let expected =
      Keeper_run_tools_setup.expected_model_tool_names
        ~identity_names
        ~skill_catalog
        ~model_visible_descriptors:(Keeper_tool_descriptor.model_visible_descriptors ())
        ()
    in
    check
      (list string)
      "instruction tools match the expected projection"
      expected
      (List.sort_uniq String.compare names);
    match
      Keeper_effective_tool_surface.For_testing.project
        ~keeper_name:"bundle-classifiable"
        ~runtime_id:"test.runtime"
        ~skills_left_out:[]
        ~tool_delivery:Keeper_effective_tool_surface.Tools_delivered
        ~native_posture:None
        ~tool_allow:None
        ~tool_deny:[]
        ~skill_names:None
        ~current_task_id:(Some "task-001")
        ~tool_authority:None
        ~skill_snapshot:snapshot
    with
    | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
    | Ok surface ->
      let effective_names =
        identity_names
        @ List.map
            (fun (tool : Keeper_effective_tool_surface.tool) -> tool.name)
            surface.tools
        |> List.sort_uniq String.compare
      in
      check (list string) "actual bundle equals effective surface" effective_names
        (List.sort_uniq String.compare names))
;;

let test_bundle_effect_contracts () =
  with_bundle_tools
  @@ fun _config _meta _snapshot () _surface tools ->
  let call_effect name input =
    match List.find_opt (fun (tool : Agent_core.Tool.t) ->
      String.equal tool.schema.name name) tools with
    | Some tool -> Agent_core.Tool.call_effect tool input
    | None -> fail ("fixture tool missing: " ^ name)
  in
  let check_effect name input expected =
    check bool (name ^ " effect contract") true (call_effect name input = expected)
  in
  check_effect "Read" (`Assoc ["file_path", `String "fixture.txt"])
    Agent_core.Tool.Read_only;
  check_effect "masc_board_list" (`Assoc []) Agent_core.Tool.Read_only;
  check_effect "Write" (`Assoc []) Agent_core.Tool.Effect_possible;
  check_effect "Execute" (`Assoc []) Agent_core.Tool.Effect_possible
;;

let rec has_schema_reference = function
  | `Assoc fields ->
    List.exists
      (fun (key, value) ->
         String.equal key "$ref"
         || String.equal key "$defs"
         || has_schema_reference value)
      fields
  | `List items -> List.exists has_schema_reference items
  | _ -> false
;;

let test_no_tool_advertises_a_schema_reference () =
  with_bundle_tools
  @@ fun _config _meta _snapshot () _surface tools ->
  List.iter
    (fun (tool : Agent_core.Tool.t) ->
       match tool.schema.input_schema with
       | Some schema when has_schema_reference schema ->
         failf "%s advertises an input schema holding $ref or $defs" tool.schema.name
       | Some _ | None -> ())
    tools
;;

let () =
  run
    "keeper_tool_bundle_classifiable"
    [ ( "the bundle"
      , [ test_case "Addon exports defer and load into the running agent" `Quick
            test_addon_exports_load_into_the_running_agent
        ; test_case "deferred batch creation commits or rejects all tasks" `Quick
            test_batch_creation_from_the_loaded_tool
        ; test_case "a creation denial also removes batch creation" `Quick
            test_batch_creation_respects_the_profile
        ; test_case "materialized image admission bounds each candidate tool view" `Quick
            test_per_candidate_image_projection
        ; test_case "an image account without its key is offered and says why" `Quick
            test_an_image_account_without_its_key_says_why
        ; test_case "real HTTP candidate changes retain captured image tool admission" `Quick
            test_driver_image_projection_candidate_change
        ; test_case "effect contracts survive bundle construction" `Quick
            test_bundle_effect_contracts
        ; test_case "no tool advertises a schema reference" `Quick
            test_no_tool_advertises_a_schema_reference
        ; test_case "is not empty" `Quick test_the_bundle_is_not_empty
        ; test_case "names are unique" `Quick test_bundle_names_are_unique
        ; test_case "matches the expected projection" `Quick
            test_bundle_matches_expected_projection
        ; test_case "the bundle is the model-visible surface" `Quick
            test_the_bundle_is_the_model_visible_surface
        ; test_case "stored-image reader is callable with read authority" `Quick
            test_stored_image_reader_is_callable_with_read_authority
        ; test_case "tools list reads supplied capability surface" `Quick
            test_tools_list_reads_the_supplied_capability_surface
        ; test_case "large tool and Skill inventory reaches the model inline" `Quick
            test_large_tools_list_stays_inline
        ; test_case "attached discovery respects selection and deferred loading" `Quick
            test_attached_discovery_does_not_load_or_widen
        ; test_case "restricted discovery has no attached service tools" `Quick
            test_restricted_discovery_excludes_attached_tools
        ; test_case "a Keeper without search can still find selected Skills" `Quick
            test_discovery_without_search_lists_only_selected_names
        ; test_case "the skill tool serves the body" `Quick
            test_the_skill_tool_serves_the_body
        ; test_case "the skill tool lists rows as the workspace chose" `Quick
            test_the_skill_tool_lists_rows_as_the_workspace_chose
        ; test_case "the bundle reads a Skill outside the selection by name" `Quick
            test_the_bundle_reads_a_skill_outside_the_selection_by_name
        ; test_case "the bundle asks once whether a read Skill applies" `Quick
            test_the_bundle_asks_once_whether_a_read_skill_applies
        ; test_case "the judge reads the calls of the reader and the listing" `Quick
            test_the_judge_reads_the_calls_of_the_reader_and_the_listing
        ] )
    ; ( "the approval policy"
      , [ test_case "can classify every tool in it" `Quick
            test_every_bundle_tool_is_classifiable
        ] )
    ]
;;
