(* The Goal ledger producer (stages RFC section 7.3). Goal rows are written
   through the Goal store, a patch draws a cable from a goal:<id> jack into a
   Keeper's inbox, and the producer hands the rows to the engine. *)
open Alcotest
open Masc
module Producer = Patchbay_goal_producer
module Source = Patchbay_goal_source
module Cursor = Patchbay_goal_source.Cursor
module Row = Goal_event_row
module FC = Patchbay_first_class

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
      Patchbay_runtime.install ();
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

let create ?id config =
  match Goal_store.upsert_goal_with_events config ?id ~actor:(Row.Person "planner") ~title:"Ring the jack"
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

(* A person edits the criterion: a new revision, and the phase a criterion
   change leads to. *)
let edit_criterion config goal_id ~revision =
  (match Goal_store.transact_goal config ~goal_id
           ~effects:(fun _ () -> [ Row.Phase_changed (Row.Criterion_edit { by = Row.Person "operator" }) ])
           (fun (current : Goal_store.goal) ->
             Ok ({ current with criterion_revision = revision
                              ; phase = Goal_phase.criterion_changed current.phase }, ())) with
   | Ok _ -> ()
   | Error error -> fail (Goal_store.write_error_to_string error));
  flush config

(* The criterion revision a phase row records. *)
let criterion_revision_of (row : Row.ledger_row) =
  match row.recorded with
  | Row.Phase_recorded { criterion_revision; phase = _; actor_kind = _; actor_id = _ } ->
    criterion_revision
  | Row.Created_recorded | Row.Updated_recorded | Row.Edited_recorded
  | Row.Proof_reopened_recorded | Row.Measured_recorded _ | Row.Criterion_reviewed_recorded _ ->
    fail "expected a phase row"

let ledger_end config =
  Cursor.after_line ~position:(Unix.stat (ledger_path config)).Unix.st_size (last_line config)

let goal_addr goal_id = FC.module_addr_to_string (FC.Mod_goal (FC.Specific_goal goal_id))

let write_patch config ~goal_id ~(port : FC.out_port) =
  write_text (Filename.concat (Filename.concat (config_root config) "patches") "goal.toml")
    (Printf.sprintf
       "[patch]\nname = \"Goal\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n\
        [[cables]]\nid = \"c-goal\"\nfrom = \"%s.out.%s\"\nto = \"%s.in.%s\"\n\
        wake = \"%s\"\nwhen = \"any\"\nexclude_actor = false\n"
       (goal_addr goal_id) (FC.out_port_to_string port)
       (FC.module_addr_to_string (FC.Mod_keeper "alpha")) (FC.in_port_to_string FC.In_keeper_inbox)
       (FC.wake_mode_to_string FC.Wake_now))

let catch_up config =
  match Producer.catch_up ~config () with
  | Ok effects -> effects
  | Error error -> fail ("catch_up: " ^ Producer.error_to_string error)

(* The events the engine woke Keeper alpha with, in ledger order. *)
let wakes effects =
  List.filter_map (function
      | Patchbay_engine.Wake_keeper
          { keeper_name; envelope; _ } ->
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
    check string "a goal pointer" (FC.payload_ref_kind_to_string FC.Goal_ref)
      (FC.payload_ref_kind_to_string pointer.kind);
    pointer.revision_digest
  | [] | _ :: _ :: _ -> fail "a Goal event carries one goal pointer"

let schedule_count config =
  match Schedule_store.read_state_result config with
  | Ok state -> List.length state.schedules
  | Error error -> fail (Schedule_store.read_error_to_string error)

let producer_json config =
  match read_text (producer_path config) with
  | None -> fail "the producer file is missing"
  | Some text -> Yojson.Safe.from_string text

let field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some json -> json
     | None -> fail ("the producer file has no " ^ name))
  | _ -> fail "the producer file is not an object"

let cursor_in config =
  match Cursor.of_yojson (field "cursor" (producer_json config)) with
  | Ok cursor -> cursor
  | Error detail -> fail detail

(* The Goal ids the producer file remembers. *)
let goals_in config =
  match field "goals" (producer_json config) with
  | `Assoc goals -> List.map fst goals
  | _ -> fail "goals is not an object"

let cursor_testable = testable (Fmt.of_to_string Cursor.to_string) Cursor.equal

let executing_revision ~goal_id ~criterion_revision ~outside_move =
  Source.revision_digest ~goal_id ~phase:Goal_phase.Executing ~criterion_revision ~outside_move
    ~review:Source.Not_reviewed

(* A person's resume writes an executing row; the producer hands it to the
   engine, the cable from goal:<id>.out.executing wakes the Keeper, and the
   wake carries the row's id and the Goal's revision. *)
let test_a_ledger_row_wakes_the_keeper_on_its_cable () = with_workspace (fun _ config ->
  let goal_id = create config in
  check (list string) "the first pass starts at the end" [] (event_ids (catch_up config));
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  round_trip config goal_id ~by:(Row.Person "operator");
  let resumed = last_row config in
  let criterion_revision = criterion_revision_of resumed in
  let effects = catch_up config in
  check (list string) "one wake, named by the executing row" [ resumed.event_id ] (event_ids effects);
  let envelope = List.hd (wakes effects) in
  check string "from the Goal" (goal_addr goal_id) (FC.module_addr_to_string envelope.source);
  check (option string) "a person is no actor" None envelope.actor;
  check string "the Goal's revision after the person's resume"
    (executing_revision ~goal_id ~criterion_revision ~outside_move:(Some resumed.event_id))
    (goal_revision envelope);
  check int "the wake is scheduled" 1 (schedule_count config);
  check cursor_testable "the cursor stands at the ledger's end" (ledger_end config) (cursor_in config))

let test_domain_ids_survive_ledger_checkpoint () = with_workspace (fun _ config ->
  let target = "worker.in.team" in
  let folder = Filename.concat (config_root config) "patches" in
  write_text (Filename.concat folder "unrelated.toml")
    (Printf.sprintf {|[patch]
name="Task after a Goal"
enabled=true
[[cables]]
id="task"
from="domain:tasks.out.task_created"
to="keeper:%s.in.inbox"
wake="now"
|} target);
  ignore (catch_up config);
  List.iter (fun id ->
    let goal_id = create ~id config in
    move config goal_id ~by:(Row.Person "planner") Goal_phase.Public_action.Pause paused;
    ignore (catch_up config);
    let event = Patchbay_producer.envelope (Task_moved
      { event_id = "task-" ^ goal_id; task_id = "unrelated-" ^ goal_id; move = Created;
        goal_ids = []; revision_digest = "created"; actor = None }) in
    match Patchbay_runtime.emit_trigger ~config event with
    | Ok [Patchbay_engine.Wake_keeper {keeper_name;_}] ->
        check string "reloaded checkpoint can still dispatch another source" target keeper_name
    | Ok _ -> fail "expected one independent Task wake"
    | Error e -> fail (Patchbay_runtime.emit_error_to_string e))
    ["release.1"; "release 1"; "release.out.beta"])

let refusal_testable =
  testable (Fmt.of_to_string Patchbay_runtime.emit_refusal_to_string) Patchbay_runtime.equal_emit_refusal

(* The engine refuses the event while its state cannot be read: the pass
   stops, the file keeps the cursor before the row and says why, and a pass
   that meets the same refusal writes nothing. Once the engine reads its
   state, the next pass hands the same rows on and the refusal is gone. *)
let test_the_cursor_moves_only_after_the_engine_saves () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  let start = cursor_in config in
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Pause paused;
  let paused_row = last_row config in
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Resume Goal_phase.Executing;
  let state_path = Patchbay_runtime.state_file_path ~config_root:(config_root config) in
  write_text state_path "{ not the engine state";
  (match Producer.catch_up ~config () with
   | Error (Producer.Engine_refused { event_id; error }) ->
     check string "refused at the first row that rings" paused_row.event_id event_id;
     check refusal_testable "the state is malformed" Patchbay_runtime.State_malformed error.refusal
   | Error (Producer.File_unusable _ | Producer.Ledger_unusable _ as error) ->
     fail ("another error: " ^ Producer.error_to_string error)
   | Ok _ -> fail "the engine could not read its state");
  check cursor_testable "the cursor stays before the row" start (cursor_in config);
  (match Producer.stopped ~config with
   | Some (Producer.Held { reason = Producer.Engine_refused_row row; since = _ }) ->
     check string "the file names the row" paused_row.event_id row.event_id;
     check refusal_testable "and why" Patchbay_runtime.State_malformed row.error.refusal
   | Some (Producer.Held { reason = Producer.Ledger_unreadable detail | Producer.Pass_raised detail; _ })
   | Some (Producer.Unreadable detail) -> fail ("another stop: " ^ detail)
   | None -> fail "the file holds no refusal");
  check (option string) "the engine state is not rewritten" (Some "{ not the engine state")
    (read_text state_path);
  let held = read_text (producer_path config) in
  (match Producer.catch_up ~config () with
   | Error (Producer.Engine_refused _) -> ()
   | Error (Producer.File_unusable _ | Producer.Ledger_unusable _) | Ok _ ->
     fail "the same refusal was expected");
  check (option string) "the same refusal writes nothing" held (read_text (producer_path config));
  Sys.remove state_path;
  let resumed = last_row config in
  check (list string) "the next pass wakes for the executing row" [ resumed.event_id ]
    (event_ids (catch_up config));
  check cursor_testable "and moves the cursor to the end" (ledger_end config) (cursor_in config);
  check bool "the refusal is gone" true (Option.is_none (Producer.stopped ~config)))

(* With no file, the producer starts after the last complete line: rows
   written before it first ran never ring. *)
let test_without_a_file_the_producer_starts_at_the_end () = with_workspace (fun _ config ->
  let goal_id = create config in
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  round_trip config goal_id ~by:(Row.Person "operator");
  check (list string) "the rows before the first pass ring nothing" [] (event_ids (catch_up config));
  check cursor_testable "the file holds the ledger's end" (ledger_end config) (cursor_in config);
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  let resumed = last_row config in
  check (list string) "a row after it rings" [ resumed.event_id ] (event_ids (catch_up config)))

let memory_json ?(outside_move = `Null) () =
  `Assoc [ "outside_move", outside_move; "last_review", `Null ]

let file_json ~cursor ~goals =
  Yojson.Safe.to_string (`Assoc [ "cursor", Cursor.to_yojson cursor; "goals", `Assoc goals; "held", `Null ])

let test_a_replaced_ledger_resumes_after_its_anchor () = with_workspace (fun _ config ->
  let goal_id = create config in
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Pause paused;
  ignore (catch_up config);
  let anchor = last_line config in
  let before = cursor_in config in
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Resume Goal_phase.Executing;
  let next = last_line config in
  let resumed = last_row config in
  let ledger = ledger_path config in
  let replace contents =
    Fs_compat.invalidate_cached_writer ledger;
    let replacement = ledger ^ ".replacement" in
    write_text replacement contents;
    Unix.rename replacement ledger
  in
  let unchanged_failure label =
    (match Producer.catch_up ~config () with
     | Error (Producer.Ledger_unusable _) -> ()
     | Error (Producer.Engine_refused _ | Producer.File_unusable _ as error) ->
         fail (label ^ ": " ^ Producer.error_to_string error)
     | Ok _ -> fail (label ^ ": unrelated history was consumed"));
    check cursor_testable (label ^ ": the cursor is retained") before (cursor_in config);
    check bool (label ^ ": the producer records the obligation") true (Option.is_some (Producer.stopped ~config));
    check int (label ^ ": no wake") 0 (schedule_count config)
  in
  replace (next ^ "\n");
  unchanged_failure "the replacement lacks the predecessor";
  replace (anchor ^ "\n" ^ anchor ^ "\n" ^ next ^ "\n");
  unchanged_failure "two rows claim the predecessor";
  replace (anchor ^ "\n" ^ next ^ "\n");
  check (list string) "after the consumed prefix is cut, resume at the relocated anchor"
    [ resumed.event_id ] (event_ids (catch_up config));
  check (list string) "a later pass does not replay it" [] (event_ids (catch_up config));
  check int "one stored wake" 1 (schedule_count config);
  check bool "the lineage error cleared" true (Option.is_none (Producer.stopped ~config)))

(* A file this module did not write is refused, left as it is, and shown as
   unreadable. *)
let test_a_malformed_file_is_refused () =
  let start = {|{"kind":"start_of_file"}|} in
  List.iter (fun text -> with_workspace (fun _ config ->
      write_text (producer_path config) text;
      (match Producer.catch_up ~config () with
       | Error (Producer.File_unusable _) -> ()
       | Error (Producer.Ledger_unusable _ | Producer.Engine_refused _ as error) ->
         fail ("another error: " ^ Producer.error_to_string error)
       | Ok _ -> fail ("read: " ^ text));
      check (option string) "left as it is" (Some text) (read_text (producer_path config));
      check bool "shown as unreadable" true
        (match Producer.stopped ~config with
         | Some (Producer.Unreadable _) -> true
         | Some (Producer.Held _) | None -> false)))
    [ "not json"
    ; Printf.sprintf {|{"cursor":%s}|} start
    ; Printf.sprintf {|{"cursor":%s,"goals":{"g":7},"held":null}|} start
    ; Printf.sprintf {|{"cursor":%s,"goals":{},"held":null,"seen":1}|} start
    ; Printf.sprintf {|{"cursor":%s,"goals":{"":{"outside_move":null,"last_review":null}},"held":null}|} start
    ; Printf.sprintf
        {|{"cursor":%s,"goals":{"g":{"outside_move":null,"last_review":{"criterion_revision":"r","verdict":"superseded"}}},"held":null}|}
        start
    ; Printf.sprintf
        {|{"cursor":%s,"goals":{},"held":{"kind":"engine_refused_row","event_id":"e","refusal":"gone","detail":"","since":1.0}}|}
        start
    ; Printf.sprintf
        {|{"cursor":%s,"goals":{},"held":{"kind":"ledger_unreadable","detail":"","event_id":"e","since":1.0}}|}
        start
    ; Printf.sprintf {|{"cursor":%s,"goals":{},"held":{"kind":"gone","detail":"","since":1.0}}|} start ]

(* The file takes back every id the Goal ledger writes, a blank one too: the
   producer must not stop on a value it wrote itself. *)
let test_the_file_takes_back_every_id_the_ledger_writes () = with_workspace (fun _ config ->
  ignore (create config);
  ignore (catch_up config);
  write_text (producer_path config)
    (file_json ~cursor:(cursor_in config) ~goals:[ " ", memory_json ~outside_move:(`String " ") () ]);
  check (list string) "the pass reads the file" [] (event_ids (catch_up config));
  check (list string) "and keeps the Goal" [ " " ] (goals_in config))

(* A row without its line break is not read; once the break is written, the
   row rings. *)
let test_a_row_without_its_line_break_waits () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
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
  write_patch config ~goal_id ~port:FC.Out_goal_criterion_reviewed;
  review config goal_id ~request_id:"review-1" Row.Superseded;
  review config goal_id ~request_id:"review-2" (Row.Viable { reason = "measurable" });
  let viable = last_row config in
  check (list string) "only the viable review rings" [ viable.event_id ] (event_ids (catch_up config)))

(* A review of the same criterion that ends another way rings again; the
   same ending again is held. *)
let test_a_review_that_ends_another_way_rings () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_criterion_reviewed;
  let review_wakes request_id verdict =
    review config goal_id ~request_id verdict;
    List.length (wakes (catch_up config))
  in
  check int "a deferred review wakes" 1 (review_wakes "review-1" Row.Deferred);
  check int "deferred again is held" 0 (review_wakes "review-2" Row.Deferred);
  check int "a viable review of the same criterion wakes" 1
    (review_wakes "review-3" (Row.Viable { reason = "measurable" }));
  check int "viable again is held" 0 (review_wakes "review-4" (Row.Viable { reason = "still" }));
  check int "two wakes in all" 2 (schedule_count config))

(* On one cable that hears every Goal port: a person edits the criterion of
   a verifying Goal, and the review of the new criterion that follows wakes
   too. *)
let test_a_review_after_a_criterion_edit_rings_on_one_cable () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_all;
  move config goal_id ~by:(Row.Keeper "keeper-a") Goal_phase.Public_action.Request_complete
    Goal_phase.Verifying;
  check int "the request wakes" 1 (List.length (wakes (catch_up config)));
  edit_criterion config goal_id ~revision:"criterion-2";
  let edited = last_row config in
  check (list string) "the edit wakes" [ edited.event_id ] (event_ids (catch_up config));
  review config goal_id ~request_id:"review-1" (Row.Needs_revision { reason = "vague" });
  let reviewed = last_row config in
  check (list string) "its review wakes" [ reviewed.event_id ] (event_ids (catch_up config)))

(* Keeper moves that come back to executing keep the Goal's revision, so the
   held cable does not wake again. A person's resume gives it a new one, and
   the producer remembers that resume in its file for the passes after. *)
let test_an_outside_move_changes_the_revision () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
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

(* One cable hears both phases. Equal inputs on different ports must not
   erase one another. A measured row carries new content into the next turn
   but never rings a phase jack merely because its timestamp or id changed. *)
let test_returning_goal_phases_and_measurements () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_phase_changed;
  let cycle () =
    round_trip config goal_id ~by:(Row.Keeper "keeper-a");
    List.length (wakes (catch_up config)) in
  check int "the first occurrences of both phases reach the cable" 2 (cycle ());
  let criterion_revision = criterion_revision_of (last_row config) in
  check int "the two phases cannot endlessly replace one another" 0 (cycle ());
  let measure observed_value =
    match Goal_measurement.record config ~goal_id ~criterion_revision ~observed_value
      ~evidence:"note:measured-artifact" ~actor:(Row.Keeper "keeper-a") with
    | Error e -> fail (Goal_measurement.error_to_string e)
    | Ok _ ->
        check int "the measurement itself reserves no wake" 0 (List.length (wakes (catch_up config))) in
  measure "2";
  check int "each phase can carry the new observation" 2 (cycle ());
  measure "2";
  check int "a new id and timestamp for equal content grant no new wake" 0 (cycle ());
  measure "3";
  check int "a changed measurement reopens the held cable" 2 (cycle ()))

(* A Goal that is dropped leaves the file. *)
let test_a_dropped_goal_leaves_the_file () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  round_trip config goal_id ~by:(Row.Person "operator");
  ignore (catch_up config);
  check (list string) "the person's move is remembered" [ goal_id ] (goals_in config);
  move config goal_id ~by:(Row.Person "operator") Goal_phase.Public_action.Drop Goal_phase.Dropped;
  ignore (catch_up config);
  check (list string) "the dropped Goal is gone" [] (goals_in config))

(* A server that stops after the engine saved and before the producer file
   was saved reads the rows again. The engine holds the same revision on the
   same cable, so the Keeper is not woken twice. *)
let test_reading_a_row_again_does_not_wake_twice () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  let before = Option.get (read_text (producer_path config)) in
  round_trip config goal_id ~by:(Row.Person "operator");
  check int "the first read wakes" 1 (List.length (wakes (catch_up config)));
  write_text (producer_path config) before;
  check (list string) "the second read of the same rows wakes no one" []
    (event_ids (catch_up config));
  check int "one wake in all" 1 (schedule_count config);
  check cursor_testable "the cursor is at the end again" (ledger_end config) (cursor_in config))

let test_replaying_an_empty_route_after_adding_a_cable () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  let before = Option.get (read_text (producer_path config)) in
  let by = Row.Person "operator" in
  move config goal_id ~by Goal_phase.Public_action.Pause paused;
  check (list string) "no cable heard the original event" [] (event_ids (catch_up config));
  (* Only the cursor write is lost. Someone installs a cable before restart. *)
  write_text (producer_path config) before;
  write_patch config ~goal_id ~port:FC.Out_goal_paused;
  check (list string) "the new cable cannot hear an already decided event" []
    (event_ids (catch_up config));
  check int "no old reservation appeared" 0 (schedule_count config);
  move config goal_id ~by Goal_phase.Public_action.Resume Goal_phase.Executing;
  move config goal_id ~by Goal_phase.Public_action.Pause paused;
  check (list string) "the new cable hears the next pause" [ (last_row config).event_id ]
    (event_ids (catch_up config)))

let test_the_receiver_recovers_even_after_the_goal_cursor_moved () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  let state_path = Patchbay_runtime.state_file_path ~config_root:(config_root config) in
  let pending () =
    let json = Yojson.Safe.from_string (Fs_compat.load_file state_path) in
    match Patchbay_engine.state_of_yojson json with
    | Ok state -> Patchbay_engine.pending_deliveries state
    | Error detail -> fail detail
  in
  let schedules = Filename.concat (Workspace.masc_dir config) "schedules.json" in
  let original = if Sys.file_exists schedules then Some (schedules ^ ".original") else None in
  Option.iter (Unix.rename schedules) original;
  Unix.mkdir schedules 0o700;
  round_trip config goal_id ~by:(Row.Person "operator");
  let resumed = last_row config in
  ignore (catch_up config);
  check cursor_testable "the ledger cursor reached the committed row" (ledger_end config) (cursor_in config);
  (match pending () with
   | [ { Patchbay_engine.status = Receiver_refused _; target = Keeper { name; _ }; event; _ } ] ->
       check string "the saved recipient" "alpha" name;
       check string "the saved event" resumed.event_id event.event_id
   | _ -> fail "expected one refused Keeper delivery");
  let before_ack = Fs_compat.load_file state_path in
  Unix.rmdir schedules;
  Option.iter (fun previous -> Unix.rename previous schedules) original;
  check (list string) "recovery needs no new ledger row" [] (event_ids (catch_up config));
  check int "the receiver has its wake" 1 (schedule_count config);
  check int "the accepted delivery was acknowledged" 0 (List.length (pending ()));
  write_text state_path before_ack;
  ignore (catch_up config);
  check int "recovery after receiver commit and before ack keeps the same schedule" 1 (schedule_count config);
  check int "the already accepted wake was acknowledged" 0 (List.length (pending ())))

type custody_cut = Keep_ledger | Remove_prior_goal_context | Replace_goal_occurrence

type custody_route = Direct_goal | Joined_goal

let fusion_receiver_custody route cut = with_workspace (fun env config ->
  let module E = Patchbay_engine in
  let module F = Patchbay_fusion_receipt in
  let unwrap = function Ok value -> value | Error why -> fail why in
  let root = config_root config in
  let masc_dir = Workspace.masc_dir config in
  let goal = create config in
  let other_goal = create config in
  ignore (catch_up config);
  round_trip config goal ~by:(Row.Person "operator");
  ignore (catch_up config);
  move config other_goal ~by:(Row.Person "operator") Goal_phase.Public_action.Pause paused;
  let other_anchor = last_line config in
  ignore (catch_up config);
  let source = goal_addr goal in
  let cable id from target = Printf.sprintf
      "\n[[cables]]\nid=%S\nfrom=%S\nto=%S\n" id from target in
  let wiring = match route with
    | Direct_goal -> cable "c-review" (source ^ ".out.executing") "fusion:fixture.in.deliberate"
    | Joined_goal ->
      "\n[[utilities]]\nid=\"goal-join\"\nkind=\"join\"\nslots=[\"before\",\"after\"]\n"
      ^ cable "paused" (source ^ ".out.paused") "utility:goal-join.in.slot:before"
      ^ cable "resumed" (source ^ ".out.executing") "utility:goal-join.in.slot:after"
      ^ cable "c-review" "utility:goal-join.out.fire" "fusion:fixture.in.deliberate" in
  write_text (Filename.concat (Filename.concat root "patches") "review.toml")
    ("[patch]\nname=\"Review\"\nenabled=true\noperator_authority=true\n" ^ wiring
      ^ cable "wire" (source ^ ".out.executing") "keeper:wire-reader.in.inbox" ^ "wake=\"carry\"\n");
  let runtime_path = Fusion_config_loader.runtime_toml_path ~base_path:config.base_path in
  if not (String.starts_with ~prefix:(config.base_path ^ "/") runtime_path) then
    fail "fixture runtime config resolved outside the isolated workspace";
  write_text runtime_path "[fusion]\nenabled=true\ndefault_preset=\"fixture\"\n[fusion.presets.fixture]\npanel=[\"model-a\"]\njudge=\"judge-b\"\npanel_system_prompt=\"read evidence\"\njudge_system_prompt=\"decide\"\n";
  let native_dir = F.receipts_dir ~masc_dir in
  write_text native_dir "receipt owner unavailable";
  move config goal ~by:(Row.Keeper "worker") Goal_phase.Public_action.Pause paused;
  let paused_line = last_line config in
  move config goal ~by:(Row.Keeper "worker") Goal_phase.Public_action.Resume Goal_phase.Executing;
  let frozen_line = last_line config in
  let frozen_json = Yojson.Safe.from_string frozen_line in
  let frozen_lines = match route with Direct_goal -> [frozen_line] | Joined_goal -> [paused_line;frozen_line] in
  let frozen_jsons = List.map Yojson.Safe.from_string frozen_lines in
  let frozen_row = last_row config in
  ignore (catch_up config);
  (* Another occurrence can legitimately have the same semantic reference. *)
  round_trip config goal ~by:(Row.Keeper "worker");
  ignore (catch_up config);
  let state_path = Patchbay_runtime.state_file_path ~config_root:root in
  let snapshot = Fs_compat.load_file state_path in
  let pending () = Fs_compat.load_file state_path |> Yojson.Safe.from_string |> E.state_of_yojson |> unwrap |> E.pending_deliveries in
  let stable_id = match pending () with
    | [{primary;target=Fusion {preset;revision_digest;_};event;status=Receiver_refused _;_}] ->
      unwrap (F.make_request_id ~patch_id:primary.ref_patch_id ~cable_id:primary.ref_cable_id
        ~preset_slug:(FC.slug_to_string preset) ~subject_key:event.subject_key ~input_revision_digest:revision_digest)
    | _ -> fail "no persisted Goal-to-Fusion request before receiver admission" in
  let obligation = List.hd (pending ()) in
  let state () = Fs_compat.load_file state_path |> Yojson.Safe.from_string |> E.state_of_yojson |> unwrap in
  let held = E.goal_inputs_for_event (state ()) ~event_id:obligation.event.event_id in
  check (list string) "private custody retains exactly the selected direct or Join occurrences"
    (List.sort String.compare frozen_lines)
    (List.map (fun (row:Patchbay_goal_input.t) -> row.row) held |> List.sort String.compare);
  let frozen = List.find (fun (input:Patchbay_goal_input.t) -> input.event_id=frozen_row.event_id) held in
  let source_event = Patchbay_producer.envelope (Goal_recorded {event_id=frozen.event_id;goal_id=goal;
    move=Phase_moved Goal_executing;revision_digest=frozen.revision_digest;actor=Some "worker"}) in
  let conflicting = Patchbay_goal_input.make ~event:source_event ~row:(frozen_line ^ " ") |> unwrap in
  (match Patchbay_runtime.emit_goal_row ~config ~now:1. ~goal_input:conflicting source_event with
   | Error _ -> () | Ok _ -> fail "one occurrence cannot replace its frozen bytes");
  check string "a conflicting occurrence leaves the durable state intact" snapshot (Fs_compat.load_file state_path);
  let reconstructed = Source.route ~memory:Source.no_memory frozen_row in
  check bool "this revision needs the producer's earlier Goal context" true
    (match reconstructed.signal with Some signal -> signal.revision_digest <>
      (List.find (fun (input:Patchbay_goal_input.t) -> input.event_id=frozen_row.event_id) held).revision_digest
     | None -> false);
  let rec contains_original json =
    List.mem json frozen_jsons || List.exists (fun line -> json=`String line) frozen_lines || match json with
    | `Assoc fields -> List.exists (fun (_,value) -> contains_original value) fields
    | `List rows -> List.exists contains_original rows
    | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ -> false in
  check bool "ordinary envelope carries references without the Goal row" false
    (contains_original (E.envelope_to_yojson obligation.event));
  check bool "Keeper wake receipt carries no private row" false
    (contains_original (E.wake_receipt_to_yojson {steer=false;primary=obligation.primary; also_via=[]; active_via=[obligation.primary]; event=obligation.event}));
  let carry_path = Patchbay_runtime.carry_file_path ~config_root:root ~keeper_name:"wire-reader" |> unwrap in
  check bool "actual Keeper carry has no private Goal row" false
    (contains_original (Fs_compat.load_file carry_path |> Yojson.Safe.from_string));
  let response = Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~query:"{ patchbay { state { __typename } patches { id cables { id } } } }" () in
  let response = Yojson.Safe.from_string response.body in
  check bool "the actual Patchbay query remains readable" true
    (Yojson.Safe.Util.member "errors" response=`Null);
  check bool "GraphQL exposes no private Goal row" false (contains_original response);
  (match cut with
   | Keep_ledger -> ()
   | Remove_prior_goal_context -> write_text (ledger_path config) (other_anchor ^ "\n" ^ frozen_line ^ "\n")
   | Replace_goal_occurrence ->
      let replaced = match frozen_json with
        | `Assoc fields -> `Assoc (("goal_id",`String other_goal)::List.remove_assoc "goal_id" fields)
        | _ -> assert false in
      write_text (ledger_path config) (other_anchor ^ "\n" ^ Yojson.Safe.to_string replaced ^ "\n"));
  let retry () = Patchbay_runtime.retry_pending_deliveries ~config
      |> Result.map_error Patchbay_runtime.emit_error_to_string |> unwrap in
  Unix.unlink native_dir;
  let panel_calls = ref 0 and judge_calls = ref 0 in
  let started, tell_started = Eio.Promise.create () and hold, release = Eio.Promise.create () in
  let module Panel = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ~groups:_ ~prompt ?on_tool_trace:_ ?on_seat_routes:_ () =
      incr panel_calls;
      let data = Yojson.Safe.from_string prompt in
      check string "prompt includes the committed Goal identity" goal (data |> Yojson.Safe.Util.member "subject" |> Yojson.Safe.Util.to_string);
      let rows = data |> Yojson.Safe.Util.member "evidence" |> Yojson.Safe.Util.to_list in
      let records = List.map (Yojson.Safe.Util.member "record") rows in
      check bool "the panel receives exactly the frozen direct or Join Goal records" true
        (List.sort Stdlib.compare records = List.sort Stdlib.compare frozen_jsons);
      Eio.Promise.resolve tell_started ();
      Eio.Promise.await hold;
      [Fusion_types.Answered {model="model-a";answer="seen";usage={input_tokens=1;output_tokens=1}}]
  end in
  let module Judge = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
      ~question:_ ~panel:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () =
      incr judge_calls;
      Ok ({Fusion_types.consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];blind_spots=[];
          resolved_answer="confirmed";decision=Answer "confirmed"}, {Fusion_types.input_tokens=1;output_tokens=1})
    let run_refine ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
        ~question:_ ~panel:_ ~prior:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected refine"
    let run_meta ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
        ~question:_ ~panel:_ ~priors:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected meta"
  end in
  let module Compute = Fusion_orchestrator.For_testing.Make(Panel)(Judge) in
  let compute ~base_dir ~sw ~net ~policy ~(invocation : F.patchbay_fusion_invocation) =
    check string "the model runs under the receiver's original ID" stable_id invocation.run_id;
    check bool "the operator is the actual trigger" true
      (Fusion_types.equal_fusion_trigger invocation.trigger Operator_requested);
    (match invocation.target with
     | Fusion_evidence_store.Patchbay_signal_target {patch_id;cable_id} ->
         check (pair string string) "the receiver is the selected patch and cable" ("review","c-review") (patch_id,cable_id)
     | Keeper_chat_lane _ -> fail "a cabled Fusion request invented a Keeper");
    Compute.compute_for_patch ~base_dir ~sw ~net ~policy ~invocation in
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 10. (fun () -> Eio.Switch.run (fun sw ->
    Eio_context.with_test_env ~sw ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~net:(Eio.Stdenv.net env) (fun () ->
      Patchbay_fusion_host.For_testing.with_compute compute (fun () ->
        retry ();
        Eio.Promise.await started;
        retry ();
        check int "a live compute cannot be recovered as interrupted" 0
          (List.length (unwrap (F.recover_all ~masc_dir)));
        Eio.Promise.resolve release ();
        let rec await_receipt () = match unwrap (F.read_receipt ~masc_dir ~request_id:stable_id) with
          | Some {phase=F.Emitted {port=Emit_settled;_};_} -> ()
          | _ -> Eio.Fiber.yield (); await_receipt () in
        await_receipt ();
        retry ();
        write_text state_path snapshot;
        retry ();
        check int "no outstanding engine delivery after receiver commit and replay" 0 (List.length (pending ()));
        check int "acknowledged old custody is released without duplicating Goal history" 0
          (List.length (E.goal_inputs_for_event (state ()) ~event_id:obligation.event.event_id));
        check int "exactly one real-panel-path invocation" 1 !panel_calls;
        check int "exactly one real-judge-path invocation" 1 !judge_calls)))))

(* The host keeps its original wiring even when the operator edits the patch
   after an input commits but before the receiver can create its request. *)
let test_edited_fusion_wiring_reaches_the_actual_judge () = with_workspace (fun env config ->
  let module R = Patchbay_fusion_receipt in
  let root = config_root config and masc_dir = Workspace.masc_dir config in
  let first = create config and second = create config in
  ignore (catch_up config);
  let profile = "Review / A" in
  let address = Patchbay_fusion_wiring.profile_address profile |> Result.get_ok |> FC.slug_to_string in
  let patch_path = Filename.concat (Filename.concat root "patches") "review.toml" in
  let wire id source target =
    Printf.sprintf "\n[[cables]]\nid=%S\nfrom=%S\nto=%S\n" id source target in
  let seat id kind name =
    Printf.sprintf "\n[[utilities]]\nid=%S\nkind=%S\npreset=%S\n%s"
      id kind address (Option.fold ~none:"" ~some:(Printf.sprintf "seat=%S\n") name) in
  let submit goal = wire goal (goal_addr goal ^ ".out.executing") ("fusion:" ^ address ^ ".in.deliberate") in
  let save model =
    let patch = String.concat ""
      ["[patch]\nname=\"Edited Fusion\"\nenabled=true\noperator_authority=true\n";
       seat "start" "fusion_input" None; seat "answer" "fusion_output" None;
       seat "left" "fusion_panel" (Some "model-a"); seat "right" "fusion_panel" (Some "model-b");
       seat "judge" "fusion_final" None; submit first; submit second;
       wire "input-left" "utility:start.out.fire" "utility:left.in.trigger";
       wire "input-right" "utility:start.out.fire" "utility:right.in.trigger";
       wire "selected-panel" ("utility:" ^ model ^ ".out.fire") "utility:judge.in.trigger";
       wire "answer" "utility:judge.out.fire" "utility:answer.in.trigger"] in
    let doc = Patchbay_toml.parse_toml ~id:"review" patch
      |> Result.map_error Patchbay_toml.parse_error_to_string |> Result.get_ok in
    write_text patch_path (Patchbay_toml.to_toml_string doc) in
  let runtime = Fusion_config_loader.runtime_toml_path ~base_path:config.Workspace.base_path in
  check bool "policy is inside this workspace" true (String.starts_with ~prefix:(config.base_path ^ "/") runtime);
  write_text runtime {|[fusion]
enabled=true
default_preset="Review / A"
[fusion.presets."Review / A"]
panel=["model-a","model-b"]
judge="judge-b"
panel_system_prompt="Read the evidence"
judge_system_prompt="Review the selected panels"
|};
  let receipt_dir = R.receipts_dir ~masc_dir in
  write_text receipt_dir "temporarily unavailable";
  let emit goal = round_trip config goal ~by:(Row.Person "operator"); ignore (catch_up config) in
  save "left"; emit first;
  save "right"; emit second;
  let offered = ref [] in
  let usage = {Fusion_types.input_tokens=1;output_tokens=1} in
  let module Panel = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ~groups ~prompt ?on_tool_trace:_ ?on_seat_routes:_ () =
      let subject = Yojson.Safe.from_string prompt |> Yojson.Safe.Util.member "subject"
          |> Yojson.Safe.Util.to_string in
      List.concat_map (fun (g:Fusion_policy.panel_group) ->
        List.map (fun model -> Fusion_types.Answered {model; answer=subject ^ "/" ^ model; usage}) g.models) groups
  end in
  let module Judge = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
        ~question:_ ~panel ~web_tools:_ ?tool_trace:_ ?seat_route:_ () =
      let answers = Fusion_types.answered_of panel |> List.map (fun (p:Fusion_types.panel_answer) -> p.answer) in
      offered := answers :: !offered;
      Ok ({Fusion_types.consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];blind_spots=[];
           resolved_answer="reviewed";decision=Answer "reviewed"}, usage)
    let run_refine ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
        ~question:_ ~panel:_ ~prior:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected refine"
    let run_meta ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
        ~question:_ ~panel:_ ~priors:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected meta"
  end in
  let module Compute = Fusion_orchestrator.For_testing.Make(Panel)(Judge) in
  let flat ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = fail "edited seats fell through to a flat review" in
  Unix.unlink receipt_dir;
  Patchbay_fusion_host.For_testing.with_graph_compute Compute.compute_graph_for_patch (fun () ->
    Patchbay_fusion_host.For_testing.with_compute flat (fun () ->
      let retry () = Patchbay_runtime.retry_pending_deliveries ~config
        |> Result.map_error Patchbay_runtime.emit_error_to_string |> Result.get_ok in
      retry ();
      let ids = R.request_ids ~masc_dir |> Result.get_ok in
      check int "both original occurrences reached the native receiver" 2 (List.length ids);
      Eio.Switch.run (fun sw ->
        let run id = Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net:(Eio.Stdenv.net env)
          ~compute:flat ~request_id:id |> Result.get_ok in
        List.iter run ids; List.iter run ids);
      check (list (list string)) "each judge consumed the panel selected at the original cable decision"
        (List.sort compare [[first ^ "/model-a"];[second ^ "/model-b"]])
        (List.sort compare !offered)));
  let direct = create config in
  write_text patch_path ("[patch]\nname=\"Direct Fusion\"\nenabled=true\noperator_authority=true\n" ^ submit direct);
  let direct_compute ~base_dir ~sw ~net ~policy ~(invocation : R.patchbay_fusion_invocation) =
    check string "a direct cable resolves the same configured profile" profile invocation.preset;
    Compute.compute_for_patch ~base_dir ~sw ~net ~policy ~invocation in
  Patchbay_fusion_host.For_testing.with_compute direct_compute (fun () ->
    emit direct;
    let ids = R.request_ids ~masc_dir |> Result.get_ok in
    check int "the direct cable also reached native custody" 3 (List.length ids);
    Eio.Switch.run (fun sw -> List.iter (fun request_id ->
        Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net:(Eio.Stdenv.net env)
          ~compute:direct_compute ~request_id |> Result.get_ok) ids);
    check bool "the flat judge received both panels from its configured profile" true
      (List.exists (fun answers -> List.sort String.compare answers =
           [direct ^ "/model-a"; direct ^ "/model-b"]) !offered)))

let test_fusion_receiver_runs_a_committed_goal_pending_before_handoff () = fusion_receiver_custody Direct_goal Keep_ledger
let test_fusion_input_survives_removed_goal_context () = fusion_receiver_custody Direct_goal Remove_prior_goal_context
let test_fusion_input_survives_replaced_occurrence () = fusion_receiver_custody Direct_goal Replace_goal_occurrence

let test_fusion_join_retains_each_goal_occurrence () = fusion_receiver_custody Joined_goal Replace_goal_occurrence

let test_returned_group_preserves_its_private_goal_input () = with_workspace (fun _ config ->
  let module E = Patchbay_engine in
  let unwrap = function Ok value -> value | Error detail -> fail detail in
  let goal_id = create config in
  round_trip config goal_id ~by:(Row.Person "operator");
  let raw = last_line config in
  let signal = Option.get (Source.route ~memory:Source.no_memory (Row.ledger_row_of_line raw |> unwrap)).signal in
  let event = Patchbay_producer.envelope (Goal_recorded {event_id=signal.event_id;goal_id;move=signal.fact;
      revision_digest=signal.revision_digest;actor=signal.actor}) in
  let patch_id = "private-group" and cable_id = "choose" in
  let visit : Patchbay_signal.cable_visit = {patch_id;cable_id;recipient=Keeper_visit "a"} in
  let root : Patchbay_signal.causal_root = {root_event_id=event.event_id;revision_digest=signal.revision_digest;visits=[visit]} in
  let event = { event with causes=[root] } in
  let input = Patchbay_goal_input.make ~event ~row:raw |> unwrap in
  let gid = FC.validate_slug "workers" |> unwrap in
  let patch = Patchbay_toml.parse_toml ~id:patch_id (Printf.sprintf
      "[patch]\nname=\"Group custody\"\nenabled=true\noperator_authority=true\n[[cables]]\nid=\"choose\"\nfrom=%S\nto=\"group:workers.in.dispatch_one\"\nexclude_actor=false\n[[cables]]\nid=\"inspect-stall\"\nfrom=\"group:workers.out.stalled\"\nto=\"fusion:fixture.in.deliberate\"\n"
      (goal_addr goal_id ^ ".out.executing")) |> Result.map_error Patchbay_toml.parse_error_to_string |> unwrap in
  let roster members = [{E.group_id=gid;members}] in
  let step st members env = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true) ~rosters:(roster members)
      ~owner_of_subject:(fun ~subject_key:_ -> None) st env in
  let state = E.retain_goal_input E.empty_state ~event input |> unwrap in
  let waiting,_ = step state ["a",E.Member_idle;"b",E.Member_busy] event in
  check int "the already visited recipient leaves this Goal in the group inbox" 1
    (List.length (E.group_inbox waiting ~group_id:gid));
  let close = Patchbay_producer.envelope (Keeper_turn_closed {event_id="original-close";keeper_name="a"}) in
  let check_id : E.group_idle_check = {close_id=close.event_id;keeper="a";group=gid} in
  let waiting = E.enqueue_idle_check waiting check_id ~now:2. ~order:E.Independent_source
      ~required_board:[] ~required_measurements:[] ~code_turn_ref:None close in
  let retired = E.reconcile_group_inboxes ~observed:waiting ~rosters:(roster ["a",E.Member_idle])
      ~unreadable_members:[] ~now:2. waiting in
  let trimmed,_ = E.stage_deliveries ~now:2. ~due_for:(fun _ -> None) retired [] in
  let restored = E.state_of_yojson (E.state_to_yojson trimmed) |> unwrap in
  let stalled = Option.get (E.first_ready_source restored) in
  check bool "the group enqueued its stall" true (Patchbay_signal.out_port_matches_fact FC.Out_stalled stalled.envelope.fact);
  check int "the original close still owns one idle decision" 1 (List.length (E.pending_idle_checks restored));
  check (list string) "the stalled queue retained the exact ledger row" [raw]
    (E.goal_inputs_for_event restored ~event_id:stalled.envelope.event_id |> List.map (fun (i:Patchbay_goal_input.t) -> i.row));
  let taken = Option.get (E.take_source restored stalled.sequence) in
  check bool "inbox retirement did not enqueue a second group idle" true (Option.is_none (E.first_ready_source taken));
  let routed,effects = step taken ["a",E.Member_idle] stalled.envelope in
  let staged,deliveries = E.stage_deliveries ~now:3. ~due_for:(fun _ -> None) routed effects in
  let id = match deliveries with
    | [{E.target=Fusion _;id;_}] -> id | _ -> fail "the group's stall did not reach Fusion" in
  check (list string) "Fusion custody survived until the real delivery acknowledgement" [raw]
    (E.goal_inputs_for_event staged ~event_id:stalled.envelope.event_id |> List.map (fun (i:Patchbay_goal_input.t) -> i.row));
  let acknowledged = E.settle_delivery staged ~id None in
  check int "acknowledged stall released its private input" 0
    (List.length (E.goal_inputs_for_event acknowledged ~event_id:stalled.envelope.event_id)))

let test_the_native_fusion_receiver_recovers_an_interrupted_call () = with_workspace (fun env config ->
  let module F = Patchbay_fusion_receipt in
  let masc_dir = Workspace.masc_dir config in
  let unwrap = function Ok value -> value | Error why -> fail why in
  let goal_id = create config in
  ignore (catch_up config);
  round_trip config goal_id ~by:(Row.Person "reader");
  let row = last_row config in
  let revision = executing_revision ~goal_id ~criterion_revision:(criterion_revision_of row)
    ~outside_move:(Some row.event_id) in
  let event = Patchbay_producer.envelope (Goal_recorded {goal_id; event_id=row.event_id;
    move=Phase_moved Goal_executing; revision_digest=revision; actor=None}) in
  let stored = F.enqueue ~masc_dir ~patch_id:"p" ~cable_id:"c" ~preset_slug:"fixture"
    ~subject_key:goal_id ~input_revision_digest:(Patchbay_signal.envelope_revision_digest event)
    ~inputs:[Goal (Patchbay_goal_input.make ~event ~row:(last_line config) |> unwrap)] ~event |> unwrap |> Option.get in
  (match stored.phase with
   | F.Queued {event=retained;_} -> check string "native queue retained the original occurrence before compute" event.event_id retained.event_id
   | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "a newly queued request crossed the model-call boundary");
  let calls = ref 0 in
  let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ =
    incr calls; raise Exit in
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 10. (fun () -> Eio.Switch.run (fun sw ->
    Eio_context.with_test_env ~sw ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~net:(Eio.Stdenv.net env) (fun () ->
      Patchbay_fusion_host.For_testing.with_compute compute (fun () ->
        let rec await test = if test () then () else (Eio.Fiber.yield (); await test) in
        unwrap (Patchbay_fusion_host.recover ~config);
        await (fun () -> !calls = 1);
        unwrap (Patchbay_fusion_host.recover ~config);
        await (fun () -> match F.read_receipt ~masc_dir ~request_id:stored.request_id |> unwrap with
          | Some {phase=F.Emitted {port=Emit_degraded;_};_} -> true | _ -> false);
        let evidence = Fusion_evidence_store.read_terminal ~masc_dir ~run_id:stored.request_id () |> unwrap in
        (match evidence.record.body with Degraded_terminal Interrupted_unknown_outcome -> ()
         | _ -> fail "lost computation was not recorded as an unknown outcome");
        unwrap (Patchbay_fusion_host.recover ~config);
        check int "a restarted receiver does not rerun a possibly completed computation" 1 !calls;
        let unknown = {event with refs=[{FC.kind=Goal_ref; id=goal_id; revision_digest="absent-revision"}]} in
        let refused = unwrap (F.enqueue ~masc_dir ~patch_id:"p" ~cable_id:"c" ~preset_slug:"fixture"
          ~subject_key:goal_id ~input_revision_digest:(Patchbay_signal.envelope_revision_digest unknown) ~inputs:[] ~event:unknown)
          |> Option.get in
        unwrap (Patchbay_fusion_host.recover ~config);
        await (fun () -> match unwrap (F.read_receipt ~masc_dir ~request_id:refused.request_id) with
          | Some {phase=F.Emitted {port=Emit_degraded;_};_} -> true | _ -> false);
        let rejected = unwrap (Fusion_evidence_store.read_terminal ~masc_dir ~run_id:refused.request_id ()) in
        (match rejected.record.body with
         | Degraded_terminal (Ref_resolution_failed {ref_id;_}) -> check string "typed unresolvable Goal" goal_id ref_id
         | _ -> fail "the unresolvable ref has no typed reason");
        check int "an unverified revision never reaches a panel" 1 !calls)))))

(* A pointer whose store gives no answer now leaves the request queued, and
   the next pass reads again. Once the store answers that the record is
   absent, the request ends degraded. Neither pass reaches a panel. *)
let test_a_fusion_ref_that_cannot_be_read_now_stays_queued () = with_workspace (fun env config ->
  let module F = Patchbay_fusion_receipt in
  let masc_dir = Workspace.masc_dir config in
  let unwrap = function Ok value -> value | Error why -> fail why in
  let verification_id = "vr-unreadable" in
  let event = Patchbay_producer.envelope (Verdict_given {event_id="verdict-1"; task_id="task-1";
    verification_id; verdict=Patchbay_signal.Verdict_approved; goal_ids=[]; producer=None; actor=None}) in
  (* A directory where the request file belongs: the read fails. *)
  let request_path = Workspace_verification_store.request_path config.base_path verification_id in
  Fs_compat.mkdir_p request_path;
  let stored = F.enqueue ~masc_dir ~patch_id:"p" ~cable_id:"c" ~preset_slug:"fixture"
    ~subject_key:"task-1" ~input_revision_digest:(Patchbay_signal.envelope_revision_digest event)
    ~inputs:[] ~event |> unwrap |> Option.get in
  let calls = ref 0 in
  let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ =
    incr calls; Fusion_orchestrator.Compute_denied Fusion_types.Disabled in
  let phase () = match unwrap (F.read_receipt ~masc_dir ~request_id:stored.request_id) with
    | Some {phase; _} -> phase
    | None -> fail "the request disappeared" in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run (fun sw ->
    Eio_context.with_test_env ~sw ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~net:(Eio.Stdenv.net env) (fun () ->
      let net = Option.get (Eio_context.get_net_opt ()) in
      let pass () = Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net ~compute
          ~request_id:stored.request_id in
      (match pass () with
       | Error _ -> ()
       | Ok () -> fail "a pass that could not read its record finished");
      (match phase () with
       | F.Queued _ -> ()
       | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "a read with no answer ended the request");
      (match Fusion_evidence_store.read_terminal_opt ~masc_dir ~run_id:stored.request_id () with
       | Ok None -> ()
       | Ok (Some _) -> fail "a read with no answer recorded evidence"
       | Error why -> fail why);
      Unix.rmdir request_path;
      unwrap (pass ());
      (match phase () with
       | F.Emitted {port = Emit_degraded; _} -> ()
       | Queued _ | Dispatched | Terminal_pending_emit _ | Emitted _ ->
           fail "an absent record did not end the request");
      (match (unwrap (Fusion_evidence_store.read_terminal ~masc_dir ~run_id:stored.request_id ())).record.body with
       | Degraded_terminal (Ref_resolution_failed {ref_kind; _}) ->
           check string "the Task pointer is the one that did not resolve" "task" ref_kind
       | _ -> fail "the absent record has no typed reason");
      check int "no pass reached a panel" 0 !calls)))

(* A Task's creation reaches the panel as the creation row Task history keeps.
   The [goal] pointer the creation carries reaches it as a link to that Task:
   the Goal ledger has no row at the Task's revision. *)
let test_a_created_task_and_its_goal_link_reach_the_panel () = with_workspace (fun env config ->
  let module F = Patchbay_fusion_receipt in
  let masc_dir = Workspace.masc_dir config in
  let unwrap = function Ok value -> value | Error why -> fail why in
  Workspace_metric_hooks.install ();
  let goal_id = create config in
  let title = "Fusion reads this creation" in
  let task_id = match Task.Goal_assignment.add_task_with_result ~goal_id ~created_by:"planner" config ~title
      ~priority:2 ~description:"" with
    | Ok created -> created.task_id
    | Error error -> fail (Workspace_task.add_task_error_to_string error) in
  let event = Patchbay_producer.envelope (Task_moved {event_id="task-created-1"; task_id; move=Created;
    goal_ids=[goal_id]; revision_digest=Patchbay_revision.task_created_revision_digest ~task_id;
    actor=Some "planner"}) in
  let stored = F.enqueue ~masc_dir ~patch_id:"p" ~cable_id:"c" ~preset_slug:"fixture"
    ~subject_key:task_id ~input_revision_digest:(Patchbay_signal.envelope_revision_digest event)
    ~inputs:[] ~event |> unwrap |> Option.get in
  let prompts = ref [] in
  let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~(invocation : F.patchbay_fusion_invocation) =
    prompts := invocation.prompt :: !prompts; Fusion_orchestrator.Compute_denied Fusion_types.Disabled in
  let field name = function `Assoc fields -> List.assoc_opt name fields | _ -> None in
  let text = function Some (`String value) -> Some value | Some _ | None -> None in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run (fun sw ->
    Eio_context.with_test_env ~sw ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~net:(Eio.Stdenv.net env) (fun () ->
      let net = Option.get (Eio_context.get_net_opt ()) in
      (match Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net ~compute
               ~request_id:stored.request_id with
       | Ok () -> ()
       | Error why -> fail ("the creation pass did not finish: " ^ why));
      match !prompts with
      | [prompt] ->
          let evidence = match field "evidence" (Yojson.Safe.from_string prompt) with
            | Some (`List items) -> items
            | Some _ | None -> fail "the prompt has no evidence list" in
          check (list (option string)) "the Task, then its Goal link"
            [Some "task"; Some "goal"] (List.map (fun item -> text (field "kind" item)) evidence);
          (match evidence with
           | [task; goal] ->
               let record = Option.map Yojson.Safe.to_string (field "record" task) in
               check bool "the creation row names the Task's title" true
                 (Option.fold ~none:false ~some:(fun record -> Astring.String.is_infix ~affix:title record) record);
               check (option string) "the Goal link names its Task" (Some task_id) (text (field "linked_task" goal));
               check (option string) "the Goal link claims no Goal revision" None
                 (text (field "revision_digest" goal))
           | _ -> fail "expected the Task and its Goal link")
      | _ -> fail "expected one panel call")))

let test_the_state_requires_delivery_identity () =
  let module E = Patchbay_engine in
  match E.state_to_yojson E.empty_state with
  | `Assoc fields ->
      let refuses label json = match E.state_of_yojson json with
        | Error _ -> () | Ok _ -> fail (label ^ ": unexpectedly accepted")
      in
      let old_state = `Assoc
        ["version", `Int 2; "next_seq", `Int 1; "join_arrivals", `List [];
         "sample_hold_digests", `List []; "turn_feedback_digests", `List [];
         "cable_activity", `List []; "group_rr_cursor", `List []; "group_inboxes", `List []] in
      (match E.state_of_yojson old_state with
       | Error reason -> check string "the persisted v2 reports its version" (Printf.sprintf
           "unsupported patchbay state version 2 (this build reads %d)" E.state_version) reason
       | Ok _ -> fail "v2 was admitted");
      refuses "a version 3 layout without delivery records" (`Assoc (List.remove_assoc "pending_deliveries" fields));
      refuses "a version 3 layout without the producer identity" (`Assoc (List.remove_assoc "last_goal_event" fields))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> fail "state must be an object"

(* A ledger that cannot be read stops the pass, and the file says so until a
   pass reads to the end again. The same failure again writes nothing. *)
let test_a_ledger_that_cannot_be_read_is_shown () = with_workspace (fun _ config ->
  ignore (create config);
  ignore (catch_up config);
  let ledger = ledger_path config in
  let aside = ledger ^ ".aside" in
  Unix.rename ledger aside;
  Unix.mkdir ledger 0o700;
  (match Producer.catch_up ~config () with
   | Error (Producer.Ledger_unusable _) -> ()
   | Error (Producer.File_unusable _ | Producer.Engine_refused _ as error) ->
     fail ("another error: " ^ Producer.error_to_string error)
   | Ok _ -> fail "the ledger is a directory");
  check bool "the file says the ledger could not be read" true
    (match Producer.stopped ~config with
     | Some (Producer.Held { reason = Producer.Ledger_unreadable _; since = _ }) -> true
     | Some (Producer.Held { reason = Producer.Engine_refused_row _ | Producer.Pass_raised _; _ })
     | Some (Producer.Unreadable _) | None -> false);
  let noted = read_text (producer_path config) in
  ignore (Producer.catch_up ~config ());
  check (option string) "the same failure writes nothing" noted (read_text (producer_path config));
  Unix.rmdir ledger;
  Unix.rename aside ledger;
  check (list string) "the restored ledger has no new row" [] (event_ids (catch_up config));
  check bool "the stop is gone" true (Option.is_none (Producer.stopped ~config)))

(* A complete line this build cannot read as a ledger row stops the pass at
   that line: the cursor stays before it, the file says why, and a row written
   after it does not ring. Once the line is repaired, the later row rings. *)
let test_an_unreadable_row_holds_the_rows_after_it () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  let before = cursor_in config in
  let ledger = ledger_path config in
  let intact = Fs_compat.load_file ledger in
  let unreadable = "not a ledger row\n" in
  Fs_compat.invalidate_cached_writer ledger;
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 ledger
    (fun out -> output_string out unreadable);
  round_trip config goal_id ~by:(Row.Person "operator");
  let resumed = last_row config in
  (match Producer.catch_up ~config () with
   | Error (Producer.Ledger_unusable (Source.Malformed_row _)) -> ()
   | Error error -> fail ("another error: " ^ Producer.error_to_string error)
   | Ok _ -> fail "a row after the unreadable line was consumed");
  check cursor_testable "the cursor stays before the unreadable line" before (cursor_in config);
  check int "the row after it wakes no one" 0 (schedule_count config);
  check bool "the file says the ledger could not be read" true
    (match Producer.stopped ~config with
     | Some (Producer.Held { reason = Producer.Ledger_unreadable _; since = _ }) -> true
     | Some (Producer.Held { reason = Producer.Engine_refused_row _ | Producer.Pass_raised _; _ })
     | Some (Producer.Unreadable _) | None -> false);
  let damaged = Fs_compat.load_file ledger in
  let after_start = String.length intact + String.length unreadable in
  let repaired =
    intact ^ String.sub damaged after_start (String.length damaged - after_start) in
  Fs_compat.invalidate_cached_writer ledger;
  let replacement = ledger ^ ".replacement" in
  write_text replacement repaired;
  Unix.rename replacement ledger;
  check (list string) "after the repair the later row rings" [ resumed.event_id ]
    (event_ids (catch_up config));
  check bool "the stop is gone" true (Option.is_none (Producer.stopped ~config)))

(* A ledger missing where the cursor points stops the pass: the cursor stays
   and the file says why. The producer does not start over at the end of
   whatever ledger appears later; once the ledger is back, the pass reads on. *)
let test_a_missing_ledger_keeps_the_cursor () = with_workspace (fun _ config ->
  ignore (create config);
  ignore (catch_up config);
  let before = cursor_in config in
  let ledger = ledger_path config in
  let aside = ledger ^ ".aside" in
  Fs_compat.invalidate_cached_writer ledger;
  Unix.rename ledger aside;
  (match Producer.catch_up ~config () with
   | Error (Producer.Ledger_unusable (Source.Ledger_missing _)) -> ()
   | Error error -> fail ("another error: " ^ Producer.error_to_string error)
   | Ok _ -> fail "a missing ledger let the pass finish");
  check cursor_testable "the cursor is retained" before (cursor_in config);
  check bool "the file says why the pass stopped" true
    (Option.is_some (Producer.stopped ~config));
  Unix.rename aside ledger;
  check (list string) "the restored ledger has no new row" [] (event_ids (catch_up config));
  check bool "the stop is gone" true (Option.is_none (Producer.stopped ~config)))

(* Holds the producer file's lock in its own fiber until [release] resolves. *)
let hold_lock ~sw config ~release body =
  let locked, lock = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
      match
        File_lock_eio.with_durable_lock_observed
          ~lock_path:(File_lock_eio.lock_file_path (producer_path config))
          (fun () -> Eio.Promise.resolve lock (); Eio.Promise.await release; body ())
      with
      | File_lock_eio.Body_completed { value = (); release_error = _ } -> ()
      | File_lock_eio.Lock_not_acquired error ->
        fail (File_lock_eio.durable_lock_error_to_string error));
  Eio.Promise.await locked

(* A pass that finds no new row ends while another fiber holds the producer
   file's lock, and leaves the file as it was. *)
let test_a_pass_without_new_rows_takes_no_lock () = with_workspace (fun env config ->
  ignore (create config);
  ignore (catch_up config);
  let before = read_text (producer_path config) in
  let effects =
    Eio.Switch.run (fun sw ->
        let release, let_go = Eio.Promise.create () in
        hold_lock ~sw config ~release (fun () -> ());
        Fun.protect ~finally:(fun () -> Eio.Promise.resolve let_go ()) (fun () ->
            Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5.0 (fun () -> catch_up config)))
  in
  check (list string) "nothing rings" [] (event_ids effects);
  check (option string) "the file is not rewritten" before (read_text (producer_path config)))

(* Another reader moves the file while a pass waits for its lock: the pass
   reads again from what that reader left, so the Goal revision carries the
   outside move only that reader's file holds. *)
let test_a_pass_reads_again_after_another_reader_moved_the_file () = with_workspace (fun env config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  let resumed = last_row config in
  let other_reader =
    file_json ~cursor:(cursor_in config) ~goals:[ goal_id, memory_json ~outside_move:(`String "outside-x") () ]
  in
  let effects =
    Eio.Switch.run (fun sw ->
        let release, let_go = Eio.Promise.create () in
        hold_lock ~sw config ~release (fun () -> write_text (producer_path config) other_reader);
        let pass = Eio.Fiber.fork_promise ~sw (fun () -> Producer.catch_up ~config ()) in
        (* The pass reads the file and the ledger, then waits for the lock. *)
        Eio.Time.sleep (Eio.Stdenv.clock env) 0.2;
        Eio.Promise.resolve let_go ();
        match Eio.Promise.await_exn pass with
        | Ok effects -> effects
        | Error error -> fail (Producer.error_to_string error))
  in
  check (list string) "the resume wakes once" [ resumed.event_id ] (event_ids effects);
  check string "with the outside move the other reader left"
    (executing_revision ~goal_id ~criterion_revision:(criterion_revision_of resumed)
       ~outside_move:(Some "outside-x"))
    (goal_revision (List.hd (wakes effects))))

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
        write_patch config ~goal_id ~port:FC.Out_goal_executing;
        round_trip config goal_id ~by:(Row.Person "operator");
        wait_for "the wake" (fun () -> schedule_count config = 1) 500;
        raise Exit)
  with
  | () -> fail "the switch ended without the producer"
  | exception Exit -> check cursor_testable "the cursor is at the end" (ledger_end config) (cursor_in config))

type task_recovery = Fresh_task | Existing_queue

let test_earlier_task_outbox_hash () =
  let module Input = Patchbay_task_input in
  let task_id = "task-1" and action = Input.Action.Submit_for_verification in
  let details = `Assoc ["from_status", `String "in_progress"; "to_status", `String "awaiting_verification"] in
  let revision_digest = Input.Revision.task_transition_revision_digest ~task_id
      ~action_tag:(Input.Action.to_string action) ~details in
  let input : Input.intent = {event_id="task-occurrence"; observed_at=42.; task_id; work=Submitted;
      actor=Some "worker"; owner=Some "worker"; goal_ids=Known []; revision_digest; canonical_details=None;
      causes=[]; turn_ref=None} in
  let state, row = Input.record ~sequence:1 input Input.empty in
  let raw = Input.committed_to_yojson row in
  let replace name f obj = `Assoc (Yojson.Safe.Util.to_assoc obj
      |> List.map (fun (key,value) -> key, if key=name then f value else value)) in
  let earlier = replace "input" (fun value -> `Assoc (List.remove_assoc "canonical_details"
        (Yojson.Safe.Util.to_assoc value))) raw in
  let stored = replace "pending" (fun _ -> `List [earlier]) (Input.to_yojson state) in
  let reopened = match Input.of_yojson stored with Ok value -> value | Error error -> fail error in
  let restored = Input.head reopened |> Option.get in
  check string "a checkpoint made from an earlier row still recognizes the same bytes"
    (Yojson.Safe.to_string earlier) (Yojson.Safe.to_string (Input.committed_to_yojson restored));
  check bool "an earlier source never invents a captured record" true (Input.evidence restored.input = Ok None);
  let changed = `Assoc ["from_status", `String "todo"; "to_status", `String "done"] in
  check bool "details of another transition cannot satisfy the committed revision" true
    (Result.is_error (Input.capture ~occurrence:input.event_id ~task:task_id ~action ~revision:revision_digest ~details:changed));
  let captured = Input.capture ~occurrence:input.event_id ~task:task_id ~action ~revision:revision_digest ~details
      |> Result.get_ok |> Input.evidence_to_yojson |> Yojson.Safe.Util.to_assoc in
  check bool "a repeated field cannot replace a private occurrence" true
    (Result.is_error (Input.evidence_of_yojson (`Assoc (("occurrence", `String "other") :: captured))))

let run_task_child operation base_path =
  let exe = Unix.realpath Sys.executable_name in
  let pid = Unix.create_process exe [|exe;operation;base_path|] Unix.stdin Unix.stdout Unix.stderr in
  match snd (Masc_test_deps.waitpid_nointr pid) with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail ("fixture process failed at " ^ operation)

let with_audit_child args f =
  let input, send = Unix.pipe ~cloexec:true () in
  let receive, output = Unix.pipe ~cloexec:true () in
  let exe = Unix.realpath Sys.executable_name in
  let pid = Unix.create_process exe (Array.of_list (exe :: args)) input output Unix.stderr in
  Unix.close input; Unix.close output;
  let send = Unix.out_channel_of_descr send and receive = Unix.in_channel_of_descr receive in
  let reaped = ref false in
  let wait () =
    let _, status = Masc_test_deps.waitpid_nointr pid in
    reaped := true;
    match status with Unix.WEXITED 0 -> ()
    | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail "audit fixture child failed" in
  Fun.protect ~finally:(fun () ->
    close_out_noerr send; close_in_noerr receive;
    if not !reaped then begin
      (try Unix.kill pid Sys.sigkill with Unix.Unix_error (Unix.ESRCH,_,_) -> ());
      ignore (Masc_test_deps.waitpid_nointr pid)
    end) (fun () -> f ~send ~receive ~wait)

let descriptor_still_names fd (original:Unix.stats) =
  match Unix.fstat fd with
  | now -> now.st_dev=original.st_dev && now.st_ino=original.st_ino
  | exception Unix.Unix_error (Unix.EBADF,_,_) -> false

let cut_audit_append base_path source_path =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let config = Workspace.default_config base_path in
    let audit = Filename.concat (Workspace.masc_dir config) Audit_log.store_dirname in
    let written = ref None in
    let prepare ~path =
      if not (String.starts_with ~prefix:(audit ^ "/") path) || Sys.file_exists path
      then fail "audit fixture writer did not select a new day file in its workspace";
      print_endline path;
      if input_line stdin <> "start append" then fail "missing reader setup";
      write_text path (Fs_compat.load_file source_path);
      let partial = ref false in
      fun fd bytes offset length ->
        if !partial then begin
          print_endline "partial write";
          if input_line stdin <> "rollback" then fail "missing rollback instruction";
          raise (Unix.Unix_error (Unix.ENOSPC,"write",path))
        end else begin
          written := Some (fd,Unix.fstat fd);
          if length < 2 || String.sub bytes offset 2 <> "\n{" then fail "writer did not frame the interrupted row";
          let written = Unix.single_write_substring fd bytes offset 2 in
          if written <> 2 then fail "short audit cut";
          partial := true;
          written
        end in
    (match Fs_compat.with_locked_jsonl_write_for_testing ~prepare (fun () ->
       Audit_log.log_action config ~agent_id:"fixture" ~action:Audit_log.Broadcast ~outcome:Audit_log.Success ()) with
     | () -> fail "audit writer acknowledged its failed append"
     | exception Fs_compat.Append_io_error {errno=Some Unix.ENOSPC;_} -> ());
    let fd, inode = Option.get !written in
    check bool "actual failed Audit writer released its descriptor" false (descriptor_still_names fd inode);
    Unix._exit 0)

let read_during_audit_rollback base_path path request_id =
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let config = Workspace.default_config base_path in
    let written = ref None in
    Fs_compat.with_locked_jsonl_write_for_testing ~prepare:(fun ~path:_ fd bytes offset length ->
      written := Some (fd, Unix.fstat fd);
      Unix.single_write_substring fd bytes offset length) (fun () ->
        Fs_compat.append_jsonl_rows_locked path "{}\n");
    let prior, inode = Option.get !written in
    check bool "completed locked writer left no cache-owned fd for the Audit inode" false
      (descriptor_still_names prior inode);
    let cache_dir = Filename.concat base_path "ordinary-cached-writers" in
    Fs_compat.mkdir_p cache_dir;
    let first, first_inode = Fs_compat.with_cached_writer_for_testing (Filename.concat cache_dir "first")
        (fun fd -> fd,Unix.fstat fd) in
    print_endline "reader prepared";
    if input_line stdin <> "read" then fail "no partial writer";
    let acquired () =
      (* Exercise actual LRU closure in the process owning the Audit read lock.
         The parent probes that same file before allowing fstat to continue. *)
      for i = 1 to Fs_compat_internal.Fd_cache.max_entries + 1 do
        Fs_compat.append_jsonl (Filename.concat cache_dir (string_of_int i)) (`Int i)
      done;
      check bool "unrelated writes evicted the original ordinary cached descriptor" false
        (descriptor_still_names first first_inode);
      print_endline "evicted while read-locked";
      if input_line stdin <> "capture" then fail "unconfirmed read lock" in
    let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ =
      fail "native Fusion dispatched on an uncommitted audit append" in
    let result = Dated_jsonl.For_testing.with_settled_read_contention ~path
      ~contended:(fun () -> print_endline "writer holds the file") ~acquired (fun () ->
        Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net:(Eio.Stdenv.net env) ~compute ~request_id) in
    check bool "native reader retained the unresolved source after rollback" true (Result.is_error result);
    let receipt = Patchbay_fusion_receipt.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id
        |> Result.get_ok |> Option.get in
    (match receipt.phase with Queued _ -> ()
     | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "the cut crossed native custody");
    Unix._exit 0))

let exercise_audit_rollback config ~request_id original =
  let base_path = config.Workspace.base_path in
  let seed = Filename.concat base_path "original-audit-row" in
  write_text seed original;
  let instruct channel message = output_string channel (message ^ "\n"); Stdlib.flush channel in
  with_audit_child ["--cut-audit-append";base_path;seed] (fun ~send:to_writer ~receive ~wait:writer ->
    let day = input_line receive in
    with_audit_child ["--read-audit-rollback";base_path;day;request_id] (fun ~send:to_reader ~receive:from_reader ~wait:reader ->
      check string "reader closed its prior Audit writer" "reader prepared" (input_line from_reader);
      instruct to_writer "start append";
      check string "writer reached the cut" "partial write" (input_line receive);
      check string "real writer placed its separator and next row prefix" (original ^ "\n{")
        (In_channel.with_open_bin day In_channel.input_all);
      instruct to_reader "read";
      check string "native reader reached the writer's exclusive lock" "writer holds the file" (input_line from_reader);
      instruct to_writer "rollback";
      writer ();
      check string "ordinary LRU eviction completed before the native snapshot" "evicted while read-locked" (input_line from_reader);
      let probe = Unix.openfile day [Unix.O_RDWR;Unix.O_CLOEXEC] 0 in
      let blocked = Fun.protect ~finally:(fun () -> Unix.close probe) (fun () ->
        match Unix.lockf probe Unix.F_TLOCK 0 with
        | () -> Unix.lockf probe Unix.F_ULOCK 0; false
        | exception Unix.Unix_error ((Unix.EACCES|Unix.EAGAIN),_,_) -> true) in
      check bool "eviction preserved the other process's shared Audit lock" true blocked;
      instruct to_reader "capture";
      reader ());
    check string "failed append rolled back its separator and partial next row" original
      (In_channel.with_open_bin day In_channel.input_all);
    day)

let commit_auto_start base_path =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let config = Workspace.default_config base_path in
    Patchbay_runtime.install ();
    let created = Workspace.add_task_with_result config ~created_by:"planner" ~title:"Recover auto-start"
      ~priority:2 ~description:"" |> Result.map_error Workspace.add_task_error_to_string |> Result.get_ok in
    Workspace_task.claim_task_r config ~agent_name:"builder" ~task_id:created.task_id ~auto_start:true ()
      |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
    Unix._exit 0)

let commit_fusion_task base_path =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let config = Workspace.default_config base_path in
    Workspace_metric_hooks.install ();
    Patchbay_runtime.install ();
    Patchbay_runtime.register_active_config config;
    let moved r = Result.map_error Masc_domain.masc_error_to_string r |> Result.get_ok |> ignore in
    let task_id = match Workspace.add_task_with_result config ~created_by:"planner" ~title:"original Task"
      ~priority:2 ~description:"cut the handoff" with
      | Ok task -> task.Workspace.task_id | Error e -> fail (Workspace.add_task_error_to_string e) in
    moved (Workspace_task.claim_task_r config ~agent_name:"builder" ~task_id ());
    moved (Workspace_task.transition_task_r config ~task_id ~agent_name:"builder"
      ~action:Masc_domain.Start ~notes:"original start notes" ());
    let state_path = Patchbay_runtime.state_file_path ~config_root:(config_root config) in
    let state = Fs_compat.load_file state_path |> Yojson.Safe.from_string in
    check string "claim and start do not count as committed Task progress" "[]"
      (Yojson.Safe.Util.member "task_outputs" state |> Yojson.Safe.to_string);
    moved (Workspace_task.transition_task_r config ~task_id ~agent_name:"builder"
      ~action:Masc_domain.Submit_for_verification ~notes:"original submitted notes"
      ~prepare_verification_request:(Verification_protocol.create_submit_request ~config) ());
    let verification_id = match List.find_opt (fun (t:Masc_domain.task) -> t.id=task_id) (Workspace.get_tasks_raw config) with
      | Some {task_status=Masc_domain.AwaitingVerification v;_} -> v.verification_id
      | Some {task_status=(Todo | Claimed _ | InProgress _ | Done _ | Cancelled _);_} | None ->
          fail "Task writer did not commit its submission" in
    moved (Workspace_task.commit_verdict_r config ~task_id ~verification_id
      ~authority:(Masc_domain.Human_operator {operator_id="explicit-reviewer"})
      ~verdict:Masc_domain.Verdict_approved ~notes:"original approved notes" ());
    Unix._exit 0)

let accept_fusion_tasks base_path =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let config = Workspace.default_config base_path in
    (* A fresh process has no serving switch: acceptance writes the native
       queued receipt and no worker starts before this process exits. *)
    (match Patchbay_runtime.retry_pending_deliveries ~config with
     | Ok () -> () | Error why -> fail (Patchbay_runtime.emit_error_to_string why));
    Unix._exit 0)

let task_transition_fusion recovery () = with_workspace (fun env config ->
  let module E = Patchbay_engine in
  let module F = Patchbay_fusion_receipt in
  let unwrap = function Ok value -> value | Error reason -> fail reason in
  let root = config_root config and masc_dir = Workspace.masc_dir config in
  let cable id from target = Printf.sprintf "\n[[cables]]\nid=%S\nfrom=%S\nto=%S\n" id from target in
  let verdict_utility, verdict_cables, expected_count = match recovery with
    | Existing_queue -> "", "", 3
    | Fresh_task ->
        let utility = "[[utilities]]\nid=\"verdict-join\"\nkind=\"join\"\nslots=[\"work\",\"verdict\"]\n" in
        let cables = cable "submitted-work" "domain:tasks.out.task_submitted" "utility:verdict-join.in.slot:work"
          ^ cable "review-verdict" "domain:verifier.out.verdict_approved" "utility:verdict-join.in.slot:verdict"
          ^ cable "reviewed" "utility:verdict-join.out.fire" "fusion:fixture.in.deliberate" in
        utility, cables, 4 in
  write_text (Filename.concat root "patches/task-review.toml")
    ("[patch]\nname=\"Task review\"\nenabled=true\noperator_authority=true\n"
     ^ "[[utilities]]\nid=\"joined\"\nkind=\"join\"\nslots=[\"submitted\",\"approved\"]\n"
     ^ verdict_utility
     ^ cable "started" "domain:tasks.out.task_started" "fusion:fixture.in.deliberate"
     ^ cable "direct" "domain:tasks.out.task_submitted" "fusion:fixture.in.deliberate"
     ^ cable "first" "domain:tasks.out.task_submitted" "utility:joined.in.slot:submitted"
     ^ cable "second" "domain:tasks.out.task_done" "utility:joined.in.slot:approved"
     ^ cable "paired" "utility:joined.out.fire" "fusion:fixture.in.deliberate"
     ^ cable "wire" "domain:tasks.out.task_done" "keeper:observer.in.inbox" ^ "wake=\"carry\"\n" ^ verdict_cables);
  let runtime_path = Fusion_config_loader.runtime_toml_path ~base_path:config.base_path in
  if not (String.starts_with ~prefix:(config.base_path ^ "/") runtime_path) then fail "Fusion policy outside the fixture";
  write_text runtime_path "[fusion]\nenabled=true\ndefault_preset=\"fixture\"\n[fusion.presets.fixture]\npanel=[\"model-a\"]\njudge=\"judge-b\"\npanel_system_prompt=\"review\"\njudge_system_prompt=\"decide\"\n";
  let child operation = run_task_child operation config.base_path in
  let native_dir = F.receipts_dir ~masc_dir in
  write_text native_dir "receiver unavailable before custody";
  child "--commit-fusion-task";
  let state_path = Patchbay_runtime.state_file_path ~config_root:root in
  let state_bytes = Fs_compat.load_file state_path in
  let engine () = E.state_of_yojson (Yojson.Safe.from_string (Fs_compat.load_file state_path)) |> unwrap in
  let expected = List.map (fun (row:E.pending_delivery) ->
    let inputs = E.frozen_inputs_for_event (engine ()) ~event_id:row.event.event_id in
    let records = Patchbay_frozen_input.tasks inputs in
    let moves = List.filter_map (fun (r:Patchbay_task_input.evidence) ->
        Option.map Patchbay_task_input.Action.to_string (Patchbay_task_input.action r.work)) records
      |> List.sort String.compare in
    let label = row.primary.ref_cable_id in
    if label = "reviewed" then
      check bool "the Join also carries the producer's committed approval" true
        (List.exists (fun (r:Patchbay_task_input.evidence) -> r.work = Approved "builder") records);
    let expected_moves = match label with
      | "direct" | "reviewed" -> ["submit_for_verification"]
      | "started" -> ["start"]
      | "paired" -> ["done";"submit_for_verification"]
      | other -> fail ("unexpected pending Fusion cable " ^ other) in
    check (list string) ("engine retained original occurrences for " ^ label)
      expected_moves moves;
    let public = Yojson.Safe.to_string (E.envelope_to_yojson row.event) in
    check bool "private execution notes never appear on the cable" false
      (Astring.String.is_infix ~affix:"original " public);
    let public_wake = E.wake_receipt_to_yojson
        {steer=false;primary=row.primary;also_via=[];active_via=[row.primary];event=row.event} in
    check bool "public wake receipt contains references without notes" false
      (Astring.String.is_infix ~affix:"original " (Yojson.Safe.to_string public_wake));
    let id = match row.target with
      | E.Fusion {preset;revision_digest;_} -> F.make_request_id ~patch_id:"task-review" ~cable_id:label
          ~preset_slug:(FC.slug_to_string preset) ~subject_key:row.event.subject_key ~input_revision_digest:revision_digest |> unwrap
      | E.Keeper _ | Addon_refresh _ | Addon_observation _ | Addon_act _ -> fail "unexpected unfinished receiver" in
    id,records) (E.pending_deliveries (engine ())) in
  check int "every selected direct or joined Task cable has a receiver" expected_count (List.length expected);
  let carry = Patchbay_runtime.carry_file_path ~config_root:root ~keeper_name:"observer" |> unwrap in
  check bool "actual Keeper payload excludes private Task notes" false
    (Astring.String.is_infix ~affix:"original approved notes" (Fs_compat.load_file carry));
  let view = Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~query:"{ patchbay { state { __typename } patches { id cables { id } } } }" () in
  check bool "the Patchbay query can read the new state" true
    (Yojson.Safe.Util.member "errors" (Yojson.Safe.from_string view.body) = `Null);
  check bool "the Patchbay query exposes no captured Task notes" false
    (Astring.String.is_infix ~affix:"original start notes" view.body);
  Unix.unlink native_dir;
  child "--accept-fusion-tasks";
  List.iter (fun (id, expected_rows) ->
    let receipt = F.read_receipt ~masc_dir ~request_id:id |> unwrap |> Option.get in
    match receipt.phase with
    | F.Queued {inputs;event} ->
        check bool "separate receiver process retained the same original records" true
          (Patchbay_frozen_input.tasks inputs = expected_rows);
        (match recovery with
         | Fresh_task -> ()
         | Existing_queue ->
             let phase = `Assoc ["state",`String "queued";"event",E.envelope_to_yojson event;"goal_inputs",`List []] in
             let fields = Yojson.Safe.Util.to_assoc (F.receipt_to_yojson receipt) in
             write_text (F.receipt_path ~masc_dir ~request_id:id |> unwrap)
               (Yojson.Safe.to_string (`Assoc (("phase",phase)::List.remove_assoc "phase" fields))))
    | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "receiver did not survive as Queued") expected;
  (match recovery with
   | Fresh_task ->
       let audit = Filename.concat masc_dir Audit_log.store_dirname in
       Unix.rename audit (audit ^ "-held-by-fixture")
   | Existing_queue -> ());
  let seen = ref [] and judge_calls = ref 0 and verified_ids = ref [] in
  let module Panel = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ~groups:_ ~prompt ?on_tool_trace:_ ?on_seat_routes:_ () =
      let json = Yojson.Safe.from_string prompt in
      let open Yojson.Safe.Util in
      let evidence = json |> member "evidence" |> to_list |> List.map (member "record") in
      let records, linked = List.partition (fun row -> member "transition" row <> `Null) evidence in
      if linked <> [] then begin
        let verdict = List.find (fun row -> member "verdict" row <> `Null) linked in
        let request = member "request" verdict and decision = member "verdict" verdict in
        let id = request |> member "id" |> to_string in
        check string "the final Join arrival is the verdict for this submission" id
          (decision |> member "verification_id" |> to_string);
        check string "the verifier approved the joined Task" "approved" (decision |> member "verdict" |> to_string);
        verified_ids := id :: !verified_ids
      end;
      List.iter (fun record ->
        let details = member "details" record in
        check string "received original performer" "builder" (details |> member "from_performer" |> to_string);
        match record |> member "transition" |> to_string with
        | "start" ->
            check string "received exact start notes" "original start notes" (details |> member "notes" |> to_string);
            check string "start began in its claimed state" "claimed" (details |> member "from_status" |> to_string);
            check string "start entered its working state" "in_progress" (details |> member "to_status" |> to_string)
        | "submit_for_verification" ->
            check string "received exact submitted notes" "original submitted notes" (details |> member "notes" |> to_string)
        | "done" ->
            check string "received exact approved notes" "original approved notes" (details |> member "notes" |> to_string);
            check string "received the original completion authority" "explicit-reviewer" (details |> member "authority" |> to_string)
        | other -> fail ("unexpected panel transition " ^ other)) records;
      seen := (List.sort Stdlib.compare records) :: !seen;
      [Fusion_types.Answered {model="model-a";answer="read original";usage={input_tokens=1;output_tokens=1}}]
  end in
  let module Judge = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
      ~question:_ ~panel:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () =
      incr judge_calls;
      Ok ({Fusion_types.consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];blind_spots=[];
          resolved_answer="confirmed";decision=Answer "confirmed"}, {Fusion_types.input_tokens=1;output_tokens=1})
    let run_refine ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
      ~question:_ ~panel:_ ~prior:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected refine"
    let run_meta ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
      ~question:_ ~panel:_ ~priors:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected meta"
  end in
  let module Compute = Fusion_orchestrator.For_testing.Make(Panel)(Judge) in
  Eio.Switch.run (fun sw ->
    let net = Eio.Stdenv.net env in
    Eio_context.with_test_env ~sw ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~net (fun () ->
    (match recovery with
     | Fresh_task -> ()
     | Existing_queue ->
         let audit = Filename.concat masc_dir Audit_log.store_dirname in
         let saved = audit ^ "-held-by-fixture" in
         Unix.rename audit saved;
         write_text audit "unreadable audit directory";
         List.iter (fun (request_id, _) ->
           let result = Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net
               ~compute:Compute.compute_for_patch ~request_id in
           check bool "historical source I/O failed before dispatch" true (Result.is_error result);
           match (F.read_receipt ~masc_dir ~request_id |> unwrap |> Option.get).phase with
           | F.Queued _ -> ()
           | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "unreadable historical source finished a request") expected;
         check int "unreadable historical source ran no judge" 0 !judge_calls;
         Unix.unlink audit;
         let start_id, _ = List.find (fun (_,rows) -> List.exists
             (fun (row:Patchbay_task_input.evidence) -> row.work=Started) rows) expected in
         let rec start_line path =
           if Sys.is_directory path then Sys.readdir path |> Array.to_list
             |> List.find_map (fun name -> start_line (Filename.concat path name))
           else if Filename.check_suffix path ".jsonl" then
             Fs_compat.load_file path |> String.split_on_char '\n' |> List.find_opt (fun line ->
               String.trim line <> "" &&
               Yojson.Safe.Util.member "action" (Yojson.Safe.from_string line) = `String "start_task")
           else None in
         let line = start_line saved |> Option.get in
         let day = exercise_audit_rollback config ~request_id:start_id line in
         let run_start () = Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net
             ~compute:Compute.compute_for_patch ~request_id:start_id in
         check bool "parseable original bytes without their final LF stay uncommitted" true (Result.is_error (run_start ()));
         (match (F.read_receipt ~masc_dir ~request_id:start_id |> unwrap |> Option.get).phase with
          | F.Queued _ -> ()
          | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "Fusion consumed an unterminated audit row");
         check int "the incomplete row reached no model" 0 !judge_calls;
         (* The actual interrupted day is explicit here even if midnight passed
            during the two-process cut. Both writes use the Audit append lock. *)
         let followup = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string line) |> List.map (function
           | "action",_ -> "action", `String (Audit_log.action_to_string Audit_log.Broadcast)
           | "details",_ -> "details", `Null
           | field -> field) in
         Fs_compat.append_jsonl_rows_locked day (Yojson.Safe.to_string (`Assoc followup) ^ "\n");
         run_start () |> unwrap;
         check int "completing the same original row recovers the native request once" 1 !judge_calls;
         Fs_compat.remove_tree audit;
         Unix.rename saved audit;
         let submission = List.concat_map snd expected
           |> List.find (fun (row:Patchbay_task_input.evidence) -> row.work = Submitted) in
         let original = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string submission.details) in
         let other = `Assoc (["event_family",`String "task_transition"; "transition",`String "submit_for_verification";
                               "task_id",`String submission.task; "agent_id",`String "builder";
                               "notes",`String "later audit row with a different revision"]
                              @ List.remove_assoc "notes" original) in
         Audit_log.log_action config ~agent_id:"builder" ~action:(Audit_log.task_transition_action Submit_for_verification)
           ~details:other ~outcome:Audit_log.Success ());
    List.iter (fun (request_id,_) ->
      Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net ~compute:Compute.compute_for_patch ~request_id |> unwrap;
      let evidence = Fusion_evidence_store.read_terminal ~masc_dir ~run_id:request_id () |> unwrap in
      match evidence.record.body with Settled_evidence _ -> () | Degraded_terminal _ -> fail "exact Task transition was degraded") expected;
    write_text state_path state_bytes;
    Patchbay_runtime.retry_pending_deliveries ~config |> Result.map_error Patchbay_runtime.emit_error_to_string |> unwrap;
    check int "lost engine ack reconciled without another panel" expected_count !judge_calls;
    check int "the cable closed by the real verifier offered its panel once"
      (match recovery with Fresh_task -> 1 | Existing_queue -> 0) (List.length !verified_ids);
    check int "every receiver obligation acknowledged" 0 (List.length (E.pending_deliveries (engine ())));
    let expected_records = List.map (fun (_,rows) ->
      rows |> List.filter (fun (r:Patchbay_task_input.evidence) -> Option.is_some (Patchbay_task_input.action r.work))
           |> List.map Patchbay_task_input.contents |> List.sort Stdlib.compare) expected in
    check bool "each panel got its exact, digest-verified initial transition or Join pair" true
      (List.sort Stdlib.compare expected_records = List.sort Stdlib.compare !seen);
    let raw = E.state_to_yojson (engine ()) |> Yojson.Safe.Util.member "goal_inputs" in
    check string "last acknowledgement releases the private Task material" "[]" (Yojson.Safe.to_string raw))))

let test_auto_start_after_engine_failure () = with_workspace (fun _env config ->
  let module I = Patchbay_task_input in
  let module F = Patchbay_fusion_receipt in
  let root = config_root config and masc_dir = Workspace.masc_dir config in
  write_text (Filename.concat root "patches/started.toml")
    "[patch]\nname=\"Started\"\nenabled=true\noperator_authority=true\n[[cables]]\nid=\"on-start\"\nfrom=\"domain:tasks.out.task_started\"\nto=\"fusion:fixture.in.deliberate\"\n";
  let path = Patchbay_runtime.state_file_path ~config_root:root in
  write_text path "{unreadable engine";
  run_task_child "--commit-auto-start" config.base_path;
  let backlog = Workspace.read_backlog config in
  let creation = I.head backlog.patchbay_task_inputs |> Option.get in
  check bool "the prior creation also survived" true (creation.input.work=Created && not creation.changed);
  let after_creation = I.acknowledge creation backlog.patchbay_task_inputs in
  let claim = I.head after_creation |> Option.get in
  let start = I.head (I.acknowledge claim after_creation) |> Option.get in
  check bool "one primary commit retained two ordered moves" true
    (claim.input.work=Claimed && start.input.work=Started && claim.sequence < start.sequence
     && claim.input.event_id <> start.input.event_id && not claim.changed && not start.changed);
  let task = List.find (fun (task:Masc_domain.task) -> task.id=start.input.task_id) backlog.tasks in
  check string "Task authority has already committed start" "in_progress" (Masc_domain.task_status_to_string task.task_status);
  let witness = I.evidence start.input |> Result.get_ok |> Option.get in
  check (list string) "no native receiver while the engine cannot read its state" []
    (F.request_ids ~masc_dir |> Result.get_ok);
  Unix.unlink path;
  run_task_child "--accept-fusion-tasks" config.base_path;
  run_task_child "--accept-fusion-tasks" config.base_path;
  check bool "primary acknowledged both original moves" true
    (I.head (Workspace.read_backlog config).patchbay_task_inputs = None);
  match F.request_ids ~masc_dir |> Result.get_ok with
  | [id] ->
      (match (F.read_receipt ~masc_dir ~request_id:id |> Result.get_ok |> Option.get).phase with
       | F.Queued {event;inputs} ->
           check string "restart delivered the original event once" start.input.event_id event.event_id;
           check bool "restart retained the same original evidence" true (Patchbay_frozen_input.tasks inputs=[witness])
       | Dispatched | Terminal_pending_emit _ | Emitted _ -> fail "the native worker had no serving switch")
  | [] | _ :: _ :: _ -> fail "a single actual start must yield one native Fusion request")

(* Routing consumes a durable source only after its relevant configuration is
   known. These fixtures obstruct real files; they do not substitute a routing
   result or weaken an unavailable input into an empty roster. *)
let routing_engine config =
  let path = Patchbay_runtime.state_file_path ~config_root:(config_root config) in
  if Sys.file_exists path then
    Fs_compat.load_file path |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> Result.get_ok
  else Patchbay_engine.empty_state

let obstruct_routing_path ~directory path f =
  let saved = path ^ ".saved" in
  Unix.rename path saved;
  (if directory then Unix.mkdir path 0o700 else write_text path "not a directory");
  Fun.protect ~finally:(fun () ->
    (if directory then Unix.rmdir path else Unix.unlink path);
    Unix.rename saved path) f

let test_goal_waits_for_routing_files whole_directory () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  let initial = cursor_in config in
  round_trip config goal_id ~by:(Row.Person "operator");
  let resumed = last_row config in
  let patches = Patchbay_toml.patches_dir ~config_root:(config_root config) in
  let path = if whole_directory then patches else Filename.concat patches "goal.toml" in
  obstruct_routing_path ~directory:(not whole_directory) path (fun () ->
    (match Producer.catch_up ~config () with
     | Error (Producer.Engine_refused {error;_}) ->
         check refusal_testable "configuration read failure" Patchbay_runtime.Routing_inputs_unavailable error.refusal
     | Error ((Producer.File_unusable _ | Producer.Ledger_unusable _) as error) -> fail (Producer.error_to_string error)
     | Ok _ -> fail "the producer consumed an unreadable routing graph");
    check cursor_testable "the ledger cursor stays before the occurrence" initial (cursor_in config);
    check bool "no false engine Goal checkpoint" true (field "last_goal_event" (Patchbay_engine.state_to_yojson (routing_engine config)) = `Null);
    check int "no partial receiver" 0 (schedule_count config));
  check (list string) "the original occurrence recovers" [resumed.event_id] (event_ids (catch_up config));
  check int "one real receiver" 1 (schedule_count config);
  ignore (catch_up config);
  check int "another recovery does not redeliver" 1 (schedule_count config))

let test_invalid_patch_does_not_hold_readable_goal () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  write_text (Filename.concat (config_root config) "patches/rejected.toml") "[patch\n";
  round_trip config goal_id ~by:(Row.Person "operator");
  check int "a deterministic invalid file does not hold a healthy cable" 1 (List.length (wakes (catch_up config))))

let routing_fixture config f =
    (match Runtime_account_access.keeper_access_environment () with
     | Test_operator_access -> ()
     | No_keeper_access | Multi_account_zone _ -> fail "the test executable's operator authority is unavailable");
    let root = config_root config in
    let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
    write_text (Filename.concat root "groups/workers.toml") "[group]\nname=\"Workers\"\n";
    List.iter (fun name -> write_text (Filename.concat keepers (name ^ ".toml"))
      (Printf.sprintf "[keeper]\nname=%S\ngroup=\"workers\"\ninstructions=\"work\"\n" name)) ["worker-a";"worker-b"];
    Patchbay_runtime.install ();
    f keepers

let routing_carry_count config keeper =
  let path = Patchbay_runtime.carry_file_path ~config_root:(config_root config) ~keeper_name:keeper |> Result.get_ok in
  match read_text path with None -> 0 | Some raw ->
    Yojson.Safe.from_string raw |> field "items" |> Yojson.Safe.Util.to_list |> List.length

let routing_created config ~by =
  match Workspace.add_task_with_result config ~created_by:by ~title:"routing recovery" ~priority:2 ~description:"" with
  | Ok row -> row.task_id | Error e -> fail (Workspace.add_task_error_to_string e)

let routing_cable id source target = Printf.sprintf
  "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"carry\"\nexclude_actor=false\n" id source target

let test_group_membership_read_holds_only_related_sources whole_directory () = with_workspace (fun _ config ->
  routing_fixture config (fun keepers ->
    let root = config_root config in
    write_text (Filename.concat root "patches/work.toml")
      ("[patch]\nname=\"Work\"\nenabled=true\n"
       ^ routing_cable "broadcast" "keeper:coordinator.out.task_created" "group:workers.in.broadcast"
       ^ routing_cable "claim" "domain:tasks.out.task_claimed" "keeper:claim-reader.in.inbox"
       ^ routing_cable "independent" "keeper:other.out.task_created" "keeper:observer.in.inbox");
    let path = if whole_directory then keepers else Filename.concat keepers "worker-b.toml" in
    obstruct_routing_path ~directory:(not whole_directory) path (fun () ->
      let task_id = routing_created config ~by:"coordinator" in
      check bool "the actual creation hook retains its occurrence" true (Option.is_some (Patchbay_engine.first_source (routing_engine config)));
      check int "no partial broadcast" 0 (routing_carry_count config "worker-a");
      Workspace_task.claim_task_r config ~agent_name:"worker-a" ~task_id ()
        |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
      check int "a direct claim cannot pass its own held creation" 0 (routing_carry_count config "claim-reader");
      ignore (routing_created config ~by:"other");
      check int "a direct cable does not depend on this roster" 1 (routing_carry_count config "observer");
      (match Patchbay_runtime.retry_pending_deliveries ~config with
       | Error error when Patchbay_runtime.equal_emit_refusal error.refusal Patchbay_runtime.Routing_inputs_unavailable -> ()
       | Error error -> fail (Patchbay_runtime.emit_error_to_string error)
       | Ok () -> fail "recovery discarded an unknown member"));
    run_task_child "--retry-routing-inputs" config.base_path;
    List.iter (fun keeper -> check int "each original member receives once" 1 (routing_carry_count config keeper)) ["worker-a";"worker-b"];
    check int "the claim follows the recovered creation" 1 (routing_carry_count config "claim-reader");
    check bool "the source left durable custody after routing" true (Option.is_none (Patchbay_engine.first_source (routing_engine config)));
    ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
    check int "recovery did not repeat the broadcast" 1 (routing_carry_count config "worker-b")))

let test_held_creation_allows_an_independent_turn () = with_workspace (fun _ config ->
  routing_fixture config (fun keepers ->
    let module P = Patchbay_runtime in
    let moved result = result |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore in
    write_text (Filename.concat (config_root config) "patches/work.toml")
      ("[patch]\nname=\"Independent turns\"\nenabled=true\n"
       ^ routing_cable "held" "keeper:coordinator.out.task_created" "group:workers.in.broadcast"
       ^ routing_cable "claim" "domain:tasks.out.task_claimed" "keeper:claims.in.inbox"
       ^ routing_cable "submit" "domain:tasks.out.task_submitted" "keeper:submissions.in.inbox"
       ^ routing_cable "decision" "domain:verifier.out.verdict_approved" "keeper:decisions.in.inbox"
       ^ routing_cable "first-close" "keeper:maker-a.out.turn_closed" "keeper:first-close.in.inbox"
       ^ routing_cable "second-close" "keeper:maker-b.out.turn_closed" "keeper:second-close.in.inbox");
    let turn keeper_name work =
      P.with_turn_causality ~keeper_name (fun () ->
        let turn = Ids.Turn_ref.make ~trace_id:keeper_name ~absolute_turn:1 in
        let started,_ = P.on_keeper_turn_started ~config ~keeper_name ~turn in
        work ();
        let required = Option.get (P.required_task_revision started) in
        let closed = P.prepare_turn_closure ~now:(Time_compat.now ()) ~keeper_name ~started:(Some started) in
        P.admit_turn_closure ~config closed |> Result.map_error P.emit_error_to_string |> Result.get_ok;
        required) in
    let high_water () = routing_engine config |> Patchbay_engine.state_to_yojson
      |> field "routed_task_sequence" |> Yojson.Safe.Util.to_int in
    let high = obstruct_routing_path ~directory:true (Filename.concat keepers "worker-b.toml") (fun () ->
      let held = routing_created config ~by:"coordinator" in
      let same_turn = routing_created config ~by:"other" in
      let independent = routing_created config ~by:"other" in
      let first = turn "maker-a" (fun () ->
        moved (Workspace_task.claim_task_r config ~agent_name:"maker-a" ~task_id:held ());
        moved (Workspace_task.claim_task_r config ~agent_name:"maker-a" ~task_id:same_turn ())) in
      let second = turn "maker-b" (fun () ->
        let task_id = independent and agent_name = "maker-b" in
        moved (Workspace_task.claim_task_r config ~agent_name ~task_id ~auto_start:true ());
        moved (Workspace_task.transition_task_r config ~task_id ~agent_name
          ~action:Masc_domain.Submit_for_verification ~notes:"independent work"
          ~prepare_verification_request:(Verification_protocol.create_submit_request ~config) ());
        let verification_id = match Workspace_backlog.find_task_in_backlog_opt
            (Workspace_backlog.read_backlog config) task_id with
          | Some {task_status=Masc_domain.AwaitingVerification v;_} -> v.verification_id
          | Some {task_status=(Todo | Claimed _ | InProgress _ | Done _ | Cancelled _);_} | None ->
              fail "missing submission" in
        moved (Workspace_task.commit_verdict_r config ~task_id ~verification_id
          ~authority:(Masc_domain.Human_operator {operator_id="reviewer"})
          ~verdict:Masc_domain.Verdict_approved ~notes:"accepted" ())) in
      (match P.retry_pending_deliveries ~config with
       | Error error when P.equal_emit_refusal error.refusal P.Routing_inputs_unavailable -> ()
       | Error error -> fail (P.emit_error_to_string error)
       | Ok () -> fail "the unavailable roster was treated as empty");
      check bool "the independent turn advanced the high-water mark" true (first < second && second <= high_water ());
      List.iter (fun reader -> check int ("independent " ^ reader) 1 (routing_carry_count config reader))
        ["claims";"submissions";"decisions";"second-close"];
      check int "later work did not release the first turn or its second claim" 0 (routing_carry_count config "first-close");
      high_water ()) in
    run_task_child "--retry-routing-inputs" config.base_path;
    check int "older moves cannot lower the high-water mark" high (high_water ());
    check int "both claims of the first turn followed the original creation" 3 (routing_carry_count config "claims");
    List.iter (fun reader -> check int ("one delivery after recovery for " ^ reader) 1 (routing_carry_count config reader))
      ["first-close";"second-close";"submissions";"decisions"]))

let test_unavailable_task_route_preserves_order_and_independent_input () = with_workspace (fun _ config ->
  routing_fixture config (fun keepers ->
    let module I = Patchbay_task_input in
    let patch = Filename.concat (config_root config) "patches/work.toml" in
    write_text patch ("[patch]\nname=\"Ordered work\"\nenabled=true\n"
      ^ routing_cable "first" "domain:tasks.out.task_started" "group:workers.in.broadcast"
      ^ routing_cable "later" "domain:tasks.out.task_cancelled" "keeper:later.in.inbox"
      ^ routing_cable "independent" "keeper:other.out.task_created" "keeper:observer.in.inbox");
    let input event_id work : I.intent =
      let action = Option.get (I.action work) in
      let details = `Assoc ["from_status",`String "claimed"; "to_status",`String (I.Action.to_string action)] in
      {event_id;observed_at=42.;task_id="task-ordered";work;actor=Some "coordinator";owner=Some "coordinator";goal_ids=Known [];
       revision_digest=I.Revision.task_transition_revision_digest ~task_id:"task-ordered" ~action_tag:(I.Action.to_string action) ~details;
       canonical_details=Some (Yojson.Safe.to_string details);causes=[];turn_ref=None} in
    let outbox, _ = I.record ~sequence:1 (input "first-start" Started) I.empty in
    let patchbay_task_inputs, later = I.record ~sequence:2 (input "later-cancel" Cancelled) outbox in
    Workspace_backlog.write_backlog config {(Workspace.read_backlog config) with patchbay_task_inputs};
    ignore (Result.get_ok (Workspace_patchbay_task_outbox.drain config ~accept:(fun row ->
      Patchbay_runtime.receive_committed_task ~config row |> Result.map_error Patchbay_runtime.emit_error_to_string)));
    (* The independent producer is also queued, not delivered before the pass. *)
    obstruct_routing_path ~directory:true patch (fun () -> ignore (routing_created config ~by:"other"));
    obstruct_routing_path ~directory:true (Filename.concat keepers "worker-b.toml") (fun () ->
      (match Patchbay_runtime.retry_pending_deliveries ~config with
       | Error error when Patchbay_runtime.equal_emit_refusal error.refusal Patchbay_runtime.Routing_inputs_unavailable -> ()
       | Error error -> fail (Patchbay_runtime.emit_error_to_string error)
       | Ok () -> fail "the first Task was silently skipped");
      let state = routing_engine config in
      check int "the blocked Task did not advance the watermark" 0 (field "routed_task_sequence" (Patchbay_engine.state_to_yojson state) |> Yojson.Safe.Util.to_int);
      check int "the later Task did not overtake it" 0 (routing_carry_count config "later");
      check int "the independent queued source passed the held Task" 1 (routing_carry_count config "observer"));
    ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
    check int "both Task commits routed in order" later.sequence (field "routed_task_sequence" (Patchbay_engine.state_to_yojson (routing_engine config)) |> Yojson.Safe.Util.to_int);
    check int "the later Task now reaches its receiver" 1 (routing_carry_count config "later");
    check int "no duplicate independent source" 1 (routing_carry_count config "observer")))

let test_unselected_switch_does_not_require_its_group () = with_workspace (fun _ config ->
  routing_fixture config (fun keepers ->
    write_text (Filename.concat (config_root config) "patches/switch.toml")
      ("[patch]\nname=\"Selected path\"\nenabled=true\n"
       ^ "[[utilities]]\nid=\"choice\"\nkind=\"switch\"\nbranches=[\"selected=any\",\"unused=verdict:rejected\"]\n"
       ^ routing_cable "entry" "keeper:coordinator.out.task_created" "utility:choice.in.trigger"
       ^ routing_cable "selected" "utility:choice.out.branch:selected" "keeper:observer.in.inbox"
       ^ routing_cable "unused" "utility:choice.out.branch:unused" "group:workers.in.broadcast");
    obstruct_routing_path ~directory:true (Filename.concat keepers "worker-b.toml") (fun () ->
      ignore (routing_created config ~by:"coordinator");
      check int "the actual selected branch reaches its recipient" 1 (routing_carry_count config "observer");
      check bool "the unused branch did not park the source" true (Option.is_none (Patchbay_engine.first_source (routing_engine config))))))

let test_group_source_alias_waits_for_the_producer_declaration () = with_workspace (fun _ config ->
  routing_fixture config (fun keepers ->
    write_text (Filename.concat (config_root config) "patches/source.toml")
      ("[patch]\nname=\"Group voice\"\nenabled=true\n"
       ^ routing_cable "voice" "group:workers.out.task_created" "keeper:observer.in.inbox");
    obstruct_routing_path ~directory:true (Filename.concat keepers "worker-a.toml") (fun () ->
      ignore (routing_created config ~by:"worker-a");
      check bool "unknown membership cannot suppress the source alias" true (Option.is_some (Patchbay_engine.first_source (routing_engine config)));
      check int "no invented alias delivery" 0 (routing_carry_count config "observer"));
    ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
    check int "the original group voice recovers" 1 (routing_carry_count config "observer")))

let test_actual_goal_gate_waits_without_holding_unrelated_routes () = with_workspace (fun _ config ->
  let goal_id = create config in
  routing_fixture config (fun _ ->
    write_text (Filename.concat (config_root config) "patches/gate.toml")
      ("[patch]\nname=\"Goal-dependent routing\"\nenabled=true\n"
       ^ routing_cable "gated" "keeper:coordinator.out.task_created" "keeper:observer.in.inbox"
       ^ Printf.sprintf "gate=%S\n" ("goal_phase:" ^ goal_id ^ "=executing")
       ^ routing_cable "independent" "keeper:other.out.task_created" "keeper:other-observer.in.inbox");
    obstruct_routing_path ~directory:true (Goal_store.goals_path config) (fun () ->
      ignore (routing_created config ~by:"coordinator");
      check bool "the gate's failed read retains the occurrence" true (Option.is_some (Patchbay_engine.first_source (routing_engine config)));
      ignore (routing_created config ~by:"other");
      check int "an unqueried Goal gate cannot block another source" 1 (routing_carry_count config "other-observer"));
    ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
    check int "the original gated source reaches its receiver" 1 (routing_carry_count config "observer")))

let test_actual_approval_gate_keeps_an_unknown_answer () = with_workspace (fun _ config ->
  routing_fixture config (fun _ ->
    write_text (Filename.concat (config_root config) "patches/approval.toml")
      ("[patch]\nname=\"Approval routing\"\nenabled=true\n"
       ^ routing_cable "gated" "keeper:coordinator.out.task_created" "keeper:observer.in.inbox"
       ^ "gate=\"approval_clear\"\n");
    Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path:config.base_path (fun () ->
      ignore (routing_created config ~by:"coordinator");
      check bool "unknown approval state is not false" true (Option.is_some (Patchbay_engine.first_source (routing_engine config))));
    ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
    check int "the original gate query recovers" 1 (routing_carry_count config "observer")))

let test_owner_lookup_cannot_fall_back_after_backlog_read_failure () = with_workspace (fun _ config ->
  routing_fixture config (fun _ ->
    let root = config_root config in
    write_text (Filename.concat root "patches/owner.toml")
      ("[patch]\nname=\"Owner routing\"\nenabled=true\n"
       ^ routing_cable "owner" "domain:tasks.out.task_created" "group:workers.in.route_owner");
    let scan = Patchbay_toml.scan_dir ~config_root:root in
    check (list string) "no rejected wiring" []
      (List.map (fun (row : Patchbay_toml.refused_patch) -> row.detail) scan.refused_patches);
    check (list (pair string (list string))) "one enabled patch with its Task-bearing cable"
      ["owner", ["owner"]] (List.filter_map (fun (p : Patchbay_toml.patch_doc) ->
        if p.enabled then Some (p.id, List.map (fun (c : Patchbay_signal.cable) -> c.id) p.cables) else None) scan.active_patches);
    (* Keep both sources queued while the patch is unreadable. A claim can
       now drain the creation outbox before its own post-commit callback. *)
    let task_id = obstruct_routing_path ~directory:true (Filename.concat root "patches/owner.toml") (fun () ->
      let task_id = routing_created config ~by:"planner" in
      Workspace_task.claim_task_r config ~agent_name:"worker-b" ~task_id ()
        |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
      task_id) in
    let performer backlog =
      Option.bind (Workspace_backlog.find_task_in_backlog_opt backlog task_id)
        (fun task -> Masc_domain.task_performer_of_status task.task_status) in
    check (option string) "the committed Task belongs to worker-b" (Some "worker-b")
      (performer (Workspace_backlog.read_backlog_r config |> Result.get_ok));
    let held () = match Patchbay_engine.first_source (routing_engine config) with
      | Some row when row.owner = Patchbay_engine.Owner_in_backlog && row.envelope.subject_key = task_id
          && Patchbay_signal.out_port_matches_fact FC.Out_task_created row.envelope.fact -> row.envelope
      | Some _ | None -> fail "the engine did not retain the original Task creation" in
    let check_refusal () =
      (match Workspace_backlog.read_backlog_observation_with_source_r config with
       | Ok {observed_backlog;recovered_from=Some _} ->
           check (option string) "the recovery copy names an owner but cannot authorize routing"
             (Some "worker-b") (performer observed_backlog)
       | Ok {recovered_from=None;_} -> fail "the primary unexpectedly supplied the observation"
       | Error error -> fail error);
      (match Patchbay_runtime.emit_trigger ~config (held ()) with
       | Error error -> check refusal_testable "owner lookup requires the authoritative primary"
           Patchbay_runtime.Routing_inputs_unavailable error.refusal
       | Ok _ -> fail "an unreadable owner was treated as unassigned");
      check int "no owner or fallback carry" 0
        (routing_carry_count config "worker-a" + routing_carry_count config "worker-b") in
    let primary = Workspace_backlog.backlog_path config in
    let occurrence = obstruct_routing_path ~directory:true primary (fun () ->
      check_refusal (); (held ()).event_id) in
    obstruct_routing_path ~directory:false primary (fun () ->
      write_text primary "{\"tasks\":false}";
      check_refusal ();
      check string "the exact source remains held after a malformed primary" occurrence (held ()).event_id);
    run_task_child "--retry-routing-inputs" config.base_path;
    let only_receipt keeper = match Patchbay_runtime.carry_file_path ~config_root:root ~keeper_name:keeper
        |> Result.get_ok |> read_text |> Option.map (fun raw -> field "items" (Yojson.Safe.from_string raw)) with
      | Some (`List [row]) -> row
      | _ -> failf "%s should have exactly one carried source" keeper in
    let owner_receipt = only_receipt "worker-b" in
    check string "the restored owner receives the original occurrence" occurrence
      (field "event_id" owner_receipt |> Yojson.Safe.Util.to_string);
    check int "the first idle member did not take the assigned Task" 0 (routing_carry_count config "worker-a");
    check bool "the original source left custody" true (Option.is_none (Patchbay_engine.first_source (routing_engine config)));
    let unassigned = routing_created config ~by:"planner" in
    let refs = field "refs" (only_receipt "worker-a") |> Yojson.Safe.Util.to_list in
    check bool "a genuinely unassigned new Task reaches the fallback member" true
      (List.exists (fun ref_ -> field "kind" ref_ = `String "task" && field "id" ref_ = `String unassigned) refs);
    check int "the owner's creation was delivered once" 1 (routing_carry_count config "worker-b")))

let retry_routing_inputs_in_fresh_process base_path =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Time_compat.set_clock (Eio.Stdenv.clock env);
    Eio_context.set_clock (Eio.Stdenv.clock env);
    Eio_guard.enable ();
    (match Runtime_account_access.keeper_access_environment () with
     | Test_operator_access -> ()
     | No_keeper_access | Multi_account_zone _ -> fail "the recovery executable's operator authority is unavailable");
    let config = Workspace.default_config base_path in
    match Patchbay_runtime.retry_pending_deliveries ~config with
    | Ok () -> () | Error error -> fail (Patchbay_runtime.emit_error_to_string error))

let () = match Array.to_list Sys.argv with
  | [_;"--retry-routing-inputs";base_path] -> retry_routing_inputs_in_fresh_process base_path
  | [_;"--cut-audit-append";base_path;source_path] -> cut_audit_append base_path source_path
  | [_;"--read-audit-rollback";base_path;day;request_id] -> read_during_audit_rollback base_path day request_id
  | [_;"--commit-auto-start";base_path] -> commit_auto_start base_path
  | [_;"--commit-fusion-task";base_path] -> commit_fusion_task base_path
  | [_;"--accept-fusion-tasks";base_path] -> accept_fusion_tasks base_path
  | _ -> run "patchbay_goal_producer"
    [ ( "catch_up",
        [ test_case "a ledger row wakes the keeper on its cable" `Quick
            test_a_ledger_row_wakes_the_keeper_on_its_cable
        ; test_case "domain identifiers survive the last Goal checkpoint" `Quick
            test_domain_ids_survive_ledger_checkpoint
        ; test_case "the cursor moves only after the engine saves" `Quick
            test_the_cursor_moves_only_after_the_engine_saves
        ; test_case "without a file the producer starts at the end" `Quick
            test_without_a_file_the_producer_starts_at_the_end
        ; test_case "a replaced ledger resumes after its anchor" `Quick test_a_replaced_ledger_resumes_after_its_anchor
        ; test_case "a malformed file is refused" `Quick test_a_malformed_file_is_refused
        ; test_case "the file takes back every id the ledger writes" `Quick
            test_the_file_takes_back_every_id_the_ledger_writes
        ; test_case "a row without its line break waits" `Quick test_a_row_without_its_line_break_waits
        ; test_case "a superseded review does not ring" `Quick test_a_superseded_review_does_not_ring
        ; test_case "a review that ends another way rings" `Quick
            test_a_review_that_ends_another_way_rings
        ; test_case "a review after a criterion edit rings on one cable" `Quick
            test_a_review_after_a_criterion_edit_rings_on_one_cable
        ; test_case "an outside move changes the revision" `Quick
            test_an_outside_move_changes_the_revision
        ; test_case "returning Goal phases advance with real measured content" `Quick
            test_returning_goal_phases_and_measurements
        ; test_case "a dropped goal leaves the file" `Quick test_a_dropped_goal_leaves_the_file
        ; test_case "reading a row again does not wake twice" `Quick
            test_reading_a_row_again_does_not_wake_twice
        ; test_case "a receiver recovers after the Goal cursor advanced and after receipt before ack" `Quick
            test_the_receiver_recovers_even_after_the_goal_cursor_moved
        ; test_case "state refuses a foreign or old delivery schema" `Quick test_the_state_requires_delivery_identity
        ; test_case "a Goal enters the native Fusion worker once across both handoff windows" `Quick
            test_fusion_receiver_runs_a_committed_goal_pending_before_handoff
        ; test_case "a retained Goal input survives rotation with another Goal's anchor" `Quick
            test_fusion_input_survives_removed_goal_context
        ; test_case "a retained Goal input survives occurrence replacement before handoff" `Quick
            test_fusion_input_survives_replaced_occurrence
        ; test_case "a Join retains both Goal occurrences through a ledger replacement" `Quick
            test_fusion_join_retains_each_goal_occurrence
        ; test_case "a returned group retains the private Goal through stalled Fusion and acknowledges once" `Quick
            test_returned_group_preserves_its_private_goal_input
        ; test_case "a restarted native Fusion receiver closes an interrupted call" `Quick
            test_the_native_fusion_receiver_recovers_an_interrupted_call
        ; test_case "a Fusion pointer that cannot be read now stays queued" `Quick
            test_a_fusion_ref_that_cannot_be_read_now_stays_queued
        ; test_case "a created Task and its Goal link reach the Fusion panel" `Quick
            test_a_created_task_and_its_goal_link_reach_the_panel
        ; test_case "a new cable cannot receive a previous empty routing decision" `Quick
            test_replaying_an_empty_route_after_adding_a_cable
        ; test_case "a ledger that cannot be read is shown" `Quick
            test_a_ledger_that_cannot_be_read_is_shown
        ; test_case "an unreadable row holds the rows after it" `Quick
            test_an_unreadable_row_holds_the_rows_after_it
        ; test_case "a missing ledger keeps the cursor" `Quick
            test_a_missing_ledger_keeps_the_cursor
        ; test_case "a pass without new rows takes no lock" `Quick
            test_a_pass_without_new_rows_takes_no_lock
        ; test_case "a pass reads again after another reader moved the file" `Quick
            test_a_pass_reads_again_after_another_reader_moved_the_file
        ] )
    ; ( "Task inputs",
        [ test_case "edited Fusion cables select real judge inputs across a delayed handoff" `Quick
            test_edited_fusion_wiring_reaches_the_actual_judge
        ; test_case "an earlier pending Task retains its engine checkpoint" `Quick test_earlier_task_outbox_hash
        ; test_case "a committed auto-start reaches Fusion once after the engine handoff fails" `Quick
            test_auto_start_after_engine_failure
        ; test_case "real started, submitted and approved Task records survive two process cuts and a Join" `Quick
            (task_transition_fusion Fresh_task)
        ; test_case "earlier queued pointers resolve from the Task observer's real audit source" `Quick
            (task_transition_fusion Existing_queue) ] )
    ; ( "routing recovery",
        [ test_case "Goal cursor waits for the patch directory" `Quick (test_goal_waits_for_routing_files true)
        ; test_case "Goal cursor waits for one unreadable patch" `Quick (test_goal_waits_for_routing_files false)
        ; test_case "invalid TOML does not hold a healthy Goal cable" `Quick test_invalid_patch_does_not_hold_readable_goal
        ; test_case "a missing membership directory retains the actual creation" `Quick (test_group_membership_read_holds_only_related_sources true)
        ; test_case "an unreadable member prevents a partial broadcast" `Quick (test_group_membership_read_holds_only_related_sources false)
        ; test_case "held Task routing preserves its watermark and independent inputs" `Quick test_unavailable_task_route_preserves_order_and_independent_input
        ; test_case "a held creation preserves only related moves and turn closure" `Quick test_held_creation_allows_an_independent_turn
        ; test_case "an unselected Switch branch cannot hold a healthy recipient" `Quick test_unselected_switch_does_not_require_its_group
        ; test_case "group source aliases wait for their actual producer" `Quick test_group_source_alias_waits_for_the_producer_declaration
        ; test_case "an actual Goal gate preserves unavailable input" `Quick test_actual_goal_gate_waits_without_holding_unrelated_routes
        ; test_case "an actual approval query preserves unavailable input" `Quick test_actual_approval_gate_keeps_an_unknown_answer
        ; test_case "unreadable ownership cannot select a fallback recipient" `Quick test_owner_lookup_cannot_fall_back_after_backlog_read_failure ] )
    ; ( "start",
        [ test_case "a goal write wakes the started producer" `Quick
            test_a_goal_write_wakes_the_started_producer
        ] ) ]
