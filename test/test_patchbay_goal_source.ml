(* The Goal ledger as the patchbay reads it (stages RFC section 7.3). The
   reading tests write real rows through the Goal store and step through the
   file with Patchbay_goal_source.read; the routing tests hand it rows. *)
open Alcotest
open Masc
module Source = Patchbay_goal_source
module Cursor = Patchbay_goal_source.Cursor
module Row = Goal_event_row

let with_workspace run =
  let directory = Filename.temp_dir "patchbay-goal-source-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.clear_fs (); Fs_compat.remove_tree directory;
    Config_dir_resolver.reset ()) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      let config = Workspace.default_config directory in
      ignore (Workspace.init config ~agent_name:(Some "planner"));
      run config))

let flush config =
  match Goal_store.flush_pending_events config with
  | Ok () -> ()
  | Error detail -> fail ("flush: " ^ detail)

let create config title =
  match Goal_store.upsert_goal_with_events config ~actor:(Row.Person "planner") ~title
          ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"p" () with
  | Ok (goal, _, _) -> flush config; goal.id
  | Error error -> fail (Goal_store.write_error_to_string error)

(* One phase row, written and moved to the ledger the way a Goal write does. *)
let move config goal_id ~by action (phase : Goal_phase.t) =
  (match Goal_store.transact_goal config ~goal_id
           ~effects:(fun _ () -> [ Row.Phase_changed (Row.Public_action { action; by }) ])
           (fun current -> Ok ({ current with phase }, ())) with
   | Ok _ -> ()
   | Error error -> fail (Goal_store.write_error_to_string error));
  flush config

let path config = Goal_store.goal_events_path config
let length config = (Unix.stat (path config)).Unix.st_size

let append config text =
  Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o600 (path config)
    (fun out -> output_string out text)

let read ?window config cursor =
  let window = match window with Some window -> window | None -> Source.ledger_window ~path:(path config) in
  match Source.read window cursor with
  | Ok step -> step
  | Error error -> fail (Source.error_to_string error)

let read_error config cursor =
  match Source.read (Source.ledger_window ~path:(path config)) cursor with
  | Ok (Source.Row _ | Source.End _) -> fail "the read was expected to fail"
  | Error error -> error

let cursor_testable = testable (Fmt.of_to_string Cursor.to_string) Cursor.equal

let position_of = function
  | Cursor.After_line { position; line_sha256 = _ } -> position
  | Cursor.Start_of_file -> fail "expected a cursor after a line"

(* The ledger's last complete line, without its break. *)
let last_line config =
  let ledger = Fs_compat.load_file (path config) in
  let line_end = String.length ledger - 1 in
  let line_start = match String.rindex_from_opt ledger (line_end - 1) '\n' with
    | Some newline -> newline + 1
    | None -> 0 in
  String.sub ledger line_start (line_end - line_start)

(* A phase row as rows were written before they named their actor's kind:
   a Goal event this build does not read. *)
let old_phase_line ~event_id ~goal_id =
  Yojson.Safe.to_string
    (`Assoc
        [ "event_id", `String event_id; "goal_id", `String goal_id; "store_revision", `Int 9
        ; "ts", `String "2026-12-01T00:00:00Z"; "event_type", `String "goal_phase"
        ; "payload", `Assoc [ "phase", `String "verifying"; "actor", `String "keeper-a" ] ])

let end_cursor = function
  | Source.End { cursor } -> cursor
  | Source.Row _ -> fail "expected the end of the ledger"

let next_row = function
  | Source.Row { row; after } -> row, after
  | Source.End _ -> fail "expected a row"

let is_phase_row (row : Row.ledger_row) =
  match row.recorded with
  | Row.Phase_recorded _ -> true
  | Row.Created_recorded | Row.Updated_recorded | Row.Edited_recorded
  | Row.Proof_reopened_recorded | Row.Measured_recorded _ | Row.Criterion_reviewed_recorded _ ->
    false

(* {1 Reading} *)

(* A producer without a cursor starts after the last complete line, whatever
   it holds: what was written before it first ran never rings. A ledger that
   does not exist yet starts at its first byte. *)
let test_without_a_cursor_reading_starts_after_the_last_line () = with_workspace (fun config ->
  check cursor_testable "no ledger starts at its first byte" Cursor.Start_of_file
    (end_cursor (read config None));
  let goal_id = create config "Start after the past" in
  move config goal_id ~by:(Row.Keeper "keeper-a") Goal_phase.Public_action.Request_complete
    Goal_phase.Verifying;
  check cursor_testable "the cursor holds the last line and stands after it"
    (Cursor.after_line ~position:(length config) (last_line config)) (end_cursor (read config None));
  append config "not a ledger row\n";
  check cursor_testable "a last line that is not a row is the last line all the same"
    (Cursor.after_line ~position:(length config) "not a ledger row") (end_cursor (read config None)))

(* Each step reads the next row and stands after it; the step after it
   reaches the end at the same cursor. *)
let test_each_step_reads_the_next_row () = with_workspace (fun config ->
  let goal_id = create config "One row at a time" in
  let start = end_cursor (read config None) in
  move config goal_id ~by:(Row.Keeper "keeper-a") Goal_phase.Public_action.Request_complete
    Goal_phase.Verifying;
  let row, after = next_row (read config (Some start)) in
  check string "the row is the Goal's" goal_id row.goal_id;
  (match row.recorded with
   | Row.Phase_recorded { phase; actor_kind; actor_id; criterion_revision = _ } ->
     check string "phase" "verifying" (Goal_phase.to_string phase);
     check bool "keeper" true (actor_kind = Row.Keeper_actor);
     check string "actor id" "keeper-a" actor_id
   | Row.Created_recorded | Row.Updated_recorded | Row.Edited_recorded
   | Row.Proof_reopened_recorded | Row.Measured_recorded _ | Row.Criterion_reviewed_recorded _ ->
     fail "expected the phase row");
  check cursor_testable "the cursor holds the row's line and stands after it"
    (Cursor.after_line ~position:(length config) (last_line config)) after;
  check cursor_testable "the next step ends at the same cursor" after (end_cursor (read config (Some after))))

(* A ledger shorter than the cursor was cut or restored: the read stops. *)
let test_a_cursor_past_the_end_is_an_error () = with_workspace (fun config ->
  ignore (create config "Cut ledger");
  match end_cursor (read config None) with
  | Cursor.After_line { position; line_sha256 } ->
    (match read_error config (Some (Cursor.After_line { position = position + 64; line_sha256 })) with
     | Source.Cursor_past_end { position = at; length = _ } -> check int "position" (position + 64) at
     | Source.Ledger_unreadable _ | Source.Ledger_missing _ | Source.Cursor_off_row _
     | Source.Ledger_moved _ ->
       fail "expected Cursor_past_end")
  | Cursor.Start_of_file -> fail "the ledger has a row")

(* The line before the cursor must be the line it holds, and the cursor must
   stand just after a line break. *)
let test_a_cursor_that_does_not_follow_its_line_is_an_error () = with_workspace (fun config ->
  ignore (create config "Replaced ledger");
  match end_cursor (read config None) with
  | Cursor.After_line { position; line_sha256 = _ } ->
    let expect_off cursor =
      match read_error config (Some cursor) with
      | Source.Cursor_off_row _ -> ()
      | Source.Ledger_unreadable _ | Source.Ledger_missing _ | Source.Cursor_past_end _
      | Source.Ledger_moved _ ->
        fail "expected Cursor_off_row" in
    expect_off (Cursor.after_line ~position "another line");
    expect_off (Cursor.after_line ~position:(position - 1) "another line")
  | Cursor.Start_of_file -> fail "the ledger has a row")

(* Bytes after the last line break are not read. *)
let test_a_row_without_its_line_break_is_not_read () = with_workspace (fun config ->
  let goal_id = create config "Torn tail" in
  move config goal_id ~by:(Row.Keeper "keeper-a") Goal_phase.Public_action.Request_complete
    Goal_phase.Verifying;
  let last_row = last_line config in
  let ledger = Fs_compat.load_file (path config) in
  let before = String.sub ledger 0 (String.length ledger - String.length last_row - 1) in
  Fs_compat.invalidate_cached_writer (path config);
  Out_channel.with_open_bin (path config) (fun out ->
    output_string out before;
    output_string out last_row);
  let cursor = end_cursor (read config None) in
  check cursor_testable "the torn row is not read" cursor (end_cursor (read config (Some cursor)));
  append config "\n";
  let row, (_ : Cursor.t) = next_row (read config (Some cursor)) in
  check bool "the completed row is read" true (is_phase_row row))

(* A complete line that does not read as a ledger row is passed over: the
   step reads on to the row after it, and the cursor moves past the line, so
   the next step does not read it again. A Goal event this build cannot read
   is passed over the same way. *)
let test_a_line_that_is_not_a_row_is_passed_over () = with_workspace (fun config ->
  let goal_id = create config "Broken line" in
  let cursor = end_cursor (read config None) in
  append config "not a ledger row\n";
  append config (old_phase_line ~event_id:"old-row" ~goal_id ^ "\n");
  let passed = end_cursor (read config (Some cursor)) in
  check cursor_testable "the cursor moves past both lines"
    (Cursor.after_line ~position:(length config) (last_line config)) passed;
  move config goal_id ~by:(Row.Keeper "keeper-a") Goal_phase.Public_action.Request_complete
    Goal_phase.Verifying;
  let row, after = next_row (read config (Some cursor)) in
  check bool "the row after the lines is read" true (is_phase_row row);
  check int "the cursor stands after the row" (length config) (position_of after);
  let reads = ref [] in
  let window ~from ~with_previous =
    reads := from :: !reads;
    Source.ledger_window ~path:(path config) ~from ~with_previous in
  let (_ : Row.ledger_row), (_ : Cursor.t) = next_row (read ~window config (Some passed)) in
  check (list int) "a step from past the lines reads from there" [ position_of passed ] (List.rev !reads))

(* A step asks the ledger for the line its cursor holds and the lines after
   it: no line before that one is read, even one that is not a ledger row. *)
let test_a_step_reads_no_line_before_its_cursor () = with_workspace (fun config ->
  append config "an old line that is not a ledger row\n";
  let goal_id = create config "Read from the cursor" in
  move config goal_id ~by:(Row.Keeper "keeper-a") Goal_phase.Public_action.Request_complete
    Goal_phase.Verifying;
  let cursor = end_cursor (read config None) in
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Pause
    (Goal_phase.Paused Goal_phase.Resume_verifying);
  let reads = ref [] in
  let window ~from ~with_previous =
    reads := (from, with_previous) :: !reads;
    Source.ledger_window ~path:(path config) ~from ~with_previous in
  let (_ : Row.ledger_row), (_ : Cursor.t) = next_row (read ~window config (Some cursor)) in
  check (list (pair int bool)) "one read, at the cursor, with the line it holds"
    [ position_of cursor, true ] (List.rev !reads))

(* A cursor over a ledger that was removed names the removal, not a cut. *)
let test_a_removed_ledger_under_a_cursor_is_missing () = with_workspace (fun config ->
  ignore (create config "Removed ledger");
  let cursor = end_cursor (read config None) in
  Fs_compat.invalidate_cached_writer (path config);
  Sys.remove (path config);
  match read_error config (Some cursor) with
  | Source.Ledger_missing { cursor = named } -> check cursor_testable "the cursor" cursor named
  | Source.Ledger_unreadable _ | Source.Cursor_past_end _ | Source.Cursor_off_row _
  | Source.Ledger_moved _ ->
    fail "expected Ledger_missing")

(* A line passed over is checked again by the next locked read. When that
   read no longer finds it before the offset it ended at, the file changed
   under the step. *)
let test_a_ledger_that_changes_between_reads_is_moved () =
  let second_read ~starts_row ~previous_row =
    fun ~from ~with_previous:(_ : bool) ->
      match from with
      | 0 ->
        Ok (Source.Window { length = 40; rows_end = 40; starts_row = true; previous_row = None
                          ; next_row = Some ("not a ledger row", 17) })
      | _ -> Ok (Source.Window { length = 40; rows_end = 40; starts_row; previous_row; next_row = None }) in
  let expect_moved label window =
    match Source.read window (Some Cursor.Start_of_file) with
    | Error (Source.Ledger_moved { position }) -> check int (label ^ ": where the step was") 17 position
    | Error (Source.Ledger_unreadable _ | Source.Ledger_missing _ | Source.Cursor_past_end _
            | Source.Cursor_off_row _) ->
      fail (label ^ ": expected Ledger_moved")
    | Ok (Source.Row _ | Source.End _) -> fail (label ^ ": a changed ledger was read on") in
  expect_moved "the offset no longer starts a line" (second_read ~starts_row:false ~previous_row:None);
  expect_moved "another line ends at the offset"
    (second_read ~starts_row:true ~previous_row:(Some (0, "a different line")))

(* The reader reads what the Goal store writes: the creation row, a phase row
   by a service, and criterion review rows with their phase and outcome. *)
let test_rows_read_back_as_the_store_writes_them () = with_workspace (fun config ->
  let start = end_cursor (read config None) in
  let goal_id = create config "Read back" in
  move config goal_id ~by:(Row.Service "ci") Goal_phase.Public_action.Pause
    (Goal_phase.Paused Goal_phase.Resume_executing);
  List.iter (fun (request_id, verdict) ->
      (match Goal_store.transact_goal config ~goal_id
               ~effects:(fun (goal : Goal_store.goal) () ->
                 [ Row.Criterion_reviewed
                     { request_id; criterion_revision = goal.criterion_revision; verdict } ])
               (fun current -> Ok (current, ())) with
       | Ok _ -> ()
       | Error error -> fail (Goal_store.write_error_to_string error));
      flush config)
    [ "review-1", Row.Deferred; "review-2", Row.Superseded ];
  let rec rows cursor acc =
    match read config (Some cursor) with
    | Source.Row { row; after } -> rows after (row :: acc)
    | Source.End _ -> List.rev acc in
  let describe (row : Row.ledger_row) =
    match row.recorded with
    | Row.Created_recorded -> "created"
    | Row.Phase_recorded { phase; actor_kind; actor_id; criterion_revision = _ } ->
      Printf.sprintf "phase %s by %s:%s" (Goal_phase.to_string phase)
        (match actor_kind with
         | Row.Person_actor -> "person" | Row.Keeper_actor -> "keeper"
         | Row.Service_actor -> "service" | Row.Verification_run_actor -> "verification_run"
         | Row.Criterion_review_actor -> "criterion_review")
        actor_id
    | Row.Criterion_reviewed_recorded { phase; outcome; criterion_revision = _ } ->
      Printf.sprintf "reviewed at %s: %s" (Goal_phase.to_string phase)
        (match outcome with
         | Row.Review_viable -> "viable" | Row.Review_needs_revision -> "needs_revision"
         | Row.Review_deferred -> "deferred" | Row.Review_superseded -> "superseded")
    | Row.Updated_recorded -> "updated" | Row.Edited_recorded -> "edited"
    | Row.Proof_reopened_recorded -> "proof_reopened" | Row.Measured_recorded _ -> "measured" in
  check (list string) "every row, in order"
    [ "created"; "phase paused by service:ci"; "reviewed at paused: deferred"
    ; "reviewed at paused: superseded" ]
    (List.map describe (rows start [])))

(* {1 Routing} *)

let phase_row ?(goal_id = "goal-1") event_id (phase : Goal_phase.t) ~revision (actor_kind, actor_id) =
  { Row.event_id; goal_id; measurement_work = None
  ; recorded = Row.Phase_recorded { phase; criterion_revision = revision; actor_kind; actor_id } }

let signal_of (routed : Source.routed) =
  match routed.signal with
  | Some signal -> signal
  | None -> fail "expected the row to ring"

let fact (routed : Source.routed) =
  match (signal_of routed).fact with
  | Source.Phase_moved phase -> "phase_moved:" ^ Patchbay_signal.goal_phase_to_string phase
  | Source.Criterion_reviewed -> "criterion_reviewed"

let remembered (routed : Source.routed) =
  match routed.memory with
  | Source.Remember memory -> memory
  | Source.Forget -> fail "expected the Goal to be remembered"

let outside event_id = { Source.no_memory with outside_move = Some event_id }

let review_row ?(goal_id = "goal-1") event_id ~revision outcome =
  { Row.event_id; goal_id; measurement_work = None
  ; recorded = Row.Criterion_reviewed_recorded
        { phase = Goal_phase.Executing; criterion_revision = revision; outcome } }

let digest ~revision ~outside_move ~review =
  Source.revision_digest ~goal_id:"goal-1" ~phase:Goal_phase.Executing ~criterion_revision:revision
    ~outside_move ~review

(* A Keeper's move rings with the Keeper as its actor and leaves the last
   outside move as it was. *)
let test_a_keeper_move_names_the_keeper () =
  let routed = Source.route ~memory:(outside "outside-0")
      (phase_row "e1" Goal_phase.Verifying ~revision:"r1" (Row.Keeper_actor, "keeper-a")) in
  check string "the row's event id" "e1" (signal_of routed).event_id;
  check string "the fact" "phase_moved:verifying" (fact routed);
  check (option string) "the Keeper is the actor" (Some "keeper-a") (signal_of routed).actor;
  check (option string) "the outside move stays" (Some "outside-0") (remembered routed).outside_move

(* A person or a service moves the Goal from outside the loop. The row names
   no actor, so a cable that excludes its actor never holds back a Keeper
   whose name the person shares. *)
let test_an_outside_move_names_no_actor () =
  List.iter (fun (kind, label) ->
      let routed = Source.route ~memory:Source.no_memory
          (phase_row "e2" Goal_phase.Executing ~revision:"r1" (kind, "keeper-a")) in
      check (option string) (label ^ " names no actor") None (signal_of routed).actor;
      check (option string) (label ^ " is the last outside move") (Some "e2")
        (remembered routed).outside_move;
      check string (label ^ " rings executing") "phase_moved:executing" (fact routed))
    [ Row.Person_actor, "a person named like a Keeper"; Row.Service_actor, "a service" ];
  List.iter (fun (kind, label) ->
      let routed = Source.route ~memory:(outside "outside-0")
          (phase_row "e3" Goal_phase.Executing ~revision:"r1" (kind, "run-1")) in
      check (option string) (label ^ " names no actor") None (signal_of routed).actor;
      check (option string) (label ^ " is inside the loop") (Some "outside-0")
        (remembered routed).outside_move)
    [ Row.Verification_run_actor, "a verification run"; Row.Criterion_review_actor, "a criterion review" ]

(* A criterion review rings out.criterion_reviewed with the revision of the
   Goal it left; it names no actor, is no outside move, and is the Goal's
   last review. *)
let test_a_criterion_review_rings_with_its_goal_revision () =
  let routed = Source.route ~memory:(outside "outside-0")
      (review_row "review" ~revision:"r1" Row.Review_needs_revision) in
  check string "the fact" "criterion_reviewed" (fact routed);
  check (option string) "no actor" None (signal_of routed).actor;
  check (option string) "the outside move stays" (Some "outside-0") (remembered routed).outside_move;
  check (option string) "the last review"
    (Some ("r1 " ^ Source.review_verdict_to_string Source.Verdict_needs_revision))
    (Option.map
       (fun (last : Source.last_review) ->
         last.criterion_revision ^ " " ^ Source.review_verdict_to_string last.verdict)
       (remembered routed).last_review);
  check string "the Goal's revision"
    (digest ~revision:"r1" ~outside_move:(Some "outside-0")
       ~review:(Source.Reviewed Source.Verdict_needs_revision))
    (signal_of routed).revision_digest

(* Creation, update, edit, proof reopen and measurement rows ring nothing;
   the producer reads past them. *)
let test_rows_the_producer_reads_past () =
  List.iter (fun (recorded, label) ->
      let routed = Source.route ~memory:(outside "outside-0")
          { Row.event_id = label; goal_id = "goal-1"; recorded; measurement_work = None } in
      check bool (label ^ " rings nothing") true (Option.is_none routed.signal);
      check (option string) (label ^ " keeps the outside move") (Some "outside-0")
        (remembered routed).outside_move)
    [ Row.Created_recorded, "created"; Row.Updated_recorded, "updated"; Row.Edited_recorded, "edited"
    ; Row.Proof_reopened_recorded, "proof_reopened"; Row.Measured_recorded {criterion_revision="r1"; observed_value="1"; evidence="note:one"}, "measured" ]

(* Moves inside the loop that come back to a phase give it the digest it had;
   an outside resume and a new criterion revision give it a new one. *)
let test_the_goal_revision_moves_only_from_outside () =
  let step (previous : Source.routed) row = Source.route ~memory:(remembered previous) row in
  let started = Source.route ~memory:Source.no_memory
      (phase_row "e0" Goal_phase.Executing ~revision:"r1" (Row.Person_actor, "operator")) in
  let executing = (signal_of started).revision_digest in
  let requested = step started (phase_row "e1" Goal_phase.Verifying ~revision:"r1" (Row.Keeper_actor, "keeper-a")) in
  check bool "verifying has its own digest" false (String.equal executing (signal_of requested).revision_digest);
  let refuted = step requested
      (phase_row "e2" Goal_phase.Executing ~revision:"r1" (Row.Verification_run_actor, "run-1")) in
  check string "a refuted proof brings back the executing digest" executing (signal_of refuted).revision_digest;
  let paused = step refuted
      (phase_row "e3" (Goal_phase.Paused Goal_phase.Resume_executing) ~revision:"r1" (Row.Person_actor, "operator")) in
  let resumed = step paused
      (phase_row "e4" Goal_phase.Executing ~revision:"r1" (Row.Person_actor, "operator")) in
  check bool "an outside resume gives executing a new digest" false
    (String.equal executing (signal_of resumed).revision_digest);
  check bool "a new criterion revision gives a new digest" false
    (String.equal (signal_of resumed).revision_digest
       (digest ~revision:"r2" ~outside_move:(remembered resumed).outside_move ~review:Source.Not_reviewed))

(* A review that ends another way gives the Goal a new revision, so a cable
   rings again; the same ending gives the same one. A move after the review
   carries it while the criterion is the one it judged. *)
let test_a_review_ending_is_part_of_the_revision () =
  let step (previous : Source.routed) row = Source.route ~memory:(remembered previous) row in
  let deferred = Source.route ~memory:Source.no_memory (review_row "v1" ~revision:"r1" Row.Review_deferred) in
  let deferred_again = step deferred (review_row "v2" ~revision:"r1" Row.Review_deferred) in
  check string "the same ending keeps the revision" (signal_of deferred).revision_digest
    (signal_of deferred_again).revision_digest;
  let viable = step deferred_again (review_row "v3" ~revision:"r1" Row.Review_viable) in
  check bool "another ending changes it" false
    (String.equal (signal_of deferred).revision_digest (signal_of viable).revision_digest);
  let moved = step viable (phase_row "e1" Goal_phase.Executing ~revision:"r1" (Row.Keeper_actor, "keeper-a")) in
  check string "a move under the judged criterion carries the review"
    (digest ~revision:"r1" ~outside_move:None ~review:(Source.Reviewed Source.Verdict_viable))
    (signal_of moved).revision_digest;
  let edited = step moved (phase_row "e2" Goal_phase.Executing ~revision:"r2" (Row.Person_actor, "operator")) in
  check string "a new criterion has no review yet"
    (digest ~revision:"r2" ~outside_move:(Some "e2") ~review:Source.Not_reviewed)
    (signal_of edited).revision_digest;
  let reviewed = step edited (review_row "v4" ~revision:"r2" Row.Review_needs_revision) in
  check bool "its review changes the revision the edit gave" false
    (String.equal (signal_of edited).revision_digest (signal_of reviewed).revision_digest)

(* Completed and Dropped leave the Goal's memory behind; the other phases
   keep it. *)
let test_a_completed_or_dropped_goal_is_forgotten () =
  List.iter (fun (phase, label, forgets) ->
      let routed = Source.route ~memory:(outside "outside-0")
          (phase_row "e1" phase ~revision:"r1" (Row.Keeper_actor, "keeper-a")) in
      let forgot = match routed.memory with Source.Forget -> true | Source.Remember _ -> false in
      check bool (label ^ " rings") true (Option.is_some routed.signal);
      check bool (label ^ " forgets the Goal") forgets forgot)
    [ Goal_phase.Completed, "completed", true
    ; Goal_phase.Dropped, "dropped", true
    ; Goal_phase.Executing, "executing", false
    ; Goal_phase.Verifying, "verifying", false
    ; Goal_phase.Awaiting_confirmation, "awaiting confirmation", false
    ; Goal_phase.Paused Goal_phase.Resume_executing, "paused", false
    ; Goal_phase.Blocked Goal_phase.Resume_executing, "blocked", false
    ]

(* A superseded review judged a criterion the Goal no longer has; the review
   of the new criterion is the one that rings. *)
let test_a_superseded_review_rings_nothing () =
  let routed = Source.route ~memory:(outside "outside-0")
      (review_row "review" ~revision:"r0" Row.Review_superseded) in
  check bool "it rings nothing" true (Option.is_none routed.signal);
  check (option string) "the outside move stays" (Some "outside-0") (remembered routed).outside_move;
  check bool "it is no last review" true (Option.is_none (remembered routed).last_review)

(* Every verdict keeps its ledger spelling both ways. *)
let test_a_review_verdict_keeps_its_spelling () =
  List.iter (fun (verdict, outcome) ->
      let spelled = Source.review_verdict_to_string verdict in
      check string "the ledger's spelling" (Row.review_outcome_to_string outcome) spelled;
      check bool (spelled ^ " reads back") true
        (match Source.review_verdict_of_string spelled with
         | Some read -> String.equal (Source.review_verdict_to_string read) spelled
         | None -> false))
    [ Source.Verdict_viable, Row.Review_viable
    ; Source.Verdict_needs_revision, Row.Review_needs_revision
    ; Source.Verdict_deferred, Row.Review_deferred ];
  check bool "superseded is no verdict" true
    (Option.is_none (Source.review_verdict_of_string (Row.review_outcome_to_string Row.Review_superseded)))

(* {1 Cursor} *)

(* The cursor keeps its shape through JSON, and a cursor that could not have
   been written is refused. *)
let test_a_cursor_keeps_its_shape_through_json () =
  List.iter (fun cursor ->
      match Cursor.of_yojson (Cursor.to_yojson cursor) with
      | Ok read_back -> check cursor_testable "round trip" cursor read_back
      | Error detail -> fail detail)
    [ Cursor.Start_of_file; Cursor.after_line ~position:128 "a line" ];
  List.iter (fun (label, json) ->
      match Cursor.of_yojson (Yojson.Safe.from_string json) with
      | Ok (_ : Cursor.t) -> fail (label ^ " was read")
      | Error (_ : string) -> ())
    [ "another kind", {|{"kind":"end_of_file"}|}
    ; "an extra field", {|{"kind":"start_of_file","position":1}|}
    ; "a missing field", {|{"kind":"after_line","position":1}|}
    ; "position 0", {|{"kind":"after_line","position":0,"line_sha256":"ab"}|}
    ; "a blank digest", {|{"kind":"after_line","position":3,"line_sha256":" "}|}
    ; "a repeated field", {|{"kind":"after_line","position":3,"position":3,"line_sha256":"ab"}|} ]

(* {1 Ports} *)

(* A Goal back at executing rings out.executing beside out.phase_changed,
   and a criterion review rings out.criterion_reviewed. *)
let test_the_executing_port_and_the_review_fact () =
  let ports fact = List.map Patchbay_first_class.out_port_to_string (Patchbay_signal.out_ports_of_fact fact) in
  check (list string) "a move to executing" [ "phase_changed"; "executing" ]
    (ports (Patchbay_signal.Goal_phase_changed Patchbay_signal.Goal_executing));
  check (list string) "a criterion review" [ "criterion_reviewed" ] (ports Patchbay_signal.Goal_criterion_reviewed);
  check bool "out.criterion_reviewed hears the review" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_goal_criterion_reviewed
       Patchbay_signal.Goal_criterion_reviewed);
  check bool "out.phase_changed does not" false
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_goal_phase_changed
       Patchbay_signal.Goal_criterion_reviewed);
  List.iter (fun jack ->
      match Patchbay_first_class.parse_out_jack jack with
      | Ok parsed -> check string "the jack prints as it parses" jack (Patchbay_first_class.out_jack_to_string parsed)
      | Error detail -> fail (jack ^ ": " ^ detail))
    [ "goal:goal-1.out.executing"; "domain:goals.out.executing" ]

let () =
  run "patchbay_goal_source"
    [ ( "read",
        [ test_case "without a cursor, reading starts after the last line" `Quick
            test_without_a_cursor_reading_starts_after_the_last_line
        ; test_case "each step reads the next row" `Quick test_each_step_reads_the_next_row
        ; test_case "a cursor past the end is an error" `Quick test_a_cursor_past_the_end_is_an_error
        ; test_case "a cursor that does not follow its line is an error" `Quick
            test_a_cursor_that_does_not_follow_its_line_is_an_error
        ; test_case "a row without its line break is not read" `Quick
            test_a_row_without_its_line_break_is_not_read
        ; test_case "a line that is not a row is passed over" `Quick
            test_a_line_that_is_not_a_row_is_passed_over
        ; test_case "a step reads no line before its cursor" `Quick
            test_a_step_reads_no_line_before_its_cursor
        ; test_case "a removed ledger under a cursor is missing" `Quick
            test_a_removed_ledger_under_a_cursor_is_missing
        ; test_case "a ledger that changes between reads is moved" `Quick
            test_a_ledger_that_changes_between_reads_is_moved
        ; test_case "rows read back as the store writes them" `Quick
            test_rows_read_back_as_the_store_writes_them
        ] )
    ; ( "route",
        [ test_case "a keeper move names the keeper" `Quick test_a_keeper_move_names_the_keeper
        ; test_case "an outside move names no actor" `Quick test_an_outside_move_names_no_actor
        ; test_case "a criterion review rings with its goal revision" `Quick
            test_a_criterion_review_rings_with_its_goal_revision
        ; test_case "rows the producer reads past" `Quick test_rows_the_producer_reads_past
        ; test_case "the goal revision moves only from outside" `Quick
            test_the_goal_revision_moves_only_from_outside
        ; test_case "a superseded review rings nothing" `Quick test_a_superseded_review_rings_nothing
        ; test_case "a review ending is part of the revision" `Quick
            test_a_review_ending_is_part_of_the_revision
        ; test_case "a completed or dropped goal is forgotten" `Quick
            test_a_completed_or_dropped_goal_is_forgotten
        ; test_case "a review verdict keeps its spelling" `Quick
            test_a_review_verdict_keeps_its_spelling
        ] )
    ; ( "cursor",
        [ test_case "a cursor keeps its shape through JSON" `Quick
            test_a_cursor_keeps_its_shape_through_json
        ] )
    ; ( "ports",
        [ test_case "the executing port and the review fact" `Quick
            test_the_executing_port_and_the_review_fact
        ] ) ]
