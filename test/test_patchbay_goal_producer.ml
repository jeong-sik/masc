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
      (* The Keeper the cable of these tests delivers to. *)
      Masc_test_deps.declare_fixture_keeper ~base_path:directory
        ~sandbox_profile:None "alpha";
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

let create ?(title = "Ring the jack") config =
  match Goal_store.upsert_goal_with_events config ~actor:(Row.Person "planner") ~title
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

let write_cable config ~source ~(port : FC.out_port) ~condition =
  write_text (Filename.concat (Filename.concat (config_root config) "patches") "goal.toml")
    (Printf.sprintf
       "[patch]\nname = \"Goal\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n\
        [[cables]]\nid = \"c-goal\"\nfrom = \"%s.out.%s\"\nto = \"%s.in.%s\"\n\
        wake = \"%s\"\nwhen = \"%s\"\nexclude_actor = false\n"
       source (FC.out_port_to_string port)
       (FC.module_addr_to_string (FC.Mod_keeper "alpha")) (FC.in_port_to_string FC.In_keeper_inbox)
       (FC.wake_mode_to_string FC.Wake_now) condition)

let write_patch config ~goal_id ~port =
  write_cable config ~source:(goal_addr goal_id) ~port ~condition:"any"

let catch_up config =
  match Producer.catch_up ~config () with
  | Ok effects -> effects
  | Error error -> fail ("catch_up: " ^ Producer.error_to_string error)

(* The events the engine woke Keeper alpha with, in ledger order. *)
let wakes effects =
  List.filter_map (function
      | Patchbay_engine.Wake_keeper
          { keeper_name; envelope; patch_id = _; cable_id = _; ends = _; also_via = _
          ; wake = _; operator_authority = _ } ->
        check string "the cable's Keeper" "alpha" keeper_name;
        Some envelope
      | Patchbay_engine.Withheld_from_keeper _
      | Patchbay_engine.Withheld_goal_links_unread _
      | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
      | Patchbay_engine.Withheld_loop _
      | Patchbay_engine.Withheld_quorum_short _
      | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _ | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ -> None)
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

(* The patchbay rows waiting in a Keeper's event queue. *)
let queued_count ?(keeper_name = "alpha") (config : Workspace.config) =
  List.length
    (Masc_test_deps.queued_patchbay_events ~base_path:config.base_path ~keeper_name)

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

(* The kind of stop the file holds, [None] when it holds none. *)
let held_kind config =
  match field "held" (producer_json config) with
  | `Null -> None
  | held -> Some (Yojson.Safe.Util.to_string (field "kind" held))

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
  check int "the wake is queued" 1 (queued_count config);
  check cursor_testable "the cursor stands at the ledger's end" (ledger_end config) (cursor_in config))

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
     | Error (Producer.File_unusable _ as error) ->
         fail (label ^ ": " ^ Producer.error_to_string error)
     | Ok _ -> fail (label ^ ": unrelated history was consumed"));
    check cursor_testable (label ^ ": the cursor is retained") before (cursor_in config);
    check (option string) (label ^ ": the file says the ledger could not be read") (Some "ledger_unreadable")
      (held_kind config);
    check int (label ^ ": no wake") 0 (queued_count config)
  in
  replace (next ^ "\n");
  unchanged_failure "the replacement lacks the predecessor";
  replace (anchor ^ "\n" ^ anchor ^ "\n" ^ next ^ "\n");
  unchanged_failure "two rows claim the predecessor";
  replace (anchor ^ "\n" ^ next ^ "\n");
  check (list string) "after the consumed prefix is cut, resume at the relocated anchor"
    [ resumed.event_id ] (event_ids (catch_up config));
  check (list string) "a later pass does not replay it" [] (event_ids (catch_up config));
  check int "one stored wake" 1 (queued_count config);
  check (option string) "the lineage error cleared" None (held_kind config))

(* A file this module did not write is refused and left as it is. *)
let test_a_malformed_file_is_refused () =
  let start = {|{"kind":"start_of_file"}|} in
  List.iter (fun text -> with_workspace (fun _ config ->
      write_text (producer_path config) text;
      (match Producer.catch_up ~config () with
       | Error (Producer.File_unusable _) -> ()
       | Error (Producer.Ledger_unusable _ as error) ->
         fail ("another error: " ^ Producer.error_to_string error)
       | Ok _ -> fail ("read: " ^ text));
      check (option string) "left as it is" (Some text) (read_text (producer_path config))))
    [ "not json"
    ; Printf.sprintf {|{"cursor":%s}|} start
    ; Printf.sprintf {|{"cursor":%s,"goals":{"g":7},"held":null}|} start
    ; Printf.sprintf {|{"cursor":%s,"goals":{},"held":null,"seen":1}|} start
    ; Printf.sprintf {|{"cursor":%s,"goals":{"":{"outside_move":null,"last_review":null}},"held":null}|} start
    ; Printf.sprintf
        {|{"cursor":%s,"goals":{"g":{"outside_move":null,"last_review":{"criterion_revision":"r","verdict":"superseded"}}},"held":null}|}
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

let report_measurement config goal_id actor observed_value evidence =
  let criterion_revision =
    match Goal_store.find_goal config ~goal_id with
    | Goal_store.Goal_found goal -> goal.criterion_revision
    | Goal_store.Goal_absent | Goal_store.Store_unavailable _ -> fail "missing goal" in
  match Goal_measurement.record config ~goal_id ~criterion_revision ~actor ~observed_value ~evidence with
  | Ok receipt -> receipt.measurement
  | Error error -> fail (Goal_measurement.error_to_string error)

let test_measurement_changes_reach_the_cable_once () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_measured;
  let report = report_measurement config goal_id in
  let first = report (Row.Keeper "analyst") "initial" "note:source one" in
  let repeated = report (Row.Keeper "analyst") "initial" "note:source one" in
  check bool "a separate ledger row was committed" false (String.equal first.id repeated.id);
  let assert_wake expected_actor (reading : Goal_measurement.t) =
    match wakes (catch_up config) with
    | [event] ->
        check string "original event id" reading.id event.event_id;
        check (option string) "exclude_actor uses the Keeper principal only" expected_actor event.actor;
        check string "same revision as the measurement" (Goal_measurement.content_revision reading) (goal_revision event);
        check bool "dedicated measurement fact" true (event.fact = Patchbay_signal.Goal_measured);
        check string "original subject" goal_id event.subject_key
    | _ -> fail "expected exactly one measurement wake" in
  assert_wake (Some "analyst") first;
  ignore (report (Row.Person "alpha") "initial" "note:source one");
  check (list string) "the persisted cursor remembers identical content" [] (event_ids (catch_up config));
  let source_change = report (Row.Person "alpha") "initial" "note:source two" in
  assert_wake None source_change;
  let value_change = report (Row.Service "alpha") "second" "note:source two" in
  assert_wake None value_change;
  move config goal_id ~by:(Row.Person "planner") Goal_phase.Public_action.Pause paused;
  check (list string) "a phase does not ring the measurement cable" [] (event_ids (catch_up config));
  check int "the receiving keeper has one event per change" 3 (queued_count config))

let readers config =
  let config_root = config_root config in
  let id = match FC.validate_slug "readers" with Ok id -> id | Error reason -> fail reason in
  let path = Keeper_group_config.group_file_path ~config_root ~id in
  let set_goals goals =
    match Keeper_group_config.save_atomic ~config_root
      { id; name = "Readers"; description = ""; instructions = ""; goals;
        required_identities = []; checks = [] } with
    | Ok () -> ()
    | Error reason -> fail reason in
  path, set_goals

let test_measurements_follow_the_declared_group_goals () = with_workspace (fun _ config ->
  let first = create ~title:"First series" config in
  let second = create ~title:"Second series" config in
  ignore (catch_up config);
  let path, set_goals = readers config in
  let measure goal value =
    (report_measurement config goal (Row.Keeper "analyst") value "note:observed").id in
  set_goals [first];
  write_cable config ~source:(FC.module_addr_to_string (FC.Mod_goal FC.All_goals))
    ~port:FC.Out_goal_measured ~condition:"group_goals:readers";
  let a = measure first "1" in
  ignore (measure second "1");
  check (list string) "only the declared goal is routed" [a] (event_ids (catch_up config));
  set_goals [second];
  ignore (measure first "2");
  let b = measure second "2" in
  check (list string) "same cable after replacing the goal" [b] (event_ids (catch_up config));
  set_goals [];
  ignore (measure second "3");
  check (list string) "no goals never means all goals" [] (event_ids (catch_up config));
  Unix.unlink path;
  ignore (measure first "3");
  check (list string) "a removed group stops matching" [] (event_ids (catch_up config));
  let before = cursor_in config in
  write_text path "[group\n";
  let pending = measure second "4" in
  check (list string) "no delivery while the group is unreadable" [] (event_ids (catch_up config));
  check cursor_testable "the unreadable group holds the row" before (cursor_in config);
  set_goals [first; second];
  check (list string) "only the pending row is retried" [pending] (event_ids (catch_up config));
  check (list string) "an already delivered row stays delivered" [] (event_ids (catch_up config));
  check int "only the three matching events reached the inbox" 3 (queued_count config))

let test_group_retry_keeps_other_deliveries () = with_workspace (fun _ config ->
  Masc_test_deps.declare_fixture_keeper ~base_path:config.base_path ~sandbox_profile:None "audit";
  let goal_id = create config in
  ignore (catch_up config);
  let path, set_goals = readers config in
  write_text path "[group\n";
  write_text (Filename.concat (config_root config) "patches/measurements.toml")
    (Printf.sprintf {|[patch]
name = "Measure"
enabled = true
[[cables]]
id = "watch"
from = "domain:goals.out.measured"
to = "keeper:alpha.in.inbox"
when = "group_goals:readers"
[[cables]]
id = "audit"
from = "%s.out.measured"
to = "keeper:audit.in.inbox"
|} (goal_addr goal_id));
  ignore (report_measurement config goal_id (Row.Person "planner") "change" "note:observed");
  ignore (catch_up config);
  check int "the selected cable waits" 0 (queued_count config);
  check int "the fixed cable delivers" 1 (queued_count ~keeper_name:"audit" config);
  set_goals [goal_id];
  ignore (catch_up config);
  check int "the selected cable recovers" 1 (queued_count config);
  check int "the fixed recipient keeps one copy" 1 (queued_count ~keeper_name:"audit" config))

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

(* A person's resume gives the Goal a new revision: its wake carries another
   one than the wake of the Keeper's return to executing before it. *)
let test_an_outside_move_changes_the_revision () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  round_trip config goal_id ~by:(Row.Keeper "keeper-a");
  let first = catch_up config in
  check int "the first return wakes" 1 (List.length (wakes first));
  check (option string) "the Keeper is the actor" (Some "keeper-a") (List.hd (wakes first)).actor;
  round_trip config goal_id ~by:(Row.Person "operator");
  let outside = catch_up config in
  check int "a person's resume wakes again" 1 (List.length (wakes outside));
  check bool "with a new revision" false
    (String.equal (goal_revision (List.hd (wakes first))) (goal_revision (List.hd (wakes outside))));
  check int "two wakes in all" 2 (queued_count config))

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

(* A server that stops after a row was routed and before the producer file
   was saved reads the rows again. The row routes again under the same event
   id, and the Keeper's queue takes an event id once. *)
let test_reading_a_row_again_does_not_wake_twice () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  let before = Option.get (read_text (producer_path config)) in
  round_trip config goal_id ~by:(Row.Person "operator");
  let first = event_ids (catch_up config) in
  check int "the first read wakes" 1 (List.length first);
  write_text (producer_path config) before;
  check (list string) "the second read routes the same event again" first
    (event_ids (catch_up config));
  check int "one wake in all" 1 (queued_count config);
  check cursor_testable "the cursor is at the end again" (ledger_end config) (cursor_in config))

(* A ledger that cannot be read stops the pass, and the file says so until a
   pass reads to the end again. The same failure again writes nothing. *)
let test_a_ledger_that_cannot_be_read_is_noted () = with_workspace (fun _ config ->
  ignore (create config);
  ignore (catch_up config);
  let ledger = ledger_path config in
  let aside = ledger ^ ".aside" in
  Unix.rename ledger aside;
  Unix.mkdir ledger 0o700;
  (match Producer.catch_up ~config () with
   | Error (Producer.Ledger_unusable _) -> ()
   | Error (Producer.File_unusable _ as error) ->
     fail ("another error: " ^ Producer.error_to_string error)
   | Ok _ -> fail "the ledger is a directory");
  check (option string) "the file says the ledger could not be read" (Some "ledger_unreadable")
    (held_kind config);
  let noted = read_text (producer_path config) in
  ignore (Producer.catch_up ~config ());
  check (option string) "the same failure writes nothing" noted (read_text (producer_path config));
  Unix.rmdir ledger;
  Unix.rename aside ledger;
  check (list string) "the restored ledger has no new row" [] (event_ids (catch_up config));
  check (option string) "the stop is gone" None (held_kind config))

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
  check int "the row after it wakes no one" 0 (queued_count config);
  check (option string) "the file says the ledger could not be read" (Some "ledger_unreadable")
    (held_kind config);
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
  check (option string) "the stop is gone" None (held_kind config))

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
  check (option string) "the file says why the pass stopped" (Some "ledger_unreadable")
    (held_kind config);
  Unix.rename aside ledger;
  check (list string) "the restored ledger has no new row" [] (event_ids (catch_up config));
  check (option string) "the stop is gone" None (held_kind config))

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
        wait_for "the wake" (fun () -> queued_count config = 1) 500;
        raise Exit)
  with
  | () -> fail "the switch ended without the producer"
  | exception Exit -> check cursor_testable "the cursor is at the end" (ledger_end config) (cursor_in config))

let test_earlier_task_outbox_hash () =
  let module Input = Patchbay_task_input in
  let task_id = "task-1" and action = Input.Action.Submit_for_verification in
  let details = `Assoc ["from_status", `String "in_progress"; "to_status", `String "awaiting_verification"] in
  let revision_digest = Input.Revision.task_transition_revision_digest ~task_id
      ~action_tag:(Input.Action.to_string action) ~details in
  let input : Input.intent = {event_id="task-occurrence"; observed_at=42.; task_id; work=Submitted;
      actor=Some "worker"; owner=Some "worker"; goal_ids=Known []; revision_digest;
      submission_verification_id=None; verification_history=None; canonical_details=None;
      causes=[]; turn_ref=None} in
  let state, row = Input.record ~sequence:1 input Input.empty in
  let raw = Input.committed_to_yojson row in
  let replace name f obj = `Assoc (Yojson.Safe.Util.to_assoc obj
      |> List.map (fun (key,value) -> key, if key=name then f value else value)) in
  let earlier = replace "input" (fun value ->
      `Assoc (Yojson.Safe.Util.to_assoc value |> List.remove_assoc "canonical_details"
              |> List.remove_assoc "verification_history"
              |> List.remove_assoc "submission_verification_id")) raw in
  let stored = replace "pending" (fun _ -> `List [earlier]) (Input.to_yojson state) in
  let reopened = match Input.of_yojson stored with Ok value -> value | Error error -> fail error in
  let restored = Input.head reopened |> Option.get in
  check string "a checkpoint made from an earlier row still recognizes the same bytes"
    (Yojson.Safe.to_string earlier) (Yojson.Safe.to_string (Input.committed_to_yojson restored));
  check bool "an earlier source never invents a captured record" true (Input.evidence restored.input = Ok None);
  check (option string) "an earlier submission has no captured verification ID"
    None restored.input.submission_verification_id;
  let changed = `Assoc ["from_status", `String "todo"; "to_status", `String "done"] in
  check bool "details of another transition cannot satisfy the committed revision" true
    (Result.is_error (Input.evidence {restored.input with Input.canonical_details=Some
       (Yojson.Safe.to_string (Input.Revision.canonicalize_json_for_digest changed))}))

let test_invalid_patch_does_not_hold_readable_goal () = with_workspace (fun _ config ->
  let goal_id = create config in
  ignore (catch_up config);
  write_patch config ~goal_id ~port:FC.Out_goal_executing;
  write_text (Filename.concat (config_root config) "patches/rejected.toml") "[patch\n";
  round_trip config goal_id ~by:(Row.Person "operator");
  check int "a deterministic invalid file does not hold a healthy cable" 1 (List.length (wakes (catch_up config))))

let () =
  run "patchbay_goal_producer"
    [ ( "catch_up",
        [ test_case "a ledger row wakes the keeper on its cable" `Quick
            test_a_ledger_row_wakes_the_keeper_on_its_cable
        ; test_case "without a file the producer starts at the end" `Quick
            test_without_a_file_the_producer_starts_at_the_end
        ; test_case "a replaced ledger resumes after its anchor" `Quick test_a_replaced_ledger_resumes_after_its_anchor
        ; test_case "a malformed file is refused" `Quick test_a_malformed_file_is_refused
        ; test_case "the file takes back every id the ledger writes" `Quick
            test_the_file_takes_back_every_id_the_ledger_writes
        ; test_case "a row without its line break waits" `Quick test_a_row_without_its_line_break_waits
        ; test_case "measurement changes reach the cable once" `Quick test_measurement_changes_reach_the_cable_once
        ; test_case "measurements follow group edits and retry unreadable declarations" `Quick
            test_measurements_follow_the_declared_group_goals
        ; test_case "a superseded review does not ring" `Quick test_a_superseded_review_does_not_ring
        ; test_case "a review after a criterion edit rings on one cable" `Quick
            test_a_review_after_a_criterion_edit_rings_on_one_cable
        ; test_case "an outside move changes the revision" `Quick
            test_an_outside_move_changes_the_revision
        ; test_case "a dropped goal leaves the file" `Quick test_a_dropped_goal_leaves_the_file
        ; test_case "reading a row again does not wake twice" `Quick
            test_reading_a_row_again_does_not_wake_twice
        ; test_case "a ledger that cannot be read is noted" `Quick
            test_a_ledger_that_cannot_be_read_is_noted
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
        [ test_case "an earlier pending Task retains its engine checkpoint" `Quick test_earlier_task_outbox_hash ] )
    ; ( "routing recovery",
        [ test_case "invalid TOML does not hold a healthy Goal cable" `Quick test_invalid_patch_does_not_hold_readable_goal
        ; test_case "retrying a group selection preserves independent deliveries" `Quick
            test_group_retry_keeps_other_deliveries ] )
    ; ( "start",
        [ test_case "a goal write wakes the started producer" `Quick
            test_a_goal_write_wakes_the_started_producer
        ] ) ]
