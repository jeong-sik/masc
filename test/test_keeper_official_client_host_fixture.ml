open Alcotest
open Masc

module Host = Keeper_official_client_host

(* A System with no amendments, as a turn without a basis issues it. *)
let system_of_text text =
  match
    Keeper_turn_system.issue ~held:None ~lane:Keeper_turn_system.Without_basis
      ~render:(fun (_ : World_constitution_types.t list) -> text) ~current:[]
      ~status:World_constitution_store.Resolved
      ~at:{ World_constitution_store.end_offset = 0; digest = "" }
      ~articles_at:(fun (_ : World_constitution_store.position) -> Ok None)
  with
  | Ok (system, (_ : Keeper_turn_system.held)) -> system
  | Error () -> Alcotest.fail "a turn without a basis reads no ledger"

let remove_trace_artifact path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } -> Unix.rmdir path
  | _ -> Sys.remove path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let with_active_raw_trace body =
  let path = Filename.temp_file "official-client-raw-authority-" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> remove_trace_artifact path)
    (fun () ->
       Eio_main.run (fun _env ->
         let sink =
           match Agent_core.Raw_trace.create ~path () with
           | Ok sink -> sink
           | Error error -> fail (Agent_core.Error.to_string error)
         in
         let active =
           match
             Agent_core.Raw_trace.start_run
               sink
               ~agent_name:"keeper-raw-authority"
               ~prompt:"test"
               ()
           with
           | Ok active -> active
           | Error error -> fail (Agent_core.Error.to_string error)
         in
         body ~path ~active))
;;

let one_dynamic_tool
      ?descriptor
      ?base_path
      ?(terminal_effect_state = fun () ->
        Masc.Keeper_tools_agent_core.Terminal_effect_open)
      ?(hooks = Agent_core.Hooks.empty)
      ?(pre_tool_rejects = ref [])
      ?tool_approval
      ?on_tool_boundary
      ?(runtime_label = "test")
      ?(name = "effect")
      (* Vision-capable unless a case says otherwise: these fixtures exercise
         delivery and settlement, and only the capability cases care. *)
      ?(accepts_image_input = true)
      ~active
      handler
  =
  let tool =
    Agent_core.Tool.create
      ?descriptor
      ~name
      ~description:"test effect"
      ~parameters:[]
      handler
  in
  let terminal_error = ref None in
  let projected =
    Host.dynamic_tools ~continuation_channel:None ~result_scope:None ?base_path
        ~arrived_stimuli:Host.Arrived_stimuli_from_workspace
        ~accepts_image_input
        ~content_transport:Runtime_official_client_tool.Codex
      ~tool_approval
      ~runtime_label
      ~keeper_name:"keeper-raw-authority"
      ~turn_count:1
      ~tools:[ tool ]
      ~loading_plan:Host.All_on_demand
      ~hooks
      ~event_bus:None
      ~context_injector:None
      ~context:(Some (Agent_core.Context.create_sync ()))
      ~terminal_effect_state
      ~terminal_error
      ~pre_tool_rejects
      ?on_tool_boundary
      ~raw_trace_run:(Some active)
      ()
  in
  match projected with
  | Ok ([ tool ], _) -> tool, terminal_error
  | Ok _ -> fail "expected one projected dynamic tool"
  | Error error -> fail (Agent_core.Error.to_string error)
;;

let scoped_observation : Masc.Keeper_agent_result.tool_call_detail =
  let hash text = Agent_core_sha256.digest_string text in
  { tool_name = "effect"; provider = "fixture"; execution_outcome = Tool_result.Ok
  ; command_result = None; typed_outcome = None; latency_ms = 1.; task_id = None; route_evidence = None
  ; input_fingerprint = Some (hash "same-input")
  ; output_fingerprint = Some (hash "same-output") }
;;

let prepare_direct_execution () =
  let module Scope = Masc.Keeper_repetition_scope in
  let operation =
    match Keeper_chat_operation.Operation_id.of_string "host-scope-operation" with
    | Ok operation -> operation
    | Error _ -> fail "fixture operation ID rejected"
  in
  let execution = Scope.Execution.direct_operation operation in
  let source = Agent_core.Context.create_sync () in
  let target = Agent_core.Context.create_sync () in
  (match Scope.Execution.prepare execution ~source ~target with
   | Ok _ -> () | Error _ -> fail "first attempt admission failed");
  execution, source, target
;;

let text value = Agent_core.Types.Text value

;;

let () = Random.self_init ()

(* {1 Where a start seed begins (창 RFC §7 (라), §10.4)} *)


let msg role text = Agent_core.Types.make_message ~role [ Agent_core.Types.Text text ]

let contains text fragment = String_util.contains_substring text fragment

let use_markdown_prompts () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts")
;;
