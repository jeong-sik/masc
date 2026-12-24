(** Real Keeper deferred loading -> Runtime -> the Candle worker over MCP.
    Only the process launcher is substituted; no provider, payout, installed
    binary or visible UI is exercised. *)
open Alcotest
open Masc
module P = Lane_addon_worker_protocol
module Json = Yojson.Safe.Util
let get = function Ok value -> value | Error detail -> fail detail
let io f = Eio_unix.run_in_systhread f
let keeper = "deferred-addon-fixture"
let tool_name = "candle_appraise"
let json = testable Yojson.Safe.pp Yojson.Safe.equal
let () = Mirage_crypto_rng_unix.use_default ()
let write path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun output -> output_string output text)
let protocol_error = function
  | P.Invalid_contract detail | Protocol_failed detail | Invalid_observation detail -> detail
  | Host_refusal (Lane_addon_call_context.Rejected detail | Unavailable detail
      | Activity_disabled detail | Activity_unobserved detail) -> detail
  | Stopped -> "actual MCP worker stopped"
let invocation_error = function
  | P.Host_refusal refusal -> Lane_addon_call_context.Host_refusal refusal
  | (P.Invalid_contract _ | Protocol_failed _ | Invalid_observation _ | Stopped) as error ->
      Lane_addon_call_context.Transport_error (protocol_error error)

(* A second worker with one exported tool, run by this executable itself. *)
let companion_argument = "--companion-worker"
let companion_tool = "companion_read"
let () = match Sys.argv with
  | [|_; argument|] when String.equal argument companion_argument ->
      let module Server = Lane_worker_server.Make (Mcp_protocol_eio.Stdio_transport) in
      let closed properties = `Assoc ["type",`String "object";"additionalProperties",`Bool false;
        "properties",`Assoc properties] in
      let tool name : Mcp_protocol.Mcp_types.tool = {name;description=Some "A test fixture.";
        input_schema=closed [];output_schema=None;title=None;icon=None;execution=None;annotations=None} in
      Eio_main.run (fun env ->
        Server.run ~name:"companion" ~version:"0.1.0" ~max_reply_bytes:4194304
          ~tools:[tool "lane_observe";tool companion_tool;
            {(tool Lane_addon_call_context.tool_name) with input_schema=Lane_addon_call_context.input_schema}]
          (fun ?id:_ _ _ -> {(Mcp_protocol.Mcp_types.tool_result_of_text "companion") with
            structured_content=Some (`Assoc ["rows",`List [];"coverage",`List []])})
          ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env)
            ~stdout:(Eio.Stdenv.stdout env) ()));
      exit 0
  | _ -> ()

type call = { instance : string; arguments : Yojson.Safe.t; result : Mcp_protocol.Mcp_types.tool_result }
let backend env base_path calls : Lane_addon_runtime.For_testing.backend = {
  start = (fun ~sw ~state_owner ~instance_id ~installation_id ~package ~binding:_
      ~on_authority ~is_live_instance:_ ~on_created ->
    let owner = Option.to_result ~none:"actual package requires persistent state" state_owner |> get in
    let state = Filename.concat base_path
      ("worker-state-" ^ Lane_addon_store.digest (Lane_addon_worker_state.identity owner)) in
    Fs_compat.mkdir_p state;
    let contract = P.contract_of_package package |> Result.map_error protocol_error |> get in
    let protocol = P.create ~instance_id ~contract () in
    get (on_authority (Lane_addon_lifecycle.Native_admission {installation_id}));
    let command,args = match package.id with
      | "candle-appraiser" ->
          Filename.concat (Filename.dirname Sys.executable_name) "masc-addon-worker",
          ["candle-appraiser";"--state-dir";state]
      | _ -> Sys.executable_name,[companion_argument] in
    let client = Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env) ~command ~args
      ~max_response_bytes:contract.max_reply_bytes ()
      |> Result.map_error Agent_core.Error.to_string |> get in
    P.initialize protocol client |> Result.map_error protocol_error |> get;
    let connection : Lane_addon_runtime.For_testing.connection = {
      browser=None;resource=Lane_addon_lifecycle.Native_resource {pid=Unix.getpid ();started=None};
      await_exit=(fun () -> Format.asprintf "%a" Eio.Process.pp_status (Agent_core.Mcp.await_exit client));
      resolved_image=None;
      observe=(fun ~binding ~sources -> P.observe protocol ~binding ~sources |> Result.map_error protocol_error);
      exported_tools=(fun () -> P.exported_tools protocol);
      call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~name ~arguments ->
        let result = P.call_exported_tool ~on_result ~on_dispatch ?authorize ~principal protocol ~name ~arguments
          |> Result.map_error invocation_error in
        (match result with
         | Ok result -> calls := {instance=instance_id;arguments;result} :: !calls
         | Error _ -> ());
        result);
      operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
      call_operator=(fun ~admit:_ ~arguments:_ -> Error Masc.Lane_addon_worker_protocol.Operator_unavailable);
      action_schema=(fun () -> P.action_schema protocol);
      act=(fun ~arguments -> P.act protocol ~arguments |> Result.map_error protocol_error);
      stop=(fun () -> P.close protocol;Ok (Lane_addon_lifecycle.Native_released {installation_id;instance_id}));
      host=Some {list_requests=(fun ~after -> P.host_requests protocol ~after |> Result.map_error protocol_error);
        deliver=(fun ~arguments -> P.host_result protocol ~arguments |> Result.map_error protocol_error)}} in
    on_created connection;Ok connection);
  package_ready=(fun ~package:_ -> Ok ());
  acquire=(fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_
    ~read_browser_document:_ ~binding:_ -> Ok (`List []));
  recover_stop=(fun ~state_owner:_ ~instance_id ~authority ~resource:_ -> match authority with
    | Lane_addon_lifecycle.Native_admission {installation_id} ->
        Ok (Lane_addon_lifecycle.Native_released {installation_id;instance_id})
    | Lane_addon_lifecycle.Container_authority _ ->
        Error (Lane_addon_lifecycle.Cleanup_unconfirmed "the fixture owns no container"));
  condition_met=(fun ~runtime:_ _ -> true);
  sweep=(fun ~runtime:_ ~is_live_instance:_ -> Ok []);
}

let exports config = Keeper_lane_addon_runtime.snapshot ~config ~keeper_name:keeper
let find_export config =
  let snapshot = exports config in
  match List.filter (fun (export:Lane_addon_exports.tool_export) -> export.tool.name=tool_name) snapshot.exports with
  | [] -> None | [export] -> Some export | _::_::_ -> fail "the actual tool export is ambiguous"
let await clock predicate = Eio.Time.with_timeout_exn clock 15. (fun () ->
  let rec loop () = match predicate () with
    | Some value -> value | None -> Eio.Time.sleep clock 0.005;loop () in
  loop ())
let invocation id (tool:Agent_core.Tool.t) = Agent_core.Tool_contract.Invocation.create
  ~tool_use_id:id ~turn:0
  ~schedule:{planned_index=0;batch_index=0;batch_size=1;execution_mode=Agent_core.Tool_contract.Serial}
  ~completion:(Agent_core.Tool.completion tool)
let execute id tool input = Agent_core.Tool.execute ~invocation:(invocation id tool) tool input
let successful id tool input = match execute id tool input with
  | Ok output -> output
  | Error error -> fail error.Agent_core.Types.message
let agent_tool agent name = match Agent_core.Tool_set.find name (Agent_core.Agent.tools agent) with
  | Some tool -> tool | None -> fail ("tool not callable in the actual Agent: " ^ name)

let with_bundle ~config ~meta ~net ~export ?(extra_exports=[]) ~deny f =
  let skill_config = match Skill_source_config.parse_text "" with
    | Ok config -> config | Error _ -> fail "empty Skill configuration is invalid" in
  let snapshot = match Skill_catalog_snapshot.configured ~config:skill_config [] with
    | Ok snapshot -> snapshot | Error _ -> fail "empty frozen Skill snapshot is invalid" in
  let surface = Keeper_capability_surface.create_with_descriptors
    ~tool_descriptors:(Keeper_lane_addon_descriptor.create export
      :: List.map Keeper_lane_addon_descriptor.create extra_exports)
    ~tool_deny:deny ~skill_names:None
    ~global_skill_catalog:Keeper_skill_catalog.empty
    ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot) in
  let context = Keeper_context_runtime.create ~eio:false ~system_prompt:"Actual deferred Addon fixture" in
  let receipt_context = Keeper_context_core.agent_core_context_of_context context in
  let receipts = Keeper_tool_load_receipts.restore ~source:receipt_context ~target:receipt_context
    |> Result.map_error Keeper_tool_load_receipts.error_to_string |> get in
  let cell = ref None in
  let bundle = Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface ~principal:None
    ~release_post:(fun _ ~draft:_ -> Ok ())
    ~config ~meta ~ctx_snapshot:context ~capability_surface:surface
    ~publication_recovery:{Keeper_publication_recovery_availability.provider=
      Keeper_publication_recovery_availability.non_runtime_provider;keeper_name=keeper}
    ~identity_surface:{Keeper_tools_agent_core.offered=[];agent_cell=cell;history=[];
      load_receipts=receipts;keeper_turn_id=1} () |> Result.get_ok in
  Fun.protect ~finally:bundle.cleanup (fun () ->
    let agent = Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~config:(Agent_core.Types.default_config ~model:"fixture-model")
      ~net ~tools:bundle.agent_core_tools () in
    cell := Some agent;f bundle agent)
let load agent =
  let loader = agent_tool agent Keeper_identity_tool_search.tool_name in
  ignore (successful "load-actual-addon" loader (`Assoc ["names",`List [`String tool_name]]));
  agent_tool agent tool_name
let latest calls = match !calls with call::_ -> call | [] -> fail "no actual exported worker RPC"
let payload calls =
  let result = (latest calls).result in
  check bool "actual worker returned no MCP error" false (result.is_error=Some true);
  Option.to_result ~none:"actual worker returned no structured content" result.structured_content |> get

let test_actual_deferred_worker_lifecycle () =
  let base_path = Filename.temp_dir "keeper-deferred-addon-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
  Masc_test_deps.with_workspace base_path (fun () ->
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    Eio_guard.enable ();Eio.Switch.on_release sw Eio_guard.disable;
    Fs_compat.set_fs (Eio.Stdenv.fs env);Masc_test_deps.init_eio_clock env;
    Fun.protect ~finally:(fun () -> Fs_compat.clear_fs ();Config_dir_resolver.reset ()) (fun () ->
    Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
    (* This separate executable has one test and registers no Exact runner.
       [For_testing.reset] clears managers, not that module-global runner.
       The real host cycle therefore records [No_exact_runner] and leaves
       the original pending request intact; it cannot fabricate a terminal. *)
    Config_dir_resolver.reset ();Lane_addon_runtime.For_testing.reset ();
    ignore (Masc_test_deps.init_unified_tool_registry ());
    let config = Workspace.default_config base_path in
    io (fun () -> Masc_test_deps.declare_fixture_keeper ~sandbox_image:"base" ~base_path
      ~sandbox_profile:(Some Keeper_types_profile.Docker) keeper);
    let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper;
      "instructions",`String (keeper ^ " fixture instructions");
      "trace_id",`String "actual-deferred-addon-trace"]) |> get in
    Keeper_meta_store.replace_snapshot config meta |> get;
    (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
      config with
     | Ok count -> check int "loader has one real current metadata owner" 1 count
     | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
    (* The server carries this package, so the declaration names it. It resolves
       to the folder [masc carried-addon-setup] writes. *)
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let carried = Lane_addon_carried.Candle_appraiser in
    ignore (io (fun () -> Lane_addon_carried.install ~packages carried)
      |> Result.map_error (Lane_addon_carried.install_error_to_string carried) |> get);
    let directory = Lane_addon_declaration_files.configuration_directory config in
    let source = Filename.concat directory "actual-deferred.toml" in
    let declaration enabled = Printf.sprintf {|id = "actual-deferred"
operator_authority = true
enabled = %b
run_id = "actual-deferred"
package = %S
[binding]
sources = []
|} enabled (Lane_addon_carried.name carried) in
    let reconcile () = Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> get |> ignore in
    let enabled value = io (fun () -> write source (declaration value));reconcile () in
    (* A second, admitted addon export keeps the deferred listing non-empty,
       so the denied bundle below still carries the discovery loader. Its
       repository manifest is outside this test workspace, so the declaration
       carries the operator's line (RFC lane-declaration-operator-authority
       6.3). *)
    let second_package = Lane_addon_manifest.load ~path:"fixtures/lane-addons/companion/lane.toml"
      |> Result.map_error Lane_addon_manifest.error_to_string |> get in
    let second_source = Filename.concat directory "actual-deferred-companion.toml" in
    let second_declaration enabled = Printf.sprintf {|id = "actual-deferred-companion"
operator_authority = true
enabled = %b
run_id = "actual-deferred-companion"
manifest_path = %S
[binding]
sources = []
|} enabled (Filename.concat second_package.directory "lane.toml") in
    io (fun () -> write second_source (second_declaration true));
    let calls = ref [] in
    Lane_addon_runtime.For_testing.with_backend (backend env base_path calls) (fun () ->
      enabled true;
      let original = await (Eio.Stdenv.clock env) (fun () -> reconcile ();find_export config) in
      let grade = match Candle_grade.of_string "medium" with Some grade -> grade
        | None -> fail "fixture Grade is not valid" in
      let question = Candle_appraisal_intent.question
        ~identity:{Candle_appraisal.goal_id="deferred-goal";request_id="deferred-payout";
          verification_run_id="deferred-proof"}
        ~prompt:"Judge the immutable deferred-tool fixture only."
        (Candle_appraisal.Grade {goal={title="Deferred tool fixture";measure=Goal_measure_fixture.measure;procedure="read the fixture"};
          grades=[grade,"Observed execution"]}) |> get in
      let intent = Candle_appraisal_intent.attempt question 0 in
      let submit = Candle_appraisal_intent.submit_arguments intent in
      let read = Candle_appraisal_intent.read_arguments intent in
      with_bundle ~config ~meta ~net:(Eio.Stdenv.net env) ~export:original ~deny:[] (fun _bundle agent ->
        check bool "unrequested schema is not yet callable" false
          (Agent_core.Tool_set.mem tool_name (Agent_core.Agent.tools agent));
        let loaded = load agent in
        check bool "loader installs the exact actual worker schema" true
          (loaded.schema.input_schema=Some original.tool.input_schema);
        (match execute "keeper-cannot-submit" loaded submit with
         | Error _ -> () | Ok _ -> fail "Keeper impersonated the host-only submission authority");
        check int "actual Keeper refusal reached worker once" 1 (List.length !calls);
        check bool "actual worker refuses Keeper submission" true ((latest calls).result.is_error=Some true);
        let submitted = Machine_addon_host.call_shared ~principal:Lane_addon_call_context.Operator
          ~config ~name:tool_name ~arguments:submit |> Result.map_error (function
            | Lane_addon_exports.Unavailable detail | Outcome_unknown detail -> detail
            | Host_refusal (Lane_addon_call_context.Rejected detail | Unavailable detail
                | Activity_disabled detail | Activity_unobserved detail) -> detail) |> get in
        check bool "actual admitted host stores pending work" false (submitted.is_error=Some true);
        check int "host admission makes one actual submission RPC" 2 (List.length !calls);
        check json "actual worker receives unchanged submitted input" submit (latest calls).arguments;
        check string "actual host submit reaches original instance" original.instance_id (latest calls).instance;
        check json "actual host submit retains original pending request" (`String "pending") (Json.member "state" (payload calls));
        let read_output = successful "actual-read" loaded read in
        check int "same Agent invocation reaches actual worker once" 3 (List.length !calls);
        check json "the same Agent consumes the actual worker structured result"
          (Mcp_protocol.Mcp_types.tool_result_to_yojson (latest calls).result)
          (Yojson.Safe.from_string read_output.content);
        check json "same Agent reads the same retained request" (`String (Candle_appraisal_intent.request_id intent))
          (Json.member "request_id" (payload calls));
        let count = List.length !calls in
        enabled false;
        check bool "Off immediately withdraws live tool discovery" true (Option.is_none (find_export config));
        (match execute "old-handler-off" loaded read with
         | Error _ -> () | Ok _ -> fail "old loaded handler executed while Off");
        check int "Off refusal sends no worker RPC" count (List.length !calls);
        ignore (await (Eio.Stdenv.clock env) (fun () ->
          reconcile ();
          if List.exists (fun (item:Lane_addon_inventory.inventory_instance) -> item.instance_id=original.instance_id)
              (Lane_addon_inventory.live_instances ~config)
          then None else Some ()));
        enabled true;
        let replacement = await (Eio.Stdenv.clock env) (fun () -> reconcile ();find_export config) in
        check bool "reattach publishes a new actual instance" true (replacement.instance_id<>original.instance_id);
        check bool "reattach publishes a distinct export authority" false
          (Lane_addon_tool_export.equal_owner original.owner replacement.owner);
        (match execute "old-handler-replacement" loaded read with
         | Error _ -> () | Ok _ -> fail "old Agent handler followed replacement");
        check int "stale export refusal does not reach the new worker" count (List.length !calls);
        let companion_export = await (Eio.Stdenv.clock env) (fun () ->
          List.find_opt (fun (export:Lane_addon_exports.tool_export) -> String.equal export.tool.name companion_tool)
            (exports config).exports) in
        with_bundle ~config ~meta ~net:(Eio.Stdenv.net env) ~export:replacement
          ~extra_exports:[companion_export] ~deny:["addon:" ^ tool_name]
          (fun denied_bundle denied_agent ->
            (* Denying this export does not remove unrelated composition
               controls, including recovery of retained work. The companion
               export above stays admitted, so the loader is installed and
               the test exercises the loader's exact denied name instead of
               assuming it has no other admitted tools to offer. *)
            check bool "denied export is absent from deferred discovery" false
              (List.mem tool_name denied_bundle.on_demand_tool_names);
            let loader = agent_tool denied_agent Keeper_identity_tool_search.tool_name in
            (match execute "load-denied-addon" loader
                (`Assoc ["names",`List [`String tool_name]]) with
             | Error _ -> ()
             | Ok _ -> fail "loader accepted a denied Addon export");
            check bool "denied actual export is never installed" false
              (Agent_core.Tool_set.mem tool_name (Agent_core.Agent.tools denied_agent));
            check int "deny causes no actual worker RPC" count (List.length !calls));
        with_bundle ~config ~meta ~net:(Eio.Stdenv.net env) ~export:replacement ~deny:[]
          (fun _ fresh_agent ->
            let fresh = load fresh_agent in
            ignore (successful "replacement-original-read" fresh read);
            check string "new Agent dispatches only to replacement" replacement.instance_id (latest calls).instance;
            check json "replacement reopens the original pending journal" (`String "pending")
              (Json.member "state" (payload calls));
            check json "replacement retains the same original request identity"
              (`String (Candle_appraisal_intent.request_id intent)) (Json.member "request_id" (payload calls))));
      enabled false;
      (* The companion was admitted only to keep the denied bundle's deferred
         listing non-empty; it must leave with the original, so the final
         reconcile detaches every Live instance this test created. *)
      io (fun () -> write second_source (second_declaration false));
      reconcile ();
      ignore (await (Eio.Stdenv.clock env) (fun () -> reconcile ();
        if Lane_addon_inventory.live_instances ~config = [] then Some () else None)))))))))

let () = run "Keeper actual deferred Addon worker"
  ["deferred-runtime",[test_case "load, call, withdraw and reconnect the original worker" `Quick
      test_actual_deferred_worker_lifecycle]]
