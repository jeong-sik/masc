open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module KTD = Masc.Keeper_tool_descriptor

(* Memory calls share a provider batch with another tool through the real
   handlers and the batch planner. A claim commits, a retraction of a fact the
   snapshot does not hold is refused before the store, and a store that
   stopped refuses the next write and retraction before either commits. Every
   failure comes back to the model naming what committed, and none of them
   ends the turn. *)
let test_memory_calls_in_a_mixed_batch_answer_the_model_whatever_they_committed () =
  with_exec_fixture
    "memory_calls_mixed_batch"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect ~finally:bundle.cleanup
       @@ fun () ->
       let tools =
         List.map
           (fun name ->
              match find_tool_by_name bundle.tools name with
              | Some tool -> tool
              | None -> failf "%s missing from Keeper tool bundle" name)
           [ "keeper_memory_write"; "keeper_memory_retract"; "keeper_lane_status" ]
       in
       let run_batch label calls =
         match
           Agent_core.Agent_tools.execute_tools
             ~context:(Agent_core.Context.create ())
             ~tools
             ~hooks:Agent_core.Hooks.empty
             ~event_bus:None
             ~tracer:Agent_core.Tracing.null
             ~agent_name:meta.name
             ~turn_count:1
             ~usage:Agent_core.Types.empty_usage
             (List.map
                (fun (id, name, input) -> Llm_provider.Types.ToolUse { id; name; input })
                calls)
         with
         | Error _ -> failf "%s: the batch returned an execution failure" label
         | Ok { Agent_core.Agent_tools.completed_results; completion } ->
           (match completion with
            | Agent_core.Agent_tools.Continue_after_batch -> ()
            | Agent_core.Agent_tools.Terminal_completed _ ->
              failf "%s: a memory call completed the turn" label
            | Agent_core.Agent_tools.Terminal_failed _ ->
              failf "%s: a memory call failed the turn" label);
           (match bundle.terminal_effect_state () with
            | Masc.Keeper_tools_agent_core.Terminal_effect_open -> ()
            | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
              failf "%s: a memory call deferred a tool result" label
            | Masc.Keeper_tools_agent_core.External_effect_deferred ->
              failf "%s: a memory call deferred an external effect" label
            | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
              failf "%s: a memory call closed the turn" label
            | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
              failf "%s: a memory call failed the turn" label);
           check int (label ^ ": every call ran") (List.length calls) (List.length completed_results);
           fun id ->
             match
               List.find_opt
                 (fun (result : Agent_core.Agent_tools.tool_execution_result) ->
                    String.equal
                      (Agent_core.Tool_contract.Invocation.tool_use_id result.invocation)
                      id)
                 completed_results
             with
             | Some result -> result
             | None -> failf "%s: no result for %s" label id
       in
       let succeeded label (result : Agent_core.Agent_tools.tool_execution_result) =
         check bool (label ^ " succeeded") false
           (Agent_core.Types.tool_result_outcome_is_error result.outcome)
       in
       let failed_naming disposition label
             (result : Agent_core.Agent_tools.tool_execution_result) =
         check bool (label ^ " is an error result") true
           (Agent_core.Types.tool_result_outcome_is_error result.outcome);
         let payload = parse_json result.content in
         check string (label ^ " names what committed")
           (Tool_result.failure_effect_disposition_to_string disposition)
           Yojson.Safe.Util.(member "effect_disposition" payload |> to_string);
         check bool (label ^ " says what committed") false
           (String.equal "" Yojson.Safe.Util.(member "what_committed" payload |> to_string))
       in
       let lane_status id = id, "keeper_lane_status", `Assoc [] in
       let keepers_dir =
         Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
       in
       let first =
         run_batch
           "first batch"
           [ "write-kept", "keeper_memory_write", `Assoc [ "content", `String "a claim the batch keeps" ]
           ; ( "retract-missing"
             , "keeper_memory_retract"
             , `Assoc
                 [ "memory_id", `String ("sha256:" ^ String.make 64 '0')
                 ; "reason", `String "no such fact was ever written"
                 ] )
           ; lane_status "lane-first"
           ]
       in
       succeeded "the claim" (first "write-kept");
       failed_naming Tool_result.Proven_pre_effect "the missing retraction"
         (first "retract-missing");
       succeeded "lane status beside memory calls" (first "lane-first");
       let kept_id =
         match
           Masc.Keeper_memory_os_current.read_for_keepers_dir
             ~keepers_dir
             ~keeper_id:meta.name
         with
         | Ok (Some { facts = [ fact ]; _ }) -> Masc.Keeper_memory_os_types.memory_id fact
         | Ok (Some { facts; _ }) ->
           failf "the batch committed %d facts, not one" (List.length facts)
         | Ok None -> fail "the claim persisted no snapshot"
         | Error detail -> fail detail
       in
       (* A directory where the snapshot file belongs stops the Keeper's store,
          whatever user the test runs as: the writer reads the snapshot before
          it appends, so the write that finds the directory commits nothing,
          and the stopped store takes no retraction either. *)
       let snapshot_path =
         Masc.Keeper_memory_os_current.path_for_keepers_dir
           ~keepers_dir
           ~keeper_id:meta.name
       in
       Unix.unlink snapshot_path;
       Unix.mkdir snapshot_path 0o755;
       let second =
         run_batch
           "stopped store batch"
           [ ( "write-stopped"
             , "keeper_memory_write"
             , `Assoc [ "content", `String "a claim the store cannot take" ] )
           ; ( "retract-stopped"
             , "keeper_memory_retract"
             , `Assoc
                 [ "memory_id", `String kept_id
                 ; "reason", `String "the store is stopped"
                 ] )
           ; lane_status "lane-second"
           ]
       in
       failed_naming Tool_result.Proven_pre_effect "the write the stopped store refused"
         (second "write-stopped");
       failed_naming Tool_result.Proven_pre_effect "the retraction the stopped store refused"
         (second "retract-stopped");
       succeeded "lane status beside failed memory calls" (second "lane-second"))
;;

(* The one failure a memory call used to end the turn on was a proven
   post-effect one. No store here produces it, so the callback the bundle hands
   every ordinary handler is driven directly with each disposition, beside a
   file write whose applied change still ends the turn. *)
let test_a_failed_memory_call_never_ends_the_turn () =
  let failure disposition =
    { Masc.Keeper_tools_agent_core.failure_class = Tool_result.Runtime_failure
    ; effect_disposition = disposition
    ; detail =
        Keeper_terminal_effect_detail.Tool_failed
          { internal_tool_name = "keeper_memory_write"; message = "memory store failed" }
    }
  in
  let marks handler disposition =
    let marked = ref 0 in
    Masc.Keeper_tools_agent_core_bundle.For_testing.ordinary_on_failed
      ~mark_terminal_effect_failed:(fun (_ : Masc.Keeper_tools_agent_core.terminal_effect_failure) ->
        incr marked)
      handler
      (failure disposition);
    !marked
  in
  List.iter
    (fun (label, handler) ->
       List.iter
         (fun disposition ->
            check int
              (Printf.sprintf
                 "a %s failure with %s keeps the turn"
                 label
                 (Tool_result.failure_effect_disposition_to_string disposition))
              0
              (marks handler disposition))
         [ Tool_result.Proven_pre_effect
         ; Tool_result.Proven_post_effect
         ; Tool_result.Effect_outcome_unknown
         ])
    [ "memory write", KTD.Tool_memory_write; "memory retract", KTD.Tool_memory_retract
    ; "browser-level action", KTD.Tool_browser_act ];
  check int
    "an applied file write ends the turn"
    1
    (marks KTD.Tool_write_file Tool_result.Proven_post_effect);
  (* The rest of the table: a write ends the turn only when its change is proven
     applied, and a handler that may leave a running effect ends it on any
     failure it cannot prove clean. *)
  List.iter
    (fun disposition ->
       check int
         (Printf.sprintf
            "a file write that did not prove its change with %s keeps the turn"
            (Tool_result.failure_effect_disposition_to_string disposition))
         0
         (marks KTD.Tool_write_file disposition))
    [ Tool_result.Proven_pre_effect; Tool_result.Effect_outcome_unknown ];
  check int
    "a spawn that cannot prove it left nothing running ends the turn"
    1
    (marks KTD.Tool_execute Tool_result.Effect_outcome_unknown);
  check int
    "a spawn refused before it ran keeps the turn"
    0
    (marks KTD.Tool_execute Tool_result.Proven_pre_effect)
;;

(* The returned SDK boundary is continuation evidence, not a label inferred
   from stop_reason. Exercise the real HTTP -> tool -> sink -> yield path. *)
let test_cooperative_boundary_result ~with_sink ~fail_sink () =
  with_exec_fixture ~bind_eio_context:true "cooperative_boundary_result"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
      let tool_calls = ref 0 in
      let attempt_agent_ref = ref None in
      let observed_boundary = ref None in
      let sink_stages = ref [] in
      let tool = Agent_core.Tool.create ~name:"boundary_probe"
        ~description:"Return one local tool result" ~parameters:[]
        (fun _ -> incr tool_calls; Ok {content="boundary result"; content_blocks = None; _meta = None}) in
      let result, provider_calls =
        with_openai_tool_call_server ~tool_name:"boundary_probe" ~tool_input:(`Assoc [])
          (fun ~sw ~net ~base_url ->
            let provider_cfg = Llm_provider.Provider_config.make
              ~kind:Llm_provider.Provider_config.OpenAI_compat
              ~model_id:"boundary-model" ~base_url ~api_key:"test-key"
              ~request_path:"/chat/completions" ~tool_stream:false () in
            let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"boundary-runtime"
              ~provider_cfg ~system_prompt:"Execute the local probe." ~tools:[tool] in
            let sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
              sink_stages := snapshot.stage :: !sink_stages;
              if fail_sink && snapshot.stage = Agent_core.Agent.After_tool_results_appended
              then Error "injected tool-boundary checkpoint failure"
              else Ok () in
            let config = {config with Runtime_agent.checkpoint_sink =
                (if with_sink then Some sink else None)} in
            Runtime_agent.run_blocks ~sw ~net ~config ~agent_ref:attempt_agent_ref
              ~cooperative_yield_probe:(fun boundary ->
                observed_boundary := Some boundary;
                Ok (Runtime_agent.Yield Runtime_agent.Durable_stimulus_waiting))
              ~execution_capture:(Runtime_agent.execution_capture config)
              [Agent_core.Types.Text "run probe"]
            |> Result.map_error Runtime_agent.run_failure_error)
      in
      check int "one actual provider call" 1 provider_calls;
      check int "one completed local tool" 1 !tool_calls;
      if fail_sink then (
        check bool "failed sink never reaches cooperative boundary" true
          (Option.is_none !observed_boundary);
        match result with
        | Error _ ->
          let agent = match !attempt_agent_ref with Some agent -> agent | None -> fail "failed producer lost its actual agent" in
          let sidecar = `Assoc ["original_task",`String "failed-boundary-task"] in
          let checkpoint = Masc.Keeper_turn_driver.For_testing.checkpoint_after_attempt
            ~session_id:"failed-boundary-session" ~working_context:sidecar (Some agent) |> Option.get in
          check string "failed producer retains admitted session identity" "failed-boundary-session" checkpoint.session_id;
          check bool "failed producer retains original working context" true (checkpoint.working_context=Some sidecar);
          check bool "completed tool result survives failed checkpoint persistence" true
            (List.exists (fun (message : Agent_core.Types.message) ->
              List.exists (function Agent_core.Types.ToolResult _ -> true | _ -> false) message.content) checkpoint.messages);
          check bool "failed spawn cannot reuse a prior attempt's installed agent" true
            (Masc.Keeper_turn_driver.For_testing.checkpoint_after_attempt ~agent_before_attempt:agent
              ~session_id:"wrong-next-session" (Some agent) = None);
          let fresh = Agent_core.Agent.clone agent in
          check bool "newly installed attempt owns its own checkpoint" true
            (Option.is_some (Masc.Keeper_turn_driver.For_testing.checkpoint_after_attempt
              ~agent_before_attempt:agent ~session_id:"next-owned-session" (Some fresh)))
        | Ok _ -> fail "failed checkpoint sink produced a resumable runtime result")
      else match result with
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok result ->
        (match result.cooperative_boundary, !observed_boundary, result.checkpoint with
         | Some actual, Some expected, Some checkpoint ->
           check int "exact yielded turn survives adapter" expected.turn actual.turn;
           check bool "exact SDK stage survives adapter" true
             (actual.checkpoint_stage = expected.checkpoint_stage);
           check int "boundary joins returned checkpoint turn" checkpoint.turn_count actual.turn;
           check bool "the tool-result stage is carried" true
             (actual.checkpoint_stage = Agent_core.Agent.After_tool_results_appended);
           check bool "sink presence remains distinct from boundary presence" with_sink
             (List.mem actual.checkpoint_stage !sink_stages)
         | _ -> fail "runtime dropped the actual yielded boundary or checkpoint"))
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, R2 and R3. The
   provider answers each request with one tool call and reports the next
   count of [prompt_tokens] ([None] reports no usage), then answers plainly.
   The probe is the one the attempt installs, over Agent Core's real order:
   AfterTurn records the count, the tool runs, then the boundary asks. *)
let with_counted_tool_call_server ~tool_name ~prompt_tokens f =
  let sw =
    match Eio_context.get_switch_opt () with
    | Some sw -> sw
    | None -> fail "test Eio switch missing"
  in
  let net =
    match Eio_context.get_net_opt () with
    | Some net -> net
    | None -> fail "test Eio net missing"
  in
  let provider_call_count = ref 0 in
  let usage = function
    | None -> []
    | Some count ->
      [ ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int count
            ; "completion_tokens", `Int 1
            ; "total_tokens", `Int (count + 1)
            ] )
      ]
  in
  let body ~index ~message ~finish_reason count =
    `Assoc
      ([ "id", `String (Printf.sprintf "rollover-response-%d" index)
       ; "object", `String "chat.completion"
       ; "created", `Int 0
       ; "model", `String "rollover-model"
       ; ( "choices"
         , `List
             [ `Assoc
                 [ "index", `Int 0
                 ; "message", message
                 ; "finish_reason", `String finish_reason
                 ] ] )
       ]
       @ usage count)
    |> Yojson.Safe.to_string
  in
  let tool_call index =
    `Assoc
      [ "role", `String "assistant"
      ; "content", `Null
      ; ( "tool_calls"
        , `List
            [ `Assoc
                [ "id", `String (Printf.sprintf "rollover-call-%d" index)
                ; "type", `String "function"
                ; ( "function"
                  , `Assoc [ "name", `String tool_name; "arguments", `String "{}" ] )
                ] ] )
      ]
  in
  let handler _conn _request request_body =
    ignore Eio.Buf_read.(of_flow ~max_size:max_int request_body |> take_all);
    let index = !provider_call_count in
    incr provider_call_count;
    let body =
      match List.nth_opt prompt_tokens index with
      | Some count -> body ~index ~message:(tool_call index) ~finish_reason:"tool_calls" count
      | None ->
        body ~index
          ~message:(`Assoc [ "role", `String "assistant"; "content", `String "done" ])
          ~finish_reason:"stop" (Some 1)
    in
    Cohttp_eio.Server.respond_string ~status:`OK ~body ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | _ -> fail "loopback rollover fixture did not expose a TCP port"
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let result = f ~sw ~net ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port) in
  result, !provider_call_count
;;

module Keeper_turn_continuity = Masc.Keeper_turn_continuity
module Keeper_turn_input_limit = Masc.Keeper_turn_input_limit
module Keeper_carried_range = Masc.Keeper_carried_range

let rollover_history =
  Keeper_turn_continuity.Keeper_history { trace_id = "rollover-trace"; continuity = Keeper_turn_continuity.No_read_end }
;;

let declared_window max_context () =
  Option.bind max_context (fun max_context ->
    Keeper_turn_input_limit.input_limit_of_provider_config
      (Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat
         ~model_id:"rollover-model" ~base_url:"http://127.0.0.1:1" ~max_context ()))
;;

(* The probe the attempt installs, over a watch the test drives as the
   attempt does: the opening request is composed ([opening_on_ledger] says
   whether it read a ledger), every AfterTurn tells the watch its count, then
   Agent Core runs the tools and asks at the boundary. *)
let rollover_probe ?(request_input = rollover_history)
      ?(past_input_limit = Keeper_turn_input_limit.Rolls_over)
      ?(continues = Masc.Keeper_turn_log_store.No_rolled_over_turn) ?(opening_on_ledger = true)
      ~max_context ~watch inner =
  Keeper_turn_input_limit.watch_invocation_started watch;
  Keeper_turn_input_limit.watch_composed watch ~opens_turn:true ~on_ledger:opening_on_ledger;
  Keeper_turn_input_limit.closing_at_input_limit ~keeper_name:"rollover-keeper" ~runtime_id:"rollover-runtime"
    ~request_input ~past_input_limit ~continues ~input_limit:(declared_window max_context) ~watch
    (Some inner)
;;

(* Runs one turn under the attempt's probe. Returns the run, the provider
   calls it made, and the ordinal of each provider turn AfterTurn saw. *)
let run_under_rollover_probe
      ?request_input
      ?past_input_limit
      ?continues
      ?opening_on_ledger
      ?(inner = fun (_ : Agent_core.Agent.Advanced.tool_boundary) -> Ok Runtime_agent.Continue)
      ~max_context
      ~prompt_tokens
      ()
  =
  let watch = Keeper_turn_input_limit.rollover_watch () in
  let answered_turns = ref [] in
  let tool =
    Agent_core.Tool.create ~name:"rollover_probe" ~description:"Return one local tool result"
      ~parameters:[]
      (fun _ -> Ok { content = "probe result"; content_blocks = None; _meta = None })
  in
  let result, provider_calls =
    with_counted_tool_call_server ~tool_name:"rollover_probe" ~prompt_tokens
      (fun ~sw ~net ~base_url ->
         let provider_cfg =
           Llm_provider.Provider_config.make
             ~kind:Llm_provider.Provider_config.OpenAI_compat
             ~model_id:"rollover-model" ~base_url ~api_key:"test-key"
             ~request_path:"/chat/completions" ~tool_stream:false ?max_context ()
         in
         let hooks =
           { Agent_core.Hooks.empty with
             after_turn =
               Some
                 (function
                   | Agent_core.Hooks.AfterTurn { turn; response; _ } ->
                     Keeper_turn_input_limit.watch_answered watch
                       ~input_tokens:
                         (Option.map
                            (fun (usage : Agent_core.Types.api_usage) -> usage.input_tokens)
                            response.Agent_core.Types.usage);
                     answered_turns := turn :: !answered_turns;
                     Agent_core.Hooks.Continue
                   | Agent_core.Hooks.AfterRestoredTurn _
                   | Agent_core.Hooks.BeforeTurn _
                   | Agent_core.Hooks.BeforeTurnParams _
                   | Agent_core.Hooks.PreToolUse _
                   | Agent_core.Hooks.PostToolUse _
                   | Agent_core.Hooks.PostToolUseFailure _
                   | Agent_core.Hooks.OnStop _
                   | Agent_core.Hooks.OnError _
                   | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
           }
         in
         let config =
           Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
             ~name:"rollover-runtime" ~provider_cfg ~system_prompt:"Run the probe."
             ~tools:[ tool ]
         in
         let config = { config with Runtime_agent.hooks = Some hooks } in
         let cooperative_yield_probe =
           rollover_probe ?request_input ?past_input_limit ?continues ?opening_on_ledger
             ~max_context ~watch inner
         in
         Runtime_agent.run_blocks ~sw ~net ~config ?cooperative_yield_probe
           ~execution_capture:(Runtime_agent.execution_capture config)
           [ Agent_core.Types.Text "run the probe" ]
         |> Result.map_error Runtime_agent.run_failure_error)
  in
  result, provider_calls, List.rev !answered_turns
;;

let stop_name (result : (Runtime_agent.run_result, Agent_core.Error.t) result) =
  match result with
  | Ok run -> Masc.Keeper_execution_receipt_types.stop_reason_to_string run.Runtime_agent.stop_reason
  | Error error -> "error: " ^ Agent_core.Error.to_string error
;;

let expect_rolled_over label ~provider_calls_expected ~peak (result, provider_calls, answered_turns) =
  check int (label ^ ": no request after the count passed the limit") provider_calls_expected
    provider_calls;
  match result, List.rev answered_turns with
  | Ok { Runtime_agent.stop_reason =
           Runtime_agent.Rolled_over
             { peak_tokens; input_limit; provider_turn_ordinal; turns_used = _ }
       ; checkpoint
       ; cooperative_boundary
       ; _
       }, last_answered :: _ ->
    check int (label ^ ": the count of the request the boundary follows") peak peak_tokens;
    check int (label ^ ": the declared limit") 400_000 input_limit;
    check int (label ^ ": the provider turn the run yielded at") last_answered provider_turn_ordinal;
    check bool (label ^ ": the rolled-over run keeps its checkpoint") true (Option.is_some checkpoint);
    check bool (label ^ ": the rollover is a cooperative boundary") true
      (Option.is_some cooperative_boundary)
  | Ok _, _ | Error _, _ -> failf "%s: the turn stopped as %s" label (stop_name result)
;;

let expect_completed label ~prompt_tokens (result, provider_calls, (_ : int list)) =
  check int (label ^ ": every tool call is answered") (List.length prompt_tokens + 1) provider_calls;
  match result with
  | Ok { Runtime_agent.stop_reason = Runtime_agent.Completed _; _ } -> ()
  | Ok _ | Error _ -> failf "%s: stopped as %s" label (stop_name result)
;;

let test_a_turn_past_the_input_limit_rolls_over_at_the_tool_boundary () =
  with_exec_fixture ~bind_eio_context:true "rollover_past_limit"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       (match declared_window (Some 400_000) () with
        | Some limit ->
          check int "the declared window is the input limit" 400_000
            (Llm_provider.Input_budget.to_int limit)
        | None -> fail "a declared 400,000 window resolves an input limit");
       expect_rolled_over "380,000 then 401,000" ~provider_calls_expected:2 ~peak:401_000
         (run_under_rollover_probe ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 380_000; Some 401_000 ] ()))
;;

let test_the_rollover_closes_nothing_it_cannot_count () =
  with_exec_fixture ~bind_eio_context:true "rollover_counts_only"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       let completes label ?request_input ?past_input_limit ~max_context prompt_tokens =
         expect_completed label ~prompt_tokens
           (run_under_rollover_probe ?request_input ?past_input_limit ~max_context ~prompt_tokens ())
       in
       completes "a count equal to the limit fits" ~max_context:(Some 400_000)
         [ Some 380_000; Some 400_000 ];
       completes "no usage, no rollover" ~max_context:(Some 400_000) [ Some 380_000; None ];
       completes "no declared window, no rollover" ~max_context:None
         [ Some 380_000; Some 401_000 ];
       completes "a completion review does not roll over"
         ~request_input:(Keeper_turn_continuity.Sessionless Masc.Keeper_request_source.Completion_review) ~max_context:(Some 400_000)
         [ Some 380_000; Some 401_000 ];
       (* A run with no lane continuation has no next turn to hand off to. *)
       completes "a run with no lane continuation does not roll over"
         ~past_input_limit:Keeper_turn_input_limit.Runs_to_size_refusal ~max_context:(Some 400_000)
         [ Some 380_000; Some 401_000 ])
;;

let test_a_deferred_result_at_the_same_boundary_stays_a_wait () =
  with_exec_fixture ~bind_eio_context:true "rollover_inner_first"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       let result, provider_calls, _ =
         run_under_rollover_probe
           ~inner:(fun _ -> Ok (Runtime_agent.Yield Runtime_agent.Durable_stimulus_waiting))
           ~max_context:(Some 400_000) ~prompt_tokens:[ Some 401_000 ] ()
       in
       check int "the wait stops at the first boundary" 1 provider_calls;
       match result with
       | Ok { Runtime_agent.stop_reason = Runtime_agent.Yielded_to_durable_stimulus _; _ } -> ()
       | Ok _ | Error _ ->
         failf "the deferred result at the limit stopped as %s" (stop_name result))
;;

(* R7 and D7. A turn that continues a rolled-over one does not roll over
   again when its opening request read a ledger and still passed the limit.
   Without a ledger at that request, or with an opening request under the
   limit, it rolls over as any turn does; so does a turn with no marker whose
   first request passes the limit. *)
let test_a_continuing_turn_rolls_over_again_only_when_the_size_signal_could_not_run () =
  with_exec_fixture ~bind_eio_context:true "rollover_continuation"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       let continues = Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn in
       expect_completed "opened on a ledger past the limit: no second rollover"
         ~prompt_tokens:[ Some 401_000; Some 402_000 ]
         (run_under_rollover_probe ~continues ~opening_on_ledger:true ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 401_000; Some 402_000 ] ());
       expect_rolled_over "opened on a ledger under the limit, then grew past it"
         ~provider_calls_expected:2 ~peak:401_000
         (run_under_rollover_probe ~continues ~opening_on_ledger:true ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 380_000; Some 401_000 ] ());
       expect_rolled_over "opened without a ledger past the limit" ~provider_calls_expected:1
         ~peak:401_000
         (run_under_rollover_probe ~continues ~opening_on_ledger:false ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 401_000 ] ());
       expect_rolled_over "no marker, first request past the limit" ~provider_calls_expected:1
         ~peak:401_000
         (run_under_rollover_probe ~max_context:(Some 400_000) ~prompt_tokens:[ Some 401_000 ] ()))
;;

(* A boundary an invocation reaches before an answer of its own follows a
   restored response: the count the watch held belongs to another
   invocation, and the boundary closes nothing. *)
let test_a_boundary_before_any_answer_of_its_invocation_closes_nothing () =
  let watch = Keeper_turn_input_limit.rollover_watch () in
  Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 401_000);
  match
    rollover_probe ~max_context:(Some 400_000) ~watch (fun _ -> Ok Runtime_agent.Continue)
  with
  | None -> fail "a heartbeat turn's probe was not wrapped"
  | Some probe ->
    (match
       probe
         { Agent_core.Agent.Advanced.turn = 1
         ; checkpoint_stage = Agent_core.Agent.After_tool_results_appended
         }
     with
     | Ok Runtime_agent.Continue -> ()
     | Ok (Runtime_agent.Yield _) -> fail "a restored response's boundary rolled the turn over"
     | Error error -> fail (Agent_core.Error.to_string error));
    Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 401_000);
    (match
       probe
         { Agent_core.Agent.Advanced.turn = 2
         ; checkpoint_stage = Agent_core.Agent.After_tool_results_appended
         }
     with
     | Ok (Runtime_agent.Yield (Runtime_agent.Input_limit_passed { peak_tokens = 401_000; _ })) ->
       ()
     | Ok (Runtime_agent.Yield _ | Runtime_agent.Continue) | Error _ ->
       fail "the invocation's own answer past the limit did not roll the turn over")
;;

(* #58097: mid-attempt failover onto a binding with a smaller declared context
   window must check the switched binding's input limit and must not let the
   initial runtime's ledger suppress rollover via R7. *)
let test_mid_attempt_failover_uses_active_binding_input_limit () =
  let watch = Keeper_turn_input_limit.rollover_watch () in
  let active_runtime = ref "wide-runtime" in
  let active_window = ref (Some 1_000_000) in
  Keeper_turn_input_limit.watch_invocation_started watch;
  Keeper_turn_input_limit.watch_composed watch ~opens_turn:true ~on_ledger:true;
  match
    Keeper_turn_input_limit.closing_at_input_limit
      ~keeper_name:"rollover-keeper"
      ~runtime_id:"wide-runtime"
      ~active_runtime_id:(fun () -> !active_runtime)
      ~request_input:rollover_history
      ~past_input_limit:Keeper_turn_input_limit.Rolls_over
      ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
      ~input_limit:(fun () -> declared_window !active_window ())
      ~watch
      (Some (fun _ -> Ok Runtime_agent.Continue))
  with
  | None -> fail "rollover probe was not wrapped"
  | Some probe ->
    let boundary =
      { Agent_core.Agent.Advanced.turn = 1
      ; checkpoint_stage = Agent_core.Agent.After_tool_results_appended
      }
    in
    Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 442_312);
    (match probe boundary with
     | Ok Runtime_agent.Continue -> ()
     | Ok (Runtime_agent.Yield _) -> fail "442,312 fits inside the initial 1,000,000 window"
     | Error error -> fail (Agent_core.Error.to_string error));
    active_runtime := "glm-runtime";
    active_window := Some 400_000;
    Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 442_312);
    (match probe { boundary with turn = 2 } with
     | Ok
         (Runtime_agent.Yield
            (Runtime_agent.Input_limit_passed
               { peak_tokens = 442_312; input_limit = 400_000 })) -> ()
     | Ok (Runtime_agent.Yield _ | Runtime_agent.Continue) | Error _ ->
       fail "switching mid-attempt onto a 400,000 binding must roll over at 442,312")
;;

(* #58097: a direct continuation resuming a closed checkpoint that rolled over
   on its first tool round sees the same [turn_boundary] on Turn 2, yet its
   opening request must still count as opening the turn so [past_max_context]
   shrinks the carried window and [watch_composed] arms R7. *)
let test_opens_turn_for_request_handles_equal_boundary_after_rollover () =
  let module Ledger = Masc.Keeper_model_input_ledger in
  let request : Ledger.request =
    { prefix_digest = "prefix"
    ; first_atom = 0
    ; atom_count = 3
    ; ends = Ledger.Carried_atoms { front_digest = "d0"; end_digest = "d2" }
    ; tail_bytes = 0
    ; turn_context = true
    ; turn_boundary = Some 2
    ; finished_turn = Ledger.Carried_whole
    ; demote_before = 0
    ; working_state = None
    }
  in
  let digest_at = function
    | 0 -> Some "d0"
    | 1 -> Some "d1"
    | 2 -> Some "d2"
    | _ -> None
  in
  let ledger =
    (Ledger.observe ~digest_at None request
       (Ledger.usage_of_counts ~input_tokens:442_312 ~cache_read_input_tokens:None))
      .Ledger.ledger
  in
  check bool "equal boundary without rollover does not open a turn" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.No_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:true ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "equal boundary opens the first request after a rollover" true
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:true ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "later composition in the same attempt does not reopen the turn" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:false ~turn_context:true ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "post-tool request without turn context does not open a turn" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:false ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "advanced boundary opens a turn without rollover marker" true
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.No_rolled_over_turn
       ~first_composition_in_attempt:false ~turn_context:true ~turn_boundary:(Some 3)
       (Some ledger));
  check bool "no ledger follows turn_context when true" true
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.No_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:true ~turn_boundary:(Some 2)
       None);
  check bool "no ledger follows turn_context when false" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:false ~turn_boundary:(Some 2)
       None)
;;

(* A Gate deferral parks the search and the turn keeps going: the model gets
   the deferred tool result and answers in the same turn. The parked call is
   replayed by the host once the approval resolves. *)
let test_deferred_web_search_keeps_the_turn_going () =
  with_exec_fixture
    ~bind_eio_context:true
    "deferred_web_search_yield"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let runtime_result, provider_call_count =
         with_openai_tool_call_server
           ~second_response:
             (Yojson.Safe.to_string
                (`Assoc
                    [ "id", `String "deferred-effect-followup"
                    ; "object", `String "chat.completion"
                    ; "created", `Int 0
                    ; "model", `String "deferred-effect-model"
                    ; ( "choices"
                      , `List
                          [ `Assoc
                              [ "index", `Int 0
                              ; ( "message"
                                , `Assoc
                                    [ "role", `String "assistant"
                                    ; ( "content"
                                      , `String "search parked; continuing" )
                                    ] )
                              ; "finish_reason", `String "stop"
                              ] ] )
                    ; ( "usage"
                      , `Assoc
                          [ "prompt_tokens", `Int 1
                          ; "completion_tokens", `Int 1
                          ; "total_tokens", `Int 2
                          ] )
                    ]))
           ~tool_name:"WebSearch"
           ~tool_input:
             (`Assoc [ "query", `String "hourly scheduled search" ])
         @@ fun ~sw ~net ~base_url ->
         let provider_cfg =
           Llm_provider.Provider_config.make
             ~kind:Llm_provider.Provider_config.OpenAI_compat
             ~model_id:"deferred-effect-model"
             ~base_url
             ~api_key:"test-key"
             ~request_path:"/chat/completions"
             ~tool_stream:false
             ()
         in
         let runtime_config =
           Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
             ~name:"deferred-effect-runtime"
             ~provider_cfg
             ~system_prompt:"Search for the requested tool."
             ~tools:bundle.tools
         in
         Runtime_agent.run_blocks
           ~sw
           ~net
           ~config:runtime_config
           ~cooperative_yield_probe:(fun _boundary ->
             Masc.Keeper_agent_run.terminal_effect_boundary_decision
               (bundle.terminal_effect_state ()))
           ~execution_capture:(Runtime_agent.execution_capture runtime_config)
           [ Agent_core.Types.Text "search for the tool" ]
         |> Result.map_error Runtime_agent.run_failure_error
       in
       check int
         "the turn continued past the parked effect"
         2
         provider_call_count;
       (match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [ { tool_name = "network_read"; _ } ] -> ()
        | Ok entries ->
          failf
            "deferred WebSearch produced %d unexpected approval rows"
            (List.length entries)
        | Error error ->
          fail
            (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       (match runtime_result with
        | Ok { Runtime_agent.stop_reason = Runtime_agent.Completed _; cooperative_boundary; _ } ->
          check bool "parked call does not invent a cooperative yield" true
            (Option.is_none cooperative_boundary)
        | Ok result ->
          failf
            "parked effect returned stop_reason=%s"
            (Masc.Keeper_execution_receipt_types.stop_reason_to_string
               result.Runtime_agent.stop_reason)
        | Error error ->
          failf
            "parked effect failed instead of continuing: %s"
            (Agent_core.Error.to_string error));
       match bundle.terminal_effect_state () with
       | Masc.Keeper_tools_agent_core.External_effect_deferred -> ()
       | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
         fail "Gate deferred effect became a generic tool defer"
       | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
         fail "deferred effect was not observed at the tool boundary"
       | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
         fail "deferred effect became terminal completion"
       | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
         fail "deferred effect became terminal failure")
;;

let suites =
  [ ( "turn boundaries"
    , [ test_case "SDK yield carries the exact checkpoint boundary" `Quick
        (test_cooperative_boundary_result ~with_sink:true ~fail_sink:false)
      ; test_case "in-memory SDK boundary does not imply a checkpoint sink" `Quick
        (test_cooperative_boundary_result ~with_sink:false ~fail_sink:false)
      ; test_case "failed checkpoint sink cannot publish a yielded boundary" `Quick
        (test_cooperative_boundary_result ~with_sink:true ~fail_sink:true)
      ; test_case "deferred WebSearch keeps the turn going" `Quick
        test_deferred_web_search_keeps_the_turn_going
      ; test_case "a turn past the input limit rolls over at the tool boundary" `Quick
        test_a_turn_past_the_input_limit_rolls_over_at_the_tool_boundary
      ; test_case "the rollover closes nothing it cannot count" `Quick
        test_the_rollover_closes_nothing_it_cannot_count
      ; test_case "a deferred result at the same boundary stays a wait" `Quick
        test_a_deferred_result_at_the_same_boundary_stays_a_wait
      ; test_case "a continuing turn rolls over again only when the size signal could not run" `Quick
        test_a_continuing_turn_rolls_over_again_only_when_the_size_signal_could_not_run
      ; test_case "a boundary before any answer of its invocation closes nothing" `Quick
        test_a_boundary_before_any_answer_of_its_invocation_closes_nothing
      ; test_case "mid-attempt failover uses the active binding input limit" `Quick
        test_mid_attempt_failover_uses_active_binding_input_limit
      ; test_case "opens_turn_for_request handles equal boundary after rollover" `Quick
        test_opens_turn_for_request_handles_equal_boundary_after_rollover
      ; test_case "memory calls in a mixed batch answer the model whatever they committed" `Quick
        test_memory_calls_in_a_mixed_batch_answer_the_model_whatever_they_committed
      ; test_case "a failed memory call never ends the turn" `Quick
        test_a_failed_memory_call_never_ends_the_turn
      ] )
  ]
