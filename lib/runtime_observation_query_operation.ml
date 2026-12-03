type t =
  | Read_backlog_snapshot
  | Read_current_task
  | Count_running_keeper_fibers
  | Cursor_stale
  | Board_events
  | Board_stimulus_intake
  | Scheduled_automation
  | Reconcile_read_meta

let to_label = function
  | Read_backlog_snapshot -> "read_backlog_snapshot"
  | Read_current_task -> "read_current_task"
  | Count_running_keeper_fibers -> "count_running_keeper_fibers"
  | Cursor_stale -> "cursor_stale"
  | Board_events -> "board_events"
  | Board_stimulus_intake -> "board_stimulus_intake"
  | Scheduled_automation -> "scheduled_automation"
  | Reconcile_read_meta -> "reconcile_read_meta"
;;
