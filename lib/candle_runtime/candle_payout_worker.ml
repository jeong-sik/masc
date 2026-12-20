(* One in-flight appraisal per Goal. Durable obligations/candidates remain in
   the ledger; these owners only coordinate scheduling inside this process. *)
type wake_reason = Event | Pulse
type owner = {
  waiting : Candle_payout.waiting;
  mutable in_flight : bool;
  mutable rejected : bool;
  mutable event_queued : bool;
}
type runtime = {
  config : Workspace_utils_backend_setup.config;
  appraise : Candle_appraisal.runner;
  appraiser_declaration_changed : unit -> bool;
  mutable payout_policy : Candle_config.payout_policy option;
  wake : Eio.Condition.t;
  progress : Eio.Condition.t;
  pending : bool Atomic.t;
  event : bool Atomic.t;
  mutable scanning : bool;
  owners : (string, owner) Hashtbl.t;
  reported_holds : (string, Candle_payout.window_issue list) Hashtbl.t;
}
let active : runtime option Atomic.t = Atomic.make None
let request_pass runtime reason =
  (match reason with Event -> Atomic.set runtime.event true | Pulse -> ());
  Atomic.set runtime.pending true;
  Eio.Condition.broadcast runtime.wake
let request reason = match Atomic.get active with None -> () | Some runtime -> request_pass runtime reason
let wake () = request Event
let pulse () = request Pulse
let report = function
  | Candle_appraise.Settled goal_id -> Log.Candle.info "payout settled goal_id=%s" goal_id
  | Candle_appraise.Superseded _ -> ()
  | Candle_appraise.Rejected {goal_id;detail} -> Log.Candle.warn "appraisal rejected, awaiting payout event goal_id=%s: %s" goal_id detail
  | Candle_appraise.Retry_later {goal_id;detail} -> Log.Candle.warn "appraisal pending goal_id=%s: %s" goal_id detail
let launch ~sw runtime owner =
  owner.in_flight <- true;
  owner.event_queued <- false;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Fun.protect ~finally:(fun () ->
      owner.in_flight <- false;
      Eio.Condition.broadcast runtime.progress) (fun () ->
      let outcome = Candle_appraise.settle_one ~now:Time_compat.now ~appraise:runtime.appraise
        ~base_path:runtime.config.base_path owner.waiting in
      report outcome;
      (match outcome with
       | Candle_appraise.Settled _ ->
         Hashtbl.remove runtime.owners owner.waiting.goal_id;
         request_pass runtime Event
       | Candle_appraise.Superseded _ -> Hashtbl.remove runtime.owners owner.waiting.goal_id
       | Candle_appraise.Rejected _ -> owner.rejected <- true
       | Candle_appraise.Retry_later _ -> owner.rejected <- false);
      (* Only an event can release semantic or execution rejection. A pulse received during
         the call cannot turn a later rejection into an immediate retry loop. *)
      if owner.event_queued then request_pass runtime Event);
    `Stop_daemon)
type pass_result = Scanned | Deferred of wake_reason
let report_existing_holds runtime outcomes =
  let seen = Hashtbl.create (List.length outcomes) in
  List.iter (function
    | Candle_candidates.Held_window {goal_id;issues;recorded} ->
      Hashtbl.replace seen goal_id ();
      if Hashtbl.find_opt runtime.reported_holds goal_id <> Some issues && not recorded then
        Log.Candle.warn "payout window held goal_id=%s: %s" goal_id
          (String.concat "; " (List.map Candle_payout.window_issue_to_string issues));
      Hashtbl.replace runtime.reported_holds goal_id issues
    | Candle_candidates.Wrote_candidates {goal_id} | Wrote_unattributed {goal_id}
    | Already_prepared {goal_id} | Superseded {goal_id} | Waiting_task {goal_id;_} ->
      Hashtbl.remove runtime.reported_holds goal_id
    | Candle_candidates.Retry_later {goal_id;_} -> Hashtbl.replace seen goal_id ()) outcomes;
  Hashtbl.filter_map_inplace (fun goal_id issues ->
    if Hashtbl.mem seen goal_id then Some issues else None) runtime.reported_holds
let pass ~sw runtime reason =
  (* Preserve the Task observation while the appraiser is unavailable too.
     Model execution still passes the separate availability gate below. *)
  let reason, ready = match Candle_candidates.drain_once ~now:Time_compat.now runtime.config with
    | Error detail -> Log.Candle.warn "preparation could not read ledger: %s" detail; reason, []
    | Ok outcomes ->
      report_existing_holds runtime outcomes;
      let ready = List.filter_map (function
        | Candle_candidates.Wrote_candidates {goal_id} | Already_prepared {goal_id} -> Some goal_id
        | Wrote_unattributed _ | Superseded _ | Held_window _ | Waiting_task _ | Retry_later _ -> None) outcomes in
      let reason = if List.exists (function Candle_candidates.Wrote_unattributed _ -> true
        | Candle_candidates.Wrote_candidates _ | Candle_candidates.Already_prepared _
        | Candle_candidates.Superseded _ | Candle_candidates.Held_window _
        | Candle_candidates.Waiting_task _ | Candle_candidates.Retry_later _ -> false) outcomes
        then Event else reason in
      reason, ready in
  match Candle_status.current ~base_path:runtime.config.base_path with
  | Candle_config.Off | Candle_config.Disabled _ -> Deferred reason
  | Candle_config.Enabled policy ->
    let policy_changed = runtime.payout_policy <> Some policy.payout in
    let declaration_changed = runtime.appraiser_declaration_changed () in
    runtime.payout_policy <- Some policy.payout;
    (* Retain recovery on each existing owner before fallible ledger reads.
       An in-flight refusal must not consume a changed declaration's event. *)
    if policy_changed || declaration_changed then
      Hashtbl.iter (fun _ owner ->
        if owner.in_flight then owner.event_queued <- true
        else owner.rejected <- false) runtime.owners;
    match Candle_appraise.pending ~base_path:runtime.config.base_path with
    | Error detail ->
      Log.Candle.warn "payout pass could not read ledger: %s" detail;
      Deferred reason
    | Ok waiting ->
      let ids = List.map (fun (w : Candle_payout.waiting) -> w.goal_id) waiting in
      Hashtbl.filter_map_inplace (fun goal_id owner ->
        if owner.in_flight || List.mem goal_id ids then Some owner else None) runtime.owners;
      List.iter (fun (w : Candle_payout.waiting) ->
        let owner = match Hashtbl.find_opt runtime.owners w.goal_id with
          | Some owner when owner.in_flight || owner.waiting=w -> owner
          | Some _ | None ->
            let owner = {waiting=w;in_flight=false;rejected=false;event_queued=false} in
            Hashtbl.replace runtime.owners w.goal_id owner; owner in
        if owner.in_flight then (match reason with Event -> owner.event_queued <- true | Pulse -> ())
        else (
          (* An event releases a rejection even if this pass cannot prepare the
             Goal. A later pulse may then dispatch after its source recovers. *)
          (match reason with Event -> owner.rejected <- false | Pulse -> ());
          if List.mem w.goal_id ready && not owner.rejected then launch ~sw runtime owner)) waiting;
      Scanned
let run ~sw runtime : [ `Stop_daemon ] =
  Eio.Condition.loop_no_mutex runtime.wake (fun () ->
    if Atomic.exchange runtime.pending false then (
      let reason = if Atomic.exchange runtime.event false then Event else Pulse in
      runtime.scanning <- true;
      Fun.protect ~finally:(fun () ->
        runtime.scanning <- false;
        Eio.Condition.broadcast runtime.progress) (fun () ->
        let outcome =
          try pass ~sw runtime reason with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
            Log.Candle.error "payout scheduling failed: %s" (Printexc.to_string exn);
            Deferred reason in
        match outcome with
        | Deferred Event ->
          (* Retain the event without scheduling another immediate pass. A later
             pulse can resume it once availability or the authoritative read
             recovers; a rejected owner must not lose its explicit retry. *)
          Atomic.set runtime.event true
        | Scanned | Deferred Pulse -> ()));
    None)
let start ?(appraiser_declaration_changed = fun () -> false)
    ~sw ~appraise ~(config : Workspace_utils_backend_setup.config) () =
  Eio.Switch.check sw;
  let runtime = {config;appraise;appraiser_declaration_changed;payout_policy=None;
    wake=Eio.Condition.create ();progress=Eio.Condition.create ();pending=Atomic.make true;
    event=Atomic.make true;scanning=false;owners=Hashtbl.create 16;reported_holds=Hashtbl.create 16} in
  let owner = Some runtime in
  if Atomic.compare_and_set active None owner then (
    Eio.Switch.on_release sw (fun () ->
      ignore (Atomic.compare_and_set active owner None : bool);
      Eio.Condition.broadcast runtime.progress);
    Eio.Fiber.fork_daemon ~sw (fun () -> run ~sw runtime))
  else match Atomic.get active with
    | Some running -> Log.Candle.error "payout worker already owns %s; refusing %s" running.config.base_path config.base_path
    | None -> Log.Candle.error "payout worker start race left no owner"
module For_testing = struct
  let settled runtime goal_id =
    not runtime.scanning && not (Atomic.get runtime.pending)
    && match goal_id with
       | None -> not (Hashtbl.fold (fun _ owner busy -> busy || owner.in_flight) runtime.owners false)
       | Some id ->
         match Hashtbl.find_opt runtime.owners id with
         | Some owner -> not owner.in_flight
         | None -> true

  let idle () = match Atomic.get active with
    | None -> true
    | Some runtime -> settled runtime None

  let await_idle ?goal_id () =
    match Atomic.get active with
    | None -> invalid_arg "no running Candle payout worker"
    | Some runtime as worker ->
      Eio.Condition.loop_no_mutex runtime.progress (fun () ->
        if Atomic.get active != worker then failwith "Candle payout worker stopped during observation";
        if settled runtime goal_id then Some () else None)

  let await_held ~goal_id entered =
    Eio.Fiber.first
      (fun () -> Eio.Promise.await entered; true)
      (fun () -> await_idle ~goal_id (); false)
end
