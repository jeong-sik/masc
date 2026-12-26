open Test_verification_fixture

module V = Masc.Verification
module P = Masc.Otel_metric_store
module VS = Workspace_verification_store

let persistence_surface = "verification"

let persistence_counter reason =
  P.metric_value_or_zero P.metric_persistence_read_drops
    ~labels:[("surface", persistence_surface); ("reason", reason)] ()

let active_verifications_dir base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) "verifications"

(* --- Storage tests --- *)

let test_create_and_load () =
  with_temp_dir (fun base_path ->
    match V.create_request ~base_path ~task_id:"task-1"
        ~output:(`String "result") ~criteria:[ "result" ]
        ~worker:"claude" () with
    | Error e -> Alcotest.fail e
    | Ok req ->
        Alcotest.(check bool) "persisted under .masc/verifications" true
          (Sys.file_exists
             (Filename.concat (active_verifications_dir base_path)
                (req.id ^ ".json")));
        match V.load_request base_path req.id with
        | Error e -> Alcotest.fail e
        | Ok loaded ->
            Alcotest.(check string) "id matches" req.id loaded.id;
            Alcotest.(check string) "task_id" "task-1" loaded.task_id;
            Alcotest.(check string) "worker" "claude" loaded.worker)

let test_create_rejects_blank_criterion_before_write () =
  with_temp_dir (fun base_path ->
    match
      V.create_request
        ~base_path
        ~task_id:"task-blank-criterion"
        ~output:`Null
        ~criteria:[ " " ]
        ~worker:"worker"
        ()
    with
    | Ok _ -> Alcotest.fail "blank completion criterion reached persistence"
    | Error _ ->
      Alcotest.(check int)
        "no request was written"
        0
        (List.length (readable_requests_exn base_path)))

(* [delete_request] removes the record (compensation) and is
   idempotent — deleting a missing record is success, so a caller can compensate
   without first checking existence. *)
let test_delete_request () =
  with_temp_dir (fun base_path ->
    match V.create_request ~base_path ~task_id:"task-1"
        ~output:(`String "result") ~criteria:[ "result" ]
        ~worker:"claude" () with
    | Error e -> Alcotest.fail e
    | Ok req ->
        let path =
          Filename.concat (active_verifications_dir base_path) (req.id ^ ".json")
        in
        Alcotest.(check bool) "record present before delete" true (Sys.file_exists path);
        (match V.delete_request base_path req.id with
         | Error e -> Alcotest.fail e
         | Ok () -> ());
        Alcotest.(check bool) "record gone after delete" false (Sys.file_exists path);
        (match V.delete_request base_path req.id with
         | Error e -> Alcotest.fail ("second delete must be idempotent Ok: " ^ e)
         | Ok () -> ());
        match V.load_request base_path req.id with
        | Ok _ -> Alcotest.fail "load after delete should report not-found"
        | Error _ -> ())

let test_scan_requests () =
  with_temp_dir (fun base_path ->
    let _ = V.create_request ~base_path ~task_id:"t1"
        ~output:`Null ~criteria:[] ~worker:"a" () in
    let _ = V.create_request ~base_path ~task_id:"t2"
        ~output:`Null ~criteria:[] ~worker:"b" () in
    let reqs = readable_requests_exn base_path in
    Alcotest.(check int) "two requests" 2 (List.length reqs))

let test_scan_missing_dir_stays_quiet () =
  with_temp_dir (fun base_path ->
    let before =
      persistence_counter (Read_drop_reason.to_wire Read_drop_reason.List_dir_error)
    in
    let reqs = readable_requests_exn base_path in
    Alcotest.(check int) "no requests" 0 (List.length reqs);
    Alcotest.(check (float 0.1)) "missing dir does not increment metric"
      before
      (persistence_counter (Read_drop_reason.to_wire Read_drop_reason.List_dir_error)))

let test_verifications_dir_resolves_active_store () =
  with_temp_dir (fun base_path ->
    let active_dir = active_verifications_dir base_path in
    let resolved = VS.verifications_dir base_path in
    Alcotest.(check string) "resolved current store" active_dir resolved)

let test_request_path_uses_current_store () =
  with_temp_dir (fun base_path ->
    let req_id = "vrf-current" in
    Alcotest.(check string) "request path uses active store"
      (Filename.concat (active_verifications_dir base_path) (req_id ^ ".json"))
      (VS.request_path base_path req_id))

(* A file the schema cannot read is reported, not silently skipped, and it does
   not take the readable requests down with it.

   The earlier contract failed the whole scan here. That kept the failure loud
   but made it total: 171 records written by a producer removed on 2026-08-07
   were enough to answer the verification projection with 500 for five days, naming
   one path while saying nothing about the other 170 or the 122 that read fine. *)
let test_scan_isolates_bad_entry_with_metric () =
  with_temp_dir (fun base_path ->
    let _ = V.create_request ~base_path ~task_id:"t1"
        ~output:`Null ~criteria:[] ~worker:"a" () in
    let dir = active_verifications_dir base_path in
    Fs_compat.save_file (Filename.concat dir "broken.json") "{not-json";
    let before =
      persistence_counter (Read_drop_reason.to_wire Read_drop_reason.Entry_load_error)
    in
    (match scan_requests base_path with
     | Error detail -> Alcotest.fail detail
     | Ok scan ->
       Alcotest.(check int)
         "the readable request survives its broken neighbour"
         1
         (List.length scan.V.readable);
       Alcotest.(check int)
         "the broken file is reported, not dropped"
         1
         (List.length scan.V.unreadable);
       (match scan.V.unreadable with
        | [ entry ] ->
          Alcotest.(check bool)
            "malformed path is named"
            true
            (Astring.String.is_infix ~affix:"broken.json" entry.V.unreadable_path);
          Alcotest.(check bool)
            "the parse detail is carried, not discarded"
            false
            (String.equal (String.trim entry.V.unreadable_detail) "")
        | entries ->
          Alcotest.failf "expected exactly one unreadable entry, got %d"
            (List.length entries)));
    Alcotest.(check (float 0.1)) "broken file increments metric" 1.0
      (persistence_counter (Read_drop_reason.to_wire Read_drop_reason.Entry_load_error)
       -. before))

(* The scan reports every unreadable file, not just the one it stopped at. The
   old contract could only ever name one, which is what made a 171-record
   problem look like a 1-record problem. *)
let test_scan_reports_every_unreadable_entry () =
  with_temp_dir (fun base_path ->
    let _ = V.create_request ~base_path ~task_id:"t1"
        ~output:`Null ~criteria:[] ~worker:"a" () in
    let dir = active_verifications_dir base_path in
    Fs_compat.save_file (Filename.concat dir "broken-a.json") "{not-json";
    Fs_compat.save_file (Filename.concat dir "broken-b.json") "{also-not-json";
    (* Well-formed JSON that the request schema still rejects — the shape that
       actually accumulated on disk, as opposed to a truncated write. *)
    Fs_compat.save_file (Filename.concat dir "broken-c.json")
      {|{"id":"x","task_id":"t","output":null,"criteria":[{"type":"custom","description":"d"}],"worker":"w","created_at":1.0}|};
    match scan_requests base_path with
    | Error detail -> Alcotest.fail detail
    | Ok scan ->
      Alcotest.(check int)
        "readable request still returned" 1 (List.length scan.V.readable);
      Alcotest.(check int)
        "all three unreadable files reported" 3 (List.length scan.V.unreadable))

let test_scan_rereads_current_request_content () =
  with_temp_dir (fun base_path ->
    let request =
      match
        V.create_request
          ~base_path
          ~task_id:"t1"
          ~output:`Null
          ~criteria:[]
          ~worker:"a"
          ()
      with
      | Ok request -> request
      | Error detail -> Alcotest.fail detail
    in
    Alcotest.(check int)
      "initial request is readable"
      1
      (List.length (readable_requests_exn base_path));
    Fs_compat.save_file (VS.request_path base_path request.id) "{not-json";
    (* The point of the case is that the second scan reads the file again
       instead of reusing the first result. It used to observe that through the
       scan failing; now the same re-read shows as the record moving out of
       [readable] and into [unreadable], which says where it went as well as
       that it moved. *)
    match scan_requests base_path with
    | Error detail -> Alcotest.fail detail
    | Ok scan ->
      Alcotest.(check int)
        "changed malformed request reused an earlier list"
        0
        (List.length scan.V.readable);
      Alcotest.(check int)
        "the rewritten file is accounted for"
        1
        (List.length scan.V.unreadable))

(* The domain a projection ran on, as a scan saw it. *)
let projected_on_domain base_path =
  let ran_on = Atomic.make None in
  let listing =
    V.listing
      ~project:(fun (request : V.verification_request) ->
        Atomic.set ran_on (Some (Domain.self () :> int));
        Ok request.V.id)
      ()
  in
  match V.list_projected listing base_path with
  | Error detail -> Alcotest.fail detail
  | Ok scan ->
    Alcotest.(check int) "the request is listed" 1 (List.length scan.V.readable);
    (match Atomic.get ran_on with
     | Some domain -> domain
     | None -> Alcotest.fail "the projection never ran")
;;

(* With a domain pool installed the walk and the projection run on a pool
   domain, so a scan that reads every request file does not hold the domain
   that asked for it. Without one they run in the caller. *)
let test_scan_runs_on_the_domain_pool_when_one_is_installed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  with_temp_dir @@ fun base_path ->
  (match
     V.create_request ~base_path ~task_id:"t1" ~output:`Null ~criteria:[] ~worker:"a" ()
   with
   | Ok (_ : V.verification_request) -> ()
   | Error detail -> Alcotest.fail detail);
  let caller = (Domain.self () :> int) in
  Alcotest.(check int)
    "without a pool the projection runs in the caller"
    caller
    (projected_on_domain base_path);
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Alcotest.(check bool)
    "with a pool it runs on another domain"
    true
    (projected_on_domain base_path <> caller)
;;

let test_submitting_response_identity_survives_later_responses_and_reload () =
  with_eio_temp_dir @@ fun base_path ->
  let request_id = "vrf-submitting-response" in
  let read_identity () =
    match V.load_request base_path request_id with
    | Error detail -> Alcotest.fail detail
    | Ok request ->
      (match V.producer_execution request with
       | Ok (Some identity) -> identity
       | Ok None -> Alcotest.fail "the native submission lost its response identity"
       | Error detail -> Alcotest.fail detail) in
  Runtime_response_identity_scope.with_scope ~actor:(Some "omega") ~runtime_id:"producer-slot"
    ~provider_id:(Some "actual-provider") (fun ~hooks ~wrap_tool ->
      let observed model id : Agent_core.Types.api_response =
        { id; model; unreadable_tool_uses = []; stop_reason = StopToolUse
        ; content = [ToolUse {id="submit-call"; name="submit-fixture"; input=`Assoc []}]; usage = None
        ; telemetry = Some { Llm_provider.Types.default_inference_telemetry with
            canonical_model_id = Some model; reported_model = Some (Provider_reported_model model) } } in
      let collect response = ignore (Agent_core.Hooks.invoke_validated hooks.after_turn
        (Agent_core.Hooks.AfterTurn { turn = 1; response; tool_source_map = Some
          { admitted_tool_sources = [{planned_index=0;source_tool_use_ordinal=0;name_resolution=Registered_name}]
          ; source_tool_use_count=1 } })) in
      collect (observed "original-model" "original-response");
      let tool = Agent_core.Tool.create ~name:"submit-fixture" ~description:"submit" ~parameters:[]
        (fun _ ->
          ignore (create_protocol_evidence_request ~sandbox_profile:"docker" ~base_path
            ~request_id ~evidence_refs:["note:producer_execution supplied as prose is not identity"]);
          Ok { Agent_core.Types.content = "submitted"; content_blocks = None; _meta = None }) |> wrap_tool in
      let invocation = Agent_core.Tool_contract.Invocation.create ~tool_use_id:"submit-call" ~turn:1
        ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = Serial }
        ~completion:Continue_after_success in
      (match Agent_core.Tool.execute ~invocation tool (`Assoc ["producer_execution", `String "forged"]) with
       | Ok _ -> () | Error error -> Alcotest.fail error.message);
      let original = read_identity () in
      Alcotest.(check string) "the exact submitting tool is retained" "submit-call" original.tool_use_id;
      collect (observed "later-model" "later-response");
      Alcotest.(check bool) "a later response cannot mutate the submitted identity" true
        (Runtime_response_identity.to_yojson original = Runtime_response_identity.to_yojson (read_identity ())));
  let reloaded = read_identity () in
  Alcotest.(check string) "reload reads the submitted model" "original-model" reloaded.model_id;
  Alcotest.(check string) "reload reads the submitted provider" "actual-provider" reloaded.provider_id;
  let request = match V.load_request base_path request_id with Ok request -> request | Error detail -> Alcotest.fail detail in
  let output = `Assoc [ "producer_execution", Runtime_response_identity.to_yojson reloaded
    ; "producer_execution", `Null ] in
  let ambiguous = { request with output } in
  (match V.request_of_yojson (V.request_to_yojson ambiguous) with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "observation corruption cannot gate request reading: %s" detail);
  (match V.producer_execution ambiguous with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "duplicate provenance must be diagnosed, never selected by field order")

let suites =
  [ ( "storage"
    , [ Alcotest.test_case "create and load" `Quick test_create_and_load
      ; Alcotest.test_case "submitting response identity survives later responses and reload" `Quick
        test_submitting_response_identity_survives_later_responses_and_reload
      ; Alcotest.test_case "create rejects blank criterion" `Quick
        test_create_rejects_blank_criterion_before_write
      ; Alcotest.test_case "delete request (idempotent)" `Quick test_delete_request
      ; Alcotest.test_case "scan requests" `Quick test_scan_requests
      ; Alcotest.test_case "scan missing dir stays quiet" `Quick
        test_scan_missing_dir_stays_quiet
      ; Alcotest.test_case "verifications dir resolves active store" `Quick
        test_verifications_dir_resolves_active_store
      ; Alcotest.test_case "request path uses current store" `Quick
        test_request_path_uses_current_store
      ; Alcotest.test_case "scan isolates bad entry with metric" `Quick
        test_scan_isolates_bad_entry_with_metric
      ; Alcotest.test_case "scan reports every unreadable entry" `Quick
        test_scan_reports_every_unreadable_entry
      ; Alcotest.test_case "scan rereads current content" `Quick
        test_scan_rereads_current_request_content
      ; Alcotest.test_case "scan runs on the domain pool when one is installed" `Quick
        test_scan_runs_on_the_domain_pool_when_one_is_installed
      ] )
  ]
