(** Proactive_refresh -- Reusable refresh loop with circuit breaker.

    Runs a [compute] function periodically in a background fiber, storing
    the result via [on_result].  On repeated failures the interval doubles
    (exponential backoff, capped at [max_backoff_s]).  On recovery the
    interval resets and a log message is emitted. *)

type phase =
  | Warm_cache
  | Refresh

type timeout =
  { label : string
  ; phase : phase
  ; timeout_s : float
  ; elapsed_s : float
  }

type failure =
  | Timed_out of timeout
  | Raised of exn

let phase_to_string = function
  | Warm_cache -> "warm_cache"
  | Refresh -> "refresh"
;;

let timeout_detail timeout =
  Printf.sprintf
    "refresh_timeout label=%s phase=%s timeout_s=%.1f elapsed_s=%.1f"
    timeout.label
    (phase_to_string timeout.phase)
    timeout.timeout_s
    timeout.elapsed_s
;;

let failure_message = function
  | Timed_out timeout -> Printf.sprintf "Failure(%S)" (timeout_detail timeout)
  | Raised exn -> Printexc.to_string exn
;;

type config = {
  label : string;
  interval_s : float;
  max_backoff_s : float;
  failure_threshold : int;
  timeout_s : float;
  on_failure : (failure -> unit) option;
  wakeup : unit Eio.Stream.t option;
  wakeup_coalesce_s : float;
  change_read_spacing_s : float;
  live_deadline : (unit -> float option * (unit -> unit)) option;
  warm_delay_s : float;
  warn_first_failure : bool;
}

let default_config ~label ~interval_s =
  {
    label;
    interval_s;
    max_backoff_s = 60.0;
    failure_threshold = 3;
    timeout_s = 10.0;
    on_failure = None;
    wakeup = None;
    wakeup_coalesce_s = 0.0;
    change_read_spacing_s = 0.0;
    live_deadline = None;
    warm_delay_s = 0.0;
    warn_first_failure = true;
  }

let should_reraise_cancel exn =
  match exn with
  | Eio.Cancel.Cancelled _ -> not (Cancel_safe.is_internal_race_cancel exn)
  | _ -> false

let timeout_failure ~config ~phase ~elapsed_s =
  Timed_out
    { label = config.label
    ; phase
    ; timeout_s = config.timeout_s
    ; elapsed_s
    }

let is_power_of_two n = n > 0 && n land (n - 1) = 0

let should_warn_refresh_failure ?(warn_first_failure = true) ~failure_threshold
    consecutive_failures =
  (warn_first_failure && consecutive_failures = 1)
  || consecutive_failures = failure_threshold
  || (consecutive_failures > failure_threshold
      && is_power_of_two consecutive_failures)

let log_dashboard_refresh_failure ~warn message =
  if warn then Log.Dashboard.warn "%s" message
  else Log.Dashboard.debug "%s" message

let log_refresh_failure ~config ~consecutive_failures ~current_interval ~dt failure =
  incr consecutive_failures;
  if !consecutive_failures >= config.failure_threshold then
    current_interval :=
      min config.max_backoff_s (!current_interval *. 2.0);
  let message =
    Printf.sprintf
      "%s refresh failed (%d consecutive, next in %.0fs, %.1fs): %s"
      config.label !consecutive_failures !current_interval dt
      (failure_message failure)
  in
  log_dashboard_refresh_failure message
    ~warn:
      (should_warn_refresh_failure
         ~failure_threshold:config.failure_threshold
         ~warn_first_failure:config.warn_first_failure
         !consecutive_failures)

let notify_failure config failure =
  match config.on_failure with
  | Some f ->
    (* The callback runs inside the refresh fiber. Raising out of it would
       fail [sw] and the switches above it instead of retrying the read. *)
    Cancel_safe.observe
      ~on_exn:(fun exn ->
        Log.Dashboard.error "%s on_failure callback raised: %s" config.label
          (Printexc.to_string exn))
      (fun () -> f failure)
  | None -> ()

let coalesce_changes ~clock ~config stream =
  let coalesce_s = max 0.0 config.wakeup_coalesce_s in
  if coalesce_s > 0.0 then Eio.Time.sleep clock coalesce_s;
  (* Bound the drain to the siblings observed now. Continuous writers must
     not prevent the owed read from starting. *)
  let observed = Eio.Stream.length stream in
  for _ = 1 to observed do
    ignore (Eio.Stream.take_nonblocking stream : unit option)
  done
;;

let start_on_change_or_deadline ~sw ~clock ~changes ~config ~next_deadline
    ~compute ~on_result =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:(config.label ^ " observation") (fun _ ->
      let consecutive_failures = ref 0 in
      let current_interval = ref config.interval_s in
      let previous_changed_read_started = ref None in
      let earliest first second =
        match first, second with
        | None, deadline | deadline, None -> deadline
        | Some first, Some second -> Some (Float.min first second)
      in
      let sleep_until = function
        | None -> Eio.Fiber.await_cancel ()
        | Some at -> Eio.Time.sleep_until clock at
      in
      let rec wait_for_deadline deadline =
        match config.live_deadline with
        | None -> sleep_until deadline
        | Some observe_deadline ->
          let live, await_change = observe_deadline () in
          (match Eio.Fiber.first
             (fun () -> sleep_until (earliest deadline live); `Due)
             (fun () -> await_change (); `Rearm)
           with
           | `Due -> ()
           | `Rearm -> wait_for_deadline deadline)
      in
      (* A change has been taken. Its read starts once the spacing from the
         previous change-driven read has passed, or at [before] (a deadline or
         retry that is already due to read) when that comes first. Changes
         that arrive in the meantime are answered by the same read. The
         initial read and reads owed to a deadline or retry do not open a
         spacing: they are not caused by input pressure. *)
      let admit_changed_read ?before ~wait () =
        let spaced_start =
          match !previous_changed_read_started with
          | Some started when config.change_read_spacing_s > 0.0 ->
              Some (started +. config.change_read_spacing_s)
          | Some _ | None -> None
        in
        Option.iter (fun at -> wait (earliest (Some at) before)) spaced_start;
        coalesce_changes ~clock ~config changes;
        previous_changed_read_started := Some (Eio.Time.now clock)
      in
      let wait_for_observation_deadline deadline =
        match deadline, config.live_deadline with
        | None, None ->
          Eio.Stream.take changes;
          admit_changed_read ~wait:sleep_until ()
        | Some _, _ | None, Some _ ->
          (match Eio.Fiber.first
             (fun () -> wait_for_deadline deadline; `Deadline)
             (fun () -> Eio.Stream.take changes; `Changed)
           with
           | `Deadline -> ()
           | `Changed -> admit_changed_read ?before:deadline ~wait:wait_for_deadline ())
      in
      let wait_for_retry_or_change observed_deadline =
        (* A pending live deadline stays owed after a failure. The retry
           governs the next attempt so an elapsed live deadline cannot spin. *)
        let retry_at = Eio.Time.now clock +. !current_interval in
        let retry_at = match observed_deadline with
          | None -> retry_at | Some deadline -> Float.min retry_at deadline in
        match Eio.Fiber.first
          (fun () -> Eio.Time.sleep_until clock retry_at; `Retry)
          (fun () -> Eio.Stream.take changes; `Changed)
        with
        | `Retry -> ()
        | `Changed -> admit_changed_read ~before:retry_at ~wait:sleep_until ()
      in
      let initial () =
        let changed =
          if config.warm_delay_s > 0.0 then
            Eio.Fiber.first
              (fun () -> Eio.Time.sleep clock config.warm_delay_s; false)
              (fun () -> Eio.Stream.take changes; true)
          else Option.is_some (Eio.Stream.take_nonblocking changes)
        in
        if changed then coalesce_changes ~clock ~config changes
      in
      let attempt phase =
        let started = Time_compat.now () in
        let observed_deadline = ref None in
        let outcome =
          match
            (match
               Watched_work.run
                 ~watcher:(fun () ->
                   Eio.Time.sleep clock config.timeout_s;
                   Error (timeout_failure ~config ~phase
                     ~elapsed_s:(Time_compat.now () -. started)))
                 (fun () -> Ok (compute ()))
             with
             | Ok value ->
                 let deadline = next_deadline value in
                 observed_deadline := deadline;
                 on_result value;
                 Ok deadline
             | Error failure -> Error failure)
          with
          | outcome -> outcome
          | exception exn ->
              if should_reraise_cancel exn then raise exn;
              Error (Raised exn)
        in
        match outcome with
        | Ok deadline ->
            if !consecutive_failures > 0 then
              Log.Dashboard.info "%s observation recovered after %d failures"
                config.label !consecutive_failures;
            consecutive_failures := 0;
            current_interval := config.interval_s;
            Ok deadline
        | Error failure ->
            notify_failure config failure;
            log_refresh_failure ~config ~consecutive_failures ~current_interval
              ~dt:(Time_compat.now () -. started) failure;
            Error !observed_deadline
      in
      let rec loop phase =
        (match attempt phase with
         | Ok deadline -> wait_for_observation_deadline deadline
         | Error deadline -> wait_for_retry_or_change deadline);
        loop Refresh
      in
      initial ();
      loop Warm_cache))
;;

let start_on_change ~sw ~clock ~changes ~config ~compute ~on_result =
  start_on_change_or_deadline ~sw ~clock ~changes ~config
    ~next_deadline:(fun _ -> None) ~compute ~on_result
;;

let start ~sw ~clock ~config:raw_config ~compute ~on_result =
  (* Clamp timeout below interval to prevent overlapping refreshes.
     When timeout >= interval, a timed-out compute runs past the next
     scheduled refresh, causing cascading failures (#7164). *)
  let config =
    if raw_config.timeout_s >= raw_config.interval_s then begin
      let clamped = raw_config.interval_s *. 0.8 in
      Log.Dashboard.warn
        "%s: timeout_s (%.0f) >= interval_s (%.0f), clamping to %.0fs"
        raw_config.label raw_config.timeout_s raw_config.interval_s clamped;
      { raw_config with timeout_s = clamped }
    end else
      raw_config
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Switch.run ~name:(config.label ^ " warm") @@ fun _ ->
    if config.warm_delay_s > 0.0 then begin
      Log.Dashboard.debug "%s warm cache delayed %.0fs" config.label config.warm_delay_s;
      Eio.Time.sleep clock config.warm_delay_s
    end;
    let t0 = Time_compat.now () in
    (try
       (* A warm compute that finished as its window closed is the result. *)
       match
         Watched_work.run
           ~watcher:(fun () ->
             Eio.Time.sleep clock config.timeout_s;
             Error `Timeout)
           (fun () -> Ok (compute ()))
       with
       | Ok v ->
         on_result v;
         Log.Dashboard.info "%s warm cache done (%.1fs)" config.label
           (Time_compat.now () -. t0)
       | Error `Timeout ->
         let dt = Time_compat.now () -. t0 in
         let failure = timeout_failure ~config ~phase:Warm_cache ~elapsed_s:dt in
         notify_failure config failure;
         Log.Dashboard.warn "%s warm cache skipped (%.1fs timeout=%.1fs): %s"
           config.label dt config.timeout_s (failure_message failure)
     with
     | exn ->
       if should_reraise_cancel exn then
         raise exn
       else begin
         let failure = Raised exn in
         notify_failure config failure;
         Log.Dashboard.warn "%s warm cache failed (%.1fs): %s" config.label
           (Time_compat.now () -. t0) (failure_message failure)
       end));
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Switch.run ~name:(config.label ^ " refresh") @@ fun _ ->
    Log.Dashboard.info "starting %s refresh loop" config.label;
    let consecutive_failures = ref 0 in
    let current_interval = ref config.interval_s in
    let wait_for_interval_or_wakeup seconds =
      match config.wakeup with
      | None -> Eio.Time.sleep clock seconds
      | Some stream ->
        let reason =
          Eio.Fiber.first
            (fun () ->
               Eio.Time.sleep clock seconds;
               `Interval)
            (fun () ->
               Eio.Stream.take stream;
               `Wakeup)
        in
        (match reason with
         | `Interval -> ()
         | `Wakeup ->
           let coalesce_s = max 0.0 config.wakeup_coalesce_s in
           if coalesce_s > 0.0 then Eio.Time.sleep clock coalesce_s;
           (* Only consume the siblings observed at the end of this window.
              Concurrent producers must not keep this loop from reaching the
              compute; a wake left in the stream can trigger a later pass. *)
           let observed = Eio.Stream.length stream in
           let siblings = ref 0 in
           for _ = 1 to observed do
             if Option.is_some (Eio.Stream.take_nonblocking stream) then
               incr siblings
           done;
           if !siblings > 0
           then
             Log.Dashboard.debug
               "%s coalesced %d sibling wakeup signal(s) over %.3fs"
               config.label
               !siblings
               coalesce_s)
    in
    let rec loop () =
      let jitter = Random.float (!current_interval *. 0.25) in
      wait_for_interval_or_wakeup (!current_interval +. jitter);
      let t0 = Time_compat.now () in
      (try
         (* A refresh that finished as its window closed is the result. *)
         match
           Watched_work.run
             ~watcher:(fun () ->
               Eio.Time.sleep clock config.timeout_s;
               Error `Timeout)
             (fun () ->
                (* Named per refresh so a tracer attached later still sees it. *)
                Ok (Eio.Switch.run ~name:(config.label ^ " refresh") (fun _ -> compute ())))
         with
         | Ok v ->
         on_result v;
         let dt = Time_compat.now () -. t0 in
         if !consecutive_failures > 0 then
           Log.Dashboard.info "%s refresh recovered after %d failures"
             config.label !consecutive_failures;
         consecutive_failures := 0;
         current_interval := config.interval_s;
         (* Adaptive: if compute took >50% of base interval, double next interval
            to reduce overlap probability when compute is slow *)
         if dt > config.interval_s *. 0.5 then begin
           current_interval :=
             min config.max_backoff_s (config.interval_s *. 2.0);
           Log.Dashboard.info
             "%s: compute %.1fs > 50%% of %.0fs, next interval %.0fs"
             config.label dt config.interval_s !current_interval
         end;
         (* Sub-second refreshes are cache hits — log at debug to reduce noise *)
         if dt >= 1.0 then
           Log.Dashboard.info "%s refreshed (%.1fs)" config.label dt
         else
           Log.Dashboard.debug "%s refreshed (%.1fs)" config.label dt
         | Error `Timeout ->
             let dt = Time_compat.now () -. t0 in
             let failure = timeout_failure ~config ~phase:Refresh ~elapsed_s:dt in
             notify_failure config failure;
             log_refresh_failure ~config ~consecutive_failures ~current_interval
               ~dt failure
       with
       | Eio.Cancel.Cancelled _ as exn when should_reraise_cancel exn -> raise exn
       | exn ->
         let dt = Time_compat.now () -. t0 in
         let failure = Raised exn in
         notify_failure config failure;
         log_refresh_failure ~config ~consecutive_failures ~current_interval
           ~dt failure);
      loop ()
    in
    loop ())

module For_testing = struct
  let should_warn_refresh_failure = should_warn_refresh_failure
end
