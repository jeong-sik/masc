open Alcotest
open Schedule_domain
open Schedule_store
open Test_schedule_store_fixture

(* A mutation encodes the ledger on the domain pool, once for both files: with
   the pool's one worker busy the write waits for it, and afterwards the primary
   and the mirror hold the same compact bytes. Encoding the whole ledger on the
   calling fiber, once per file, held the scheduler domain for 135-151 ms per
   file on a live root. *)
let busy_worker_polls = 50

let busy_worker_poll_interval_s = 0.01

(* Jobs a pool worker took under [name]. Work run in place is not counted. *)
let pool_jobs_named name =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.equal name (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]
;;

let test_a_mutation_encodes_the_ledger_once_on_the_pool () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = Filename.temp_dir "schedule_store_test" "" in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> Masc_test_deps.cleanup_test_workspace dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  (* A read that misses decodes on the pool too. Commit one schedule and read
     it back before the pool exists, so the insert below finds the ledger it
     reads already decoded and the jobs it submits are the write's own. *)
  ignore (insert_ok config (make_request ~schedule_id:"sched-seed" ()));
  ignore (read_state config);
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
  let encodes_before = pool_jobs_named "Schedule_store.write_state" in
  let inserted = ref None in
  let clock = Eio.Stdenv.clock env in
  Eio.Fiber.both
    (fun () -> inserted := Some (insert_request config ~runner_tick_sec (make_request ())))
    (fun () ->
      let rec wait polls =
        if polls > 0 && Option.is_none !inserted
        then (
          Eio.Time.sleep clock busy_worker_poll_interval_s;
          wait (polls - 1))
      in
      wait busy_worker_polls;
      check bool "the write waits for the busy worker" true (Option.is_none !inserted);
      Eio.Promise.resolve release_u ());
  (match !inserted with
   | Some (Ok _) -> ()
   | Some (Error err) -> fail (store_error_to_string err)
   | None -> fail "the insert never finished");
  check int "the ledger was encoded in one pool job" 1
    (pool_jobs_named "Schedule_store.write_state" - encodes_before);
  let primary = Workspace_core.read_text config (schedules_path config) in
  let mirror = Workspace_core.read_text config (schedules_recovery_path config) in
  check string "the mirror holds the primary's bytes" primary mirror;
  check string "the ledger is compact JSON"
    (Yojson.Safe.to_string (Yojson.Safe.from_string primary))
    primary;
  check int "and it holds both schedules" 2 (List.length (read_state config).schedules)
;;

(* A reader of an unchanged ledger takes the state the last read decoded. A
   commit through the store, or a rewrite of the file by anything else, is
   read and decoded again. *)
let test_an_unchanged_ledger_is_decoded_once () =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ()));
  let one_schedule = In_channel.with_open_bin (schedules_path config) In_channel.input_all in
  let first = read_state config in
  check bool "an unchanged ledger is not decoded again" true (read_state config == first);
  ignore (insert_ok config (make_request ~schedule_id:"sched-2" ()));
  let after_commit = read_state config in
  check int "a commit is read again" 2 (List.length after_commit.schedules);
  check bool "and what it read is kept in turn" true (read_state config == after_commit);
  Workspace_core.write_text config (schedules_path config) one_schedule;
  check int "a rewrite outside the store is read again" 1
    (List.length (read_state config).schedules)
;;

let test_primary_cache_respects_backend_authority () =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ()));
  let first = read_state config in
  check int "filesystem ledger is populated and cached" 1 (List.length first.schedules);
  let memory = {config with Workspace_utils.backend =
    Workspace_utils.Memory (Backend.Memory.create ())} in
  check int "empty backend does not inherit a cached local mirror" 0
    (List.length (read_state memory).schedules);
  ignore (insert_ok memory (make_request ~schedule_id:"memory-only" ()));
  let memory_state = read_state memory in
  check (list string) "backend mutation does not import filesystem schedules" ["memory-only"]
    (List.map (fun (request : Schedule_domain.schedule_request) -> request.schedule_id)
      memory_state.schedules);
  let other_memory = {config with Workspace_utils.backend =
    Workspace_utils.Memory (Backend.Memory.create ())} in
  check int "independent backend cannot reuse another backend's cached mirror" 0
    (List.length (read_state other_memory).schedules);
  check (list string) "original backend retains its own ledger" ["memory-only"]
    (List.map (fun (request : Schedule_domain.schedule_request) -> request.schedule_id)
      (read_state memory).schedules)
;;

(* Another process replaces the ledger with a file the store was not told
   about; here the file is replaced with its own bytes. *)
let replace_ledger_outside_the_store config =
  let path = schedules_path config in
  Workspace_core.write_text config path (Workspace_core.read_text config path)
;;

(* Stores one schedule, runs [prepare], then reads the ledger while the pool's
   one worker is held busy. Says whether the read came back before the worker
   was released, and what it read. *)
let read_beside_a_busy_worker ~prepare =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = Filename.temp_dir "schedule_store_test" "" in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> Masc_test_deps.cleanup_test_workspace dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  ignore (insert_ok config (make_request ()));
  prepare config;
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
  let read = ref None in
  let came_back_before_release = ref false in
  let clock = Eio.Stdenv.clock env in
  Eio.Fiber.both
    (fun () -> read := Some (read_state_result config))
    (fun () ->
      let rec wait polls =
        if polls > 0 && Option.is_none !read
        then (
          Eio.Time.sleep clock busy_worker_poll_interval_s;
          wait (polls - 1))
      in
      wait busy_worker_polls;
      came_back_before_release := Option.is_some !read;
      Eio.Promise.resolve release_u ());
  match !read with
  | Some (Ok state) -> !came_back_before_release, state
  | Some (Error error) -> fail (read_error_to_string error)
  | None -> fail "the read never finished"
;;

(* A read that misses decodes on the pool, as a write encodes there: while the
   pool's one worker is busy, the read waits for it. *)
let test_a_read_that_misses_decodes_on_the_pool () =
  let came_back_before_release, state =
    read_beside_a_busy_worker ~prepare:replace_ledger_outside_the_store
  in
  check bool "the read waits for the busy worker" false came_back_before_release;
  check int "and it holds the schedule" 1 (List.length state.schedules)
;;

(* The store keeps the state it wrote, so a read after its own write decodes
   nothing: it comes back while the pool's one worker is still busy. *)
let test_a_read_after_the_stores_own_write_decodes_nothing () =
  let came_back_before_release, state =
    read_beside_a_busy_worker ~prepare:(fun (_ : Workspace_utils.config) -> ())
  in
  check bool "the read does not wait for the busy worker" true came_back_before_release;
  check int "and it holds the schedule" 1 (List.length state.schedules)
;;

(* What the store keeps after a write is what a reader decodes from the file.
   The note body is not valid UTF-8, so the bytes written carry a repaired
   string where the state the mutation built carries the original. *)
let test_the_state_kept_after_a_write_is_the_state_the_file_decodes_to () =
  with_workspace
  @@ fun config ->
  let request = insert_ok config (make_request ()) in
  let returned_note =
    match
      append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
        ~author_kind:Human_operator ~body:"caf\xff" ~now:150.0
    with
    | Ok (note, _) -> note
    | Error err -> fail ("note: " ^ store_error_to_string err)
  in
  let kept = read_state config in
  let kept_notes = read_notes_for_schedule config ~schedule_id:request.schedule_id in
  replace_ledger_outside_the_store config;
  (* Also replace schedule_notes.jsonl outside the store so the note cache reloads. *)
  let notes_path = schedule_notes_path config in
  let notes_bytes = Fs_compat.load_file notes_path in
  let notes_tmp = notes_path ^ ".outside" in
  Fs_compat.save_file notes_tmp notes_bytes;
  Unix.rename notes_tmp notes_path;
  let decoded = read_state config in
  let decoded_notes = read_notes_for_schedule config ~schedule_id:request.schedule_id in
  check bool "the second read decoded the file" false (kept == decoded);
  check bool "and decoded the state that was kept" true (kept = decoded);
  check bool "and decoded the notes that were kept" true (kept_notes = decoded_notes);
  check bool "returned note body is already UTF-8 repaired" false
    (String.equal returned_note.body "caf\xff");
  check bool "whose note body is the repaired one" false
    (List.exists
       (fun (note : Schedule_domain.schedule_note) -> String.equal note.body "caf\xff")
       kept_notes)
;;

let test_a_note_cannot_lose_its_text_or_author_at_publication () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ()) in
  let add author_id body =
    append_note config ~schedule_id:request.schedule_id ~author_id
      ~author_kind:Human_operator ~body ~now:150.0
  in
  let _ = store_ok "seed note" (add "operator" "기록") in
  let path = schedule_notes_path config in
  let before = Fs_compat.load_file path in
  List.iter
    (fun (author, body) ->
       check bool "unreadable note refused" true (Result.is_error (add author body)))
    [ "operator", "\u{3000}"; "operator", "\x01\u{feff}"; "　", "body"; "a\x7fb", "body" ];
  check string "the log is unchanged" before (Fs_compat.load_file path);
  let kept, count = store_ok "write after refusals" (add "operator" "다음 기록") in
  check int "the refused notes are absent from the index" 2 count;
  check string "subsequent body" "다음 기록" kept.body
;;

(* Compact JSON has no spelling for NaN or an infinity, so a schedule time that
   is not finite is refused where the request is made, not by a later write of
   the whole ledger. *)
let test_a_schedule_time_that_is_not_finite_is_refused () =
  let request ?expires_at ~requested_at ~due_at () =
    create_request ~schedule_id:"not-finite" ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at ~due_at ?expires_at
      ~payload:(payload_json ()) ~source:Operator_request ()
  in
  let refused label = function
    | Ok _ -> fail (label ^ " was accepted")
    | Error (_ : string) -> ()
  in
  refused "an infinite due time" (request ~requested_at:100.0 ~due_at:Float.infinity ());
  refused "a NaN request time" (request ~requested_at:Float.nan ~due_at:200.0 ());
  refused "an infinite expiry"
    (request ~requested_at:100.0 ~due_at:200.0 ~expires_at:Float.neg_infinity ())
;;

(* A ledger an older build wrote with an infinite time still loads, but it has
   no compact encoding: the write fails as [Persistence_failed] and leaves both
   files as they were, instead of raising out of the store. *)
let test_a_ledger_that_cannot_be_encoded_fails_the_write_as_persistence () =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ~schedule_id:"written-before" ()));
  let ledger = Workspace_core.read_json config (schedules_path config) in
  Workspace_core.write_text config (schedules_path config)
    (Yojson.Safe.pretty_to_string (with_due_at (`Float Float.infinity) ledger));
  let primary_before = Workspace_core.read_text config (schedules_path config) in
  let mirror_before = Workspace_core.read_text config (schedules_recovery_path config) in
  (match insert_request config ~runner_tick_sec (make_request ~schedule_id:"written-after" ()) with
   | Error (Persistence_failed _) -> ()
   | Error err -> fail ("expected Persistence_failed, got: " ^ store_error_to_string err)
   | Ok _ -> fail "a ledger with an infinite time was written");
  check string "the primary is untouched" primary_before
    (Workspace_core.read_text config (schedules_path config));
  check string "the mirror is untouched" mirror_before
    (Workspace_core.read_text config (schedules_recovery_path config))
;;

(* A schedule that ran and finished leaves the ledger a week after that wake,
   with its wakes. Its notes stay, and so does anything still being written
   about, still live, or never run. *)
let days_to_seconds days = float_of_int days *. 24.0 *. 60.0 *. 60.0

let retention_s = days_to_seconds Schedule_store.terminal_schedule_retention_days

let run_to_completion config ~schedule_id ~finished_at =
  ignore (store_ok "refresh" (refresh_due config ~now:201.0));
  let started = store_ok "start" (start_request config ~now:202.0 ~schedule_id) in
  ignore
    (store_ok "accept"
       (accept_running config ~now:finished_at ~attempt:started.attempt ()))
;;

let schedule_ids state =
  List.map (fun (r : Schedule_domain.schedule_request) -> r.schedule_id) state.schedules
  |> List.sort String.compare
;;

let test_a_finished_schedule_leaves_the_ledger_a_week_after_its_wake () =
  with_workspace
  @@ fun config ->
  List.iter
    (fun schedule_id -> ignore (insert_ok config (make_request ~schedule_id ())))
    [ "ran-long-ago"; "ran-but-written-about"; "cancelled-without-running" ];
  run_to_completion config ~schedule_id:"ran-long-ago" ~finished_at:203.0;
  run_to_completion config ~schedule_id:"ran-but-written-about" ~finished_at:204.0;
  (match cancel_request config ~schedule_id:"cancelled-without-running" with
   | Ok _ -> ()
   | Error err -> fail ("cancel: " ^ store_error_to_string err));
  let live = make_request ~schedule_id:"still-scheduled" () in
  ignore (insert_ok config live);
  let now = (read_state config).updated_at +. (retention_s *. 2.0) in
  note_on config ~schedule_id:"ran-long-ago" ~now:205.0;
  note_on config ~schedule_id:"ran-but-written-about" ~now:(now -. 3600.0);
  note_on config ~schedule_id:"ran-but-written-about" ~now:206.0;
  ignore (store_ok "retention refresh" (refresh_due config ~now));
  let state = read_state config in
  check (list string) "only the one whose wake is old and quiet is forgotten"
    [ "cancelled-without-running"; "ran-but-written-about"; "still-scheduled" ]
    (schedule_ids state);
  check (list string) "the forgotten schedule's wakes go with it" []
    (List.filter_map
       (fun (wake : Schedule_domain.wake_record) ->
          if String.equal wake.schedule_id "ran-long-ago" then Some wake.schedule_id else None)
       state.wakes);
  check int "and its note stays, because a note is not state" 1
    (List.length (read_notes_for_schedule config ~schedule_id:"ran-long-ago"));
  (* Nothing left to forget: the next tick writes nothing. *)
  let before = Workspace_core.read_text config (schedules_path config) in
  ignore (store_ok "quiet refresh" (refresh_due config ~now));
  check string "a tick with nothing to do leaves the ledger alone" before
    (Workspace_core.read_text config (schedules_path config))
;;

let test_cancelling_a_recurring_schedule_restarts_retention () =
  with_workspace @@ fun config ->
  let due_at = Unix.gettimeofday () -. days_to_seconds 17 in
  let recurrence = Interval { interval_sec = 30 * 24 * 60 * 60 } in
  let operator_id = "operator-cancel" and retired_id = "consumer-retired" in
  let ids = [ retired_id; operator_id ] in
  List.iter
    (fun schedule_id ->
       let request = make_request ~schedule_id ~recurrence () in
       ignore (insert_ok config { request with due_at }))
    ids;
  ignore (store_ok "refresh both occurrences" (refresh_due config ~now:due_at));
  List.iter
    (fun schedule_id ->
       let started = store_ok "start" (start_request config ~now:due_at ~schedule_id) in
       let next = store_ok "accept" (accept_running config ~now:(due_at +. 1.0)
         ~attempt:started.attempt ()) in
       check_status "recurrence is scheduled again" Scheduled next.status)
    ids;
  let cancelled = store_ok "cancel" (cancel_request config ~schedule_id:operator_id) in
  store_ok "retire consumer"
    (cancel_matching config
       ~should_cancel:(fun request -> String.equal request.schedule_id retired_id));
  let stored = Workspace_core.read_json config (finished_schedules_path config) in
  let persisted =
    Yojson.Safe.Util.member "schedules" stored |> Yojson.Safe.Util.to_list
    |> List.map (fun json ->
      match schedule_request_of_yojson json with
      | Ok request -> request
      | Error detail -> fail detail)
  in
  let cancellation_time schedule_id =
    let request = List.find
      (fun (request : schedule_request) -> String.equal request.schedule_id schedule_id)
      persisted in
    check_status "stored cancellation" Cancelled request.status;
    match request.cancelled_at with
    | None -> fail "cancellation time missing from the finished file"
    | Some at -> at
  in
  let operator_at = cancellation_time operator_id in
  let retired_at = cancellation_time retired_id in
  check (option (float 0.001)) "cancel returned the stored stamp"
    (Some operator_at) cancelled.cancelled_at;
  let latest = Float.max operator_at retired_at in
  let state, _ =
    store_ok "tick after cancel" (refresh_due config ~now:((read_state config).updated_at +. 1.0))
  in
  check (list string) "both cancels keep their schedule and wake" ids (schedule_ids state);
  check int "both old wakes are kept" 2 (List.length state.wakes);
  let state, _ =
    store_ok "tick past cancellation retention" (refresh_due config ~now:(latest +. retention_s +. 1.0))
  in
  check (list string) "both schedules expired after the cancellation window"
    [] (schedule_ids state);
  check int "both wakes were removed with their schedule" 0 (List.length state.wakes)
;;

let test_retention_ignores_retired_note_timestamps () =
  with_workspace @@ fun config ->
  let schedule_id = "uncommitted-note" in
  ignore (insert_ok config (make_request ~schedule_id ()));
  run_to_completion config ~schedule_id ~finished_at:203.0;
  let now = (read_state config).updated_at +. retention_s in
  let primary = schedules_path config in
  let with_retired_timestamp =
    match Workspace_core.read_json config primary with
    | `Assoc fields ->
      `Assoc (("note_last_written_at", `Assoc [ schedule_id, `Float now ]) :: fields)
    | _ -> fail "expected the schedule ledger object"
  in
  Workspace_core.write_text config primary (Yojson.Safe.to_string with_retired_timestamp);
  let state, _ = store_ok "retention refresh" (refresh_due config ~now) in
  check (list string) "without a committed note the old schedule is forgotten" []
    (schedule_ids state);
  (match Workspace_core.read_json config primary with
   | `Assoc fields ->
     check bool "next schedule write drops the old metadata" true
       (List.assoc_opt "note_last_written_at" fields = None)
   | _ -> fail "expected the schedule ledger object")
;;

let test_corrupt_note_log_keeps_terminal_schedules_and_marks_due_work () =
  with_workspace @@ fun config ->
  let terminal = "terminal-with-unreadable-history" in
  ignore (insert_ok config (make_request ~schedule_id:terminal ()));
  run_to_completion config ~schedule_id:terminal ~finished_at:203.0;
  let live = insert_ok config (make_request ~schedule_id:"new-due-work" ()) in
  let notes_path = schedule_notes_path config in
  let corrupt = "not a JSON note\n" in
  Workspace_core.write_text config notes_path corrupt;
  let now = (read_state config).updated_at +. retention_s in
  let state, changed = store_ok "refresh with corrupt notes" (refresh_due config ~now) in
  check int "due work still advances" 1 changed;
  (match find_schedule state ~schedule_id:live.schedule_id with
   | Some request -> check_status "new work is due" Due request.status
   | None -> fail "due work disappeared");
  check bool "terminal schedule stays until its notes can be read" true
    (Option.is_some (find_schedule state ~schedule_id:terminal));
  check string "the original note log is preserved" corrupt (Fs_compat.load_file notes_path);
  Unix.unlink notes_path;
  Unix.symlink (notes_path ^ ".missing") notes_path;
  let state, _ = store_ok "refresh with a refused note log binding" (refresh_due config ~now) in
  check bool "an unreadable binding cannot supply an empty history" true
    (Option.is_some (find_schedule state ~schedule_id:terminal))
;;

let test_retention_ignores_a_completed_wake_from_an_old_instance () =
  with_workspace @@ fun config ->
  let schedule_id = "reused-schedule-id" in
  let original = insert_ok config (make_request ~schedule_id ()) in
  run_to_completion config ~schedule_id ~finished_at:203.0;
  let state = read_state config in
  let replacement = make_request ~schedule_id () in
  check bool "fixture replaces the schedule definition" false
    (String.equal original.schedule_instance_id replacement.schedule_instance_id);
  write_attempt_fixture config { state with schedules = [ replacement ] };
  ignore (store_ok "cancel replacement" (cancel_request config ~schedule_id));
  let now = (read_state config).updated_at +. retention_s in
  let state, _ = store_ok "retention refresh" (refresh_due config ~now) in
  match find_schedule state ~schedule_id with
  | Some request ->
    check string "the current instance stays" replacement.schedule_instance_id
      request.schedule_instance_id;
    check_status "the replacement never ran" Cancelled request.status
  | None -> fail "a previous instance's wake erased a schedule that never ran"
;;

(* A clock behind the ledger's own last write judges no ages. *)
let test_a_clock_behind_the_ledger_forgets_nothing () =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ~schedule_id:"ran-long-ago" ()));
  run_to_completion config ~schedule_id:"ran-long-ago" ~finished_at:203.0;
  let state = read_state config in
  ignore
    (store_ok "refresh behind the ledger"
       (refresh_due config ~now:(state.updated_at -. (retention_s *. 2.0))));
  check (list string) "the schedule is still there" [ "ran-long-ago" ]
    (schedule_ids (read_state config))
;;

(* The window is the caller's to set, so one ledger read at one moment must
   give different answers for different windows. Two schedules of different
   ages make the pair of assertions discriminating: an implementation that
   ignores [retention_days], or that clamps it to the library's seven from
   either side, gets one of the two counts wrong.

     window 14, waited 10  -> keep   (a cap at 7 would forget)
     window  3, waited  5  -> forget (a floor at 7 would keep)

   The times are real ones. [bump_state] stamps [updated_at] with
   [Unix.gettimeofday ()] whatever the caller's clock says, and [refresh_due]
   judges no ages when [now] is behind that stamp, so a test on a small
   made-up timeline never reaches the retention pass at all. *)
let wide_window_days = 14

let narrow_window_days = 3

let days_since_the_older_wake = 10

let days_since_the_newer_wake = 5

let test_the_retention_window_is_the_callers_to_set () =
  with_workspace
  @@ fun config ->
  let anchor = Unix.gettimeofday () in
  let finished_days_ago days = anchor -. days_to_seconds days in
  let older = "wake-ten-days-back" and newer = "wake-five-days-back" in
  List.iter
    (fun schedule_id -> ignore (insert_ok config (make_request ~schedule_id ())))
    [ older; newer ];
  run_to_completion config ~schedule_id:older
    ~finished_at:(finished_days_ago days_since_the_older_wake);
  run_to_completion config ~schedule_id:newer
    ~finished_at:(finished_days_ago days_since_the_newer_wake);
  (* Past the ledger's own stamp, or the pass judges nothing. *)
  let now = Float.max (read_state config).updated_at (Unix.gettimeofday ()) +. 1.0 in
  let refresh_with retention_days =
    ignore
      (store_ok
         (Printf.sprintf "refresh at %d days" retention_days)
         (Schedule_store.refresh_due config ~now ~retention_days))
  in
  refresh_with wide_window_days;
  check (list string) "a window wider than both waits keeps both"
    [ newer; older ]
    (schedule_ids (read_state config));
  refresh_with narrow_window_days;
  check (list string) "a window narrower than both forgets both"
    []
    (schedule_ids (read_state config))
;;

(* A tick that marks nothing still forgets a schedule past the retention
   when a newer one is not: whether the pass has anything to forget is
   judged by the oldest finished schedule. *)
let days_since_the_recent_wake = 1

let test_a_quiet_tick_forgets_only_what_is_past_the_retention () =
  with_workspace
  @@ fun config ->
  let anchor = Unix.gettimeofday () in
  let finished_days_ago days = anchor -. days_to_seconds days in
  let older = "wake-ten-days-back" and recent = "wake-one-day-back" in
  List.iter
    (fun schedule_id -> ignore (insert_ok config (make_request ~schedule_id ())))
    [ older; recent ];
  run_to_completion config ~schedule_id:older
    ~finished_at:(finished_days_ago days_since_the_older_wake);
  run_to_completion config ~schedule_id:recent
    ~finished_at:(finished_days_ago days_since_the_recent_wake);
  let now = Float.max (read_state config).updated_at (Unix.gettimeofday ()) +. 1.0 in
  ignore
    (store_ok "the quiet refresh"
       (Schedule_store.refresh_due config ~now ~retention_days:narrow_window_days));
  check (list string) "only the schedule past the retention is forgotten" [ recent ]
    (schedule_ids (read_state config))
;;

(* A tick that expires a recurring schedule whose last wake is already past
   the retention forgets it in that same tick: the pass judges the schedules
   as the tick marked them, not as the ledger held them before. *)
let test_a_schedule_expired_past_the_retention_is_forgotten_in_that_tick () =
  with_workspace
  @@ fun config ->
  let anchor = Unix.gettimeofday () in
  let schedule_id = "expires-after-an-old-wake" in
  ignore
    (insert_ok config
       (make_request ~schedule_id ~expires_at:(anchor +. 1.0)
          ~recurrence:(Interval { interval_sec = 60 }) ()));
  run_to_completion config ~schedule_id
    ~finished_at:(anchor -. days_to_seconds days_since_the_older_wake);
  check (list string) "the finished run left the schedule waiting for its next time"
    [ schedule_id ]
    (schedule_ids (read_state config));
  let now = Float.max (read_state config).updated_at (Unix.gettimeofday ()) +. 2.0 in
  ignore
    (store_ok "the expiring refresh"
       (Schedule_store.refresh_due config ~now ~retention_days:narrow_window_days));
  check (list string) "the schedule it expired is forgotten in that tick" []
    (schedule_ids (read_state config))
;;

let suites =
  [ ( "retention and cache"
    , [ test_case "a finished schedule leaves the ledger a week after its wake" `Quick
            test_a_finished_schedule_leaves_the_ledger_a_week_after_its_wake
      ; test_case "cancelling a recurring schedule restarts retention" `Quick
            test_cancelling_a_recurring_schedule_restarts_retention
      ; test_case "the retention window is the caller's to set" `Quick
            test_the_retention_window_is_the_callers_to_set
      ; test_case "retention ignores retired note timestamps" `Quick
            test_retention_ignores_retired_note_timestamps
      ; test_case "corrupt note history suspends retention while due work advances" `Quick
            test_corrupt_note_log_keeps_terminal_schedules_and_marks_due_work
      ; test_case "retention requires a finished wake of the current instance" `Quick
            test_retention_ignores_a_completed_wake_from_an_old_instance
      ; test_case "a clock behind the ledger forgets nothing" `Quick
            test_a_clock_behind_the_ledger_forgets_nothing
      ; test_case "a quiet tick forgets only what is past the retention" `Quick
            test_a_quiet_tick_forgets_only_what_is_past_the_retention
      ; test_case "a schedule expired past the retention is forgotten in that tick" `Quick
            test_a_schedule_expired_past_the_retention_is_forgotten_in_that_tick
      ; test_case "a mutation encodes the ledger once on the pool" `Quick
            test_a_mutation_encodes_the_ledger_once_on_the_pool
      ; test_case "an unchanged ledger is decoded once" `Quick
            test_an_unchanged_ledger_is_decoded_once
      ; test_case "primary cache respects backend authority" `Quick
            test_primary_cache_respects_backend_authority
      ; test_case "a read that misses decodes on the pool" `Quick
            test_a_read_that_misses_decodes_on_the_pool
      ; test_case "a read after the store's own write decodes nothing" `Quick
            test_a_read_after_the_stores_own_write_decodes_nothing
      ; test_case "the state kept after a write is the state the file decodes to" `Quick
            test_the_state_kept_after_a_write_is_the_state_the_file_decodes_to
      ; test_case "note text and author survive publication" `Quick
            test_a_note_cannot_lose_its_text_or_author_at_publication
      ; test_case "a schedule time that is not finite is refused" `Quick
            test_a_schedule_time_that_is_not_finite_is_refused
      ; test_case "a ledger that cannot be encoded fails the write" `Quick
            test_a_ledger_that_cannot_be_encoded_fails_the_write_as_persistence
      ] )
  ]
