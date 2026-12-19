(** P0 keeper registry hardening tests.

    Verify typed validation errors on put/update, health-aware get, and exact
    turn-resource identity across same-name registry entry replacement. *)

open Alcotest

module KR = Masc.Keeper_registry
module KET = Masc.Keeper_tool_dispatch_runtime
module Keeper_lifecycle_admission = Masc.Keeper_lifecycle_admission
module Reservation = Masc.Keeper_lifecycle_reservation
module KSM = Keeper_state_machine
module Lane = Masc.Keeper_lane

let base_path = "/tmp/test_keeper_registry_hardening"

let registry_snapshot ~base_path keeper_name =
  match Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
  | Ok queue -> queue
  | Error detail -> fail detail
;;

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String name);
          ("trace_id", `String ("trace-" ^ name));
          ("activation_mode", `String "manual");
        ])
  with
  | Ok m -> m
  | Error e -> failwith ("make_meta failed: " ^ e)
;;

let register name =
  let meta = make_meta name in
  KR.For_testing.register ~base_path meta.name meta
;;

let health_to_string = KR.registry_entry_validation_error_to_string

let test_put_entry_rejects_meta_name_mismatch () =
  KR.For_testing.clear ();
  let entry = register "alice" in
  let corrupted = { entry with meta = { entry.meta with name = "bob" } } in
  match KR.put_entry ~base_path "alice" corrupted with
  | Ok () -> fail "put_entry accepted a meta.name mismatch"
  | Error (KR.Name_mismatch { expected; actual }) ->
    check string "expected name" "alice" expected;
    check string "actual name" "bob" actual
  | Error other -> fail ("unexpected validation error: " ^ health_to_string other)
;;

let test_update_entry_rejects_corrupted_result () =
  KR.For_testing.clear ();
  let entry = register "alice" in
  let original_base_path = entry.base_path in
  (match
     KR.update_entry ~base_path "alice" (fun e -> { e with base_path = "wrong" })
   with
   | Ok () -> fail "update_entry accepted a corrupted closure result"
   | Error (KR.Base_path_mismatch _) -> ()
   | Error other -> fail ("unexpected validation error: " ^ health_to_string other));
  match KR.get ~base_path "alice" with
  | None -> fail "original entry disappeared after rejected update"
  | Some e -> check string "original base_path preserved" original_base_path e.base_path
;;

let test_failure_observer_sees_committed_updates_outside_lock () =
  KR.For_testing.clear ();
  let captured = register "alice" in
  let observations = ref [] in
  let observed_paths = ref [] in
  let observed_changes = ref [] in
  let reentry_succeeded = ref true in
  KR.install_state_change_observer (fun ~base_path:observed_base_path change ->
    observed_paths := observed_base_path :: !observed_paths;
    observed_changes := change :: !observed_changes;
    (match KR.get ~base_path "alice" with
     | None -> observations := ("missing", None) :: !observations
     | Some entry ->
       let reason =
         match entry.last_failure_reason with
         | None -> "none"
         | Some reason -> KR.failure_reason_to_string reason
       in
       observations := (reason, entry.last_error) :: !observations);
    match KR.update_entry ~base_path "alice" (fun entry ->
      { entry with restart_count = entry.restart_count + 1 }) with
    | Ok () -> ()
    | Error _ -> reentry_succeeded := false);
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      KR.set_failure_reason ~base_path "alice" (Some (KR.Exception "boom"));
      KR.set_failure_reason ~base_path "alice" (Some (KR.Exception "boom"));
      (match KR.update_entry ~base_path "alice" (fun entry ->
         { entry with last_failure_at = Some 1.0 }) with
       | Ok () -> ()
       | Error _ -> fail "failure time update was rejected");
      (match KR.update_entry_exact captured (fun entry ->
         { entry with last_failure_at = Some 2.0 }) with
       | KR.Exact_updated -> ()
       | _ -> fail "exact failure time update was rejected");
      KR.set_last_error_entry ~base_path ~name:"alice" "detail";
      KR.set_last_error_entry ~base_path ~name:"alice" "detail";
      KR.clear_error ~base_path "alice";
      KR.set_failure_reason ~base_path "alice" None;
      check bool "observer can update the same keeper after the lock is released"
        true !reentry_succeeded;
      check (list string) "committed workspace accompanies each observation"
        [ base_path; base_path ] (List.rev !observed_paths);
      check bool "notifications identify failure reason changes" true
        (List.for_all (( = ) KR.Failure_reason_changed) !observed_changes);
      check (list (pair string (option string))) "observer reads committed values"
        [ "exception(boom)", None
        ; "none", None
        ]
        (List.rev !observations))
;;

let test_failure_observer_only_follows_successful_writes () =
  KR.For_testing.clear ();
  let captured = register "alice" in
  let calls = ref 0 in
  KR.install_state_change_observer (fun ~base_path:_ change ->
    match change with
    | KR.Failure_reason_changed -> incr calls
    | KR.Lifecycle_phase_changed | KR.Membership_changed -> ());
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      KR.set_failure_reason ~base_path "missing" (Some (KR.Exception "missing"));
      (match KR.update_entry ~base_path "alice" (fun entry ->
         { entry with base_path = "wrong"; last_failure_reason = Some (KR.Exception "invalid") }) with
       | Error (KR.Base_path_mismatch _) -> ()
       | _ -> fail "invalid update was not rejected");
      let token =
        match Reservation.acquire ~base_path ~keeper_name:"alice"
          ~purpose:Reservation.Paused_work_disposition with
        | Ok token -> token
        | Error _ -> fail "could not acquire lifecycle reservation"
      in
      Fun.protect
        ~finally:(fun () -> ignore (Reservation.release token : Reservation.release_outcome))
        (fun () ->
          KR.set_failure_reason ~base_path "alice" (Some (KR.Exception "reserved"));
          (match KR.update_entry_exact_for_lifecycle token captured (fun entry ->
             { entry with last_failure_reason = Some (KR.Exception "owned") }) with
           | KR.Exact_updated -> ()
           | _ -> fail "reservation owner could not update its entry"));
      check int "only the lifecycle owner's write notified" 1 !calls;
      ignore (register "alice");
      (match KR.update_entry_exact captured (fun entry ->
         { entry with last_failure_reason = Some (KR.Exception "stale") }) with
       | KR.Exact_update_replaced -> ()
       | _ -> fail "stale lane was not rejected");
      check int "stale lane did not notify" 1 !calls)
;;

(* A committed registry swap announces that Keeper's row when
   it added or removed the entry or moved its phase or failure. *)
let hearing_row_signals ~base_path f =
  let id = Printf.sprintf "keeper-registry-row-signals-%d-%s" (Unix.getpid ())
    (Digest.to_hex (Digest.string base_path)) in
  let heard = ref [] in
  if not (Sys.file_exists base_path) then Unix.mkdir base_path 0o755;
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Masc.Sse.external_event) ->
      match
        Json_util.assoc_string_opt "type" event.ext_payload,
        Json_util.assoc_string_opt "name" event.ext_payload
      with
      | Some kind, Some name when String.equal kind Masc.Keeper_row_broadcast.row_changed_event ->
        heard := name :: !heard
      | (Some _ | None), (Some _ | None) -> ())
    ();
  Fun.protect ~finally:(fun () -> Masc.Sse.unsubscribe_external id) (fun () ->
    f (fun () ->
      let taken = List.rev !heard in
      heard := [];
      taken))
;;

let test_registry_swaps_announce_roster_rows () =
  KR.For_testing.clear ();
  hearing_row_signals ~base_path (fun take ->
    let captured = register "alice" in
    check (list string) "a new entry is the Keeper's row" [ "alice" ] (take ());
    KR.set_failure_reason ~base_path "alice" (Some (KR.Exception "boom"));
    check (list string) "a failure is the Keeper's row" [ "alice" ] (take ());
    (match KR.update_entry ~base_path "alice" (fun entry ->
       { entry with last_failure_at = Some 1.0 }) with
     | Ok () -> ()
     | Error _ -> fail "failure time update was rejected");
    check (list string) "a failure time is the Keeper's row" [ "alice" ] (take ());
    (match KR.update_entry ~base_path "alice" (fun entry ->
       { entry with restart_count = entry.restart_count + 1 }) with
     | Ok () -> ()
     | Error _ -> fail "restart count update was rejected");
    check (list string) "a field the row does not show announces nothing" [] (take ());
    (match KR.update_entry ~base_path "alice" (fun entry ->
       { entry with base_path = "wrong"; last_failure_reason = None }) with
     | Error (KR.Base_path_mismatch _) -> ()
     | _ -> fail "invalid update was not rejected");
    check (list string) "a rejected write announces nothing" [] (take ());
    (match KR.update_entry_exact captured (fun entry ->
       { entry with last_failure_at = Some 2.0 }) with
     | KR.Exact_updated -> ()
     | _ -> fail "exact failure time update was rejected");
    check (list string) "an exact update is the Keeper's row" [ "alice" ] (take ());
    (* A registered entry starts running; pausing it moves the phase. *)
    (match KR.dispatch_event ~base_path "alice" KSM.Operator_pause with
     | Ok _ -> ()
     | Error error -> fail (KSM.transition_error_to_string error));
    check (list string) "a phase change is one signal for the Keeper's row" [ "alice" ] (take ());
    ignore (register "alice");
    check (list string) "a re-registration that moves the phase is the Keeper's row"
      [ "alice" ] (take ());
    KR.For_testing.unregister ~base_path "alice";
    check (list string) "a removed entry is the Keeper's row" [ "alice" ] (take ()))
;;

let test_failure_observer_exception_preserves_commit () =
  KR.For_testing.clear ();
  ignore (register "alice");
  KR.install_state_change_observer (fun ~base_path:_ _ -> failwith "injected observer failure");
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      KR.set_failure_reason ~base_path "alice" (Some (KR.Exception "committed"));
      match KR.get ~base_path "alice" with
      | Some { last_failure_reason = Some (KR.Exception "committed"); _ } -> ()
      | _ -> fail "observer exception lost the committed failure reason")
;;

let test_heartbeat_failure_notifies_only_when_it_changes () =
  KR.For_testing.clear ();
  let captured = register "alice" in
  check bool "heartbeat failure is recorded" true
    (KR.record_heartbeat_failure_exact captured ~consecutive:2);
  let calls = ref 0 in
  KR.install_state_change_observer (fun ~base_path:_ _ -> incr calls);
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      check bool "heartbeat failure is cleared" true
        (KR.clear_heartbeat_failure_exact captured);
      check int "clear notifies once" 1 !calls;
      check bool "clearing an absent failure still lands" true
        (KR.clear_heartbeat_failure_exact captured);
      check int "no-op clear does not notify" 1 !calls;
      KR.set_failure_reason ~base_path "alice" (Some (KR.Exception "newer"));
      check int "a turn cause notifies" 2 !calls;
      check bool "heartbeat failure is recorded beside the turn cause" true
        (KR.record_heartbeat_failure_exact captured ~consecutive:1);
      check bool "heartbeat recovery lands" true
        (KR.clear_heartbeat_failure_exact captured);
      match KR.get ~base_path "alice" with
      | Some
          { last_failure_reason = Some (KR.Exception "newer")
          ; heartbeat_failure = None
          ; _
          } -> ()
      | Some _ | None -> fail "heartbeat recovery must leave the turn cause in place")
;;

let test_membership_observer_sees_commits_outside_lock () =
  KR.For_testing.clear ();
  let observations = ref [] in
  let reentry_succeeded = ref true in
  let update_allowed = ref true in
  KR.install_state_change_observer (fun ~base_path:observed_base_path change ->
    let present = Option.is_some (KR.get ~base_path "alice") in
    observations := (observed_base_path, change, present) :: !observations;
    Reservation.with_key_lock ~base_path ~keeper_name:"alice" (fun () -> ());
    if present && !update_allowed then
      match KR.update_entry ~base_path "alice" (fun entry ->
        { entry with restart_count = entry.restart_count + 1 }) with
      | Ok () -> ()
      | Error _ -> reentry_succeeded := false);
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      let original = register "alice" in
      let replacement = register "alice" in
      (match KR.unregister_exact original with
       | KR.Exact_entry_replaced -> ()
       | _ -> fail "stale registration was not rejected");
      let restarted =
        match KR.register_restarting ~base_path "alice" replacement.meta with
        | Ok entry -> entry
        | Error _ -> fail "restart registration failed"
      in
      (match KR.unregister_exact restarted with
       | KR.Exact_unregistered -> ()
       | _ -> fail "current registration could not be removed");
      (match KR.unregister_exact restarted with
       | KR.Exact_entry_missing -> ()
       | _ -> fail "removed registration was not missing");
      let acquire () =
        match Reservation.acquire ~base_path ~keeper_name:"alice"
          ~purpose:Reservation.Keepalive_launch with
        | Ok token -> token
        | Error _ -> fail "could not acquire lifecycle reservation"
      in
      let stale = acquire () in
      ignore (Reservation.release stale : Reservation.release_outcome);
      let token = acquire () in
      update_allowed := false;
      Fun.protect
        ~finally:(fun () ->
          ignore (Reservation.release token : Reservation.release_outcome);
          update_allowed := true)
        (fun () ->
          (match KR.restore_entry_if_absent_for_lifecycle stale restarted with
           | KR.Entry_restore_lifecycle_reserved _ -> ()
           | _ -> fail "stale lifecycle owner was not rejected");
          let invalid =
            { restarted with meta = { restarted.meta with name = "wrong" } }
          in
          (match KR.restore_entry_if_absent_for_lifecycle token invalid with
           | KR.Entry_restore_invalid _ -> ()
           | _ -> fail "invalid restoration was not rejected");
          (match KR.restore_entry_if_absent_for_lifecycle token restarted with
           | KR.Entry_restored -> ()
           | _ -> fail "current lifecycle owner could not restore the entry");
          (match KR.restore_entry_if_absent_for_lifecycle token restarted with
           | KR.Entry_restore_occupied _ -> ()
           | _ -> fail "restoration over an occupied key was not rejected"));
      (match KR.unregister_exact restarted with
       | KR.Exact_unregistered -> ()
       | _ -> fail "restored registration could not be removed");
      check bool "observer can update the same keeper after registration" true
        !reentry_succeeded;
      check (list (triple string bool bool))
        "only committed installations and removal notify"
        [ base_path, true, true
        ; base_path, true, true
        ; base_path, true, true
        ; base_path, true, false
        ; base_path, true, true
        ; base_path, true, false
        ]
        (List.rev_map (fun (path, change, present) ->
           path, change = KR.Membership_changed, present) !observations))
;;

let test_unregistration_observer_cancellation_preserves_commit () =
  KR.For_testing.clear ();
  let entry = register "alice" in
  KR.install_state_change_observer (fun ~base_path:_ _ ->
    raise (Eio.Cancel.Cancelled Exit));
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      (match KR.unregister_exact entry with
       | _ -> fail "observer cancellation did not propagate"
       | exception Eio.Cancel.Cancelled Exit -> ()
       | exception exn -> fail ("unexpected exception: " ^ Printexc.to_string exn));
      check bool "removal remains committed" true
        (Option.is_none (KR.get ~base_path "alice"));
      check bool "the removed lane was stopped" true (Atomic.get entry.fiber_stop))
;;

let test_unregistration_cleanup_and_cancellation_precedence () =
  let calls = ref 0 in
  let install observer = KR.install_state_change_observer (fun ~base_path:_ _ ->
    incr calls;
    observer ()) in
  Fun.protect
    ~finally:(fun () -> KR.install_state_change_observer (fun ~base_path:_ _ -> ()))
    (fun () ->
      install ignore;
      (match KR.For_testing.finish_unregistration_cleanup ~base_path
         (fun () -> failwith "injected cleanup failure") with
       | () -> fail "cleanup failure did not propagate"
       | exception Failure message when String.equal message "injected cleanup failure" -> ()
       | exception exn -> fail ("unexpected exception: " ^ Printexc.to_string exn));
      check int "failed cleanup still notifies" 1 !calls;
      install (fun () -> raise (Eio.Cancel.Cancelled Not_found));
      (match KR.For_testing.finish_unregistration_cleanup ~base_path
         (fun () -> failwith "injected cleanup failure") with
       | () -> fail "observer cancellation did not propagate"
       | exception Eio.Cancel.Cancelled Not_found -> ()
       | exception exn -> fail ("unexpected exception: " ^ Printexc.to_string exn));
      (match KR.For_testing.finish_unregistration_cleanup ~base_path
         (fun () -> raise (Eio.Cancel.Cancelled Exit)) with
       | () -> fail "cleanup cancellation did not propagate"
       | exception Eio.Cancel.Cancelled Exit -> ()
       | exception exn -> fail ("unexpected exception: " ^ Printexc.to_string exn));
      check int "both exceptional cleanups notified" 3 !calls)
;;

let test_unregister_exact_preserves_replacement_lane () =
  KR.For_testing.clear ();
  let old_entry = register "alice" in
  let replacement = register "alice" in
  (match KR.unregister_exact old_entry with
   | KR.Exact_entry_replaced -> ()
   | KR.Exact_unregistered -> fail "stale entry removed its replacement lane"
   | KR.Exact_entry_missing -> fail "replacement lane unexpectedly missing"
   | KR.Exact_unregister_lifecycle_reserved _ ->
     fail "test did not acquire a lifecycle reservation");
  (match KR.get ~base_path "alice" with
   | Some current ->
     check bool "replacement remains registered" true (current == replacement)
   | None -> fail "replacement lane was removed");
  match KR.unregister_exact replacement with
  | KR.Exact_unregistered -> ()
  | KR.Exact_entry_missing -> fail "replacement disappeared before exact removal"
  | KR.Exact_entry_replaced -> fail "replacement identity changed unexpectedly"
  | KR.Exact_unregister_lifecycle_reserved _ ->
    fail "test did not acquire a lifecycle reservation"
;;

let test_unregister_exact_accepts_same_lane_record_update () =
  KR.For_testing.clear ();
  let observed = register "alice" in
  (match
     KR.update_entry ~base_path "alice" (fun entry ->
       { entry with last_error = Some "immutable record replacement" })
   with
   | Ok () -> ()
   | Error error -> fail (KR.registry_entry_validation_error_to_string error));
  match KR.unregister_exact observed with
  | KR.Exact_unregistered -> ()
  | KR.Exact_entry_missing -> fail "same lane disappeared before removal"
  | KR.Exact_entry_replaced -> fail "same lane record update was treated as ABA"
  | KR.Exact_unregister_lifecycle_reserved _ ->
    fail "test did not acquire a lifecycle reservation"
;;

let test_update_entry_exact_preserves_replacement_lane () =
  KR.For_testing.clear ();
  let old_entry = register "alice" in
  let replacement = register "alice" in
  (match
     KR.update_entry_exact old_entry (fun entry ->
       { entry with last_error = Some "stale lane mutation" })
   with
   | KR.Exact_update_replaced -> ()
   | KR.Exact_updated -> fail "stale exact update mutated the replacement lane"
   | KR.Exact_update_missing -> fail "replacement lane unexpectedly missing"
   | KR.Exact_update_invalid error ->
     fail (KR.registry_entry_validation_error_to_string error));
  match KR.get ~base_path "alice" with
  | Some current ->
    check bool "replacement identity preserved" true (current == replacement);
    check (option string) "replacement error field preserved" None current.last_error
  | None -> fail "replacement lane disappeared"
;;

let test_dispatch_event_exact_preserves_replacement_lane () =
  KR.For_testing.clear ();
  let old_meta = make_meta "alice" in
  let old_entry = KR.register_offline ~base_path old_meta.name old_meta in
  let replacement = KR.register_offline ~base_path old_meta.name old_meta in
  (match KR.dispatch_event_exact old_entry KSM.Fiber_started with
   | Error _ -> ()
   | Ok _ -> fail "stale exact dispatch mutated the replacement lane");
  match KR.get ~base_path "alice" with
  | Some current ->
    check bool "replacement identity preserved" true (current == replacement);
    check
      string
      "replacement remains offline"
      "offline"
      (KSM.phase_to_string current.phase)
  | None -> fail "replacement lane disappeared"
;;

let test_lane_fork_rejects_cancelling_switch () =
  Eio_main.run @@ fun _env ->
  let lane = Lane.create () in
  let run_called = Atomic.make false in
  let cleanup_calls = Atomic.make 0 in
  let fork_result = Atomic.make None in
  (try
     Eio.Switch.run @@ fun sw ->
     Eio.Switch.fail sw (Failure "synthetic parent cancellation");
     Atomic.set
       fork_result
       (Some
          (Lane.fork
             ~sw
             lane
             ~run:(fun _ -> Atomic.set run_called true)
             ~cleanup:(fun _ ->
               Atomic.incr cleanup_calls;
               Ok ())))
   with
   | Failure _ -> ()
   | exn -> raise exn);
  (match Atomic.get fork_result with
   | Some (Error (Lane.Fork_failed _)) -> ()
   | Some (Error error) -> fail (Lane.start_error_to_string error)
   | Some (Ok ()) -> fail "fork reported success on an already-cancelling switch"
   | None -> fail "fork result was not captured");
  check bool "lane body was not run" false (Atomic.get run_called);
  check int "cleanup ran exactly once" 1 (Atomic.get cleanup_calls);
  match Lane.peek_exit lane with
  | Some { outcome = Lane.Cancelled_by_parent _; _ } -> ()
  | Some _ -> fail "lane exit did not preserve parent cancellation"
  | None -> fail "lane exit promise remained unresolved"
;;

let test_dispatch_write_failure_is_rejected () =
  KR.For_testing.clear ();
  let entry = register "alice" in
  let corrupted = { entry with meta = { entry.meta with name = "bob" } } in
  KR.For_testing.unsafe_put_entry ~base_path "alice" corrupted;
  match KR.dispatch_event ~base_path "alice" KSM.Fiber_started with
  | Ok _ -> fail "dispatch accepted a transition whose registry write failed"
  | Error (KSM.Invalid_transition _ | KSM.Precondition_violation _) -> ()
  | Error other ->
    fail ("unexpected dispatch error: " ^ KSM.transition_error_to_string other)
;;

let test_get_filters_corrupted_entry () =
  KR.For_testing.clear ();
  let entry = register "alice" in
  let corrupted =
    { entry with
      meta =
        { entry.meta with
          runtime =
            { entry.meta.runtime with
              usage = { entry.meta.runtime.usage with total_turns = -1 }
            }
        }
    }
  in
  KR.For_testing.unsafe_put_entry ~base_path "alice" corrupted;
  (match KR.get ~base_path "alice" with
   | None -> ()
   | Some _ -> fail "get returned a corrupted entry");
  match KR.get_with_health ~base_path "alice" with
  | None -> fail "get_with_health returned None for an existing (corrupted) entry"
  | Some (e, KR.Required_field_missing { field }) ->
    check string "missing field" "usage.total_turns" field;
    check string "entry base_path" base_path e.base_path
  | Some (_, other) -> fail ("unexpected health: " ^ health_to_string other)
;;

let test_wakeup_running_reports_typed_outcome () =
  KR.For_testing.clear ();
  (match
     KR.wakeup_running ~intent:KR.Hitl_resolution ~base_path "missing"
   with
   | KR.Deferred_unregistered -> ()
   | KR.Signaled | KR.Deferred_not_running _ | KR.Deferred_lifecycle _ ->
     fail "missing keeper did not return Deferred_unregistered");
  let running = register "running" in
  Masc.Keeper_wake_flag.set running.fiber_wakeup false;
  (match
     KR.wakeup_running ~intent:KR.Hitl_resolution ~base_path "running"
   with
   | KR.Signaled -> check bool "running keeper is signaled" true (Masc.Keeper_wake_flag.get running.fiber_wakeup)
   | KR.Deferred_unregistered | KR.Deferred_not_running _
   | KR.Deferred_lifecycle _ ->
     fail "running keeper was not signaled");
  let offline_meta = make_meta "offline" in
  let offline = KR.register_offline ~base_path offline_meta.name offline_meta in
  Masc.Keeper_wake_flag.set offline.fiber_wakeup false;
  (match
     KR.wakeup_running ~intent:KR.Hitl_resolution ~base_path "offline"
   with
   | KR.Deferred_not_running phase ->
     check string "deferred phase is explicit" "offline" (KSM.phase_to_string phase);
     check bool "offline keeper is not signaled" false (Masc.Keeper_wake_flag.get offline.fiber_wakeup)
   | KR.Signaled | KR.Deferred_unregistered | KR.Deferred_lifecycle _ ->
     fail "offline keeper did not return Deferred_not_running")
;;

(* A turn failure leaves the phase Running while the fiber stays alive. Only a
   turn can clear the failure observation, and only a wake starts a turn, so
   refusing the wake here deadlocks the keeper permanently. Measured
   2026-08-28: one upstream 500 left a keeper refusing 181 wakes over 18
   hours. *)
let test_wakeup_reaches_failing_keeper () =
  KR.For_testing.clear ();
  let failing = register "failing" in
  KR.increment_turn_failures ~base_path "failing";
  (match KR.get ~base_path "failing" with
   | Some entry ->
     check string "a turn failure leaves the phase running" "running"
       (KSM.phase_to_string entry.phase);
     check bool "the turn failure is observed" true
       (match KR.failure_observation entry with
        | KR.Failure_observed _ -> true
        | KR.No_failure_observed -> false)
   | None -> fail "failing keeper left the registry");
  Masc.Keeper_wake_flag.set failing.fiber_wakeup false;
  match KR.wakeup_running ~intent:KR.Hitl_resolution ~base_path "failing" with
  | KR.Signaled ->
    (match KR.get ~base_path "failing" with
     | Some entry ->
       check bool "failing keeper receives the wake" true (Masc.Keeper_wake_flag.get entry.fiber_wakeup)
     | None -> fail "failing keeper left the registry")
  | KR.Deferred_not_running phase ->
    fail ("failing keeper refused the wake: " ^ KSM.phase_to_string phase)
  | KR.Deferred_unregistered | KR.Deferred_lifecycle _ ->
    fail "failing keeper did not return Signaled"
;;

let test_wakeup_running_exact_preserves_owner_lane () =
  KR.For_testing.clear ();
  let captured = register "exact-owner" in
  let peer = register "exact-peer" in
  Masc.Keeper_wake_flag.set captured.fiber_wakeup false;
  Masc.Keeper_wake_flag.set peer.fiber_wakeup false;
  (match KR.wakeup_running_exact ~intent:KR.Reactive_signal captured with
   | KR.Exact_wake_signaled -> ()
   | KR.Exact_wake_missing
   | KR.Exact_wake_replaced
   | KR.Exact_wake_not_running _
   | KR.Exact_wake_lifecycle_denied _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "current exact owner was not signaled");
  check bool "current exact owner is signaled" true (Masc.Keeper_wake_flag.get captured.fiber_wakeup);
  check bool "peer remains untouched" false (Masc.Keeper_wake_flag.get peer.fiber_wakeup);
  Masc.Keeper_wake_flag.set captured.fiber_wakeup false;
  (match
     KR.update_entry ~base_path "exact-owner" (fun entry ->
       { entry with last_error = Some "immutable record update" })
   with
   | Ok () -> ()
   | Error error -> fail (KR.registry_entry_validation_error_to_string error));
  (match KR.wakeup_running_exact ~intent:KR.Reactive_signal captured with
   | KR.Exact_wake_signaled -> ()
   | KR.Exact_wake_missing
   | KR.Exact_wake_replaced
   | KR.Exact_wake_not_running _
   | KR.Exact_wake_lifecycle_denied _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "same-lane immutable update changed exact ownership");
  check bool "same lane record update remains signalable" true
    (Masc.Keeper_wake_flag.get captured.fiber_wakeup);
  Masc.Keeper_wake_flag.set captured.fiber_wakeup false;
  let replacement = register "exact-owner" in
  Masc.Keeper_wake_flag.set replacement.fiber_wakeup false;
  Masc.Keeper_wake_flag.set peer.fiber_wakeup false;
  (match KR.wakeup_running_exact ~intent:KR.Reactive_signal captured with
   | KR.Exact_wake_replaced -> ()
   | KR.Exact_wake_signaled
   | KR.Exact_wake_missing
   | KR.Exact_wake_not_running _
   | KR.Exact_wake_lifecycle_denied _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "stale exact owner did not report replacement");
  check bool "replaced captured lane is not signaled" false
    (Masc.Keeper_wake_flag.get captured.fiber_wakeup);
  check bool "replacement lane is not signaled" false
    (Masc.Keeper_wake_flag.get replacement.fiber_wakeup);
  check bool "peer remains untouched after replacement" false
    (Masc.Keeper_wake_flag.get peer.fiber_wakeup)
;;

let test_wakeup_running_exact_reports_deferred_outcomes () =
  KR.For_testing.clear ();
  let removed = register "exact-missing" in
  KR.For_testing.clear ();
  (match KR.wakeup_running_exact ~intent:KR.Reactive_signal removed with
   | KR.Exact_wake_missing -> ()
   | KR.Exact_wake_signaled
   | KR.Exact_wake_replaced
   | KR.Exact_wake_not_running _
   | KR.Exact_wake_lifecycle_denied _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "removed exact owner did not report missing");
  let offline_meta = make_meta "exact-offline" in
  let offline = KR.register_offline ~base_path offline_meta.name offline_meta in
  (match KR.wakeup_running_exact ~intent:KR.Reactive_signal offline with
   | KR.Exact_wake_not_running phase ->
     check string "exact deferred phase" "offline" (KSM.phase_to_string phase)
   | KR.Exact_wake_signaled
   | KR.Exact_wake_missing
   | KR.Exact_wake_replaced
   | KR.Exact_wake_lifecycle_denied _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "offline exact owner did not report phase");
  let paused_meta = { (make_meta "exact-paused") with paused = true } in
  let paused = KR.For_testing.register ~base_path paused_meta.name paused_meta in
  (match KR.wakeup_running_exact ~intent:KR.Reactive_signal paused with
   | KR.Exact_wake_lifecycle_denied
       (Keeper_lifecycle_admission.Autonomous_paused _) -> ()
   | KR.Exact_wake_signaled
   | KR.Exact_wake_missing
   | KR.Exact_wake_replaced
   | KR.Exact_wake_not_running _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "paused exact owner did not report lifecycle denial")
;;

let test_wakeup_running_exact_respects_lifecycle_owner_and_replacement () =
  KR.For_testing.clear ();
  let captured = register "exact-reserved" in
  Masc.Keeper_wake_flag.set captured.fiber_wakeup false;
  let token =
    match
      Reservation.acquire
        ~base_path
        ~keeper_name:captured.name
        ~purpose:Reservation.Paused_work_disposition
    with
    | Ok token -> token
    | Error _ -> fail "exact wake test could not acquire lifecycle ownership"
  in
  let replacement =
    Fun.protect
      ~finally:(fun () -> ignore (Reservation.release token : Reservation.release_outcome))
      (fun () ->
         (match KR.wakeup_running_exact ~intent:KR.Attention_result captured with
          | KR.Exact_wake_lifecycle_reserved owner ->
            check string "reservation owner is reported"
              (Reservation.owner_id token)
              owner.owner_id
          | KR.Exact_wake_signaled
          | KR.Exact_wake_missing
          | KR.Exact_wake_replaced
          | KR.Exact_wake_not_running _
          | KR.Exact_wake_lifecycle_denied _ ->
            fail "unowned exact wake crossed lifecycle ownership");
         check bool "reserved captured lane is not signaled" false
           (Masc.Keeper_wake_flag.get captured.fiber_wakeup);
         let replacement_meta = make_meta captured.name in
         let replacement =
           match
             KR.register_offline_if_admitted_for_lifecycle
               token
               ~base_path
               captured.name
               replacement_meta
           with
           | Ok replacement -> replacement
           | Error _ -> fail "lifecycle owner could not install replacement lane"
         in
         Masc.Keeper_wake_flag.set replacement.fiber_wakeup false;
         (match KR.wakeup_running_exact ~intent:KR.Attention_result captured with
          | KR.Exact_wake_lifecycle_reserved _ -> ()
          | KR.Exact_wake_signaled
          | KR.Exact_wake_missing
          | KR.Exact_wake_replaced
          | KR.Exact_wake_not_running _
          | KR.Exact_wake_lifecycle_denied _ ->
            fail "exact wake observed an in-transaction replacement");
         check bool "in-transaction replacement is not signaled" false
           (Masc.Keeper_wake_flag.get replacement.fiber_wakeup);
         replacement)
  in
  Masc.Keeper_wake_flag.set replacement.fiber_wakeup false;
  (match KR.wakeup_running_exact ~intent:KR.Attention_result captured with
   | KR.Exact_wake_replaced -> ()
   | KR.Exact_wake_signaled
   | KR.Exact_wake_missing
   | KR.Exact_wake_not_running _
   | KR.Exact_wake_lifecycle_denied _
   | KR.Exact_wake_lifecycle_reserved _ ->
     fail "post-transaction stale wake did not report replacement");
  check bool "stale lane stays unsignaled after replacement" false
    (Masc.Keeper_wake_flag.get captured.fiber_wakeup);
  check bool "replacement lane stays unsignaled" false
    (Masc.Keeper_wake_flag.get replacement.fiber_wakeup)
;;


let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let cleanup_dir path =
  let rec rm target =
    if Sys.file_exists target
    then
      if Sys.is_directory target
      then (
        Sys.readdir target |> Array.iter (fun name -> rm (Filename.concat target name));
        Unix.rmdir target)
      else Unix.unlink target
  in
  match rm path with
  | () -> ()
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let test_registry_nested_masc_path () =
  let workspace = temp_dir "registry_nested_masc_path" in
  (* Keep the nested workspace distinct after its config suffix is resolved. *)
  let child = Filename.concat workspace "nested" in
  let config_dir = Filename.concat child ".masc" in
  let supplied_path = Filename.concat config_dir ".masc" in
  KR.For_testing.clear ();
  Fun.protect
    ~finally:(fun () -> KR.For_testing.clear (); cleanup_dir workspace)
    (fun () ->
      List.iter (fun dir -> Unix.mkdir dir 0o755) [ child; config_dir; supplied_path ];
      let name = "alice" in
      let meta = make_meta name in
      let parent = KR.register_offline ~base_path:workspace name meta in
      let nested =
        match KR.register_offline_if_admitted ~base_path:supplied_path name meta with
        | Ok entry -> entry
        | Error _ -> fail "ordinary registration rejected the nested workspace"
      in
      let check_nested label entry =
        check string "resolved nested workspace" child entry.KR.base_path;
        (match KR.get ~base_path:supplied_path name with
         | Some found -> check bool label true (found.lane == entry.lane)
         | None -> fail "registered nested Keeper missing from lookup");
        (match KR.message_sizes ~base_path:supplied_path name with
         | Some sizes -> check bool "same measurement owner" true (sizes == entry.message_sizes)
         | None -> fail "registered nested Keeper missing its measurement owner");
        check (list string) "listed only under the nested workspace" [ child ]
          (List.map (fun entry -> entry.KR.base_path) (KR.all ~base_path:supplied_path ()))
      in
      check_nested "ordinary registration is visible" nested;
      (match KR.unregister_exact nested with
       | KR.Exact_unregistered -> ()
       | _ -> fail "ordinary registration could not be removed exactly");
      check bool "lookup removed" true (Option.is_none (KR.get ~base_path:supplied_path name));
      check bool "measurement owner removed" true
        (Option.is_none (KR.message_sizes ~base_path:supplied_path name));
      let restarted =
        match KR.register_restarting ~base_path:supplied_path name meta with
        | Ok entry -> entry
        | Error _ -> fail "restart registration rejected the nested workspace"
      in
      check_nested "restart registration is visible" restarted;
      let token =
        match Reservation.acquire ~base_path:supplied_path ~keeper_name:name
            ~purpose:Reservation.Keepalive_launch with
        | Ok token -> token
        | Error _ -> fail "could not reserve the nested workspace"
      in
      Fun.protect
        ~finally:(fun () -> ignore (Reservation.release token : Reservation.release_outcome))
        (fun () ->
          (match KR.unregister_exact restarted with
           | KR.Exact_unregister_lifecycle_reserved _ -> ()
           | _ -> fail "exact removal bypassed the nested lifecycle reservation");
          (match KR.unregister_exact_for_lifecycle token restarted with
           | KR.Exact_unregistered -> ()
           | _ -> fail "reservation owner could not remove the nested entry");
          (match KR.restore_entry_if_absent_for_lifecycle token restarted with
           | KR.Entry_restored -> ()
           | _ -> fail "reservation owner could not restore the nested entry"));
      (match KR.get ~base_path:supplied_path name with
       | Some restored ->
         check_nested "restored entry is visible" restored;
         check bool "restored entry has a fresh measurement owner" true
           (restored.message_sizes != restarted.message_sizes)
       | None -> fail "restored nested Keeper missing from lookup");
      match KR.get ~base_path:workspace name with
      | Some found -> check bool "parent workspace still owns its lane" true (found.lane == parent.lane)
      | None -> fail "nested registration displaced the parent Keeper")
;;

let test_nested_keeper_directives_and_event_intake () =
  let workspace = temp_dir "registry_nested_directive" in
  Fun.protect
    ~finally:(fun () -> KR.For_testing.clear (); cleanup_dir workspace)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run @@ fun sw ->
      KR.For_testing.clear ();
      let child = Filename.concat workspace "nested" in
      let root_dir = Filename.concat child Common.masc_dirname in
      let child_input = Filename.concat root_dir Common.masc_dirname in
      List.iter (fun dir -> Unix.mkdir dir 0o700) [ child; root_dir; child_input ];
      let name = "nested-directive" in
      let meta = make_meta name in
      let install_owner ~instructions base_path =
        let config = Masc.Workspace.default_config base_path in
        (* The fixture supplies the same admission spelling as the registry
           calls. Each pool stores its metadata under its own workspace input. *)
        let config = { config with base_path } in
        (match Masc.Keeper_meta_store.replace_snapshot config { meta with instructions } with
         | Ok () -> ()
         | Error detail -> fail detail);
        match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok _ -> config
        | Error error -> fail (Masc.Keeper_owner_registry.install_error_to_string error)
      in
      let parent_config = install_owner ~instructions:"Parent Keeper" workspace in
      let child_config = install_owner ~instructions:"Child Keeper" child_input in
      let stimulus post_id : Keeper_event_queue.stimulus =
        { post_id; urgency = Normal; arrived_at = 1.0; payload = Bootstrap }
      in
      let wake ~base_path post_id =
        Masc.Keeper_keepalive.wakeup_keeper ~base_path ~stimulus:(stimulus post_id) name
      in
      let post_ids queue =
        Keeper_event_queue.to_list queue
        |> List.map (fun (item : Keeper_event_queue.stimulus) -> item.post_id)
      in
      wake ~base_path:child_input "before-registration";
      let module Streak = Masc.Keeper_turn_failure_streak_store in
      let seed_streak ~base_path count =
        match Streak.save ~base_path ~keeper_name:name count with
        | Ok () -> ()
        | Error error -> fail (Streak.error_to_string error)
      in
      let parent_streak = 4 in
      let child_streak = 1 in
      seed_streak ~base_path:workspace parent_streak;
      seed_streak ~base_path:child child_streak;
      let parent = KR.For_testing.register ~base_path:workspace name meta in
      let nested = KR.For_testing.register ~base_path:child_input name meta in
      check (list string) "nested registration reads the already durable payload"
        [ "before-registration" ] (post_ids (Atomic.get nested.event_queue));
      Masc.Keeper_wake_flag.set parent.fiber_wakeup false;
      Masc.Keeper_wake_flag.set nested.fiber_wakeup false;
      let module Signal = Masc.Keeper_working_context_signal in
      let module Memory_lane = Masc.Keeper_memory_lane in
      let observed_owner = ref None in
      Memory_lane.For_testing.reset ();
      Fun.protect
        ~finally:(fun () ->
          Signal.install (fun ~base_path:_ ~keeper_name:_ -> ());
          Memory_lane.For_testing.reset ())
        (fun () ->
          Signal.install_scoped (fun ~workspace ~keeper_name ->
            Masc.Keeper_working_context_pass.For_testing.dispatch_with_owner
              ~workspace ~keeper_name (fun meta ->
                observed_owner := Some (workspace.input_base_path, meta.instructions)));
          (* A signal sent to the same-name parent lane would be dropped
             during its purge, even with the executor using inline mode. *)
          match Memory_lane.with_librarian_purge ~base_path:workspace ~keeper_name:name
                  (fun () -> wake ~base_path:child_input "after-registration") with
          | Ok () -> ()
          | Error detail -> fail (Memory_lane.purge_cancel_error_to_string detail));
      check (option (pair string string))
        "the Working Context wake uses the child memory lane, input and owner"
        (Some (child_input, "Child Keeper")) !observed_owner;
      check bool "only child receives the live wake" true (Masc.Keeper_wake_flag.get nested.fiber_wakeup);
      check bool "child wake never signals parent" false (Masc.Keeper_wake_flag.get parent.fiber_wakeup);
      let durable ~base_path =
        match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:name with
        | Ok queue -> post_ids queue
        | Error detail -> fail detail
      in
      let nested_payloads = [ "before-registration"; "after-registration" ] |> List.sort String.compare in
      check (list string) "only child holds both durable payloads" nested_payloads
        (List.sort String.compare (durable ~base_path:child_input));
      check (list string) "child cell follows its own durable commit" nested_payloads
        (List.sort String.compare (post_ids (Atomic.get nested.event_queue)));
      check (list string) "same-name parent queue is unchanged" [] (durable ~base_path:workspace);
      Masc.Keeper_keepalive.process_directive ~base_path:child_input ~agent_name:name
        Masc.Keeper_directive.Pause;
      let observed ~base_path =
        match KR.get ~base_path name with
        | Some entry -> entry
        | None -> fail "directive target disappeared from the registry"
      in
      let child_view = observed ~base_path:child_input in
      let parent_view = observed ~base_path:workspace in
      check bool "directive commits pause to the child owner and lane" true
        (child_view.meta.paused && child_view.phase = KSM.Paused);
      check bool "parent owner and lane stay running" true
        ((not parent_view.meta.paused) && parent_view.phase = KSM.Running);
      let persisted_pause config =
        match Masc.Keeper_meta_store.read_meta config name with
        | Ok (Some meta) -> meta.paused
        | Ok None -> fail "owner metadata disappeared after pause"
        | Error detail -> fail detail
      in
      check bool "only the child metadata store commits pause" true
        (persisted_pause child_config && not (persisted_pause parent_config));
      let module Fence = Masc.Keeper_shutdown_intake_fence in
      let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
      (match Fence.begin_shutdown ~base_path:child_input ~keeper_name:name ~operation_id with
       | Reserved _ -> ()
       | Already_reserved _ -> fail "new child fence was already reserved");
      check bool "child shutdown never reserves the parent slot" true
        (Option.is_none (Fence.shutdown_operation_id ~base_path:workspace ~keeper_name:name));
      wake ~base_path:child_input "denied-by-child-shutdown";
      wake ~base_path:workspace "parent-remains-open";
      check (list string) "a fenced child receives no additional durable payload" nested_payloads
        (List.sort String.compare (durable ~base_path:child_input));
      check (list string) "parent still accepts its own payload" [ "parent-remains-open" ]
        (durable ~base_path:workspace);
      let durable_streak ~base_path =
        match Streak.load ~base_path ~keeper_name:name with
        | Ok streak -> streak
        | Error error -> fail (Streak.error_to_string error)
      in
      check int "parent registration restores its prior failure streak" parent_streak
        (KR.get_turn_failures ~base_path:workspace name);
      check int "child registration restores its prior failure streak" child_streak
        (KR.get_turn_failures ~base_path:child_input name);
      (* The same entry captured at registration sees both crashes. The second
         increment must read the latest counter for the selected lane. *)
      for count = child_streak + 1 to child_streak + 2 do
        Masc.Keeper_heartbeat_loop.record_crashed_cycle_failure
          ~record_pulse:false ~registry_entry:nested ~cause:None (Failure "nested cycle crash");
        check int "a child crash advances only the child registry streak" count
          (KR.get_turn_failures ~base_path:child_input name);
        check int "the same-name parent's registry streak is unchanged" parent_streak
          (KR.get_turn_failures ~base_path:workspace name);
        check (option int) "child crash streak reloads from the resolved child path" (Some count)
          (durable_streak ~base_path:nested.base_path);
        check (option int) "the parent's durable streak is unchanged" (Some parent_streak)
          (durable_streak ~base_path:workspace)
      done)
;;

let test_tool_usage_restore_uses_lifecycle_authority () =
  let dir = temp_dir "registry_tool_usage_restore" in
  Fun.protect
    ~finally:(fun () ->
      KR.For_testing.clear ();
      cleanup_dir dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       KR.For_testing.clear ();
       let meta = make_meta "lifecycle-restore" in
       let registered = KR.For_testing.register ~base_path:dir meta.name meta in
       let path =
         Filename.concat
           dir
           ".masc/keepers/tool_usage/lifecycle-restore.json"
       in
       Fs_compat.mkdir_p (Filename.dirname path);
       Fs_compat.save_file
         path
         (Yojson.Safe.to_string
            (`Assoc
              [ "schema_version", `Int 2
              ; "keeper", `String meta.name
              ; "flushed_at", `Float 1.0
              ; ( "tools"
                , `List
                    [ `Assoc
                        [ "tool", `String "masc_status"
                        ; "count", `Int 1
                        ; "successes", `Int 1
                        ; "deferred", `Int 0
                        ; "failures", `Int 0
                        ; "last_used_at", `Float 1.0
                        ]
                    ] )
              ])
          ^ "\n");
       let token =
         match
           Reservation.acquire
             ~base_path:dir
             ~keeper_name:meta.name
             ~purpose:Reservation.Keepalive_launch
         with
         | Ok token -> token
         | Error _ -> fail "failed to reserve Keeper launch lifecycle"
       in
       Fun.protect
         ~finally:(fun () ->
           ignore (Reservation.release token : Reservation.release_outcome))
         (fun () ->
            Masc.Keeper_registry_tool_usage_persistence.restore
              ~base_path:dir
              meta.name;
            check (list string) "name-only restore is fenced" []
              (KR.tool_usage_of ~base_path:dir meta.name |> List.map fst);
            Masc.Keeper_registry_tool_usage_persistence.restore_for_lifecycle
              token
              registered;
            check (option int) "token-qualified restore keeps exact count" (Some 1)
              (KR.tool_usage_of ~base_path:dir meta.name
               |> List.assoc_opt "masc_status"
               |> Option.map (fun entry -> entry.Keeper_types.count))))
;;

let test_reactive_wakeup_defers_offline_lane_after_queue_commit () =
  let dir = temp_dir "registry_reactive_offline_wakeup" in
  Fun.protect
    ~finally:(fun () ->
      KR.For_testing.clear ();
      cleanup_dir dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       KR.For_testing.clear ();
       let meta = make_meta "reactive-offline" in
       let entry = KR.register_offline ~base_path:dir meta.name meta in
       let stimulus : Keeper_event_queue.stimulus =
         { post_id = "reactive-offline-stimulus"
         ; urgency = Keeper_event_queue.Normal
         ; arrived_at = 1.0
         ; payload = Keeper_event_queue.Bootstrap
         }
       in
       Masc.Keeper_wake_flag.set entry.fiber_wakeup false;
       Masc.Keeper_keepalive_signal.wakeup_keeper
         ~base_path:dir
         ~stimulus
         meta.name;
       check bool "offline reactive wake flag remains clear" false
         (Masc.Keeper_wake_flag.get entry.fiber_wakeup);
       match
         registry_snapshot ~base_path:dir meta.name
         |> Keeper_event_queue.to_list
       with
       | [ { post_id; payload = Keeper_event_queue.Bootstrap; _ } ] ->
         check string "reactive stimulus remains queued" stimulus.post_id post_id
       | _ -> fail "reactive stimulus was not retained in the offline lane")
;;

let test_terminal_hook_degradation_does_not_invalidate_task_commit () =
  let dir = temp_dir "registry_terminal_hook_degradation" in
  let previous_hook = Atomic.get Workspace_hooks.task_terminal_committed_fn in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.task_terminal_committed_fn previous_hook;
      cleanup_dir dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config dir in
       ignore (Masc.Workspace.init config ~agent_name:(Some "external"));
       let transition_task task_id action =
         Masc.Workspace.transition_task_r config
           ~agent_name:"external" ~task_id ~action
           ~reason:"Exercise terminal hook delivery after an explicit cancellation"
           ~prepare_verification_request:(fun ~task ~assignee ~verification_id ~claim ->
             Masc.Verification_protocol.create_submit_request
               ~config ~task ~assignee ~verification_id ~claim)
           ()
       in
       let terminal_with hook title =
         Atomic.set Workspace_hooks.task_terminal_committed_fn hook;
         ignore
           (Workspace_task.add_task
              config
              ~title
              ~priority:2
              ~description:"");
         let task_id =
           match
             Masc.Workspace.get_tasks_raw config
             |> List.find_opt (fun (task : Masc_domain.task) ->
                  String.equal task.title title)
           with
           | Some task -> task.id
           | None -> fail "newly added hook-degradation Task was not persisted"
         in
         let transition action = transition_task task_id action in
         (match transition Masc_domain.Claim with
          | Ok _ -> ()
          | Error error -> fail (Masc_domain.masc_error_to_string error));
         (match transition Masc_domain.Start with
          | Ok _ -> ()
          | Error error -> fail (Masc_domain.masc_error_to_string error));
         (match transition Masc_domain.Cancel with
          | Ok _ ->
            (match
               Masc.Workspace.get_tasks_raw config
               |> List.find_opt (fun (task : Masc_domain.task) ->
                    String.equal task.id task_id)
             with
             | Some task
               when Masc_domain.task_status_is_terminal task.task_status ->
               ()
             | Some _ | None ->
               fail "terminal hook degradation lost terminal state")
          | Error error ->
            fail
              ("committed terminal transition was reported as failure: "
               ^ Masc_domain.masc_error_to_string error))
       in
       terminal_with
         (fun _config ~actor:_ ~task:_ ->
            Workspace_hooks.Task_terminal_delivery_degraded
              { kind = "injected"; detail = "delivery unavailable" })
         "typed delivery degradation";
       terminal_with
         (fun _config ~actor:_ ~task:_ ->
            failwith "injected hook exception")
         "hook exception";
       let projection_task = "terminal snapshot after projection error" in
       ignore (Workspace_task.add_task config ~title:projection_task ~priority:2 ~description:"");
       let task = Masc.Workspace.get_tasks_raw config
         |> List.find (fun (task : Masc_domain.task) -> String.equal task.title projection_task) in
       (match transition_task task.id Masc_domain.Claim with
        | Ok _ -> () | Error error -> fail (Masc_domain.masc_error_to_string error));
       let captured = ref [] in
       Atomic.set Workspace_hooks.task_terminal_committed_fn
         (fun _ ~actor:_ ~(task : Masc_domain.task) ->
           captured := task :: !captured;
           Workspace_hooks.Task_terminal_delivered);
       let previous_observer = Atomic.exchange Workspace_hooks.observe_task_fn
         (fun _ _ -> failwith "injected post-write observation failure") in
       let result = Fun.protect ~finally:(fun () ->
           Atomic.set Workspace_hooks.observe_task_fn previous_observer)
         (fun () -> transition_task task.id Masc_domain.Cancel) in
       check bool "an observer failure leaves the committed transition accepted" true
         (match result with Ok _ -> true | Error _ -> false);
       (match !captured with
        | [snapshot] ->
          check string "terminal notification retains committed Task despite the observer failure"
            task.id snapshot.id;
          check bool "captured Task carries the committed cancellation" true
            (match snapshot.task_status with
             | Masc_domain.Cancelled _ -> true
             | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Done _ -> false)
        | _ -> fail "committed terminal snapshot was lost or notified more than once");
       let cancellation_title = "hook cancellation" in
       ignore
         (Workspace_task.add_task
            config
            ~title:cancellation_title
            ~priority:2
            ~description:"");
       let cancellation_task =
         Masc.Workspace.get_tasks_raw config
         |> List.find (fun (task : Masc_domain.task) ->
              String.equal task.title cancellation_title)
       in
       let transition action = transition_task cancellation_task.id action in
       (match transition Masc_domain.Claim with
        | Ok _ -> ()
        | Error error -> fail (Masc_domain.masc_error_to_string error));
       (match transition Masc_domain.Start with
        | Ok _ -> ()
        | Error error -> fail (Masc_domain.masc_error_to_string error));
       Atomic.set Workspace_hooks.task_terminal_committed_fn
         (fun _config ~actor:_ ~task:_ ->
            raise
              (Eio.Cancel.Cancelled
                 (Failure "injected post-commit cancellation")));
       let cancellation_propagated =
         try
           ignore (transition Masc_domain.Cancel);
           false
         with
         | Eio.Cancel.Cancelled _ -> true
       in
       check bool "post-commit cancellation is re-raised" true cancellation_propagated;
       match
         Masc.Workspace.get_tasks_raw config
         |> List.find_opt (fun (task : Masc_domain.task) ->
              String.equal task.id cancellation_task.id)
       with
       | Some task when Masc_domain.task_status_is_terminal task.task_status -> ()
       | Some _ | None -> fail "cancellation propagation invalidated committed Task")
;;

;;

let test_tool_dispatch_preserves_exact_meta_after_replacement () =
  let dir = temp_dir "registry_exact_turn_meta" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config dir in
       let meta = make_meta "fallback-keeper" in
       (* This fixture reads through Docker, whose image CI builds before the
          suite. Declare and promote that image just as a real Keeper does. *)
       let meta =
         { meta with
           sandbox_profile = Keeper_types_profile_sandbox.Docker
         ; sandbox_image = Some "base"
         }
       in
       Masc_test_deps.write_sandbox_image_catalog ~base_path:config.base_path
         [ "base", Masc_test_deps.live_sandbox_image_tag ];
       let evidence = "exact-turn-meta-evidence" in
       (* Inside the keeper sandbox: the sandbox root is the whole read
          boundary, so the evidence file lives in the keeper playground. *)
       let playground_abs =
         Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta
       in
       ignore (Masc.Keeper_fs.ensure_dir playground_abs : string);
       let evidence_path = Filename.concat playground_abs "exact-meta.txt" in
       Out_channel.with_open_bin evidence_path (fun channel ->
         Out_channel.output_string channel evidence);
       let ctx_work =
         Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"test"
       in
       let _original_entry =
         KR.For_testing.register ~base_path:config.base_path meta.name meta
       in
       Fun.protect
         ~finally:(fun () -> KR.For_testing.unregister ~base_path:config.base_path meta.name)
         (fun () ->
            let provider_reads = Atomic.make 0 in
            let provider () =
              Atomic.incr provider_reads;
              Masc.Keeper_publication_recovery_availability.Non_runtime
            in
            let exact_resources =
              match
                Masc.Keeper_publication_recovery_scope.resolve_turn_resources
                  ~provider
                  ~base_path:config.base_path
                  ~keeper_name:meta.name
              with
              | Ok resources -> resources
              | Error failure ->
                fail
                  (Masc.Keeper_publication_recovery_scope.failure_to_string
                     failure)
            in
            let replacement_meta =
              { meta with mention_targets = [ "replacement-marker" ] }
            in
            let replacement =
              KR.For_testing.register
                ~base_path:config.base_path
                replacement_meta.name
                replacement_meta
            in
            (match KR.get_with_health ~base_path:config.base_path meta.name with
             | Some (current, KR.Healthy) ->
               check bool "healthy replacement installed" true (current == replacement)
             | Some (_, health) ->
               fail
                 ("replacement is unhealthy: "
                  ^ KR.registry_entry_validation_error_to_string health)
             | None -> fail "replacement entry not found");
            let result =
              KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
                ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
                ~config
                ~meta:exact_resources.entry.meta
                ~publication_recovery:exact_resources.publication_recovery
                ~ctx_work
                ~name:"Read"
                ~input:(`Assoc [ ("file_path", `String evidence_path) ])
                ()
            in
            (match result.disposition with
             | Tool_result.Completed () -> ()
             | Tool_result.Deferred () ->
               failf
                 "exact admitted meta dispatch was unexpectedly deferred: %s"
                 result.raw_output
             | Tool_result.Failed failure_class ->
               failf
                 "exact admitted meta dispatch failed (%s): %s"
                 (Tool_result.tool_failure_class_to_string failure_class)
                 result.raw_output);
            let content =
              Yojson.Safe.from_string result.raw_output
              |> Yojson.Safe.Util.member "content"
              |> Yojson.Safe.Util.to_string
            in
            check
              string
              "dispatch uses exact admitted meta, not same-name replacement meta"
              evidence
              content;
            check int "read path never reads recovery provider" 0
              (Atomic.get provider_reads)))
;;

(* --- Sizes owner (RFC finished-turn-result-plans-are-computed-once D1) -- *)

module Memo = Masc.Keeper_message_measurement_memo

(* A message built afresh for every walk, as a run that decoded its
   checkpoint again asks it. *)
let sized_message () : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role = Agent_core.Types.User
  ; content = [ Agent_core.Types.Text (Bytes.to_string (Bytes.of_string "finished")) ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* The history encoder, counting the messages it really encodes. Its
   tables charge [budget]. *)
let counting_sizes_encoder budget =
  let encoded = ref 0 in
  let encoder =
    Memo.encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes (fun () ->
      let measure = Masc.Keeper_context_core.message_measurer () in
      fun message ->
        incr encoded;
        measure message)
  in
  encoder, encoded
;;

let sizes_owner name =
  match KR.message_sizes ~base_path name with
  | Some owner -> owner
  | None -> fail (name ^ " has no sizes owner")
;;

let walk_sizes owner encoder =
  ignore (Memo.measurer (Some owner) encoder (sized_message ()) : int)
;;

let unbounded_sizes_budget () = Memo.budget ~max_bytes:max_int
let sized_charge () = Memo.entry_heap_bytes (sized_message ())

let test_unregistration_releases_the_sizes_owner () =
  KR.For_testing.clear ();
  ignore (register "alice" : KR.registry_entry);
  let owner = sizes_owner "alice" in
  let budget = unbounded_sizes_budget () in
  let encoder, encoded = counting_sizes_encoder budget in
  walk_sizes owner encoder;
  walk_sizes owner encoder;
  check int "kept while registered" 1 !encoded;
  check int "reserved while registered" (sized_charge ()) (Memo.reserved_bytes budget);
  KR.For_testing.unregister ~base_path "alice";
  check bool "no owner once unregistered" true
    (Option.is_none (KR.message_sizes ~base_path "alice"));
  check int "the reservation is returned" 0 (Memo.reserved_bytes budget);
  walk_sizes owner encoder;
  walk_sizes owner encoder;
  check int "the released owner keeps nothing" 3 !encoded
;;

let test_replacement_releases_the_replaced_sizes_owner () =
  KR.For_testing.clear ();
  ignore (register "alice" : KR.registry_entry);
  let replaced = sizes_owner "alice" in
  let budget = unbounded_sizes_budget () in
  let encoder, encoded = counting_sizes_encoder budget in
  walk_sizes replaced encoder;
  ignore (register "alice" : KR.registry_entry);
  let current = sizes_owner "alice" in
  check bool "the new registration has its own owner" true (current != replaced);
  check int "the replaced reservation is returned" 0 (Memo.reserved_bytes budget);
  walk_sizes replaced encoder;
  check int "the replaced owner keeps nothing" 2 !encoded;
  walk_sizes current encoder;
  walk_sizes current encoder;
  check int "the new owner keeps what it measured" 3 !encoded;
  check int "and reserves it" (sized_charge ()) (Memo.reserved_bytes budget)
;;

let test_restart_registration_releases_the_replaced_sizes_owner () =
  KR.For_testing.clear ();
  let first = register "alice" in
  let replaced = sizes_owner "alice" in
  let budget = unbounded_sizes_budget () in
  let encoder, encoded = counting_sizes_encoder budget in
  walk_sizes replaced encoder;
  (match KR.register_restarting ~base_path "alice" first.meta with
   | Ok (_ : KR.registry_entry) -> ()
   | Error _ -> fail "restart registration failed");
  check bool "the restart has its own owner" true (sizes_owner "alice" != replaced);
  check int "the replaced reservation is returned" 0 (Memo.reserved_bytes budget);
  walk_sizes replaced encoder;
  check int "the replaced owner keeps nothing" 2 !encoded
;;

let test_update_keeps_the_sizes_owner () =
  KR.For_testing.clear ();
  ignore (register "alice" : KR.registry_entry);
  let owner = sizes_owner "alice" in
  let budget = unbounded_sizes_budget () in
  let encoder, encoded = counting_sizes_encoder budget in
  walk_sizes owner encoder;
  (match
     KR.update_entry ~base_path "alice" (fun entry ->
       { entry with last_failure_reason = Some (KR.Exception "updated") })
   with
   | Ok () -> ()
   | Error error -> fail (health_to_string error));
  check bool "the update keeps the owner" true (sizes_owner "alice" == owner);
  walk_sizes owner encoder;
  check int "and what it kept" 1 !encoded;
  check int "and its reservation" (sized_charge ()) (Memo.reserved_bytes budget)
;;

let test_restore_gives_a_new_sizes_owner () =
  KR.For_testing.clear ();
  let entry = register "alice" in
  let removed = sizes_owner "alice" in
  (match KR.unregister_exact entry with
   | KR.Exact_unregistered -> ()
   | _ -> fail "the registration could not be removed");
  let token =
    match
      Reservation.acquire ~base_path ~keeper_name:"alice"
        ~purpose:Reservation.Keepalive_launch
    with
    | Ok token -> token
    | Error _ -> fail "could not acquire lifecycle reservation"
  in
  Fun.protect
    ~finally:(fun () -> ignore (Reservation.release token : Reservation.release_outcome))
    (fun () ->
      match KR.restore_entry_if_absent_for_lifecycle token entry with
      | KR.Entry_restored -> ()
      | _ -> fail "the entry could not be restored");
  let restored = sizes_owner "alice" in
  check bool "the restored entry has a new owner" true (restored != removed);
  let encoder, encoded = counting_sizes_encoder (unbounded_sizes_budget ()) in
  walk_sizes restored encoder;
  walk_sizes restored encoder;
  check int "and keeps what it measured" 1 !encoded
;;

let test_clear_releases_the_sizes_owners () =
  KR.For_testing.clear ();
  ignore (register "alice" : KR.registry_entry);
  let owner = sizes_owner "alice" in
  let budget = unbounded_sizes_budget () in
  let encoder, encoded = counting_sizes_encoder budget in
  walk_sizes owner encoder;
  KR.For_testing.clear ();
  check int "the reservation is returned" 0 (Memo.reserved_bytes budget);
  walk_sizes owner encoder;
  check int "the cleared owner keeps nothing" 2 !encoded
;;

let test_a_refused_name_has_no_sizes_owner () =
  KR.For_testing.clear ();
  check bool "a name holding the key separator" true
    (Option.is_none (KR.message_sizes ~base_path "alice\x1fbob"))
;;

(* The registry reading of [Heap_roots] does not reach a size table, which
   walks change under the table's lock. *)
let test_the_registry_heap_root_leaves_the_size_tables_out () =
  KR.For_testing.clear ();
  ignore (register "alice" : KR.registry_entry);
  let registry_words () = KR.heap_root Obj.reachable_words in
  let before = registry_words () in
  let encoder, encoded = counting_sizes_encoder (unbounded_sizes_budget ()) in
  walk_sizes (sizes_owner "alice") encoder;
  check int "a size was kept" 1 !encoded;
  check int "the registry reading is unchanged" before (registry_words ())
;;

let () =
  run
    "keeper_registry_hardening"
    [ ( "workspace_identity"
      , [ test_case "nested .masc path keeps one registry identity" `Quick
            test_registry_nested_masc_path
        ; test_case "nested Keeper owns its wake, directive and shutdown intake" `Quick
            test_nested_keeper_directives_and_event_intake ] )
    ; ( "put_entry"
      , [ test_case "rejects meta name mismatch" `Quick test_put_entry_rejects_meta_name_mismatch ]
      )
    ; ( "update_entry"
      , [ test_case
            "rejects corrupted closure result and preserves original"
            `Quick
            test_update_entry_rejects_corrupted_result
        ; test_case
            "exact update preserves replacement lane"
            `Quick
            test_update_entry_exact_preserves_replacement_lane
        ] )
    ; ( "failure_observer"
      , [ test_case "reads committed writes outside the lock" `Quick
            test_failure_observer_sees_committed_updates_outside_lock
        ; test_case "notifies only for successful writes" `Quick
            test_failure_observer_only_follows_successful_writes
        ; test_case "observer exception preserves commit" `Quick
            test_failure_observer_exception_preserves_commit
        ; test_case "registry swaps announce roster rows" `Quick
            test_registry_swaps_announce_roster_rows
        ; test_case "heartbeat failure notifies only when it changes" `Quick
            test_heartbeat_failure_notifies_only_when_it_changes
        ] )
    ; ( "unregister_exact"
      , [ test_case
            "stale entry preserves replacement lane"
            `Quick
            test_unregister_exact_preserves_replacement_lane
        ; test_case
            "same lane immutable update remains removable"
            `Quick
            test_unregister_exact_accepts_same_lane_record_update
        ] )
    ; ( "membership_observer"
      , [ test_case "sees committed membership outside the lock" `Quick
            test_membership_observer_sees_commits_outside_lock
        ; test_case "unregistration keeps observer cancellation unchanged" `Quick
            test_unregistration_observer_cancellation_preserves_commit
        ; test_case "unregistration keeps cleanup and cancellation precedence" `Quick
            test_unregistration_cleanup_and_cancellation_precedence
        ] )
    ; ( "dispatch_event"
      , [ test_case
            "rejects a transition when the validated write fails"
            `Quick
            test_dispatch_write_failure_is_rejected
        ; test_case
            "exact dispatch preserves replacement lane"
            `Quick
            test_dispatch_event_exact_preserves_replacement_lane
        ] )
    ; ( "keeper_lane"
      , [ test_case
            "rejects fork on an already-cancelling switch"
            `Quick
            test_lane_fork_rejects_cancelling_switch
        ] )
    ; ( "tool_usage_restore"
      , [ test_case
            "uses exact lifecycle authority"
            `Quick
            test_tool_usage_restore_uses_lifecycle_authority
        ] )
    ; ( "get_with_health"
      , [ test_case "get filters corrupted entry" `Quick test_get_filters_corrupted_entry ] )
    ; ( "wakeup"
      , [ test_case
            "reports signaled and deferred outcomes"
            `Quick
            test_wakeup_running_reports_typed_outcome
        ; test_case
            "a failing keeper still receives the wake"
            `Quick
            test_wakeup_reaches_failing_keeper
        ; test_case
            "exact wake signals only the captured owner lane"
            `Quick
            test_wakeup_running_exact_preserves_owner_lane
        ; test_case
            "exact wake reports missing, phase, and lifecycle outcomes"
            `Quick
            test_wakeup_running_exact_reports_deferred_outcomes
        ; test_case
            "exact wake serializes lifecycle ownership and replacement"
            `Quick
            test_wakeup_running_exact_respects_lifecycle_owner_and_replacement
        ] )
    ; ( "wakeup_callers"
      , [ test_case
            "reactive stimulus persists while offline wake is deferred"
            `Quick
            test_reactive_wakeup_defers_offline_lane_after_queue_commit
        ; test_case
            "terminal hook degradation preserves committed Task outcome"
            `Quick
            test_terminal_hook_degradation_does_not_invalidate_task_commit
        ] )
    ; ( "tool_dispatch_exact_resources"
      , [ test_case "preserves exact meta after healthy entry replacement" `Quick
            test_tool_dispatch_preserves_exact_meta_after_replacement
        ] )
    ; ( "message_sizes"
      , [ test_case "unregistration releases the owner" `Quick
            test_unregistration_releases_the_sizes_owner
        ; test_case "replacement releases the replaced owner" `Quick
            test_replacement_releases_the_replaced_sizes_owner
        ; test_case "a restart registration releases the replaced owner" `Quick
            test_restart_registration_releases_the_replaced_sizes_owner
        ; test_case "an update keeps the owner" `Quick test_update_keeps_the_sizes_owner
        ; test_case "a restored entry gets a new owner" `Quick
            test_restore_gives_a_new_sizes_owner
        ; test_case "clear releases the owners" `Quick test_clear_releases_the_sizes_owners
        ; test_case "a refused name has no owner" `Quick test_a_refused_name_has_no_sizes_owner
        ; test_case "the registry heap root leaves the size tables out" `Quick
            test_the_registry_heap_root_leaves_the_size_tables_out
        ] )
    ]
;;
