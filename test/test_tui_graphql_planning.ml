(** Stage 4 TUI GraphQL planning contract tests (RFC #57418 §3.4 & §5).

    Exercises the exact query generated from
    [lib/masc_tui/protocol/planning_graphql.atd] against live
    [Masc_test_graphql.handle_query] and decodes the server's JSON response
    through [Masc_tui_protocol.Wire_planning.decode_planning_graphql]. *)

module Graphql_planning = Masc.Graphql_planning
module Workspace = Masc.Workspace
module Wire_planning = Masc_tui_protocol.Wire_planning
module Wire_goals = Masc_tui_protocol.Wire_goals
module Planning_query = Masc_tui_protocol.Planning_graphql_query
module Planning_t = Masc_tui_protocol.Planning_graphql_t
module Planning_j = Masc_tui_protocol.Planning_graphql_j
module Normalize = Masc_tui_protocol.Planning_graphql_normalize

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_planning_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_planning.invalidate_planning_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~env ~base_path ~config)

let with_workspace f = with_workspace_env (fun ~env:_ ~base_path ~config -> f ~base_path ~config)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 then true
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.equal (String.sub haystack i nlen) needle then true
      else loop (i + 1)
    in
    loop 0

(* 1. Execute both formatted and compacted generated queries against the live
      OCaml Graphql_api server with all 3 measure union variants, a suspended
      Paused goal carrying Resume_verifying, and a task in the backlog, then
      decode the real server JSON through Wire_planning.decode_planning_graphql. *)
let test_live_graphql_snapshot_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let count_measure =
    Goal_measure.count
      ~noun:(ok_or_fail "noun" (Goal_measure.make_label "stacks"))
      ~total:(ok_or_fail "total" (Goal_measure.make_count 3))
  in
  let quantity_measure =
    Goal_measure.quantity
      ~unit:(ok_or_fail "unit" (Goal_measure.make_label "ms"))
      ~direction:Goal_measure.At_most
      ~target:(ok_or_fail "target" (Goal_measure.make_finite 50.0))
  in
  let done_when_measure =
    Goal_measure.done_when
      ~condition:
        (ok_or_fail "condition" (Goal_measure.make_label "All 4 tests pass"))
  in
  let upsert ~id ~title ~measure ~procedure ~priority =
    match
      Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id ~title
        ~measure ~procedure ~priority ()
    with
    | Ok (goal, _, _) -> goal
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let g1 =
    upsert ~id:"goal-count" ~title:"Count Goal" ~measure:count_measure
      ~procedure:"Merge 3 stacks" ~priority:1
  in
  let g2 =
    upsert ~id:"goal-qty" ~title:"Quantity Goal" ~measure:quantity_measure
      ~procedure:"Check p95" ~priority:2
  in
  let g3 =
    upsert ~id:"goal-done" ~title:"DoneWhen Goal" ~measure:done_when_measure
      ~procedure:"Run suite" ~priority:3
  in
  let paused_g2 =
    { g2 with phase = Goal_phase.Paused Goal_phase.Resume_verifying }
  in
  Goal_store.write_state config
    {
      version = 4;
      updated_at = g3.updated_at;
      goals = [ g1; paused_g2; g3 ];
      pending_events = []; measurement_revision_bound = None;
    };
  ignore
    (Masc_test_deps.add_task config ~title:"TUI backlog task" ~priority:2
       ~description:"stage 4 parity");
  Graphql_planning.invalidate_planning_cache ~base_path ();
  List.iter
    (fun (label, query_text) ->
      let resp =
        Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
          ~allow_mutations:false ~query:query_text ()
      in
      (match resp.status with
      | `OK -> ()
      | `Bad_request ->
          Alcotest.failf "%s returned 400: %s" label resp.body);
      let json = Yojson.Safe.from_string resp.body in
      let goals, counts =
        ok_or_fail label (Wire_planning.decode_planning_graphql json)
      in
      Alcotest.(check int) (label ^ " 3 goals") 3 (List.length goals);
      let by_id id =
        match List.find_opt (fun (g : Wire_goals.goal) -> g.id = id) goals with
        | Some g -> g
        | None -> Alcotest.failf "%s missing goal %s" label id
      in
      let dg1 = by_id "goal-count" in
      let dg2 = by_id "goal-qty" in
      let dg3 = by_id "goal-done" in
      Alcotest.(check string) (label ^ " count measure") "3 stacks" dg1.measure;
      Alcotest.(check string) (label ^ " quantity measure") "<= 50 ms" dg2.measure;
      Alcotest.(check string)
        (label ^ " done_when measure") "All 4 tests pass" dg3.measure;
      Alcotest.(check bool)
        (label ^ " paused resume verifying") true
        (dg2.phase = Wire_goals.Paused Wire_goals.Resume_verifying);
      Alcotest.(check int) (label ^ " backlog todo = 1") 1 counts.todo)
    [ ("formatted query", Planning_query.query)
    ; ("compact query", Planning_query.compact_query)
    ]

(* 2b. The refusal a Goal card shows is read from the verification ledger. It
      belongs to the criterion it was given for: a later criterion has none, and
      a ledger that cannot be read says so instead of saying nothing. *)
let test_live_refusal_is_read_from_the_ledger () =
  with_workspace @@ fun ~base_path ~config ->
  let save ?id procedure =
    match
      Goal_store.upsert_goal_with_events config
        ~actor:(Goal_event_row.Person "tester") ?id ~title:"Refused Goal"
        ~measure:
          (Goal_measure.done_when
             ~condition:
               (ok_or_fail "condition"
                  (Goal_measure.make_label "All 4 tests pass")))
        ~procedure ()
    with
    | Ok (goal, _, _) -> goal
    | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)
  in
  let read_goal () =
    Graphql_planning.invalidate_planning_cache ~base_path ();
    let resp =
      Masc_test_graphql.handle_query ~config
        ~caller:(Masc_test_deps.operator_caller ()) ~allow_mutations:false
        ~query:Planning_query.compact_query ()
    in
    let goals, _ =
      ok_or_fail "planning"
        (Wire_planning.decode_planning_graphql
           (Yojson.Safe.from_string resp.body))
    in
    match goals with
    | [ (goal : Wire_goals.goal) ] -> goal
    | goals -> Alcotest.failf "expected one goal, got %d" (List.length goals)
  in
  let module Write = Masc_tui_protocol.Wire_goal_transition in
  let expected_workspace : Masc_tui_protocol.Wire_common.expected_workspace =
    { base_path = Unix.realpath base_path; masc_root = Unix.realpath (Workspace.masc_dir config) }
  in
  let prepare goal = Write.for_goal ~goal ~action:Wire_goals.Request_complete ~expected_workspace in
  let body goal =
    match prepare goal with
    | Ok request -> Write.encode request
    | Error _ -> Alcotest.fail "cannot prepare a verification request from a readable Goal"
  in
  let submit args =
    let ctx : Masc.Workspace_types.context = { config; agent_name = "tester" } in
    Masc.Workspace_goals.handle_goal_transition ~actor:(Goal_event_row.Person "tester")
      ~tool_name:"masc_goal_transition" ~start_time:(Tool_timing.start ()) ctx args
  in
  let goal = save "Run suite" in
  let first = read_goal () in
  let first_request = body first in
  Alcotest.(check bool) "no measurement exists yet" true
    (first.measurement = Wire_goals.Measurement_not_recorded);
  let record observed_value evidence =
    match Goal_measurement.record config ~goal_id:goal.id
            ~criterion_revision:goal.criterion_revision ~observed_value ~evidence
            ~actor:(Goal_event_row.Person "tester") with
    | Ok receipt -> receipt.measurement
    | Error err -> Alcotest.fail (Goal_measurement.error_to_string err)
  in
  ignore (record "1 of 4" "note:first run");
  let latest = record "4 of 4" "note:second run" in
  let measured = read_goal () in
  Alcotest.(check bool) "the latest value stays with the evidence of that run" true
    (measured.measurement = Wire_goals.Measurement_reported
       { observed_value = "4 of 4"; evidence = "note:second run";
         actor = "tester"; recorded_at = latest.recorded_at });
  Alcotest.(check bool) "a value reaching the target does not advance the phase" true
    (first.phase = measured.phase);
  let criterion = Goal_store.criterion_of_goal goal in
  let request_id =
    match
      Goal_verification.mark_proof_pending config ~goal_id:goal.id ~criterion
    with
    | Ok
        { Goal_verification.completion =
            Goal_verification.Proof_pending { request_id; _ }
        ; _
        } ->
        request_id
    | Ok _ -> Alcotest.fail "proof request is not pending"
    | Error detail -> Alcotest.fail detail
  in
  let pending = read_goal () in
  Alcotest.(check bool) "a pending proof binds the next request without refusing it" true
    (pending.proof = Wire_goals.Proof_observed { request_id; refusal = None });
  Alcotest.(check bool) "a new request between read and write prevents a stale submission" false
    (Tool_result.is_success (submit first_request));
  let verdict : Goal_verification.verdict =
    { outcome = Goal_verification.Refuted { reason = "R-1" }
    ; request_id
    ; criterion
    ; verification_run_id = "run-1"
    ; authority =
        Masc_domain.System_llm_agent { agent_run_id = "goal-verifier" }
    ; evidence = "fixture evidence"
    ; recorded_at = "2026-12-24T07:00:00Z"
    }
  in
  ignore
    (ok_or_fail "verdict"
       (Goal_verification.record_proof_verdict config ~goal_id:goal.id verdict));
  Alcotest.(check bool)
    "the verifier's reason reaches the card" true
    ((read_goal ()).proof = Wire_goals.Proof_observed { request_id; refusal = Some "R-1" });
  let before_edit = body (read_goal ()) in
  let revised = save ~id:goal.id "Run suite twice" in
  Alcotest.(check bool)
    "the edit starts a new criterion" false
    (String.equal revised.criterion_revision goal.criterion_revision);
  Alcotest.(check bool) "an earlier measurement is not current after changing the procedure"
    true ((read_goal ()).measurement = Wire_goals.Measurement_not_recorded);
  let after_edit = read_goal () in
  Alcotest.(check bool) "the earlier verdict no longer refuses but its request still binds" true
    (after_edit.proof = Wire_goals.Proof_observed { request_id; refusal = None });
  Alcotest.(check bool) "the earlier criterion cannot be submitted" false
    (Tool_result.is_success (submit before_edit));
  Alcotest.(check bool) "the current criterion with the last observed request can proceed" true
    (Tool_result.is_success (submit (body after_edit)));
  Fs_compat.save_file (Goal_verification.verifications_path config) "not JSON";
  let unreadable = read_goal () in
  match unreadable.proof with
  | Wire_goals.Proof_unreadable _ ->
      Alcotest.(check bool) "a ledger error cannot authorize a fresh proof request" true
        (Result.is_error (prepare { unreadable with phase = Executing }))
  | Wire_goals.Proof_idle | Wire_goals.Proof_observed _ ->
      Alcotest.fail "an unreadable ledger must not read as no refusal"

(* 2. Corrupted goals.json resolves to GoalStoreUnavailable union on the server
      and decodes to an explicit diagnostic Error in the TUI. *)
let test_live_graphql_unavailable_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let goals_file = Goal_store.goals_path config in
  Out_channel.with_open_bin goals_file (fun oc -> output_string oc "{broken");
  Graphql_planning.invalidate_planning_cache ~base_path ();
  let resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Planning_query.compact_query ()
  in
  (match resp.status with
  | `OK -> ()
  | `Bad_request -> Alcotest.failf "expected 200 OK, got 400: %s" resp.body);
  let json = Yojson.Safe.from_string resp.body in
  match Wire_planning.decode_planning_graphql json with
  | Ok _ -> Alcotest.fail "expected GoalStoreUnavailable to fail closed"
  | Error msg ->
      Alcotest.(check bool)
        "error names NOT_JSON" true
        (contains_substring ~needle:"NOT_JSON" msg);
      Alcotest.(check bool)
        "error names goals.json path" true
        (contains_substring ~needle:goals_file msg);
      Alcotest.(check bool)
        "error names RESET_GOAL_STORE" true
        (contains_substring ~needle:"RESET_GOAL_STORE" msg)

let test_terminal_work_receipts () =
  let open Masc_tui_protocol in
  let module Record = Wire_goal_record in
  let module Write = Wire_mcp_write in
  with_workspace_env @@ fun ~env ~base_path ~config ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.ensure_rng_initialized ();
  let clock = Eio.Stdenv.clock env in
  Masc.Mcp_server_eio.set_clock clock;
  Masc.Mcp_server_eio.set_net (Eio.Stdenv.net env);
  let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path () in
  ignore (Workspace.bind_session config ~agent_name:"test-operator" ~capabilities:[] ());
  let workspace : Wire_common.expected_workspace =
    { base_path = Unix.realpath base_path; masc_root = Unix.realpath (Workspace_utils.masc_dir config) }
  in
  let deliver ?(sender = Masc_test_deps.operator_principal) body =
    let reply =
      Masc.Mcp_server_eio.handle_request ~sw ~clock ~sender
        state (Mcp_request_body.parse (Yojson.Safe.to_string body))
    in
    let member = Yojson.Safe.Util.member in
    Alcotest.(check bool) "RPC correlation" true (Yojson.Safe.equal (member "id" body) (member "id" reply));
    ok_or_fail "wire result" (Wire_common.validate_response_json reply);
    reply
  in
  let send id tool_name arguments decode =
    let body = Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`String id) ~tool_name ~arguments in
    let reply = deliver body in
    match decode reply with
    | Ok (Write.Recorded receipt) -> receipt
    | Ok (Write.Refused reason | Write.Unconfirmed reason) -> Alcotest.failf "%s: %s" tool_name reason
    | Error issue -> Alcotest.failf "%s: %s (%s)" tool_name issue (Yojson.Safe.to_string reply)
  in
  let measure =
    Goal_measure.count
      ~noun:(ok_or_fail "noun" (Goal_measure.make_label "boxes"))
      ~total:(ok_or_fail "total" (Goal_measure.make_count 3))
  in
  let title = "Count stock" and procedure = "Count the boxes" in
  let saved = send "create-goal" "masc_goal_upsert"
      (Wire_goals.encode_goal_upsert ~title ~measure ~procedure ~priority:1 ~expected_workspace:workspace ())
      (Wire_goal_save.decode ~id:None ~title ~measure:(Some measure) ~procedure
         ~priority:(Some 1) ~due_date:Wire_goals.Keep_due_date) in
  Alcotest.(check bool) "the creation event reached the ledger" true (saved.events = Wire_goal_save.Recorded);
  let goal_id = saved.goal_id in
  let goal = match Goal_store.find_goal config ~goal_id with
    | Goal_store.Goal_found value -> value
    | Goal_store.Goal_absent | Goal_store.Store_unavailable _ -> Alcotest.fail "missing saved Goal" in
  let dated = "Dated stock" in
  let save_dated request ?id due_date =
    let receipt = send request "masc_goal_upsert"
        (Wire_goals.encode_goal_upsert ?id ~title:dated ~measure ~procedure ~priority:1 ~due_date
           ~expected_workspace:workspace ())
        (Wire_goal_save.decode ~id ~title:dated ~measure:(Some measure) ~procedure
           ~priority:(Some 1) ~due_date) in
    match Goal_store.find_goal config ~goal_id:receipt.goal_id with
    | Goal_store.Goal_found value -> receipt.goal_id, value.due_date
    | Goal_store.Goal_absent | Goal_store.Store_unavailable _ -> Alcotest.fail "missing dated Goal" in
  let id, created = save_dated "dated-create" (Wire_goals.Set_due_date "2027-01-31") in
  let stored = Alcotest.(check (option string)) in
  stored "a new Goal stores its date" (Some "2027-01-31") created;
  stored "an edit that keeps the date leaves it stored" (Some "2027-01-31")
    (snd (save_dated "dated-keep" ~id Wire_goals.Keep_due_date));
  stored "an edit that clears the date removes it" None
    (snd (save_dated "dated-clear" ~id Wire_goals.Clear_due_date));
  let creation_request_id = "stock-task-request" and title = "Count the first shelf" in
  let read_only =
    let allowed_effects = Authz_types.Effect_scope.only
        (Authz_types.Effect.Set.singleton Authz_types.Effect.Read_state) in
    let scope = { Authz_types.Authorization_scope.all with allowed_effects } in
    Masc_test_deps.gate_principal ~role:Masc_domain.Admin
      ~pat_binding:(Authz_types.Pat_binding.Pat { scope; expires_at = None }) "reader"
  in
  let before = (Workspace.read_backlog config).version in
  let must_refuse sender id arguments =
    let body = Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`String id)
        ~tool_name:"masc_add_task" ~arguments in
    let reply = deliver ~sender body in
    let open Yojson.Safe.Util in
    let call = reply |> member "result" |> member "_meta" |> member Masc.Mcp_server.tool_call_meta_key in
    Alcotest.(check string) "the server refused before calling the handler" "proven_pre_effect"
      (call |> member "effect_disposition" |> to_string);
    (match Wire_task_write.create ~creation_request_id ~title ~priority:2 ~description:None
             ~goal_id:(Some goal_id) ~workspace reply with
     | Ok (Write.Refused reason) -> Alcotest.(check bool) "reason supplied" true (String.trim reason <> "")
     | Ok (Write.Recorded _) -> Alcotest.fail "refused call reported success"
     | Ok (Write.Unconfirmed reason) | Error reason -> Alcotest.fail reason);
    Alcotest.(check int) "refusal left the backlog untouched" before (Workspace.read_backlog config).version
  in
  must_refuse read_only "read-only"
    (Wire_tasks.encode_task_create ~creation_request_id ~title ~priority:2 ~goal_id
       ~expected_workspace:workspace ());
  must_refuse Masc_test_deps.operator_principal "bad-field"
    (`Assoc ["title", `Bool false]);
  let task_id = send creation_request_id "masc_add_task"
      (Wire_tasks.encode_task_create ~creation_request_id ~title ~priority:2 ~goal_id
         ~expected_workspace:workspace ())
      (Wire_task_write.create ~creation_request_id ~title ~priority:2 ~description:None
         ~goal_id:(Some goal_id) ~workspace) in
  let transition id action =
    send id "masc_transition"
      (Wire_tasks.encode_task_transition ~task_id ~action ~expected_workspace:workspace ())
      (Wire_task_write.transition ~task_id ~action ~workspace)
  in
  Alcotest.(check bool) "claim changed the task" true
    (transition "claim" Wire_tasks.Task_claim = Wire_task_write.Changed);
  Alcotest.(check bool) "release changed the task" true
    (transition "release" Wire_tasks.Task_release = Wire_task_write.Changed);
  Alcotest.(check bool) "duplicate release changed nothing" true
    (transition "again" Wire_tasks.Task_release = Wire_task_write.Unchanged);
  let primary = Workspace.backlog_path config in
  let original = Fs_compat.load_file primary in
  Fun.protect ~finally:(fun () -> Fs_compat.save_file primary original) (fun () ->
    Fs_compat.save_file primary "{";
    let action = Wire_tasks.Task_claim in
    let arguments = Wire_tasks.encode_task_transition ~task_id ~action ~expected_workspace:workspace () in
    let reply = deliver (Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`String "damaged")
        ~tool_name:"masc_transition" ~arguments) in
    (match Wire_task_write.transition ~task_id ~action ~workspace reply with
     | Ok (Write.Unconfirmed _) -> ()
     | Ok (Write.Recorded _ | Write.Refused _) -> Alcotest.fail "I/O failure cannot decide the transition"
     | Error message -> Alcotest.fail message);
    Alcotest.(check string) "no mutation from the mirror" "{" (Fs_compat.load_file primary));
  let request ?(expected_workspace = workspace) ?(criterion_revision = goal.criterion_revision)
      ?(evidence = " note:west shelf ") ?(observed_value = " 3 ") () =
    ok_or_fail "measurement" (Record.make ~goal_id ~criterion_revision
      ~observed_value ~evidence ~expected_workspace)
  in
  let number = ref 0 in
  let dispatch input =
    incr number;
    deliver (Record.body ~modal_submission_id:!number input)
  in
  let refused input =
    let reply = dispatch input in
    let call = Yojson.Safe.Util.(reply |> member "result" |> member "_meta"
      |> member Masc.Mcp_server.tool_call_meta_key) in
    Alcotest.(check string) "measurement refused before recording" "proven_pre_effect"
      Yojson.Safe.Util.(member "effect_disposition" call |> to_string);
    match Record.decode input reply with
    | Ok (Write.Refused _) -> ()
    | Ok (Write.Recorded ()) -> Alcotest.fail "expected a server refusal"
    | Ok (Write.Unconfirmed reason) | Error reason -> Alcotest.fail reason
  in
  refused (request ~expected_workspace:{ workspace with masc_root = workspace.base_path } ());
  refused (request ~criterion_revision:"different" ());
  refused (request ~evidence:"not a reference" ());
  let input = request () in
  let reply = dispatch input in
  (match Record.decode input reply with
   | Ok (Write.Recorded ()) -> ()
   | Ok (Write.Refused reason | Write.Unconfirmed reason) | Error reason -> Alcotest.fail reason);
  let unconfirmed input reply =
    Alcotest.(check bool) "unrelated or incomplete receipt" true
      (Result.is_error (Record.decode input reply))
  in
  unconfirmed (request ~observed_value:"4" ()) reply;
  unconfirmed (request ~evidence:"note:east shelf" ()) reply;
  unconfirmed (request ~criterion_revision:"previous" ()) reply;
  unconfirmed input (`Assoc [ "result", `Assoc [ "isError", `Bool false ] ]);
  (match Goal_measurement.load config with
   | Ok [row] ->
       Alcotest.(check string) "recorded value" "3" (Goal_reading.display row.observed_value);
       Alcotest.(check string) "recorded evidence" "note:west shelf" row.evidence
   | Ok _ -> Alcotest.fail "expected one observation"
   | Error _ -> Alcotest.fail "could not read observations");
  match Goal_store.find_goal config ~goal_id with
  | Goal_store.Goal_found current ->
      Alcotest.(check string) "hitting the target does not complete the goal"
        (Goal_phase.to_string goal.phase) (Goal_phase.to_string current.phase)
  | Goal_store.Goal_absent | Goal_store.Store_unavailable _ ->
      Alcotest.fail "cannot read goal after measuring"

(* 3. Normalizer leaves non-union objects and plain enums intact and fails
      closed on GraphQL errors envelopes. *)
let test_normalizer_and_errors () =
  let normalized =
    Normalize.normalize_unions
      (`Assoc
        [ ("__typename", `String "GoalDoneWhenMeasure")
        ; ("condition", `String "green")
        ])
  in
  Alcotest.(check string)
    "union normalized to 2-elem array"
    {|["GoalDoneWhenMeasure",{"condition":"green"}]|}
    (Yojson.Safe.to_string normalized);
  let err_env =
    `Assoc
      [ ("data", `Null)
      ; ("errors", `List [ `Assoc [ ("message", `String "CanReadState denied") ] ])
      ]
  in
  match Normalize.extract_normalized_data err_env with
  | Ok _ -> Alcotest.fail "expected errors envelope to fail closed"
  | Error msg ->
      Alcotest.(check string) "error message extracted" "CanReadState denied" msg

(* 4. Compile-time atdgen query_root writers round-trip through
      denormalize_unions / wrap_graphql_data into Wire_planning.decode_planning_graphql
      for both PlanningSnapshot and GoalStoreUnavailable, while leaving
      homogeneous JSON lists intact. *)
let test_atdgen_denormalize_roundtrip () =
  let make_goal ~id ~title ~measure ~phase : Planning_t.goal =
    {
      Planning_t.id = "node-" ^ id;
      goal_id = id;
      criterion_revision = "rev-1";
      measurement = Planning_t.GoalMeasurementNotRecorded { criterion_revision = "rev-1" };
      title;
      measure;
      procedure = "Verify criterion";
      due_date = None;
      priority = 1;
      phase;
      last_review_note = None;
      last_review_at = None;
      created_at = "2026-11-20T00:00:00Z";
      updated_at = "2026-11-20T00:00:00Z";
      criterion_review =
        Planning_t.GoalCriterionReviewUnchecked
          { Planning_t.unchecked = true };
      verification =
        Planning_t.GoalVerificationRecord
          { Planning_t.completion =
              Planning_t.GoalCompletionIdle { Planning_t.idle = true } };
    }
  in
  let executing =
    { Planning_t.kind = Planning_t.EXECUTING; resume_phase = None }
  in
  let paused_verifying =
    {
      Planning_t.kind = Planning_t.PAUSED;
      resume_phase = Some Planning_t.Resume_verifying;
    }
  in
  let snap_root : Planning_t.query_root =
    {
      Planning_t.planning =
        Planning_t.PlanningSnapshot
          {
            Planning_t.goals =
              [ make_goal ~id:"g-count" ~title:"Count"
                  ~measure:
                    (Planning_t.GoalCountMeasure
                       { Planning_t.noun = "stacks"; total = 3 })
                  ~phase:executing
              ; make_goal ~id:"g-qty" ~title:"Quantity"
                  ~measure:
                    (Planning_t.GoalQuantityMeasure
                       {
                         Planning_t.unit = "ms";
                         direction = Planning_t.At_most;
                         target = 50.0;
                       })
                  ~phase:paused_verifying
              ; make_goal ~id:"g-done" ~title:"DoneWhen"
                  ~measure:
                    (Planning_t.GoalDoneWhenMeasure
                       { Planning_t.condition = "All 4 tests pass" })
                  ~phase:executing
              ];
            task_backlog =
              {
                Planning_t.todo = 2;
                claimed = 1;
                in_progress = 3;
                awaiting_verification = 4;
                done_count = 5;
                cancelled = 6;
              };
          };
    }
  in
  let snap_env =
    Planning_j.string_of_query_root snap_root
    |> Yojson.Safe.from_string
    |> Normalize.wrap_graphql_data
  in
  let goals, counts =
    ok_or_fail "atdgen snapshot roundtrip"
      (Wire_planning.decode_planning_graphql
         snap_env)
  in
  Alcotest.(check int) "3 goals decoded" 3 (List.length goals);
  let by_id id =
    match List.find_opt (fun (g : Wire_goals.goal) -> String.equal g.id id) goals with
    | Some g -> g
    | None -> Alcotest.failf "missing goal %s" id
  in
  let dg_count = by_id "g-count" in
  let dg_qty = by_id "g-qty" in
  let dg_done = by_id "g-done" in
  Alcotest.(check string) "count measure" "3 stacks" dg_count.measure;
  Alcotest.(check bool) "count phase executing" true
    (dg_count.phase = Wire_goals.Executing);
  Alcotest.(check string) "quantity measure" "<= 50 ms" dg_qty.measure;
  Alcotest.(check bool) "quantity phase paused verifying" true
    (dg_qty.phase = Wire_goals.Paused Wire_goals.Resume_verifying);
  Alcotest.(check string) "done_when measure" "All 4 tests pass" dg_done.measure;
  Alcotest.(check int) "todo" 2 counts.todo;
  Alcotest.(check int) "claimed" 1 counts.claimed;
  Alcotest.(check int) "in_progress" 3 counts.in_progress;
  Alcotest.(check int) "awaiting_verification" 4 counts.awaiting_verification;
  Alcotest.(check int) "done_total" 5 counts.done_total;
  Alcotest.(check int) "cancelled" 6 counts.cancelled;
  let unavailable_root : Planning_t.query_root =
    {
      Planning_t.planning =
        Planning_t.GoalStoreUnavailable
          {
            Planning_t.file = "workspace/goals.json";
            reason = Planning_t.NOT_JSON;
            field = Some "goals";
            mirror =
              {
                Planning_t.status = Planning_t.MIRROR_DECODES;
                goal_count = Some 2;
              };
            reset_step = Planning_t.RESET_GOAL_STORE;
          };
    }
  in
  let unavailable_env =
    Planning_j.string_of_query_root unavailable_root
    |> Yojson.Safe.from_string
    |> Normalize.wrap_graphql_data
  in
  (match
     Wire_planning.decode_planning_graphql
       unavailable_env
   with
  | Ok _ -> Alcotest.fail "expected GoalStoreUnavailable roundtrip error"
  | Error msg ->
      Alcotest.(check bool) "error names NOT_JSON" true
        (contains_substring ~needle:"NOT_JSON" msg);
      Alcotest.(check bool) "error names file" true
        (contains_substring ~needle:"workspace/goals.json" msg);
      Alcotest.(check bool) "error names RESET_GOAL_STORE" true
        (contains_substring ~needle:"RESET_GOAL_STORE" msg));
  let deduped =
    Normalize.denormalize_unions
      (`List
         [ `String "GoalDoneWhenMeasure"
         ; `Assoc
             [ ("__typename", `String "Stale")
             ; ("condition", `String "ok")
             ]
         ])
  in
  Alcotest.(check string)
    "denormalize_unions strips duplicate __typename"
    {|{"__typename":"GoalDoneWhenMeasure","condition":"ok"}|}
    (Yojson.Safe.to_string deduped);
  Alcotest.(check string)
    "homogeneous string list preserved"
    {|["a","b"]|}
    (Yojson.Safe.to_string
       (Normalize.denormalize_unions (`List [ `String "a"; `String "b" ])));
  Alcotest.(check string)
    "homogeneous object list preserved"
    {|[{"x":1},{"x":2}]|}
    (Yojson.Safe.to_string
       (Normalize.denormalize_unions
          (`List
             [ `Assoc [ ("x", `Int 1) ]
             ; `Assoc [ ("x", `Int 2) ]
             ])))

let () =
  Alcotest.run "tui_graphql_planning"
    [ ( "stage4"
      , [ Alcotest.test_case
            "live Graphql_api PlanningSnapshot decodes via atdgen" `Quick
            test_live_graphql_snapshot_roundtrip
        ; Alcotest.test_case
            "a Goal's measurement and proof refusal belong to the current criterion" `Quick
            test_live_refusal_is_read_from_the_ledger
        ; Alcotest.test_case
            "live Graphql_api GoalStoreUnavailable decodes to explicit error"
            `Quick test_live_graphql_unavailable_roundtrip
        ; Alcotest.test_case "read terminal Goal and Task receipts through the MCP server"
            `Quick test_terminal_work_receipts
        ; Alcotest.test_case
            "union normalizer and GraphQL errors envelope" `Quick
            test_normalizer_and_errors
        ; Alcotest.test_case
            "atdgen denormalize_unions round-trips PlanningSnapshot and GoalStoreUnavailable"
            `Quick test_atdgen_denormalize_roundtrip
        ] )
    ]
