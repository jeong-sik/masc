open Alcotest
open Masc
open Keeper_shutdown_types

module Http = Http_server_eio
module Api = Server_dashboard_http_keeper_shutdown_reconciliation

let () = Mirage_crypto_rng_unix.use_default ()

let require_ok error = function Ok value -> value | Error value -> fail (error value)
let store_ok result = require_ok Keeper_shutdown_store.error_to_string result

let operation_fixture keeper_name =
  let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
    (`Assoc [ "name", `String keeper_name; "trace_id", `String "http-absence-original" ])) in
  let now = Masc_domain.now_iso () in
  { schema_version; revision = 1; operation_id = Operation_id.generate (); keeper_name
  ; lane_ownership = Dormant_meta
  ; trace_id = require_ok Fun.id (Keeper_id.Trace_id.of_string "http-absence-original")
  ; actor = "original-operator"
  ; cleanup_intent = { reason = Operator_stop_retain_meta; remove_session = false }
  ; turn_disposition = No_inflight_turn; expected_backlog_version = 0; owned_task_ids = []
  ; join_evidence = Some { lane_outcome = Lane_shutdown_requested
      ; terminal = Terminal_stopped; cleanup_error = None }
  ; phase = Finalized
      { cleanup = { settled_task_ids = []; pending_confirms_removed = 0
          ; meta_snapshot_digest = Keeper_meta_json.Snapshot_digest.of_meta meta }
      ; meta_removed = false; session_removed = false; registry_unregistered = true
      ; completion = Completion_not_requested }
  ; created_at = now; updated_at = now }
;;

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

let with_fixture f =
  let base_path = Filename.temp_dir "keeper-shutdown-ack-http" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Keeper_shutdown_intake_fence.For_testing.reset ();
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () -> Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Masc_test_rbac_fixture.with_fixture ~base_path
        ~operator_keepers:[ "absent-http-owner"; "retry-http-owner"; "audit-retry-owner" ]
      @@ fun fx ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      let config = Mcp_server.workspace_config state in
      ignore (Workspace.init config ~agent_name:None);
      ignore (require_ok Keeper_owner_registry.install_error_to_string
        (Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
          config));
      Server_auth.For_testing.restore_server_state (Some state);
      let admin_get = Masc_test_rbac_fixture.admin_headers fx in
      let admin_post =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let router = Server_routes_http_routes_dashboard.add_routes ~sw
        ~clock:(Eio.Stdenv.clock env) (Http.Router.create ()) in
      let operation = operation_fixture "absent-http-owner" in
      store_ok (Keeper_shutdown_store.persist_new ~config operation);
      f ~config ~router ~operation ~fx ~admin_get ~admin_post ~worker)
;;

let path operation = Printf.sprintf
  "/api/v1/keepers/%s/shutdown-operations/%s/absence-acknowledgement"
  operation.keeper_name (Operation_id.to_string operation.operation_id)
;;

let http ~router ?(headers = []) ~meth ~path ?(body = "") () =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let output = Buffer.create 1024 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
      |> String.concat ""
    in
    let raw_request = Printf.sprintf
      "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sX-Masc-Agent: spoofed-header-actor\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
      meth path extra_headers (String.length body) body in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () = match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total + iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok bytes); drain ()
      | `Yield | `Close _ -> () in
    drain ();
    let raw = Buffer.contents output in
    let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
    let rec body_offset index =
      if index + 4 > String.length raw then fail ("no HTTP body: " ^ raw)
      else if String.sub raw index 4 = "\r\n\r\n" then index + 4 else body_offset (index + 1) in
    let offset = body_offset 0 in
    status, Yojson.Safe.from_string (String.sub raw offset (String.length raw - offset)))
;;

let request_fields preview =
  let open Yojson.Safe.Util in
  [ "schema", `String "masc.keeper_shutdown.absence_acknowledgement.request.v1"
  ; "expected_revision", member "expected_revision" preview
  ; "expected_backlog_version", member "expected_backlog_version" preview
  ; "reason", `String "Confirmed this retained shutdown has no remaining owner or work" ]
;;

let load ~config operation = store_ok (Keeper_shutdown_store.load ~config
  ~keeper_name:operation.keeper_name operation.operation_id)
;;

let test_real_router_requires_admin_for_preview_and_commit () =
  with_fixture (fun ~config ~router ~operation ~fx:_ ~admin_get ~admin_post ~worker ->
    let path = path operation in
    List.iter (fun meth ->
      let status, _ = http ~router ~meth ~path () in
      check int "anonymous denied before handler" 401 status;
      let status, _ = http ~router ~headers:[ "authorization", "Bearer invalid-token" ] ~meth ~path () in
      check int "invalid bearer denied" 401 status;
      let status, _ = http ~router ~headers:worker ~meth ~path () in
      check int "worker forbidden" 403 status) [ "GET"; "POST" ];
    let status, preview = http ~router ~headers:admin_get ~meth:"GET" ~path () in
    check int "admin preview" 200 status;
    check bool "preview never authorizes eligibility" false
      Yojson.Safe.Util.(preview |> member "eligibility_checked" |> to_bool);
    check bool "preview is exact original evidence" true
      (Yojson.Safe.Util.member "operation" preview = Keeper_shutdown_store.to_json operation);
    let unknown_path = Printf.sprintf
      "/api/v1/keepers/%s/shutdown-operations/%s/absence-acknowledgement"
      operation.keeper_name (Operation_id.to_string (Operation_id.generate ())) in
    let status, _ = http ~router ~headers:admin_get ~meth:"GET" ~path:unknown_path () in
    check int "preview requires the exact existing operation" 404 status;
    let status, _ = http ~router ~headers:admin_post ~meth:"POST" ~path:unknown_path
      ~body:(Yojson.Safe.to_string (`Assoc (request_fields preview))) () in
    check int "commit cannot redirect an unknown operation identity" 404 status;
    check bool "unauthorized calls and preview do not mutate" true (load ~config operation = operation);
    check bool "suffix not accepted by exact route" true
      (Option.is_none (Api.route (path ^ "/extra"))))
;;

let test_commit_rechecks_preview_and_records_verified_actor () =
  with_fixture (fun ~config ~router ~operation ~fx ~admin_get ~admin_post ~worker:_ ->
    let path = path operation in
    let preview () =
      let status, json = http ~router ~headers:admin_get ~meth:"GET" ~path () in
      check int "preview succeeds" 200 status; json in
    let first = preview () in
    let fields = request_fields first in
    let post fields = http ~router ~headers:admin_post ~meth:"POST" ~path
      ~body:(Yojson.Safe.to_string (`Assoc fields)) () in
    List.iter (fun malformed ->
      let status, _ = post malformed in
      check int "strict body rejected" 400 status)
      [ ("actor", `String "spoofed-body-actor") :: fields
      ; ("expected_revision", `Int 1) :: fields
      ; List.remove_assoc "reason" fields
      ; ("reason", `String "  ") :: List.remove_assoc "reason" fields
      ; ("expected_revision", `String "1") :: List.remove_assoc "expected_revision" fields ];
    let status, _ = post (("expected_revision", `Int 0) :: List.remove_assoc "expected_revision" fields) in
    check int "stale exact operation revision" 409 status;
    let backlog = require_ok Fun.id (Workspace_backlog.read_backlog_r config) in
    Workspace_backlog.write_backlog config backlog;
    let status, _ = post fields in
    check int "stale authoritative backlog version" 409 status;
    let current_fields = request_fields (preview ()) in
    let metadata = Keeper_types_profile.keeper_meta_path config operation.keeper_name in
    Out_channel.with_open_bin metadata (fun channel -> output_string channel "a new physical owner observation");
    let status, _ = post current_fields in
    check int "new metadata after preview refuses commit" 409 status;
    check bool "all refusals preserve original shutdown evidence" true (load ~config operation = operation);
    Unix.unlink metadata;
    let status, response = post current_fields in
    check int "authorized commit" 200 status;
    let acknowledged = load ~config operation in
    check bool "HTTP result matches persisted record" true
      (Yojson.Safe.Util.member "operation" response = Keeper_shutdown_store.to_json acknowledged);
    (match acknowledged.phase, operation.phase with
     | Operator_absence_acknowledged ack, Finalized original ->
       check string "actor is verified bearer owner"
         (Masc_test_rbac_fixture.admin_actor fx) ack.actor;
       check bool "original retained finalization unchanged" true (ack.finalization = original);
       check bool "does not manufacture removal" false ack.finalization.meta_removed
     | _ -> fail "missing durable acknowledgement");
    let status, repeated = post current_fields in
    check int "same operator request can retry" 200 status;
    check string "retry result is explicit" "already_acknowledged"
      Yojson.Safe.Util.(repeated |> member "status" |> to_string);
    check bool "retry leaves evidence unchanged" true (load ~config operation = acknowledged))
;;

let test_purge_workspace_admission_and_retry () =
  with_fixture (fun ~config ~router ~operation:_ ~fx:_ ~admin_get:_ ~admin_post ~worker:_ ->
    let existing_name = "http-existing-purge" in
    let new_keeper_name = "http-new-purge" in
    let agent_name = "http-plain-agent" in
    let legacy_agent_name = "http-legacy-agent" in
    let existing =
      { (operation_fixture existing_name) with
        revision = 0
      ; cleanup_intent =
          { reason = Dashboard_keeper_purge { requested_name = existing_name }
          ; remove_session = true }
      ; join_evidence = None
      ; phase = Prepared }
    in
    store_ok (Keeper_shutdown_store.persist_new ~config existing);
    (match Keeper_shutdown_intake_fence.restore_shutdown
       ~base_path:config.base_path ~keeper_name:existing_name
       ~operation_id:existing.operation_id with
     | Keeper_shutdown_intake_fence.Restored -> ()
     | Already_restored | Restore_conflict _ -> fail "could not seed existing purge");
    let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String new_keeper_name; "trace_id", `String "http-purge-original" ])) in
    ignore (require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta));
    (match Keeper_dashboard_purge.resolve config new_keeper_name with
     | Ok (Some (Keeper_dashboard_purge.Runtime_keeper _)) -> ()
     | Ok (Some (Keeper_dashboard_purge.Configuration_only _)) | Ok None | Error _ ->
       fail "new Keeper fixture did not resolve as a runtime Keeper");
    let meta_path = Keeper_types_profile.keeper_meta_path config new_keeper_name in
    let meta_before = In_channel.with_open_bin meta_path In_channel.input_all in
    let agent_path = Filename.concat (Workspace.agents_dir config)
      (Workspace.safe_filename agent_name ^ ".json") in
    let legacy_agent_path = Filename.concat (Workspace.agents_dir config)
      (Workspace.safe_filename legacy_agent_name ^ ".json") in
    Out_channel.with_open_bin agent_path (fun channel -> output_string channel "agent fixture");
    Out_channel.with_open_bin legacy_agent_path (fun channel -> output_string channel "legacy fixture");
    let base = Unix.realpath config.base_path in
    let root = Unix.realpath (Workspace.masc_dir config) in
    let expected base_path masc_root =
      `Assoc [ "base_path", `String base_path; "masc_root", `String masc_root ] in
    let post name fields =
      http ~router ~headers:admin_post ~meth:"POST" ~path:"/api/v1/dashboard/agents/purge"
        ~body:(Yojson.Safe.to_string (`Assoc (("agent_name", `String name) :: fields))) () in
    let assert_unchanged () =
      check bool "existing purge is unchanged" true (load ~config existing = existing);
      check bool "existing purge has no duplicate" true
        (store_ok (Keeper_shutdown_store.list_for_keeper ~config ~keeper_name:existing_name) = [ existing ]);
      check bool "no new Keeper purge was created" true
        (store_ok (Keeper_shutdown_store.list_for_keeper ~config ~keeper_name:new_keeper_name) = []);
      check bool "no new Keeper intake fence was reserved" true
        (Option.is_none (Keeper_shutdown_intake_fence.shutdown_operation_id
          ~base_path:config.base_path ~keeper_name:new_keeper_name));
      check bool "new Keeper metadata is unchanged" true
        (In_channel.with_open_bin meta_path In_channel.input_all = meta_before);
      check bool "plain agent artifact is unchanged" true
        (Sys.file_exists agent_path
         && In_channel.with_open_bin agent_path In_channel.input_all = "agent fixture")
    in
    List.iter (fun expected_workspace ->
      List.iter (fun name ->
        let status, response = post name [ "expected_workspace", expected_workspace ] in
        check int "foreign workspace is refused" 409 status;
        check string "refusal identifies workspace mismatch" "workspace_precondition_failed"
          Yojson.Safe.Util.(response |> member "code" |> to_string);
        assert_unchanged ()) [ existing_name; new_keeper_name; agent_name ])
      [ expected (base ^ "-other") root; expected base (root ^ "-other") ];
    List.iter (fun fields ->
      let status, _ = post existing_name fields in
      check int "malformed workspace is refused" 400 status;
      assert_unchanged ())
      [ [ "expected_workspace", `Null ]
      ; [ "expected_workspace", `Assoc [ "base_path", `String base ] ]
      ; [ "expected_workspace", expected "" root ]
      ; [ "expected_workspace", expected base root; "expected_workspace", expected base root ] ];
    let status, _ = http ~router ~headers:admin_post ~meth:"POST"
      ~path:"/api/v1/dashboard/agents/purge" ~body:"{}" () in
    check int "missing agent name remains invalid" 400 status;
    let status, _ = post "" [] in
    check int "empty agent name remains invalid" 400 status;
    assert_unchanged ();
    let keeper_only = "expected_target_kind", `String "keeper" in
    let status, _ = post agent_name [keeper_only; "expected_workspace", expected base root] in
    check int "a missing Keeper cannot select a plain agent" 404 status;
    assert_unchanged ();
    List.iter (fun fields ->
      let status, _ = post agent_name fields in
      check int "invalid or duplicate target conditions are rejected" 400 status;
      assert_unchanged ())
      [ [ "expected_target_kind", `Null ]; [ keeper_only; keeper_only ] ];
    let assert_existing status response =
      check int "existing operation remains retryable" 202 status;
      check string "retry names the same operation" (Operation_id.to_string existing.operation_id)
        Yojson.Safe.Util.(response |> member "operation_id" |> to_string);
      assert_unchanged ()
    in
    let status, response = post existing_name [ keeper_only; "expected_workspace", expected base root ] in
    assert_existing status response;
    let status, response = post existing_name [] in
    assert_existing status response;
    let post_retry path fields =
      http ~router ~headers:admin_post ~meth:"POST" ~path
        ~body:(Yojson.Safe.to_string (`Assoc
          (("keeper_name", `String existing_name)
           :: ("operation_id", `String (Operation_id.to_string existing.operation_id))
           :: fields))) ()
    in
    List.iter (fun retry_path ->
      List.iter (fun expected_workspace ->
        let status, response = post_retry retry_path [ "expected_workspace", expected_workspace ] in
        check int "foreign workspace is refused on deletion retry" 409 status;
        check string "retry refusal identifies workspace mismatch" "workspace_precondition_failed"
          Yojson.Safe.Util.(response |> member "code" |> to_string);
        assert_unchanged ())
        [ expected (base ^ "-other") root; expected base (root ^ "-other") ];
      List.iter (fun fields ->
        let status, _ = post_retry retry_path fields in
        check int "malformed workspace is refused on deletion retry" 400 status;
        assert_unchanged ())
        [ [ "expected_workspace", `Null ]
        ; [ "expected_workspace", `Assoc [ "base_path", `String base ] ]
        ; [ "expected_workspace", expected "" root ]
        ; [ "expected_workspace", expected base root; "expected_workspace", expected base root ] ])
      [ "/api/v1/dashboard/keepers/deletions/retry"
      ; "/api/v1/dashboard/keepers/configuration-deletions/retry" ];
    let status, _ = post agent_name [ "expected_workspace", expected base root ] in
    check int "matching workspace can delete the fixture agent" 200 status;
    check bool "matching purge removed its agent artifact" false (Sys.file_exists agent_path);
    let status, _ = post legacy_agent_name [] in
    check int "a client without a precondition can still purge" 200 status;
    check bool "legacy purge removed its agent artifact" false (Sys.file_exists legacy_agent_path))
;;

(* Agent record files fold case, so the agent named in capitals and the Keeper
   have one file, and it is the Keeper's. *)
let test_a_plain_agent_purge_keeps_a_keepers_record () =
  with_fixture (fun ~config ~router ~operation:_ ~fx:_ ~admin_get:_ ~admin_post ~worker:_ ->
    let keeper_name = "http-recorded-keeper" in
    let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "trace_id", `String "http-recorded" ])) in
    ignore (require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta));
    let now = Masc_domain.now_iso () in
    let agent : Masc_domain.agent =
      { id = None; name = keeper_name; agent_type = "keeper"; status = Masc_domain.Active
      ; capabilities = []; current_task = None; session_bound_at = now; last_seen = now
      ; meta = None } in
    let record = Filename.concat (Workspace.agents_dir config)
      (Workspace.safe_filename keeper_name ^ ".json") in
    let write text = Out_channel.with_open_bin record (fun channel -> output_string channel text) in
    let purge_in_capitals () =
      fst (http ~router ~headers:admin_post ~meth:"POST"
        ~path:"/api/v1/dashboard/agents/purge"
        ~body:(Yojson.Safe.to_string
          (`Assoc [ "agent_name", `String (String.uppercase_ascii keeper_name) ])) ()) in
    write (Yojson.Safe.to_string (Masc_domain.agent_to_yojson agent));
    check int "no agent has the name in capitals" 404 (purge_in_capitals ());
    check bool "the Keeper's agent record stays" true (Sys.file_exists record);
    write "{";
    check int "a record that does not say whose it is refuses the purge" 500 (purge_in_capitals ());
    check bool "the unreadable record stays" true (Sys.file_exists record))
;;

let test_explicit_task_retry_authorization_cas_and_readback () =
  with_fixture (fun ~config ~router ~operation:ownerless ~fx ~admin_get ~admin_post ~worker ->
    let retry_path operation = Printf.sprintf
      "/api/v1/keepers/%s/shutdown-operations/%s/task-settlement-retry"
      operation.keeper_name (Operation_id.to_string operation.operation_id) in
    let path = retry_path ownerless in
    List.iter (fun meth ->
      let status, _ = http ~router ~meth ~path () in
      check int "anonymous retry endpoint denied" 401 status;
      let status, _ = http ~router ~headers:worker ~meth ~path () in
      check int "worker cannot preview or retry task settlement" 403 status) ["GET"; "POST"];
    let status, observed = http ~router ~headers:admin_get ~meth:"GET" ~path () in
    check int "finalized record is readable without an Owner" 200 status;
    check bool "owner absence does not hide original completion evidence" true
      (Yojson.Safe.Util.member "operation" observed = Keeper_shutdown_store.to_json ownerless);
    check bool "finalized operation is not retry eligible" false
      Yojson.Safe.Util.(observed |> member "eligible" |> to_bool);
    let keeper_name = "retry-http-owner" in
    let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String "http-task-retry-original"])) in
    ignore (require_ok Keeper_owner_registry.command_error_to_string
      (Keeper_owner_registry.create_meta ~base_path:config.base_path meta));
    let operation = { ownerless with operation_id = Operation_id.generate (); keeper_name
      ; trace_id = require_ok Fun.id (Keeper_id.Trace_id.of_string "http-task-retry-original")
      ; join_evidence = None; expected_backlog_version = (require_ok Fun.id (Workspace_backlog.read_backlog_r config)).version
      ; phase = Blocked { stage = Task_settlement; detail = "retained refusal, never parsed" } } in
    store_ok (Keeper_shutdown_store.persist_new ~config operation);
    ignore (require_ok Keeper_owner_registry.command_error_to_string
      (Keeper_owner_registry.restore_shutdown ~base_path:config.base_path ~keeper_name ~operation_id:operation.operation_id));
    (match Keeper_shutdown_intake_fence.restore_shutdown ~base_path:config.base_path ~keeper_name ~operation_id:operation.operation_id with
     | Restored | Already_restored -> () | Restore_conflict _ -> fail "retry fence fixture failed");
    let path = retry_path operation in
    let preview () =
      let status, json = http ~router ~headers:admin_get ~meth:"GET" ~path () in
      check int "exact blocked operation preview" 200 status; json in
    let fields preview =
      [ "schema", `String "masc.keeper_shutdown.task_settlement_retry.request.v1"
      ; "expected_revision", Yojson.Safe.Util.member "expected_revision" preview
      ; "expected_backlog_version", Yojson.Safe.Util.member "expected_backlog_version" preview
      ; "reason", `String "Rechecked the original owner, trace, task receipts and backlog" ] in
    let post fields = http ~router ~headers:admin_post ~meth:"POST" ~path
      ~body:(Yojson.Safe.to_string (`Assoc fields)) () in
    let first = preview () in
    check bool "exact retained operation is eligible" true
      Yojson.Safe.Util.(first |> member "eligible" |> to_bool);
    let initial = fields first in
    List.iter (fun malformed ->
      let status, _ = post malformed in check int "strict retry request" 400 status)
      [ ("actor", `String "spoofed-actor") :: initial
      ; ("expected_revision", `Int operation.revision) :: initial
      ; ("reason", `String " ") :: List.remove_assoc "reason" initial
      ; ("schema", `String "unknown") :: List.remove_assoc "schema" initial ];
    let status, _ = post (("expected_revision", `Int 0) :: List.remove_assoc "expected_revision" initial) in
    check int "stale operation revision is a conflict" 409 status;
    let backlog = require_ok Fun.id (Workspace_backlog.read_backlog_r config) in
    Workspace_backlog.write_backlog config backlog;
    let status, _ = post initial in
    check int "stale backlog is a conflict" 409 status;
    check bool "all failed requests retain original operation" true (load ~config operation = operation);
    let fresh = fields (preview ()) in
    let before = require_ok Fun.id (Workspace_backlog.read_backlog_r config) in
    let status, response = post fresh in
    check bool "preparation is distinct from scheduling" true (status = 200 || status = 202);
    check bool "explicit operation CAS applied" true Yojson.Safe.Util.(response |> member "applied" |> to_bool);
    check bool "worker reservation never claims completion" false Yojson.Safe.Util.(response |> member "completed" |> to_bool);
    let committed = store_ok (Keeper_shutdown_store.of_json (Yojson.Safe.Util.member "operation" response)) in
    (match committed.phase with Finalizing_tasks [] -> () | _ -> fail "POST did not return the preparation receipt");
    check bool "preparation preserves immutable actor and intent" true (immutable_fields_equal operation committed);
    check bool "POST did not mutate the canonical Task backlog" true
      (require_ok Fun.id (Workspace_backlog.read_backlog_r config) = before);
    let status, readback = http ~router ~headers:admin_get ~meth:"GET" ~path () in
    check int "the same GET observes post-prepare progress" 200 status;
    let current = load ~config operation in
    check bool "readback returns the current canonical operation phase and receipts" true
      (Yojson.Safe.Util.member "operation" readback = Keeper_shutdown_store.to_json current);
    check bool "an advanced operation is no longer retry eligible" false
      Yojson.Safe.Util.(readback |> member "eligible" |> to_bool);
    let status, _ = post fresh in
    check int "original request is not replayed after its CAS" 409 status;
    let audit =
      Masc_test_deps.Audit_rows.read config
      |> List.filter
           (Masc_test_deps.Audit_rows.has_action
              (Audit_log.Custom "keeper_shutdown_task_settlement_retry"))
    in
    check bool "authenticated actor and supplied reason are audited" true
      (List.exists (fun (entry : Masc_test_deps.Audit_rows.row) ->
        String.equal entry.agent_id (Masc_test_rbac_fixture.admin_actor fx)
        && Yojson.Safe.Util.member "reason" entry.details = List.assoc "reason" fresh) audit))
;;

let test_audit_io_failure_keeps_the_applied_receipt () =
  with_fixture (fun ~config ~router ~operation:original ~fx:_ ~admin_get ~admin_post ~worker:_ ->
    let keeper_name = "audit-retry-owner" in
    let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "trace_id", `String "http-absence-original" ])) in
    ignore (require_ok Keeper_owner_registry.command_error_to_string
      (Keeper_owner_registry.create_meta ~base_path:config.base_path meta));
    let operation = { original with keeper_name; operation_id = Operation_id.generate ()
      ; expected_backlog_version = (require_ok Fun.id (Workspace_backlog.read_backlog_r config)).version
      ; join_evidence = None; phase = Blocked { stage = Task_settlement; detail = "retained refusal" } } in
    store_ok (Keeper_shutdown_store.persist_new ~config operation);
    ignore (require_ok Keeper_owner_registry.command_error_to_string
      (Keeper_owner_registry.restore_shutdown ~base_path:config.base_path ~keeper_name ~operation_id:operation.operation_id));
    (match Keeper_shutdown_intake_fence.restore_shutdown ~base_path:config.base_path ~keeper_name ~operation_id:operation.operation_id with
     | Restored | Already_restored -> () | Restore_conflict _ -> fail "audit fixture fence conflict");
    let path = Printf.sprintf "/api/v1/keepers/%s/shutdown-operations/%s/task-settlement-retry"
      keeper_name (Operation_id.to_string operation.operation_id) in
    let body = Yojson.Safe.to_string (`Assoc
      [ "schema", `String "masc.keeper_shutdown.task_settlement_retry.request.v1"
      ; "expected_revision", `Int operation.revision
      ; "expected_backlog_version", `Int operation.expected_backlog_version
      ; "reason", `String "Rechecked the original operation" ]) in
    let audit_dir = Dated_jsonl.Store.dir
      (Dated_jsonl.Store.at (Workspace_utils.dated_store_root config) Dated_jsonl.Store.Root.Audit) in
    let saved = audit_dir ^ ".fixture-saved" in
    let existed = Sys.file_exists audit_dir in
    if existed then Unix.rename audit_dir saved;
    Fs_compat.save_file audit_dir "a file cannot contain an audit day ledger";
    Fun.protect ~finally:(fun () -> Unix.unlink audit_dir; if existed then Unix.rename saved audit_dir) (fun () ->
      let status, response = http ~router ~headers:admin_post ~meth:"POST" ~path ~body () in
      check bool "audit I/O cannot erase an applied response" true (status = 200 || status = 202);
      check bool "operation CAS remains applied" true Yojson.Safe.Util.(response |> member "applied" |> to_bool);
      check string "audit failure is a separate observation" "unavailable"
        Yojson.Safe.Util.(response |> member "audit" |> member "state" |> to_string);
      let prepared = store_ok (Keeper_shutdown_store.of_json (Yojson.Safe.Util.member "operation" response)) in
      check int "preparation revision survives audit failure" (operation.revision + 1) prepared.revision;
      let status, readback = http ~router ~headers:admin_get ~meth:"GET" ~path () in
      check int "the exact operation remains observable" 200 status;
      check bool "readback is the stored operation" true
        (Yojson.Safe.Util.member "operation" readback = Keeper_shutdown_store.to_json (load ~config operation))))
;;

(* The route admits any Admin, and a person's Keeper is not the operator's to
   delete, whether or not it ever ran. *)
let test_a_persons_keeper_is_not_purged () =
  with_fixture (fun ~config ~router ~operation:_ ~fx ~admin_get:_ ~admin_post ~worker:_ ->
    let person = "kp-purge-person" in
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
      ~keeper_id:"purge-person" ~engine_name:person;
    let definition =
      Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path person in
    let written = "[keeper]\ninstructions = \"Only my owner reads this.\"\n" in
    Fs_compat.mkdir_p (Filename.dirname definition);
    Out_channel.with_open_bin definition (fun channel -> output_string channel written);
    let refused what name =
      let status, _ = http ~router ~headers:admin_post ~meth:"POST"
        ~path:"/api/v1/dashboard/agents/purge"
        ~body:(Yojson.Safe.to_string (`Assoc [ "agent_name", `String name ])) () in
      check int what 403 status;
      check string "the definition is as it was" written
        (In_channel.with_open_bin definition In_channel.input_all);
      check bool "no purge was recorded" true
        (store_ok (Keeper_shutdown_store.list_for_keeper ~config ~keeper_name:person) = [])
    in
    refused "a definition that never ran is refused" person;
    refused "the name is judged as the purge reads it" (" " ^ person ^ " ");
    let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String person; "trace_id", `String "purge-person" ])) in
    ignore (require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta));
    refused "a Keeper that ran is refused" person)
;;

(* A record says who deleted the Keeper, where its files lay and what failed. *)
let test_deletion_records_are_for_the_operator () =
  with_fixture (fun ~config:_ ~router ~operation:_ ~fx:_ ~admin_get ~admin_post:_ ~worker ->
    let read headers =
      fst (http ~router ~headers ~meth:"GET" ~path:"/api/v1/dashboard/keepers/deletions" ())
    in
    check int "a member is refused" 403 (read worker);
    check int "the operator reads them" 200 (read admin_get))
;;

let () = run "keeper shutdown acknowledgement HTTP"
  [ "actual router", [ test_case "admin authorization and observational preview" `Quick
        test_real_router_requires_admin_for_preview_and_commit
    ; test_case "preview recheck and verified actor commit" `Quick
        test_commit_rechecks_preview_and_records_verified_actor
    ; test_case "purge admits the captured workspace before existing and new work" `Quick
        test_purge_workspace_admission_and_retry
    ; test_case "a purge of a plain agent keeps a Keeper's record" `Quick
        test_a_plain_agent_purge_keeps_a_keepers_record
    ; test_case "a person's Keeper is not purged" `Quick
        test_a_persons_keeper_is_not_purged
    ; test_case "deletion records are for the operator" `Quick
        test_deletion_records_are_for_the_operator
    ; test_case "explicit task retry authorization CAS and observation" `Quick
        test_explicit_task_retry_authorization_cas_and_readback
    ; test_case "audit I/O preserves the applied receipt" `Quick
        test_audit_io_failure_keeps_the_applied_receipt ] ]
