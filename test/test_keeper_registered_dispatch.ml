(** Exercise the Keeper adapter and the real hook and tag registries.
    No agent or remote handler is started. *)
open Alcotest
open Masc

type route =
  | Tagged | Direct | Reject | Reassigned | Lost_result | Other_workspace | Host | Missing
  | Session_required of { direct : bool; initially : bool }

let test_route route name () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = Filename.temp_dir "keeper-tag" "" in
  let config = Workspace.default_config root in
  let keeper_name = "registered-probe" in
  let meta = match Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_name; "trace_id", `String "tool-route"]) with
    | Ok meta -> meta
    | Error error -> fail error in
  let base_path = if route = Other_workspace then Filename.concat root "other" else root in
  let entry = Keeper_registry.For_testing.register ~base_path keeper_name meta in
  let previous = !Keeper_tool_shared_runtime.tag_dispatch_fn in
  Fun.protect ~finally:(fun () ->
    Keeper_tool_shared_runtime.tag_dispatch_fn := previous;
    Tool_dispatch.clear_hooks ();
    ignore (Keeper_registry.unregister_exact entry);
    Fs_compat.remove_tree root) @@ fun () ->
  Tool_dispatch.clear_hooks ();
  let schema : Masc_domain.tool_schema =
    { name; description = "test"; input_schema = `Assoc
        ["type", `String "object";
         "properties", `Assoc ["task_id", `Assoc ["type", `String "string"]];
         "required", `List [`String "task_id"]] } in
  Tool_dispatch.register_module_tag ~schemas:[schema] ~tag:Mod_task;
  let stages = ref [] and received = ref [] and observations = ref [] in
  let note stage = stages := stage :: !stages in
  let raw = `Assoc ["task_id", `String "old"; "_agent_name", `String "transport"] in
  let ready = `Assoc ["task_id", `String (if route = Host then "old" else "selected")] in
  let run origin ~name ~args =
    note origin;
    received := args :: !received;
    Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data:args () in
  Keeper_tool_shared_runtime.tag_dispatch_fn :=
    (fun ~config:_ ~keeper_name:_ ~agent_name:_ ~invocation:_ ~tag ~name ~args ->
      let label = if tag = Tool_dispatch.Mod_task then "tag" else "other-tag" in
      let result = run label ~name ~args in
      if route = Missing then None else Some result);
  let publish ~module_tag ~handler_binding ~mcp_context_required =
    Tool_spec.register (Tool_spec.create ~name ~description:schema.description
      ~module_tag ~handler_binding ~mcp_context_required ~input_schema:schema.input_schema ()) in
  (match route with
   | Session_required { direct; initially } ->
     Tool_catalog.For_testing.register_metadata name (Tool_catalog.metadata name);
     let handler_binding = if direct then Tool_spec.Registered (run "direct") else Tag_dispatch in
     publish ~module_tag:Mod_task ~handler_binding ~mcp_context_required:initially
   | Direct | Lost_result -> Tool_dispatch.register ~tool_name:name ~handler:(run "direct")
   | Tagged | Reject | Reassigned | Other_workspace | Host | Missing -> ());
  Tool_dispatch.register_pre_hook (fun ~schema:_ ~name:_ ~args:_ ->
    note "prepare";
    if route = Reassigned then (
      let replacement = {schema with input_schema = `Assoc [
        "type", `String "object"; "properties", `Assoc ["task_id", `Assoc ["type", `String "integer"]]]} in
      Tool_dispatch.register_module_tag ~schemas:[replacement] ~tag:Mod_misc);
    (match route with
     | Session_required { initially; _ } ->
       publish ~module_tag:Mod_misc ~handler_binding:Tag_dispatch
         ~mcp_context_required:(not initially)
     | Tagged | Direct | Reject | Reassigned | Lost_result | Other_workspace | Host | Missing -> ());
    if route = Host then Tool_dispatch.Pass else Tool_dispatch.Proceed ready);
  if route = Host || route = Reassigned then Tool_input_validation.register_pre_hook ();
  Tool_dispatch.register_pre_hook (fun ~schema:_ ~name ~args ->
    note "check";
    check bool "second hook sees prepared input" true (Yojson.Safe.equal args ready);
    if route = Reject then
      Tool_dispatch.Reject (Tool_result.error ~tool_name:name ~start_time:(Tool_timing.start ())
        ~failure_class:Tool_result.Workflow_rejection "rejected")
    else Tool_dispatch.Pass);
  Tool_dispatch.register_dispatch_observer (fun outcome result ->
    note "observe"; observations := (outcome, result) :: !observations);
  Tool_dispatch.set_span_wrapper (fun ?force_new_trace_id:_ ?surface:_ ~tool_name:_ body ->
    note "span";
    let result, label = body (fun () -> None) in
    (if route = Lost_result then None else result), label);
  let execution = match Keeper_tool_registered_runtime.handle_registered_tool_with_outcome ~invocation:None
      ~config ~keeper_name ~name ~args:raw with
    | None -> fail "registered call was not settled"
    | Some result -> result in
  let expected = match route with
    | Reject | Other_workspace | Session_required _ -> []
    | Direct | Lost_result -> ["direct"]
    | Tagged | Reassigned | Host | Missing -> ["tag"] in
  check (list string) "one path, no inner observer delivery"
    (["span"; "prepare"; "check"] @ expected) (List.rev !stages);
  check int "outer bridge owns all observations" 0 (List.length !observations);
  check bool "only the prepared task reaches the handler" true
    (List.for_all (fun args -> Yojson.Safe.equal ready args) !received);
  check bool "typed Keeper outcome" true
    (match route, execution.disposition with
     | Session_required _, Tool_result.Failed Policy_rejection
     | Reject, Tool_result.Failed Workflow_rejection
     | (Other_workspace | Lost_result | Missing), Tool_result.Failed Runtime_failure
     | (Tagged | Reassigned | Direct | Host), Tool_result.Completed () -> true
     | _ -> false)
;;

let () =
  run "keeper_registered_dispatch" [
    "route", [
      test_case "host strips internal markers" `Quick (test_route Host "test_host_tag");
      test_case "declining tag returns a failure" `Quick (test_route Missing "test_tag_none");
      test_case "prepared arguments reach the tag" `Quick (test_route Tagged "test_tag_argument");
      test_case "direct handler takes priority" `Quick (test_route Direct "test_tag_direct");
      test_case "rejection skips both" `Quick (test_route Reject "test_tag_rejected");
      test_case "registered tag and schema are held across hooks" `Quick (test_route Reassigned "test_tag_moved");
      test_case "tag retains the selected session requirement" `Quick
        (test_route (Session_required { direct = false; initially = true }) "test_tag_selected");
      test_case "tag observes a new session requirement" `Quick
        (test_route (Session_required { direct = false; initially = false }) "test_tag_current");
      test_case "direct retains the selected session requirement" `Quick
        (test_route (Session_required { direct = true; initially = true }) "test_direct_selected");
      test_case "direct observes a new session requirement" `Quick
        (test_route (Session_required { direct = true; initially = false }) "test_direct_current");
      test_case "lost span result never replays" `Quick (test_route Lost_result "test_tag_lost");
      test_case "same Keeper in a different workspace" `Quick (test_route Other_workspace "test_tag_workspace");
    ]
  ]
;;
