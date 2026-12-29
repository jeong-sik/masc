open Masc
open Test_keeper_tool_call_log_fixture

let invocation ~tool_use_id ~turn ~planned_index =
  Agent_core.Tool_contract.Invocation.create
    ~tool_use_id
    ~turn
    ~completion:Agent_core.Tool_contract.Continue_after_success
    ~schedule:
      { planned_index
      ; batch_index = 0
      ; batch_size = 2
      ; execution_mode = Agent_core.Tool_contract.Concurrent
      }
;;

let carry_output_bytes invocation bytes =
  Keeper_tool_invocation.carry invocation (fun carried ->
    { carried with output_bytes = Some bytes })
;;

let test_what_is_carried_belongs_to_one_invocation () =
  Keeper_tool_call_log.reset_for_testing ();
  let first = invocation ~tool_use_id:"" ~turn:7 ~planned_index:0 in
  let same_blank_id = invocation ~tool_use_id:"" ~turn:7 ~planned_index:1 in
  let repeated_id = invocation ~tool_use_id:"repeated" ~turn:7 ~planned_index:2 in
  let same_in_every_label =
    invocation ~tool_use_id:"repeated" ~turn:7 ~planned_index:2
  in
  let check_bytes name expected invocation =
    Alcotest.(check (option int))
      name
      expected
      (Keeper_tool_invocation.carried invocation).output_bytes
  in
  carry_output_bytes first 11;
  carry_output_bytes same_blank_id 22;
  carry_output_bytes repeated_id 33;
  check_bytes "a call with the same labels carries nothing" None same_in_every_label;
  carry_output_bytes same_in_every_label 44;
  check_bytes "a blank id does not join two calls" (Some 11) first;
  Keeper_tool_invocation.release first;
  check_bytes "a released call carries nothing" None first;
  check_bytes "its sibling keeps its own" (Some 22) same_blank_id;
  check_bytes "so does an earlier call with a repeated id" (Some 33) repeated_id;
  check_bytes "and the later one" (Some 44) same_in_every_label
;;

let test_a_second_note_keeps_the_first () =
  Keeper_tool_call_log.reset_for_testing ();
  let call = invocation ~tool_use_id:"call" ~turn:1 ~planned_index:0 in
  carry_output_bytes call 11;
  Keeper_tool_invocation.carry call (fun carried ->
    { carried with disposition = Some (Tool_result.Deferred ()) });
  let carried = Keeper_tool_invocation.carried call in
  Alcotest.(check (option int)) "the size stays" (Some 11) carried.output_bytes;
  Alcotest.(check (option string))
    "beside the disposition"
    (Some "deferred")
    (Option.map Tool_result.string_of_disposition carried.disposition)
;;

let test_an_abandoned_call_releases_what_it_carried () =
  Keeper_tool_call_log.reset_for_testing ();
  let abandon () =
    carry_output_bytes (invocation ~tool_use_id:"cancelled" ~turn:9 ~planned_index:0) 99
  in
  abandon ();
  Gc.full_major ();
  Gc.full_major ();
  Alcotest.(check int)
    "nothing holds a call that ended without a row"
    0
    (Keeper_tool_invocation.For_testing.carrying ())
;;

(* ── read_window ─────────────────────────── *)

(* [read_window] filters as it reads rather than building the day range and
   filtering after. What it keeps, and in what order, is the contract; the
   store held 40,268 rows in a 24h window on 2026-09-06 and a keeper-scoped
   caller kept 7-19% of them, so what the other 80% cost is the reason the
   read changed and not part of the contract. *)
let test_read_window_keeps_the_keepers_rows_in_order () =
  with_tmp_log (fun () ->
    let log keeper tool =
      Keeper_tool_call_log.log_call
        ~keeper_name:keeper ~tool_name:tool
        ~input:(`Assoc []) ~output_text:"out"
        ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ()
    in
    log "alice" "first";
    log "bob" "between";
    log "alice" "second";
    log "carol" "other";
    log "alice" "third";
    let tools rows =
      List.filter_map (fun row -> Safe_ops.json_string_opt "tool" row) rows
    in
    let alice = Keeper_tool_call_log.read_window ~keeper_name:"alice" ~window_hours:1.0 () in
    Alcotest.(check (list string))
      "the keeper's rows, in the order they were written"
      [ "first"; "second"; "third" ]
      (tools alice);
    let all = Keeper_tool_call_log.read_window ~window_hours:1.0 () in
    Alcotest.(check (list string))
      "no keeper filter keeps every row"
      [ "first"; "between"; "second"; "other"; "third" ]
      (tools all);
    Alcotest.(check int)
      "a keeper that wrote nothing has nothing"
      0
      (List.length
         (Keeper_tool_call_log.read_window ~keeper_name:"dave" ~window_hours:1.0 ()));
    Alcotest.(check int)
      "a non-positive window is empty"
      0
      (List.length (Keeper_tool_call_log.read_window ~window_hours:0.0 ())))
;;

(* ── file_change_tally carries its answer ─────────────── *)

(* The tally is folded from what the store gained since the last call. Two
   things have to hold for that to be safe: the answer must equal what a whole
   read produces, and a row appended between calls must appear. The counts are
   what this checks — a keeper's rows are not file changes in this fixture, so
   [rows_counted] is where they land, and it is the field the endpoint reports
   as "of m calls". *)
(* The stored row is where the file-change projection reads the endpoint
   from. An Edit that named one is placed on that endpoint; the same call
   that named none is a change in the keeper's own tree. *)
let test_a_logged_call_states_the_endpoint_it_named () =
  with_tmp_log (fun () ->
    let module Change = Keeper_tool_call_file_change in
    let log ?endpoint keeper =
      Keeper_tool_call_log.log_call
        ~keeper_name:keeper ~tool_name:"Edit"
        ~input:
          (`Assoc
              [ "file_path", `String "notes.md"
              ; "old_string", `String "a"
              ; "new_string", `String "b"
              ])
        ~output_text:"out" ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ?endpoint ()
    in
    log ~endpoint:"build-box" "alice";
    log "bob";
    let row keeper =
      match Keeper_tool_call_log.read_window ~keeper_name:keeper ~window_hours:1.0 () with
      | [ row ] -> row
      | rows -> Alcotest.failf "expected one row for %s, got %d" keeper (List.length rows)
    in
    let radius_endpoint keeper =
      Yojson.Safe.Util.(row keeper |> member "action_radius" |> member "endpoint")
    in
    Alcotest.(check bool) "the row of a call that named an endpoint states it" true
      (radius_endpoint "alice" = `String "build-box");
    Alcotest.(check bool) "the row of a call that named none states none" true
      (radius_endpoint "bob" = `Null);
    let location keeper =
      match Change.classify (row keeper) with
      | Change.File_change change -> change.Change.location
      | Change.Not_a_file_change -> Alcotest.failf "%s's Edit row is not a file change" keeper
      | Change.Unreadable _ -> Alcotest.failf "%s's Edit row is unreadable" keeper
    in
    (match location "alice" with
     | Change.On_endpoint { endpoint; path } ->
       Alcotest.(check string) "the projection places it on that endpoint" "build-box" endpoint;
       Alcotest.(check string) "with the path the call gave" "notes.md" path
     | Change.In_repo _ | Change.In_bundle _ | Change.At_absolute_path _ ->
       Alcotest.fail "a call that named an endpoint was placed in the keeper's own tree");
    match location "bob" with
    | Change.In_bundle { bundle_path } ->
      Alcotest.(check string) "the call that named none stays in the keeper's tree" "notes.md"
        bundle_path
    | Change.In_repo _ | Change.At_absolute_path _ | Change.On_endpoint _ ->
      Alcotest.fail "a call that named no endpoint left the keeper's own tree")
;;

let test_named_scope_survives_unretained_payload_or_outcome () =
  with_tmp_log (fun () ->
    let module Change = Keeper_tool_call_file_change in
    let path = "repos/masc/notes.md" in
    let record ?(endpoint = "build-box") ~keeper ~wire_outcome content =
      let input = `Assoc [ "path", `String path; "content", `String content ] in
      Keeper_tool_call_log.log_call
        ~keeper_name:keeper ~tool_name:"Write" ~input ~output_text:"out"
        ~wire_outcome ~duration_ms:1.0 ~endpoint ();
      match read_recent ~keeper_name:keeper ~n:1 () with
      | [ row ] -> row
      | _ -> Alcotest.fail "expected exactly one durable row"
    in
    let check_unreadable_location label row =
      match (Change.classify_all [ row ]).unreadable_rows with
      | [ { ur_location = Some (Change.On_endpoint { endpoint; path = received }); _ } ] ->
        Alcotest.(check (pair string string)) label ("build-box", path) (endpoint, received)
      | _ -> Alcotest.failf "%s: expected one unreadable row at the requested endpoint" label
    in
    let large =
      record ~keeper:"alice" ~wire_outcome:Tool_result.Ok
        (String.make (2 * Keeper_tool_call_row.max_output_len) 'x')
    in
    check_unreadable_location "retains named scope when argument preview is truncated" large;
    let unsettled = record ~keeper:"bob" ~wire_outcome:Tool_result.Unknown "small" in
    check_unreadable_location "retains named scope for a call with unknown outcome" unsettled;
    Alcotest.(check (option string)) "retains unknown outcome"
      (Some "unknown") (Safe_ops.json_string_opt "wire_outcome" unsettled);
    let synthetic_secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
    let supplied = synthetic_secret ^ " " ^ String.make 700 'x' in
    let sanitized =
      record ~endpoint:supplied ~keeper:"charlie" ~wire_outcome:Tool_result.Ok "small"
    in
    let radius = Yojson.Safe.Util.member "action_radius" sanitized in
    let preview = Safe_ops.json_string ~default:"" "endpoint" radius in
    Alcotest.(check bool) "retains a bounded endpoint preview" true
      (String.length preview > 0 && String.length preview < String.length supplied);
    Alcotest.(check bool) "does not retain secret-shaped endpoint text" false
      (String_util.contains_substring (Yojson.Safe.to_string sanitized) synthetic_secret))
;;

let test_file_change_tally_matches_a_whole_read () =
  with_tmp_log (fun () ->
    let module Change = Keeper_tool_call_file_change in
    let log keeper tool =
      Keeper_tool_call_log.log_call
        ~keeper_name:keeper ~tool_name:tool
        ~input:(`Assoc []) ~output_text:"out"
        ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ()
    in
    log "alice" "first";
    log "bob" "other";
    log "alice" "second";
    let whole_read keeper =
      Change.classify_all
        (Keeper_tool_call_log.read_window ~keeper_name:keeper ~window_hours:1.0 ())
    in
    let carried = Keeper_tool_call_log.file_change_tally ~keeper_name:"alice" ~window_hours:1.0 () in
    Alcotest.(check int)
      "a first fold equals a whole read"
      (Change.rows_counted (whole_read "alice"))
      (Change.rows_counted carried);
    Alcotest.(check int) "and it saw alice's two rows" 2 (Change.rows_counted carried);
    (* Called again with nothing appended, the carried tally must not double. *)
    let again = Keeper_tool_call_log.file_change_tally ~keeper_name:"alice" ~window_hours:1.0 () in
    Alcotest.(check int) "a repeat call does not re-count" 2 (Change.rows_counted again);
    log "alice" "third";
    let after = Keeper_tool_call_log.file_change_tally ~keeper_name:"alice" ~window_hours:1.0 () in
    Alcotest.(check int) "a row appended between calls appears" 3 (Change.rows_counted after);
    Alcotest.(check int)
      "and still equals a whole read"
      (Change.rows_counted (whole_read "alice"))
      (Change.rows_counted after);
    (* A different keeper and an unfiltered read are separate carried answers. *)
    Alcotest.(check int)
      "bob's own answer"
      1
      (Change.rows_counted
         (Keeper_tool_call_log.file_change_tally ~keeper_name:"bob" ~window_hours:1.0 ()));
    Alcotest.(check int)
      "no keeper filter sees every row"
      4
      (Change.rows_counted (Keeper_tool_call_log.file_change_tally ~window_hours:1.0 ()));
    Alcotest.(check int)
      "a non-positive window is empty"
      0
      (Change.rows_counted (Keeper_tool_call_log.file_change_tally ~window_hours:0.0 ())))
;;

(* The rule the carried tally is reused under. The read that applies it needs
   a clock; this does not, so the aging-out case is checked here.

   The first version of this compared calendar days, which made a one-hour
   window's entry stay valid from the moment it was folded until midnight —
   the answer grew all day instead of trailing an hour behind (#33563 review).
   The floor moving forward is the case that has to invalidate. *)
let test_carried_entry_answers_only_while_nothing_aged_out () =
  let day ts = Jsonl_writer.day_key ~ts in
  let now = 1_788_000_000.0 in
  let hour = 3600.0 in
  let floor_at h = now -. (h *. hour) in
  let answers ~folded_at ~oldest ~asking_at =
    Keeper_tool_call_log.carried_entry_answers
      ~entry_since_ts:folded_at
      ~entry_oldest_row_ts:oldest
      ~since_ts:asking_at
      ~since:(day asking_at)
  in
  (* Folded for a 3h window whose oldest row is 2h old. Asked again a moment
     later: the floor has moved a little, the row is still inside. *)
  Alcotest.(check bool)
    "still inside the window"
    true
    (answers ~folded_at:(floor_at 3.0) ~oldest:(Some (floor_at 2.0))
       ~asking_at:(floor_at 3.0 +. 60.0));
  (* The same entry once the floor has passed that row. This is the case the
     day-keyed version got wrong. *)
  Alcotest.(check bool)
    "the oldest row has aged out"
    false
    (answers ~folded_at:(floor_at 3.0) ~oldest:(Some (floor_at 2.0))
       ~asking_at:(floor_at 1.0));
  (* An entry that counted nothing has nothing to age out. *)
  Alcotest.(check bool)
    "no rows, nothing to drop"
    true
    (answers ~folded_at:(floor_at 3.0) ~oldest:None ~asking_at:(floor_at 1.0));
  (* A floor that went backwards is not this entry's window. *)
  Alcotest.(check bool)
    "the floor moved backwards"
    false
    (answers ~folded_at:(floor_at 1.0) ~oldest:None ~asking_at:(floor_at 3.0));
  (* A day range that no longer starts where the entry read from: files it
     never opened are inside the window now. *)
  let yesterday = now -. (26.0 *. hour) in
  Alcotest.(check bool)
    "the day range moved"
    false
    (Keeper_tool_call_log.carried_entry_answers
       ~entry_since_ts:yesterday ~entry_oldest_row_ts:None
       ~since_ts:(floor_at 1.0) ~since:(day (floor_at 1.0)))
;;

(* A row that has aged out must leave the answer, and the carried tally cannot
   drop it -- an unreadable row has no timestamp to drop it by -- so the entry
   is refolded once the window floor passes a row it counted.

   A test cannot advance the clock, but it does not need to: the floor is
   [now - window_hours], so asking with a shorter window moves the floor
   forward exactly as time would. The cache key includes [window_hours], so
   two lengths are two entries; the third call reuses the first key with the
   floor now past the row it counted, which is the case under test.

   Rows go straight to the store because [log_call] stamps [ts] with the clock
   and this needs rows at chosen times. *)
let test_file_change_tally_drops_rows_that_aged_out () =
  with_tmp_log (fun () ->
    let module Change = Keeper_tool_call_file_change in
    let store =
      match Keeper_tool_call_log.store () with
      | Some store -> store
      | None -> Alcotest.fail "the log has no store"
    in
    let now = Unix.gettimeofday () in
    let write ~ts tool =
      Dated_jsonl.append store
        (`Assoc
           [ "ts", `Float ts
           ; "keeper", `String "alice"
           ; "tool", `String tool
           ; "wire_outcome", `String "ok"
           ])
    in
    let counted ~window_hours =
      Change.rows_counted
        (Keeper_tool_call_log.file_change_tally ~keeper_name:"alice" ~window_hours ())
    in
    let whole_read ~window_hours =
      Change.rows_counted
        (Change.classify_all
           (Keeper_tool_call_log.read_window ~keeper_name:"alice" ~window_hours ()))
    in
    (* One row a minute old, one two hours old -- the same calendar day, so a
       day-keyed cache treats every window below as one entry. *)
    write ~ts:(now -. 60.0) "recent";
    write ~ts:(now -. (2.0 *. 3600.0)) "two-hours-ago";
    Alcotest.(check int) "a 3h window reaches both" 2 (counted ~window_hours:3.0);
    Alcotest.(check int)
      "and agrees with a whole read"
      (whole_read ~window_hours:3.0)
      (counted ~window_hours:3.0);
    (* A floor an hour further forward. The older row is behind it. *)
    Alcotest.(check int) "a 1h window reaches only the recent row" 1 (counted ~window_hours:1.0);
    Alcotest.(check int)
      "and agrees with a whole read"
      (whole_read ~window_hours:1.0)
      (counted ~window_hours:1.0);
    (* Appending inside the shorter window must reach the carried answer. *)
    write ~ts:(now -. 30.0) "newer";
    Alcotest.(check int)
      "a row appended inside the window appears"
      (whole_read ~window_hours:1.0)
      (counted ~window_hours:1.0);
    Alcotest.(check int) "which is two rows" 2 (counted ~window_hours:1.0);
    (* And the longer window still sees everything, from its own entry. *)
    Alcotest.(check int)
      "the longer window is unchanged by the shorter one"
      (whole_read ~window_hours:3.0)
      (counted ~window_hours:3.0))
;;

(* ── read_recent edge cases ─────────────────────────── *)

let test_read_recent_n_zero () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_a"
      ~input:(`Assoc []) ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let result = read_recent ~n:0 () in
    Alcotest.(check int) "n=0 returns empty" 0 (List.length result))

let test_read_recent_n_negative () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_a"
      ~input:(`Assoc []) ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let result = read_recent ~n:(-1) () in
    Alcotest.(check int) "n<0 returns empty" 0 (List.length result))

let test_read_recent_keeper_filter () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"alice" ~tool_name:"tool_x"
      ~input:(`Assoc []) ~output_text:"out"
      ~wire_outcome:Tool_result.Ok ~duration_ms:5.0 ();
    Keeper_tool_call_log.log_call
      ~keeper_name:"bob" ~tool_name:"tool_y"
      ~input:(`Assoc []) ~output_text:"out"
      ~wire_outcome:Tool_result.Ok ~duration_ms:5.0 ();
    let alice_entries = read_recent ~keeper_name:"alice" () in
    let bob_entries = read_recent ~keeper_name:"bob" () in
    let all_entries = read_recent () in
    Alcotest.(check int) "alice gets 1 entry" 1 (List.length alice_entries);
    Alcotest.(check int) "bob gets 1 entry" 1 (List.length bob_entries);
    Alcotest.(check int) "all gets 2 entries" 2 (List.length all_entries))

(* The dashboard /tool-calls handler derives each keeper's slice from one
   shared fleet read instead of per-keeper [read_recent] calls. The
   derivation must be observationally equal to [read_recent]. *)
(* The unfiltered read stops at [n]; the keeper-filtered one still scans past
   it to find [n] matches. Both have to hold at once — dropping the over-scan
   everywhere would silently shorten per-keeper answers, and keeping it
   everywhere reads five times the store for a fleet answer that cannot
   change. *)
let test_unfiltered_read_is_exactly_n_and_filtered_still_finds_n () =
  with_tmp_log (fun () ->
    List.iter
      (fun (keeper, tool) ->
        Keeper_tool_call_log.log_call
          ~keeper_name:keeper ~tool_name:tool
          ~input:(`Assoc []) ~output_text:"out"
          ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ())
      [ ("alice", "t1"); ("bob", "t2"); ("bob", "t3"); ("bob", "t4")
      ; ("bob", "t5"); ("bob", "t6"); ("bob", "t7"); ("bob", "t8")
      ; ("bob", "t9"); ("alice", "t10")
      ];
    let tools rows =
      List.map
        (fun json ->
          match Safe_ops.json_string_opt "tool" json with
          | Some tool -> tool
          | None -> "?")
        rows
    in
    Alcotest.(check (list string))
      "unfiltered read returns exactly the newest n"
      [ "t9"; "t10" ]
      (tools (read_recent ~n:2 ()));
    (* alice's two rows sit at opposite ends of the store; the keeper read
       still returns both. *)
    Alcotest.(check (list string))
      "keeper-filtered read finds n matches across the store"
      [ "t1"; "t10" ]
      (tools (read_recent ~keeper_name:"alice" ~n:2 ())))
;;

let test_exact_agent_core_occurrence_persisted () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k"
      ~tool_name:"tool_a"
      ~input:(`Assoc [])
      ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:1.0
      ~tool_use_id:""
      ~turn:9
      ~planned_index:4
      ~batch_index:2
      ~batch_size:3
      ~execution_mode:Agent_core.Tool_contract.Concurrent
      ();
    match read_recent ~n:1 () with
    | [ entry ] ->
      Alcotest.(check (option string))
        "blank provider id persisted"
        (Some "")
        (Safe_ops.json_string_opt "tool_use_id" entry);
      Alcotest.(check int)
        "turn persisted"
        9
        (Safe_ops.json_int ~default:(-1) "turn" entry);
      Alcotest.(check int)
        "planned index persisted"
        4
        (Safe_ops.json_int ~default:(-1) "planned_index" entry);
      Alcotest.(check int)
        "batch index persisted"
        2
        (Safe_ops.json_int ~default:(-1) "batch_index" entry);
      Alcotest.(check int)
        "batch size persisted"
        3
        (Safe_ops.json_int ~default:(-1) "batch_size" entry);
      Alcotest.(check (option string))
        "execution mode persisted"
        (Some "concurrent")
        (Safe_ops.json_string_opt "execution_mode" entry)
    | _ -> Alcotest.fail "expected exactly one entry")

(* The ordinary path knows the disposition but not the payload, so it cannot
   supply [typed_result]. Before this it supplied nothing and the row carried
   only [success], which cannot tell a policy rejection from a runtime failure
   and cannot represent [Deferred] at all. *)
let test_ordinary_path_disposition_persisted () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"epsilon"
      ~tool_name:"keeper_fs_read"
      ~input:(`Assoc [ "path", `String "lib/runtime.ml" ])
      ~output_text:"refused"
      ~wire_outcome:Tool_result.Error
      ~duration_ms:3.0
      ~disposition:(Tool_result.Failed Tool_result.Policy_rejection)
      ();
    match read_recent ~n:1 () with
    | [ entry ] ->
      Alcotest.(check (option string))
        "the row says which kind of failure"
        (Some "failed")
        (Safe_ops.json_string_opt "disposition" entry)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_file_change_evidence_persists_with_execution_identity () =
  with_tmp_log (fun () ->
    let occurrence =
      Keeper_file_change_evidence.edit_occurrence
        ~old_start_line:2
        ~new_start_line:2
        ~old_string:"old a\nold b"
        ~new_string:"new a\nnew b\nnew c"
    in
    let evidence = Keeper_file_change_evidence.edited [ occurrence ] in
    let execution_id = Ids.Execution_id.of_string "exec-file-change-evidence" in
    Keeper_tool_call_log.log_call
      ~keeper_name:"epsilon"
      ~tool_name:"keeper_fs_edit"
      ~input:(`Assoc [ "path", `String "lib/runtime.ml" ])
      ~output_text:(String.make 5000 'x')
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:3.0
      ~execution_id
      ~file_change_evidence:evidence
      ();
    match read_recent ~n:1 () with
    | [ entry ] ->
      Alcotest.(check (option string))
        "same row keeps canonical execution id"
        (Some "exec-file-change-evidence")
        (Safe_ops.json_string_opt "execution_id" entry);
      let expected =
        Keeper_file_change_evidence.to_yojson evidence |> Yojson.Safe.to_string
      in
      let actual =
        Yojson.Safe.Util.member "file_change_evidence" entry
        |> Yojson.Safe.to_string
      in
      Alcotest.(check string)
        "typed evidence bypasses the truncated output preview"
        expected
        actual
    | _ -> Alcotest.fail "expected exactly one file change entry")
;;

let test_board_evidence_survives_failed_wire_and_truncated_output () =
  with_tmp_log (fun () ->
    let fact = board_comment_fact 'a' in
    let metadata = `Assoc [ "producer", Board_tool_evidence.metadata fact ] in
    let typed_result = Tool_result.make_ok ~tool_name:"masc_board_comment"
        ~start_time:(Tool_timing.start ()) ~metadata ~data:(`String "committed") () in
    Keeper_tool_call_log.log_call
      ~keeper_name:"epsilon" ~tool_name:"masc_board_comment"
      ~input:(`Assoc []) ~output_text:(String.make 8000 'x')
      ~wire_outcome:Tool_result.Error ~duration_ms:3.0 ~typed_result
      ~execution_id:(Ids.Execution_id.of_string "exec-board-evidence")
      ~trace_id:"trace-board-evidence" ~keeper_turn_id:17 ();
    match read_recent ~keeper_name:"epsilon" () with
    | [ row ] ->
      let open Yojson.Safe.Util in
      Alcotest.(check string) "the producer fact is not a preview"
        (Board_tool_evidence.to_yojson fact |> Yojson.Safe.to_string)
        (member "board_action_evidence" row |> Yojson.Safe.to_string);
      Alcotest.(check string) "same canonical execution row" "exec-board-evidence"
        (row |> member "execution_id" |> to_string);
      Alcotest.(check int) "same physical Keeper turn" 17
        (row |> member "keeper_turn_id" |> to_int);
      Alcotest.(check string) "write completion is retained" "completed"
        (row |> member "disposition" |> to_string);
      Alcotest.(check string) "wire delivery failure is independent" "error"
        (row |> member "wire_outcome" |> to_string);
      Alcotest.(check bool) "opaque output was bounded" true
        (String.length (row |> member "output" |> to_string) < 8000)
    | _ -> Alcotest.fail "expected the exact Board execution row")

let test_post_receipt_and_one_shot () =
  with_tmp_log (fun () ->
    let send keeper_name tool_name source output_text =
      let metadata = Keeper_gate.authorization_metadata { source; audit_receipts = [] } in
      let typed_result = Tool_result.make_ok ~tool_name ~start_time:(Tool_timing.start ())
          ~metadata ~data:(`String output_text) () in
      Keeper_tool_call_log.log_call ~keeper_name ~tool_name ~input:(`Assoc [])
        ~output_text ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ~typed_result
        ~trace_id:"trace-post" ~keeper_turn_id:5 ();
      match read_recent ~keeper_name () with
      | [row] -> row
      | _ -> Alcotest.fail "expected exactly one recorded call"
    in
    let tool = "keeper_surface_post" in
    let shot = Keeper_gate.One_shot_resolution "approved-post" in
    let ack = Keeper_surface_post.ok_json ~surface:"slack" ~message_id:"issued-id" () in
    let posted = send "sender" tool shot ack in
    let reference = Safe_ops.json_string_opt "post_approval_ref" in
    Alcotest.(check (option string)) "the call retains only the opaque reference"
      (Some (Agent_core_sha256.hex "approved-post")) (reference posted);
    let confirmation row = Option.map (fun (p : Keeper_surface_post.posted) ->
        p.service, p.has_receipt) (Keeper_surface_post.recorded_post row) in
    Alcotest.(check (option (pair string bool))) "connector issued a receipt"
      (Some ("slack", true)) (confirmation posted);
    let report = send "unbound" tool Keeper_gate.Workspace_always_allow
        (Keeper_surface_post.ok_json ~surface:"slack" ()) in
    Alcotest.(check (option (pair string bool))) "no invented provider id"
      (Some ("slack", false)) (confirmation report);
    let foreign = send "other" "different-tool" shot ack in
    Alcotest.(check bool) "a foreign tool or blanket policy cannot claim a one-shot"
      true (reference report = None && reference foreign = None && confirmation foreign = None);
    let replace key value = match posted with
      | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
      | _ -> Alcotest.fail "expected an object"
    in
    List.iter (fun row ->
        Alcotest.(check bool) "no confirmation" true (confirmation row = None))
      [ replace "disposition" (`String "deferred")
      ; replace "record_kind" (`String "lifecycle_event")
      ; replace "output" (`String "{")
      ; replace "output" (`String (Keeper_surface_post.ok_json ~surface:"dashboard" ()))
      ; replace "output" (`String (Keeper_surface_post.ok_json ~surface:"slack" ~message_id:" " ())) ])
;;

let test_foreign_board_metadata_is_not_a_board_write () =
  with_tmp_log (fun () ->
    let typed_result = Tool_result.make_ok ~tool_name:"lane-addon-forged"
        ~start_time:(Tool_timing.start ())
        ~metadata:(Board_tool_evidence.metadata (board_comment_fact 'a')) () in
    Keeper_tool_call_log.log_call ~keeper_name:"epsilon" ~tool_name:"lane-addon-forged"
      ~input:(`Assoc []) ~output_text:"foreign metadata" ~wire_outcome:Tool_result.Ok
      ~duration_ms:1.0 ~typed_result ();
    match read_recent ~keeper_name:"epsilon" () with
    | [ row ] ->
      let json = Yojson.Safe.Util.member "board_action_evidence" row in
      Alcotest.(check string) "foreign evidence stays visible as invalid" "invalid"
        Yojson.Safe.Util.(json |> member "kind" |> to_string);
      (match Board_tool_evidence.of_yojson json with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "an Add-on manufactured a host Board write")
    | _ -> Alcotest.fail "expected the foreign tool's own row")

let test_row_without_a_typed_outcome_writes_unknown_wire_outcome () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"epsilon"
      ~tool_name:"keeper_fs_read"
      ~input:(`Assoc [])
      ~output_text:"ok"
      ~wire_outcome:Tool_result.Unknown
      ~duration_ms:1.0
      ();
    match read_recent ~n:1 () with
    | [ entry ] ->
      Alcotest.(check (option string))
        "no disposition is written when none was known"
        None
        (Safe_ops.json_string_opt "disposition" entry);
      Alcotest.(check (option string))
        "an unobserved wire outcome is explicit"
        (Some "unknown")
        (Safe_ops.json_string_opt "wire_outcome" entry);
      Alcotest.(check bool)
        "no parallel success shadow is persisted"
        false
        (match entry with
         | `Assoc fields -> List.mem_assoc "success" fields
         | _ -> false);
      Alcotest.(check bool)
        "an unobserved call states no action radius"
        false
        (match entry with
         | `Assoc fields -> List.mem_assoc "action_radius" fields
         | _ -> false)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_file_change_tally_does_not_recount_rotated_rows () =
  with_tmp_log (fun () ->
    let module Change = Keeper_tool_call_file_change in
    let store = log_store () in
    let row tool = `Assoc
      ["keeper", `String "alice"; "tool", `String tool
      ; "ts", `Float (Unix.gettimeofday ())] in
    let append tool = ignore (Dated_jsonl.append_rotating store
      ~max_current_file_bytes:1 (row tool) : Dated_jsonl.append_outcome) in
    append "first";
    let count () = Change.rows_counted
      (Keeper_tool_call_log.file_change_tally ~keeper_name:"alice" ~window_hours:1.0 ()) in
    Alcotest.(check int) "first row counted once" 1 (count ());
    append "second";
    Alcotest.(check int) "rotation retains both rows once" 2 (count ());
    Alcotest.(check int) "unchanged read does not replay a segment" 2 (count ()))
;;

let suites =
  [ ( "invocation observation"
    , [ Alcotest.test_case
            "what is carried belongs to one invocation"
            `Quick
            test_what_is_carried_belongs_to_one_invocation
      ; Alcotest.test_case
            "a second note keeps the first"
            `Quick
            test_a_second_note_keeps_the_first
      ; Alcotest.test_case
            "an abandoned call releases what it carried"
            `Quick
            test_an_abandoned_call_releases_what_it_carried
      ] )
  ; ( "file_change_tally"
    , [ eio_test "a logged call states the endpoint it named"
            test_a_logged_call_states_the_endpoint_it_named
      ; eio_test "named scope survives unretained payload or outcome"
            test_named_scope_survives_unretained_payload_or_outcome
      ; eio_test "matches a whole read and sees appends"
            test_file_change_tally_matches_a_whole_read
      ; eio_test "carried tally does not recount rotated rows"
            test_file_change_tally_does_not_recount_rotated_rows
      ; Alcotest.test_case "a carried entry answers only while nothing aged out"
            `Quick test_carried_entry_answers_only_while_nothing_aged_out
      ; eio_test "drops rows that aged out of the window"
            test_file_change_tally_drops_rows_that_aged_out
      ] )
  ; ( "read_window"
    , [ eio_test "keeps the keeper's rows in order"
            test_read_window_keeps_the_keepers_rows_in_order
      ] )
  ; ( "read_recent"
    , [ eio_test "n=0 returns []" test_read_recent_n_zero
      ; eio_test "n<0 returns []" test_read_recent_n_negative
      ; eio_test "keeper filter" test_read_recent_keeper_filter
      ; eio_test "unfiltered read is exactly n; filtered still finds n"
            test_unfiltered_read_is_exactly_n_and_filtered_still_finds_n
      ; eio_test "exact AGENT_CORE occurrence" test_exact_agent_core_occurrence_persisted
      ; eio_test "ordinary path disposition"
            test_ordinary_path_disposition_persisted
      ; eio_test "file evidence shares the execution identity row"
            test_file_change_evidence_persists_with_execution_identity
      ; eio_test "Board evidence survives failed wire and bounded output"
            test_board_evidence_survives_failed_wire_and_truncated_output
      ; eio_test "a completed post distinguishes one-shot use from a provider receipt"
            test_post_receipt_and_one_shot
      ; eio_test "foreign MCP metadata cannot manufacture Board writes"
            test_foreign_board_metadata_is_not_a_board_write
      ; eio_test "no typed outcome writes unknown wire outcome"
            test_row_without_a_typed_outcome_writes_unknown_wire_outcome
      ] )
  ]
