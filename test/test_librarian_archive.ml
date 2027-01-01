(* The facts that left a Keeper's Memory, read from its commit log
   (RFC librarian-call-only-proposes §11.5). The log of every case is written
   by the store itself, through the writes a Keeper makes. *)

open Alcotest
module Archive = Masc.Librarian_archive
module Machine = Masc.Librarian_machine
module Store = Masc.Librarian_store
module Log_store = Masc.Librarian_log_store
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store

let keeper_id = "keeper-a"

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 0
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

(* A place whose Keeper has a turn log and nothing else. *)
let started_place () : Machine.place =
  let place : Machine.place =
    { memory_dir = Filename.temp_dir "memory" ""
    ; turns_dir = Filename.temp_dir "turns" ""
    ; keeper_id
    }
  in
  match
    Turn_store.append
      ~path:(Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id)
      ~at_end:0
      (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
  with
  | Ok (_ : Turn_store.appended) -> place
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

let log_path (place : Machine.place) =
  Log_store.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id
;;

let memory (value : Machine.t) =
  match value.state with
  | Idle { store; seen_turns = (_ : Machine.turn_version option) } -> (Store.memory store).facts
  | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
    fail "the store of the fixture is not idle"
;;

(* A write that has to commit a line. *)
let write place state ~at w =
  match Machine.write place state ~at ~by:Effects.Keeper ~trace:"turn" w with
  | state, Written (_ : Masc.Librarian_log.commit) -> state
  | ( (_ : Machine.t)
    , (Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _ | Unavailable _)
    ) -> fail "the write of the fixture was not committed"
;;

let id_of_claim = Types.memory_id_of_claim
let transcript = Types.Observed Types.Transcript
let remember claim = Direct.Remember { claim; category = Types.Constraint; basis = transcript }
let port = "the port is 8935"
let owner = "the owner is the release team"
let new_owner = "the owner is the platform team"
let rests = "requests go to 8935"

let removal_text : Effects.removal -> string = function
  | Dropped { reason } -> "dropped: " ^ reason
  | Merged_into successor -> "merged into " ^ successor
  | Revised_into successor -> "revised into " ^ successor
  | Superseded_by successor -> "superseded by " ^ successor
  | Retracted { by = Keeper; reason } -> "retracted by the keeper: " ^ reason
  | Retracted { by = Operator operator; reason } -> "retracted by " ^ operator ^ ": " ^ reason
  | Support_lost { missing } -> "support lost: " ^ String.concat "," missing
  | Molted { reason } -> "molted: " ^ reason
;;

let archive_text place ~current =
  match Archive.read (log_path place) ~current with
  | Error error -> [ Masc.Private_jsonl_scan.error_to_string error ], 0
  | Ok { left; unreadable } ->
    ( List.map
        (fun (left : Archive.left) -> left.fact.claim ^ " -> " ^ removal_text left.removal)
        left
    , unreadable )
;;

(* Three facts, the third derived from the first. Then the first is
   retracted and the second superseded. *)
let after_two_removals place =
  let state =
    Machine.booted place ~at:100.0 ~lane:None ~last_ask:0 (Machine.boot place ~at:100.0)
  in
  let state = write place state ~at:201.0 (remember port) in
  let state = write place state ~at:202.0 (remember owner) in
  let state =
    write place state ~at:203.0
      (Direct.Remember
         { claim = rests
         ; category = Types.Lesson
         ; basis = Types.Derived [ { rule_id = "rule"; premise_ids = [ id_of_claim port ] } ]
         })
  in
  let state =
    write place state ~at:204.0 (Direct.Retract { id = id_of_claim port; reason = "the port moved" })
  in
  write place state ~at:205.0
    (Direct.Supersede
       { old = id_of_claim owner; claim = new_owner; category = Types.Constraint; basis = transcript })
;;

let all_three =
  [ port ^ " -> retracted by the keeper: the port moved"
  ; rests ^ " -> support lost: " ^ id_of_claim port
  ; owner ^ " -> superseded by " ^ id_of_claim new_owner
  ]
;;

let test_what_left_and_why () =
  let place = started_place () in
  check (pair (list string) int) "no log is no fact" ([], 0) (archive_text place ~current:[]);
  let state = after_two_removals place in
  check (pair (list string) int) "in the order they left, each with what removed it"
    (all_three, 0)
    (archive_text place ~current:(memory state));
  match Archive.read (log_path place) ~current:(memory state) with
  | Ok { left = first :: _; _ } ->
    check (float 0.0) "when the line that removed it was committed" 204.0 first.at;
    check bool "the fact as Memory held it" true (Float.equal first.fact.first_seen 201.0)
  | Ok { left = []; _ } | Error _ -> fail "the first fact that left is not there"
;;

let test_a_fact_added_again_is_not_left () =
  let place = started_place () in
  let state = after_two_removals place in
  let state = write place state ~at:206.0 (remember port) in
  check (pair (list string) int) "the port is held again"
    ( [ rests ^ " -> support lost: " ^ id_of_claim port
      ; owner ^ " -> superseded by " ^ id_of_claim new_owner
      ]
    , 0 )
    (archive_text place ~current:(memory state))
;;

(* A snapshot an operator adopted can hold a fact the log last saw leaving. *)
let test_a_fact_the_snapshot_holds_is_not_left () =
  let place = started_place () in
  let state = after_two_removals place in
  let adopted =
    match Archive.read (log_path place) ~current:[] with
    | Ok { left; _ } ->
      List.filter_map
        (fun (left : Archive.left) ->
           if String.equal left.fact.claim owner then Some left.fact else None)
        left
    | Error _ -> fail "the archive of the fixture was not read"
  in
  check int "the fixture found the fact" 1 (List.length adopted);
  check (pair (list string) int) "what Memory holds now has not left"
    ( [ port ^ " -> retracted by the keeper: the port moved"
      ; rests ^ " -> support lost: " ^ id_of_claim port
      ]
    , 0 )
    (archive_text place ~current:(memory state @ adopted))
;;

let test_lines_that_do_not_decode_are_counted () =
  let place = started_place () in
  let state = after_two_removals place in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (log_path place)
    (fun channel -> Out_channel.output_string channel "not json\n");
  check (pair (list string) int) "the rest is read, and the count says one line is not known"
    (all_three, 1)
    (archive_text place ~current:(memory state))
;;

let test_memory_diff_through_compaction () =
  let module Diff = Masc.Librarian_history_diff in
  let place = started_place () in
  let state = after_two_removals place in
  let current = memory state in
  let store = match state.state with
    | Idle { store; _ } -> store
    | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "fixture did not settle" in
  let revision = (Store.memory store).revision in
  let path = log_path place in
  let read () = match Archive.history path with
    | Ok h -> h | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e) in
  let project range = Diff.project ~range ~current ~revision (read ()) in
  let time = Diff.Time (200., 205.) in
  let before = project time in
  let links d = List.filter_map (function
    | (p : Diff.position), Diff.Updated u -> Some (p.seq, p.revision, p.at, Types.memory_id u.before,
                                                    Types.memory_id u.after, u.body_source)
    | _, (Diff.Removed _ | Diff.Added _ | Diff.Successor_unavailable) -> None) d.Diff.events in
  let clean_history = read () in
  let initial_links = links before in
  check int "live fixture has a direct replacement" 1 (List.length initial_links);
  let latest path =
    match Archive.read_with_journal path ~current with
    | Ok (_, journal) -> journal
    | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e)
  in
  let complete retained =
    let journal = latest path in
    journal.continuous &&
    match journal.live with
    | Some (past, line) ->
      past = Store.log_end retained && Store.same_line line (Store.tail retained)
    | None -> false
  in
  check bool "complete live journal" true (complete store);
  let raw = In_channel.with_open_bin path In_channel.input_all in
  let compacted = match Store.compact_log store ~at:206. with
    | Ok (updated, _) -> updated
    | Error _ -> fail "compact_log failed" in
  check bool "checkpoint names the same covered history" true (complete compacted);
  let cold = project time in
  check bool "same ordered events and source coordinates before and after molt" true
    (before.events = cold.events && before.ticks = cold.ticks && cold.gaps = []);
  let checkpoint = In_channel.with_open_bin path In_channel.input_all in
  Out_channel.with_open_bin path (fun oc -> output_string oc raw);
  check bool "live and archived copies do not open a gap" true (complete store);
  check bool "publish-before-rewrite overlap counts each sequence once" true ((project time).events = before.events);
  Out_channel.with_open_bin path (fun oc -> output_string oc checkpoint);
  let last = match Log_store.read_tail path with
    | Ok (Written { last; _ }) -> last
    | Ok Nothing_written | Error _ -> fail "missing fixture tail" in
  check bool "stale checkpoint cannot replace a longer live log" true
    (match Log_store.rewrite_compacted ~path ~at_end:0 last with
     | Error (End_moved _) -> true
     | Ok _ | Error (Invalid_line _ | Directory_unavailable _ | Write_failed _) -> false);
  check string "newer log bytes survive the refused rewrite" checkpoint (In_channel.with_open_bin path In_channel.input_all);
  let archive_path = Log_store.archive_path_of_log_path path in
  let archived = In_channel.with_open_bin archive_path In_channel.input_all in
  Sys.remove archive_path;
  check bool "missing archive invalidates completeness despite an intact tail" false
    (complete compacted);
  Out_channel.with_open_bin archive_path (fun oc -> output_string oc archived);
  let c = List.find (fun (c : Masc.Librarian_memory_change.t) -> c.at = 205.) (read ()).changes in
  let cannot_rewrite archive_path observed =
    let bytes () = In_channel.with_open_bin archive_path In_channel.input_all in
    let original = bytes () in
    (match Archive.write_history ~archive_path observed with
     | Ok () -> fail "checkpoint would erase evidence of a gap"
     | Error _ -> ());
    check bool "no archive replacement" true (String.equal original (bytes ()))
  in
  let lose_first_evidence extra =
    Out_channel.with_open_bin archive_path (fun oc ->
      output_string oc archived; output_string oc extra; output_char oc '\n');
    let damaged = read () in
    check int "an unresolved row" 1 damaged.unreadable;
    (match Archive.write_history ~archive_path damaged with
     | Ok () -> ()
     | Error detail -> fail detail);
    let bytes = In_channel.with_open_bin archive_path In_channel.input_all in
    let next = String.index bytes '\n' + 1 in
    Out_channel.with_open_bin archive_path (fun oc ->
      output_substring oc bytes next (String.length bytes - next));
    check int "last visible damage was removed" 0 (read ()).unreadable;
    check bool "footer still records damage" false (complete compacted);
    cannot_rewrite archive_path (read ());
    Out_channel.with_open_bin archive_path (fun oc -> output_string oc archived)
  in
  lose_first_evidence "malformed";
  lose_first_evidence (Yojson.Safe.to_string
    (Masc.Librarian_memory_change.to_json { c with revision = c.revision + 1 }));
  let old, removal = List.hd c.removed in
  let c2 = { c with seq = c.seq + 1; revision = c.revision + 1; at = c.at } in
  let repeated = { (read ()) with unsequenced = []; changes = [c; c2] } in
  let repeat = Diff.project ~range:time ~current ~revision repeated in
  check bool "two committed occurrences may have the same IDs and the same time" true
    (List.map (fun (seq, _, _, _, _, _) -> seq) (links repeat) = [ Some c.seq; Some c2.seq ]);
  let unknown = id_of_claim "unretained successor" in
  let missing = { c with added = []; removed = [old, Superseded_by unknown] } in
  let incomplete = Diff.project ~range:time ~current ~revision { repeated with changes = [missing] } in
  check bool "a fact whose successor is not known is no plain removal" true
    (match incomplete.events with
     | [ _, Diff.Successor_unavailable ] -> true
     | _ -> false);
  (* The historical sidecar has no source or revision. Its direct target ID
     and time are attested even when the later log only contains a checkpoint. *)
  Out_channel.with_open_bin archive_path (fun oc ->
    output_string oc (Yojson.Safe.to_string (`Assoc [ "fact", Types.fact_to_json old
      ; "removal", Masc.Librarian_log_codec.removal_to_json removal; "at", `Float c.at; "line_at", `Int c.line_at ]) ^ "\n"));
  let historical = project time in
  check bool "legacy link has event time and current successor with unknown revision" true
    (links historical = [None, None, 205., Types.memory_id old, id_of_claim new_owner, Diff.Current_snapshot]);
  check bool "missing original sequences visible" true (historical.gaps <> []);
  (* Legacy checkpoints can start beyond sequence one without a folded
     watermark. Keep this uncertainty across later, bounded compactions. *)
  let legacy_path = Filename.concat place.memory_dir "legacy.memory-log.jsonl" in
  let legacy_archive = Log_store.archive_path_of_log_path legacy_path in
  let legacy = read () in
  let first = List.hd legacy.changes in
  let later = List.init Archive.max_detailed_rows (fun index ->
    { first with seq = first.seq + index + 1 }) in
  let save_legacy h =
    match Archive.write_history ~archive_path:legacy_archive h with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  save_legacy { legacy with changes = first :: later };
  let check_legacy seq =
    let baseline = match last with
      | Masc.Librarian_log.Committed commit -> Masc.Librarian_log.Committed { commit with seq }
      | Started _ -> fail "expected a checkpoint"
    in
    Out_channel.with_open_bin legacy_path (fun oc ->
      output_string oc (Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json baseline) ^ "\n"));
    let h = Result.get_ok (Archive.history legacy_path) in
    check int "legacy detail stays bounded" (Archive.max_detailed_rows + 1) (List.length h.changes);
    check bool "prefix has only lower bounds" true (Archive.memory_id_counts h).lower_bound;
    check bool "fold does not certify missing history" false (latest legacy_path).continuous;
    h
  in
  let next_seq = first.seq + Archive.max_detailed_rows + 1 in
  save_legacy (check_legacy next_seq);
  ignore (check_legacy (next_seq + 1) : Archive.history);
  check bool "revision filter never guesses a revision for an old timestamp" true
    ((project (Diff.Revisions (c.revision, c.revision))).events = []);
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 archive_path
    (fun oc -> output_string oc "damaged\n");
  check int "partial archive reports unreadable rows" 1 (read ()).unreadable;
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 archive_path
    (fun oc -> output_string oc "{");
  check int "an incomplete cold record counts separately" 2 (read ()).unreadable;
  let checkpoint_at at =
    let store = match Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at with
      | Ok store -> store | Error _ -> fail "could not reopen the valid checkpoint tail" in
    match Store.compact_log store ~at with
    | Ok _ -> () | Error _ -> fail "unreadable historical data blocked the next checkpoint" in
  checkpoint_at 207.;
  check int "a successful checkpoint keeps both damaged cold records visible" 2 (read ()).unreadable;
  let variant = { c with revision = c.revision + 1 } in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 archive_path
    (fun oc -> List.iter (fun change ->
      output_string oc (Yojson.Safe.to_string (Masc.Librarian_memory_change.to_json change) ^ "\n")) [c; variant]);
  let undecodable = "\255\000broken row" in
  let damaged_live = undecodable ^ "\n" ^ In_channel.with_open_bin path In_channel.input_all in
  Out_channel.with_open_bin path (fun oc -> output_string oc damaged_live);
  checkpoint_at 208.;
  let renewed = In_channel.with_open_bin path In_channel.input_all in
  check int "live history returns to one checkpoint" 1 (List.length (String.split_on_char '\n' renewed) - 1);
  check int "two cold errors, one historical live error and one conflicting sequence survive" 4 (read ()).unreadable;
  Out_channel.with_open_bin path (fun oc -> output_string oc damaged_live);
  check int "archive publication overlapping the former damaged live file counts each issue once" 4 (read ()).unreadable;
  Out_channel.with_open_bin path (fun oc -> output_string oc renewed);
  checkpoint_at 209.;
  check int "another checkpoint keeps the same unresolved count" 4 (read ()).unreadable;
  check bool "neither conflicting generation becomes a fact" true
    (List.for_all (fun (change : Masc.Librarian_memory_change.t) -> change.seq <> c.seq) (read ()).changes);
  let rows = In_channel.with_open_bin archive_path In_channel.input_lines |> List.map Yojson.Safe.from_string in
  let opaque = List.filter_map (function
    | `List [`String "librarian.unreadable.v1"; `String source; `Int _; `Int _; `String bytes] ->
      Some (source, Base64.decode_exn bytes)
    | _ -> None) rows |> List.sort compare in
  check (list (pair string string)) "raw bytes and the cold fragment are recoverable"
    ["archive", "damaged"; "archive_fragment", "{"; "live", undecodable] opaque;
  let versions = List.filter_map (fun row ->
    match Masc.Librarian_memory_change.of_json row with
    | Ok change when change.seq = c.seq -> Some change.revision | Ok _ | Error _ -> None) rows in
  check (list int) "both original sequence versions remain recoverable"
    [c.revision; variant.revision] (List.sort Int.compare versions);
  let max_rows = Archive.max_detailed_rows in
  let recent_seq = max_rows + 3 in
  let trace = List.init recent_seq (fun i ->
    let seq = i + 1 in
    let added, removed = match seq with
      | 1 -> [], [old, removal]
      | 2 -> [old], []
      | 3 -> [], [old, Effects.Dropped { reason = "final historical removal" }]
      | n when n = recent_seq -> c.added, c.removed
      | _ -> [old], [] in
    { c with seq; revision = seq; at = Float.of_int seq; added; removed }) in
  let large = Filename.concat place.memory_dir "retention.memory-log.jsonl" in
  let large_archive = Log_store.archive_path_of_log_path large in
  let save h = match Archive.write_history ~archive_path:large_archive h with
    | Ok () -> () | Error msg -> fail msg in
  let again () = match Archive.history large with
    | Ok h -> h | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e) in
  save { clean_history with changes = trace; unsequenced = [] };
  let kept = again () in
  check int "bounded detailed commit count" max_rows (List.length kept.changes);
  check bool "older chronology folds to one final removal, including a re-add" true
    (match kept.unsequenced, kept.folded with
     | [e], Some f -> e.removal = Effects.Dropped { reason = "final historical removal" }
                       && f.through_seq = 3 && f.min_revision = 1 && f.max_revision = 3
                       && f.min_at = 1. && f.max_at = 3.
     | _ -> false);
  let next = match last with
    | Masc.Librarian_log.Committed commit ->
      Masc.Librarian_log.Committed { commit with seq = recent_seq + 1 }
    | Masc.Librarian_log.Started _ -> fail "expected a checkpoint"
  in
  Out_channel.with_open_bin large (fun channel ->
    output_string channel (Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json next) ^ "\n"));
  check bool "retained prefix and complete detail suffix" true (latest large).continuous;
  let saved = In_channel.with_open_bin large_archive In_channel.input_all in
  let first_break = String.index saved '\n' + 1 in
  Out_channel.with_open_bin large_archive (fun channel ->
    output_substring channel saved first_break (String.length saved - first_break));
  check bool "a missing folded removal cannot be certified" false (latest large).continuous;
  cannot_rewrite large_archive (again ());
  check bool "a new scan still reports missing evidence" false (latest large).continuous;
  let gap = List.filter (fun (c : Masc.Librarian_memory_change.t) -> c.seq <> 2) trace in
  cannot_rewrite large_archive { clean_history with changes = gap; unsequenced = [] };
  Sys.remove large;
  save kept;
  check bool "checkpointing an already folded history is idempotent" true
    ((again ()).folded = kept.folded && (again ()).unsequenced = kept.unsequenced);
  let module Window = Masc.Librarian_history_window in
  let at_last = Window.Revisions (recent_seq, recent_seq) in
  let read_range ?(max_bytes = 4 * 1024 * 1024) r =
    match Window.read ~range:r ~max_bytes large with
    | Ok w -> w | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e) in
  let recent = read_range at_last in
  let w = Diff.project_window ~range:at_last ~current ~revision:recent_seq recent in
  check bool "omitting an older folded removal leaves recent input complete" true
    (not recent.input_limited && not recent.archive_inconsistent && not recent.archive_cut.by_rows
     && recent.unsequenced_count = 1 && recent.unreadable = 0 && recent.conflicting = 0);
  check bool "first retained revision also follows the fold without a read limit" true
    (not (read_range (Window.Revisions (4, 4))).input_limited);
  check bool "complete sequenced input still reports an ahead snapshot" true
    (Diff.project_window ~range:at_last ~current ~revision:(recent_seq + 1) recent).snapshot_ahead;
  check bool "query materializes only needed out-of-range bodies" true
    (List.for_all (fun (q : Masc.Librarian_memory_change.t) ->
       q.seq = recent_seq || q.added = [] && q.removed = []) recent.changes);
  check bool "recent query keeps the exact replacement and tick" true
    (List.length (links w) = 1 && List.map (fun (q : Masc.Librarian_memory_change.t) -> q.seq) w.ticks = [recent_seq]);
  check bool "retention intersects the folded revision and time but excludes a recent query" true
    (match recent.folded with
     | Some b -> Window.intersects (Window.Revisions (1, 1)) b
                 && Window.intersects (Window.Time (3., 3.)) b && not (Window.intersects at_last b)
     | None -> false);
  let old = read_range (Window.Time (3., 3.)) in
  check bool "omitted removal in the requested time range honestly limits coverage" true
    (old.input_limited && old.archive_cut.by_rows && not old.archive_inconsistent
     && old.sequence_suffix = Window.From_sequence 1);
  let gapped = List.map (fun (c : Masc.Librarian_memory_change.t) ->
    if c.seq = recent_seq then { c with seq = c.seq + 1 } else c) kept.changes in
  save { kept with changes = gapped };
  let gapped = Diff.project_window ~range:at_last ~current ~revision:recent_seq (read_range at_last) in
  check (list (pair int int)) "older prefix omission does not hide a real sequence gap"
    [recent_seq, recent_seq]
    (List.map (fun (gap : Diff.gap) -> gap.first_seq, gap.last_seq) gapped.gaps);
  save kept;
  let short = read_range ~max_bytes:1024 at_last in
  check bool "byte-bounded tail reports actual omitted input" true
    (short.input_limited && not short.archive_inconsistent && short.archive_cut.by_bytes
     && List.length short.changes < max_rows);
  check bool "omitted byte prefix never invents a count of missing sequences" true
    ((Diff.project_window ~range:at_last ~current ~revision:recent_seq short).gaps = []);
  let disputed = { c with seq = recent_seq + 1 } in
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 large_archive (fun oc ->
    output_string oc "damaged\n";
    List.iter (fun change ->
      output_string oc (Yojson.Safe.to_string (Masc.Librarian_memory_change.to_json change) ^ "\n"))
      [disputed; { disputed with revision = disputed.revision + 1 }]);
  save (again ());
  let damaged = read_range at_last in
  check bool "bounded detail read reports archived damage and conflict outside its row window" true
    (not damaged.input_limited && damaged.unreadable = 1 && damaged.conflicting = 1);
  check int "publishing the summary preserves the original damage and conflict evidence" 2 (again ()).unreadable;
  let live_damage = "different damage in the live log\n" in
  Out_channel.with_open_bin large (fun oc -> output_string oc live_damage);
  let separate = read_range at_last in
  check int "new live damage adds to clipped published cold damage" 2 separate.unreadable;
  check int "the bounded and full readers count the same independent evidence"
    (again ()).unreadable (separate.unreadable + separate.conflicting);
  let only_damage = again () in
  let lineage = Archive.lineage only_damage in
  check bool "damage alone cannot certify a detached timeline" true
    (lineage.counts.lower_bound && List.is_empty lineage.active.changes);
  cannot_rewrite large_archive lineage.active;
  save only_damage;
  let overlap = read_range at_last in
  check int "a still-visible live row may already be counted by the clipped publication" 2 overlap.unreadable;
  check bool "possible overlap between live and clipped archived damage is partial" true overlap.input_limited;
  let live_checkpoint = match last with
    | Masc.Librarian_log.Committed commit ->
      Masc.Librarian_log.Committed { commit with seq = recent_seq + 2 }
    | Masc.Librarian_log.Started _ -> fail "expected a committed baseline" in
  (match Log_store.rewrite_compacted ~path:large ~at_end:(String.length live_damage) live_checkpoint with
   | Ok _ -> () | Error _ -> fail "could not install the new baseline");
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 large
    (fun oc -> output_string oc "damage after the new baseline\n");
  let newer = read_range at_last in
  check int "live damage after a newer checkpoint is separate from clipped live-origin evidence"
    3 newer.unreadable;
  check int "later distinct evidence agrees with the full reader"
    (again ()).unreadable (newer.unreadable + newer.conflicting);
  Out_channel.with_open_bin large ignore;
  let legacy_footer = `List [`String "librarian.folded.v1"; `Int 3; `Int 1; `Int 3; `Float 1.; `Float 3.] in
  let rows = In_channel.with_open_bin large_archive In_channel.input_lines in
  let footer, detail, prefix = match List.rev rows with
    | footer :: detail :: prefix -> footer, detail, List.rev prefix
    | _ -> fail "expected a footer and detailed history" in
  let write_rows rows = Out_channel.with_open_bin large_archive (fun oc ->
    List.iter (fun row -> output_string oc row; output_char oc '\n') rows) in
  write_rows (prefix @ ["damaged detail slot"; footer]);
  let malformed = read_range at_last in
  check bool "a footer cannot certify a malformed detailed slot" true
    (malformed.archive_inconsistent && malformed.input_limited && malformed.unreadable > 0);
  write_rows (prefix @ [footer; detail]);
  check bool "a misplaced footer cannot certify coverage" true (read_range at_last).archive_inconsistent;
  let impossible_footer = match Yojson.Safe.from_string footer with
    | `List (tag :: detail :: unsequenced :: time :: _ :: rest) ->
      Yojson.Safe.to_string (`List (tag :: detail :: unsequenced :: time :: `Int max_int :: rest))
    | _ -> fail "expected archive coverage counters" in
  write_rows (prefix @ [detail; impossible_footer]);
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 large_archive
    (fun oc -> output_string oc "torn footer suffix");
  let impossible = read_range at_last in
  check bool "an impossible count and a torn suffix leave positive damage and partial coverage" true
    (impossible.input_limited && impossible.unreadable >= 2);
  write_rows (prefix @ [detail; Yojson.Safe.to_string legacy_footer]);
  let legacy = read_range at_last in
  check bool "an old footer keeps legacy prefix uncertainty separate from sequence diagnostics" true
    (legacy.input_limited && legacy.archive_cut.by_rows && not legacy.archive_inconsistent
     && legacy.sequence_suffix = Window.From_sequence 1 && Option.is_some legacy.folded);
  let overlap_path = Filename.concat place.memory_dir "damage-overlap.memory-log.jsonl" in
  let checkpoint_line seq =
    let line = match last with
      | Masc.Librarian_log.Committed commit -> Masc.Librarian_log.Committed { commit with seq }
      | Masc.Librarian_log.Started _ -> fail "expected a committed baseline" in
    Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json line) ^ "\n" in
  let leading = String.make 8192 ' ' ^ checkpoint_line 1 in
  let replaceable = checkpoint_line 2 in
  let anchored = String.make 4096 ' ' ^ checkpoint_line 3 in
  let same_damage = String.make (String.length replaceable - 1) 'x' ^ "\n" in
  let write_live rows = Out_channel.with_open_bin overlap_path (fun oc -> List.iter (output_string oc) rows) in
  let full_overlap () = match Archive.history overlap_path with
    | Ok history -> history
    | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e) in
  write_live [leading; replaceable; anchored; same_damage];
  let overlap_archive = Log_store.archive_path_of_log_path overlap_path in
  (match Archive.write_history ~archive_path:overlap_archive (full_overlap ()) with
   | Ok () -> () | Error msg -> fail msg);
  let archive_bytes = String.length (In_channel.with_open_bin overlap_archive In_channel.input_all) in
  let live_tail_bytes = String.length replaceable + String.length anchored + String.length same_damage in
  let max_bytes = max archive_bytes live_tail_bytes in
  let read_overlap () = match Window.read ~range:at_last ~max_bytes overlap_path with
    | Ok window ->
      check bool "fixture clips the live prefix and exposes the entire archive" true
        (window.live_cut.by_bytes && not window.archive_cut.by_bytes);
      window
    | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e) in
  write_live [leading; same_damage; anchored; same_damage];
  check int "an exact copy consumes the slot even when the unanchored damage has the same payload"
    2 (read_overlap ()).unreadable;
  check int "full history also sees the two physical records with the same payload"
    2 (full_overlap ()).unreadable;
  write_live [leading; "unrelated malformed row\n"; anchored];
  check int "unanchored damage with different bytes cannot reuse a visible archived slot"
    2 (read_overlap ()).unreadable;
  write_live [leading; same_damage; anchored];
  check int "matching bytes may still overlap a visible slot without an exact copy"
    1 (read_overlap ()).unreadable;
  let mixed_path = Filename.concat place.memory_dir "mixed.memory-log.jsonl" in
  let mixed_archive = Log_store.archive_path_of_log_path mixed_path in
  let live_line seq =
    match last with
    | Masc.Librarian_log.Committed template ->
      let row = Masc.Librarian_log.Committed { template with seq; revision = seq; at = Float.of_int seq } in
      Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json row) ^ "\n"
    | Masc.Librarian_log.Started _ -> fail "expected a committed checkpoint" in
  let save_bytes file raw = Out_channel.with_open_bin file (fun oc -> output_string oc raw) in
  let sequences start count = List.init count (fun i -> start + i) in
  let rows ns encode = String.concat "" (List.map encode ns) in
  let live_suffix = rows (List.filter ((<>) 206) (sequences 205 96)) live_line in
  let budget = String.length live_suffix in
  let range = Window.Revisions (0, 310) in
  let mixed () = match Window.read ~range ~max_bytes:budget mixed_path with
    | Ok window -> window, Diff.project_window ~range ~current:[] ~revision:310 window
    | Error e -> fail (Masc.Private_jsonl_scan.error_to_string e) in
  let intervals (d : Diff.t) = List.map (fun (g : Diff.gap) -> g.first_seq, g.last_seq) d.gaps in
  let cold_line seq = Yojson.Safe.to_string (Masc.Librarian_memory_change.to_json
    { c with seq; revision = seq; at = Float.of_int seq; added = []; removed = [] }) ^ "\n" in
  save_bytes mixed_archive (rows (sequences 1 100) cold_line);
  save_bytes mixed_path (rows (sequences 101 104) live_line ^ live_suffix);
  let mixed_window, mixed_diff = mixed () in
  check bool "full cold 1-100 and live from 205 have a known suffix and latest revision" true
    (not mixed_window.archive_cut.by_bytes && mixed_window.live_cut.by_bytes && mixed_diff.snapshot_ahead);
  check (list (pair int int)) "the unseen live prefix is uncertain while live sequence 206 is missing"
    [206, 206] (intervals mixed_diff);
  let oversized = String.make (budget + 1) ' ' in
  save_bytes mixed_archive (oversized ^ cold_line 1 ^ rows [100; 102; 103] cold_line);
  let both_window, both_diff = mixed () in
  check bool "two independently cut files certify only the intersection of their visible suffixes" true
    (both_window.archive_cut.by_bytes && both_window.live_cut.by_bytes
     && intervals both_diff = [206, 206] && both_diff.snapshot_ahead);
  save_bytes mixed_path (rows (sequences 1 12) live_line);
  save_bytes mixed_archive (oversized ^ cold_line 1 ^ rows [205; 207; 208] cold_line);
  let cold_window, cold_diff = mixed () in
  check bool "a cut archive and complete live history still expose a gap within the archive suffix" true
    (cold_window.archive_cut.by_bytes && not cold_window.live_cut.by_bytes
     && intervals cold_diff = [206, 206] && cold_diff.snapshot_ahead);
  save_bytes mixed_archive (rows (List.filter ((<>) 42) (sequences 1 100)) cold_line);
  save_bytes mixed_path (oversized ^ live_line 310);
  let unbounded_window, unbounded_diff = mixed () in
  check bool "a cut live file with no complete commit can contain both the gap and the snapshot revision" true
    (unbounded_window.live_cut.by_bytes && not unbounded_window.archive_cut.by_bytes
     && intervals unbounded_diff = [] && not unbounded_diff.snapshot_ahead);
  save_bytes mixed_archive (oversized ^ cold_line 310);
  save_bytes mixed_path (rows [1; 3] live_line);
  let unknown_archive, archive_diff = mixed () in
  check bool "an oversized archive commit cannot establish a gap or latest revision from live alone" true
    (unknown_archive.archive_cut.by_bytes && not unknown_archive.live_cut.by_bytes
     && intervals archive_diff = [] && not archive_diff.snapshot_ahead);
  let last_row = 205 + max_rows in
  let live_rows = rows (List.filter ((<>) 206) (sequences 101 (last_row - 100))) live_line in
  save_bytes mixed_archive (rows (sequences 1 100) cold_line);
  save_bytes mixed_path live_rows;
  let all_revs = Window.Revisions (0, last_row + 1) in
  let row_cut = Result.get_ok (Window.read ~range:all_revs ~max_bytes:(String.length live_rows) mixed_path) in
  let row_diff = Diff.project_window ~range:all_revs ~current:[] ~revision:(last_row + 1) row_cut in
  check bool "trimming only live rows reports its observed internal gap and its actual tail" true
    (row_cut.live_cut.by_rows && not row_cut.live_cut.by_bytes
     && intervals row_diff = [206, 206] && row_diff.snapshot_ahead);
  let all = Diff.project ~range:(Diff.Time (0., Float.of_int recent_seq)) ~current ~revision:recent_seq kept in
  check bool "returned changes retain the most recent events and signal the row bound" true
    (all.events_limited && List.length all.events = max_rows
     && List.exists (fun ((p : Diff.position), _) -> p.seq = Some recent_seq) all.events)

;;

let test_compact_log_preserves_promotions_across_reboot_and_archive_read () =
  let place = started_place () in
  let temporary = "an equivalent responsibility to merge" in
  let state = write place (after_two_removals place) ~at:206.0
    (Direct.Remember { claim = temporary; category = Types.Lesson; basis = transcript }) in
  let idle_store (state : Machine.t) =
    match state.state with
    | Idle { store; _ } -> store
    | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
      fail "expected idle store"
  in
  let store = idle_store state in
  let shown = Store.memory store in
  let held_fact = List.find (fun (fact : Types.fact) -> fact.claim = new_owner) shown.facts in
  let memory_id = Types.memory_id held_fact in
  let lane : Masc.Librarian_memory_lane.question_side =
    { prompt = "fixture"
    ; answer_schemas = { range = `Null; item_alone = `Null; room = `Null }
    ; max_output_tokens = 1024
    }
  in
  let trigger = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 1 } in
  let room = Masc.Librarian_question.make_room ~lane ~from:(Store.tail store) ~memory:shown ~promoted:(Some [])
    ~trace:"molt-promo-test" ~molt_trigger:trigger ~category_filter:Types.Constraint () in
  let question = room.question in
  check (list (pair string string)) "the rendered category admits only its source"
    ["m1", memory_id] question.memory;
  let state = write place state ~at:207.0
    (Direct.Supersede
       { old = id_of_claim temporary; claim = held_fact.claim; category = held_fact.category; basis = transcript })
  in
  let store = idle_store state in
  let current = Store.memory store in
  let current_fact = List.find (fun fact -> Types.memory_id fact = memory_id) current.facts in
  let module Version = Masc.Keeper_memory_os_fact_version in
  let shown_version =
    match Version.of_fact held_fact with
    | Some version -> version
    | None -> fail "the shown ordinary fact has no version"
  in
  check bool "the same ID now has another version" true
    (Some shown_version <> Version.of_fact current_fact);
  let plan =
    Masc.Librarian_plan.of_answer ~keeper:keeper_id
      ~shown:(Molt { memory = question.memory; shared = []; trigger })
      ~facts:current.facts ~removed_since:[] ~at:210.0 ~trace_id:question.trace
      { question = question.id
      ; ops =
          [ Promote_to_world
              { refs = ["m1"]; replaces = []; claim = "shared platform invariant"; category = Types.Validated_approach
              ; facets = ["platform"]; scope = "workspace"
              } ]
      ; working_state = Keep
      }
  in
  let store_with_promo, line =
    match
      Store.commit_molt store ~at:210.0 ~question ~slot:"slot-1" ~trigger plan
    with
    | Store.Committed { store; line } -> store, line
    | Store.Recovery_required _ | Store.Stopped _ | Store.Not_a_snapshot _ ->
      fail "expected committed molt with promotion"
  in
  let _compacted_store, compacted_lines =
    match Store.compact_log store_with_promo ~at:211.0 with
    | Ok res -> res
    | Error _ -> fail "compact_log failed"
  in
  check bool "compacted multiple lines" true (compacted_lines >= 5);
  (* Simulate crash right after compact_log and reboot via Store.boot:
     unannounced Promote_to_world MUST still be recovered from Checkpoint tail! *)
  let rebooted =
    match
      Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at:212.0
    with
    | Ok s -> s
    | Error _ -> fail "reboot after compact_log failed"
  in
  check bool "reopening a checkpoint cannot attest to a prior live read"
    true (Option.is_none (Store.last_rewrite rebooted));
  (match Store.last_promotions rebooted with
   | Some (checkpoint_seq, [ recovered ]) ->
     check string "recovered promotion claim after compact_log reboot"
       "shared platform invariant" recovered.claim;
     (match recovered.receipt with
      | Some receipt ->
        check (list (pair string string)) "receipt uses the question's version rather than the refreshed fact"
          [memory_id, shown_version]
          (List.map (fun (source : Masc.Librarian_lifecycle.world_promotion_source) ->
             source.memory_id, source.fact_version) receipt.sources);
        check bool "the direct source has no inferred conversation links" true
          (List.for_all (fun (source : Masc.Librarian_lifecycle.world_promotion_source) ->
             source.turn_refs = []) receipt.sources);
        (match receipt.sources with
         | [{ formation = Some proof; _ }] ->
           check string "the checkpoint retained the actual shown claim" held_fact.claim proof.claim;
           check bool "formation predates the changed version and has no inferred source" true
             (List.map (fun (event : Masc.Keeper_memory_formation_proof.event) ->
                event.kind, event.at, event.turn_refs) proof.events = [Revised, 205., []])
         | [] | _ :: _ -> fail "checkpoint dropped the verified promotion formation");
        check bool "the original commit identity survives the checkpoint" true
          (checkpoint_seq > receipt.journal_seq && receipt.journal_seq = line.seq
           && receipt.journal_basis = line.basis && receipt.journal_after = line.after
           && receipt.effect_index = 0);
        check bool "the question has a distinct earlier snapshot" true
          (receipt.question_id = question.id && receipt.snapshot_sha256 = question.basis
           && receipt.snapshot_revision = shown.revision && receipt.snapshot_sha256 <> receipt.journal_basis)
      | None -> fail "compaction dropped the promotion receipt")
   | Some (_, promos) ->
     failf "expected 1 recovered promotion, got %d" (List.length promos)
   | None -> fail "compact_log dropped unannounced Promote_to_world across reboot!");
  check (pair (list string) int) "archive read also preserves the facts that left"
    (all_three @ [temporary ^ " -> superseded by " ^ memory_id], 0)
    (archive_text place ~current:(Store.memory rebooted).facts)
;;

let test_eio_concurrent_compact_log_and_archive_read () =
  let place = started_place () in
  let state = after_two_removals place in
  let store =
    match state.state with
    | Idle { store; _ } -> store
    | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
      fail "expected idle store"
  in
  let current = (Store.memory store).facts in
  (* Single-domain Eio concurrency test: Store.compact_log suspends fibers inside
     Fs_compat.save_file_atomic_strict (Systhread_host.run) while holding
     Librarian_archive.with_path_lock; a concurrent Librarian_archive.read on the
     same domain must wait cooperatively via Cross_context_mutex (never self-deadlock). *)
  Eio_main.run (fun _env ->
    let compact_result = ref None in
    let read_results = ref [] in
    Eio.Fiber.both
      (fun () ->
         compact_result := Some (Store.compact_log store ~at:250.0))
      (fun () ->
         for _ = 1 to 10 do
           let res = Archive.read (log_path place) ~current in
           read_results := res :: !read_results;
           Eio.Fiber.yield ()
         done);
    (match !compact_result with
     | Some (Ok (_compacted_store, count)) ->
       check bool "concurrent Eio compact_log succeeded" true (count >= 4)
     | Some (Error _) -> fail "concurrent Eio compact_log failed"
     | None -> fail "concurrent Eio compact_log did not finish");
    List.iter
      (fun res ->
         match res with
         | Error _ -> fail "concurrent Eio archive read failed"
         | Ok { Archive.left; unreadable } ->
           check int "zero unreadable lines during concurrent compaction" 0 unreadable;
           check int "all 3 removals visible during concurrent compaction" 3 (List.length left))
      !read_results)
;;

let test_v1_fold ?(frontier = `Current) ?(state = `Interrupted) repeat () =
  let module Log = Masc.Librarian_log in
  let module Codec = Masc.Librarian_log_codec in
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let live = log_path place in
  let archive_path = Log_store.archive_path_of_log_path live in
  let initial = Machine.booted place ~at:100. ~lane:None ~last_ask:0 (Machine.boot place ~at:100.) in
  let holding = write place initial ~at:101. (remember port) in
  let withdraw state = write place state ~at:102.
      (Direct.Retract { id = id_of_claim port; reason = "folded exit" }) in
  let gone = withdraw holding in
  if repeat then ignore (withdraw (write place gone ~at:102. (remember port)) : Machine.t);
  let last = match Log_store.read_tail live with
    | Ok (Written { last = Committed c; _ }) -> c
    | _ -> fail "withdrawal was not recorded"
  in
  let checkpoint seq = Log.Committed
    { last with seq; at = 102. +. Float.of_int seq; basis = last.after; effects = Effects.empty;
      cause = Checkpoint { compacted_lines = 1; archived_entries = 1; formation_segment = None } }
    |> Codec.to_json |> Yojson.Safe.to_string
  in
  let tip = Archive.max_detailed_rows + 2 in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 live (fun oc ->
    for seq = last.seq + 1 to tip do output_string oc (checkpoint seq ^ "\n") done);
  let read () = Result.get_ok (Archive.history live) in
  let publish () =
    match Archive.write_history ~archive_path (read ()) with
    | Ok () -> () | Error reason -> fail reason
  in
  publish ();
  let rows = In_channel.with_open_bin archive_path In_channel.input_lines in
  (match rows with
   | left :: header :: counter :: details ->
     (match Yojson.Safe.from_string header with
      | `List [`String "librarian.id_counts.v2"; `Int 2; `Bool false; `Int 1; _] -> ()
      | _ -> fail "expected the first two changes to be folded");
     let legacy row = String.concat "\n"
         (left :: "[\"librarian.id_counts.v1\",2,false]" :: row :: details) ^ "\n" in
     let reject inserted retracted =
       let bad = `List [`String "librarian.id_count.v1"; `String (id_of_claim port);
         `Int inserted; `Int retracted; `Int 0; `Float 102.] |> Yojson.Safe.to_string |> legacy in
       Fs_compat.save_file archive_path bad;
       let h = read () in
       let c = Masc.Memory_id_clset.find (Archive.memory_id_counts h) (id_of_claim port) in
       let expected = if repeat then 2 else 1 in
       check (pair int int) "overstated legacy counts yield to live evidence"
         (expected, expected) (c.inserted, c.retracted);
       check bool "a mismatch blocks the live rename" true
         (Result.is_error (Archive.write_history ~archive_path h));
       check string "keep conflicting counters" bad (Fs_compat.load_file archive_path)
     in
     reject 2 1;
     reject 1 99;
     let partial = `List [`String "librarian.id_count.v1"; `String (id_of_claim port);
         `Int 0; `Int 1; `Int 0; `Float 102.] in
     Fs_compat.save_file archive_path (legacy (Yojson.Safe.to_string partial));
     let recovered = Archive.memory_id_counts (read ()) in
     check int "recover missing inserts while the original is present" (if repeat then 2 else 1)
       (Masc.Memory_id_clset.find recovered (id_of_claim port)).inserted;
     check bool "legacy uncertainty survives replay" true recovered.lower_bound;
     let contents =
       match frontier with
       | `Current ->
         if state = `Imported then
           String.concat "\n"
             (left :: "[\"librarian.id_counts.v1\",2,true]" :: counter :: details) ^ "\n"
         else legacy counter
       | `Missing -> String.concat "\n" (left :: details) ^ "\n"
       | `Behind ->
         let first = `List [`String "librarian.id_count.v1"; `String (id_of_claim port);
                            `Int 1; `Int 0; `Int 0; `Null] in
         String.concat "\n" (left :: "[\"librarian.id_counts.v1\",1,false]"
                              :: Yojson.Safe.to_string first :: details) ^ "\n"
     in
     Fs_compat.save_file archive_path contents
   | _ -> fail "expected an archive");
  let replace seq = Fs_compat.save_file live (checkpoint seq ^ "\n") in
  (* The old writer may already have replaced live. No Started or
     early commits are left to replay on the first upgraded read. *)
  if state <> `Interrupted then replace (tip + 1);
  if state = `Completed then (
    let original = Fs_compat.load_file archive_path in
    let no_exits label =
      let data, _ = Result.get_ok (Archive.read_for_ledger live ~current:[]) in
      check int label 0 (List.length data.left)
    in
    replace (tip + 2);
    no_exits "a missing checkpoint cannot back an exit";
    replace (tip + 1);
    let replace_field name value = function
      | `Assoc fields -> `Assoc ((name, value) :: List.remove_assoc name fields)
      | _ -> fail "expected an object in the archive"
    in
    let tamper label change =
      let lines = String.split_on_char '\n' original |> List.filter (fun s -> s <> "") in
      let damaged = List.mapi change lines |> String.concat "\n" |> fun s -> s ^ "\n" in
      Fs_compat.save_file archive_path damaged;
      no_exits label;
      check bool "contradictory backups must not be sealed" true
        (Result.is_error (Archive.write_history ~archive_path (read ())));
      check string "keep both sides of the contradiction" damaged (Fs_compat.load_file archive_path)
    in
    let edit_exit f i raw =
      if i <> 0 then raw else Yojson.Safe.from_string raw |> f |> Yojson.Safe.to_string
    in
    tamper "another id with the same timestamp" (edit_exit (fun left ->
      let fact = Yojson.Safe.Util.member "fact" left |> replace_field "claim" (`String owner) in
      replace_field "fact" fact left));
    tamper "wrong exit time" (edit_exit (replace_field "at" (`Float 101.5)));
    tamper "wrong kind of exit" (edit_exit (replace_field "removal"
      (Codec.removal_to_json (Effects.Dropped { reason = "capacity" }))));
    tamper "a checkpoint cannot change the revision" (fun i raw ->
      if i <> List.length rows - 2 then raw
      else Yojson.Safe.from_string raw |> replace_field "revision" (`Int (last.revision + 1))
           |> Yojson.Safe.to_string);
    let footer = List.hd (List.rev rows) in
    Fs_compat.save_file archive_path (original ^ footer ^ "\n");
    no_exits "two footers cannot establish coverage";
    check bool "do not replace contradictory coverage" true
      (Result.is_error (Archive.write_history ~archive_path (read ())));
    Fs_compat.save_file archive_path original;
    (* Publish the next archive before the live rename as a v1 writer
       would. The same checkpoint occurs on both sides of the join. *)
    publish ();
    let prior_format raw =
      match Yojson.Safe.from_string raw with
      | `List [`String "librarian.coverage.v2"; _; _; _; base] -> Yojson.Safe.to_string base
      | `List [`String "librarian.id_counts.v2"; seq; _; _; _] ->
        Yojson.Safe.to_string (`List [`String "librarian.id_counts.v1"; seq; `Bool false])
      | _ -> raw
    in
    let overlap = In_channel.with_open_bin archive_path In_channel.input_lines
                  |> List.map prior_format in
    let save rows = Fs_compat.save_file archive_path (String.concat "\n" rows ^ "\n") in
    save overlap;
    check int "a consistent overlapping checkpoint still backs the exit" 1
      (List.length (fst (Result.get_ok (Archive.read_for_ledger live ~current:[]))).left);
    save (List.map (fun raw ->
      let json = Yojson.Safe.from_string raw in
      match json with
      | `Assoc fields when List.assoc_opt "seq" fields = Some (`Int tip) ->
        replace_field "revision" (`Int (last.revision + 1)) json |> Yojson.Safe.to_string
      | _ -> raw) overlap);
    no_exits "a matching overlap cannot hide the wrong preceding revision";
    check bool "preserve a conflicting overlap" true
      (Result.is_error (Archive.write_history ~archive_path (read ())));
    Fs_compat.save_file archive_path original);
  let check_retained () =
    let history = read () in
    let counts = Archive.memory_id_counts history in
    check bool "legacy counters stay partial" true counts.lower_bound;
    check int "the folded insert can be recovered" (if repeat then 2 else 1)
      (Masc.Memory_id_clset.find counts (id_of_claim port)).inserted;
    check int "both sides of the fold count" (if repeat then 2 else 1)
      (Masc.Memory_id_clset.find counts (id_of_claim port)).retracted;
    let data, journal = Result.get_ok (Archive.read_for_ledger live ~current:[]) in
    check bool "the folded suffix is accounted for" true journal.suffix_covered;
    check bool "the old counters do not imply continuous coverage" false journal.continuous;
    check (list string) "only a witnessed withdrawal survives"
      (if state = `Imported then [] else [port])
      (List.map (fun (row : Archive.left) -> row.fact.claim) data.left)
  in
  check_retained ();
  publish ();
  check_retained ();
  publish ();
  replace (tip + if state <> `Interrupted then 2 else 1);
  check_retained ();
  publish ();
  check_retained ()
;;

let test_same_time_after_inherited_checkpoint bare () =
  let module Codec = Masc.Librarian_log_codec in
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let live = log_path place in
  let archive_path = Log_store.archive_path_of_log_path live in
  let boot at = Machine.booted place ~at ~lane:None ~last_ask:0 (Machine.boot place ~at) in
  let remove ~at state =
    let holding = write place state ~at (remember port) in
    write place holding ~at:201. (Direct.Retract { id = id_of_claim port; reason = "same" })
  in
  ignore (remove ~at:200. (boot 100.) : Machine.t);
  let inherited = List.hd (Result.get_ok (Archive.read live ~current:[])).left in
  Sys.remove live;
  let previous = `Assoc [ "fact", Types.fact_to_json inherited.fact
      ; "removal", Codec.removal_to_json inherited.removal
      ; "at", `Float inherited.at; "line_at", `Int inherited.line_at ] in
  Fs_compat.save_file archive_path (Yojson.Safe.to_string previous ^ "\n");
  let read () = Result.get_ok (Archive.history live) in
  let checkpoint at =
    let store = Result.get_ok
        (Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at) in
    match Store.compact_log store ~at with
    | Ok _ -> () | Error _ -> fail "cannot compact inherited exit"
  in
  if not bare then checkpoint 203.;
  ignore (remove ~at:(if bare then 200.5 else 200.) (boot 204.) : Machine.t);
  let counted () =
    let counts = Archive.memory_id_counts (read ()) in
    let module Window = Masc.Librarian_history_window in
    let window = Result.get_ok
        (Window.read ~range:(Time (201.,201.)) ~max_bytes:1_000_000 live) in
    check int "the window keeps the earlier exit" 1 (List.length window.unsequenced);
    check int "separate withdrawals on both sides of the checkpoint" 2
      (Masc.Memory_id_clset.find counts (id_of_claim port)).retracted
  in
  counted ();
  checkpoint 205.;
  counted ()
;;

let test_search_reports_only_within_generation_conflicts () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let live = log_path place in
  let archive_path = Log_store.archive_path_of_log_path live in
  let read () = Result.get_ok (Archive.history live) in
  let _ : Machine.t = after_two_removals place in
  let previous = read () in
  Result.get_ok (Archive.write_history ~archive_path previous);
  Sys.remove live;
  let state = Machine.booted place ~at:210. ~lane:None ~last_ask:0 (Machine.boot place ~at:210.) in
  let _ : Machine.t = write place state ~at:211.
      (Direct.Retract { id = id_of_claim new_owner; reason = "after restart" }) in
  let check_damage expected =
    let history = read () in
    let receipt = Masc.Keeper_memory_id_history.of_history ~memory_id:(id_of_claim new_owner) history in
    let search, journal = Result.get_ok (Archive.read_with_journal live ~current:[]) in
    check int "receipt sees the current withdrawal" 1 receipt.retracted;
    check int "physical damage" expected receipt.unreadable;
    check int "search does not count a reused sequence" expected search.unreadable;
    check bool "the restart is not a continuous history" false journal.continuous;
    check bool "preserve earlier exits and the latest withdrawal" true
      (List.for_all (fun claim ->
         List.exists (fun (e : Archive.left) -> e.fact.claim = claim) search.left) [port; new_owner]);
    check bool "preserve both copies for recovery" true
      (Result.is_error (Archive.write_history ~archive_path history))
  in
  check_damage 0;
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 live
    (fun oc -> output_string oc "damaged\n");
  check_damage 1
;;

let test_witness_after_an_imported_fold legacy =
  let module Log = Masc.Librarian_log in
  let module Codec = Masc.Librarian_log_codec in
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let live = log_path place in
  let archive_path = Log_store.archive_path_of_log_path live in
  let _ : Machine.t = after_two_removals place in
  let inherited = List.hd (Result.get_ok (Archive.read live ~current:[])).left in
  Sys.remove live;
  let output oc json = output_string oc (Yojson.Safe.to_string json ^ "\n") in
  Out_channel.with_open_bin archive_path (fun oc ->
    output oc (`Assoc [ "fact", Types.fact_to_json inherited.fact
                    ; "removal", Codec.removal_to_json inherited.removal
                    ; "at", `Float inherited.at; "line_at", `Int inherited.line_at ]));
  let state = Machine.booted place ~at:210. ~lane:None ~last_ask:0 (Machine.boot place ~at:210.) in
  let _ : Machine.t = write place state ~at:211.
      (Direct.Retract { id = id_of_claim new_owner; reason = "after restart" }) in
  let first = match Log_store.read_tail live with
    | Ok (Written { last = Committed commit; _ }) -> commit
    | _ -> fail "the new withdrawal did not commit"
  in
  let baseline seq =
    Log.Committed { first with seq; at = 212. +. Float.of_int seq;
      basis = first.after; effects = Effects.empty;
      cause = Checkpoint { compacted_lines = 1; archived_entries = 2; formation_segment = None } }
    |> Codec.to_json
  in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 live (fun oc ->
    for i = 2 to Archive.max_detailed_rows + 1 do output oc (baseline i) done);
  let publish () =
    let history = Result.get_ok (Archive.history live) in
    match Archive.write_history ~archive_path history with
    | Ok () -> () | Error detail -> fail detail
  in
  let ledger () = Result.get_ok (Archive.read_for_ledger live ~current:[]) in
  let verify stage =
    let history, journal = ledger () in
    check bool "prior changes remain unknown" false journal.continuous;
    check bool "the surviving sequence is complete" true journal.suffix_covered;
    check (list string) stage [new_owner]
      (List.map (fun (row : Archive.left) -> row.fact.claim) history.left)
  in
  publish ();
  if legacy then (
    let rows = In_channel.with_open_bin archive_path In_channel.input_lines in
    let downgrade raw = match Yojson.Safe.from_string raw with
      | `List [`String "librarian.coverage.v2"; _; _; _; base] -> Yojson.Safe.to_string base
      | `List [`String "librarian.id_counts.v2"; seq; partial; _; _] ->
        Yojson.Safe.to_string (`List [`String "librarian.id_counts.v1"; seq; partial])
      | _ -> raw
    in
    Fs_compat.save_file archive_path (String.concat "\n" (List.map downgrade rows) ^ "\n"));
  verify "interruption before the live rename";
  publish ();
  let replace seq = Out_channel.with_open_bin live (fun oc -> output oc (baseline seq)) in
  replace (Archive.max_detailed_rows + 2);
  verify "first removal was folded out of detail";
  publish ();
  replace (Archive.max_detailed_rows + 3);
  verify "second checkpoint preserves the witness";
  let rows = In_channel.with_open_bin archive_path In_channel.input_lines in
  match rows with
  | old :: recent :: rest ->
    Out_channel.with_open_bin archive_path (fun oc ->
      output_string oc (String.concat "\n" (recent :: old :: rest) ^ "\n"));
    check bool "swapping two valid rows cannot change the witness" false (snd (ledger ())).suffix_covered;
    check bool "do not return an invalid witness" true ((fst (ledger ())).left = []);
    let rejected = Result.get_ok (Archive.history live) in
    check bool "a failed witness check blocks republication" true
      (Result.is_error (Archive.write_history ~archive_path rejected))
  | _ -> fail "expected both inherited and newer removals"
;;

let () =
  run "librarian_archive"
    [ ( "left"
      , [ test_case "ordered memory changes before and after molt" `Quick test_memory_diff_through_compaction
        ; test_case "interrupted v1 fold can be retried" `Quick (test_v1_fold false)
        ; test_case "same timestamp on both sides of a fold" `Quick (test_v1_fold true)
        ; test_case "upgrade an already completed exact v1 fold" `Quick
            (test_v1_fold ~state:`Completed false)
        ; test_case "an imported v1 prefix cannot authorize a withdrawal" `Quick
            (test_v1_fold ~state:`Imported false)
        ; test_case "replay beyond a legacy counter" `Quick
            (test_v1_fold ~frontier:`Behind false)
        ; test_case "recover missing counters at a folded exit" `Quick
            (test_v1_fold ~frontier:`Missing false)
        ; test_case "same time after inherited checkpoint" `Quick
            (test_same_time_after_inherited_checkpoint false)
        ; test_case "bare sidecar from a different observation" `Quick
            (test_same_time_after_inherited_checkpoint true)
        ; test_case "a restarted journal can reuse a sequence from the archive" `Quick
            test_search_reports_only_within_generation_conflicts
        ; test_case "inherited and witnessed removal across folded overlap" `Quick
            (fun () -> test_witness_after_an_imported_fold false)
        ; test_case "interrupted imported legacy fold" `Quick
            (fun () -> test_witness_after_an_imported_fold true)
        ; test_case "what left and why" `Quick test_what_left_and_why
        ; test_case "a fact added again" `Quick test_a_fact_added_again_is_not_left
        ; test_case "a fact the snapshot holds" `Quick test_a_fact_the_snapshot_holds_is_not_left
        ; test_case "lines that do not decode" `Quick test_lines_that_do_not_decode_are_counted
        ; test_case "compact_log preserves promotions across reboot & live-first archive read" `Quick
            test_compact_log_preserves_promotions_across_reboot_and_archive_read
        ; test_case "Eio concurrent compact_log and archive read never deadlocks" `Quick
            test_eio_concurrent_compact_log_and_archive_read
        ] )
    ]
;;
