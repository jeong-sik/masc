module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type task_loop_window =
  | Tlw_day
  | Tlw_week
  | Tlw_month
[@@deriving enumerate]

let task_loop_window_name = function
  | Tlw_day -> "DAY"
  | Tlw_week -> "WEEK"
  | Tlw_month -> "MONTH"

let days_of_task_loop_window = function
  | Tlw_day -> 1
  | Tlw_week -> 7
  | Tlw_month -> 30

(* ------------------------------------------------------------------------- *)
(* Task loop                                                                 *)
(* ------------------------------------------------------------------------- *)

type task_loop_snapshot_view = {
  tl_window_days : int;
  tl_generated_at : string;
  tl_loop : Dashboard_task_loop.t;
  tl_unreadable_rows : int;
}

type task_loop_unreadable_view = {
  tlu_window_days : int;
  tlu_generated_at : string;
  tlu_error : string;
}

let task_loop_window_arg_typ =
  Arg.enum "TaskLoopWindow"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (task_loop_window_name v) ~value:v)
         all_of_task_loop_window)

let task_loop_durations_typ =
  Schema.obj "TaskLoopDurations"
    ~fields:
      [ Schema.field "samples"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Dashboard_task_loop.durations) -> d.samples)
      ; Schema.field "p50Seconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Dashboard_task_loop.durations) -> d.p50_s)
      ; Schema.field "p90Seconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Dashboard_task_loop.durations) -> d.p90_s)
      ]

let task_loop_after_rejection_typ =
  Schema.obj "TaskLoopAfterRejection"
    ~fields:
      [ Schema.field "resubmitted"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.resubmitted)
      ; Schema.field "released"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.released)
      ; Schema.field "cancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.cancelled)
      ; Schema.field "completed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.completed)
      ; Schema.field "unanswered"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Dashboard_task_loop.after_rejection) ->
            a.unanswered)
      ]

let task_loop_snapshot_typ =
  Schema.obj "TaskLoopSnapshot"
    ~fields:
      [ Schema.field "windowDays"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_window_days)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_generated_at)
      ; Schema.field "windowStart"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            Masc_domain.iso8601_of_unix_seconds s.tl_loop.window_start)
      ; Schema.field "windowEnd"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            Masc_domain.iso8601_of_unix_seconds s.tl_loop.window_end)
      ; Schema.field "approved"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_loop.approved)
      ; Schema.field "rejected"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_loop.rejected)
      ; Schema.field "submitToVerdict"
          ~typ:task_loop_durations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.submit_to_verdict)
      ; Schema.field "verdictsWithoutSubmission"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.verdicts_without_submission)
      ; Schema.field "rejectionToNextMove"
          ~typ:task_loop_durations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.rejection_to_next_move)
      ; Schema.field "rejectionToResubmission"
          ~typ:task_loop_durations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.rejection_to_resubmission)
      ; Schema.field "afterRejection"
          ~typ:(Schema.non_null task_loop_after_rejection_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) ->
            s.tl_loop.after_rejection)
      ; Schema.field "unreadableRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : task_loop_snapshot_view) -> s.tl_unreadable_rows)
      ]

let task_loop_unreadable_typ =
  Schema.obj "TaskLoopUnreadable"
    ~fields:
      [ Schema.field "windowDays"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : task_loop_unreadable_view) -> u.tlu_window_days)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : task_loop_unreadable_view) -> u.tlu_generated_at)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : task_loop_unreadable_view) -> u.tlu_error)
      ]

let task_loop_result_typ : (Graphql_request_context.ctx, [ `TaskLoopResult ]) Schema.abstract_typ =
  Schema.union "TaskLoopResult"

let task_loop_as_snapshot =
  Schema.add_type task_loop_result_typ task_loop_snapshot_typ

let task_loop_as_unreadable =
  Schema.add_type task_loop_result_typ task_loop_unreadable_typ

let load_task_loop_result (config : Workspace_utils.config)
    (window : task_loop_window) =
  let now = Unix.gettimeofday () in
  let days = days_of_task_loop_window window in
  let generated_at = Masc_domain.iso8601_of_unix_seconds now in
  let window_start = now -. (Float.of_int days *. Masc_time_constants.day) in
  match Dashboard_task_loop.read config ~window_start ~window_end:now with
  | Ok { loop; unreadable_rows } ->
      task_loop_as_snapshot
        {
          tl_window_days = days;
          tl_generated_at = generated_at;
          tl_loop = loop;
          tl_unreadable_rows = unreadable_rows;
        }
  | Error error ->
      task_loop_as_unreadable
        {
          tlu_window_days = days;
          tlu_generated_at = generated_at;
          tlu_error = Dated_jsonl.read_error_to_string error;
        }
