(* One in-flight appraisal per Goal. Durable obligations/candidates remain in
   the ledger; these owners only coordinate scheduling inside this process. *)
module Laws = Candle_payout_laws
type owner = {
  waiting : Candle_payout.waiting;
  mutable in_flight : bool;
  mutable next : Laws.next_call;
  mutable event_queued : bool;
}
type runtime = {
  config : Workspace_utils_backend_setup.config;
  appraise : Laws.wake -> Candle_appraisal.runner;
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
  (match reason with Laws.Event -> Atomic.set runtime.event true | Laws.Pulse -> ());
  Atomic.set runtime.pending true;
  Eio.Condition.broadcast runtime.wake
let request reason = match Atomic.get active with None -> () | Some runtime -> request_pass runtime reason
let wake () = request Laws.Event
let pulse () = request Laws.Pulse
let after_confirmation config goal verdict confirmation =
  Candle_payout_owed.record ~now:Time_compat.now config goal verdict confirmation
  |> Result.map (fun wrote -> if wrote then wake ())
let report = function
  | Candle_appraise.Settled goal_id -> Log.Candle.info "payout settled goal_id=%s" goal_id
  | Candle_appraise.Failed {goal_id;detail} -> Log.Candle.warn "payout failed goal_id=%s: %s" goal_id detail
  | Candle_appraise.Superseded _ -> ()
  | Candle_appraise.Rejected {goal_id;detail} -> Log.Candle.warn "appraisal rejected, awaiting payout event goal_id=%s: %s" goal_id detail
  | Candle_appraise.Asked_again {goal_id;detail} -> Log.Candle.warn "lost appraisal asked again goal_id=%s: %s" goal_id detail
  | Candle_appraise.Retry_later {goal_id;detail} -> Log.Candle.warn "appraisal pending goal_id=%s: %s" goal_id detail
(* An event that comes during a call is kept for after it: the call may have
   read things before the event changed them. *)
let reach owner reason =
  if owner.in_flight then (match reason with Laws.Event -> owner.event_queued <- true | Laws.Pulse -> ())
  else owner.next <- Laws.woken reason owner.next
let launch ~sw runtime owner why =
  owner.in_flight <- true;
  owner.event_queued <- false;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Fun.protect ~finally:(fun () ->
      owner.in_flight <- false;
      Eio.Condition.broadcast runtime.progress) (fun () ->
      let outcome = Candle_appraise.settle_one ~now:Time_compat.now ~appraise:(runtime.appraise why)
        ~base_path:runtime.config.base_path owner.waiting in
      report outcome;
      (* The queued event is this payout's own. The other payouts had it when
         it came, and a second one would have them ask again. *)
      let still_owed how =
        owner.next <- Laws.after_call why how owner.event_queued;
        if owner.event_queued then request_pass runtime Laws.Pulse in
      match outcome with
      | Candle_appraise.Settled _ | Candle_appraise.Failed _ ->
        Hashtbl.remove runtime.owners owner.waiting.goal_id;
        request_pass runtime Laws.Event
      | Candle_appraise.Superseded _ ->
        Hashtbl.remove runtime.owners owner.waiting.goal_id;
        if owner.event_queued then request_pass runtime Laws.Event
      | Candle_appraise.Retry_later _ -> still_owed Laws.Nothing_new
      | Candle_appraise.Asked_again _ -> still_owed Laws.Asked_again
      | Candle_appraise.Rejected _ -> still_owed Laws.Rejected);
    `Stop_daemon)
type pass_result = Scanned | Deferred of Laws.wake

type preparation = Ready | Retain_hold

(* A drain emits one outcome per open Goal. Only the ledger's subsequent
   pending list orders launches. A retry leaves an old hold report intact. *)
let index_preparation ~reported_holds reason outcomes =
  let by_goal = Hashtbl.create (List.length outcomes) in
  let reason = List.fold_left (fun reason -> function
    | Candle_candidates.Held_window {goal_id;issues;recorded} ->
      Hashtbl.replace by_goal goal_id Retain_hold;
      if Hashtbl.find_opt reported_holds goal_id <> Some issues && not recorded then
        Log.Candle.warn "payout window held goal_id=%s: %s" goal_id
          (String.concat "; " (List.map Candle_payout.window_issue_to_string issues));
      Hashtbl.replace reported_holds goal_id issues;
      reason
    | Retry_later {goal_id;_} ->
      Hashtbl.replace by_goal goal_id Retain_hold;
      reason
    | Wrote_candidates {goal_id} | Already_prepared {goal_id} ->
      Hashtbl.replace by_goal goal_id Ready;
      reason
    | Wrote_unattributed _ -> Laws.Event
    | Superseded _ | Waiting_task _ -> reason) reason outcomes in
  Hashtbl.filter_map_inplace (fun goal_id issues ->
    match Hashtbl.find_opt by_goal goal_id with
    | Some Retain_hold -> Some issues
    | None | Some Ready -> None) reported_holds;
  reason, by_goal

let prune_owners owners waiting =
  if Hashtbl.length owners <> 0 then (
    let open_goals = Hashtbl.create (List.length waiting) in
    List.iter (fun (w : Candle_payout.waiting) -> Hashtbl.replace open_goals w.goal_id ()) waiting;
    Hashtbl.filter_map_inplace (fun goal_id owner ->
      if owner.in_flight || Hashtbl.mem open_goals goal_id then Some owner else None) owners)

let pass ~sw runtime reason =
  (* First the rows, so that this pass prepares and judges the payouts they
     open. *)
  (match Candle_payout_owed.record_later_runs ~now:Time_compat.now runtime.config with
   | Ok () -> ()
   | Error detail -> Log.Candle.warn "later confirmed run not recorded, will retry: %s" detail);
  (* Preserve the Task observation while the appraiser is unavailable too.
     Model execution still passes the separate availability gate below. *)
  let reason, preparation = match Candle_candidates.drain_once ~now:Time_compat.now runtime.config with
    | Error detail ->
      Log.Candle.warn "preparation could not read ledger: %s" detail;
      reason, Hashtbl.create 0
    | Ok outcomes -> index_preparation ~reported_holds:runtime.reported_holds reason outcomes in
  match Candle_status.current ~base_path:runtime.config.base_path with
  | Candle_config.Off | Candle_config.Disabled _ -> Deferred reason
  | Candle_config.Enabled policy ->
    let policy_changed = runtime.payout_policy <> Some policy.payout in
    let declaration_changed = runtime.appraiser_declaration_changed () in
    runtime.payout_policy <- Some policy.payout;
    (* Retain recovery on each existing owner before fallible ledger reads.
       An in-flight refusal must not consume a changed declaration's event. *)
    if policy_changed || declaration_changed then
      Hashtbl.iter (fun _ owner -> reach owner Laws.Event) runtime.owners;
    match Candle_appraise.pending ~base_path:runtime.config.base_path with
    | Error detail ->
      Log.Candle.warn "payout pass could not read ledger: %s" detail;
      Deferred reason
    | Ok waiting ->
      prune_owners runtime.owners waiting;
      List.iter (fun (w : Candle_payout.waiting) ->
        let owner = match Hashtbl.find_opt runtime.owners w.goal_id with
          | Some owner when owner.in_flight || owner.waiting=w -> owner
          | Some _ | None ->
            let owner = {waiting=w;in_flight=false;next=Laws.Call reason;event_queued=false} in
            Hashtbl.replace runtime.owners w.goal_id owner; owner in
        (* An event reaches the payout even if this pass cannot prepare the
           Goal. A later pulse may then dispatch after its source recovers. *)
        reach owner reason;
        if not owner.in_flight && Hashtbl.find_opt preparation w.goal_id = Some Ready then
          match owner.next with
          | Laws.Call why -> launch ~sw runtime owner why
          | Laws.Wait_for_an_event -> ()) waiting;
      Scanned
let run ~sw runtime : [ `Stop_daemon ] =
  Eio.Condition.loop_no_mutex runtime.wake (fun () ->
    if Atomic.exchange runtime.pending false then (
      let reason = if Atomic.exchange runtime.event false then Laws.Event else Laws.Pulse in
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
        | Deferred Laws.Event ->
          (* Retain the event without scheduling another immediate pass. A later
             pulse can resume it once availability or the authoritative read
             recovers; a rejected owner must not lose its explicit retry. *)
          Atomic.set runtime.event true
        | Scanned | Deferred Laws.Pulse -> ()));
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
