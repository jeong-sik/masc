open Alcotest
open Masc
module Owner = Keeper_owner
module Registry = Keeper_owner_registry
module Continuation = Keeper_direct_runtime_continuation
module Checkpoint = Keeper_checkpoint_store
module Store = Keeper_chat_operation_store

(* What the operator's window currently says. The store takes the window as an
   argument -- it is reachable from a raw Domain, where reading a setting
   raises -- so every caller names it. These cases are not about the window and
   pass what production passes. *)
let history_retained () =
  Runtime_params.get Runtime_settings.keeper_checkpoint_history_retained

let require label = function Ok value -> value | Error _ -> fail (label ^ " failed")
let write path value =
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel value)
let rec remove path =
  match Unix.lstat path with
  | {Unix.st_kind=Unix.S_DIR; _} ->
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path
  | _ -> Unix.unlink path

(* This capability is owned by the fixture's application switch, just as
   bootstrap owns it in production. Ordinary unit helpers remain pool-free. *)
let initialize_native_execution ~sw env =
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
  |> Result.map_error Runtime_agent_execution_runtime.initialization_error_to_string
  |> require "native execution runtime"

let native_state (binding : Keeper_direct_native_continuation.binding) =
  Registry.direct_native_call ~base_path:binding.base_path
    ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
  |> require "read native Owner authority"

let check_native_retired binding outcome =
  match native_state binding with
  | Keeper_native_call.Terminal_unacknowledged (_, disposition) ->
    check bool "Core terminal disposition is durable before host acknowledgement" true
      (disposition = {Agent_core.Agent.outcome; recovery=Agent_core.Agent.Retire})
  | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
    fail "Core returned without retaining its terminal disposition"

let check_native_acknowledged binding =
  check bool "Owner checkpoint/outcome acceptance atomically acknowledges the native call" true
    (Keeper_native_call.equal_state Keeper_native_call.No_native_call (native_state binding))

let observe_native_provider_request binding calls_seen () =
  let call = match native_state binding with
    | Keeper_native_call.Active call -> call
    | Keeper_native_call.No_native_call | Keeper_native_call.Terminal_unacknowledged _ ->
      fail "provider effect preceded active native receipt publication" in
  check string "receipt belongs to the admitted operation input"
    binding.Keeper_direct_native_continuation.execution_digest call.operation_digest;
  List.iter (fun reference ->
    let exact = Checkpoint.load_retained_exact_snapshot
        ~session_dir:binding.session_dir ~reference |> require "retained native checkpoint" in
    check bool "retained checkpoint matches its exact Owner reference" true
      (Keeper_checkpoint_ref.equal reference (Checkpoint.exact_snapshot_reference exact)))
    [call.seed_checkpoint; call.checkpoint];
  calls_seen := call.call_id :: !calls_seen

let check_no_stale_request_after_prepare_failure env binding =
  let module Native = Keeper_direct_native_continuation in
  let call = match native_state binding with
    | Keeper_native_call.Terminal_unacknowledged (call, _) -> call
    | Keeper_native_call.No_native_call | Keeper_native_call.Active _ -> fail "expected retired call" in
  let runtime = match Runtime_agent_execution_runtime.get () with
    | Some runtime -> runtime | None -> fail "fixture has no native runtime" in
  let dir = Eio.Path.(env#fs / binding.Native.session_dir / "native-executions" / call.call_id) in
  let projection = Agent_core.Agent.open_execution_projection ~runtime ~dir call.locator
    |> require "read retired projection" in
  let old = Agent_core.Agent.Execution_projection.provider_requests projection ()
    |> require "read old request evidence" in
  check bool "old call contains serialized receipt evidence" true
    (List.exists (fun (request:Agent_core.Agent.Execution_projection.provider_request) ->
      match request.provenance with
      | Some (Llm_provider.Completion_outcome.Serialized _) -> true
      | None | Some (Llm_provider.Completion_outcome.Not_serialized
        | Llm_provider.Completion_outcome.Cache_reused _
        | Llm_provider.Completion_outcome.External_unobserved
        | Llm_provider.Completion_outcome.Interrupted_unobserved) -> false) old);
  let boundary = Native.capture_request_boundary binding |> require "capture exact request boundary" in
  let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"blocked-before-publication"
    ~provider_cfg:(Llm_provider.Provider_config.make ~kind:Anthropic ~model_id:"fixture"
      ~base_url:"http://not-used.invalid" ()) ~system_prompt:"fixture" ~tools:[] in
  let config = {config with Runtime_agent.execution_store=Some (Agent_core.Agent.execution_store ~runtime ~dir ())} in
  (match Native.prepare ~binding ~runtime_id:call.runtime_id ~config
    ~agent_core_checkpoint:None ~input:(Native.New_input {blocks=[Agent_core.Types.Text "fixture"];metadata=[]})
    ~agent_ref:(ref None) () with
   | Error _ -> () | Ok _ -> fail "pre-publication store conflict unexpectedly prepared");
  check bool "failed prepare did not replace the previous call" true
    (match native_state binding with
     | Keeper_native_call.Terminal_unacknowledged (after,_) -> String.equal call.call_id after.call_id
     | Keeper_native_call.No_native_call | Keeper_native_call.Active _ -> false);
  match Native.request_evidence binding ~boundary ~runtime_id:call.runtime_id with
  | Request_observation.No_matching_call -> ()
  | Request_observation.Not_dispatched | Request_observation.No_durable_scope
  | Request_observation.Read_failed _ | Request_observation.Recorded _ ->
    fail "failed prepare reattributed a previous same-runtime request"
;;

let check_unbound_request_journals ~base_path ~keeper_name ~bodies observations =
  let call_ids, digests = List.fold_left
    (fun (call_ids, digests) (observation : Request_observation.t) ->
      match observation.evidence with
      | Request_observation.Recorded {call_id; requests} ->
        let reopened = Keeper_request_execution.reopen ~base_path ~keeper_name ~call_id
          |> require "reopen unbound request journal" in
        check bool "request evidence survives loss of the original observation handle" true
          (Request_observation.to_json observation =
           Request_observation.to_json
             {observation with evidence=Keeper_request_execution.request_evidence reopened});
        let digests = List.fold_left
          (fun digests (request : Request_observation.provider_request) ->
            match request.provenance with
            | Some (Llm_provider.Completion_outcome.Serialized body) ->
              body.body_sha256 :: digests
            | None | Some (Llm_provider.Completion_outcome.Not_serialized
                | Cache_reused _ | External_unobserved | Interrupted_unobserved) ->
              fail "actual native HTTP request lost its serialized artifact") digests requests in
        call_id :: call_ids, digests
      | Request_observation.Not_dispatched -> call_ids, digests
      | Request_observation.No_durable_scope | No_matching_call | Read_failed _ ->
        fail "unbound native invocation has no readable durable request evidence")
    ([], []) observations in
  check int "each actual Agent API invocation owns one request journal" 2
    (List.length (List.sort_uniq String.compare call_ids));
  let expected = List.map (fun body -> Agent_core_sha256.(digest_string body |> to_hex)) bodies in
  check (list string) "success and HTTP failure facts match exact received wire bodies"
    (List.sort String.compare expected) (List.sort String.compare digests)
;;

let test_unbound_journal_unavailable_evidence () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_file "keeper-request-journal-" "" in
  Unix.unlink base_path; Unix.mkdir base_path 0o700;
  Eio.Switch.on_release sw (fun () -> remove base_path);
  let keeper_name = "request-journal-fixture" in
  let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:keeper_name
    ~provider_cfg:(Llm_provider.Provider_config.make ~kind:Anthropic ~model_id:"fixture"
      ~base_url:"http://not-used.invalid" ()) ~system_prompt:"fixture" ~tools:[] in
  check bool "fixture starts without an application execution runtime" true
    (Option.is_none (Runtime_agent_execution_runtime.get ()));
  (match Keeper_request_execution.prepare ~base_path ~keeper_name ~config () with
   | Error _ -> () | Ok _ -> fail "unavailable runtime silently created a request scope");
  check bool "failed preparation creates no storage" false
    (Sys.file_exists (Common.masc_dir_from_base_path ~base_path));
  initialize_native_execution ~sw env;
  let journal, bound = Keeper_request_execution.prepare ~base_path ~keeper_name ~config ()
    |> require "prepare unbound journal" in
  (match Keeper_request_execution.prepare ~base_path ~keeper_name ~config:bound () with
   | Error _ -> () | Ok _ -> fail "existing execution store was replaced");
  let check_unavailable () = match Keeper_request_execution.request_evidence journal with
    | Request_observation.Read_failed _ -> ()
    | Not_dispatched | No_durable_scope | No_matching_call | Recorded _ ->
      fail "unreadable locator was converted into request facts" in
  check_unavailable ();
  let directory = Filename.concat
    (Filename.concat (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
      keeper_name) "request-executions") (Keeper_request_execution.call_id journal) in
  write (Filename.concat directory "locator.json") "{malformed";
  check_unavailable ()
;;

(* The classification reads no storage: nothing exists under the binding's
   paths, and every row still has its answer. *)
let test_unreported_attempt_evidence () =
  let operation_id = Keeper_chat_operation.Operation_id.of_string "kmsg-unreported-attempt"
    |> require "operation ID" in
  let binding =
    { Keeper_direct_native_continuation.base_path="/unreported-attempt-fixture"
    ; keeper_name="unreported-attempt-fixture"; operation_id; execution_digest="fixture"
    ; session_dir="/unreported-attempt-fixture/session"; session_id="fixture" } in
  let evidence ?binding dispatch checkpoint_owner =
    Keeper_direct_native_continuation.unreported_request_evidence
      ~binding ~dispatch ~checkpoint_owner in
  let official = Some Runtime_execution.Official_client
  and agent_core = Some Runtime_execution.Masc_agent_core in
  let no_durable_scope = function
    | Request_observation.No_durable_scope -> true
    | Not_dispatched | No_matching_call | Read_failed _ | Recorded _ -> false in
  let read_failed = function
    | Request_observation.Read_failed _ -> true
    | Not_dispatched | No_durable_scope | No_matching_call | Recorded _ -> false in
  let not_dispatched = function
    | Request_observation.Not_dispatched -> true
    | No_durable_scope | No_matching_call | Read_failed _ | Recorded _ -> false in
  check bool "an official client under a direct-native binding has no journal to read" true
    (no_durable_scope (evidence ~binding Keeper_attempt_dispatch.Dispatched official));
  check bool "an official client without a binding reads the same" true
    (no_durable_scope (evidence Keeper_attempt_dispatch.Dispatched official));
  check bool "an Agent Core attempt that skipped its binding's journal is a failed read" true
    (read_failed (evidence ~binding Keeper_attempt_dispatch.Dispatched agent_core));
  check bool "an Agent Core attempt without a binding has no durable scope" true
    (no_durable_scope (evidence Keeper_attempt_dispatch.Dispatched agent_core));
  check bool "an unresolved candidate under a binding claims no known absence" true
    (read_failed (evidence ~binding Keeper_attempt_dispatch.Dispatched None));
  List.iter (fun checkpoint_owner ->
    check bool "a refused attempt is not dispatched, whoever would have run it" true
      (not_dispatched (evidence ~binding Keeper_attempt_dispatch.Rejected_before_dispatch checkpoint_owner)
       && not_dispatched (evidence Keeper_attempt_dispatch.Rejected_before_dispatch checkpoint_owner)))
    [official; agent_core; None]
;;

let test_http_effect_checkpoint_owner_restart_alternate ?(durable_native = false) ?(interleave = false) ?(lose_retained = false) ?(projection_failure = false) () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  initialize_native_execution ~sw env;
  Fs_compat.set_fs env#fs;
  ignore (Server_startup_state.mark_state_ready ());
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  let base_path = Filename.temp_file "direct-runtime-resume-" "" in
  Unix.unlink base_path; Unix.mkdir base_path 0o700;
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore runtime_snapshot;
    (Llm_provider.Catalog_snapshot.publish catalog_snapshot);
    remove base_path);
  let primary_requests = ref 0 and alternate_bodies = ref [] and effects = ref 0 in
  let request_observations = ref [] in
  let reply_requests = ref [] in
  let reply_completion = ref None in
  let observe_native_request = ref (fun () -> ()) and native_calls_seen = ref [] in
  let callback _connection request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    !observe_native_request ();
    if String.starts_with ~prefix:"/primary" (Cohttp.Request.resource request) then (
      incr primary_requests;
      if !primary_requests = 1 then
        Cohttp_eio.Server.respond_string ~status:`OK
          ~body:{|{"id":"tool-once","model":"resume-fixture","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"effect-once","type":"function","function":{"name":"record_effect","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}|} ()
      else Cohttp_eio.Server.respond_string ~status:`Too_many_requests
        (* The 429 carries a Retry-After hint, so the primary path rests for
           1s. The deferred suffix goes to paths that are not resting, so the
           retry is claimable at once (RFC-provider-path-rest §3.4) and phase
           2's owner restart resumes it on the alternate. *)
        ~headers:(Cohttp.Header.init_with "Retry-After" "1")
        ~body:{|{"error":{"message":"fixture provider rate limited","type":"rate_limit_error"}}|} ())
    else (
      alternate_bodies := body :: !alternate_bodies;
      Cohttp_eio.Server.respond_string ~status:`OK
        ~body:{|{"id":"completed","model":"resume-fixture","choices":[{"index":0,"message":{"role":"assistant","content":"Original task completed from the saved effect."},"finish_reason":"stop"}],"usage":{"prompt_tokens":7,"completion_tokens":3,"total_tokens":10}}|} ())
  in
  let socket = Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
    (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port | `Unix _ -> fail "expected TCP socket" in
  let server = Cohttp_eio.Server.make ~callback () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:raise);
  let catalog_path = Filename.concat base_path "models.toml" in
  write catalog_path (String.concat "\n" (List.map (fun provider -> Printf.sprintf
    "[[models]]\nmodel_id = \"resume-fixture\"\nprovider_name = %S\nbase = \"openai_chat\"\nmax_context_tokens = 200000\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n" provider)
    ["primary"; "removed"; "alternate"]));
  Llm_provider.Model_catalog.load_file catalog_path |> require "catalog" |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:(None)));
  let runtime_path = Filename.concat base_path "runtime.toml" in
  let runtime_config ~with_removed = Printf.sprintf {|[runtime]
default = "primary.sample"
[runtime.assignments]
direct-resume-proof = "direct"
[runtime.lanes.direct]
candidates = %s
[providers.primary]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d/primary"
[providers.alternate]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d/alternate"
%s
[models.sample]
api-name = "resume-fixture"
max-context = 200000
tools-support = true
streaming = false
[primary.sample]
is-default = true
[alternate.sample]
%s
|} (if with_removed then "[\"primary.sample\", \"removed.sample\", \"alternate.sample\"]"
    else "[\"primary.sample\", \"alternate.sample\"]") port port
    (if with_removed then "[providers.removed]\nprotocol = \"openai-compatible-http\"\nendpoint = \"http://127.0.0.1:1\"" else "")
    (if with_removed then "[removed.sample]" else "") in
  write runtime_path (runtime_config ~with_removed:true);
  Runtime.init_default ~config_path:runtime_path |> require "runtime";
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "continuation-test"));
  let keeper_name = "direct-resume-proof" and session_id = "direct-resume-session" in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
    "name", `String keeper_name; "trace_id", `String session_id;
    "activation_mode", `String "manual"]) |> require "meta" in
  Keeper_meta_store.replace_snapshot config meta |> require "persist meta";
  let session_dir = Filename.concat base_path session_id in
  Unix.mkdir session_dir 0o700;
  let operation_id = Keeper_chat_operation.Operation_id.of_string "kmsg-http-resume"
    |> require "operation ID" in
  let source = `Assoc ["kind", `String "keeper"; "asked_by", `String "original-asker"] in
  let input = Keeper_chat_operation_payload.input_to_json ~message:"Finish original task"
    ~user_blocks:[] ~turn_instructions:(Some "Preserve the original task criteria and evidence")
    ~surface_context:(Some (`Assoc ["task_id", `String "original-task"])) ~attachments:[] in
  let input = Keeper_chat_operation.canonical_json input |> require "canonical input" in
  let source = Keeper_chat_operation.canonical_json source |> require "canonical source" in
  let tool = Agent_core.Tool.create ~name:"record_effect" ~description:"Record one effect"
      ~parameters:[] (fun _ -> incr effects; Ok {content="effect receipt: already completed"; content_blocks = None; _meta = None}) in
  let seen_operations = ref [] in
  let peer_id = Keeper_chat_operation.Operation_id.of_string "kmsg-peer-after-retry" |> require "peer ID" in
  let terminal_failure = ref None in
  let expected_terminal_failure = ref None in
  let run_phase ~resume =
    Eio.Switch.run @@ fun owner_sw ->
    let settled, resolve_settled = Eio.Promise.create () in
    let ready = ref true in
    let execute ~sw:turn_sw ~keeper_name:_ ~claim =
      let operation : Keeper_chat_operation.t = match claim () |> require "claim" with
        | Some operation -> operation | None -> fail "operation lost at restart" in
      seen_operations := operation.operation_id :: !seen_operations;
      if Keeper_chat_operation.Operation_id.equal peer_id operation.operation_id then (
        ready := false;
        Owner.Operation_succeeded {outcome_ref="peer-work-after-terminal-failure"})
      else (
      check bool "same original operation" true
        (Keeper_chat_operation.Operation_id.equal operation_id operation.operation_id);
      check bool "original task/channel/instructions retained" true (operation.input = Some input && operation.source = source);
      let operation_state () = Registry.exact_operation ~base_path ~keeper_name operation_id
        |> Result.map_error Registry.command_error_to_string
        |> fun result -> Result.bind result (function Some operation -> Ok operation.Keeper_chat_operation.state
          | None -> Error "fixture operation disappeared") in
      let admission = Continuation.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id in
      match admission with
      | Error detail when resume && lose_retained ->
        terminal_failure := Some detail;
        Registry.submit_operation ~base_path ~keeper_name ~operation_id:peer_id ~source ~input
          |> require "peer admission while original is claimed" |> ignore;
        let execution = Server_routes_http_keeper_stream.For_testing.operation_execution_of_outcome
          ~operation_state ~pending_continuation:(fun () -> Keeper_direct_gate_continuation.pending
            ~base_path ~keeper_name ~operation_id)
          ~outcome:(Some (Server_routes_http_keeper_stream.Failed {kind=Turn_failed; detail}))
          ~delivery:(Error detail) in
        (match execution with
         | Owner.Operation_failed _ -> ()
         | Owner.Operation_deferred | Owner.Operation_succeeded _ ->
           fail "missing retained authority did not become a terminal failure");
        expected_terminal_failure := Some execution;
        execution
      | Error detail -> fail detail
      | Ok admission ->
      check bool "restart restores typed pending continuation" resume (Option.is_some admission);
      Option.iter (fun admission ->
        check string "restart resumes the surviving suffix, not the failed primary"
          "alternate.sample" (Continuation.lane admission).next_runtime_id) admission;
      if resume && interleave then (
        let again = Continuation.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
          |> require "re-read admitted current-history continuation" |> Option.get in
        check bool "reloading before consume does not duplicate continuation input" true
          ((Continuation.checkpoint again).messages =
           (Continuation.checkpoint (Option.get admission)).messages));
      let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let context = Agent_core.Context.create_sync () in
      let scope = Keeper_execution_scope_id.direct_operation operation_id in
      let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
          (Keeper_repetition_snapshot.Fresh scope) |> require "scope" in
      Keeper_repetition_scope.save context frame;
      let checkpoint_sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
        let checkpoint = {snapshot.checkpoint with session_id} in
        Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
          ~history_retained:(history_retained ()) ~session_dir checkpoint |> Result.map (fun _ -> ()) in
      let deferred = ref None in
      Option.iter (fun admission -> Continuation.consume ~base_path ~keeper_name ~operation_id admission
        |> require "consume same checkpoint") admission;
      let native_binding =
        if not durable_native then None else
          Some { Keeper_direct_native_continuation.base_path; keeper_name; operation_id;
                 execution_digest=operation.execution_digest; session_dir; session_id } in
      Option.iter (fun binding ->
        check_native_acknowledged binding;
        observe_native_request := observe_native_provider_request binding native_calls_seen)
        native_binding;
      let result = Keeper_turn_driver.run_named
        ~on_request_observation:(fun observation -> request_observations := observation :: !request_observations)
        ~on_reply_request:(fun ~runtime_id ~attempt ~node_id ~provider_turn ~wire ->
          reply_requests := (runtime_id, attempt, node_id, provider_turn, wire) :: !reply_requests)
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id }) ?native_binding ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
        ~runtime_id:(match admission with None -> "direct" | Some value -> (Continuation.lane value).next_runtime_id)
        ~keeper_name ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)  ~goal:"Finish original task"
        ~system_prompt:"Use the effect receipt to finish the original task."
        ~agent_core_tools:[tool] ~context ~checkpoint_sink ~sw:turn_sw ~net:env#net
        ?agent_core_checkpoint:(Option.map Continuation.checkpoint admission)
        ~continue_from_checkpoint:(Option.is_some admission)
        ?deferred_runtime_lane:(Option.map Continuation.lane admission)
        ~runtime_retry_deferral:
          { Keeper_turn_driver.continuation =
              Keeper_turn_driver.Resume_operation_checkpoint { operation_id; on_input_restart = (fun () -> false) }
          ; on_deferred = (fun value -> deferred := Some value) } () in
      match result, !deferred with
      | Error _, Some lane ->
        check bool "only the original attempt may defer" false resume;
        Option.iter (fun binding ->
          check_native_retired binding Agent_core.Agent.Terminal_failed;
          check_no_stale_request_after_prepare_failure env binding) native_binding;
        Continuation.defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~dispatch_snapshot lane
          |> require "durable direct deferral";
        Option.iter check_native_acknowledged native_binding;
        ready := false;
        Server_routes_http_keeper_stream.For_testing.operation_execution_of_outcome
          ~operation_state ~pending_continuation:(fun () -> Keeper_direct_gate_continuation.pending
            ~base_path ~keeper_name ~operation_id)
          ~outcome:(Some (if projection_failure then
            Server_routes_http_keeper_stream.Failed {kind=Stream_projection_failed; detail="fixture display failure after durable deferral"}
            else Server_routes_http_keeper_stream.Delivered {outcome_ref="checkpointed-retry"}))
          ~delivery:(Ok ())
      | Ok named, None ->
        Option.iter (fun binding -> check_native_retired binding Agent_core.Agent.Terminal_succeeded) native_binding;
        check bool "alternate resumes after owner restart" true resume;
        (match named.run_result.stop_reason with
         | Runtime_agent.Completed { provider_turn_ordinal } ->
           reply_completion := Some (named.selected_runtime_id, named.lane_attempt_index, provider_turn_ordinal)
         | Runtime_agent.Yielded_to_durable_stimulus _ | Runtime_agent.Rolled_over _
         | Runtime_agent.InputRequired _ ->
           fail "alternate did not complete a provider reply");
        Owner.Operation_succeeded {outcome_ref="alternate-http-completion"}
      | Error error, None -> fail (Agent_core.Error.to_string error)
      | Ok _, Some _ -> fail "successful inference unexpectedly retained deferred failure")
    in
    let runner : Owner.operation_runner = {ready=(fun ~keeper_name:_ -> !ready); execute;
      on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution ->
        (* The Owner catches hook exceptions. Resolve failures back to the
           test fiber instead of abandoning its completion promise. *)
        match execution with
        | Owner.Operation_failed {detail; _}
          when Some execution <> !expected_terminal_failure ->
          Eio.Promise.resolve resolve_settled (Error detail)
        | Owner.Operation_failed _ | Owner.Operation_deferred | Owner.Operation_succeeded _ ->
          if not (resume && lose_retained) ||
             Option.exists (Keeper_chat_operation.Operation_id.equal peer_id) claimed_operation_id
          then Eio.Promise.resolve resolve_settled (Ok ())); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())} in
    Registry.install_from_store ~sw:owner_sw ~operation_runner:(Some runner)
      config |> require "install owner" |> ignore;
    Keeper_direct_native_continuation.complete_restart_settlements
      ~runtime:(Runtime_agent_execution_runtime.get () |> Option.get) ~base_path
      |> require "complete startup native journal settlement" |> ignore;
    if not resume then Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source ~input
      |> require "submit original operation" |> ignore;
    (match Eio.Promise.await settled with Ok () -> () | Error detail -> fail detail);
    if durable_native then
      check bool "Owner settlement leaves no unacknowledged native call" true
        (Registry.direct_native_call ~base_path ~keeper_name ~operation_id
         |> require "read settled native authority"
         |> Keeper_native_call.equal_state Keeper_native_call.No_native_call);
    if resume && lose_retained then (
      let fresh = Keeper_chat_operation.Operation_id.of_string "kmsg-new-admission-after-recovery"
        |> require "new admission ID" in
      Registry.submit_operation ~base_path ~keeper_name ~operation_id:fresh ~source ~input
        |> require "fresh direct admission is not poisoned by deferred-not-queued" |> ignore)
  in
  run_phase ~resume:false;
  check int "the tool choice and 429 do not claim a final reply" 0 (List.length !reply_requests);
  check int "completed tool ran before rate limit" 1 !effects;
  check int "alternate not invoked before owner restart" 0 (List.length !alternate_bodies);
  let store_path =
    Store.path_for_keeper
      ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_name
  in
  let store = Store.open_or_create ~path:store_path |> require "open store after defer" in
  let now = Time_compat.now () in
  check bool "a retry whose next path is not resting is claimable at once" true
    (Store.has_claimable_queued store ~now |> require "has_claimable_queued");
  Store.close store |> require "close store";
  if interleave then (
    let original = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id |> require "original snapshot" in
    let reference = Checkpoint.exact_snapshot_reference original in
    let retained = Checkpoint.load_retained_exact_snapshot ~session_dir ~reference |> require "exact retained deferral" in
    let checkpoint = Checkpoint.exact_snapshot_checkpoint retained in
    let context = Agent_core.Context.copy checkpoint.context ~eio:true in
    let frame = Keeper_repetition_scope.load context |> require "original frame" in
    let other_scope = Keeper_execution_scope_id.autonomous_admission
      (Uuidm.of_string "00112233-4455-4677-8899-aabbccddeeff" |> Option.get) in
    let frame = Keeper_repetition_snapshot.admit frame (Keeper_repetition_snapshot.Fresh other_scope)
      |> require "interleaved autonomous scope" in
    Keeper_repetition_scope.save context frame;
    let checkpoint = {checkpoint with Agent_core.Checkpoint.context;
      messages=checkpoint.messages @ [Agent_core.Types.user_msg "Autonomous follow-up";
        Agent_core.Types.make_message ~role:Agent_core.Types.Assistant
          [Agent_core.Types.Text "Board receipt: newer shared work already posted once"]];
      turn_count=checkpoint.turn_count + 1} in
    Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~history_retained:(history_retained ()) ~session_dir checkpoint |> require "advance shared canonical history" |> ignore;
    if lose_retained then (
      (* Model the observed pre-fix store: the original reference exists in the
         journal, but no retained bytes authorize a replay after restart. *)
      let path = Filename.concat (Filename.concat session_dir "accepted-checkpoints")
        (reference.Keeper_checkpoint_ref.sha256 ^ ".json") in
      Unix.unlink path));
  if lose_retained then (
    (* Exact persisted shape observed after the rejected continuation: operation
       Running, semantic Recovering(Runtime_retry), original bytes absent.
       Owner startup must reconcile this before executing the resumed claim. *)
    let store = Store.open_or_create ~path:store_path |> require "open persisted failed-claim shape" in
    let claimed = Store.claim_next store ~now:(now +. 5.0) |> require "persist original as running" |> Option.get in
    check bool "same operation holds stale running projection" true
      (Keeper_chat_operation.Operation_id.equal operation_id claimed.operation_id);
    let execution = Store.semantic_get store (Keeper_execution_scope_id.direct_operation operation_id)
      |> require "read recovering semantic authority" |> Option.get in
    check bool "pending semantic authority survives failed claim" true
      (match execution.phase with Keeper_semantic_execution.Recovering {origin=Runtime_retry _; _} -> true | _ -> false);
    Store.close store |> require "close persisted running store");
  write runtime_path (runtime_config ~with_removed:false);
  Runtime.init_default ~config_path:runtime_path |> require "remove frozen first runtime";
  run_phase ~resume:true;
  if durable_native then (
    check int "each admitted native API call owns its own durable scope" 2
      (List.length (List.sort_uniq String.compare !native_calls_seen)));
  check int "completed effect not replayed" 1 !effects;
  check int "restart does not repeat the refused primary call" 2 !primary_requests;
  if lose_retained then (
    check int "original claims and next peer claim" 3 (List.length !seen_operations);
    check int "missing authority never reaches alternate model" 0 (List.length !alternate_bodies);
    check bool "lost authority remains explicit" true (Option.is_some !terminal_failure);
    let store = Store.open_or_create ~path:store_path |> require "read terminal state" in
    let original = Store.get store operation_id |> require "original state" |> Option.get in
    let peer = Store.get store peer_id |> require "peer state" |> Option.get in
    check bool "original terminal failure is durable" true
      (match original.state with Keeper_chat_operation.Failed _ -> true | _ -> false);
    check bool "next queued peer completed" true
      (match peer.state with Keeper_chat_operation.Succeeded _ -> true | _ -> false);
    check bool "new admission remains queued after recovery" true
      (Store.has_claimable_queued store ~now:(Time_compat.now ()) |> require "owner store remains readable");
    Store.close store |> require "close terminal store")
  else (
  check int "same operation claimed twice" 2 (List.length !seen_operations);
  check int "one alternate request" 1 (List.length !alternate_bodies);
  let raw_body = List.hd !alternate_bodies in
  if durable_native then (
    let runtime_profile, attempt, provider_turn =
      match !reply_completion with
      | Some reply -> reply
      | None -> fail "the terminal provider occurrence was not reported"
    in
    check string "the terminal response was made by the alternate runtime"
      "alternate.sample" runtime_profile;
    let node_id, (wire : Llm_provider.Request_wire_observer.observation) =
      match !reply_requests with
      | [ (reported_runtime, reported_attempt, node_id, reported_turn, wire) ] ->
        check (triple string int int) "one reply receipt agrees with the completed occurrence"
          (runtime_profile, attempt, provider_turn)
          (reported_runtime, reported_attempt, reported_turn);
        node_id, wire
      | reports -> failf "expected one reply receipt, got %d" (List.length reports)
    in
    let expected_sha = Agent_core_sha256.(digest_string raw_body |> to_hex) in
    check string "winning request serialization matches exact received HTTP body"
      expected_sha wire.body_sha256;
    let winner =
      match List.filter
        (fun (observation : Request_observation.t) ->
          String.equal observation.runtime_profile runtime_profile
          && observation.attempt = attempt)
        !request_observations with
      | [ { evidence = Request_observation.Recorded { call_id; _ }; _ } ] ->
        Keeper_request_execution.reopen ~base_path ~keeper_name ~call_id
        |> require "reopen the winning native request journal"
      | _ -> fail "there was no unique durable journal for the alternate"
    in
    let winning_evidence = Keeper_request_execution.request_evidence winner in
    let requests =
      match winning_evidence with
      | Request_observation.Recorded { requests; _ } -> requests
      | Request_observation.Not_dispatched | No_durable_scope | No_matching_call | Read_failed _ ->
        fail "the reopened winning journal did not expose its requests"
    in
    let expected_node =
      match List.filter_map
        (fun (request : Request_observation.provider_request) ->
          match request.provenance with
          | Some (Llm_provider.Completion_outcome.Serialized body)
            when String.equal body.body_sha256 expected_sha -> Some request.node_id
          | Some (Serialized _ | Not_serialized | Cache_reused _
                 | External_unobserved | Interrupted_unobserved) | None -> None)
        requests with
      | [ node_id ] -> node_id
      | _ -> fail "the exact provider body was not recorded once in the winning journal"
    in
    check string "the delivered provider occurrence links to the alternate journal node"
      expected_node node_id;
    let earlier_requests =
      List.concat_map
        (fun (observation : Request_observation.t) ->
          match observation.evidence with
          | Request_observation.Recorded { requests; _ }
            when String.equal observation.runtime_profile "primary.sample" -> requests
          | Recorded _ | Not_dispatched | No_durable_scope | No_matching_call | Read_failed _ -> [])
        !request_observations
    in
    check int "the primary journal retains the tool request and the 429 request"
      2 (List.length earlier_requests);
    check bool "neither primary request is the delivered provider occurrence"
      true
      (List.for_all
         (fun (earlier : Request_observation.provider_request) ->
           not (String.equal earlier.node_id node_id))
         earlier_requests));
  let body = Yojson.Safe.from_string raw_body in
  let messages = Yojson.Safe.Util.(body |> member "messages" |> to_list) in
  let contents = List.map (Yojson.Safe.Util.member "content") messages in
  check int "original input occurs once in resumed model input" 1
    (List.filter ((=) (`String "Finish original task")) contents |> List.length);
  check bool "completed tool receipt reaches alternate model" true
    (List.mem (`String "effect receipt: already completed") contents);
  if interleave then (
    check bool "newer Board work remains in model history" true
      (List.mem (`String "Board receipt: newer shared work already posted once") contents);
    check int "one explicit original-operation continuation" 1
      (List.filter (function `String text -> String.starts_with ~prefix:"Resume the original direct operation " text
        | _ -> false) contents |> List.length)))


(* On a lane with one path, the model runs a tool and the next call gets a
   502, so the operation is deferred to that same path. After an owner
   restart the same operation resumes on it from the saved tool result. When
   the resumed call fails before any tool runs, nothing new was saved to
   resume from, and the operation fails. *)
let test_http_same_path_resume_after_tool_result ?(durable_native = false) ~resume_fails () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  initialize_native_execution ~sw env;
  Fs_compat.set_fs env#fs;
  ignore (Server_startup_state.mark_state_ready ());
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  let base_path = Filename.temp_file "same-path-resume-" "" in
  Unix.unlink base_path; Unix.mkdir base_path 0o700;
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore runtime_snapshot;
    (Llm_provider.Catalog_snapshot.publish catalog_snapshot);
    remove base_path);
  let request_bodies = ref [] and effects = ref 0 in
  let request_observations = ref [] in
  let observe_native_request = ref (fun () -> ()) and native_calls_seen = ref [] in
  let bad_gateway () =
    Cohttp_eio.Server.respond_string ~status:`Bad_gateway
      ~body:{|{"error":{"message":"fixture upstream dropped the call","type":"server_error"}}|} () in
  let callback _connection _request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    !observe_native_request ();
    request_bodies := !request_bodies @ [body];
    match List.length !request_bodies with
    | 1 ->
      Cohttp_eio.Server.respond_string ~status:`OK
        ~body:{|{"id":"tool-once","model":"resume-fixture","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"effect-once","type":"function","function":{"name":"record_effect","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}|} ()
    | 2 -> bad_gateway ()
    | _ when resume_fails -> bad_gateway ()
    | _ ->
      Cohttp_eio.Server.respond_string ~status:`OK
        ~body:{|{"id":"completed","model":"resume-fixture","choices":[{"index":0,"message":{"role":"assistant","content":"Original task completed on the same path."},"finish_reason":"stop"}],"usage":{"prompt_tokens":7,"completion_tokens":3,"total_tokens":10}}|} ()
  in
  let socket = Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
    (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port | `Unix _ -> fail "expected TCP socket" in
  let server = Cohttp_eio.Server.make ~callback () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:raise);
  let catalog_path = Filename.concat base_path "models.toml" in
  write catalog_path
    "[[models]]\nmodel_id = \"resume-fixture\"\nprovider_name = \"primary\"\nbase = \"openai_chat\"\nmax_context_tokens = 200000\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n";
  Llm_provider.Model_catalog.load_file catalog_path |> require "catalog" |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:(None)));
  let runtime_path = Filename.concat base_path "runtime.toml" in
  write runtime_path (Printf.sprintf {|[runtime]
default = "primary.sample"
[runtime.assignments]
same-path-resume-proof = "direct"
[runtime.lanes.direct]
candidates = ["primary.sample"]
[providers.primary]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d/primary"
[models.sample]
api-name = "resume-fixture"
max-context = 200000
tools-support = true
streaming = false
[primary.sample]
is-default = true
|} port);
  Runtime.init_default ~config_path:runtime_path |> require "runtime";
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "continuation-test"));
  let keeper_name = "same-path-resume-proof" and session_id = "same-path-resume-session" in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
    "name", `String keeper_name; "trace_id", `String session_id;
    "activation_mode", `String "manual"]) |> require "meta" in
  Keeper_meta_store.replace_snapshot config meta |> require "persist meta";
  let session_dir = Filename.concat base_path session_id in
  Unix.mkdir session_dir 0o700;
  let operation_id = Keeper_chat_operation.Operation_id.of_string "kmsg-same-path-resume"
    |> require "operation ID" in
  let source = `Assoc ["kind", `String "keeper"; "asked_by", `String "original-asker"]
    |> Keeper_chat_operation.canonical_json |> require "canonical source" in
  let input = Keeper_chat_operation_payload.input_to_json ~message:"Finish original task"
    ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[]
    |> Keeper_chat_operation.canonical_json |> require "canonical input" in
  let tool = Agent_core.Tool.create ~name:"record_effect" ~description:"Record one effect"
      ~parameters:[] (fun _ -> incr effects; Ok {content="effect receipt: already completed"; content_blocks = None; _meta = None}) in
  let deferred_lanes = ref [] in
  let expected_failure = ref None in
  let run_phase ~resume =
    Eio.Switch.run @@ fun owner_sw ->
    let settled, resolve_settled = Eio.Promise.create () in
    let ready = ref true in
    let execute ~sw:turn_sw ~keeper_name:_ ~claim =
      let operation : Keeper_chat_operation.t = match claim () |> require "claim" with
        | Some operation -> operation | None -> fail "operation lost at restart" in
      check bool "same original operation" true
        (Keeper_chat_operation.Operation_id.equal operation_id operation.operation_id);
      let operation_state () = Registry.exact_operation ~base_path ~keeper_name operation_id
        |> Result.map_error Registry.command_error_to_string
        |> fun result -> Result.bind result (function Some operation -> Ok operation.Keeper_chat_operation.state
          | None -> Error "fixture operation disappeared") in
      let admission = Continuation.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
        |> require "load continuation" in
      check bool "restart restores the pending continuation" resume (Option.is_some admission);
      let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let context = Agent_core.Context.create_sync () in
      let scope = Keeper_execution_scope_id.direct_operation operation_id in
      let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
          (Keeper_repetition_snapshot.Fresh scope) |> require "scope" in
      Keeper_repetition_scope.save context frame;
      (* As production does (Keeper_agent_run): the write's own answer decides
         what is marked. A [Stale_noop] answers [Ok ()] and leaves the
         canonical checkpoint untouched, so it marks nothing. *)
      let checkpoint_progress =
        Keeper_checkpoint_progress.create () in
      let checkpoint_sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
        let checkpoint = {snapshot.checkpoint with session_id} in
        match Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
                ~history_retained:(history_retained ()) ~session_dir checkpoint with
        | Ok (Checkpoint.Saved _) ->
          Keeper_checkpoint_progress.record_saved
            checkpoint_progress snapshot.stage;
          Ok ()
        | Ok (Checkpoint.Stale_noop _) -> Ok ()
        | Error detail -> Error detail in
      let deferred = ref None in
      Option.iter (fun admission -> Continuation.consume ~base_path ~keeper_name ~operation_id admission
        |> require "consume same checkpoint") admission;
      let native_binding =
        if not durable_native then None else
          Some { Keeper_direct_native_continuation.base_path; keeper_name; operation_id;
                 execution_digest=operation.execution_digest; session_dir; session_id } in
      Option.iter (fun binding ->
        check_native_acknowledged binding;
        observe_native_request := observe_native_provider_request binding native_calls_seen)
        native_binding;
      let result = Keeper_turn_driver.run_named
        ~on_request_observation:(fun observation -> request_observations := observation :: !request_observations)
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id }) ?native_binding ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
        ~checkpoint_progress
        ~runtime_id:(match admission with None -> "direct" | Some value -> (Continuation.lane value).next_runtime_id)
        ~keeper_name ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)  ~goal:"Finish original task"
        ~system_prompt:"Use the effect receipt to finish the original task."
        ~agent_core_tools:[tool] ~context ~checkpoint_sink ~sw:turn_sw ~net:env#net
        ?agent_core_checkpoint:(Option.map Continuation.checkpoint admission)
        ~continue_from_checkpoint:(Option.is_some admission)
        ?deferred_runtime_lane:(Option.map Continuation.lane admission)
        ~runtime_retry_deferral:
          { Keeper_turn_driver.continuation =
              Keeper_turn_driver.Resume_operation_checkpoint { operation_id; on_input_restart = (fun () -> false) }
          ; on_deferred = (fun value -> deferred := Some value) } () in
      let outcome_execution outcome delivery =
        Server_routes_http_keeper_stream.For_testing.operation_execution_of_outcome
          ~operation_state ~pending_continuation:(fun () -> Keeper_direct_gate_continuation.pending
            ~base_path ~keeper_name ~operation_id)
          ~outcome:(Some outcome) ~delivery in
      match result, !deferred with
      | Error _, Some lane ->
        check bool "only the original attempt defers" false resume;
        deferred_lanes := lane :: !deferred_lanes;
        Option.iter (fun binding -> check_native_retired binding Agent_core.Agent.Terminal_failed) native_binding;
        Continuation.defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~dispatch_snapshot lane
          |> require "durable same-path deferral";
        Option.iter check_native_acknowledged native_binding;
        ready := false;
        outcome_execution (Server_routes_http_keeper_stream.Delivered {outcome_ref="same-path-retry"}) (Ok ())
      | Ok _, None ->
        Option.iter (fun binding -> check_native_retired binding Agent_core.Agent.Terminal_succeeded) native_binding;
        check bool "the same path completes after the restart" true (resume && not resume_fails);
        Owner.Operation_succeeded {outcome_ref="same-path-completion"}
      | Error error, None when resume && resume_fails ->
        Option.iter (fun binding -> check_native_retired binding Agent_core.Agent.Terminal_failed) native_binding;
        ready := false;
        let detail = Agent_core.Error.to_string error in
        let execution = outcome_execution
          (Server_routes_http_keeper_stream.Failed {kind=Turn_failed; detail}) (Error detail) in
        expected_failure := Some execution;
        execution
      | Error error, None -> fail (Agent_core.Error.to_string error)
      | Ok _, Some _ -> fail "successful inference unexpectedly retained a deferred failure"
    in
    let runner : Owner.operation_runner = {ready=(fun ~keeper_name:_ -> !ready); execute;
      on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
        match execution with
        | Owner.Operation_failed {detail; _} when Some execution <> !expected_failure ->
          Eio.Promise.resolve resolve_settled (Error detail)
        | Owner.Operation_failed _ | Owner.Operation_deferred | Owner.Operation_succeeded _ ->
          Eio.Promise.resolve resolve_settled (Ok ())); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())} in
    Registry.install_from_store ~sw:owner_sw ~operation_runner:(Some runner)
      config |> require "install owner" |> ignore;
    Keeper_direct_native_continuation.complete_restart_settlements
      ~runtime:(Runtime_agent_execution_runtime.get () |> Option.get) ~base_path
      |> require "complete startup native journal settlement" |> ignore;
    if not resume then Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source ~input
      |> require "submit original operation" |> ignore;
    (match Eio.Promise.await settled with Ok () -> () | Error detail -> fail detail);
    (* The hook follows the durable commit. This Owner round trip joins its
       callback before the test leaves the switch; no settlement polling is
       necessary. A subsequent execution may already have started. *)
    ignore (Registry.exact_operation ~base_path ~keeper_name operation_id
      |> require "read accepted operation settlement");
    if durable_native then
      check bool "Owner settlement leaves no unacknowledged native call" true
        (Registry.direct_native_call ~base_path ~keeper_name ~operation_id
         |> require "read settled native authority"
         |> Keeper_native_call.equal_state Keeper_native_call.No_native_call)
  in
  run_phase ~resume:false;
  check int "the tool ran before the 502" 1 !effects;
  check int "the tool call and the failed call" 2 (List.length !request_bodies);
  (match !deferred_lanes with
   | [ lane ] ->
     check string "the failed path" "primary.sample" lane.Keeper_turn_driver.failed_runtime_id;
     check (list string) "the deferred suffix is that same path" ["primary.sample"]
       (Keeper_turn_driver.deferred_runtime_ids lane)
   | lanes -> failf "expected one deferral, got %d" (List.length lanes));
  let store_path =
    Store.path_for_keeper
      ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_name
  in
  let store = Store.open_or_create ~path:store_path |> require "open store after defer" in
  check bool "a 502 records no rest, so the retry is claimable at once" true
    (Store.has_claimable_queued store ~now:(Time_compat.now ()) |> require "has_claimable_queued");
  Store.close store |> require "close store";
  run_phase ~resume:true;
  if not durable_native then
    check_unbound_request_journals ~base_path ~keeper_name
      ~bodies:!request_bodies !request_observations;
  if durable_native then (
    let recorded = List.filter_map (fun (observation:Request_observation.t) ->
      match observation.evidence with
      | Request_observation.Recorded {call_id;requests} ->
        check bool "recorded call retains provider request outcomes" true (requests<>[]);
        Some call_id
      | Request_observation.Not_dispatched | Request_observation.No_durable_scope
      | Request_observation.No_matching_call | Request_observation.Read_failed _ -> None)
      !request_observations in
    check (list string) "every native call has independent durable request observation"
      (List.sort_uniq String.compare !native_calls_seen) (List.sort_uniq String.compare recorded));
  if durable_native then check int "same-path continuation allocates a fresh native scope" 2
    (List.length (List.sort_uniq String.compare !native_calls_seen));
  check int "the saved tool is not run again" 1 !effects;
  check int "one resumed call on the same path" 3 (List.length !request_bodies);
  let resumed = List.nth !request_bodies 2 |> Yojson.Safe.from_string in
  let contents = Yojson.Safe.Util.(resumed |> member "messages" |> to_list)
    |> List.map (Yojson.Safe.Util.member "content") in
  check bool "the resumed call carries the saved tool result" true
    (List.mem (`String "effect receipt: already completed") contents);
  let store = Store.open_or_create ~path:store_path |> require "read final state" in
  let original = Store.get store operation_id |> require "original state" |> Option.get in
  Store.close store |> require "close final store";
  if resume_fails then
    check bool "a resumed call that failed before any tool ends the operation" true
      (match original.state with Keeper_chat_operation.Failed _ -> true | _ -> false)
  else
    check bool "the operation completed on the same path" true
      (match original.state with Keeper_chat_operation.Succeeded _ -> true | _ -> false)

let test_checkpoint_requires_original_active_scope () =
  let id value = Keeper_chat_operation.Operation_id.of_string value |> require "scope operation" in
  let original = id "original-operation" and other = id "other-operation" in
  let context = Agent_core.Context.create_sync () in
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation original))
      |> require "original scope" in
  Keeper_repetition_scope.save context frame;
  let working = Keeper_context_runtime.create ~eio:false ~system_prompt:"original" in
  let checkpoint = Keeper_context_runtime.checkpoint_of_context working in
  let checkpoint = {checkpoint with Agent_core.Checkpoint.context=context} in
  Continuation.For_testing.validate_scope ~operation_id:original checkpoint |> require "original owner";
  let frame = Keeper_repetition_snapshot.admit frame
      (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation other))
      |> require "other scope" in
  Keeper_repetition_scope.save context frame;
  match Continuation.For_testing.validate_scope ~operation_id:original checkpoint with
  | Error _ -> () | Ok () -> fail "historical membership authorized another operation's checkpoint"

let test_server_transcript_deferral_preserves_final_slot ~native () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  let base_dir = Filename.temp_file "direct-continuation-transcript-" "" in
  Unix.unlink base_dir; Unix.mkdir base_dir 0o700;
  Fun.protect ~finally:(fun () -> remove base_dir) (fun () ->
    let keeper_name = "transcript-proof" in
    let operation_id = Keeper_chat_delivery_identity.Request_id.of_string "same-original-operation"
      |> require "delivery ID" in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "original-session" |> require "trace")
        ~turn_count:2 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "original input and completed first tool")
        |> require "checkpoint reference" in
    let resumed_checkpoint =
      if native then Keeper_semantic_execution.Official_client
        {client_kind=Codex; runtime_id="codex.default"; session_id="provider/session";
         turn_id="native-turn-before-gate"; tool_surface_sha256=String.make 64 'a';
         frame=Keeper_repetition_snapshot.empty}
      else Keeper_semantic_execution.Agent_core checkpoint in
    let tool execution_id : Keeper_chat_store.tool_call =
      {call_id="provider-reused-id"; execution_id=Some (Ids.Execution_id.of_string execution_id);
       call_name="Execute"; args="{}"} in
    let persist resumed_from settlement tool_calls =
      Server_keeper_operation_transcript.persist ~base_dir ~keeper_name ~operation_id
        ~resumed_from ~settlement ~tool_calls () |> require "production transcript persistence" in
    persist None Server_keeper_operation_transcript.Runtime_deferred [tool "exec-before-retry"];
    let pending = Keeper_chat_store.load_all ~base_dir ~keeper_name in
    check bool "runtime checkpoint does not consume terminal assistant slot" false
      (List.exists (fun (row : Keeper_chat_store.chat_message) ->
        Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Assistant) pending);
    let terminal = Server_keeper_operation_transcript.Reply "Final answer after alternate runtime" in
    let turn_ref = Ids.Turn_ref.make ~trace_id:"original-session" ~absolute_turn:5 in
    let other_turn = Ids.Turn_ref.make ~trace_id:"original-session" ~absolute_turn:6 in
    let id = Keeper_reply_capture.mint_id () in
    let capture : Keeper_reply_capture.t = { turn_ref; availability = Captured id } in
    let persist_terminal ~turn_ref ~capture settlement =
      Server_keeper_operation_transcript.persist ~base_dir ~keeper_name ~operation_id
        ~resumed_from:(Some resumed_checkpoint) ~settlement
        ~tool_calls:[tool "exec-after-retry"] ~turn_ref ~reply_capture:capture ()
    in
    let check_rejected message = function
      | Error _ -> ()
      | Ok () -> fail message
    in
    check_rejected "mismatched turn accepted" (persist_terminal ~turn_ref:other_turn ~capture terminal);
    check_rejected "deferred tools accepted a terminal receipt"
      (persist_terminal ~turn_ref ~capture Server_keeper_operation_transcript.Runtime_deferred);
    check_rejected "failure accepted an assistant receipt"
      (persist_terminal ~turn_ref ~capture
         (Server_keeper_operation_transcript.Request_failed { content = "failure"; failure_kind = None }));
    check int "rejected receipts write no resumed tool or terminal rows"
      (List.length pending) (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name));
    persist_terminal ~turn_ref ~capture terminal |> require "first terminal reply";
    persist_terminal ~turn_ref:other_turn ~capture:{ turn_ref = other_turn; availability = Storage_failed }
      (Server_keeper_operation_transcript.Reply "Uncommitted retry text")
    |> require "already committed terminal reply";
    let rows = Keeper_chat_store.load_all ~base_dir ~keeper_name in
    let answers = List.filter (fun (row : Keeper_chat_store.chat_message) ->
        Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Assistant) rows in
    check (list string) "reload retains exactly the final answer" ["Final answer after alternate runtime"]
      (List.map (fun (row : Keeper_chat_store.chat_message) -> row.content) answers);
    (match answers with
     | [ { turn_ref = Some committed_turn; reply_capture = Some (Captured committed_id); _ } ] ->
       check bool "terminal row retains first turn" true (Ids.Turn_ref.equal turn_ref committed_turn);
       check bool "terminal row retains first capture" true (Keeper_reply_capture.equal_id id committed_id)
     | _ -> fail "terminal capture was absent or changed on retry");
    let executions = List.filter_map (fun (row : Keeper_chat_store.chat_message) ->
      Option.map Ids.Execution_id.to_string row.execution_id) rows in
    check (list string) "pre/post retry tool evidence survives ordinal zero on each attempt"
      ["exec-before-retry"; "exec-after-retry"] executions;
    match Server_keeper_operation_transcript.persist ~base_dir ~keeper_name ~operation_id
      ~resumed_from:(Some resumed_checkpoint) ~settlement:Server_keeper_operation_transcript.Runtime_deferred
      ~tool_calls:[tool "exec-before-retry"] () with
    | Error _ -> () | Ok () -> fail "old effect was allowed under a new attempt provenance")

let test_reply_capture_metadata_stays_private_and_unambiguous () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  let base_dir = Filename.temp_file "terminal-reply-capture-" "" in
  Unix.unlink base_dir; Unix.mkdir base_dir 0o700;
  Fun.protect ~finally:(fun () -> remove base_dir) (fun () ->
    let keeper_name = "transcript-proof" in
    let operation_id = Keeper_chat_delivery_identity.Request_id.of_string "first-reply"
      |> require "delivery ID" in
    let turn_ref = Ids.Turn_ref.make ~trace_id:"original-session" ~absolute_turn:2 in
    let id = Keeper_reply_capture.mint_id () in
    let reply_capture : Keeper_reply_capture.t = { turn_ref; availability = Captured id } in
    Server_keeper_operation_transcript.persist ~base_dir ~keeper_name ~operation_id
      ~resumed_from:None ~settlement:(Reply "visible reply") ~tool_calls:[]
      ~turn_ref ~reply_capture () |> require "first reply";
    let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name in
    let fields = match Yojson.Safe.from_string (In_channel.with_open_bin path In_channel.input_all) with
      | `Assoc fields -> fields
      | _ -> fail "terminal row was not an object" in
    let without_receipt = List.remove_assoc "reply_capture" fields in
    let row name fields =
      Yojson.Safe.to_string (`Assoc (("id", `String name) :: List.remove_assoc "id" fields))
    in
    let variants =
      [ "valid", fields
      ; "legacy", without_receipt
      ; "unobserved", ("reply_capture", Keeper_reply_capture.availability_to_json Unobserved) :: without_receipt
      ; "storage-failed", ("reply_capture", Keeper_reply_capture.availability_to_json Storage_failed) :: without_receipt
      ; "invalid", ("reply_capture", `String "future") :: without_receipt
      ; "ambiguous", ("turn_ref", Ids.Turn_ref.to_yojson turn_ref) :: fields
      ; "duplicate", ("reply_capture", Keeper_reply_capture.availability_to_json Unobserved) :: fields
      ]
    in
    write path (String.concat "\n" (List.map (fun (name, fields) -> row name fields) variants) ^ "\n");
    let rows = Keeper_chat_store.load_all ~base_dir ~keeper_name in
    check (list string) "all visible replies remain readable"
      (List.map fst variants) (List.map (fun (row : Keeper_chat_store.chat_message) -> row.id) rows);
    (match List.filter_map (fun (row : Keeper_chat_store.chat_message) ->
       Option.map (fun capture -> row.id, capture) row.reply_capture) rows with
     | [ ("valid", Captured retained); ("unobserved", Unobserved); ("storage-failed", Storage_failed) ] ->
       check bool "only the original capture can attest" true (Keeper_reply_capture.equal_id retained id)
     | _ -> fail "malformed or duplicate metadata was trusted");
    (match Keeper_chat_store.load_captured_result ~select:(fun _ -> true) ~base_dir ~keeper_name with
     | Error { cause = Keeper_chat_store.Invalid_row_contract _; _ } -> ()
     | Error _ | Ok _ -> fail "strict capture read must report malformed provenance");
    match Keeper_chat_store.to_json_array rows with
    | `List rows ->
      List.iter (function
        | `Assoc fields ->
          check bool "ordinary history keeps the receipt private" false (List.mem_assoc "reply_capture" fields)
        | _ -> fail "history row was not an object") rows
    | _ -> fail "history was not a list")

(* The live commit events and the persisted rows must name the same key and the
   same positions: ordinals count the whole call list, and a call without an
   execution identity commits nothing. *)
let test_committed_tool_events_match_the_append_ownership ~native () =
  let operation_id = Keeper_chat_delivery_identity.Request_id.of_string "committed-events-op"
    |> require "delivery ID" in
  let resumed_from =
    if native then Some (Keeper_semantic_execution.Official_client
        {client_kind=Codex; runtime_id="codex.default"; session_id="provider/session";
         turn_id="native-turn"; tool_surface_sha256=String.make 64 'a';
         frame=Keeper_repetition_snapshot.empty})
    else None in
  let call execution_id : Keeper_chat_store.tool_call =
    {call_id="provider-id"; execution_id=Option.map Ids.Execution_id.of_string execution_id;
     call_name="Execute"; args="{}"} in
  let calls = [call None; call (Some "exec-a"); call None; call (Some "exec-b")] in
  let expected_key = Server_keeper_operation_transcript.tool_delivery_key ~operation_id ~resumed_from
    |> require "delivery key" in
  let events = Server_keeper_operation_transcript.committed_tool_events ~operation_id ~resumed_from calls
    |> require "commit events" in
  check int "only calls with an execution identity commit" 2 (List.length events);
  List.iter2 (fun event (execution, ordinal) -> match event with
    | Keeper_chat_events.Tool_transcript_committed c ->
      check bool "same delivery key as the append" true
        (Keeper_chat_delivery_identity.delivery_key_equal expected_key c.delivery_key);
      check string "execution" execution (Ids.Execution_id.to_string c.execution_id);
      check int "ordinal counts the whole call list" ordinal c.ordinal
    | _ -> fail "expected a commit event") events [("exec-a", 1); ("exec-b", 3)];
  check bool "no calls, no events" true
    (Server_keeper_operation_transcript.committed_tool_events ~operation_id ~resumed_from [] = Ok [])

let () = run "direct runtime continuation" [
  "request journal", [test_case "unavailable journal never fabricates request facts" `Quick
    test_unbound_journal_unavailable_evidence;
    test_case "an attempt that reported no evidence is read by who sends its requests" `Quick
    test_unreported_attempt_evidence];
  "http", [test_case
  "rate limit after tool result resumes same operation across owner restart" `Quick
  (test_http_effect_checkpoint_owner_restart_alternate ~interleave:false ~lose_retained:false ~projection_failure:false);
  test_case "autonomous history advances while original exact continuation survives" `Quick
    (test_http_effect_checkpoint_owner_restart_alternate ~interleave:true ~lose_retained:false ~projection_failure:false);
  test_case "display failure after committed deferral keeps original continuation resumable" `Quick
    (test_http_effect_checkpoint_owner_restart_alternate ~interleave:true ~lose_retained:false ~projection_failure:true);
  test_case "missing original checkpoint terminalizes and releases queued peer after restart" `Quick
    (test_http_effect_checkpoint_owner_restart_alternate ~interleave:true ~lose_retained:true ~projection_failure:false)];
  "native Owner integration", [
    test_case "native receipt survives effects and is acknowledged before alternate restart" `Quick
      (test_http_effect_checkpoint_owner_restart_alternate ~durable_native:true
        ~interleave:false ~lose_retained:false ~projection_failure:false);
    test_case "native callback checkpoint and same-path Owner continuation are joined" `Quick
      (test_http_same_path_resume_after_tool_result ~durable_native:true ~resume_fails:false);
    test_case "native terminal failure is acknowledged after resumed provider failure" `Quick
      (test_http_same_path_resume_after_tool_result ~durable_native:true ~resume_fails:true)];
  "same path", [test_case
    "a 502 after a tool result resumes the same operation on its only path" `Quick
    (test_http_same_path_resume_after_tool_result ~resume_fails:false);
  test_case "a resumed call that fails before any tool ends the operation" `Quick
    (test_http_same_path_resume_after_tool_result ~resume_fails:true)];
  "authority", [test_case "active original operation owns checkpoint" `Quick
    test_checkpoint_requires_original_active_scope;
    test_case "server persistence keeps final answer and both tool attempts" `Quick
    (test_server_transcript_deferral_preserves_final_slot ~native:false);
    test_case "native Gate preserves original and resumed tool ordinals across reload" `Quick
    (test_server_transcript_deferral_preserves_final_slot ~native:true);
    test_case "reply capture metadata stays private and unambiguous" `Quick
      test_reply_capture_metadata_stays_private_and_unambiguous;
    test_case "live commit events carry the append's key and positions" `Quick
    (test_committed_tool_events_match_the_append_ownership ~native:false);
    test_case "live commit events under a native continuation key" `Quick
    (test_committed_tool_events_match_the_append_ownership ~native:true)]]
