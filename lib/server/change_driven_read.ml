type failure =
  | Timed_out of { after_s : float }
  | Raised of exn

let failure_message = function
  | Timed_out { after_s } -> Printf.sprintf "timed out after %.1fs" after_s
  | Raised exn -> Printexc.to_string exn
;;

let should_reraise_cancel = function
  | Eio.Cancel.Cancelled _ as exn -> not (Cancel_safe.is_internal_race_cancel exn)
  | _ -> false
;;

let is_power_of_two n = n > 0 && n land (n - 1) = 0

(* A read that keeps failing warns when its failures double. *)
let log_failure ~label ~failures ~retry_s ~elapsed_s failure =
  let message =
    Printf.sprintf "%s: read failed (%d in a row, next in %.0fs, took %.1fs): %s"
      label failures retry_s elapsed_s (failure_message failure)
  in
  if is_power_of_two failures
  then Log.Dashboard.warn "%s" message
  else Log.Dashboard.debug "%s" message
;;

let earliest a b =
  match a, b with
  | None, other | other, None -> other
  | Some a, Some b -> Some (Float.min a b)
;;

let start ~sw ~clock ~label ~timeout_s ~spacing_s ~changes ~next_deadline ~on_failure
    ~read ~on_result =
  let tell_failure failure =
    (* The callback runs inside the worker. Raising out of it would fail [sw]
       and the switches above it instead of retrying the read. *)
    Cancel_safe.observe
      ~on_exn:(fun exn ->
        Log.Dashboard.error "%s: on_failure raised: %s" label (Printexc.to_string exn))
      (fun () -> on_failure failure)
  in
  (* A deadline the read found stands even when [on_result] raises. *)
  let attempt () =
    let deadline = ref None in
    let outcome =
      match
        Watched_work.run
          ~watcher:(fun () ->
            Eio.Time.sleep clock timeout_s;
            Error (Timed_out { after_s = timeout_s }))
          (fun () -> Ok (read ()))
        |> Result.map (fun value ->
          deadline := next_deadline value;
          on_result value)
      with
      | outcome -> outcome
      | exception exn ->
        if should_reraise_cancel exn then raise exn;
        Error (Raised exn)
    in
    !deadline, outcome
  in
  (* Waits until [due] or a change. A read a change asks for starts no sooner
     than [spacing_s] after the previous one of its kind started, or at [due]
     when that comes first; changes that arrive meanwhile are answered by the
     same read. Returns when the last read a change asked for started. *)
  let await_next ~due ~changed_read_at =
    match
      Eio.Fiber.first
        (fun () ->
          (match due with
           | None -> Eio.Fiber.await_cancel ()
           | Some at -> Eio.Time.sleep_until clock at);
          `Due)
        (fun () ->
          Change_signal.await changes;
          `Changed)
    with
    | `Due -> changed_read_at
    | `Changed ->
      Option.map (fun started -> started +. spacing_s) changed_read_at
      |> Option.iter (fun spaced ->
        Eio.Time.sleep_until clock
          (match due with
           | None -> spaced
           | Some due -> Float.min spaced due));
      Change_signal.clear changes;
      Some (Eio.Time.now clock)
  in
  let rec loop ~failures ~retry_s ~changed_read_at =
    let started = Eio.Time.now clock in
    let deadline, outcome = attempt () in
    match outcome with
    | Ok () ->
      if failures > 0 then
        Log.Dashboard.info "%s: read again after %d failure(s)" label failures;
      let changed_read_at = await_next ~due:deadline ~changed_read_at in
      loop ~failures:0 ~retry_s:Server_observation_retry.initial_delay_s ~changed_read_at
    | Error failure ->
      let failures = failures + 1 in
      let now = Eio.Time.now clock in
      tell_failure failure;
      log_failure ~label ~failures ~retry_s ~elapsed_s:(now -. started) failure;
      let due = earliest deadline (Some (now +. retry_s)) in
      let changed_read_at = await_next ~due ~changed_read_at in
      loop ~failures ~retry_s:(Server_observation_retry.next_delay_s retry_s)
        ~changed_read_at
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:(label ^ " observation") (fun _ ->
      Change_signal.clear changes;
      loop ~failures:0 ~retry_s:Server_observation_retry.initial_delay_s
        ~changed_read_at:None))
;;
