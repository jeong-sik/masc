open Alcotest

module Operation = Keeper_chat_operation
module Id = Operation.Operation_id

let store_ok = function
  | Ok value -> value
  | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
;;

let id value =
  match Id.of_string value with
  | Ok value -> value
  | Error detail -> fail detail
;;

let source identity =
  `Assoc [ "kind", `String "dashboard"; "identity", `String identity ]
;;

let input text = `Assoc [ "text", `String text ]

let test_direct_message_digest_matches_proof_collector () =
  let input =
    `Assoc
      [ "schema", `String "masc.keeper_chat_operation.input.v1"
      ; "message", `String "자연스럽게 조사해 주세요.\n"
      ; "user_blocks", `List []
      ; "turn_instructions", `Null
      ; "surface_context", `Null
      ; "attachments", `List []
      ]
  in
  match Operation.execution_digest input with
  | Error detail -> fail detail
  | Ok digest ->
    check
      string
      "Python and OCaml canonical direct-message digest"
      "594b51dec1da445b2d33f746e66b75b914104f1c102d1eaa9e70fd8c007eceb4"
      digest
;;

let with_store name f =
  let directory = Filename.temp_dir ("keeper-chat-operations-" ^ name) "" in
  let path = Filename.concat directory Keeper_chat_operation_store.For_testing.database_file in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect
    ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result))
    (fun () -> f path store)
;;

let accepted = function
  | Keeper_chat_operation_queue.Accepted operation -> operation
  | Keeper_chat_operation_queue.Existing _ -> fail "first submission unexpectedly replayed"
;;

let get_exn store operation_id =
  match store_ok (Keeper_chat_operation_store.get store operation_id) with
  | Some operation -> operation
  | None -> fail "operation disappeared"
;;

let state operation = Operation.state_to_string operation.Operation.state

let claim_exn ?batch store ~now =
  match store_ok (Keeper_chat_operation_queue.claim_next ?batch store ~now) with
  | Some operation -> operation
  | None -> fail "no operation was claimable"
;;

(* What a turn records before it lets an official client run. *)
let enter_dispatch store ~now (operation : Operation.t) =
  store_ok (Keeper_chat_preparation_wait.enter_direct_preparation store ~now
    ~operation_id:operation.operation_id ~execution_digest:operation.execution_digest)
;;

let finalize_statement stmt =
  let rc = Sqlite3.finalize stmt in
  ignore (Sys.opaque_identity stmt);
  rc
;;

let close_database db =
  let closed = Sqlite3.db_close db in
  ignore (Sys.opaque_identity db);
  closed
;;

let test_schema_identity_and_failure_column () =
  with_store "schema" @@ fun path store ->
  check string "database file" "chat-operations.sqlite3" (Filename.basename path);
  store_ok (Keeper_chat_operation_store.close store);
  let db = Sqlite3.db_open ~mode:`READONLY path in
  Fun.protect
    ~finally:(fun () -> ignore (close_database db : bool))
    (fun () ->
       let text sql =
         let stmt = Sqlite3.prepare db sql in
         Fun.protect
           ~finally:(fun () -> ignore (finalize_statement stmt : Sqlite3.Rc.t))
           (fun () ->
              check bool "schema row" true (Sqlite3.step stmt = Sqlite3.Rc.ROW);
              Sqlite3.column_text stmt 0)
       in
       check string "the failure column accepts text and null on a strict table" "TEXT"
         (text "SELECT c.type FROM pragma_table_info('operations') c, pragma_table_list t \
                WHERE t.name = 'operations' AND t.strict AND c.name = 'failure_issue' \
                  AND NOT c.[notnull]");
       check
         string
         "schema identity"
         "masc.keeper_chat_operations.v3"
         (text "SELECT schema FROM metadata WHERE singleton = 1");
       check
         int64
         "application id"
         Keeper_chat_operation_store.For_testing.database_application_id
         (Int64.of_string (text "SELECT application_id FROM pragma_application_id")));
  let writer = Sqlite3.db_open ~mode:`NO_CREATE path in
  Fun.protect ~finally:(fun () -> ignore (close_database writer : bool)) (fun () ->
    let other_id = Int64.succ Keeper_chat_operation_store.For_testing.database_application_id in
    Sqlite3.Rc.check (Sqlite3.exec writer (Printf.sprintf "PRAGMA application_id=%Ld" other_id)));
  match Keeper_chat_operation_inspection.inspect_pending_inputs ~path with
  | Error (Keeper_chat_operation_store.Integrity_error _) -> ()
  | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
  | Ok _ -> fail "inspection accepted a valid chat schema bearing a foreign application id"
;;

let test_exact_idempotency_and_terminal_dedupe () =
  with_store "idempotency" @@ fun _path store ->
  let operation_id = id "kmsg-idempotency" in
  let original_source = source "operator" in
  let original_input = input "hello" in
  let first =
    Keeper_chat_operation_queue.submit
      store
      ~now:1.0
      ~operation_id
      ~source:original_source
      ~input:original_input
    |> store_ok
    |> accepted
  in
  check
    string
    "wire projection keeps execution identity"
    first.execution_digest
    Yojson.Safe.Util.(Operation.to_json first |> member "execution_digest" |> to_string);
  (match
     store_ok
       (Keeper_chat_operation_queue.submit
          store
          ~now:2.0
          ~operation_id
          ~source:original_source
          ~input:original_input)
   with
   | Keeper_chat_operation_queue.Existing replayed ->
     check string "same identity" (Id.to_string first.operation_id) (Id.to_string replayed.operation_id)
   | Keeper_chat_operation_queue.Accepted _ -> fail "same request was inserted twice");
  (match
     Keeper_chat_operation_queue.submit
       store
       ~now:3.0
       ~operation_id
       ~source:original_source
       ~input:(input "different")
   with
   | Error (Keeper_chat_operation_store.Idempotency_conflict observed) ->
     check string "conflicting id" (Id.to_string operation_id) (Id.to_string observed)
   | Error error -> fail ("wrong conflict: " ^ Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "different request reused an operation id");
  (match
     Keeper_chat_operation_queue.submit
       store
       ~now:3.5
       ~operation_id
       ~source:(source "different-actor")
       ~input:original_input
   with
   | Error (Keeper_chat_operation_store.Idempotency_conflict observed) ->
     check string "changed-source conflict" (Id.to_string operation_id) (Id.to_string observed)
   | Error error -> fail ("wrong source conflict: " ^ Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "different authorized actor reused an operation id");
  ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:4.0));
  let terminal =
    store_ok
      (Keeper_chat_operation_settlement.succeed_running
         store
         ~now:5.0
         ~operation_id
         ~outcome_ref:"transcript:terminal")
  in
  check string "succeeded" "succeeded" (state terminal);
  check bool "terminal input scrubbed" true (Option.is_none terminal.input);
  (match
     store_ok
       (Keeper_chat_operation_queue.submit
          store
          ~now:6.0
          ~operation_id
          ~source:original_source
          ~input:original_input)
   with
   | Keeper_chat_operation_queue.Existing replayed ->
     check string "terminal replay" "succeeded" (state replayed);
     check bool "replay stays scrubbed" true (Option.is_none replayed.input)
   | Keeper_chat_operation_queue.Accepted _ -> fail "terminal operation dedupe expired")
;;

let test_fifo_edit_move_cancel () =
  with_store "fifo" @@ fun _path store ->
  let submit ordinal =
    let operation_id = id (Printf.sprintf "kmsg-fifo-%d" ordinal) in
    let operation =
      Keeper_chat_operation_queue.submit
        store
        ~now:(float_of_int ordinal)
        ~operation_id
        ~source:(source "operator")
        ~input:(input (Printf.sprintf "message-%d" ordinal))
      |> store_ok
      |> accepted
    in
    operation_id, operation
  in
  let first_id, first = submit 1 in
  let second_id, second = submit 2 in
  let third_id, _third = submit 3 in
  let edited =
    store_ok (Keeper_chat_operation_queue.edit_queued store ~operation_id:second_id ~input:(input "edited"))
  in
  check bool "admission digest stable after edit" true
    (String.equal second.admission_digest edited.admission_digest);
  check bool "execution digest changes after edit" false
    (String.equal second.execution_digest edited.execution_digest);
  let moved = store_ok (Keeper_chat_operation_queue.move_queued_to_end store ~now:3.5 ~operation_id:first_id) in
  check bool "move allocates a later sequence" true
    (Int64.compare moved.sequence first.sequence > 0);
  let cancelled = store_ok (Keeper_chat_operation_settlement.cancel_queued store ~now:4.0 ~operation_id:third_id) in
  check string "cancelled" "cancelled" (state cancelled);
  check bool "cancel scrubbed input" true (Option.is_none cancelled.input);
  let queued = store_ok (Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10) in
  check
    (list string)
    "FIFO except explicit move"
    [ Id.to_string second_id; Id.to_string first_id ]
    (List.map (fun operation -> Id.to_string operation.Operation.operation_id) queued);
  let inventory = store_ok (Keeper_chat_operation_store.inventory store) in
  check int "queued projection" 2 inventory.queued_count;
  check int "terminal projection" 1 inventory.terminal_count;
  check bool "no running projection" true (Option.is_none inventory.running_operation_id);
  let running = Option.get (store_ok (Keeper_chat_operation_queue.claim_next store ~now:5.0)) in
  check string "edited operation runs first" (Id.to_string second_id) (Id.to_string running.operation_id);
  let inventory = store_ok (Keeper_chat_operation_store.inventory store) in
  check int "queued after claim" 1 inventory.queued_count;
  check bool "running projection" true
    (Option.exists (Id.equal second_id) inventory.running_operation_id);
  (match Keeper_chat_operation_queue.edit_queued store ~operation_id:second_id ~input:(input "late") with
   | Error (Keeper_chat_operation_store.Not_queued _) -> ()
   | Error error -> fail ("wrong edit race result: " ^ Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "running operation was edited")
;;

let test_restart_interrupts_running_once_and_preserves_queued () =
  with_store "restart" @@ fun path store ->
  let running_id = id "kmsg-restart-running" in
  let queued_id = id "kmsg-restart-queued" in
  let submit operation_id text now =
    Keeper_chat_operation_queue.submit store ~now ~operation_id ~source:(source "operator") ~input:(input text)
    |> store_ok
    |> ignore
  in
  submit running_id "running" 1.0;
  submit queued_id "queued" 2.0;
  enter_dispatch store ~now:3.5 (claim_exn store ~now:3.0);
  store_ok (Keeper_chat_operation_store.close store);
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect
    ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened : (unit, Keeper_chat_operation_store.error) result))
    (fun () ->
       (match store_ok (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4.0) with
        | [ interrupted ] ->
          check bool "the interrupted operation is returned by identity" true
            (Operation.Operation_id.equal interrupted.Operation.operation_id running_id)
        | interrupted ->
          failf "expected one running operation interrupted, got %d" (List.length interrupted));
       check int "settlement is idempotent" 0
         (List.length (store_ok (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:5.0)));
       let interrupted = get_exn reopened running_id in
       (match interrupted.state with
        | Operation.Failed
            { failure = { kind = Operation.Interrupted_by_restart; _ }; _ } -> ()
        | _ -> fail "running operation was not interrupted");
       check bool "interrupted input scrubbed" true (Option.is_none interrupted.input);
       let queued = get_exn reopened queued_id in
       check string "queued survives restart" "queued" (state queued);
       check bool "queued body survives" true (Option.is_some queued.input))
;;

let test_strict_json_rejects_duplicate_fields () =
  with_store "strict-json" @@ fun _path store ->
  let duplicate = `Assoc [ "text", `String "one"; "text", `String "two" ] in
  match
    Keeper_chat_operation_queue.submit
      store
      ~now:1.0
      ~operation_id:(id "kmsg-duplicate")
      ~source:(source "operator")
      ~input:duplicate
  with
  | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
  | Error error -> fail ("wrong strict JSON error: " ^ Keeper_chat_operation_store.error_to_string error)
  | Ok _ -> fail "duplicate JSON fields were accepted"
;;

let test_commit_failure_and_uncertain_readback () =
  with_store "commit-fault" @@ fun _path store ->
  let rejected_id = id "kmsg-before-commit" in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  (match
     Keeper_chat_operation_queue.submit
       store
       ~now:1.0
       ~operation_id:rejected_id
       ~source:(source "operator")
       ~input:(input "not committed")
   with
   | Error (Keeper_chat_operation_store.Store_unavailable _) -> ()
   | Error error -> fail ("wrong pre-commit error: " ^ Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "pre-commit failure was acknowledged");
  check bool "pre-commit state unchanged" true
    (Option.is_none (store_ok (Keeper_chat_operation_store.get store rejected_id)));
  let uncertain_id = id "kmsg-after-commit" in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  let accepted =
    Keeper_chat_operation_queue.submit
      store
      ~now:2.0
      ~operation_id:uncertain_id
      ~source:(source "operator")
      ~input:(input "committed")
    |> store_ok
    |> accepted
  in
  check string "uncertain submit read-back" "queued" (state accepted);
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  let running = Option.get (store_ok (Keeper_chat_operation_queue.claim_next store ~now:3.0)) in
  check string "uncertain running read-back" "running" (state running);
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
  let terminal =
    store_ok
      (Keeper_chat_operation_settlement.succeed_running
         store
         ~now:4.0
         ~operation_id:uncertain_id
         ~outcome_ref:"transcript:uncertain")
  in
  check string "uncertain terminal read-back" "succeeded" (state terminal)
;;

let test_classified_failure_reopens_with_its_batch () =
  with_store "failure-issue" @@ fun path store ->
  let prior = id "prior" and leader = id "leader" and member = id "member" in
  let submit store operation_id =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id
      ~source:(source "same") ~input:(input (Id.to_string operation_id))))
  in
  let fail_turn ?issue store operation_id =
    Keeper_chat_operation_settlement.fail_running ?issue store ~now:3. ~operation_id ~kind:Operation.Turn_exception
      ~detail:"check_effect" ~outcome_ref:(Some "private-turn-ref")
  in
  let stored (operation : Operation.t) =
    match operation.state with
    | Failed { failure; _ } ->
      check string "diagnostic preserved separately" "check_effect" failure.detail;
      check (option string) "reference preserved" (Some "private-turn-ref") failure.outcome_ref;
      Id.to_string operation.operation_id, Option.map Connector_notice.to_wire failure.issue
    | _ -> fail "expected a failed operation"
  in
  let inspect () =
    match store_ok (Keeper_chat_operation_inspection.inspect_durable_records ~path) with
    | Missing_durable_store -> fail "store disappeared"
    | Stored_durable_records { chat_operations; _ } -> List.map stored chat_operations
  in
  submit store prior;
  ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.));
  ignore (store_ok (fail_turn store prior));
  store_ok (Keeper_chat_operation_store.close store);
  (* Reproduce the original v3 schema with an existing terminal row. *)
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  Fun.protect ~finally:(fun () -> ignore (close_database db : bool)) (fun () ->
    Sqlite3.Rc.check (Sqlite3.exec db "ALTER TABLE operations DROP COLUMN failure_issue"));
  let issue_column () =
    let db = Sqlite3.db_open ~mode:`READONLY path in
    Fun.protect ~finally:(fun () -> ignore (close_database db : bool)) (fun () ->
      let stmt = Sqlite3.prepare db
        "SELECT 1 FROM pragma_table_info('operations') WHERE name = 'failure_issue'" in
      Fun.protect ~finally:(fun () -> ignore (finalize_statement stmt : Sqlite3.Rc.t)) (fun () ->
        match Sqlite3.step stmt with
        | Sqlite3.Rc.ROW -> true
        | Sqlite3.Rc.DONE -> false
        | rc -> fail (Sqlite3.Rc.to_string rc)))
  in
  let rows = list (pair string (option string)) in
  check rows "no classification inferred from an old diagnostic" ["prior", None] (inspect ());
  let store = store_ok (Keeper_chat_operation_store.open_existing ~path) in
  Fun.protect ~finally:(fun () -> store_ok (Keeper_chat_operation_store.close store)) (fun () ->
    List.iter (submit store) [leader; member];
    let batch _ _ = Ok (Some { Keeper_chat_operation_queue.members = [leader; member]; input = input "together" }) in
    ignore (store_ok (Keeper_chat_operation_queue.claim_next ~batch store ~now:2.));
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
    check bool "opening and claiming do not extend the schema" false (issue_column ());
    (match fail_turn ~issue:Connector_laws.Check_effect store leader with
     | Error (Keeper_chat_operation_store.Store_unavailable _) -> ()
     | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
     | Ok _ -> fail "rolled-back failure was acknowledged");
    check bool "rollback includes the new column" false (issue_column ());
    check rows "rollback leaves the batch pending" ["prior", None]
      (List.map stored (store_ok (Keeper_chat_operation_store.list_failed store)));
    Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit;
    let failed = store_ok (fail_turn ~issue:Connector_laws.Already_done store leader) in
    check bool "the classified failure and its column committed" true (issue_column ());
    check (pair string (option string)) "lost acknowledgement reads the committed issue"
      ("leader", Some "effect_committed") (stored failed));
  let expected = ["prior", None; "leader", Some "effect_committed"; "member", Some "effect_committed"] in
  check rows "read-only inspection has the same failures" expected (inspect ());
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> store_ok (Keeper_chat_operation_store.close reopened)) (fun () ->
    check rows "restart projection reads each operation's own issue" expected
      (List.map stored (store_ok (Keeper_chat_operation_store.list_failed reopened))))
;;

(* The next turn asks which replies were not delivered. An operation that failed
   before delivery is passed over, even with the reference of its turn, and a
   requeued operation counts from when it settled. *)
let test_a_reply_is_undelivered_until_a_later_one_settles () =
  with_store "undelivered-replies" @@ fun _path store ->
  let submit name ~now =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now ~operation_id:(id name)
      ~source:(source "same") ~input:(input name)))
  in
  let claim ~now = ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now)) in
  let succeed name ~now =
    ignore (store_ok (Keeper_chat_operation_settlement.succeed_running store ~now ~operation_id:(id name) ~outcome_ref:name))
  in
  let fail_turn name ~now ~kind ~outcome_ref =
    ignore (store_ok (Keeper_chat_operation_settlement.fail_running store ~now ~operation_id:(id name) ~kind
      ~detail:"why" ~outcome_ref))
  in
  let undelivered what expected =
    check (list string) what expected
      (List.map
         (fun (operation : Operation.t) -> Id.to_string operation.operation_id)
         (store_ok (Keeper_chat_operation_store.undelivered_replies store)))
  in
  submit "overtaken" ~now:1.;
  submit "delivered" ~now:2.;
  undelivered "nothing has settled" [];
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_end store ~now:3. ~operation_id:(id "overtaken")));
  claim ~now:4.;
  succeed "delivered" ~now:5.;
  undelivered "a delivered reply" [];
  claim ~now:6.;
  fail_turn "overtaken" ~now:7. ~kind:Operation.Delivery_failed ~outcome_ref:(Some "turn");
  undelivered "an operation admitted earlier can settle last" [ "overtaken" ];
  submit "crashed" ~now:8.;
  claim ~now:9.;
  fail_turn "crashed" ~now:10. ~kind:Operation.Turn_exception ~outcome_ref:(Some "turn");
  submit "unwritten" ~now:11.;
  claim ~now:12.;
  fail_turn "unwritten" ~now:13. ~kind:Operation.Delivery_failed ~outcome_ref:None;
  undelivered "a failure before delivery is passed over" [ "overtaken" ];
  submit "answered" ~now:14.;
  claim ~now:15.;
  undelivered "a running operation has not settled" [ "overtaken" ];
  fail_turn "answered" ~now:16. ~kind:Operation.Delivery_failed ~outcome_ref:(Some "turn");
  undelivered "a later failure takes its place" [ "answered" ];
  submit "last" ~now:17.;
  claim ~now:18.;
  succeed "last" ~now:19.;
  undelivered "a later delivery ends it" []
;;

let test_unknown_failure_issue_is_refused () =
  with_store "unknown-issue" @@ fun path store ->
  let operation_id = id "unknown-issue" in
  ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id
    ~source:(source "operator") ~input:(input "request")));
  ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.));
  let db = Sqlite3.db_open ~mode:`NO_CREATE path in
  Fun.protect ~finally:(fun () -> ignore (close_database db : bool)) (fun () ->
    let sql =
      "UPDATE operations SET state = 'failed', input_json = NULL, completed_at = 3, \
       failure_kind = 'Turn_exception', failure_detail = 'private', failure_issue = 'unknown'"
    in
    check bool "unknown tag refused by SQLite" false (Sqlite3.Rc.is_success (Sqlite3.exec db sql));
    Sqlite3.Rc.check (Sqlite3.exec db "PRAGMA ignore_check_constraints=ON");
    Sqlite3.Rc.check (Sqlite3.exec db sql));
  match Keeper_chat_operation_store.list_failed store with
  | Error (Keeper_chat_operation_store.Integrity_error _) -> ()
  | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
  | Ok _ -> fail "unknown issue was read as an unclassified failure"
;;

let test_terminal_row_is_sql_immutable () =
  with_store "terminal-immutable" @@ fun path store ->
  let operation_id = id "kmsg-terminal-immutable" in
  ignore
    (store_ok
       (Keeper_chat_operation_queue.submit
          store
          ~now:1.0
          ~operation_id
          ~source:(source "operator")
          ~input:(input "terminal")));
  ignore (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.0));
  ignore
    (store_ok
       (Keeper_chat_operation_settlement.succeed_running
          store
          ~now:3.0
          ~operation_id
          ~outcome_ref:"transcript:immutable"));
  store_ok (Keeper_chat_operation_store.close store);
  let db = Sqlite3.db_open path in
  Fun.protect
    ~finally:(fun () -> ignore (close_database db : bool))
    (fun () ->
       let rc =
         Sqlite3.exec
           db
           "UPDATE operations SET outcome_ref = 'rewritten' WHERE operation_id = 'kmsg-terminal-immutable'"
       in
       check bool "terminal update rejected" false (Sqlite3.Rc.is_success rc))
;;


(* [closed] is an [Atomic] so that the test-and-set in [close] is one step and
   exactly one caller reaches [Sqlite3.db_close]. Two things have to hold and
   neither was covered: a second close is a no-op that still reports success,
   and every operation after a close is refused rather than reaching the freed
   handle. *)
let test_close_is_idempotent_and_refuses_later_operations () =
  let directory = Filename.temp_dir "keeper-chat-operations-close" "" in
  let path = Filename.concat directory Keeper_chat_operation_store.For_testing.database_file in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  store_ok (Keeper_chat_operation_store.close store);
  store_ok (Keeper_chat_operation_store.close store);
  let operation_id =
    match Operation.Operation_id.of_string "op-after-close" with
    | Ok id -> id
    | Error detail -> fail ("operation id fixture rejected: " ^ detail)
  in
  (match Keeper_chat_operation_store.get store operation_id with
   | Ok _ -> fail "get after close must be refused"
   | Error _ -> ());
  match Keeper_chat_operation_store.close store with
  | Ok () -> ()
  | Error _ -> fail "a repeated close must stay successful"
;;

let test_statement_finalize_survives_gc_pressure () =
  with_store "finalize-gc-pressure" @@ fun _path store ->
  let churn = ref [] in
  for i = 1 to 2_000 do
    ignore (store_ok (Keeper_chat_operation_store.inventory store));
    churn := String.make 256 'x' :: (if i mod 16 = 0 then [] else !churn);
    if i mod 64 = 0 then Gc.minor ()
  done;
  ignore (Sys.opaque_identity !churn);
  (* [check bool msg true] is a partial application: it is [bool -> unit], so
     this case had the type [unit -> bool -> unit] and never ran an assertion.
     The observable it was reaching for is that the store still answers after
     the churn — a statement finalized out from under it surfaces as a failing
     inventory, not as a silent one, so the read has to be taken and checked. *)
  check
    bool
    "inventory still answers after GC pressure"
    true
    (Result.is_ok (Keeper_chat_operation_store.inventory store))
;;

let test_read_only_inspection_preserves_absence_and_refuses_uninitialized_store () =
  let directory = Filename.temp_dir "keeper-chat-operations-inspect" "" in
  let path = Filename.concat directory Keeper_chat_operation_store.database_file in
  (match store_ok (Keeper_chat_operation_inspection.inspect_outstanding ~path) with
   | Keeper_chat_operation_inspection.Missing_store -> ()
   | _ -> fail "missing store must be explicit");
  check bool "inspection never creates the database" false (Sys.file_exists path);
  Out_channel.with_open_bin path (fun _ -> ());
  (match Keeper_chat_operation_inspection.inspect_outstanding ~path with
   | Error _ -> () | Ok _ -> fail "empty uninitialized database accepted");
  check int "empty file remains uninitialized" 0 (Unix.stat path).st_size;
  Unix.unlink path;
  Out_channel.with_open_bin (path ^ "-journal") (fun channel -> output_string channel "orphaned journal");
  (match Keeper_chat_operation_inspection.inspect_outstanding ~path with
   | Error (Keeper_chat_operation_store.Integrity_error _) -> ()
   | _ -> fail "orphaned journal treated as absent evidence");
  check bool "orphaned journal preserved" true (Sys.file_exists (path ^ "-journal"));
  Unix.unlink (path ^ "-journal");
  Unix.symlink (Filename.concat directory "missing-target") path;
  (match Keeper_chat_operation_inspection.inspect_outstanding ~path with
   | Error (Keeper_chat_operation_store.Integrity_error _) -> ()
   | _ -> fail "dangling database link treated as absence")
;;

let test_priority_keeps_other_producers_and_survives_reopen () =
  with_store "priority" @@ fun path store ->
  let submitted = List.mapi (fun n producer ->
    Keeper_chat_operation_queue.submit store ~now:(float_of_int n) ~operation_id:(id ("priority-" ^ producer))
      ~source:(source producer) ~input:(input producer) |> store_ok |> accepted)
    ["keeper-a"; "operator"; "keeper-b"; "operator-later"] in
  let target = List.nth submitted 1 in
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_front store ~now:5. ~operation_id:target.operation_id));
  let rows () = store_ok (Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10) in
  let check_order () = check (list string) "only requested operation moves ahead"
    ["priority-operator";"priority-keeper-a";"priority-keeper-b";"priority-operator-later"]
    (List.map (fun (o:Operation.t) -> Id.to_string o.operation_id) (rows ())) in
  check_order ();
  let before = List.map (fun (o:Operation.t) -> o.sequence) (rows ()) in
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_front store ~now:5. ~operation_id:target.operation_id));
  check bool "repeated promotion is idempotent" true
    (before = List.map (fun (o:Operation.t) -> o.sequence) (rows ()));
  List.iter (fun (original:Operation.t) ->
    let current = get_exn store original.operation_id in
    check bool "producer, input and execution identity are preserved" true
      (current.source = original.source && current.input = original.input &&
       current.admission_digest = original.admission_digest && current.execution_digest = original.execution_digest)) submitted;
  store_ok (Keeper_chat_operation_store.close store);
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened)) (fun () ->
    let claimed = Option.get (store_ok (Keeper_chat_operation_queue.claim_next reopened ~now:10.)) in
    check bool "priority survives restart and is actually claimed first" true (Id.equal target.operation_id claimed.operation_id);
    (match Keeper_chat_operation_queue.move_queued_to_front reopened ~now:11. ~operation_id:target.operation_id with
     | Error (Keeper_chat_operation_store.Not_queued _) -> () | _ -> fail "already running operation was promoted"))
;;

let test_automatic_priority_keeps_accepted_cohort_fifo () =
  with_store "auto-priority-fifo" @@ fun path store ->
  let submit store name actor =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id:(id name)
      ~source:(source actor) ~input:(input name))) in
  submit store "running" "other";
  let running = Option.get (store_ok (Keeper_chat_operation_queue.claim_next store ~now:2.)) in
  check string "one turn holds queue consumption" "running"
    (Id.to_string running.operation_id);
  List.iter (fun name -> submit store name (if name = "outsider" then "other" else "operator"))
    ["outsider"; "auto-a"; "auto-b"; "auto-c"];
  let move store name predecessors =
    ignore (store_ok (Keeper_chat_operation_queue.move_queued_priority_cohort_to_front store ~now:3.
      ~operation_id:(id name) ~predecessors:(List.map id predecessors))) in
  let queued store =
    store_ok (Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10)
    |> List.map (fun (row : Operation.t) -> Id.to_string row.operation_id) in
  move store "auto-a" [];
  check (list string) "first automatic promotion" ["auto-a"; "outsider"; "auto-b"; "auto-c"]
    (queued store);
  move store "auto-b" ["auto-a"];
  check (list string) "second automatic promotion keeps A first"
    ["auto-a"; "auto-b"; "outsider"; "auto-c"] (queued store);
  move store "auto-c" ["auto-a"; "auto-b"];
  check (list string) "third automatic promotion keeps A B C in accepted order"
    ["auto-a"; "auto-b"; "auto-c"; "outsider"] (queued store);
  store_ok (Keeper_chat_operation_store.close store);
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened)) (fun () ->
    check (list string) "the queued order survives reopen"
      ["auto-a"; "auto-b"; "auto-c"; "outsider"] (queued reopened);
    ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_front reopened ~now:4.
      ~operation_id:(id "outsider")));
    check (list string) "explicit run-next still moves to absolute front"
      ["outsider"; "auto-a"; "auto-b"; "auto-c"] (queued reopened);
    ignore (store_ok (Keeper_chat_operation_settlement.cancel_queued reopened ~now:5.
      ~operation_id:(id "auto-c")));
    submit reopened "auto-d" "operator";
    move reopened "auto-d" ["auto-a"; "auto-b"; "auto-c"];
    check (list string) "cancelled predecessor is skipped in the next cohort"
      ["auto-a"; "auto-b"; "auto-d"; "outsider"] (queued reopened))
;;

let test_automatic_priority_repairs_unknown_predecessor_result () =
  with_store "auto-priority-repair" @@ fun _path store ->
  let submit name actor = ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1.
    ~operation_id:(id name) ~source:(source actor) ~input:(input name))) in
  List.iter (fun (name, actor) -> submit name actor)
    ["outsider", "other"; "auto-a", "operator"; "auto-b", "operator"];
  let queued () =
    store_ok (Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10)
    |> List.map (fun (row : Operation.t) -> Id.to_string row.operation_id) in
  (match Keeper_chat_operation_queue.move_queued_priority_cohort_to_front store ~now:2.
     ~operation_id:(id "auto-b") ~predecessors:[id "outsider"] with
   | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
   | _ -> fail "another source was accepted as a priority predecessor");
  check (list string) "rejected predecessor changes no durable order"
    ["outsider"; "auto-a"; "auto-b"] (queued ());
  (* A's HTTP result may have been lost after the server accepted it, or the
     server may have refused it. B's request repairs either state atomically. *)
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_priority_cohort_to_front store ~now:3.
    ~operation_id:(id "auto-b") ~predecessors:[id "auto-a"]));
  check (list string) "later priority lifts the whole accepted cohort"
    ["auto-a"; "auto-b"; "outsider"] (queued ())
;;

let test_batch_claim_freezes_inputs_and_settles_members () =
  with_store "batch" @@ fun _path store ->
  let first = id "batch-first" and second = id "batch-second" and third = id "batch-later" in
  List.iteri (fun index operation_id -> ignore (store_ok (Keeper_chat_operation_queue.submit store
    ~now:(float_of_int index) ~operation_id ~source:(source "same-person")
    ~input:(input (Id.to_string operation_id))))) [first; second; third];
  ignore (store_ok (Keeper_chat_operation_queue.edit_queued store ~operation_id:second ~input:(input "edited before dispatch")));
  let skip_middle _ _ =
    Ok (Some { Keeper_chat_operation_queue.members = [first; third]; input = input "invalid batch" }) in
  (match Keeper_chat_operation_queue.claim_next ~batch:skip_middle store ~now:3. with
   | Error (Keeper_chat_operation_store.Invalid_input _) -> ()
   | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "batch skipped an earlier queued message");
  check_raises "interrupted batch selection reaches the caller" Sys.Break (fun () ->
    ignore (Keeper_chat_operation_queue.claim_next ~batch:(fun _ _ -> raise Sys.Break) store ~now:3.));
  check string "interrupted head remains queued" "queued" (state (get_exn store first));
  let batch head candidates =
    check string "head" (Id.to_string first) (Id.to_string head.Operation.operation_id);
    check int "all ready inputs available" 3 (List.length candidates);
    let second_input = (List.nth candidates 1).Operation.input in
    check bool "claim sees edit" true (second_input = Some (input "edited before dispatch"));
    Ok (Some { Keeper_chat_operation_queue.members = [first; second]; input = input "combined" }) in
  let running = Option.get (store_ok (Keeper_chat_operation_queue.claim_next ~batch store ~now:4.)) in
  check bool "frozen shared input" true (running.input = Some (input "combined"));
  check bool "execution identity retained" true (Option.map (fun (member : Operation.batch_membership) -> member.execution_id) running.batch_membership = Some first);
  let member = get_exn store second in
  check string "member reports actual shared execution state" "running" (state member);
  check bool "member original input retained" true (member.input = Some (input "edited before dispatch"));
  check int "only unbound input remains queued" 1 (store_ok (Keeper_chat_operation_store.inventory store)).queued_count;
  check int "ordered member lookup" 2 (List.length (store_ok (Keeper_chat_operation_store.batch_operations store ~operation_id:second)));
  (match Keeper_chat_operation_queue.move_queued_to_front store ~now:5. ~operation_id:second with
   | Error (Keeper_chat_operation_store.Not_queued owner) -> check bool "active member resolves to its exact owner" true (Id.equal owner first)
   | _ -> fail "active batch follower was prioritized or replayed");
  (match Keeper_chat_operation_settlement.cancel_queued store ~now:5. ~operation_id:second with
   | Error _ -> () | Ok _ -> fail "a member was withdrawn from an executing shared input");
  ignore (store_ok (Keeper_chat_operation_settlement.succeed_running store ~now:6. ~operation_id:first ~outcome_ref:"turn:shared"));
  List.iter (fun operation_id -> let operation = get_exn store operation_id in
    check string "shared terminal" "succeeded" (state operation);
    check bool "terminal input removed" true (operation.input = None)) [first; second];
  (match Keeper_chat_operation_queue.move_queued_to_front store ~now:7. ~operation_id:second with
   | Error (Keeper_chat_operation_store.Not_queued owner) -> check bool "settled member remains bound to terminal owner" true (Id.equal owner first)
   | _ -> fail "settled batch follower was replayed by priority");
  let next = Option.get (store_ok (Keeper_chat_operation_queue.claim_next store ~now:7.)) in
  check bool "follower cannot execute again" true (Id.equal next.operation_id third)
;;

let with_request_index path f =
  let index = match store_ok (Keeper_chat_request_history.open_request_index ~path) with
    | Some index -> index
    | None -> fail "test operation store was not present"
  in
  Fun.protect ~finally:(fun () -> store_ok (Keeper_chat_request_history.close_request_index index)) (fun () -> f index)
;;

let rec settle_index slices index ~scan_limit =
  if slices = 0 then fail "index did not settle across the available test ranges"
  else
    match store_ok (Keeper_chat_request_history.advance_request_history_index index ~scan_limit) with
    | Keeper_chat_request_history.Index_advance_ready index -> index
    | Keeper_chat_request_history.Index_advance_behind { index; _ } -> settle_index (slices - 1) index ~scan_limit
    | Keeper_chat_request_history.Index_advance_changed -> fail "source changed during a same-file advance"
;;

let test_direct_request_history_pages_original_admissions () =
  with_store "direct-request-history" @@ fun path store ->
  let lead = id "request-a" and member = id "request-z" in
  let admit ~at operation_id source =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:at ~operation_id ~source
      ~input:(input "private request input")) : Keeper_chat_operation_queue.admission)
  in
  let keeper_source sender =
    `Assoc ["sender_keeper", `String sender; "tag", `String "source-evidence"]
  in
  admit ~at:2. lead (keeper_source "sender");
  let earlier_spelling = "\t SeNDer\012\r\n" in
  admit ~at:2. member (keeper_source earlier_spelling);
  admit ~at:3. (id "other-peer") (keeper_source "another");
  admit ~at:4. (id "named-caller")
    (`Assoc ["submitted_by", `String "sender"; "sender_keeper", `Null]);
  let validate_source source =
    if source = keeper_source "sender" || source = keeper_source earlier_spelling
    then Ok ()
    else Error (Keeper_chat_operation_store.Integrity_error "no sender authority")
  in
  with_request_index path @@ fun initial ->
  let index = ref initial in
  let read_result ?before ~limit () =
    index := settle_index 5 !index ~scan_limit:4;
    Keeper_chat_request_history.read_covered_request_history !index ~sender:"sender" ~validate_source ~before ~limit
  in
  let read ?before ~limit () =
    match store_ok (read_result ?before ~limit ()) with
    | Keeper_chat_request_history.Covered_page page -> page
    | Keeper_chat_request_history.Covered_behind | Keeper_chat_request_history.Covered_source_changed -> fail "stable history was unavailable"
  in
  let entries (page : Keeper_chat_request_history.request_history_page) =
    List.map (fun (entry : Keeper_chat_request_history.request_history_entry) ->
      ( Id.to_string entry.cursor.operation_id
      , Operation.State_name.to_wire entry.state
      , entry.completed_at )) page.entries
  in
  let rows = list (triple string string (option (float 0.))) in
  let first = read ~limit:1 () in
  check rows "same-time admissions use the original id as tiebreaker"
    ["request-z", "Queued", None] (entries first);
  let next = match first.next_cursor with
    | Some cursor -> cursor
    | None -> fail "the older same-time request was lost"
  in
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_end store ~now:5. ~operation_id:lead) : Operation.t);
  let second = read ~before:next ~limit:1 () in
  check rows "queue reorder leaves the cursor stable"
    ["request-a", "Queued", None] (entries second);
  check bool "named caller and other peer did not create a page" true
    (Option.is_none second.next_cursor);
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_front store ~now:6. ~operation_id:lead) : Operation.t);
  let batch _ _ = Ok (Some { Keeper_chat_operation_queue.members = [lead; member]; input = input "shared input" }) in
  ignore (store_ok (Keeper_chat_operation_queue.claim_next ~batch store ~now:7.) : Operation.t option);
  check rows "both original requests report execution from the batch leader"
    ["request-z", "Running", None; "request-a", "Running", None] (read ~limit:3 () |> entries);
  ignore (store_ok (Keeper_chat_operation_settlement.succeed_running store ~now:8. ~operation_id:lead ~outcome_ref:"turn:shared")
    : Operation.t);
  check rows "both original requests report the durable settlement"
    ["request-z", "Succeeded", Some 8.; "request-a", "Succeeded", Some 8.]
    (read ~limit:3 () |> entries);
  let absent_path = path ^ ".absent" in
  check bool "absent receiver store is empty" true
    (Option.is_none (store_ok (Keeper_chat_request_history.open_request_index ~path:absent_path)));
  check bool "read does not create the absent database" false (Sys.file_exists absent_path);
  admit ~at:9. (id "unverified-source") (`Assoc ["sender_keeper", `String "sender"]);
  match read_result ~limit:2 () with
  | Error (Keeper_chat_operation_store.Integrity_error "no sender authority") -> ()
  | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
  | Ok _ -> fail "a raw sender candidate bypassed typed validation"
;;

let history_source sender =
  `Assoc ["sender_keeper", `String sender]
;;

let indexed_validator sender = function
  | `Assoc ["sender_keeper", `String stored]
    when String.equal sender (String.lowercase_ascii (String.trim stored)) -> Ok ()
  | _ -> Error (Keeper_chat_operation_store.Integrity_error "request source did not establish the sender")
;;

let indexed_rows (page : Keeper_chat_request_history.request_history_page) =
  List.map (fun (entry : Keeper_chat_request_history.request_history_entry) ->
    ( Id.to_string entry.cursor.operation_id
    , Operation.State_name.to_wire entry.state
    , entry.completed_at )) page.entries
;;

let index_read index ~sender ~before ~limit =
  store_ok (Keeper_chat_request_history.read_covered_request_history index ~sender
    ~validate_source:(indexed_validator sender) ~before ~limit)
;;

let indexed_page index ~sender ~before ~limit =
  match index_read index ~sender ~before ~limit with
  | Keeper_chat_request_history.Covered_page page -> page
  | Keeper_chat_request_history.Covered_behind -> fail "source requires an index advance"
  | Keeper_chat_request_history.Covered_source_changed -> fail "source changed during a same-file read"
;;

let test_indexed_request_history_catches_up_across_reorder_and_admission () =
  let submit store ~now ~sender operation_id =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now ~operation_id:(id operation_id)
      ~source:(history_source sender) ~input:(input "private input")) : Keeper_chat_operation_queue.admission)
  in
  with_store "indexed-request-history" @@ fun path store ->
  submit store ~now:10. ~sender:"peer" "original-a";
  submit store ~now:10. ~sender:"  PeER\n" "original-z";
  submit store ~now:14. ~sender:"other" "different-peer";
  with_request_index path @@ fun index ->
  let check_behind index ~sender =
    let validate_source _ = fail "a read with incomplete coverage decoded a candidate" in
    match store_ok (Keeper_chat_request_history.read_covered_request_history index ~sender ~validate_source
      ~before:None ~limit:2) with
    | Keeper_chat_request_history.Covered_behind -> ()
    | Keeper_chat_request_history.Covered_page _ | Keeper_chat_request_history.Covered_source_changed ->
      fail "a read with incomplete coverage returned a page or lost its generation"
  in
  check_behind index ~sender:"peer";
  check_behind index ~sender:"absent-peer";
  let index =
    match store_ok (Keeper_chat_request_history.advance_request_history_index index ~scan_limit:1) with
    | Keeper_chat_request_history.Index_advance_behind { index; through_sequence; observed_next_sequence } ->
      check bool "partial indexes carry explicit incomplete coverage" true
        (through_sequence < observed_next_sequence);
      index
    | Keeper_chat_request_history.Index_advance_ready _ | Keeper_chat_request_history.Index_advance_changed ->
      fail "one sequence slice was incorrectly presented as a complete history"
  in
  check_behind index ~sender:"peer";
  ignore (store_ok (Keeper_chat_operation_queue.move_queued_to_end store ~now:10. ~operation_id:(id "original-z")) : Operation.t);
  submit store ~now:6. ~sender:"peer" "late-and-backdated";
  let rows = list (triple string string (option (float 0.))) in
  let index = settle_index 10 index ~scan_limit:1 in
  let first = indexed_page index ~sender:"peer" ~before:None ~limit:2 in
  check rows "ordered by admission time and original ID, independent of sequence"
    ["original-z", "Queued", None; "original-a", "Queued", None] (indexed_rows first);
  let cursor = match first.next_cursor with Some cursor -> cursor | None -> fail "page cursor missing" in
  let older = indexed_page index ~sender:"peer" ~before:(Some cursor) ~limit:2 in
  check rows "late backdated request is present in the older page"
    ["late-and-backdated", "Queued", None] (indexed_rows older);
  let running = match store_ok (Keeper_chat_operation_queue.claim_next store ~now:15.) with
    | Some row -> row
    | None -> fail "fixture had no queued request"
  in
  check bool "the first actual queue request starts" true (Id.equal running.operation_id (id "original-a"));
  let active = indexed_page index ~sender:"peer" ~before:None ~limit:2 in
  check rows "current status is read even with no sequence changes"
    ["original-z", "Queued", None; "original-a", "Running", None] (indexed_rows active);
  ignore (store_ok (Keeper_chat_operation_settlement.succeed_running store ~now:16. ~operation_id:running.operation_id
    ~outcome_ref:"turn:direct-request") : Operation.t);
  let settled = indexed_page index ~sender:"peer" ~before:None ~limit:2 in
  check rows "eventual settlement is read from the keeper operation journal"
    ["original-z", "Queued", None; "original-a", "Succeeded", Some 16.] (indexed_rows settled);
  submit store ~now:20. ~sender:"peer" "after-coverage";
  check_behind index ~sender:"peer";
  check_behind index ~sender:"absent-peer";
  let current = settle_index 2 index ~scan_limit:1 in
  let current = indexed_page current ~sender:"peer" ~before:None ~limit:2 in
  check rows "only the next advance makes the new admission visible"
    ["after-coverage", "Queued", None; "original-z", "Queued", None] (indexed_rows current)
;;

let test_indexed_request_history_isolates_unreadable_source_rows () =
  with_store "indexed-request-source-damage" @@ fun path store ->
  let submit ~now operation_id sender =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now ~operation_id:(id operation_id)
      ~source:(history_source sender) ~input:(input "request")) : Keeper_chat_operation_queue.admission)
  in
  let damage_source sql =
    let db = Sqlite3.db_open path in
    Fun.protect ~finally:(fun () -> check bool "close fixture writer" true (close_database db))
      (fun () -> check bool "damage one fixture source" true (Sqlite3.Rc.is_success (Sqlite3.exec db sql)))
  in
  submit ~now:1. "damaged-before-index" "unknown-peer";
  submit ~now:2. "healthy-request" "peer";
  submit ~now:3. "damaged-after-index" "other-peer";
  damage_source "UPDATE operations SET source_json = '{' WHERE operation_id = 'damaged-before-index'";
  with_request_index path @@ fun index ->
  let index = settle_index 4 index ~scan_limit:1 in
  let healthy () = indexed_page index ~sender:"peer" ~before:None ~limit:2 in
  let rows = list (triple string string (option (float 0.))) in
  check rows "healthy neighbor remains visible" ["healthy-request", "Queued", None] (indexed_rows (healthy ()));
  let unknown = indexed_page index ~sender:"unknown-peer" ~before:None ~limit:2 in
  check rows "an unreadable source establishes no sender" [] (indexed_rows unknown);
  let other = indexed_page index ~sender:"other-peer" ~before:None ~limit:2 in
  check rows "the later-damaged request was covered" ["damaged-after-index", "Queued", None] (indexed_rows other);
  damage_source "UPDATE operations SET source_json = '{' WHERE operation_id = 'damaged-after-index'";
  (match Keeper_chat_request_history.read_covered_request_history index ~sender:"other-peer" ~before:None ~limit:2
           ~validate_source:(indexed_validator "other-peer") with
   | Error (Keeper_chat_operation_store.Integrity_error _) -> ()
   | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
   | Ok _ -> fail "an indexed request lost its source evidence without a refusal");
  check rows "the affected sender does not block a different sender"
    ["healthy-request", "Queued", None] (indexed_rows (healthy ()))
;;

let test_indexed_request_history_rejects_recreated_same_path_before_empty_answer () =
  let submit store n sender =
    ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:(float_of_int n)
      ~operation_id:(id (Printf.sprintf "operation-%d" n))
      ~source:(history_source sender) ~input:(input "private input")) : Keeper_chat_operation_queue.admission)
  in
  with_store "indexed-request-purge" @@ fun path store ->
  submit store 1 "peer-old";
  with_request_index path @@ fun first ->
  let index = settle_index 2 first ~scan_limit:8 in
  let empty = indexed_page index ~sender:"peer-new" ~before:None ~limit:1 in
  check bool "old generation has no records for the new peer" true (empty.entries = []);
  store_ok (Keeper_chat_operation_store.close store);
  Unix.unlink path;
  let replacement = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect
    ~finally:(fun () -> store_ok (Keeper_chat_operation_store.close replacement))
    (fun () ->
      List.iter (fun n -> submit replacement n "peer-new") [1; 2; 3; 4];
      (match index_read index ~sender:"peer-new" ~before:None ~limit:1 with
       | Keeper_chat_request_history.Covered_source_changed -> ()
       | Keeper_chat_request_history.Covered_page _ | Keeper_chat_request_history.Covered_behind ->
         fail "an index returned a result from a replaced journal");
      (match store_ok (Keeper_chat_request_history.advance_request_history_index first ~scan_limit:8) with
       | Keeper_chat_request_history.Index_advance_changed -> ()
       | Keeper_chat_request_history.Index_advance_ready _ | Keeper_chat_request_history.Index_advance_behind _ ->
         fail "an older value could index the replacement journal");
      store_ok (Keeper_chat_request_history.close_request_index index);
      with_request_index path (fun next ->
        let current = settle_index 2 next ~scan_limit:8 in
        let page = indexed_page current ~sender:"peer-new" ~before:None ~limit:1 in
        check (list (triple string string (option (float 0.)))) "the replacement's regrown sequence includes new records"
          ["operation-4", "Queued", None] (indexed_rows page);
        store_ok (Keeper_chat_request_history.close_request_index next);
        match index_read current ~sender:"peer-new" ~before:None ~limit:1 with
        | Keeper_chat_request_history.Covered_source_changed -> ()
        | Keeper_chat_request_history.Covered_page _ | Keeper_chat_request_history.Covered_behind ->
          fail "a closed pin still authorized reads through a newer view"))
;;

let test_batch_restart_and_commit_failure () =
  with_store "batch-restart" @@ fun path store ->
  let first = id "restart-batch-first" and second = id "restart-batch-second" in
  List.iter (fun operation_id -> ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id
    ~source:(source "same") ~input:(input "original")))) [first; second];
  let batch _ _ = Ok (Some { Keeper_chat_operation_queue.members = [first; second]; input = input "combined" }) in
  Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit;
  (match Keeper_chat_operation_queue.claim_next ~batch store ~now:2. with Error _ -> () | Ok _ -> fail "precommit failure claimed batch");
  check bool "failed commit has no membership" true ((get_exn store second).batch_membership = None);
  check int "failed commit leaves both queued" 2 (store_ok (Keeper_chat_operation_store.inventory store)).queued_count;
  enter_dispatch store ~now:3.5 (claim_exn ~batch store ~now:3.);
  store_ok (Keeper_chat_operation_store.close store);
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened)) (fun () ->
    ignore (store_ok (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:4.));
    List.iter (fun operation_id -> check string "restart settles each identity" "failed"
      (state (get_exn reopened operation_id))) [first; second];
    check int "restart does not replay follower" 0 (store_ok (Keeper_chat_operation_store.inventory reopened)).queued_count)
;;

(* A crash between the claim and the first request. The claimed message and the
   one batched with it wait again, and the next claim takes both with the same
   input. *)
let test_batch_restart_before_dispatch () =
  with_store "batch-restart-undispatched" @@ fun path store ->
  let first = id "undispatched-first" and second = id "undispatched-second" in
  List.iter (fun operation_id -> ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id
    ~source:(source "same") ~input:(input "original")))) [first; second];
  let batch _ _ = Ok (Some { Keeper_chat_operation_queue.members = [first; second]; input = input "combined" }) in
  let claimed = claim_exn ~batch store ~now:2. in
  store_ok (Keeper_chat_operation_store.close store);
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened)) (fun () ->
    ignore (store_ok (Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:3.));
    let again = claim_exn reopened ~now:4. in
    check bool "the same message leads" true (Id.equal claimed.operation_id again.operation_id);
    check bool "with the same input" true (claimed.input = again.input);
    ignore (store_ok (Keeper_chat_operation_settlement.succeed_running reopened ~now:5. ~operation_id:again.operation_id ~outcome_ref:"answer"));
    List.iter (fun operation_id -> check string "one answer ends both" "succeeded"
      (state (get_exn reopened operation_id))) [first; second])
;;

(* "Do X" is claimed and cut before it is sent, "cancel that" waits behind it.
   After the restart they run in the order they were written, also when another
   message is admitted ahead of the background work. [claim] takes X alone or
   with the message right behind it as one batch. *)
let test_an_unsent_message_keeps_its_place claim_x () =
  with_store "unsent-place" @@ fun path store ->
  let submit ?priority store ~now name =
    ignore (accepted (store_ok (Keeper_chat_operation_queue.submit ?priority store ~now
      ~operation_id:(id name) ~source:(source "actor") ~input:(input name))) : Operation.t) in
  submit store ~now:1. "do-x";
  submit store ~now:2. "do-x-details";
  let claimed : Operation.t = claim_x store in
  submit store ~now:4. "cancel-that";
  store_ok (Keeper_chat_operation_store.close store);
  let reopened = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close reopened)) (fun () ->
    ignore (store_ok (Keeper_chat_operation_settlement.settle_running_without_executor
      ~cause:Keeper_chat_operation_settlement.After_process_restart reopened ~now:5.));
    let alone (incoming : Operation.t) _ =
      Ok (Some {Keeper_chat_operation_queue.members = [incoming.operation_id]; input = input "alone"}) in
    let joins_older (_ : Operation.t) candidates =
      Ok (Some {Keeper_chat_operation_queue.members =
        List.map (fun (row : Operation.t) -> row.operation_id) candidates; input = input "all"}) in
    submit ~priority:(if Option.is_some claimed.batch_membership then alone else joins_older)
      reopened ~now:6. "interactive";
    let next = claim_exn reopened ~now:7. in
    check string "the cut message is claimed first" "do-x" (Id.to_string next.operation_id);
    check bool "with the input it had" true (next.input = claimed.input))
;;

let test_interactive_admission_prioritizes_cohort_atomically () =
  with_store "interactive-cohort" @@ fun _path store ->
  let submit ?priority name actor = store_ok (Keeper_chat_operation_queue.submit ?priority store ~now:1.
    ~operation_id:(id name) ~source:(source actor) ~input:(input name)) in
  ignore (submit "other-first" "other");
  ignore (submit "older-message" "actor");
  ignore (submit "other-last" "other");
  let calls = ref 0 in
  let select (incoming : Operation.t) candidates =
    incr calls;
    let members = List.filter (fun (row : Operation.t) -> row.source = incoming.source) candidates in
    Ok (Some {Keeper_chat_operation_queue.members = List.map (fun (row : Operation.t) -> row.operation_id) members; input = input "unused until claim"}) in
  ignore (submit ~priority:select "new-message" "actor");
  ignore (submit ~priority:(fun _ _ -> fail "idempotent replay reprioritized queue") "new-message" "actor");
  check int "selector ran for first admission only" 1 !calls;
  let queued = store_ok (Keeper_chat_operation_queue.list_queued store ~after_sequence:None ~limit:10) in
  check (list string) "old-to-new messages move together ahead of other channels"
    ["older-message"; "new-message"; "other-first"; "other-last"]
    (List.map (fun (row : Operation.t) -> Id.to_string row.operation_id) queued);
  (match Keeper_chat_operation_queue.submit ~priority:(fun _ _ -> Error "cohort rejected") store ~now:2.
      ~operation_id:(id "rejected-message") ~source:(source "actor") ~input:(input "reject") with
   | Error (Keeper_chat_operation_store.Invalid_input _) -> () | _ -> fail "invalid cohort was admitted");
  check bool "cohort rejection rolls back insertion" true
    (store_ok (Keeper_chat_operation_store.get store (id "rejected-message")) = None);
  let previous = accepted (submit "before-interrupt" "other") in
  let exception Selector_stopped in
  check_raises "interrupted priority selection reaches the caller" Selector_stopped (fun () ->
    ignore (submit ~priority:(fun _ _ -> raise Selector_stopped) "interrupted-message" "actor"));
  check bool "interrupted admission has no visible row" true
    (store_ok (Keeper_chat_operation_store.get store (id "interrupted-message")) = None);
  let retried = accepted (submit "interrupted-message" "actor") in
  check int64 "retry uses the unspent sequence" (Int64.succ previous.sequence) retried.sequence
;;

(* A sibling writer holding the database must be waited out (busy_timeout),
   not answered with SQLITE_BUSY whose commit failure fences the Owner's chat
   for the rest of the process (first-turn install smoke, 2026-09-14). The
   child takes the EXCLUSIVE lock for one second; the store's write waits it
   out and commits instead of erroring at first contention. *)
let test_concurrent_writer_is_waited_out_not_fenced () =
  let directory = Filename.temp_dir "keeper-chat-operations-busy-wait" "" in
  let path = Filename.concat directory Keeper_chat_operation_store.For_testing.database_file in
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect
    ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result))
    (fun () ->
      let child = Unix.fork () in
      if child = 0 then begin
        (try
           let db = Sqlite3.db_open path in
           let rc = Sqlite3.exec db "BEGIN EXCLUSIVE" in
           if Sqlite3.Rc.is_success rc then Unix.sleep 1 else ()
         with Sqlite3.Error _ -> ());
        exit 0
      end else begin
        ignore (Unix.select [] [] [] 0.2);
        match Keeper_chat_operation_settlement.settle_running_without_executor ~cause:Keeper_chat_operation_settlement.After_process_restart store ~now:1.0 with
        | Ok settled ->
          ignore (Unix.waitpid [] child);
          check int "waited-out writer lets the commit through" 0 (List.length settled)
        | Error error ->
          ignore (Unix.waitpid [] child);
          fail (Keeper_chat_operation_store.error_to_string error)
      end)
;;

(* The Librarian, receipt waits, the tool outbox and the approval queue read
   this file through their own connections while the Owner writes it, all in
   one process. With the macOS system SQLite a READONLY inspection that holds
   the shared lock made the Owner's BEGIN IMMEDIATE fail with
   SQLITE_IOERR_LOCK (3850, errno EBADF), and the Owner fenced its chat
   (#36195). Inspections run in a second domain while the Owner admits;
   every admission must commit. Upstream SQLite never had the fault, so on
   Linux this passes with or without the fix. *)
let test_inspections_beside_the_owner_never_fence_its_writes () =
  with_store "inspections-beside-owner" @@ fun path store ->
  with_request_index path @@ fun index ->
  let stop = Atomic.make false in
  let inspector =
    Domain.spawn (fun () ->
      let rec inspect index count =
        if Atomic.get stop
        then count
        else (
          (* Only the Owner's admissions are under test here. *)
          ignore (Keeper_chat_operation_inspection.inspect_pending_inputs ~path);
          match Keeper_chat_request_history.advance_request_history_index index ~scan_limit:7 with
          | Ok (Keeper_chat_request_history.Index_advance_ready index) ->
            (match Keeper_chat_request_history.read_covered_request_history index ~sender:"concurrent-peer"
              ~validate_source:(indexed_validator "concurrent-peer") ~before:None ~limit:2 with
             | Ok (Keeper_chat_request_history.Covered_page _ | Keeper_chat_request_history.Covered_behind) | Error _ -> ()
             | Ok Keeper_chat_request_history.Covered_source_changed -> fail "journal generation changed during an ordinary read");
            inspect index (count + 1)
          | Ok (Keeper_chat_request_history.Index_advance_behind { index; _ }) ->
            inspect index (count + 1)
          | Error _ -> inspect index (count + 1)
          | Ok Keeper_chat_request_history.Index_advance_changed -> fail "journal generation changed during ordinary writes")
      in
      inspect index 0)
  in
  let admissions =
    Fun.protect
      ~finally:(fun () -> Atomic.set stop true)
      (fun () ->
        List.init 200 (fun index ->
          Keeper_chat_operation_queue.submit
            store
            ~now:(float_of_int index)
            ~operation_id:(id (Printf.sprintf "kmsg-beside-inspection-%d" index))
            ~source:(history_source "concurrent-peer")
            ~input:(input "hello")))
  in
  let inspections = Domain.join inspector in
  check bool "inspections ran beside the admissions" true (inspections > 0);
  List.iteri
    (fun index -> function
      | Ok _ -> ()
      | Error error -> failf "admission %d: %s" index (Keeper_chat_operation_store.error_to_string error))
    admissions
;;

let id_prefix_match =
  testable
    (fun formatter -> function
       | Keeper_chat_operation_store.No_counted_operation -> Format.pp_print_string formatter "none"
       | Keeper_chat_operation_store.One_counted_operation operation_id ->
         Format.fprintf formatter "one %s" (Id.to_string operation_id)
       | Keeper_chat_operation_store.Several_counted_operations -> Format.pp_print_string formatter "several")
    (fun left right ->
       match left, right with
       | Keeper_chat_operation_store.No_counted_operation, Keeper_chat_operation_store.No_counted_operation
       | Keeper_chat_operation_store.Several_counted_operations, Keeper_chat_operation_store.Several_counted_operations -> true
       | Keeper_chat_operation_store.One_counted_operation left, Keeper_chat_operation_store.One_counted_operation right ->
         Id.equal left right
       | ( ( Keeper_chat_operation_store.No_counted_operation
           | Keeper_chat_operation_store.One_counted_operation _
           | Keeper_chat_operation_store.Several_counted_operations )
         , _ ) -> false)
;;

let test_operations_beginning_with_counts_only_accepted_rows () =
  with_store "id-beginning" @@ fun _path store ->
  List.iteri
    (fun index (operation_id, submitter) ->
       ignore
         (Keeper_chat_operation_queue.submit
            store
            ~now:(float_of_int index)
            ~operation_id:(id operation_id)
            ~source:(source submitter)
            ~input:(input operation_id)
          |> store_ok
          |> accepted))
    [ "kmsg-aa11", "alice"
    ; "kmsg-aa11bb", "bob"
    ; "kmsg-aa11cc", "alice"
    ; "kmsg-aa12", "alice"
    ; "kmsg-ab", "bob"
    ; "other-1", "alice"
    ; "Kmsg-aa11", "alice"
    ; "u_1", "alice"
    ; "ub1", "alice"
    ];
  (* A finished operation is still found. *)
  ignore
    (store_ok
       (Keeper_chat_operation_settlement.cancel_queued store ~now:10.0 ~operation_id:(id "kmsg-aa11cc")));
  let check_for submitter prefix expected =
    check
      id_prefix_match
      (submitter ^ " asks " ^ prefix)
      expected
      (store_ok
         (Keeper_chat_operation_store.operations_beginning_with
            store
            ~prefix:(id prefix)
            ~counted:(fun ~source:stored ->
              Yojson.Safe.equal stored (source submitter))))
  in
  let one operation_id = Keeper_chat_operation_store.One_counted_operation (id operation_id) in
  check_for "alice" "j" Keeper_chat_operation_store.No_counted_operation;
  check_for "alice" "kmsg-a" Keeper_chat_operation_store.Several_counted_operations;
  check_for "alice" "kmsg-aa11" Keeper_chat_operation_store.Several_counted_operations;
  check_for "alice" "kmsg-aa11b" Keeper_chat_operation_store.No_counted_operation;
  check_for "alice" "kmsg-aa11c" (one "kmsg-aa11cc");
  check_for "alice" "kmsg-aa11d" Keeper_chat_operation_store.No_counted_operation;
  check_for "alice" "kmsg-aa12" (one "kmsg-aa12");
  check_for "alice" "kmsg-ab" Keeper_chat_operation_store.No_counted_operation;
  check_for "alice" "other-" (one "other-1");
  check_for "alice" "z" Keeper_chat_operation_store.No_counted_operation;
  (* An id is compared byte for byte: case counts and "_" stands for itself. *)
  check_for "alice" "K" (one "Kmsg-aa11");
  check_for "alice" "u_" (one "u_1");
  check_for "alice" "u" Keeper_chat_operation_store.Several_counted_operations;
  (* Bob's row sits between two of Alice's, after one the test does not count. *)
  check_for "bob" "kmsg-aa11" (one "kmsg-aa11bb");
  check_for "bob" "kmsg-a" Keeper_chat_operation_store.Several_counted_operations
;;

(* The read was asked which rows a test accepts, not whether the rows in that
   key range are intact. A row it cannot read is not counted and does not fail
   it, whoever submitted the row; [get] reports that row when asked for it. The
   rows are rewritten beside the store: they are queued, and the schema lets an
   UPDATE change a queued row. In key order a row of Alice's that stays readable
   follows the rewritten sources, and another follows the rewritten id, so a
   read that stops at a rewritten row answers differently. *)
let test_operations_beginning_with_passes_over_unreadable_rows () =
  with_store "id-beginning-unreadable" @@ fun path store ->
  List.iteri
    (fun index (operation_id, submitter) ->
       ignore
         (Keeper_chat_operation_queue.submit
            store
            ~now:(float_of_int index)
            ~operation_id:(id operation_id)
            ~source:(source submitter)
            ~input:(input operation_id)
          |> store_ok
          |> accepted))
    [ "kmsg-ca00", "bob"
    ; "kmsg-ca01", "alice"
    ; "kmsg-cb01", "alice"
    ; "kmsg-cc01", "alice"
    ; "kmsg-cd01", "alice"
    ; "kmsg-cd02", "alice"
    ];
  let alice_asks store prefix =
    store_ok
      (Keeper_chat_operation_store.operations_beginning_with
         store
         ~prefix:(id prefix)
         ~counted:(fun ~source:stored -> Yojson.Safe.equal stored (source "alice")))
  in
  let one operation_id = Keeper_chat_operation_store.One_counted_operation (id operation_id) in
  check
    id_prefix_match
    "kmsg-ca, every row readable"
    (one "kmsg-ca01")
    (alice_asks store "kmsg-ca");
  check
    id_prefix_match
    "kmsg-c, every row readable"
    Keeper_chat_operation_store.Several_counted_operations
    (alice_asks store "kmsg-c");
  store_ok (Keeper_chat_operation_store.close store);
  let db = Sqlite3.db_open path in
  Fun.protect
    ~finally:(fun () -> ignore (close_database db : bool))
    (fun () ->
       List.iter
         (fun sql -> check bool sql true (Sqlite3.Rc.is_success (Sqlite3.exec db sql)))
         [ (* Bob's source parses, but is not the canonical text. *)
           "UPDATE operations SET source_json = ' ' || source_json WHERE operation_id = 'kmsg-ca00'"
         ; (* So does Alice's. *)
           "UPDATE operations SET source_json = source_json || ' ' WHERE operation_id = 'kmsg-cb01'"
         ; (* Does not parse. *)
           "UPDATE operations SET source_json = '{' WHERE operation_id = 'kmsg-cc01'"
         ; (* Begins like an id and is not one. *)
           "UPDATE operations SET operation_id = 'kmsg-cd!1' WHERE operation_id = 'kmsg-cd01'"
         ]);
  let store = store_ok (Keeper_chat_operation_store.open_existing ~path) in
  Fun.protect
    ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result))
    (fun () ->
       check
         id_prefix_match
         "another submitter's unreadable row leaves the answer"
         (one "kmsg-ca01")
         (alice_asks store "kmsg-ca");
       check
         id_prefix_match
         "the caller's row whose source is not canonical is not counted"
         Keeper_chat_operation_store.No_counted_operation
         (alice_asks store "kmsg-cb");
       check
         id_prefix_match
         "the caller's row whose source does not parse is not counted"
         Keeper_chat_operation_store.No_counted_operation
         (alice_asks store "kmsg-cc");
       check
         id_prefix_match
         "a row whose stored id is not an id is passed over"
         (one "kmsg-cd02")
         (alice_asks store "kmsg-cd");
       check
         id_prefix_match
         "the read goes on past every unreadable row"
         Keeper_chat_operation_store.Several_counted_operations
         (alice_asks store "kmsg-c");
       (* The rewritten row is one no other read accepts. *)
       match Keeper_chat_operation_store.get store (id "kmsg-ca00") with
       | Error (Keeper_chat_operation_store.Integrity_error _) -> ()
       | Ok _ -> fail "a source that is not canonical JSON was read"
       | Error error -> fail (Keeper_chat_operation_store.error_to_string error))
;;

let () =
  run
    "keeper-chat-operation-store"
    [ ( "store"
      , [ test_case "an id beginning counts only the rows the test accepts" `Quick
            test_operations_beginning_with_counts_only_accepted_rows
        ; test_case "an id beginning passes over rows it cannot read" `Quick
            test_operations_beginning_with_passes_over_unreadable_rows
        ; test_case "interactive admission preserves cohort order atomically" `Quick test_interactive_admission_prioritizes_cohort_atomically
        ; test_case "batch atomic dispatch and identity settlement" `Quick test_batch_claim_freezes_inputs_and_settles_members
        ; test_case "direct request history preserves identity across paging and settlement" `Quick
            test_direct_request_history_pages_original_admissions
        ; test_case "indexed request history catches up during queue changes" `Quick
            test_indexed_request_history_catches_up_across_reorder_and_admission
        ; test_case "indexed request history isolates unreadable sources" `Quick
            test_indexed_request_history_isolates_unreadable_source_rows
        ; test_case "indexed request history retires a replaced journal even for an empty pair" `Quick
            test_indexed_request_history_rejects_recreated_same_path_before_empty_answer
        ; test_case "batch restart and failed commit" `Quick test_batch_restart_and_commit_failure
        ; test_case "batch restart before dispatch" `Quick test_batch_restart_before_dispatch
        ; test_case "an unsent message keeps its place after a restart" `Quick
            (test_an_unsent_message_keeps_its_place (fun store -> claim_exn store ~now:3.))
        ; test_case "an unsent batch keeps its place after a restart" `Quick
            (test_an_unsent_message_keeps_its_place (fun store ->
               claim_exn store ~now:3. ~batch:(fun _ _ ->
                 Ok (Some {Keeper_chat_operation_queue.members = [id "do-x"; id "do-x-details"];
                           input = input "combined"}))))
        ; test_case "priority preserves other producers, replay and running boundary" `Quick
          test_priority_keeps_other_producers_and_survives_reopen
        ; test_case "automatic priority preserves accepted FIFO while a turn runs" `Quick
          test_automatic_priority_keeps_accepted_cohort_fifo
        ; test_case "automatic priority repairs an unknown prior result" `Quick
          test_automatic_priority_repairs_unknown_predecessor_result
        ; test_case "read-only inspection preserves absence and refuses uninitialized evidence" `Quick
            test_read_only_inspection_preserves_absence_and_refuses_uninitialized_store
        ; test_case "schema identity and failure column" `Quick test_schema_identity_and_failure_column
        ; test_case "direct message digest matches proof collector" `Quick
            test_direct_message_digest_matches_proof_collector
        ; test_case "close is idempotent and refuses later operations" `Quick
            test_close_is_idempotent_and_refuses_later_operations
        ; test_case "exact idempotency and terminal dedupe" `Quick
            test_exact_idempotency_and_terminal_dedupe
        ; test_case "FIFO edit move cancel" `Quick test_fifo_edit_move_cancel
        ; test_case "restart interruption" `Quick
            test_restart_interrupts_running_once_and_preserves_queued
        ; test_case "strict JSON" `Quick test_strict_json_rejects_duplicate_fields
        ; test_case "commit failure and uncertain read-back" `Quick
            test_commit_failure_and_uncertain_readback
        ; test_case "classified failure survives batch settlement and restart" `Quick
            test_classified_failure_reopens_with_its_batch
        ; test_case "a reply is undelivered until a later one settles" `Quick
            test_a_reply_is_undelivered_until_a_later_one_settles
        ; test_case "unknown failure issues are refused" `Quick
            test_unknown_failure_issue_is_refused
        ; test_case "terminal SQL immutability" `Quick test_terminal_row_is_sql_immutable
        ; test_case "statement finalize survives GC pressure" `Quick
            test_statement_finalize_survives_gc_pressure
        ; test_case "concurrent writer is waited out, not fenced" `Quick
            test_concurrent_writer_is_waited_out_not_fenced
        ; test_case "inspections beside the Owner never fence its writes" `Quick
            test_inspections_beside_the_owner_never_fence_its_writes
        ] )
    ]
