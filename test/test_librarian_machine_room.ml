open Alcotest
open Test_librarian_machine_fixture

module Machine = Masc.Librarian_machine
module Level = Masc.Librarian_level
module Store = Masc.Librarian_store
module Log = Masc.Librarian_log

module Direct = Masc.Librarian_direct

module Answer = Masc.Librarian_answer
module Lane = Masc.Librarian_memory_lane
module Read_result = Masc.Librarian_read_result

module Types = Masc.Keeper_memory_os_types

module Digest = Agent_core.Checkpoint_objects

(* Every slot refused the head item with Memory for the input's size: the
   item alone is asked at once, and its ask holds the fact, so it will not
   call that slot for the item with Memory again. *)
let test_the_item_with_memory_gives_way_to_the_item_alone () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    step "every slot sized for the input" place value
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  check string "what is asked" "the item alone" (asked_of alone);
  check int "the fact is held" 1 (facts_held alone With_memory);
  match alone.state with
  | Asking { asking; _ } ->
    check int "and the ask starts with it" 1
      (List.length (Masc.Librarian_bottom.known asking.bottom With_memory question.id))
  | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "no ask is out"
;;

(* The item alone fits no slot either: it is skipped for its size, reading
   moves past it and the facts about it go. *)
let test_an_item_that_fits_no_slot_alone_is_skipped () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
  in
  let passed =
    step "every slot sized the item alone for the input" place alone
      (ended alone 2 (No_answer { question = alone_of question; slots = sized Input_too_large }))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit passed in
  check string "is passed" "skip: the item fits no slot" (cause_text line.cause);
  check int "reading stands past it" question.reach.turn_log_offset line.turn_log_offset;
  check int "no fact is left" 0 (facts_held passed With_memory + facts_held passed Alone)
;;

(* An item read alone adds and keeps the working state the question did not
   show, and the line says the answer tried to replace it. *)
let test_the_item_alone_keeps_the_working_state () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
  in
  let read =
    step "the item alone answered" place alone
      (ended alone 2
         (answered ~working_state:(Answer.Set "a plan it never saw") (alone_of question)
            [ Add (stated owner) ]))
      ~state:("asking #3, holding: " ^ owner) ~fiber:"cancel, then start #3"
  in
  let line = last_commit read in
  (match line.cause with
   | Read { shown = Item_alone Not_valid_alone; _ } -> ()
   | Read { shown = With_memory | Item_alone Untouched; _ } | Make_room _ | Direct _ | Adopt _ | Skip _ | Molt_and_synthesize _ | Checkpoint _ ->
     fail "the line does not say the working state was kept");
  check (option string) "the working state is as it was" None line.working_state;
  check int "no fact is left" 0 (facts_held read With_memory + facts_held read Alone)
;;

(* Every slot sized and not all for the input: nothing is asked or read
   until an event can change the question. A direct write changes Memory,
   so the item with Memory is another question. *)
let test_a_bottom_sized_otherwise_waits_for_an_event () =
  let place, value = asking_place () in
  let question = question place value in
  let waiting =
    step "every slot sized, not all for the input" place value
      (ended value 1 (No_answer { question; slots = sized Output_over_reserve }))
      ~state:"refused at the bottom, holding: " ~fiber:"cancel"
  in
  let waiting =
    step "the pulse" place waiting Pulse ~state:"refused at the bottom, holding: " ~fiber:"keep"
  in
  let waiting =
    step "a closed turn" place waiting Turn_closed ~state:"refused at the bottom, holding: "
      ~fiber:"keep"
  in
  let written, answer = write place waiting ~at:301.0 (remember port) in
  check string "a direct write" "written as commit 1" (write_text answer);
  check string "asks again" ("asking #2, holding: " ^ port) (state_text written);
  check string "its fiber" "start #2" (fiber_text (Machine.fiber_change ~before:waiting ~after:written))
;;

(* A [Resume] at the bottom forgets the facts, so every slot is called again. *)
let test_resume_at_the_bottom_forgets_the_facts () =
  let place, value = asking_place () in
  let question = question place value in
  let waiting =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Window_reached }))
  in
  check int "the fact is held" 1 (facts_held waiting With_memory);
  let resumed, answer = resume place waiting ~at:301.0 in
  check string "the operator's resume" "done" (act_text answer);
  check string "asks again" "asking #2, holding: " (state_text resumed);
  check int "with no fact held" 0 (facts_held resumed With_memory)
;;

(* A verdict about a snapshot other than the one now is not used: the item
   with Memory is asked again, and the fact stays learnt. *)
let test_a_verdict_on_another_memory_asks_again () =
  let place, value = asking_place () in
  let question =
    { (question place value) with
      basis = Agent_core.Checkpoint_objects.digest_of_bytes "an older snapshot"
    }
  in
  let again =
    step "sized for the input, against an older snapshot" place value
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  check string "what is asked" "the item with Memory" (asked_of again);
  check int "the fact is learnt" 1 (facts_held again With_memory)
;;

(* A slot that gives no size keeps the writer above the item: a refusal
   without one, and a declared slot admission left out. *)
let test_a_slot_without_a_size_keeps_the_writer_above () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared [ fast; wide ]) place ~at:100.0 in
  let (_ : Machine.t) =
    step "one slot sized for the input, one refused without a size" place value
      (ended value 1
         (No_answer
            { question = question place value
            ; slots = [ fast, Refused (Sized Input_too_large); wide, Refused Unsized ]
            }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared ~unadmitted:[ "openrouter.down" ] [ fast ]) place ~at:100.0 in
  let (_ : Machine.t) =
    step "every walked slot sized for the input, one declared slot not admitted" place value
      (ended value 1 (No_answer { question = question place value; slots = sized Input_too_large }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

let room_outcomes outcome =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string LibrarianRoomOutcomes)
    ~labels:[ "keeper", keeper_id; "outcome", outcome ]
    ()
;;

(* An answer is committed only when it changes something, on a line that
   does not move reading. One about a fact removed while it was asked is
   not committed. Either way the next ask follows. *)
let test_making_room () =
  let counted = List.map room_outcomes [ "made"; "left_out"; "stale" ] in
  let place, room = making_room () in
  let read = last_commit room in
  let made =
    step "an answer that drops a fact" place room
      (room_ended (ticket room 3)
         (room_answered (room_question room) [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit made in
  check string "is a line" ("made room by " ^ fast.id) (cause_text line.cause);
  check int "after the item's" (read.seq + 1) line.seq;
  check bool "that leaves reading where the item ended" true
    (line.covers_through = read.covers_through && line.turn_log_offset = read.turn_log_offset);
  let place, room = making_room () in
  let unchanged =
    step "an answer that changes nothing" place room
      (room_ended (ticket room 3)
         (room_answered ~working_state:(Answer.Set "") (room_question room) [ Add (stated port) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  check int "writes no line" read.seq (last_commit unchanged).seq;
  let place, room = making_room () in
  let shown = room_question room in
  let retracted, (_ : Machine.write_answer) =
    write place room ~at:310.0
      (Direct.Retract { id = Types.memory_id_of_claim owner; reason = "moved" })
  in
  let stale =
    step "an answer about a fact retracted while it was asked" place retracted
      (room_ended (ticket room 3)
         (room_answered shown [ Revise { ref_ = "m1"; into = stated "the owner is the platform team" } ]))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  check int "is not committed" (last_commit retracted).seq (last_commit stale).seq;
  check (list (float 0.0)) "each end is counted once, under its outcome"
    (List.map (fun count -> count +. 1.0) counted)
    (List.map room_outcomes [ "made"; "left_out"; "stale" ])
;;

(* Making room is asked only about what the item was asked under, and it
   never holds reading up; a snapshot that is not the log's stops the store
   as for any ask. *)
let test_making_room_follows_the_item () =
  let (_ : Machine.place), (_ : Machine.t) =
    after_the_item_alone
      ~before:(fun place value ->
        let held, (_ : Machine.write_answer) = write place value ~at:310.0 (remember port) in
        fst
          (write place held ~at:320.0
             (Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" })))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel" ()
  in
  let place, room = making_room () in
  let (_ : Machine.t) =
    step "no slot answers" place room
      (room_ended (ticket room 3)
         (Room_not_answered { question = room_question room; slots = [ fast, Silent Busy ] }))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  let place, room = making_room () in
  let expected = Log.snapshot_after (Store.tail (open_store room)) in
  let observed = Digest.digest_of_bytes "held" in
  let (_ : Machine.t) =
    step "Memory that is not the log's" place room
      (room_ended (ticket room 3) (Room_memory_diverged { expected; observed }))
      ~state:("stopped: " ^ stop_text (Log_diverged { expected; observed }))
      ~fiber:"cancel"
  in
  (* The snapshot is replaced after the question was made: the line is not
     written, so the answer is not made. *)
  let place, room = making_room () in
  let shown = room_question room in
  let named = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
  let other = other_snapshot () in
  write_file (snapshot_path place) other;
  let stop : Store.stop =
    Log_diverged { expected = named; observed = Digest.digest_of_bytes other }
  in
  let made = room_outcomes "made" in
  let stopped = room_outcomes "store_stopped" in
  let (_ : Machine.t) =
    step "an answer whose line finds another snapshot" place room
      (room_ended (ticket room 3) (room_answered shown [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
      ~state:("stopped: " ^ stop_text stop) ~fiber:"cancel"
  in
  check (pair (float 0.0) (float 0.0)) "is counted as the store's stop, not as made"
    (made, stopped +. 1.0)
    (room_outcomes "made", room_outcomes "store_stopped")
;;

let last_room_text (value : Machine.t) =
  match value.last_room with
  | None -> "none"
  | Some Made -> "made"
  | Some Unchanged -> "unchanged"
  | Some Stale -> "stale"
  | Some Not_judged -> "not judged"
  | Some (Fits_none { memory = (_ : Digest.digest); lane = (_ : Lane.t) }) -> "fits none"
;;

let last_basis (value : Machine.t) =
  match value.last_read with
  | Some (Refused_not_all_sized { basis; _ } | Lane { basis; _ }) -> hex basis
  | Some (Committed | Input_fault _ | Ask_failed _) | None -> fail "the last read is not the lane's"
;;

(* A boot holds none; a failed ask and an input fault are kept as they
   ended, and an ask with nothing to read keeps what the last one left. *)
let test_the_row_starts_empty_and_keeps_each_failure () =
  let place, value = asking_place () in
  check string "a boot holds no read" "none" (last_read_text value);
  check string "and no room" "none" (last_room_text value);
  check bool "and no read alone" false value.read_alone;
  let faulted =
    Machine.decide place value ~at:300.0
      (ended value 1 (Input_fault (Line_unreadable { offset = 0 })))
  in
  check string "an input fault, with the line the operator skips" "input fault: line at 0"
    (last_read_text faulted);
  let failed = resting (started_place ()) in
  check string "a failed ask" "failed: raised" (last_read_text failed)
;;

(* At one item the row says whether a slot declared now was silent: one not
   in the walk is, one that refused without a size is not. With none silent
   and not every slot giving a size, the end is the refusal E4 reads, with
   the snapshot the question was made against and the lane value declared
   then. *)
let test_a_one_item_rest_says_whether_a_slot_was_silent () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared [ fast; wide ]) place ~at:100.0 in
  let shown = question place value in
  let rested =
    step "one slot sized, the other not in the walk" place value
      (ended value 1 (No_answer { question = shown; slots = sized Output_over_reserve }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  check string "is a silent one-item rest" "lane, one item, a slot silent" (last_read_text rested);
  let place, value = asking_place () in
  let question = question place value in
  let rested =
    step "the one slot refused without a size" place value
      (ended value 1 (No_answer { question; slots = [ fast, Refused Unsized ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  check string "is the refusal E4 reads" "refused, not every slot with a size"
    (last_read_text rested);
  check string "about the snapshot it was asked against" (hex question.basis) (last_basis rested);
  match rested.last_read with
  | Some (Refused_not_all_sized { lane; _ }) ->
    check bool "and the lane value declared then" true (Lane.equal (declared [ fast ]).value lane)
  | Some (Committed | Lane _ | Input_fault _ | Ask_failed _) | None ->
    fail "the last read is not that refusal"
;;

(* Every slot sized the item for its input: the item is asked alone, and
   then skipped for its size. Neither end is the refusal E4 reads, and the
   writer goes on. *)
let test_an_item_every_slot_sized_is_not_the_refusal_e4_reads () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
  in
  check string "the item is asked alone" "lane, one item, none silent" (last_read_text alone);
  let passed =
    Machine.decide place alone ~at:310.0
      (ended alone 2 (No_answer { question = alone_of question; slots = sized Input_too_large }))
  in
  check string "the item was skipped for its size" "lane, one item, none silent"
    (last_read_text passed)
;;

let test_only_issued_slots_can_speak () =
  let place, value = asking_place () in
  let shown = question place value in
  let current =
    Machine.decide place value ~at:300.0 (Declaration_changed (Some (declared [ fast; wide ])))
  in
  let rested =
    Machine.decide place current ~at:301.0
      (ended current 1
         (No_answer
            { question = shown
            ; slots = [ fast, Refused (Sized Input_too_large); wide, Refused (Sized Input_too_large) ]
            }))
  in
  check string "an extra result from an unasked key cannot justify descent"
    "resting, holding: " (state_text rested);
  check int "nothing learnt about the new slot" 1 (facts_held rested With_memory);
  check string "the new slot has no outcome" "lane, one item, a slot silent" (last_read_text rested)
;;

let test_e4_requires_one_vote_from_every_current_slot () =
  let sample label issued current slots expect =
    let place = started_place () in
    close_turn place ~from:0 ~until:64;
    let value = booted ~lane:(declared issued) place ~at:100.0 in
    let shown = question place value in
    let changed =
      Machine.decide place value ~at:300.0 (Declaration_changed (Some (declared current)))
    in
    let machine =
      Machine.decide place changed ~at:301.0
        (ended changed 1 (No_answer { question = shown; slots }))
    in
    let alarms = Level.alarms (Running { machine; unread = true; request_behind = false }) in
    check bool label expect (List.mem Level.E4 alarms);
    if expect then check bool "a current unsized refusal is an error" true
        (Level.level alarms = Level.Error)
  in
  let unsized : Masc.Librarian_slot_outcome.unanswered = Refused Unsized in
  let sized : Masc.Librarian_slot_outcome.unanswered = Refused (Sized Output_over_reserve) in
  let both = [ fast; wide ] in
  sample "one sized and one unsized" both both [ wide, sized; fast, unsized ] true;
  sample "removed missing key" both [ fast ] [ fast, unsized ] true;
  sample "missing current key" both both [ fast, unsized ] false;
  sample "duplicate refusal" both both [ fast, unsized; fast, unsized; wide, sized ] false;
  sample "unissued key cannot complete a new declaration" [ fast ] both
    [ fast, unsized; wide, sized ] false;
  sample "only the removed key refused without a size" both [ wide ]
    [ fast, unsized; wide, sized ] false
;;

let test_e4_with_a_replayed_size () =
  let module Laws = Masc.Librarian_bottom_laws in
  let module Outcome = Masc.Librarian_slot_outcome in
  let check_second answer expect =
    let place = started_place () in
    close_turn place ~from:0 ~until:64;
    let keys = [ fast; wide ] in
    let initial = booted ~lane:(declared keys) place ~at:100.0 in
    let question = question place initial in
    let finish machine ask at slots =
      Machine.decide place machine ~at (ended machine ask (No_answer { question; slots }))
    in
    let first =
      finish initial 1 200.0 [ fast, Refused (Sized Input_too_large); wide, Silent Busy ]
    in
    let has_alarm machine =
      let alarms = Level.alarms (Running { machine; unread = true; request_behind = false }) in
      if List.mem Level.E4 alarms then (
        check bool "the refusal is an error" true (Level.level alarms = Level.Error);
        true)
      else false
    in
    check bool "silence gives no earlier E4 to carry" false (has_alarm first);
    let retry = Machine.decide place first ~at:300.0 Pulse in
    let known =
      match retry.state with
      | Asking { asking; _ } -> Masc.Librarian_bottom.known asking.bottom With_memory question.id
      | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "no second ask"
    in
    let calls = Laws.call_list Lane.equal_slot_key known keys in
    check (list string) "only the previously silent slot" [ wide.id ]
      (List.map (fun (k : Lane.slot_key) -> k.id) calls);
    let visit k =
      if not (Lane.equal_slot_key k wide) then fail "asked the slot with a cached fact";
      answer
    in
    let replay fact : Outcome.unanswered = Refused (Sized fact) in
    let filled = List.map (Laws.fill Lane.equal_slot_key replay (Silent Not_called) known visit) keys in
    check bool "the uncached vote decides E4" expect (has_alarm (finish retry 2 310.0 filled))
  in
  check_second None false;
  check_second (Some (Refused Unsized)) true
;;

let test_e4_reads_the_judged_lane () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared [ fast; wide ]) place ~at:100.0 in
  let change value cli =
    Machine.decide place value ~at:300.0 (Declaration_changed (Some (declared cli)))
  in
  let now = change value [ fast ] in
  let rested =
    Machine.decide place now ~at:301.0
      (ended now 1
         (No_answer
            { question = question place value; slots = [ fast, Refused Unsized; wide, Silent Busy ] }))
  in
  check (list string) "the removed slot cannot silence a current refusal" [ "E4"; "W1" ]
    (alarms_of rested);
  check (list string) "nothing unread" []
    (List.map alarm_text
       (Level.alarms (Running { machine = rested; unread = false; request_behind = false })));
  let changed = change rested [ fast; wide ] in
  check (list string) "the original lane is different from the one judged" [ "W1" ]
    (alarms_of changed);
  let back = change changed [ fast ] in
  check (list string) "the last verdict applies to this declaration again" [ "E4"; "W1" ]
    (alarms_of back)
;;

let test_e4_ends_on_an_unrelated_completion () =
  let place, value = asking_place () in
  let shown = question place value in
  let change value at slot =
    Machine.decide place value ~at (Declaration_changed (Some (declared [ slot ])))
  in
  let bare =
    Machine.decide place value ~at:301.0
      (ended value 1 (No_answer { question = shown; slots = [ fast, Refused Unsized ] }))
  in
  let other = change bare 302.0 wide in
  check (list string) "the original verdict is inactive" [ "W1" ] (alarms_of other);
  let back = change other 303.0 fast in
  check (list string) "no completion yet" [ "E4"; "W1" ] (alarms_of back);
  let retried =
    Machine.decide place back ~at:304.0
      (ended back 2 (No_answer { question = shown; slots = [ wide, Refused (Sized Input_too_large) ] }))
  in
  check string "reissue the original question" "asking #3, holding: " (state_text retried);
  check int "retain the observed size for the other slot" 1 (facts_held retried With_memory);
  check string "the current slot was silent" "lane, one item, a slot silent"
    (last_read_text retried);
  check (list string) "the completion replaces the previous refusal" [ "W1" ] (alarms_of retried)
;;

let test_missing_solo_callback () =
  let place, value = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir;
    Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let q = question place value in
  let alone =
    Machine.decide place value ~at:201.0
      (ended value 1 (No_answer { question = q; slots = sized Input_too_large }))
  in
  let callback ask asked units head_items =
    let result : Read_result.t =
      Nothing_readable { reach = q.reach; missing = []; offered = { units; head_items } }
    in
    Machine.decide place alone ~at:202.0
      (Ask_ended { ask; result = Read_ended { asked; result } })
  in
  let bytes () = file_bytes (log_path place), file_bytes (snapshot_path place) in
  let old = bytes () in
  let current = ticket alone 2 in
  let stale = callback (ticket value 1) Read_item_alone 1 0 in
  (match Machine.fiber_change ~before:alone ~after:stale with
   | Keep -> ()
   | _ -> fail "an old completion consumed the current ticket");
  check (pair string string) "no write on late delivery" old (bytes ());
  List.iter
    (fun (reported, units, items) ->
       let next = callback current reported units items in
       check (pair string string) "rejected delivery cannot move the journal" old (bytes ());
       match next.state, next.last_read with
       | Resting _, Some (Ask_failed Read_failed) -> ()
       | _ -> fail "a malformed callback must finish only the current ask")
    [ Read_range Masc.Librarian_width.head_item, 1, 0
    ; Read_item_alone, 2, 0
    ; Read_item_alone, 0, 0
    ; Read_item_alone, -1, 0
    ; Read_item_alone, 1, -1
    ; Read_item_alone, 1, 1
    ];
  let done_ = callback current Read_item_alone 1 0 in
  let line = last_commit done_ in
  (match line.cause with
   | Skip { hole = Content_missing [] } ->
     check int "only the issued unit passed" q.reach.turn_log_offset line.turn_log_offset
   | _ -> fail "a whole missing solo item should have been passed once");
  let saved = bytes () in
  ignore (Machine.decide place done_ ~at:203.0
    (ended alone 2 (Nothing_readable
       { reach = q.reach; missing = []; offered = { units = 1; head_items = 0 } })) : Machine.t);
  check (pair string string) "duplicate cannot pass another item" saved (bytes ())
;;

let test_spurious_alone_cannot_skip () =
  let place, value = asking_place () in
  let original = question place value in
  let bytes = file_bytes (log_path place) in
  let forged =
    Machine.Ask_ended
      { ask = ticket value 1
      ; result =
          Read_ended
            { asked = Read_item_alone
            ; result = No_answer { question = alone_of original; slots = sized Input_too_large }
            }
      }
  in
  let after = Machine.decide place value ~at:301.0 forged in
  check string "a range cannot skip by reporting that it ran alone" "resting, holding: "
    (state_text after);
  check string "failure" "failed: read failed" (last_read_text after);
  check int "nothing learnt" 0 (facts_held after Alone);
  let alone =
    Machine.decide place value ~at:302.0
      (ended value 1 (No_answer { question = original; slots = sized Input_too_large }))
  in
  let wider = { (alone_of original) with offered = { units = 1; head_items = 2 } } in
  let rejected =
    Machine.decide place alone ~at:303.0
      (ended alone 2 (No_answer { question = wider; slots = sized Input_too_large }))
  in
  check string "a wider result cannot skip the item" "failed: read failed" (last_read_text rejected);
  check string "neither result committed a skip" bytes (file_bytes (log_path place))
;;

let test_no_answer_shape () =
  let place, value = asking_place () in
  let bytes = file_bytes (log_path place) in
  let refusal current ask units head_items =
    let claimed = { (question place current) with offered = { units; head_items } } in
    Machine.decide place current ~at:301.0
      (ended current ask (No_answer { question = claimed; slots = sized Input_too_large }))
  in
  let invalid after =
    check string "rejected before learning" "failed: read failed" (last_read_text after);
    check int "no cached fact" 0 (facts_held after With_memory)
  in
  List.iter
    (fun (units, items) -> invalid (refusal value 1 units items))
    [ 1, 0; 1, -1; 0, 1; -1, 1; 2, -1 ];
  let sparse = refusal value 1 2 0 in
  check string "missing head with a later visible unit" "1 units" (asked_text sparse);
  check int "a wider range never seeds the bottom" 0 (facts_held sparse With_memory);
  invalid (refusal sparse 2 2 1);
  let narrow = refusal sparse 2 1 6 in
  check string "one unit may have several items" "3 items" (asked_text narrow);
  invalid (refusal narrow 3 1 4);
  invalid (refusal narrow 3 2 1);
  check string "no position change" bytes (file_bytes (log_path place))
;;

(* E4 reads the refusal the last ask left, not the writer's state: it stays
   on while the pulse asks the item again (#54141). Other slots are another
   lane value and a write is another Memory, so the refusal is off until an
   ask judges that question. *)
let test_e4_stands_while_the_pulse_asks_the_item_again () =
  let place, value = asking_place () in
  let question = question place value in
  let refused value ask =
    Machine.decide place value ~at:300.0
      (ended value ask (No_answer { question; slots = [ fast, Refused Unsized ] }))
  in
  let rested = refused value 1 in
  check (list string) "the rest" [ "E4"; "W1" ] (alarms_of rested);
  let again =
    step "the pulse" place rested Pulse ~state:"asking #2, holding: " ~fiber:"start #2"
  in
  check (list string) "while the item is asked again" [ "E4"; "W1" ] (alarms_of again);
  check (list string) "and when it is refused again" [ "E4"; "W1" ] (alarms_of (refused again 2));
  let other_slots =
    Machine.decide place again ~at:310.0 (Declaration_changed (Some (declared [ fast; wide ])))
  in
  check (list string) "other slots declared" [ "W1" ] (alarms_of other_slots);
  let written, (_ : Machine.write_answer) = write place again ~at:310.0 (remember port) in
  check (list string) "a write since" [ "W1" ] (alarms_of written)
;;

(* A declared slot the registry did not admit said nothing (§7.2). With one,
   the end at one item is a silent lane end whatever the walked slots said,
   and E4 stays off: the operator's row names the slot that is missing, not
   an item the lane refused. *)
let test_a_slot_not_admitted_is_a_silent_slot () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared ~unadmitted:[ "openrouter.down" ] [ fast ]) place ~at:100.0 in
  let rested =
    step "the walked slot refused without a size" place value
      (ended value 1
         (No_answer { question = question place value; slots = [ fast, Refused Unsized ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  check string "the end is a silent one" "lane, one item, a slot silent" (last_read_text rested);
  check (list string) "and E4 is off" [ "W1" ] (alarms_of rested)
;;

(* The item read alone marks the read, and the room ask after it that every
   slot refused for its input says so with the Memory and the lane value it
   was asked with. A range read after it is one with Memory again and
   empties the room's verdict. *)
let test_an_item_read_alone_and_a_room_that_fits_no_slot () =
  let place, room = making_room () in
  check string "the item alone was committed" "committed" (last_read_text room);
  check bool "and read without Memory" true room.read_alone;
  let shown = room_question room in
  let fits_none =
    step "every slot refused the room for its input" place room
      (room_ended (ticket room 3) (Room_not_answered { question = shown; slots = sized Input_too_large }))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  check string "fits none" "fits none" (last_room_text fits_none);
  (match fits_none.last_room with
   | Some (Fits_none { memory; lane }) ->
     check string "with the Memory it showed" (hex shown.basis) (hex memory);
     check bool "and the lane value it was asked with" true
       (Lane.equal (declared [ fast ]).value lane)
   | Some (Made | Unchanged | Stale | Not_judged) | None -> fail "the room does not fit none");
  close_turn place ~from:64 ~until:128;
  let asking = Machine.decide place fits_none ~at:400.0 Turn_closed in
  let read =
    Machine.decide place asking ~at:410.0
      (ended asking 4 (answered (question place asking) [ Add (stated port) ]))
  in
  check string "a range read" "committed" (last_read_text read);
  check bool "is not alone" false read.read_alone;
  check string "and empties the room" "none" (last_room_text read)
;;

(* The declaration can change only its slots during a walk. The
   answer comes from the original walk, and a room-size verdict is
   about the keys that remain admitted at completion. *)
let test_changed_slots_during_walk () =
  let change place value =
    Machine.decide place value ~at:316. (Declaration_changed (Some (declared [ wide ])))
  in
  let place, value = asking_place () in
  let shown = question place value in
  let held = change place value in
  let current =
    Machine.decide place held ~at:317. (ended value 1 (answered shown [ Add (stated owner) ]))
  in
  check int "an issued slot can answer" 1 (last_commit current).seq;
  let place, room = making_room () in
  let shown = room_question room in
  let held = change place room in
  let before = file_bytes (log_path place) in
  let after =
    Machine.decide place held ~at:318.
      (room_ended (ticket room 3) (Room_not_answered {
         question = shown; slots = [ wide, Refused (Sized Input_too_large) ] }))
  in
  check string "a new slot cannot speak for a previous request" "not judged" (last_room_text after);
  check string "nothing committed for a refusal" before (file_bytes (log_path place))
;;

(* The lane that made the room question is the lane named by E5.
   An intervening declaration can change what should be tried next. *)
let test_room_requires_all_original_slots () =
  let all = declared [ fast; wide ] in
  let change place value lane =
    Machine.decide place value ~at:320. (Declaration_changed (Some lane))
  in
  let run ~molt ~all_refused =
    let place = started_place () in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    if not molt then close_turn place ~from:0 ~until:64;
    let initial = booted place ~lane:all ~at:100. in
    let input = Masc.Librarian_slot_outcome.Refused (Sized Input_too_large) in
    let room =
      if molt then (
        let current, _ = write place initial ~at:101. (remember port) in
        Machine.decide place current ~at:102. (compaction_molt 9))
      else (
        let q = question place initial in
        let alone = Machine.decide place initial ~at:101.
          (ended initial 1 (No_answer { question = q; slots = [ fast,input; wide,input ] })) in
        Machine.decide place alone ~at:102.
          (ended alone 2 (answered (alone_of q) [ Add (stated owner) ])))
    in
    let issued = room_question room in
    let now = change place room (declared [ fast ]) in
    let slots = [ fast, input; wide, (if all_refused then input else Silent Busy) ] in
    let after = Machine.decide place now ~at:321.
      (room_ended (ticket room room.last_ask) (Room_not_answered { question = issued; slots })) in
    check bool "a different lane cannot show E5" false (List.mem "E5" (alarms_of after));
    let back = change place after all in
    check bool "restored lane needs both refusals" all_refused (List.mem "E5" (alarms_of back))
  in
  List.iter (fun molt -> List.iter (fun all_refused -> run ~molt ~all_refused)
                [ false; true ]) [ false; true ]
;;

let test_chunks_use_current_snapshot () =
  let check_split ~issued ~now ~rewrite ~expect =
    let place = started_place () in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let initial = booted place ~lane:(declared issued) ~at:100. in
    let v, _ = write place initial ~at:101. (remember port) in
    let v, _ = write place v ~at:102. (remember ~category:Types.Fact owner) in
    let original = Machine.decide place v ~at:103. (compaction_molt 12) in
    let question = room_question original in
    let held = Machine.decide place original ~at:104.
      (Declaration_changed (Some (declared now))) in
    let ready =
      if rewrite then fst (write place held ~at:105. (remember "updated before the refusal"))
      else held
    in
    let slots = [ fast, Masc.Librarian_slot_outcome.Refused (Sized Input_too_large) ] in
    let result : Masc.Librarian_room_result.t = Room_not_answered { question; slots } in
    let after = Machine.decide place ready ~at:106.
      (room_ended (ticket original original.last_ask) result) in
    check bool "the current lane and bytes determine whether to split" expect
      (match after.state with
       | Asking { asking = { asked = Room { category_filter = Some _; _ }; _ }; _ } -> true
       | Idle _ -> false
       | _ -> fail "expected a category or normal reading")
  in
  check_split ~issued:[fast; wide] ~now:[fast] ~rewrite:false ~expect:true;
  check_split ~issued:[fast] ~now:[fast; wide] ~rewrite:false ~expect:false;
  check_split ~issued:[fast] ~now:[fast] ~rewrite:true ~expect:false
;;

(* Each other end of a room ask is kept as it ended. *)
let test_each_room_end_is_kept () =
  let place, room = making_room () in
  let made =
    Machine.decide place room ~at:320.0
      (room_ended (ticket room 3)
         (room_answered (room_question room) [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
  in
  check string "an answer committed" "made" (last_room_text made);
  let place, room = making_room () in
  let unchanged =
    Machine.decide place room ~at:320.0 (room_ended (ticket room 3) (room_answered (room_question room) []))
  in
  check string "an answer that changes nothing" "unchanged" (last_room_text unchanged);
  let place, room = making_room () in
  let shown = room_question room in
  let retracted, (_ : Machine.write_answer) =
    write place room ~at:310.0
      (Direct.Retract { id = Types.memory_id_of_claim owner; reason = "moved" })
  in
  let stale =
    Machine.decide place retracted ~at:320.0
      (room_ended (ticket room 3) (room_answered shown [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
  in
  check string "an answer about a fact gone" "stale" (last_room_text stale);
  let place, room = making_room () in
  let failed = Machine.decide place room ~at:320.0 (room_ended (ticket room 3) (Room_failed Raised)) in
  check string "a failed ask" "not judged" (last_room_text failed)
;;

(* A valid older tail and an unreadable tail can both replace the
   writer's last position while the operator is looking at the stop. *)
let test_adoption_history () =
  let exercise refused replace =
    let place = started_place () in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let module Chat = Masc.Keeper_chat_store in
    let module Units = Masc.Librarian_question_units in
    let base_dir = place.turns_dir in
    let stores : Masc.Librarian_unit_content.stores =
      { session_dir = (fun ~session:_ -> base_dir); base_path = base_dir; keeper_name = keeper_id }
    in
    let chat from content =
      let speaker : Chat.speaker =
        { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
      in
      Chat.append_user_message ~base_dir ~keeper_name:keeper_id ~content ~speaker ();
      let until = (Unix.stat (Chat.chat_path ~base_dir ~keeper_name:keeper_id)).st_size in
      close_turn place ~from ~until;
      until
    in
    let read machine =
      let store = open_store machine in
      let from = Store.tail store in
      let lane =
        match machine.state with
        | Asking { asking; _ } -> asking.lane.value.question
        | _ -> fail "no reading ask after adoption"
      in
      let rows =
        match Units.units ~turns_path:(turns_path place) ~width:All from with
        | Ok range -> range
        | Error _ -> fail "expected unread turns"
      in
      let { Units.units; reach; trace; offered } =
        match Units.contents stores ~width:All rows with
        | Ok content -> content
        | Error _ -> fail "the stored messages must be readable"
      in
      match Masc.Librarian_question.make ~lane ~from ~shows:(With_memory { memory = Store.memory store; promoted = Some [] })
              ~reach ~trace ~offered units with
      | Made { question; _ } -> question
      | Nothing_readable _ -> fail "the chat must produce a question"
    in
    let boundary = chat 0 "first" in
    let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
    let path = log_path place in
    let initial = file_bytes path in
    let first_question = read first in
    ignore (chat boundary "second!" : int);
    let second =
      Machine.decide place first ~at:300.0
        (ended first 1 (answered ~working_state:(Set "after first") first_question []))
    in
    let next = read second in
    check bool "two distinct heads" true (next.reach.line > first_question.reach.line);
    let parked =
      if refused then (
        let alone =
          Machine.decide place second ~at:301.0
            (ended second 2 (No_answer { question = next; slots = sized Input_too_large }))
        in
        Machine.decide place alone ~at:302.0
          (ended alone 3
             (No_answer { question = alone_of next; slots = [ fast, Refused Unsized ] })))
      else Machine.decide place second ~at:301.0 (ended second 2 (Ask_failed Raised))
    in
    let prior = if refused then [ "E4"; "W1" ] else [ "E3" ] in
    check (list string) "alarm on second" prior (alarms_of parked);
    let snapshot = file_bytes (snapshot_path place) in
    write_file (snapshot_path place) (other_snapshot ());
    let stopped, _ = write place parked ~at:310.0 (remember owner) in
    (match stopped.state with
     | Stopped (Log_diverged _) -> ()
     | _ -> fail "the write should stop on the external change");
    write_file (snapshot_path place) snapshot;
    let same =
      match replace with
      | `Keep -> true
      | `Same_size ->
        let before = file_bytes path in
        let replacement =
          let row = { (last_commit parked) with working_state = Some "after other" } in
          initial ^ Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json (Committed row)) ^ "\n"
        in
        check bool "replace only the stored working state" true
          (String.length before = String.length replacement && not (String.equal before replacement));
        write_file path replacement;
        false
      | `Earlier -> write_file path initial; false
      | `Broken -> write_file path (file_bytes path ^ "broken\n"); false
      | `Missing -> write_file path ""; false
    in
    let recovered, answer =
      Machine.adopt place stopped ~at:320.0 ~by:"operator-1"
        ~observed:(Digest.digest_of_bytes snapshot)
    in
    check string "adopt the same snapshot" "done" (act_text answer);
    check int "current journal decides the cursor"
      (if same || replace = `Same_size then next.reach.line else first_question.reach.line)
      (question place recovered).reach.line;
    check (list string) "only the exact predecessor can retain a verdict"
      (if same then prior else [ "W1" ]) (alarms_of recovered);
    let fresh = read recovered in
    (match replace with
     | `Keep | `Same_size ->
       check bool "unchanged input rows" true (fresh.reach = next.reach);
       check bool "same snapshot" true (fresh.basis = next.basis);
       check string "same content digest" next.id.back fresh.id.back;
       check bool "only a different working state changes the front" same
         (String.equal next.id.front fresh.id.front)
     | `Missing | `Broken | `Earlier -> ());
    check int "only current size facts" (if same && refused then 1 else 0)
      (List.length (Masc.Librarian_bottom.known recovered.bottom With_memory next.id));
    let asked, asking =
      match Machine.fiber_change ~before:stopped ~after:recovered with
      | Start ({ asked = Read (Read_range (Units _) as asked); _ } as asking) -> asked, asking
      | _ -> fail "adoption must start a new read of this fixture from its first part"
    in
    let calls id keys =
      let known = Masc.Librarian_bottom.known asking.bottom With_memory id in
      Masc.Librarian_bottom_laws.call_list Lane.equal_slot_key known keys
      |> List.map (fun (k : Lane.slot_key) -> k.id)
    in
    check (list string) "only a matching row can suppress a call"
      (if same && refused then [] else [ fast.id ]) (calls next.id asking.lane.value.slots);
    check (list string) "the regenerated question uses the adopted row"
      (if same && refused then [] else [ fast.id ]) (calls fresh.id asking.lane.value.slots);
    check (list string) "a changed window is a different key" [ fast.id ]
      (calls next.id [ { fast with window = fast.window + 1 } ]);
    if same && refused then (
      let chat_path = Chat.chat_path ~base_dir ~keeper_name:keeper_id in
      let body = file_bytes chat_path in
      (* The punctuation in the second message changes, leaving both
         byte boundaries and the adopted snapshot unchanged. *)
      write_file chat_path (String.map (function '!' -> '?' | c -> c) body);
      let revised = read recovered in
      check bool "the same byte range" true (revised.reach = fresh.reach);
      check string "the same memory" fresh.id.front revised.id.front;
      check bool "different message content" false (String.equal fresh.id.back revised.id.back);
      check (list string) "a new message cannot inherit a size fact" [ fast.id ]
        (calls revised.id asking.lane.value.slots));
    let committed = file_bytes path, file_bytes (snapshot_path place) in
    let another = Machine.Ticket.issue ~after:(Machine.Ticket.number asking.ask - 1) in
    let late ask =
      let result : Machine.ended =
        Read_ended { asked; result = answered next [ Add (stated owner) ] }
      in
      let held = Machine.decide place recovered ~at:321.0 (Ask_ended { ask; result }) in
      check (pair string string) "the new position is untouched" committed
        (file_bytes path, file_bytes (snapshot_path place));
      match Machine.fiber_change ~before:recovered ~after:held with
      | Keep -> ()
      | _ -> fail "a stale completion consumed the adopted read"
    in
    late (ticket second 2);
    late another
  in
  List.iter (exercise false) [ `Earlier; `Same_size; `Broken; `Missing; `Keep ];
  List.iter (exercise true) [ `Earlier; `Same_size; `Broken; `Missing; `Keep ]
;;

let test_adoption_after_room () =
  let place, room = making_room () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let shown = room_question room in
  let last =
    Machine.decide place room ~at:330.0
      (room_ended (ticket room 3) (Room_not_answered { question = shown; slots = sized Input_too_large }))
  in
  check bool "last read was alone" true last.read_alone;
  check bool "the old room did not fit" true (List.mem "E5" (alarms_of last));
  let snapshot = file_bytes (snapshot_path place) in
  write_file (snapshot_path place) (other_snapshot ());
  let stopped, _ = write place last ~at:340.0 (remember port) in
  write_file (snapshot_path place) snapshot;
  write_file (log_path place) "";
  let resumed, answer =
    Machine.adopt place stopped ~at:350.0 ~by:"operator-1"
      ~observed:(Digest.digest_of_bytes snapshot)
  in
  check string "adopted" "done" (act_text answer);
  check (list string) "a fresh start retains neither W3 nor E5" [ "W1" ] (alarms_of resumed)
;;

let test_restart_clears_refusal () =
  let place, value = asking_place () in
  let question = question place value in
  let parked =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = [ fast, Refused Unsized ] }))
  in
  replace_turn_log place ~id:other_log ~until:32;
  let kept, answer = restart place parked ~observed:turn_log in
  check string "wrong log" "not replaced" (act_text answer);
  check (list string) "the journal position did not change" [ "E4"; "W1" ] (alarms_of kept);
  let changed, answer = restart place kept ~observed:other_log in
  check string "confirmed cursor change" "done" (act_text answer);
  check (list string) "the next head carries no stale refusal" [ "W1" ] (alarms_of changed)
;;

let suites =
  [ ( "bottom"
    , [ test_case "the item with Memory gives way to the item alone" `Quick
            test_the_item_with_memory_gives_way_to_the_item_alone
      ; test_case "an item that fits no slot alone is skipped" `Quick
            test_an_item_that_fits_no_slot_alone_is_skipped
      ; test_case "the item alone keeps the working state" `Quick
            test_the_item_alone_keeps_the_working_state
      ; test_case "a bottom sized otherwise waits for an event" `Quick
            test_a_bottom_sized_otherwise_waits_for_an_event
      ; test_case "resume at the bottom forgets the facts" `Quick
            test_resume_at_the_bottom_forgets_the_facts
      ; test_case "a verdict on another Memory asks again" `Quick
            test_a_verdict_on_another_memory_asks_again
      ; test_case "a slot without a size keeps the writer above" `Quick
            test_a_slot_without_a_size_keeps_the_writer_above
      ] )
  ; ( "making room"
    , [ test_case "an answer that changes something" `Quick test_making_room
      ; test_case "follows the item it was asked under" `Quick test_making_room_follows_the_item
      ] )
  ; ( "row"
    , [ test_case "starts empty and keeps each failure" `Quick
            test_the_row_starts_empty_and_keeps_each_failure
      ; test_case "a one-item rest says whether a slot was silent" `Quick
            test_a_one_item_rest_says_whether_a_slot_was_silent
      ; test_case "an item every slot sized is not the refusal E4 reads" `Quick
            test_an_item_every_slot_sized_is_not_the_refusal_e4_reads
      ; test_case "chunks require current refusal evidence" `Quick test_chunks_use_current_snapshot
      ; test_case "E5 needs all original slots" `Quick test_room_requires_all_original_slots
      ; test_case "slots changing during a walk" `Quick test_changed_slots_during_walk
      ; test_case "only issued slots can speak" `Quick test_only_issued_slots_can_speak
      ; test_case "adoption after room" `Quick test_adoption_after_room
      ; test_case "adoption history" `Quick test_adoption_history
      ; test_case "restart clears refusal" `Quick test_restart_clears_refusal
      ; test_case "E4 requires exactly one vote per current slot" `Quick
            test_e4_requires_one_vote_from_every_current_slot
      ; test_case "E4 with one replay and one new vote" `Quick test_e4_with_a_replayed_size
      ; test_case "E4 on the lane judged at completion" `Quick test_e4_reads_the_judged_lane
      ; test_case "E4 ends on an unrelated completion" `Quick test_e4_ends_on_an_unrelated_completion
      ; test_case "missing solo item checks identity before physical width" `Quick
            test_missing_solo_callback
      ; test_case "a spurious item-alone result cannot skip" `Quick test_spurious_alone_cannot_skip
      ; test_case "one-item and sparse ranges" `Quick test_no_answer_shape
      ; test_case "E4 stands while the pulse asks the item again" `Quick
            test_e4_stands_while_the_pulse_asks_the_item_again
      ; test_case "a slot not admitted is a silent slot" `Quick
            test_a_slot_not_admitted_is_a_silent_slot
      ; test_case "an item read alone and a room that fits no slot" `Quick
            test_an_item_read_alone_and_a_room_that_fits_no_slot
      ; test_case "each room end is kept" `Quick test_each_room_end_is_kept
      ] )
  ]
