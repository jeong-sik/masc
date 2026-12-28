open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module Audit = Masc.Audit_log
module Events = Masc.Keeper_chat_events
module Gate = Masc.Keeper_tool_approval_gate
module Mode = Masc.Keeper_tool_approval_mode
module Registry = Masc.Keeper_tool_approval_registry
module Rows = Masc_test_deps.Audit_rows
module Storage = Masc.Keeper_storage
module Tools = Agent_core.Agent_tools

type scenario = Deny | Approve | Revoke_write_then_approve

let tool_name = "keeper_artifact_transfer"
let call_id = "send-take"
let storage = "studio"
let source = "take.bin"
let target = "answer.bin"
let bytes = "take\000\255\001\r\nend"

let input =
  `Assoc [ "action", `String "to_storage"; "storage", `String storage
         ; "path", `String source; "name", `String target ]
;;

let execute ~keeper_name ~tool ~(gate : Gate.t) ~events ~starts =
  let pre_tool_use = gate.pre_tool_use ~identity_tool_index:gate.identity_tool_index in
  let report =
    Tools.execute_tools
      ~context:(Agent_core.Context.create ())
      ~tools:[tool]
      ~hooks:{ Agent_core.Hooks.empty with pre_tool_use = Some pre_tool_use }
      ~tool_approval:gate.tool_approval
      ~event_bus:None
      ~tracer:Agent_core.Tracing.null
      ~agent_name:keeper_name
      ~turn_count:1
      ~usage:Agent_core.Types.empty_usage
      ~on_tool_execution_started:(fun ~invocation:_ ~tool_name:_ ~input:_ -> incr starts)
      [ Llm_provider.Types.ToolUse { id = call_id; name = tool_name; input } ]
  in
  (* A dispatch that bypasses the question must wake the reviewer too. *)
  Events.close events;
  match report with
  | Ok { Tools.completed_results = [result]; completion = Tools.Continue_after_batch } -> result
  | Ok _ -> fail "expected a single non-terminal tool result"
  | Error _ -> fail "the transfer batch failed"
;;

let review ~scenario ~base_path ~keeper_name ~registry ~events ~starts ~files ~grant () =
  (* The gate publishes this event after registering the exact waiter. *)
  match Events.subscribe events with
  | Events.Next
      (Events.Tool_approval_requested { tool_call_id; approval_id; tool_call_name; args; _ }) ->
    check string "provider call" call_id tool_call_id;
    check string "transfer tool" tool_name tool_call_name;
    check bool "review shows the requested file and destination" true
      (Yojson.Safe.equal input (Yojson.Safe.from_string args));
    check bool "the question is pending" true
      (Registry.is_pending registry ~base_path ~keeper_name ~tool_call_id ~approval_id);
    check int "the handler has not started" 0 !starts;
    check (list string) "no files while pending" [] (files ());
    let decision, expected =
      match scenario with
      | Deny -> Registry.Deny, Events.Answered_deny
      | Approve -> Registry.Approve, Events.Answered_approve
      | Revoke_write_then_approve ->
        grant Storage.Read;
        Registry.Approve, Events.Answered_approve
    in
    let answer () =
      Registry.settle ~base_path registry ~keeper_name ~tool_call_id ~approval_id decision
    in
    check bool "the first answer settles the question" true (answer ());
    check bool "a repeated answer is refused" false (answer ());
    (match Events.subscribe events with
     | Events.Next
         (Events.Tool_approval_settled { approval_id = id; tool_call_id = call; outcome }) ->
       check string "same question settled" approval_id id;
       check string "same call settled" tool_call_id call;
       check bool "the gate recorded the operator decision" true (outcome = expected)
     | Events.Closed | Events.Next _ -> fail "missing approval settlement");
    (match Events.subscribe events with
     | Events.Closed -> ()
     | Events.Next _ -> fail "a single transfer opened another approval event")
  | Events.Closed | Events.Next _ -> fail "the transfer did not ask for approval"
;;

let test_transfer scenario () =
  let uid = Keeper_id.Uid.generate () in
  with_exec_fixture ~keeper_id:uid ~process:true ~bind_eio_context:true "shared-approval"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let base_path = config.Workspace.base_path in
  let meta = { meta with sandbox_profile = Keeper_types_profile_sandbox.Docker } in
  let keeper_name = meta.name in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p root;
  Fs_compat.save_file (Filename.concat root source) bytes;
  let mounts = [ Masc.Keeper_sandbox.container_root keeper_name, Unix.realpath root ] in
  with_sandbox_file_reads ~base_path ~mounts @@ fun () ->
  let path = Filename.concat base_path "Shared" in
  Fs_compat.mkdir_p path;
  let files () = Array.to_list (Sys.readdir path) in
  let keeper =
    match Keeper_id.Keeper_name.of_string keeper_name with
    | Ok name -> name
    | Error _ -> failf "invalid fixture Keeper name %s" keeper_name
  in
  let grant access =
    let grants = [ Storage.{ keeper; uid; access } ] in
    match Storage.set ~base_path ~name:storage ~path ~grants with
    | Ok () -> ()
    | Error why -> fail (Storage.error_message why)
  in
  grant Storage.Read_write;
  let bundle =
    Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work ()
  in
  Fun.protect ~finally:bundle.cleanup @@ fun () ->
  let tool =
    match find_tool_by_name bundle.tools tool_name with
    | Some tool -> tool
    | None -> fail "Keeper lacks the transfer tool"
  in
  let clock =
    match Eio_context.get_clock_opt () with
    | Some clock -> clock
    | None -> fail "missing fixture clock"
  in
  check bool "this Keeper uses Auto" true (Mode.resolve (Mode.shared ()) ~keeper_name = Mode.Auto);
  let registry = Registry.create () and events = Events.create () in
  let gate =
    Gate.create ~origin:Gate.Non_slack ~registry ~occurrence_for:(Fun.const None)
      ~late_approvals:(Masc.Keeper_late_approval.create ()) ~publish:(Events.publish events)
      ~redact_text:Fun.id ~clock ~base_path ~keeper_name ~timeout_sec:(fun () -> None)
  in
  let starts = ref 0 in
  let result, () =
    Eio.Fiber.pair
      (fun () -> execute ~keeper_name ~tool ~gate ~events ~starts)
      (review ~scenario ~base_path ~keeper_name ~registry ~events ~starts ~files ~grant)
  in
  check int "no open questions" 0 (List.length (Registry.pending ~base_path registry));
  let transfers =
    Rows.read config
    |> List.filter_map (fun (row : Rows.row) ->
      if Rows.has_action Audit.(Shared_storage Transfer) row
         && String.equal row.agent_id keeper_name
      then Some row.outcome else None)
  in
  check bool "the model sees the transfer outcome" (scenario <> Approve)
    (Agent_core.Types.tool_result_outcome_is_error result.outcome);
  match scenario with
  | Deny ->
    check int "denial blocked dispatch" 0 !starts;
    check int "no transfer attempted" 0 (List.length transfers);
    check (list string) "nothing published after denial" [] (files ())
  | Revoke_write_then_approve ->
    check int "approval admitted the tool" 1 !starts;
    let denied = Masc.Keeper_host_exchange.(error_code (Storage_error Storage.Denied)) in
    check bool "the handler refused the write grant" true (transfers = [ Audit.Failure denied ]);
    check (list string) "approval could not restore write access" [] (files ())
  | Approve ->
    check int "the handler started once" 1 !starts;
    check bool "one shared transfer succeeded" true (transfers = [ Audit.Success ]);
    check (list string) "one destination" [ target ] (files ());
    check string "exact saved bytes" bytes (Fs_compat.load_file (Filename.concat path target));
    let receipt = structured_tool_output_exn ~base_path result.content in
    let open Yojson.Safe.Util in
    check string "receipt names the destination" target (receipt |> member "name" |> to_string);
    check int "receipt size" (String.length bytes) (receipt |> member "bytes" |> to_int);
    check string "receipt digest" (Agent_core_sha256.hex bytes)
      (receipt |> member "sha256" |> to_string)
;;

let suites =
  [ "shared_storage_approval",
    [ test_case "denial keeps the shared folder empty" `Quick (test_transfer Deny)
    ; test_case "approval publishes the exact file once" `Quick (test_transfer Approve)
    ; test_case "write access revoked during review stays revoked" `Quick
        (test_transfer Revoke_write_then_approve)
    ]
  ]
;;
