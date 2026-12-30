(* The disposable pool exercises a real tool descriptor, SSH and operator
   socket. It has an exact Task context and no real credentials. *)
open Masc
open Firecracker_smoke_support

let exercise ~state ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_sandbox_factory ~path:guest_file =
  let open Yojson.Safe.Util in
  let task_id = "task-903" and goal_id = "goal-21" in
  Workspace_goal_index.write_goal_task_links_result config [goal_id, [task_id]]
  |> require "prepare the smoke goal";
  let source =
    { Keeper_tool_call_log_context.empty_turn_context with
      task_id = Some task_id; turn_kind = Some Turn_record.Direct }
  in
  let ctx : Keeper_tool_runtime.context =
    { config; meta
    ; publication_recovery =
        { provider = Keeper_publication_recovery_availability.non_runtime_provider
        ; keeper_name = meta.name }
    ; ctx_work = Keeper_context_runtime.create ~eio:true ~system_prompt:"fixture"
    ; source_context = Some source; execution_scope = None
    ; turn_sandbox_factory; sw = None; clock = None; proc_mgr = None
    ; net = None; mcp_session_id = None; continuation_channel = None; principal = None
    ; release_post = (fun _ ~draft:_ -> Ok ())
    ; gate_context = None; turn_ref = None; gate_grant = None; tool_use_id = None; trace_id = None
    ; result_projection = None; capability_surface = Masc_test_deps.keeper_capability_surface () }
  in
  let descriptor = Keeper_tool_runtime.descriptor_for_internal "tool_read_file"
    |> Option.get in
  let read context =
    let result = Keeper_tool_runtime.handle {ctx with source_context = Some context}
        ~descriptor ~args:(`Assoc ["path", `String guest_file]) |> Option.get in
    expect "attributed read failed" (member "ok" (Yojson.Safe.from_string result.raw_output) = `Bool true)
  in
  read source;
  let stdin_content =
    {|{"worker":"smoke","operation":"workspace_overview","arguments":{"profile":"linux"}}|} ^ "\n" in
  let status, output, _ = Process_eio.run_argv_with_stdin_and_status_split ~timeout_sec
      ~stdin_content ["masc-firecracker"; "compute-operator"; state] in
  expect "operator failed to read the pool" (status = Unix.WEXITED 0);
  let activity = Yojson.Safe.from_string output |> member "result" |> member "activity" |> to_assoc in
  let generation, lease = match activity with
    | [entry] -> entry
    | _ -> failwith "the active work disk has no unique boot"
  in
  let ticket = member "last_ticket" lease |> to_string in
  let endpoint = Keeper_sandbox_ssh.resolve_endpoint ~base_path:config.base_path ~keeper_name:meta.name
    |> require "resolve the pool" in
  let row keeper = `Assoc
    ["state", `String "running"; "keeper", `String keeper; "generation", `String generation;
     "tickets", `List []; "last_ticket", `String ticket] in
  let observe () =
    let dashboard = Server_workspace_requests.project ~base_path:config.base_path ~endpoint:(Some endpoint)
        (`Assoc ["usage", `Assoc ["guests", `List [row meta.name; row peer_name]]]) in
    member "guests" (member "usage" dashboard)
  in
  let guests = observe () in
  let receipt = member "last_request" (index 0 guests) in
  expect "tool or source was attributed to the wrong request"
    (member "tool" receipt = `String descriptor.public_name
     && member "turn_kind" receipt = `String "direct"
     && member "task_id" receipt = `String task_id
     && member "goal_ids" receipt = `List [`String goal_id]);
  expect "another Keeper received the call or the dashboard leaked the SSH ticket"
    (member "last_request" (index 1 guests) = `Null
     && not (List.mem_assoc "last_ticket" (to_assoc (index 0 guests))));
  read {source with task_id = Some "task-904"; turn_kind = Some Turn_record.Autonomous};
  expect "an older worker sample borrowed the next Task of the same Keeper"
    (member "last_request" (index 0 (observe ())) = `Null);
  report "Goal, Task, descriptor and Keeper matched a granted pool channel on the measured VM"
;;
