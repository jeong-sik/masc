(* The submit–verdict loop measured from task events. Each case hands
   [Dashboard_task_loop.of_events] a small history and checks the counts and
   durations it reports. *)

module E = Workspace_task_loop_event
module L = Masc.Dashboard_task_loop
module Tag = Masc_domain.Task_status_tag
module Verdict = Masc_domain.Completion_verdict_tag

let minute = 60.0
let hour = 60.0 *. minute

(* The window is the ten hours from [t0]; a case places events by minutes
   after [t0]. *)
let t0 = 1_800_000_000.0
let at minutes = t0 +. (minutes *. minute)
let window events = L.of_events ~window_start:t0 ~window_end:(t0 +. (10.0 *. hour)) events

let moved task_id minutes ~from_status ~to_status =
  E.Transition { task_id; at = at minutes; from_status; to_status }
;;

let submitted task_id minutes =
  moved task_id minutes ~from_status:Tag.In_progress ~to_status:Tag.Awaiting_verification
;;

let released task_id minutes = moved task_id minutes ~from_status:Tag.In_progress ~to_status:Tag.Todo
let cancelled task_id minutes = moved task_id minutes ~from_status:Tag.In_progress ~to_status:Tag.Cancelled
let verdict task_id minutes verdict = E.Verdict { task_id; at = at minutes; verdict }
let approved task_id minutes = verdict task_id minutes Verdict.Approved
let rejected task_id minutes = verdict task_id minutes Verdict.Rejected

let durations = Alcotest.(option (triple int (float 0.001) (float 0.001)))

let shown = function
  | None -> None
  | Some { L.samples; p50_s; p90_s } -> Some (samples, p50_s, p90_s)
;;

let test_an_empty_window_measures_nothing () =
  let loop = window [] in
  Alcotest.(check int) "approved" 0 loop.approved;
  Alcotest.(check int) "rejected" 0 loop.rejected;
  Alcotest.check durations "no submission was answered" None (shown loop.submit_to_verdict);
  Alcotest.check durations "no rejection was moved on from" None (shown loop.rejection_to_next_move)
;;

let test_a_verdict_is_timed_from_its_submission () =
  let loop = window [ submitted "a" 0.0; approved "a" 5.0; submitted "b" 10.0; rejected "b" 40.0 ] in
  Alcotest.(check int) "approved" 1 loop.approved;
  Alcotest.(check int) "rejected" 1 loop.rejected;
  Alcotest.check
    durations
    "two verdicts, five and thirty minutes after their submissions"
    (Some (2, 5.0 *. minute, 30.0 *. minute))
    (shown loop.submit_to_verdict);
  Alcotest.(check int) "every verdict had its submission" 0 loop.verdicts_without_submission
;;

(* A verdict answers the latest submission before it, not the first. *)
let test_a_second_verdict_is_timed_from_the_resubmission () =
  let loop =
    window [ submitted "a" 0.0; rejected "a" 10.0; submitted "a" 100.0; approved "a" 102.0 ]
  in
  Alcotest.check
    durations
    "ten minutes, then two"
    (Some (2, 2.0 *. minute, 10.0 *. minute))
    (shown loop.submit_to_verdict)
;;

(* A verdict uses up the submission it answers. A second verdict with no new
   submission between them has nothing to be timed from. *)
let test_a_submission_is_answered_once () =
  let loop = window [ submitted "a" 0.0; rejected "a" 10.0; approved "a" 25.0 ] in
  Alcotest.check
    durations
    "only the first verdict is timed"
    (Some (1, 10.0 *. minute, 10.0 *. minute))
    (shown loop.submit_to_verdict);
  Alcotest.(check int) "the second had no submission of its own" 1 loop.verdicts_without_submission;
  Alcotest.(check int) "an approval ends the rejection: nothing is left unanswered" 0
    loop.after_rejection.unanswered
;;

let test_what_followed_each_rejection () =
  let loop =
    window
      [ submitted "resubmits" 0.0
      ; rejected "resubmits" 1.0
      ; submitted "resubmits" 21.0
      ; submitted "releases" 0.0
      ; rejected "releases" 2.0
      ; released "releases" 8.0
      ; submitted "cancels" 0.0
      ; rejected "cancels" 3.0
      ; cancelled "cancels" 63.0
      ; submitted "silent" 0.0
      ; rejected "silent" 4.0
      ]
  in
  let after = loop.after_rejection in
  Alcotest.(check (list int))
    "resubmitted, released, cancelled, completed, unanswered"
    [ 1; 1; 1; 0; 1 ]
    [ after.resubmitted; after.released; after.cancelled; after.completed; after.unanswered ];
  Alcotest.check
    durations
    "the next move came after 6, 20 and 60 minutes"
    (Some (3, 20.0 *. minute, 60.0 *. minute))
    (shown loop.rejection_to_next_move);
  Alcotest.check
    durations
    "only the resubmission is a rework time"
    (Some (1, 20.0 *. minute, 20.0 *. minute))
    (shown loop.rejection_to_resubmission)
;;

(* A rejected Task is in progress again. A transition that leaves it there is
   not its producer moving on from the rejection. *)
let test_staying_in_progress_is_not_a_move () =
  let loop =
    window
      [ submitted "a" 0.0
      ; rejected "a" 1.0
      ; moved "a" 5.0 ~from_status:Tag.In_progress ~to_status:Tag.In_progress
      ; submitted "a" 31.0
      ]
  in
  Alcotest.check
    durations
    "timed to the resubmission, thirty minutes on"
    (Some (1, 30.0 *. minute, 30.0 *. minute))
    (shown loop.rejection_to_next_move)
;;

let test_events_outside_the_window () =
  let loop =
    window
      [ (* Submitted before the window, judged inside it: counted and timed. *)
        submitted "early-submission" (-30.0)
      ; approved "early-submission" 10.0
        (* Judged before the window: not counted, and its rejection is not
           this window's to follow. *)
      ; submitted "early-verdict" (-60.0)
      ; rejected "early-verdict" (-20.0)
      ; submitted "early-verdict" 15.0
        (* Rejected before the window and never moved since: an older
           window's unanswered rejection, not this one's. *)
      ; submitted "old-silent" (-90.0)
      ; rejected "old-silent" (-80.0)
        (* A verdict whose submission the events do not hold. *)
      ; rejected "no-submission" 20.0
        (* Judged after the window's end. *)
      ; submitted "late" 500.0
      ; approved "late" 700.0
      ]
  in
  Alcotest.(check int) "approved in the window" 1 loop.approved;
  Alcotest.(check int) "rejected in the window" 1 loop.rejected;
  Alcotest.check
    durations
    "only the verdict with a submission is timed"
    (Some (1, 40.0 *. minute, 40.0 *. minute))
    (shown loop.submit_to_verdict);
  Alcotest.(check int) "one verdict had no submission to time from" 1 loop.verdicts_without_submission;
  Alcotest.(check int) "the earlier rejection's resubmission is not counted" 0 loop.after_rejection.resubmitted;
  Alcotest.(check int) "the rejection in the window is still unanswered" 1 loop.after_rejection.unanswered
;;

let test_invalid_instants_do_not_consume_events () =
  let loop =
    window
      [ submitted "orphan" Float.nan
      ; submitted "prior" Float.neg_infinity
      ; approved "prior" 1.
      ; approved "orphan" 2.
      ; submitted "zero" 2.
      ; rejected "zero" 2.
      ; submitted "zero" Float.infinity
      ]
  in
  Alcotest.(check int) "neither invalid submission is a measurement"
    2 loop.verdicts_without_submission;
  Alcotest.check durations "only a real zero-second submission was answered"
    (Some (1, 0., 0.)) (shown loop.submit_to_verdict);
  Alcotest.(check int) "no finite response" 1 loop.after_rejection.unanswered
;;

let test_unsorted_input_keeps_both_closed_endpoints () =
  let events =
    [ rejected "end" 600.
    ; submitted "end" 600.
    ; rejected "start" 0.
    ; submitted "start" 0.
    ; submitted "end" 599.
    ; approved "start" 600.
    ; approved "end" 601.
    ; submitted "start" (-1.)
    ]
  in
  let loop = window events in
  Alcotest.(check int) "first and last seconds included" 2 loop.rejected;
  Alcotest.(check int) "future verdict excluded" 1 loop.approved;
  Alcotest.(check int) "both resubmitted immediately" 2 loop.after_rejection.resubmitted;
  Alcotest.check durations "resubmission follows a rejection at the same instant"
    (Some (2, 0., 0.)) (shown loop.rejection_to_resubmission);
  Alcotest.check durations "submissions paired with each verdict once"
    (Some (3, minute, 600. *. minute)) (shown loop.submit_to_verdict)
;;

let test_events_are_taken_in_time_order () =
  let history = [ submitted "a" 0.0; rejected "a" 10.0; submitted "a" 40.0; approved "a" 45.0 ] in
  let forward = window history
  and backward = window (List.rev history) in
  Alcotest.(check string)
    "the same report whichever way they are handed over"
    (Yojson.Safe.to_string (L.to_json forward))
    (Yojson.Safe.to_string (L.to_json backward))
;;

(* The log stamps rows to the second. A submission and the verdict that
   answers it within that second are told apart by the order they were
   written in. *)
let test_the_same_instant_keeps_the_order_written () =
  let loop = window [ submitted "a" 7.0; rejected "a" 7.0; submitted "a" 7.0; approved "a" 7.0 ] in
  Alcotest.(check (pair int int)) "both verdicts counted" (1, 1) (loop.approved, loop.rejected);
  Alcotest.(check int) "each verdict found the submission before it" 0 loop.verdicts_without_submission;
  Alcotest.check durations "timed as no wait" (Some (2, 0.0, 0.0)) (shown loop.submit_to_verdict);
  Alcotest.(check int) "the rejection was answered by the resubmission" 1 loop.after_rejection.resubmitted
;;

(* Ten durations of 1..10 minutes: the fifth is the median by nearest rank and
   the ninth is the 90th percentile. *)
let test_percentiles_are_by_nearest_rank () =
  let history =
    List.concat_map
      (fun n ->
         let task_id = Printf.sprintf "task-%d" n in
         [ submitted task_id 0.0; approved task_id (Float.of_int n) ])
      [ 1; 2; 3; 4; 5; 6; 7; 8; 9; 10 ]
  in
  Alcotest.check
    durations
    "p50 is the fifth sample and p90 the ninth"
    (Some (10, 5.0 *. minute, 9.0 *. minute))
    (shown (window history).submit_to_verdict)
;;

let test_the_report_as_json () =
  let loop = window [ submitted "a" 0.0; rejected "a" 30.0 ] in
  let json = L.to_json loop in
  let member name = Yojson.Safe.Util.member name json in
  Alcotest.(check int) "rejected" 1 (Yojson.Safe.Util.to_int (member "rejected"));
  Alcotest.(check string)
    "a measured duration"
    {|{"samples":1,"p50_s":1800.0,"p90_s":1800.0}|}
    (Yojson.Safe.to_string (member "submit_to_verdict"));
  Alcotest.(check string)
    "a duration nothing was measured for is null"
    "null"
    (Yojson.Safe.to_string (member "rejection_to_next_move"));
  Alcotest.(check string)
    "what followed the rejections"
    {|{"resubmitted":0,"released":0,"cancelled":0,"completed":0,"unanswered":1}|}
    (Yojson.Safe.to_string (member "after_rejection"))
;;

(* A move made after the window's end is not this window's. The day file a
   window ends in holds the rest of its day, so such rows do reach the
   measurement. *)
let test_a_move_after_the_window_does_not_answer_its_rejection () =
  let loop = window [ submitted "a" 580.0; rejected "a" 590.0; submitted "a" 650.0 ] in
  Alcotest.(check int) "the rejection is the window's" 1 loop.rejected;
  Alcotest.(check int) "the later resubmission is not" 0 loop.after_rejection.resubmitted;
  Alcotest.(check int) "so the rejection ends the window unanswered" 1 loop.after_rejection.unanswered;
  Alcotest.check durations "and no wait is measured for it" None (shown loop.rejection_to_next_move)
;;

(* The reader takes rows the writers wrote. A row of another type is not the
   loop's. A transition or verdict row that does not read is the loop's and
   is reported as unreadable, so a measurement can say it is short. *)
let test_how_a_row_reads () =
  let read json = E.of_json (Yojson.Safe.from_string json) in
  let is_other label json =
    Alcotest.(check bool) label true
      (match read json with
       | E.Not_a_loop_row -> true
       | E.Event _ | E.Unreadable_loop_row -> false)
  in
  let is_unreadable label json =
    Alcotest.(check bool) label true
      (match read json with
       | E.Unreadable_loop_row -> true
       | E.Event _ | E.Not_a_loop_row -> false)
  in
  is_other "another type of row" {|{"type":"task_claim","task":"a","ts":"2026-12-01T00:00:00Z"}|};
  is_other "a row with no type" {|{"task":"a","ts":"2026-12-01T00:00:00Z"}|};
  is_other "a row that is not an object" {|["task_transition"]|};
  is_unreadable
    "a transition with no time"
    {|{"type":"task_transition","task":"a","from_status":"todo","to_status":"claimed"}|};
  is_unreadable
    "a transition to a status that is none"
    {|{"type":"task_transition","task":"a","from_status":"todo","to_status":"paused","ts":"2026-12-01T00:00:00Z"}|};
  is_unreadable
    "a transition that names no Task"
    {|{"type":"task_transition","from_status":"todo","to_status":"claimed","ts":"2026-12-01T00:00:00Z"}|};
  is_unreadable
    "a verdict that is neither word"
    {|{"type":"task_completion_verdict","task_id":"a","verdict":"deferred","ts":"2026-12-01T00:00:00Z"}|};
  Alcotest.(check bool) "a transition the writers would write reads" true
    (match
       read
         {|{"type":"task_transition","task":"a","from_status":"in_progress","to_status":"awaiting_verification","ts":"2026-12-01T00:00:00Z"}|}
     with
     | E.Event (E.Transition { task_id = "a"; to_status = Tag.Awaiting_verification; _ }) -> true
     | E.Event _ | E.Unreadable_loop_row | E.Not_a_loop_row -> false);
  Alcotest.(check bool) "a verdict the writers would write reads" true
    (match
       read {|{"type":"task_completion_verdict","task_id":"a","verdict":"rejected","ts":"2026-12-01T00:00:00Z"}|}
     with
     | E.Event (E.Verdict { task_id = "a"; verdict = Verdict.Rejected; _ }) -> true
     | E.Event _ | E.Unreadable_loop_row | E.Not_a_loop_row -> false)
;;

let with_events f =
  let base_path = Unix.realpath (Filename.temp_dir "masc-task-loop-cache-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = Masc.Workspace.default_config base_path in
  Alcotest.(check string) "workspace stays in the fixture" base_path
    (Unix.realpath config.Masc.Workspace.base_path);
  let location =
    Dated_jsonl.Store.at (Dated_jsonl.Store.root_of_base_path ~base_path)
      Dated_jsonl.Store.Root.Events
  in
  f config location
;;

let read_ok config ~window_start ~window_end =
  match L.read config ~window_start ~window_end with
  | Ok reading -> reading
  | Error err -> Alcotest.fail (Dated_jsonl.read_error_to_string err)
;;

let test_refresh_follows_segments_and_complete_rows () =
  with_events @@ fun config location ->
  let ts = Masc_domain.iso8601_of_unix_seconds t0 in
  let line row = Yojson.Safe.to_string (`Assoc (("ts", `String ts) :: row)) in
  let submitted =
    line [ "type", `String "task_transition"; "task", `String "task-a"
         ; "from_status", `String "in_progress"; "to_status", `String "awaiting_verification" ]
  in
  let verdict value =
    line [ "type", `String "task_completion_verdict"; "task_id", `String "task-a"
         ; "verdict", `String value ]
  in
  let view () = read_ok config ~window_start:t0 ~window_end:t0 in
  Alcotest.(check int) "missing store" 0 (view ()).loop.approved;
  let dated = Dated_jsonl.Store.dated_path location ~ts:t0 in
  let dir = Filename.dirname dated.path in
  Fs_compat.mkdir_p dir;
  let replace body =
    let tmp = dated.path ^ ".new" in
    Out_channel.with_open_bin tmp (fun oc -> output_string oc body);
    Unix.rename tmp dated.path
  in
  let append body =
    Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 dated.path
      (fun oc -> output_string oc body)
  in
  replace (submitted ^ "\n");
  Alcotest.(check int) "new directory" 0 (view ()).loop.rejected;
  let day_prefix = Dated_jsonl.Layout.day_number_of_day_file_name dated.day_file in
  let segment = Dated_jsonl.Layout.rotated_segment_name ~day_prefix ~sequence:1 in
  Unix.rename dated.path (Filename.concat dir segment);
  replace (verdict "rejected" ^ "\n");
  let rejected = (view ()).loop in
  Alcotest.(check int) "rotated submission only once" 1 rejected.rejected;
  Alcotest.check durations "segments retain order at the same instant"
    (Some (1, 0., 0.)) (shown rejected.submit_to_verdict);
  replace (verdict "approved" ^ "\n");
  let approved = (view ()).loop in
  Alcotest.(check int) "same-size replacement" 1 approved.approved;
  Alcotest.(check int) "old verdict went away" 0 approved.rejected;
  append "{broken\n{";
  Alcotest.(check int) "incomplete line is visible" 2 (view ()).unreadable_rows;
  append "}\n";
  let repaired = view () in
  Alcotest.(check int) "completed line counted once" 1 repaired.unreadable_rows;
  Alcotest.(check int) "no replayed approval" 1 repaired.loop.approved
;;

let test_reject_invalid_windows () =
  with_events @@ fun config _ ->
  List.iter (fun (window_start, window_end) ->
    match L.read config ~window_start ~window_end with
    | Error (Dated_jsonl.Invalid_date_range _) -> ()
    | Error err -> Alcotest.fail (Dated_jsonl.read_error_to_string err)
    | Ok _ -> Alcotest.fail "invalid window must not fabricate an empty loop")
    [ t0 +. 1., t0; Float.nan, t0; t0, Float.infinity; Float.neg_infinity, t0; t0, Float.max_float ]
;;

let with_task_log f =
  let base_path = Filename.temp_dir "masc-task-loop-rotation-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = Masc.Workspace.default_config base_path in
  let location =
    Dated_jsonl.Store.at (Masc.Workspace.dated_store_root config) Dated_jsonl.Store.Root.Events
  in
  let store = Dated_jsonl.open_store location in
  let ts = t0 -. 60.0 in
  let path = (Dated_jsonl.Store.dated_path location ~ts).path in
  if not (String.starts_with ~prefix:(Unix.realpath base_path ^ "/")
            (Fs_compat.realpath_lenient path)) then Alcotest.fail "expected an isolated event log";
  let event = `Assoc
       [ "type", `String "task_completion_verdict"
       ; "task_id", `String "rotated"
       ; "verdict", `String "approved"
       ; "ts", `String (Masc_domain.iso8601_of_unix_seconds ts)
       ] in
  let read () =
    match L.read config ~window_start:(t0 -. 600.0) ~window_end:t0 with
    | Ok reading -> reading
    | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  in
  f ~store ~ts ~path ~event ~read
;;

let test_unterminated_verdict () =
  with_task_log @@ fun ~store ~ts ~path ~event ~read ->
  Dated_jsonl.append_at store ~ts (`Assoc []);
  Fs_compat.invalidate_cached_writer path;
  let write bytes =
    Out_channel.with_open_gen [Open_binary; Open_append; Open_wronly] 0 path
      (fun output -> output_string output bytes)
  in
  write (Yojson.Safe.to_string event);
  let pending = read () in
  Alcotest.(check int) "unterminated verdict is still pending" 0 pending.L.loop.approved;
  Alcotest.(check int) "visible as an incomplete row" 1 pending.unreadable_rows;
  write "\n";
  Alcotest.(check int) "newline commits the verdict once" 1 (read ()).L.loop.approved
;;

let test_read_during_rotation () =
  with_task_log @@ fun ~store ~ts ~path ~event ~read ->
  Dated_jsonl.append_at store ~ts event;
  let day_prefix = Dated_jsonl.Layout.day_number_of_day_file_name (Filename.basename path) in
  let segment = Filename.concat (Filename.dirname path)
      (Dated_jsonl.Layout.rotated_segment_name ~day_prefix ~sequence:1) in
  let before_open () =
    Fs_compat.invalidate_cached_writer path;
    Unix.rename path segment
  in
  let reading =
    Dated_jsonl.For_testing.with_before_file_open ~path ~before_open read
  in
  Alcotest.(check bool) "rotation ran before the next file existed" true (Sys.file_exists segment);
  Alcotest.(check int) "read the moved verdict once" 1 reading.L.loop.approved
;;

let test_read_reuses_projection_and_sees_appends_and_faults () =
  with_events @@ fun config location ->
  let store = Dated_jsonl.open_store location in
  let now = t0 in
  let t1 = now -. 120.0 in
  let t2 = now -. 60.0 in
  let t3 = now -. 10.0 in
  let append_transition task_id ts =
    Dated_jsonl.append_at store ~ts
      (`Assoc
         [ "type", `String "task_transition"
         ; "task", `String task_id
         ; "from_status", `String "in_progress"
         ; "to_status", `String "awaiting_verification"
         ; "ts", `String (Masc_domain.iso8601_of_unix_seconds ts)
         ])
  in
  let append_verdict task_id verdict ts =
    Dated_jsonl.append_at store ~ts
      (`Assoc
         [ "type", `String "task_completion_verdict"
         ; "task_id", `String task_id
         ; "verdict", `String verdict
         ; "ts", `String (Masc_domain.iso8601_of_unix_seconds ts)
         ])
  in
  append_transition "t-a" t1;
  append_verdict "t-a" "approved" t2;
  let read_ok = read_ok config in
  let r1 = read_ok ~window_start:(now -. 600.0) ~window_end:(now +. 60.0) in
  Alcotest.(check int) "initial approved" 1 r1.L.loop.L.approved;
  Alcotest.(check int) "initial rejected" 0 r1.L.loop.L.rejected;
  let r2 = read_ok ~window_start:(now -. 590.0) ~window_end:(now +. 70.0) in
  Alcotest.(check bool) "same positions reuse the measured distribution" true
    (Option.is_some r1.loop.submit_to_verdict
     && r1.loop.submit_to_verdict == r2.loop.submit_to_verdict);
  Alcotest.(check int) "warm hit keeps approved" 1 r2.L.loop.L.approved;
  Alcotest.(check (float 0.001)) "warm hit stamps requested window_end" (now +. 70.0) r2.L.loop.L.window_end;
  let before = read_ok ~window_start:t1 ~window_end:(t2 -. 0.5) in
  Alcotest.(check int) "end before verdict" 0 before.L.loop.approved;
  let at_verdict = read_ok ~window_start:t2 ~window_end:t2 in
  Alcotest.(check int) "verdict on both bounds" 1 at_verdict.L.loop.approved;
  Alcotest.check durations "earlier submission still explains boundary verdict"
    (Some (1, t2 -. t1, t2 -. t1)) (shown at_verdict.loop.submit_to_verdict);
  let after = read_ok ~window_start:(t2 +. 0.5) ~window_end:t3 in
  Alcotest.(check int) "start after verdict" 0 after.L.loop.approved;
  append_verdict "t-b" "rejected" t3;
  let r3 = read_ok ~window_start:(now -. 600.0) ~window_end:(now +. 60.0) in
  Alcotest.(check int) "appended rejection visible immediately" 1 r3.L.loop.L.rejected;
  let month_path = Filename.dirname (Dated_jsonl.Store.dated_path location ~ts:t1).path in
  let saved_month = month_path ^ ".saved" in
  Unix.rename month_path saved_month;
  Out_channel.with_open_bin month_path (fun _ -> ());
  Fun.protect
    ~finally:(fun () ->
      Sys.remove month_path;
      Unix.rename saved_month month_path)
    (fun () ->
      match L.read config ~window_start:(now -. 600.0) ~window_end:(now +. 60.0) with
      | Error (Dated_jsonl.Not_a_directory _) -> ()
      | Error
          (( Dated_jsonl.Invalid_offset _
           | Dated_jsonl.Invalid_date_range _
           | Dated_jsonl.Invalid_layout_entry _
           | Dated_jsonl.Non_regular_file _
           | Dated_jsonl.Io_error _ ) as err) ->
        Alcotest.fail ("unexpected error: " ^ Dated_jsonl.read_error_to_string err)
      | Ok _ -> Alcotest.fail "unreadable month dir must not return cached reading");
  let r4 = read_ok ~window_start:(now -. 600.0) ~window_end:(now +. 60.0) in
  Alcotest.(check int) "recovers after restore" 1 r4.L.loop.L.rejected;
  match L.read config ~window_start:(now +. 172_800.0) ~window_end:now with
  | Error (Dated_jsonl.Invalid_date_range _) -> ()
  | Error
      (( Dated_jsonl.Invalid_offset _
       | Dated_jsonl.Not_a_directory _
       | Dated_jsonl.Invalid_layout_entry _
       | Dated_jsonl.Non_regular_file _
       | Dated_jsonl.Io_error _ ) as err) ->
    Alcotest.fail ("expected Invalid_date_range, got " ^ Dated_jsonl.read_error_to_string err)
  | Ok _ -> Alcotest.fail "reversed day range must return Invalid_date_range"
;;

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    "dashboard task loop"
    [ ( "measurement"
      , [ case "an empty window measures nothing" test_an_empty_window_measures_nothing
        ; case "a verdict is timed from its submission" test_a_verdict_is_timed_from_its_submission
        ; case
            "a second verdict is timed from the resubmission"
            test_a_second_verdict_is_timed_from_the_resubmission
        ; case "a submission is answered once" test_a_submission_is_answered_once
        ; case "what followed each rejection" test_what_followed_each_rejection
        ; case "staying in progress is not a move" test_staying_in_progress_is_not_a_move
        ; case "events outside the window" test_events_outside_the_window
        ; case
            "a move after the window does not answer its rejection"
            test_a_move_after_the_window_does_not_answer_its_rejection
        ; case "invalid instants never enter the loop" test_invalid_instants_do_not_consume_events
        ; case "stable endpoints" test_unsorted_input_keeps_both_closed_endpoints
        ; case "events are taken in time order" test_events_are_taken_in_time_order
        ; case "the same instant keeps the order written" test_the_same_instant_keeps_the_order_written
        ; case "percentiles are by nearest rank" test_percentiles_are_by_nearest_rank
        ; case "the report as JSON" test_the_report_as_json
        ] )
    ; "rows", [ case "how a row reads" test_how_a_row_reads ]
    ; "store",
      [ case "rotation before a new file exists" test_read_during_rotation
      ; case "a verdict requires a committed line" test_unterminated_verdict
      ; case "reuse and invalidate on append or fault" test_read_reuses_projection_and_sees_appends_and_faults
      ; case "rotation, replacement and incomplete rows" test_refresh_follows_segments_and_complete_rows
      ; case "invalid windows" test_reject_invalid_windows
      ]
    ]
;;
