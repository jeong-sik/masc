open Masc
module AR = Task.Anti_rationalization
module V = Verifier_review_original
module O = Verifier_review_owner
module P = Lane_addon_request_progress
module X = Verifier_review_execution
module W = Verifier_review_worker
module A = Verification_authority_tools
module Walk_result = Verifier_review_walk_result

let get = function Ok value -> value | Error detail -> Alcotest.fail detail
let retained = function
  | Ok () -> ()
  | Error (O.Original_invalid detail | Identity_mismatch detail
    | Retain_store_unavailable detail | Already_retained detail) ->
    Alcotest.fail ("original retain failed: " ^ detail)
let owner = function
  | Ok value -> value
  | Error (O.Load_store_unavailable detail | Corrupt_original detail) ->
    Alcotest.fail ("original owner unavailable: " ^ detail)
  | Error O.Not_found -> Alcotest.fail "original owner not found"
let next_owner = function
  | Ok value -> value
  | Error (O.Load (O.Load_store_unavailable detail | O.Corrupt_original detail)) ->
    Alcotest.fail ("original owner unavailable: " ^ detail)
  | Error (O.Load O.Not_found) -> Alcotest.fail "original owner not found"
  | Error (O.Lookup_unavailable detail) -> Alcotest.fail ("lookup authority unavailable: " ^ detail)
  | Error O.Question_changed -> Alcotest.fail "the fixture question changed"
let verification_id = "vrf-journal-recovery"
let installation_id = "fixture.verifier"
let package_id = "fixture.review"
let model_id = "review-execution-fixture"

let fixture_lookup : V.lookup =
  { V.granted_root = AR.Producer_namespace {root="/declared/producer"}
  ; granted_tools = ["tool_read_file"]
  ; question_digest = String.make 64 'a'
  ; authority_digest = String.make 64 'b'
  }
let current_lookup () = Ok fixture_lookup

let make_original ?(lookup=fixture_lookup) () =
  V.prepare ~generator_runtime:None ~verification_id ~attempt:0
    ~question:{AR.completion_contract=None;required_evidence=[];evidence_posture=AR.Note_only;few_shot_block=""; confirmation = None}
    ~lookup
    {AR.task_title="T";task_description="D";completion_notes="N";agent_name="producer";
      task_id="task-001";evidence_refs=[];evidence_images=[]} |> get

let with_runtime f = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> Result.map_error Runtime_agent_execution_runtime.initialization_error_to_string |> get;
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  let previous = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous);
  let source = Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_native_streaming = false\n" model_id in
  Llm_provider.Model_catalog.of_toml_string ~source:"review-journal-test" source
    |> get |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models)));
  f env sw))

let store_of ~base_path = Lane_addon_store.create
  ~root:(Filename.concat (Common.masc_dir_from_base_path ~base_path) "lane-addons")

let load_attempt ~store =
  O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id |> owner

(* Retains the original under [base_path] and records its dispatch intent.
   [edit] stands for the build that prepared the original. *)
let retain_edited_original ~edit ~base_path =
  (* Original retention requires an existing owned parent as its authority
     anchor; the store creates only its own descendants. *)
  Unix.mkdir (Common.masc_dir_from_base_path ~base_path) 0o700;
  let store = store_of ~base_path in
  let original = edit (make_original ()) in
  O.retain ~store ~verification_id ~attempt:0 ~installation_id ~package_id original |> retained;
  let current = ref (load_attempt ~store) in
  current := O.advance ~store !current P.Dispatch_intended |> owner;
  store,original,current

let retain_original ~base_path = retain_edited_original ~edit:Fun.id ~base_path

let with_fixture ?(edit=Fun.id) f = with_runtime (fun env sw ->
  let base_path = Filename.temp_dir "verifier-journal-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let store,original,current = retain_edited_original ~edit ~base_path in
  f env sw base_path store original current)

let reply calls =
  `Assoc ["id",`String "fixture-response";"model",`String model_id;
    "choices",`List [`Assoc ["index",`Int 0;"message",`Assoc
      (["role",`String "assistant";"content",`String "review finished"] @
        if calls=[] then [] else ["tool_calls",`List calls]);
      "finish_reason",`String (if calls=[] then "stop" else "tool_calls")]];
    "usage",`Assoc ["prompt_tokens",`Int 1;"completion_tokens",`Int 1;"total_tokens",`Int 2]]
  |> Yojson.Safe.to_string

let call name id input = `Assoc ["id",`String id;"type",`String "function";
  "function",`Assoc ["name",`String name;
    "arguments",`String (Yojson.Safe.to_string input)]]
let tool_call id input = call "report_review_verdict" id input
let valid = `Assoc ["verdict",`String "APPROVE";"reason",`String "checked exact evidence"]

(* A read-only tool beside the report, for a review that reads before it
   reports. *)
let read_tool () =
  let schema = Agent_core.Types.tool_schema_of_input_schema ~name:"fixture_read"
    ~description:"Read one fixture"
    ~input_schema:(`Assoc ["type",`String "object";"properties",`Assoc
      ["path",`Assoc ["type",`String "string"]];"required",`List [`String "path"];
      "additionalProperties",`Bool false]) () |> get in
  Agent_core.Tool.of_schema schema (fun _ _ ->
    Ok {Agent_core.Types.content="fixture bytes";content_blocks=None;_meta=None})

(* Where a server shutdown interrupts the reviewer: while its provider request
   is open, before the report call of its first reply starts, while its report
   handler runs, on the provider request that follows a settled report, or
   before a report call of a later reply starts. *)
type cancel_point =
  | While_provider_answers
  | Before_report_starts
  | While_report_runs
  | While_lookup_runs
  | After_report_settles
  | Before_later_report_starts

(* Where the reviewer's process ends, leaving its journal without a terminal:
   on its first provider request, inside its report handler, inside a granted
   read-only lookup tool, inside an ungranted non-lookup tool, after the first
   of two reports one reply asked for has settled and before the second
   starts, or on the provider request that follows a settled report. *)
type process_end =
  | Before_any_report
  | Inside_the_report
  | Inside_the_lookup
  | Inside_ungranted_tool
  | Inside_ungranted_lookup
  | Between_two_reports
  | After_the_report
let lost_writer_exit = 87

(* The first provider reply carries [calls] and every later one [later_calls].
   [after_later_calls], when given, is the reply from the third request on.
   [refuse_from]: the provider refuses the request with this ordinal and every
   later one. [block_report]: the pre-execution gate refuses every tool call.
   [extra_tools]: read-only tools offered beside the report. [record]: how the
   attempt's owner records the execution; without it the fixture is the owner.
   [run_name]: the name the run has, when it is not the one the original gives. *)
let run_native ?(runtime_id=model_id) ?run_name ?(refuse_publication=false) ?record ?refuse_from ?(block_report=false)
    ?(later_calls=[]) ?after_later_calls ?(extra_tools=[]) ?process_end ?(on_result=fun _ -> ())
    ?(after_scope_ready=fun () -> ()) ?cancel_at
    env sw ~base_path ~store ~original ~current calls =
  let provider_calls = ref 0 and handler_calls = ref 0 and gate_calls = ref 0 in
  let cancel_ready,cancel_now = Eio.Promise.create () in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
    ~on_request_before_reply:(fun () ->
      incr provider_calls;
      match process_end with
      | Some Before_any_report -> Unix._exit lost_writer_exit
      | Some After_the_report when !provider_calls > 1 -> Unix._exit lost_writer_exit
      | Some
          ( Inside_the_report
          | Inside_the_lookup
          | Inside_ungranted_tool
          | Inside_ungranted_lookup
          | Between_two_reports
          | After_the_report )
      | None -> ())
    (Exact_output_fixture.Reply_with (fun _ _ ->
      match cancel_at with
      | Some While_provider_answers -> Eio.Promise.resolve cancel_now ();Eio.Fiber.await_cancel ()
      | Some After_report_settles when !provider_calls > 1 ->
        Eio.Promise.resolve cancel_now ();Eio.Fiber.await_cancel ()
      | Some
          ( Before_report_starts
          | While_report_runs
          | While_lookup_runs
          | After_report_settles
          | Before_later_report_starts )
      | None ->
        (match refuse_from with
         | Some ordinal when !provider_calls >= ordinal ->
           `Bad_request, {|{"error":{"message":"refused by the fixture","type":"invalid_request_error"}}|}
         | Some _ | None ->
           let reply_calls =
             if !provider_calls=1 then calls
             else match after_later_calls, !provider_calls with
               | Some later, ordinal when ordinal > 2 -> later
               | _ -> later_calls in
           `OK, reply reply_calls))) in
  let provider_cfg = Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
    ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" () in
  let state = ref AR.empty_verdict_call in
  let schema = Agent_core.Types.tool_schema_of_input_schema ~name:"report_review_verdict"
    ~description:"Report one completion verdict"
    ~input_schema:(`Assoc ["type",`String "object";"properties",`Assoc
      ["verdict",`Assoc ["type",`String "string"];"reason",`Assoc ["type",`String "string"]];
      "required",`List [`String "verdict";`String "reason"];"additionalProperties",`Bool false]) () |> get in
  let tool = Agent_core.Tool.of_schema schema (fun _ input ->
    incr handler_calls;
    (match process_end with
     | Some Inside_the_report -> Unix._exit lost_writer_exit
     | Some
         ( Before_any_report
         | Inside_the_lookup
         | Inside_ungranted_tool
         | Inside_ungranted_lookup
         | Between_two_reports
         | After_the_report )
     | None -> ());
    match cancel_at with
    | Some While_report_runs -> Eio.Promise.resolve cancel_now ();Eio.Fiber.await_cancel ()
    | Some
        ( While_provider_answers
        | Before_report_starts
        | While_lookup_runs
        | After_report_settles
        | Before_later_report_starts )
    | None ->
    let next,answer = AR.step_verdict_call !state input in
    state:=next;
    match answer with
    | AR.Verdict_recorded _ -> Ok {Agent_core.Types.content="recorded";content_blocks=None;_meta=None}
    | Verdict_refused {detail} | Verdict_already_recorded {detail} ->
      Error {Agent_core.Types.message=detail;recoverable=false;error_class=None}) in
  let interrupting_lookup name =
    let schema = Agent_core.Types.tool_schema_of_input_schema ~name
      ~description:"Read one path"
      ~input_schema:(`Assoc ["type",`String "object";"properties",`Assoc
        ["path",`Assoc ["type",`String "string"]];"required",`List [`String "path"];
        "additionalProperties",`Bool false]) () |> get in
    Agent_core.Tool.of_schema schema (fun _ _ ->
      (match process_end with
       | Some Inside_the_lookup when String.equal name "tool_read_file" ->
         Unix._exit lost_writer_exit
       | Some Inside_ungranted_tool when String.equal name "fixture_read" ->
         Unix._exit lost_writer_exit
       | Some Inside_ungranted_lookup when String.equal name "keeper_tasks_list" ->
         Unix._exit lost_writer_exit
       | Some
           ( Before_any_report
           | Inside_the_report
           | Inside_the_lookup
           | Inside_ungranted_tool
           | Inside_ungranted_lookup
           | Between_two_reports
           | After_the_report )
       | None -> ());
      match cancel_at with
      | Some While_lookup_runs when String.equal name "tool_read_file" ->
        Eio.Promise.resolve cancel_now ();Eio.Fiber.await_cancel ()
      | Some
          ( While_provider_answers
          | Before_report_starts
          | While_report_runs
          | While_lookup_runs
          | After_report_settles
          | Before_later_report_starts )
      | None ->
        Ok {Agent_core.Types.content="lookup bytes";content_blocks=None;_meta=None}) in
  let built_extra_tools =
    match process_end, cancel_at with
    | Some Inside_the_lookup, _
    | ( Some
          ( Before_any_report
          | Inside_the_report
          | Inside_ungranted_tool
          | Inside_ungranted_lookup
          | Between_two_reports
          | After_the_report )
      | None ), Some While_lookup_runs ->
      interrupting_lookup "tool_read_file" :: extra_tools
    | Some Inside_ungranted_tool,
      ( Some (While_provider_answers | Before_report_starts | While_report_runs | After_report_settles | Before_later_report_starts)
      | None ) ->
      interrupting_lookup "fixture_read" :: extra_tools
    | Some Inside_ungranted_lookup,
      ( Some (While_provider_answers | Before_report_starts | While_report_runs | After_report_settles | Before_later_report_starts)
      | None ) ->
      interrupting_lookup "keeper_tasks_list" :: extra_tools
    | ( Some (Before_any_report | Inside_the_report | Between_two_reports | After_the_report)
      | None ),
      ( Some (While_provider_answers | Before_report_starts | While_report_runs | After_report_settles | Before_later_report_starts)
      | None ) ->
      extra_tools in
  let run_name = match run_name with
    | Some name -> name
    | None -> X.keeper_name original |> get |> Keeper_id.Keeper_name.to_string in
  let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:run_name
    ~provider_cfg ~system_prompt:"Call the report tool." ~tools:(built_extra_tools @ [tool]) in
  (* The gate runs after a call's invocation is recorded and before its
     attempt, so a cancellation here leaves a report call that never started. *)
  let gate _ =
    incr gate_calls;
    match cancel_at with
    | Some Before_report_starts ->
      Eio.Promise.resolve cancel_now ();Eio.Fiber.await_cancel ()
    | Some Before_later_report_starts when !gate_calls > 1 ->
      Eio.Promise.resolve cancel_now ();Eio.Fiber.await_cancel ()
    | Some
        ( While_provider_answers
        | While_report_runs
        | While_lookup_runs
        | After_report_settles
        | Before_later_report_starts )
    | None ->
      if block_report then Agent_core.Hooks.Block "the fixture gate refuses the report"
      else Agent_core.Hooks.Continue in
  (* The post hook runs once its call's result is settled, and the next call
     of the same reply has no invocation yet. *)
  let after_settlement _ =
    (match process_end with
     | Some Between_two_reports -> Unix._exit lost_writer_exit
     | Some
         ( Before_any_report
         | Inside_the_report
         | Inside_the_lookup
         | Inside_ungranted_tool
         | Inside_ungranted_lookup
         | After_the_report )
     | None -> ());
    Agent_core.Hooks.Continue in
  let config = {config with hooks=Some {Agent_core.Hooks.empty with
    pre_tool_use=Some gate;post_tool_use=Some after_settlement}} in
  let journal,config = Keeper_request_execution.prepare ~first_message:0 ~base_path:(X.session_root ~base_path original |> get)
    ~keeper_name:run_name ~config
    ~on_scope_ready:(fun ~call_id ->
      if refuse_publication then Error "injected ownership publication failure"
      else (
        let execution = Types_core.Native_execution {call_id} in
        (match record with
         | Some record -> record ~execution |> get
         | None ->
           let fact=X.capture ~original ~runtime_id ~execution |> get in
           current:=O.advance ~store !current (P.Execution_observed (Waiting fact)) |> owner);
        after_scope_ready ();
        Ok ())) () |> get in
  let run () = Eio.Switch.run (fun run_sw ->
    Runtime_agent.run_blocks ~sw:run_sw ~net:env#net ~config
      ~execution_capture:(Runtime_agent.execution_capture config) [Agent_core.Types.Text "Review"]
    |> Result.map_error Runtime_agent.run_failure_error) in
  let result = match cancel_at with
    | None -> Some (run ())
    | Some
        ( While_provider_answers
        | Before_report_starts
        | While_report_runs
        | While_lookup_runs
        | After_report_settles
        | Before_later_report_starts ) ->
      Eio.Fiber.first (fun () -> Some (run ())) (fun () -> Eio.Promise.await cancel_ready;None) in
  on_result result;
  (* Discard the returned Agent result: only the original's durable references
     and a newly opened canonical journal are available to recovery. *)
  if refuse_publication then (match result with Some (Error _) -> ()
    | Some (Ok _) | None -> Alcotest.fail "unconfirmed ownership dispatched")
  else ignore result;
  ignore journal;
  !provider_calls,!handler_calls

(* Reads the attempt's records the way a later wake does. The producer is
   detached, so a result can only come from what the attempt retained. *)
let reread ~base_path ~store =
  let prepared = ref 0 in
  let outcome = W.run_attempt ~store ~verification_id ~attempt:0 ~installation_id ~package_id
    ~base_path ~prepare_authority:(fun () -> incr prepared;Error "producer VM is detached")
    ~prepare_notes:(fun _ -> "unreachable") ~provider_rest:(fun _ -> AR.No_stated_rest) () in
  Alcotest.(check int) "rereading prepares no producer access" 0 !prepared;
  outcome

let next_attempt ~store = O.next_attempt ~store ~verification_id ~installation_id ~package_id ~lookup:current_lookup |> next_owner

let expect_attempt_closed ~base_path ~store =
  match reread ~base_path ~store with
  | Error W.Attempt_closed -> ()
  | Ok _ -> Alcotest.fail "rereading answered from the attempt"
  | Error W.Original_not_found -> Alcotest.fail "rereading found no original"
  | Error W.Question_changed -> Alcotest.fail "rereading found another question"
  | Error (W.Authority_changed _) -> Alcotest.fail "rereading found a before-dispatch refusal"
  | Error (W.Original_corrupt detail | Authority_unavailable detail | Grants_mismatch detail
    | Execution_pending detail | Execution_repair_required detail | Persistence_unavailable detail) ->
    Alcotest.failf "rereading did not close the attempt: %s" detail

let execution_refusal ~store =
  match P.phase (O.progress (load_attempt ~store)) with
  | P.Rejected {P.stage=P.Execution;evidence} -> O.execution_refusal_of_json evidence |> get
  | _ -> Alcotest.fail "the attempt did not retain an execution refusal"

(* An attempt an earlier run left without a verdict is closed, and the wake that
   closed it has no answer from it. The refusal it keeps names the runtimes in
   [expected] for a retry. *)
let check_closed label expected ~base_path ~store =
  expect_attempt_closed ~base_path ~store;
  match execution_refusal ~store with
  | O.Reviewer_refusal {AR.verdict=None;gate=AR.Evaluator_unavailable;retryable_runtimes;_} ->
    Alcotest.(check (list string)) label expected retryable_runtimes
  | O.Reviewer_refusal _ | O.Operator_reconciled _ | O.No_reviewer_reached ->
    Alcotest.fail "the closed attempt kept another refusal"

let test_terminal_recovery_ignores_unavailable_producer () = with_fixture (fun env sw base_path store original current ->
  let first=run_native env sw ~base_path ~store ~original ~current [] in
  let second=run_native env sw ~base_path ~store ~original ~current [tool_call "verdict-1" valid] in
  Alcotest.(check (pair int int)) "first declared slot returned no verdict" (1,0) first;
  Alcotest.(check (pair int int)) "next slot settled one actual verdict" (2,1) second;
  let attempts = ref 0 in
  let recover () = W.run_attempt ~store ~verification_id ~attempt:0 ~installation_id ~package_id
    ~base_path ~prepare_authority:(fun () -> incr attempts;Error "producer VM is detached")
    ~prepare_notes:(fun _ -> "journal-backed recovered verdict") ~provider_rest:(fun _ -> AR.No_stated_rest) () in
  List.iter (fun () -> match recover () with
    | Ok (reviewed, {AR.verdict=Some (Approve "checked exact evidence");_}) ->
      Alcotest.(check bool) "recovery returns the original bound to this execution" true
        (Yojson.Safe.equal (V.to_json original) (V.to_json reviewed))
    | Ok _ | Error _ -> Alcotest.fail "exact original verdict did not recover") [();()];
  Alcotest.(check int) "recovery never prepares producer access or dispatches another model" 0 !attempts;
  match P.phase (O.progress (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id |> owner)) with
  | Judged _ -> () | _ -> Alcotest.fail "recovered verdict was not durably retained")

let test_owner_publication_precedes_provider () = with_fixture (fun env sw base_path store original current ->
  let counts=run_native ~refuse_publication:true env sw ~base_path ~store ~original ~current [tool_call "v" valid] in
  Alcotest.(check (pair int int)) "failed owner publication permits no provider or handler" (0,0) counts)

let test_invalid_report_is_not_a_verdict () = with_fixture (fun env sw base_path store original current ->
  let providers,handlers=run_native env sw ~base_path ~store ~original ~current
    [tool_call "invalid" (`Assoc ["reason",`String "missing verdict"])] in
  Alcotest.(check bool) "schema refusal was observed after a real provider response" true (providers>0);
  Alcotest.(check int) "schema rejection occurs before the handler" 0 handlers;
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Repair_required _ -> () | Awaiting | No_execution | No_verdict _ | Verdict _ -> Alcotest.fail "invalid report became a judgment")

let test_duplicate_report_cannot_recover () = with_fixture (fun env sw base_path store original current ->
  ignore (run_native env sw ~base_path ~store ~original ~current
    [tool_call "first" valid;tool_call "duplicate" valid]);
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Repair_required _ -> () | Awaiting | No_execution | No_verdict _ | Verdict _ -> Alcotest.fail "duplicate report supplied a verdict")

let test_cancelled_reviewer_without_report_retries_as_a_successor () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    ignore (run_native ~cancel_at:While_provider_answers env sw ~base_path ~store ~original ~current []));
  (match X.observe ~base_path ~original (O.progress !current) |> get with
   | No_verdict {first=runtime_id,Verifier_review_ending.Cancelled;later=[];cause=X.No_settled_report} ->
     Alcotest.(check string) "the cancelled execution is named by its runtime" model_id runtime_id
   | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
     Alcotest.fail "a settled cancellation without a report was not read as one ending without a verdict");
  check_closed "the refusal names the cancelled runtime" [model_id] ~base_path ~store;
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

(* The reviewer's reply asks for its report and the review is cancelled before
   that call starts: the journal holds a requested report and no settled one. *)
let test_reviewer_cancelled_before_its_report_starts_is_reviewed_again () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    Alcotest.(check (pair int int)) "the report was requested and its handler never ran" (1,0)
      (run_native ~cancel_at:Before_report_starts env sw ~base_path ~store ~original ~current
        [tool_call "unstarted-report" valid]));
  (match X.observe ~base_path ~original (O.progress !current) |> get with
   | No_verdict {first=runtime_id,Verifier_review_ending.Cancelled;later=[];cause=X.No_settled_report} ->
     Alcotest.(check string) "the cancelled execution is named by its runtime" model_id runtime_id
   | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
     Alcotest.fail "a requested report that never started was not read as an ending without a verdict");
  check_closed "the refusal names the cancelled runtime" [model_id] ~base_path ~store;
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

let test_reviewer_cancelled_inside_its_report_stays_a_repair () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    ignore (run_native ~cancel_at:While_report_runs env sw ~base_path ~store ~original ~current
      [tool_call "cancelled-report" valid]));
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Repair_required _ -> ()
  | Awaiting | No_execution | No_verdict _ | Verdict _ ->
    Alcotest.fail "a cancellation inside the report handler authorized a retry or a verdict")

let test_reviewer_cancelled_after_its_report_keeps_the_verdict () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    ignore (run_native ~cancel_at:After_report_settles env sw ~base_path ~store ~original ~current
      [tool_call "settled-report" valid]));
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Verdict {AR.verdict=Some (Approve reason);_} ->
    Alcotest.(check string) "the settled report is the verdict" "checked exact evidence" reason
  | Verdict _ | Awaiting | Repair_required _ | No_execution | No_verdict _ ->
    Alcotest.fail "a cancellation after the settled report lost its verdict")

(* The provider refuses the request that follows a settled report, so the run
   ends as a failure. The handler had already recorded the verdict. *)
let test_reviewer_failing_after_its_report_keeps_the_verdict () = with_fixture (fun env sw base_path store original current ->
  let providers,handlers=run_native ~refuse_from:2 env sw ~base_path ~store ~original ~current
    ~on_result:(function
      | Some (Error _) -> ()
      | Some (Ok _) | None -> Alcotest.fail "the run did not end as a failure")
    [tool_call "settled-report" valid] in
  Alcotest.(check int) "the report handler ran once" 1 handlers;
  Alcotest.(check int) "the provider refused the request after the report" 2 providers;
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Verdict {AR.verdict=Some (Approve reason);_} ->
    Alcotest.(check string) "the settled report is the verdict" "checked exact evidence" reason
  | Verdict _ | Awaiting | Repair_required _ | No_execution | No_verdict _ ->
    Alcotest.fail "a failure after the settled report lost its verdict")

(* The reviewer reports, and its next reply asks to report again. The review
   is cancelled before that second call starts, so the journal holds one
   settled report beside a report call that never ran. *)
let test_report_beside_one_that_never_started_is_not_a_verdict () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    Alcotest.(check (pair int int)) "the second report was requested and its handler never ran" (2,1)
      (run_native ~cancel_at:Before_later_report_starts ~later_calls:[tool_call "second-report" valid]
        env sw ~base_path ~store ~original ~current [tool_call "first-report" valid]));
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Repair_required _ -> ()
  | Awaiting | No_execution | No_verdict _ | Verdict _ ->
    Alcotest.fail "a report beside a second, never started report supplied a verdict or a retry")

(* The first slot asked for its report and was cut before that call started, so
   the walk asked the next slot, which reported. *)
let test_report_that_never_started_leaves_a_later_slots_verdict () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    Alcotest.(check (pair int int)) "the first slot's report was requested and never ran" (1,0)
      (run_native ~cancel_at:Before_report_starts env sw ~base_path ~store ~original ~current
        [tool_call "unstarted-report" valid]));
  Alcotest.(check (pair int int)) "the next slot settled its report" (2,1)
    (run_native env sw ~base_path ~store ~original ~current [tool_call "settled-report" valid]);
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Verdict {AR.verdict=Some (Approve reason);_} ->
    Alcotest.(check string) "the settled report is the verdict" "checked exact evidence" reason
  | Verdict _ | Awaiting | Repair_required _ | No_execution | No_verdict _ ->
    Alcotest.fail "a report that never started hid the next slot's verdict")

let test_report_refused_by_the_gate_is_not_a_verdict () = with_fixture (fun env sw base_path store original current ->
  let providers,handlers=run_native ~block_report:true env sw ~base_path ~store ~original ~current
    [tool_call "refused-report" valid] in
  Alcotest.(check bool) "the provider asked for the report" true (providers>0);
  Alcotest.(check int) "the gate kept the report from its handler" 0 handlers;
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Repair_required _ -> ()
  | Awaiting | No_execution | No_verdict _ | Verdict _ ->
    Alcotest.fail "a report the gate refused supplied a verdict or a retry")

let test_reports_from_two_executions_cannot_recover () = with_fixture (fun env sw base_path store original current ->
  List.iter (fun id ->
    Alcotest.(check (pair int int)) "each execution settled one report" (2,1)
      (run_native env sw ~base_path ~store ~original ~current [tool_call id valid])) ["first";"second"];
  match X.observe ~base_path ~original (O.progress !current) |> get with
  | Repair_required _ -> ()
  | Awaiting | No_execution | No_verdict _ | Verdict _ ->
    Alcotest.fail "one report from each of two executions supplied a verdict or a retry")

let lost_writer_flag = "--reviewer-process-ends"
let process_ends =
  [ Before_any_report
  ; Inside_the_report
  ; Inside_the_lookup
  ; Inside_ungranted_tool
  ; Inside_ungranted_lookup
  ; Between_two_reports
  ; After_the_report
  ]
let process_end_label = function
  | Before_any_report -> "before-any-report"
  | Inside_the_report -> "inside-the-report"
  | Inside_the_lookup -> "inside-the-lookup"
  | Inside_ungranted_tool -> "inside-ungranted-tool"
  | Inside_ungranted_lookup -> "inside-ungranted-lookup"
  | Between_two_reports -> "between-two-reports"
  | After_the_report -> "after-the-report"

(* Runs in a separate process: retains the original, starts its reviewer, and
   ends at [process_end]. *)
let lost_writer_child process_end base_path = with_runtime (fun env sw ->
  let store,original,current = retain_original ~base_path in
  let calls = match process_end with
    | Before_any_report -> []
    | Inside_the_report | After_the_report -> [tool_call "report" valid]
    | Inside_the_lookup ->
      [call "tool_read_file" "lookup-1" (`Assoc ["path",`String "evidence/run.log"])]
    | Inside_ungranted_tool ->
      [call "fixture_read" "ungranted-1" (`Assoc ["path",`String "evidence/run.log"])]
    | Inside_ungranted_lookup ->
      [call "keeper_tasks_list" "ungranted-lookup-1" (`Assoc ["path",`String "evidence/run.log"])]
    | Between_two_reports -> [tool_call "first-report" valid;tool_call "second-report" valid] in
  ignore (run_native ~process_end env sw ~base_path ~store ~original ~current calls);
  (* Reached only when the fixture did not end the process. *)
  exit 1)

(* Starts a reviewer in another process, waits for that process to end at
   [process_end], and reads what its attempt retained. *)
let after_reviewer_process_ends process_end f = with_runtime (fun env sw ->
  let base_path = Filename.temp_dir "verifier-journal-lost-writer-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  (* Spawn rather than fork the multithreaded Eio runtime. *)
  let child = Eio.Process.spawn ~sw env#process_mgr
    [Sys.executable_name;lost_writer_flag;process_end_label process_end;base_path] in
  (match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
      (fun () -> Eio.Process.await child) with
   | `Exited code -> Alcotest.(check int) "the reviewer process ended where the fixture ends it" lost_writer_exit code
   | `Signaled signal -> Alcotest.failf "the reviewer process died from signal %d" signal);
  let store = store_of ~base_path in
  let saved = load_attempt ~store in
  f ~base_path ~store (X.observe ~base_path ~original:(O.original saved) (O.progress saved) |> get))

let test_reviewer_process_ending_before_any_report_ends_without_a_verdict () =
  after_reviewer_process_ends Before_any_report (fun ~base_path:_ ~store:_ -> function
    | X.No_verdict {first=runtime_id,Verifier_review_ending.Owner_lost;later=[];cause=X.No_settled_report} ->
      Alcotest.(check string) "the lost execution is named by its runtime" model_id runtime_id
    | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
      Alcotest.fail "a journal whose writer is gone was not read as an ending without a verdict")

(* The attempt is recorded before the handler runs, so the journal shows a
   report whose outcome nobody knows. *)
let test_reviewer_process_ending_inside_its_report_stays_a_repair () =
  after_reviewer_process_ends Inside_the_report (fun ~base_path:_ ~store:_ -> function
    | X.Repair_required _ -> ()
    | Awaiting | No_execution | No_verdict _ | Verdict _ ->
      Alcotest.fail "a report whose handler was running when its process ended authorized a retry or a verdict")

(* One reply asked for two reports. The first settled; the second has no
   invocation, because an invocation is opened only when its tool is about to
   run. The recorded reply still shows that the reviewer asked twice. *)
let test_reviewer_process_ending_between_two_reports_is_not_a_verdict () =
  after_reviewer_process_ends Between_two_reports (fun ~base_path:_ ~store:_ -> function
    | X.Repair_required _ -> ()
    | Awaiting | No_execution | No_verdict _ | Verdict _ ->
      Alcotest.fail "the first of two requested reports supplied a verdict or a retry")

let test_reviewer_process_ending_after_its_report_keeps_the_verdict () =
  after_reviewer_process_ends After_the_report (fun ~base_path:_ ~store:_ -> function
    | X.Verdict {AR.verdict=Some (Approve reason);_} ->
      Alcotest.(check string) "the settled report is the verdict" "checked exact evidence" reason
    | Verdict _ | Awaiting | Repair_required _ | No_execution | No_verdict _ ->
      Alcotest.fail "the end of the process after the settled report lost its verdict")

(* The provider refuses the only request, so the run ends as a failure and no
   report call exists. *)
let fail_without_report ?runtime_id env sw ~base_path ~store ~original ~current =
  Alcotest.(check (pair int int)) "the provider refused the only request and no report ran" (1,0)
    (run_native ?runtime_id ~refuse_from:1 env sw ~base_path ~store ~original ~current [])

(* The result a retained walk leaves once one candidate's outcome is unknown. *)
let unknown_outcome_result = {AR.verdict=None;evaluator_runtime=model_id;generator_runtime=None;
  evaluator_execution=None;gate=AR.Evaluator_unavailable;
  fallback_reason=Some "one reviewer's outcome is unknown";retryable_runtimes=[];model_absent_runtimes=[]}

(* [candidates]: runtime, certainty, error category and typed failure of each
   candidate the walk reported, in order. *)
let record_walk ?(result=unknown_outcome_result) ?(replies_without_report=[]) ~store ~current candidates =
  current := O.advance ~store !current (P.Execution_observed (Outcome_unknown
    (Walk_result.to_json ~replies_without_report ~result:(O.result_to_json result)
      ~candidates:(List.map (fun (runtime_id,certainty,error_category,failure) ->
        {Walk_result.runtime_id;certainty;error_category;failure}) candidates)))) |> owner

let record_official_session ~store ~original ~current =
  let session = X.capture ~original ~runtime_id:model_id ~execution:Types_core.Official_session |> get in
  current := O.advance ~store !current (P.Execution_observed (Waiting session)) |> owner

let record_walk_result ~store ~current failure =
  record_walk ~store ~current [model_id,AR.Outcome_unknown,"api",failure]

let check_stays_a_repair label ~base_path ~store =
  (match reread ~base_path ~store with
   | Error (W.Execution_repair_required _) -> ()
   | Ok _ | Error _ -> Alcotest.fail label);
  (match P.phase (O.progress (load_attempt ~store)) with
   | Dispatch_pending _ -> ()
   | _ -> Alcotest.fail "the repair changed what the attempt retained");
  Alcotest.(check int) "the frontier stays on the pending attempt" 0 (next_attempt ~store)

let test_unknown_candidate_that_reviews_again_opens_the_next_attempt () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk_result ~store ~current AR.Reviews_again;
  check_closed "the candidate that reviews again is named" [model_id] ~base_path ~store;
  (match P.phase (O.progress (load_attempt ~store)) with
   | P.Rejected {P.stage=P.Execution;evidence=`Assoc fields} ->
     (match List.assoc_opt "observations" fields with
      | Some (`List [observation]) ->
        (match Verifier_review_ending.of_observation observation with
         | Some (runtime_id,Verifier_review_ending.Failed) ->
           Alcotest.(check string) "the refusal keeps the runtime of the ended execution" model_id runtime_id
         | Some (_,(Succeeded | Cancelled | Owner_lost | Unrecorded)) | None ->
           Alcotest.fail "the refusal does not keep how the execution ended")
      | Some _ | None -> Alcotest.fail "the refusal does not hold one observation per execution")
   | _ -> Alcotest.fail "the attempt did not retain an execution refusal");
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

let unknown_candidate_names_no_retry failure () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk_result ~store ~current failure;
  (* The second reading meets the refusal the first one kept. *)
  List.iter (fun () -> check_closed "no runtime is named for a retry" [] ~base_path ~store) [();()];
  Alcotest.(check int) "the next wake asks again as the next attempt" 1 (next_attempt ~store))

let test_unknown_candidate_left_to_the_producer_names_no_retry =
  unknown_candidate_names_no_retry AR.Producer_must_act
let test_unknown_candidate_whose_model_is_absent_names_no_retry =
  unknown_candidate_names_no_retry AR.Model_absent

(* The shape a walk leaves when its first slot was refused for a time and its
   second ended unknown: both dispatched, so each has its own execution. The
   refusal then holds the first slot's definite refusal beside how each
   execution ended, and the owner walk reads it back. *)
let test_definite_refusal_before_the_unknown_candidate_is_reviewed_again () = with_fixture (fun env sw base_path store original current ->
  let first_slot = "first-slot-runtime" in
  fail_without_report ~runtime_id:first_slot env sw ~base_path ~store ~original ~current;
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk ~store ~current
    [first_slot,AR.Definite_refusal,"rate_limit",AR.Reviews_again;
     model_id,AR.Outcome_unknown,"api",AR.Producer_must_act];
  check_closed "only the slot that reviews again is named" [first_slot] ~base_path ~store;
  (match P.phase (O.progress (load_attempt ~store)) with
   | P.Rejected {P.stage=P.Execution;evidence=`Assoc fields} ->
     (match List.assoc_opt "observations" fields with
      | Some (`List observations) ->
        Alcotest.(check int) "the definite refusal, then how each of the two executions ended" 3
          (List.length observations)
      | Some _ | None -> Alcotest.fail "the refusal holds no observations")
   | _ -> Alcotest.fail "the attempt did not retain an execution refusal");
  Alcotest.(check int) "the owner walk reads the refusal and opens the next attempt" 1 (next_attempt ~store))

(* A candidate refused before dispatch has no execution; its observation alone
   carries it into the refusal. *)
let test_candidate_refused_before_dispatch_is_reviewed_again () = with_fixture (fun env sw base_path store original current ->
  let never_dispatched = "never-dispatched-runtime" in
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk ~store ~current
    [never_dispatched,AR.Before_dispatch,"capacity",AR.Reviews_again;
     model_id,AR.Outcome_unknown,"api",AR.Producer_must_act];
  check_closed "the candidate refused before dispatch is named" [never_dispatched] ~base_path ~store;
  Alcotest.(check int) "the owner walk reads the refusal and opens the next attempt" 1 (next_attempt ~store))

(* An execution is recorded before its request is sent, so the candidate that
   recorded none sent nothing. Its typed failure decides, as for any other. *)
let test_unknown_candidate_without_an_execution_is_read_by_its_failure () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk ~store ~current
    [model_id,AR.Definite_refusal,"api",AR.Producer_must_act;
     "unrecorded-runtime",AR.Outcome_unknown,"internal",AR.Reviews_again];
  check_closed "the candidate that reviews again is named" ["unrecorded-runtime"] ~base_path ~store;
  Alcotest.(check int) "the owner walk reads the refusal and opens the next attempt" 1 (next_attempt ~store))

(* A slot that answered without a report is serving, so it is a retry although
   the slot after it left the walk with an unknown outcome and no retry of its
   own. The first slot is a native execution, then an official client's session. *)
let test_answer_without_a_report_before_an_unknown_candidate_is_named () =
  let exercise answer = with_fixture (fun env sw base_path store original current ->
    answer env sw ~base_path ~store ~original ~current;
    record_walk ~store ~current ~replies_without_report:[model_id]
      ["unknown-runtime",AR.Outcome_unknown,"api",AR.Producer_must_act];
    check_closed "the slot that answered is named" [model_id] ~base_path ~store;
    Alcotest.(check int) "the owner walk reads the refusal and opens the next attempt" 1 (next_attempt ~store)) in
  exercise (fun env sw ~base_path ~store ~original ~current ->
    ignore (run_native env sw ~base_path ~store ~original ~current []));
  exercise (fun _ _ ~base_path:_ ~store ~original ~current -> record_official_session ~store ~original ~current)

let test_ending_without_reply_does_not_establish_a_retry () =
  let exercise ~legacy answer = with_fixture (fun env sw base_path store original current ->
    answer env sw ~base_path ~store ~original ~current;
    if legacy then (
      let row = `Assoc ["schema",`String "verifier_review_unknown/v2";
        "candidate_failures",`List [
          `Assoc ["runtime_id",`String "other";"certainty",`String "outcome_unknown";
                  "error_category",`String "api";"failure",`String "producer_must_act"]];
        "result",O.result_to_json unknown_outcome_result] in
      current := O.advance ~store !current (P.Execution_observed (Outcome_unknown row)) |> owner)
    else record_walk ~store ~current ["other",AR.Dispatch_unobserved,"api",AR.Producer_must_act];
    check_closed "an ending without a reply does not name a serving slot" [] ~base_path ~store)
  in
  List.iter (fun legacy ->
    exercise ~legacy (fun env sw ~base_path ~store ~original ~current ->
      ignore (run_native env sw ~base_path ~store ~original ~current []));
    exercise ~legacy (fun _ _ ~base_path:_ ~store ~original ~current ->
      record_official_session ~store ~original ~current))
    [true;false]

let test_invalid_retained_reply_is_not_a_retry () =
  with_fixture (fun _ _ base_path store original current ->
    record_official_session ~store ~original ~current;
    record_walk ~store ~current ~replies_without_report:[" "]
      ["other",AR.Outcome_unknown,"api",AR.Producer_must_act];
    check_stays_a_repair "an invalid reply cannot identify a retry" ~base_path ~store)

(* An official client's session keeps no journal, and it reports only to the
   walk that ran it. A walk that was cut leaves nothing to read and nothing that
   can still report. *)
let test_cut_official_session_is_reviewed_again () = with_fixture (fun _ _ base_path store original current ->
  record_official_session ~store ~original ~current;
  (match X.observe ~base_path ~original (O.progress !current) |> get with
   | No_verdict {first=runtime_id,Verifier_review_ending.Unrecorded;later=[];cause=X.No_settled_report} ->
     Alcotest.(check string) "the ended session is named by its runtime" model_id runtime_id
   | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
     Alcotest.fail "a cut official session was not read as an ending without a verdict");
  check_closed "the session's runtime is named" [model_id] ~base_path ~store;
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

(* The run ended after it recorded the dispatch and before any reviewer's
   execution. A run that was cancelled marks that; a process that ended does
   not. *)
let test_attempt_without_an_execution_asked_no_reviewer () =
  List.iter (fun cancelled -> with_fixture (fun _ _ base_path store original current ->
    if cancelled then
      current := O.advance ~store !current (P.Execution_observed (Outcome_unknown Walk_result.cancelled)) |> owner;
    (match X.observe ~base_path ~original (O.progress !current) |> get with
     | No_execution -> ()
     | Awaiting | Repair_required _ | No_verdict _ | Verdict _ ->
       Alcotest.fail "an attempt that recorded no execution was read as one that did");
    (match W.diagnose_pending ~base_path !current with
     | W.Pending_no_verdict -> ()
     | Pending_awaiting | Pending_observation_unavailable _ | Pending_repair_required _ | Pending_verdict ->
       Alcotest.fail "an attempt that asked no reviewer was left to the operator");
    expect_attempt_closed ~base_path ~store;
    (match execution_refusal ~store with
     | O.No_reviewer_reached -> ()
     | O.Reviewer_refusal _ | O.Operator_reconciled _ ->
       Alcotest.fail "the closed attempt names a reviewer it never reached");
    Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))) [false;true]

let test_walk_result_that_already_names_a_retry_stays_a_repair () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk ~result:{unknown_outcome_result with AR.retryable_runtimes=[model_id]} ~store ~current
    [model_id,AR.Outcome_unknown,"api",AR.Reviews_again];
  check_stays_a_repair "a walk result an unknown outcome cannot leave chose a retry" ~base_path ~store)

let test_two_walk_results_stay_a_repair () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk_result ~store ~current AR.Reviews_again;
  record_walk_result ~store ~current AR.Producer_must_act;
  check_stays_a_repair "two walk results chose a retry" ~base_path ~store)

let test_cancellation_after_the_walk_result_does_not_hide_it () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  record_walk_result ~store ~current AR.Producer_must_act;
  current := O.advance ~store !current (P.Execution_observed (Outcome_unknown Walk_result.cancelled)) |> owner;
  check_closed "the walk's typed failure still decides" [] ~base_path ~store)

(* The observation a walk wrote before it retained each candidate's failure. *)
let test_unknown_outcome_without_candidate_failures_stays_a_repair () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  current := O.advance ~store !current (P.Execution_observed (Outcome_unknown
    (`Assoc ["schema",`String "verifier_review_unknown/v1";
      "result",O.result_to_json unknown_outcome_result]))) |> owner;
  check_stays_a_repair "an observation without candidate failures chose a retry" ~base_path ~store)

let first_slot = "first-native-slot"
let second_slot = "second-native-slot"

(* A worker's review over two native slots, each call with its own journal. The
   provider sends [first_calls] and refuses from request [refuse_from] on, which
   ends the first slot's journal; the walk is told that its reply was lost. The
   second slot reports a verdict. Returns what the worker answered and the slots
   it asked, in order. *)
let review_by_native_slots ~refuse_from ~first_calls = with_runtime (fun env sw ->
  let base_path = Filename.temp_dir "verifier-native-slots-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  Masc_test_deps.with_workspace base_path (fun () ->
    Unix.mkdir (Common.masc_dir_from_base_path ~base_path) 0o700;
    let store = store_of ~base_path in
    let {AR.task_id;agent_name=producer;_} = V.review_request (make_original ()) in
    let authority = A.create_task_review ~config:(Workspace_core.default_config base_path)
      ~verification_id ~task_id ~producer
      ~evidence_access:(Workspace_verification_store.Evidence_available
        {request={id=verification_id;task_id;worker=producer;created_at=1.};items=[]})
      |> Result.map_error Keeper_sandbox_remote_lane.unavailable_text |> get in
    let original = make_original ~lookup:(V.lookup_of_authority authority) () in
    O.retain ~store ~verification_id ~attempt:0 ~installation_id ~package_id original |> retained;
    let asked = ref [] in
    let previous = Atomic.get AR.run_llm_reviewer_fn in
    let previous_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
    Eio.Switch.on_release sw (fun () ->
      Atomic.set AR.run_llm_reviewer_fn previous;
      Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn previous_slots);
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Ok [first_slot,Types_core.Catalog_slot;second_slot,Types_core.Catalog_slot]);
    Atomic.set AR.run_llm_reviewer_fn (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime:runtime_id
        ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_
        ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error () ->
      asked := runtime_id :: !asked;
      let record = match execution_owner with
        | Some owner -> owner.AR.on_execution_ready ~runtime_id
        | None -> Alcotest.fail "the worker's walk lost its execution owner" in
      let run ?refuse_from calls = ignore (run_native ~runtime_id ~record ?refuse_from env sw
        ~base_path ~store ~original ~current:(ref (load_attempt ~store)) calls) in
      if String.equal runtime_id first_slot then (
        run ~refuse_from first_calls;
        let error = Agent_core.Error.Api (Agent_core.Error.Retry.NetworkError
          {message="the reply was lost";kind=Llm_provider.Http_error.End_of_file}) in
        on_runtime_attempt_error ~runtime_id ~attempt:0
          ~dispatch:Runtime_attempt_dispatch.Dispatched error;
        Error error)
      else (
        run [tool_call "second-slot-report" valid];
        Ok {AR.selected_runtime_id=runtime_id;evaluator_execution=None;
          verdict=Some (AR.Approve "checked exact evidence")}));
    let answer = W.run_attempt ~store ~verification_id ~attempt:0 ~installation_id ~package_id
      ~base_path ~prepare_authority:(fun () -> Ok authority) ~prepare_notes:(fun _ -> "reviewed by a native slot")
      ~provider_rest:(fun _ -> AR.No_stated_rest) () in
    Result.map snd answer, List.rev !asked))

let test_native_slot_that_ended_without_a_report_hands_over () =
  let answer,asked = review_by_native_slots ~refuse_from:1 ~first_calls:[] in
  Alcotest.(check (list string)) "one attempt asks both slots" [first_slot;second_slot] asked;
  match answer with
  | Ok {AR.verdict=Some (Approve _);evaluator_runtime;_} ->
    Alcotest.(check string) "the next slot gives the verdict" second_slot evaluator_runtime
  | Ok _ | Error _ -> Alcotest.fail "the next slot did not answer the review"

(* The first slot's report was refused, and its reply was lost before it could
   report again. A record that holds a report is read before anyone else is
   asked. *)
let test_native_slot_that_left_a_report_stops_the_walk () =
  let answer,asked = review_by_native_slots ~refuse_from:2
    ~first_calls:[tool_call "report-without-reason" (`Assoc ["verdict",`String "REJECT";"reason",`String ""])] in
  Alcotest.(check (list string)) "no other slot is asked" [first_slot] asked;
  match answer with
  | Error (W.Execution_repair_required _) -> ()
  | Ok _ | Error _ -> Alcotest.fail "the report the first slot left was not read"

(* No walk result was retained: the walk was cut after the execution ended. *)
let test_cut_walk_whose_execution_failed_is_reviewed_again () = with_fixture (fun env sw base_path store original current ->
  fail_without_report env sw ~base_path ~store ~original ~current;
  check_closed "the ended execution's runtime is named" [model_id] ~base_path ~store;
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

let test_cut_walk_whose_reviewer_replied_without_a_report_is_reviewed_again () = with_fixture (fun env sw base_path store original current ->
  Alcotest.(check (pair int int)) "the reviewer replied once and called no report" (1,0)
    (run_native env sw ~base_path ~store ~original ~current []);
  (match X.observe ~base_path ~original (O.progress !current) |> get with
   | No_verdict {first=_,Verifier_review_ending.Succeeded;later=[];cause=X.No_settled_report} -> ()
   | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
     Alcotest.fail "a reply without a report was not read as a success without a verdict");
  check_closed "the ended execution's runtime is named" [model_id] ~base_path ~store;
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

let test_reviewer_process_ending_before_any_report_is_reviewed_again () =
  after_reviewer_process_ends Before_any_report (fun ~base_path ~store _ ->
    check_closed "the lost execution's runtime is named" [model_id] ~base_path ~store;
    Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store))

let test_unreadable_execution_refusal_is_an_error () =
  let unknown_ending = `Assoc [
    "schema",`String "verifier_review_refusal/v1";"certainty",`String "definite";
    "observations",`List [`Assoc ["fact",`String "ended_without_verdict";
      "runtime_id",`String model_id;"ending",`String "unheard-of"]];
    "result",O.result_to_json {unknown_outcome_result with AR.retryable_runtimes=[model_id]}] in
  let reached_reviewer = match O.no_reviewer_reached with
    | `Assoc fields -> `Assoc (fields @ ["runtime_id",`String model_id])
    | _ -> Alcotest.fail "the evidence of an attempt that reached no reviewer is not an object" in
  List.iter (fun evidence -> with_fixture (fun _ _ _ store _ current ->
    current := O.advance ~store !current (P.Refused {P.stage=P.Execution;evidence}) |> owner;
    match O.next_attempt ~store ~verification_id ~installation_id ~package_id ~lookup:current_lookup with
    | Error (O.Load (O.Corrupt_original _)) -> ()
    | Ok _ | Error (O.Load (O.Load_store_unavailable _ | O.Not_found) | O.Lookup_unavailable _ | O.Question_changed) ->
      Alcotest.fail "a refusal that cannot be read chose a frontier")) [unknown_ending;reached_reviewer]

let test_reference_bindings_are_strict () = with_fixture (fun _ _ base_path _ original current ->
  let fact=X.capture ~original ~runtime_id:model_id ~execution:(Types_core.Native_execution {call_id="fixture-call"}) |> get in
  let variants=match fact with
    | `Assoc fields ->
      [ `Assoc (("unexpected",`Bool true)::fields)
      ; `Assoc (("schema",`String "unknown")::List.remove_assoc "schema" fields)
      ; `Assoc (("original_digest",`String (String.make 64 '0'))::List.remove_assoc "original_digest" fields)
      ; `Assoc (("runtime_id",`String "other-runtime")::fields) ]
    | _ -> Alcotest.fail "capture must be an object" in
  List.iter (fun invalid ->
    match P.append (O.progress !current) (P.Execution_observed (Waiting invalid)) with
    | Error _ -> ()
    | Ok progress ->
      match X.observe ~base_path ~original progress with
      | Error _ -> () | Ok _ -> Alcotest.fail "invalid execution binding was accepted") variants)

let test_corrupt_reference_binding_diagnoses_repair_required () =
  with_fixture (fun _ _ base_path store original current ->
    let fact =
      X.capture ~original ~runtime_id:model_id
        ~execution:(Types_core.Native_execution { call_id = "fixture-call" })
      |> get
    in
    let invalid =
      match fact with
      | `Assoc fields ->
        `Assoc (("schema", `String "unknown") :: List.remove_assoc "schema" fields)
      | _ -> Alcotest.fail "capture must be an object"
    in
    current := O.advance ~store !current (P.Execution_observed (Waiting invalid)) |> owner;
    (match X.observe ~base_path ~original (O.progress !current) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "X.observe must still reject invalid execution bindings");
    (match W.diagnose_pending ~base_path !current with
     | W.Pending_repair_required _ -> ()
     | Pending_observation_unavailable detail ->
       Alcotest.failf
         "corrupt reference binding was misclassified as transient unavailability: %s"
         detail
     | Pending_awaiting | Pending_no_verdict | Pending_verdict ->
       Alcotest.fail "corrupt reference binding did not diagnose as repair required");
    match reread ~base_path ~store with
    | Error (W.Execution_repair_required _) -> ()
    | Error (W.Persistence_unavailable detail) ->
      Alcotest.failf
        "corrupt reference binding returned Persistence_unavailable instead of Execution_repair_required: %s"
        detail
    | Ok _ | Error _ ->
      Alcotest.fail "corrupt reference binding did not return Execution_repair_required")

let test_pending_cannot_change_its_physical_workspace () = with_fixture (fun _ _ base_path store _ _ ->
  let touched=ref false in
  match W.run_attempt ~store ~verification_id ~attempt:0 ~installation_id ~package_id
    ~base_path:(Filename.concat base_path "another-workspace")
    ~prepare_authority:(fun () -> touched:=true;Error "unavailable")
    ~prepare_notes:(fun _ -> "unreachable") ~provider_rest:(fun _ -> AR.No_stated_rest) () with
  | Error (W.Grants_mismatch _) -> Alcotest.(check bool) "foreign workspace is refused before lookup preparation" false !touched
  | Ok _ | Error _ -> Alcotest.fail "pending original accepted another physical workspace")

let test_earlier_open_call_prevents_later_verdict_recovery () = with_fixture (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    let ready,signal=Eio.Promise.create () in
    let release,unblock=Eio.Promise.create () in
    let finished,complete=Eio.Promise.create () in
    let released=ref false in
    let release_original () = if not !released then (
      released:=true;Eio.Promise.resolve unblock ()) in
    Eio.Fiber.fork ~sw (fun () ->
      ignore (run_native ~after_scope_ready:(fun () ->
        Eio.Promise.resolve signal ();Eio.Promise.await release)
        env sw ~base_path ~store ~original ~current []);
      Eio.Promise.resolve complete ());
    (* The scope-ready barrier may protect publication from cancellation.
       Always release the fixture's artificial wait before switch teardown. *)
    Fun.protect ~finally:release_original (fun () ->
      Eio.Promise.await ready;
      ignore (run_native env sw ~base_path ~store ~original ~current [tool_call "later" valid]);
      (match X.observe ~base_path ~original (O.progress !current) |> get with
       | Awaiting -> () | Repair_required _ | No_execution | No_verdict _ | Verdict _ ->
         Alcotest.fail "later verdict bypassed the original still-open call");
      release_original ();Eio.Promise.await finished)))

(* A report answers the answer format its original asked for. An original
   prepared by a build whose format differed reads no report its run left. *)
let earlier_format = "Answer with the report format of an earlier build."
let with_earlier_format original =
  match V.to_json original with
  | `Assoc fields -> V.of_json (`Assoc (List.map (fun (key,value) ->
      if String.equal key "output_contract" then key,`String earlier_format else key,value) fields)) |> get
  | _ -> Alcotest.fail "original fixture is not an object"

let test_report_under_an_earlier_answer_format_is_not_read () =
  with_fixture ~edit:with_earlier_format (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    let _,handlers = run_native ~cancel_at:After_report_settles env sw ~base_path ~store ~original ~current
      [tool_call "settled-report" valid] in
    Alcotest.(check int) "the reviewer settled its report" 1 handlers);
  (match X.observe ~base_path ~original (O.progress !current) |> get with
   | No_verdict {first=runtime_id,Verifier_review_ending.Cancelled;later=[];cause=X.Answer_format_moved} ->
     Alcotest.(check string) "the ended execution is named by its runtime" model_id runtime_id
   | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
     Alcotest.fail "a report under an earlier answer format was read, or its cause was not named");
  check_closed "the refusal names the runtime that ran" [model_id] ~base_path ~store;
  Alcotest.(check int) "the owner walk opens the next attempt" 1 (next_attempt ~store);
  let next = O.load_for_destination ~store ~verification_id ~attempt:1 ~installation_id ~package_id |> owner in
  Alcotest.(check string) "the next attempt asks for the current answer format"
    (V.canonical_output_contract ()) (V.output_contract next))

let test_open_call_under_an_earlier_answer_format_is_awaited () =
  with_fixture ~edit:with_earlier_format (fun env sw base_path store original current ->
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
    let ready,signal=Eio.Promise.create () in
    let release,unblock=Eio.Promise.create () in
    let finished,complete=Eio.Promise.create () in
    let released=ref false in
    let release_call () = if not !released then (released:=true;Eio.Promise.resolve unblock ()) in
    Eio.Fiber.fork ~sw (fun () ->
      ignore (run_native ~after_scope_ready:(fun () ->
        Eio.Promise.resolve signal ();Eio.Promise.await release)
        env sw ~base_path ~store ~original ~current [tool_call "open-report" valid]);
      Eio.Promise.resolve complete ());
    Fun.protect ~finally:release_call (fun () ->
      Eio.Promise.await ready;
      (match X.observe ~base_path ~original (O.progress !current) |> get with
       | Awaiting -> ()
       | Repair_required _ | No_execution | No_verdict _ | Verdict _ ->
         Alcotest.fail "an open call under an earlier answer format was not awaited");
      release_call ();Eio.Promise.await finished)))

let test_repair_under_an_earlier_answer_format_stays_a_repair () =
  with_fixture ~edit:with_earlier_format (fun env sw base_path store original current ->
    Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
      ignore (run_native ~cancel_at:While_report_runs env sw ~base_path ~store ~original ~current
        [tool_call "cancelled-report" valid]));
    match X.observe ~base_path ~original (O.progress !current) |> get with
    | Repair_required _ -> ()
    | Awaiting | No_execution | No_verdict _ | Verdict _ ->
      Alcotest.fail "an unsettled report under an earlier answer format authorized a retry")

(* What the review read before it reported is read back from the execution's
   journal: the read, then the report. The verdict's record lists the read and
   leaves the report out. *)
let test_settled_calls_carry_what_the_review_read () =
  with_fixture (fun env sw base_path store original current ->
    (match Verification_evidence_reads.of_attempt ~base_path ~original (O.progress !current) with
     | Unavailable "historical original has no durable execution locator" -> ()
     | Reads _ | Unavailable _ -> Alcotest.fail "an attempt without an execution has no reads to list");
    ignore (run_native ~extra_tools:[read_tool ()] ~after_later_calls:[]
      ~later_calls:[tool_call "verdict-1" valid] env sw ~base_path ~store ~original ~current
      [call "fixture_read" "read-1" (`Assoc ["path",`String "evidence/run.log"])]);
    (match X.observe ~base_path ~original (O.progress !current) with
     | Ok (Verdict _) -> ()
     | Ok (No_execution | No_verdict _) -> Alcotest.fail "the reading review settled no verdict"
     | Ok Awaiting -> Alcotest.fail "a finished review is awaited"
     | Ok (Repair_required detail) | Error detail -> Alcotest.fail detail);
    (match X.settled_calls ~base_path ~original (O.progress !current) with
     | Ok { X.journaled = [[read; report]]; unjournaled = 0 } ->
       Alcotest.(check string) "the review read before it reported" "fixture_read" read.tool_name;
       Alcotest.(check bool) "the read succeeded" true (X.succeeded read);
       Alcotest.(check string) "the report is a settled call too" "report_review_verdict" report.tool_name
     | Ok calls ->
       Alcotest.failf "one execution with two calls was expected, not %d executions"
         (List.length calls.X.journaled)
     | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "the verdict lists the read and leaves the report out" true
      (Yojson.Safe.equal
         (Verification_evidence_reads.to_yojson
            (Verification_evidence_reads.of_attempt ~base_path ~original (O.progress !current)))
         (`Assoc
            [ "reads",
              `List [`Assoc ["kind",`String "other";"tool",`String "fixture_read";
                             "input",`Assoc ["path",`String "evidence/run.log"];"succeeded",`Bool true]]
            ; "record",`Int 0;"live",`Int 0;"other",`Int 1;"unjournaled",`Int 0 ])))

(* A build that named its reviews by the whole digest, longer than a Keeper
   name is, left records and journals under those names. *)
let test_a_review_is_read_under_the_name_its_run_had () =
  with_fixture (fun env sw base_path store original current ->
    let run_name = "completion-review-" ^ (V.digest original |> get) in
    let record ~execution =
      let fact = match X.capture ~original ~runtime_id:model_id ~execution |> get with
        | `Assoc fields ->
          `Assoc (("keeper_name",`String run_name)::List.remove_assoc "keeper_name" fields)
        | _ -> Alcotest.fail "capture must be an object" in
      current := O.advance ~store !current (P.Execution_observed (Waiting fact)) |> owner;
      Ok () in
    Alcotest.(check (pair int int)) "the review settled one report" (2,1)
      (run_native ~run_name ~record env sw ~base_path ~store ~original ~current [tool_call "verdict-1" valid]);
    match X.observe ~base_path ~original (O.progress !current) with
    | Ok (Verdict {AR.verdict=Some (Approve "checked exact evidence");_}) -> ()
    | Ok (Repair_required detail) | Error detail -> Alcotest.fail detail
    | Ok (Verdict _ | Awaiting | No_execution | No_verdict _) ->
      Alcotest.fail "the review's settled verdict was not read")

(* An official client's session keeps no call journal. The verdict counts
   that execution and lists nothing for it. A journaled execution of the same
   attempt is still listed. *)
let test_an_official_session_is_counted_and_not_listed () =
  with_fixture (fun env sw base_path store original current ->
    let official =
      X.capture ~original ~runtime_id:model_id ~execution:Types_core.Official_session |> get in
    current:=O.advance ~store !current (P.Execution_observed (Waiting official)) |> owner;
    Alcotest.(check bool) "a review run by a session alone lists nothing and counts one" true
      (Yojson.Safe.equal
         (Verification_evidence_reads.to_yojson
            (Verification_evidence_reads.of_attempt ~base_path ~original (O.progress !current)))
         (`Assoc [ "reads",`List [];"record",`Int 0;"live",`Int 0;"other",`Int 0;"unjournaled",`Int 1 ]));
    ignore (run_native ~extra_tools:[read_tool ()] ~after_later_calls:[]
      ~later_calls:[tool_call "verdict-1" valid] env sw ~base_path ~store ~original ~current
      [call "fixture_read" "read-1" (`Assoc ["path",`String "evidence/run.log"])]);
    (match X.settled_calls ~base_path ~original (O.progress !current) with
     | Ok { X.journaled = [[read; _]]; unjournaled = 1 } ->
       Alcotest.(check string) "the journaled execution's read is still listed" "fixture_read" read.tool_name
     | Ok calls ->
       Alcotest.failf "one journaled execution beside the session was expected, not %d"
         (List.length calls.X.journaled)
     | Error detail -> Alcotest.fail detail))

(* Issue #58498: a hard exit inside a granted read-only lookup tool leaves no
   mutating effect and no verdict report; restart observation settles the dead
   attempt without manual repair and opens attempt 1 automatically. *)
let test_reviewer_process_ending_inside_granted_lookup_is_reviewed_again () =
  after_reviewer_process_ends Inside_the_lookup (fun ~base_path ~store observation ->
    (match observation with
     | X.No_verdict {first=runtime_id,Verifier_review_ending.Owner_lost;later=[];cause=X.No_settled_report} ->
       Alcotest.(check string) "the lost lookup execution names its runtime" model_id runtime_id
     | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
       Alcotest.fail "hard exit inside a granted read-only lookup tool was not read as an ending without a verdict");
    check_closed "the lost lookup runtime reviews again" [model_id] ~base_path ~store;
    Alcotest.(check int) "the owner walk opens attempt 1" 1 (next_attempt ~store))

let test_reviewer_cancelled_inside_granted_lookup_is_reviewed_again () =
  with_fixture (fun env sw base_path store original current ->
    Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
      ignore
        (run_native ~cancel_at:While_lookup_runs env sw ~base_path ~store ~original ~current
           [call "tool_read_file" "lookup-cancel" (`Assoc ["path",`String "evidence/run.log"])]));
    (match X.observe ~base_path ~original (O.progress !current) |> get with
     | X.No_verdict {first=runtime_id,Verifier_review_ending.Cancelled;later=[];cause=X.No_settled_report} ->
       Alcotest.(check string) "the cancelled lookup execution names its runtime" model_id runtime_id
     | No_verdict _ | Awaiting | Repair_required _ | No_execution | Verdict _ ->
       Alcotest.fail "cancellation inside a granted read-only lookup tool stayed a repair");
    check_closed "the cancelled lookup runtime reviews again" [model_id] ~base_path ~store;
    Alcotest.(check int) "the owner walk opens attempt 1" 1 (next_attempt ~store))

(* Negative control: an unsettled tool outside the original's granted read-only
   lookup surface still fails closed to [Repair_required]. *)
let test_reviewer_process_ending_inside_ungranted_tool_stays_a_repair () =
  after_reviewer_process_ends Inside_ungranted_tool (fun ~base_path ~store observation ->
    (match observation with
     | X.Repair_required detail ->
       Alcotest.(check string) "unsettled effect detail preserved"
         "original execution has an unsettled effect" detail
     | Awaiting | No_execution | No_verdict _ | Verdict _ ->
       Alcotest.fail "hard exit inside an ungranted tool bypassed repair");
    check_stays_a_repair "ungranted unsettled tool authorized a retry" ~base_path ~store)

(* Negative control: a tool that IS in [Verification_authority_tools.of_tool_name]
   but was NOT granted to this original still fails closed to [Repair_required]. *)
let test_reviewer_process_ending_inside_ungranted_declared_lookup_stays_a_repair () =
  Alcotest.(check bool) "keeper_tasks_list is in the declared lookup vocabulary" true
    (Option.is_some (Verification_authority_tools.of_tool_name "keeper_tasks_list"));
  Alcotest.(check bool) "keeper_tasks_list is not granted to the fixture original" false
    (List.mem "keeper_tasks_list" fixture_lookup.V.granted_tools);
  after_reviewer_process_ends Inside_ungranted_lookup (fun ~base_path ~store observation ->
    (match observation with
     | X.Repair_required detail ->
       Alcotest.(check string) "ungranted declared lookup stays a repair"
         "original execution has an unsettled effect" detail
     | Awaiting | No_execution | No_verdict _ | Verdict _ ->
       Alcotest.fail "hard exit inside an ungranted declared lookup bypassed repair");
    check_stays_a_repair "ungranted declared lookup authorized a retry" ~base_path ~store)

(* Multi-reference scanning and observer unavailability separation:
   1. A missing locator or official session recorded BEFORE a live native
      execution must not short-circuit [observe]; [Awaiting] still wins.
   2. When the observer filesystem capability is unavailable, [observe]
      returns [Error] and [diagnose_pending] returns
      [Pending_observation_unavailable], never [Pending_repair_required]. *)
let test_multi_reference_live_call_wins_and_unavailable_is_not_repair () =
  with_fixture (fun env sw base_path store original current ->
    Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
      let missing_ref =
        X.capture ~original ~runtime_id:"missing-first"
          ~execution:(Types_core.Native_execution { call_id = "missing-locator-call" })
        |> get
      in
      let official_ref =
        X.capture ~original ~runtime_id:"official-first"
          ~execution:Types_core.Official_session
        |> get
      in
      current := O.advance ~store !current (P.Execution_observed (Waiting missing_ref)) |> owner;
      current := O.advance ~store !current (P.Execution_observed (Waiting official_ref)) |> owner;
      let ready, signal = Eio.Promise.create () in
      let release, unblock = Eio.Promise.create () in
      let finished, complete = Eio.Promise.create () in
      let released = ref false in
      let release_live () =
        if not !released then (
          released := true;
          Eio.Promise.resolve unblock ())
      in
      Eio.Fiber.fork ~sw (fun () ->
        ignore
          (run_native
             ~after_scope_ready:(fun () ->
               Eio.Promise.resolve signal ();
               Eio.Promise.await release)
             env sw ~base_path ~store ~original ~current []);
        Eio.Promise.resolve complete ());
      Fun.protect ~finally:release_live (fun () ->
        Eio.Promise.await ready;
        (match X.observe ~base_path ~original (O.progress !current) with
         | Ok X.Awaiting -> ()
         | Ok (Repair_required _ | No_execution | No_verdict _ | Verdict _) | Error _ ->
           Alcotest.fail "earlier missing/official reference hid a later live native execution");
        Fun.protect
          ~finally:(fun () -> Fs_compat.set_fs env#fs)
          (fun () ->
            Fs_compat.clear_fs ();
            (match X.observe ~base_path ~original (O.progress !current) with
             | Error _ -> ()
             | Ok (Awaiting | Repair_required _ | No_execution | No_verdict _ | Verdict _) ->
               Alcotest.fail "unavailable filesystem observer returned an authoritative observation");
            (match W.diagnose_pending ~base_path !current with
             | W.Pending_observation_unavailable _ -> ()
             | Pending_awaiting | Pending_repair_required _ | Pending_no_verdict | Pending_verdict ->
               Alcotest.fail "unavailable filesystem observer was misclassified as repair or live"));
        release_live ();
        Eio.Promise.await finished)))

(* [Completion_authority_agent.reconcile_verification_original_r] must refuse
   live native executions ([Pending_awaiting]) and settled verdicts
   ([Pending_verdict]), and close clean ended attempts ([Pending_no_verdict]). *)
let test_reconcile_closes_only_an_attempt_that_can_no_longer_answer () =
  let host_installation = "masc.completion-authority" in
  let host_package = "masc.completion-authority.review" in
  let with_host_awaiting f =
    with_runtime (fun env sw ->
      let base_path = Filename.temp_dir "verifier-reconcile-guard-" "" in
      Eio.Switch.on_release sw (fun () ->
        Fs_compat.remove_tree base_path;
        Config_dir_resolver.reset ());
      Masc_test_deps.with_workspace base_path (fun () ->
        let config = Workspace_core.default_config base_path in
        ignore (Workspace_core.init config ~agent_name:None);
        ignore (Masc_test_deps.add_task config ~title:"T" ~description:"D" ~priority:1);
        let backlog = Workspace_backlog.read_backlog_r config |> get in
        Workspace_core.write_backlog
          config
          { backlog with
            tasks =
              List.map
                (fun (task : Masc_domain.task) ->
                   { task with
                     task_status =
                       Masc_domain.AwaitingVerification
                         { assignee = "producer"
                         ; started_at = "2026-12-13T00:00:00Z"
                         ; submitted_at = "2026-12-13T00:01:00Z"
                         ; verification_id
                         }
                   })
                backlog.tasks
          };
        let version = (Workspace_backlog.read_backlog_r config |> get).version in
        let store = store_of ~base_path in
        let original = make_original () in
        O.retain ~store ~verification_id ~attempt:0
          ~installation_id:host_installation ~package_id:host_package original
        |> retained;
        let loaded =
          O.load_retained ~store ~verification_id ~attempt:0
            ~installation_id:host_installation ~package_id:host_package
          |> owner
        in
        let current = ref (O.advance ~store loaded P.Dispatch_intended |> owner) in
        f env sw config version base_path store original current))
  in
  let reconcile config version =
    Completion_authority_agent.reconcile_verification_original_r
      config
      ~operator_actor:"operator"
      ~task_id:"task-001"
      ~expected_assignee:"producer"
      ~expected_version:version
      ~expected_verification_id:verification_id
      ~reason:"the review stopped without a verdict"
      ()
  in
  let expect_refused ~label config version =
    match reconcile config version with
    | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
    | Ok _ -> Alcotest.fail (label ^ " was unexpectedly reconciled")
    | Error err ->
      Alcotest.failf "%s returned unexpected error: %s" label
        (Masc_domain.masc_error_to_string err)
  in
  (* 1. Live open native execution ([Pending_awaiting]). *)
  with_host_awaiting (fun env sw config version base_path store original current ->
    Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
      let ready, signal = Eio.Promise.create () in
      let release, unblock = Eio.Promise.create () in
      let finished, complete = Eio.Promise.create () in
      let released = ref false in
      let release_live () =
        if not !released then (
          released := true;
          Eio.Promise.resolve unblock ())
      in
      Eio.Fiber.fork ~sw (fun () ->
        ignore
          (run_native
             ~after_scope_ready:(fun () ->
               Eio.Promise.resolve signal ();
               Eio.Promise.await release)
             env sw ~base_path ~store ~original ~current []);
        Eio.Promise.resolve complete ());
      Fun.protect ~finally:release_live (fun () ->
        Eio.Promise.await ready;
        expect_refused ~label:"Pending_awaiting" config version;
        release_live ();
        Eio.Promise.await finished)));
  (* 2. Ended native execution with settled verdict ([Pending_verdict]). *)
  with_host_awaiting (fun env sw config version base_path store original current ->
    ignore (run_native env sw ~base_path ~store ~original ~current [tool_call "settled-v" valid]);
    expect_refused ~label:"Pending_verdict" config version);
  (* 3. Ended native execution without unsettled effects or verdict
     ([Pending_no_verdict]). Nothing can answer this attempt any more, so the
     operator may close it before the daemon looks again. *)
  with_host_awaiting (fun env sw config version base_path store original current ->
    ignore (run_native env sw ~base_path ~store ~original ~current []);
    (match reconcile config version with
     | Ok report -> Alcotest.(check int) "the operator closes the ended attempt" 0 report.reconciled_attempt
     | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
    Alcotest.(check int) "the next attempt asks" 1
      (O.next_attempt ~store ~verification_id ~installation_id:host_installation
         ~package_id:host_package ~lookup:current_lookup |> next_owner))

(* When a hard exit genuinely cuts inside [report_review_verdict], automatic
   observation stays [Repair_required], and explicit operator reconciliation
   closes attempt 0 with recorded provenance so attempt 1 opens cleanly. *)
let test_operator_reconciliation_settles_unsettled_report_and_opens_next_attempt () =
  after_reviewer_process_ends Inside_the_report (fun ~base_path ~store observation ->
    (match observation with
     | X.Repair_required detail ->
       Alcotest.(check string) "unsettled report requires repair"
         "original execution has an unsettled effect" detail
     | Awaiting | No_execution | No_verdict _ | Verdict _ ->
       Alcotest.fail "unsettled report did not require repair");
    let saved = load_attempt ~store in
    let repair_detail =
      match W.diagnose_pending ~base_path saved with
      | W.Pending_repair_required detail -> detail
      | Pending_awaiting | Pending_observation_unavailable _ | Pending_no_verdict | Pending_verdict ->
        Alcotest.fail "diagnose_pending did not classify unsettled report as repair required"
    in
    let reconciliation : O.operator_reconciliation =
      { operator_actor = "operator"
      ; reason = "hard exit 124 cut the report handler"
      ; repair_detail
      ; reconciled_at = 1734080000.0
      }
    in
    let result : AR.review_result =
      { verdict = None
      ; evaluator_runtime = model_id
      ; generator_runtime = None
      ; evaluator_execution = None
      ; gate = AR.Evaluator_unavailable
      ; fallback_reason = Some "operator reconciled dead report attempt"
      ; retryable_runtimes = []
      ; model_absent_runtimes = []
      }
    in
    Alcotest.(check bool) "write-side validation rejects blank repair_detail" true
      (Result.is_error
         (O.operator_reconciliation_to_json { reconciliation with repair_detail = "   " } ~result));
    Alcotest.(check bool) "write-side validation rejects non-finite timestamp" true
      (Result.is_error
         (O.operator_reconciliation_to_json { reconciliation with reconciled_at = Float.nan } ~result));
    let evidence = O.operator_reconciliation_to_json reconciliation ~result |> get in
    ignore (O.advance ~store saved (P.Refused { P.stage = P.Execution; evidence }) |> owner);
    let closed = load_attempt ~store in
    (match P.phase (O.progress closed) with
     | P.Rejected { stage = P.Execution; evidence } ->
       (match O.execution_refusal_of_json evidence |> get with
        | O.Operator_reconciled (decoded, _) ->
          Alcotest.(check string) "operator actor preserved" "operator" decoded.operator_actor;
          Alcotest.(check string) "repair detail preserved" repair_detail decoded.repair_detail
        | O.Reviewer_refusal _ | O.No_reviewer_reached ->
          Alcotest.fail "operator reconciliation decoded as another refusal")
     | P.Rejected { stage = P.Before_dispatch; _ }
     | P.Captured | P.Admission_wait _ | P.Dispatch_pending _ | P.Judged _
     | P.Committing _ | P.Commit_unknown _ | P.Finished _ | P.Conflicted _
     | P.Subdividing _ | P.Subdivided _ ->
       Alcotest.fail "operator reconciliation did not close attempt 0");
    expect_attempt_closed ~base_path ~store;
    Alcotest.(check int) "the owner walk opens attempt 1 after operator reconciliation"
      1 (next_attempt ~store))

let () =
  let prompts=Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts" in
  Prompt_registry.set_markdown_dir prompts;Prompt_registry.load_prompts_from_directory prompts;
  let child_end = match Array.to_list Sys.argv with
    | [_;flag;label;base_path] when String.equal flag lost_writer_flag ->
      List.find_opt (fun process_end -> String.equal (process_end_label process_end) label) process_ends
      |> Option.map (fun process_end -> process_end,base_path)
    | _ -> None in
  match child_end with
  | Some (process_end,base_path) -> lost_writer_child process_end base_path
  | None ->
  Alcotest.run "original verifier journals" ["recovery",[
    Alcotest.test_case "terminal original recovers with producer detached" `Quick test_terminal_recovery_ignores_unavailable_producer;
    Alcotest.test_case "owner publication is a pre-effect barrier" `Quick test_owner_publication_precedes_provider;
    Alcotest.test_case "schema-refused report is not a verdict" `Quick test_invalid_report_is_not_a_verdict;
    Alcotest.test_case "duplicate report cannot supply a recovered verdict" `Quick test_duplicate_report_cannot_recover;
    Alcotest.test_case "cancelled reviewer without a report retries as a successor" `Quick test_cancelled_reviewer_without_report_retries_as_a_successor;
    Alcotest.test_case "reviewer cancelled before its report starts is reviewed again" `Quick test_reviewer_cancelled_before_its_report_starts_is_reviewed_again;
    Alcotest.test_case "reviewer cancelled inside its report stays a repair" `Quick test_reviewer_cancelled_inside_its_report_stays_a_repair;
    Alcotest.test_case "reviewer cancelled after its report keeps the verdict" `Quick test_reviewer_cancelled_after_its_report_keeps_the_verdict;
    Alcotest.test_case "reviewer failing after its report keeps the verdict" `Quick test_reviewer_failing_after_its_report_keeps_the_verdict;
    Alcotest.test_case "report beside one that never started is not a verdict" `Quick test_report_beside_one_that_never_started_is_not_a_verdict;
    Alcotest.test_case "report that never started leaves a later slot's verdict" `Quick test_report_that_never_started_leaves_a_later_slots_verdict;
    Alcotest.test_case "report refused by the gate is not a verdict" `Quick test_report_refused_by_the_gate_is_not_a_verdict;
    Alcotest.test_case "reports from two executions cannot recover" `Quick test_reports_from_two_executions_cannot_recover;
    Alcotest.test_case "reviewer process ending before any report ends without a verdict" `Quick test_reviewer_process_ending_before_any_report_ends_without_a_verdict;
    Alcotest.test_case "reviewer process ending inside its report stays a repair" `Quick test_reviewer_process_ending_inside_its_report_stays_a_repair;
    Alcotest.test_case "reviewer process ending between two reports is not a verdict" `Quick test_reviewer_process_ending_between_two_reports_is_not_a_verdict;
    Alcotest.test_case "reviewer process ending after its report keeps the verdict" `Quick test_reviewer_process_ending_after_its_report_keeps_the_verdict;
    Alcotest.test_case "unknown candidate that reviews again opens the next attempt" `Quick test_unknown_candidate_that_reviews_again_opens_the_next_attempt;
    Alcotest.test_case "unknown candidate left to the producer names no retry" `Quick test_unknown_candidate_left_to_the_producer_names_no_retry;
    Alcotest.test_case "unknown candidate whose model is absent names no retry" `Quick test_unknown_candidate_whose_model_is_absent_names_no_retry;
    Alcotest.test_case "definite refusal before the unknown candidate is reviewed again" `Quick test_definite_refusal_before_the_unknown_candidate_is_reviewed_again;
    Alcotest.test_case "candidate refused before dispatch is reviewed again" `Quick test_candidate_refused_before_dispatch_is_reviewed_again;
    Alcotest.test_case "unknown candidate without an execution is read by its failure" `Quick test_unknown_candidate_without_an_execution_is_read_by_its_failure;
    Alcotest.test_case "an answer without a report before an unknown candidate is named" `Quick test_answer_without_a_report_before_an_unknown_candidate_is_named;
    Alcotest.test_case "a walk cannot infer a reply from an ending" `Quick test_ending_without_reply_does_not_establish_a_retry;
    Alcotest.test_case "an invalid retained reply does not authorize retry" `Quick test_invalid_retained_reply_is_not_a_retry;
    Alcotest.test_case "a cut official session is reviewed again" `Quick test_cut_official_session_is_reviewed_again;
    Alcotest.test_case "an attempt without an execution asked no reviewer" `Quick test_attempt_without_an_execution_asked_no_reviewer;
    Alcotest.test_case "walk result that already names a retry stays a repair" `Quick test_walk_result_that_already_names_a_retry_stays_a_repair;
    Alcotest.test_case "two walk results stay a repair" `Quick test_two_walk_results_stay_a_repair;
    Alcotest.test_case "cancellation after the walk result does not hide it" `Quick test_cancellation_after_the_walk_result_does_not_hide_it;
    Alcotest.test_case "unknown outcome without candidate failures stays a repair" `Quick test_unknown_outcome_without_candidate_failures_stays_a_repair;
    Alcotest.test_case "native slot that ended without a report hands over" `Quick test_native_slot_that_ended_without_a_report_hands_over;
    Alcotest.test_case "native slot that left a report stops the walk" `Quick test_native_slot_that_left_a_report_stops_the_walk;
    Alcotest.test_case "cut walk whose execution failed is reviewed again" `Quick test_cut_walk_whose_execution_failed_is_reviewed_again;
    Alcotest.test_case "cut walk whose reviewer replied without a report is reviewed again" `Quick test_cut_walk_whose_reviewer_replied_without_a_report_is_reviewed_again;
    Alcotest.test_case "reviewer process ending before any report is reviewed again" `Quick test_reviewer_process_ending_before_any_report_is_reviewed_again;
    Alcotest.test_case "unreadable execution refusal is an error" `Quick test_unreadable_execution_refusal_is_an_error;
    Alcotest.test_case "unknown and malformed execution bindings are refused" `Quick test_reference_bindings_are_strict;
    Alcotest.test_case "corrupt execution bindings diagnose as repair required instead of unavailable" `Quick test_corrupt_reference_binding_diagnoses_repair_required;
    Alcotest.test_case "pending original cannot change physical workspace" `Quick test_pending_cannot_change_its_physical_workspace;
    Alcotest.test_case "earlier open call cannot be hidden by a later verdict" `Quick test_earlier_open_call_prevents_later_verdict_recovery;
    Alcotest.test_case "a report under an earlier answer format is not read" `Quick test_report_under_an_earlier_answer_format_is_not_read;
    Alcotest.test_case "an open call under an earlier answer format is awaited" `Quick test_open_call_under_an_earlier_answer_format_is_awaited;
    Alcotest.test_case "a repair under an earlier answer format stays a repair" `Quick test_repair_under_an_earlier_answer_format_stays_a_repair;
    Alcotest.test_case "settled calls carry what the review read" `Quick test_settled_calls_carry_what_the_review_read;
    Alcotest.test_case "a review is read under the name its run had" `Quick test_a_review_is_read_under_the_name_its_run_had;
    Alcotest.test_case "an official session is counted and not listed" `Quick test_an_official_session_is_counted_and_not_listed;
    Alcotest.test_case "reviewer process ending inside granted lookup is reviewed again" `Quick test_reviewer_process_ending_inside_granted_lookup_is_reviewed_again;
    Alcotest.test_case "reviewer cancelled inside granted lookup is reviewed again" `Quick test_reviewer_cancelled_inside_granted_lookup_is_reviewed_again;
    Alcotest.test_case "reviewer process ending inside ungranted tool stays a repair" `Quick test_reviewer_process_ending_inside_ungranted_tool_stays_a_repair;
    Alcotest.test_case "reviewer process ending inside ungranted declared lookup stays a repair" `Quick test_reviewer_process_ending_inside_ungranted_declared_lookup_stays_a_repair;
    Alcotest.test_case "multi-reference live call wins over missing/official and unavailable is not repair" `Quick test_multi_reference_live_call_wins_and_unavailable_is_not_repair;
    Alcotest.test_case "reconcile closes only an attempt that can no longer answer" `Quick test_reconcile_closes_only_an_attempt_that_can_no_longer_answer;
    Alcotest.test_case "operator reconciliation settles unsettled report and opens next attempt" `Quick test_operator_reconciliation_settles_unsettled_report_and_opens_next_attempt]]
