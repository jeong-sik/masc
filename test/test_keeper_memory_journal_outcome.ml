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

let test_published_after_scan h =
  (* No empty opening. The scan ends after [second]. A writer publishes
     [third] before our snapshot read, so a fresh tail can attest to the cut. *)
  let race next expected =
    replace h.snapshot (bytes h.two);
    write_log h.journal [Committed h.second];
    let after_scan () =
      write_log h.journal [Committed h.second; Committed next];
      replace h.snapshot (bytes h.touched)
    in
    expect ~after_scan "only a linked successor can close the scanned suffix" h expected
  in
  race h.third [2];
  race { h.third with basis = h.first.after } [];
  race { h.third with seq = h.third.seq + 1 } [];
  race { h.third with after = h.first.after } [];
  let cause = Log.Adopt { by = "operator"; observed = h.third.after } in
  race { h.third with cause; effects = Masc.Librarian_effects.empty } []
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
      ; case "same revision" test_same_revision
      ; case "snapshot ahead" test_newer
      ; case "snapshot links" test_link
      ; case "revision links" test_revision
      ; case "started" test_started
      ]
    ]
;;
