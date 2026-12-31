open Wire_common
open Result.Syntax

let patchbay_runs_path = Patchbay_runs_graphql_query.get_path

type canceller =
  | Canceller_keeper
  | Canceller_operator

type failure_ending =
  | Ending_failed
  | Ending_timed_out
  | Ending_box_failed
  | Ending_command_unreached
  | Ending_run_raised

type stop_ending =
  | Ending_stopped
  | Ending_cancelled_by_keeper
  | Ending_cancelled_by_operator
  | Ending_interrupted

type ending =
  | Passed
  | Failed of failure_ending
  | Stopped of stop_ending
  | No_verdict

type progress =
  | Progress_first
  | Progress_shrunk
  | Progress_not_shrinking
  | Progress_unread

type run_status =
  | Running of { stop_requested_by : canceller option }
  | Ended of {
      ended_at_unix : float;
      ending : ending;
      failed_steps : string list;
      progress : progress option;
      sentence : string option;
    }

type check_run = {
  id : string;
  check : string;
  keeper : string;
  task : string;
  runner : string;
  started_at_unix : float;
  timeout_sec : int;
  status : run_status;
}

type group_check_runs =
  | Check_runs_listing of {
      runs : check_run list;
      unreadable_rows : int;
      end_verified : bool;
    }
  | Check_runs_unavailable of { reason : string }

type group_runs = {
  group_id : string;
  group_name : string;
  check_runs : group_check_runs;
}

type snapshot = {
  groups : group_runs list;
}

let equal_canceller a b =
  match a, b with
  | Canceller_keeper, Canceller_keeper | Canceller_operator, Canceller_operator ->
      true
  | Canceller_keeper, Canceller_operator | Canceller_operator, Canceller_keeper ->
      false

let equal_failure_ending a b =
  match a, b with
  | Ending_failed, Ending_failed
  | Ending_timed_out, Ending_timed_out
  | Ending_box_failed, Ending_box_failed
  | Ending_command_unreached, Ending_command_unreached
  | Ending_run_raised, Ending_run_raised ->
      true
  | Ending_failed,
    ( Ending_timed_out | Ending_box_failed | Ending_command_unreached
    | Ending_run_raised )
  | Ending_timed_out,
    ( Ending_failed | Ending_box_failed | Ending_command_unreached
    | Ending_run_raised )
  | Ending_box_failed,
    ( Ending_failed | Ending_timed_out | Ending_command_unreached
    | Ending_run_raised )
  | Ending_command_unreached,
    ( Ending_failed | Ending_timed_out | Ending_box_failed | Ending_run_raised )
  | Ending_run_raised,
    ( Ending_failed | Ending_timed_out | Ending_box_failed
    | Ending_command_unreached ) ->
      false

let equal_stop_ending a b =
  match a, b with
  | Ending_stopped, Ending_stopped
  | Ending_cancelled_by_keeper, Ending_cancelled_by_keeper
  | Ending_cancelled_by_operator, Ending_cancelled_by_operator
  | Ending_interrupted, Ending_interrupted ->
      true
  | Ending_stopped,
    (Ending_cancelled_by_keeper | Ending_cancelled_by_operator | Ending_interrupted)
  | Ending_cancelled_by_keeper,
    (Ending_stopped | Ending_cancelled_by_operator | Ending_interrupted)
  | Ending_cancelled_by_operator,
    (Ending_stopped | Ending_cancelled_by_keeper | Ending_interrupted)
  | Ending_interrupted,
    (Ending_stopped | Ending_cancelled_by_keeper | Ending_cancelled_by_operator) ->
      false

let equal_ending a b =
  match a, b with
  | Passed, Passed | No_verdict, No_verdict -> true
  | Failed x, Failed y -> equal_failure_ending x y
  | Stopped x, Stopped y -> equal_stop_ending x y
  | Passed, (Failed _ | Stopped _ | No_verdict)
  | Failed _, (Passed | Stopped _ | No_verdict)
  | Stopped _, (Passed | Failed _ | No_verdict)
  | No_verdict, (Passed | Failed _ | Stopped _) ->
      false

let equal_progress a b =
  match a, b with
  | Progress_first, Progress_first
  | Progress_shrunk, Progress_shrunk
  | Progress_not_shrinking, Progress_not_shrinking
  | Progress_unread, Progress_unread ->
      true
  | Progress_first, (Progress_shrunk | Progress_not_shrinking | Progress_unread)
  | Progress_shrunk, (Progress_first | Progress_not_shrinking | Progress_unread)
  | Progress_not_shrinking, (Progress_first | Progress_shrunk | Progress_unread)
  | Progress_unread, (Progress_first | Progress_shrunk | Progress_not_shrinking) ->
      false

let decode_canceller : Patchbay_runs_graphql_t.check_run_canceller -> canceller =
  function
  | Patchbay_runs_graphql_t.Keeper -> Canceller_keeper
  | Patchbay_runs_graphql_t.Operator -> Canceller_operator

let decode_ending : Patchbay_runs_graphql_t.check_run_ending -> ending = function
  | Patchbay_runs_graphql_t.Passed -> Passed
  | Patchbay_runs_graphql_t.Failed -> Failed Ending_failed
  | Patchbay_runs_graphql_t.Timed_out -> Failed Ending_timed_out
  | Patchbay_runs_graphql_t.Box_failed -> Failed Ending_box_failed
  | Patchbay_runs_graphql_t.Command_unreached -> Failed Ending_command_unreached
  | Patchbay_runs_graphql_t.Run_raised -> Failed Ending_run_raised
  | Patchbay_runs_graphql_t.Stopped -> Stopped Ending_stopped
  | Patchbay_runs_graphql_t.Cancelled_by_keeper ->
      Stopped Ending_cancelled_by_keeper
  | Patchbay_runs_graphql_t.Cancelled_by_operator ->
      Stopped Ending_cancelled_by_operator
  | Patchbay_runs_graphql_t.Interrupted -> Stopped Ending_interrupted
  | Patchbay_runs_graphql_t.No_verdict -> No_verdict

let decode_progress : Patchbay_runs_graphql_t.check_run_progress -> progress =
  function
  | Patchbay_runs_graphql_t.First -> Progress_first
  | Patchbay_runs_graphql_t.Shrunk -> Progress_shrunk
  | Patchbay_runs_graphql_t.Not_shrinking -> Progress_not_shrinking
  | Patchbay_runs_graphql_t.Unread -> Progress_unread

let decode_status :
    Patchbay_runs_graphql_t.check_run_status -> (run_status, string) result =
  function
  | Patchbay_runs_graphql_t.PatchbayCheckRunRunning { stop_requested_by } ->
      Ok
        (Running
           { stop_requested_by = Option.map decode_canceller stop_requested_by })
  | Patchbay_runs_graphql_t.PatchbayCheckRunEnded
      { ended_at; ending; failed_steps; progress; sentence } ->
      let* ended_at_unix =
        gql_require_finite_float ~field:"patchbay.checkRun.endedAt" ended_at
      in
      Ok
        (Ended
           {
             ended_at_unix;
             ending = decode_ending ending;
             failed_steps;
             progress = Option.map decode_progress progress;
             sentence = nonblank_opt_str sentence;
           })

let decode_check_run (r : Patchbay_runs_graphql_t.check_run) =
  let* id = required_text ~what:"patchbay.checkRun.id" r.id in
  let* check = required_text ~what:"patchbay.checkRun.check" r.check in
  let* keeper = required_text ~what:"patchbay.checkRun.keeper" r.keeper in
  let* started_at_unix =
    gql_require_finite_float ~field:"patchbay.checkRun.startedAt" r.started_at
  in
  let* timeout_sec =
    nonnegative ~what:"patchbay.checkRun.timeoutSec" r.timeout_sec
  in
  let* status = decode_status r.status in
  Ok
    {
      id;
      check;
      keeper;
      task = String.trim r.task;
      runner = String.trim r.runner;
      started_at_unix;
      timeout_sec;
      status;
    }

let decode_group_runs (g : Patchbay_runs_graphql_t.group) =
  let* group_id = required_text ~what:"patchbay.groups.id" g.group_id in
  let* group_name = required_text ~what:"patchbay.groups.name" g.name in
  let* check_runs =
    match g.check_runs with
    | Patchbay_runs_graphql_t.PatchbayCheckRunsListing
        { runs; unreadable_rows; end_verified } ->
        let* unreadable_rows =
          nonnegative ~what:"patchbay.checkRuns.unreadableRows" unreadable_rows
        in
        let* runs = map_result decode_check_run runs in
        Ok (Check_runs_listing { runs; unreadable_rows; end_verified })
    | Patchbay_runs_graphql_t.PatchbayCheckRunsUnavailable { reason } ->
        let* reason = required_text ~what:"patchbay.checkRuns.reason" reason in
        Ok (Check_runs_unavailable { reason })
  in
  Ok { group_id; group_name; check_runs }

let decode_patchbay_runs json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Patchbay_runs_graphql_t.query_root) =
    try
      Ok
        (Patchbay_runs_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("patchbay runs GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("patchbay runs GraphQL JSON error: " ^ msg)
  in
  let* groups = map_result decode_group_runs root.patchbay.groups in
  Ok { groups }
