(* The Goal ledger producer (stages RFC section 7.3). Goal rows are written
   through the Goal store, a patch draws a cable from a goal:<id> jack into a
   Keeper's inbox, and the producer hands the rows to the engine. *)
open Alcotest
open Masc
module Producer = Patchbay_goal_producer
module Source = Patchbay_goal_source
module Cursor = Patchbay_goal_source.Cursor
module Row = Goal_event_row

let with_workspace run =
  let directory = Filename.temp_dir "patchbay-goal-producer-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.clear_fs (); Fs_compat.remove_tree directory;
    Config_dir_resolver.reset ()) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      let config = Workspace.default_config directory in
      ignore (Workspace.init config ~agent_name:(Some "planner"));
      run env config))

let config_root (config : Workspace.config) =
  Config_dir_resolver.config_root_path_for_base_path ~base_path:config.base_path

let producer_path config = Patchbay_runtime.goal_producer_file_path ~config_root:(config_root config)
let ledger_path config = Goal_store.goal_events_path config

let read_text path =
  if Sys.file_exists path then Some (In_channel.with_open_bin path In_channel.input_all) else None

let write_text path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out text)

let flush config =
  match Goal_store.flush_pending_events config with
  | Ok () -> ()
  | Error detail -> fail ("flush: " ^ detail)

let create config =
  match Goal_store.upsert_goal_with_events config ~actor:(Row.Person "planner") ~title:"Ring the jack"
          ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"p" () with
  | Ok (goal, _, _) -> flush config; goal.id
  | Error error -> fail (Goal_store.write_error_to_string error)

(* One phase row, moved to the ledger the way a Goal write does. *)
let move config goal_id ~by action (phase : Goal_phase.t) =
  (match Goal_store.transact_goal config ~goal_id
           ~effects:(fun _ () -> [ Row.Phase_changed (Row.Public_action { action; by }) ])
           (fun current -> Ok ({ current with phase }, ())) with
   | Ok _ -> ()
   | Error error -> fail (Goal_store.write_error_to_string error));
  flush config

let paused = Goal_phase.Paused Goal_phase.Resume_executing

(* Away and back to executing: two phase rows by one caller. *)
let round_trip config goal_id ~by =
  move config goal_id ~by Goal_phase.Public_action.Pause paused;
  move config goal_id ~by Goal_phase.Public_action.Resume Goal_phase.Executing

let review config goal_id ~request_id verdict =
  (match Goal_store.transact_goal config ~goal_id
           ~effects:(fun (goal : Goal_store.goal) () ->
             [ Row.Criterion_reviewed
                 { request_id; criterion_revision = goal.criterion_revision; verdict } ])
           (fun current -> Ok (current, ())) with
   | Ok _ -> ()
   | Error error -> fail (Goal_store.write_error_to_string error));
  flush config

(* The ledger's last complete line, without its break. *)
let last_line config =
  let ledger = Fs_compat.load_file (ledger_path config) in
  let line_end = String.length ledger - 1 in
  let line_start = match String.rindex_from_opt ledger (line_end - 1) '\n' with
    | Some newline -> newline + 1
    | None -> 0 in
  String.sub ledger line_start (line_end - line_start)

let last_row config =
  match Row.ledger_row_of_line (last_line config) with
  | Ok row -> row
  | Error detail -> fail ("the last ledger line: " ^ detail)

(* The criterion revision a phase row records. *)
let criterion_revision_of (row : Row.ledger_row) =
  match row.recorded with
  | Row.Phase_recorded { criterion_revision; phase = _; actor_kind = _; actor_id = _ } ->
    criterion_revision
  | Row.Created_recorded | Row.Updated_recorded | Row.Edited_recorded
  | Row.Proof_reopened_recorded | Row.Measured_recorded | Row.Criterion_reviewed_recorded _ ->
    fail "expected a phase row"

let ledger_end config =
  Cursor.after_line ~position:(Unix.stat (ledger_path config)).Unix.st_size (last_line config)

let write_patch config ~goal_id ~port =
  write_text (Filename.concat (Filename.concat (config_root config) "patches") "goal.toml")
    (Printf.sprintf
       "[patch]\nname = \"Goal\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n\
        [[cables]]\nid = \"c-goal\"\nfrom = \"goal:%s.out.%s\"\nto = \"keeper:alpha.in.inbox\"\n\
        wake = \"now\"\nwhen = \"any\"\nexclude_actor = false\n"
       goal_id port)

let catch_up config =
  match Producer.catch_up ~config () with
  | Ok effects -> effects
  | Error detail -> fail ("catch_up: " ^ detail)

(* The events the engine woke Keeper alpha with, in ledger order. *)
let wakes effects =
  List.filter_map (function
      | Patchbay_engine.Wake_keeper { keeper_name; envelope; cable_id = _; wake = _ } ->
        check string "the cable's Keeper" "alpha" keeper_name;
        Some envelope
      | Patchbay_engine.Enqueued_group_inbox _ | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _ | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _ | Patchbay_engine.Trigger_fusion_deliberate _ -> None)
    effects

let event_ids effects =
  List.map (fun (envelope : Patchbay_signal.trigger_envelope) -> envelope.event_id) (wakes effects)

let goal_revision (envelope : Patchbay_signal.trigger_envelope) =
  match envelope.refs with
  | [ pointer ] ->
    check string "a goal pointer" "goal" (Patchbay_first_class.payload_ref_kind_to_string pointer.kind);
    pointer.revision_digest
  | [] | _ :: _ :: _ -> fail "a Goal event carries one goal pointer"

let schedule_count config =
  match Schedule_store.read_state_result config with
  | Ok state -> List.length state.schedules
  | Error error -> fail (Schedule_store.read_error_to_string error)

let cursor_in config =
  match read_text (producer_path config) with
  | None -> fail "the producer file is missing"
  | Some text ->
    (match Yojson.Safe.from_string text with
     | `Assoc fields ->
       (match List.assoc_opt "cursor" fields with
        | Some json ->
          (match Cursor.of_yojson json with Ok cursor -> cursor | Error detail -> fail detail)
        | None -> fail "the producer file has no cursor")
     | _ -> fail "the producer file is not an object")

let cursor_testable = testable (Fmt.of_to_string Cursor.to_string) Cursor.equal

(* A person's resume writes an executing row; the producer hands it to the
   engine, the cable from goal:<id>.out.executing wakes the Keeper, and the
   wake carries the row's id and the Goal's revision. *)
let test_a_ledger_row_wakes_the_keeper_on_its_cable () = with_workspace (fun _ config ->
  let goal_id = create config in
  check (list string) "the first pass starts at the end" [] (event_ids (catch_up config));
  write_patch config ~goal_id ~port:"executing";
  round_trip config goal_id ~by:(Row.Person "operator");
  let resumed = last_row config in
  let criterion_revision = criterion_revision_of resumed in
  let effects = catch_up config in
  check (list string) "one wake, named by the executing row" [ resumed.event_id ] (event_ids effects);
  let envelope = List.hd (wakes effects) in
  check string "from the Goal" ("goal:" ^ goal_id)
    (Patchbay_first_class.module_addr_to_string envelope.source);
  check (option string) "a person is no actor" None envelope.actor;
  check string "the Goal's revision after the person's resume"
    (Source.revision_digest ~goal_id ~phase:Goal_phase.Executing ~criterion_revision
       ~outside_move:(Some resumed.event_id))
    (goal_revision envelope);
  check int "the wake is scheduled" 1 (schedule_count config);
  check cursor_testable "the cursor stands at the ledger's end" (ledger_end config) (cursor_in config))

(* The engine refuses the event while its state cannot be read: the pass
   fails and the producer file keeps the cursor before the row. Once the
   engine reads its state, the next pass hands the same rows on. *)
let test_the_cursor_moves_only_after_the_engine_saves () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  let before = read_text (producer_path config) in
  write_patch config ~goal_id ~port:"executing";
  round_trip config goal_id ~by:(Row.Person "operator");
  let state_path = Patchbay_runtime.state_file_path ~config_root:(config_root config) in
  write_text state_path "{ not the engine state";
  (match Producer.catch_up ~config () with
   | Ok _ -> fail "the engine could not read its state"
   | Error (_ : string) -> ());
  check (option string) "the producer file is as it was" before (read_text (producer_path config));
  check (option string) "the engine state is not rewritten" (Some "{ not the engine state")
    (read_text state_path);
  Sys.remove state_path;
  let resumed = last_row config in
  check (list string) "the next pass wakes for the executing row" [ resumed.event_id ]
    (event_ids (catch_up config));
  check cursor_testable "and moves the cursor to the end" (ledger_end config) (cursor_in config))

(* With no file, the producer starts after the last complete line: rows
   written before it first ran never ring. *)
let test_without_a_file_the_producer_starts_at_the_end () = with_workspace (fun _ config ->
  let goal_id = create config in
  write_patch config ~goal_id ~port:"executing";
  round_trip config goal_id ~by:(Row.Person "operator");
  check (list string) "the rows before the first pass ring nothing" [] (event_ids (catch_up config));
  check cursor_testable "the file holds the ledger's end" (ledger_end config) (cursor_in config);
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  let resumed = last_row config in
  check (list string) "a row after it rings" [ resumed.event_id ] (event_ids (catch_up config)))

(* A cursor the ledger no longer bears out moves to the ledger's end: the
   rows before that end never ring, the next row does, and the outside moves
   the file held stay. *)
let test_a_bad_cursor_moves_to_the_end () =
  List.iter (fun (label, bad_cursor) -> with_workspace (fun _ config ->
      let goal_id = create config in
      ignore (catch_up config);
      write_patch config ~goal_id ~port:"executing";
      let start = cursor_in config in
      round_trip config goal_id ~by:(Row.Person "operator");
      write_text (producer_path config)
        (Yojson.Safe.to_string
           (`Assoc [ "cursor", Cursor.to_yojson (bad_cursor start)
                   ; "outside_moves", `Assoc [ goal_id, `String "outside-0" ] ]));
      check (list string) (label ^ ": nothing before the end rings") [] (event_ids (catch_up config));
      check cursor_testable (label ^ ": the cursor stands at the end") (ledger_end config) (cursor_in config);
      round_trip config goal_id ~by:(Row.Keeper "keeper-a");
      let effects = catch_up config in
      let resumed = last_row config in
      check (list string) (label ^ ": the next row rings") [ resumed.event_id ] (event_ids effects);
      let criterion_revision = criterion_revision_of resumed in
      check string (label ^ ": the outside move the file held stays")
        (Source.revision_digest ~goal_id ~phase:Goal_phase.Executing ~criterion_revision
           ~outside_move:(Some "outside-0"))
        (goal_revision (List.hd (wakes effects)))))
    [ ( "a cursor off its line"
      , function
        | Cursor.After_line { position; line_sha256 = _ } ->
          Cursor.After_line { position; line_sha256 = "another line" }
        | Cursor.Start_of_file -> fail "the ledger has rows" )
    ; ( "a cursor past the end"
      , function
        | Cursor.After_line { position; line_sha256 } ->
          Cursor.After_line { position = position + 100_000; line_sha256 }
        | Cursor.Start_of_file -> fail "the ledger has rows" ) ]

(* A file this module did not write is refused and left as it is. *)
let test_a_malformed_file_is_refused () =
  List.iter (fun text -> with_workspace (fun _ config ->
      write_text (producer_path config) text;
      (match Producer.catch_up ~config () with
       | Ok _ -> fail ("read: " ^ text)
       | Error (_ : string) -> ());
      check (option string) "left as it is" (Some text) (read_text (producer_path config))))
    [ "not json"
    ; {|{"cursor":{"kind":"start_of_file"}}|}
    ; {|{"cursor":{"kind":"start_of_file"},"outside_moves":{"g":7}}|}
    ; {|{"cursor":{"kind":"start_of_file"},"outside_moves":{},"seen":1}|} ]

(* A row without its line break is not read; once the break is written, the
   row rings. *)
let test_a_row_without_its_line_break_waits () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:"executing";
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Pause paused;
  ignore (catch_up config);
  let before_resume = cursor_in config in
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Resume Goal_phase.Executing;
  let resumed = last_row config in
  let ledger = Fs_compat.load_file (ledger_path config) in
  Fs_compat.invalidate_cached_writer (ledger_path config);
  Out_channel.with_open_bin (ledger_path config) (fun out ->
    output_string out (String.sub ledger 0 (String.length ledger - 1)));
  check (list string) "the torn row rings nothing" [] (event_ids (catch_up config));
  check cursor_testable "the cursor stays before it" before_resume (cursor_in config);
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 (ledger_path config)
    (fun out -> output_string out "\n");
  check (list string) "the completed row rings" [ resumed.event_id ] (event_ids (catch_up config)))

(* A superseded review judged a criterion the Goal no longer has, so it
   rings nothing; the review after it rings. *)
let test_a_superseded_review_does_not_ring () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:"criterion_reviewed";
  review config goal_id ~request_id:"review-1" Row.Superseded;
  review config goal_id ~request_id:"review-2" (Row.Viable { reason = "measurable" });
  let viable = last_row config in
  check (list string) "only the viable review rings" [ viable.event_id ] (event_ids (catch_up config)))

(* Keeper moves that come back to executing keep the Goal's revision, so the
   held cable does not wake again. A person's resume gives it a new one, and
   the producer remembers that resume in its file for the passes after. *)
let test_an_outside_move_changes_the_revision () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:"executing";
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  let first = catch_up config in
  check int "the first return wakes" 1 (List.length (wakes first));
  check (option string) "the Keeper is the actor" (Some "keeper-a") (List.hd (wakes first)).actor;
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  check (list string) "a Keeper loop back to executing wakes no one" [] (event_ids (catch_up config));
  round_trip config goal_id ~by:(Row.Person "operator");
  let outside = catch_up config in
  check int "a person's resume wakes again" 1 (List.length (wakes outside));
  check bool "with a new revision" false
    (String.equal (goal_revision (List.hd (wakes first))) (goal_revision (List.hd (wakes outside))));
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  check (list string) "the resume stays in the revision on the next pass" []
    (event_ids (catch_up config));
  check int "two wakes in all" 2 (schedule_count config))

(* A server that stops after the engine saved and before the producer file
   was saved reads the rows again. The engine holds the same revision on the
   same cable, so the Keeper is not woken twice. *)
let test_reading_a_row_again_does_not_wake_twice () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:"executing";
  let before = Option.get (read_text (producer_path config)) in
  round_trip config goal_id ~by:(Row.Person "operator");
  check int "the first read wakes" 1 (List.length (wakes (catch_up config)));
  write_text (producer_path config) before;
  check (list string) "the second read of the same rows wakes no one" []
    (event_ids (catch_up config));
  check int "one wake in all" 1 (schedule_count config);
  check cursor_testable "the cursor is at the end again" (ledger_end config) (cursor_in config))

(* The started producer reads at once, and a Goal write asks it for a pass:
   no one calls catch_up. *)
let test_a_goal_write_wakes_the_started_producer () = with_workspace (fun env config ->
  let clock = Eio.Stdenv.clock env in
  let rec wait_for label ready tries =
    if ready () then ()
    else if tries = 0 then fail ("waited too long for " ^ label)
    else (Eio.Time.sleep clock 0.01; wait_for label ready (tries - 1)) in
  let goal_id = create config in
  match
    Eio.Switch.run (fun sw ->
        let (_ : Producer.t) = Producer.start ~sw ~config in
        wait_for "the first pass" (fun () -> Sys.file_exists (producer_path config)) 500;
        write_patch config ~goal_id ~port:"executing";
        round_trip config goal_id ~by:(Row.Person "operator");
        wait_for "the wake" (fun () -> schedule_count config = 1) 500;
        raise Exit)
  with
  | () -> fail "the switch ended without the producer"
  | exception Exit -> check cursor_testable "the cursor is at the end" (ledger_end config) (cursor_in config))

let () =
  run "patchbay_goal_producer"
    [ ( "catch_up",
        [ test_case "a ledger row wakes the keeper on its cable" `Quick
            test_a_ledger_row_wakes_the_keeper_on_its_cable
        ; test_case "the cursor moves only after the engine saves" `Quick
            test_the_cursor_moves_only_after_the_engine_saves
        ; test_case "without a file the producer starts at the end" `Quick
            test_without_a_file_the_producer_starts_at_the_end
        ; test_case "a bad cursor moves to the end" `Quick test_a_bad_cursor_moves_to_the_end
        ; test_case "a malformed file is refused" `Quick test_a_malformed_file_is_refused
        ; test_case "a row without its line break waits" `Quick test_a_row_without_its_line_break_waits
        ; test_case "a superseded review does not ring" `Quick test_a_superseded_review_does_not_ring
        ; test_case "an outside move changes the revision" `Quick
            test_an_outside_move_changes_the_revision
        ; test_case "reading a row again does not wake twice" `Quick
            test_reading_a_row_again_does_not_wake_twice
        ] )
    ; ( "start",
        [ test_case "a goal write wakes the started producer" `Quick
            test_a_goal_write_wakes_the_started_producer
        ] ) ]
