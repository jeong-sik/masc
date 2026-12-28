open Alcotest
open Masc
open Test_keeper_owner_fixture

module Owner_registry = Keeper_owner_registry
module Chat_operation = Keeper_owner.Chat_operation

(* The operation whose run the end of a process cut. The Owner reads it when it
   opens its store, so the answer stays the same whatever the start then does
   with the operation. *)
let check_cut_off_at_start owner label expected =
  let id = Option.map Chat_operation.Operation_id.to_string in
  check (option string) label (id expected) (id (Keeper_owner.operation_cut_off_at_start owner))
;;

let test_paused_owner_preserves_queue_until_resume () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    match claim () with
    | Error error -> fail (Keeper_owner_error.error_to_string error)
    | Ok None -> fail "resumed owner did not claim its queued operation"
    | Ok (Some (operation : Chat_operation.t)) ->
      Keeper_operation_runner.Operation_succeeded
        { outcome_ref =
            "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"paused-operation"
         ~initial_meta:(Some (make_meta "paused-operation"))
         ())
  in
  ignore
    (owner_ok
       (Keeper_owner.apply_meta
          owner
          (Pause
             { reason =
                 Keeper_latched_reason.Operator_paused
                   { operator_actor = Keeper_latched_reason.Directive }
             ; updated_at = "paused"
             })));
  let operation_id = operation_id "kmsg-paused-operation" in
  let accepted =
    owner_ok
      (Keeper_owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "wait for resume"))
  in
  (match accepted.operation.state with
   | Chat_operation.Queued -> ()
   | state ->
     fail
       ("paused owner did not preserve Queued: "
        ^ Chat_operation.state_to_string state));
  Eio.Fiber.yield ();
  check int "paused owner starts no chat child" 0 !execution_count;
  ignore (owner_ok (Keeper_owner.apply_meta owner (Resume { updated_at = "resumed" })));
  let terminal = await_terminal owner operation_id 1_000 in
  (match terminal.state with
   | Chat_operation.Succeeded _ -> ()
   | state ->
     fail
       ("resume did not drain queued operation: "
        ^ Chat_operation.state_to_string state));
  check int "resume starts exactly one chat child" 1 !execution_count
;;

let test_pause_rechecks_pending_claim_admission () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let executor_started, resolve_executor_started = Eio.Promise.create () in
  let allow_claim, resolve_allow_claim = Eio.Promise.create () in
  let claim_returned, resolve_claim_returned = Eio.Promise.create () in
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    Eio.Promise.resolve resolve_executor_started ();
    Eio.Promise.await allow_claim;
    let result = claim () in
    Eio.Promise.resolve resolve_claim_returned ();
    match result with
    | Ok None ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.No_queued_operation
        ; detail = "pause closed chat-operation admission"
        ; issue = None; outcome_ref = None
        }
    | Ok (Some (operation : Chat_operation.t)) ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Turn_exception
        ; detail =
            "paused owner incorrectly claimed "
            ^ Chat_operation.Operation_id.to_string operation.operation_id
        ; issue = None; outcome_ref = None
        }
    | Error error ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Keeper_owner_error.error_to_string error
        ; issue = None; outcome_ref = None
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"pause-pending-claim"
         ~initial_meta:(Some (make_meta "pause-pending-claim"))
         ())
  in
  let operation_id = operation_id "kmsg-pause-pending-claim" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "must remain queued")));
  Eio.Promise.await executor_started;
  ignore
    (owner_ok
       (Keeper_owner.apply_meta
          owner
          (Pause
             { reason =
                 Keeper_latched_reason.Operator_paused
                   { operator_actor = Keeper_latched_reason.Directive }
             ; updated_at = "paused-before-claim"
             })));
  Eio.Promise.resolve resolve_allow_claim ();
  Eio.Promise.await claim_returned;
  let observed = Option.get (owner_ok (Keeper_owner.exact_operation owner operation_id)) in
  (match observed.state with
   | Chat_operation.Queued -> ()
   | state ->
     fail
       ("pause allowed a pending child to claim: "
        ^ Chat_operation.state_to_string state));
  check int "pending child was admitted once before pause" 1 !execution_count
;;

let test_startup_requeues_exact_native_call () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-native-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) (fun () ->
    let operation_id = operation_id "kmsg-native-restart" in
    let seed = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
    ignore (Keeper_chat_operation_queue.submit seed ~now:10. ~operation_id
      ~source:operation_source ~input:(operation_input "retain original native input") |> Result.get_ok);
    let operation = Keeper_chat_operation_queue.claim_next seed ~now:11. |> Result.get_ok |> Option.get in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "native-owner-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "exact owner seed") |> Result.get_ok in
    let locator = Agent_core.Agent.execution_locator_of_yojson
      (`Assoc ["version", `Int 1; "run_id", `String "execution-run-native-owner"]) |> Result.get_ok in
    let call = Keeper_native_call.create
      ~call_id:"019a0010-1000-7000-8000-000000000010" ~runtime_id:"native.primary"
      ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
      ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
    Keeper_chat_native_call.update_direct_native_call seed ~now:12. ~operation_id
      ~execution_digest:operation.execution_digest
      (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call}) |> Result.get_ok;
    Keeper_chat_operation_store.close seed |> Result.get_ok;
    Eio.Switch.run @@ fun sw ->
    let owner = Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces") ~now:(fun () -> 20.) ~operation_runner:None
      ~keeper_name:"native-restart"
      ~initial_meta:(Some (make_meta "native-restart")) |> owner_ok in
    check int "witnessed native operation not interrupted" 0 (List.length (Keeper_owner.failed_operations_at_start owner));
    check_cut_off_at_start owner "the operation was running when the process ended" (Some operation_id);
    let writer label expected =
      match Keeper_owner.native_call_writer owner ~call_id:call.call_id |> owner_ok, expected with
      | Keeper_owner.Writer_exited, Keeper_owner.Writer_exited | Keeper_owner.Writer_unproven, Keeper_owner.Writer_unproven -> ()
      | Keeper_owner.Writer_exited, Keeper_owner.Writer_unproven | Keeper_owner.Writer_unproven, Keeper_owner.Writer_exited ->
        fail label in
    writer "a call settlement has not requeued is not proven exited" Keeper_owner.Writer_unproven;
    (* The Owner keeps an Active call Running until its journal has been read.
       A journal that holds no terminal puts the operation back in the queue. *)
    check int "a journal without a terminal interrupts nothing" 0
      (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
         ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
    check_cut_off_at_start owner "putting it back in the queue does not change that" (Some operation_id);
    let resumed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
    check bool "Owner claims original operation" true (Chat_operation.Operation_id.equal operation_id resumed.operation_id);
    check bool "Owner preserves input" true (operation.input = resumed.input);
    let observed = Keeper_owner.direct_native_call owner ~operation_id |> owner_ok in
    check bool "Owner restores exact native witness" true
      (Keeper_native_call.equal_state observed (Keeper_native_call.Active call));
    writer "a call requeued after its writers exited answers Writer_exited" Keeper_owner.Writer_exited;
    Keeper_owner.bind_direct_native_call owner ~operation_id ~execution_digest:operation.execution_digest
      ~observed ~call |> owner_ok;
    writer "binding the resumed call makes this process its writer" Keeper_owner.Writer_unproven;
    let advanced_checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:checkpoint.trace_id ~turn_count:2
      ~sha256:(Agent_core_sha256.digest_string "native progress after restart") |> Result.get_ok in
    Keeper_owner.checkpoint_direct_native_call owner ~operation_id ~execution_digest:operation.execution_digest
      ~call_id:call.call_id ~observed:checkpoint ~checkpoint:advanced_checkpoint |> owner_ok;
    (match Keeper_owner.checkpoint_direct_native_call owner ~operation_id
       ~execution_digest:operation.execution_digest ~call_id:call.call_id
       ~observed:checkpoint ~checkpoint:advanced_checkpoint with
     | Error (Keeper_owner_error.Operation_rejected (Keeper_chat_operation_store.Invalid_input _)) -> ()
     | Error error -> fail ("stale callback fenced Owner: " ^ Keeper_owner_error.error_to_string error)
     | Ok () -> fail "stale callback was accepted");
    (match Keeper_owner.direct_native_call owner ~operation_id |> owner_ok with
     | Keeper_native_call.Active current ->
       check bool "stale callback keeps committed checkpoint" true
         (Keeper_checkpoint_ref.equal current.checkpoint advanced_checkpoint)
     | _ -> fail "stale callback changed active native state");
    Keeper_owner.terminal_direct_native_call owner ~operation_id ~execution_digest:operation.execution_digest
      ~call_id:call.call_id ~disposition:{Agent_core.Agent.outcome=Agent_core.Agent.Terminal_succeeded;
        recovery=Agent_core.Agent.Retire} |> owner_ok;
    ignore (Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"native-owner-receipt" |> owner_ok);
    check bool "Owner receipt retires native witness" true
      (Keeper_native_call.equal_state Keeper_native_call.No_native_call (Keeper_owner.direct_native_call owner ~operation_id |> owner_ok)))
;;

let test_startup_settlement_with_unproven_writers_keeps_calls_unproven () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-native-unproven-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) (fun () ->
    let operation_id = operation_id "kmsg-native-restart-unproven" in
    let seed = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
    ignore (Keeper_chat_operation_queue.submit seed ~now:10. ~operation_id
      ~source:operation_source ~input:(operation_input "native input") |> Result.get_ok);
    let operation = Keeper_chat_operation_queue.claim_next seed ~now:11. |> Result.get_ok |> Option.get in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "native-owner-unproven-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "unproven seed") |> Result.get_ok in
    let locator = Agent_core.Agent.execution_locator_of_yojson
      (`Assoc ["version", `Int 1; "run_id", `String "execution-run-native-unproven"]) |> Result.get_ok in
    let call = Keeper_native_call.create
      ~call_id:"019a0010-1000-7000-8000-000000000011" ~runtime_id:"native.primary"
      ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
      ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
    Keeper_chat_native_call.update_direct_native_call seed ~now:12. ~operation_id
      ~execution_digest:operation.execution_digest
      (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call}) |> Result.get_ok;
    Keeper_chat_operation_store.close seed |> Result.get_ok;
    Eio.Switch.run @@ fun sw ->
    let owner = Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 20.) ~operation_runner:None
      ~keeper_name:"native-restart-unproven"
      ~initial_meta:(Some (make_meta "native-restart-unproven")) |> owner_ok in
    check int "the call is requeued, not interrupted" 0
      (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_unproven
         ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
    let resumed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
    check bool "Owner claims the requeued operation" true
      (Chat_operation.Operation_id.equal operation_id resumed.operation_id);
    match Keeper_owner.native_call_writer owner ~call_id:call.call_id |> owner_ok with
    | Keeper_owner.Writer_unproven -> ()
    | Keeper_owner.Writer_exited -> fail "a pool that may share this process with the writer proved it exited")
;;

let check_native_call_writer owner (call : Keeper_native_call.t) label expected =
  match Keeper_owner.native_call_writer owner ~call_id:call.call_id |> owner_ok, expected with
  | Keeper_owner.Writer_exited, Keeper_owner.Writer_exited | Keeper_owner.Writer_unproven, Keeper_owner.Writer_unproven -> ()
  | Keeper_owner.Writer_exited, Keeper_owner.Writer_unproven | Keeper_owner.Writer_unproven, Keeper_owner.Writer_exited ->
    fail label
;;

(* Two restarts in a row. The first requeued the call and the server went down
   again before any claim, so the second start finds the operation Queued and
   its settlement has no Running row to read a journal for. *)
let test_startup_proves_the_writers_of_a_call_an_earlier_restart_requeued () =
  with_native_restart_store "requeued-twice" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"requeued-twice"
      ~call_id:"019a0010-1000-7000-8000-000000000012" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"requeued-twice" in
  check_cut_off_at_start owner "the operation has not run since the first restart cut it"
    (Some operation.operation_id);
  check_native_call_writer owner call
    "an inherited call was proven before settlement" Keeper_owner.Writer_unproven;
  let journal_reads = ref 0 in
  check int "nothing was Running, so nothing is interrupted" 0
    (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> incr journal_reads; Ok None) |> owner_ok));
  check int "the journal of a Queued operation is not read again" 0 !journal_reads;
  check_native_call_writer owner call
    "a call still queued from an earlier restart was not proven exited" Keeper_owner.Writer_exited;
  let resumed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "Owner claims the requeued operation" true
    (Chat_operation.Operation_id.equal operation.operation_id resumed.operation_id);
  let observed = Keeper_owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok in
  Keeper_owner.bind_direct_native_call owner ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest ~observed ~call |> owner_ok;
  check_native_call_writer owner call
    "binding the resumed call left it proven exited" Keeper_owner.Writer_unproven
;;

let test_startup_keeps_an_earlier_requeued_call_unproven_without_writer_evidence () =
  with_native_restart_store "requeued-unproven" @@ fun path ->
  let _operation, call = seed_active_native_call ~path ~name:"requeued-unproven"
      ~call_id:"019a0010-1000-7000-8000-000000000013" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"requeued-unproven" in
  check int "nothing is interrupted" 0
    (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_unproven
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  check_native_call_writer owner call
    "a pool that may share this process with the writer proved it exited" Keeper_owner.Writer_unproven
;;

(* The evidence covers calls no claim in this process has bound. A claim that
   binds an inherited call before the settlement completes keeps it unproven,
   whichever order the composition runs the two in. *)
let test_a_call_bound_before_settlement_stays_unproven () =
  with_native_restart_store "bound-before-settlement" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"bound-before-settlement"
      ~call_id:"019a0010-1000-7000-8000-000000000014" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"bound-before-settlement" in
  let resumed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "Owner claims the requeued operation" true
    (Chat_operation.Operation_id.equal operation.operation_id resumed.operation_id);
  let observed = Keeper_owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok in
  Keeper_owner.bind_direct_native_call owner ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest ~observed ~call |> owner_ok;
  check int "the settlement has nothing to interrupt" 0
    (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  check_native_call_writer owner call
    "a call this process bound before settlement was admitted as exited" Keeper_owner.Writer_unproven
;;

(* The operator cancels an operation restart settlement put back in the queue.
   Its call is still Active and no child holds it. *)
let test_cancel_ends_an_operation_restart_settlement_requeued () =
  with_native_restart_store "cancel-requeued" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"cancel-requeued"
      ~call_id:"019a0010-1000-7000-8000-000000000015" ~requeued:false in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"cancel-requeued" in
  check int "a journal without a terminal interrupts nothing" 0
    (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  (match Keeper_owner.cancel_queued_operation owner operation.operation_id |> owner_ok with
   | { Chat_operation.state = Chat_operation.Cancelled _; _ } -> ()
   | cancelled ->
     fail ("the requeued operation is " ^ Chat_operation.state_to_string cancelled.state));
  (match Keeper_owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok with
   | Keeper_native_call.Terminal_unacknowledged (closed, disposition) ->
     check bool "the receipt names the cut-off call" true (Keeper_native_call.equal closed call);
     check bool "the call is closed as an unknown effect" true
       (disposition = Keeper_native_call.unknown_effect_disposition)
   | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
     fail "the cancel left the call open or dropped its receipt");
  check bool "the cancelled operation is never claimed" true
    (Option.is_none (Keeper_owner.claim_next_operation owner |> owner_ok))
;;

(* The journal of an inherited call cannot be read. The operation ends there
   and the Keeper's next operation runs. *)
let test_restart_settlement_ends_an_operation_whose_journal_is_unreadable () =
  with_native_restart_store "unreadable-journal" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"unreadable-journal"
      ~call_id:"019a0010-1000-7000-8000-000000000016" ~requeued:false in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"unreadable-journal" in
  let next = operation_id "kmsg-unreadable-journal-next" in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:next ~source:operation_source
    ~input:(operation_input "runs after the unread call")));
  (match Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
           ~journal_terminal:(fun _ -> Error "journal unreadable") |> owner_ok with
   | [failed] ->
     check bool "the failed operation is the one whose journal was unreadable" true
       (Chat_operation.Operation_id.equal failed.operation_id operation.operation_id)
   | [] | _ :: _ :: _ -> fail "the settlement did not fail exactly the unread operation");
  (match (Option.get (owner_ok (Keeper_owner.exact_operation owner operation.operation_id))).state with
   | Chat_operation.Failed {failure={kind=Chat_operation.Interrupted_by_restart; _}; _} -> ()
   | state -> fail ("the unread operation is " ^ Chat_operation.state_to_string state));
  (match Keeper_owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok with
   | Keeper_native_call.Terminal_unacknowledged (closed, disposition) ->
     check bool "the receipt names the unread call" true (Keeper_native_call.equal closed call);
     check bool "the call is closed as an unknown effect" true
       (disposition = Keeper_native_call.unknown_effect_disposition)
   | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
     fail "the unread call was left open");
  check_native_call_writer owner call
    "a closed call was admitted as resumable" Keeper_owner.Writer_unproven;
  let claimed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "the Keeper's next operation is claimed" true
    (Chat_operation.Operation_id.equal next claimed.operation_id)
;;

(* The claim of an operation a restart requeued fails before it binds the
   inherited call, as when that call's journal cannot be read. No restart is
   coming to resume the call in this process, so the Owner closes it as an
   unknown effect and ends the operation with the claim's own failure. The
   Keeper's next operation runs. *)
let test_a_failed_claim_closes_the_inherited_call_and_the_next_operation_runs () =
  Eio_main.run @@ fun env ->
  let path = Filename.temp_file "keeper-owner-failed-claim-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) @@ fun () ->
  let operation, call = seed_active_native_call ~path ~name:"failed-claim"
      ~call_id:"019a0010-1000-7000-8000-000000000019" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner_cell = ref None in
  let ready = ref false in
  let claims = Eio.Stream.create 2 in
  let writer_at_claim = ref None in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    match claim (), !owner_cell with
    | Ok (Some (claimed : Chat_operation.t)), Some owner ->
      Eio.Stream.add claims claimed.operation_id;
      if Chat_operation.Operation_id.equal claimed.operation_id operation.operation_id
      then (
        writer_at_claim := Some (Keeper_owner.native_call_writer owner ~call_id:call.call_id);
        Keeper_operation_runner.Operation_failed
          { kind = Chat_operation.Turn_exception
          ; detail = "the inherited call's journal could not be read"
          ; issue = None; outcome_ref = None })
      else Keeper_operation_runner.Operation_succeeded { outcome_ref = "next" }
    | Ok (Some _), None | Ok None, _ | Error _, _ ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Store_unavailable; detail = "claim did not yield an operation"
        ; issue = None; outcome_ref = None }
  in
  let owner =
    Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 20.)
      ~operation_runner:(Some Keeper_operation_runner.{ ready = (fun ~keeper_name:_ -> !ready); execute
                                    ; on_execution_settled = noop_execution_settled
                                    ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled })
      ~keeper_name:"failed-claim"
      ~initial_meta:(Some (make_meta "failed-claim")) |> owner_ok in
  owner_cell := Some owner;
  check int "nothing was Running, so nothing is interrupted" 0
    (List.length (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  let next = operation_id "kmsg-failed-claim-next" in
  ready := true;
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:next ~source:operation_source
    ~input:(operation_input "runs after the failed claim")));
  let take what =
    try Eio.Time.with_timeout_exn env#clock fixture_start_deadline_s (fun () ->
      Eio.Stream.take claims)
    with Eio.Time.Timeout -> fail ("timed out waiting for " ^ what)
  in
  check bool "the requeued operation is claimed first" true
    (Chat_operation.Operation_id.equal operation.operation_id (take "the requeued claim"));
  check bool "the Keeper's next operation is claimed" true
    (Chat_operation.Operation_id.equal next (take "the next claim"));
  (match !writer_at_claim with
   | Some (Ok Keeper_owner.Writer_exited) -> ()
   | Some (Ok Keeper_owner.Writer_unproven) ->
     fail "the claim did not see the inherited call's writers as exited"
   | Some (Error error) -> fail (Keeper_owner_error.error_to_string error)
   | None -> fail "the claim did not ask for the inherited call's writer");
  (match (Option.get (owner_ok (Keeper_owner.exact_operation owner operation.operation_id))).state with
   | Chat_operation.Failed {failure={kind=Chat_operation.Turn_exception; _}; _} -> ()
   | state -> fail ("the failed claim left its operation " ^ Chat_operation.state_to_string state));
  (match Keeper_owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok with
   | Keeper_native_call.Terminal_unacknowledged (closed, disposition) ->
     check bool "the receipt names the inherited call" true (Keeper_native_call.equal closed call);
     check bool "the call is closed as an unknown effect" true
       (disposition = Keeper_native_call.unknown_effect_disposition)
   | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
     fail "the failed claim left the inherited call open")
;;

let restart_settlement_observations ~keeper_name ~since_seq =
  Log.Ring.recent ~since_seq ~module_filter:"Keeper" ()
  |> List.filter_map (fun (entry : Log.Ring.entry) ->
    match entry.keeper_name, entry.details with
    | Some name, `Assoc fields
      when String.equal name keeper_name
           && List.assoc_opt "event_kind" fields = Some (`String "keeper_restart_settlement") ->
      Some (entry.level, fields)
    | (Some _ | None), _ -> None)
;;

(* What a restart settlement did reaches the operator log as data: which
   operations went back to the queue, which ended, and how many journals could
   not be read. Routine entries stay below the level the log file keeps. *)
let test_restart_settlement_reports_what_it_did () =
  let observe ~name ~call_id ~journal_terminal =
    with_native_restart_store name @@ fun path ->
    let operation, _call = seed_active_native_call ~path ~name ~call_id ~requeued:false in
    Eio.Switch.run @@ fun sw ->
    let owner = start_restart_owner ~sw ~path ~name in
    let since_seq = (Log.Ring.bounds ()).total - 1 in
    ignore (Keeper_owner.complete_restart_settlement owner ~prior_writers:Keeper_owner.Prior_writers_exited
              ~journal_terminal |> owner_ok : Chat_operation.t list);
    match restart_settlement_observations ~keeper_name:name ~since_seq with
    | [level, fields] ->
      check bool "the observation is an Info entry" true (level = Log.Info);
      `String (Chat_operation.Operation_id.to_string operation.operation_id), fields
    | [] -> fail "the restart settlement left no observation"
    | _ :: _ :: _ -> fail "the restart settlement reported more than once"
  in
  let id, fields = observe ~name:"observe-requeued"
      ~call_id:"019a0010-1000-7000-8000-000000000017" ~journal_terminal:(fun _ -> Ok None) in
  check bool "a journal without a terminal is reported as requeued" true
    (List.assoc_opt "requeued" fields = Some (`List [id])
     && List.assoc_opt "failed" fields = Some (`List [])
     && List.assoc_opt "unreadable_journals" fields = Some (`Int 0));
  let id, fields = observe ~name:"observe-unreadable"
      ~call_id:"019a0010-1000-7000-8000-000000000018"
      ~journal_terminal:(fun _ -> Error "journal unreadable") in
  check bool "an unreadable journal is reported as failed and counted" true
    (List.assoc_opt "requeued" fields = Some (`List [])
     && List.assoc_opt "failed" fields = Some (`List [id])
     && List.assoc_opt "unreadable_journals" fields = Some (`Int 1))
;;

exception Server_ended

(* A stop, the end of the switch above the Owners and a process that dies each
   end the run of a request and not the request. The next Owner on the same
   store runs it again with its input, ahead of what waited behind it, and
   nobody hears that it failed. *)
let test_the_next_start_runs_a_request_again () =
  let cut = operation_id "kmsg-cut-by-the-server" and waiting = operation_id "kmsg-waited-behind" in
  let inputs = [ cut, operation_input "running when the server ended"; waiting, operation_input "waiting" ] in
  let settled = ref [] in
  let serve ~sw ~path ~name ~execute =
    Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 20.)
      ~operation_runner:
        (Some
           Keeper_operation_runner.
             { ready = (fun ~keeper_name:_ -> true)
             ; execute
             ; on_execution_settled =
                 (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
                   settled := execution :: !settled)
             ; on_interrupted_by_restart =
                 (fun ~keeper_name:_ ~operations:_ -> fail "a start failed the request")
             ; on_queued_operation_cancelled = noop_queued_operation_cancelled
             })
      ~keeper_name:name ~initial_meta:(Some (make_meta name))
    |> owner_ok
  in
  let ends_while_it_runs finish ~path ~name =
    match
      Eio.Switch.run @@ fun sw ->
      let started, mark_started = Eio.Promise.create () in
      let owner =
        serve ~sw ~path ~name ~execute:(fun ~sw:_ ~keeper_name:_ ~claim ->
          ignore (Option.get (owner_ok (claim ())) : Chat_operation.t);
          Eio.Promise.resolve mark_started ();
          Eio.Fiber.await_cancel ())
      in
      List.iter
        (fun (operation_id, input) ->
           ignore
             (owner_ok
                (Keeper_owner.submit_operation owner ~operation_id ~source:operation_source ~input)))
        inputs;
      Eio.Promise.await started;
      finish ~sw owner
    with
    | () -> ()
    | exception Server_ended -> ()
  in
  let died ~path ~name:_ =
    let left = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
    List.iter
      (fun (operation_id, input) ->
         ignore
           (Keeper_chat_operation_queue.submit left ~now:10. ~operation_id ~source:operation_source
              ~input
            |> Result.get_ok))
      inputs;
    ignore (Keeper_chat_operation_queue.claim_next left ~now:11. |> Result.get_ok);
    Keeper_chat_operation_store.close left |> Result.get_ok
  in
  List.iter
    (fun (name, end_server) ->
       with_native_restart_store name @@ fun path ->
       settled := [];
       end_server ~path ~name;
       check int (name ^ ": the server that ended told nobody") 0 (List.length !settled);
       let ran = ref [] in
       Eio.Switch.run @@ fun sw ->
       let owner =
         serve ~sw ~path ~name ~execute:(fun ~sw:_ ~keeper_name:_ ~claim ->
           let operation = Option.get (owner_ok (claim ())) in
           ran := (operation.Chat_operation.operation_id, operation.input) :: !ran;
           Keeper_operation_runner.Operation_succeeded { outcome_ref = "answered" })
       in
       check_cut_off_at_start owner (name ^ ": the start knows which run was cut") (Some cut);
       check int (name ^ ": the start fails nothing") 0
         (List.length (Keeper_owner.failed_operations_at_start owner));
       ignore (owner_ok (Keeper_owner.wake_operation_drain owner));
       List.iter
         (fun (operation_id, _) ->
            match (await_terminal owner operation_id 1_000).state with
            | Chat_operation.Succeeded _ -> ()
            | state -> fail (name ^ ": the request ended as " ^ Chat_operation.state_to_string state))
         inputs;
       check
         (list (pair string (option json)))
         (name ^ ": each request runs once, in its place, with its input")
         (List.map
            (fun (operation_id, input) -> Chat_operation.Operation_id.to_string operation_id, Some input)
            inputs)
         (List.rev_map
            (fun (operation_id, input) -> Chat_operation.Operation_id.to_string operation_id, input)
            !ran))
    [ "stopped", ends_while_it_runs (fun ~sw:_ owner -> owner_ok (Keeper_owner.begin_stopping owner))
    ; "switch-ended", ends_while_it_runs (fun ~sw _ -> Eio.Switch.fail sw Server_ended)
    ; "died", died
    ]
;;

(* A restart hands the runner only the requests it fails. An older Failed row
   stays in [failed_operations_at_start] and never reaches the hook: a runner
   that calls out once per row would repeat it on every start. *)
let test_startup_hands_the_runner_only_what_it_interrupted () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-restart-hook-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
       let older = operation_id "kmsg-failed-before-restart" in
       let cut_off = operation_id "kmsg-running-at-restart" in
       let store_ok = function
         | Ok value -> value
         | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
       in
       let seed = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
       ignore
         (store_ok
            (Keeper_chat_operation_queue.submit seed ~now:1.0 ~operation_id:older
               ~source:operation_source ~input:(operation_input "failed earlier")));
       ignore (store_ok (Keeper_chat_operation_queue.claim_next seed ~now:2.0));
       ignore
         (store_ok
            (Keeper_chat_operation_settlement.fail_running seed ~now:3.0 ~operation_id:older
               ~kind:Chat_operation.Turn_exception ~detail:"earlier failure" ~outcome_ref:None));
       ignore
         (store_ok
            (Keeper_chat_operation_queue.submit seed ~now:10.0 ~operation_id:cut_off
               ~source:operation_source ~input:(operation_input "running at crash")));
       let running = Option.get (store_ok (Keeper_chat_operation_queue.claim_next seed ~now:11.0)) in
       leave_a_stopped_call seed running ~name:"restart-hook"
         ~call_id:"019a0010-1000-7000-8000-000000000020";
       store_ok (Keeper_chat_operation_store.close seed);
       let handed = ref [] in
       let runner : Keeper_operation_runner.operation_runner =
         { ready = (fun ~keeper_name:_ -> false)
         ; execute = (fun ~sw:_ ~keeper_name:_ ~claim:_ -> fail "a restart runs no turn")
         ; on_execution_settled = noop_execution_settled
         ; on_queued_operation_cancelled = noop_queued_operation_cancelled
         ; on_interrupted_by_restart =
             (fun ~keeper_name ~operations -> handed := (keeper_name, operations) :: !handed)
         }
       in
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (Keeper_owner.start ~base_path:(Filename.dirname path)
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~operation_store_path:path
              ~session_root:(Filename.concat (Filename.dirname path) "traces")
              ~now:(fun () -> 20.0)
              ~operation_runner:(Some runner)
              ~keeper_name:"restart-hook"
              ~initial_meta:(Some (make_meta "restart-hook")))
       in
       check int "both Failed rows stay for the restart projection" 2
         (List.length (Keeper_owner.failed_operations_at_start owner));
       match !handed with
       | [ (keeper_name, [ (operation : Chat_operation.t) ]) ] ->
         check string "hook keeper" "restart-hook" keeper_name;
         check bool "the hook gets the operation the restart failed" true
           (Chat_operation.Operation_id.equal operation.operation_id cut_off);
         (match operation.state with
          | Chat_operation.Failed
              { failure = { kind = Chat_operation.Interrupted_by_restart; _ }; _ } -> ()
          | state ->
            fail ("the hook did not see the settled row: " ^ Chat_operation.state_to_string state))
       | handed ->
         failf "expected one hook call with one operation, got %d calls" (List.length handed))
;;

let test_registry_start_leaves_a_failure_row_for_a_restart_interrupted_request () =
  (* The stream that persists a request's failure row dies with the process,
     so a request the restart fails used to vanish from the transcript with
     no answer (msx-retro-mania, three requests on 2026-09-14). The registry
     now leaves the same [Transport_failure] row the stream would have. *)
  let base_path = Filename.temp_dir "keeper-owner-restart-row" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "restart-row-owner" in
       (match Keeper_meta_store.replace_snapshot config (make_meta keeper_name) with
        | Ok () -> ()
        | Error detail -> fail ("persist keeper meta: " ^ detail));
       let member_id = operation_id "kmsg-restart-row-member" in
       let operation_id = operation_id "kmsg-restart-row" in
       let source =
         Keeper_chat_operation_payload.source_to_json
           ~submitted_by:"masc-tui"
           ~thread_id:("keeper:" ^ keeper_name)
           ~continuation_channel:
             (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ keeper_name)
              |> Result.get_ok)
           ~surface:(Surface_ref.Dashboard { session_id = None })
           ~channel:""
           ~channel_user_id:""
           ~channel_user_name:""
           ~channel_workspace_id:""
           ~conversation_id:None
           ~external_message_id:None
           ~workspace_id:None
           ~extra_mentions:[]
           ~sender_keeper:None
           ~user_row_origin:Keeper_chat_store.Needs_append
         |> Result.get_ok
       in
       let store_path =
         Keeper_chat_operation_store.path_for_keeper
           ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_name
       in
       (try Unix.mkdir (Filename.dirname store_path) 0o755 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let seed =
         Keeper_chat_operation_store.open_or_create ~path:store_path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       Keeper_chat_operation_queue.submit
         seed
         ~now:10.0
         ~operation_id
         ~source
         ~input:(operation_input "running at crash")
       |> Result.get_ok
       |> ignore;
       Keeper_chat_operation_queue.submit seed ~now:10.5 ~operation_id:member_id
         ~source ~input:(operation_input "second input at crash")
       |> Result.get_ok |> ignore;
       let batch _ candidates =
         Ok (Some { Keeper_chat_operation_queue.members =
           List.map (fun (op : Chat_operation.t) -> op.operation_id) candidates;
           input = operation_input "combined request" }) in
       let running =
         Keeper_chat_operation_queue.claim_next ~batch seed ~now:11.0 |> Result.get_ok |> Option.get in
       leave_a_stopped_call seed running ~name:"restart-row"
         ~call_id:"019a0010-1000-7000-8000-000000000021";
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       (* The run the crash cut off had journaled its start and nothing after. *)
       let journal =
         Keeper_chat_event_log.open_journal
           ~base_dir:base_path
           ~keeper_name
           ~operation_id:(Chat_operation.Operation_id.to_string operation_id)
           ()
       in
       (match
          Keeper_chat_event_log.append_result journal ~seq:0 ~ts:10.0
            (Keeper_chat_events.Run_started
               { run_id = "restart-row-run"; thread_id = "keeper:" ^ keeper_name })
        with
        | Ok () -> ()
        | Error detail -> fail ("seed journal: " ^ detail));
       (* The next member resumed after an earlier segment error, then the
          process died while writing its next row. Neither that error nor the
          incomplete bytes acknowledge the newly interrupted segment. *)
       let member_operation_id = Chat_operation.Operation_id.to_string member_id in
       let member_journal = Keeper_chat_event_log.open_journal ~base_dir:base_path
           ~keeper_name ~operation_id:member_operation_id () in
       (match Keeper_chat_event_log.append_result member_journal ~seq:0 ~ts:9.0
           (Keeper_chat_events.event_error "previous segment failure") with
        | Ok () -> () | Error detail -> fail detail);
       let member_path = Keeper_chat_event_log.journal_path ~base_dir:base_path
           ~keeper_name ~operation_id:member_operation_id in
       let torn = open_out_gen [Open_wronly; Open_append; Open_binary] 0o600 member_path in
       output_string torn "{\"incomplete\":";
       close_out torn;
       let start_and_check journals = Eio.Switch.run (fun sw ->
       (match
          Owner_registry.install_from_store
            ~sw
            ~operation_runner:None
            config
        with
        | Ok count -> check int "one owner installed" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (* A subscriber that reopens the operation replays this journal, so a
          journal that stops at [Run_started] leaves it waiting on a terminal
          the settled operation will never send. *)
       List.iter (fun journal ->
       (match Keeper_chat_event_log.read_journal journal with
        | Ok entries ->
          (match List.rev entries with
           | { Keeper_chat_event_log.event =
                 Keeper_chat_events.Event_error { message; _ }
             ; _ } :: _ ->
             check string "the journal ends with the restart cause"
               "the server restarted before this request finished." message;
             check int "one terminal was appended after the run start" 2
               (List.length entries)
           | _ -> fail "the restart-interrupted journal does not end with a terminal error")
        | Error _ -> fail "the restart-interrupted journal could not be read");
       (match Keeper_chat_event_log.next_sequence journal with
        | Ok seq -> check int "a later event would follow the restart terminal" 2 seq
        | Error _ -> fail "the restart left a corrupt journal")) journals;
       let rows = Keeper_chat_store.load ~base_dir:base_path ~keeper_name in
       let failure_rows =
         List.filter
           (fun (row : Keeper_chat_store.chat_message) ->
              Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
           rows
       in
       check int "each batch member has a failure row" 2 (List.length failure_rows);
       List.iter (fun (row : Keeper_chat_store.chat_message) ->
         check string "the row says what happened"
           "Keeper request failed: the server restarted before this request finished."
           row.content) failure_rows) in
       (* Fail one member's journal after the operation store commits Failed.
          The leader succeeds; a later startup must retry the missing member
          without duplicating the leader's already appended terminal. *)
       let held_path = member_path ^ ".held" in
       Unix.rename member_path held_path;
       Unix.mkdir member_path 0o700;
       start_and_check [journal];
       Unix.rmdir member_path;
       Unix.rename held_path member_path;
       start_and_check [journal;member_journal];
       (* There is no separate recovery acknowledgment to lose: the terminal's
          durable settlement identity itself makes another startup a no-op. *)
       start_and_check [journal;member_journal])
;;

(* A failed operation retains its accepted source. If that source cannot
   supply a route, recovery still preserves the failed request once, without
   inventing a surface or conversation coordinate. *)
let test_registry_start_preserves_failure_without_an_undecodable_route () =
  let base_path = Filename.temp_dir "keeper-owner-restart-old-source" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "restart-old-source-owner" in
       (match Keeper_meta_store.replace_snapshot config (make_meta keeper_name) with
        | Ok () -> ()
        | Error detail -> fail ("persist keeper meta: " ^ detail));
       let operation_id = operation_id "kmsg-restart-old-source" in
       let source =
         match
           Keeper_chat_operation_payload.source_to_json
             ~submitted_by:"masc-tui"
             ~thread_id:("keeper:" ^ keeper_name)
             ~continuation_channel:
               (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ keeper_name)
                |> Result.get_ok)
             ~surface:(Surface_ref.Dashboard { session_id = None })
             ~channel:""
             ~channel_user_id:""
             ~channel_user_name:""
             ~channel_workspace_id:""
             ~conversation_id:(Some "old-source-conversation")
             ~external_message_id:None
             ~workspace_id:None
             ~extra_mentions:[]
             ~sender_keeper:None
             ~user_row_origin:Keeper_chat_store.Needs_append
           |> Result.get_ok
         with
         | `Assoc fields -> `Assoc (List.remove_assoc "sender_keeper" fields)
         | _ -> fail "an operation source encodes as a JSON object"
       in
       check bool "the stored source cannot supply a route" true
         (Result.is_error (Keeper_chat_operation_payload.source_of_json source));
       let store_path =
         Keeper_chat_operation_store.path_for_keeper
           ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_name
       in
       (try Unix.mkdir (Filename.dirname store_path) 0o755 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let seed =
         Keeper_chat_operation_store.open_or_create ~path:store_path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       Keeper_chat_operation_queue.submit seed ~now:10.0 ~operation_id ~source
         ~input:(operation_input "running at crash")
       |> Result.get_ok
       |> ignore;
       Keeper_chat_operation_queue.claim_next seed ~now:11.0 |> Result.get_ok |> ignore;
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       let start () =
         Eio.Switch.run (fun sw ->
           match
             Owner_registry.install_from_store
               ~sw
               ~operation_runner:None
               config
           with
           | Ok count -> check int "one owner installed" 1 count
           | Error error -> fail (Owner_registry.install_error_to_string error))
       in
       let failure_rows () =
         Keeper_chat_store.load ~base_dir:base_path ~keeper_name
         |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
              Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
       in
       start ();
       (match failure_rows () with
        | [ row ] ->
          check bool "the row carries no surface" true (Option.is_none row.surface);
          check (option string) "the row carries no conversation" None row.conversation_id
        | rows -> failf "expected one failure row, got %d" (List.length rows));
       start ();
       check int "the later start writes no second row" 1 (List.length (failure_rows ())))
;;

let test_registry_replays_all_failed_facts_without_erasing_output () =
  let base_path = Filename.temp_dir "keeper-owner-failed-projection" "" in
  Fun.protect ~finally:(fun () ->
    Keeper_registry.For_testing.clear ();
    Fs_compat.remove_tree base_path) @@ fun () ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let module Journal = Keeper_chat_event_log in
  let module Identity = Keeper_chat_delivery_identity in
  let keeper_name = "failed-projection-owner" in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  Keeper_meta_store.replace_snapshot config (make_meta keeper_name) |> Result.get_ok;
  let source = Keeper_chat_operation_payload.source_to_json
    ~submitted_by:"masc-tui" ~thread_id:("keeper:" ^ keeper_name)
    ~continuation_channel:(Keeper_continuation_channel.dashboard
      ~thread_id:("keeper:" ^ keeper_name) |> Result.get_ok)
    ~surface:(Surface_ref.Dashboard {session_id=None})
    ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
    ~conversation_id:None ~external_message_id:None ~workspace_id:None
    ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> Result.get_ok in
  let path = Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name in
  (try Unix.mkdir (Filename.dirname path) 0o755 with
   | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let seed = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  (* Recent failures: a start gives an old one no journal. *)
  let failed_at = Unix.gettimeofday () in
  let facts = Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close seed)) @@ fun () ->
    List.mapi (fun index kind ->
      let operation_id = operation_id ("kmsg-failed-" ^ Chat_operation.failure_kind_to_string kind) in
      ignore (store_ok (Keeper_chat_operation_queue.submit seed ~now:1. ~operation_id ~source
        ~input:(operation_input "retain this accepted request")));
      ignore (store_ok (Keeper_chat_operation_queue.claim_next seed ~now:2.));
      store_ok (Keeper_chat_operation_settlement.fail_running seed ~now:(failed_at +. float_of_int index)
        ~operation_id ~kind ~detail:"private producer diagnostic" ~outcome_ref:None))
      Chat_operation.all_failure_kinds in
  let cancelled = List.find (fun (operation : Chat_operation.t) -> match operation.state with
    | Failed {failure={kind=Turn_cancelled;_};_} -> true | _ -> false) facts in
  let raw_id operation = Chat_operation.Operation_id.to_string operation.Chat_operation.operation_id in
  let key operation = Identity.Operation (Identity.Request_id.of_string (raw_id operation) |> Result.get_ok) in
  let answer = "An answer delivered before the host rejected completion." in
  Keeper_chat_store.append_assistant_message_once ~base_dir:base_path ~keeper_name
    ~delivery_key:(key cancelled) ~content:answer () |> Result.get_ok |> ignore;
  let journal operation = Journal.open_journal ~base_dir:base_path ~keeper_name
    ~operation_id:(raw_id operation) () in
  ignore (journal cancelled);
  let blocked_path = Journal.journal_path ~base_dir:base_path ~keeper_name
    ~operation_id:(raw_id cancelled) in
  Unix.mkdir blocked_path 0o700;
  let start () = Eio.Switch.run @@ fun sw ->
    Owner_registry.install_from_store ~sw ~operation_runner:None
      config
    |> Result.map_error Owner_registry.install_error_to_string |> Result.get_ok |> ignore in
  let rows_for operation slot =
    Keeper_chat_store.load ~base_dir:base_path ~keeper_name
    |> List.filter (fun (row : Keeper_chat_store.chat_message) -> match row.delivery_provenance with
      | Some provenance -> Identity.delivery_key_equal provenance.delivery_key (key operation)
          && Identity.transcript_slot_equal provenance.transcript_slot slot
      | None -> false) in
  let check_transcripts () =
    List.iter (fun operation -> match rows_for operation Identity.Settled_failure with
      | [row] -> check bool "every failed verdict has its own server-owned row" true
          (Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
      | _ -> fail "retained failed operation lost or duplicated its transcript projection") facts;
    match rows_for cancelled Identity.Terminal_result with
    | [row] ->
        check string "the earlier assistant output survives failure projection" answer row.content;
        check bool "the earlier terminal keeps the assistant role" true
          (Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Assistant)
    | _ -> fail "failure projection replaced or duplicated the delivered assistant result" in
  start ();
  check_transcripts ();
  check bool "the journal append really failed" true (Sys.is_directory blocked_path);
  Unix.rmdir blocked_path;
  let check_recovered () =
    start ();
    check_transcripts ();
    let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
    Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
    List.iter (fun (original : Chat_operation.t) ->
      let persisted = Option.get (store_ok (Keeper_chat_operation_store.get store original.operation_id)) in
      check bool "startup does not rewrite an immutable failure or its clock" true
        (Yojson.Safe.equal (Chat_operation.to_json original) (Chat_operation.to_json persisted));
      let completed_at = match persisted.state with
        | Failed {completed_at;_} -> completed_at
        | _ -> fail "startup changed the durable failed state" in
      let journal = journal original in
      (match Journal.find_operation_terminal journal
          ~settlement:{operation_id=original.operation_id;completed_at} with
       | Ok (Some (Journal.Existing_terminal_error {seq=0;ts;_})) ->
           check (float 0.) "recovery retains the original completed_at" completed_at ts
       | _ -> fail "startup did not project the exact original failed settlement");
      (match Journal.read_journal journal with
       | Ok [{event=Keeper_chat_events.Event_error _;_}] -> ()
       | _ -> fail "failure replay appended a duplicate or omitted its terminal")) facts in
  check_recovered ();
  check_recovered ()
;;

(* A shared chat batch runs once and journals to every member. The restart
   settles the whole batch, so every member's journal needs the terminal, not
   only the execution leader's. *)
let test_registry_start_ends_every_batch_member_journal_after_a_restart () =
  let base_path = Filename.temp_dir "keeper-owner-restart-batch" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "restart-batch-owner" in
       (match Keeper_meta_store.replace_snapshot config (make_meta keeper_name) with
        | Ok () -> ()
        | Error detail -> fail ("persist keeper meta: " ^ detail));
       let leader = operation_id "kmsg-restart-batch-leader" in
       let follower = operation_id "kmsg-restart-batch-follower" in
       let source =
         Keeper_chat_operation_payload.source_to_json
           ~submitted_by:"masc-tui"
           ~thread_id:("keeper:" ^ keeper_name)
           ~continuation_channel:
             (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ keeper_name)
              |> Result.get_ok)
           ~surface:(Surface_ref.Dashboard { session_id = None })
           ~channel:""
           ~channel_user_id:""
           ~channel_user_name:""
           ~channel_workspace_id:""
           ~conversation_id:None
           ~external_message_id:None
           ~workspace_id:None
           ~extra_mentions:[]
           ~sender_keeper:None
           ~user_row_origin:Keeper_chat_store.Needs_append
         |> Result.get_ok
       in
       let store_path =
         Keeper_chat_operation_store.path_for_keeper
           ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_name
       in
       (try Unix.mkdir (Filename.dirname store_path) 0o755 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let seed =
         Keeper_chat_operation_store.open_or_create ~path:store_path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       List.iter
         (fun (operation_id, text) ->
            Keeper_chat_operation_queue.submit
              seed
              ~now:10.0
              ~operation_id
              ~source
              ~input:(operation_input text)
            |> Result.get_ok
            |> ignore)
         [ leader, "first of the batch"; follower, "second of the batch" ];
       let batch _head _candidates =
         Ok
           (Some
              { Keeper_chat_operation_queue.members = [ leader; follower ]
              ; input = operation_input "shared batch"
              })
       in
       let running =
         Keeper_chat_operation_queue.claim_next ~batch seed ~now:11.0
         |> Result.get_ok
         |> Option.get
       in
       leave_a_stopped_call seed running ~name:"restart-batch"
         ~call_id:"019a0010-1000-7000-8000-000000000022";
       check int "the batch has two members" 2
         (List.length
            (Keeper_chat_operation_store.batch_operations seed ~operation_id:leader
             |> Result.get_ok));
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       let journal_of operation_id =
         Keeper_chat_event_log.open_journal
           ~base_dir:base_path
           ~keeper_name
           ~operation_id:(Chat_operation.Operation_id.to_string operation_id)
           ()
       in
       List.iter
         (fun operation_id ->
            match
              Keeper_chat_event_log.append_result (journal_of operation_id) ~seq:0 ~ts:10.0
                (Keeper_chat_events.Run_started
                   { run_id = "restart-batch-run"; thread_id = "keeper:" ^ keeper_name })
            with
            | Ok () -> ()
            | Error detail -> fail ("seed journal: " ^ detail))
         [ leader; follower ];
       Eio.Switch.run @@ fun sw ->
       (match
          Owner_registry.install_from_store
            ~sw
            ~operation_runner:None
            config
        with
        | Ok count -> check int "one owner installed" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       List.iter
         (fun (label, operation_id) ->
            match Keeper_chat_event_log.read_journal (journal_of operation_id) with
            | Ok entries ->
              (match List.rev entries with
               | { Keeper_chat_event_log.event = Keeper_chat_events.Event_error _; _ } :: _ -> ()
               | _ -> failf "the %s journal does not end with a terminal error" label)
            | Error _ -> failf "the %s journal could not be read" label)
         [ "leader", leader; "follower", follower ])
;;

let test_startup_queued_waits_for_runner_readiness () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-ready-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
       let first_id = operation_id "kmsg-ready-first" in
       let second_id = operation_id "kmsg-ready-second" in
       let seed =
         Keeper_chat_operation_store.open_or_create ~path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       List.iter
         (fun (operation_id, input) ->
            Keeper_chat_operation_queue.submit
              seed
              ~now:10.0
              ~operation_id
              ~source:operation_source
              ~input
            |> Result.get_ok
            |> ignore)
         [ first_id, operation_input "first"
         ; second_id, operation_input "second"
         ];
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       let ready = ref false in
       let executed = ref [] in
       let execute ~sw:_ ~keeper_name:_ ~claim =
         match claim () with
         | Error error -> fail (Keeper_owner_error.error_to_string error)
         | Ok None -> fail "ready operation runner did not find its FIFO head"
         | Ok (Some (operation : Chat_operation.t)) ->
           executed := operation.operation_id :: !executed;
           Keeper_operation_runner.Operation_succeeded
             { outcome_ref =
                 "turn:"
                 ^ Chat_operation.Operation_id.to_string operation.operation_id
             }
       in
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (Keeper_owner.start ~base_path:(Filename.dirname path)
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
              ~now:(fun () -> 20.0)
              ~operation_runner:
                (Some
                   Keeper_operation_runner.
                     { ready = (fun ~keeper_name:_ -> !ready)
                     ; execute
                     ; on_execution_settled = noop_execution_settled
                     ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled
                     })
              ~keeper_name:"ready-after-registration"
              ~initial_meta:(Some (make_meta "ready-after-registration")))
       in
       let first_before =
         Option.get (owner_ok (Keeper_owner.exact_operation owner first_id))
       in
       let second_before =
         Option.get (owner_ok (Keeper_owner.exact_operation owner second_id))
       in
       (match first_before.state, second_before.state with
        | Chat_operation.Queued, Chat_operation.Queued -> ()
        | _ -> fail "startup claimed Queued operations before runner readiness");
       check int "executor did not run before readiness" 0 (List.length !executed);
       ready := true;
       ignore (owner_ok (Keeper_owner.wake_operation_drain owner));
       let first = await_terminal owner first_id 1_000 in
       let second = await_terminal owner second_id 1_000 in
       (match first.state, second.state with
        | Chat_operation.Succeeded _, Chat_operation.Succeeded _ -> ()
        | _ -> fail "ready wake did not drain both Queued operations");
       check
         (list string)
         "registration wake preserves FIFO"
         [ Chat_operation.Operation_id.to_string first_id
         ; Chat_operation.Operation_id.to_string second_id
         ]
         (List.rev_map Chat_operation.Operation_id.to_string !executed))
;;

let suites =
  [ ( "pause and restart"
    , [ test_case
            "paused owner preserves queue until resume"
            `Quick
            test_paused_owner_preserves_queue_until_resume
      ; test_case
            "pause rechecks pending claim admission"
            `Quick
            test_pause_rechecks_pending_claim_admission
      ; test_case
            "the next start runs a request again"
            `Quick
            test_the_next_start_runs_a_request_again
      ; test_case "startup hands the runner only what it interrupted" `Quick
            test_startup_hands_the_runner_only_what_it_interrupted
      ; test_case "native restart and stale callback preserve Owner progress" `Quick test_startup_requeues_exact_native_call
      ; test_case "restart settlement with unproven writers keeps calls unproven" `Quick
            test_startup_settlement_with_unproven_writers_keeps_calls_unproven
      ; test_case "a call an earlier restart requeued is proven after the next restart" `Quick
            test_startup_proves_the_writers_of_a_call_an_earlier_restart_requeued
      ; test_case "an earlier requeued call stays unproven without writer evidence" `Quick
            test_startup_keeps_an_earlier_requeued_call_unproven_without_writer_evidence
      ; test_case "a call bound before restart settlement stays unproven" `Quick
            test_a_call_bound_before_settlement_stays_unproven
      ; test_case "cancel ends an operation restart settlement requeued" `Quick
            test_cancel_ends_an_operation_restart_settlement_requeued
      ; test_case "restart settlement ends an operation whose journal is unreadable" `Quick
            test_restart_settlement_ends_an_operation_whose_journal_is_unreadable
      ; test_case "a failed claim closes the inherited call and the next operation runs" `Quick
            test_a_failed_claim_closes_the_inherited_call_and_the_next_operation_runs
      ; test_case "restart settlement reports what it did" `Quick
            test_restart_settlement_reports_what_it_did
      ; test_case
            "registry start leaves a failure row for a restart-interrupted request"
            `Quick
            test_registry_start_leaves_a_failure_row_for_a_restart_interrupted_request
      ; test_case
            "registry start preserves failure when the source cannot supply a route"
            `Quick
            test_registry_start_preserves_failure_without_an_undecodable_route
      ; test_case "registry replays every failed fact and preserves earlier output" `Quick
            test_registry_replays_all_failed_facts_without_erasing_output
      ; test_case
            "registry start ends every batch member journal after a restart"
            `Quick
            test_registry_start_ends_every_batch_member_journal_after_a_restart
      ; test_case
            "startup Queued waits for runner readiness"
            `Quick
            test_startup_queued_waits_for_runner_readiness
      ] )
  ]
