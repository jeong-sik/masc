open Alcotest
open Test_librarian_machine_fixture

module Machine = Masc.Librarian_machine
module Level = Masc.Librarian_level
module Store = Masc.Librarian_store
module Log = Masc.Librarian_log

module Effects = Masc.Librarian_effects
module Envelope = Masc.Librarian_envelope
module Answer = Masc.Librarian_answer
module Lane = Masc.Librarian_memory_lane
module Read_result = Masc.Librarian_read_result
module Unread = Masc.Librarian_unread
module Snapshot_codec = Masc.Keeper_memory_os_snapshot_codec

module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Registry = Runtime_exact_output_registry
module Backpressure = Runtime_candidate_backpressure
module EO = Agent_core.Exact_output
module Digest = Agent_core.Checkpoint_objects

(* An admitted HTTP target, so a slot can carry a rate limit. *)
let admitted_target () =
  let target : EO.declared_target =
    { target_ref = "openrouter.probe"
    ; binding =
        Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat
          ~provider_id:"openrouter" ~model_id:"z-ai/glm-5.3-flash"
          ~base_url:"https://openrouter.ai/api/v1" ~request_path:"/chat/completions" ()
    ; credential = EO.Credential_not_declared
    ; body_timeout_s = None
    ; model_declaration = EO.No_model_declaration
    }
  in
  match EO.load_resolver_snapshot ~catalog:(EO.Embedded_with_targets [ target ]) () with
  | Error (_ : EO.resolver_snapshot_error) -> fail "the fixture's resolver did not load"
  | Ok snapshot ->
    (match EO.admit_target_ref snapshot target.target_ref with
     | Ok admitted -> admitted
     | Error (_ : EO.target_catalog_admission_error) -> fail "the fixture's target was refused")
;;

(* A lane whose one slot its provider holds for 30 seconds from now. *)
let held_lane () : Registry.resolved_lane =
  let candidate =
    Backpressure.create_candidate ~binding:(Http_binding_unavailable "the machine test's slot")
  in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 30.0);
  { slots =
      [ Http
          { slot_id = "openrouter.probe"
        ; admitted_target = admitted_target ()
        ; runtime_observation =
            Some
              { candidate
              ; quota_scope =
                  Runtime_quota_window.scope_of_credential ~provider_id:"machine-test" None
              ; window = Some 128_000
              }
          }
      ]
  }
;;

let held_slots (value : Machine.t) =
  match value.lane with
  | Some declared ->
    List.map (fun (key : Lane.slot_key) -> key.id) declared.value.slots
  | None -> []
;;

let late_answers () =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string LibrarianLateAnswers)
    ~labels:[ "keeper", keeper_id ]
    ()
;;

(* {1 The table} *)

let test_first_item_before_gap () =
  let module Q = Masc.Librarian_question_units in
  let place = started_place () in
  let reset chat cause =
    Turn_log.Reset
      { at = 7.; cause; before = mark chat; after = mark chat; closed_before = [] }
  in
  let path = turns_path place in
  let prefix = Turn_store.scan_window_rows + 1 in
  let empty = reset 0 (Announced Recovered) in
  (match Turn_store.append ~path ~at_end:(length place)
           (empty, List.init (prefix - 1) (fun _ -> empty)) with
   | Ok _ -> ()
   | Error _ -> fail "failed to append an empty prefix");
  let idle = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let tail = Store.tail (open_store idle) in
  let read () = Unread.read ~turns_path:path ~until:To_end tail in
  check bool "only empty units" false (Unread.has_unread (read ()));
  close_turn place ~from:0 ~until:32;
  let empty_end = append place ~at_end:(length place) (reset 32 (Announced Recovered)) in
  let gap = append place ~at_end:(length place) (reset 32 Unannounced) in
  close_turn place ~from:32 ~until:64;
  check bool "a question before a gap" true (Unread.has_unread (read ()));
  let units width tail = Q.units ~turns_path:path ~width tail in
  let check_range width expected_after =
    match units width tail with
    | Error _ -> fail "the reset hid the earlier question"
    | Ok { before; head; after } ->
      check int "empty boundary history retained" prefix (List.length before);
      check bool "before is empty of items" false (List.exists Unread.has_items before);
      check bool "first unit begins work" true (Unread.has_items head);
      check int "no row after the gap is returned" empty_end head.past_line;
      check int "empty suffix follows the width" expected_after (List.length after)
  in
  check_range All 1;
  check_range Masc.Librarian_width.head_item 0;
  let asking =
    step "a lost hint" place idle Pulse ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  let after =
    step "only the turn" place asking (ended asking 1 (answered (question place asking) []))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  match units All (Store.tail (open_store after)) with
  | Error (No_head { stop = Unknown (line, _, _, _); conversation = Goes_on }) ->
    check int "empty unit may precede this exact gap" gap line
  | _ -> fail "the uncovered gap cannot be passed without a record"
;;

(* §5.6: a question shows one conversation. Reading stops at a history clear
   once a unit with items came before it, and a clear with nothing before it
   is passed on the way to the units it starts. *)
let test_a_question_stops_at_a_clear () =
  let module Q = Masc.Librarian_question_units in
  let place = started_place () in
  let turns_path = turns_path place in
  let clear chat =
    let (_ : int) =
      append place ~at_end:(length place)
        (Turn_log.Reset
           { at = 103.0
           ; cause = Announced Cleared
           ; before = mark chat
           ; after = mark chat
           ; closed_before = []
           })
    in
    ()
  in
  let conversation_text : Masc.Librarian_delivery_laws.conversation -> string = function
    | Goes_on -> "goes on"
    | Starts_over -> "starts over"
    | Ended -> "ended"
  in
  (* Which units of the range hold items, and what became of the
     conversation. *)
  let range label tail ~expected =
    match Q.units ~turns_path ~width:All tail with
    | Error (_ : Q.units_error) -> fail (label ^ ": the range was not read")
    | Ok { before; head; after } ->
      let units = before @ (head :: after) in
      let last = List.nth units (List.length units - 1) in
      let passed = List.filteri (fun index _ -> index < List.length units - 1) units in
      let reach = Unread.reach ~passed last Whole in
      check (pair (list bool) string) label expected
        (List.map Unread.has_items units, conversation_text reach.conversation);
      reach
  in
  let snapshot = Digest.digest_of_bytes "s" in
  let after (reach : Read_result.reach) =
    Log.Committed
      { seq = 2
      ; at = 105.0
      ; basis = snapshot
      ; after = snapshot
      ; revision = 0
      ; cause = Adopt { by = "operator"; observed = snapshot }
      ; effects = Effects.empty
      ; turn_log
      ; turn_log_offset = reach.turn_log_offset
      ; covers_through = Through { line = reach.line; within = reach.within }
      ; covered = reach.covered
      ; working_state = None
      }
  in
  close_turn place ~from:0 ~until:32;
  clear 32;
  close_turn place ~from:32 ~until:64;
  close_turn place ~from:64 ~until:96;
  let start =
    Log.Started
      { at = 50.0; turn_log; snapshot; revision = 0; turn_log_offset = 0; covered = mark 0 }
  in
  let first_turn =
    match Q.units ~turns_path ~width:Masc.Librarian_width.head_item start with
    | Ok { before = []; head; after = [] } -> Unread.reach ~passed:[] head Whole
    | Ok (_ : Q.range) | Error (_ : Q.units_error) -> fail "the first turn was not the head"
  in
  let ended =
    range "the turn before the clear, and the clear" start ~expected:([ true; false ], "ended")
  in
  let (_ : Read_result.reach) =
    range "the turns after it" (after ended) ~expected:([ true; true ], "goes on")
  in
  let (_ : Read_result.reach) =
    range "the same, once the turn before the clear was read" (after first_turn)
      ~expected:([ false; true; true ], "starts over")
  in
  ()
;;

let test_idle_turn_closed () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  close_turn place ~from:0 ~until:64;
  let (_ : Machine.t) =
    step "a closed turn" place value Turn_closed ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  ()
;;

let test_idle_pulse () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  (match value.state with
   | Idle { seen_turns; store = (_ : Store.t) } ->
     check bool "the log has a version" true (Option.is_some seen_turns)
   | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "the writer is not idle");
  let value =
    step "the same file version" place value Pulse ~state:"idle, holding: " ~fiber:"keep"
  in
  close_turn place ~from:0 ~until:64;
  let (_ : Machine.t) =
    step "a turn whose hint did not come" place value Pulse ~state:"asking #1, holding: "
      ~fiber:"start #1"
  in
  ()
;;

let test_idle_declaration_changed () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted place ~at:100.0 in
  let value =
    step "a lane value" place value (Declaration_changed (Some (declared [ fast ])))
      ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  check (list string) "is held" [ fast.id ] (held_slots value)
;;

let test_asking_turn_closed_and_pulse () =
  let place, value = asking_place () in
  close_turn place ~from:64 ~until:128;
  let value =
    step "another closed turn" place value Turn_closed ~state:"asking #1, holding: "
      ~fiber:"keep"
  in
  let (_ : Machine.t) =
    step "the pulse" place value Pulse ~state:"asking #1, holding: " ~fiber:"keep"
  in
  ()
;;

let test_asking_declaration_with_another_question () =
  let place, value = asking_place () in
  let value =
    step "another prompt" place value
      (Declaration_changed (Some (declared ~prompt:"another prompt" [ fast ])))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  let (_ : Machine.t) =
    step "no lane value" place value (Declaration_changed None) ~state:"idle, holding: "
      ~fiber:"cancel"
  in
  ()
;;

let test_asking_declaration_with_other_slots () =
  let place, value = asking_place () in
  let value =
    step "other slots" place value (Declaration_changed (Some (declared [ fast; wide ])))
      ~state:"asking #1, holding: " ~fiber:"keep"
  in
  check (list string) "are held" [ fast.id; wide.id ] (held_slots value);
  let (_ : Machine.t) =
    step "the answer" place value
      (ended value 1 (answered (question place value) [ Add (stated owner) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  ()
;;

let test_resting_turn_closed () =
  let place = started_place () in
  let value = resting place in
  close_turn place ~from:64 ~until:128;
  let (_ : Machine.t) =
    step "a closed turn" place value Turn_closed ~state:"resting, holding: " ~fiber:"keep"
  in
  ()
;;

let test_resting_pulse () =
  let place = started_place () in
  let value = resting ~lane:(declared ~resolved:(held_lane ()) [ fast ]) place in
  let (_ : Machine.t) =
    step ~at:(Unix.gettimeofday () +. 1.0) "every slot held" place value Pulse
      ~state:"resting, holding: " ~fiber:"keep"
  in
  let place = started_place () in
  let (_ : Machine.t) =
    step "a slot that may be called" place (resting place) Pulse ~state:"asking #2, holding: "
      ~fiber:"start #2"
  in
  ()
;;

let test_resting_declaration_changed () =
  let place = started_place () in
  let value = resting place in
  let value =
    step "the value held, published again" place value
      (Declaration_changed (Some (declared [ fast ])))
      ~state:"resting, holding: " ~fiber:"keep"
  in
  let (_ : Machine.t) =
    step "another value" place value (Declaration_changed (Some (declared [ wide ])))
      ~state:"asking #2, holding: " ~fiber:"start #2"
  in
  ()
;;

(* A key or body timeout changed in the registry comes with the same lane
   value. The rest reads the new resolution: here no slot of it is held, so
   the next pulse asks. *)
let test_resting_same_value_new_resolution () =
  let place = started_place () in
  let at = Unix.gettimeofday () +. 1.0 in
  let value = resting ~lane:(declared ~resolved:(held_lane ()) [ fast ]) place in
  let value =
    step ~at "the value held, its resolution published again" place value
      (Declaration_changed (Some (declared [ fast ])))
      ~state:"resting, holding: " ~fiber:"keep"
  in
  let (_ : Machine.t) =
    step ~at "the pulse reads the new resolution" place value Pulse ~state:"asking #2, holding: "
      ~fiber:"start #2"
  in
  ()
;;

let test_stopped () =
  let place = new_place () in
  let value = booted place ~at:100.0 in
  let value =
    step "a closed turn" place value Turn_closed ~state:"stopped: store unwritable" ~fiber:"keep"
  in
  let value = step "the pulse" place value Pulse ~state:"stopped: store unwritable" ~fiber:"keep" in
  let value =
    step "a lane value" place value (Declaration_changed (Some (declared [ fast ])))
      ~state:"stopped: store unwritable" ~fiber:"keep"
  in
  check (list string) "is held for the boot" [ fast.id ] (held_slots value)
;;

(* An answer to an ask that is not out is not committed in any state, and
   only one that carried an answer is counted. *)
let test_late_answers () =
  let place, asking = asking_place () in
  let answer = answered (question place asking) [ Add (stated owner) ] in
  let idle = Machine.decide place asking ~at:200.0 (Declaration_changed None) in
  let resting_place = started_place () in
  let rested = resting resting_place in
  let stopped_place = new_place () in
  let stopped = booted stopped_place ~at:100.0 in
  let logs () = [ file_bytes (log_path place); file_bytes (log_path resting_place) ] in
  let before = logs () in
  let counted = late_answers () in
  let late label place value result ~state =
    let (_ : Machine.t) = step label place value (ended value 1 result) ~state ~fiber:"keep" in
    ()
  in
  late "an answer when idle" place idle answer ~state:"idle, holding: ";
  late "an answer when resting" resting_place rested answer ~state:"resting, holding: ";
  late "an answer when stopped" stopped_place stopped answer ~state:"stopped: store unwritable";
  late "a failed ask when idle" place idle (Ask_failed Raised) ~state:"idle, holding: ";
  check (list string) "nothing is committed" before (logs ());
  check (float 0.0) "the answers are counted" (counted +. 3.0) (late_answers ())
;;

(* A late result may still be in the mailbox when the diagnostic
   number is reused. Retain the original event across that boundary. *)
let test_ask_identity () =
  let place, first = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let stale = ended first 1 (answered (question place first) [ Add (stated owner) ]) in
  let idle = Machine.decide place first ~at:101. (Declaration_changed None) in
  let issue last_ask =
    Machine.decide place { idle with last_ask } ~at:102.
      (Declaration_changed (Some (declared [ fast ])))
  in
  let before = file_bytes (log_path place) in
  List.iter (fun n ->
    let next = issue n in
    check int "display wraps without a negative number" 1 next.last_ask;
    (match Machine.fiber_change ~before:first ~after:next with
     | Cancel_then_start _ -> ()
     | _ -> fail "a new question needs its own fiber");
    let held = Machine.decide place next ~at:103. stale in
    check bool "unrelated completion is dropped" true (held == next);
    check string "stale result did not commit" before (file_bytes (log_path place)))
    [ Int.max_int; 0 ];
  let current = issue Int.max_int in
  let live = ended current 1 (answered (question place current) [ Add (stated port) ]) in
  let after = Machine.decide place current ~at:104. live in
  let once = file_bytes (log_path place) in
  check int "current answer commits" 1 (last_commit after).seq;
  ignore (Machine.decide place after ~at:105. live : Machine.t);
  check string "a repeated result commits nothing" once (file_bytes (log_path place))
;;

(* {1 The current ask's result} *)

let test_an_answer () =
  let place, value = asking_place () in
  let question = question place value in
  close_turn place ~from:64 ~until:128;
  let value =
    step "the answer" place value
      (ended value 1 (answered question [ Add (stated owner) ]))
      ~state:("asking #2, holding: " ^ owner) ~fiber:"cancel, then start #2"
  in
  let line = last_commit value in
  check string "is committed" ("read by " ^ fast.id) (cause_text line.cause);
  check int "and reading stands past the unit" question.reach.turn_log_offset line.turn_log_offset
;;

let test_nothing_to_ask () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "the ask found nothing, the turn log still has the unit" place value
      (ended value 1 Nothing_to_ask) ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  ()
;;

let test_repeated_empty_while_unread () =
  let place, first = asking_place () in
  let second = Machine.decide place first ~at:300.0 (ended first 1 Nothing_to_ask) in
  let resting =
    step "a repeated empty response cannot spin on the same unread head"
      place second (ended second 2 Nothing_to_ask) ~state:"resting, holding: " ~fiber:"cancel"
  in
  check bool "a repeated contradiction is visible as a read failure" true
    (Level.alarms (Running { machine = resting; unread = true; request_behind = false })
     = [ Level.E3 ]);
  let third =
    step "a pulse retries without spending an extra ticket"
      place resting Pulse ~state:"asking #3, holding: " ~fiber:"start #3"
  in
  let value =
    Machine.decide place third ~at:400.0 (ended third 3 (answered (question place third) []))
  in
  check int "one commit, no skipped head" 1 (last_commit value).seq
;;

let test_empty_results_across_cuts () =
  let place = started_place () in
  let path = turns_path place in
  let header = file_bytes path in
  let replaced_before_delivery state n size =
    write_file path header;
    (match Masc.Librarian_question_units.units ~turns_path:path ~width:All
             (Store.tail (open_store state)) with
     | Error (No_head { stop = Exhausted; conversation = Goes_on }) -> ()
     | _ -> fail "the worker did not see an empty log");
    close_turn place ~from:0 ~until:size;
    Machine.decide place state ~at:(300.0 +. float_of_int n) (ended state n Nothing_to_ask)
  in
  close_turn place ~from:0 ~until:1;
  let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let second = replaced_before_delivery first 1 10 in
  let third = replaced_before_delivery second 2 100 in
  check string "a new input gets a new read, without an error or a pulse"
    "asking #3, holding: " (state_text third);
  let value =
    Machine.decide place third ~at:400.0 (ended third 3 (answered (question place third) []))
  in
  check int "the current input is credited" 100 (last_commit value).covered.chat_bytes
;;

let test_refused_snapshot_after_commit () =
  let place = started_place () in
  let empty = Envelope.empty ~at:50.0 ~turn_log in
  write_file (snapshot_path place)
    (Snapshot_codec.snapshot_bytes { empty with revision = Int.max_int });
  close_turn place ~from:0 ~until:64;
  let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let one = question place first in
  close_turn place ~from:64 ~until:128;
  let second = Machine.decide place first ~at:305.0 (ended first 1 (answered one [])) in
  let two = question place second in
  let reply : Answer.t =
    { question = two.id; working_state = Keep; ops = [ Add (stated owner) ] }
  in
  let answer =
    match Answer.of_json ~asked:two.id (Answer.to_json reply) with
    | Ok answer -> answer
    | Error _ -> fail "a valid answer must pass the wire decoder"
  in
  let parked =
    Machine.decide place second ~at:310.0
      (ended second 2 (Answered { question = two; answer; slot = fast.id }))
  in
  check string "one unread unit after the snapshot revision was exhausted"
    "resting, holding: " (state_text parked);
  check int "the second unit did not move the cursor"
    one.reach.turn_log_offset (last_commit parked).turn_log_offset;
  let unread =
    Unread.has_unread
      (Unread.read ~turns_path:(turns_path place) ~until:(First_with_items 1)
         (Store.tail (open_store parked)))
  in
  check bool "the current head needs another attempt" true unread;
  check bool "the earlier commit cannot hide a parked reader" true
    (Level.alarms (Running { machine = parked; unread; request_behind = false }) = [ Level.W1 ])
;;

let test_no_answer () =
  let place, value = asking_place () in
  let question = question place value in
  let (_ : Machine.t) =
    step "the lane the ask started with" place value
      (ended value 1 (No_answer { question; slots = [ fast, Refused Unsized ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let moved =
    Machine.decide place value ~at:200.0 (Declaration_changed (Some (declared [ wide ])))
  in
  let (_ : Machine.t) =
    step "a new lane value with no slot in the result" place moved
      (ended moved 1 (No_answer { question; slots = [ fast, Silent Busy ] }))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  let grown =
    Machine.decide place value ~at:200.0 (Declaration_changed (Some (declared [ fast; wide ])))
  in
  let (_ : Machine.t) =
    step "a new lane value with a slot in the result" place grown
      (ended grown 1 (No_answer { question; slots = [ fast, Silent Busy ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

(* §7.6: a refusal of a question wider than one item narrows by what it
   carried and asks again at once, units first and then the head unit's
   items. Silence says nothing of size, so it does not narrow: the writer
   rests. *)
let test_a_refusal_narrows () =
  let place, value = asking_place () in
  check string "the first ask reads the first part" (first_part ()) (asked_text value);
  let refused value ask offered =
    let question = { (question place value) with offered } in
    Machine.decide place value ~at:300.0
      (ended value ask (No_answer { question; slots = [ fast, Refused (Sized Input_too_large) ] }))
  in
  let moved =
    Machine.decide place value ~at:200.0 (Declaration_changed (Some (declared [ wide ])))
  in
  let fresh = refused moved 1 { units = 4; head_items = 2 } in
  check string "a foreign result cannot park the new walk"
    "asking #2, holding: " (state_text fresh);
  check string "its old refusal cannot narrow it" (first_part ()) (asked_text fresh);
  let refreshed =
    Machine.decide place fresh ~at:300.5 (Declaration_changed (Some (declared [ wide ])))
  in
  let current = { (question place refreshed) with offered = { units = 4; head_items = 2 } } in
  let ended_current =
    Machine.decide place refreshed ~at:301.0
      (ended refreshed 2 (No_answer { question = current; slots = [ wide, Silent Busy ] }))
  in
  check string "only one reissue for that change" "resting, holding: " (state_text ended_current);
  check bool "the current wide walk rested on silence" true
    (match ended_current.last_read with
     | Some (Lane { one_item = false; silent = true; _ }) -> true
     | _ -> false);
  let units = refused value 1 { units = 4; head_items = 2 } in
  check string "four units refused: two" "2 units" (asked_text units);
  let fewer = refused units 2 { units = 2; head_items = 2 } in
  check string "two refused: one" "1 units" (asked_text fewer);
  let items = refused fewer 3 { units = 1; head_items = 6 } in
  check string "one unit refused: half its items" "3 items" (asked_text items);
  let (_ : Machine.t) =
    step "a busy lane says nothing of size" place items
      (ended items 4 (No_answer { question = question place items; slots = [ fast, Silent Busy ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

(* §7.6: a backlog is asked a part at a time. Each commit moves the read end
   past its part only, and the next part is asked at once, so every turn is
   read once and in order. *)
let test_a_backlog_is_read_in_parts () =
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.read_max_turns_env_key, "2" ]
  @@ fun () ->
  let place = started_place () in
  let turns = 5 in
  for turn = 0 to turns - 1 do
    close_turn place ~from:(turn * 64) ~until:((turn + 1) * 64)
  done;
  let rec read (value : Machine.t) parts =
    if List.length parts > turns then fail "the backlog was asked again after it was read";
    match value.state with
    | Asking { asking = { asked = Read (Read_range width); ask; _ }; store } ->
      let range =
        match
          Masc.Librarian_question_units.units ~turns_path:(turns_path place) ~width
            (Store.tail store)
        with
        | Ok range -> range
        | Error (_ : Masc.Librarian_question_units.units_error) ->
          fail "the unread turns of the fixture were not read"
      in
      let last, passed =
        match List.rev range.after with
        | last :: earlier -> last, range.before @ (range.head :: List.rev earlier)
        | [] -> range.head, range.before
      in
      let units = 1 + List.length range.after in
      let question =
        { (question place value) with
          reach = Unread.reach ~passed last Whole
        ; offered = { units; head_items = 1 }
        }
      in
      read
        (Machine.decide place value ~at:300.0
           (ended value (Machine.Ticket.number ask) (answered question [])))
        ((units, question.reach.line) :: parts)
    | Idle _ -> List.rev parts
    | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
      fail ("the backlog was not read: " ^ state_text value)
  in
  let parts = read (booted ~lane:(declared [ fast ]) place ~at:100.0) [] in
  check (list int) "two turns at a time, then the one left" [ 2; 2; 1 ] (List.map fst parts);
  let ends = List.map snd parts in
  check (list int) "each part ends after the one before" (List.sort_uniq Int.compare ends) ends
;;

let test_nothing_readable () =
  let place, value = asking_place () in
  let ({ reach; offered; _ } : Read_result.question) = question place value in
  let offered = { offered with head_items = 0 } in
  let value =
    step "a unit with nothing to read" place value
      (ended value 1
         (Nothing_readable
            { reach
            ; missing = [ { line = reach.line; parts = [ Chat_bytes { from = 0; until = 64 } ] } ]
            ; offered
            }))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit value in
  check string "is passed" "skip: content missing" (cause_text line.cause);
  check int "and reading stands past it" reach.turn_log_offset line.turn_log_offset
;;

let test_span_unknown () =
  let place, value = asking_place () in
  let reach = (question place value).reach in
  let value =
    step "a span no unit holds" place value
      (ended value 1 (Span_unknown { before = mark 32; reach }))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit value in
  check string "is passed up to where the reach covers" "skip: an unknown span from chat 32 to 64"
    (cause_text line.cause);
  check int "and reading stands past it" reach.turn_log_offset line.turn_log_offset
;;

let test_memory_diverged () =
  let place, value = asking_place () in
  let expected = Digest.digest_of_bytes "named" in
  let observed = Digest.digest_of_bytes "held" in
  let (_ : Machine.t) =
    step "Memory that is not the log's" place value
      (ended value 1 (Memory_diverged { expected; observed }))
      ~state:("stopped: " ^ stop_text (Log_diverged { expected; observed }))
      ~fiber:"cancel"
  in
  ()
;;

(* A snapshot the store does not open stops the store, as boot does for the
   same file; the writer does not rest and ask again on every pulse. *)
let test_snapshot_fault () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "no snapshot file" place value (ended value 1 (Snapshot_fault Absent))
      ~state:"stopped: memory unreadable" ~fiber:"cancel"
  in
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "a snapshot read that failed" place value (ended value 1 (Snapshot_fault Not_read))
      ~state:"stopped: store unwritable" ~fiber:"cancel"
  in
  ()
;;

let test_input_fault () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "a line that cannot be read" place value
      (ended value 1 (Input_fault (Line_unreadable { offset = 0 })))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

let test_ask_failed () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "an ask that raised" place value (ended value 1 (Ask_failed Raised))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

(* §13 F14: an answer whose question started where reading no longer stands
   is not committed. Only a commit of the current ask moves reading, and the
   ask after it has another number, so the old answer is late. *)
let test_an_answer_from_before_reading_moved () =
  let place, value = asking_place () in
  close_turn place ~from:64 ~until:128;
  let first = question place value in
  let value =
    Machine.decide place value ~at:200.0
      (ended value 1 (Nothing_readable { reach = first.reach; missing = [];
                                        offered = { first.offered with head_items = 0 } }))
  in
  let log = file_bytes (log_path place) in
  let counted = late_answers () in
  let (_ : Machine.t) =
    step "the answer to the first question" place value
      (ended value 1 (answered first [ Add (stated owner) ]))
      ~state:"asking #2, holding: " ~fiber:"keep"
  in
  check string "is not committed" log (file_bytes (log_path place));
  check (float 0.0) "and is counted" (counted +. 1.0) (late_answers ())
;;

(* A matching fiber ticket cannot turn a malformed result into a
   commit. These events exercise the Writer's callback boundary, below
   the provider decoder and before any mutation of the store. *)
let test_checks_the_current_result () =
  let other = match Masc.Librarian_question_id.of_halves
    ~front:(String.make 32 'c') ~back:(String.make 32 'e') with
    | Some id -> id
    | None -> fail "invalid fixture id"
  in
  let refuses (place : Machine.place) value result =
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let before = file_bytes (log_path place), file_bytes (snapshot_path place) in
    let next = Machine.decide place value ~at:400. result in
    check (pair string string) "a malformed callback has no effect" before
      (file_bytes (log_path place), file_bytes (snapshot_path place));
    match value.state, next.state with
    | Asking { asking = { asked = Read _; _ }; _ }, Resting _ ->
      (match next.last_read with Some (Ask_failed Read_failed) -> () | _ -> fail "read failure lost")
    | Asking { asking = { asked = Room _; _ }; _ }, Idle _ ->
      (match next.last_room with Some Not_judged -> () | _ -> fail "room failure lost")
    | _ -> fail "the malformed callback did not finish the issued ask"
  in
  let read_case case =
    let place, value = asking_place () in
    let q = question place value in
    let reply : Answer.t = { question = q.id; ops = [ Add (stated owner) ]; working_state = Keep } in
    refuses place value (case value q reply)
  in
  read_case (fun v q reply ->
    ended v 1 (Answered { question = q; answer = { reply with question = other }; slot = fast.id }));
  read_case (fun v q reply ->
    ended v 1 (Answered { question = q; answer = reply; slot = wide.id }));
  read_case (fun v q reply ->
    ended v 1 (Answered { question = alone_of q; answer = reply; slot = fast.id }));
  read_case (fun v _ _ -> room_ended (ticket v 1) (Room_failed Raised));
  read_case (fun v q _ ->
    ended v 1 (Nothing_readable { reach = q.reach; missing = []; offered = q.offered }));
  read_case (fun v q _ ->
    let reach =
      { q.reach with
        within = Item { store = External; at = 0 }
      ; turn_log_offset = q.reach.line }
    in
    ended v 1 (Nothing_readable { reach; missing = [];
                                  offered = { q.offered with head_items = 0 } }));
  read_case (fun v q _ ->
    let reach =
      { q.reach with
        within = Bound_item ({ store = External; at = 0 }, Digest.digest_of_bytes "partition")
      ; turn_log_offset = q.reach.line }
    in
    ended v 1 (Nothing_readable { reach; missing = [];
                                  offered = { q.offered with head_items = 0 } }));
  let room_case case =
    let place, room = making_room () in
    let q = room_question room in
    let reply : Answer.t =
      { question = q.id; ops = [ Drop { ref_ = "m1"; reason = "not needed" } ]; working_state = Keep }
    in
    refuses place room (case room q reply)
  in
  room_case (fun v q reply ->
    room_ended (ticket v 3) (Room_answered { question = q; answer = { reply with question = other }; slot = fast.id }));
  room_case (fun v q reply ->
    room_ended (ticket v 3) (Room_answered { question = { q with trace = "other" }; answer = reply; slot = fast.id }));
  room_case (fun v q reply ->
    room_ended (ticket v 3) (Room_answered { question = q; answer = reply; slot = wide.id }));
  room_case (fun v _ _ -> ended v 3 (Ask_failed Read_failed))
;;

let test_idle_pulse_after_equal_length_replacement () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let path = turns_path place in
  let before = Unix.stat path in
  Unix.rename path (path ^ ".old");
  let (_ : int) =
    append place ~at_end:0 (Turn_log.Log_started { id = other_log; at = 60.0; mark = mark 0 })
  in
  Unix.utimes path before.st_atime before.st_mtime;
  check int "no append or length change" before.st_size (length place);
  let probing =
    step "the replacement itself wakes the reader" place value Pulse
      ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  let replacement =
    match Masc.Librarian_question_units.units ~turns_path:path ~width:All
            (Store.tail (open_store probing)) with
    | Error (Turn_log_fault (Turn_log_replaced { observed = Some id; _ } as fault))
      when Turn_log.Log_id.equal id other_log -> fault
    | _ -> fail "an ask must see the new log id, without consulting a slot"
  in
  let rested = Machine.decide place probing ~at:102.0 (ended probing 1 (Input_fault replacement)) in
  check (list string) "a lost cursor stays visible until operator recovery" [ "E3" ] (alarms_of rested)
;;

let test_idle_pulse_lost_file () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let path = turns_path place in
  Sys.remove path;
  let probing =
    step "a failed observation needs a checked reader" place value Pulse
      ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  match Masc.Librarian_question_units.units ~turns_path:path ~width:All
          (Store.tail (open_store probing)) with
  | Error (Turn_log_fault (Turn_log_replaced { observed = None; _ })) -> ()
  | _ -> fail "the missing file was silently treated as an empty log"
;;

let suites =
  [ ( "table"
    , [ test_case "the first item precedes a fault across scan windows" `Quick
            test_first_item_before_gap
      ; test_case "a question stops at a history clear" `Quick test_a_question_stops_at_a_clear
      ; test_case "idle, a closed turn" `Quick test_idle_turn_closed
      ; test_case "idle, the pulse" `Quick test_idle_pulse
      ; test_case "idle, a same-length replacement" `Quick test_idle_pulse_after_equal_length_replacement
      ; test_case "idle, lost turn file" `Quick test_idle_pulse_lost_file
      ; test_case "idle, a new declaration" `Quick test_idle_declaration_changed
      ; test_case "asking, a closed turn and the pulse" `Quick test_asking_turn_closed_and_pulse
      ; test_case "asking, another question side" `Quick
            test_asking_declaration_with_another_question
      ; test_case "asking, other slots" `Quick test_asking_declaration_with_other_slots
      ; test_case "resting, a closed turn" `Quick test_resting_turn_closed
      ; test_case "resting, the pulse" `Quick test_resting_pulse
      ; test_case "resting, a new declaration" `Quick test_resting_declaration_changed
      ; test_case "resting, the same value with a new resolution" `Quick
            test_resting_same_value_new_resolution
      ; test_case "stopped" `Quick test_stopped
      ; test_case "check the issued result before admitting it" `Quick test_checks_the_current_result
      ; test_case "ask identity after number reuse" `Quick test_ask_identity
      ; test_case "late answers" `Quick test_late_answers
      ] )
  ; ( "result"
    , [ test_case "an answer" `Quick test_an_answer
      ; test_case "snapshot refusal after a read" `Quick test_refused_snapshot_after_commit
      ; test_case "nothing to ask" `Quick test_nothing_to_ask
      ; test_case "repeated empty while unread" `Quick test_repeated_empty_while_unread
      ; test_case "empty results across cuts" `Quick test_empty_results_across_cuts
      ; test_case "no answer" `Quick test_no_answer
      ; test_case "a refusal narrows" `Quick test_a_refusal_narrows
      ; test_case "a backlog is read in parts" `Quick test_a_backlog_is_read_in_parts
      ; test_case "nothing readable" `Quick test_nothing_readable
      ; test_case "a span unknown" `Quick test_span_unknown
      ; test_case "Memory diverged" `Quick test_memory_diverged
      ; test_case "a snapshot fault" `Quick test_snapshot_fault
      ; test_case "an input fault" `Quick test_input_fault
      ; test_case "a failed ask" `Quick test_ask_failed
      ; test_case "an answer from before reading moved" `Quick
            test_an_answer_from_before_reading_moved
      ] )
  ]
