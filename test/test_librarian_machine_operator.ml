open Alcotest
open Test_librarian_machine_fixture

module Machine = Masc.Librarian_machine

module Store = Masc.Librarian_store
module Log = Masc.Librarian_log

module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects

module Answer = Masc.Librarian_answer

module Read_result = Masc.Librarian_read_result
module Unread = Masc.Librarian_unread

module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log

module Digest = Agent_core.Checkpoint_objects

let not_applied_text (number, (why : Effects.why_not), (_ : Answer.new_fact option)) =
  match why with
  | Removed_during_flight { seq } -> Printf.sprintf "op %d: removed by commit %d" number seq
  | Unknown_ref | Ref_used_twice | Source_outside_question | Source_reserved_for_personal_memory
  | Not_valid_alone | Not_valid_in_range | Not_valid_in_room
  | Successor_unsupported | Promotion_refused
  | Refused_by_world_memory { reason = (_ : string) } | Too_many_promotions ->
    Printf.sprintf "op %d: another reason" number
;;

(* The same store after its snapshot was replaced from outside. The first
   write finds it and stops the store. *)
let diverged () =
  let place, value = holding_port () in
  let named = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
  let other = other_snapshot () in
  write_file (snapshot_path place) other;
  let stop : Store.stop =
    Log_diverged { expected = named; observed = Digest.digest_of_bytes other }
  in
  let value, answer = write place value ~at:202.0 (remember owner) in
  check string "the write that finds the other snapshot"
    ("the store is stopped: " ^ stop_text stop)
    (write_text answer);
  check string "stops the store" ("stopped: " ^ stop_text stop) (state_text value);
  place, value, stop, other
;;

let test_write_when_idle () =
  let place, value = holding_port () in
  check string "the store holds the claim" ("idle, holding: " ^ port) (state_text value);
  let value, again = write place value ~at:202.0 (remember port) in
  check string "the same claim again moves its last_seen, so it is a commit"
    "written as commit 2" (write_text again);
  let log = file_bytes (log_path place) in
  let unchanged label w expected =
    let next, answer = write place value ~at:203.0 w in
    check string label expected (write_text answer);
    check string (label ^ ": the state is as it was") (state_text value) (state_text next);
    check string (label ^ ": no line is written") log (file_bytes (log_path place))
  in
  unchanged "the claim said another way" (remember ~category:Types.Lesson port) "already held";
  unchanged "a fact that is not held"
    (Direct.Retract { id = Types.memory_id_of_claim "never written"; reason = "wrong" })
    "already absent";
  unchanged "a claim that replaces a fact that is not held"
    (Direct.Supersede
       { old = Types.memory_id_of_claim "never written"
       ; claim = "the port is 9000"
       ; category = Types.Constraint
       ; basis = transcript
       })
    "refused: unknown_fact";
  let next, answer = write ~trace:" " place value ~at:203.0 (remember owner) in
  check string "a write on no trace" "refused: blank_trace" (write_text answer);
  check string "leaves the state" (state_text value) (state_text next)
;;

(* The write is committed while the ask is out, and the answer that comes
   after it cannot bring back the fact it removed. *)
let test_write_while_asking () =
  let place, value = holding_port () in
  close_turn place ~from:0 ~until:64;
  let value =
    Machine.decide place value ~at:205.0 (Declaration_changed (Some (declared [ fast ])))
  in
  let question = question place value in
  let next, answer =
    write place value ~at:210.0 (Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" })
  in
  check string "a retraction while an ask is out" "written as commit 2" (write_text answer);
  check string "is committed at once" "asking #1, holding: " (state_text next);
  check string "and the ask goes on" "keep"
    (fiber_text (Machine.fiber_change ~before:value ~after:next));
  let value =
    Machine.decide place next ~at:300.0
      (ended next 1
         (answered question
            [ Revise { ref_ = "m1"; into = stated "the port is 9000" }; Add (stated port) ]))
  in
  check string "the answer is committed without the fact" "idle, holding: " (state_text value);
  check (list string) "its ops on that fact are left out"
    [ "op 0: removed by commit 2"; "op 1: removed by commit 2" ]
    (List.map not_applied_text (last_commit value).effects.not_applied)
;;

let test_read_keeps_revision_when_archive_is_refused () =
  let place, value = holding_port () in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir;
      Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  close_turn place ~from:0 ~until:64;
  let asking =
    Machine.decide place value ~at:205.0 (Declaration_changed (Some (declared [ fast ])))
  in
  let q = question place asking in
  let replacement = "the port is 9000" in
  let proposed : Answer.t =
    { question = q.id
    ; working_state = Keep
    ; ops =
        [ Molt { refs = [ "m1" ]; reason = "make room" }
        ; Revise { ref_ = "m1"; into = stated replacement }
        ]
    }
  in
  let reply =
    match Answer.of_json ~asked:q.id (Answer.to_json proposed) with
    | Ok result -> answered q result.ops
    | Error _ -> fail "an out-of-mode op must not discard the rest of a decoded answer"
  in
  let committed = Machine.decide place asking ~at:300.0 (ended asking 1 reply) in
  let verify state =
    let effects = (last_commit state).effects in
    (match effects.not_applied, effects.removed with
     | [ 0, Effects.Not_valid_in_range, None ], [ before, Effects.Revised_into next ] ->
       check string "the refused archive did not spend the name" port before.claim;
       check string "the successor is the revision" (Types.memory_id_of_claim replacement) next
     | _ -> fail "expected only an archive refusal and an applied revision");
    check (list string) "only the revision is current" [ replacement ]
      (List.map (fun (fact : Types.fact) -> fact.claim) (Store.memory (open_store state)).facts)
  in
  verify committed;
  verify (booted place ~at:301.0)
;;

let test_removed_and_restored_while_asking () =
  let place, value = holding_port () in
  close_turn place ~from:0 ~until:64;
  let value =
    Machine.decide place value ~at:205.0 (Declaration_changed (Some (declared [ fast ])))
  in
  let question = question place value in
  let retract = Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" } in
  let next =
    List.fold_left (fun state (seq, action) ->
      let state, answer = write place state ~at:(210.0 +. float_of_int seq) action in
      check string "committed during one ask" (Printf.sprintf "written as commit %d" seq)
        (write_text answer);
      state)
      value [ 2, retract; 3, remember port; 4, retract; 5, remember port ]
  in
  let value =
    Machine.decide place next ~at:300.0
      (ended next 1
         (answered question
            [ Drop { ref_ = "m1"; reason = "stale" }
            ; Add (stated port)
            ; Add (stated owner) ]))
  in
  let line = last_commit value in
  check (list string) "both stale ops cite the latest removal"
    [ "op 0: removed by commit 4"; "op 1: removed by commit 4" ]
    (List.map not_applied_text line.effects.not_applied);
  check bool "the direct restoration survives and the independent fact is added" true
    (List.is_empty line.effects.removed
     && List.map (fun (f : Types.fact) -> f.claim) line.effects.added = [ owner ])
;;

let test_append_failure_is_distinct_from_a_stopped_store () =
  let place, value = holding_port () in
  let log = log_path place in
  let alias = log ^ ".alias" in
  Unix.link log alias;
  Fun.protect ~finally:(fun () -> Sys.remove alias) (fun () ->
    let stopped, attempted = write place value ~at:202.0 (remember owner) in
    check string "the attempted append needs confirmation"
      "unconfirmed: store unwritable" (write_text attempted);
    let _, blocked = write place stopped ~at:203.0 (remember owner) in
    check string "no new append while stopped"
      "the store is stopped: store unwritable" (write_text blocked))
;;

let test_write_when_stopped () =
  let place, value, stop, (_ : string) = diverged () in
  let log = file_bytes (log_path place) in
  let next, answer = write place value ~at:203.0 (remember owner) in
  check string "a write to a stopped store"
    ("the store is stopped: " ^ stop_text stop)
    (write_text answer);
  check string "leaves it stopped" (state_text value) (state_text next);
  check string "and writes no line" log (file_bytes (log_path place))
;;

(* {1 Operator acts} *)

let test_resume () =
  let place, idle = holding_port () in
  let held = file_bytes (snapshot_path place) in
  let same, answer = resume place idle ~at:300.0 in
  check string "a store that is open" "nothing to resume" (act_text answer);
  check string "stays as it was" (state_text idle) (state_text same);
  write_file (snapshot_path place) (other_snapshot ());
  let stopped, (_ : Machine.write_answer) = write place idle ~at:202.0 (remember owner) in
  let still, answer = resume place stopped ~at:300.0 in
  check string "the boot ran" "done" (act_text answer);
  check string "and stopped the same way" (state_text stopped) (state_text still);
  write_file (snapshot_path place) held;
  let opened, answer = resume place still ~at:301.0 in
  check string "the boot ran again" "done" (act_text answer);
  check string "with the snapshot back, the store opens" ("idle, holding: " ^ port)
    (state_text opened);
  let resting_place = started_place () in
  let asked, answer = resume resting_place (resting resting_place) ~at:300.0 in
  check string "a resting writer" "done" (act_text answer);
  check string "asks again" "asking #2, holding: " (state_text asked)
;;

(* A write stops the store while ask 1 is out, and its answer is still in
   the mailbox after the resume. The resumed writer keeps the lane value and
   issues a fresh ticket, so that answer is late. *)
let test_resume_keeps_the_lane_and_the_last_number () =
  let place, value = asking_place () in
  let question = question place value in
  let held = file_bytes (snapshot_path place) in
  write_file (snapshot_path place) (other_snapshot ());
  let stopped, (_ : Machine.write_answer) = write place value ~at:201.0 (remember owner) in
  write_file (snapshot_path place) held;
  let resumed, answer = resume place stopped ~at:300.0 in
  check string "the boot ran" "done" (act_text answer);
  check string "and the next ask has the number after the last" "asking #2, holding: "
    (state_text resumed);
  let log = file_bytes (log_path place) in
  let (_ : Machine.t) =
    step "the answer to the ask before the stop" place resumed
      (ended value 1 (answered question [ Add (stated owner) ]))
      ~state:"asking #2, holding: " ~fiber:"keep"
  in
  check string "is not committed" log (file_bytes (log_path place))
;;

let test_adopt () =
  let place, stopped, (_ : Store.stop), other = diverged () in
  let log = file_bytes (log_path place) in
  let adopt value observed = Machine.adopt place value ~at:400.0 ~by:"operator-1" ~observed in
  let refused, answer = adopt stopped (Digest.digest_of_bytes "another snapshot") in
  check string "bytes the file does not hold" "snapshot mismatch" (act_text answer);
  check string "leave the store stopped" (state_text stopped) (state_text refused);
  check string "and the log as it was" log (file_bytes (log_path place));
  let opened, answer = adopt stopped (Digest.digest_of_bytes other) in
  check string "the bytes the file holds" "done" (act_text answer);
  check string "open the store with them" "idle, holding: " (state_text opened);
  let again, answer = adopt opened (Digest.digest_of_bytes other) in
  check string "a store that is open" "not stopped" (act_text answer);
  check string "stays as it was" (state_text opened) (state_text again);
  let value, answer = write place opened ~at:401.0 (remember owner) in
  check string "the next write follows the adoption" "written as commit 3" (write_text answer);
  check string "and is held" ("idle, holding: " ^ owner) (state_text value)
;;

(* Stop reason and the row on disk are two different observations. *)
let test_adopt_observes_the_tail_again () =
  let place, asking = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let q = question place asking in
  let result = answered ~working_state:(Set "last read") q [Add (stated port)] in
  let read = Machine.decide place asking ~at:200. (ended asking 1 result) in
  let held = last_commit read in
  let path = log_path place in
  let good = file_bytes path in
  let damaged = good ^ "broken\n" in
  write_file path damaged;
  let lost = booted place ~at:201. in
  (match lost.state with Stopped Log_unreadable -> () | _ -> fail "expected damaged journal");
  write_file path good;
  let other = " " ^ other_snapshot () in
  let observed = Digest.digest_of_bytes other in
  write_file (snapshot_path place) other;
  let adopt t = Machine.adopt place t ~at:204. ~by:"operator-1" ~observed in
  let resumed, answer = adopt lost in
  check string "repaired journal" "done" (act_text answer);
  let adopted = last_commit resumed in
  (match adopted.cause with
   | Adopt a ->
     check bool "original bytes of the accepted snapshot" true
       (a.observed = observed && adopted.after = observed && adopted.basis = held.after)
   | _ -> fail "a repaired position must not be reset");
  check bool "carry the last read exactly" true
    (adopted.turn_log = held.turn_log && adopted.turn_log_offset = held.turn_log_offset
     && adopted.covers_through = held.covers_through && adopted.covered = held.covered
     && adopted.working_state = Some "last read" && adopted.seq = held.seq + 1);
  check string "preserve noncanonical bytes" other (file_bytes (snapshot_path place));
  write_file path good;
  let diverged = booted place ~at:205. in
  (match diverged.state with Stopped (Log_diverged _) -> () | _ -> fail "expected a divergent log");
  let restart bytes =
    write_file path bytes;
    let fresh, answer = adopt diverged in
    check string "change since the stop" "done" (act_text answer);
    (match Store.tail (open_store fresh) with
     | Started s ->
       check bool "restart at the beginning, no unit passed" true
         (s.turn_log_offset = 0 && s.turn_log = turn_log && s.covered = mark 0 && s.snapshot = observed)
     | Committed _ -> fail "a missing position must not be guessed");
    let now = file_bytes path in
    check bool "damaged bytes survive" true (String.starts_with ~prefix:bytes now);
    let restarted = booted place ~lane:(declared [fast]) ~at:207. in
    check int "the first turn is read again" q.reach.line (question place restarted).reach.line;
    check string "normal boot adds no line" now (file_bytes path)
  in
  restart damaged;
  restart ""
;;

let test_adopt_needs_recovery_after_failed_confirmation () =
  let place, stopped, _, other = diverged () in
  let path = log_path place in
  let before = file_bytes path in
  let alias = path ^ ".other" in
  Unix.link path alias;
  let adopt value =
    Machine.adopt place value ~at:400.0 ~by:"operator-1" ~observed:(Digest.digest_of_bytes other)
  in
  let uncertain, answer = Fun.protect ~finally:(fun () -> Sys.remove alias) (fun () -> adopt stopped) in
  check string "binding failure" "the store is stopped: store unwritable" (act_text answer);
  let same, answer = adopt uncertain in
  check string "cannot bypass recovery" "the store is stopped: store unwritable" (act_text answer);
  check string "neither request appended" before (file_bytes path);
  let recovered, _ = Machine.resume place same ~at:402.0 ~boot:(fun () -> Machine.boot place ~at:402.0) in
  let _, answer = adopt recovered in
  check string "confirmed previous tail still needs adoption" "done" (act_text answer)
;;

let test_adopt_is_not_the_way_out_of_every_stop () =
  let place, (_ : Machine.t) = holding_port () in
  Sys.remove (snapshot_path place);
  let stopped = booted place ~at:300.0 in
  check string "a store without its snapshot" "stopped: memory unreadable" (state_text stopped);
  let same, answer =
    Machine.adopt place stopped ~at:400.0 ~by:"operator-1"
      ~observed:(Digest.digest_of_bytes "anything")
  in
  check string "is not adopted" "the store is stopped: memory unreadable" (act_text answer);
  check string "and stays stopped" (state_text stopped) (state_text same)
;;

let test_restart_on_another_turn_log () =
  let place, asking = asking_place () in
  let same, answer = restart place asking ~observed:turn_log in
  check string "the file reading stands in" "not replaced" (act_text answer);
  check string "changes nothing" (state_text asking) (state_text same);
  replace_turn_log place ~id:other_log ~until:32;
  let same, answer = restart place asking ~observed:turn_log in
  check string "an id the file does not name" "not replaced" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:asking ~after:same));
  let restarted, answer = restart place asking ~observed:other_log in
  check string "the id the file names" "done" (act_text answer);
  check string "asks again" "asking #2, holding: " (state_text restarted);
  check string "in place of the ask that was out" "cancel, then start #2"
    (fiber_text (Machine.fiber_change ~before:asking ~after:restarted));
  let line = last_commit restarted in
  check string "the line says what was passed" "skip: turn log a to b" (cause_text line.cause);
  check bool "names the new file" true (Turn_log.Log_id.equal line.turn_log other_log);
  check int "from its first line" 0 line.turn_log_offset;
  let (_ : Machine.t) =
    step "the answer about the new file's turn" place restarted
      (ended restarted 2 (answered (question place restarted) [ Add (stated owner) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  let stopped_place = new_place () in
  let (_ : Machine.t), answer =
    restart stopped_place (booted stopped_place ~at:100.0) ~observed:other_log
  in
  check string "a stopped store" "the store is stopped: store unwritable" (act_text answer)
;;

let test_restart_after_a_repair () =
  let place, asking = asking_place () in
  let idle =
    step "the answer" place asking
      (ended asking 1 (answered (question place asking) []))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let path = turns_path place in
  let original = file_bytes path in
  let cursor = Store.tail (open_store idle) in
  let log = file_bytes (log_path place) in
  let probe () =
    match Unread.interruption ~turns_path:path cursor with
    | Ok report -> report
    | Error _ -> fail "the cursor was lost"
  in
  let restore report observed expected =
    write_file path original;
    (match Unread.restart report ~observed with
     | Error refusal -> check bool "the stale diagnosis is refused" true (refusal = expected)
     | Ok _ -> fail "recording a hole after a repair duplicates reading");
    let _, answer = restart place idle ~observed:turn_log in
    check string "the restored position is healthy" "not replaced" (act_text answer);
    check string "no line appended" log (file_bytes (log_path place))
  in
  replace_turn_log place ~id:other_log;
  restore (probe ()) other_log No_restart;
  replace_turn_log place ~id:turn_log;
  restore (probe ()) turn_log Unavailable;
  write_file path (String.sub original 0 (String.length original - 1) ^ " ");
  restore (probe ()) turn_log No_restart
;;

(* A copy restored from before the turn: the same id, and the offset
   reading stands at is past its end. *)
let test_restart_where_the_position_is_lost () =
  let place, asking = asking_place () in
  let idle =
    step "the answer" place asking
      (ended asking 1 (answered (question place asking) [ Add (stated owner) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  let offset = (last_commit idle).turn_log_offset in
  replace_turn_log place ~id:turn_log;
  let restarted, answer = restart place idle ~observed:turn_log in
  check string "the same id" "done" (act_text answer);
  check string "the line says where reading stood"
    (Printf.sprintf "skip: offset %d of a file of %d bytes" offset (length place))
    (cause_text (last_commit restarted).cause);
  check string "keeps Memory and finds nothing unread" ("idle, holding: " ^ owner)
    (state_text restarted)
;;

(* Equal offsets mean different things at EOF. A whole unit ends there,
   but a partly read unit must still have a complete line there. *)
let test_restart_cut_inside_a_unit () =
  let place, asking = asking_place () in
  let asked = question place asking in
  let line = asked.reach.line in
  let reach : Read_result.reach =
    { line
    ; within = Item { store = Chat; at = 0 }
    ; covered = mark 0
    ; turn_log_offset = line
    ; conversation = Goes_on
    }
  in
  let reading =
    step "only the first item" place asking
      (ended asking 1 (answered { asked with reach } []))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  let tail = last_commit reading in
  let read tail = Unread.read ~turns_path:(turns_path place) ~until:To_end (Log.Committed tail) in
  (match read tail with
   | Ok { spans = [ { resume = Some { store = Chat; at = 0 }; _ } ]; _ } -> ()
   | _ -> fail "the retained line must resume after its item");
  Unix.truncate (turns_path place) line;
  let result = read tail in
  check bool "a partial read at the restored EOF is still unread" true (Unread.has_unread result);
  (match result with
   | Error (Fault (Position_lost { offset; length })) ->
     check (pair int int) "the exact cut" (line, line) (offset, length)
   | _ -> fail "the unit that must still be present has disappeared");
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (turns_path place)
    (fun channel -> Out_channel.output_string channel "partial");
  (match read tail with
   | Error (Fault (Position_lost { offset; length })) ->
     check (pair int int) "lost at the same boundary, locked length includes trailing bytes"
       (line, line + 7) (offset, length)
   | _ -> fail "a fragment is still not a complete unit");
  let restarted, answer = restart place reading ~observed:turn_log in
  check string "the lost unit is restartable" "done" (act_text answer);
  check string "records the observed length"
    (Printf.sprintf "skip: offset %d of a file of %d bytes" line (line + 7))
    (cause_text (last_commit restarted).cause)
;;

(* §9.2: a restart whose line does not reach the disk is refused, and the
   store stops as for any commit that appends no line. *)
let test_restart_that_appends_no_line () =
  let place, asking = asking_place () in
  replace_turn_log place ~id:other_log ~until:32;
  let named = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
  let other = other_snapshot () in
  write_file (snapshot_path place) other;
  let stop : Store.stop =
    Log_diverged { expected = named; observed = Digest.digest_of_bytes other }
  in
  let log = file_bytes (log_path place) in
  let stopped, answer = restart place asking ~observed:other_log in
  check string "is refused as the store stops" ("the store is stopped: " ^ stop_text stop)
    (act_text answer);
  check string "stops the store" ("stopped: " ^ stop_text stop) (state_text stopped);
  check string "appends no line" log (file_bytes (log_path place))
;;

(* §7.6 「비움」 and §7.4: an accepted restart forgets the refused widths and
   the head item's size facts. *)
let test_restart_forgets_widths_and_size_facts () =
  let place, value = asking_place () in
  let wider = { (question place value) with offered = { units = 4; head_items = 2 } } in
  let narrowed =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question = wider; slots = sized Input_too_large }))
  in
  check string "a refusal of four units narrows" "2 units" (asked_text narrowed);
  check string "and is how the last ask ended" "lane, wider, none silent" (last_read_text narrowed);
  replace_turn_log place ~id:other_log ~until:32;
  let restarted, answer = restart place narrowed ~observed:other_log in
  check string "the restart" "done" (act_text answer);
  check string "reads from the first part again" (first_part ()) (asked_text restarted);
  check string "and forgets how the last ask ended" "none" (last_read_text restarted);
  let place, value = asking_place () in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question = question place value; slots = sized Input_too_large }))
  in
  check int "the item's fact is held" 1 (facts_held alone With_memory);
  replace_turn_log place ~id:other_log ~until:32;
  let restarted, answer = restart place alone ~observed:other_log in
  check string "the restart at the bottom" "done" (act_text answer);
  check int "holds no fact" 0 (facts_held restarted With_memory + facts_held restarted Alone);
  check string "and reads the first part" (first_part ()) (asked_text restarted)
;;

(* A file that cannot be read now says nothing of the condition: the act is
   refused for that, and the ask that is out goes on. *)
let test_restart_on_an_unread_turn_log () =
  let place, asking = asking_place () in
  Sys.remove (turns_path place);
  Unix.mkdir (turns_path place) 0o700;
  let same, answer = restart place asking ~observed:other_log in
  check string "is refused as unread" "turn log unread" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:asking ~after:same))
;;

(* {1 Passing a line (§12.4)} *)

(* A line no reader decodes, written where the turn log ends. Gives the
   offset it starts at. *)
let bad_row = "not json"

let write_bad_line place =
  let offset = length place in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (turns_path place)
    (fun channel -> Out_channel.output_string channel (bad_row ^ "\n"));
  offset
;;

let skip_line place value ~offset = Machine.skip_line place value ~at:400.0 ~offset

let test_recheck_line () =
  let module Q = Masc.Librarian_question_units in
  let exercise change expected =
    let place = started_place () in
    let bad = write_bad_line place in
    let after = length place in
    close_turn place ~from:0 ~until:32;
    let before = length place in
    let cursor = Store.tail (open_store (booted ~lane:(declared [ fast ]) place ~at:100.0)) in
    let path = turns_path place in
    let line =
      match Q.probe_line ~turns_path:path ~offset:bad cursor with
      | Ok line -> line
      | Error _ -> fail "no evidence for the faulted line"
    in
    change place path bad after;
    let outcome =
      match Q.confirm_line line with
      | Error Wrong_line -> "changed"
      | Error Read_failed -> "unavailable"
      | Error Writer_blocked -> "blocked"
      | Ok (Line_unreadable { offset; sha }, reach) ->
        check int "same start" bad offset;
        check int "same end" after reach.turn_log_offset;
        check string "same bytes" (hex (Digest.digest_of_bytes bad_row)) (hex sha);
        check bool "append only" true (before < length place);
        "confirmed"
      | Ok _ -> fail "unexpected hole"
    in
    check string "recheck" expected outcome
  in
  exercise (fun _ path bad _ -> Unix.truncate path bad) "changed";
  exercise (fun _ path _ after -> Unix.truncate path after) "changed";
  exercise
    (fun _ path bad _ ->
       Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun oc ->
           Out_channel.seek oc (Int64.of_int bad);
           Out_channel.output_string oc "new json"))
    "changed";
  exercise
    (fun place _ bad _ ->
       replace_turn_log place ~id:other_log;
       check int "same coordinate" bad (write_bad_line place);
       close_turn place ~from:0 ~until:32)
    "changed";
  exercise (fun _ path _ _ -> Sys.remove path; Unix.mkdir path 0o700) "unavailable";
  exercise (fun place _ _ _ -> close_turn place ~from:32 ~until:64) "confirmed"
;;

let test_fragment_cannot_shield_a_bad_line () =
  let module Q = Masc.Librarian_question_units in
  let place = started_place () in
  let bad = write_bad_line place in
  let second = write_bad_line place in
  let path = turns_path place in
  let cursor = Store.tail (open_store (booted ~lane:(declared [ fast ]) place ~at:100.0)) in
  let probe () = Q.probe_line ~turns_path:path ~offset:bad cursor in
  let line =
    match probe () with
    | Ok line -> line
    | Error _ -> fail "the second bad row stopped the writer first"
  in
  check bool "the first row could be passed" true (Result.is_ok (Q.confirm_line line));
  Unix.truncate path (second + String.length bad_row);
  (match probe () with
   | Error Writer_blocked -> ()
   | Ok _ | Error _ -> fail "only a fragment follows, so the writer stops on the first row");
  match Q.confirm_line line with
  | Error Wrong_line -> ()
  | Ok _ | Error _ -> fail "the original tail decision has become invalid"
;;

(* The line stands where a turn's [Opened] would be, and the turn's [Closed]
   names it. Reading stops on the line. The act passes it by its offset, and
   the turn is asked about without what the line said. *)
let test_skip_line_passes_the_line_reading_stops_on () =
  let place = started_place () in
  let bad = write_bad_line place in
  let (_ : int) =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn = bad; at = 102.0; outcome = Completed; after = mark 64; unattributed = []; own = [] })
  in
  let asking = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let resting =
    step "the ask that met the line" place asking
      (ended asking 1 (Input_fault (Line_unreadable { offset = bad })))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let same, answer = skip_line place resting ~offset:(bad + 1) in
  check string "an offset that is not the line's" "not the faulted line" (act_text answer);
  check string "leaves how the last ask ended"
    (Printf.sprintf "input fault: line at %d" bad)
    (last_read_text same);
  let passed, answer = skip_line place resting ~offset:bad in
  check string "the line's offset" "done" (act_text answer);
  check string "asks about the turn the line opened" "asking #2, holding: " (state_text passed);
  check string "and forgets how the last ask ended" "none" (last_read_text passed);
  let line = last_commit passed in
  check string "the line says which line was passed"
    (Printf.sprintf "skip: the line at %d, %s" bad (hex (Digest.digest_of_bytes bad_row)))
    (cause_text line.cause);
  check int "reading goes on just past it" (bad + String.length bad_row + 1) line.turn_log_offset;
  (match Unread.read ~turns_path:(turns_path place) ~until:To_end (Log.Committed line) with
   | Ok { spans = [ { source = Turn { opened = Opened_passed; unattributed; own; _ }; _ } ]; _ } ->
     check int "without the opening all chat is unattributed" 64 unattributed.chat.until;
     check int "the turn cannot claim chat" own.chat.until own.chat.from
   | _ -> fail "the passed opening was not replayed");
  let same, answer = skip_line place passed ~offset:bad in
  check string "a line reading stands past" "not the faulted line" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:passed ~after:same))
;;

(* A hole after the opening might have been a reset. Keep the metadata,
   suppress the split for both ranges and slices, including on replay. *)
let test_passed_gap_invalidates_the_baseline () =
  let place = started_place () in
  let turn =
    append place ~at_end:(length place)
      (Turn_log.Opened
         { at = 101.0
         ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7
         ; runtime = "glm-main"; task = No_task; stimuli = []; baseline = mark 32
         })
  in
  let bad = write_bad_line place in
  let own : Turn_log.slice = { bundle = Digest.digest_of_bytes "own"; skip = 0; take = 1 } in
  let prior = { own with bundle = Digest.digest_of_bytes "prior" } in
  let closed =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn; at = 102.0; outcome = Completed; after = mark 64
         ; unattributed = [ prior ]; own = [ own ] })
  in
  let asking = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let passed, answer = skip_line place asking ~offset:bad in
  check string "passed only the gap" "done" (act_text answer);
  let tail = Store.tail (open_store passed) in
  match Unread.read ~turns_path:(turns_path place) ~until:To_end tail with
  | Ok { spans =
           [ { line; source = Turn { opened = Opened_read opened; unattributed; own = claimed; _ }; _ } ]
       ; stop = Log_end; _ } ->
    check int "only the closed row" closed line;
    check string "the opening is known" "glm-main" opened.runtime;
    check int "all chat is unattributed" 64 unattributed.chat.until;
    check int "the turn claims no chat" claimed.chat.until claimed.chat.from;
    (match unattributed.record, claimed.record with
     | Every_record { slices; _ }, Official_files _ ->
       check bool "each original slice once in order" true (slices = [ prior; own ])
     | _ -> fail "the baseline must not divide checkpoint content")
  | _ -> fail "the closed unit must survive the hole"
;;

(* The line is the last one, so the read of the tail that every append of
   the turn log starts with fails on it and the log grows no more. The act
   does not pass it: the writer keeps how the last ask ended, and E3 stays
   on. An [Opened] after the line does not tell that read where the next
   unit starts, so the read still meets the line. Once the turn's [Closed]
   is there the read ends before the line, and the line is passed. *)
let test_skip_line_does_not_pass_the_line_the_turn_log_stops_on () =
  let place = started_place () in
  let bad = write_bad_line place in
  let asking = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let resting =
    step "the ask that met the line" place asking
      (ended asking 1 (Input_fault (Line_unreadable { offset = bad })))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let same, answer = skip_line place resting ~offset:bad in
  check string "the last line" "the turn log is stopped on the line" (act_text answer);
  check string "leaves the writer resting" "resting, holding: " (state_text same);
  check string "with how the last ask ended"
    (Printf.sprintf "input fault: line at %d" bad)
    (last_read_text same);
  check (list string) "and its alarm on" [ "E3" ] (alarms_of same);
  let turn =
    append place ~at_end:(length place)
      (Turn_log.Opened
         { at = 101.0
         ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7
         ; runtime = "glm-main"
         ; task = No_task
         ; stimuli = []
         ; baseline = mark 0
         })
  in
  let (_ : Machine.t), answer = skip_line place same ~offset:bad in
  check string "with a turn opened after it" "the turn log is stopped on the line"
    (act_text answer);
  let (_ : int) =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn; at = 102.0; outcome = Completed; after = mark 64; unattributed = []; own = [] })
  in
  let passed, answer = skip_line place same ~offset:bad in
  check string "with that turn closed after it" "done" (act_text answer);
  check string "the fault is forgotten" "none" (last_read_text passed);
  check (list string) "the next head carries no stale line error" [ "W1" ] (alarms_of passed)
;;

(* The act passes nothing but the line reading stops on now: not a line
   behind a unit with items, not a line of another turn log, and nothing of
   a file that cannot be read or under a store that is stopped. *)
let test_skip_line_passes_no_other_line () =
  let place, asking = asking_place () in
  let bad = write_bad_line place in
  let same, answer = skip_line place asking ~offset:bad in
  check string "a unit with items comes first" "not the faulted line" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:asking ~after:same));
  replace_turn_log place ~id:other_log;
  let bad = write_bad_line place in
  let (_ : Machine.t), answer = skip_line place asking ~offset:bad in
  check string "another turn log is restarted, not passed" "not the faulted line"
    (act_text answer);
  Sys.remove (turns_path place);
  Unix.mkdir (turns_path place) 0o700;
  let (_ : Machine.t), answer = skip_line place asking ~offset:bad in
  check string "a file that cannot be read now" "turn log unread" (act_text answer);
  let stopped_place = new_place () in
  let (_ : Machine.t), answer =
    skip_line stopped_place (booted stopped_place ~at:100.0) ~offset:0
  in
  check string "a stopped store" "the store is stopped: store unwritable" (act_text answer)
;;

let suites =
  [ ( "write"
    , [ test_case "when idle" `Quick test_write_when_idle
      ; test_case "while asking" `Quick test_write_while_asking
      ; test_case "read refuses archive but commits the revision across restart" `Quick
          test_read_keeps_revision_when_archive_is_refused
      ; test_case "repeated removals during one ask" `Quick test_removed_and_restored_while_asking
      ; test_case "when stopped" `Quick test_write_when_stopped
      ; test_case "an attempted append is distinct from a stopped store" `Quick
            test_append_failure_is_distinct_from_a_stopped_store
      ] )
  ; ( "operator"
    , [ test_case "resume" `Quick test_resume
      ; test_case "resume keeps the lane and the last number" `Quick
            test_resume_keeps_the_lane_and_the_last_number
      ; test_case "adopt after confirmation fails" `Quick
            test_adopt_needs_recovery_after_failed_confirmation
      ; test_case "adopt" `Quick test_adopt
      ; test_case "repaired, damaged or lost after stop" `Quick test_adopt_observes_the_tail_again
      ; test_case "adopt is not the way out of every stop" `Quick
            test_adopt_is_not_the_way_out_of_every_stop
      ; test_case "a repair before restart" `Quick test_restart_after_a_repair
      ; test_case "restart on another turn log" `Quick test_restart_on_another_turn_log
      ; test_case "restart where the position is lost" `Quick
            test_restart_where_the_position_is_lost
      ; test_case "restart when a partial unit is cut exactly at its first byte" `Quick
            test_restart_cut_inside_a_unit
      ; test_case "a restart that appends no line" `Quick test_restart_that_appends_no_line
      ; test_case "a restart forgets widths and size facts" `Quick
            test_restart_forgets_widths_and_size_facts
      ; test_case "a restart on an unread turn log" `Quick test_restart_on_an_unread_turn_log
      ; test_case "a skip of the line reading stops on" `Quick
            test_skip_line_passes_the_line_reading_stops_on
      ; test_case "a passed gap invalidates the baseline but retains the opened metadata"
            `Quick test_passed_gap_invalidates_the_baseline
      ; test_case "a skip of the line the turn log stops on" `Quick
            test_skip_line_does_not_pass_the_line_the_turn_log_stops_on
      ; test_case "a changed line cannot be passed" `Quick test_recheck_line
      ; test_case "a fragment cannot shield a bad line" `Quick
            test_fragment_cannot_shield_a_bad_line
      ; test_case "a skip of any other line" `Quick test_skip_line_passes_no_other_line
      ] )
  ]
