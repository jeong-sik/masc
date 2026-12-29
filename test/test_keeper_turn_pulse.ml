module Pulse = Masc.Keeper_turn_pulse

(* A slot boundary well inside the Unix era, so every [at] below is positive. *)
let base = 1_794_000_600

let at_slot ?(offset = 0) slot = float_of_int (base + (slot * Pulse.slot_seconds) + offset)

let tallies (pulse : Pulse.pulse) =
  List.map
    (fun ({ starts_at; tally = { ok; rested; failed }; _ } : Pulse.slot) ->
      starts_at, ok, rested, failed)
    pulse.slots
;;

(* [scheduled; reacted; chat; own; unknown] per slot, newest first. *)
let causes (pulse : Pulse.pulse) =
  List.map
    (fun ({ starts_at; causes = { scheduled; reacted; chat; own; unknown }; _ } : Pulse.slot) ->
      starts_at, [ scheduled; reacted; chat; own; unknown ])
    pulse.slots
;;

let cause_list = Alcotest.(list (pair int (list int)))

let tally_list = Alcotest.(list (pair int (triple int int int)))
let flat = List.map (fun (s, ok, rested, failed) -> s, (ok, rested, failed))

let get_exn ~base_path ~keeper_name =
  match Pulse.get ~base_path ~keeper_name with
  | Some pulse -> pulse
  | None -> Alcotest.fail "expected a pulse"
;;

let test_unknown_keeper_has_no_pulse () =
  Pulse.reset_for_tests ();
  Alcotest.(check bool)
    "unknown keeper has no pulse"
    true
    (Pulse.get ~base_path:"/tmp/p1" ~keeper_name:"k1" = None)
;;

let test_turns_are_counted_in_their_half_hour () =
  Pulse.reset_for_tests ();
  let record at ~cause outcome =
    Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"alpha" ~at ~cause outcome
  in
  record (at_slot ~offset:10 0) ~cause:Pulse.Scheduled Pulse.Turn_ok;
  record (at_slot ~offset:1799 0) ~cause:Pulse.Reacted Pulse.Turn_failed;
  record (at_slot 1) ~cause:Pulse.Own Pulse.Turn_rested;
  record (at_slot ~offset:5 1) ~cause:Pulse.Chat Pulse.Turn_ok;
  let pulse = get_exn ~base_path:"/tmp/p1" ~keeper_name:"alpha" in
  Alcotest.(check (float 0.001)) "known from the first turn" (at_slot ~offset:10 0) pulse.known_since;
  Alcotest.check
    tally_list
    "newest slot first, counted by outcome"
    (flat [ base + Pulse.slot_seconds, 1, 1, 0; base, 1, 0, 1 ])
    (flat (tallies pulse));
  Alcotest.check
    cause_list
    "the same turns, counted by what started them"
    [ base + Pulse.slot_seconds, [ 0; 0; 1; 1; 0 ]; base, [ 1; 1; 0; 0; 0 ] ]
    (causes pulse)
;;

(* The roster and the execution snapshot send this one field. *)
let test_row_field_is_the_pulse_or_null () =
  Pulse.reset_for_tests ();
  let field () = Pulse.recent_turns_json ~base_path:"/tmp/p1" ~keeper_name:"alpha" in
  Alcotest.(check string) "a keeper with no pulse sends null" "null" (Yojson.Safe.to_string (field ()));
  Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"alpha" ~at:(at_slot ~offset:10 0)
    ~cause:Pulse.Scheduled Pulse.Turn_ok;
  Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"alpha" ~at:(at_slot 1) ~cause:Pulse.Chat
    Pulse.Turn_ok;
  let slot ~starts_at ~scheduled ~chat =
    `Assoc
      [ "starts_at", `Int starts_at
      ; "ok", `Int 1
      ; "rested", `Int 0
      ; "failed", `Int 0
      ; "scheduled", `Int scheduled
      ; "reacted", `Int 0
      ; "chat", `Int chat
      ; "own", `Int 0
      ; "unknown", `Int 0
      ]
  in
  let expected =
    `Assoc
      [ "known_since", `Float (at_slot ~offset:10 0)
      ; ( "slots"
        , `List
            [ slot ~starts_at:(base + Pulse.slot_seconds) ~scheduled:0 ~chat:1
            ; slot ~starts_at:base ~scheduled:1 ~chat:0
            ] )
      ]
  in
  Alcotest.(check string)
    "known_since and one object per slot, newest first"
    (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string (field ()))
;;

let test_many_turns_keep_every_hour () =
  Pulse.reset_for_tests ();
  (* 360 turns over 12 hours: the old 24-turn cap held 48 minutes of them. *)
  for i = 0 to 359 do
    Pulse.record
      ~base_path:"/tmp/p1"
      ~keeper_name:"busy"
      ~at:(at_slot ~offset:(i * 120) 0)
      ~cause:Pulse.Own
      Pulse.Turn_ok
  done;
  let pulse = get_exn ~base_path:"/tmp/p1" ~keeper_name:"busy" in
  Alcotest.(check int) "24 half-hour slots" 24 (List.length pulse.slots);
  Alcotest.(check int)
    "every turn counted"
    360
    (List.fold_left (fun sum (slot : Pulse.slot) -> sum + slot.tally.ok) 0 pulse.slots)
;;

let test_a_turn_prunes_slots_older_than_a_day () =
  Pulse.reset_for_tests ();
  let record slot = Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"k" ~at:(at_slot slot) ~cause:Pulse.Own Pulse.Turn_ok in
  let slots_per_day = Pulse.window_seconds / Pulse.slot_seconds in
  record 0;
  record 1;
  record (slots_per_day + 1);
  let pulse = get_exn ~base_path:"/tmp/p1" ~keeper_name:"k" in
  Alcotest.(check (list int))
    "the slot a day before the newest stays, the one before it goes"
    [ base + ((slots_per_day + 1) * Pulse.slot_seconds); base + Pulse.slot_seconds ]
    (List.map (fun (slot : Pulse.slot) -> slot.starts_at) pulse.slots);
  Alcotest.(check (float 0.001))
    "known_since moves up to the pruned boundary"
    (float_of_int (base + Pulse.slot_seconds))
    pulse.known_since
;;

let test_a_late_turn_lands_in_its_own_slot () =
  Pulse.reset_for_tests ();
  let record slot = Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"k" ~at:(at_slot slot) ~cause:Pulse.Own Pulse.Turn_ok in
  record 3;
  record 1;
  record 2;
  let pulse = get_exn ~base_path:"/tmp/p1" ~keeper_name:"k" in
  Alcotest.(check (list int))
    "newest first"
    [ 3; 2; 1 ]
    (List.map (fun (slot : Pulse.slot) -> (slot.starts_at - base) / Pulse.slot_seconds) pulse.slots)
;;

let test_pulses_are_kept_per_workspace_and_keeper () =
  Pulse.reset_for_tests ();
  Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"k1" ~at:(at_slot 0) ~cause:Pulse.Own Pulse.Turn_ok;
  Pulse.record ~base_path:"/tmp/p2" ~keeper_name:"k1" ~at:(at_slot 1) ~cause:Pulse.Own Pulse.Turn_failed;
  Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"k2" ~at:(at_slot 2) ~cause:Pulse.Own Pulse.Turn_rested;
  let newest ~base_path ~keeper_name =
    match (get_exn ~base_path ~keeper_name).slots with
    | slot :: _ -> slot.starts_at
    | [] -> Alcotest.fail "expected a slot"
  in
  Alcotest.(check int) "p1 k1" base (newest ~base_path:"/tmp/p1" ~keeper_name:"k1");
  Alcotest.(check int) "p2 k1" (base + Pulse.slot_seconds) (newest ~base_path:"/tmp/p2" ~keeper_name:"k1");
  Alcotest.(check int) "p1 k2" (base + (2 * Pulse.slot_seconds)) (newest ~base_path:"/tmp/p1" ~keeper_name:"k2")
;;

let turn_line at =
  Printf.sprintf
    {|{"event":"turn","ts_unix":%.1f,"outcome":"success","execution_path":"autonomous_cycle"}|}
    at
;;

let chat_line at =
  Printf.sprintf
    {|{"event":"turn","ts_unix":%.1f,"outcome":"success","execution_path":"direct_turn"}|}
    at
;;

let write_lines path lines =
  let (_ : string) = Masc.Keeper_fs.ensure_dir (Filename.dirname path) in
  Out_channel.with_open_text path (fun oc ->
    List.iter (fun line -> output_string oc (line ^ "\n")) lines)
;;

let write_turns path ats = write_lines path (List.map turn_line ats)

let with_workspace f =
  Pulse.reset_for_tests ();
  let base_dir = Filename.temp_dir "keeper-turn-pulse-seed" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       let config = Masc.Workspace.default_config base_dir in
       let log_path keeper_name =
         Masc.Keeper_types_support.keeper_decision_log_path config keeper_name
       in
       f config log_path)
;;

let now = at_slot 100
let window_start = now -. float_of_int Pulse.window_seconds

let seeded config keeper_name =
  Pulse.seed_from_decision_log ~now ~config ~keeper_name ();
  Pulse.get ~base_path:config.Masc.Workspace.base_path ~keeper_name
;;

let check_known label expected = function
  | Some (pulse : Pulse.pulse) -> Alcotest.(check (float 0.001)) label expected pulse.known_since
  | None -> Alcotest.fail (label ^ ": expected a seeded pulse")
;;

(* A directory in place of a decision log exists, so the file-exists check
   passes, and every read of it fails. That is a log the pulse cannot read, as
   opposed to a log that is missing or holds no turns. *)
let test_seed_reads_what_the_logs_can_tell () =
  with_workspace (fun config log_path ->
    check_known "a keeper with no log is known from now" now (seeded config "no-log");
    write_turns (log_path "whole") [ at_slot 90; at_slot 95 ];
    let whole = seeded config "whole" in
    check_known "a whole log with no rotation is known from its first row" (at_slot 90) whole;
    Alcotest.(check int) "its turns are slotted" 2 (List.length (Option.get whole).slots);
    write_turns (log_path "rotated-reaches" ^ ".1") [ window_start -. 60.0; at_slot 80 ];
    write_turns (log_path "rotated-reaches") [ at_slot 90 ];
    check_known
      "a rotated log that reaches the window start knows the window"
      window_start
      (seeded config "rotated-reaches");
    write_turns (log_path "rotated-inside" ^ ".1") [ at_slot 70; at_slot 80 ];
    write_turns (log_path "rotated-inside") [ at_slot 90 ];
    check_known
      "rotation dropped what came before the rotated log"
      (at_slot 70)
      (seeded config "rotated-inside");
    Sys.mkdir (log_path "unreadable-primary") 0o755;
    Alcotest.(check bool)
      "unreadable primary leaves the pulse unseeded"
      true
      (seeded config "unreadable-primary" = None);
    write_turns (log_path "unreadable-rotated") [ at_slot 90 ];
    Sys.mkdir (log_path "unreadable-rotated" ^ ".1") 0o755;
    Alcotest.(check bool)
      "unreadable rotated log leaves the pulse unseeded"
      true
      (seeded config "unreadable-rotated" = None);
    let loop_path = log_path "looped-primary" in
    Masc.Keeper_fs.ensure_dir (Filename.dirname loop_path) |> ignore;
    Unix.symlink loop_path loop_path;
    Fun.protect
      ~finally:(fun () -> try Unix.unlink loop_path with Unix.Unix_error _ -> ())
      (fun () ->
         Alcotest.(check bool)
           "a link-loop primary leaves the pulse unseeded"
           true
           (seeded config "looped-primary" = None)))
;;

let last_answer = function
  | Some { Pulse.last_answer = Some { at; runtime_id }; _ } -> Some (runtime_id, at)
  | Some { Pulse.last_answer = None; _ } | None -> None
;;

let answer = Alcotest.(option (pair string (float 0.001)))

(* The models screen names what answered a keeper last, before and after a
   restart. *)
let test_the_last_answer_is_the_latest_one () =
  let line ~slot ~outcome ~runtime =
    Printf.sprintf
      {|{"event":"turn","ts_unix":%.1f,"outcome":"%s","execution_path":"autonomous_cycle","provider_context":{"executed_runtime_id":%s}}|}
      (at_slot slot)
      outcome
      runtime
  in
  with_workspace (fun config log_path ->
    write_lines
      (log_path "answered")
      [ line ~slot:90 ~outcome:"success" ~runtime:{|"a.first"|}
      ; line ~slot:91 ~outcome:"success" ~runtime:{|"b.second"|}
      ; line ~slot:92 ~outcome:"error" ~runtime:{|"c.third"|}
      ; line ~slot:93 ~outcome:"success" ~runtime:"null"
      ; line ~slot:94 ~outcome:"input_required" ~runtime:{|"c.third"|}
      ];
    Alcotest.check
      answer
      "turns that failed, that name no runtime or that ended asking for input are read past"
      (Some ("b.second", at_slot 91))
      (last_answer (seeded config "answered"));
    let base_path = config.Masc.Workspace.base_path in
    let note slot runtime_id =
      Pulse.note_answer ~base_path ~keeper_name:"answered" ~at:(at_slot slot) ~runtime_id;
      last_answer (Pulse.get ~base_path ~keeper_name:"answered")
    in
    Alcotest.check answer "a later answer takes its place" (Some ("d.fourth", at_slot 95)) (note 95 "d.fourth");
    Alcotest.check answer "an earlier one does not" (Some ("d.fourth", at_slot 95)) (note 94 "a.first");
    Alcotest.(check int)
      "an answer is not a turn"
      5
      (List.fold_left
         (fun sum ({ tally = { ok; rested; failed }; _ } : Pulse.slot) -> sum + ok + rested + failed)
         0
         (get_exn ~base_path ~keeper_name:"answered").slots))
;;

let slot_count = function
  | Some (pulse : Pulse.pulse) -> List.length pulse.slots
  | None -> Alcotest.fail "expected a seeded pulse"
;;

let test_seed_reads_the_primary_log_alone_when_it_reaches_the_window () =
  with_workspace (fun config log_path ->
    write_turns (log_path "reaches") [ window_start -. 60.0; at_slot 90 ];
    let reaches = seeded config "reaches" in
    check_known "a primary log that reaches the window start knows the window" window_start reaches;
    Alcotest.(check int) "the turn before the window is not slotted" 1 (slot_count reaches))
;;

let test_seed_reads_the_rotated_log_when_the_primary_is_missing () =
  with_workspace (fun config log_path ->
    write_turns (log_path "lone-rotated" ^ ".1") [ at_slot 70; at_slot 80 ];
    let lone = seeded config "lone-rotated" in
    check_known "a lone rotated log is known from its oldest turn" (at_slot 70) lone;
    Alcotest.(check int) "its turns are slotted" 2 (slot_count lone))
;;

(* A chat row older than the window is not slotted, and it still shows how far
   back the log reaches. *)
let test_seed_knows_the_log_from_rows_of_any_event () =
  with_workspace (fun config log_path ->
    write_lines (log_path "chat-before") [ chat_line (window_start -. 60.0); turn_line (at_slot 90) ];
    let before = seeded config "chat-before" in
    check_known "a chat row older than the window reaches the window" window_start before;
    Alcotest.(check int) "only the turn inside the window is slotted" 1 (slot_count before);
    write_lines (log_path "chat-inside") [ chat_line (at_slot 85); turn_line (at_slot 90) ];
    check_known "a chat row is the log's first row" (at_slot 85) (seeded config "chat-inside"))
;;

(* A row counts when it is a turn of either lane with a known outcome. A
   rested row counts as a rest, not a failure. Another event, a turn with no
   execution path and a line that is not JSON are read past, so the slots show
   which rows counted. With no turn log, the autonomous turns count as unknown
   and the direct turn as chat. *)
let test_seed_counts_both_lanes_by_outcome () =
  let line ?(path = {|,"execution_path":"autonomous_cycle"|}) ~event ~slot ~outcome () =
    Printf.sprintf
      {|{"event":"%s","ts_unix":%.1f,"outcome":"%s"%s}|}
      event
      (at_slot slot)
      outcome
      path
  in
  with_workspace (fun config log_path ->
    write_lines
      (log_path "mixed")
      [ line ~event:"turn" ~slot:90 ~outcome:"success" ()
      ; line ~event:"turn" ~slot:91 ~outcome:"error" ()
      ; line ~event:"heartbeat" ~slot:92 ~outcome:"success" ()
      ; line
          ~path:{|,"execution_path":"direct_turn"|}
          ~event:"turn"
          ~slot:93
          ~outcome:"success"
          ()
      ; line ~path:"" ~event:"turn" ~slot:94 ~outcome:"success" ()
      ; line ~event:"turn" ~slot:95 ~outcome:"rested" ()
      ; "not json"
      ];
    match seeded config "mixed" with
    | Some pulse ->
      Alcotest.check
        tally_list
        "both lanes' turns are counted, no other row is"
        (flat
           [ base + (95 * Pulse.slot_seconds), 0, 1, 0
           ; base + (93 * Pulse.slot_seconds), 1, 0, 0
           ; base + (91 * Pulse.slot_seconds), 0, 0, 1
           ; base + (90 * Pulse.slot_seconds), 1, 0, 0
           ])
        (flat (tallies pulse));
      Alcotest.check
        cause_list
        "the direct turn is chat, the autonomous turns are unknown without a turn log"
        [ base + (95 * Pulse.slot_seconds), [ 0; 0; 0; 0; 1 ]
        ; base + (93 * Pulse.slot_seconds), [ 0; 0; 1; 0; 0 ]
        ; base + (91 * Pulse.slot_seconds), [ 0; 0; 0; 0; 1 ]
        ; base + (90 * Pulse.slot_seconds), [ 0; 0; 0; 0; 1 ]
        ]
        (causes pulse)
    | None -> Alcotest.fail "expected a seeded pulse")
;;

let mark : Masc.Keeper_turn_log.mark =
  { trace = "trace-t"
  ; closed_messages = 0
  ; session = "trace-t"
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let opened_line ~turn ~at stimuli =
  Masc.Keeper_turn_log_codec.to_json
    (Masc.Keeper_turn_log.Opened
       { at
       ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-t" ~absolute_turn:turn
       ; runtime = "runtime-t"
       ; task = Masc.Keeper_turn_log.No_task
       ; stimuli
       ; baseline = mark
       })
  |> Yojson.Safe.to_string
;;

let decision_line ~turn ~slot ~path ~channel ?wake_reasons () =
  Yojson.Safe.to_string
    (`Assoc ([ "event", `String "turn"; "ts_unix", `Float (at_slot ~offset:60 slot);
              "outcome", `String "success"; "execution_path", `String path;
              "trace_id", `String "trace-t"; "turn_id", `Int turn;
              "channel", `String (Masc.Keeper_world_observation.channel_to_string channel) ]
            @ match wake_reasons with
              | Some reasons -> [ "wake_reasons", `List (List.map (fun reason -> `String reason) reasons) ]
              | None -> []))
;;

let test_seed_names_causes_from_the_turn_log () =
  with_workspace (fun config log_path ->
    let keeper_name = "joined" in
    let turn_log =
      Masc.Keeper_turn_log_store.path_for_keepers_dir
        ~keepers_dir:(Masc.Workspace.keepers_runtime_dir config)
        ~keeper_id:keeper_name
    in
    let schedule = Masc.Keeper_turn_log.Schedule { schedule = "sched-1"; occurrence = "occ-1" } in
    let receipt = Masc.Keeper_turn_log.Tool_result { receipt = "receipt-1" } in
    write_lines
      turn_log
      [ opened_line ~turn:1 ~at:(at_slot 90) [ schedule ]
      ; opened_line ~turn:2 ~at:(at_slot 90) [ schedule; receipt ]
      ; opened_line ~turn:3 ~at:(at_slot 90) []
      ; opened_line ~turn:6 ~at:(at_slot 90) []
      ];
    write_lines
      (log_path keeper_name)
      [ decision_line ~turn:1 ~slot:90 ~path:"autonomous_cycle" ~channel:Scheduled_autonomous ()
      ; decision_line ~turn:2 ~slot:90 ~path:"autonomous_cycle" ~channel:Reactive ()
      ; decision_line ~turn:3 ~slot:90 ~path:"autonomous_cycle" ~channel:Scheduled_autonomous ()
      ; decision_line ~turn:4 ~slot:90 ~path:"autonomous_cycle" ~channel:Scheduled_autonomous ()
      ; decision_line ~turn:5 ~slot:90 ~path:"direct_turn" ~channel:Reactive ()
      ; decision_line ~turn:6 ~slot:90 ~path:"autonomous_cycle" ~channel:Reactive ()
      ; decision_line ~turn:7 ~slot:90 ~path:"autonomous_cycle" ~channel:Scheduled_autonomous
          ~wake_reasons:["scheduled_autonomous_turn"; "scheduled_automation_due"] ()
      ; decision_line ~turn:8 ~slot:90 ~path:"autonomous_cycle" ~channel:Scheduled_autonomous
          ~wake_reasons:["scheduled_autonomous_turn"] ()
      ; decision_line ~turn:9 ~slot:90 ~path:"autonomous_cycle" ~channel:Scheduled_autonomous
          ~wake_reasons:["future_trigger"] ()
      ];
    match seeded config keeper_name with
    | Some pulse ->
      Alcotest.check
        cause_list
        "recorded decisions survive both an empty inbound queue and a missing Opened receipt"
        [ base + (90 * Pulse.slot_seconds), [ 2; 2; 1; 2; 2 ] ]
        (causes pulse)
    | None -> Alcotest.fail "expected a seeded pulse")
;;

let test_seed_drops_turns_stamped_after_now () =
  with_workspace (fun config log_path ->
    write_turns (log_path "skewed") [ at_slot 90; now +. 600.0 ];
    match seeded config "skewed" with
    | Some { slots = [ only ]; _ } ->
      Alcotest.(check int) "only the past turn is slotted" (Pulse.slot_start (at_slot 90)) only.starts_at
    | Some _ | None -> Alcotest.fail "expected one slot")
;;

(* The reader keeps the last 10,000 lines, so the oldest turns of a long log
   are not read and the pulse is known only from the oldest one that was. *)
let test_seed_knows_a_long_log_from_its_oldest_read_turn () =
  with_workspace (fun config log_path ->
    let first = window_start +. 60.0 in
    let lines = 10_050 in
    write_turns (log_path "long") (List.init lines (fun i -> first +. float_of_int i));
    check_known
      "known from the oldest turn the bounded read kept"
      (first +. float_of_int (lines - 10_000))
      (seeded config "long"))
;;

let test_seed_leaves_a_recorded_keeper_alone () =
  with_workspace (fun config log_path ->
    let base_path = config.Masc.Workspace.base_path in
    Pulse.record ~base_path ~keeper_name:"live" ~at:(at_slot 99) ~cause:Pulse.Own Pulse.Turn_failed;
    write_turns (log_path "live") [ at_slot 90 ];
    check_known "the recorded pulse stays" (at_slot 99) (seeded config "live"))
;;

(* A start of the server seeds every Keeper that has metadata, several at a
   time and on the domain pool. *)
let test_seed_all_fills_every_keeper_but_a_live_one () =
  with_workspace (fun config log_path ->
    let base_path = config.Masc.Workspace.base_path in
    List.iter
      (fun keeper_name ->
         write_lines (Masc.Keeper_types_profile.keeper_meta_path config keeper_name) [ "{}" ];
         write_turns (log_path keeper_name) [ at_slot 90 ])
      [ "first"; "live"; "second" ];
    Pulse.record ~base_path ~keeper_name:"live" ~at:(at_slot 99) ~cause:Pulse.Own Pulse.Turn_failed;
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
        Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
          Pulse.seed_all_from_decision_logs ~now ~config ())));
    let known label expected keeper_name =
      check_known label expected (Pulse.get ~base_path ~keeper_name)
    in
    known "the first Keeper is known from its log" (at_slot 90) "first";
    known "so is the second" (at_slot 90) "second";
    known "the pulse of the live one stays" (at_slot 99) "live")
;;

let test_turns_in_window_uses_now () =
  Pulse.reset_for_tests ();
  let record slot outcome =
    Pulse.record ~base_path:"/tmp/p1" ~keeper_name:"quiet" ~at:(at_slot slot)
      ~cause:Pulse.Own outcome
  in
  let slots_per_day = Pulse.window_seconds / Pulse.slot_seconds in
  (* Slot 10 (ok), slot 53 (boundary ok + rested), slot 100 (current failed),
     slot 101 (future ok). *)
  record 10 Pulse.Turn_ok;
  record (100 - slots_per_day) Pulse.Turn_ok;
  record (100 - slots_per_day + 1) Pulse.Turn_ok;
  record (100 - slots_per_day + 1) Pulse.Turn_rested;
  record 100 Pulse.Turn_failed;
  record 101 Pulse.Turn_ok;
  let pulse = get_exn ~base_path:"/tmp/p1" ~keeper_name:"quiet" in
  (* At slot 100: window is slots [53..100]; slot 52 and 101 are excluded,
     and rested does not count toward ok+failed. *)
  Alcotest.(check int)
    "counts only ok+failed inside the 48-slot window ending at now"
    2
    (Pulse.turns_in_window ~now:(at_slot 100) pulse);
  (* Two days later with no new turns: stored slots remain unpruned, yet
     turns_in_window reports 0 instead of replaying the stale active day. *)
  Alcotest.(check int)
    "a keeper quiet for over a day reports 0 turns in the last 24h"
    0
    (Pulse.turns_in_window ~now:(at_slot (101 + slots_per_day + 48)) pulse)
;;

let test_coverage () =
  with_workspace (fun config log_path ->
    let base_path = config.Masc.Workspace.base_path in
    let coverage ?(invalid_declarations = 0) keepers =
      Pulse.coverage ~base_path ~now ~keepers ~invalid_declarations
    in
    let names = [ "one"; "two" ] in
    List.iter (fun name ->
      Fs_compat.mkdir_p (log_path name);
      ignore (seeded config name)) names;
    let missing = coverage names in
    Alcotest.(check (option int)) "both logs unreadable" None missing.observed_turns;
    Alcotest.(check (option int)) "unseen is not zero" None (Pulse.complete_turns missing);
    let first = Float.of_int (Pulse.window_first_slot ~now) in
    let record keeper_name at outcome = Pulse.record ~base_path ~keeper_name ~at outcome in
    record "one" first Turn_rested;
    let partial = coverage names in
    Alcotest.(check int) "one complete history" 1 partial.complete_keepers;
    Alcotest.(check (option int)) "no execution yet in measured history" (Some 0)
      partial.observed_turns;
    Alcotest.(check (option int)) "one missing" None (Pulse.complete_turns partial);
    record "two" (now -. 600.) Turn_failed;
    let recent = coverage names in
    Alcotest.(check int) "both observed" 2 recent.observed_keepers;
    Alcotest.(check (option (float 0.001))) "shortest history" (Some (now -. 600.))
      recent.latest_known_since;
    Alcotest.(check (option int)) "failure counted, rest excluded" (Some 1)
      recent.observed_turns;
    Alcotest.(check (option int)) "short history" None (Pulse.complete_turns recent);
    record "three" (first -. 1.) Turn_ok;
    let full = [ "one"; "three"; "one" ] in
    Alcotest.(check (option int)) "quiet day" (Some 0) (Pulse.complete_turns (coverage full));
    record "one" now Turn_ok;
    record "three" now Turn_failed;
    Alcotest.(check (option int)) "one copy of each" (Some 2)
      (Pulse.complete_turns (coverage full));
    Alcotest.(check (option (list int))) "one snapshot retains both current executions"
      (Some (List.init 48 (fun index -> if index = 47 then 2 else 0)))
      (coverage full).slot_turns;
    Alcotest.(check (option (list int))) "no complete series for a short reading"
      None recent.slot_turns;
    Alcotest.(check (option int)) "refused declaration" None
      (Pulse.complete_turns (coverage ~invalid_declarations:1 full));
    record "future" (now +. 1.) Turn_ok;
    Alcotest.(check (option int)) "future history" None (coverage ["future"]).observed_turns;
    List.iteri (fun i bad ->
      let name = Printf.sprintf "damaged-%d" i in
      write_lines (log_path name)
        [ turn_line (window_start -. 1.); bad; turn_line (at_slot 90) ];
      check_known "live coverage only" now (seeded config name);
      let c = coverage [name] in
      Alcotest.(check (option int)) "retained turn" (Some 1) c.observed_turns;
      Alcotest.(check (option int)) "damage leaves a partial history" None (Pulse.complete_turns c))
      [ "{"; {|{"event":"turn"}|};
        Printf.sprintf {|{"event":"turn","ts_unix":%.1f,"outcome":"bad"}|} (at_slot 80) ])
;;

let () =
  Alcotest.run
    "keeper_turn_pulse"
    [ ( "store"
      , [ Alcotest.test_case "unknown keeper has no pulse" `Quick test_unknown_keeper_has_no_pulse
        ; Alcotest.test_case "turns are counted in their half hour" `Quick
            test_turns_are_counted_in_their_half_hour
        ; Alcotest.test_case "the row field is the pulse or null" `Quick
            test_row_field_is_the_pulse_or_null
        ; Alcotest.test_case "many turns keep every hour" `Quick test_many_turns_keep_every_hour
        ; Alcotest.test_case "a turn prunes slots older than a day" `Quick
            test_a_turn_prunes_slots_older_than_a_day
        ; Alcotest.test_case "a late turn lands in its own slot" `Quick
            test_a_late_turn_lands_in_its_own_slot
        ; Alcotest.test_case "pulses are kept per workspace and keeper" `Quick
            test_pulses_are_kept_per_workspace_and_keeper
        ; Alcotest.test_case "coverage of an aligned window" `Quick test_coverage
        ; Alcotest.test_case "turns_in_window filters by current time" `Quick
            test_turns_in_window_uses_now
        ] )
    ; ( "seed"
      , [ Alcotest.test_case "seed reads what the logs can tell" `Quick
            test_seed_reads_what_the_logs_can_tell
        ; Alcotest.test_case "seed reads the primary log alone when it reaches the window" `Quick
            test_seed_reads_the_primary_log_alone_when_it_reaches_the_window
        ; Alcotest.test_case "seed reads the rotated log when the primary is missing" `Quick
            test_seed_reads_the_rotated_log_when_the_primary_is_missing
        ; Alcotest.test_case "seed knows the log from rows of any event" `Quick
            test_seed_knows_the_log_from_rows_of_any_event
        ; Alcotest.test_case "seed counts both lanes by outcome" `Quick
            test_seed_counts_both_lanes_by_outcome
        ; Alcotest.test_case "seed names causes from the turn log" `Quick
            test_seed_names_causes_from_the_turn_log
        ; Alcotest.test_case "seed drops turns stamped after now" `Quick
            test_seed_drops_turns_stamped_after_now
        ; Alcotest.test_case "seed knows a long log from its oldest read turn" `Quick
            test_seed_knows_a_long_log_from_its_oldest_read_turn
        ; Alcotest.test_case "the last answer is the latest one" `Quick
            test_the_last_answer_is_the_latest_one
        ; Alcotest.test_case "seed leaves a recorded keeper alone" `Quick
            test_seed_leaves_a_recorded_keeper_alone
        ; Alcotest.test_case "seed all fills every keeper but a live one" `Quick
            test_seed_all_fills_every_keeper_but_a_live_one
        ] )
    ]
;;
