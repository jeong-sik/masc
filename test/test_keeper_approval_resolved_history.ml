(** Resolved Gate history: the wall-clock window, the row cap, and the counts
    that keep either bound from truncating silently.

    Before this suite the history was a fixed slice of the newest 1280 physical
    audit rows. Because the store interleaves [resolved] rows with far more
    numerous [summary_updated] rows, the number of decisions that survived that
    slice fell as non-resolved traffic grew, and nothing in the payload said
    so. The tests below pin both bounds and the reporting. *)

open Alcotest

module Audit = Keeper_approval.Audit

module AQ = struct
  include Audit

  let list_recent_resolved ~base_path ~now_ts ?limit ?window_minutes () =
    match Audit.list_recent_resolved ~base_path ~now_ts ?limit ?window_minutes () with
    | Ok history -> history
    | Error error -> failwith (Audit.read_error_to_string error)
  ;;
end

let temp_dir () =
  let dir = Filename.temp_file "test_keeper_approval_resolved_history_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

(* Day file for [ts] computed independently of the module under test, mirroring
   the write path ([Dated_jsonl.Store.dated_path], UTC). Seeding through this rather
   than through [AQ.day_string_of_ts] keeps the reader honest: a reader
   that switched to local time would stop finding rows the writer placed here. *)
let audit_day_file ~base_path ts =
  let tm = Unix.gmtime ts in
  let month = Printf.sprintf "%04d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) in
  let dir =
    Filename.concat (Filename.concat base_path ".masc") "audit-approvals"
    |> fun d -> Filename.concat d month
  in
  mkdir_p dir;
  Filename.concat dir (Printf.sprintf "%02d.jsonl" tm.Unix.tm_mday)
;;

let append_row ~base_path ~ts (row : Yojson.Safe.t) =
  let path = audit_day_file ~base_path ts in
  let oc = open_out_gen [ Open_append; Open_creat; Open_wronly ] 0o644 path in
  Fun.protect
    ~finally:(fun () -> close_out oc)
    (fun () -> output_string oc (Yojson.Safe.to_string row ^ "\n"))
;;

let seed_resolved ~base_path ~ts ?(file_ts = ts) ~id ?(keeper = "beta") ?(tool = "tool_execute")
      ?(decision = "approve") ?(source = "auto_judge") ?(extra = []) ()
  =
  let decision_kind, decision_reason =
    if String.equal decision "approve"
    then `String "approve", `Null
    else `String "reject", `String "operator rejected"
  in
  let fields =
    [ "ts", `Float ts
    ; "event", `String "resolved"
    ; "id", `String id
    ; "keeper", `String keeper
    ; "tool", `String tool
    ; "decision", `String decision
    ; "turn_id", `Null
    ; "task_id", `Null
    ; "goal_id", `Null
    ; "actor", `String "operator"
    ; "decision_source", `String source
    ; "authorization_source", `Null
    ; "rule_match", `Null
    ; "source_approval_id", `Null
    ; "decision_kind", decision_kind
    ; "decision_reason", decision_reason
    ; "summary_status", `String "not_requested"
    ; "exact_attempt", `Assoc [ "state", `String "unbound" ]
    ; "summary_attempt_disposition", `Null
    ]
    @ extra
  in
  append_row ~base_path ~ts:file_ts (`Assoc fields)
;;

(* Bulk [summary_updated] rows, written through one handle so a test can afford
   thousands of them. These are the rows that used to crowd decisions out of a
   row-counted scan. *)
let seed_noise ~base_path ~ts ~count =
  let path = audit_day_file ~base_path ts in
  let oc = open_out_gen [ Open_append; Open_creat; Open_wronly ] 0o644 path in
  Fun.protect
    ~finally:(fun () -> close_out oc)
    (fun () ->
      for i = 1 to count do
        let row : Yojson.Safe.t =
          `Assoc
            [ "event", `String "summary_updated"
            ; "id", `String (Printf.sprintf "noise_%d" i)
            ; "ts", `Float ts
            ; "keeper", `String "beta"
            ]
        in
        output_string oc (Yojson.Safe.to_string row ^ "\n")
      done)
;;

let with_store f () =
  let base_path = temp_dir () in
  AQ.For_testing.reset_store ();
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_store ();
      Fs_compat.remove_tree base_path)
    (fun () -> f base_path)
;;

let ids (history : AQ.resolved_history) =
  List.map
    (fun row ->
      match row with
      | `Assoc fields ->
        (match List.assoc_opt "id" fields with
         | Some (`String id) -> id
         | _ -> "<no-id>")
      | _ -> "<not-an-object>")
    history.resolved_rows
;;

let minutes n = float_of_int n *. 60.0

(* Fixed clock: 2026-07-28T03:00:00Z. The function under test takes [now_ts]
   instead of reading the clock, so every window boundary below is exact rather
   than relative to whenever the suite happens to run. *)
let now = 1785207600.0

let fill_decision_window base_path ~ts =
  for n = 1 to Audit.read_recent_max_rows do
    seed_resolved ~base_path ~ts ~id:("later-" ^ string_of_int n) ()
  done
;;

let test_scoped_window_accounts_for_out_of_order_appends base_path =
  let start = now -. minutes 60 in
  (* A writer stamps another decision first but appends it after the edge. *)
  seed_resolved ~base_path ~ts:(start +. 0.01) ~id:"edge" ();
  seed_resolved ~base_path ~ts:(start -. 0.01) ~id:"outside" ();
  fill_decision_window base_path ~ts:(now -. 1.);
  let page minutes =
    match Audit.list_recent_resolved_for_keepers ~scope:All_resolutions ~base_path ~now_ts:now
            ~keepers:[ "beta" ] ~limit:20 ~window_minutes:minutes with
    | Ok history -> history
    | Error error -> fail (Audit.read_error_to_string error)
  in
  check bool "the missing in-window decision is signalled" true
    (page 60).resolved_scan_exhausted;
  check bool "the shorter window was fully covered" false
    (page 30).resolved_scan_exhausted
;;

let test_turn_decisions_survive_queue_noise base_path =
  let turn_ref = Ids.Turn_ref.make ~trace_id:"request-a" ~absolute_turn:7 in
  let operation_id = Keeper_operation_id.of_string "op-7" |> Result.get_ok in
  let origin = Keeper_approval_origin.direct_operation ~operation_id ~turn_ref in
  let extra = ["origin", Keeper_approval_origin.to_yojson origin] in
  let selected () =
    match Audit.list_recent_resolved_where ~base_path ~now_ts:now ~turn_ref:(Some turn_ref)
            ~reads_keeper:(String.equal "beta") ~limit:1 ~window_minutes:60 with
    | Ok history -> history
    | Error error -> fail (Audit.read_error_to_string error)
  in
  seed_resolved ~base_path ~ts:(now -. minutes 5) ~id:"original" ~extra ();
  seed_resolved ~base_path ~ts:(now -. minutes 3) ~id:"other-keeper" ~keeper:"alpha" ~extra ();
  seed_resolved ~base_path ~ts:(now -. minutes 2) ~id:"unattributed" ();
  seed_noise ~base_path ~ts:now ~count:Audit.read_recent_max_rows;
  let first = selected () in
  check (list string) "summary traffic cannot displace the original decision" ["original"] (ids first);
  check bool "only omitted resolutions count" false first.resolved_scan_exhausted;
  fill_decision_window base_path ~ts:now;
  let later = selected () in
  check (list string) "no unrelated decision stands in for an older turn" [] (ids later);
  check bool "the decision window itself was exhausted" true later.resolved_scan_exhausted
;;

let test_scoped_window_follows_retention base_path =
  let previous_day = now -. minutes 1440 in
  (* The newest displaced timestamp belongs to the file removed first. *)
  seed_resolved ~base_path ~file_ts:previous_day ~ts:now ~id:"retired" ();
  seed_resolved ~base_path ~ts:(now -. minutes 60) ~id:"edge" ();
  fill_decision_window base_path ~ts:now;
  let exhausted window_minutes =
    match Audit.list_recent_resolved_for_keepers ~scope:All_resolutions ~base_path ~now_ts:now
            ~keepers:[ "beta" ] ~limit:20 ~window_minutes with
    | Ok history -> history.resolved_scan_exhausted
    | Error error -> fail (Audit.read_error_to_string error)
  in
  check bool "newest omitted timestamp is in the old file" true (exhausted 30);
  Sys.remove (audit_day_file ~base_path previous_day);
  check bool "the removed maximum no longer counts" false (exhausted 30);
  check bool "the retained file still misses its boundary decision" true (exhausted 60)
;;

let test_scoped_history_precedes_pagination base_path =
  let seed keeper age id =
    seed_resolved ~base_path ~ts:(now -. minutes age) ~id ~keeper ()
  in
  seed "alice" 90 "outside";
  seed "alice" 4 "oldest";
  seed "bob" 2 "newest";
  seed "alice" 3 "middle";
  seed_resolved ~base_path ~ts:(now -. minutes 5) ~id:"refusal"
    ~decision:"reject" ~source:"human_operator" ();
  seed_noise ~base_path ~ts:(now -. minutes 1) ~count:2100;
  seed "beta" 0 "other-account";
  let page keepers =
    match
      Audit.list_recent_resolved_for_keepers ~scope:All_resolutions
        ~base_path ~now_ts:now ~keepers ~limit:2 ~window_minutes:60
    with
    | Ok history -> history
    | Error error -> fail (Audit.read_error_to_string error)
  in
  let history = page [ "alice"; "bob"; "alice" ] in
  check (list string) "merge scoped decisions before limit" [ "newest"; "middle" ] (ids history);
  check int "count each authorized match once" 3 history.resolved_matched;
  check bool "another account's traffic cannot exhaust this scan" false history.resolved_scan_exhausted;
  let neighbor = page [ "beta" ] in
  check (list string) "intervening summaries cannot hide a refusal"
    [ "other-account"; "refusal" ] (ids neighbor);
  check bool "summaries do not exhaust the decision window" false neighbor.resolved_scan_exhausted;
  let empty = page [] in
  check int "no names never means the whole workspace" 0 empty.resolved_matched;
  check (list string) "no decisions without ownership" [] (ids empty)
;;

let test_scoped_rejections base_path =
  let start = now -. minutes 1440 in
  let reject keeper id ts =
    seed_resolved ~base_path ~ts ~keeper ~id ~decision:"reject" ~source:"human_operator" ()
  in
  let page limit =
    match Audit.list_recent_resolved_for_keepers ~scope:Rejections ~base_path ~now_ts:now
            ~keepers:[ "alpha"; "beta"; "alpha" ] ~limit ~window_minutes:1440 with
    | Ok history -> history
    | Error error -> fail (Audit.read_error_to_string error)
  in
  reject "beta" "expired" (start -. 1.);
  reject "alpha" "edge" start;
  reject "beta" "second" (now -. 90.);
  reject "beta" "third" (now -. 80.);
  reject "other" "another-owner" (now -. 70.);
  reject "alpha" "future" (now +. 1.);
  fill_decision_window base_path ~ts:(now -. 1.);
  let first = page 2 in
  check (list string) "approvals cannot displace the two newest refusals" [ "third"; "second" ] (ids first);
  check int "count the three authorized refusals before paging" 3 first.resolved_matched;
  check bool "other outcomes leave rejection coverage intact" false first.resolved_scan_exhausted;
  check (list string) "the start of the period is included" [ "third"; "second"; "edge" ] (ids (page 20));
  for i = 1 to Audit.read_recent_max_rows do
    reject "beta" ("new-" ^ string_of_int i) (now -. 0.5)
  done;
  let full = page 20 in
  check bool "older in-period rejections were omitted" true full.resolved_scan_exhausted;
  check int "newest page still available" 20 (List.length full.resolved_rows)
;;

let test_bad_rejection_evidence base_path =
  let unreadable () =
    Result.is_error
      (Audit.list_recent_resolved_for_keepers ~scope:Rejections ~base_path ~now_ts:now
         ~keepers:[ "beta" ] ~limit:20 ~window_minutes:1440)
  in
  let fields =
    [ "keeper", `String "beta"; "event", `String "resolved"; "decision", `String "approve" ]
  in
  append_row ~base_path ~ts:now (`Assoc (("ts", `Float now) :: fields));
  check bool "a display word cannot substitute for a decision kind" true (unreadable ());
  (* Make the invalid first decision too old for a shorter period. *)
  append_row ~base_path ~ts:now (`Assoc (("decision_kind", `String "reject") :: fields));
  check bool "a missing timestamp is not an empty period" true
    (Result.is_error
       (Audit.list_recent_resolved_for_keepers ~scope:Rejections ~base_path ~now_ts:(now +. minutes 10)
          ~keepers:[ "beta" ] ~limit:20 ~window_minutes:5))
;;

let test_scoped_replay base_path =
  (* Two writers with 126 and 41 decisions in one day. The busier writer
     fills its general event window after the last decision. *)
  let limit = Audit.recent_resolved_history_limit in
  let seed keeper count ~first =
    List.init count (fun i ->
      let age = 2 * (count - i - 1) + first in
      let id = Printf.sprintf "%s-%d" keeper i in
      seed_resolved ~base_path ~ts:(now -. minutes age) ~keeper ~id ();
      age, id)
  in
  let decisions = seed "beta" 126 ~first:1 @ seed "alpha" 41 ~first:2 in
  seed_noise ~base_path ~ts:now ~count:Audit.read_recent_max_rows;
  let expected =
    List.sort (fun (a, _) (b, _) -> Int.compare a b) decisions |> List.take limit |> List.map snd
  in
  let window_minutes = Audit.recent_resolved_default_window_minutes in
  let keepers = [ "alpha"; "beta" ] in
  let check_page = function
    | Error error -> fail (Audit.read_error_to_string error)
    | Ok history ->
      check (list string) "latest decisions of both writers" expected (ids history);
      check int "all decisions in scope" (List.length decisions) history.resolved_matched;
      check bool "no decision omitted from the scan" false history.resolved_scan_exhausted
  in
  check_page (Audit.list_recent_resolved_for_keepers ~scope:All_resolutions ~base_path ~now_ts:now
                ~keepers ~limit ~window_minutes);
  check_page (Audit.list_recent_resolved_where ~base_path ~now_ts:now
                ~reads_keeper:(fun keeper -> List.mem keeper keepers)
                ~turn_ref:None ~limit ~window_minutes)
;;

(* The day key follows the audit file layout, which is UTC. 2026-07-27T23:30Z
   is already 2026-07-28 in KST; a local-time key would name the wrong file for
   every such hour. *)
let test_day_key_is_utc () =
  check string "23:30Z stays on the UTC day" "2026-07-27"
    (AQ.day_string_of_ts 1785195000.0);
  check string "00:30Z is the next UTC day" "2026-07-28"
    (AQ.day_string_of_ts 1785198600.0)
;;

(* Seeded newest-first on purpose: file position must not decide the order. The
   audit writer stamps [ts] before it takes the append lock, so concurrent
   resolutions can land out of stamp order. *)
let test_window_excludes_older_decisions base_path =
  seed_resolved ~base_path ~ts:(now -. minutes 10) ~id:"recent" ();
  seed_resolved ~base_path ~ts:(now -. minutes 120) ~id:"two_hours" ();
  seed_resolved ~base_path ~ts:(now -. minutes 1800) ~id:"thirty_hours" ();
  let hour = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:60 () in
  check (list string) "60m window keeps only the recent decision" [ "recent" ] (ids hour);
  check int "60m matched" 1 hour.resolved_matched;
  let day = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:1440 () in
  check (list string) "24h window, newest first" [ "recent"; "two_hours" ] (ids day);
  let week = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:10_080 () in
  check int "7d window reaches all three" 3 week.resolved_matched
;;

(* The regression this suite exists for. The decisions are the OLDEST rows and
   are then buried under 1500 [summary_updated] rows — past the 1280-row slice
   the previous implementation used, so that implementation returned neither
   decision while reporting nothing unusual. The count is chosen to exceed the
   old bound and stay inside the current one. *)
let test_noise_does_not_consume_the_page base_path =
  seed_resolved ~base_path ~ts:(now -. minutes 40) ~id:"decision_a" ();
  seed_resolved ~base_path ~ts:(now -. minutes 30) ~id:"decision_b" ();
  seed_noise ~base_path ~ts:(now -. minutes 20) ~count:1500;
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:1440 () in
  check (list string) "both decisions survive 1500 buried noise rows"
    [ "decision_b"; "decision_a" ] (ids history);
  check int "matched counts decisions, not rows" 2 history.resolved_matched;
  check bool "not truncated" false
    (history.resolved_matched > history.resolved_limit);
  check bool "window was fully covered" false history.resolved_scan_exhausted
;;

(* The second bound must report itself. Past the row cap the scan cannot prove
   it reached the window start, so it says so instead of presenting a partial
   page as the whole window. *)
let test_row_cap_reports_itself base_path =
  seed_resolved ~base_path ~ts:(now -. minutes 30) ~id:"decision" ();
  seed_noise ~base_path ~ts:(now -. minutes 20) ~count:2500;
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:1440 () in
  check bool "row cap is reported, not hidden" true history.resolved_scan_exhausted
;;

let test_limit_caps_rows_and_matched_reports_the_rest base_path =
  for i = 1 to 30 do
    seed_resolved
      ~base_path
      ~ts:(now -. minutes (60 - i))
      ~id:(Printf.sprintf "d%02d" i)
      ()
  done;
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:1440 () in
  check int "returned is capped" 10 (List.length history.resolved_rows);
  check int "matched sees the whole window" 30 history.resolved_matched;
  check int "limit is echoed" 10 history.resolved_limit;
  check bool "page reports truncation" true
    (history.resolved_matched > history.resolved_limit);
  check string "newest first" "d30" (List.hd (ids history))
;;

let test_limit_zero_returns_empty_page base_path =
  seed_resolved ~base_path ~ts:(now -. minutes 5) ~id:"only" ();
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:0 () in
  check (list string) "no rows" [] (ids history);
  check int "matched not claimed" 0 history.resolved_matched;
  check bool "scan not claimed exhausted" false history.resolved_scan_exhausted
;;

let test_resolved_row_missing_current_field_is_rejected base_path =
  let row =
    `Assoc
      [ "ts", `Float (now -. minutes 5)
      ; "event", `String "resolved"
      ; "id", `String "missing-actor"
      ]
  in
  append_row ~base_path ~ts:(now -. minutes 5) row;
  match Audit.list_recent_resolved ~base_path ~now_ts:now () with
  | Error { stage = List_recent_resolved; detail } ->
    check bool "missing current field is named" true (String.length detail > 0)
  | Error _ -> fail "wrong audit read stage"
  | Ok _ -> fail "incomplete resolved row was accepted"
;;

(* The writer puts the admitted origin and the reply route on every approval
   audit row. The reader must take them, and must not take a route it cannot
   decode. *)
let test_resolved_row_with_provenance_is_listed base_path =
  let origin =
    Keeper_approval_origin.from_admission
      Keeper_approval_origin.Unavailable
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:"history-trace" ~absolute_turn:3)
    |> Result.get_ok
  in
  let channel =
    Keeper_continuation_channel.dashboard ~thread_id:"history-thread" |> Result.get_ok
  in
  seed_resolved
    ~base_path
    ~ts:(now -. minutes 5)
    ~id:"with-provenance"
    ~extra:
      [ "origin", Keeper_approval_origin.to_yojson origin
      ; "continuation_channel", Keeper_continuation_channel.to_yojson channel
      ]
    ();
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now () in
  check (list string) "row carrying origin and route is listed" [ "with-provenance" ]
    (ids history)
;;

let test_resolved_row_with_unreadable_route_is_rejected base_path =
  seed_resolved
    ~base_path
    ~ts:(now -. minutes 5)
    ~id:"bad-route"
    ~extra:[ "continuation_channel", `Assoc [ "kind", `String "no-such-channel" ] ]
    ();
  match Audit.list_recent_resolved ~base_path ~now_ts:now () with
  | Error { stage = List_recent_resolved; detail } ->
    check bool "the unreadable key is named" true
      (String_util.contains_substring detail "continuation_channel")
  | Error _ -> fail "wrong audit read stage"
  | Ok _ -> fail "a route that does not decode was accepted"
;;

let test_malformed_jsonl_is_unavailable base_path =
  let path = audit_day_file ~base_path (now -. minutes 5) in
  Out_channel.with_open_gen
    [ Open_append; Open_creat; Open_wronly ]
    0o644
    path
    (fun channel -> output_string channel "{not-json\n");
  match Audit.list_recent_resolved ~base_path ~now_ts:now () with
  | Error { stage = List_recent_resolved; detail } ->
    check bool "physical parse failure is named" true (String.length detail > 0)
  | Error _ -> fail "wrong audit read stage"
  | Ok _ -> fail "malformed audit JSONL was reported as ready"
;;

let test_empty_store_is_an_empty_page base_path =
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now () in
  check (list string) "no rows" [] (ids history);
  check int "matched" 0 history.resolved_matched;
  check int "default window is echoed" AQ.recent_resolved_default_window_minutes
    history.resolved_window_minutes;
  check bool "scan not exhausted" false history.resolved_scan_exhausted
;;

let yojson = testable Yojson.Safe.pretty_print Yojson.Safe.equal

let test_nullable_string_projection_is_literal base_path =
  let approve_ts = now -. minutes 2 in
  let reject_ts = now -. minutes 1 in
  append_row
    ~base_path
    ~ts:approve_ts
    (`Assoc
        [ "event", `String "resolved"
        ; "id", `String "approve-nullable"
        ; "ts", `Float approve_ts
        ; "keeper", `String "beta"
        ; "tool", `String "tool_execute"
        ; "decision", `String "approve"
        ; "turn_id", `Null
        ; "task_id", `Null
        ; "goal_id", `Null
        ; "actor", `Null
        ; "decision_source", `String "auto_judge"
        ; "authorization_source", `Null
        ; "rule_match", `Null
        ; "source_approval_id", `Null
        ; "decision_kind", `String "approve"
        ; "decision_reason", `Null
        ; "summary_status", `String "not_requested"
        ; "exact_attempt", `Assoc [ "state", `String "unbound" ]
        ; "summary_attempt_disposition", `Null
        ]);
  append_row
    ~base_path
    ~ts:reject_ts
    (`Assoc
        [ "event", `String "resolved"
        ; "id", `String "reject-present"
        ; "ts", `Float reject_ts
        ; "keeper", `String "beta"
        ; "tool", `String "outside_text"
        ; "held_tool", `String "tool_execute"
        ; "decision", `String "reject"
        ; "turn_id", `Null
        ; "task_id", `String "task-7"
        ; "goal_id", `String "goal-9"
        ; "actor", `String "operator"
        ; "decision_source", `String "human_operator"
        ; "authorization_source", `Null
        ; "rule_match", `Null
        ; "source_approval_id", `Null
        ; "decision_kind", `String "reject"
        ; "decision_reason", `String "unsafe arguments"
        ; "summary_status", `String "not_requested"
        ; "exact_attempt", `Assoc [ "state", `String "unbound" ]
        ; "summary_attempt_disposition", `Null
        ]);
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:60 () in
  check
    (list yojson)
    "nullable strings project to the literal resolved contract"
    [ `Assoc
        [ "id", `String "reject-present"
        ; "event", `String "resolved"
        ; "keeper_name", `String "beta"
        ; "tool_name", `String "outside_text"
        ; "held_tool", `String "tool_execute"
        ; "decision", `String "reject"
        ; "decision_kind", `String "reject"
        ; "decision_reason", `String "unsafe arguments"
        ; "resolved_at", `Float reject_ts
        ; "turn_id", `Null
        ; "turn_ref", `Null
        ; "task_id", `String "task-7"
        ; "goal_id", `String "goal-9"
        ; "actor", `String "operator"
        ; "decision_source", `String "human_operator"
        ; "summary_status", `String "not_requested"
        ; "exact_attempt", `Assoc [ "state", `String "unbound" ]
        ]
    ; `Assoc
        [ "id", `String "approve-nullable"
        ; "event", `String "resolved"
        ; "keeper_name", `String "beta"
        ; "tool_name", `String "tool_execute"
        ; "held_tool", `Null
        ; "decision", `String "approve"
        ; "decision_kind", `String "approve"
        ; "decision_reason", `Null
        ; "resolved_at", `Float approve_ts
        ; "turn_id", `Null
        ; "turn_ref", `Null
        ; "task_id", `Null
        ; "goal_id", `Null
        ; "actor", `Null
        ; "decision_source", `String "auto_judge"
        ; "summary_status", `String "not_requested"
        ; "exact_attempt", `Assoc [ "state", `String "unbound" ]
        ]
    ]
    history.resolved_rows
;;

let test_judge_evidence_passes_through base_path =
  let summary_status : Yojson.Safe.t =
    `Assoc [ "status", `String "failed"; "reason", `String "quarantined" ]
  in
  let exact_attempt : Yojson.Safe.t = `Assoc [ "state", `String "unbound" ] in
  append_row
    ~base_path
    ~ts:(now -. minutes 5)
    (`Assoc
        [ "event", `String "resolved"
        ; "id", `String "with-judge"
        ; "ts", `Float (now -. minutes 5)
        ; "keeper", `String "beta"
        ; "tool", `String "tool_execute"
        ; "decision", `String "approve"
        ; "turn_id", `Null
        ; "task_id", `Null
        ; "goal_id", `Null
        ; "actor", `String "operator"
        ; "decision_source", `String "auto_judge"
        ; "authorization_source", `Null
        ; "rule_match", `Null
        ; "source_approval_id", `Null
        ; "decision_kind", `String "approve"
        ; "decision_reason", `Null
        ; "summary_status", summary_status
        ; "exact_attempt", exact_attempt
        ; "summary_attempt_disposition", `Null
        ]);
  let history = AQ.list_recent_resolved ~base_path ~now_ts:now ~window_minutes:60 () in
  let member name row =
    match row with
    | `Assoc fields -> Option.value ~default:`Null (List.assoc_opt name fields)
    | _ -> `Null
  in
  let find id =
    List.find (fun row -> member "id" row = `String id) history.resolved_rows
  in
  check
    yojson
    "summary_status passes through"
    summary_status
    (member "summary_status" (find "with-judge"));
  check
    yojson
    "exact_attempt passes through"
    exact_attempt
    (member "exact_attempt" (find "with-judge"))
;;

let test_bounds_are_clamped base_path =
  let over = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:100_000 ~window_minutes:999_999 () in
  check int "limit clamped to the max" AQ.recent_resolved_max_limit over.resolved_limit;
  check int "window clamped to the max" AQ.recent_resolved_max_window_minutes
    over.resolved_window_minutes;
  let under = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:5 ~window_minutes:0 () in
  check int "window clamped to the min" AQ.recent_resolved_min_window_minutes
    under.resolved_window_minutes;
  check int "a limit inside the range is kept" 5 under.resolved_limit
;;

let test_resolved_tail_settled_cache_and_invalidation base_path =
  seed_resolved ~base_path ~ts:(now -. minutes 10) ~id:"r1" ();
  seed_resolved ~base_path ~ts:(now -. minutes 120) ~id:"r2" ();
  seed_noise ~base_path ~ts:(now -. minutes 5) ~count:50;
  Unix.sleepf 0.07;
  let h1 = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:60 () in
  let h2 = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:60 () in
  check (list string) "first settled read" [ "r1" ] (ids h1);
  check (list string) "second settled read" [ "r1" ] (ids h2);
  let wider = AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:180 () in
  check (list string) "wider window filters cached tail live" [ "r1"; "r2" ] (ids wider);
  seed_resolved ~base_path ~ts:(now -. minutes 2) ~id:"r3" ();
  let after_append =
    AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:60 ()
  in
  check (list string) "external append invalidates settled cache immediately"
    [ "r3"; "r1" ] (ids after_append);
  Unix.sleepf 0.07;
  ignore (AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:60 ());
  let day_file = audit_day_file ~base_path (now -. minutes 2) in
  let saved = In_channel.with_open_bin day_file In_channel.input_all in
  let oc = open_out_gen [ Open_append; Open_creat; Open_wronly ] 0o644 day_file in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc "{broken\n");
  (match Audit.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:60 () with
   | Error _ -> ()
   | Ok _ -> fail "malformed JSONL append must invalidate settled cache");
  Out_channel.with_open_bin day_file (fun ch -> output_string ch saved);
  let repaired =
    AQ.list_recent_resolved ~base_path ~now_ts:now ~limit:10 ~window_minutes:60 ()
  in
  check (list string) "repaired day file is not hidden by prior error"
    [ "r3"; "r1" ] (ids repaired)
;;

let () =
  run
    "keeper_approval_resolved_history"
    [ ( "day_key"
      , [ test_case "audit day key is UTC" `Quick test_day_key_is_utc ] )
    ; ( "window"
      , [ test_case "older decisions fall outside the window" `Quick
            (with_store test_window_excludes_older_decisions)
        ; test_case "non-resolved rows do not consume the page" `Quick
            (with_store test_noise_does_not_consume_the_page)
        ; test_case "row cap reports itself" `Quick
            (with_store test_row_cap_reports_itself)
        ] )
    ; ( "bounds"
      , [ test_case "out-of-order writes at the scoped window boundary" `Quick
            (with_store test_scoped_window_accounts_for_out_of_order_appends)
        ; test_case "a turn's decision stays visible through intervening summary writes" `Quick
            (with_store test_turn_decisions_survive_queue_noise)
        ; test_case "retention keeps the remaining omission" `Quick
            (with_store test_scoped_window_follows_retention)
        ; test_case "scope before pagination and counts" `Quick
            (with_store test_scoped_history_precedes_pagination)
        ; test_case "scoped and fleet history retain the same recent decisions" `Quick
            (with_store test_scoped_replay)
        ; test_case "select authorized rejections before both limits" `Quick
            (with_store test_scoped_rejections)
        ; test_case "unknown resolution evidence does not prove absence" `Quick
            (with_store test_bad_rejection_evidence)
        ; test_case "limit caps rows and matched reports the rest" `Quick
            (with_store test_limit_caps_rows_and_matched_reports_the_rest)
        ; test_case "limit zero yields an empty page" `Quick
            (with_store test_limit_zero_returns_empty_page)
        ; test_case "limit and window are clamped" `Quick
            (with_store test_bounds_are_clamped)
        ] )
    ; ( "boundaries"
      , [ test_case "missing current resolved field is rejected" `Quick
            (with_store test_resolved_row_missing_current_field_is_rejected)
        ; test_case "resolved row with origin and route is listed" `Quick
            (with_store test_resolved_row_with_provenance_is_listed)
        ; test_case "resolved row with an unreadable route is rejected" `Quick
            (with_store test_resolved_row_with_unreadable_route_is_rejected)
        ; test_case "malformed JSONL is unavailable" `Quick
            (with_store test_malformed_jsonl_is_unavailable)
        ; test_case "empty store is an empty page" `Quick
            (with_store test_empty_store_is_an_empty_page)
        ] )
    ; ( "projection"
      , [ test_case "nullable strings keep the literal resolved shape" `Quick
            (with_store test_nullable_string_projection_is_literal)
        ] )
    ; ( "judge evidence"
      , [ test_case "judge evidence passes through" `Quick
            (with_store test_judge_evidence_passes_through)
        ; test_case "settled resolved-tail cache invalidates on append or corruption" `Quick
            (with_store test_resolved_tail_settled_cache_and_invalidation)
        ] )
    ]
;;
