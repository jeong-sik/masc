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
let operator_reply ~status state keeper_name body =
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
  let committed = status = 200 in
  let prefix = Printf.sprintf "HTTP/1.1 %d " status in
  if not (String.starts_with ~prefix raw) then fail raw;
  let start = Re.Group.stop (Re.exec (Re.compile (Re.str "\r\n\r\n")) raw) 0 in
  let receipt = Yojson.Safe.from_string (String.sub raw start (String.length raw - start)) in
  check bool "committed operation" committed (member "ok" receipt |> Yojson.Safe.Util.to_bool);
  (if committed then (
     let submitted = Yojson.Safe.from_string body in
     let operation = member "operation" receipt in
     check string "the affected Keeper" keeper_name (member "keeper_name" receipt |> Yojson.Safe.Util.to_string);
     List.iter (fun field ->
       check bool ("the committed address includes " ^ field) true
         (member field operation = member field submitted))
       [ "action"; "source_ref"; "source_incarnation"; "operator_operation_id" ];
     check bool "private reason stays out of the reply" true (member "reason" operation = `Null))
   else check bool "no committed operation on a conflict" true (member "operation" receipt = `Null));
  member (if committed then "result" else "error") receipt

let post ?(committed = true) state keeper_name body =
  operator_reply ~status:(if committed then 200 else 409) state keeper_name body

module Intent = Masc.Keeper_paused_work_disposition_receipt

let save_intent ?(resume = false) config ~at (transfer : P.accepted_transfer) =
  let receipt : Intent.t =
    { keeper_name = transfer.from_keeper
    ; expected_trace_id = ok (Keeper_id.Trace_id.of_string "source-trace")
    ; operator_operation_id = transfer.operator_operation_id
    ; requested_at = at
    ; operation = if resume then Resume_owner else Transfer_owner
        { from_keeper = transfer.from_keeper; to_keeper = transfer.to_keeper
        ; target_trace_id = transfer.target_trace_id; source = transfer.source
        ; source_incarnation = transfer.source_incarnation
        ; continuation_binding = Intent.continuation_binding_of_source transfer.source } } in
  match ok (Intent.with_keeper_lock config ~keeper_name:transfer.from_keeper
              (fun lock -> Intent.save_if_absent lock config receipt)) |> ok with
  | Created -> ()
  | Queue_conflict -> fail "intent id already in queue"
  | Existing _ -> fail "intent already present"

let with_transfer run =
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
  let request = Yojson.Safe.to_string (`Assoc
    [ "schema", `String "keeper_event_queue.operator.request.v2"
    ; "action", `String "transfer"
    ; "source_ref", `String (S.source_snapshot_ref source)
    ; "source_incarnation", `String (Int64.to_string transfer.source_incarnation)
    ; "operator_operation_id", `String transfer.operator_operation_id
    ; "target_keeper", `String to_keeper ]) in
  run ~base_path ~state ~sw ~config ~set_target ~request transfer

(* Use the product ledger's retention rule, including its choice to keep
   or drop the previous operation when the next receipt displaces it. *)
let displace ~base_path ~keeper_name (sibling : Q.stimulus) =
  ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name sibling));
  let selection =
    match S.pending_selections (ok (P.load_state_result ~base_path ~keeper_name)) with
    | [entry] -> entry
    | _ -> fail "expected only the sibling"
  in
  let receipt =
    match ok (P.terminalize_pending_turn_completed_result
                ~base_path ~keeper_name ~applied_at:4. ~selection ()) with
    | Turn_terminal_committed (Transition_applied receipt) -> receipt
    | _ -> fail "expected a fresh completion"
  in
  ok (Masc.Keeper_reaction_ledger.project_event_queue_transition_outbox_result
        ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id);
  P.For_testing.reset_snapshot_cache_for_testing ()

let cancel_json ~operator_operation_id ~source_ref ~source_incarnation ~reason =
  Yojson.Safe.to_string (`Assoc
    [ "schema", `String "keeper_event_queue.operator.request.v2"
    ; "action", `String "cancel"; "reason", `String reason
    ; "source_ref", `String source_ref
    ; "source_incarnation", `String (Int64.to_string source_incarnation)
    ; "operator_operation_id", `String operator_operation_id ])

let fresh action () =
  with_transfer @@ fun ~base_path ~state ~sw ~config ~set_target:_ ~request
       (transfer : P.accepted_transfer) ->
  let from_keeper, to_keeper = transfer.from_keeper, transfer.to_keeper in
  let source_meta = ok (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String from_keeper; "trace_id", `String "source-trace"])) in
  ok (Masc.Keeper_meta_store.replace_snapshot config source_meta);
  (match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok _ -> ()
   | Error err -> fail (Masc.Keeper_owner_registry.install_error_to_string err));
  ignore (Masc.Keeper_registry.For_testing.register ~base_path from_keeper source_meta);
  Fun.protect ~finally:Masc.Keeper_registry.For_testing.clear @@ fun () ->
  let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
  let source = load from_keeper in
  match action with
  | `Ready ->
    let target_meta = match ok (Masc.Keeper_meta_store.read_meta config to_keeper) with
      | Some meta -> meta | None -> fail "missing target metadata" in
    let target = Masc.Keeper_registry.For_testing.register ~base_path to_keeper target_meta in
    Masc.Keeper_wake_flag.set target.fiber_wakeup false;
    let result = post state from_keeper request in
    check string "HTTP applied" "applied" (member "status" result |> Yojson.Safe.Util.to_string);
    check bool "the running target is woken" true
      (Masc.Keeper_wake_flag.get target.fiber_wakeup);
    check bool "moved and projected" true
      (S.pending_selections (load from_keeper) = [] && S.transition_outbox (load from_keeper) = []
       && S.accepted_transfer_projections (load to_keeper) = [transfer])
  | `Stopping ->
    let module Fence = Masc.Keeper_shutdown_intake_fence in
    let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
    let target = load to_keeper in
    (match Fence.begin_shutdown ~base_path ~keeper_name:to_keeper ~operation_id with
     | Fence.Reserved _ -> ()
     | Fence.Already_reserved _ -> fail "shutdown fixture already reserved");
    Fun.protect ~finally:(fun () ->
      ignore (Fence.rollback_shutdown ~base_path ~keeper_name:to_keeper ~operation_id
              : Fence.rollback_result))
      (fun () -> ignore (post ~committed:false state from_keeper request));
    check bool "a stopping target receives nothing and the source keeps its event" true
      (source = load from_keeper && target = load to_keeper)
  | `Retained | `Reused ->
    ignore (post state from_keeper request);
    let selection = List.hd (S.pending_selections (load to_keeper)) in
    ok (P.ack_pending_result ~base_path ~keeper_name:to_keeper ~selection ());
    let sibling = { transfer.source with post_id = "sibling"; arrived_at = 3. } in
    displace ~base_path ~keeper_name:from_keeper sibling;
    let target = load to_keeper in
    if action = `Retained then (
      let result = post state from_keeper request in
      check string "confirmed the consumed binding" "already_applied"
        (member "status" result |> Yojson.Safe.Util.to_string))
    else (
      ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:from_keeper sibling));
      let before = load from_keeper in
      let next = List.hd (S.pending_selections before) in
      let cancel = cancel_json ~operator_operation_id:transfer.operator_operation_id
          ~source_ref:(S.source_snapshot_ref next.source)
          ~source_incarnation:next.admitted_revision ~reason:"new operation" in
      ignore (post ~committed:false state from_keeper cancel);
      check bool "a different row survives reuse of a transfer id" true (before = load from_keeper));
    check bool "no second delivery after a cache reset" true (target = load to_keeper)
  | `Locked ->
    ok (Intent.with_keeper_lock config ~keeper_name:from_keeper (fun _ ->
      ignore (post ~committed:false state from_keeper request)));
    check bool "writer contention precedes the ACK" true (source = load from_keeper);
    ignore (post state from_keeper request);
    check bool "retry commits once" true
      (S.accepted_transfer_projections (load to_keeper) = [transfer])
  | `Cancel ->
    save_intent config ~resume:true ~at:2. transfer;
    let fields = Yojson.Safe.from_string request |> Yojson.Safe.Util.to_assoc in
    let cancel = Yojson.Safe.to_string (`Assoc (
      ("action", `String "cancel") :: ("reason", `String "operator") ::
      List.remove_assoc "action" (List.remove_assoc "target_keeper" fields))) in
    ignore (post ~committed:false state from_keeper cancel);
    check bool "receipt blocks ordinary cancellation" true (source = load from_keeper)
  | (`Conflicting_id | `Paused) as conflict ->
    (match conflict with
     | `Paused -> save_intent config ~at:2. transfer
     | `Conflicting_id ->
       let other = {transfer with source = {transfer.source with post_id = "different"}} in
       let history = Masc.Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name:to_keeper in
       ignore (ok (P.project_accepted_transfer_guarded_result ~history ~base_path
         ~keeper_name:to_keeper ~transfer:other ~after_commit:ignore
         ~authorize_first_projection:(fun () -> Ok ()))));
    let target = load to_keeper in
    ignore (post ~committed:false state from_keeper request);
    check bool "refused before source mutation" true
      (source = load from_keeper && target = load to_keeper)

let test_replay ?(collision = false) failure () =
  with_transfer @@ fun ~base_path ~state ~sw:_ ~config ~set_target ~request
       (transfer : P.accepted_transfer) ->
  let from_keeper, to_keeper, source = transfer.from_keeper, transfer.to_keeper, transfer.source in
  let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
  (* Older writers could leave two independent records with one id.
     Seed them directly, bypassing the new operator-id guard. *)
  if collision then save_intent config ~resume:true ~at:3. transfer;
  let outbox () = S.transition_outbox (load from_keeper) in
  let target () = S.pending_selections (load to_keeper) in
  let receipt = match ok (P.transfer_pending_accepted_result
                           ~base_path ~keeper_name:from_keeper ~applied_at:2. ~transfer ()) with
    | Transition_applied receipt -> receipt
    | _ -> fail "expected a new transfer" in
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

let operation_namespace scenario () =
  with_transfer @@ fun ~base_path ~state ~sw:_ ~config:_ ~set_target:_ ~request:_
       (transfer : P.accepted_transfer) ->
  let keeper_name = transfer.from_keeper in
  let source, source_incarnation = transfer.source, transfer.source_incarnation in
  let source_ref = S.source_snapshot_ref source and reason = "operator" in
  let schedule_id =
    S.schedule_cancel_operation_id ~keeper_name ~admitted_revision:source_incarnation source
  in
  let turn_id = Printf.sprintf "turn-attempt-terminal:%Ld:%s" source_incarnation source_ref in
  let request operator_operation_id =
    cancel_json ~source_ref ~source_incarnation ~operator_operation_id ~reason
  in
  let load () = ok (P.load_state_result ~base_path ~keeper_name) in
  match scenario with
  | `Reserved ->
    let before = load () in
    List.iter (fun id ->
      ignore (post ~committed:false state keeper_name (request id));
      check bool "reserved id leaves the source pending" true (before = load ()))
      [schedule_id; turn_id; Printf.sprintf "schedule-cancel:%s:%s:0" keeper_name (String.make 64 'a')];
    ignore (post state keeper_name (request "schedule-cancel:operator-note"))
  | `Automatic ->
    let first = List.hd (S.pending_selections (load ())) in
    ok (P.ack_pending_result ~base_path ~keeper_name ~selection:first ());
    let occurrence_id = "auto-1" in
    let wake : Q.stimulus =
      { post_id = occurrence_id; urgency = Normal; arrived_at = 1.
      ; payload = Schedule_due
          { occurrence_id; schedule_instance_id = "instance"; schedule_id = "schedule"
          ; due_at = 1.; title = None; message = "wake"; payload_digest = "digest"
          ; result_delivery = None } }
    in
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name wake));
    let entry = List.hd (S.pending_selections (load ())) in
    let id = S.schedule_cancel_operation_id ~keeper_name
        ~admitted_revision:entry.admitted_revision wake in
    check int "ordinary automatic withdrawal" 1
      (ok (Masc.Keeper_registry_event_queue.cancel_scheduled_wakes_result
             ~base_path keeper_name ~applied_at:2. ~schedule_ids:["schedule"] ~reason:"retired"));
    let withdrawn = load () in
    let echo = cancel_json ~operator_operation_id:id ~reason:"retired"
        ~source_ref:(S.source_snapshot_ref wake) ~source_incarnation:entry.admitted_revision in
    ignore (post ~committed:false state keeper_name echo);
    check bool "another caller leaves the exact receipt alone" true (withdrawn = load ());
    displace ~base_path ~keeper_name {source with post_id = "next"; arrived_at = 3.};
    ignore (post ~committed:false state keeper_name echo);
    check bool "automatic withdrawal leaves the full slot" true
      (S.prior_disposition_by_operation_id id (load ()) = None);
    let module Ledger = Masc.Keeper_reaction_ledger in
    let occurrence () =
      Ledger.schedule_occurrence_receipt_result ~base_path ~keeper_name ~occurrence_id in
    let original = match ok (occurrence ()) with
      | Some witness -> witness
      | None -> fail "missing independent schedule receipt" in
    let file = Ledger.For_testing.schedule_occurrence_receipt_path
        ~base_path ~keeper_name ~occurrence_id in
    let changed = S.Projected_witness
        {original with source_incarnation = Int64.succ original.source_incarnation} in
    ok (Fs_compat.save_file_atomic file
          (Yojson.Safe.to_string (S.durable_disposition_to_yojson changed)));
    check bool "a changed schedule generation cannot use the same address" true
      (Result.is_error (occurrence ()))
  | `Direct ->
    let before = load () in
    let cancellation : P.accepted_cancellation =
      { source; source_incarnation; operator_operation_id = schedule_id; reason } in
    let transfer = {transfer with operator_operation_id = turn_id} in
    check bool "schedule address cannot cancel a board row" true
      (Result.is_error (P.cancel_pending_accepted_result ~base_path ~keeper_name
                          ~applied_at:2. ~cancellation ()));
    check bool "transfer cannot own a turn address" true
      (Result.is_error (P.transfer_pending_accepted_result ~base_path ~keeper_name
                          ~applied_at:2. ~transfer ()));
    check bool "no writes" true (before = load ())
  | `Other_keeper ->
    let id = S.schedule_cancel_operation_id ~keeper_name:transfer.to_keeper
        ~admitted_revision:source_incarnation source in
    let move = {transfer with operator_operation_id = id} in
    ignore (ok (P.transfer_pending_accepted_result ~base_path ~keeper_name
                  ~applied_at:2. ~transfer:move ()));
    (match Masc.Keeper_registry_event_queue.project_accepted_transfer_durable_result
             ~base_path transfer.to_keeper ~transfer:move with
     | Transfer_projection_committed -> ()
     | _ -> fail "recipient claimed the sender's reserved namespace");
    P.For_testing.reset_snapshot_cache_for_testing ();
    let restored = ok (P.load_state_result ~base_path ~keeper_name:transfer.to_keeper) in
    check bool "target reloads the exact sender and operation" true
      (S.accepted_transfer_projections restored = [move]);
    check bool "the sender owns the operation" true
      (Option.is_some (S.prior_disposition_by_operation_id id (load ())))
  | `Paused ->
    let receipt : Intent.t =
      { keeper_name; expected_trace_id = ok (Keeper_id.Trace_id.of_string "source-trace")
      ; operator_operation_id = turn_id; requested_at = 3.; operation = Resume_owner } in
    check bool "a reserved id cannot become a paused intent at restore" true
      (Result.is_error (Intent.of_yojson (Intent.to_yojson receipt)))
  | (`Outbox | `Full | `Compact | `Wal | `Overlapping) as surface ->
    let before = load () in
    let operator_operation_id = if surface = `Overlapping then "ordinary" else schedule_id in
    let cancellation : P.accepted_cancellation =
      {source; source_incarnation; operator_operation_id; reason} in
    (* A bare state has no storage owner. Exercise the actual owner's reader. *)
    let staged, _ = ok (S.cancel_pending_accepted ~applied_at:2. ~cancellation before) in
    let entry = List.hd (S.transition_outbox staged) in
    let project staged =
      let pending = List.hd (S.transition_outbox staged) in
      ok (S.mark_transition_projected ~transition_id:pending.receipt.transition_id
            ~retain_previous:(fun _ -> true) staged) in
    let root = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let save file json =
      ok (Fs_compat.save_file_atomic (Filename.concat root file)
            (Yojson.Safe.to_string json ^ "\n")) in
    let snapshot s = save P.snapshot_filename (S.to_yojson s) in
    (match surface with
     | `Outbox -> snapshot staged
     | `Full -> snapshot (project staged)
     | `Compact ->
       let sibling = {source with post_id = "sibling"; arrived_at = 3.} in
       let current = S.with_pending (Q.enqueue Q.empty sibling) (project staged) in
       let selection = List.hd (S.pending_selections current) in
       let next, _ = ok (S.terminalize_pending_turn_completed ~applied_at:4. ~selection current) in
       snapshot (project next)
     | `Wal ->
       save P.transition_wal_filename (`Assoc
         ["schema", `String Keeper_event_queue_schema.transition_wal
         ;"base_path", `String base_path; "keeper_name", `String keeper_name
         ;"pre_state", S.to_yojson before; "outbox_entry", S.outbox_entry_to_yojson entry])
     | `Overlapping ->
       let fields = Yojson.Safe.Util.to_assoc (S.to_yojson staged) in
       save P.snapshot_filename (`Assoc (("evicted_transition_ids",
            `List [`String ("pending-transfer:" ^ operator_operation_id)])
            :: List.remove_assoc "evicted_transition_ids" fields)));
    P.For_testing.reset_snapshot_cache_for_testing ();
    check bool "refuse conflicting operation before cache or replay" true
      (Result.is_error (P.validate_existing_state_read_only_result ~base_path ~keeper_name))
  | `Evicted ->
    (* Model the prior ledger retiring an ordinary transfer without a
       paused-work receipt. The bounded eviction record still names it. *)
    ignore (ok (P.transfer_pending_accepted_result ~base_path ~keeper_name ~applied_at:2.
                  ~transfer ()));
    let retire () = ok (P.project_transition_outbox_result ~base_path ~keeper_name
        ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> false)) in
    retire ();
    let next = {source with post_id = "next"; arrived_at = 3.} in
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name next));
    let selection = List.hd (S.pending_selections (load ())) in
    ignore (ok (P.terminalize_pending_turn_completed_result
                  ~base_path ~keeper_name ~applied_at:4. ~selection ()));
    retire ();
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name source));
    P.For_testing.reset_snapshot_cache_for_testing ();
    let before = load () in
    let entry = List.hd (S.pending_selections before) in
    ignore (post ~committed:false state keeper_name
      (cancel_json ~source_ref ~source_incarnation:entry.admitted_revision
         ~operator_operation_id:transfer.operator_operation_id ~reason));
    check bool "known retirement is not a free id" true (before = load ())

(* A response can be lost before the FIFO is published. The first
   exact retry finishes that projection. Exercise the real ledger's
   retention policy on both external and automatic displacements. *)
let cancellation_history () =
  with_transfer @@ fun ~base_path ~state ~sw:_ ~config:_ ~set_target:_ ~request:_
       (transfer : P.accepted_transfer) ->
  let keeper_name = transfer.from_keeper and operator_operation_id = "first-cancel" in
  let source = transfer.source and source_incarnation = transfer.source_incarnation in
  let source_ref = S.source_snapshot_ref source and reason = "obsolete" in
  let request revision reason =
    cancel_json ~operator_operation_id ~source_ref ~source_incarnation:revision ~reason
  in
  let reload () =
    P.For_testing.reset_snapshot_cache_for_testing ();
    ok (P.load_state_result ~base_path ~keeper_name)
  in
  let enqueue source =
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name source));
    match S.pending_selections (reload ()) with
    | [selection] -> selection
    | _ -> fail "expected the new arrival only"
  in
  let original = reload () in
  let fields = Yojson.Safe.from_string (request source_incarnation reason) |> Yojson.Safe.Util.to_assoc in
  List.iter (fun value ->
    let body = `Assoc (("source_incarnation", `String value) :: List.remove_assoc "source_incarnation" fields) in
    ignore (operator_reply ~status:400 state keeper_name (Yojson.Safe.to_string body));
    check bool "malformed address preserves the queue" true (original = reload ()))
    [ "0" ^ Int64.to_string source_incarnation; "0x10"; "9223372036854775808" ];
  let first =
    match ok (P.cancel_pending_accepted_result ~base_path ~keeper_name ~applied_at:2.
               ~cancellation:{source; source_incarnation; operator_operation_id; reason} ()) with
    | Transition_applied receipt -> receipt
    | _ -> fail "the original cancellation was not a new commit"
  in
  let repeat label =
    let result = post state keeper_name (request source_incarnation reason) in
    check string label "already_applied" (member "status" result |> Yojson.Safe.Util.to_string);
    check string "same transition" first.transition_id
      (member "transition_id" result |> Yojson.Safe.Util.to_string)
  in
  let conflict revision why =
    let before = reload () in
    ignore (post ~committed:false state keeper_name (request revision why));
    check bool "a conflict preserves the queue" true (before = reload ())
  in
  check int "awaiting publication" 1 (List.length (S.transition_outbox (reload ())));
  conflict source_incarnation "changed";
  repeat "lost response before publication";
  let full = reload () in
  check int "projected by exact retry" 0 (List.length (S.transition_outbox full));
  check bool "latest receipt belongs to this cancellation" true (S.last_transition full = Some first);
  repeat "latest full receipt";
  let sibling post_id = { source with post_id; arrived_at = 3. } in
  let other = enqueue (sibling "unrelated-cancel") in
  let second =
    cancel_json ~operator_operation_id:"second-cancel"
      ~source_ref:(S.source_snapshot_ref other.source)
      ~source_incarnation:other.admitted_revision ~reason:"distinct"
  in
  ignore (post state keeper_name second);
  displace ~base_path ~keeper_name (sibling "first-turn");
  displace ~base_path ~keeper_name (sibling "second-turn");
  let next = enqueue source in
  check bool "the same stimulus was readmitted at a new revision" true
    (next.admitted_revision <> source_incarnation && Keeper_event_queue_time.exact next.source source);
  let before = reload () in
  let retained = S.projected_dispositions before |> List.filter_map (function
      | S.Projected_witness row -> Some row.operator_operation_id
      | S.Current_receipt _ -> None)
  in
  check (list string) "displaced operator cancellations only, newest first"
    ["second-cancel"; operator_operation_id] retained;
  (match S.prior_disposition_by_operation_id operator_operation_id before with
   | Some (Projected_witness w) -> check string "original compact receipt" first.transition_id w.transition_id
   | _ -> fail "the operator's displaced cancellation was lost");
  repeat "older receipt behind another compact operation";
  check bool "the old cancellation cannot consume a new arrival" true (before = reload ());
  conflict next.admitted_revision reason;
  conflict source_incarnation "changed"

(* The queue keeps a control character as a space. The same request sent again
   is the same cancellation, not a conflict with the one that is kept. *)
let cancellation_quoting_a_terminal () =
  with_transfer @@ fun ~base_path:_ ~state ~sw:_ ~config:_ ~set_target:_ ~request:_
       (transfer : P.accepted_transfer) ->
  let request =
    cancel_json ~operator_operation_id:"quoting-cancel"
      ~source_ref:(S.source_snapshot_ref transfer.source)
      ~source_incarnation:transfer.source_incarnation
      ~reason:"printed \027[31mred\027[0m text"
  in
  ignore (post state transfer.from_keeper request);
  P.For_testing.reset_snapshot_cache_for_testing ();
  check string "the same request again" "already_applied"
    (post state transfer.from_keeper request
     |> member "status" |> Yojson.Safe.Util.to_string)

let compact_cancellation mutation () =
  with_transfer @@ fun ~base_path ~state ~sw:_ ~config:_ ~set_target:_ ~request:_
       (transfer : P.accepted_transfer) ->
  let keeper_name = transfer.from_keeper and operator_operation_id = "cancel-compact" in
  let source = transfer.source and source_incarnation = transfer.source_incarnation in
  let source_ref = S.source_snapshot_ref source and reason = "operator" in
  let load () = ok (P.load_state_result ~base_path ~keeper_name) in
  let project () =
    ok (P.project_transition_outbox_result ~base_path ~keeper_name
          ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true)) in
  let cancel source_ref source_incarnation reason =
    cancel_json ~operator_operation_id ~source_ref ~source_incarnation ~reason in
  let original = cancel source_ref source_incarnation reason in
  ignore (ok (P.cancel_pending_accepted_result ~base_path ~keeper_name ~applied_at:2.
    ~cancellation:{source; source_incarnation; operator_operation_id; reason} ()));
  project ();
  let replay label =
    let result = post state keeper_name original in
    check string label "already_applied" (member "status" result |> Yojson.Safe.Util.to_string)
  in
  let wrong_reason = cancel source_ref source_incarnation "another reason" in
  replay "exact full receipt";
  ignore (post ~committed:false state keeper_name wrong_reason);
  let sibling = { source with post_id = "sibling"; arrived_at = 3. } in
  ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name sibling));
  let selection = List.hd (S.pending_selections (load ())) in
  ignore (ok (P.terminalize_pending_turn_completed_result
                ~base_path ~keeper_name ~applied_at:4. ~selection ()));
  project ();
  replay "exact compact receipt";
  ignore (post ~committed:false state keeper_name wrong_reason);
  let file = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
      P.snapshot_filename in
  let source_ref, source_incarnation, reason, field, value = match mutation with
    | `Reason ->
      let changed = "different reason" in
      source_ref, source_incarnation, changed, "reason_ref", `String (S.disposition_reason_ref changed)
    | `Source ->
      let changed = S.source_snapshot_ref sibling in
      changed, source_incarnation, reason, "source_ref", `String changed
    | `Incarnation ->
      let changed = Int64.succ source_incarnation in
      source_ref, changed, reason, "source_incarnation", `Intlit (Int64.to_string changed)
    | `Transition ->
      source_ref, source_incarnation, reason, "transition_ref", `String (String.make 64 'a') in
  let map_field name f = function
    | `Assoc fields -> `Assoc (List.map (fun (k, v) -> k, if String.equal k name then f v else v) fields)
    | _ -> fail "missing object" in
  let update = map_field field (fun _ -> value) in
  let witness = if mutation = `Reason then map_field "disposition" update else update in
  let old = Yojson.Safe.from_file file in
  let changed = map_field "projected_dispositions" (function
    | `List [entry] -> `List [map_field "witness" witness entry]
    | _ -> fail "expected a single compact cancellation") old in
  check bool "modified the compact binding" false (Yojson.Safe.equal old changed);
  ok (Fs_compat.save_file_atomic file (Yojson.Safe.to_string changed));
  P.For_testing.reset_snapshot_cache_for_testing ();
  let before = load () in
  ignore (post ~committed:false state keeper_name original);
  ignore (post ~committed:false state keeper_name (cancel source_ref source_incarnation reason));
  check bool "a mismatched cancellation cannot change the queue" true (load () = before)

(* Reproduce the pre-upgrade order, including a second projection that
   displaces the last full receipt. No target has been installed yet. *)
let compact evidence () =
  with_transfer @@ fun ~base_path ~state ~sw:_ ~config ~set_target ~request
       (transfer : P.accepted_transfer) ->
  let from_keeper, to_keeper = transfer.from_keeper, transfer.to_keeper in
  let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
  let project () =
    ok (P.project_transition_outbox_result ~base_path ~keeper_name:from_keeper
          ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true)) in
  let other = {transfer with source = {transfer.source with post_id = "different"}} in
  (match evidence with
   | `Restore -> save_intent config ~at:2. transfer
   | `Wrong_time | `Wrong_time_consumed -> save_intent config ~at:3. transfer
   | `Wrong_payload -> save_intent config ~at:2. other
   | `Wrong_binding | `Missing | `Existing -> ());
  let first =
    match ok (P.transfer_pending_accepted_result
                ~base_path ~keeper_name:from_keeper ~applied_at:2. ~transfer ()) with
    | Transition_applied receipt -> receipt
    | _ -> fail "expected a new transfer" in
  project ();
  let next = {transfer.source with post_id = "next-post"; arrived_at = 3.} in
  ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:from_keeper next));
  let selection = List.hd (S.pending_selections (load from_keeper)) in
  ignore (ok (P.terminalize_pending_turn_completed_result ~base_path
                ~keeper_name:from_keeper ~applied_at:4. ~selection ()));
  project ();
  P.For_testing.reset_snapshot_cache_for_testing ();
  let source = load from_keeper in
  check bool "displaced into witness" true
    (S.prior_disposition_by_operation_id transfer.operator_operation_id source
     = Some (S.durable_of_projected_receipt first));
  let replay status =
    let result = post state from_keeper request in
    check string "original transition" first.transition_id
      (member "transition_id" result |> Yojson.Safe.Util.to_string);
    check string "compact replay" status (member "status" result |> Yojson.Safe.Util.to_string);
    check bool "no further source transition" true (source = load from_keeper);
    if status = "committed_followup_failed" then
      check string "target still unresolved" "target_projection"
        (member "stage" result |> Yojson.Safe.Util.to_string)
  in
  let install transfer =
    match Masc.Keeper_registry_event_queue.project_accepted_transfer_durable_result
            ~base_path to_keeper ~transfer with
    | Transfer_projection_committed -> ()
    | _ -> fail "could not install original destination" in
  let pending () = S.pending_selections (load to_keeper) in
  match evidence with
  | `Missing ->
    replay "committed_followup_failed";
    check bool "no invented target" true (pending () = [])
  | `Restore ->
    ignore (set_target "different-trace");
    replay "committed_followup_failed";
    check bool "new owner unaffected" true (pending () = []);
    ignore (set_target "bound-trace");
    replay "already_applied";
    replay "already_applied";
    check bool "installed once" true
      (List.map (fun (s : S.pending_selection) -> s.source) (pending ()) = [transfer.source]
       && S.accepted_transfer_projections (load to_keeper) = [transfer])
  | `Existing | `Wrong_time_consumed ->
    install transfer;
    let selection = List.hd (pending ()) in
    ok (P.ack_pending_result ~base_path ~keeper_name:to_keeper ~selection ());
    ignore (set_target "different-trace");
    replay (if evidence = `Existing then "already_applied" else "committed_followup_failed");
    check bool "consumed binding stays consumed" true (pending () = [])
  | (`Wrong_time | `Wrong_payload | `Wrong_binding) as mismatch ->
    if mismatch = `Wrong_binding then install other;
    let before = load to_keeper in
    replay "committed_followup_failed";
    check bool "conflicting evidence cannot install" true (before = load to_keeper)

let () =
  run "Keeper event queue operator audit receipt"
    [ "recording",
      [ test_case "success" `Quick test_success
      ; test_case "opaque large exception" `Quick test_opaque_exception
      ; test_case "real filesystem failure" `Quick test_filesystem_failure
      ; test_case "cancellation propagates" `Quick test_cancellation
      ]
    ; "operation id",
      [ test_case "only canonical automatic ids are reserved" `Quick (operation_namespace `Reserved)
      ; test_case "automatic withdrawal retains only the schedule receipt" `Quick
          (operation_namespace `Automatic)
      ; test_case "direct claims before WAL commit" `Quick (operation_namespace `Direct)
      ; test_case "sender owns the transfer id" `Quick (operation_namespace `Other_keeper)
      ; test_case "reserved paused intent read" `Quick (operation_namespace `Paused)
      ; test_case "reserved outbox entry" `Quick (operation_namespace `Outbox)
      ; test_case "reserved full receipt" `Quick (operation_namespace `Full)
      ; test_case "reserved compact receipt" `Quick (operation_namespace `Compact)
      ; test_case "reserved WAL entry" `Quick (operation_namespace `Wal)
      ; test_case "retired id overlaps another kind" `Quick (operation_namespace `Overlapping)
      ; test_case "evicted transfer still owns its id" `Quick (operation_namespace `Evicted) ]
    ; "cancellation",
      [ test_case "outbox through repeated displacement" `Quick cancellation_history
      ; test_case "a reason that quotes a terminal" `Quick cancellation_quoting_a_terminal
      ; test_case "reason matches only the edited witness" `Quick (compact_cancellation `Reason)
      ; test_case "another source under an earlier operation" `Quick (compact_cancellation `Source)
      ; test_case "another incarnation" `Quick (compact_cancellation `Incarnation)
      ; test_case "changed transition reference" `Quick (compact_cancellation `Transition) ]
    ; "transfer",
      [ test_case "new move commits both owners" `Quick (fresh `Ready)
      ; test_case "a stopping target takes no transfer" `Quick (fresh `Stopping)
      ; test_case "ordinary transfer survives real ledger projection" `Quick (fresh `Retained)
      ; test_case "a compact transfer id cannot cancel a new row" `Quick (fresh `Reused)
      ; test_case "conflicting target id keeps the source" `Quick (fresh `Conflicting_id)
      ; test_case "HTTP cannot take over an unacknowledged paused intent" `Quick (fresh `Paused)
      ; test_case "writer busy before ordinary transfer" `Quick (fresh `Locked)
      ; test_case "ordinary cancellation cannot take a resume id" `Quick (fresh `Cancel)
      ; test_case "legacy resume collision and transfer recovery" `Quick
          (test_replay ~collision:true `Target)
      ; test_case "legacy resume collision and HTTP projection" `Quick
          (test_replay ~collision:true `Ledger)
      ; test_case "compact witness without full evidence" `Quick (compact `Missing)
      ; test_case "restore a compact transfer from the exact intent" `Quick (compact `Restore)
      ; test_case "confirm a compact consumed binding" `Quick (compact `Existing)
      ; test_case "compact intent has another time" `Quick (compact `Wrong_time)
      ; test_case "a consumed target does not excuse a conflicting intent" `Quick
          (compact `Wrong_time_consumed)
      ; test_case "compact intent has another payload" `Quick (compact `Wrong_payload)
      ; test_case "compact binding has another payload" `Quick (compact `Wrong_binding)
      ; test_case "target changed before acceptance" `Quick (test_replay `Target)
      ; test_case "source ledger unavailable after acceptance" `Quick (test_replay `Ledger)
      ]
    ]
