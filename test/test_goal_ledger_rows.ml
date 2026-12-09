(* Every row a Goal write adds to goal_events.jsonl reads on its own (stages
   RFC section 7.3). A phase row names the phase the Goal moved to and the
   one it left, the criterion revision, the actor with its kind and the
   cause; a published criterion review adds a goal_criterion_reviewed row.
   The tests drive the real entry points and read the ledger back. *)
open Alcotest
open Masc
module AR = Task.Anti_rationalization
module U = Yojson.Safe.Util

let with_workspace run =
  let directory = Filename.temp_dir "goal-ledger-rows-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.clear_fs (); Fs_compat.remove_tree directory;
    Config_dir_resolver.reset ()) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      let config = Workspace.default_config directory in
      ignore (Workspace.init config ~agent_name:(Some "planner"));
      Prompt_registry.set_markdown_dir
        (Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts");
      let root = Filename.concat (Workspace_verification_store.project_root_of_base_path directory)
        (Playground_paths.bundle_root "ledger-owner") in
      Fs_compat.mkdir_p root;
      Out_channel.with_open_bin (Filename.concat root "source.txt")
        (fun out -> output_string out "The measured subject exists.\n");
      run config))

(* Each entry point decides the actor kind from the path a call came
   through: a Keeper's own turn, an MCP client holding a Keeper's
   credential, and an MCP client holding a person's credential. *)
type entry = Keeper_turn of string | Keeper_credential of string | Person_client of string

let call config entry name fields =
  let dispatch, agent_name = match entry with
    | Keeper_turn name -> Tool_workspace.dispatch_for_keeper, name
    | Keeper_credential keeper ->
      Tool_workspace.dispatch_for_credential ~caller:(fun () -> Ok (Goal_event_row.Keeper keeper)),
      "mcp-session"
    | Person_client name -> Tool_workspace.dispatch, name in
  match dispatch { Tool_workspace.config; agent_name } ~name ~args:(`Assoc fields) with
  | Some result when Tool_result.is_success result -> Yojson.Safe.from_string (Tool_result.message result)
  | Some result -> fail (name ^ ": " ^ Tool_result.message result)
  | None -> fail ("unhandled tool " ^ name)

let transition config entry goal_id ?note action =
  ignore (call config entry "masc_goal_transition"
    ([ "goal_id", `String goal_id; "action", `String action ]
     @ Option.to_list (Option.map (fun note -> "note", `String note) note)))

let goal config goal_id = match Goal_store.find_goal config ~goal_id with
  | Goal_store.Goal_found goal -> goal
  | Goal_store.Goal_absent -> fail ("missing Goal " ^ goal_id)
  | Goal_store.Store_unavailable u -> fail (Goal_store.unavailable_to_string u)

let pending_proof config goal_id =
  match Goal_verification.get_record_authoritative config ~goal_id with
  | Ok (Some { completion = Goal_verification.Proof_pending pending; _ }) ->
    pending.request_id, pending.criterion
  | Ok _ -> fail "expected a pending proof request"
  | Error detail -> fail detail

let verify config goal_id ~run decision =
  let request_id, criterion = pending_proof config goal_id in
  let result = Workspace_goals.commit_verifier_decision ~tool_name:"goal_verifier_commit"
      ~start_time:(Tool_timing.start ()) config ~goal_id ~verification_run_id:run
      ~request_id ~criterion ~decision ~evidence:"observed by the verifier" in
  if not (Tool_result.is_success result) then fail (Tool_result.message result)

let ledger config =
  let path = Goal_store.goal_events_path config in
  if not (Sys.file_exists path) then []
  else
    Fs_compat.load_file path |> String.split_on_char '\n'
    |> List.filter (fun line -> String.trim line <> "")
    |> List.map Yojson.Safe.from_string

let rows config ~goal_id event_type =
  ledger config
  |> List.filter (fun row ->
       U.member "goal_id" row = `String goal_id && U.member "event_type" row = `String event_type)
  |> List.map (U.member "payload")

let lifecycle = testable (Fmt.of_to_string (fun phase -> Yojson.Safe.to_string (Goal_phase.to_yojson phase))) ( = )

let read_lifecycle row field = match Goal_phase.of_yojson (U.member field row) with
  | Ok phase -> phase
  | Error detail -> fail (field ^ ": " ^ detail)

type expected_row = {
  phase : Goal_phase.t;
  previous : Goal_phase.t;
  revision : string;
  kind : string;
  id : string;
  cause : string;
}

let check_phase_row index (expected : expected_row) row =
  let label = Printf.sprintf "phase row %d (%s)" index expected.cause in
  check lifecycle (label ^ " phase") expected.phase (read_lifecycle row "phase");
  check lifecycle (label ^ " previous_phase") expected.previous (read_lifecycle row "previous_phase");
  check string (label ^ " criterion_revision") expected.revision
    (U.member "criterion_revision" row |> U.to_string);
  check string (label ^ " actor kind") expected.kind (row |> U.member "actor" |> U.member "kind" |> U.to_string);
  check string (label ^ " actor id") expected.id (row |> U.member "actor" |> U.member "id" |> U.to_string);
  check string (label ^ " cause") expected.cause (U.member "cause" row |> U.to_string)

let create config entry title =
  call config entry "masc_goal_upsert"
    [ "title", `String title
    ; "measure", Goal_measure.to_yojson (Goal_measure_fixture.done_when "1")
    ; "procedure", `String "ledger-owner/source.txt" ]
  |> U.member "goal_id" |> U.to_string

(* One Goal through every lifecycle action. Each move adds one phase row
   whose actor kind follows the path that made it. *)
let test_each_move_names_its_phases_actor_and_cause () = with_workspace (fun config ->
  let since_ts = Unix.gettimeofday () -. 60. in
  let goal_id = create config (Keeper_turn "keeper-a") "Every move reads on its own" in
  let first_revision = (goal config goal_id).criterion_revision in
  transition config (Keeper_turn "keeper-a") goal_id "request_complete";
  verify config goal_id ~run:"run-refuted"
    (Workspace_goals.Proof_refuted { reason = "the metric did not move" });
  transition config (Person_client "operator") goal_id "pause";
  transition config (Keeper_credential "keeper-b") goal_id "resume";
  transition config (Keeper_turn "keeper-a") goal_id "request_complete";
  ignore (call config (Person_client "editor") "masc_goal_upsert"
    [ "id", `String goal_id; "measure", Goal_measure.to_yojson (Goal_measure_fixture.done_when "2") ]);
  let second_revision = (goal config goal_id).criterion_revision in
  check bool "a criterion edit mints a new revision" false (String.equal first_revision second_revision);
  transition config (Keeper_turn "keeper-a") goal_id "request_complete";
  verify config goal_id ~run:"run-proven" Workspace_goals.Proof_proven;
  let request_id, _ = match Goal_verification.get_record_authoritative config ~goal_id with
    | Ok (Some { completion = Goal_verification.Proof_proven verdict; _ }) ->
      verdict.request_id, verdict.verification_run_id
    | Ok _ | Error _ -> fail "expected a proven verdict" in
  (match Workspace_goals.confirm_completion config ~goal_id ~operator_id:"operator-1"
           ~request_id ~verification_run_id:"run-proven" ~criterion_revision:second_revision with
   | Ok _ -> ()
   | Error error -> fail (Goal_store.write_error_to_string error));
  transition config (Person_client "operator") goal_id "reopen";
  transition config (Keeper_turn "keeper-a") goal_id ~note:"no longer needed" "drop";
  let row phase previous revision kind id cause = { phase; previous; revision; kind; id; cause } in
  let suspended = Goal_phase.Paused Goal_phase.Resume_executing in
  let expected =
    [ row Verifying Executing first_revision "keeper" "keeper-a" "request_complete"
    ; row Executing Verifying first_revision "verification_run" "run-refuted" "record_proof_refuted"
    ; row suspended Executing first_revision "person" "operator" "pause"
    ; row Executing suspended first_revision "keeper" "keeper-b" "resume"
    ; row Verifying Executing first_revision "keeper" "keeper-a" "request_complete"
    ; row Executing Verifying second_revision "person" "editor" "criterion_edit"
    ; row Verifying Executing second_revision "keeper" "keeper-a" "request_complete"
    ; row Awaiting_confirmation Verifying second_revision "verification_run" "run-proven" "record_proof_proven"
    ; row Completed Awaiting_confirmation second_revision "person" "operator-1" "confirm_completion"
    ; row Executing Completed second_revision "person" "operator" "reopen"
    ; row Dropped Executing second_revision "keeper" "keeper-a" "drop" ] in
  let phase_rows = rows config ~goal_id "goal_phase" in
  check int "one phase row per move" (List.length expected) (List.length phase_rows);
  List.iteri (fun index (expected, row) -> check_phase_row index expected row)
    (List.combine expected phase_rows);
  check string "a refutation keeps its reason" "the metric did not move"
    (List.nth phase_rows 1 |> U.member "reason" |> U.to_string);
  check string "a confirmation names the proof it confirmed" "run-proven"
    (List.nth phase_rows 8 |> U.member "verification_run_id" |> U.to_string);
  (match rows config ~goal_id "goal_created" with
   | [ created ] ->
     check string "creation names the Keeper kind" "keeper"
       (created |> U.member "actor" |> U.member "kind" |> U.to_string)
   | created -> failf "expected one creation row, got %d" (List.length created));
  (match rows config ~goal_id "goal_proof_reopened" with
   | [ archive ] ->
     check string "the archive names the person who reopened" "person"
       (archive |> U.member "actor" |> U.member "kind" |> U.to_string)
   | archive -> failf "expected one archive row, got %d" (List.length archive));
  (match Goal_store.load_source config with
   | Goal_store.Available state -> check int "every row reached the ledger" 0 (List.length state.pending_events)
   | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "Goal store unreadable");
  (* The unified telemetry reader windows rows by their timestamp. *)
  let read = Telemetry_unified.read_unified_result ~masc_root:(Workspace.masc_dir config)
      ~sources:[ Telemetry_unified.Goal_event ] ~since_ts () in
  check int "the telemetry reader sees every ledger row" (List.length (ledger config))
    read.total_matching_entries)

let with_reviewer verdict run =
  let previous = Atomic.get AR.run_llm_reviewer_fn in
  let slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
  Fun.protect ~finally:(fun () -> Atomic.set AR.run_llm_reviewer_fn previous;
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn slots) (fun () ->
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Ok ["criterion-reviewer", Types_core.Catalog_slot]);
    Atomic.set AR.run_llm_reviewer_fn
      (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_
           ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
           ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
        Ok {AR.selected_runtime_id=evaluator_runtime; evaluator_execution=None; verdict});
    run ())

(* Publishing the reviewer's judgment adds one goal_criterion_reviewed row
   in the same Goal lock. The Goal row itself does not change, and
   publishing a settled review again adds nothing. *)
let test_published_criterion_review_adds_one_row () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Review the criterion" in
  let before = goal config goal_id in
  let reason = "The subject exists and the target can be reached." in
  with_reviewer (Some (AR.Approve reason)) (fun () ->
    (match Goal_criterion_agent.For_testing.process config ~goal_id with
     | Ok () -> () | Error error -> fail (Goal_criterion_review.error_to_string error));
    (match Goal_criterion_agent.For_testing.recover config with
     | Ok () -> () | Error error -> fail (Goal_criterion_review.error_to_string error)));
  let record = match Goal_criterion_review.load config with
    | Ok records ->
      (match Goal_criterion_review.current_for_goal records before with
       | Some record -> record | None -> fail "criterion review missing")
    | Error error -> fail (Goal_criterion_review.error_to_string error) in
  (match rows config ~goal_id "goal_criterion_reviewed" with
   | [ row ] ->
     check string "verdict" "viable" (U.member "verdict" row |> U.to_string);
     check string "reason" reason (U.member "reason" row |> U.to_string);
     check string "criterion_revision" before.criterion_revision
       (U.member "criterion_revision" row |> U.to_string);
     check string "request_id" record.request_id (U.member "request_id" row |> U.to_string);
     check string "actor kind" "verification_run" (row |> U.member "actor" |> U.member "kind" |> U.to_string);
     check string "actor id" record.request_id (row |> U.member "actor" |> U.member "id" |> U.to_string)
   | reviewed -> failf "expected one goal_criterion_reviewed row, got %d" (List.length reviewed));
  check bool "the Goal row is unchanged" true (goal config goal_id = before);
  (match Goal_criterion_review.publish config record with
   | Ok _ -> () | Error error -> fail (Goal_criterion_review.error_to_string error));
  check int "publishing a settled review adds no row" 1
    (List.length (rows config ~goal_id "goal_criterion_reviewed")))

(* A row the ledger refused waits in goals.json. The store reads it back
   and a later flush delivers it once. *)
let test_a_retained_criterion_row_reloads_and_delivers_once () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Retain the review row" in
  let ledger_path = Goal_store.goal_events_path config in
  let history = Fs_compat.load_file ledger_path in
  Fs_compat.invalidate_cached_writer ledger_path;
  Sys.remove ledger_path;
  Unix.mkdir ledger_path 0o700;
  with_reviewer (Some (AR.Reject "The target is not observable.")) (fun () ->
    ignore (Goal_criterion_agent.For_testing.process config ~goal_id));
  (match Goal_store.load_source config with
   | Goal_store.Available state ->
     check (list string) "the review row waits in the outbox" [ "goal_criterion_reviewed" ]
       (List.map (fun (event : Goal_store.pending_event) -> Goal_store.event_kind_to_string event.kind)
          state.pending_events)
   | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "the retained row made goals.json unreadable");
  let retained = match Goal_store.load_source config with
    | Goal_store.Available state -> state
    | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "Goal store unreadable" in
  Unix.rmdir ledger_path;
  Fs_compat.save_file ledger_path history;
  (match Goal_store.flush_pending_events config with
   | Ok () -> () | Error detail -> fail detail);
  (* An acknowledgement that did not commit leaves the delivered intent in
     the outbox; the retry finds its event id in the ledger. *)
  let delivered = match Goal_store.load_source config with
    | Goal_store.Available state -> state
    | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "Goal store unreadable" in
  Goal_store.write_state config { delivered with pending_events = retained.pending_events };
  (match Goal_store.flush_pending_events config with
   | Ok () -> () | Error detail -> fail detail);
  match rows config ~goal_id "goal_criterion_reviewed" with
  | [ row ] -> check string "verdict" "needs_revision" (U.member "verdict" row |> U.to_string)
  | reviewed -> failf "expected the row once, got %d" (List.length reviewed))

(* A credential a Keeper owns acts for that Keeper whatever name the request
   gives, also when its meta file predates this binary's schema; any other
   credential acts for the person. *)
let test_a_credential_acts_for_its_owner () = with_workspace (fun config ->
  let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "keeper-c" ]) with
    | Ok meta -> meta | Error detail -> fail detail in
  (match Keeper_fs.save_json_atomic (Keeper_types_profile.keeper_meta_path config "keeper-c")
           (Keeper_meta_json.meta_to_json meta) with
   | Ok () -> () | Error detail -> fail detail);
  (match Keeper_fs.save_json_atomic (Keeper_types_profile.keeper_meta_path config "keeper-old")
           (`Assoc [ "name", `String "keeper-old"; "schema_from_an_earlier_build", `Bool true ]) with
   | Ok () -> () | Error detail -> fail detail);
  (match Keeper_meta_store.read_meta_presence config "keeper-old" with
   | Ok (Keeper_meta_store.Meta_not_current _) -> ()
   | Ok (Keeper_meta_store.Meta_present _ | Keeper_meta_store.Meta_absent) | Error _ ->
     fail "the fixture must be a meta file this binary does not decode");
  let caller owner =
    match Mcp_server_eio_caller_identity.credential_caller ~config ~credential_owner:owner
            ~agent_name:"session-name" with
    | Ok (Goal_event_row.Keeper name) -> "keeper:" ^ name
    | Ok (Goal_event_row.Person name) -> "person:" ^ name
    | Error detail -> fail detail in
  check string "a Keeper's credential" "keeper:keeper-c" (caller "keeper-c");
  check string "a Keeper whose meta predates the schema" "keeper:keeper-old" (caller "keeper-old");
  check string "a person's credential" "person:session-name" (caller "operator"))

(* When the entry point cannot tell who holds the credential, a Goal write
   is refused and nothing is written; a read still answers. *)
let test_an_unknown_caller_writes_no_goal () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Unknown caller" in
  let path = Goal_store.goals_path config in
  let bytes = Fs_compat.load_file path in
  let ctx = { Tool_workspace.config; agent_name = "mcp-session" } in
  let dispatch name fields =
    match Tool_workspace.dispatch_for_credential ~caller:(fun () -> Error "registry unreadable")
            ctx ~name ~args:(`Assoc fields) with
    | Some result -> result
    | None -> fail ("unhandled tool " ^ name) in
  check bool "a transition is refused" false
    (Tool_result.is_success
       (dispatch "masc_goal_transition" [ "goal_id", `String goal_id; "action", `String "pause" ]));
  check bool "an upsert is refused" false
    (Tool_result.is_success
       (dispatch "masc_goal_upsert" [ "id", `String goal_id; "priority", `Int 1 ]));
  check string "nothing was written" bytes (Fs_compat.load_file path);
  check bool "a read still answers" true
    (Tool_result.is_success (dispatch "masc_goal_list" [ "goal_id", `String goal_id ])))

(* A phase row records a move. A commit that keeps the phase cannot add one,
   and the refusal writes nothing. *)
let test_a_phase_row_needs_a_phase_move () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "No move, no row" in
  let path = Goal_store.goals_path config in
  let bytes = Fs_compat.load_file path in
  let effects _ () =
    [ Goal_event_row.Phase_changed
        (Goal_event_row.Public_action
           { action = Goal_phase.Public_action.Pause; by = Goal_event_row.Person "operator" }) ] in
  (match Goal_store.transact_goal ~effects config ~goal_id
           (fun current -> Ok ({ current with title = "Renamed" }, ())) with
   | Error (Goal_store.Rejected _) -> ()
   | Error error -> fail (Goal_store.write_error_to_string error)
   | Ok _ -> fail "a phase row was accepted for a commit that kept the phase");
  check string "the refused commit writes nothing" bytes (Fs_compat.load_file path))

let () =
  run "goal_ledger_rows"
    [ ( "rows",
        [ test_case "each move names its phases, actor and cause" `Quick
            test_each_move_names_its_phases_actor_and_cause
        ; test_case "a published criterion review adds one row" `Quick
            test_published_criterion_review_adds_one_row
        ; test_case "a retained criterion row reloads and delivers once" `Quick
            test_a_retained_criterion_row_reloads_and_delivers_once
        ; test_case "a phase row needs a phase move" `Quick test_a_phase_row_needs_a_phase_move
        ; test_case "a credential acts for its owner" `Quick test_a_credential_acts_for_its_owner
        ; test_case "an unknown caller writes no Goal" `Quick test_an_unknown_caller_writes_no_goal
        ] ) ]
