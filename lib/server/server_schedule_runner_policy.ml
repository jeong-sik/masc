let interval_sec_live () = Env_config_runtime_services.ScheduleRunner.interval_sec_live ()
let interval_sec = Env_config_runtime_services.ScheduleRunner.interval_sec

(* Four missed runner cadences means the production caller has failed to
   observe three complete due windows after the last successful tick. The value
   is surfaced in JSON and does not affect scheduling behavior. *)
let stale_after_sec_live () = interval_sec_live () *. 4.0
let stale_after_sec = interval_sec *. 4.0

let status ~now snapshot =
  Schedule_runner_status.status ~now ~stale_after_sec:(stale_after_sec_live ()) snapshot

let status_json ~now snapshot =
  Schedule_runner_status.snapshot_to_yojson ~now ~stale_after_sec:(stale_after_sec_live ()) snapshot
;;
