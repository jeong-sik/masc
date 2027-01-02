(** Real declaration, Skill publication, turn projection, and resource reader.
    Only observer process/source acquisition use a fixture backend. This does
    not claim a model turn, game action, or Docker qualification. *)
open Alcotest
open Masc
module Snapshot = Skill_catalog_snapshot
module Service = Skill_catalog_snapshot_service
module Catalog = Keeper_skill_catalog

let get = function Ok value -> value | Error _ -> fail "fixture operation failed"
let unwrap = function Ok value -> value | Error message -> fail message
let member = Yojson.Safe.Util.member
let json_string key value = member key value |> Yojson.Safe.Util.to_string
let values key value = member key value |> Yojson.Safe.Util.to_list
let digest bytes = Agent_core_sha256.hex bytes
let read path = In_channel.with_open_bin path In_channel.input_all
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes)
let ordinary_body = "Continue the ordinary task using the existing tools."
let document name body =
  Printf.sprintf "---\nname: %s\ndescription: Read task evidence\n---\n%s" name body
let base_config = {|[skills]
resource-read-max-bytes = 16384
[[skills.sources]]
id = "ordinary"
anchor = "base-path"
path = "skills"
access = "read-only"
|}
let bundled_files = [
  "lane.toml";
  "skills/observation-rows/SKILL.md";
  "skills/observation-rows/references/notes.md";
  "skills/observation-rows/scripts/summarize.sh";
]
(* [folder] is relative to the repository root. *)
let fixture_package_source folder =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> Filename.concat root folder
  | None -> Filename.concat (Filename.dirname Sys.executable_name) ("../" ^ folder)

type fixture = {
  config : Workspace.config;
  workspace : Service.workspace;
  declarations : string;
  declaration : string;
  runtime_config : string;
  package : string;
  stops : int ref;
  starts : int ref;
  cleanup_available : bool ref;
  observation_available : bool ref;
}

(* The machine workers publish each export from the embedded
   tools/<name>.toml as name, description and input schema
   (msx_addon_worker / dos_addon_worker [definition]). The fixture publishes
   the same definitions, so the exports it reports match what an attached
   worker would offer. *)
let worker_tool_definition name =
  match Embedded_config.read ("tools/" ^ name ^ ".toml") with
  | None -> failf "no embedded definition for exported tool %s" name
  | Some contents ->
    match Tool_definition_toml.load ~name ~contents with
    | Error message -> fail message
    | Ok definition ->
      let schema = definition.Tool_definition_toml.schema in
      match Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name", `String schema.name;
          "description", `String schema.description; "inputSchema", schema.input_schema]) with
      | Ok tool -> tool
      | Error message -> fail message

let backend fixture : Lane_addon_runtime.For_testing.backend = {
  start = (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~(package : Lane_addon_types.package) ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
    incr fixture.starts;
    let stopped = ref false in
    let exported = List.map worker_tool_definition package.exported_tools in
    let connection : Lane_addon_runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
            host = None; resource = Masc.Lane_addon_lifecycle.Container_resource (digest instance_id);
        exported_tools = (fun () -> exported);
        call_exported_tool = (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments:_ -> Error (Lane_addon_call_context.Transport_error "no exported tools"));
        explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
        operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
        call_operator=(fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable);
        action_schema = (fun () -> None);
        act = (fun ~arguments:_ -> Error "read-only fixture");
      observe = (fun ~binding:_ ~sources:_ ->
        if !(fixture.observation_available)
        then Ok { Lane_addon_types.rows = []; coverage = [] }
        else Error "fixture observation unavailable");
      stop = (fun () ->
        if not !(fixture.cleanup_available) then Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "fixture cleanup unavailable")
        else (if not !stopped then (stopped := true; incr fixture.stops); Ok (Masc.Lane_addon_lifecycle.Released {engine=Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine";container_id=Some (digest instance_id)})));
    } in
    ignore (on_authority (Masc.Lane_addon_lifecycle.Container_authority {runtime=Masc.Lane_addon_types.Docker;engine=Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine"}));
    on_created connection;
    Ok connection);
  package_ready = (fun ~package:_ -> Ok ());
  acquire = (fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ -> Ok (`List []));
  recover_stop = (fun ~state_owner:_ ~instance_id:_ ~authority ~resource ->
      match authority,resource with
      | Masc.Lane_addon_lifecycle.Container_authority {engine;_},None ->
          Ok (Masc.Lane_addon_lifecycle.Released {engine;container_id=None})
      | Masc.Lane_addon_lifecycle.Container_authority {engine;_},Some (Masc.Lane_addon_lifecycle.Container_resource id) ->
          Ok (Masc.Lane_addon_lifecycle.Released {engine;container_id=Some id})
      | Masc.Lane_addon_lifecycle.Container_authority _,Some (Masc.Lane_addon_lifecycle.Native_resource _)
      | Masc.Lane_addon_lifecycle.Native_admission _,(None | Some _) ->
          Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "container fixture cannot release native resources"));
  condition_met = (fun ~runtime:_ _ -> true);
  sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok []);
}

let dispatch fixture operation fields =
  Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Unresolved_turn ~config:fixture.config ~operation (`Assoc fields)
  |> Result.map_error Lane_addon_operation.error_to_string |> unwrap
let inspect fixture = dispatch fixture Lane_addon_operation.Inspect []
let reconcile fixture =
  Lane_addon_configuration_pass.reconcile_configuration ~config:fixture.config ~directory:fixture.declarations |> unwrap;
  Lane_addon_snapshot.configuration_json (Lane_addon_instance.manager fixture.config)
    ~reader:{ Lane_addon_visibility.access = Lane_addon_sources.Operator_configuration;
      keeper_caller = Keeper_access.Unresolved_turn }
let snapshot fixture =
  match Service.current ~workspace:fixture.workspace with
  | Some snapshot -> snapshot
  | None -> fail "the existing Skill service has no publication"
let refresh_base fixture =
  match Service.refresh ~workspace:fixture.workspace ~user_home:None
    ~read_config:(fun () -> { Service.path = "/fixture/runtime.toml"; source_text = read fixture.runtime_config }) with
  | Service.Published snapshot | Unchanged snapshot -> snapshot
let skill snapshot name =
  match Snapshot.find_effective_by_name snapshot name with
  | Some entry -> entry
  | None ->
    failf "Skill %s is absent; the snapshot has %s" name
      (String.concat ", "
         (List.map (fun (entry : Snapshot.entry) -> entry.directory) (Snapshot.entries snapshot)))
let absent snapshot name = Option.is_none (Snapshot.find_effective_by_name snapshot name)
(* The keeper tool surface builds its Skill tool the same way: the published
   snapshot's catalog becomes instruction Skills, and those become one tool. *)
let tool fixture =
  match Service.current ~workspace:fixture.workspace with
  | None -> fail "no published Skill snapshot"
  | Some snapshot ->
      let catalog, _diagnostics = Catalog.of_snapshot snapshot in
      let available_list =
        match Snapshot.config_state snapshot with
        | Snapshot.Configured { config; _ } -> config.Skill_source_config.available_list
        | Config_rejected _ | Config_unreadable _ -> fail "the published Skill config was refused"
      in
      (match Keeper_instruction_skill.instruction_skills_of_catalog catalog with
       | [] -> fail "expected the existing keeper_skill tool"
       | instruction_skills ->
           Keeper_instruction_skill.make_instruction_skill_tool
             ~config:fixture.config ~available_list ~instruction_skills () |> Result.get_ok)
let invoke tool id input =
  let invocation = Agent_core.Tool_contract.Invocation.create
    ~tool_use_id:id ~turn:0
    ~schedule:{ planned_index=0; batch_index=0; batch_size=1; execution_mode=Agent_core.Tool_contract.Serial }
    ~completion:(Agent_core.Tool.completion tool) in
  tool.Agent_core.Tool.handler (Agent_core.Tool.Execution_env.create ~invocation ()) input
let checked_read tool id input expected =
  match invoke tool id input with
  | Error error -> fail error.Agent_core.Llm_provider.Types.message
  | Ok (output : Agent_core.Llm_provider.Types.tool_output) ->
      check string "exact resource/body bytes" expected output.content;
      let metadata = match output._meta with Some value -> value | None -> fail "Skill read metadata missing" in
      check string "actual read SHA-256" (digest expected) (json_string "sha256" metadata);
      check int "actual read byte count" (String.length expected)
        (member "bytes" metadata |> Yojson.Safe.Util.to_int)
let with_file reference file =
  match Skill_reference.to_yojson reference with
  | `Assoc fields -> `Assoc (("file", `String file) :: fields)
  | _ -> fail "Skill reference is not an object"
let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001; loop ()) in
  loop ()
let installed fixture =
  inspect fixture |> values "instances"
  |> List.find (fun row -> member "configuration" row |> json_string "id" = "msx-installation")
let await_observer clock fixture =
  await clock (fun () -> installed fixture |> member "observation_seq" |> Yojson.Safe.Util.to_int |> fun seq -> seq > 0)
let detach clock fixture =
  let id = installed fixture |> json_string "instance_id" in
  ignore (dispatch fixture Lane_addon_operation.Detach ["instance_id", `String id]);
  await clock (fun () -> !(fixture.stops) = 1);
  await clock (fun () -> installed fixture |> member "phase" |> json_string "kind" = "detached");
  (* Exercise the maintenance publication after cleanup completes. This
     fixture drives reconciliation explicitly rather than starting Pulse. *)
  ignore (reconcile fixture);
  await clock (fun () -> absent (snapshot fixture) "observation-rows")

let with_fixture ?(runtime_text=base_config) ?(package_folder="test/fixtures/lane-addons/skill-package")
    ?(package_files=bundled_files)
    ?(sources="[{source_id = \"machine\", kind = \"msx_capture\"}]") f =
  let root = Filename.temp_dir "lane-skill-workflow-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let config_root = Filename.concat root ".masc/config" in
    let declarations = Filename.concat config_root "lane-addons" in
    Fs_compat.mkdir_p declarations;
    let runtime_config = Filename.concat config_root "runtime.toml" in
    write runtime_config runtime_text;
    write (Filename.concat root "skills/ordinary-guide/SKILL.md") (document "ordinary-guide" ordinary_body);
    let package = Filename.concat root ("packages/" ^ Filename.basename package_folder) in
    List.iter (fun relative -> write (Filename.concat package relative)
      (read (Filename.concat (fixture_package_source package_folder) relative))) package_files;
    let declaration = Filename.concat declarations "msx.toml" in
    write declaration (Printf.sprintf {|id = "msx-installation"
run_id = "existing-machine"
manifest_path = %S
[binding]
machine_id = "workspace-msx"
sources = %s
|} (Filename.concat package "lane.toml") sources);
    Masc_test_deps.with_workspace root (fun () ->
      Eio_main.run (fun env ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
          Eio.Switch.run (fun sw ->
            Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
                Lane_addon_runtime.For_testing.reset ();
                let workspace = Service.workspace_of_base_path ~base_path:root |> get in
                let fixture = { config=Workspace.default_config root; workspace; declarations;
                  declaration; runtime_config; package; stops=ref 0; starts=ref 0;
                  cleanup_available=ref true; observation_available=ref true } in
                ignore (refresh_base fixture);
                Lane_addon_exports.register_skill_export_handler Server_skill_snapshot_runtime.publish_lane_skills;
                Lane_addon_runtime.For_testing.with_backend (backend fixture)
                  (fun () -> f (Eio.Stdenv.clock env) fixture)))))))

let test_declaration_catalog_and_resources () = with_fixture (fun clock fixture ->
  let original_config = read fixture.runtime_config in
  let ordinary_reference = skill (snapshot fixture) "ordinary-guide" |> Snapshot.entry_reference in
  ignore (reconcile fixture);
  await_observer clock fixture;
  let published = snapshot fixture in
  check int "ordinary and package Skill are both discovered" 2 (List.length (Snapshot.effective_entries published));
  let entry = skill published "observation-rows" in
  let reference = Snapshot.entry_reference entry in
  check string "stable declaration-owned source identity"
    (Lane_addon_exports.skill_source_id (Lane_addon_exports.Declaration "msx-installation"))
    (Skill_source_config.source_id_to_string entry.identity.source_id);
  let source = Snapshot.sources published |> List.find (fun (scan : Snapshot.source_scan) -> scan.source.source.id = entry.identity.source_id) in
  check bool "package source is read-only" true (source.source.source.access = Skill_source_config.Read_only);
  let raw_document = read (Filename.concat fixture.package "skills/observation-rows/SKILL.md") in
  check string "content revision identifies exact SKILL.md bytes"
    (Skill_reference.content_revision_of_source_text raw_document
     |> Skill_reference.content_revision_to_string)
    (Snapshot.content_revision_to_string entry.content_revision);
  let reader = tool fixture in
  checked_read reader "read-skill" (Skill_reference.to_yojson reference) entry.document.body;
  List.iter (fun file ->
    checked_read reader ("read-" ^ file) (with_file reference file)
      (read (Filename.concat fixture.package ("skills/observation-rows/" ^ file))))
    ["scripts/summarize.sh"; "references/notes.md"];
  let catalog, diagnostics = Catalog.of_snapshot published in
  check int "instruction projection is valid" 0 (List.length diagnostics);
  let selected = Catalog.project_turn ~names:(Some ["ordinary-guide"]) ~global:catalog in
  check (list string) "existing exact-name selection remains authoritative" ["ordinary-guide"]
    (Catalog.skills selected.catalog |> List.map (fun (s : Catalog.skill) -> s.name));
  let none = Catalog.project_turn ~names:(Some []) ~global:catalog in
  check int "existing explicit empty selection still exposes none" 0 (List.length (Catalog.skills none.catalog));
  checked_read reader "ordinary-still-readable" (Skill_reference.to_yojson ordinary_reference) ordinary_body;
  ignore (refresh_base fixture);
  check bool "ordinary refresh retains registered package sources" false (absent (snapshot fixture) "observation-rows");
  check string "publication does not edit runtime configuration" original_config (read fixture.runtime_config);
  detach clock fixture)

let test_invalid_document_and_detach_preserve_ordinary_work () = with_fixture (fun clock fixture ->
  ignore (reconcile fixture);
  await_observer clock fixture;
  let published = snapshot fixture in
  let entry = skill published "observation-rows" in
  let reference = Snapshot.entry_reference entry in
  let frozen_reader = tool fixture in
  let ordinary_reference = skill published "ordinary-guide" |> Snapshot.entry_reference in
  let path = Filename.concat fixture.package "skills/observation-rows/SKILL.md" in
  let original = read path in
  write path "---\nname: observation-rows\n---\nMissing required description.\n";
  ignore (refresh_base fixture);
  check bool "malformed package document is absent from new discovery" true (absent (snapshot fixture) "observation-rows");
  check int "malformed document remains diagnosed" 1 (List.length (Snapshot.rejections (snapshot fixture)));
  checked_read (tool fixture) "ordinary-after-invalid" (Skill_reference.to_yojson ordinary_reference) ordinary_body;
  checked_read frozen_reader "frozen-turn-after-invalid" (Skill_reference.to_yojson reference) entry.document.body;
  check int "an invalid optional Skill does not stop its observer" 0 !(fixture.stops);
  write path original;
  ignore (refresh_base fixture);
  check bool "corrected document is discoverable" false (absent (snapshot fixture) "observation-rows");
  detach clock fixture;
  check bool "managed detach removes the installation declaration" false (Sys.file_exists fixture.declaration);
  checked_read (tool fixture) "ordinary-after-detach" (Skill_reference.to_yojson ordinary_reference) ordinary_body;
  checked_read frozen_reader "frozen-turn-after-detach" (Skill_reference.to_yojson reference) entry.document.body;
  (match invoke (tool fixture) "new-turn-after-detach" (Skill_reference.to_yojson reference) with
   | Error _ -> () | Ok _ -> fail "a new turn discovered the detached package Skill"))

let test_missing_read_policy_remains_an_optional_export_diagnostic () =
  with_fixture ~runtime_text:"" (fun clock fixture ->
    ignore (reconcile fixture);
    await_observer clock fixture;
    check int "no invented read policy exposes package resources" 0 (List.length (Snapshot.entries (snapshot fixture)));
    check bool "missing policy has a visible package-source diagnostic" true
      (Service.additional_source_diagnostics ~workspace:fixture.workspace <> []);
    check string "read policy is not written into runtime.toml" "" (read fixture.runtime_config);
    check int "optional export rejection does not remove the observer" 0 !(fixture.stops);
    detach clock fixture)

let has_source fixture owner =
  let id = Lane_addon_exports.skill_source_id owner in
  Snapshot.sources (snapshot fixture) |> List.exists (fun (scan : Snapshot.source_scan) ->
    Skill_source_config.source_id_to_string scan.source.source.id = id)

let instance fixture id =
  inspect fixture |> values "instances"
  |> List.find (fun row -> json_string "instance_id" row = id)

let test_disabled_cleanup_withdraws_skill_until_replacement () =
  with_fixture (fun clock fixture ->
    ignore (reconcile fixture);
    await_observer clock fixture;
    let id = installed fixture |> json_string "instance_id" in
    let source = read fixture.declaration in
    let owner = Lane_addon_exports.Declaration "msx-installation" in
    let original = skill (snapshot fixture) "observation-rows" in
    let frozen_reader = tool fixture in
    fixture.cleanup_available := false;
    Fun.protect ~finally:(fun () -> fixture.cleanup_available := true) (fun () ->
      write fixture.declaration ("enabled = false\n" ^ source);
      ignore (reconcile fixture);
      check bool "off withdraws discovery before cleanup finishes" false (has_source fixture owner);
      await clock (fun () -> instance fixture id |> member "phase" |> json_string "kind" = "failed");
      ignore (reconcile fixture);
      check bool "failed cleanup does not republish the Skill" false (has_source fixture owner);
      check bool "new readers cannot discover the stopped package" true
        (absent (snapshot fixture) "observation-rows");
      check string "off keeps the declaration" ("enabled = false\n" ^ source) (read fixture.declaration);
      check bool "ordinary Skill survives failed optional cleanup" false
        (absent (snapshot fixture) "ordinary-guide");
      checked_read frozen_reader "frozen-turn-after-disable"
        (Skill_reference.to_yojson (Snapshot.entry_reference original)) original.document.body;
      write fixture.declaration source;
      ignore (reconcile fixture);
      check int "reenable does not overlap failed cleanup" 1 !(fixture.starts);
      check bool "reenable does not republish the stopping incarnation" false (has_source fixture owner));
    ignore (reconcile fixture);
    await clock (fun () -> instance fixture id |> member "phase" |> json_string "kind" = "detached");
    ignore (reconcile fixture);
    let replacement = inspect fixture |> values "instances" |> List.find (fun row ->
      json_string "instance_id" row <> id
      && (member "phase" row |> json_string "kind") <> "detached") in
    let replacement_id = json_string "instance_id" replacement in
    await clock (fun () -> instance fixture replacement_id |> member "observation_seq" |> Yojson.Safe.Util.to_int |> fun n -> n > 0);
    ignore (reconcile fixture);
    check int "one replacement after confirmed cleanup" 2 !(fixture.starts);
    check bool "replacement restores discovery" true (has_source fixture owner);
    check bool "the replacement supersedes the retired incarnation's record" false
      (inspect fixture |> values "instances"
       |> List.exists (fun row -> json_string "instance_id" row = id));
    ignore (dispatch fixture Lane_addon_operation.Detach ["instance_id", `String replacement_id]);
    await clock (fun () -> instance fixture replacement_id |> member "phase" |> json_string "kind" = "detached"))

let test_failed_observation_and_manual_sources_remain_exported () =
  with_fixture (fun clock fixture ->
    ignore (reconcile fixture);
    await_observer clock fixture;
    let id = installed fixture |> json_string "instance_id" in
    let source = read fixture.declaration in
    let owner = Lane_addon_exports.Declaration "msx-installation" in
    fixture.observation_available := false;
    ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id", `String id]);
    await clock (fun () -> instance fixture id |> member "phase" |> json_string "kind" = "failed");
    ignore (reconcile fixture);
    check bool "ordinary failed observation retains its Skill" true (has_source fixture owner);
    write fixture.declaration ("enabled = false\n" ^ source);
    let unreadable = Filename.concat fixture.declarations "unreadable.toml" in
    Unix.mkdir unreadable 0o700;
    let status = reconcile fixture in
    check bool "incomplete inventory is not off authority" false
      (member "complete" status |> Yojson.Safe.Util.to_bool);
    check bool "incomplete inventory preserves the non-stopping source" true (has_source fixture owner);
    check int "incomplete inventory did not stop the worker" 0 !(fixture.stops);
    Unix.rmdir unreadable;
    fixture.observation_available := true;
    let manual = dispatch fixture Lane_addon_operation.Attach ["manifest_path", `String (Filename.concat fixture.package "lane.toml");
      "run_id", `String "manual-world"; "binding", `Assoc ["machine_id", `String "workspace-msx";
        "sources", `List [`Assoc ["source_id", `String "machine"; "kind", `String "msx_capture"]]]]
      |> json_string "instance_id" in
    await clock (fun () -> instance fixture manual |> member "observation_seq" |> Yojson.Safe.Util.to_int |> fun n -> n > 0);
    ignore (reconcile fixture);
    check bool "off removes only the declared source" false (has_source fixture owner);
    check bool "active manual source remains published" true (has_source fixture (Lane_addon_exports.Instance manual));
    await clock (fun () -> instance fixture id |> member "phase" |> json_string "kind" = "detached");
    ignore (dispatch fixture Lane_addon_operation.Detach ["instance_id", `String manual]);
    await clock (fun () -> instance fixture manual |> member "phase" |> json_string "kind" = "detached"))

let test_a_keeper_without_mac_apps_is_not_told_how () = with_fixture (fun clock fixture ->
  let manifest = Filename.concat fixture.package "lane.toml" in
  write manifest (read manifest ^ {|
[world.tools]
callers = "keeper_with_mac_apps"
export = ["masc_msx_step"]
|});
  Lane_addon_instance.install_mac_apps_switch (fun ~base_path:_ ~keeper_name -> String.equal keeper_name "with-apps");
  ignore (reconcile fixture);
  await_observer clock fixture;
  let catalog, _diagnostics = Catalog.of_snapshot (snapshot fixture) in
  let told who access expected =
    let withheld = Lane_addon_exports.withheld_skill_sources ~config:fixture.config ~access in
    let over_mcp method_ params =
      Mcp_skill_methods.handle ~base_path:fixture.config.base_path ~withheld ~id:(`Int 1) method_ params in
    let sorted = List.sort String.compare in
    check (list string) (who ^ " in a turn") expected
      (Catalog.without withheld catalog |> Catalog.skills
       |> List.map (fun (skill : Catalog.skill) -> skill.name) |> sorted);
    check (list string) (who ^ " over MCP") expected
      (over_mcp Mcp_skill_methods.List None |> member "result" |> values "skills"
       |> List.map (json_string "name") |> sorted);
    check bool (who ^ " reads it over MCP") (List.mem "observation-rows" expected)
      (over_mcp Mcp_skill_methods.Get (Some (`Assoc ["name", `String "observation-rows"]))
       |> member "result" <> `Null) in
  let every_skill = ["observation-rows"; "ordinary-guide"] in
  told "a Keeper with Mac apps" (Lane_addon_sources.Keeper "with-apps") every_skill;
  told "the operator, who sets them up" Lane_addon_sources.Operator_configuration every_skill;
  told "any other Keeper" (Lane_addon_sources.Keeper "never-asked") ["ordinary-guide"];
  detach clock fixture)

let test_machine_package_skills_follow_attachment () =
  List.iter (fun (package_folder, names) ->
    let package_files = "lane.toml" :: List.map (fun name -> "skills/" ^ name ^ "/SKILL.md") names in
    with_fixture ~package_folder ~package_files ~sources:"[]" (fun clock fixture ->
      List.iter (fun name -> check bool "machine skill absent before attachment" true
        (absent (snapshot fixture) name)) names;
      ignore (reconcile fixture);
      await_observer clock fixture;
      let published = snapshot fixture in
      let reader = tool fixture in
      List.iter (fun name ->
        let entry = skill published name in
        checked_read reader ("read-" ^ name)
          (Skill_reference.to_yojson (Snapshot.entry_reference entry)) entry.document.body) names;
      let catalog, diagnostics = Catalog.of_snapshot published in
      check int "package instructions parse without diagnostics" 0 (List.length diagnostics);
      List.iter (fun name ->
        check bool "the catalog offers the package skill" true
          (List.exists (fun (entry : Catalog.skill) -> String.equal entry.name name)
             (Catalog.skills catalog))) names;
      detach clock fixture;
      List.iter (fun name -> check bool "detachment withdraws machine instructions" true
        (absent (snapshot fixture) name)) names;
      check bool "ordinary instructions survive machine detachment" false
        (absent (snapshot fixture) "ordinary-guide")))
    ["addons/msx-machine", ["msx-observe";"msx-play";"sangokushi-2"]; "addons/dos-machine", ["dos-play";"sangokushi-3"]]

let () = run "Lane package Skill workflow"
  ["declaration to existing reader", [
    test_case "machine package instructions follow attachment" `Quick test_machine_package_skills_follow_attachment;
    test_case "a Keeper without Mac apps is not told how to use them" `Quick test_a_keeper_without_mac_apps_is_not_told_how;
    test_case "disabled cleanup withdraws discovery until replacement" `Quick test_disabled_cleanup_withdraws_skill_until_replacement;
    test_case "non-stopping failures and manual sources remain available" `Quick test_failed_observation_and_manual_sources_remain_exported;
    test_case "catalog, exact body/resource bytes and existing controls" `Quick test_declaration_catalog_and_resources;
    test_case "invalid and detached exports preserve ordinary frozen turns" `Quick test_invalid_document_and_detach_preserve_ordinary_work;
    test_case "missing read policy remains local" `Quick test_missing_read_policy_remains_an_optional_export_diagnostic;
  ]]
