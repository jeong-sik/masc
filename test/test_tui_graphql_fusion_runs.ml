(** End-to-end TUI GraphQL contract tests for [Query.fusionRuns] and
    [Query.fusionRun].

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_runtime.fusion_runs_path] and [Wire_runtime.fusion_run_detail_path]
    against live [Masc.Graphql_api.handle_query] and decodes the server's JSON
    responses through the TUI ATD decoders. *)

open Masc
module Board_access = Masc_board_handlers.Board_access
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Fusion_runs_query = Masc_tui_protocol.Fusion_runs_graphql_query
module Fusion_run_detail_query = Masc_tui_protocol.Fusion_run_detail_graphql_query

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_fusion_runs_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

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
  let config = Workspace_utils.default_config base_path in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      Fs_compat.clear_fs ();
      (match prev_base with
       | None -> Unix.unsetenv "MASC_BASE_PATH"
       | Some v -> Unix.putenv "MASC_BASE_PATH" v);
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      Unix.putenv "MASC_BASE_PATH" base_path;
      ignore (Workspace.init config ~agent_name:None : string);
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
      f ~config)

let worker_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let exec_get_path ~config ?(caller = worker_caller ()) ?reads_keeper
    ?board_reader path =
  Alcotest.(check bool)
    "GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool)
    "GET path fits 7500B URL budget" true
    (String.length path <= 7500);
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let variables_json =
    Option.map Yojson.Safe.from_string (Uri.get_query_param uri "variables")
  in
  let resp =
    Graphql_api.handle_query ~config ~caller ?reads_keeper ?board_reader
      ?variables_json ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let create_fusion_post ?(author = "alpha") ?(visibility = Board.Internal)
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

let has_bare_id_line query =
  String.split_on_char '\n' query
  |> List.exists (fun line -> String.equal (String.trim line) "id")

let test_query_paths_and_hygiene () =
  Alcotest.(check bool) "fusionRuns GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_runtime.fusion_runs_path);
  Alcotest.(check bool) "fusionRuns GET path <= 7500B" true
    (String.length Wire_runtime.fusion_runs_path <= 7500);
  Alcotest.(check bool) "fusionRuns query selects zero bare id fields" false
    (has_bare_id_line Fusion_runs_query.query);
  let detail_path = Wire_runtime.fusion_run_detail_path ~run_id:"run-sample-1" in
  Alcotest.(check bool) "fusionRun GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" detail_path);
  Alcotest.(check bool) "fusionRun GET path <= 7500B" true
    (String.length detail_path <= 7500);
  Alcotest.(check bool) "fusionRun query selects zero bare id fields" false
    (has_bare_id_line Fusion_run_detail_query.query)

let test_live_roundtrip_and_rbac () =
  with_workspace @@ fun ~config ->
  let registry = Fusion_run_registry.global () in
  (* 1. Running run with judge progress -> Evidence_pending *)
  Fusion_run_registry.register_running registry ~run_id:"run-active"
    ~keeper:"alpha" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Judge_of_judges ~started_at:1_700_000_010.0;
  Fusion_run_registry.mark_progress registry ~run_id:"run-active"
    ~progress:
      (Fusion_run_registry.Progress_judge_running
         { expected = 3; answered = 2; failed = 1 });
  (* 2. Completed run with summary + Board evidence post -> Evidence_recorded *)
  Fusion_run_registry.register_running registry ~run_id:"run-done"
    ~keeper:"alpha" ~preset:"deep" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Refine ~started_at:1_700_000_005.0;
  Fusion_run_registry.mark_completed registry ~run_id:"run-done"
    ~outcome:
      (Fusion_run_registry.Succeeded_with_summary
         { decision = Fusion_run_registry.decision_preview_of_string "Approve\nplan"
         ; summary = "Consensus reached."
         });
  let done_meta =
    Yojson.Safe.from_string
      {|{
        "question": "Ship GraphQL fusion runs?",
        "panel": [
          { "model": "claude-sonnet-4", "status": "answered", "answer": "Yes", "input_tokens": 900, "output_tokens": 120 }
        ],
        "judge": { "status": "completed", "decision": "adopt", "synthesis": "Ship it." },
        "seat_routes": [
          { "phase": "panel", "seat": "seat-1", "route": "primary", "answered_by": "claude-sonnet-4", "failed_attempts": [] }
        ]
      }|}
  in
  let done_post_id =
    create_fusion_post ~author:"alpha" ~visibility:Board.Internal
      ~hearth:"fusion" ~meta_json:done_meta ~run_id:"run-done"
      ~title:"Fusion: run-done" "Full deliberation body."
  in
  (* 3. Failed run without Board post -> Evidence_absent *)
  Fusion_run_registry.register_running registry ~run_id:"run-failed"
    ~keeper:"alpha" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Conditional ~started_at:1_700_000_002.0;
  Fusion_run_registry.mark_completed registry ~run_id:"run-failed"
    ~outcome:
      (Fusion_run_registry.Failed
         { reason = "provider timed out"; code = "timeout" });
  (* 4. Hidden keeper's run with public Board post -> RFC D6 non-leakage *)
  Fusion_run_registry.register_running registry ~run_id:"run-secret"
    ~keeper:"secret-keeper" ~preset:"default" ~roster:Fusion_types.preset_roster
    ~topology:Fusion_types.Simple ~started_at:1_700_000_008.0;
  Fusion_run_registry.mark_completed registry ~run_id:"run-secret"
    ~outcome:Fusion_run_registry.Succeeded;
  ignore
    (create_fusion_post ~author:"secret-keeper" ~visibility:Board.Public
       ~run_id:"run-secret" ~title:"Secret retained post" "Must not leak."
      : string);
  (* 5. Historical unretained run with visible Board post *)
  let hist_post_id =
    create_fusion_post ~author:"alpha" ~visibility:Board.Internal
      ~run_id:"run-historical" ~title:"Historical fusion" "Old evidence."
  in
  let board_reader =
    Board_access.Workspace_member { actor_id = "alice"; owned_keeper_ids = [] }
  in
  let reads_keeper keeper = String.equal keeper "alpha" in

  (* A. Query.fusionRuns live roundtrip *)
  let snap_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      Wire_runtime.fusion_runs_path
  in
  let snap =
    ok_or_fail "decode fusionRuns"
      (Wire_runtime.decode_fusion_runs_snapshot snap_json)
  in
  Alcotest.(check bool) "generated_at non-empty" true
    (String.length snap.generated_at > 0);
  Alcotest.(check bool) "replay is Replay_not_replayed" true
    (match snap.replay with
     | Some Wire_runtime.Replay_not_replayed -> true
     | Some
         ( Wire_runtime.Replay_absent | Wire_runtime.Replay_complete _
         | Wire_runtime.Replay_incomplete _ )
     | None ->
         false);
  Alcotest.(check int) "only 3 readable runs visible" 3 (List.length snap.runs);
  Alcotest.(check bool) "secret run excluded from fusionRuns" false
    (List.exists
       (fun (r : Wire_runtime.fusion_run) -> String.equal r.run_id "run-secret")
       snap.runs);
  Alcotest.(check int) "1 historical evidence entry" 1
    (List.length snap.historical_evidence);
  let hist0 = List.hd snap.historical_evidence in
  Alcotest.(check string) "historical run_id" "run-historical" hist0.run_id;
  Alcotest.(check string) "historical post_id" hist_post_id hist0.post_id;

  (* B. Query.fusionRun(runId: "run-active") -> Found + Evidence_pending *)
  let active_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-active")
  in
  (match
     ok_or_fail "decode run-active detail"
       (Wire_runtime.decode_fusion_run_detail_read active_json)
   with
   | Wire_runtime.Fusion_run_detail_found { run; evidence = Wire_runtime.Evidence_pending } ->
       Alcotest.(check string) "active run_id" "run-active" run.run_id;
       Alcotest.(check string) "active stage" "judge" run.stage;
       Alcotest.(check bool) "active status Running" true
         (match run.status with
          | Wire_runtime.Fusion_running -> true
          | Wire_runtime.Fusion_completed | Wire_runtime.Fusion_failed _ -> false)
   | Wire_runtime.Fusion_run_detail_found _
   | Wire_runtime.Fusion_run_detail_invalid_id _
   | Wire_runtime.Fusion_run_detail_not_found _ ->
       Alcotest.fail "expected Fusion_run_detail_found with Evidence_pending");

  (* C. Query.fusionRun(runId: "run-done") -> Found + Evidence_recorded *)
  let done_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-done")
  in
  (match
     ok_or_fail "decode run-done detail"
       (Wire_runtime.decode_fusion_run_detail_read done_json)
   with
   | Wire_runtime.Fusion_run_detail_found
       { run; evidence = Wire_runtime.Evidence_recorded post } ->
       Alcotest.(check string) "done run_id" "run-done" run.run_id;
       Alcotest.(check (option string)) "done decision" (Some "Approve plan")
         run.decision;
       Alcotest.(check (option string)) "done summary" (Some "Consensus reached.")
         run.summary;
       Alcotest.(check string) "recorded post_id" done_post_id post.post_id;
       Alcotest.(check (option string)) "recorded question"
         (Some "Ship GraphQL fusion runs?") post.question;
       Alcotest.(check int) "recorded panel count" 1 (List.length post.panel);
       Alcotest.(check (option string)) "recorded judge_decision" (Some "adopt")
         post.judge_decision;
       Alcotest.(check int) "recorded seat_routes count" 1
         (List.length post.seat_routes)
   | Wire_runtime.Fusion_run_detail_found _
   | Wire_runtime.Fusion_run_detail_invalid_id _
   | Wire_runtime.Fusion_run_detail_not_found _ ->
       Alcotest.fail "expected Fusion_run_detail_found with Evidence_recorded");

  (* D. Query.fusionRun(runId: "run-failed") -> Found + Fusion_failed + Evidence_absent *)
  let failed_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-failed")
  in
  (match
     ok_or_fail "decode run-failed detail"
       (Wire_runtime.decode_fusion_run_detail_read failed_json)
   with
   | Wire_runtime.Fusion_run_detail_found
       { run = { status = Wire_runtime.Fusion_failed { code; error }; _ }
       ; evidence = Wire_runtime.Evidence_absent
       } ->
       Alcotest.(check string) "failed code" "timeout" code;
       Alcotest.(check string) "failed error" "provider timed out" error
   | Wire_runtime.Fusion_run_detail_found _
   | Wire_runtime.Fusion_run_detail_invalid_id _
   | Wire_runtime.Fusion_run_detail_not_found _ ->
       Alcotest.fail "expected Fusion_run_detail_found with Fusion_failed and Evidence_absent");

  (* E. RFC D6 hidden run -> NotFound with historical_evidence = None *)
  let secret_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-secret")
  in
  (match
     ok_or_fail "decode run-secret detail"
       (Wire_runtime.decode_fusion_run_detail_read secret_json)
   with
   | Wire_runtime.Fusion_run_detail_not_found
       { run_id = "run-secret"; historical_evidence = None; _ } ->
       ()
   | Wire_runtime.Fusion_run_detail_found _
   | Wire_runtime.Fusion_run_detail_invalid_id _
   | Wire_runtime.Fusion_run_detail_not_found _ ->
       Alcotest.fail "expected NotFound with no historical evidence for hidden keeper");

  (* F. Historical unretained run -> NotFound with historical_evidence = Some *)
  let hist_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-historical")
  in
  (match
     ok_or_fail "decode run-historical detail"
       (Wire_runtime.decode_fusion_run_detail_read hist_json)
   with
   | Wire_runtime.Fusion_run_detail_not_found
       { run_id = "run-historical"
       ; historical_evidence = Some { post_id; _ }
       ; _
       } ->
       Alcotest.(check string) "historical detail post_id" hist_post_id post_id
   | Wire_runtime.Fusion_run_detail_found _
   | Wire_runtime.Fusion_run_detail_invalid_id _
   | Wire_runtime.Fusion_run_detail_not_found _ ->
       Alcotest.fail "expected NotFound with historical evidence for run-historical");

  (* G. Blank runId -> InvalidId *)
  let blank_json =
    exec_get_path ~config ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"   ")
  in
  (match
     ok_or_fail "decode blank runId"
       (Wire_runtime.decode_fusion_run_detail_read blank_json)
   with
   | Wire_runtime.Fusion_run_detail_invalid_id { message } ->
       Alcotest.(check string) "invalid id message" "run_id is required" message
   | Wire_runtime.Fusion_run_detail_found _
   | Wire_runtime.Fusion_run_detail_not_found _ ->
       Alcotest.fail "expected Fusion_run_detail_invalid_id");

  (* H. RBAC: Player denied CanReadState *)
  let player = player_caller () in
  let player_list_json =
    exec_get_path ~config ~caller:player ~reads_keeper ~board_reader
      Wire_runtime.fusion_runs_path
  in
  ignore
    (expect_err "player denied fusionRuns"
       (Wire_runtime.decode_fusion_runs_snapshot player_list_json)
      : string);
  let player_detail_json =
    exec_get_path ~config ~caller:player ~reads_keeper ~board_reader
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-done")
  in
  ignore
    (expect_err "player denied fusionRun"
       (Wire_runtime.decode_fusion_run_detail_read player_detail_json)
      : string);

  (* I. Fail-closed when reads_keeper or board_reader is absent *)
  let no_keeper_json =
    exec_get_path ~config ~board_reader Wire_runtime.fusion_runs_path
  in
  ignore
    (expect_err "missing reads_keeper fails closed"
       (Wire_runtime.decode_fusion_runs_snapshot no_keeper_json)
      : string);
  let no_reader_json =
    exec_get_path ~config ~reads_keeper
      (Wire_runtime.fusion_run_detail_path ~run_id:"run-done")
  in
  ignore
    (expect_err "missing board_reader fails closed"
       (Wire_runtime.decode_fusion_run_detail_read no_reader_json)
      : string)

let test_fail_closed_invariants () =
  let parse s = Yojson.Safe.from_string s in
  let run_row ?(run_id = "run-1") ?(status = "COMPLETED") ?(stage = "COMPLETED")
      ?(error = "null") ?(failure_code = "null") () =
    Printf.sprintf
      {|{
        "runId": %S, "keeper": "alpha", "preset": "default",
        "topology": "SIMPLE", "startedAt": 1700000000.0,
        "finishedAt": 1700000010.0, "status": %S, "stage": %S,
        "decision": null, "summary": null, "error": %s, "failureCode": %s
      }|}
      run_id status stage error failure_code
  in
  (* Duplicate runId rejected *)
  ignore
    (expect_err "duplicate runId rejected"
       (Wire_runtime.decode_fusion_runs_snapshot
          (parse
             (Printf.sprintf
                {|{
                  "data": {
                    "fusionRuns": {
                      "generatedAt": "2026-12-15T00:00:00Z",
                      "replay": { "status": "NOT_REPLAYED", "linesRead": null, "malformedLines": null, "droppedRunning": null },
                      "historicalEvidence": [],
                      "count": 2,
                      "runs": [%s, %s]
                    }
                  }
                }|}
                (run_row ~run_id:"dup-1" ())
                (run_row ~run_id:"dup-1" ()))))
      : string);
  (* Non-FAILED run carrying error/failureCode rejected *)
  ignore
    (expect_err "COMPLETED run with error rejected"
       (Wire_runtime.decode_fusion_runs_snapshot
          (parse
             (Printf.sprintf
                {|{
                  "data": {
                    "fusionRuns": {
                      "generatedAt": "2026-12-15T00:00:00Z",
                      "replay": { "status": "NOT_REPLAYED", "linesRead": null, "malformedLines": null, "droppedRunning": null },
                      "historicalEvidence": [],
                      "count": 1,
                      "runs": [%s]
                    }
                  }
                }|}
                (run_row ~error:{|"unexpected"|} ()))))
      : string);
  (* FAILED run missing failureCode rejected *)
  ignore
    (expect_err "FAILED run without failureCode rejected"
       (Wire_runtime.decode_fusion_runs_snapshot
          (parse
             (Printf.sprintf
                {|{
                  "data": {
                    "fusionRuns": {
                      "generatedAt": "2026-12-15T00:00:00Z",
                      "replay": { "status": "NOT_REPLAYED", "linesRead": null, "malformedLines": null, "droppedRunning": null },
                      "historicalEvidence": [],
                      "count": 1,
                      "runs": [%s]
                    }
                  }
                }|}
                (run_row ~status:"FAILED" ~stage:"FAILED" ~error:{|"boom"|} ()))))
      : string);
  (* NOT_REPLAYED with non-null counts rejected *)
  ignore
    (expect_err "NOT_REPLAYED with counts rejected"
       (Wire_runtime.decode_fusion_runs_snapshot
          (parse
             {|{
               "data": {
                 "fusionRuns": {
                   "generatedAt": "2026-12-15T00:00:00Z",
                   "replay": { "status": "NOT_REPLAYED", "linesRead": 1, "malformedLines": null, "droppedRunning": null },
                   "historicalEvidence": [],
                   "count": 0,
                   "runs": []
                 }
               }
             }|}))
      : string);
  (* COMPLETE missing counts rejected *)
  ignore
    (expect_err "COMPLETE missing linesRead rejected"
       (Wire_runtime.decode_fusion_runs_snapshot
          (parse
             {|{
               "data": {
                 "fusionRuns": {
                   "generatedAt": "2026-12-15T00:00:00Z",
                   "replay": { "status": "COMPLETE", "linesRead": null, "malformedLines": 0, "droppedRunning": 0 },
                   "historicalEvidence": [],
                   "count": 0,
                   "runs": []
                 }
               }
             }|}))
      : string);
  (* PENDING carrying a post rejected *)
  ignore
    (expect_err "PENDING with post rejected"
       (Wire_runtime.decode_fusion_run_detail_read
          (parse
             (Printf.sprintf
                {|{
                  "data": {
                    "fusionRun": {
                      "__typename": "FusionRunDetailFound",
                      "run": %s,
                      "evidence": {
                        "status": "PENDING",
                        "post": {
                          "postId": "p-1", "title": "T", "author": "alpha",
                          "body": "B", "metaJson": null
                        }
                      }
                    }
                  }
                }|}
                (run_row ()))))
      : string);
  (* RECORDED with non-object metaJson rejected *)
  ignore
    (expect_err "RECORDED with array metaJson rejected"
       (Wire_runtime.decode_fusion_run_detail_read
          (parse
             (Printf.sprintf
                {|{
                  "data": {
                    "fusionRun": {
                      "__typename": "FusionRunDetailFound",
                      "run": %s,
                      "evidence": {
                        "status": "RECORDED",
                        "post": {
                          "postId": "p-1", "title": "T", "author": "alpha",
                          "body": "B", "metaJson": "[1,2,3]"
                        }
                      }
                    }
                  }
                }|}
                (run_row ()))))
      : string);
  (* NotFound with mismatched historicalEvidence.runId rejected *)
  ignore
    (expect_err "NotFound mismatched historicalEvidence.runId rejected"
       (Wire_runtime.decode_fusion_run_detail_read
          (parse
             {|{
               "data": {
                 "fusionRun": {
                   "__typename": "FusionRunDetailNotFound",
                   "runId": "run-a",
                   "message": "no retained fusion run named run-a",
                   "historicalEvidence": {
                     "runId": "run-b",
                     "postId": "p-1",
                     "title": "Other",
                     "createdAt": 1700000000.0
                   }
                 }
               }
             }|}))
      : string)

let () =
  Alcotest.run "tui_graphql_fusion_runs"
    [ ( "query"
      , [ Alcotest.test_case "GET paths and zero bare id hygiene" `Quick
            test_query_paths_and_hygiene
        ] )
    ; ( "live_roundtrip"
      , [ Alcotest.test_case
            "Query.fusionRuns and Query.fusionRun live GraphQL roundtrip + RBAC + RFC D6"
            `Quick test_live_roundtrip_and_rbac
        ] )
    ; ( "fail_closed"
      , [ Alcotest.test_case "decoder invariants fail closed" `Quick
            test_fail_closed_invariants
        ] )
    ]
