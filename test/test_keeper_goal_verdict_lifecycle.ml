(** Real Goal mutations reach both Keeper prompt paths and a local provider.
    The fixture never calls an external model or uses the operator workspace. *)
open Alcotest
open Masc
module Prompt = Keeper_unified_prompt
module Goals = Workspace_goals
module Json = Yojson.Safe.Util

let keeper_name = "verdict-lifecycle"
let model_id = "verdict-lifecycle-fixture"
let contains text needle = Astring.String.is_infix ~affix:needle text
let success result =
  if not (Tool_result.is_success result) then fail (Tool_result.message result)
let saved config id = match Goal_store.find_goal config ~goal_id:id with
  | Goal_found goal -> goal
  | Goal_absent -> fail "Goal disappeared"
  | Store_unavailable error -> fail (Goal_store.unavailable_to_string error)
let transition ?note config goal_id action =
  let ctx : Workspace_types.context = { config; agent_name = "operator" } in
  Goals.handle_goal_transition ~actor:(Goal_event_row.Person "operator")
    ~tool_name:"masc_goal_transition" ~start_time:(Tool_timing.start ()) ctx
    (`Assoc (["goal_id", `String goal_id; "action", `String action]
      @ match note with None -> [] | Some note -> ["note", `String note])) |> success
let create config =
  match Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "operator")
      config ~title:"Inspect the isolated result"
      ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"read the isolated evidence" () with
  | Ok (goal, _, _) -> goal
  | Error error -> fail (Goal_store.write_error_to_string error)
let hold config goal_ids =
  ignore (Masc_test_deps.hold_task_for_goals config ~agent_name:keeper_name goal_ids)
let commit config goal_id decision =
  transition config goal_id "request_complete";
  let request_id, criterion =
    match Goal_verification.get_record_authoritative config ~goal_id with
    | Ok (Some {completion = Goal_verification.Proof_pending pending; _}) ->
      pending.request_id, pending.criterion
    | Ok None | Ok (Some _) -> fail "completion request was not persisted"
    | Error detail -> fail detail in
  Goals.commit_verifier_decision ~tool_name:"internal_verifier"
    ~start_time:(Tool_timing.start ()) config ~goal_id
    ~verification_run_id:("fixture-" ^ request_id) ~request_id ~criterion
    ~decision ~evidence:"note:the isolated verifier inspected the result" |> success
let phase config id expected =
  check bool "authoritative Goal phase" true ((saved config id).phase = expected)

(* The Goal section every Keeper is given. *)
let section config =
  match Prompt.format_goal_observation_summaries
          (Prompt.active_goal_summaries ~config ~keeper_name) with
  | Some text -> text
  | None -> fail "no Goal is observed"
let times text needle = List.length (Astring.String.cuts ~sep:needle text) - 1

(* What a deliberation or a named walk started by a Goal event is given. *)
let brief config goal_id =
  let module FC = Patchbay_first_class in
  let pointer = { FC.kind = FC.Goal_ref; id = goal_id; revision_digest = "rev-1" } in
  let event : Patchbay_signal.trigger_envelope =
    { event_id = "goal-event"; source = FC.Mod_goal (FC.Specific_goal goal_id)
    ; subject_key = goal_id; fact = Patchbay_signal.Goal_criterion_reviewed
    ; refs = [ pointer ]; actor = None } in
  match Patchbay_panel_brief.read ~config ~headline:"fixture" ~event pointer [] with
  | Ok text -> text
  | Error { Patchbay_panel_brief.cause; _ } ->
    fail (Patchbay_panel_brief.cause_to_string cause)

let with_fixture run =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "keeper-goal-verdict-lifecycle-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let previous_wake = Atomic.exchange Workspace_hooks.goal_verification_pending_fn
      (fun _ ~goal_id:_ -> ()) in
  Eio.Switch.on_release sw (fun () ->
    Atomic.set Workspace_hooks.goal_verification_pending_fn previous_wake);
  let prompts_dir = Filename.concat base_path "prompts" in
  Fs_compat.mkdir_p prompts_dir;
  let synced = Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts
      ~edit_layer:Managed_asset_sync.No_edit_layer ~read:Embedded_config.read
      ~files:Embedded_config.file_list ~dest_dir:prompts_dir () in
  (match synced.failed with [] -> () | _ :: _ -> fail "prompt installation failed");
  Prompt_registry.set_markdown_dir prompts_dir;
  Prompt_defaults.init ();
  let previous = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous);
  let catalog = Printf.sprintf
      "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n" model_id in
  (match Llm_provider.Model_catalog.of_toml_string ~source:"verdict-lifecycle" catalog with
   | Ok models -> Llm_provider.Catalog_snapshot.publish
       (Masc_test_deps.admit_catalogs ~models:(Some models))
   | Error detail -> fail detail);
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String "verdict-lifecycle"]) with
    | Ok meta -> meta | Error detail -> fail detail in
  let read_turn () =
    let summaries = Prompt.active_goal_summaries ~config ~keeper_name in
    let observation = Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta in
    let prompt = Prompt.build_prompt ~origin_channel:None
        ~turn_decision:(Keeper_world_observation.keeper_cycle_decision ~meta observation)
        ~current_task:Keeper_world_observation_inputs.No_current_task
        ~active_goal_summaries:summaries ~observation () in
    let direct = Keeper_direct_turn_context.prepare ~direct_input_source:None
        ~active_goal_summaries:summaries ~current_task:Keeper_world_observation_inputs.No_current_task
        ~workspace_memory:Workspace_memory_ledger.Missing ~wiki_contents:Keeper_wiki_contents.Off
        ~lane_updates:(Ok (`List [])) ~approval_authority_text:"" ~recent_direct_conversation_text:""
        ~telemetry_feedback_text:"" ~turn_instructions_text:"" () in
    let direct_partition = Keeper_direct_turn_context.project_partition direct ~workspace_memory_access:None in
    let layer id partition =
      Keeper_context_layers.partition_layer id partition |> fst |> Keeper_context_layers.text in
    check string "direct and autonomous Goal observations agree"
      (layer Keeper_context_layers.Goal_observations prompt.world_partition)
      (layer Keeper_context_layers.Goal_observations direct_partition);
    check string "direct and autonomous active-work lists agree"
      (layer Keeper_context_layers.Active_goals prompt.world_partition)
      (layer Keeper_context_layers.Active_goals direct_partition);
    let system = match Keeper_turn_system.issue ~held:None ~lane:Keeper_turn_system.Without_basis
        ~render:(fun (_ : World_constitution_types.t list) -> "VERDICT_FIXTURE_SYSTEM") ~current:[]
        ~status:World_constitution_store.Resolved
        ~at:{ World_constitution_store.end_offset = 0; digest = "" }
        ~articles_at:(fun (_ : World_constitution_store.position) -> Ok None) with
      | Ok (system, _) -> system | Error () -> fail "system issue failed" in
    let issued = Keeper_run_prompt.assemble_request_context
        ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core ~system ~post_tool_round:false
        ~previous_assembly:None ~dynamic_context_partition:(Some prompt.world_partition)
        ~existing_extra_system_context:None
        ~blocks:[Prompt_block_id.Dynamic_context, prompt.world_state] in
    let hooks = { Agent_core.Hooks.empty with before_turn_params = Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params; _} ->
        AdjustParams {current_params with extra_system_context = issued.extra_system_context;
          system_prompt_override = Keeper_context_assembly.system_prompt_override
            ~previous:current_params.system_prompt_override issued}
      | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _
      | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ -> Continue) } in
    let received = ref [] in
    let response = Printf.sprintf
        "{\"id\":\"verdict-fixture\",\"model\":%S,\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"Observed.\"},\"finish_reason\":\"stop\"}]}" model_id in
    let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
        (Exact_output_fixture.Reply_with (fun _ body -> received := body :: !received; `OK, response)) in
    let provider_cfg = Llm_provider.Provider_config.make
        ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture" ~model_id
        ~base_url:server.base_url ~request_path:"/v1/chat/completions" ~tool_stream:false () in
    let runtime = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
        ~name:keeper_name ~provider_cfg ~system_prompt:"VERDICT_FIXTURE_SYSTEM" ~tools:[] in
    let runtime = {runtime with hooks = Some hooks} in
    (match Runtime_agent.run ~sw ~net:env#net ~config:runtime
        ~execution_capture:(Runtime_agent.execution_capture runtime) "Inspect the current workspace state."
        |> Result.map_error Runtime_agent.run_failure_error with
     | Ok {stop_reason = Runtime_agent.Completed _; _} -> ()
     | Ok _ -> fail "local provider turn did not finish"
     | Error error -> fail (Agent_core.Error.to_string error));
    let wire = match !received with
      | [body] -> Json.member "messages" (Yojson.Safe.from_string body) |> Json.to_list
          |> List.map (fun message -> Json.member "content" message |> Json.to_string)
          |> String.concat "\n"
      | _ -> fail "expected one observed provider request" in
    let observations = layer Keeper_context_layers.Goal_observations prompt.world_partition in
    check bool "actual provider receives the rendered observation" true (contains wire observations);
    wire, layer Keeper_context_layers.Active_goals prompt.world_partition, observation
  in
  run config read_turn

let test_refutation_survives_pause_note_resume () = with_fixture @@ fun config read ->
  let goal = create config in
  hold config [goal.id];
  commit config goal.id (Goals.Proof_refuted {reason = "REFUTATION_RESULT_MISSING"});
  phase config goal.id Goal_phase.Executing;
  check (option string) "a verdict writes no transition note" None
    (saved config goal.id).last_review_note;
  check int "the section says the reason once" 1
    (times (section config) "REFUTATION_RESULT_MISSING");
  check bool "a deliberation is given the reason" true
    (contains (brief config goal.id) "REFUTATION_RESULT_MISSING");
  transition ~note:"PAUSE_FOR_OPERATOR\n- second line" config goal.id "pause";
  phase config goal.id (Goal_phase.Paused Goal_phase.Resume_executing);
  let wire, _, _ = read () in
  check bool "paused Goal is not offered" false (contains wire goal.id);
  transition config goal.id "resume";
  let wire, _, _ = read () in
  check bool "refutation reaches the next real turn" true (contains wire "REFUTATION_RESULT_MISSING");
  check bool "transition note remains separate" true (contains wire "PAUSE_FOR_OPERATOR");
  check bool "note is not a verdict" true (contains wire "Latest transition note");
  check bool "a note with line breaks cannot look like a Goal row" false
    (List.mem "- second line" (String.split_on_char '\n' (section config)));
  let brief = brief config goal.id in
  check bool "a deliberation is given both" true
    (contains brief "PAUSE_FOR_OPERATOR" && contains brief "REFUTATION_RESULT_MISSING")

let test_a_new_review_hides_the_last_refusal () = with_fixture @@ fun config read ->
  let goal = create config in
  hold config [goal.id];
  commit config goal.id (Goals.Proof_refuted {reason = "FIRST_REFUSAL"});
  transition config goal.id "request_complete";
  phase config goal.id Goal_phase.Verifying;
  let wire, _, _ = read () in
  check bool "the Goal under review is observed" true (contains wire goal.id);
  check bool "the refusal it answers is not shown as current" false
    (contains wire "FIRST_REFUSAL")

let test_replaced_criterion_hides_old_refutation () = with_fixture @@ fun config read ->
  let goal = create config in
  hold config [goal.id];
  commit config goal.id (Goals.Proof_refuted {reason = "OLD_CRITERION_REFUTATION"});
  let ctx : Workspace_types.context = {config; agent_name = "operator"} in
  Goals.handle_goal_upsert ~actor:(Goal_event_row.Person "operator")
    ~tool_name:"masc_goal_upsert" ~start_time:(Tool_timing.start ()) ctx
    (`Assoc ["id", `String goal.id; "procedure", `String "inspect the revised evidence"]) |> success;
  let current = saved config goal.id in
  check bool "real criterion update changes revision" false
    (String.equal current.criterion_revision goal.criterion_revision);
  let wire, _, _ = read () in
  check bool "old verdict does not escape the criterion boundary" false (contains wire "OLD_CRITERION_REFUTATION");
  check bool "new criterion reaches provider" true (contains wire current.criterion_revision)

let test_unreadable_verdict_is_unknown () = with_fixture @@ fun config read ->
  let goal = create config in
  hold config [goal.id];
  commit config goal.id (Goals.Proof_refuted {reason = "PREVIOUS_READABLE_REFUTATION"});
  Fs_compat.save_file (Goal_verification.verifications_path config) "not JSON";
  let wire, _, _ = read () in
  check bool "Goal remains visible" true (contains wire goal.id);
  check bool "verdict failure is explicit" true (contains wire "Proof verdict ledger could not be read");
  check bool "failed read cannot supply a refuted verdict" false (contains wire "criterion: refuted");
  check bool "no copy of the reason is left elsewhere" false
    (contains wire "PREVIOUS_READABLE_REFUTATION")

let test_proven_awaits_human_without_becoming_active_work () = with_fixture @@ fun config read ->
  let goal = create config in
  commit config goal.id Goals.Proof_proven;
  phase config goal.id Goal_phase.Awaiting_confirmation;
  let wire, active, observation = read () in
  check bool "human-pending Goal reaches actual provider" true (contains wire goal.id);
  check bool "human wait is explicit" true (contains wire "Phase: awaiting human confirmation");
  check bool "actual committed pass is visible" true (contains wire "criterion: passed");
  check bool "not in active-work prompt" false (contains active goal.id);
  (match observation.Keeper_world_observation.active_goals with
   | Ok ids -> check bool "not in autonomous work selection" false (List.mem goal.id ids)
   | Error error -> fail (Goal_store.unavailable_to_string error));
  let proof_path = Goal_verification.verifications_path config in
  let proof_bytes = Fs_compat.load_file proof_path in
  Fs_compat.save_file proof_path "not JSON";
  let wire, _, _ = read () in
  check bool "human-pending phase survives a verdict read failure" true
    (contains wire "Phase: awaiting human confirmation");
  check bool "unreadable proof is not inferred from the phase" false
    (contains wire "criterion: passed");
  check bool "human-pending verdict is explicitly unknown" true
    (contains wire "Proof verdict ledger could not be read");
  Fs_compat.save_file proof_path proof_bytes;
  transition ~note:"hold for person" config goal.id "block";
  let wire, _, _ = read () in
  check bool "blocked Goal is not offered" false (contains wire goal.id);
  transition config goal.id "unblock";
  phase config goal.id Goal_phase.Awaiting_confirmation;
  let wire, _, _ = read () in
  check bool "restored human wait is visible" true (contains wire "Phase: awaiting human confirmation");
  transition ~note:"no longer needed" config goal.id "drop";
  let wire, _, _ = read () in
  check bool "dropped Goal is not offered" false (contains wire goal.id);
  let completed = create config in
  commit config completed.id Goals.Proof_proven;
  let verdict = match Goal_verification.get_record_authoritative config ~goal_id:completed.id with
    | Ok (Some {completion = Goal_verification.Proof_proven verdict; _}) -> verdict
    | Ok None | Ok (Some _) -> fail "proven verdict missing before human confirmation"
    | Error detail -> fail detail in
  (match Goals.confirm_completion config ~goal_id:completed.id ~operator_id:"operator"
      ~request_id:verdict.request_id ~verification_run_id:verdict.verification_run_id
      ~criterion_revision:completed.criterion_revision with
   | Ok _ -> () | Error error -> fail (Goal_store.write_error_to_string error));
  phase config completed.id Goal_phase.Completed;
  let wire, _, _ = read () in
  check bool "completed Goal is not offered" false (contains wire completed.id)

(* An awaiting Goal and an Executing Goal side by side: only the Executing row
   asks for a baseline measurement, the awaiting row names its Goal, and only
   the Executing Goal is active work for the direct turn's world observation. *)
let test_awaiting_row_asks_for_no_measurement () = with_fixture @@ fun config read ->
  let awaiting = create config in
  commit config awaiting.id Goals.Proof_proven;
  phase config awaiting.id Goal_phase.Awaiting_confirmation;
  let executing = create config in
  phase config executing.id Goal_phase.Executing;
  hold config [awaiting.id; executing.id];
  let summaries = Prompt.active_goal_summaries ~config ~keeper_name in
  let observations = match Prompt.format_goal_observation_summaries summaries with
    | Some text -> text
    | None -> fail "both Goals are observed" in
  let row id = match Astring.String.find_sub ~sub:("- " ^ id) observations with
    | None -> fail ("no observation row for " ^ id)
    | Some start ->
      let stop = match Astring.String.find_sub ~start:(start + 1) ~sub:"\n- " observations with
        | Some stop -> stop
        | None -> String.length observations in
      String.sub observations start (stop - start) in
  let baseline_request = "Current criterion has no recorded measurement" in
  check bool "awaiting row asks for no measurement" false
    (contains (row awaiting.id) baseline_request);
  check bool "executing row still asks for its baseline" true
    (contains (row executing.id) baseline_request);
  check bool "awaiting row names its Goal" true
    (contains (row awaiting.id) "\"Inspect the isolated result\"");
  (match summaries with
   | Ok summaries ->
     let ids = Prompt.active_work_goal_ids summaries in
     check bool "awaiting Goal is not active work" false (List.mem awaiting.id ids);
     check bool "executing Goal is active work" true (List.mem executing.id ids)
   | Error error -> fail (Goal_store.unavailable_to_string error));
  let wire, _, _ = read () in
  check bool "provider receives the awaiting row" true (contains wire (row awaiting.id))

let () = Alcotest.run "Keeper Goal verdict lifecycle" ["lifecycle", [
  test_case "refuted, pause with note, resume" `Quick test_refutation_survives_pause_note_resume;
  test_case "refuted, then reviewed again" `Quick test_a_new_review_hides_the_last_refusal;
  test_case "criterion replacement" `Quick test_replaced_criterion_hides_old_refutation;
  test_case "unreadable verdict" `Quick test_unreadable_verdict_is_unknown;
  test_case "proven, awaiting human, suspended, terminal" `Quick test_proven_awaits_human_without_becoming_active_work;
  test_case "awaiting row asks for no measurement" `Quick test_awaiting_row_asks_for_no_measurement;
]]
