(** Contract tests for standalone [Graphql_fusion_runs]
    ([Query.fusionRuns], [Query.fusionRun]).

    Covers RBAC ([CanReadState], fail-closed when [reads_keeper] or
    [board_reader] is absent), RFC [keeper-events-reach-their-readers] D6
    per-Keeper filtering and non-leakage on [fusionRuns] and [fusionRun],
    Board Direct-post privacy, live progress / roster / topology / outcome /
    evidence-post projection, historical evidence, blank-id validation,
    replay status, and per-request snapshot consistency. *)

open Masc
module Board_access = Masc_board_handlers.Board_access

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_fusion_runs_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      (match Sys.readdir path with
       | entries ->
           Array.iter
             (fun name -> remove_tree (Filename.concat path name))
             entries
       | exception Sys_error _ -> ());
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | {
      Unix.st_kind =
        Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK);
      _;
    } ->
      (try Unix.unlink path with Unix.Unix_error _ -> ())

let id_or_fail label = function
  | Ok v -> v
  | Error err -> Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let every_name_declared =
  Masc.Recipient_lookup.make (fun candidate ->
      Ok
        (Result.to_option
           (Board.Agent_id.parse
              (Masc.Recipient_lookup.Candidate.to_string candidate))))

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let prev_base = Sys.getenv_opt "MASC_BASE_PATH" in
  Fun.protect
    ~finally:(fun () ->
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      Fs_compat.clear_fs ();
      (match prev_base with
       | None -> Unix.unsetenv "MASC_BASE_PATH"
       | Some v -> Unix.putenv "MASC_BASE_PATH" v);
      remove_tree base_path)
    (fun () ->
      Unix.putenv "MASC_BASE_PATH" base_path;
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      (match
         Board_dispatch.init_jsonl ~base_path
           ~recipient_lookup:every_name_declared ()
       with
       | Ok () -> ()
       | Error
           ( Board_dispatch.Workspace_mismatch _
           | Board_dispatch.Workspace_binding_refused _ ) ->
           Alcotest.fail "Board_dispatch.init_jsonl refused isolated workspace");
      f ~base_path ~config)

let make_worker_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let make_player_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let make_narrowed_worker_no_read () =
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-fusion-no-read")
  in
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing =
      Auth.Narrowed_by
        { permission_set_id = ps_id
        ; name = "broadcast-only"
        ; permissions =
            Authz_permission_set_event.Permissions.of_list
              [ Masc_domain.CanBroadcast ]
        }
  }

let exec_api ~config ?(caller = Masc_test_deps.operator_caller ())
    ?reads_keeper ?board_reader query =
  let resp =
    Graphql_api.handle_query ~config ~caller ?reads_keeper ?board_reader
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_list json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with `Null -> [] | errs -> to_list errs

let extension_code err =
  let open Yojson.Safe.Util in
  match err |> member "extensions" with
  | `Assoc _ as ext -> ext |> member "code" |> to_string_option
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      None

let create_fusion_post ?(author = "keeper-a") ?(visibility = Board.Internal)
    ?(hearth = "fusion") ?meta_json ?(source = "fusion") ~run_id ~title body =
  let producer =
    match Board.Agent_id.of_string author with
    | Ok id -> id
    | Error err -> Alcotest.fail (Board.show_board_error err)
  in
  let origin : Board.post_origin =
    { turn_ref = None
    ; source = Some source
    ; fusion_run_id = Some run_id
    ; fusion_producer = Some producer
    }
  in
  match
    Board_dispatch.create_post ~author ~title ~content:body ~body
      ~post_kind:Board.Automation_post ~visibility ~hearth ?meta_json ~origin ()
  with
  | Ok post -> Board.Post_id.to_string post.Board.id
  | Error failure ->
      Alcotest.fail (Board.Post_publication_failure.to_string failure)

let exec_standalone ~registry ~reader ~reads_keeper query =
  let module Schema = Gql_field_error.Schema in
  let schema =
    Schema.schema
      (Graphql_fusion_runs.make_fields
         ~authorize:(fun ctx ~parent:_ ~field:_ -> Ok ctx))
  in
  let request = Graphql_fusion_runs.create_request ~registry () in
  let ctx : Graphql_fusion_runs.authorized =
    { request; reader; reads_keeper }
  in
  match Graphql_parser.parse query with
  | Error err -> Alcotest.failf "Graphql_parser.parse failed: %s" err
  | Ok doc -> (
      match Schema.execute schema ctx doc with
      | Ok (`Response json) ->
          Yojson.Safe.from_string (Yojson.Basic.to_string json)
      | Ok (`Stream _) -> Alcotest.fail "unexpected stream response"
      | Error err ->
          Alcotest.failf "Schema.execute failed: %s"
            (Yojson.Basic.to_string err))

(* 1. RBAC parity & fail-closed configuration through Graphql_api.handle_query *)
let test_rbac_and_fail_closed () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  Alcotest.(check bool)
    "field_permissions declares Query.fusionRuns as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "fusionRuns"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.fusionRun as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "fusionRun"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  let list_q = "{ fusionRuns { generatedAt count replay { status } } }" in
  let detail_q = {|{ fusionRun(runId: "missing-run") { __typename } }|} in
  let blank_q = {|{ fusionRun(runId: "   ") { __typename } }|} in
  let worker = make_worker_caller () in
  let player = make_player_caller () in
  let narrowed = make_narrowed_worker_no_read () in
  let reader =
    Board_access.Workspace_member { actor_id = "alice"; owned_keeper_ids = [] }
  in
  let reads_keeper = Fun.const true in
  (* Worker with CanReadState + reads_keeper + board_reader succeeds. *)
  let worker_list =
    exec_api ~config ~caller:worker ~reads_keeper ~board_reader:reader list_q
  in
  Alcotest.(check int) "worker allowed on fusionRuns" 0
    (List.length (error_list worker_list));
  let worker_detail =
    exec_api ~config ~caller:worker ~reads_keeper ~board_reader:reader detail_q
  in
  Alcotest.(check int) "worker allowed on fusionRun" 0
    (List.length (error_list worker_detail));
  Alcotest.(check string) "missing run yields FusionRunDetailNotFound"
    "FusionRunDetailNotFound"
    (worker_detail |> member "data" |> member "fusionRun" |> member "__typename"
   |> to_string);
  (* Player and narrowed worker get FORBIDDEN (even on blank runId). *)
  let check_forbidden label caller q =
    let resp =
      exec_api ~config ~caller ~reads_keeper ~board_reader:reader q
    in
    let errs = error_list resp in
    Alcotest.(check bool)
      (label ^ " returns error")
      true
      (List.length errs >= 1);
    Alcotest.(check (option string))
      (label ^ " emits FORBIDDEN code")
      (Some "FORBIDDEN")
      (extension_code (List.hd errs))
  in
  check_forbidden "player on fusionRuns" player list_q;
  check_forbidden "player on fusionRun" player detail_q;
  check_forbidden "player on blank fusionRun" player blank_q;
  check_forbidden "narrowed worker on fusionRuns" narrowed list_q;
  check_forbidden "narrowed worker on fusionRun" narrowed detail_q;
  (* Missing reads_keeper or board_reader fails closed with Failed (no FORBIDDEN). *)
  let check_failed_closed label ?reads_keeper ?board_reader q =
    let resp = exec_api ~config ~caller:worker ?reads_keeper ?board_reader q in
    let errs = error_list resp in
    Alcotest.(check bool)
      (label ^ " returns error")
      true
      (List.length errs >= 1);
    Alcotest.(check (option string))
      (label ^ " is Failed, not FORBIDDEN")
      None
      (extension_code (List.hd errs))
  in
  check_failed_closed "missing reads_keeper on fusionRuns"
    ~board_reader:reader list_q;
  check_failed_closed "missing board_reader on fusionRuns"
    ~reads_keeper list_q;
  check_failed_closed "missing reads_keeper on fusionRun"
    ~board_reader:reader detail_q;
  check_failed_closed "missing board_reader on fusionRun"
    ~reads_keeper detail_q

(* 2. Full field parity, RFC D6 non-leakage, Direct post privacy, and
      per-request observation consistency via standalone Graphql_fusion_runs. *)
let test_runs_detail_privacy_and_consistency () =
  with_workspace @@ fun ~base_path:_ ~config:_ ->
  let open Yojson.Safe.Util in
  let registry = Fusion_run_registry.create () in
  let custom_roster : Fusion_types.roster =
    { judge_route = Some "lane-judge"
    ; panel_routes = Some [ "model-a"; "model-b" ]
    }
  in
  (* Active running run with progress *)
  Fusion_run_registry.register_running registry ~run_id:"run-active"
    ~keeper:"alpha" ~preset:"default" ~roster:custom_roster
    ~topology:Fusion_types.Judge_of_judges ~started_at:1_700_000_010.0;
  Fusion_run_registry.mark_progress registry ~run_id:"run-active"
    ~progress:
      (Fusion_run_registry.Progress_judge_running
         { expected = 3; answered = 2; failed = 1 });
  (* Completed run with summary + recorded Board evidence *)
  Fusion_run_registry.register_running registry ~run_id:"run-done"
    ~keeper:"alpha" ~preset:"deep" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Refine ~started_at:1_700_000_005.0;
  Fusion_run_registry.mark_completed registry ~run_id:"run-done"
    ~outcome:
      (Fusion_run_registry.Succeeded_with_summary
         { decision = Fusion_run_registry.decision_preview_of_string "Approve\nplan"
         ; summary = "Consensus reached."
         });
  let done_post_id =
    create_fusion_post ~author:"alpha" ~visibility:Board.Internal
      ~hearth:"deliberation"
      ~meta_json:(`Assoc [ ("question", `String "Ship it?") ])
      ~run_id:"run-done" ~title:"Fusion: run-done" "Full deliberation body."
  in
  (* Failed run without Board post -> ABSENT *)
  Fusion_run_registry.register_running registry ~run_id:"run-failed"
    ~keeper:"alpha" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Conditional ~started_at:1_700_000_002.0;
  Fusion_run_registry.mark_completed registry ~run_id:"run-failed"
    ~outcome:
      (Fusion_run_registry.Failed
         { reason = "provider timed out"; code = "timeout" });
  (* Hidden Keeper's retained run WITH a public Board post (RFC D6 test) *)
  Fusion_run_registry.register_running registry ~run_id:"run-secret"
    ~keeper:"secret-keeper" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Simple ~started_at:1_700_000_008.0;
  Fusion_run_registry.mark_completed registry ~run_id:"run-secret"
    ~outcome:Fusion_run_registry.Succeeded;
  ignore
    (create_fusion_post ~author:"secret-keeper" ~visibility:Board.Public
       ~run_id:"run-secret" ~title:"Secret retained post" "Should not leak.");
  (* Historical (unretained) run with visible fusion Board post *)
  let hist_post_id =
    create_fusion_post ~author:"alpha" ~visibility:Board.Internal
      ~run_id:"run-historical" ~title:"Historical fusion" "Old evidence."
  in
  (* Non-fusion origin post must be ignored *)
  ignore
    (create_fusion_post ~author:"alpha" ~visibility:Board.Internal
       ~source:"board" ~run_id:"run-not-fusion" ~title:"Not fusion" "Ignored.");
  (* Direct Board post targeted at bob-only must not be visible to alice *)
  ignore
    (create_fusion_post ~author:"bob" ~visibility:Board.Direct
       ~run_id:"run-direct-bob" ~title:"Bob direct" "Direct to @bob only.");
  let reader =
    Board_access.Workspace_member { actor_id = "alice"; owned_keeper_ids = [] }
  in
  let reads_keeper keeper = String.equal keeper "alpha" in
  let combined_query =
    {|{
      fusionRuns {
        generatedAt
        count
        replay { status linesRead malformedLines droppedRunning }
        historicalEvidence { runId postId title createdAt }
        runs {
          runId keeper preset topology startedAt finishedAt status stage
          roster { judgeRoute panelRoutes }
          progress { panelExpected panelAnswered panelFailed }
          decision summary error failureCode
        }
      }
      active: fusionRun(runId: "run-active") {
        __typename
        ... on FusionRunDetailFound {
          generatedAt
          run { runId status stage progress { panelExpected panelAnswered panelFailed } }
          evidence { status post { postId } }
        }
      }
      doneRun: fusionRun(runId: "run-done") {
        __typename
        ... on FusionRunDetailFound {
          generatedAt
          run { runId decision summary topology }
          evidence {
            status
            post {
              postId author title body postKind visibility hearth metaJson
              origin { source fusionRunId fusionProducer }
            }
          }
        }
      }
      failedRun: fusionRun(runId: "run-failed") {
        __typename
        ... on FusionRunDetailFound {
          run { runId status stage error failureCode progress { panelExpected } }
          evidence { status post { postId } }
        }
      }
      secretRun: fusionRun(runId: "run-secret") {
        __typename
        ... on FusionRunDetailNotFound {
          runId message historicalEvidence { runId postId }
        }
      }
      historicalRun: fusionRun(runId: "run-historical") {
        __typename
        ... on FusionRunDetailNotFound {
          runId message historicalEvidence { runId postId title }
        }
      }
      directBob: fusionRun(runId: "run-direct-bob") {
        __typename
        ... on FusionRunDetailNotFound {
          runId historicalEvidence { runId postId }
        }
      }
      blankId: fusionRun(runId: "   ") {
        __typename
        ... on FusionRunDetailInvalidId { message }
      }
    }|}
  in
  let resp = exec_standalone ~registry ~reader ~reads_keeper combined_query in
  Alcotest.(check int) "zero GraphQL errors" 0 (List.length (error_list resp));
  let data = resp |> member "data" in
  let snap = data |> member "fusionRuns" in
  let snap_gen = snap |> member "generatedAt" |> to_string in
  Alcotest.(check bool) "generatedAt non-empty" true (String.length snap_gen > 0);
  Alcotest.(check string) "replay status NOT_REPLAYED" "NOT_REPLAYED"
    (snap |> member "replay" |> member "status" |> to_string);
  Alcotest.(check bool) "replay linesRead null when not replayed" true
    (snap |> member "replay" |> member "linesRead" = `Null);
  (* RFC D6: only alpha's 3 runs visible; secret-keeper excluded *)
  Alcotest.(check int) "count matches 3 readable runs" 3
    (snap |> member "count" |> to_int);
  let runs = snap |> member "runs" |> to_list in
  Alcotest.(check int) "3 runs returned" 3 (List.length runs);
  let run_ids = List.map (fun r -> r |> member "runId" |> to_string) runs in
  Alcotest.(check bool) "secret run absent from runs" false
    (List.mem "run-secret" run_ids);
  (* Historical evidence: includes run-historical ONLY; excludes run-secret
     (still retained), run-not-fusion (source != fusion), run-direct-bob (Direct). *)
  let hist = snap |> member "historicalEvidence" |> to_list in
  Alcotest.(check int) "exactly 1 historical evidence entry" 1 (List.length hist);
  let hist0 = List.hd hist in
  Alcotest.(check string) "historical runId" "run-historical"
    (hist0 |> member "runId" |> to_string);
  Alcotest.(check string) "historical postId" hist_post_id
    (hist0 |> member "postId" |> to_string);
  (* Verify per-request snapshot consistency: generatedAt matches across fields *)
  let active = data |> member "active" in
  Alcotest.(check string) "active found" "FusionRunDetailFound"
    (active |> member "__typename" |> to_string);
  Alcotest.(check string) "active shares generatedAt with fusionRuns" snap_gen
    (active |> member "generatedAt" |> to_string);
  Alcotest.(check string) "active evidence PENDING" "PENDING"
    (active |> member "evidence" |> member "status" |> to_string);
  Alcotest.(check bool) "active evidence post null" true
    (active |> member "evidence" |> member "post" = `Null);
  Alcotest.(check string) "active stage JUDGE" "JUDGE"
    (active |> member "run" |> member "stage" |> to_string);
  Alcotest.(check int) "active progress panelExpected" 3
    (active |> member "run" |> member "progress" |> member "panelExpected"
   |> to_int);
  Alcotest.(check int) "active progress panelAnswered" 2
    (active |> member "run" |> member "progress" |> member "panelAnswered"
   |> to_int);
  Alcotest.(check int) "active progress panelFailed" 1
    (active |> member "run" |> member "progress" |> member "panelFailed"
   |> to_int);
  (* Verify custom roster on run-active inside fusionRuns *)
  let active_row =
    List.find (fun r -> r |> member "runId" |> to_string = "run-active") runs
  in
  Alcotest.(check (option string)) "custom judgeRoute" (Some "lane-judge")
    (active_row |> member "roster" |> member "judgeRoute" |> to_string_option);
  Alcotest.(check (list string)) "custom panelRoutes" [ "model-a"; "model-b" ]
    (active_row |> member "roster" |> member "panelRoutes" |> to_list
   |> List.map to_string);
  Alcotest.(check string) "active topology JUDGE_OF_JUDGES" "JUDGE_OF_JUDGES"
    (active_row |> member "topology" |> to_string);
  (* Completed run with recorded Board evidence *)
  let done_run = data |> member "doneRun" in
  Alcotest.(check string) "doneRun shares generatedAt" snap_gen
    (done_run |> member "generatedAt" |> to_string);
  Alcotest.(check string) "doneRun decision preview flattened" "Approve plan"
    (done_run |> member "run" |> member "decision" |> to_string);
  Alcotest.(check string) "doneRun summary" "Consensus reached."
    (done_run |> member "run" |> member "summary" |> to_string);
  Alcotest.(check string) "doneRun evidence RECORDED" "RECORDED"
    (done_run |> member "evidence" |> member "status" |> to_string);
  let post = done_run |> member "evidence" |> member "post" in
  Alcotest.(check string) "evidence postId" done_post_id
    (post |> member "postId" |> to_string);
  Alcotest.(check string) "evidence postKind AUTOMATION" "AUTOMATION"
    (post |> member "postKind" |> to_string);
  Alcotest.(check string) "evidence visibility INTERNAL" "INTERNAL"
    (post |> member "visibility" |> to_string);
  Alcotest.(check string) "evidence hearth" "deliberation"
    (post |> member "hearth" |> to_string);
  Alcotest.(check string) "evidence origin source" "fusion"
    (post |> member "origin" |> member "source" |> to_string);
  Alcotest.(check string) "evidence origin fusionRunId" "run-done"
    (post |> member "origin" |> member "fusionRunId" |> to_string);
  Alcotest.(check (option string)) "evidence metaJson"
    (Some {|{"question":"Ship it?"}|})
    (post |> member "metaJson" |> to_string_option);
  (* Failed run without Board post *)
  let failed = data |> member "failedRun" in
  Alcotest.(check string) "failed status FAILED" "FAILED"
    (failed |> member "run" |> member "status" |> to_string);
  Alcotest.(check string) "failed stage FAILED" "FAILED"
    (failed |> member "run" |> member "stage" |> to_string);
  Alcotest.(check string) "failed error" "provider timed out"
    (failed |> member "run" |> member "error" |> to_string);
  Alcotest.(check string) "failed failureCode" "timeout"
    (failed |> member "run" |> member "failureCode" |> to_string);
  Alcotest.(check bool) "failed progress null" true
    (failed |> member "run" |> member "progress" = `Null);
  Alcotest.(check string) "failed evidence ABSENT" "ABSENT"
    (failed |> member "evidence" |> member "status" |> to_string);
  (* RFC D6: hidden run returns NotFound with historicalEvidence = null *)
  let secret = data |> member "secretRun" in
  Alcotest.(check string) "secretRun NotFound" "FusionRunDetailNotFound"
    (secret |> member "__typename" |> to_string);
  Alcotest.(check bool) "secretRun historicalEvidence null (no leak)" true
    (secret |> member "historicalEvidence" = `Null);
  (* Absent run with visible fusion Board post returns historicalEvidence *)
  let hist_detail = data |> member "historicalRun" in
  Alcotest.(check string) "historicalRun NotFound" "FusionRunDetailNotFound"
    (hist_detail |> member "__typename" |> to_string);
  Alcotest.(check string) "historicalRun ref postId" hist_post_id
    (hist_detail |> member "historicalEvidence" |> member "postId" |> to_string);
  (* Absent run with unreadable Direct post has null historicalEvidence *)
  let direct_bob = data |> member "directBob" in
  Alcotest.(check string) "directBob NotFound" "FusionRunDetailNotFound"
    (direct_bob |> member "__typename" |> to_string);
  Alcotest.(check bool) "directBob historicalEvidence null" true
    (direct_bob |> member "historicalEvidence" = `Null);
  (* Blank runId returns FusionRunDetailInvalidId *)
  let blank = data |> member "blankId" in
  Alcotest.(check string) "blankId InvalidId" "FusionRunDetailInvalidId"
    (blank |> member "__typename" |> to_string);
  Alcotest.(check string) "blankId message" "run_id is required"
    (blank |> member "message" |> to_string)

(* 3. Replayed registry status (ABSENT and COMPLETE with counts) *)
let test_replay_status_projection () =
  with_workspace @@ fun ~base_path ~config:_ ->
  let open Yojson.Safe.Util in
  let reader = Board_access.Operator in
  let reads_keeper = Fun.const true in
  let missing_path = Filename.concat base_path "missing-fusion-runs.jsonl" in
  let absent_reg = Fusion_run_registry.replay missing_path in
  let absent_resp =
    exec_standalone ~registry:absent_reg ~reader ~reads_keeper
      "{ fusionRuns { replay { status linesRead malformedLines droppedRunning } } }"
  in
  Alcotest.(check string) "absent log status ABSENT" "ABSENT"
    (absent_resp |> member "data" |> member "fusionRuns" |> member "replay"
   |> member "status" |> to_string);
  let log_path = Filename.concat base_path "fusion-runs.jsonl" in
  let writer = Fusion_run_registry.create ~path:log_path () in
  Fusion_run_registry.register_running writer ~run_id:"run-replayed"
    ~keeper:"alpha" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Staged_judge_of_judges ~started_at:1_700_000_100.0;
  Fusion_run_registry.mark_completed writer ~run_id:"run-replayed"
    ~outcome:Fusion_run_registry.Succeeded;
  Fusion_run_registry.register_running writer ~run_id:"run-dropped"
    ~keeper:"alpha" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Simple ~started_at:1_700_000_200.0;
  let replayed = Fusion_run_registry.replay log_path in
  let replay_resp =
    exec_standalone ~registry:replayed ~reader ~reads_keeper
      "{ fusionRuns { count replay { status linesRead malformedLines droppedRunning } runs { runId topology } } }"
  in
  let snap = replay_resp |> member "data" |> member "fusionRuns" in
  Alcotest.(check string) "replayed status COMPLETE" "COMPLETE"
    (snap |> member "replay" |> member "status" |> to_string);
  Alcotest.(check int) "linesRead = 3" 3
    (snap |> member "replay" |> member "linesRead" |> to_int);
  Alcotest.(check int) "malformedLines = 0" 0
    (snap |> member "replay" |> member "malformedLines" |> to_int);
  Alcotest.(check int) "droppedRunning = 1" 1
    (snap |> member "replay" |> member "droppedRunning" |> to_int);
  Alcotest.(check int) "only completed run retained" 1
    (snap |> member "count" |> to_int);
  let r0 = List.hd (snap |> member "runs" |> to_list) in
  Alcotest.(check string) "replayed topology STAGED_JUDGE_OF_JUDGES"
    "STAGED_JUDGE_OF_JUDGES"
    (r0 |> member "topology" |> to_string)

let () =
  Alcotest.run "graphql_fusion_runs"
    [ ( "authz"
      , [ Alcotest.test_case "RBAC parity and fail-closed configuration" `Quick
            test_rbac_and_fail_closed
        ] )
    ; ( "projection"
      , [ Alcotest.test_case
            "runs, detail, RFC D6 non-leakage, Direct privacy, and snapshot consistency"
            `Quick test_runs_detail_privacy_and_consistency
        ; Alcotest.test_case "replay status ABSENT and COMPLETE projection"
            `Quick test_replay_status_projection
        ] )
    ]
