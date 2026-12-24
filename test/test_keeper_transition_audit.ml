(** Negative / edge-case tests for Keeper_transition_audit.
    These cover the paths that PR #9686 added but didn't test. *)

open Alcotest

module Audit = Masc.Keeper_transition_audit
module KTF = Masc.Keeper_turn_fsm
module KSM = Keeper_state_machine
module P = Masc.Otel_metric_store

let fail = Alcotest.fail

let temp_dir () =
  let dir = Filename.temp_file "test_keeper_transition_audit_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let with_env key value f =
  let old_value = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match old_value with
      | Some old -> Unix.putenv key old
      | None -> Unix.putenv key "")
    f

let test_runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}

let ensure_test_runtime =
  let initialized = ref false in
  fun () ->
    if not !initialized then (
      let path = Filename.temp_file "keeper_transition_audit_runtime_" ".toml" in
      let oc = open_out path in
      Fun.protect
        ~finally:(fun () -> close_out_noerr oc)
        (fun () -> output_string oc test_runtime_toml);
      Fun.protect
        ~finally:(fun () ->
          try Sys.remove path with
          | Sys_error _ -> ())
        (fun () ->
          match Runtime.init_default ~config_path:path with
          | Ok () -> initialized := true
          | Error msg -> fail msg))

let keeper_meta name =
  ensure_test_runtime ();
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          (* [runtime_id] left JSON meta before 28ef484a39 closed the schema
             against unknown fields; [agent_name] is derived canonically by
             Masc_test_deps. Spelling either here failed the decoder. *)
          ("name", `String name);
          ("trace_id", `String ("trace-" ^ name));
        ])
  with
  | Ok meta -> meta
  | Error err -> fail ("meta_of_json failed: " ^ err)

let transition ?(prev_phase = KSM.Running) ?(new_phase = KSM.Paused)
    ?(selected_event = KSM.Operator_pause) () : Audit.transition_record =
  {
    Audit.events_fired = [ selected_event ];
    selected_event;
    prev_phase;
    new_phase;
    transition_outcome = Transition_applied;
    wall_clock_at_decision = 1_712_000_000.5;
  }

let transition_audit_failure_count site =
  P.metric_value_or_zero Keeper_metrics.(to_string TransitionAuditFailures)
    ~labels:[("site", site)]
    ()

let with_invalid_default_store f =
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let base_file = Filename.concat base_dir "not-a-dir" in
      let oc = open_out base_file in
      close_out oc;
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
          Masc_test_deps.with_workspace base_file f))

let read_jsonl path =
  let ic = open_in path in
  let rec loop acc =
    match input_line ic with
    | line -> loop (Yojson.Safe.from_string line :: acc)
    | exception End_of_file -> List.rev acc
  in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () -> loop [])

(* ── Helpers to exercise the JSON round-trip via store ─────────── *)

let test_recent_completed_turns_empty_store () =
  Audit.For_testing.reset_state ();
  let turns = Audit.recent_completed_turns ~keeper_name:"never-seen" ~limit:5 in
  check int "empty store returns []" 0 (List.length turns)

let test_record_and_read_multiple_turns () =
  Audit.For_testing.reset_state ();
  let keeper_name = "multi-turn-keeper" in
  for i = 1 to 3 do
    Audit.record_completed_turn ~keeper_name
      {
        Audit.turn_id = i;
        started_at = float_of_int (i * 10);
        ended_at = float_of_int (i * 10 + 5);
        outcome = Audit.Turn_failed;
        wake = None;
      }
  done;
  let turns = Audit.recent_completed_turns ~keeper_name ~limit:5 in
  check int "3 turns recorded" 3 (List.length turns);
  List.iteri
    (fun idx turn ->
      let expected_id = 3 - idx in
      check int (Printf.sprintf "turn %d id" idx) expected_id turn.Audit.turn_id)
    turns

(* [recent_completed_turns] answers from the per-keeper in-memory ring when one
   exists and falls through to [recent_completed_turns_from_store] otherwise —
   the state a keeper is in after a restart. The store branch scans one shared
   JSONL store and keeps only rows whose [keeper] field matches.

   That branch was unguarded: dropping its keeper-name comparison left the
   whole suite green, because every case here records under a single keeper and
   reads back through the ring. Clearing the rings after recording (the store
   keeps its rows) routes the read down the store branch. *)
let test_store_branch_filters_by_keeper () =
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      (* No sink path: [recent_completed_turns_from_store] returns [] when one
         is configured, which would make this test vacuous. *)
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
        Masc_test_deps.with_workspace base_dir (fun () ->
            Audit.For_testing.reset_state ();
            let record keeper_name turn_id =
              Audit.record_completed_turn
                ~keeper_name
                {
                  Audit.turn_id;
                  started_at = float_of_int (turn_id * 10);
                  ended_at = float_of_int ((turn_id * 10) + 5);
                  outcome = Audit.Turn_failed;
                  wake = Some (Audit.Woken ["tool_result_ready"]);
                }
            in
            (* Interleaved, so a reader that ignores the filter cannot pass by
               ordering luck: the other keeper's rows sit between the wanted
               ones at every position. *)
            record "keeper-a" 1;
            record "keeper-b" 2;
            record "keeper-a" 3;
            record "keeper-b" 4;
            record "keeper-a" 5;
            (* Drop the rings only; the JSONL rows written above survive. *)
            Audit.For_testing.reset_state ();
            let ids keeper_name =
              Audit.recent_completed_turns ~keeper_name ~limit:10
              |> List.map (fun turn ->
                check bool "wake survives the durable read" true
                  (turn.Audit.wake = Some (Audit.Woken ["tool_result_ready"]));
                turn.Audit.turn_id)
              |> List.sort compare
            in
            check (list int) "store branch returns only keeper-a's turns"
              [ 1; 3; 5 ] (ids "keeper-a");
            check (list int) "store branch returns only keeper-b's turns"
              [ 2; 4 ] (ids "keeper-b"))))

(* The ring branch keys by keeper name, so its filtering is structural. Pinned
   separately because the two branches answer the same question differently. *)
let test_completed_turns_are_filtered_by_keeper () =
  Audit.For_testing.reset_state ();
  let record keeper_name turn_id =
    Audit.record_completed_turn
      ~keeper_name
      {
        Audit.turn_id;
        started_at = float_of_int (turn_id * 10);
        ended_at = float_of_int ((turn_id * 10) + 5);
        outcome = Audit.Turn_failed;
        wake = None;
      }
  in
  (* Interleaved so a reader that ignores the filter cannot pass by ordering
     luck: the other keeper's rows sit between the wanted ones. *)
  record "keeper-a" 1;
  record "keeper-b" 2;
  record "keeper-a" 3;
  record "keeper-b" 4;
  record "keeper-a" 5;
  let ids keeper_name =
    Audit.recent_completed_turns ~keeper_name ~limit:10
    |> List.map (fun turn -> turn.Audit.turn_id)
  in
  check (list int) "only keeper-a's turns, newest first" [ 5; 3; 1 ] (ids "keeper-a");
  check (list int) "only keeper-b's turns, newest first" [ 4; 2 ] (ids "keeper-b")

let test_ring_capacity_limit () =
  Audit.For_testing.reset_state ();
  let keeper_name = "capacity-keeper" in
  for i = 1 to 55 do
    Audit.record_completed_turn ~keeper_name
      {
        Audit.turn_id = i;
        started_at = float_of_int i;
        ended_at = float_of_int (i + 1);
        outcome = Audit.Turn_failed;
        wake = None;
      }
  done;
  let turns = Audit.recent_completed_turns ~keeper_name ~limit:100 in
  check int "ring capacity caps at 50" 50 (List.length turns);
  (* newest should be 55, oldest in result should be 6 *)
  match turns with
  | newest :: _ -> check int "newest is 55" 55 newest.Audit.turn_id
  | [] -> fail "expected at least one turn"

let test_ring_ordering_is_newest_first () =
  Audit.For_testing.reset_state ();
  let keeper_name = "order-keeper" in
  Audit.record_completed_turn ~keeper_name
    { Audit.turn_id = 1; started_at = 1.0; ended_at = 2.0; outcome = Audit.Turn_substantive; wake = None };
  Audit.record_completed_turn ~keeper_name
    { Audit.turn_id = 2; started_at = 3.0; ended_at = 4.0; outcome = Audit.Turn_failed; wake = None };
  let turns = Audit.recent_completed_turns ~keeper_name ~limit:2 in
  check int "first is newest" 2 (List.hd turns).Audit.turn_id;
  check int "second is older" 1 (List.nth turns 1).Audit.turn_id

let test_limit_respected () =
  Audit.For_testing.reset_state ();
  let keeper_name = "limit-keeper" in
  for i = 1 to 10 do
    Audit.record_completed_turn ~keeper_name
      {
        Audit.turn_id = i;
        started_at = float_of_int i;
        ended_at = float_of_int (i + 1);
        outcome = Audit.Turn_substantive;
        wake = None;
      }
  done;
  let turns = Audit.recent_completed_turns ~keeper_name ~limit:3 in
  check int "limit respected" 3 (List.length turns);
  check int "newest within limit" 10 (List.hd turns).Audit.turn_id

let test_transition_json_preserves_observation_only () =
  let json = Audit.to_json (transition ()) in
  let open Yojson.Safe.Util in
  check string "event type" "operator_pause"
    (json |> member "event_type" |> to_string);
  check string "previous phase" "running" (json |> member "prev_phase" |> to_string);
  check string "new phase" "paused" (json |> member "new_phase" |> to_string);
  check string "outcome" "applied"
    (json |> member "transition_outcome" |> to_string);
  check int "transition JSON has only observed fields" 7
    (match json with `Assoc fields -> List.length fields | _ -> 0)

let test_runtime_trust_timeline_carries_transition_observation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let sink = Filename.concat base_dir "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let keeper_name = "runtime-trust-transition-observation" in
          let config = Masc.Workspace.default_config base_dir in
          let meta = keeper_meta keeper_name in
          Audit.record_transition ~keeper_name (transition ());
          let snapshot =
            (Masc.Keeper_runtime_trust_snapshot.observe_status ~config ~meta).trust
          in
          let open Yojson.Safe.Util in
          let event = snapshot |> member "latest_causal_event" in
          check string "latest event kind" "transition"
            (event |> member "kind" |> to_string);
          check bool "transition next action absent" true
            (event |> member "next_human_action" = `Null);
          check string "transition severity is informational" "info"
            (event |> member "severity" |> to_string);
          check bool "transition summary preserves outcome" true
            (String_util.contains_substring_ci
               (event |> member "summary" |> to_string)
               "outcome=applied")))

let test_turn_fsm_emit_transition_appends_wal_row () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let sink = Filename.concat base_dir "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          KTF.emit_transition
            ~ctx:
              { KTF.stop_signaled_before = false
              ; stop_signaled_after = false
              }
            ~keeper_name:"turn-fsm-wal-keeper"
            ~turn_id:42
            ~prev:KTF.Streaming
            KTF.Completing;
          match read_jsonl sink with
          | [ json ] ->
            let open Yojson.Safe.Util in
            check string "keeper" "turn-fsm-wal-keeper"
              (json |> member "keeper" |> to_string);
            let row = json |> member "turn_fsm_transition" in
            (match Audit.turn_fsm_transition_of_json row with
             | Error error -> fail error
             | Ok transition ->
               check int "turn_id" 42 transition.turn_fsm_turn_id;
               check string "prev_state" "streaming"
                 transition.turn_fsm_prev_state;
               check string "new_state" "completing"
                 transition.turn_fsm_new_state;
               check string "action" "StreamComplete"
                 (Audit.fsm_action_to_string transition.turn_fsm_action);
               check (option bool) "stop before" (Some false)
                 transition.turn_fsm_stop_signaled_before;
               check (option bool) "stop after" (Some false)
                 transition.turn_fsm_stop_signaled_after)
          | rows ->
            failf "expected one turn_fsm_transition row, got %d" (List.length rows)))

let test_turn_fsm_transition_decoder_is_exact () =
  let record : Audit.turn_fsm_transition_record =
    { turn_fsm_turn_id = 7
    ; turn_fsm_prev_state = "streaming"
    ; turn_fsm_new_state = "completing"
    ; turn_fsm_action = Fsm_action Turn_fsm.StreamComplete
    ; turn_fsm_stop_signaled_before = None
    ; turn_fsm_stop_signaled_after = Some false
    ; turn_fsm_wall_clock_at = 123.5
    }
  in
  let json = Audit.turn_fsm_transition_to_json record in
  (match Audit.turn_fsm_transition_of_json json with
   | Error error -> fail error
   | Ok decoded -> check bool "serializer round-trip" true (decoded = record));
  let fields =
    match json with
    | `Assoc fields -> fields
    | _ -> fail "turn_fsm_transition serializer must return an object"
  in
  let expect_error label candidate =
    match Audit.turn_fsm_transition_of_json candidate with
    | Error _ -> ()
    | Ok _ -> failf "%s unexpectedly decoded" label
  in
  expect_error "unknown field" (`Assoc (("unexpected", `Null) :: fields));
  expect_error "missing field" (`Assoc (List.remove_assoc "action" fields));
  expect_error
    "wrong optional bool type"
    (`Assoc
      (("stop_signaled_before", `String "false")
       :: List.remove_assoc "stop_signaled_before" fields));
  expect_error
    "duplicate field"
    (`Assoc (("action", `String "shadow") :: fields))

(* ── Async append queue ─────────────────────────────────────────── *)

let default_store_dir base_dir =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path:base_dir)
    "transition-audit"

(* With enqueue mode on, recording must not write the store inline (that
   inline write under shared locks is what parked 12 keepers in the
   2026-06-10 freeze); the row lands only when the drain runs. *)
let test_async_queue_defers_store_write_until_flush () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
          Masc_test_deps.with_workspace base_dir (fun () ->
                  Audit.For_testing.set_async_append_active true;
                  KTF.emit_transition
                    ~keeper_name:"async-queue-keeper"
                    ~turn_id:7
                    ~prev:KTF.Streaming
                    KTF.Completing;
                  check int "record queued, not yet flushed" 1
                    (Audit.For_testing.queued_count ());
                  check bool "store not written before flush" false
                    (Sys.file_exists (default_store_dir base_dir));
                  let written = Audit.flush_pending () in
                  check int "flush writes the queued record" 1 written;
                  check int "queue drained" 0 (Audit.For_testing.queued_count ());
                  check int "nothing dropped" 0 (Audit.For_testing.dropped_count ());
                  check bool "store materialized by flush" true
                    (Sys.file_exists (default_store_dir base_dir)))))

(* Synchronous fallback: before [start_flush_fiber] (tests, non-server
   embedders) recording appends inline, preserving previous behavior. *)
let test_sync_fallback_appends_inline () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
          Masc_test_deps.with_workspace base_dir (fun () ->
                  KTF.emit_transition
                    ~keeper_name:"sync-fallback-keeper"
                    ~turn_id:8
                    ~prev:KTF.Streaming
                    KTF.Completing;
                  check int "nothing queued in sync mode" 0
                    (Audit.For_testing.queued_count ());
                  check bool "store written inline" true
                    (Sys.file_exists (default_store_dir base_dir)))))

let with_async_default_store f =
  let base_dir = temp_dir () in
  let previous_fs = Fs_compat.get_fs_opt () in
  Fun.protect
    ~finally:(fun () ->
      Dated_jsonl.set_append_guard (fun append -> append ());
      Audit.For_testing.reset_state ();
      Fs_compat.reset_fd_cache_for_testing ();
      (match previous_fs with
       | Some fs -> Fs_compat.set_fs fs
       | None -> Fs_compat.clear_fs ());
      cleanup_dir base_dir)
    (fun () ->
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
        Masc_test_deps.with_workspace base_dir (fun () ->
          Eio_main.run (fun env ->
            Fs_compat.set_fs (Eio.Stdenv.fs env);
            Dated_jsonl.set_append_guard (fun append -> append ());
            Audit.For_testing.reset_state ();
            Audit.For_testing.set_async_append_active true;
            f env base_dir))))

let enqueue_audit_turn turn_id =
  Audit.record_completed_turn ~keeper_name:"cancelled-audit-flush"
    { Audit.turn_id
    ; started_at = float_of_int turn_id
    ; ended_at = float_of_int turn_id +. 0.5
    ; outcome = Audit.Turn_failed
    ; wake = None
    }

(* Read the real store, rather than the live ring or an Audit reader that
   would itself flush pending records before returning. *)
let persisted_audit_turn_ids base_dir =
  let location = Dated_jsonl.Store.at
      (Dated_jsonl.Store.root_of_base_path ~base_path:base_dir)
      Dated_jsonl.Store.Root.Transition_audit in
  let turn_ids = ref [] in
  Dated_jsonl.iter_all (Dated_jsonl.open_store location) (fun json ->
    let open Yojson.Safe.Util in
    let turn_id = json |> member "completed_turn" |> member "turn_id" |> to_int in
    turn_ids := turn_id :: !turn_ids);
  List.rev !turn_ids

let test_cancelled_before_flush_preserves_queue () =
  with_async_default_store (fun _env base_dir ->
    List.iter enqueue_audit_turn [ 1; 2 ];
    let append_attempts = ref 0 in
    Dated_jsonl.set_append_guard (fun append ->
      incr append_attempts;
      append ());
    let cancelled =
      try
        Eio.Cancel.sub (fun context ->
          Eio.Cancel.cancel context Exit;
          ignore (Audit.flush_pending () : int));
        false
      with Eio.Cancel.Cancelled _ -> true
    in
    check bool "cancelled caller is refused" true cancelled;
    check int "no append was attempted" 0 !append_attempts;
    check int "both records remain queued" 2 (Audit.For_testing.queued_count ());
    check (list int) "no record reached the store" []
      (persisted_audit_turn_ids base_dir);
    Dated_jsonl.set_append_guard (fun append -> append ());
    check int "fresh caller flushes the retained records" 2 (Audit.flush_pending ());
    check (list int) "retained records persist once, in order" [ 1; 2 ]
      (persisted_audit_turn_ids base_dir))

type append_barrier = Before_write | After_write

let test_cancelled_flush_preserves_suffix barrier =
  with_async_default_store (fun _env base_dir ->
    List.iter enqueue_audit_turn [ 1; 2; 3 ];
    Eio.Switch.run (fun sw ->
      let context, publish_context = Eio.Promise.create () in
      let entered, publish_entered = Eio.Promise.create () in
      let release, publish_release = Eio.Promise.create () in
      let finished, publish_finished = Eio.Promise.create () in
      let released = ref false in
      let release_first_append () =
        if not !released then (
          released := true;
          Eio.Promise.resolve publish_release ())
      in
      let first_append = ref true in
      Dated_jsonl.set_append_guard (fun append ->
        if !first_append then (
          first_append := false;
          (* Stop at a real append boundary without a scheduling delay. The
             before-write case checks that cancellation cannot interrupt the
             entered record; the after-write case checks that restoring the
             suffix never replays a record already persisted by [append]. *)
          (match barrier with Before_write -> () | After_write -> append ());
          Eio.Promise.resolve publish_entered ();
          Eio.Promise.await release;
          match barrier with Before_write -> append () | After_write -> ())
        else append ());
      Eio.Fiber.fork ~sw (fun () ->
        let cancelled =
          try
            Eio.Cancel.sub (fun cancel ->
              Eio.Promise.resolve publish_context cancel;
              ignore (Audit.flush_pending () : int));
            false
          with Eio.Cancel.Cancelled _ -> true
        in
        Eio.Promise.resolve publish_finished cancelled);
      (* An assertion failure must also release a protected append; otherwise
         Switch.run would wait for the fixture's own barrier during cleanup. *)
      Fun.protect ~finally:release_first_append (fun () ->
        let cancel = Eio.Promise.await context in
        Eio.Promise.await entered;
        (match barrier with
         | Before_write ->
           check (list int) "first record has not yet been written" []
             (persisted_audit_turn_ids base_dir)
         | After_write ->
           check (list int) "first record has already been written" [ 1 ]
             (persisted_audit_turn_ids base_dir));
        enqueue_audit_turn 4;
        check int "new arrival is queued behind the in-flight batch" 1
          (Audit.For_testing.queued_count ());
        Eio.Cancel.cancel cancel Exit;
        release_first_append ();
        check bool "cancellation propagates after the entered append" true
          (Eio.Promise.await finished);
        check (list int) "only the entered record committed" [ 1 ]
          (persisted_audit_turn_ids base_dir);
        check int "unwritten suffix and new arrival are retained" 3
          (Audit.For_testing.queued_count ());
        Dated_jsonl.set_append_guard (fun append -> append ());
        check int "resumed flush writes only the remaining records" 3
          (Audit.flush_pending ());
        check (list int) "suffix precedes new arrival without replaying the first row"
          [ 1; 2; 3; 4 ] (persisted_audit_turn_ids base_dir);
        check int "queue drained" 0 (Audit.For_testing.queued_count ());
        check int "cancellation dropped no record" 0 (Audit.For_testing.dropped_count ()))))

let test_owner_switch_release_flushes_pending_records () =
  with_async_default_store (fun env base_dir ->
    let cancelled =
      try
        Eio.Switch.run (fun sw ->
          Audit.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
          List.iter enqueue_audit_turn [ 1; 2; 3 ];
          check (list int) "records are still queued before switch cancellation" []
            (persisted_audit_turn_ids base_dir);
          Eio.Switch.fail sw Exit);
        false
      with Exit -> true
    in
    check bool "owner switch propagates its original failure" true cancelled;
    check (list int) "release flushes every queued record exactly once" [ 1; 2; 3 ]
      (persisted_audit_turn_ids base_dir);
    check int "release leaves no pending record" 0 (Audit.For_testing.queued_count ()))

(* Ordering is a documented contract — keeper_transition_audit.mli:22 promises
   "recent transitions for a keeper, newest first" — and both read paths used to
   break it. Nothing asserted order before, only List.length, which is why the
   store path could also select the OLDEST rows of its scan window and still
   pass. `keeper_runtime_trust_snapshot` reads it with ~limit:6 and
   `/api/v1/.../transitions` renders it straight to an operator. *)
let stamped ts = { (transition ()) with Audit.wall_clock_at_decision = ts }

let stamps_of_json = function
  | `List items ->
    List.filter_map
      (function
        | `Assoc fields ->
          (match List.assoc_opt "wall_clock_at_decision" fields with
           | Some (`Float ts) -> Some ts
           | Some (`Int ts) -> Some (float_of_int ts)
           | _ -> None)
        | _ -> None)
      items
  | _ -> []

let test_ring_returns_newest_first () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
          Masc_test_deps.with_workspace base_dir (fun () ->
                  let keeper_name = "ordering-ring-keeper" in
                  List.iter
                    (fun ts -> Audit.record_transition ~keeper_name (stamped ts))
                    [ 100.0; 200.0; 300.0 ];
                  (* limit < recorded, so this pins selection as well as order:
                     the oldest record must not appear at all. *)
                  match Audit.recent_transitions ~keeper_name ~limit:2 with
                  | [ first; second ] ->
                      check (float 0.001) "newest first" 300.0
                        first.Audit.wall_clock_at_decision;
                      check (float 0.001) "then the next newest" 200.0
                        second.Audit.wall_clock_at_decision
                  | other ->
                      fail
                        (Printf.sprintf "expected 2 transitions, got %d"
                           (List.length other)))))

let test_store_fallback_returns_newest_first () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
          Masc_test_deps.with_workspace base_dir (fun () ->
                  let keeper_name = "ordering-store-keeper" in
                  List.iter
                    (fun ts -> Audit.record_transition ~keeper_name (stamped ts))
                    [ 100.0; 200.0; 300.0; 400.0; 500.0 ];
                  (* Drop the in-memory ring so the JSON reader has to fall
                     through to the on-disk store, which is the path that
                     serves an operator after a restart. *)
                  Audit.For_testing.reset_state ();
                  let stamps =
                    stamps_of_json
                      (Audit.recent_transitions_json ~keeper_name ~limit:2)
                  in
                  check (list (float 0.001)) "newest two, newest first"
                    [ 500.0; 400.0 ] stamps)))

let test_default_transition_append_failure_is_observed_and_ring_retained () =
  Audit.For_testing.reset_state ();
  with_invalid_default_store (fun () ->
      let keeper_name = "default-transition-failure-keeper" in
      let before =
        transition_audit_failure_count "default_transition_append"
      in
      Audit.record_transition ~keeper_name (transition ());
      let after =
        transition_audit_failure_count "default_transition_append"
      in
      check (float 0.0001) "default transition append failure counted"
        (before +. 1.0) after;
      check int "ring still records transition" 1
        (List.length (Audit.recent_transitions ~keeper_name ~limit:5)))

let test_default_completed_append_failure_is_observed_and_ring_retained () =
  Audit.For_testing.reset_state ();
  with_invalid_default_store (fun () ->
      let keeper_name = "default-completed-failure-keeper" in
      let before =
        transition_audit_failure_count "default_completed_append"
      in
      Audit.record_completed_turn ~keeper_name
        {
          Audit.turn_id = 1;
          started_at = 1.0;
          ended_at = 2.0;
          outcome = Audit.Turn_failed;
          wake = None;
        };
      let after =
        transition_audit_failure_count "default_completed_append"
      in
      check (float 0.0001) "default completed append failure counted"
        (before +. 1.0) after;
      check int "completed turn ring still records turn" 1
        (List.length
           (Audit.recent_completed_turns ~keeper_name ~limit:5)))

let test_sink_append_failure_is_observed_and_ring_retained () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let missing_parent = Filename.concat base_dir "missing-parent" in
      let sink = Filename.concat missing_parent "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let keeper_name = "sink-failure-keeper" in
          let before = transition_audit_failure_count "sink_append" in
          Audit.record_transition ~keeper_name (transition ());
          let after = transition_audit_failure_count "sink_append" in
          check (float 0.0001) "sink append failure counted"
            (before +. 1.0) after;
          check int "ring still records transition" 1
            (List.length
               (Audit.recent_transitions ~keeper_name ~limit:5))))

let test_completed_turn_sink_failure_is_observed_and_ring_retained () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let missing_parent = Filename.concat base_dir "missing-parent" in
      let sink = Filename.concat missing_parent "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let keeper_name = "completed-sink-failure-keeper" in
          let before =
            transition_audit_failure_count "sink_completed_append"
          in
          Audit.record_completed_turn ~keeper_name
            {
              Audit.turn_id = 1;
              started_at = 1.0;
              ended_at = 2.0;
              outcome = Audit.Turn_failed;
              wake = None;
            };
          let after =
            transition_audit_failure_count "sink_completed_append"
          in
          check (float 0.0001) "completed sink append failure counted"
            (before +. 1.0) after;
          check int "completed turn ring still records turn" 1
            (List.length
               (Audit.recent_completed_turns ~keeper_name ~limit:5))))

let test_turn_fsm_sink_failure_is_observed () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let missing_parent = Filename.concat base_dir "missing-parent" in
      let sink = Filename.concat missing_parent "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let before = transition_audit_failure_count "sink_turn_fsm_append" in
          Audit.record_turn_fsm_transition
            ~keeper_name:"turn-fsm-sink-failure"
            { turn_fsm_turn_id = 1
            ; turn_fsm_prev_state = "Streaming"
            ; turn_fsm_new_state = "Completing"
            ; turn_fsm_action = Fsm_action Turn_fsm.StreamComplete
            ; turn_fsm_stop_signaled_before = None
            ; turn_fsm_stop_signaled_after = None
            ; turn_fsm_wall_clock_at = 1.0
            };
          let after = transition_audit_failure_count "sink_turn_fsm_append" in
          check (float 0.0001) "turn fsm sink append failure counted"
            (before +. 1.0) after))

let test_append_failure_observer_reraises_cancelled () =
  let raised = ref false in
  (try
     Audit.For_testing.observe_append_failure
       ~site:"unit_cancel"
       (Eio.Cancel.Cancelled (Failure "synthetic cancel"))
   with Eio.Cancel.Cancelled _ -> raised := true);
  check bool "cancel is re-raised" true !raised

(* A shutdown or operator stop is a cancelled turn; a cancellation whose cause
   is anything else stays a failure. *)
let test_raised_outcome_names_deliberate_stops () =
  let stop = Masc.Keeper_owner_signals.Stop_active_child in
  let interrupt = Masc.Keeper_registry_types.Operator_interrupt in
  let fault = Failure "owner drain fault" in
  let outcome_is name expected exn =
    check bool name true (Audit.completed_turn_outcome_of_raised exn = expected)
  in
  outcome_is "shutdown stop" Audit.Turn_cancelled (Eio.Cancel.Cancelled stop);
  outcome_is "operator interrupt" Audit.Turn_cancelled interrupt;
  outcome_is "interrupt inside a finaliser" Audit.Turn_cancelled
    (Fun.Finally_raised (Eio.Cancel.Cancelled interrupt));
  outcome_is "cancellation by a fault" Audit.Turn_failed (Eio.Cancel.Cancelled fault);
  outcome_is "plain error" Audit.Turn_failed fault;
  outcome_is "stop mixed with a fault" Audit.Turn_failed
    (Eio.Exn.Multiple [ stop, Printexc.get_callstack 0; fault, Printexc.get_callstack 0 ])

(* ── Run ───────────────────────────────────────────────────────── *)

let () =
  run "Keeper_transition_audit"
    [
      ( "recent_completed_turns",
        [
          test_case "empty store" `Quick test_recent_completed_turns_empty_store;
          test_case "record and read multiple" `Quick test_record_and_read_multiple_turns;
          test_case "completed turns are filtered by keeper" `Quick
            test_completed_turns_are_filtered_by_keeper;
          test_case "store branch filters by keeper" `Quick
            test_store_branch_filters_by_keeper;
          test_case "ring capacity limit" `Quick test_ring_capacity_limit;
          test_case "ring ordering newest first" `Quick test_ring_ordering_is_newest_first;
          test_case "limit respected" `Quick test_limit_respected;
        ] );
      ( "transition_observation",
        [
          test_case "operator pause remains an exact observation" `Quick
            test_transition_json_preserves_observation_only;
          test_case "runtime trust timeline carries observation" `Quick
            test_runtime_trust_timeline_carries_transition_observation;
          test_case "turn FSM emit appends WAL row" `Quick
            test_turn_fsm_emit_transition_appends_wal_row;
          test_case "turn FSM decoder requires the exact current shape" `Quick
            test_turn_fsm_transition_decoder_is_exact;
        ] );
      ( "async_append_queue",
        [
          test_case "enqueue defers store write until flush" `Quick
            test_async_queue_defers_store_write_until_flush;
          test_case "sync fallback appends inline" `Quick
            test_sync_fallback_appends_inline;
          test_case "cancelled caller leaves the append queue untouched" `Quick
            test_cancelled_before_flush_preserves_queue;
          test_case "cancellation before first write retains the suffix and newer arrival" `Quick
            (fun () -> test_cancelled_flush_preserves_suffix Before_write);
          test_case "cancellation after first write does not replay its committed row" `Quick
            (fun () -> test_cancelled_flush_preserves_suffix After_write);
          test_case "owner switch release flushes its pending records" `Quick
            test_owner_switch_release_flushes_pending_records;
        ] );
      ( "ordering",
        [
          test_case "ring returns the newest transitions, newest first" `Quick
            test_ring_returns_newest_first;
          test_case "store fallback returns the newest transitions, newest first"
            `Quick test_store_fallback_returns_newest_first;
        ] );
      ( "append_failures",
        [
          test_case "default transition append failure observed and ring retained" `Quick
            test_default_transition_append_failure_is_observed_and_ring_retained;
          test_case "default completed append failure observed and ring retained" `Quick
            test_default_completed_append_failure_is_observed_and_ring_retained;
          test_case "sink append failure observed and ring retained" `Quick
            test_sink_append_failure_is_observed_and_ring_retained;
          test_case "completed sink append failure observed and ring retained" `Quick
            test_completed_turn_sink_failure_is_observed_and_ring_retained;
          test_case "turn FSM sink failure observed" `Quick
            test_turn_fsm_sink_failure_is_observed;
          test_case "observer re-raises cancellation" `Quick
            test_append_failure_observer_reraises_cancelled;
        ] );
      ( "completed_turn_outcome_of_raised",
        [
          test_case "deliberate stops are cancelled, other raises failed" `Quick
            test_raised_outcome_names_deliberate_stops;
        ] );
    ]
