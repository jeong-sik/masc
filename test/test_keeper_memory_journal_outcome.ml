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

let commit_write store at write =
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

let commit store at claim =
  commit_write store at
    (Direct.Remember { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript })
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

let check_points name expected (result : Outcome.t) =
  check bool "all input rows decoded" true
    (Option.is_none result.skipped_rows && Option.is_none result.read_error);
  check (list int) name expected
    (List.map (fun (point : Outcome.facts_at_hour) -> point.facts) result.facts_by_hour)
;;

let expect name h expected =
  Outcome.read ~keepers_dir:h.keepers_dir ~keeper_id |> check_points name expected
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

let test_recent_retained h =
  let read limit = Outcome.recent_inline ~keepers_dir:h.keepers_dir ~keeper_id ~limit in
  let retained limit =
    match read limit with
    | Error detail -> fail detail
    | Ok rows ->
      List.map (function _, Ok (_, n) -> n | _, Error _ -> fail "undecodable commit") rows
  in
  let counts = list (option int) in
  check counts "empty page" [] (retained 0);
  check counts "reobservation retains both facts" [Some 1; Some 2] (retained 2);
  write_log h.journal [h.start; Committed h.first; Committed h.second];
  replace h.snapshot (bytes h.one);
  check counts "pending addition retains one earlier fact" [Some 1] (retained 1);
  check counts "same counts on the longer page" [Some 0; Some 1] (retained 2);
  check string "reading a pending commit does not publish it" (bytes h.one)
    (Fs_compat.load_file h.snapshot);
  replace h.snapshot (bytes h.one ^ " ");
  check counts "mismatched bytes leave the changes and no count" [None] (retained 1);
  let saved = Fs_compat.load_file h.journal in
  replace h.journal (saved ^ "{\n");
  check bool "a page with only an unreadable line needs no snapshot" true
    (match read 1 with Ok [_, Error _] -> true | Ok _ | Error _ -> false);
  replace h.journal saved;
  Sys.remove h.snapshot;
  check counts "missing snapshot counts rows before the page" [Some 1] (retained 1)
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
  let journal = Outcome.scan ~keepers_dir:h.keepers_dir ~keeper_id in
  write_log h.journal [Committed commit; Committed next];
  replace h.snapshot (bytes image);
  Outcome.finish journal
  |> check_points "only a linked successor can close the scanned suffix" expected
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

let test_wrong_direct h =
  let second = { h.second with cause = h.first.cause } in
  write_log h.journal [h.start; Committed h.first; Committed second; Committed h.third];
  expect "the direct claim must name the ID the change reports" h [2; 2];
  Sys.remove h.snapshot;
  expect "an unrelated direct claim cannot extend the empty opening" h []
;;

let reopen h =
  match Store.boot ~memory_dir:h.keepers_dir ~turns_dir:h.keepers_dir ~keeper_id ~at:12000. with
  | Ok s -> s
  | Error _ -> fail "reopen after the touch"
;;

let test_replace h =
  let first = Types.memory_id_of_claim "first observation" in
  let second = Types.memory_id_of_claim "second observation" in
  let supersede store at old claim =
    commit_write store at
      (Direct.Supersede { old; claim; category = Constraint; basis = Observed Transcript })
  in
  let existing, row = supersede (reopen h) 14500. first "second observation" in
  expect "replace with a fact that is already held" h [1; 2; 2; 1];
  let _, _ = supersede existing 18100. second "updated statement" in
  expect "replace with a new ID" h [1; 2; 2; 1; 1];
  let before = List.hd h.one.facts in
  let bad = { row with effects = { row.effects with removed = [before, Superseded_by first] } } in
  replace h.snapshot (bytes (Store.memory existing));
  write_log h.journal [h.start; Committed h.first; Committed h.second; Committed h.third; Committed bad];
  expect "a contradictory replacement target stops reconstruction" h [1]
;;

let test_support_loss h =
  let id = Types.memory_id_of_claim "first observation" in
  let derived = Direct.Remember
      { claim = "derived"; category = Lesson
      ; basis = Derived [{rule_id = "depends"; premise_ids = [id]}] } in
  let before, _ = commit_write (reopen h) 14500. derived in
  let after, row = commit_write before 18100. (Direct.Retract {id; reason = "withdrawn"}) in
  check int "explicit and dependent removals" 2 (List.length row.effects.removed);
  expect "support loss is accounted for once" h [1; 2; 2; 3; 1];
  let _, _ = commit_write after 21700.
      (Direct.Retract {id = Types.memory_id_of_claim "second observation"; reason = "withdrawn"}) in
  expect "confirmed empty has an explicit zero" h [1; 2; 2; 3; 1; 0]
;;

let answering =
  let module Q = Masc.Librarian_question_id in
  let half c = String.make Q.half_length c in
  let question = Option.get (Q.of_halves ~front:(half 'a') ~back:(half 'b')) in
  Log.Make_room { question; slot = "journal"; trace = "clock" }
;;

let test_fabricated_support_loss h =
  let base = Result.get_ok (Store.compact_log (reopen h) ~at:14500.) |> fst in
  let id = Types.memory_id_of_claim "first observation" in
  let after, removed = commit_write base 18100. (Direct.Retract {id; reason = "withdrawn"}) in
  let _, later = commit after 21700. "third observation" in
  expect "the checkpoint holds the two original facts" h [2; 1; 2];
  let ghost = absent, Masc.Librarian_effects.Support_lost {missing = [id]} in
  let wrong = { removed with effects =
    { removed.effects with removed = removed.effects.removed @ [ghost] } } in
  write_log h.journal [Store.tail base; Committed wrong; Committed later];
  expect "an observation cannot be invalidated by losing a premise" h [1; 2];
  write_log h.journal [Store.tail base; Committed { wrong with cause = answering }; Committed later];
  expect "answers cannot invalidate observations either" h [1; 2]
;;

let test_unfounded_cycle h =
  let base = Result.get_ok (Store.compact_log (reopen h) ~at:14500.) |> fst in
  let id = Types.memory_id_of_claim "first observation" in
  let after, removed = commit_write base 18100. (Direct.Retract {id; reason = "withdrawn"}) in
  let _, later = commit after 21700. "third observation" in
  let x, y = Types.memory_id absent, Types.memory_id_of_claim "another" in
  let lost claim premise_ids =
    let fact = { absent with claim; basis = Derived [{rule_id = "cycle"; premise_ids}] } in
    fact, Masc.Librarian_effects.Support_lost {missing = List.sort String.compare premise_ids}
  in
  let exercise forged =
    let effects = {removed.effects with removed = removed.effects.removed @ forged} in
    write_log h.journal [Store.tail base; Committed {removed with effects}; Committed later];
    expect "reconstructed IDs cannot justify their own loss" h [1; 2]
  in
  exercise [lost absent.claim [x]];
  exercise [lost absent.claim [x; id]];
  exercise [lost absent.claim [y]; lost "another" [x]]
;;

let add_derived store at claim rules =
  let derivation i premise_ids : Types.derivation =
    {rule_id = "alternative-" ^ string_of_int i; premise_ids} in
  let basis = Types.Derived (List.mapi derivation rules) in
  fst (commit_write store at (Direct.Remember {claim; category = Lesson; basis}))
;;

let test_rooted_cycle h =
  let id = Types.memory_id_of_claim "first observation" in
  let first = Types.memory_id_of_claim "rooted" and second = Types.memory_id_of_claim "child" in
  let d = add_derived (reopen h) 14500. "rooted" [[first]; [second]; [id]] in
  let e = add_derived d 18100. "child" [[first]] in
  let base = Result.get_ok (Store.compact_log e ~at:21700.) |> fst in
  let after, _ = commit_write base 25300. (Direct.Retract {id; reason = "gone"}) in
  let _, _ = commit after 28900. "later" in
  expect "an external observation grounded both facts" h [4; 1; 2]
;;

let test_transient_loss h =
  let root = Types.memory_id_of_claim "first observation" in
  let name = "a route" in
  let self = Types.memory_id_of_claim name in
  let store = add_derived (reopen h) 14500. name [[root]; [self]] in
  let first = Store.tail store in
  let after, row = commit_write store 18100. (Direct.Retract {id = root; reason = "gone"}) in
  let _, later = commit after 21700. "later" in
  let root_only = List.filter (fun (f, _) -> Types.memory_id f = root) row.effects.removed in
  let wrong = {row with effects = {row.effects with removed = root_only}} in
  let apply loss = write_log h.journal
      [h.start; Committed h.first; Committed h.second; Committed h.third;
       first; Committed loss; Committed later]
  in
  Sys.remove h.snapshot;
  apply row;
  expect "a forward check has the whole supported prefix" h [1; 2; 2; 3; 1; 2];
  apply wrong;
  expect "the surviving self-reference cannot replace a lost root" h []
;;

let test_withdrawn_payload h =
  let id = Types.memory_id_of_claim "second observation" in
  let after, row = commit_write (reopen h) 14500. (Direct.Retract {id; reason = "gone"}) in
  let _, later = commit after 18100. "later" in
  let prior, reason = List.hd row.effects.removed in
  let replay fact =
    let wrong = {row with effects = {row.effects with removed = [fact, reason]}} in
    write_log h.journal [h.start; Committed h.first; Committed h.second; Committed h.third;
                         Committed wrong; Committed later]
  in
  replay prior;
  expect "a touched fact can be withdrawn" h [1; 2; 2; 1; 2];
  replay {prior with last_seen = 10901.};
  expect "a touch cannot advance past its timestamp" h [1; 2];
  replay {prior with last_seen = 10899.};
  expect "a reobserved fact cannot forget the touch" h [1; 2];
  replay {prior with category = Lesson};
  expect "the same claim cannot silently switch categories" h [1; 2];
  Sys.remove h.snapshot;
  expect "forward replay checks the withdrawn body too" h []
;;

let test_shared_missing_premise h =
  let a = Types.memory_id_of_claim "first observation" in
  let b = Types.memory_id_of_claim "second observation" in
  let x = Types.memory_id absent in
  let before = add_derived (reopen h) 14500. "shared"
      [[a; x]; [a; b]] in
  let after, removed = commit_write before 18100.
      (Direct.Retract { id = a; reason = "withdrawn" }) in
  let expected = List.sort String.compare [a; x] in
  let snapshot = Store.memory after in
  (match snapshot.change.invalidated with
   | [{ fact; missing_premise_ids }] ->
     check string "the dependent conclusion" "shared" fact.claim;
     check (list string) "the snapshot counts the shared premise once" expected
       missing_premise_ids
   | _ -> fail "expected a single invalidation");
  let recorded =
    List.filter_map (function
        | _, Masc.Librarian_effects.Support_lost { missing } -> Some missing
        | _ -> None)
      removed.effects.removed in
  check (list (list string)) "the journal includes the earlier absence" [expected] recorded;
  expect "backward replay accepts the loss report" h [1; 2; 2; 3; 1];
  Sys.remove h.snapshot;
  expect "replay can recover the same counts without the image" h [1; 2; 2; 3; 1]
;;

let test_alternative_support h =
  let a = Types.memory_id_of_claim "first observation" in
  let b = Types.memory_id_of_claim "second observation" in
  let x = Types.memory_id absent in
  let d = add_derived (reopen h) 14500. "alternative" [[x]; [a; b]] in
  let e = add_derived d 18100. "chain" [[Types.memory_id_of_claim "alternative"]] in
  let base = Result.get_ok (Store.compact_log e ~at:21700.) |> fst in
  let after, removed = commit_write base 25300. (Direct.Retract {id = b; reason = "gone"}) in
  let _, added = commit after 28900. "later" in
  expect "two blocked alternatives and a dependent fact" h [4; 1; 2];
  let alter missing =
    let edit (fact, reason) =
      if String.equal fact.Types.claim "alternative" then
        fact, Masc.Librarian_effects.Support_lost {missing}
      else fact, reason
    in
    let rows = List.map edit removed.effects.removed in
    let replacement = { removed with effects = { removed.effects with removed = rows } } in
    write_log h.journal [Store.tail base; Committed replacement; Committed added]
  in
  alter (List.sort String.compare [x; b]);
  expect "an alternative may already have been absent before this write" h [4; 1; 2];
  List.iter (fun missing ->
      alter (List.sort String.compare missing);
      expect "the complete set of missing premises must match" h [1; 2])
    [ []; [x]; [b]; [x; b; a]; [x; b; b]; [x; b; Types.memory_id_of_claim "unrelated"] ]
;;

let test_older_contradiction h =
  let fourth = snd (commit (reopen h) 14500. "third observation") in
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

let test_rewrite_source h =
  let alter cause =
    write_log h.journal
      [h.start; Committed h.first; Committed h.second; Committed {h.third with cause}];
    expect "the recorded source must agree with the observed rewrite" h [2]
  in
  alter answering;
  match h.third.cause with
  | Log.Direct fields -> alter (Direct {fields with trace = " clock "})
  | _ -> fail "expected the recorded touch"
;;

let test_pre_touch_evidence h =
  let fact = List.hd h.second.effects.added in
  let earlier = {fact with last_seen = 7301.} in
  let wrong = {h.second with effects = {h.second.effects with added = [earlier]}} in
  write_log h.journal [h.start; Committed h.first; Committed wrong; Committed h.third];
  expect "the stored pre-touch time is exact" h [2; 2];
  let touch = {h.second with at = 7400.;
    effects = {h.second.effects with added = []; touched = [Types.memory_id fact]}} in
  write_log h.journal [Committed h.first; Committed touch; Committed h.third];
  expect "a previous touch cannot exceed the witnessed old value" h [2; 2]
;;

let test_same_time_touch h =
  let _, same = commit (reopen h) 10900. "second observation" in
  let changes earlier = write_log h.journal
    [h.start; Committed h.first; Committed h.second; Committed earlier; Committed same] in
  changes h.third;
  expect "an unchanged reobservation preserves the preceding fact" h [1; 2; 2];
  changes {h.third with at = 10799.};
  expect "an unchanged payload does not imply a looser prior bound" h [2; 2]
;;

let test_invalidated_after_image h =
  let id = Types.memory_id_of_claim "first observation" in
  let store = add_derived (reopen h) 14500. "dependent" [[id]] in
  let base = fst (Result.get_ok (Store.compact_log store ~at:18100.)) in
  let _, row = commit_write base 21700. (Direct.Retract {id; reason = "gone"}) in
  expect "the recorded invalidation matches the image" h [3; 1];
  let removed = List.map (fun (fact, _) ->
    fact, Masc.Librarian_effects.Dropped {reason = "gone"}) row.effects.removed in
  let wrong = {row with cause = answering; effects = {row.effects with removed}} in
  write_log h.journal [Store.tail base; Committed wrong];
  expect "an answer cannot drop the recorded support invalidation" h [1]
;;

let test_previous_removal h =
  let base = fst (Result.get_ok (Store.compact_log (reopen h) ~at:14500.)) in
  let id = Types.memory_id_of_claim "first observation" in
  let _, row = commit_write base 18100. (Direct.Retract {id; reason = "withdrawn"}) in
  expect "a supported earlier count" h [2; 1];
  let previous, why = List.hd row.effects.removed in
  let removed = [{previous with category = Lesson}, why] in
  let wrong = {row with effects = {row.effects with removed}} in
  write_log h.journal [Store.tail base; Committed wrong];
  expect "the snapshot also records the removed payload" h [1]
;;

let test_rewrite_time h =
  let wrong = { h.third with at = 3750. } in
  write_log h.journal [h.start; Committed h.first; Committed h.second; Committed wrong];
  expect "a misplaced rewrite cannot displace a real hour" h [1; 2]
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
  let again, _ = commit (reopen h) 10900. "second observation" in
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
      ; case "retained counts around pending publication" test_recent_retained
      ; case "replay result" test_divergent_replay
      ; case "snapshot races a suffix" test_published_after_scan
      ; case "wrong addition" test_wrong_addition
      ; case "different successor delta" test_contradictory_successor
      ; case "substitution and reobservation" test_replace
      ; case "support loss and zero" test_support_loss
      ; case "unfounded cycles" test_unfounded_cycle
      ; case "externally grounded cycles" test_rooted_cycle
      ; case "transient loss" test_transient_loss
      ; case "withdrawal after a touch" test_withdrawn_payload
      ; case "one missing premise shared by two rules" test_shared_missing_premise
      ; case "alternative and transitive support" test_alternative_support
      ; case "fabricated support loss" test_fabricated_support_loss
      ; case "wrong direct claim" test_wrong_direct
      ; case "repeated addition before a later rewrite" test_older_contradiction
      ; case "evidence before replay" test_observed_before_replay
      ; case "rewrite source" test_rewrite_source
      ; case "time before a touch" test_pre_touch_evidence
      ; case "untouched timestamp is exact" test_same_time_touch
      ; case "recorded invalidation" test_invalidated_after_image
      ; case "removed payload" test_previous_removal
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
