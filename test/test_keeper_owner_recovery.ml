open Alcotest
open Masc
open Test_keeper_owner_fixture

module Chat_operation = Keeper_owner.Chat_operation

(* A reopen closes the handle before it opens a new one, so a reopen that
   fails leaves the Owner holding a closed database. The reads that run while
   the fence is up -- a dashboard poll, a TUI refresh -- used to be what
   discovered that, and "database handle is closed" then replaced the reason
   the reopen failed. The cause has to survive its own consequence. *)
let test_a_read_under_a_failed_reopen_keeps_the_cause () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let path = Filename.temp_file "keeper-owner-reopen-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    if Sys.file_exists path then Unix.unlink path);
  let owner =
    owner_ok
      (Keeper_owner.start ~base_path:(Filename.dirname path)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
         ~now:(fun () -> 42.0)
         ~operation_runner:None
         ~keeper_name:"reopen-failure"
         ~initial_meta:(Some (make_meta "reopen-failure")))
  in
  let fenced = operation_id "kmsg-reopen-failure" in
  (* The submit whose commit fails is [Store_unavailable]: it may have
     landed. Everything after it meets the fence before touching the store,
     so it is [Store_fenced]: nothing was written (#36205). *)
  let detail_of label = function
    | Error (Keeper_owner_error.Store_unavailable detail) -> detail
    | Error error -> fail (label ^ ": wrong error: " ^ Keeper_owner_error.error_to_string error)
    | Ok _ -> fail (label ^ ": the fenced store answered")
  in
  let fence_of label = function
    | Error (Keeper_owner_error.Store_fenced detail) -> detail
    | Error error -> fail (label ^ ": wrong error: " ^ Keeper_owner_error.error_to_string error)
    | Ok _ -> fail (label ^ ": the fenced store answered")
  in
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
       Keeper_chat_operation_store.For_testing.fail_next_commit
         Keeper_chat_operation_store.For_testing.Fail_before_commit;
       ignore
         (detail_of "fencing submit"
            (Keeper_owner.submit_operation owner ~operation_id:fenced ~source:operation_source
               ~input:(operation_input "fences the store"))
          : string);
       (* The file goes while the fence is up, so the next mutation's reopen
          closes the handle and then has nothing to open. *)
       Unix.unlink path;
       let reopen_failure =
         fence_of "reopen"
           (Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-unlink")
              ~source:operation_source ~input:(operation_input "attempts the reopen"))
       in
       check bool "the reopen failure names something other than the closure" true
         (reopen_failure <> "database handle is closed");
       let read = fence_of "read" (Keeper_owner.exact_operation owner fenced) in
       check string "a read under the closed handle repeats the cause"
         reopen_failure read;
       (* The sharper half: the read must not have replaced the recorded
          fault with its own symptom. *)
       let after_read =
         fence_of "submit after read"
           (Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-read")
              ~source:operation_source ~input:(operation_input "reads the fault back"))
       in
       check string "the cause survives the read" reopen_failure after_read)
;;

let test_operation_store_failure_is_retried_at_the_next_mutation () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"operation-store-failure"
         ~initial_meta:(Some (make_meta "operation-store-failure")))
  in
  let rolled_back = operation_id "kmsg-operation-store-failure" in
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
       Keeper_chat_operation_store.For_testing.fail_next_commit
         Keeper_chat_operation_store.For_testing.Fail_before_commit;
       (match
          Keeper_owner.submit_operation
            owner
            ~operation_id:rolled_back
            ~source:operation_source
            ~input:(operation_input "must rollback")
        with
        | Error (Keeper_owner_error.Store_unavailable _) -> ()
        | Error error -> fail ("wrong operation store error: " ^ Keeper_owner_error.error_to_string error)
        | Ok _ -> fail "operation commit failure was acknowledged");
       check bool
         "pre-commit failure leaves no operation"
         true
         (Option.is_none (owner_ok (Keeper_owner.exact_operation owner rolled_back)));
       check bool "the failure is published as an unavailable store" true
         (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
       (* The store itself is healthy again -- the injected failure rolled
          back -- and no child holds the handle, so the next mutation is the
          moment the Owner reopens and proceeds. No wake is needed: none
          would come until the next keepalive start. *)
       (match
          Keeper_owner.apply_meta
            owner
            (assign_task "recovers-on-use")
        with
        | Ok _ -> ()
        | Error error ->
          fail ("metadata mutation did not recover the operation store: " ^ Keeper_owner_error.error_to_string error));
       check bool "recovery clears the unavailable flag" false
         (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
       match
         Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-recovery")
           ~source:operation_source ~input:(operation_input "admitted after recovery")
       with
       | Ok _ -> ()
       | Error error ->
         fail ("submission after recovery was refused: " ^ Keeper_owner_error.error_to_string error))
;;

let expect_store_unavailable = function
  | Error (Keeper_owner_error.Store_unavailable _) -> ()
  | Error error -> fail ("unexpected Owner error: " ^ Keeper_owner_error.error_to_string error)
  | Ok _ -> fail "unavailable store unexpectedly admitted work"
;;

(* A command the fence refuses before it touches the store wrote nothing. *)
let expect_store_fenced = function
  | Error (Keeper_owner_error.Store_fenced _) -> ()
  | Error error -> fail ("unexpected Owner error: " ^ Keeper_owner_error.error_to_string error)
  | Ok _ -> fail "fenced store unexpectedly admitted work"
;;

let inject_operation_failure owner id =
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
      Keeper_chat_operation_store.For_testing.fail_next_commit
        Keeper_chat_operation_store.For_testing.Fail_before_commit;
      Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source
        ~input:(operation_input "rolled back input")
      |> expect_store_unavailable)
;;

let test_idle_wake_recovers_store_and_answers_queued_chat () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let ready = ref false in
  let executed = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    executed := operation.Chat_operation.operation_id :: !executed;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = "answer:recovered-queue" }
  in
  let owner = owner_ok (start_owner_with_executor_ready ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_ready:(fun ~keeper_name:_ -> !ready)
    ~operation_executor:(Some execute) ~keeper_name:"recovered-queue"
    ~initial_meta:(Some (make_meta "recovered-queue")) ()) in
  let queued = operation_id "kmsg-recovery-queued" in
  let failed = operation_id "kmsg-recovery-rolled-back" in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:queued
    ~source:operation_source ~input:(operation_input "please answer")));
  inject_operation_failure owner failed;
  ready := true;
  ignore (owner_ok (Keeper_owner.wake_operation_drain owner));
  let answered = await_terminal owner queued 1_000 in
  (match answered.state with
   | Chat_operation.Succeeded {outcome_ref; _} ->
     check string "queued chat reaches its answer" "answer:recovered-queue" outcome_ref
   | _ -> fail "recovered queued chat did not succeed");
  check (list string) "only durable input executed, exactly once"
    [Chat_operation.Operation_id.to_string queued]
    (List.map Chat_operation.Operation_id.to_string !executed);
  check bool "failed submission was not replayed" true
    (Option.is_none (owner_ok (Keeper_owner.exact_operation owner failed)));
  ignore (owner_ok (Keeper_owner.wake_operation_drain owner));
  check int "healthy wake does not rerun a terminal operation" 1 (List.length !executed)
;;

let with_recovery_store ?(start = Keeper_owner.start) ~sw ~keeper_name ~runner f =
  let path = Filename.temp_file "keeper-owner-recovery-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () -> if Sys.file_exists path then Unix.unlink path);
  let owner = owner_ok (start ~sw ~base_path:(Filename.dirname path)
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces") ~now:(fun () -> 42.)
    ~operation_runner:runner ~keeper_name
    ~initial_meta:(Some (make_meta keeper_name))) in
  f owner path
;;

let test_recovery_keeps_integrity_failure_fenced () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  with_recovery_store ~sw ~keeper_name:"recovery-integrity" ~runner:None
    (fun owner path ->
      inject_operation_failure owner (operation_id "kmsg-integrity-rollback");
      let db = Sqlite3.db_open ~mode:`NO_CREATE path in
      Eio.Switch.on_release sw (fun () -> ignore (Sqlite3.db_close db : bool));
      let execute sql =
        match Sqlite3.exec db sql with
        | Sqlite3.Rc.OK -> ()
        | rc -> fail (Sqlite3.Rc.to_string rc) in
      execute "CREATE TABLE foreign_contract (value TEXT)";
      Keeper_owner.wake_operation_drain owner |> expect_store_fenced;
      execute "DROP TABLE foreign_contract";
      (* Even after the bytes have been repaired, a detected integrity failure
         needs explicit lifecycle reconciliation, not availability retry. *)
      Keeper_owner.wake_operation_drain owner |> expect_store_fenced;
      Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-integrity")
        ~source:operation_source ~input:(operation_input "must remain fenced")
      |> expect_store_fenced;
      (* The metadata store is healthy, so a metadata commit lands even while
         the operation store is fenced for integrity reconciliation (#36203).
         The two fault slots are independent: the commit does not clear the
         operation fault, and operation commands stay refused. *)
      (match
         Keeper_owner.apply_meta owner (assign_task "meta-commits-through-op-fence")
       with
       | Ok _ -> ()
       | Error error ->
         fail
           ("metadata commit was blocked by an operation integrity fault: "
            ^ Keeper_owner_error.error_to_string error));
      check bool "the operation store stays fenced after the meta commit" true
        (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
      Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-still-fenced")
        ~source:operation_source ~input:(operation_input "operation path stays fenced")
      |> expect_store_fenced)
;;

(* #36205: a client holding a request whose acceptance is unknown waits for
   the Keeper's waiting inventory to move and sends no command. The Owner
   must lift an availability fence on its own wake once the store heals and
   announce the lift, or the request stays held until a restart. *)
let test_owner_lifts_an_availability_fence_without_a_command () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let keeper_name = "self-recovery" in
  with_recovery_store ~sw ~keeper_name ~runner:None
    (fun owner path ->
      let subscriber = Printf.sprintf "owner-self-recovery-%d" (Unix.getpid ()) in
      let heard = ref 0 in
      Sse.subscribe_external ~may_read:(fun _ -> true)
        ~id:subscriber
        ~callback:(fun (event : Sse.external_event) ->
          match
            Json_util.assoc_string_opt "type" event.ext_payload,
            Json_util.assoc_string_opt "keeper_name" event.ext_payload
          with
          | Some "keeper_waiting_inventory_changed", Some name
            when String.equal name keeper_name -> incr heard
          | (Some _ | None), (Some _ | None) -> ())
        ();
      Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external subscriber);
      let away = path ^ ".away" in
      Eio.Switch.on_release sw (fun () -> if Sys.file_exists away then Unix.unlink away);
      inject_operation_failure owner (operation_id "kmsg-self-recovery-rollback");
      (* The store file is gone, so the recovery this submission runs fails
         and leaves the fence up. *)
      Unix.rename path away;
      Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-self-recovery-refused")
        ~source:operation_source ~input:(operation_input "refused while fenced")
      |> expect_store_fenced;
      check bool "the failed recovery leaves the fence up" true
        (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
      (* The store heals. No client command follows. *)
      Unix.rename away path;
      heard := 0;
      Eio.Time.sleep env#clock 0.05;
      check bool "the fence stays up until the Owner's own wake is due" true
        (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
      Eio_mock.Clock.advance clock;
      Eio.Time.with_timeout_exn env#clock 2.0 (fun () ->
        while (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable do
          Eio.Time.sleep env#clock 0.01
        done);
      check bool "the lift is announced to waiting-inventory readers" true (!heard > 0);
      ignore
        (owner_ok
           (Keeper_owner.submit_operation owner ~operation_id:(operation_id "kmsg-self-recovery-after")
              ~source:operation_source ~input:(operation_input "accepted after the lift"))))
;;

(* The Owner clears its child slot in the same mailbox turn that settles the
   child, so an empty slot is the observable end of the child even when that
   settlement was refused by a fenced store. *)
let rec await_child_slot_empty owner remaining =
  if remaining = 0
  then fail "child slot did not empty"
  else
    match Keeper_owner.turn_in_flight owner with
    | None -> ()
    | Some _ ->
      Eio.Fiber.yield ();
      await_child_slot_empty owner (remaining - 1)
;;

(* The child's effect may already be done when the store refuses its terminal
   commit, so recovery neither runs it again nor records a success it cannot
   prove. With no child in flight the Owner knows what boot knows: nothing will
   ever commit that row. The wake that reopens the store fails it as
   [Store_unavailable], or records its success when the turn had [stored] an
   answer, projects that end through the runner, and the next request is
   accepted. *)
let test_recovery_settles_an_orphaned_child_row_without_replay ~stored () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let executed = ref [] in
  let settled = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    executed := operation.Chat_operation.operation_id :: !executed;
    ignore (Eio.Promise.try_resolve resolve_started () : bool);
    Eio.Promise.await release;
    Keeper_operation_runner.Operation_succeeded {outcome_ref="external-effect-already-completed"} in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution =
    settled := (claimed_operation_id, execution) :: !settled in
  let start = Option.map (fun outcome_ref ->
    Keeper_owner.start_supervised ~on_bulkhead_fault:(fun _ exn -> raise exn)
      ~stored_answer:(fun _ ->
        Keeper_operation_runner.Answered { outcome_ref; tell_the_asker = (fun () -> Ok ()) }))
    stored in
  with_recovery_store ?start ~sw ~keeper_name:"recovery-active"
    ~runner:(Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true); execute; on_execution_settled
      ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled})
    (fun owner _path ->
      let original = operation_id "kmsg-recovery-active" in
      ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:original
        ~source:operation_source ~input:(operation_input "run once")));
      Eio.Promise.await started;
      inject_operation_failure owner (operation_id "kmsg-active-rollback");
      let active_wake = Keeper_owner.wake_operation_drain owner in
      Eio.Promise.resolve resolve_release ();
      active_wake |> expect_store_fenced;
      await_child_slot_empty owner 1_000;
      check int "the refused settlement projected nothing" 0 (List.length !settled);
      ignore (owner_ok (Keeper_owner.wake_operation_drain owner));
      check bool "the store is available again in the same wake" false
        (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
      let durable = Option.get (owner_ok (Keeper_owner.exact_operation owner original)) in
      (match stored, durable.state with
       | None, Chat_operation.Failed
           { failure = { Chat_operation.kind = Chat_operation.Store_unavailable; _ }; _ } -> ()
       | Some answered, Chat_operation.Succeeded { outcome_ref; _ } ->
         check string "the row names the turn that answered" answered outcome_ref
       | _, state -> fail ("the orphaned row ended as " ^ Chat_operation.state_to_string state));
      (match !settled with
       | [ (Some id, execution) ]
         when Chat_operation.Operation_id.equal id original
           && Some execution = Keeper_operation_runner.accepted_execution durable -> ()
       | _ -> fail "the recovered end was not projected once through the runner");
      let next = operation_id "kmsg-after-orphan" in
      ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:next
        ~source:operation_source ~input:(operation_input "new work")));
      ignore (await_terminal owner next 1_000 : Chat_operation.t);
      check (list string) "the orphaned child ran once, then only the new request"
        (List.map Chat_operation.Operation_id.to_string [next; original])
        (List.map Chat_operation.Operation_id.to_string !executed))
;;

(* The child bound a native call, ran, and reported success. Closing that call
   is the commit the outage refused, so the row is Running with the call still
   Active. A restart would resume it from its checkpoint; this process already
   ran it, so recovery closes it as an unknown effect and fails the row, and
   the call is not run a second time. *)
let test_recovery_closes_an_active_native_call_instead_of_running_it () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner_ref = ref None in
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let executed = ref [] in
  let settled = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    executed := operation.Chat_operation.operation_id :: !executed;
    let owner = Option.get !owner_ref in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "recovery-native-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "recovery native seed")
      |> Result.get_ok in
    let locator = Agent_core.Agent.execution_locator_of_yojson
      (`Assoc ["version", `Int 1; "run_id", `String "execution-run-recovery-native"]) |> Result.get_ok in
    let call = Keeper_native_call.create
      ~call_id:"019a0010-1000-7000-8000-000000000030" ~runtime_id:"native.primary"
      ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
      ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
    Keeper_owner.bind_direct_native_call owner ~operation_id:operation.operation_id
      ~execution_digest:operation.execution_digest ~observed:Keeper_native_call.No_native_call ~call
    |> owner_ok;
    ignore (Eio.Promise.try_resolve resolve_started () : bool);
    Eio.Promise.await release;
    Keeper_operation_runner.Operation_succeeded {outcome_ref="native-call-effect-already-completed"} in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution =
    settled := (claimed_operation_id, execution) :: !settled in
  with_recovery_store ~sw ~keeper_name:"recovery-native-call"
    ~runner:(Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true); execute; on_execution_settled
      ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled})
    (fun owner _path ->
      owner_ref := Some owner;
      let original = operation_id "kmsg-recovery-native-call" in
      ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:original
        ~source:operation_source ~input:(operation_input "run the native call once")));
      Eio.Promise.await started;
      inject_operation_failure owner (operation_id "kmsg-native-call-rollback");
      let active_wake = Keeper_owner.wake_operation_drain owner in
      Eio.Promise.resolve resolve_release ();
      active_wake |> expect_store_fenced;
      await_child_slot_empty owner 1_000;
      ignore (owner_ok (Keeper_owner.wake_operation_drain owner));
      let durable = Option.get (owner_ok (Keeper_owner.exact_operation owner original)) in
      (match durable.state with
       | Chat_operation.Failed
           { failure = { Chat_operation.kind = Chat_operation.Store_unavailable; _ }; _ } -> ()
       | _ -> fail "the row with an active native call did not fail as Store_unavailable");
      (match owner_ok (Keeper_owner.direct_native_call owner ~operation_id:original) with
       | Keeper_native_call.Terminal_unacknowledged
           (_, { Agent_core.Agent.recovery =
                   Agent_core.Agent.Operator_repair_required Agent_core.Agent.Effect_outcome_unknown
               ; _ }) -> ()
       | Keeper_native_call.Terminal_unacknowledged
           (_, { Agent_core.Agent.recovery = Agent_core.Agent.Retire; _ })
       | Keeper_native_call.Active _ | Keeper_native_call.No_native_call ->
         fail "the active native call was not closed as an unknown effect");
      (match !settled with
       | [ (Some id, Keeper_operation_runner.Operation_failed { kind = Chat_operation.Store_unavailable; _ }) ]
         when Chat_operation.Operation_id.equal id original -> ()
       | _ -> fail "the recovered failure was not projected once through the runner");
      let next = operation_id "kmsg-after-native-call" in
      ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:next
        ~source:operation_source ~input:(operation_input "new work")));
      ignore (await_terminal owner next 1_000 : Chat_operation.t);
      check (list string) "the native call ran once, then only the new request"
        (List.map Chat_operation.Operation_id.to_string [next; original])
        (List.map Chat_operation.Operation_id.to_string !executed))
;;

(* msx-retro-mania, 2026-09-14 16:45 KST: an operation-store fault landed while
   the autonomous lane held the turn, and the any-child recovery guard refused
   to reopen for the 25 minutes that lane ran without pause. Every meta commit
   in that window was refused as [store_unavailable] and the keeper marched to
   failing. The lane guard reopens because no Chat_operation child holds the
   handle, so both the drain and the cycle's own meta commit recover. *)
let test_availability_recovers_under_an_autonomous_child () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  with_recovery_store ~sw ~keeper_name:"recovery-autonomous" ~runner:None
    (fun owner _path ->
      let autonomous_result = Eio.Stream.create 1 in
      Eio.Fiber.fork ~sw (fun () ->
        let result =
          Keeper_owner.run_autonomous_turn owner (fun () ->
            Eio.Promise.resolve resolve_started ();
            Eio.Promise.await release)
        in
        Eio.Stream.add autonomous_result result);
      Eio.Promise.await started;
      (match Keeper_owner.turn_in_flight owner with
       | Some { lane = Keeper_turn_slot.Autonomous; _ } -> ()
       | Some _ -> fail "the fenced turn is not the autonomous lane"
       | None -> fail "the autonomous child was not in flight");
      inject_operation_failure owner (operation_id "kmsg-autonomous-rollback");
      check bool "the fault fenced the operation store" true
        (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
      (match Keeper_owner.wake_operation_drain owner with
       | Ok () -> ()
       | Error error ->
         fail
           ("availability recovery was refused under an autonomous child: "
            ^ Keeper_owner_error.error_to_string error));
      check bool "the drain reopened the store under the autonomous child" false
        (Keeper_owner.operation_projection owner).Keeper_operation_inventory.store_unavailable;
      (match
         Keeper_owner.apply_meta owner (assign_task "recovered-under-autonomous")
       with
       | Ok _ -> ()
       | Error error ->
         fail
           ("the autonomous cycle's meta commit was still fenced after recovery: "
            ^ Keeper_owner_error.error_to_string error));
      Eio.Promise.resolve resolve_release ();
      match Eio.Stream.take autonomous_result with
      | Ok (`Ran ()) -> ()
      | Ok (`Busy _) -> fail "the autonomous child reported itself busy"
      | Ok `Interrupted -> fail "nothing interrupted the autonomous child"
      | Error error -> fail (Keeper_owner_error.error_to_string error))
;;

let suites =
  [ ( "store recovery"
    , [ test_case
            "operation store failure is retried at the next mutation"
            `Quick
            test_operation_store_failure_is_retried_at_the_next_mutation
      ; test_case
            "a read under a failed reopen keeps the cause"
            `Quick
            test_a_read_under_a_failed_reopen_keeps_the_cause
      ; test_case "idle wake recovers storage and answers queued chat" `Quick
            test_idle_wake_recovers_store_and_answers_queued_chat
      ; test_case "recovery keeps integrity failures fenced" `Quick
            test_recovery_keeps_integrity_failure_fenced
      ; test_case "the Owner lifts an availability fence without a command" `Quick
            test_owner_lifts_an_availability_fence_without_a_command
      ; test_case "recovery settles an orphaned child row without replay" `Quick
            (test_recovery_settles_an_orphaned_child_row_without_replay ~stored:None)
      ; test_case "recovery keeps the answer an orphaned child row stored" `Quick
            (test_recovery_settles_an_orphaned_child_row_without_replay ~stored:(Some "recovery-trace#1"))
      ; test_case "recovery closes an active native call instead of running it" `Quick
            test_recovery_closes_an_active_native_call_instead_of_running_it
      ; test_case "availability recovers under an autonomous child" `Quick
            test_availability_recovers_under_an_autonomous_child
      ] )
  ]
