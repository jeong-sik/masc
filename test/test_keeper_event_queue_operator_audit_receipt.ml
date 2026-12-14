open Alcotest

module Boundary = Server_dashboard_http_keeper_event_queue_operator.For_testing

let member name json = Yojson.Safe.Util.member name json
let contains text needle = Re.execp (Re.compile (Re.str needle)) text

let check_unavailable receipt =
  check bool "audit failure stays visible" false
    (member "recorded" receipt |> Yojson.Safe.Util.to_bool);
  check string "stable public failure code"
    "keeper_event_queue_audit_unavailable"
    (member "code" receipt |> Yojson.Safe.Util.to_string)

let test_success () =
  let calls = ref 0 in
  let receipt = Boundary.record_audit (fun () -> incr calls) in
  check int "one append attempt" 1 !calls;
  check bool "successful append is recorded" true
    (member "recorded" receipt |> Yojson.Safe.Util.to_bool)

let test_opaque_exception () =
  let secret = "opaque-credential-69e1204367a94795a85a979ba572bf4a" in
  let diagnostic = secret ^ String.make (64 * 1024) 'x' in
  let receipt = Boundary.record_audit (fun () -> raise (Sys_error diagnostic)) in
  check_unavailable receipt;
  let serialized = Yojson.Safe.to_string receipt in
  check bool "opaque exception payload is not projected" false
    (contains serialized secret);
  check bool "large exception payload is not projected" false
    (contains serialized diagnostic)

let test_filesystem_failure () =
  let path = Filename.temp_file "opaque-audit-credential-" "" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    (* A regular file cannot contain a child: this fails independently of the
       process's UID and produces a real Sys_error containing the private path. *)
    let child = Filename.concat path "audit.jsonl" in
    let receipt = Boundary.record_audit (fun () ->
      let channel = open_out_bin child in
      close_out channel) in
    check_unavailable receipt;
    check bool "filesystem path is not projected" false
      (contains (Yojson.Safe.to_string receipt) path))

let test_cancellation () =
  let cancellation = Eio.Cancel.Cancelled (Failure "audit-cancelled") in
  match Boundary.record_audit (fun () -> raise cancellation) with
  | _ -> fail "cancellation was converted to an audit receipt"
  | exception caught ->
    check bool "the original cancellation propagates" true (caught == cancellation)

module Operator = Server_dashboard_http_keeper_event_queue_operator
module Q = Keeper_event_queue
module S = Keeper_event_queue_state
module P = Keeper_event_queue_persistence

let ok = function Ok x -> x | Error detail -> fail detail

(* Exercise the post-auth HTTP handler and request codec with an operation
   whose source commit already made it to disk before the response was lost. *)
let post state keeper_name body =
  let path = "/api/v1/keepers/" ^ keeper_name ^ "/events/operator" in
  let request = Printf.sprintf
      "POST %s HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
      path (String.length body) body in
  let conn = Httpun.Server_connection.create (fun raw ->
    let reqd = Masc.Http_reqd.of_httpun raw in
    let request = Httpun.Reqd.request raw in
    let keeper_name = match Operator.route request.target with
      | Some name -> name | None -> fail "unknown event operator path" in
    Masc.Http_server_eio.Request.read_body_async reqd (fun body ->
      Operator.handle_post state ~actor:"operator" request reqd ~keeper_name body)) in
  let len = String.length request in
  ignore (Httpun.Server_connection.read_eof conn
            (Bigstringaf.of_string request ~off:0 ~len) ~off:0 ~len);
  let output = Buffer.create 1024 in
  let rec drain () =
    match Httpun.Server_connection.next_write_operation conn with
    | `Write parts ->
      let bytes = List.fold_left (fun n (part : Bigstringaf.t Httpun.IOVec.t) ->
        Buffer.add_string output (Bigstringaf.substring part.buffer ~off:part.off ~len:part.len);
        n + part.len) 0 parts in
      Httpun.Server_connection.report_write_result conn (`Ok bytes);
      drain ()
    | `Close _ | `Yield -> Buffer.contents output
  in
  let raw = drain () in
  if not (String.starts_with ~prefix:"HTTP/1.1 200 " raw) then fail raw;
  let start = Re.Group.stop (Re.exec (Re.compile (Re.str "\r\n\r\n")) raw) 0 in
  let receipt = Yojson.Safe.from_string (String.sub raw start (String.length raw - start)) in
  check bool "committed operation" true (member "ok" receipt |> Yojson.Safe.Util.to_bool);
  member "result" receipt

let test_replay failure () =
  let base_path = Filename.temp_dir "transfer-projection-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) @@ fun () ->
  let state = Masc.Mcp_server.For_testing.create_state ~base_path in
  let config = Masc.Mcp_server.workspace_config state in
  let from_keeper = "transfer-from" and to_keeper = "transfer-to" in
  let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
  let outbox () = S.transition_outbox (load from_keeper) in
  let target () = S.pending_selections (load to_keeper) in
  let set_target trace =
    let meta = ok (Masc_test_deps.meta_of_json_fixture
                      (`Assoc ["name", `String to_keeper; "trace_id", `String trace])) in
    ok (Masc.Keeper_meta_store.replace_snapshot config meta);
    meta.runtime.trace_id in
  let trace = set_target "bound-trace" in
  let source : Q.stimulus =
    { post_id = "post-for-transfer"; urgency = Normal; arrived_at = 1.
    ; payload = Board_signal
        {kind = Post_created; author = "alice"; title = "welcome"; content = "hello"
        ; hearth = None; updated_at = None; audience = Audience_discoverable} } in
  ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:from_keeper source));
  let selected = List.hd (S.pending_selections (load from_keeper)) in
  let transfer : P.accepted_transfer =
    { from_keeper; to_keeper; operator_operation_id = "move-to-target"
    ; source; source_incarnation = selected.admitted_revision; target_trace_id = trace } in
  let receipt = match ok (P.transfer_pending_accepted_result
                           ~base_path ~keeper_name:from_keeper ~applied_at:2. ~transfer ()) with
    | Transition_applied receipt -> receipt
    | _ -> fail "expected a new transfer" in
  let request = Yojson.Safe.to_string (`Assoc
    [ "schema", `String "keeper_event_queue.operator.request.v2"
    ; "action", `String "transfer"
    ; "source_ref", `String (S.source_snapshot_ref source)
    ; "source_incarnation", `String (Int64.to_string transfer.source_incarnation)
    ; "operator_operation_id", `String transfer.operator_operation_id
    ; "target_keeper", `String to_keeper ]) in
  let replay status =
    let result = post state from_keeper request in
    check string "same transition" receipt.transition_id
      (member "transition_id" result |> Yojson.Safe.Util.to_string);
    check string "HTTP disposition" status (member "status" result |> Yojson.Safe.Util.to_string);
    result in
  let ledger = Masc.Keeper_reaction_ledger.store_dir ~base_path ~keeper_name:from_keeper in
  let stage = match failure with
    | `Target -> ignore (set_target "different-trace"); "target_projection"
    | `Ledger ->
      Fs_compat.mkdir_p (Filename.dirname ledger);
      Out_channel.with_open_bin ledger (fun ch -> output_string ch "blocked");
      "projection" in
  let awaiting = outbox () in
  check int "source committed" 1 (List.length awaiting);
  let failed = replay "committed_followup_failed" in
  check string "reported stage" stage (member "stage" failed |> Yojson.Safe.Util.to_string);
  (match failure with
   | `Target ->
     check bool "no unauthorized delivery" true (target () = []);
     check bool "exact recovery record retained" true (awaiting = outbox ());
     check bool "no source projection" false (Sys.file_exists ledger);
     ignore (set_target "bound-trace")
   | `Ledger ->
     check int "target committed before source ledger" 1 (List.length (target ()));
     check bool "same recoverable operation" true (awaiting = outbox ());
     Unix.unlink ledger;
     ignore (set_target "after-acceptance"));
  P.For_testing.reset_snapshot_cache_for_testing ();
  (match Masc.Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name:from_keeper with
   | Ok Transition_converged -> ()
   | Ok _ -> fail "outbox did not drain"
   | Error error -> fail (Masc.Keeper_event_queue_recovery.projection_error_to_string error));
  check int "source retired" 0 (List.length (outbox ()));
  check bool "source was recorded" true (Sys.is_directory ledger);
  check bool "exactly one target binding" true
    (S.accepted_transfer_projections (load to_keeper) = [transfer]);
  let selection = match target () with
    | [selection] when selection.source = source -> selection
    | _ -> fail "expected the original post exactly once" in
  ok (P.ack_pending_result ~base_path ~keeper_name:to_keeper ~selection ());
  ignore (replay "already_applied");
  check bool "consumed target never resurrects" true (target () = [])

let () =
  run "Keeper event queue operator audit receipt"
    [ "recording",
      [ test_case "success" `Quick test_success
      ; test_case "opaque large exception" `Quick test_opaque_exception
      ; test_case "real filesystem failure" `Quick test_filesystem_failure
      ; test_case "cancellation propagates" `Quick test_cancellation
      ]
    ; "transfer",
      [ test_case "target changed before acceptance" `Quick (test_replay `Target)
      ; test_case "source ledger unavailable after acceptance" `Quick (test_replay `Ledger)
      ]
    ]
