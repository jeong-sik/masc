(* Every row a Goal write adds to goal_events.jsonl reads on its own (stages
   RFC sections 7.3 and 7.11). A phase row names the phase the Goal moved to
   and the one it left, the criterion revision, the actor with its kind and
   the cause; a published criterion review adds a goal_criterion_reviewed
   row; a recorded measurement adds a measured row. The tests drive the real
   entry points and read the ledger back. *)
open Alcotest
open Masc
module AR = Task.Anti_rationalization
module U = Yojson.Safe.Util

let reading s = match Goal_reading.text s with Ok value -> value | Error detail -> fail detail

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
    | Person_client name -> Masc_test_deps.dispatch_workspace_as_person, name in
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

let ledger_rows config ~goal_id event_type =
  ledger config
  |> List.filter (fun row ->
       U.member "goal_id" row = `String goal_id && U.member "event_type" row = `String event_type)

let rows config ~goal_id event_type =
  ledger_rows config ~goal_id event_type |> List.map (U.member "payload")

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

let measurement_fields config goal_id value evidence =
  [ "goal_id", `String goal_id
  ; "criterion_revision", `String (goal config goal_id).criterion_revision
  ; "observed_value", `String value
  ; "evidence", `String evidence ]

(* The measurement the tool answered with, as the store recorded it. *)
let measure config entry goal_id value evidence =
  call config entry "masc_goal_measure" (measurement_fields config goal_id value evidence)
  |> U.member "measurement"

let text field json = U.member field json |> U.to_string

let pending_events config = match Goal_store.load_source config with
  | Goal_store.Available state -> state.pending_events
  | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "Goal store unreadable"

(* One Goal through every lifecycle action. Each move adds one phase row
   whose actor kind follows the path that made it. *)
let test_each_move_names_its_phases_actor_and_cause () = with_workspace (fun config ->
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
  let receipts = ledger_rows config ~goal_id "goal_phase" |> List.map (fun row ->
    { Goal_store.event_id=text "event_id" row; goal_id; kind=Phase; recorded_at=text "ts" row;
      store_revision=U.member "store_revision" row |> U.to_int; payload=U.member "payload" row }) in
  List.iter (fun event ->
    match Goal_event_row.commit_evidence event with
    | Ok Other_goal_write -> ()
    | Ok (Supporting_row | Measurement_write _) -> fail "the phase move must own its transaction"
    | Error detail -> fail ("real lifecycle move rejected: " ^ detail)) receipts;
  let request = List.hd receipts in
  let change key value =
    {request with payload=`Assoc ((key,value) :: List.remove_assoc key (U.to_assoc request.payload))} in
  List.iter (fun (label,event) ->
      check bool label true (Result.is_error (Goal_event_row.commit_evidence event)))
    ["an unchanged phase cannot own the measured revision", change "phase" (Goal_phase.to_yojson Executing);
     "another action's phase cannot own the measured revision", change "cause" (`String "drop");
     "unknown phase action cannot own the measured revision", change "cause" (`String "undocumented")];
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
  match Goal_store.load_source config with
  | Goal_store.Available state -> check int "every row reached the ledger" 0 (List.length state.pending_events)
  | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "Goal store unreadable")

let with_reviewer ?(on_call=fun () -> ()) verdict run =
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
        on_call ();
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
     check lifecycle "phase" before.phase (read_lifecycle row "phase");
     check string "verdict" "viable" (U.member "verdict" row |> U.to_string);
     check string "reason" reason (U.member "reason" row |> U.to_string);
     check string "criterion_revision" before.criterion_revision
       (U.member "criterion_revision" row |> U.to_string);
     check string "request_id" record.request_id (U.member "request_id" row |> U.to_string);
     check string "actor kind" "criterion_review" (row |> U.member "actor" |> U.member "kind" |> U.to_string);
     check string "actor id" record.request_id (row |> U.member "actor" |> U.member "id" |> U.to_string)
   | reviewed -> failf "expected one goal_criterion_reviewed row, got %d" (List.length reviewed));
  check bool "the Goal row is unchanged" true (goal config goal_id = before);
  let effects _ () = [Goal_event_row.Criterion_reviewed
      {request_id=record.request_id; criterion_revision=before.criterion_revision;
       verdict=Viable {reason=" "}}] in
  (match Goal_store.transact_goal ~effects config ~goal_id (fun current -> Ok (current,())) with
   | Error (Goal_store.Rejected _) -> ()
   | Error error -> fail (Goal_store.write_error_to_string error)
   | Ok _ -> fail "an unreadable review reached the outbox");
  check int "a refused review leaves no pending row" 0 (List.length (pending_events config));
  (match Goal_criterion_review.publish config record with
   | Ok _ -> () | Error error -> fail (Goal_criterion_review.error_to_string error));
  check int "publishing a settled review adds no row" 1
    (List.length (rows config ~goal_id "goal_criterion_reviewed")))

(* Interrupt both sides of the handoff. Recovery must publish the same
   judgment exactly once without making another reviewer call. *)
let test_review_survives_interrupted_publication () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Recover the review row" in
  let reason = "The target can be reached." in
  let calls = ref 0 in
  let run = with_reviewer ~on_call:(fun () -> incr calls) (Some (AR.Approve reason)) in
  let record () = match Goal_criterion_review.load config with
    | Ok [record] -> record
    | Ok _ -> fail "expected a single review request"
    | Error error -> fail (Goal_criterion_review.error_to_string error) in
  let recover () = run (fun () ->
    match Goal_criterion_agent.For_testing.recover config with
    | Ok () -> () | Error error -> fail (Goal_criterion_review.error_to_string error)) in
  let primary = Goal_store.goals_path config in
  let aside = primary ^ ".aside" in
  let blocked = ref false in
  let reviewed () =
    match Goal_criterion_review.load config with
    | Ok records ->
      List.exists (fun (record : Goal_criterion_review.record) ->
          String.equal record.goal_id goal_id
          && (match record.phase with
              | Goal_criterion_review.Reviewed _ -> true
              | Goal_criterion_review.Pending _ | Dispatching _ | Judged _ | Deferred _
              | Execution_unknown _ | Superseded _ -> false))
        records
    | Error (_ : Goal_criterion_review.error) -> false in
  (* The review ledger announces each commit; the one that settles the
     review is followed by the Goal write, which this turns into a failure. *)
  let previous = Atomic.get Workspace_hooks.on_goal_projection_mutation_fn in
  Fun.protect ~finally:(fun () ->
      Atomic.set Workspace_hooks.on_goal_projection_mutation_fn previous;
      if !blocked then (Unix.rmdir primary; Sys.rename aside primary))
    (fun () ->
      Atomic.set Workspace_hooks.on_goal_projection_mutation_fn (fun ~base_path ->
        previous ~base_path;
        if (not !blocked) && reviewed () then (
          Sys.rename primary aside;
          Unix.mkdir primary 0o700;
          blocked := true));
      run (fun () ->
        match Goal_criterion_agent.For_testing.process config ~goal_id with
        | Ok () -> fail "publish succeeded although the Goal write failed"
        | Error (_ : Goal_criterion_review.error) -> ()));
  check bool "the Goal write was refused" true !blocked;
  check bool "the review stays settled" true (reviewed ());
  let pending = match Goal_store.load_source config with
    | Goal_store.Available state -> state.pending_events
    | Goal_store.Uninitialized | Goal_store.Unavailable _ -> fail "Goal store unreadable" in
  check int "the refused Goal write queued no review row" 0
    (List.length (List.filter (fun (event : Goal_store.pending_event) ->
       event.kind = Goal_store.Criterion_reviewed) pending));
  let original = record () in
  check bool "settled receipt retains its delivery intent" true original.audit_pending;
  let file = Goal_criterion_review.path config in
  let before_ack = Fs_compat.load_file file in
  let ledger = Goal_store.goal_events_path config in
  let history = Fs_compat.load_file ledger in
  Fs_compat.invalidate_cached_writer ledger;
  Fs_compat.save_file ledger (history ^ "truncated row\n");
  (match Goal_criterion_review.publish config original with
   | Error (Goal_criterion_review.Store_unavailable _) -> ()
   | Error error -> fail (Goal_criterion_review.error_to_string error)
   | Ok _ -> fail "unreadable ledger treated as an absent review");
  check bool "read failure retains delivery intent" true (record ()).audit_pending;
  Fs_compat.save_file ledger history;
  recover ();
  recover ();
  let verify () =
    check bool "delivery acknowledged" false (record ()).audit_pending;
    check int "one call despite recovery" 1 !calls;
    match rows config ~goal_id "goal_criterion_reviewed" with
    | [row] ->
      check string "original request" original.request_id (U.member "request_id" row |> U.to_string);
      check string "original reason" reason (U.member "reason" row |> U.to_string);
      check string "original revision" (goal config goal_id).criterion_revision
        (U.member "criterion_revision" row |> U.to_string)
    | reviewed -> failf "expected one recovered row, got %d" (List.length reviewed) in
  verify ();
  (* Simulate a lost acknowledgement after a concurrent flush. *)
  Fs_compat.save_file file before_ack;
  recover ();
  verify ();
  (* A different verdict under this identity is never an acknowledgement. *)
  Fs_compat.save_file file before_ack;
  (match Goal_store.transact_goal_with_input_state config ~goal_id (fun state current ->
       Ok (current, Goal_store.criterion_review_recorded config ~state ~goal_id
         ~request_id:original.request_id ~criterion_revision:current.criterion_revision
         (Goal_event_row.Needs_revision { reason }))) with
   | Ok (_, Error _) -> ()
   | Ok (_, Ok _) -> fail "conflicting verdict accepted"
   | Error error -> fail (Goal_store.write_error_to_string error)))

(* A row the ledger refused waits in goals.json. The store reads it back
   and a later flush delivers it once. *)
let test_a_retained_criterion_row_reloads_and_delivers_once () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Retain the review row" in
  let ledger_path = Goal_store.goal_events_path config in
  let history = Fs_compat.load_file ledger_path in
  Fs_compat.invalidate_cached_writer ledger_path;
  Sys.remove ledger_path;
  Unix.mkdir ledger_path 0o700;
  with_reviewer (Some (AR.Reject { reason = "The target is not observable."; flaws = None })) (fun () ->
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
  let request_id = match Goal_criterion_review.load config with
    | Ok [record] -> record.request_id
    | Ok _ -> fail "expected one review"
    | Error error -> fail (Goal_criterion_review.error_to_string error) in
  (match Goal_store.transact_goal_with_input_state config ~goal_id (fun state current ->
       Ok (current, Goal_store.criterion_review_recorded config ~state ~goal_id ~request_id
         ~criterion_revision:current.criterion_revision
         (Goal_event_row.Needs_revision { reason = "The target is not observable." }))) with
   | Ok (_, Ok true) -> ()
   | Ok (_, Ok false) -> fail "the outbox was missed"
   | Ok (_, Error detail) -> fail detail
   | Error error -> fail (Goal_store.write_error_to_string error));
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

let id_or_fail = function
  | Ok id -> id
  | Error (_ : Authz_id.error) -> fail "fixture id refused"

let write_meta config name json =
  match Keeper_fs.save_json_atomic (Keeper_types_profile.keeper_meta_path config name) json with
  | Ok () -> ()
  | Error detail -> fail detail

(* A Worker credential acts for the Keeper whose meta file names its owner,
   also when that file predates this binary's schema. Any other credential
   acts for its principal: a person or a service. A registry that cannot be
   read leaves the kind unknown. *)
let test_a_credential_acts_for_its_owner () = with_workspace (fun config ->
  let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "keeper-c" ]) with
    | Ok meta -> meta | Error detail -> fail detail in
  write_meta config "keeper-c" (Keeper_meta_json.meta_to_json meta);
  write_meta config "keeper-old"
    (`Assoc [ "name", `String "keeper-old"; "schema_from_an_earlier_build", `Bool true ]);
  (match Keeper_meta_store.read_meta_presence config "keeper-old" with
   | Ok (Keeper_meta_store.Meta_not_current _) -> ()
   | Ok (Keeper_meta_store.Meta_present _ | Keeper_meta_store.Meta_absent) | Error _ ->
     fail "the fixture must be a meta file this binary does not decode");
  Fs_compat.save_file (Keeper_types_profile.keeper_meta_path config "keeper-broken") "not json";
  let human = Authz_types.Principal.Human (id_or_fail (Authz_types.User_id.of_string "alice")) in
  let service = Authz_types.Principal.Service (id_or_fail (Authz_types.Service_id.of_string "ci")) in
  let caller ~role ~principal owner =
    match Mcp_server_eio_caller_identity.credential_caller ~config ~role ~principal
            ~credential_owner:owner ~agent_name:"session-name" with
    | Ok (Goal_event_row.Keeper name) -> "keeper:" ^ name
    | Ok (Goal_event_row.Person name) -> "person:" ^ name
    | Ok (Goal_event_row.Service name) -> "service:" ^ name
    | Error (_ : string) -> "unknown" in
  check string "a Worker credential a Keeper owns" "keeper:keeper-c"
    (caller ~role:Masc_domain.Worker ~principal:human "keeper-c");
  check string "a Keeper whose meta predates the schema" "keeper:keeper-old"
    (caller ~role:Masc_domain.Worker ~principal:human "keeper-old");
  check string "a service credential a Keeper owns" "keeper:keeper-c"
    (caller ~role:Masc_domain.Worker ~principal:service "keeper-c");
  check string "a member's Worker credential" "person:session-name"
    (caller ~role:Masc_domain.Worker ~principal:human "alice");
  check string "a service's credential" "service:session-name"
    (caller ~role:Masc_domain.Worker ~principal:service "ci");
  check string "an operator credential is the person, whatever its name" "person:session-name"
    (caller ~role:Masc_domain.Admin ~principal:human "keeper-c");
  check string "an unreadable registry entry leaves the kind unknown" "unknown"
    (caller ~role:Masc_domain.Worker ~principal:human "keeper-broken"))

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
  check bool "a measurement is refused" false
    (Tool_result.is_success
       (dispatch "masc_goal_measure" (measurement_fields config goal_id "1" "note:unknown caller")));
  check string "nothing was written" bytes (Fs_compat.load_file path);
  (match Goal_measurement.load config with
   | Ok [] -> ()
   | Ok (_ :: _) -> fail "a refused measurement was stored"
   | Error detail -> fail detail);
  check bool "a read still answers" true
    (Tool_result.is_success (dispatch "masc_goal_list" [ "goal_id", `String goal_id ])))

(* Each recorded measurement adds one measured row, and the call that
   recorded it moves the row to the ledger. The rows keep every observation
   in the order it was recorded and stay with their own Goal, while the
   store keeps only the latest one per Goal. A measurement leaves the Goal
   row as it was, and a refused one writes nothing to goals.json. *)
let test_each_measurement_adds_one_measured_row_in_order () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Measured three times" in
  let other_id = create config (Person_client "planner") "Measured once" in
  let before = goal config goal_id in
  let measure_now entry goal_id value evidence =
    let recorded = measure config entry goal_id value evidence in
    check int "the recording call moved its row" 0 (List.length (pending_events config));
    recorded in
  let first = measure_now (Keeper_turn "keeper-a") goal_id "1 of 3" "note:first count" in
  let other = measure_now (Person_client "operator") other_id "7" "note:the other Goal" in
  let second = measure_now (Person_client "operator") goal_id "2 of 3" "board:p-9" in
  let third = measure_now (Keeper_credential "keeper-b") goal_id "3 of 3" "note:third count" in
  let expected = [ first, "keeper", "keeper-a"; second, "person", "operator";
                   third, "keeper", "keeper-b" ] in
  let measured = rows config ~goal_id "measured" in
  check int "one row per measurement" (List.length expected) (List.length measured);
  List.iteri (fun index ((recorded, kind, id), row) ->
      let label field = Printf.sprintf "measured row %d %s" index field in
      check string (label "measurement_id") (text "id" recorded) (text "measurement_id" row);
      List.iter (fun field -> check string (label field) (text field recorded) (text field row))
        [ "goal_id"; "criterion_revision"; "observed_value"; "evidence"; "recorded_at" ];
      check string (label "actor kind") kind (row |> U.member "actor" |> text "kind");
      check string (label "actor id") id (row |> U.member "actor" |> text "id"))
    (List.combine expected measured);
  (match rows config ~goal_id:other_id "measured" with
   | [ row ] -> check string "the other Goal keeps its own row" (text "id" other) (text "measurement_id" row)
   | other_rows -> failf "expected one row for the other Goal, got %d" (List.length other_rows));
  check bool "the Goal row is unchanged" true (goal config goal_id = before);
  let goals_bytes = Fs_compat.load_file (Goal_store.goals_path config) in
  (match Tool_workspace.dispatch_for_keeper { Tool_workspace.config; agent_name = "keeper-a" }
           ~name:"masc_goal_measure"
           ~args:(`Assoc [ "goal_id", `String goal_id; "criterion_revision", `String "a-stale-revision"
                         ; "observed_value", `String "4 of 3"; "evidence", `String "note:stale" ]) with
   | Some result ->
     check bool "a stale criterion is refused" false (Tool_result.is_success result);
     check string "as a criterion conflict" (Tool_args.error_code_to_string Tool_args.Conflict)
       (Yojson.Safe.from_string (Tool_result.message result) |> text "error_code")
   | None -> fail "unhandled tool masc_goal_measure");
  check string "the refusal writes no Goal state" goals_bytes
    (Fs_compat.load_file (Goal_store.goals_path config));
  check int "the refusal adds no row" (List.length expected) (List.length (rows config ~goal_id "measured"));
  match Goal_measurement.load config with
  | Ok stored ->
    let kept goal_id = List.filter_map (fun (row : Goal_measurement.t) ->
        if String.equal row.goal_id goal_id then Some (row.id, row.actor) else None) stored in
    check (list (pair string string)) "the store keeps the latest, under its actor's name"
      [ text "id" third, "keeper-b" ] (kept goal_id);
    check (list (pair string string)) "the other Goal's latest" [ text "id" other, "operator" ]
      (kept other_id)
  | Error detail -> fail detail)

(* When the ledger refuses the move, the measurement still answers. Its row
   waits in the goals.json outbox although the Goal row did not change, in
   the one queue every Goal write uses, and the next maintenance pass moves
   the waiting rows once each, in commit order. *)
let test_a_refused_measured_row_waits_for_the_next_maintenance_pass () = with_workspace (fun config ->
  let module Recovery = Server_maintenance_delivery_recovery in
  let measured_id = create config (Person_client "planner") "Measured while the ledger is away" in
  let other_id = create config (Person_client "planner") "Also measured meanwhile" in
  let before = goal config measured_id in
  let ledger_path = Goal_store.goal_events_path config in
  let history = Fs_compat.load_file ledger_path in
  let delivered_before = List.length (ledger config) in
  Fs_compat.invalidate_cached_writer ledger_path;
  Sys.remove ledger_path;
  Unix.mkdir ledger_path 0o700;
  let on_measured = measure config (Keeper_turn "keeper-a") measured_id "1" "note:counted while away" in
  let on_other = measure config (Person_client "operator") other_id "2" "note:counted next" in
  let waiting () = List.map (fun (event : Goal_store.pending_event) ->
      Goal_store.event_kind_to_string event.kind, event.goal_id) (pending_events config) in
  check (list (pair string string)) "the measured rows wait in the outbox"
    [ "measured", measured_id; "measured", other_id ] (waiting ());
  check bool "the Goal row is unchanged" true (goal config measured_id = before);
  transition config (Person_client "operator") measured_id "pause";
  check (list (pair string string)) "a later Goal write queues behind them"
    [ "measured", measured_id; "measured", other_id; "goal_phase", measured_id ] (waiting ());
  Unix.rmdir ledger_path;
  Fs_compat.save_file ledger_path history;
  let settled = ref [] in
  let recovery = Recovery.create ~on_settled:(fun ~base_path:_ settlement ->
      settled := settlement :: !settled) () in
  Eio.Switch.run (fun sw -> Recovery.pulse ~sw ~config recovery Goal_effects);
  (match !settled with
   | [ Recovery.Goal_settled (Ok ()) ] -> ()
   | [ Recovery.Goal_settled (Error detail) ] -> fail detail
   | [] | [ Recovery.Broadcast_settled _ ] | _ :: _ :: _ -> fail "expected one Goal settlement");
  check int "the outbox is empty" 0 (List.length (pending_events config));
  let delivered = List.filteri (fun index _ -> index >= delivered_before) (ledger config) in
  check (list (pair string string)) "the pass moves each waiting row once, in commit order"
    [ "measured", measured_id; "measured", other_id; "goal_phase", measured_id ]
    (List.map (fun row -> text "event_type" row, text "goal_id" row) delivered);
  check (list (option string)) "the measured rows name their measurements"
    [ Some (text "id" on_measured); Some (text "id" on_other); None ]
    (List.map (fun row -> U.member "payload" row |> U.member "measurement_id" |> U.to_string_option)
       delivered))

(* Exercise the public recording path at its two durable boundaries. Cancellation
   unwinds the writer's locks; fresh processes read and retry the state it left. *)
type cut = After_measurement_commit | After_ledger_append

let interrupt_measurement ?observe_commit config ~goal_id ~value cut =
  let original = Atomic.get Workspace_hooks.on_goal_projection_mutation_fn in
  let appended = ref false in
  let unsubscribe = Goal_event_observation.subscribe (fun ~base_path ->
    if String.equal base_path config.Workspace_utils.base_path then appended := true) in
  Fun.protect ~finally:(fun () ->
    Atomic.set Workspace_hooks.on_goal_projection_mutation_fn original;
    unsubscribe ()) (fun () ->
    let interrupted = ref false in
    Atomic.set Workspace_hooks.on_goal_projection_mutation_fn (fun ~base_path ->
      original ~base_path;
      if String.equal base_path config.base_path
         && (match cut with After_measurement_commit -> true | After_ledger_append -> !appended)
      then (interrupted := true; raise (Eio.Cancel.Cancelled Exit)));
    let current = goal config goal_id in
    (match Goal_measurement.record ?observe_commit config ~goal_id ~criterion_revision:current.criterion_revision
       ~observed_value:value ~evidence:"note:observed at source" ~actor:(Keeper "observer") with
     | exception Eio.Cancel.Cancelled Exit -> ()
     | Ok _ -> fail "the writer returned past the requested boundary"
     | Error why -> fail (Goal_measurement.error_to_string why));
    check bool "recording reached its durable boundary" true !interrupted)

let read_latest config goal_id =
  match Goal_measurement.latest_for_goal (Goal_measurement.load config) (goal config goal_id) with
  | Ok (Some row) -> row
  | Ok None -> fail "the committed measurement was absent"
  | Error message -> fail message

let test_same_observation_while_previous_intent_is_pending () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Compare committed evidence" in
  let criterion_revision = (goal config goal_id).criterion_revision in
  let captured = ref None in
  interrupt_measurement ~observe_commit:(fun r -> captured := Some r) config ~goal_id ~value:"first reading" After_measurement_commit;
  let pending = pending_events config in
  check int "the earlier measurement is still pending" 1 (List.length pending);
  let captured = Option.get !captured in
  check string "the originating turn received the committed row before cancellation"
    (List.hd pending).Goal_store.event_id captured.measurement.id;
  check bool "the interrupted first observation had new content" true captured.changed_content;
  let record observed_value =
    match Goal_measurement.record config ~goal_id ~criterion_revision ~observed_value
      ~evidence:"note:observed at source" ~actor:(Goal_event_row.Keeper "observer") with
    | Ok receipt -> receipt | Error why -> fail (Goal_measurement.error_to_string why) in
  let same = record "first reading" and next_value = "different reading" in
  let changed = record next_value in
  check bool "repeat of the still-pending content creates no fresh progress" false same.changed_content;
  check bool "changed content earns a new revision" true changed.changed_content;
  check string "the same content uses the canonical revision"
    (Goal_event_row.measurement_content_revision ~goal_id ~criterion_revision ~observed_value:(reading "first reading")
       ~evidence:"note:observed at source") (Goal_measurement.content_revision same.measurement);
  let measured = ledger_rows config ~goal_id "measured" in
  check int "every observed measurement reaches history" 3 (List.length measured);
  List.iter (fun row ->
    check string "ledger identity is the immutable original measurement identity"
      (U.member "payload" row |> text "measurement_id") (text "event_id" row)) measured;
  check (list string) "actual observed values remain ordered"
    ["first reading"; "first reading"; next_value]
    (List.map (fun row -> U.member "payload" row |> text "observed_value") measured))

let recover_in_fresh_process config ~goal_id ~latest =
  let program = Sys.executable_name in
  let argv = [| program; "--recover-measurement"; config.Workspace_utils.base_path;
                goal_id; latest |] in
  let pid = Unix.create_process program argv Unix.stdin Unix.stdout Unix.stderr in
  match snd (Masc_test_deps.waitpid_nointr pid) with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED code -> failf "measurement recovery exited %d" code
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> failf "measurement recovery signal %d" signal

let recover_measurement directory goal_id expected =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Time_compat.set_clock (Eio.Stdenv.clock env);
    Eio_context.set_clock (Eio.Stdenv.clock env);
    let config = Workspace.default_config directory in
    let before = read_latest config goal_id in
    if Goal_reading.display before.observed_value <> expected then failwith "pending latest disagrees after restart";
    (match Goal_store.flush_pending_events config with
     | Ok () -> () | Error detail -> failwith detail);
    let after = read_latest config goal_id in
    if after.id <> before.id then failwith "replay replaced the measurement identity")

let test_measurement_commit_survives_each_delivery_boundary () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Recover measurements" in
  interrupt_measurement config ~goal_id ~value:"M1" After_measurement_commit;
  check int "durable intent before the snapshot and ledger writes" 1 (List.length (pending_events config));
  check bool "first snapshot has not been written" false (Sys.file_exists (Goal_measurement.path config));
  check int "first ledger append has not occurred" 0 (List.length (rows config ~goal_id "measured"));
  let first = read_latest config goal_id in
  check string "committed M1 is immediately readable" "M1" (Goal_reading.display first.observed_value);
  (* M2 is committed before M1 has drained. The append writes both, and the
     pre-ack cancellation retains both original IDs. *)
  interrupt_measurement config ~goal_id ~value:"M2" After_ledger_append;
  let pending = pending_events config in
  check int "both identities still await acknowledgement" 2 (List.length pending);
  let identities () = ledger config |> List.filter_map (fun row ->
    if U.member "event_type" row = `String "measured" && U.member "goal_id" row = `String goal_id
    then Some (text "event_id" row, text "measurement_id" (U.member "payload" row)) else None) in
  let second = read_latest config goal_id in
  let committed = identities () in
  check (list string) "measurements in commit order" [ first.id; second.id ] (List.map snd committed);
  check (list string) "ledger IDs are the durable pending IDs"
    (List.map (fun (event : Goal_store.pending_event) -> event.event_id) pending)
    (List.map fst committed);
  recover_in_fresh_process config ~goal_id ~latest:"M2";
  recover_in_fresh_process config ~goal_id ~latest:"M2";
  check int "both identities acknowledged" 0 (List.length (pending_events config));
  check (list (pair string string)) "two restarts leave the same two rows" committed (identities ()))

let test_criterion_and_deletion_during_measurement_recovery () = with_workspace (fun config ->
  let planner = Person_client "planner" in
  let goal_id = create config planner "Change criterion during recovery" in
  interrupt_measurement config ~goal_id ~value:"before edit" After_measurement_commit;
  let original = read_latest config goal_id in
  ignore (call config planner "masc_goal_upsert"
    [ "id", `String goal_id; "measure", Goal_measure.to_yojson (Goal_measure_fixture.done_when "2") ]);
  (match Goal_store.flush_pending_events config with Ok () -> () | Error why -> fail why);
  let current = goal config goal_id in
  (match Goal_measurement.load config with
   | Error why -> fail why
   | Ok rows ->
       check bool "last observation remains stored for its own revision" true
         (List.exists (fun (item : Goal_measurement.t) -> item.id = original.id) rows);
       check bool "new criterion does not inherit the old observation" true
         (Goal_measurement.latest_for_goal (Ok rows) current = Ok None));
  let deleted_id = create config planner "Delete before measurement delivery" in
  interrupt_measurement config ~goal_id:deleted_id ~value:"before delete" After_measurement_commit;
  (match Goal_store.delete_goal config ~goal_id:deleted_id with
   | Ok _ -> () | Error error -> fail (Goal_store.delete_goal_error_to_string error));
  (match Goal_store.flush_pending_events config with Ok () -> () | Error why -> fail why);
  check int "committed history survives Goal deletion" 1
    (List.length (rows config ~goal_id:deleted_id "measured"));
  match Goal_measurement.load config with
  | Error why -> fail why
  | Ok rows -> check bool "recovery does not restore a deleted Goal's latest row" false
      (List.exists (fun (item : Goal_measurement.t) -> String.equal item.goal_id deleted_id) rows))

(* A job of the shared pool reads the measurements, and the holder of the Goal
   lock may need that pool to go on. So a read does not wait for the lock, also
   while a measurement is still in the outbox. *)
let test_a_pending_measurement_is_read_while_the_goal_lock_is_held () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Measured under a held lock" in
  interrupt_measurement config ~goal_id ~value:"M1" After_measurement_commit;
  Eio.Switch.run (fun sw ->
    let held, hold = Eio.Promise.create () in
    let released, release = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Workspace_utils.with_file_lock config (Goal_store.goals_path config) (fun () ->
        Eio.Promise.resolve hold ();
        Eio.Promise.await released));
    Eio.Promise.await held;
    Fun.protect ~finally:(Eio.Promise.resolve release) (fun () ->
      check string "the committed measurement is read" "M1"
        (Goal_reading.display (read_latest config goal_id).observed_value))))

let test_measurement_owns_the_revision () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Exclusive measurement revision" in
  let path = Goal_store.goals_path config in
  let bytes = Fs_compat.load_file path in
  let effects (current : Goal_store.goal) () =
    let criterion_revision = current.criterion_revision in
    [ Goal_event_row.Measured { measurement_id="observation"; criterion_revision;
        observed_value=reading "one"; evidence="note:seen"; by=Person "planner";
        recorded_at=current.updated_at };
      Goal_event_row.Criterion_reviewed {request_id="review";criterion_revision;verdict=Deferred} ] in
  (match Goal_store.transact_goal ~effects config ~goal_id (fun current -> Ok (current,())) with
   | Error (Goal_store.Rejected _) -> ()
   | Error error -> fail (Goal_store.write_error_to_string error)
   | Ok _ -> fail "another event shared the measurement revision");
  check string "an ambiguous transaction cannot change the primary" bytes (Fs_compat.load_file path);
  let effects (current : Goal_store.goal) () =
    [Goal_event_row.Measured {measurement_id="padded-reference";
      criterion_revision=current.criterion_revision; observed_value=reading "one";
      evidence=" note:seen "; by=Person "planner"; recorded_at=current.updated_at}] in
  (match Goal_store.transact_goal ~effects config ~goal_id (fun current -> Ok (current,())) with
   | Error (Goal_store.Rejected _) -> ()
   | Error error -> fail (Goal_store.write_error_to_string error)
   | Ok _ -> fail "a measurement unreadable by the snapshot reached the outbox");
  check string "a malformed measurement leaves the primary unchanged" bytes (Fs_compat.load_file path);
  check bool "a later snapshot load remains usable" true (Result.is_ok (Goal_measurement.load config)))

let test_pending_measurement_and_ledger_agree () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "One decoded measurement" in
  interrupt_measurement config ~goal_id ~value:"first" After_measurement_commit;
  let state = match Goal_store.load_source config with
    | Available state -> state
    | Unavailable _ | Uninitialized -> fail "expected a pending Goal measurement" in
  let row = match state.pending_events with
    | [row] -> row | _ -> fail "expected a single measured row" in
  let change key value = `Assoc ((key,value) :: List.remove_assoc key (U.to_assoc row.payload)) in
  List.iter (fun (label,payload) ->
    let changed = {row with payload} in
    Goal_store.write_state config {state with pending_events=[changed]};
    let line = Goal_store.pending_event_to_yojson changed |> Yojson.Safe.to_string in
    check bool (label ^ " refused by the ledger") true (Result.is_error (Goal_event_row.ledger_row_of_line line));
    check bool (label ^ " refused by the snapshot") true (Result.is_error (Goal_measurement.load config)))
    ["unknown field", change "unexpected" (`String "extra");
     "invalid evidence", change "evidence" (`String "artifact:../wrong");
     "another measurement", change "measurement_id" (`String "some-other-id");
     "nonpreceding bound", change "previous_measurement_bound" (`Int row.store_revision)];
  Goal_store.write_state config state;
  check string "the intact receipt is still usable" row.event_id (read_latest config goal_id).id)

(* goals.json keeps a control character as a space, so this value is blank to
   the pass that moves rows to the ledger. Kept in the outbox, the row would
   stop that pass and every later measurement, of all Goals. *)
let test_a_measurement_the_ledger_would_refuse_is_not_kept () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "One unreadable value" in
  let record observed_value =
    Goal_measurement.record config ~goal_id
      ~criterion_revision:(goal config goal_id).criterion_revision ~observed_value
      ~evidence:"note:observed at source" ~actor:(Goal_event_row.Person "planner") in
  (match record "\001" with
   | Error _ -> ()
   | Ok _ -> fail "a measurement that the ledger cannot read was kept");
  (match record "one" with
   | Ok _ -> ()
   | Error why -> fail (Goal_measurement.error_to_string why));
  check (list string) "the readable measurement reached the ledger" ["one"]
    (List.map (text "observed_value") (rows config ~goal_id "measured")))

(* goals.json keeps a control character as a space. The same title sent again
   is the same criterion: it earns no new revision, and the review that the
   first write asked for is about the Goal that is kept. *)
let test_a_title_with_control_characters_is_one_criterion () = with_workspace (fun config ->
  let upsert more =
    call config (Person_client "planner") "masc_goal_upsert"
      (("title", `String "\027[1mShip it\027[0m") :: more) in
  let created = upsert
    [ "measure", Goal_measure.to_yojson (Goal_measure_fixture.done_when "1")
    ; "procedure", `String "ledger-owner/source.txt" ] in
  let goal_id = text "goal_id" created in
  let revision = (goal config goal_id).criterion_revision in
  check string "the review is asked for the stored criterion" revision
    (U.member "criterion_review" created |> text "criterion_revision");
  ignore (upsert ["id", `String goal_id]);
  check string "the same title keeps its criterion revision" revision
    (goal config goal_id).criterion_revision)

(* Terminal output quoted in a measurement. The evidence reference and the
   comparison with the previous reading are about the words that goals.json
   keeps, so the same reading is not new twice. *)
let test_a_measurement_that_quotes_a_terminal_is_recorded () = with_workspace (fun config ->
  let goal_id = create config (Person_client "planner") "Read a terminal" in
  let criterion_revision = (goal config goal_id).criterion_revision in
  let record () =
    match Goal_measurement.record config ~goal_id ~criterion_revision
        ~observed_value:"\027[32m42\027[0m" ~evidence:"note:printed by the run\007"
        ~actor:(Keeper "observer") with
    | Ok receipt -> receipt
    | Error why -> fail (Goal_measurement.error_to_string why) in
  let first = record () in
  let again = record () in
  check (list bool) "only the first reading is new" [true; false]
    [first.changed_content; again.changed_content];
  check (list (pair string string)) "both rows reached the ledger in the form that is kept"
    (List.init 2 (fun _ -> " [32m42 [0m", "note:printed by the run"))
    (List.map (fun row -> text "observed_value" row, text "evidence" row)
       (rows config ~goal_id "measured")))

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
  match Sys.argv with
  | [| _; "--recover-measurement"; directory; goal_id; latest |] ->
      recover_measurement directory goal_id latest
  | _ ->
  run "goal_ledger_rows"
    [ ( "rows",
        [ test_case "each move names its phases, actor and cause" `Quick
            test_each_move_names_its_phases_actor_and_cause
        ; test_case "a published criterion review adds one row" `Quick
            test_published_criterion_review_adds_one_row
        ; test_case "interrupted criterion publication recovers once" `Quick
            test_review_survives_interrupted_publication
        ; test_case "a retained criterion row reloads and delivers once" `Quick
            test_a_retained_criterion_row_reloads_and_delivers_once
        ; test_case "repeat of a pending measurement keeps history and semantic revision" `Quick test_same_observation_while_previous_intent_is_pending
        ; test_case "each measurement adds one measured row in order" `Quick
            test_each_measurement_adds_one_measured_row_in_order
        ; test_case "a refused measured row waits for the next maintenance pass" `Quick
            test_a_refused_measured_row_waits_for_the_next_maintenance_pass
        ; test_case "measurement commit survives snapshot, ledger and acknowledgement boundaries" `Quick
            test_measurement_commit_survives_each_delivery_boundary
        ; test_case "criterion edits and deletion while a measurement is pending" `Quick
            test_criterion_and_deletion_during_measurement_recovery
        ; test_case "a pending measurement is read while the Goal lock is held" `Quick
            test_a_pending_measurement_is_read_while_the_goal_lock_is_held
        ; test_case "a measurement owns its revision" `Quick test_measurement_owns_the_revision
        ; test_case "snapshot and ledger refuse the same invalid measurement" `Quick
            test_pending_measurement_and_ledger_agree
        ; test_case "a measurement the ledger would refuse is not kept" `Quick
            test_a_measurement_the_ledger_would_refuse_is_not_kept
        ; test_case "a title with control characters is one criterion" `Quick
            test_a_title_with_control_characters_is_one_criterion
        ; test_case "a measurement that quotes a terminal is recorded" `Quick
            test_a_measurement_that_quotes_a_terminal_is_recorded
        ; test_case "a phase row needs a phase move" `Quick test_a_phase_row_needs_a_phase_move
        ; test_case "a credential acts for its owner" `Quick test_a_credential_acts_for_its_owner
        ; test_case "an unknown caller writes no Goal" `Quick test_an_unknown_caller_writes_no_goal
        ] ) ]
