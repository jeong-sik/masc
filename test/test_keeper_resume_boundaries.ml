(* A restart can come at any instant of a resume, not only while a model
   answers (RFC restart-resumes-running-chat-operations 4.4). Each case runs one
   operation through several process images. Every image but the last is stopped
   or killed at a named moment of the turn; the last one answers. Whatever the
   moments were, the operation is answered, the tool that ran is not run again,
   and the model is asked with the one question and the one tool result. Each
   image also prepares a tool the others do not have, as a turn does whose
   conversation was compacted in between. *)
open Alcotest
open Masc
module Native = Keeper_direct_native_continuation
module Registry = Keeper_owner_registry
module Operation = Keeper_chat_operation
module Store = Keeper_chat_operation_store

type moment =
  | Tool_runs  (* only in the first image *)
  | Tools_prepared  (* a turn is open and nothing was sent for it *)
  | Request_sent
  | Goes_on_recorded  (* the store says so, the old call's journal is open *)
  | Old_call_closed  (* and no new call is bound *)
  | Candidate_failed  (* and no next candidate is bound *)
  | Next_candidate_sent

type ending = Server_stop | Process_death | Operator_interrupt
type image = Cut of (moment * ending) | Answers

let moments =
  [ "tool-runs", Tool_runs; "tools-prepared", Tools_prepared; "request-sent", Request_sent
  ; "goes-on-recorded", Goes_on_recorded; "old-call-closed", Old_call_closed
  ; "candidate-failed", Candidate_failed; "next-candidate-sent", Next_candidate_sent ]
let endings =
  [ "stop", Server_stop; "death", Process_death; "interrupt", Operator_interrupt ]
let images =
  ("answers", Answers)
  :: List.concat_map (fun (moment_name, moment) ->
       List.map (fun (ending_name, ending) ->
         moment_name ^ "/" ^ ending_name, Cut (moment, ending)) endings) moments
let image_name image = fst (List.find (fun (_, known) -> known = image) images)

let image_flag = "--image"
let keeper_name = "resume-boundary-proof"
let session_id = "resume-boundary-session"
(* The two candidates of the walk: a runtime and its model. *)
let first_candidate = "resume-boundary.first", "resume-boundary-first-model"
let next_candidate = "resume-boundary.next", "resume-boundary-next-model"
let tool_name = "record_effect"
let tool_call_id = "resume-boundary-effect"
let goal = "Do the work once."
let quick_stops = 5
let require label = function Ok value -> value | Error _ -> fail (label ^ " failed")
let operation_id =
  Operation.Operation_id.of_string "resume-boundary-operation" |> require "operation ID"

let reply ~model message finish_reason : string =
  Yojson.Safe.to_string (`Assoc
    [ "id", `String "resume-boundary-reply"; "model", `String model
    ; "choices", `List [`Assoc
        [ "index", `Int 0; "message", `Assoc (("role", `String "assistant") :: message)
        ; "finish_reason", `String finish_reason ]]
    ; "usage", `Assoc ["prompt_tokens", `Int 1; "completion_tokens", `Int 1; "total_tokens", `Int 2] ])
let tool_reply ~model =
  reply ~model
    [ "content", `Null
    ; "tool_calls", `List [`Assoc
        [ "id", `String tool_call_id; "type", `String "function"
        ; "function", `Assoc ["name", `String tool_name; "arguments", `String "{}"] ]] ]
    "tool_calls"
let final_reply ~model = reply ~model ["content", `String "finished after the restarts"] "stop"
let refusal = {|{"error":{"message":"this candidate refuses","type":"invalid_request_error"}}|}

let events root name = Filename.concat root (name ^ ".events")
let record root name line =
  Out_channel.with_open_gen [Open_wronly; Open_creat; Open_append; Open_binary] 0o600
    (events root name) (fun channel -> Out_channel.output_string channel (line ^ "\n"))
let recorded root name =
  let path = events root name in
  if Sys.file_exists path
  then In_channel.with_open_bin path In_channel.input_all
       |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
  else []

let submit root =
  let thread_id = "keeper:" ^ keeper_name in
  let source = Keeper_chat_operation_payload.source_to_json ~submitted_by:"operator" ~thread_id
      ~continuation_channel:(Keeper_continuation_channel.dashboard ~thread_id |> require "channel")
      ~surface:(Surface_ref.Dashboard {session_id=None}) ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None ~external_message_id:None
      ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append |> require "operation source" in
  let input = Keeper_chat_operation_payload.input_to_json ~message:goal ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
    |> Operation.canonical_json |> require "canonical input" in
  Registry.submit_operation ~base_path:root ~keeper_name ~operation_id ~source ~input
  |> require "submit operation" |> ignore

let install_catalog ~sw =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous);
  [first_candidate; next_candidate]
  |> List.map (fun (_, model_id) -> Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n"
    model_id)
  |> String.concat "\n"
  |> Llm_provider.Model_catalog.of_toml_string ~source:"resume-boundary-test"
  |> require "model catalog"
  |> fun models ->
  Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models))

let fresh_context () =
  let context = Agent_core.Context.create () in
  Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
    (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation operation_id))
  |> require "direct scope" |> Keeper_repetition_scope.save context;
  context

let model_of_request request =
  Yojson.Safe.(from_string request |> Util.member "model" |> Util.to_string)

type turn =
  { env : Eio_unix.Stdenv.base
  ; sw : Eio.Switch.t
  ; root : string
  ; image : image
  ; binding : Native.binding
  ; base_url : string
  ; context : Agent_core.Context.t
  ; cut_here : 'a. unit -> 'a
  }

(* One candidate of the walk, from its [Native.prepare] to its result. *)
let attempt turn (runtime_id, model_id) ~checkpoint ~input =
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:turn.base_url ~request_path:"/v1/chat/completions" () in
  let effect_tool = Agent_core.Tool.create ~name:tool_name ~description:"Record one fixture effect"
      ~parameters:[] (fun _ ->
        record turn.root "tool" tool_name;
        turn.cut_here ()) in
  let own_tool = Agent_core.Tool.create
      ~name:(Printf.sprintf "only_in_image_%d" (List.length (recorded turn.root "claims")))
      ~description:"Prepared by one process image" ~parameters:[]
      (fun _ -> fail "the model did not ask for this tool") in
  let config = Runtime_agent.default_config
      ~media_store:(Agent_core.History.Memory_store.create ()) ~name:keeper_name ~provider_cfg
      ~system_prompt:"Answer the operator." ~tools:[effect_tool; own_tool] in
  let model_input_projection = match turn.image with
    | Cut (Tools_prepared, _) -> Some (fun _ -> turn.cut_here ())
    | Cut ((Tool_runs | Request_sent | Goes_on_recorded | Old_call_closed | Candidate_failed
           | Next_candidate_sent), _)
    | Answers -> None in
  let agent_ref = ref None in
  let prepared = Native.prepare ~binding:turn.binding ~front:Keeper_turn_history.starts_whole
      ~runtime_id ~config:{config with context=Some turn.context; model_input_projection}
      ~agent_core_checkpoint:checkpoint ~input ~agent_ref () in
  let prepared = match prepared with Ok prepared -> prepared | Error detail -> fail detail in
  (match turn.image with
   | Cut (Old_call_closed, _) -> turn.cut_here ()
   | Cut ((Tool_runs | Tools_prepared | Request_sent | Goes_on_recorded | Candidate_failed
          | Next_candidate_sent), _)
   | Answers -> ());
  let config = Native.config prepared in
  let checkpoint = Native.prepared_checkpoint prepared in
  let execution_capture = Runtime_agent.execution_capture config in
  Native.reconcile_after_dispatch turn.binding (fun () ->
    match Native.prepared_input prepared with
    | Native.New_input {blocks; metadata} ->
      Runtime_agent.run_blocks ~sw:turn.sw ~net:turn.env#net ~config ~agent_ref
        ?agent_core_checkpoint:checkpoint ~input_metadata:metadata ~execution_capture blocks
    | Native.Continue_from_checkpoint ->
      Runtime_agent.continue_from_checkpoint ~sw:turn.sw ~net:turn.env#net ~config ~agent_ref
        ~checkpoint:(Option.get checkpoint) ~execution_capture ())

let read_call root =
  Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
  |> require "read the native call"

let run_turn turn_of ~root ~session_dir ~image ~claim =
  let operation : Operation.t = claim () |> require "claim operation" |> Option.get in
  record root "claims" (image_name image);
  let binding : Native.binding =
    {base_path=root; keeper_name; operation_id; execution_digest=operation.execution_digest;
     session_dir; session_id} in
  let context, checkpoint, input, candidate =
    match Native.load ~binding |> require "load native admission" with
    | Native.No_pending ->
      ( fresh_context (), None
      , Native.New_input {blocks=[Agent_core.Types.Text goal]; metadata=[]}, first_candidate )
    | Native.Resume resumed ->
      (* As the walk does: the question is in the checkpoint already. *)
      ( Native.restored_context resumed, Some (Native.checkpoint resumed)
      , Native.Continue_from_checkpoint
      , List.find (fun (runtime_id, _) -> runtime_id = Native.runtime_id resumed)
          [first_candidate; next_candidate] )
    | Native.Terminal_pending _ -> fail "the claimed operation holds a finished native call" in
  let turn = turn_of ~binding ~context in
  (match image, read_call root with
   | Cut (Goes_on_recorded, _), Keeper_native_call.Active call ->
     (* What a process leaves that ends between the record and the close. *)
     Registry.go_on_from_direct_native_call ~base_path:root ~keeper_name ~operation_id
       ~execution_digest:operation.execution_digest ~call_id:call.call_id
     |> require "record what the operation goes on from";
     turn.cut_here ()
   | Cut (Goes_on_recorded, _), Keeper_native_call.Goes_on _ -> turn.cut_here ()
   | Cut (Goes_on_recorded, _),
     (Keeper_native_call.No_native_call | Keeper_native_call.Goes_on _ | Keeper_native_call.Terminal_unacknowledged _) ->
     fail "there is no call to go on from"
   | Cut ((Tool_runs | Tools_prepared | Request_sent | Old_call_closed | Candidate_failed
          | Next_candidate_sent), _), _
   | Answers, _ -> ());
  let ran = attempt turn candidate ~checkpoint ~input in
  let ran = match image, ran with
    | Cut (Candidate_failed, _), Error _ -> turn.cut_here ()
    | Cut (Next_candidate_sent, _), Error _ ->
      let next = if candidate = first_candidate then next_candidate else first_candidate in
      attempt turn next ~checkpoint ~input
    | ( Cut ((Tool_runs | Tools_prepared | Request_sent | Goes_on_recorded | Old_call_closed
             | Candidate_failed | Next_candidate_sent), _)
      | Answers ), (Ok _ | Error _) -> ran in
  match ran with
  | Ok _ -> Keeper_operation_runner.Operation_succeeded {outcome_ref="answered"}
  | Error failure ->
    Keeper_operation_runner.Operation_failed
      { kind=Operation.Turn_exception
      ; detail=Agent_core.Error.to_string (Runtime_agent.run_failure_error failure)
      ; issue=None; outcome_ref=None }

let provider_answer ~root ~image ~cut_here =
  let refused = Atomic.make None in
  Exact_output_fixture.Reply_with (fun _ request ->
    record root "requests" request;
    let model = model_of_request request in
    match image with
    | Cut (Tool_runs, _) -> `OK, tool_reply ~model
    | Cut (Request_sent, _) -> cut_here ()
    | Cut (Candidate_failed, _) -> `Bad_request, refusal
    | Cut (Next_candidate_sent, _) ->
      (match Atomic.get refused with
       | Some first when first <> model -> cut_here ()
       | Some _ | None -> Atomic.set refused (Some model); `Bad_request, refusal)
    | Cut ((Tools_prepared | Goes_on_recorded | Old_call_closed), _) ->
      record root "unexpected-requests" (image_name image); `Bad_request, refusal
    | Answers -> `OK, final_reply ~model)

let run_image image root =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  ignore (Server_startup_state.mark_state_ready ());
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
  |> require "native execution runtime";
  let runtime = Runtime_agent_execution_runtime.get () |> Option.get in
  let within f = Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds f in
  let at_moment, resolve_at_moment = Eio.Promise.create () in
  let cut_here () =
    ignore (Eio.Promise.try_resolve resolve_at_moment () : bool);
    Eio.Fiber.await_cancel () in
  install_catalog ~sw;
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (provider_answer ~root ~image ~cut_here) in
  let workspace = Workspace.default_config root in
  let session_dir = Filename.concat (Keeper_fs.session_store_path workspace) session_id in
  let first_image = not (Sys.file_exists session_dir) in
  if first_image then (
    ignore (Workspace.init workspace ~agent_name:(Some "resume-boundary-test"));
    Masc_test_deps.meta_of_json_fixture (`Assoc
      [ "name", `String keeper_name; "trace_id", `String session_id
      ; "activation_mode", `String "manual" ]) |> require "meta"
    |> Keeper_meta_store.replace_snapshot workspace |> require "persist meta";
    Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 Eio.Path.(env#fs / session_dir));
  let settled, resolve_settled = Eio.Promise.create () in
  let runner : Keeper_operation_runner.operation_runner =
    { ready=(fun ~keeper_name:_ -> true)
    ; execute=(fun ~sw ~keeper_name:_ ~claim ->
        let turn_of ~binding ~context =
          { env; sw; root; image; binding; base_url=server.base_url; context; cut_here } in
        run_turn turn_of ~root ~session_dir ~image ~claim)
    ; on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
        Eio.Promise.resolve resolve_settled execution)
    ; on_interrupted_by_restart=(fun ~keeper_name:_ ~operations:_ -> ())
    ; on_queued_operation_cancelled=(fun ~keeper_name:_ ~operations:_ -> ()) } in
  Registry.install_from_store ~sw ~operation_runner:(Some runner) workspace
  |> require "install Owner" |> ignore;
  Native.complete_restart_settlements ~runtime ~base_path:root
  |> require "complete startup native journal settlement" |> ignore;
  if first_image then submit root;
  match image with
  | Cut (_, ending) ->
    within (fun () ->
      Eio.Fiber.first (fun () -> Eio.Promise.await at_moment) (fun () ->
        match Eio.Promise.await settled with
        | Keeper_operation_runner.Operation_failed {detail; _} -> fail detail
        | Operation_succeeded _ | Operation_handed_over _ | Operation_deferred ->
          fail "the turn ended before the moment of its cut"));
    (match ending with
     | Server_stop ->
       within (fun () -> Registry.begin_stopping_all ~base_path:root)
       |> require "stop the inventory" |> List.iter (require "stop the Owner")
     | Process_death -> Unix.kill (Unix.getpid ()) Sys.sigkill
     | Operator_interrupt ->
       Keeper_owner.interrupt_turn (Registry.get ~base_path:root ~keeper_name |> require "Owner")
         (Keeper_turn_slot.Direct_operation operation_id) |> require "interrupt the turn" |> ignore;
       within (fun () -> Eio.Promise.await settled) |> ignore)
  | Answers ->
    (match within (fun () -> Eio.Promise.await settled) with
     | Keeper_operation_runner.Operation_succeeded _ -> ()
     | Operation_failed {detail; _} -> fail detail
     | Operation_handed_over _ | Operation_deferred -> fail "the last image did not answer")

let stored_state root =
  let store = Store.open_existing
      ~path:(Store.path_for_keeper
               ~keepers_runtime_dir:(Workspace.keepers_runtime_dir (Workspace.default_config root))
               ~keeper_name)
    |> require "open the operation store" in
  Fun.protect ~finally:(fun () -> Store.close store |> require "close the operation store")
    (fun () -> (Store.get store operation_id |> require "read operation" |> Option.get).state)

let state_name = function
  | Operation.Queued -> "queued"
  | Operation.Running _ -> "running"
  | Operation.Succeeded _ -> "succeeded"
  | Operation.Failed {failure; _} ->
    Printf.sprintf "failed: %s: %s" (Operation.failure_kind_to_string failure.kind) failure.detail
  | Operation.Cancelled _ -> "cancelled"

(* Runs one image in a process of its own and says how the operation stands. *)
let run_process root image =
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let process = Eio.Process.spawn ~sw env#process_mgr
        [Sys.executable_name; image_flag; image_name image; root] in
    let ended = Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
        (fun () -> Eio.Process.await process) in
    let killed = match image with
      | Cut (_, Process_death) -> true
      | Cut (_, (Server_stop | Operator_interrupt)) | Answers -> false in
    match ended with
    | `Exited code -> check bool (image_name image ^ " ended") true (code = 0 && not killed)
    | `Signaled signal ->
      check bool (image_name image ^ " was killed") true (signal = Sys.sigkill && killed)));
  stored_state root

let with_root f =
  let root = Filename.temp_dir "keeper-resume-boundary-" "" in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root)))
    (fun () -> f root)

let messages_of request =
  Yojson.Safe.Util.(Yojson.Safe.from_string request |> member "messages" |> to_list)
let count_messages request is = List.length (List.filter is (messages_of request))
let is_tool_result message =
  Yojson.Safe.Util.member "tool_call_id" message = `String tool_call_id
let is_question message = Yojson.Safe.Util.member "role" message = `String "user"

let answered_once cuts =
  with_root (fun root ->
    let label = String.concat " > " (List.map (fun cut -> image_name (Cut cut)) cuts) in
    List.iter (fun cut ->
      check string (label ^ ": still running after " ^ image_name (Cut cut)) "running"
        (state_name (run_process root (Cut cut)))) cuts;
    let sent_before = List.length (recorded root "requests") in
    check string (label ^ ": answered") "succeeded" (state_name (run_process root Answers));
    let requests = recorded root "requests" in
    let ran = List.mem_assoc Tool_runs cuts in
    check int (label ^ ": the tool ran") (Bool.to_int ran) (List.length (recorded root "tool"));
    check int (label ^ ": the last image asks once") 1 (List.length requests - sent_before);
    check int (label ^ ": nothing is sent while calls change") 0
      (List.length (recorded root "unexpected-requests"));
    let last = List.nth requests (List.length requests - 1) in
    check int (label ^ ": the question is asked once") 1 (count_messages last is_question);
    check int (label ^ ": the model gets the result once") (Bool.to_int ran)
      (count_messages last is_tool_result))

(* The moments of a resume, after a call was cut with a request of it out. *)
let resume_moments =
  [Tools_prepared; Request_sent; Goes_on_recorded; Old_call_closed; Candidate_failed; Next_candidate_sent]

let test_each_moment ending () =
  List.iter (fun before ->
    List.iter (fun moment -> answered_once (before @ [moment, ending])) resume_moments)
    [ [Request_sent, ending]; [Tool_runs, Server_stop; Request_sent, ending] ]

(* A stop that comes again at the same moment of every resume. *)
let test_quick_restarts ending () =
  List.iter (fun moment ->
    answered_once
      ((Tool_runs, Server_stop) :: (Request_sent, ending)
       :: List.init quick_stops (fun _ -> moment, ending)))
    resume_moments

let test_restarts_along_the_resume () =
  answered_once
    ((Tool_runs, Server_stop) :: (Request_sent, Server_stop)
     :: List.concat_map (fun moment -> [moment, Server_stop; moment, Process_death]) resume_moments)

(* The operation goes on for a restart, not for an operator who called it off. *)
let test_operator_interrupt () =
  List.iter (fun moment -> with_root (fun root ->
      ignore (run_process root (Cut (Request_sent, Server_stop)));
      let cancelled = function
        | Operation.Failed {failure={kind=Operation.Turn_cancelled; _}; _} -> true
        | Operation.Queued | Operation.Running _ | Operation.Succeeded _ | Operation.Cancelled _
        | Operation.Failed _ -> false in
      let image = Cut (moment, Operator_interrupt) in
      let state = run_process root image in
      check bool (image_name image ^ ": " ^ state_name state) true (cancelled state)))
    resume_moments

let () = match Array.to_list Sys.argv with
  | [_; flag; name; root] when String.equal flag image_flag ->
    (match List.assoc_opt name images with
     | Some image -> run_image image root
     | None -> invalid_arg name)
  | _ -> run "a restart at any moment of a resume"
      [ "one more restart",
        [ test_case "server stop" `Quick (test_each_moment Server_stop)
        ; test_case "process death" `Quick (test_each_moment Process_death) ]
      ; "five more restarts",
        [ test_case "server stop" `Quick (test_quick_restarts Server_stop)
        ; test_case "process death" `Quick (test_quick_restarts Process_death)
        ; test_case "at every moment in turn" `Quick test_restarts_along_the_resume ]
      ; "operator interrupt", [test_case "ends the operation" `Quick test_operator_interrupt] ]
