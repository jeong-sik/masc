open Alcotest
open Schedule_domain
open Schedule_runner
open Schedule_service

(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

let temp_dir () =
  let path = Filename.temp_file "schedule_runner_test" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path
;;

let rm_rf dir =
  try Fs_compat.remove_tree dir with
  | _ -> ()
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> rm_rf dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  f config
;;

let human ?display_name id = { id; kind = Human_operator; display_name }

let payload_json text =
  `Assoc
    [ "kind", `String "consumer.note"
    ; "body", `Assoc [ "text", `String text ]
    ]
;;

let create_ok
  ?(schedule_id = "sched-1")
  ?recurrence
  config
  =
  match
    create config ~runner_tick_sec ~now:100.0 ~schedule_id ~requested_at:100.0
      ~requested_by:(human "requester") ~scheduled_by:(human "scheduler")
      ~due_at:200.0 ~payload:(payload_json "wake me") ~source:Operator_request
      ?recurrence ()
  with
  | Ok request -> request
  | Error err -> fail (service_error_to_string err)
;;

(* These cases are about what a tick emits and dispatches, not about how long
   a finished schedule is kept, so they pass the library's own window. *)
let tick_ok ?consumer ?clock ?(pending_settlements = []) config ~now =
  match
    tick ?consumer ?clock config ~pending_settlements ~now
      ~retention_days:Schedule_store.terminal_schedule_retention_days
  with
  | Ok result -> result
  | Error err -> fail (tick_failure_to_string err)
;;

let check_kind label expected actual =
  check string label (signal_kind_to_string expected) (signal_kind_to_string actual)
;;

let check_dispatch_status label expected actual =
  check string label (dispatch_status_to_string expected) (dispatch_status_to_string actual)
;;

let test_occurrence_id schedule_id =
  Schedule_occurrence_id.make
    ~schedule_instance_id:("instance-" ^ schedule_id)
    ~schedule_id
    ~due_at:200.0
    ~payload_digest:"test-payload"
;;

let read_recent_signal_rows config n =
  Dated_jsonl.read_recent
    (Schedule_runner.signal_store config)
    n
;;

let json_field key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

let json_string key json =
  match json_field key json with
  | Some (`String value) -> value
  | Some other -> failf "field %s expected string, got %s" key (Yojson.Safe.to_string other)
  | None -> failf "missing string field %s" key
;;

let json_int key json =
  match json_field key json with
  | Some (`Int value) -> value
  | Some other -> failf "field %s expected int, got %s" key (Yojson.Safe.to_string other)
  | None -> failf "missing int field %s" key
;;

let json_float key json =
  match json_field key json with
  | Some (`Float value) -> value
  | Some (`Int value) -> float_of_int value
  | Some other -> failf "field %s expected float, got %s" key (Yojson.Safe.to_string other)
  | None -> failf "missing float field %s" key
;;

let replace_json_field key value = function
  | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
  | json -> json
;;

let accepting_consumer
      ?(accept = Ok ())
      ?dispatch_result
      ?accepted_detail
      calls
  =
  { accepts = (fun _request -> accept)
  ; dispatch =
      (fun _config ~now:_ _signal request ~commit_acceptance ->
        calls := request.schedule_id :: !calls;
        match dispatch_result with
        | Some result -> result
        | None ->
          let detail =
            Option.value
              ~default:(`Assoc [ "ok", `Bool true ])
              accepted_detail
          in
          Result.map
            (fun acceptance_commit ->
               Work_accepted { detail; acceptance_commit })
            (commit_acceptance detail))
  ; defer_wake = (fun _config ~now:_ ~occurrence_id:_ _request -> None)
  ; may_have_begun = (fun _config _request -> false)
  }
;;

let accepted_detail = `Assoc [ "queued", `Bool true ]

let test_tick_emits_due_candidate_once () =
  with_workspace
  @@ fun config ->
  let request = create_ok ~schedule_id:"read-1" config in
  let before_due = tick_ok config ~now:199.0 in
  check int "no early signal" 0 (List.length before_due.emitted);
  let due = tick_ok config ~now:201.0 in
  check int "one signal" 1 (List.length due.emitted);
  check int "one status transition" 1 due.due_changed;
  check int "one-shot not rescheduled" 0 due.rescheduled;
  let signal = List.hd due.emitted in
  check_kind "kind" Due_candidate signal.kind;
  check string "schedule id" request.schedule_id signal.schedule_id;
  check string "payload digest"
    (Schedule_domain.payload_digest request.payload)
    signal.payload_digest;
  let repeated = tick_ok config ~now:202.0 in
  check int "dedupe repeated tick" 0 (List.length repeated.emitted);
  check int "durable signal count" 1
    (List.length (read_recent_signal_rows config 10))
;;

(* The seen-key list changes only when a tick emits a signal or drops a key
   no tick can produce again. A tick that does neither must leave the file
   alone. The list is stored compact here, so a
   rewrite, which pretty-prints, would change its bytes. *)
let test_tick_without_a_new_signal_leaves_the_seen_keys_file_alone () =
  with_workspace
  @@ fun config ->
  let _request = create_ok ~schedule_id:"quiet-1" config in
  let due = tick_ok config ~now:201.0 in
  check int "the due tick emits" 1 (List.length due.emitted);
  let seen_path =
    Filename.concat (Filename.dirname (signals_dir config)) "signal_keys.json"
  in
  if not (Sys.file_exists seen_path)
  then failf "the emitting tick left no seen-key file at %s" seen_path;
  let compact = Yojson.Safe.to_string (Yojson.Safe.from_file seen_path) in
  Out_channel.with_open_bin seen_path (fun channel -> output_string channel compact);
  let repeated = tick_ok config ~now:202.0 in
  check int "the repeated tick emits nothing" 0 (List.length repeated.emitted);
  check
    string
    "the seen-key file keeps the bytes it had"
    compact
    (In_channel.with_open_bin seen_path In_channel.input_all)
;;

let busy_worker_polls = 50
let busy_worker_poll_interval_s = 0.01

(* The tick below finds the ledger and the seen-key file unchanged, so the only
   work it has is judging the keys. It hands that to the pool: while the pool's
   one worker is busy, the tick waits for it. *)
let test_a_tick_judges_the_seen_keys_on_the_pool () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> rm_rf dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  ignore (create_ok ~schedule_id:"quiet-1" config);
  ignore (tick_ok config ~now:201.0);
  ignore (tick_ok config ~now:202.0);
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some previous -> Domain_pool_ref.set previous)
  @@ fun () ->
  Domain_pool_ref.set pool;
  let occupied, occupied_u = Eio.Promise.create () in
  let release, release_u = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Eio.Promise.resolve occupied_u ();
      Eio.Promise.await release));
  Eio.Promise.await occupied;
  let ticked = ref None in
  let came_back_before_release = ref false in
  let clock = Eio.Stdenv.clock env in
  Eio.Fiber.both
    (fun () -> ticked := Some (tick_ok config ~now:203.0))
    (fun () ->
      let rec wait polls =
        if polls > 0 && Option.is_none !ticked
        then (
          Eio.Time.sleep clock busy_worker_poll_interval_s;
          wait (polls - 1))
      in
      wait busy_worker_polls;
      came_back_before_release := Option.is_some !ticked;
      Eio.Promise.resolve release_u ());
  check bool "the tick waits for the busy worker" false !came_back_before_release;
  match !ticked with
  | Some result -> check int "and emits nothing" 0 (List.length result.emitted)
  | None -> fail "the tick never finished"
;;

let seen_keys_path config =
  Filename.concat (Filename.dirname (signals_dir config)) "signal_keys.json"
;;

let read_seen_keys config =
  match Yojson.Safe.from_file (seen_keys_path config) with
  | `List rows ->
    List.map
      (function
        | `String key -> key
        | other -> failf "seen key is not a string: %s" (Yojson.Safe.to_string other))
      rows
  | other -> failf "seen-key file is not a list: %s" (Yojson.Safe.to_string other)
;;

let occurrence_key (request : schedule_request) ~due_at =
  Schedule_occurrence_id.make
    ~schedule_instance_id:request.schedule_instance_id
    ~schedule_id:request.schedule_id
    ~due_at
    ~payload_digest:(Schedule_domain.payload_digest request.payload)
  |> Schedule_occurrence_id.to_string
;;

(* A forgotten schedule is gone from the ledger, and a schedule created under
   the same id later gets a fresh instance id, so no tick can produce its key
   again. The tick that forgets it drops the key. *)
let test_tick_prunes_the_key_of_a_forgotten_schedule () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request = create_ok ~schedule_id:"forgotten-1" config in
  let due = tick_ok config ~now:201.0 ~consumer:(accepting_consumer calls) in
  check int "the due tick emits" 1 (List.length due.emitted);
  check
    Alcotest.(list string)
    "the emitted occurrence is recorded seen"
    [ occurrence_key request ~due_at:200.0 ]
    (read_seen_keys config);
  (* The ledger stamps its own writes with the wall clock, and a pass whose
     [now] is behind that stamp forgets nothing, so this pass runs later. *)
  let later = Unix.gettimeofday () +. 3600.0 in
  let forgetting =
    match tick config ~pending_settlements:[] ~now:later ~consumer:(accepting_consumer calls) ~retention_days:0 with
    | Ok result -> result
    | Error err -> fail (tick_failure_to_string err)
  in
  check int "the forgetting tick emits nothing" 0 (List.length forgetting.emitted);
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> ()
   | Some _ -> fail "the finished schedule was not forgotten");
  check
    Alcotest.(list string)
    "the forgotten schedule's key is pruned"
    []
    (read_seen_keys config)
;;

(* A recurring schedule's next due time is always after the [now] that
   advanced it, and the emitted occurrence was due at or before that [now],
   so the schedule never returns to an occurrence it left. Its old key is
   dropped; a tick that then neither emits nor prunes writes nothing. *)
let test_tick_prunes_the_key_of_an_occurrence_the_schedule_moved_past () =
  with_workspace
  @@ fun config ->
  let request =
    create_ok ~schedule_id:"moved-1" ~recurrence:(Interval { interval_sec = 60 }) config
  in
  let first = tick_ok config ~now:201.0 in
  check int "the first occurrence emits" 1 (List.length first.emitted);
  check
    Alcotest.(list string)
    "the first occurrence is recorded seen"
    [ occurrence_key request ~due_at:200.0 ]
    (read_seen_keys config);
  let between = tick_ok config ~now:259.0 in
  check int "nothing is due between occurrences" 0 (List.length between.emitted);
  check
    Alcotest.(list string)
    "the key of the occurrence left behind is pruned"
    []
    (read_seen_keys config);
  let compact = Yojson.Safe.to_string (Yojson.Safe.from_file (seen_keys_path config)) in
  Out_channel.with_open_bin (seen_keys_path config) (fun channel ->
    output_string channel compact);
  let idle = tick_ok config ~now:259.5 in
  check int "the idle tick emits nothing" 0 (List.length idle.emitted);
  check
    string
    "a tick that neither emits nor prunes leaves the file's bytes alone"
    compact
    (In_channel.with_open_bin (seen_keys_path config) In_channel.input_all);
  let second = tick_ok config ~now:260.0 in
  check int "the next occurrence emits" 1 (List.length second.emitted);
  check
    Alcotest.(list string)
    "only the current occurrence is recorded seen"
    [ occurrence_key request ~due_at:260.0 ]
    (read_seen_keys config);
  check int "two durable signals" 2 (List.length (read_recent_signal_rows config 10))
;;

(* A retried occurrence keeps its identity and stays due, so it is still the
   schedule's current occurrence: the prune keeps its key even on a tick that
   drops another schedule's key, and the retry is not emitted a second time. *)
let test_tick_prune_keeps_a_key_the_schedule_can_still_produce () =
  with_workspace
  @@ fun config ->
  let retry_request = create_ok ~schedule_id:"retry-keep-1" config in
  let moving_request =
    create_ok ~schedule_id:"moving-1" ~recurrence:(Interval { interval_sec = 60 }) config
  in
  let consumer : Schedule_runner.consumer =
    { accepts = (fun _request -> Ok ())
    ; dispatch =
        (fun _config ~now:_ _signal request ~commit_acceptance ->
           if String.equal request.schedule_id retry_request.schedule_id
           then Error (Retryable_dispatch_failure "queue storage unavailable")
           else
             Result.map
               (fun acceptance_commit ->
                  Work_accepted { detail = accepted_detail; acceptance_commit })
               (commit_acceptance accepted_detail))
    ; defer_wake = (fun _config ~now:_ ~occurrence_id:_ _request -> None)
    ; may_have_begun = (fun _config _request -> false)
    }
  in
  let retry_key = occurrence_key retry_request ~due_at:200.0 in
  let first = tick_ok config ~now:201.0 ~consumer in
  check int "both schedules emit" 2 (List.length first.emitted);
  check
    Alcotest.(list string)
    "both occurrences are recorded seen"
    (List.sort String.compare [ retry_key; occurrence_key moving_request ~due_at:200.0 ])
    (List.sort String.compare (read_seen_keys config));
  let second = tick_ok config ~now:202.0 ~consumer in
  check int "the retried occurrence is not emitted again" 0 (List.length second.emitted);
  check int "the retried occurrence is dispatched again" 1 (List.length second.dispatches);
  check
    Alcotest.(list string)
    "the moved-past key is pruned and the retried key is kept"
    [ retry_key ]
    (read_seen_keys config);
  let third = tick_ok config ~now:203.0 ~consumer in
  check int "the retry after the prune is still not emitted" 0 (List.length third.emitted);
  check int "two durable signals" 2 (List.length (read_recent_signal_rows config 10))
;;

(* The cancellation arrives between the signal's row and its seen key: the
   append guard cancels the tick as soon as the append has returned. *)
let test_a_tick_cancelled_after_a_row_still_records_its_key () =
  with_workspace
  @@ fun config ->
  let (_ : schedule_request) = create_ok config in
  let cancelled_after_a_row = ref false in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
    (fun () ->
       match
         Eio.Cancel.sub (fun cc ->
           Dated_jsonl.set_append_guard (fun append ->
             append ();
             cancelled_after_a_row := true;
             Eio.Cancel.cancel cc Exit);
           ignore (tick_ok config ~now:201.0 : tick_result))
       with
       | () | (exception Eio.Cancel.Cancelled Exit) -> ());
  check bool "the tick was cancelled after its row" true !cancelled_after_a_row;
  check int "one row was written" 1 (List.length (read_recent_signal_rows config 10));
  check int "the row's occurrence is recorded seen" 1 (List.length (read_seen_keys config));
  let later = tick_ok config ~now:202.0 in
  check int "the next tick emits nothing" 0 (List.length later.emitted);
  check int "the occurrence has one row" 1 (List.length (read_recent_signal_rows config 10))
;;

(* #26686 item 1: a primary that exists but will not parse must not
   permanently block dispatch. [write_seen] always commits a [.last-good]
   mirror alongside the primary, so corrupting only the primary recovers
   from that mirror instead of failing every future tick — the previous
   version returned [Error] straight from [read_seen] and stayed there
   forever, because nothing could write a fresh file over the broken one. *)
let test_tick_recovers_seen_keys_from_last_good_mirror_when_primary_is_corrupt () =
  with_workspace
  @@ fun config ->
  let _first = create_ok ~schedule_id:"corrupt-1" config in
  let first_due = tick_ok config ~now:201.0 in
  check int "first tick emits" 1 (List.length first_due.emitted);
  let seen_path =
    Filename.concat (Filename.dirname (signals_dir config)) "signal_keys.json"
  in
  let recovery_path = seen_path ^ ".last-good" in
  if not (Sys.file_exists recovery_path)
  then failf "expected a .last-good mirror at %s after the first tick" recovery_path;
  (* Corrupt only the primary; the mirror stays intact. *)
  Out_channel.with_open_bin seen_path (fun channel -> output_string channel "{not json");
  let _second = create_ok ~schedule_id:"corrupt-2" config in
  let second_due =
    tick config ~pending_settlements:[] ~now:301.0
      ~retention_days:Schedule_store.terminal_schedule_retention_days
  in
  (match second_due with
   | Error err ->
     failf "tick did not recover from the corrupt primary: %s"
       (tick_failure_to_string err)
   | Ok result ->
     check int "recovered tick emits only the new occurrence" 1
       (List.length result.emitted);
     let signal = List.hd result.emitted in
     check string
       "recovered tick emits the new schedule, not a re-fire of the first"
       "corrupt-2" signal.schedule_id);
  (* The primary heals itself because this tick emitted a signal, so
     [write_seen] ran and rewrote it with valid bytes. *)
  match Yojson.Safe.from_file seen_path with
  | `List _ -> ()
  | _ -> fail "primary did not heal into a parseable JSON list after recovery"
;;

(* #26686 item 2: a write that cannot commit must not be reported as a
   successful, empty tick. [write_json] (used before this fix) folds a write
   failure into [Log.Misc.warn] and returns [unit], so the caller had no way
   to know the seen-key commit was lost; [write_seen] now returns that
   result and [append_new_signals] binds it, so the tick itself fails
   instead of silently telling the scheduler this occurrence is durably
   recorded when it is not. *)
let test_tick_reports_failure_when_the_seen_keys_write_cannot_commit () =
  with_workspace
  @@ fun config ->
  let _first = create_ok ~schedule_id:"readonly-1" config in
  let first_due = tick_ok config ~now:201.0 in
  check int "first tick emits" 1 (List.length first_due.emitted);
  let seen_dir = Filename.dirname (signals_dir config) in
  Unix.chmod seen_dir 0o555;
  Fun.protect
    ~finally:(fun () -> Unix.chmod seen_dir 0o755)
    (fun () ->
       let _second = create_ok ~schedule_id:"readonly-2" config in
       let result =
         tick config ~pending_settlements:[] ~now:301.0
           ~retention_days:Schedule_store.terminal_schedule_retention_days
       in
       match result with
       | Error _ -> ()
       | Ok tick_result ->
         failf
           "expected the tick to report the seen-key write failure instead \
            of succeeding with %d emitted signal(s)"
           (List.length tick_result.emitted))
;;

let check_replacement_after_candidate_snapshot ~accepted =
  with_workspace @@ fun config ->
  let original = create_ok ~schedule_id:"replaced-during-admission" config in
  let replacement =
    match Schedule_domain.create_request
        ~schedule_id:original.schedule_id ~requested_by:original.requested_by
        ~scheduled_by:original.scheduled_by ~requested_at:original.requested_at
        ~due_at:original.due_at ~payload:(payload_json "replacement work")
        ~source:original.source () with
    | Ok request -> request
    | Error detail -> fail detail
  in
  let calls = ref [] in
  let baseline = accepting_consumer calls in
  let version_after_replacement = ref None in
  let accepts (_ : Schedule_domain.schedule_request) =
    (match Schedule_store.update_request config
        ~authority:Schedule_store.Operator_authority ~now:201.0 ~runner_tick_sec replacement with
     | Ok _ -> ()
     | Error error -> fail (Schedule_store.store_error_to_string error));
    (* The replacement is genuinely Due before the old snapshot proceeds.
       A public-ID-only writer would now act on the wrong definition. *)
    (match Schedule_store.refresh_due config ~now:201.0
        ~retention_days:Schedule_store.terminal_schedule_retention_days with
     | Ok (state, _) -> version_after_replacement := Some state.version
     | Error error -> fail (Schedule_store.store_error_to_string error));
    if accepted then Ok () else Error "the observed payload is unsupported"
  in
  let first = tick_ok config ~now:201.0 ~consumer:{ baseline with accepts } in
  check int "the old snapshot gets one dispatch decision" 1 (List.length first.dispatches);
  check (list string) "stale snapshot cannot invoke a consumer" [] !calls;
  let state = Schedule_store.read_state config in
  check (option int) "stale admission has no additional schedule mutation"
    !version_after_replacement (Some state.version);
  let current = match Schedule_store.get_schedule config ~schedule_id:original.schedule_id with
    | Some request -> request
    | None -> fail "replacement disappeared"
  in
  check string "replacement instance is preserved" replacement.schedule_instance_id
    current.schedule_instance_id;
  check bool "replacement remains due" true (current.status = Due);
  check int "stale acceptance/rejection creates no wake for the replacement" 0
    (List.length (Schedule_store.wakes_for_schedule_instance state
       ~schedule_instance_id:replacement.schedule_instance_id ~schedule_id:original.schedule_id));
  let second = tick_ok config ~now:202.0 ~consumer:baseline in
  check int "a fresh snapshot dispatches the replacement" 1 (List.length second.dispatches);
  check (list string) "the consumer runs only once on fresh admission"
    [original.schedule_id] !calls;
  match Schedule_store.last_wake_for_schedule_instance (Schedule_store.read_state config)
      ~schedule_instance_id:replacement.schedule_instance_id ~schedule_id:original.schedule_id with
  | Some wake ->
    check bool "replacement delivery completes" true (wake.status = Wake_succeeded);
    check string "receipt belongs to the replacement payload"
      (Schedule_domain.payload_digest replacement.payload) wake.payload_digest
  | None -> fail "replacement delivery receipt is absent"
;;

let test_tick_does_not_start_a_replaced_candidate () =
  check_replacement_after_candidate_snapshot ~accepted:true
;;

let test_tick_does_not_reject_a_replaced_candidate () =
  check_replacement_after_candidate_snapshot ~accepted:false
;;

let test_tick_dispatches_due_candidate_to_success () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request = create_ok ~schedule_id:"dispatch-1" config in
  let result =
    tick_ok config ~now:201.0 ~consumer:(accepting_consumer calls)
  in
  check int "one dispatch" 1 (List.length result.dispatches);
  check_dispatch_status "dispatch status" Dispatch_succeeded
    (List.hd result.dispatches).status;
  (match result.emitted, result.dispatches with
   | [ signal ], [ dispatch ] ->
     check bool "dispatch keeps exact occurrence identity" true
       (String.equal
          (Schedule_occurrence_id.to_string signal.occurrence_id)
          (Schedule_occurrence_id.to_string dispatch.occurrence_id))
   | _ -> fail "expected one emitted and dispatched occurrence");
  check Alcotest.(list string) "consumer called" [ request.schedule_id ] !calls;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing after dispatch"
   | Some stored ->
     check string "stored succeeded" "succeeded"
       (schedule_status_to_string stored.status));
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing wake record"
   | Some wake ->
     check string "wake status" "succeeded"
       (Schedule_domain.wake_status_to_string wake.status);
     (match wake.detail with
      | Some (`Assoc fields) ->
        (match List.assoc_opt "ok" fields with
         | Some (`Bool true) -> ()
         | _ -> fail "wake detail missing ok=true")
      | _ -> fail "wake detail missing"))
;;

let test_tick_completes_wake_on_durable_acceptance () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request = create_ok ~schedule_id:"dispatch-accepted-1" config in
  let detail = `Assoc [ "kind", `String "consumer.work_accepted" ] in
  let result =
    tick_ok config ~now:201.0
      ~consumer:
        (accepting_consumer
           ~accepted_detail:detail
           calls)
  in
  check_dispatch_status "dispatch itself succeeded" Dispatch_succeeded
    (List.hd result.dispatches).status;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "accepted schedule missing"
   | Some stored ->
     check string "one-shot wake is complete" "succeeded"
       (schedule_status_to_string stored.status));
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "accepted wake missing"
   | Some wake ->
     check string "wake delivery succeeded" "succeeded"
       (Schedule_domain.wake_status_to_string wake.status);
     check bool "wake receipt has finish time" true
       (Option.is_some wake.finished_at));
  (match Schedule_store.recover_running_on_startup config ~now:202.0 with
   | Ok (_, recovered) ->
     check int "restart does not duplicate durably accepted work" 0 recovered
   | Error err -> fail (Schedule_store.store_error_to_string err))
;;

let test_tick_marks_unsupported_candidate_failed () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request = create_ok ~schedule_id:"unsupported-1" config in
  let result =
    tick_ok config ~now:201.0
      ~consumer:(accepting_consumer ~accept:(Error "unsupported") calls)
  in
  check int "one dispatch decision" 1 (List.length result.dispatches);
  check_dispatch_status "unsupported" Dispatch_unsupported
    (List.hd result.dispatches).status;
  check Alcotest.(list string) "consumer not called" [] !calls;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing after unsupported"
   | Some stored ->
     check string "stored failed" "failed" (schedule_status_to_string stored.status));
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing unsupported wake"
   | Some wake ->
     check string "unsupported wake status" "failed"
       (Schedule_domain.wake_status_to_string wake.status);
     check (option string) "unsupported wake error" (Some "unsupported")
       wake.error);
  let repeated =
    tick_ok config ~now:202.0
      ~consumer:(accepting_consumer ~accept:(Error "unsupported") calls)
  in
  check int "unsupported does not dispatch repeatedly" 0
    (List.length repeated.dispatches)
;;

let test_tick_reschedules_recurring_candidate_after_signal () =
  with_workspace
  @@ fun config ->
  let request =
    create_ok ~schedule_id:"loop-1"
      ~recurrence:(Interval { interval_sec = 60 })
      config
  in
  let due = tick_ok config ~now:201.0 in
  check int "first signal" 1 (List.length due.emitted);
  check int "first reschedule" 1 due.rescheduled;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing after first tick"
   | Some stored ->
     check string "first status" "scheduled"
       (schedule_status_to_string stored.status);
     check (float 0.001) "first next due" 260.0 stored.due_at);
  let before_next_due = tick_ok config ~now:259.0 in
  check int "no early repeat" 0 (List.length before_next_due.emitted);
  check int "no early reschedule" 0 before_next_due.rescheduled;
  let second_due = tick_ok config ~now:260.0 in
  check int "second signal" 1 (List.length second_due.emitted);
  check int "second reschedule" 1 second_due.rescheduled;
  check int "two durable signals" 2
    (List.length (read_recent_signal_rows config 10))
;;

let test_tick_dispatches_recurring_candidate_to_next_due () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request =
    create_ok ~schedule_id:"loop-dispatch-1"
      ~recurrence:(Interval { interval_sec = 60 })
      config
  in
  let result =
    tick_ok config ~now:201.0 ~consumer:(accepting_consumer calls)
  in
  check int "one dispatch" 1 (List.length result.dispatches);
  check int "consumer mode does not separately reschedule" 0 result.rescheduled;
  check Alcotest.(list string) "consumer called" [ request.schedule_id ] !calls;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing after recurring dispatch"
   | Some stored ->
     check string "stored scheduled" "scheduled"
       (schedule_status_to_string stored.status);
     check (float 0.001) "next due" 260.0 stored.due_at);
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing recurring wake"
   | Some wake ->
     check string "recurring wake status" "succeeded"
       (Schedule_domain.wake_status_to_string wake.status);
     check (float 0.001) "recurring wake due" 200.0 wake.due_at)
;;

(* The tick's [now] and the wake's stamps are two different readings. A
   runner that stamps wakes with [now] writes a zero-length attempt for every
   dispatch, however long the consumer took; a runner that anchored recurrence
   on the wall clock would drift the next occurrence by the dispatch cost. *)
let test_tick_stamps_wakes_from_clock_and_anchors_recurrence_on_now () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let accepted =
    create_ok ~schedule_id:"clock-accepted"
      ~recurrence:(Interval { interval_sec = 60 })
      config
  in
  (* Each clock reading is later than the last; the tick itself stays at 201. *)
  let readings = ref 0 in
  let clock () =
    incr readings;
    300.0 +. (float_of_int !readings *. 0.5)
  in
  let result =
    tick_ok config ~now:201.0 ~clock ~consumer:(accepting_consumer calls)
  in
  check int "one dispatch" 1 (List.length result.dispatches);
  (* #38411: the tick reads the clock once when it has decided what to hold,
     before any dispatch, and each attempt reads it to start and to finish. *)
  check int "clock read for the hold decision, then to start and to finish" 3
    !readings;
  check (float 0.001) "the hold decision is its own reading, before the dispatch"
    300.5 result.held_at;
  (match Schedule_store.get_schedule config ~schedule_id:accepted.schedule_id with
   | None -> fail "schedule missing after dispatch"
   | Some stored ->
     check (float 0.001) "next occurrence anchored on the tick, not the clock"
       260.0 stored.due_at);
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:accepted.schedule_instance_id
       ~schedule_id:accepted.schedule_id
   with
   | None -> fail "missing wake record"
   | Some wake ->
     check (float 0.001) "wake started when the attempt began" 301.0 wake.started_at;
     check (option (float 0.001)) "wake finished when the acceptance landed"
       (Some 301.5) wake.finished_at);
  (* A terminal rejection and a retryable failure stamp their failed wake the
     same way: the clock, not the tick. *)
  let rejected =
    create_ok ~schedule_id:"clock-rejected" config
  in
  let rejecting =
    accepting_consumer
      ~dispatch_result:(Error (Terminal_dispatch_rejection "no"))
      (ref [])
  in
  readings := 0;
  let _ = tick_ok config ~now:201.0 ~clock ~consumer:rejecting in
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:rejected.schedule_instance_id
       ~schedule_id:rejected.schedule_id
   with
   | None -> fail "missing rejected wake record"
   | Some wake ->
     check string "rejected wake failed" "failed"
       (Schedule_domain.wake_status_to_string wake.status);
     check (float 0.001) "rejected wake started from the clock" 301.0 wake.started_at;
     check (option (float 0.001)) "rejected wake finished from the clock"
       (Some 301.5) wake.finished_at);
  let retried =
    create_ok ~schedule_id:"clock-retried" config
  in
  let retrying =
    accepting_consumer
      ~dispatch_result:(Error (Retryable_dispatch_failure "later"))
      (ref [])
  in
  readings := 0;
  let _ = tick_ok config ~now:201.0 ~clock ~consumer:retrying in
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:retried.schedule_instance_id
       ~schedule_id:retried.schedule_id
   with
   | None -> fail "missing retried wake record"
   | Some wake ->
     check string "retried wake failed" "failed"
       (Schedule_domain.wake_status_to_string wake.status);
     check (float 0.001) "retried wake started from the clock" 301.0 wake.started_at;
     check (option (float 0.001)) "retried wake finished from the clock"
       (Some 301.5) wake.finished_at);
  check int "retry reads the clock for the hold decision, then to start and to finish"
    3 !readings;
  (match Schedule_store.get_schedule config ~schedule_id:retried.schedule_id with
   | None -> fail "retried schedule missing"
   | Some stored ->
     check string "retried schedule back to due" "due"
       (schedule_status_to_string stored.status));
  (* A payload the consumer refuses never starts: one clock reading stamps
     both ends of the attempt, and the tick time appears on neither. *)
  let refused =
    create_ok ~schedule_id:"clock-refused" config
  in
  let refusing = accepting_consumer ~accept:(Error "unsupported kind") (ref []) in
  readings := 0;
  let refused_tick = tick_ok config ~now:201.0 ~clock ~consumer:refusing in
  (* Per attempt, not per tick. This tick carries more than the schedule just
     created: the retried one three assertions above is back to due, so it is
     a candidate here too and the refusing consumer turns both away. Counting
     the tick's readings against a literal 1 asserted that only one schedule
     was ever due, which is a fact about the fixtures rather than about the
     clock. *)
  check int "a refused payload reads the clock once per attempt, after the hold decision"
    (1 + List.length refused_tick.dispatches) !readings;
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:refused.schedule_instance_id
       ~schedule_id:refused.schedule_id
   with
   | None -> fail "missing refused wake record"
   | Some wake ->
     check (float 0.001) "refused wake started from the clock" 301.0 wake.started_at;
     check (option (float 0.001)) "refused wake finished at the same instant"
       (Some 301.0) wake.finished_at)
;;

let test_tick_dispatches_every_recurring_occurrence () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request =
    create_ok ~schedule_id:"loop-dispatch-every-occurrence"
      ~recurrence:(Interval { interval_sec = 60 })
      config
  in
  let first =
    tick_ok config ~now:201.0 ~consumer:(accepting_consumer calls)
  in
  check int "first dispatch" 1 (List.length first.dispatches);
  check Alcotest.(list string) "first consumer call" [ request.schedule_id ] !calls;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing after first dispatch"
   | Some stored ->
     check string "stored scheduled after first dispatch" "scheduled"
       (schedule_status_to_string stored.status);
     check (float 0.001) "second due_at" 260.0 stored.due_at);
  let second =
    tick_ok config ~now:260.0 ~consumer:(accepting_consumer calls)
  in
  check int "second dispatch" 1 (List.length second.dispatches);
  check Alcotest.(list string) "second consumer call"
    [ request.schedule_id; request.schedule_id ]
    !calls
;;

(* An interval shorter than the runner tick fires once per tick, not once per
   interval (#38176): [next_due_after] skips the seconds the runner did not
   look at. Such a row can only exist when it was stored under a shorter tick
   (create and modify refuse it now); it still loads, and this is how often it
   fires. Four ticks, the production default spacing apart, emit four
   occurrences, not one per second as the interval declares. *)
let test_sub_tick_interval_fires_once_per_tick () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request =
    create_ok ~schedule_id:"sub-tick-interval"
      ~recurrence:(Interval { interval_sec = 1 })
      config
  in
  let production_tick_spacing = 15.0 in
  let ticks = 4 in
  let emitted =
    List.init ticks (fun index ->
      let now = request.due_at +. (float_of_int index *. production_tick_spacing) in
      let result = tick_ok config ~now ~consumer:(accepting_consumer calls) in
      check int (Printf.sprintf "tick %d dispatches once" index) 1
        (List.length result.dispatches);
      List.length result.emitted)
  in
  check int "one occurrence per tick" ticks (List.fold_left ( + ) 0 emitted);
  check int "one consumer call per tick" ticks (List.length !calls)
;;

let test_tick_marks_terminal_dispatch_rejection_failed () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request = create_ok ~schedule_id:"dispatch-fail-1" config in
  let result =
    tick_ok config ~now:201.0
      ~consumer:
        (accepting_consumer
           ~dispatch_result:(Error (Terminal_dispatch_rejection "boom"))
           calls)
  in
  check int "one dispatch" 1 (List.length result.dispatches);
  check_dispatch_status "failed" Dispatch_failed (List.hd result.dispatches).status;
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing after failed dispatch"
   | Some stored ->
     check string "stored failed" "failed" (schedule_status_to_string stored.status));
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing failed wake"
   | Some wake ->
     check string "failed wake status" "failed"
       (Schedule_domain.wake_status_to_string wake.status);
     check (option string) "failed wake error" (Some "boom")
       wake.error)
;;

(* A consumer's failure scope, not recurrence alone, decides whether the
   schedule survives. Receipt timing remains independent of its next due. *)
let test_tick_dispatch_failure_scope () =
  List.iter
    (fun (name, recurrence, rejection, expected_status, expected_due) ->
      with_workspace @@ fun config ->
      let request = create_ok ~schedule_id:name ~recurrence config in
      let result =
        tick_ok config ~now:201.0 ~clock:(fun () -> 301.0)
          ~consumer:(accepting_consumer ~dispatch_result:(Error rejection) (ref []))
      in
      check int "one failed dispatch" 1 (List.length result.dispatches);
      check_dispatch_status "dispatch records failure" Dispatch_failed
        (List.hd result.dispatches).status;
      (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | None -> fail "schedule missing after rejection"
       | Some stored ->
         check string "failure scope determines schedule state" expected_status
           (schedule_status_to_string stored.status);
         check (float 0.001) "next due follows tick time, not finish time"
           expected_due stored.due_at);
      match Schedule_store.last_wake_for_schedule_instance
          (Schedule_store.read_state config)
          ~schedule_instance_id:request.schedule_instance_id
          ~schedule_id:request.schedule_id with
      | None -> fail "rejected occurrence has no receipt"
      | Some wake ->
        check string "even an advancing schedule retains a failed wake" "failed"
          (wake_status_to_string wake.status);
        check (float 0.001) "receipt names the original occurrence" 200.0 wake.due_at;
        check (option (float 0.001)) "receipt uses completion clock"
          (Some 301.0) wake.finished_at;
        check (option string) "receipt preserves the rejection" (Some "refused") wake.error;
        check bool "rejection is not an acceptance receipt" true (wake.detail = None))
    [ "occurrence-interval", Interval { interval_sec = 60 },
        Occurrence_dispatch_rejection "refused", "scheduled", 260.0
    ; "occurrence-one-shot", One_shot,
        Occurrence_dispatch_rejection "refused", "failed", 200.0
    ; "schedule-interval", Interval { interval_sec = 60 },
        Terminal_dispatch_rejection "refused", "failed", 200.0
    ]
;;

let test_tick_retries_same_occurrence_without_blocking_other_schedule () =
  with_workspace
  @@ fun config ->
  let retry_request = create_ok ~schedule_id:"retry-1" config in
  let healthy_request = create_ok ~schedule_id:"healthy-1" config in
  let retry_first_attempt = ref true in
  let retry_signal_ids = ref [] in
  let healthy_calls = ref 0 in
  let consumer : Schedule_runner.consumer =
    { accepts = (fun _request -> Ok ())
    ; dispatch =
        (fun _config ~now:_ signal request ~commit_acceptance ->
           let accept detail =
             Result.map
               (fun acceptance_commit ->
                  Work_accepted { detail; acceptance_commit })
               (commit_acceptance detail)
           in
           if String.equal request.schedule_id retry_request.schedule_id then (
             retry_signal_ids :=
               Schedule_occurrence_id.to_string signal.occurrence_id
               :: !retry_signal_ids;
             if !retry_first_attempt then (
               retry_first_attempt := false;
               Error (Retryable_dispatch_failure "queue storage unavailable"))
             else accept (`Assoc [ "retried", `Bool true ]))
           else (
             incr healthy_calls;
             accept (`Assoc [ "healthy", `Bool true ])))
    ; defer_wake = (fun _config ~now:_ ~occurrence_id:_ _request -> None)
    ; may_have_begun = (fun _config _request -> false)
    }
  in
  let first = tick_ok config ~now:201.0 ~consumer in
  check int "both schedules dispatched" 2 (List.length first.dispatches);
  check int "healthy schedule dispatched once" 1 !healthy_calls;
  let occurrence_id =
    match !retry_signal_ids with
    | [ occurrence_id ] -> occurrence_id
    | _ -> fail "retry schedule did not dispatch exactly once"
  in
  (match Schedule_store.get_schedule config ~schedule_id:retry_request.schedule_id with
   | Some stored -> check string "retry schedule remains due" "due"
                      (schedule_status_to_string stored.status)
   | None -> fail "retry schedule missing");
  (match Schedule_store.get_schedule config ~schedule_id:healthy_request.schedule_id with
   | Some stored -> check string "other schedule succeeded" "succeeded"
                      (schedule_status_to_string stored.status)
   | None -> fail "healthy schedule missing");
  let second = tick_ok config ~now:202.0 ~consumer in
  check int "durable signal is not duplicated" 0 (List.length second.emitted);
  check int "only retry schedule dispatched" 1 (List.length second.dispatches);
  check Alcotest.(list string) "same occurrence identity reused"
    [ occurrence_id; occurrence_id ]
    (List.rev !retry_signal_ids);
  check int "healthy schedule not replayed" 1 !healthy_calls;
  (match Schedule_store.get_schedule config ~schedule_id:retry_request.schedule_id with
   | Some stored -> check string "retry eventually succeeded" "succeeded"
                      (schedule_status_to_string stored.status)
   | None -> fail "retry schedule missing after success");
  check Alcotest.(list string) "failed attempt remains beside successful retry"
    [ "succeeded"; "failed" ]
    ((Schedule_store.read_state config).wakes
     |> List.filter (fun (wake : wake_record) ->
       String.equal wake.schedule_id retry_request.schedule_id)
     |> List.map (fun (wake : wake_record) ->
       wake_status_to_string wake.status))
;;

let test_occurrence_decode_rejects_tampered_facts () =
  with_workspace
  @@ fun config ->
  let _request = create_ok ~schedule_id:"codec-1" config in
  let signal =
    tick_ok config ~now:201.0 |> fun result -> List.hd result.emitted
  in
  let encoded = List.hd (read_recent_signal_rows config 1) in
  (match wake_signal_of_yojson encoded with
   | Ok decoded ->
     check bool "round trip occurrence identity" true
       (String.equal
          (Schedule_occurrence_id.to_string signal.occurrence_id)
          (Schedule_occurrence_id.to_string decoded.occurrence_id))
   | Error error -> fail error);
  let tampered_id =
    replace_json_field "occurrence_id" (`String "tampered") encoded
  in
  (match wake_signal_of_yojson tampered_id with
   | Error _ -> ()
   | Ok _ -> fail "tampered occurrence_id was accepted");
  let tampered_payload =
    replace_json_field "payload" (payload_json "different payload") encoded
  in
  match wake_signal_of_yojson tampered_payload with
  | Error _ -> ()
  | Ok _ -> fail "payload facts diverging from payload_digest were accepted"
;;

let test_runner_status_snapshot_tracks_liveness () =
  Schedule_runner_status.reset_for_test ();
  let render ?(now = 0.0) ?(stale_after_sec = 10.0) () =
    Schedule_runner_status.snapshot ()
    |> Schedule_runner_status.snapshot_to_yojson ~now ~stale_after_sec
  in
  check string "initial status" "not_started" (json_string "status" (render ()));
  Schedule_runner_status.record_tick_started ~now:1.0;
  check string "running status" "running"
    (json_string "status" (render ~now:1.5 ()));
  let ok_result =
    { due_changed = 1
    ; emitted = []
    ; rescheduled = 2
    ; held = []
    ; held_at = 1.0
    ; pending_settlements = []
    ; settlement_errors = []
    ; dispatches =
        [ { occurrence_id = test_occurrence_id "status-1"
          ; schedule_id = "status-1"
          ; status = Dispatch_succeeded
          ; detail = Some (`Assoc [ "ok", `Bool true ])
          ; error = None
          }
        ]
    }
  in
  Schedule_runner_status.record_tick_ok ~started_at:1.0 ~finished_at:1.25 ok_result;
  let ok = render ~now:2.25 () in
  check string "ok status" "ok" (json_string "status" ok);
  check int "tick count" 1 (json_int "tick_count" ok);
  check int "success count" 1 (json_int "success_count" ok);
  check (float 0.000001) "last duration" 0.25
    (json_float "last_duration_sec" ok);
  check (float 0.000001) "last tick age" 1.0
    (json_float "last_tick_age_sec" ok);
  let counts =
    match json_field "last_counts" ok with
    | Some counts -> counts
    | None -> fail "missing last_counts"
  in
  check int "last due count" 1 (json_int "due_changed" counts);
  check int "last reschedule count" 2 (json_int "rescheduled" counts);
  check int "last success dispatch count" 1 (json_int "dispatch_succeeded" counts);
  check int "last failed dispatch count" 0 (json_int "dispatch_failed" counts);
  check int "last unsupported dispatch count" 0 (json_int "dispatch_unsupported" counts);
  check int "last start-rejected dispatch count" 0
    (json_int "dispatch_start_rejected" counts);
  check int "a tick that held nothing lists no held occurrence" 0
    (match json_field "held" ok with
     | Some (`List held) -> List.length held
     | Some _ | None -> fail "held is not a list");
  let held_signal : wake_signal =
    { occurrence_id = test_occurrence_id "status-held"
    ; kind = Due_candidate
    ; schedule_instance_id = "instance-status-held"
    ; schedule_id = "status-held"
    ; emitted_at = 1.5
    ; due_at = 200.0
    ; payload_digest = "test-payload"
    ; payload = `Assoc []
    }
  in
  Schedule_runner_status.record_tick_ok ~started_at:1.5 ~finished_at:1.75
    (* A hold-only tick: zero counts, so the totals checked below are the
       other ticks' sums. *)
    { ok_result with due_changed = 0; rescheduled = 0; dispatches = []; held = [ { signal = held_signal; reason = Previous_occurrence_unconsumed } ] };
  let held_ids () =
    match json_field "held" (render ~now:2.0 ()) with
    | Some (`List held) ->
      List.map
        (fun row ->
           match json_field "schedule_id" row with
           | Some (`String id) -> id
           | Some _ | None -> fail "held row has no schedule_id")
        held
    | Some _ | None -> fail "held is not a list"
  in
  check (list string) "the newest tick's held occurrence is listed" [ "status-held" ]
    (held_ids ());
  let dispatch_failure_result =
    { due_changed = 3
    ; emitted = []
    ; rescheduled = 0
    ; held = []
    ; held_at = 2.0
    ; pending_settlements = []
    ; settlement_errors = []
    ; dispatches =
        [ { occurrence_id = test_occurrence_id "status-dispatch-failed"
          ; schedule_id = "status-dispatch-failed"
          ; status = Dispatch_failed
          ; detail = None
          ; error = Some "dispatch failed"
          }
        ; { occurrence_id = test_occurrence_id "status-dispatch-unsupported"
          ; schedule_id = "status-dispatch-unsupported"
          ; status = Dispatch_unsupported
          ; detail = None
          ; error = Some "unsupported"
          }
        ; { occurrence_id = test_occurrence_id "status-dispatch-start-rejected"
          ; schedule_id = "status-dispatch-start-rejected"
          ; status = Dispatch_start_rejected
          ; detail = None
          ; error = Some "start rejected"
          }
        ]
    }
  in
  Schedule_runner_status.record_tick_ok
    ~started_at:2.0
    ~finished_at:2.125
    dispatch_failure_result;
  check (list string) "held is replaced by the next tick, not accumulated" []
    (held_ids ());
  let dispatch_degraded = render ~now:2.25 () in
  check string "dispatch failure degrades status" "degraded"
    (json_string "status" dispatch_degraded);
  let dispatch_counts =
    match json_field "last_counts" dispatch_degraded with
    | Some counts -> counts
    | None -> fail "missing dispatch failure last_counts"
  in
  check int "failed dispatch count" 1 (json_int "dispatch_failed" dispatch_counts);
  check int "unsupported dispatch count" 1
    (json_int "dispatch_unsupported" dispatch_counts);
  check int "start-rejected dispatch count" 1
    (json_int "dispatch_start_rejected" dispatch_counts);
  let wake_enqueue_counts : Schedule_runner_status.wake_enqueue_counts =
    { wake_enqueued = 2
    ; wake_skipped_no_keeper = 3
    ; wake_skipped_missing_schedule = 1
    ; wake_skipped_non_keeper_actor = 1
    ; wake_skipped_unregistered_keeper = 1
    ; wake_failed = 1
    }
  in
  Schedule_runner_status.record_tick_ok
    ~wake_enqueue_counts
    ~started_at:2.5
    ~finished_at:2.75
    ok_result;
  let wake_degraded = render ~now:3.0 () in
  check string "wake failure degrades status" "degraded"
    (json_string "status" wake_degraded);
  let wake_counts =
    match json_field "last_counts" wake_degraded with
    | Some counts -> counts
    | None -> fail "missing wake failure last_counts"
  in
  check int "wake enqueued count" 2 (json_int "wake_enqueued" wake_counts);
  check int "wake skipped count" 3 (json_int "wake_skipped_no_keeper" wake_counts);
  check int "wake missing schedule count" 1
    (json_int "wake_skipped_missing_schedule" wake_counts);
  check int "wake non-keeper actor count" 1
    (json_int "wake_skipped_non_keeper_actor" wake_counts);
  check int "wake unregistered keeper count" 1
    (json_int "wake_skipped_unregistered_keeper" wake_counts);
  check int "wake failed count" 1 (json_int "wake_failed" wake_counts);
  (* Four successful ticks so far (one held-only, all zero): totals keep what
     last_counts forgot. *)
  let totals =
    match json_field "totals" wake_degraded with
    | Some totals -> totals
    | None -> fail "missing totals"
  in
  check int "total due changed" 5 (json_int "due_changed" totals);
  check int "total rescheduled" 4 (json_int "rescheduled" totals);
  check int "total succeeded dispatches" 2 (json_int "dispatch_succeeded" totals);
  check int "total failed dispatches" 1 (json_int "dispatch_failed" totals);
  check int "total unsupported dispatches" 1 (json_int "dispatch_unsupported" totals);
  check int "total start-rejected dispatches" 1
    (json_int "dispatch_start_rejected" totals);
  check int "total wake enqueued" 2 (json_int "wake_enqueued" totals);
  check int "total wake failed" 1 (json_int "wake_failed" totals);
  Schedule_runner_status.record_tick_error ~started_at:3.0 ~finished_at:3.5 "boom";
  let degraded = render ~now:4.0 () in
  check string "degraded status" "degraded" (json_string "status" degraded);
  check int "failure count" 1 (json_int "failure_count" degraded);
  check int "a failed tick adds nothing to totals" 2
    (json_int "dispatch_succeeded"
       (match json_field "totals" degraded with
        | Some totals -> totals
        | None -> fail "missing totals after error"));
  Schedule_runner_status.record_tick_crash ~started_at:5.0 ~finished_at:5.5 "crash";
  let stale = render ~now:20.0 () in
  check string "stale status" "stale" (json_string "status" stale);
  check int "crash count" 1 (json_int "crash_count" stale)
;;

let test_runner_status_cross_domain_updates_are_lossless () =
  Schedule_runner_status.reset_for_test ();
  let domain_count = 4 in
  let updates_per_domain = 250 in
  let workers =
    List.init domain_count (fun domain_index ->
      Domain.spawn (fun () ->
        for update_index = 1 to updates_per_domain do
          let started_at =
            Float.of_int ((domain_index * updates_per_domain) + update_index)
          in
          Schedule_runner_status.record_tick_error
            ~started_at
            ~finished_at:(started_at +. 0.25)
            "cross-domain fixture"
        done))
  in
  List.iter Domain.join workers;
  let snapshot = Schedule_runner_status.snapshot () in
  let expected = domain_count * updates_per_domain in
  check int "every domain update is counted" expected snapshot.tick_count;
  check int "every failure is counted" expected snapshot.failure_count;
  check int "no crash was recorded" 0 snapshot.crash_count;
  Schedule_runner_status.reset_for_test ()
;;

(* Self-clock (#36213): when the consumer holds a due schedule back, the tick
   emits no signal, calls no dispatch, and leaves the schedule at its current
   due — it does not advance to the next occurrence. *)
let test_tick_defers_held_wake_without_advancing () =
  with_workspace
  @@ fun config ->
  let calls = ref [] in
  let request =
    create_ok ~schedule_id:"selfclock-1"
      ~recurrence:(Interval { interval_sec = 60 })
      config
  in
  let consumer : Schedule_runner.consumer =
    { accepts = (fun _request -> Ok ())
    ; dispatch =
        (fun _config ~now:_ _signal request ~commit_acceptance ->
           calls := request.schedule_id :: !calls;
           Result.map
             (fun acceptance_commit -> Work_accepted { detail = `Assoc []; acceptance_commit })
             (commit_acceptance (`Assoc [])))
    ; defer_wake = (fun _config ~now:_ ~occurrence_id:_ _request -> Some Schedule_runner.Previous_occurrence_unconsumed)
    ; may_have_begun = (fun _config _request -> false)
    }
  in
  let result = tick_ok config ~now:201.0 ~consumer in
  check int "held wake is not dispatched" 0 (List.length !calls);
  check int "held wake emits no signal" 0 (List.length result.emitted);
  check int "a held wake is not a dispatch" 0 (List.length result.dispatches);
  check (list string) "held wake is reported as held once" [ request.schedule_id ]
    (List.map (fun ({ signal; _ } : held) -> signal.schedule_id) result.held);
  let again = tick_ok config ~now:216.0 ~consumer in
  check (list string) "the same occurrence is held on the next tick"
    (List.map
       (fun ({ signal; _ } : held) -> Schedule_occurrence_id.to_string signal.occurrence_id)
       result.held)
    (List.map
       (fun ({ signal; _ } : held) -> Schedule_occurrence_id.to_string signal.occurrence_id)
       again.held);
  check int "a hold that continues is not newly held" 0
    (List.length (Schedule_runner.newly_held ~previous:result.held again.held));
  check int "a hold with no earlier tick is newly held" 1
    (List.length (Schedule_runner.newly_held ~previous:[] again.held));
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "schedule missing after deferral"
  | Some stored ->
    check string "held schedule stays due" "due"
      (schedule_status_to_string stored.status);
    check (float 0.001) "held schedule due is unchanged" 200.0 stored.due_at
;;


let pending_primary_path config = Filename.concat (Workspace_utils.masc_dir config) "schedules.json"

let pending_request config (request : schedule_request) =
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | Some current -> current
  | None -> fail "pending fixture lost its schedule"
;;

let seed_pending_rejection ?clock ?after_decision config (request : schedule_request) rejection =
  let staging = pending_primary_path config ^ ".tmp-atomic" in
  let calls = ref 0 in
  let consumer =
    { accepts = (fun _ -> Ok ())
    ; defer_wake = (fun _ ~now:_ ~occurrence_id:_ _ -> None)
    ; may_have_begun = (fun _ _ -> false)
    ; dispatch = (fun _ ~now:_ _ (running : schedule_request) ~commit_acceptance:_ ->
        incr calls;
        check bool "production store persisted genuine Running before consumer decision" true
          ((pending_request config request).status = Running);
        check string "consumer received the genuine instance" request.schedule_instance_id running.schedule_instance_id;
        Unix.mkdir staging 0o755;
        Option.iter (fun notify -> notify ()) after_decision;
        Error rejection) } in
  let result = tick_ok ?clock ~consumer config ~now:201.0 in
  check int "one final consumer rejection" 1 !calls;
  check int "one unresolved exact settlement" 1 (List.length result.pending_settlements);
  check int "one typed settlement failure" 1 (List.length result.settlement_errors);
  check bool "actual failed primary write leaves Running" true
    ((pending_request config request).status = Running);
  staging, result
;;

let test_pending_settlements_replay_only_original_store_decision () =
  List.iter (fun (rejection, expected_status, expected_due, expected_kind) ->
    with_workspace @@ fun config ->
    let request = create_ok ~recurrence:(Interval { interval_sec = 60 }) config in
    let staging, first = seed_pending_rejection ~clock:(fun () -> 301.0) config request rejection in
    (match (List.hd first.settlement_errors).failure with
     | Store_settlement_error (Schedule_store.Persistence_failed _) -> ()
     | Finish_clock_raised _ | Store_settlement_raised _
     | Store_settlement_error
         ( Schedule_store.Schedule_already_exists
         | Schedule_store.Schedule_not_found
         | Schedule_store.Not_schedule_owner _
         | Schedule_store.Invalid_initial_status _
         | Schedule_store.Invalid_timing _
         | Schedule_store.Transition_refused _
         | Schedule_store.Occurrence_may_have_begun _
         | Schedule_store.Changed_due_already_past _
         | Schedule_store.Interval_below_runner_tick _
         | Schedule_store.Expiry_before_reachable_due _
         | Schedule_store.Running_wake_absent _
         | Schedule_store.Running_wake_settled _
         | Schedule_store.Schedule_not_due_candidate
         | Schedule_store.Running_attempt_superseded _
         | Schedule_store.Running_attempt_unavailable _
         | Schedule_store.Stale_instance _
         | Schedule_store.Primary_ledger_unavailable _
         | Schedule_store.Queued_wake_withdrawal_failed _
         | Schedule_store.Corrupt_ledger _ ) ->
       fail "fixture did not reach a real primary settlement write failure");
    Unix.rmdir staging;
    let calls = ref [] in
    let replayed = tick_ok ~consumer:(accepting_consumer calls) ~clock:(fun () -> 1002.0)
        ~pending_settlements:first.pending_settlements config ~now:1001.0 in
    check (list string) "replay never reruns the consumer" [] !calls;
    check int "replay is not counted as a fresh dispatch" 0 (List.length replayed.dispatches);
    check int "replay is not counted as a fresh signal" 0 (List.length replayed.emitted);
    check int "successful exact settlement clears pending intent" 0 (List.length replayed.pending_settlements);
    check int "successful replay clears settlement errors" 0 (List.length replayed.settlement_errors);
    let current = pending_request config request in
    check bool "original decision and current due scan determine status" true (current.status = expected_status);
    check (float 0.001) "recurrence uses the original tick, across the repair delay" expected_due current.due_at;
    let wakes = Schedule_store.wakes_for_schedule_instance (Schedule_store.read_state config)
        ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id in
    check int "replay creates no second wake attempt" 1 (List.length wakes);
    let wake = List.hd wakes in
    check (option (float 0.001)) "first observed finish time is preserved" (Some 301.0) wake.finished_at;
    check bool "typed original verdict is preserved" true (wake.settlement_kind = Some expected_kind);
    let next_calls = ref [] in
    let next = tick_ok ~consumer:(accepting_consumer next_calls) config ~now:1001.0
        ~pending_settlements:replayed.pending_settlements in
    match rejection with
    | Retryable_dispatch_failure _ | Occurrence_dispatch_rejection _ ->
      check (list string) "the same definition is eligible again next cadence" [ request.schedule_id ] !next_calls;
      check int "the next cadence starts its own new attempt" 1 (List.length next.dispatches)
    | Terminal_dispatch_rejection _ ->
      check (list string) "terminal definition remains closed next cadence" [] !next_calls)
    [ Retryable_dispatch_failure "retry", Due, 200.0, Retryable_failure
    ; Occurrence_dispatch_rejection "occurrence", Due, 260.0, Occurrence_rejected
    ; Terminal_dispatch_rejection "definition", Failed, 200.0, Schedule_rejected ]
;;

let test_new_pending_returns_before_a_later_candidate_exception () =
  with_workspace @@ fun config ->
  let old = create_ok ~schedule_id:"already-pending" config in
  let old_staging, old_result = seed_pending_rejection config old (Retryable_dispatch_failure "old pending") in
  Unix.rmdir old_staging;
  let later = create_ok ~schedule_id:"later-candidate" config in
  let first = create_ok ~schedule_id:"first-candidate" config in
  let later_entered = ref false in
  let staging = pending_primary_path config ^ ".tmp-atomic" in
  let consumer =
    { accepts = (fun (request : schedule_request) ->
        if String.equal request.schedule_id later.schedule_id then (later_entered := true; raise Exit);
        Ok ())
    ; defer_wake = (fun _ ~now:_ ~occurrence_id:_ _ -> None)
    ; may_have_begun = (fun _ _ -> false)
    ; dispatch = (fun _ ~now:_ _ (running : schedule_request) ~commit_acceptance:_ ->
        check bool "fresh attempt genuinely started" true ((pending_request config running).status = Running);
        Unix.mkdir staging 0o755;
        Error (Terminal_dispatch_rejection "stop after this unresolved settlement")) } in
  let result = tick_ok ~consumer config ~now:201.0 ~pending_settlements:old_result.pending_settlements in
  check bool "later fallible candidate is never entered after new pending" false !later_entered;
  check int "first dispatch progress is returned" 1 (List.length result.dispatches);
  check int "only the newly failed attempt remains pending" 1 (List.length result.pending_settlements);
  check bool "existing retry settlement progresses before a fresh failure" true
    ((pending_request config old).status = Due);
  Unix.rmdir staging;
  ignore (create_ok ~schedule_id:"next-failing-candidate" config);
  let next = tick_ok ~consumer config ~now:201.0 ~pending_settlements:result.pending_settlements in
  check int "successive fresh failures do not accumulate older pending intents" 1
    (List.length next.pending_settlements);
  check bool "the preceding exact terminal rejection settles before the next failure" true
    ((pending_request config first).status = Failed)
;;

let test_pending_stamp_and_input_survive_later_tick_errors () =
  with_workspace @@ fun config ->
  ignore (create_ok ~schedule_id:"exception-after-replay" config);
  let request = create_ok config in
  let refuse_stamp = ref false in
  let clock () = if !refuse_stamp then raise Exit else 301.0 in
  let staging, unstamped = seed_pending_rejection ~clock
      ~after_decision:(fun () -> refuse_stamp := true) config request
      (Occurrence_dispatch_rejection "deferred finish stamp") in
  (match (List.hd unstamped.settlement_errors).failure with
   | Finish_clock_raised _ -> ()
   | Store_settlement_error _ | Store_settlement_raised _ -> fail "finish clock failure was lost");
  refuse_stamp := false;
  let throwing = { (accepting_consumer (ref [])) with accepts = (fun _ -> raise Exit) } in
  let failure = match tick ~consumer:throwing ~clock config ~now:401.0
      ~pending_settlements:unstamped.pending_settlements
      ~retention_days:Schedule_store.terminal_schedule_retention_days with
   | Error ({ error = Tick_raised _; _ } as failure) -> failure
   | Error ({ error = (Service_error _ | Signal_store_error _); _ } as failure) ->
     fail ("fixture did not reach the pre-start exception: " ^ tick_failure_to_string failure)
   | Ok _ -> fail "pre-start exception did not produce a typed failure envelope" in
  check int "failure envelope retains the newly observed stamp" 1 (List.length failure.pending_settlements);
  check int "failure envelope retains the actual earlier store failure" 1 (List.length failure.settlement_errors);
  Unix.rmdir staging;
  let replayed = tick_ok ~consumer:(accepting_consumer (ref [])) ~clock:(fun () -> 2002.0)
      config ~now:2001.0 ~pending_settlements:failure.pending_settlements in
  check int "envelope-preserved progress clears after later healthy tick" 0 (List.length replayed.pending_settlements);
  match Schedule_store.last_wake_for_schedule_instance (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id with
  | Some wake -> check (option (float 0.001)) "repair retains the stamp observed before the later exception"
      (Some 301.0) wake.finished_at
  | None -> fail "replayed wake missing"
;;

let test_pending_read_error_does_not_block_unrelated_due_work () =
  with_workspace @@ fun config ->
  let request = create_ok config in
  let staging, first = seed_pending_rejection config request (Retryable_dispatch_failure "keep pending") in
  Unix.rmdir staging;
  let state = Schedule_store.read_state config in
  let primary = `Assoc
    [ "version", `Int state.version; "updated_at", `Float state.updated_at
    ; "schedules", `List (List.map schedule_request_to_yojson state.schedules)
    ; "wakes", `List (List.map (fun (wake : wake_record) ->
        wake_record_to_yojson { wake with attempt_identity = Unidentified }) state.wakes) ] in
  Workspace_core.write_text config (pending_primary_path config) (Yojson.Safe.to_string primary);
  let healthy = create_ok ~schedule_id:"unrelated-healthy" config in
  let calls = ref [] in
  let result = tick_ok ~consumer:(accepting_consumer calls) config ~now:401.0
      ~pending_settlements:first.pending_settlements in
  check (list string) "unrelated due consumer still progresses" [ healthy.schedule_id ] !calls;
  check bool "unrelated accepted occurrence succeeds" true ((pending_request config healthy).status = Succeeded);
  check int "unavailable old authority remains pending" 1 (List.length result.pending_settlements);
  (match (List.hd result.settlement_errors).failure with
   | Store_settlement_error (Schedule_store.Running_attempt_unavailable _) -> ()
   | Finish_clock_raised _ | Store_settlement_raised _
   | Store_settlement_error
       ( Schedule_store.Schedule_already_exists
       | Schedule_store.Schedule_not_found
       | Schedule_store.Not_schedule_owner _
       | Schedule_store.Invalid_initial_status _
       | Schedule_store.Invalid_timing _
       | Schedule_store.Transition_refused _
       | Schedule_store.Occurrence_may_have_begun _
       | Schedule_store.Changed_due_already_past _
       | Schedule_store.Interval_below_runner_tick _
       | Schedule_store.Expiry_before_reachable_due _
       | Schedule_store.Running_wake_absent _
       | Schedule_store.Running_wake_settled _
       | Schedule_store.Schedule_not_due_candidate
       | Schedule_store.Running_attempt_superseded _
       | Schedule_store.Stale_instance _
       | Schedule_store.Persistence_failed _
       | Schedule_store.Queued_wake_withdrawal_failed _
       | Schedule_store.Primary_ledger_unavailable _
       | Schedule_store.Corrupt_ledger _ ) ->
     fail "legacy authority failure was hidden or cleared");
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:Schedule_runner_status.reset_for_test @@ fun () ->
  Schedule_runner_status.record_tick_ok ~started_at:401.0 ~finished_at:402.0 result;
  let only_replay = tick_ok config ~now:403.0 ~pending_settlements:result.pending_settlements in
  Schedule_runner_status.record_tick_ok ~started_at:403.0 ~finished_at:404.0 only_replay;
  check int "a failing replay alone has no consumer dispatch count" 0 (List.length only_replay.dispatches);
  let status = Schedule_runner_status.snapshot () in
  check bool "pending settlement alone keeps health degraded" true
    (Schedule_runner_status.status ~now:404.0 status = Schedule_contract_values.Runner_degraded);
  check int "replay never inflates accepted dispatch totals" 1 status.totals.dispatch_succeeded;
  check int "replay never inflates failed dispatch totals" 0 status.totals.dispatch_failed
;;

let test_pending_supersession_does_not_settle_a_new_attempt () =
  with_workspace @@ fun config ->
  let request = create_ok config in
  let staging, first = seed_pending_rejection config request (Retryable_dispatch_failure "old decision") in
  Unix.rmdir staging;
  (match Schedule_store.recover_running_on_startup config ~now:202.0 with
   | Ok (_, recovered) -> check int "fixture settles the former attempt" 1 recovered
   | Error error -> fail (Schedule_store.store_error_to_string error));
  (match Schedule_store.start_due_candidate config ~now:201.0 ~candidate:request with
   | Ok _ -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  let before = Workspace_core.read_text config (pending_primary_path config) in
  let calls = ref [] in
  let result = tick_ok ~consumer:(accepting_consumer calls) config ~now:203.0
      ~pending_settlements:first.pending_settlements in
  check int "authoritative supersession clears only the old intent" 0 (List.length result.pending_settlements);
  check (list string) "old-intent replay invokes no consumer" [] !calls;
  check string "old decision cannot change the genuine newer Running attempt" before
    (Workspace_core.read_text config (pending_primary_path config))
;;

let test_pending_finish_clock_propagates_actual_cancellation () =
  with_workspace @@ fun config ->
  let request = create_ok config in
  let decision_returned = ref false in
  let escaped = ref false in
  (try Eio.Cancel.sub (fun cancellation ->
     let clock () =
       if !decision_returned then (
         Eio.Cancel.cancel cancellation Exit;
         Eio.Fiber.check ());
       301.0 in
     ignore (seed_pending_rejection ~clock
       ~after_decision:(fun () -> decision_returned := true) config request
       (Terminal_dispatch_rejection "cancelled after the returned decision")))
   with Eio.Cancel.Cancelled Exit -> escaped := true);
  check bool "actual cancellation escapes the finish-clock wrapper" true !escaped;
  check bool "cancellation is not converted into a committed failure or retry" true
    ((pending_request config request).status = Running)
;;

let test_tick_refuses_stale_mirror_after_terminal_primary () =
  List.iter (fun completed ->
    List.iter (fun cause ->
      with_workspace @@ fun config ->
      let request = create_ok ~schedule_id:"terminal-primary" config in
      let primary_path = Filename.concat (Workspace_utils.masc_dir config) "schedules.json" in
      let mirror_path = primary_path ^ Common.recovery_mirror_suffix in
      let stale_mirror = Workspace_core.read_text config mirror_path in
      let calls = ref [] in
      if completed then (
        ignore (tick_ok config ~now:201.0 ~consumer:(accepting_consumer calls));
        check (list string) "fixture executes once" [request.schedule_id] !calls)
      else (
        match cancel config ~authority:Schedule_store.Operator_authority
          ~schedule_id:request.schedule_id ~cancelled_by:(human "operator")
          ~reason:"cancel before wake" ~withdraw_queued_wakes:(fun _ _ -> Ok ()) with
        | Ok _ -> ()
        | Error error -> fail (service_error_to_string error));
      let broken_path =
        match cause with
        | Schedule_store.Primary_missing | Schedule_store.Primary_unusable -> primary_path
        | Schedule_store.Finished_unusable ->
          Filename.concat (Workspace_utils.masc_dir config)
            Schedule_store.finished_schedules_filename
      in
      let authoritative = Workspace_core.read_text config broken_path in
      let signal_count = List.length (read_recent_signal_rows config 10) in
      calls := [];
      Workspace_core.write_text config mirror_path stale_mirror;
      let broken = "{broken file" in
      (match cause with
       | Schedule_store.Primary_missing -> Workspace_core.delete_path config broken_path
       | Schedule_store.Primary_unusable | Schedule_store.Finished_unusable ->
         Workspace_core.write_text config broken_path broken);
      (match tick config ~consumer:(accepting_consumer calls) ~pending_settlements:[]
               ~now:202.0 ~retention_days:Schedule_store.terminal_schedule_retention_days with
       | Error { error = Service_error (Store_error
           (Schedule_store.Primary_ledger_unavailable observed)); _ } ->
         check bool "tick preserves primary failure kind" true (observed = cause)
       | Error failure -> fail (tick_failure_to_string failure)
       | Ok _ -> fail "tick promoted stale scheduled mirror over a terminal primary");
      check (list string) "no consumer execution from mirror" [] !calls;
      check int "no new wake signal" signal_count
        (List.length (read_recent_signal_rows config 10));
      check string "stale mirror preserved" stale_mirror
        (Workspace_core.read_text config mirror_path);
      (match cause with
       | Schedule_store.Primary_missing -> check bool "primary stays absent" false
           (Workspace_utils.path_exists config broken_path)
       | Schedule_store.Primary_unusable | Schedule_store.Finished_unusable ->
         check string "broken file preserved" broken
           (Workspace_core.read_text config broken_path));
      Workspace_core.write_text config broken_path authoritative;
      ignore (tick_ok config ~now:203.0 ~consumer:(accepting_consumer calls));
      check (list string) "restored terminal authority still prevents another execution" [] !calls)
      [ Schedule_store.Primary_missing
      ; Schedule_store.Primary_unusable
      ; Schedule_store.Finished_unusable
      ])
    [false; true]
;;

let () =
  run "Schedule_runner"
    [ ( "tick",
        [ test_case "emits due candidate once" `Quick
            test_tick_emits_due_candidate_once
        ; test_case "a tick without a new signal leaves the seen-key file alone" `Quick
            test_tick_without_a_new_signal_leaves_the_seen_keys_file_alone
        ; test_case "judges the seen keys on the pool" `Quick
            test_a_tick_judges_the_seen_keys_on_the_pool
        ; test_case "prunes the key of a forgotten schedule" `Quick
            test_tick_prunes_the_key_of_a_forgotten_schedule
        ; test_case "prunes the key of an occurrence the schedule moved past" `Quick
            test_tick_prunes_the_key_of_an_occurrence_the_schedule_moved_past
        ; test_case "prune keeps a key the schedule can still produce" `Quick
            test_tick_prune_keeps_a_key_the_schedule_can_still_produce
        ; test_case "a tick cancelled after a row still records its key" `Quick
            test_a_tick_cancelled_after_a_row_still_records_its_key
        ; test_case "recovers seen keys from the .last-good mirror when the primary is corrupt" `Quick
            test_tick_recovers_seen_keys_from_last_good_mirror_when_primary_is_corrupt
        ; test_case "reports failure when the seen-keys write cannot commit" `Quick
            test_tick_reports_failure_when_the_seen_keys_write_cannot_commit
        ; test_case "dispatches due candidate to success" `Quick
            test_tick_dispatches_due_candidate_to_success
        ; test_case "stale mirror cannot revive cancelled or completed work" `Quick
            test_tick_refuses_stale_mirror_after_terminal_primary
        ; test_case "stale snapshot cannot start a replacement" `Quick
            test_tick_does_not_start_a_replaced_candidate
        ; test_case "stale snapshot rejection cannot fail a replacement" `Quick
            test_tick_does_not_reject_a_replaced_candidate
        ; test_case "completes wake on durable acceptance" `Quick
            test_tick_completes_wake_on_durable_acceptance
        ; test_case "marks unsupported candidate failed" `Quick
            test_tick_marks_unsupported_candidate_failed
        ; test_case "reschedules recurring candidate after signal" `Quick
            test_tick_reschedules_recurring_candidate_after_signal
        ; test_case "dispatches recurring candidate to next due" `Quick
            test_tick_dispatches_recurring_candidate_to_next_due
        ; test_case "stamps wakes from the clock and anchors recurrence on now" `Quick
            test_tick_stamps_wakes_from_clock_and_anchors_recurrence_on_now
        ; test_case "dispatches every recurring occurrence" `Quick
            test_tick_dispatches_every_recurring_occurrence
        ; test_case "sub-tick interval fires once per tick" `Quick
            test_sub_tick_interval_fires_once_per_tick
        ; test_case "marks terminal dispatch rejection failed" `Quick
            test_tick_marks_terminal_dispatch_rejection_failed
        ; test_case "dispatch failure scope preserves only future occurrences" `Quick
            test_tick_dispatch_failure_scope
        ; test_case "retries same occurrence without blocking other schedule" `Quick
            test_tick_retries_same_occurrence_without_blocking_other_schedule
        ; test_case "pending settlements replay only the original store decision" `Quick
            test_pending_settlements_replay_only_original_store_decision
        ; test_case "new pending returns before later candidate exception" `Quick
            test_new_pending_returns_before_a_later_candidate_exception
        ; test_case "pending stamp and input survive later tick errors" `Quick
            test_pending_stamp_and_input_survive_later_tick_errors
        ; test_case "pending authority read error does not block unrelated due work" `Quick
            test_pending_read_error_does_not_block_unrelated_due_work
        ; test_case "pending supersession cannot settle a new attempt" `Quick
            test_pending_supersession_does_not_settle_a_new_attempt
        ; test_case "pending finish clock propagates actual cancellation" `Quick
            test_pending_finish_clock_propagates_actual_cancellation
        ; test_case "occurrence decode rejects tampered facts" `Quick
            test_occurrence_decode_rejects_tampered_facts
        ; test_case "defers held wake without advancing" `Quick
            test_tick_defers_held_wake_without_advancing
        ] )
    ; ( "status",
        [ test_case "tracks liveness snapshot" `Quick
            test_runner_status_snapshot_tracks_liveness
        ; test_case "cross-domain updates are lossless" `Quick
            test_runner_status_cross_domain_updates_are_lossless
        ] )
    ]
;;
