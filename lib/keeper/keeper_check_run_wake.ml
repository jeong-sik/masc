module Record = Keeper_check_run_record

(* Long enough for a check's own reason. The record has the whole text. *)
let reason_max_chars = 600

let reason_text text =
  String_util.compact_text ~max_len:reason_max_chars (String_util.sanitize_utf8 text)
;;

let step_text : Keeper_check_box_run.step -> string = function
  | Prepare -> "making the run's folder"
  | Upload_harness -> "sending the harness"
  | Upload_deliverable -> "sending the deliverable"
;;

let steps_text steps = String.concat ", " (Keeper_check_verdict.step_names steps)

let verdict_text : Record.verdict -> string = function
  | Passed -> "passed"
  | Failed { steps; progress = First } -> "failed at " ^ steps_text steps
  | Failed { steps; progress = Shrunk } ->
    Printf.sprintf "failed at %s, only some of the steps of its last recorded failure"
      (steps_text steps)
  | Failed { steps; progress = Unread } ->
    Printf.sprintf
      "failed at %s; the record of check runs did not read whole, so masc could not compare that with earlier failures"
      (steps_text steps)
  | Stopped (By_check reason) ->
    "stopped, for a reason that fixing the work will not mend: " ^ reason_text reason
  | Stopped (Not_shrinking { previous; current }) ->
    Printf.sprintf
      "stopped, because the steps it fails at did not shrink: they were %s, and now they are %s"
      (steps_text previous) (steps_text current)
;;

let ending (registration : Record.registration) : Record.outcome -> string = function
  | Judged { verdict; status = (_ : Unix.process_status) } -> verdict_text verdict
  | Not_judged { reason; status = (_ : Unix.process_status) } ->
    "ended without a verdict: " ^ reason_text reason
  | Timed_out ->
    Printf.sprintf "ended without a verdict: it ran past its limit of %d seconds"
      registration.timeout_sec
  | Box_failed { step; reason } ->
    Printf.sprintf "ended without a verdict: its box failed while %s: %s" (step_text step)
      (reason_text reason)
  | Command_unreached reason ->
    "ended without a verdict: the command's result did not come back from the box: "
    ^ reason_text reason
  | Cancelled By_keeper -> "was cancelled by the Keeper that started it"
  | Cancelled By_operator -> "was cancelled by the operator"
  | Interrupted ->
    "ended without a verdict: it was cut off or its result was lost, and it can be started again"
  | Run_raised reason ->
    "ended without a verdict: masc failed while running it: " ^ reason_text reason
;;

let sentence (run : Record.run) (completion : Record.completion) =
  let registration = run.registration in
  Printf.sprintf "Check %s of group %s on %s (run %s) %s." registration.check
    registration.group registration.task run.run_id
    (ending registration completion.outcome)
;;

type delivery =
  | Queued
  | Held_by_shutdown of Keeper_shutdown_types.Operation_id.t
  | Not_queued of string

(* The row is durable by now. Waking the Keeper only makes it read the row
   sooner. *)
let wake_hint ~base_path ~keeper ~run_id =
  try
    match
      Keeper_registry.wakeup_running ~intent:Keeper_registry.Reactive_signal ~base_path keeper
    with
    | Keeper_registry.Signaled -> ()
    | Deferred_unregistered | Deferred_not_running _ | Deferred_lifecycle _ ->
      Log.Keeper.info ~keeper_name:keeper "check run wake deferred: run %s" run_id
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Keeper.warn ~keeper_name:keeper "check run wake hint failed: run %s: %s" run_id
      (Printexc.to_string exn)
;;

let deliver ~base_path (run : Record.run) (completion : Record.completion) =
  let keeper = run.registration.keeper in
  let finish : Keeper_event_queue.check_run_finish =
    { cr_run_id = run.run_id
    ; cr_sentence = sentence run completion
    ; cr_channel = run.registration.channel
    }
  in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = Keeper_event_queue.check_run_finish_post_id finish
    ; urgency = Immediate
    ; arrived_at = completion.ended_at
    ; payload = Check_run_finished finish
    }
  in
  (* Whether a turn already took the row is read from every day of the
     Keeper's delivery evidence. A day file is named by the clock when the
     row was written, so a clock set back can file the turn before the run's
     start day; a bound at the start would miss it and wake the Keeper again.
     A run ends once, so reading the whole history once per end is cheap. *)
  match
    Keeper_registry_event_queue.enqueue_stimulus_once_durable_result ~base_path keeper
      stimulus
  with
  | Stimulus_enqueued | Stimulus_already_present ->
    wake_hint ~base_path ~keeper ~run_id:run.run_id;
    Queued
  | Stimulus_shutdown_reserved operation_id -> Held_by_shutdown operation_id
  | Stimulus_storage_error detail -> Not_queued detail
;;
