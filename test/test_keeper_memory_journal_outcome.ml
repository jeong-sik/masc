(** Read the same on-disk snapshots and commit log as the memory health row. *)
open Alcotest
module Current = Masc.Keeper_memory_os_current
module Direct = Masc.Librarian_direct
module Journal = Masc.Librarian_log_store
module Log = Masc.Librarian_log
module Outcome = Masc.Keeper_memory_journal_outcome
module Store = Masc.Librarian_store
module Turn = Masc.Keeper_turn_log
module Turns = Masc.Keeper_turn_log_store
module Types = Masc.Keeper_memory_os_types

let keeper_id = "hourly"
let bytes = Masc.Keeper_memory_os_snapshot_codec.snapshot_bytes
let replace path content =
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)
;;

let write_log path lines =
  let encode line = Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json line) ^ "\n" in
  replace path (String.concat "" (List.map encode lines))
;;

let commit store at claim =
  let write = Direct.Remember
      { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript } in
  let by = Masc.Librarian_effects.Keeper and trace = "clock" in
  let effects =
    match Direct.plan ~by ~at ~trace_id:trace (Store.memory store).facts write with
    | Writes plan -> plan.effects
    | Already_held | Already_done | Already_absent | Refused _ -> fail "direct plan"
  in
  match Store.commit_direct store ~at ~by ~trace write effects with
  | Committed { store; line } -> store, line
  | Recovery_required _ | Stopped _ | Not_a_snapshot _ -> fail "direct commit"
;;

type history =
  { keepers_dir : string
  ; snapshot : string
  ; journal : string
  ; start : Log.line
  ; first : Log.commit
  ; second : Log.commit
  ; third : Log.commit
  ; one : Current.t
  ; two : Current.t
  ; touched : Current.t
  }

let with_history f () =
  let keepers_dir = Filename.temp_dir "keeper-hours" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree keepers_dir) @@ fun () ->
  let snapshot = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let journal = Journal.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let path = Turns.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let mark : Turn.mark =
    { trace = "clock"; closed_messages = 0; session = ""; history_bytes = 0
    ; internal_bytes = 0; chat_bytes = 0; external_rows = 0 }
  in
  let id = Turn.Log_id.fresh () in
  let () =
    match Turns.append ~path ~at_end:0 (Turn.Log_started { id; at = 50.; mark }, []) with
    | Ok _ -> ()
    | Error _ -> fail "turn log"
  in
  let store =
    match Store.boot ~memory_dir:keepers_dir ~turns_dir:keepers_dir ~keeper_id ~at:100. with
    | Ok s -> s
    | Error _ -> fail "empty journal"
  in
  let start = Store.tail store in
  let a, first = commit store 3700. "first observation" in
  let b, second = commit a 7300. "second observation" in
  let c, third = commit b 10900. "second observation" in
  f { keepers_dir; snapshot; journal; start; first; second; third
    ; one = Store.memory a; two = Store.memory b; touched = Store.memory c }
;;

let expect ?(after_scan = Fun.id) name h expected =
  let result = Outcome.For_testing.read ~after_scan ~keepers_dir:h.keepers_dir ~keeper_id in
  check bool "all input rows decoded" true
    (Option.is_none result.skipped_rows && Option.is_none result.read_error);
  check (list int) name expected
    (List.map (fun (point : Outcome.facts_at_hour) -> point.facts) result.facts_by_hour)
;;

let test_advancing h =
  expect "ordinary writes and a reobservation" h [1; 2; 2];
  replace h.snapshot (bytes h.two);
  expect "log reached disk first" h [1; 2; 2];
  replace h.snapshot (bytes h.two ^ " ");
  expect "replay needs the exact base" h [];
  replace h.snapshot (bytes h.touched);
  write_log h.journal [h.start; Committed h.first; Committed h.second];
  expect "snapshot advanced between reads" h [1; 2]
;;

let test_divergent_replay h =
  replace h.snapshot (bytes h.one);
  let corrupt = { h.second with after = h.third.after } in
  write_log h.journal [h.start; Committed h.first; Committed corrupt];
  (match Store.boot ~memory_dir:h.keepers_dir ~turns_dir:h.keepers_dir ~keeper_id ~at:15000. with
   | Error (Log_diverged _) -> ()
   | Ok _ | Error _ -> fail "the writer must reject the reconstructed bytes");
  expect "a good base cannot attest to different output bytes" h [];
  check string "the reader did not publish a snapshot" (bytes h.one)
    (Fs_compat.load_file h.snapshot)
;;

let race h prior commit next image expected =
  (* No empty opening. A writer publishes a new image after the scan. *)
  replace h.snapshot (bytes prior);
  write_log h.journal [Committed commit];
  let after_scan () =
    write_log h.journal [Committed commit; Committed next];
    replace h.snapshot (bytes image)
  in
  expect ~after_scan "only a linked successor can close the scanned suffix" h expected
;;

let test_published_after_scan h =
  race h h.one h.first h.second h.two [1];
  let publish next = race h h.two h.second next h.touched in
  publish h.third [2];
  publish { h.third with basis = h.first.after } [];
  publish { h.third with seq = h.third.seq + 1 } [];
  publish { h.third with after = h.first.after } [];
  let cause = Log.Adopt { by = "operator"; observed = h.third.after } in
  publish { h.third with cause; effects = Masc.Librarian_effects.empty } []
;;

let absent =
  Types.observed ~claim:"never written" ~category:Constraint ~now:3700.
    ~origin:{ kind = Authored; trace_id = "clock" }
;;

let test_wrong_addition h =
  let second = { h.second with effects = { h.second.effects with added = [absent] } } in
  write_log h.journal [h.start; Committed h.first; Committed second; Committed h.third];
  expect "counts cannot cross an addition absent from the resulting inventory" h [2; 2];
  race h h.one h.first second h.two []
;;

let test_contradictory_successor h =
  let second = { h.second with effects = { h.second.effects with added = h.first.effects.added } } in
  (* Either ID is present in the new file. Only the change tells us
     which ID was actually added by the second write. *)
  race h h.one h.first second h.two []
;;

let test_older_contradiction h =
  let write () =
    let store =
      match Store.boot ~memory_dir:h.keepers_dir ~turns_dir:h.keepers_dir ~keeper_id ~at:12000. with
      | Ok s -> s
      | Error _ -> fail "reopen after the touch"
    in
    snd (commit store 14500. "third observation")
  in
  let fourth = write () in
  expect "all four writes" h [1; 2; 2; 3];
  (* Both rows now say B was new. Undoing the later one appears to
     leave one fact after the earlier one. The next undo contradicts it. *)
  let third = { h.third with effects = h.second.effects } in
  let suffix = [Log.Committed h.first; Committed h.second; Committed third; Committed fourth] in
  write_log h.journal (h.start :: suffix);
  expect "keep only counts independently witnessed by the final rewrite" h [2; 3];
  write_log h.journal suffix;
  expect "an imported segment also discards the speculative balance" h [2; 3]
;;

let test_observed_before_replay h =
  let id = Types.memory_id (List.hd h.second.effects.added) in
  let old = { h.second with effects = { Masc.Librarian_effects.empty with touched = [id] } } in
  write_log h.journal [Committed h.first; Committed old; Committed h.third];
  replace h.snapshot (bytes h.two);
  expect "replay preserves the preceding snapshot's change as evidence" h [2; 2]
;;

let test_rewrite_time h =
  let wrong = { h.third with at = 3750. } in
  write_log h.journal [h.start; Committed h.first; Committed h.second; Committed wrong];
  expect "a misplaced rewrite cannot displace a real hour" h [1; 2]
;;

let answering =
  let module Q = Masc.Librarian_question_id in
  let half c = String.make Q.half_length c in
  let question = Option.get (Q.of_halves ~front:(half 'a') ~back:(half 'b')) in
  Log.Make_room { question; slot = "journal"; trace = "clock" }
;;

let test_stable_tail h =
  let same = { h.third with seq = 4; at = 14500.; basis = h.third.after
              ; effects = Masc.Librarian_effects.empty; cause = answering } in
  let history third =
    write_log h.journal
      [h.start; Committed h.first; Committed h.second; Committed third; Committed same]
  in
  history h.third;
  expect "a stable answer has its own clock and no new image" h [1; 2; 2; 2];
  history { h.third with at = 3750. };
  expect "the stable tail leaves the image for its rewrite" h [1; 2; 2]
;;

let test_repeated_touch h =
  let store =
    match Store.boot ~memory_dir:h.keepers_dir ~turns_dir:h.keepers_dir ~keeper_id ~at:12000. with
    | Ok s -> s
    | Error _ -> fail "reopen before reobservation"
  in
  let again, _ = commit store 10900. "second observation" in
  expect "an unchanged last_seen supports a touch" h [1; 2; 2];
  let _, _ = commit again 7400. "second observation" in
  expect "a clock correction cannot make a valid touch impossible" h [1; 2; 2]
;;

let test_touch_identity h =
  let id = Types.memory_id (List.hd h.first.effects.added) in
  let wrong = { h.third with cause = answering; effects = { h.third.effects with touched = [id] } } in
  write_log h.journal [h.start; Committed h.first; Committed h.second; Committed wrong];
  expect "a held ID cannot stand in for the changed payload" h [2]
;;

let test_repeated_id h =
  let second = { h.second with effects = { h.second.effects with added = h.first.effects.added } } in
  write_log h.journal [h.start; Committed h.first; Committed second];
  Sys.remove h.snapshot;
  expect "cannot count a repeated addition from zero" h []
;;

let test_phantom_removal h =
  let removed = [absent, Masc.Librarian_effects.Dropped { reason = "not in the prior image" }] in
  let third = { h.third with effects = { h.third.effects with removed } } in
  write_log h.journal [h.start; Committed h.first; Committed h.second; Committed third];
  expect "an inconsistent change cannot create an extra fact in earlier hours" h [2];
  replace h.snapshot (bytes h.two);
  expect "the prior file and rewritten count must agree" h [];
  Sys.remove h.snapshot;
  expect "an absent ID cannot be subtracted from the opening inventory" h []
;;

let test_phantom_touch h =
  let third = { h.third with effects =
    { h.third.effects with touched = [Types.memory_id absent] } } in
  write_log h.journal [h.start; Committed h.first; Committed h.second; Committed third];
  expect "a reobservation needs the original fact" h [2];
  Sys.remove h.snapshot;
  expect "an unattested touch is not a valid forward step" h []
;;

let test_same_revision h =
  let alien = { h.one with revision = h.touched.revision } in
  replace h.snapshot (bytes alien);
  expect "independent empty opening survives a different file" h [1; 2; 2];
  write_log h.journal [Committed h.second; Committed h.third];
  expect "matching revision alone cannot supply a count" h []
;;

let test_newer h =
  let alien = { h.one with revision = h.touched.revision + 1 } in
  replace h.snapshot (bytes alien);
  expect "a different file's retained count is unrelated" h [1; 2; 2];
  write_log h.journal [Committed h.third];
  expect "unconfirmed successor with no opening" h []
;;

let test_link h =
  let second = { h.second with basis = h.first.basis } in
  write_log h.journal [h.start; Committed h.first; Committed second; Committed h.third];
  expect "the exact snapshot supports only the suffix" h [2; 2];
  Sys.remove h.snapshot;
  expect "the digest gap invalidates the empty opening" h []
;;

let test_revision h =
  let second = { h.second with revision = h.third.revision } in
  write_log h.journal [h.start; Committed h.first; Committed second; Committed h.third];
  expect "a rewrite at the same revision breaks the segment" h [2]
;;

let test_started h =
  let bad = { h.first with basis = h.second.after } in
  write_log h.journal [h.start; Committed bad; Committed h.second; Committed h.third];
  Sys.remove h.snapshot;
  expect "started must name the actual first base" h []
;;

let () =
  let case name f = test_case name `Quick (with_history f) in
  run "Keeper memory journal outcome"
    [ "hourly",
      [ case "write order" test_advancing
      ; case "replay result" test_divergent_replay
      ; case "snapshot races a suffix" test_published_after_scan
      ; case "wrong addition" test_wrong_addition
      ; case "different successor delta" test_contradictory_successor
      ; case "repeated addition before a later rewrite" test_older_contradiction
      ; case "evidence before replay" test_observed_before_replay
      ; case "rewrite time" test_rewrite_time
      ; case "stable tail" test_stable_tail
      ; case "unchanged last_seen" test_repeated_touch
      ; case "wrong existing touch" test_touch_identity
      ; case "repeated ID" test_repeated_id
      ; case "phantom removal" test_phantom_removal
      ; case "phantom touch" test_phantom_touch
      ; case "same revision" test_same_revision
      ; case "snapshot ahead" test_newer
      ; case "snapshot links" test_link
      ; case "revision links" test_revision
      ; case "started" test_started
      ]
    ]
;;
