(** Strict wire codec for Patchbay group check runs read via GraphQL
    [Query.patchbay].

    All status and outcome variants are closed sums. Malformed payloads,
    unknown GraphQL union tags or enums, negative counts, blank required
    identifiers, and non-finite timestamps return [Error] without silent
    defaults. *)

val patchbay_runs_path : string
(** [GET /graphql] path of [Query.patchbay] selecting [groups[].checkRuns]. *)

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

val equal_canceller : canceller -> canceller -> bool
val equal_failure_ending : failure_ending -> failure_ending -> bool
val equal_stop_ending : stop_ending -> stop_ending -> bool
val equal_ending : ending -> ending -> bool
val equal_progress : progress -> progress -> bool

val decode_patchbay_runs : Yojson.Safe.t -> (snapshot, string) result
