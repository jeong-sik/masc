(** Selection against a simple independent reference, then controlled
    schedules with real SQLite rows, suspended callbacks and old reads. *)
module S = Keeper_fork_store
module R = Keeper_fork_runner
module L = Keeper_fork_laws
module F = Keeper_fork
module P = Eio.Promise

let require label b = if not b then Alcotest.fail label
let ok = function Ok v -> v | Error why -> Alcotest.fail (S.describe why)
let keeper = "guest"
let trace = "original"

let selection () =
  let rng = Random.State.make [|0x524f4351|] in
  let int = Random.State.int rng in
  let keys () = List.init (int 10) (fun _ -> int 16) |> List.sort_uniq Int.compare in
  for trial = 1 to 4096 do
    let busy = keys () and holds = keys () in
    let slots = int 10 and fuel = int 10 in
    let waiting = List.init (int 48) (fun ticket -> int 16,ticket) in
    let rec choose budget seen = function
      | [] -> []
      | (key,_) :: rest when List.mem key seen -> choose budget seen rest
      | _ when budget <= 0 -> []
      | (key,ticket) :: rest -> (key,ticket) :: choose (budget-1) (key::seen) rest in
    let expected = choose (min fuel (slots - List.length busy)) (busy @ holds) waiting in
    let actual = L.reserve Int.equal fuel slots busy holds waiting in
    if expected <> actual then Alcotest.failf "resource order diverged at trial %d" trial
  done
;;

let thought ?resource n : F.input =
  { keeper;trace;parent="turn";route="local";persona="guest";subject="episode";context=n
  ; basis=Some "before";task=Some "show"
  ; source=Thought {turn="turn";call=n;channel=None;resource} }
;;

let question n : F.input =
  { (thought n) with
    source=Panel {installation="studio";output="panel-guest";event="event-"^n;
      channel_id="fm";thread="episode";ask=n;revision="v1"} }
;;

let add db request =
  match ok (S.submit db ~now:1. request) with
  | Created r -> r
  | Existing _ -> Alcotest.fail "duplicate fixture"
;;

let proposal id = R.Proposal {text=id;runtime="test";input_tokens=None;output_tokens=None}
let database f () =
  let directory = Filename.temp_dir "fork-interleavings-" ".test" in
  Fun.protect ~finally:(fun () ->
    Sys.readdir directory |> Array.iter (fun file -> Unix.unlink (Filename.concat directory file));
    Unix.rmdir directory) (fun () -> f (ok (S.open_store ~directory)))
;;

let batch db =
  let a = add db (question "one") in
  let b = add db (question "two") in
  let c = add db (thought "personal") in
  let other = add db (thought "music") in
  let reserve prepared = ok (S.claim_pass db ~prepared ~keeper ~trace ~slots:2 ~blocked:[] ~now:2.) in
  let ids = List.map (fun (r : S.row) -> r.id) in
  let first = reserve [b;other;c] in
  require "unverified head still owns its place" (ids first = [c.id;other.id]);
  require "no third slot" (reserve [a;b] = []);
  List.iter (fun r -> ignore (ok (S.change db ~now:3. r (Writer_exited "retry")))) first;
  let next = reserve [b;other;a;c] in
  require "old check cannot start either retried row" (ids next = [a.id]);
  require "next question cannot overlap" (reserve [b] = []);
  let remaining = ok (S.pending_for db ~keeper) in
  require "one remaining slot" (ids (reserve remaining) = [c.id])
;;

let hooks ~slots ~deliver : R.hooks =
  let prepare (row : S.row) = proposal row.id in
  { now=Unix.gettimeofday;slots=(fun ~keeper:_ -> slots);active_owner=(fun ~keeper:_ -> Some {trace;uid=None;current=(fun () -> true)})
  ; io={run=(fun f -> f ())};prepare=(fun ~owner:_ -> prepare);panel=(fun ~owner:_ ~same_station:_ _ -> Prepared prepare)
  ; capture=(fun _ -> failwith "unexpected source");deliver;observe=(fun _ -> None)
  ; error=(fun ~keeper:_ detail -> Format.eprintf "%s@." detail) }
;;

let serve ?sleep ?monotonic_ns db hooks f =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
      Eio.Switch.run (fun sw -> f (R.start ?sleep ?monotonic_ns ~sw db hooks))))
;;

let slow_preflight db =
  let a = add db (question "one") in
  let b = add db (question "two") in
  let main = add db (thought "personal") in
  let read,become_ready = P.create () and done_,finish = P.create () in
  let seen = ref [] in
  let panel ~owner:_ ~same_station:_ (row : S.row) =
    if row.id = a.id then P.await read;
    R.Prepared (fun running -> proposal running.id)
  in
  let deliver (r:S.row) ~receipt =
    seen := r.id :: !seen;
    if r.id = main.id then (
      let find id = Option.get (ok (S.get db ~keeper ~id)) in
      require "no slot on the first read" ((find a.id).phase = Waiting);
      require "later question still waiting" ((find b.id).phase = Waiting);
      P.resolve become_ready ());
    if r.id = b.id then P.resolve finish ();
    Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel} (fun _ -> P.await done_);
  require "private work then conversation order" (List.rev !seen = [main.id;a.id;b.id])
;;

(* Some observations return after the previous delivery has committed
   and left its live table. Exercise the different possible return points
   without a timer, including a new scan during every acknowledgement. *)
let interleaving db =
  let n = 16 in
  List.init n (fun k -> add db (thought (string_of_int k))) |> ignore;
  let arrivals = ref [] and done_,finish = P.create () in
  let again = ref ignore in
  let deliver (r:S.row) ~receipt =
    !again ();
    let seq,_ = Option.get r.settled in
    for _ = 0 to Int64.to_int (Int64.rem seq 4L) do Eio.Fiber.yield () done;
    arrivals := (seq,r.id) :: !arrivals;
    if List.length !arrivals >= n then ignore (P.try_resolve finish () : bool);
    Ok receipt in
  let io : R.io = {run=(fun read -> let value = read () in Eio.Fiber.yield (); value)} in
  serve db {(hooks ~slots:4 ~deliver) with io} (fun runner ->
    again := (fun () -> R.signal runner);
    P.await done_;
    let rec flush () =
      if ok (S.owners db) <> [] then (Eio.Fiber.yield (); flush ())
    in flush ());
  let rows = ok (S.history db ~keeper ~before:None ~limit:n) in
  let expected = List.map (fun (r:S.row) -> fst (Option.get r.settled),r.id) rows
      |> List.sort Stdlib.compare in
  require "one exact handoff in settlement order" (List.rev !arrivals = expected)
;;

let suspended_conversation db =
  let first = add db (question "one") in
  let second = add db (question "two") in
  let independent = question "other" in
  let second_thread = match independent.source with
    | Panel p -> {independent with source=Panel {p with thread="another"}}
    | _ -> Alcotest.fail "expected a panel" in
  let third = add db second_thread in
  let seen = ref [] and done_,finish = P.create () in
  let panel ~owner:_ ~same_station:_ (r:S.row) =
    seen := r.id :: !seen;
    if r.id = first.id then R.Wait_for_station
    else R.Prepared (fun running -> proposal running.id) in
  let deliver (row:S.row) ~receipt =
    require "only the other thread is ready" (row.id = third.id);
    P.resolve finish ();Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel} (fun _ -> P.await done_);
  require "does not retry first or skip to second" (List.rev !seen = [first.id;third.id]);
  require "second still waits" ((Option.get (ok (S.get db ~keeper ~id:second.id))).phase = Waiting)
;;

let superseded_read ~changed db =
  let waiting = add db (question "authority") in
  let reading,begun = P.create () and released,allow = P.create () in
  let done_,finish = P.create () in
  let reads = ref 0 and ran = ref [] in
  let panel ~owner:_ ~same_station:_ _ =
    incr reads;
    let generation = !reads in
    if generation = 1 then (P.resolve begun (); P.await released);
    R.Prepared (fun r -> ran := generation :: !ran; proposal r.id)
  in
  let deliver _ ~receipt = P.resolve finish ();Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel} (fun runner ->
    P.await reading;
    R.pulse runner;
    R.station_changed runner ~installation:(if changed then "studio" else "elsewhere");
    P.resolve allow ();
    P.await done_);
  require "only original station changes invalidate a read" (!ran = [if changed then 2 else 1]);
  require "original ticket still settles"
    (Option.is_some (Option.get (ok (S.get db ~keeper ~id:waiting.id))).joined)
;;

let paused_read ~combined db =
  ignore (add db (question "paused"));
  let reading,begun = P.create () and released,allow = P.create () in
  let paused,observed = P.create () and done_,finish = P.create () in
  let active = ref true and seq = ref 0 and reads = ref 0 and entered = ref [] in
  let active_owner ~keeper:_ =
    let initial = !seq in
    if !active then Some R.{trace;uid=None;current=(fun () -> !active && initial = !seq)} else (ignore (P.try_resolve observed () : bool);None) in
  let panel ~owner:_ ~same_station:_ _ =
    incr reads;
    let attempt = !reads in
    if attempt = 1 then (P.resolve begun (); P.await released);
    R.Prepared (fun r -> entered := attempt :: !entered;proposal r.id) in
  let deliver _ ~receipt = P.resolve finish (); Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel;active_owner} (fun runner ->
    P.await reading;
    active := false; incr seq; R.signal runner;
    if not combined then P.await paused;
    active := true; incr seq; R.signal runner;
    Eio.Fiber.yield ();
    P.resolve allow ();
    P.await done_);
  require "same trace must recheck after a pause" (!entered = [2])
;;

let interrupted_grant db =
  let r = add db (thought "stop") in
  let done_,finish = P.create () and calls = ref 0 and stopped = ref false in
  let run f =
    let value = f () in
    if not !stopped then (
      let current = Option.get (ok (S.get db ~keeper ~id:r.id)) in
      if current.phase = Running then (
        stopped := true;
        ignore (ok (S.request_cancel db ~now:2. current))));
    value in
  let deliver (row:S.row) ~receipt =
    require "cancellation survives racing claim" (row.phase = Ready Cancelled);
    P.resolve finish ();Ok receipt in
  let prepare (row:S.row) = incr calls;proposal row.id in
  serve db {(hooks ~slots:1 ~deliver) with prepare=(fun ~owner:_ -> prepare);io={run}} (fun _ -> P.await done_);
  require "no model on a cancelled reservation" (!stopped && !calls = 0)
;;

let replaced_during_grant ~after db =
  let ticket = add db (question "same-trace") in
  let done_,finish = P.create () and calls = ref [] and epoch = ref 0 in
  let running_reads = ref 0 and preflights = ref 0 in
  let active_owner ~keeper:_ =
    let initial = !epoch in Some R.{trace;uid=None;current=(fun () -> !epoch = initial)} in
  let run f =
    let result = f () in
    let row = Option.get (ok (S.get db ~keeper ~id:ticket.id)) in
    if row.phase = Running then (
      incr running_reads;
      (* After the claim transaction or after the final SQLite admission
         read, before the caller can inspect its result. *)
      if !running_reads = after then incr epoch);
    result in
  let panel ~owner:_ ~same_station:_ _ =
    incr preflights;
    let attempt = !preflights in
    R.Prepared (fun r -> calls := attempt :: !calls; proposal r.id) in
  let deliver (r:S.row) ~receipt =
    require "rebuilt a lost reservation" (Option.exists (fun (c:S.claims) -> c.count = 2) r.claims);
    P.resolve finish ();Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel;active_owner;io={run}} (fun _ -> P.await done_);
  require "owner replaced during async SQLite read" (!epoch = 1 && !calls = [2])
;;

let displaced ~slow db =
  let question = add db (question "expires") in
  let first = add db (thought "first") in
  let other = add db (thought "other") in
  let started,enter = P.create () and answered,ready = P.create () in
  let later,second = P.create () and done_,finish = P.create () in
  let checked = ref 0 and runs = ref [] and delivered = ref 0 and outdated = ref false in
  let panel ~owner:_ ~same_station:_ _ =
    incr checked;
    match !checked with
    | 1 ->
      P.await started;
      P.resolve ready ();
      R.Prepared (fun row -> outdated := true;proposal row.id)
    | n ->
      if n = 2 && slow then P.await later;
      R.Prepared (fun r ->
        runs := r.id :: !runs;
        R.Failed (Rejected "invitation withdrawn")) in
  let prepare (row:S.row) =
    runs := row.id :: !runs;
    if row.id = first.id then (P.resolve enter (); P.await answered)
    else P.resolve second ();
    proposal row.id in
  let deliver _ ~receipt =
    incr delivered;
    if !delivered = 3 then P.resolve finish ();
    Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel;prepare=(fun ~owner:_ -> prepare)} (fun _ -> P.await done_);
  require "first payload discarded before model" (not !outdated && !checked > 1);
  let expected = if slow then [first.id;other.id;question.id] else [first.id;question.id;other.id] in
  require "fast rechecks get one turn and slow ones cannot occupy it" (List.rev !runs = expected)
;;

let repeated_contention db =
  let panelist = add db (question "contest") in
  let count = 7 in
  ignore (List.init count (fun n -> add db (thought (string_of_int n))));
  (* Simulate a station that takes longer than the first two chances.
     At a longer opportunity, the read finishes before any later job.
     No wall clock or scheduler speed participates in this test. *)
  let alarms = ref [] and reads = ref 0 and started = ref [] in
  let waiters = Queue.create () and finished,finish = P.create () in
  let sleep duration =
    alarms := duration :: !alarms;
    if List.length !alarms <= 2 then Eio.Fiber.yield () else Eio.Fiber.await_cancel () in
  let prepare (row:S.row) =
    started := row.id :: !started;
    if not (Queue.is_empty waiters) then P.resolve (Queue.take waiters) ();
    proposal row.id in
  let panel ~owner:_ ~same_station:_ _ =
    incr reads;
    if !reads <= 3 then (
      let ready,release = P.create () in
      Queue.add release waiters;
      P.await ready);
    R.Prepared prepare in
  let delivered = ref 0 in
  let deliver _ ~receipt =
    incr delivered;
    if !delivered = count+1 then P.resolve finish ();
    Ok receipt in
  serve ~sleep db {(hooks ~slots:1 ~deliver) with prepare=(fun ~owner:_ -> prepare);panel} (fun _ -> P.await finished);
  require "a delayed question does not wait for the queue to empty"
    (List.nth (List.rev !started) 3 = panelist.id);
  require "observed displacement increases the next opportunity"
    (match List.rev !alarms with a::b::c::_ -> a<b && b<c | _ -> false)
;;

let longer_than_one_second db =
  let panelist = add db (question "slow-station") in
  let count = 6 in
  ignore (List.init count (fun n -> add db (thought (string_of_int n))));
  let ns = ref 0L and required = 1_180_000_000L and protected = ref false in
  let waiters = Queue.create () and started = ref [] in
  let finished,finish = P.create () and completed = ref 0 in
  let expired = ref 0 and cleaned = ref 0 in
  let sleep duration =
    if duration *. 1e9 < Int64.to_float required then (incr expired; Eio.Fiber.yield ())
    else (
      protected := true;
      Fun.protect ~finally:(fun () -> incr cleaned) Eio.Fiber.await_cancel) in
  let prepare (row:S.row) =
    started := row.id :: !started;
    if not (Queue.is_empty waiters) then P.resolve (Queue.take waiters) ();
    proposal row.id in
  let panel ~owner:_ ~same_station:_ _ =
    if not !protected then (
      let ready,release = P.create () in
      Queue.add release waiters;
      P.await ready);
    ns := Int64.add !ns required;
    R.Prepared prepare in
  let deliver _ ~receipt =
    incr completed;
    if !completed = count+1 then P.resolve finish ();
    Ok receipt in
  serve ~sleep ~monotonic_ns:(fun () -> !ns) db
    {(hooks ~slots:1 ~deliver) with prepare=(fun ~owner:_ -> prepare);panel} (fun _ ->
      P.await finished;
      require "timer is retired before shutdown" (!cleaned = 1));
  require "the last completed read sets the next opportunity"
    (!expired = 0 && List.nth (List.rev !started) 1 = panelist.id)
;;

let final_admission outcome db =
  let ticket = add db (question "authority-after-snapshot") in
  let entered = ref 0 and changed = ref false and merged = ref 0 in
  let finished,finish = P.create () and runner = ref None in
  let active_owner ~keeper:_ =
    let initial = !changed in Some R.{trace;uid=None;current=(fun () -> initial = !changed)} in
  let panel ~(owner:R.owner) ~same_station _ =
    R.Prepared (fun r ->
        incr entered;
        if !entered > 1 then proposal r.id
        else match outcome with
          | `Recheck ->
            (* The reservation closes and opens again before the model
               adapter can clean up. Preserve the earlier decision. *)
            changed := true;
            require "check saw invalidation" (not (owner.current ()));
            changed := false;
            R.Failed Revalidate_before_model
          | `Refusal ->
            R.station_changed (Option.get !runner) ~installation:"studio";
            require "captured original station" (not (same_station ()));
            R.Failed (Rejected "missing consent")
          | `Released ->
            ignore (ok (S.request_cancel db ~now:5. r));
            R.Failed Reservation_released) in
  let deliver (r:S.row) ~receipt =
    incr merged;
    let correct = match outcome,r.phase with
      | `Recheck,Ready (Proposed _) | `Refusal,Ready (Failed "missing consent")
      | `Released,Ready Cancelled -> true
      | _ -> false in
    require "original decision preserved" (correct && ticket.id = r.id);
    P.resolve finish ();Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with active_owner;panel}
    (fun t -> runner := Some t; P.await finished);
  require "only an admission change permits another attempt"
    (!merged = 1 && !entered = (if outcome = `Recheck then 2 else 1))
;;

let unavailable_at_release db =
  let ticket = add db (question "busy-station") in
  let entered, enter = P.create () and done_, finish = P.create () in
  let resumed, resume = P.create () in
  let attempts = ref 0 in
  let panel ~owner:_ ~same_station:_ _ =
    R.Prepared (fun row ->
      incr attempts;
      if !attempts = 1 then (P.resolve enter (); R.Failed Station_unavailable)
      else proposal row.id) in
  let deliver (r:S.row) ~receipt =
    P.resolve (if r.id = ticket.id then resume else finish) ();
    Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel} (fun runner ->
    P.await entered;
    ignore (ok (R.submit runner (thought "parallel")));
    P.await done_;
    let row = Option.get (ok (S.get db ~keeper ~id:ticket.id)) in
    require "an unrelated wake did not retry the station" (!attempts = 1 && row.phase = Waiting);
    R.pulse runner;
    P.await resumed);
  require "the invitation was retried on recovery" (!attempts = 2)
;;

type outage = Brief | Repeated | Across_station | While_stopping

let unavailable_store ~panel_request outage db =
  let ticket = add db (if panel_request then question "db" else thought "db") in
  let sibling = thought "second" in
  let attempts = ref 0 and errors = ref 0 and unavailable,observed = P.create () in
  let done_,finish = P.create () and free,progress = P.create () in
  let paused,suspend = P.create () and preflights = ref 0 in
  let failures = match outage with Brief | While_stopping -> 1 | Repeated | Across_station -> 2 in
  let prepare (row:S.row) =
    if row.id <> ticket.id then proposal row.id
    else (
      incr attempts;
      if !attempts <= failures then (
        if outage = While_stopping then ignore (ok (S.request_cancel db ~now:2. row));
        R.Failed (Reservation_unavailable "temporarily unavailable"))
      else proposal row.id) in
  let panel ~owner:_ ~same_station:_ _ =
    incr preflights;
    if outage = Across_station && !attempts = 1 && not (P.is_resolved paused)
    then (P.resolve suspend ();R.Wait_for_station)
    else R.Prepared prepare in
  let deliver (row:S.row) ~receipt =
    if row.id = F.id sibling then P.resolve progress ()
    else if row.id = ticket.id then (
      let expected = match row.phase with
        | Ready Cancelled when outage = While_stopping -> true
        | Ready (Proposed _) when outage <> While_stopping -> true
        | _ -> false in
      require "cancel remains final" expected;
      P.resolve finish ());
    Ok receipt in
  let error ~keeper:_ _ =
    incr errors;
    if !errors = failures then P.resolve observed () in
  serve db {(hooks ~slots:1 ~deliver) with prepare=(fun ~owner:_ -> prepare);panel;error}
    (fun runner ->
      if outage = Across_station then (
        P.await paused;
        R.station_changed runner ~installation:"studio");
      P.await unavailable;
      if failures = 2 then (
        R.station_changed runner ~installation:"studio";
        R.signal runner;
        ignore (ok (R.submit runner sibling));
        P.await free;
        let row = Option.get (ok (S.get db ~keeper ~id:ticket.id)) in
        require "sibling and station signals cannot force a second retry"
          (row.phase = Waiting && !attempts = 2);
        R.pulse runner);
      P.await done_);
  require "one immediate recheck and no new attempt on cancellation"
    (!errors = failures && !attempts = (if outage = While_stopping then 1 else failures+1));
  if panel_request then require "each attempt checked its question"
    (!preflights = !attempts + (if outage = Across_station then 1 else 0))
;;

let failed_preference db =
  let q = add db (question "retry-on-readiness") in
  let first = add db (thought "first") in
  let next = add db (thought "next") in
  let started,enter = P.create () and returned,proceed = P.create () in
  let finished,finish = P.create () and ready,confirmed = P.create () in
  let checks = ref 0 and faults = ref 0 in
  let panel ~owner:_ ~same_station:_ _ =
    incr checks;
    match !checks with
    | 1 ->
      P.await started;P.resolve proceed ();
      R.Prepared (fun _ -> Alcotest.fail "displaced question used")
    | 2 -> failwith "temporary station read failure"
    | _ -> R.Prepared (fun r -> proposal r.id) in
  let prepare ~owner:_ (r:S.row) =
    if r.id = first.id then (P.resolve enter ();P.await returned);
    proposal r.id in
  let deliver (r:S.row) ~receipt =
    if r.id = next.id then P.resolve finish ();
    if r.id = q.id then P.resolve confirmed ();
    Ok receipt in
  let error ~keeper:_ _ = incr faults in
  serve db {(hooks ~slots:1 ~deliver) with panel;prepare;error} (fun runner ->
    P.await finished;
    require "no priority loop on read exception" (!checks = 2 && !faults = 1);
    R.pulse runner;
    P.await ready);
  require "one new read after real pulse" (!checks = 3)
;;

let observation_after_ack db =
  let q = add db (question "unconfirmed") in
  let r = Option.get (ok (S.claim db ~keeper ~trace ~slots:1 ~now:2.)) in
  let step r c = ok (S.change db ~now:3. r c) in
  let draft : F.draft = {text="line";runtime="model";input_tokens=None;output_tokens=None} in
  let uncertain = step (step r (Begin_effect (draft, Authorized))) (Outcome_unknown "lost") in
  let next = add db (question "later") in
  let reading,begin_read = P.create () and done_,finish = P.create () and calls = ref 0 in
  let deliver (row:S.row) ~receipt =
    if row.id = q.id then P.await reading else if row.id = next.id then P.resolve finish ();
    Ok receipt in
  let observe _ =
    incr calls;
    if !calls > 1 then None
    else (
      P.resolve begin_read ();
      while Option.is_none (Option.get (ok (S.get db ~keeper ~id:q.id))).joined do
        Eio.Fiber.yield ()
      done;
      Some "original destination closed") in
  serve db {(hooks ~slots:1 ~deliver) with observe} (fun _ -> P.await done_);
  let released = Option.get (ok (S.get db ~keeper ~id:q.id)) in
  require "no second read needed" (!calls = 1 && not (S.held released));
  require "original uncertainty unchanged" (S.receipt uncertain = S.receipt released)
;;

let concurrent_observation db =
  ignore (add db (question "one"));
  let row = Option.get (ok (S.claim db ~keeper ~trace ~slots:1 ~now:2.)) in
  let step r c = ok (S.change db ~now:3. r c) in
  let draft : F.draft = {text="answer";runtime="test";input_tokens=None;output_tokens=None} in
  let intent = step row (Begin_effect (draft, Authorized)) in
  let original = step intent (Outcome_unknown "disconnected") in
  let sibling = add db (question "two") in
  let blocked,entered = P.create () and observed,continues = P.create () in
  let done_,finish = P.create () and deliveries = ref [] in
  let prepare (r:S.row) = P.resolve continues ();proposal r.id in
  let observe _ = P.await blocked;Some "the station closed the first invitation" in
  let deliver (r:S.row) ~receipt =
    deliveries := r.id :: !deliveries;
    if r.id = original.id then (P.resolve entered ();P.await observed)
    else P.resolve finish ();
    Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel=(fun ~owner:_ ~same_station:_ _ -> R.Prepared prepare);observe}
    (fun _ -> P.await done_);
  let latest = Option.get (ok (S.get db ~keeper ~id:original.id)) in
  require "updated evidence and joined receipt" (not (S.held latest) && Option.is_some latest.joined);
  require "identity survives the intervening observation" (S.receipt latest = S.receipt original);
  require "neither answer was sent twice" (List.rev !deliveries = [original.id;sibling.id])
;;

let read_limit db =
  let add_station i =
    let q = question (string_of_int i) in
    match q.source with
    | Panel p -> add db {q with source=Panel {p with installation="station-"^p.ask}}
    | _ -> Alcotest.fail "expected panel" in
  let count = 8 in
  ignore (List.init count add_station);
  let active = ref 0 and high = ref 0 and seen = ref 0 in
  let started,entered = P.create () and released,allow = P.create () and done_,finish = P.create () in
  let panel ~owner:_ ~same_station:_ _ =
    incr active;high := max !active !high;
    if !active = 2 then ignore (P.try_resolve entered () : bool);
    P.await released;
    decr active;
    R.Prepared (fun r -> proposal r.id) in
  let deliver _ ~receipt =
    incr seen;
    if !seen = count then P.resolve finish ();
    Ok receipt in
  serve db {(hooks ~slots:1 ~deliver) with panel} (fun _ ->
    P.await started;
    Eio.Fiber.yield ();
    P.resolve allow ();
    P.await done_);
  require "one occupied read and one lookahead across installations" (!high = 2);
  require "no installation was stranded" (!seen = count)
;;

let observation_budget db =
  let unknown = add db (question "uncertain") in
  let before = Option.get (ok (S.claim db ~keeper ~trace ~slots:1 ~now:2.)) in
  let step row change = ok (S.change db ~now:3. row change) in
  let draft : F.draft = {text="private";runtime="test";input_tokens=None;output_tokens=None} in
  let pending = step before (Begin_effect (draft, Authorized)) in
  let result = step pending (Outcome_unknown "worker disconnected") in
  let _ = step result (Acknowledge (Option.get (S.receipt result))) in
  let reads = ref 0 and observed,first = P.create () and closed,last = P.create () in
  let observe (row:S.row) =
    require "only the uncertain destination" (row.id = unknown.id);
    incr reads;
    if !reads = 1 then (P.resolve first ();None)
    else (ignore (P.try_resolve last () : bool);Some "closed") in
  let done_,finish = P.create () and delivered = ref 0 in
  let deliver _ ~receipt =
    incr delivered;
    if !delivered = 5 then P.resolve finish ();
    Ok receipt in
  serve db {(hooks ~slots:2 ~deliver) with observe} (fun runner ->
    P.await observed;
    for n=1 to 5 do
      ignore (ok (R.submit runner (thought (string_of_int n))))
    done;
    P.await done_;
    require "siblings do not requery a held conversation" (!reads = 1);
    R.pulse runner;
    P.await closed);
  require "a real pulse checks it again" (!reads = 2)
;;

let () =
  let case name f = Alcotest.test_case name `Quick (database f) in
  Alcotest.run "keeper fork interleavings"
    [ "selection", [Alcotest.test_case "independent reference" `Quick selection;
                    case "one atomic pass" batch]
    ; "supervision", [case "second read takes no slot" slow_preflight;
                      case "old reads cannot re-deliver" interleaving;
                      case "other sealed conversation at the same station" suspended_conversation;
                      case "owner changes while reading" (superseded_read ~changed:true);
                      case "other installations retain their read" (superseded_read ~changed:false);
                      case "fresh check when a slot opens" (displaced ~slow:false);
                      case "unresponsive recheck releases capacity" (displaced ~slow:true);
                      case "same owner returned after a pause" (paused_read ~combined:false);
                      case "coalesced pause and resume" (paused_read ~combined:true);
                      case "owner replaced while claiming" (replaced_during_grant ~after:1);
                      case "owner replaced after final read" (replaced_during_grant ~after:2);
                      case "cancel before model dispatch" interrupted_grant;
                      case "repeated displacement" repeated_contention;
                      case "slow responsive station keeps its place" longer_than_one_second;
                      case "invalidation before provider" (final_admission `Recheck);
                      case "consent refusal survives inventory change" (final_admission `Refusal);
                      case "cancel before provider" (final_admission `Released);
                      case "read exception releases preference" failed_preference;
                      case "station busy at model admission" unavailable_at_release;
                      case "brief journal outage" (unavailable_store ~panel_request:true Brief);
                      case "repeated outage for personal work" (unavailable_store ~panel_request:false Repeated);
                      case "repeated outage for a question" (unavailable_store ~panel_request:true Repeated);
                      case "station readiness cannot clear outage history" (unavailable_store ~panel_request:true Across_station);
                      case "stop while journal unavailable" (unavailable_store ~panel_request:true While_stopping);
                      case "closure after acceptance" observation_after_ack;
                      case "one receipt during closure" concurrent_observation;
                      case "distinct installations have a read budget" read_limit;
                      case "check each destination once per pulse" observation_budget] ]
;;
