module F = Keeper_fork
module S = Keeper_fork_store
module L = Keeper_fork_laws

let check message value = Alcotest.(check bool) message true value
let ok = function Ok v -> v | Error e -> Alcotest.fail (S.describe e)
let some = function Some v -> v | None -> Alcotest.fail "missing occurrence"
let keeper = "editor"

let input ?(owner = keeper) ?resource call : F.input =
  { keeper = owner; trace = "lifetime"; parent = "turn:8"; task = Some "task-a";
    basis = Some "before"; persona = "private persona"; route = "lane";
    subject = "Arrange the transitions"; context = "private evidence";
    source = Thought { turn = "turn:8"; call; resource; channel = None } }
;;

let invitation thread ask : F.input =
  { (input ask) with
    source = Panel { installation = "studio"; output = "panel-editor"; event = "event:" ^ ask;
                     channel_id = "main"; thread; ask; revision = "context" } }
;;

let draft text : F.draft =
  { text; runtime = "model"; input_tokens = Some 31; output_tokens = Some 7 }
;;

let with_store f () =
  let directory = Filename.temp_dir "keeper-fork-" ".store" in
  let open_again () = ok (S.open_store ~directory) in
  Fun.protect
    ~finally:(fun () ->
      Sys.readdir directory |> Array.iter (fun name -> Sys.remove (Filename.concat directory name));
      Unix.rmdir directory)
    (fun () -> f (open_again ()) open_again (Filename.concat directory "keeper-forks.sqlite3"))
;;

let create db i =
  match ok (S.submit db ~now:100. i) with
  | Created row -> row
  | Existing _ -> Alcotest.fail "unexpected duplicate"
;;

let claim db = ok (S.claim ~uid:"u" db ~trace:"lifetime" ~keeper ~now:101.)
let step db row change = ok (S.change db ~now:102. row change)
let ack db r = step db r (S.Acknowledge (some (S.receipt r)))
let find db id = some (ok (S.get db ~keeper ~id))

module D = Keeper_fork_dialogue

let dialogue ?(speaker="A") ?(team="home") ?(uid="u")
    ?(discord=false) ?(channel="news") ?(root="1") message =
  let route = if discord then D.Discord {parent=None;binding=Exact}
    else D.Slack {root;sender_team=Some team} in
  let address = D.address ~workspace:"studio" ~channel ~route ~message ~speaker ~receiver:"bot"
    |> Result.get_ok in
  let envelope = D.make address ~uid ~digest:("event-" ^ message)
    ~source:(`Assoc ["author",`String speaker]) |> Result.get_ok in
  {(input message) with task=None;basis=None;parent=D.audience envelope;
   context="question-" ^ message;source=Dialogue envelope},envelope
;;

let delivery db target (r:S.row) answer =
  let sending = step db r (Begin_effect (draft answer,Authorized)) in
  let proof = D.receipt target ~answer ~posted:("reply-" ^ r.id) |> Result.get_ok in
  let other = D.receipt target ~answer:"wrong text" ~posted:"not-the-answer" |> Result.get_ok in
  check "no substitution" (S.change db ~now:102. sending (Applied other) = Error Receipt_mismatch);
  step db sending (Applied proof)
;;

let conversations db _ path =
  let post pair = create db (fst pair) in
  let first, author = dialogue "1" in
  let a = create db first in
  let stranger = post (dialogue ~speaker:"B" "2") in
  let follow = post (dialogue "3") in
  let another = post (dialogue ~root:"21" "21") in
  let discord = post (dialogue ~discord:true "4") in
  let running = ok (S.claim_pass ~uid:"u" db ~keeper ~trace:"lifetime" ~now:101. ~blocked:[]
    ~prepared:[a;stranger;follow;another;discord]) in
  check "one speaker at a time per thread, other threads and Discord can proceed"
    (List.map (fun (r:S.row) -> r.id) running = [a.id;another.id;discord.id]);
  let first_running = List.hd running in
  check "no proposal-only shortcut" (S.change db ~now:101. first_running (Propose (draft "x"))
    = Error Invalid_transition);
  let confirmed = delivery db author first_running "first answer" in
  check "the next fork of the room waits until the answer is in the transcript"
    (claim db = None);
  ignore (ack db confirmed);
  let second = some (claim db) in
  check "earlier speaker owns the next ticket" (second.id=stranger.id);
  let answered = delivery db (snd (dialogue ~speaker:"B" "2")) second "B's answer" in
  ignore (ack db answered);
  let next = some (claim db) in
  check "the original speaker follows B" (next.id=follow.id);
  let prior = ok (S.dialogue_record None ~directory:(Filename.dirname path) ~keeper
    ~operation:(D.operation author.address)) |> some in
  check "disabled admission still sees the original ticket"
    (prior.id=a.id && Option.is_some prior.joined);
  check "no private task is copied" (Result.is_error
    (S.submit db ~now:104. {first with task=Some "private"}))
;;

let unknown_dialogue db reopen _ =
  let start = create db (fst (dialogue ~discord:true "1")) in
  let same = create db (fst (dialogue ~discord:true ~speaker:"B" "2")) in
  let peer = create db (fst (dialogue ~discord:true ~channel:"independent" "3")) in
  let active = some (claim db) in
  check "first message starts" (active.id = start.id);
  let sending = step db active (Begin_effect (draft "offered",Authorized)) in
  let uncertain = step db sending (Writer_exited "lost receipt") in
  ignore (ack db uncertain);
  let recovered = reopen () in
  check "station closure cannot forgive a lost connector receipt"
    (S.confirm_closed recovered ~now:120. (find recovered start.id) "not evidence" = Error Invalid_transition);
  check "nothing waits for the lost reply after a restart"
    (not (S.held (find recovered start.id))
     && List.map (fun (r:S.row) -> r.id) (ok (S.pending_for recovered ~keeper)) = [same.id;peer.id]);
  check "the same channel goes on" ((some (claim recovered)).id=same.id);
  check "other channels remain usable" ((some (claim recovered)).id=peer.id)
;;

let panel_replay db _ path =
  let directory = Filename.dirname path in
  let claimed store = ok (S.panel_claimed store ~directory ~keeper ~event:"event:one") in
  let reading store = ok (S.open_panels store ~directory) in
  check "no occurrence" (not (claimed None) && reading None = []);
  ignore (create db (input "a turn's own work"));
  let input = invitation "episode" "one" in
  let pending = create db input in
  check "held while live" (claimed (Some db));
  check "its webhook is still read" (reading (Some db) = ["event:one"] && reading None = ["event:one"]);
  ignore (ack db (step db pending Cancel));
  check "held on cold replay after join" (claimed None);
  check "its webhook is read no more" (reading None = []);
  check "another lifetime cannot claim the same source"
    (S.submit db ~now:105. {input with trace="new"} = Error Input_conflict);
  check "recipient owns the occurrence"
    (not (ok (S.panel_claimed None ~directory ~keeper:"another" ~event:"event:one")))
;;

let concurrent db _ _ =
  let count = 8 in
  let parallel f = Array.init count (fun _ -> Domain.spawn f) |> Array.map Domain.join in
  let submit () = ok (S.submit db ~now:101. (input "one")) in
  let replies = parallel submit in
  let first = Array.to_list replies |> List.filter_map (function
    | S.Created r -> Some r | Existing _ -> None) in
  Alcotest.(check int) "one admission" 1 (List.length first);
  let one = List.hd first in
  check "cannot change the frozen context"
    (S.submit db ~now:103. { one.input with context = "replacement" } = Error Input_conflict);
  check "another owner cannot read the input" (ok (S.get db ~keeper:"other" ~id:one.id) = None);
  ignore (create db (input ~owner:"other" "one"));
  let two = create db (input "two") in
  let claims = parallel (fun () -> claim db) |> Array.to_list |> List.filter_map Fun.id in
  let claimed = List.sort String.compare (List.map (fun (r:S.row) -> r.id) claims) in
  check "each waiting fork is claimed once under contention"
    (claimed = List.sort String.compare [one.id;two.id]);
  check "another owner claims its own fork"
    (Option.is_some (ok (S.claim db ~trace:"lifetime" ~keeper:"other" ~now:102.)))
;;

let ordering db reopen _ =
  let a = create db (input ~resource:"playlist" "slow") in
  let b = create db (input ~resource:"playlist" "follow") in
  let c = create db (input "fast") in
  let r1 = some (claim db) in
  let r2 = some (claim db) in
  check "same key waits, independent starts" (r1.id = a.id && r2.id = c.id);
  check "one resource never runs twice" (claim db = None);
  let fast = step db r2 (Propose (draft "first answer")) in
  check "private work cannot commit an effect"
    (S.change db ~now:22. r1 (Begin_effect (draft "secret", Authorized)) = Error Invalid_transition);
  let slow = ok (S.change db ~now:21. r1 (Propose (draft "second answer"))) in
  let db = reopen () in
  let ready = S.ready_in_order (ok (S.pending db)) in
  check "settlement order survives clock rollback" (ready = [fast; slow]);
  check "wrong pocket cannot close another" (S.change db ~now:103. fast
      (Acknowledge (some (S.receipt slow))) = Error Receipt_mismatch);
  let failed = step db fast (Delivery_failed "disk not available") in
  check "failure preserves the receipt"
    (S.receipt failed = S.receipt fast && (find (reopen ()) failed.id).last_delivery_failure <> None);
  let sent = ack db failed in
  check "delivery receipt is immutable" (S.receipt sent = S.receipt fast);
  check "cannot acknowledge twice"
    (S.change db ~now:104. sent (Acknowledge (some (S.receipt sent))) = Error Invalid_transition);
  check "stale writer cannot mutate" (S.change db ~now:104. failed Cancel = Error Stale_revision);
  ignore (ack db slow);
  check "next on same resource" ((some (claim db)).id = b.id);
  let page = ok (S.history db ~keeper ~before:(Some c.ticket) ~limit:2) in
  check "proof retained after delivery" (List.map (fun (r:S.row) -> r.id) page = [b.id;a.id]);
  match sent.phase, sent.settled with
  | Joined result, Some (sequence, _) ->
    let pocket = F.pocket sent.input ~sequence ~basis:(Some "after") result in
    check "no mutable context or persona"
      (not (List.exists (fun name -> Yojson.Safe.Util.member name pocket <> `Null) ["context";"persona"]));
    check "stale pocket labelled" (Yojson.Safe.Util.member "basis" pocket = `String "historical")
  | _ -> Alcotest.fail "unsettled pocket"
;;

let recovery db reopen _ =
  let first = create db (invitation "episode" "one") in
  let next = create db (invitation "episode" "two") in
  let independent = create db (invitation "new episode" "three") in
  let active = some (claim db) in
  let db = reopen () in
  ignore (step db (find db first.id) (Writer_exited "prior process exited"));
  let retry = some (claim db) in
  check "only pure work is reissued" (active.id = retry.id && active.revision <> retry.revision);
  let answer = draft "decision" in
  check "ABA cannot dispatch"
    (S.change db ~now:104. active (Begin_effect (answer,Authorized)) = Error Stale_revision);
  List.iter (fun clearance ->
    check "authority required" (S.change db ~now:104. retry (Begin_effect (answer,clearance))
       = Error Invalid_transition)) L.[Stale;Revoked;Unreadable];
  let sending = step db retry (Begin_effect (answer,Authorized)) in
  check "stop after dispatch refuses even with stale input"
    (S.request_cancel db ~now:105. first = Error Invalid_transition);
  check "cancel cannot erase intent" (S.change db ~now:105. sending Cancel = Error Invalid_transition);
  let db = reopen () in
  let unknown = step db (find db first.id) (Writer_exited "station effect unknown") |> ack db in
  check "uncertainty survives join" (S.held unknown);
  let unrelated = some (claim db) in
  check "uncertain holds only its own resource" (unrelated.id = independent.id);
  check "same thread remains held" (claim db = None);
  let closed = step db unknown (Destination_closed "question one has closed") in
  check "resolution preserves original result" (closed.phase = unknown.phase && not (S.held closed));
  check "next on that thread" ((some (claim db)).id = next.id);
  check "uncertain cannot dispatch again"
    (S.change db ~now:107. closed (Begin_effect (answer, Authorized)) = Error Invalid_transition)
;;

let cancellation db reopen _ =
  let before_start = create db (input ~resource:"playlist" "a") in
  let b = create db (input ~resource:"playlist" "b") in
  let waiting = create db (input ~resource:"playlist" "c") in
  let a = some (claim db) in
  let stop () = ok (S.request_cancel db ~now:102. before_start) in
  let stopping = stop () in
  check "start race stops the original worker" (stopping.phase = Stopping);
  check "idempotent while stopping" (stop () = stopping);
  check "a stopping row still holds its resource" (claim db = None);
  check "late answer cannot win" (S.change db ~now:103. a (Propose (draft "late")) = Error Stale_revision);
  let stopped = step db stopping Worker_stopped in
  check "worker exit settles cancellation" (stopped.phase = Ready Cancelled);
  check "the same resource starts after the worker exits" ((some (claim db)).id = b.id);
  check "lost cancellation receipt" (stop () = stopped);
  let joined = ack db stopped in
  check "no second delivery after stop replay" (stop () = joined);
  check "waiting cancellation" ((step db waiting Cancel).phase = Ready Cancelled);
  check "no duplicate work on reopen" (claim (reopen ()) = None)
;;

let damage db reopen path =
  let r = create db (input "a") in
  ignore (some (claim db));
  let handle = Sqlite3.db_open path in
  Sqlite3.Rc.check (Sqlite3.exec handle "DELETE FROM fork_events");
  check "damaged handle closes" (Sqlite3.db_close handle);
  check "no recovery fallback" (match S.get (reopen ()) ~keeper ~id:r.id with
    | Error (Corrupt _) -> true | _ -> false);
  check "no mutation after damage" (Result.is_error (S.claim db ~trace:"lifetime" ~keeper ~now:50.));
  Unix.rename path (path ^ ".old");
  check "no silent replacement" (Result.is_error (S.pending db))
;;

module Runner = Keeper_fork_runner
module Promise = Eio.Promise

let owner trace : Runner.owner = {trace;uid=Some "u";current=(fun () -> true)}

let hooks ~prepare ~deliver : Runner.hooks =
  { now = Unix.gettimeofday; io = { run = (fun f -> f ()) };
    active_owner = (fun ~keeper:_ -> Some (owner "lifetime"));
    capture = (fun _ -> failwith "unexpected delivery");
    panel = (fun ~owner:_ ~same_station:_ _ -> Runner.Prepared prepare); prepare=(fun ~owner:_ -> prepare); deliver; observe = (fun _ -> None);
    error = (fun ~keeper:_ msg -> Format.eprintf "%s@." msg) }
;;

let interrupted_handoff db reopen _ =
  let ready pair =
    let pending = create db (fst pair) in
    let r = some (claim db) in
    check "claim the next input" (r.id = pending.id);
    delivery db (snd pair) r "answer" in
  let parent name =
    let _ = create db (input name) in
    let r = some (claim db) in
    step db r (Propose (draft name)) in
  let head = ready (dialogue "1") in
  let follow = create db (fst (dialogue ~speaker:"B" "2")) in
  check "the next speaker of the room waits for the first answer's line" (claim db = None);
  let one = parent "one" in
  let other = ready (dialogue ~root:"different" "3") in
  let discord = ready (dialogue ~discord:true "4") in
  let two = parent "two" in
  let run ~outage =
    let db = reopen () in
    let observed = ref [] and started = ref false and next = ref [] in
    let complete, finish = Promise.create () in
    let deliver (r:S.row) ~receipt =
      if r.id = head.id && outage then (
        started := true;
        (* A failed destination cannot acquire another room's turn. *)
        Error "transcript offline")
      else (observed := r.id :: !observed; Ok receipt) in
    let changed ~keeper:_ =
      if outage
         && List.for_all (fun (r:S.row) -> Option.is_some (find db r.id).joined) [one;two;other;discord]
         && Option.is_some (find db head.id).last_delivery_failure
      then ignore (Promise.try_resolve finish () : bool) in
    (* The room's next speaker can start only after the first answer joins.
       It stays in the model until the runner stops. The runner turns an
       exception from prepare into a refusal, so the start is recorded first. *)
    let prepare (r:S.row) =
      next := r.id :: !next;
      if outage then Alcotest.fail "a handoff never invokes the model";
      ignore (Promise.try_resolve finish () : bool);
      Eio.Fiber.await_cancel () in
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn env#clock 10. (fun () ->
        Eio.Switch.run (fun sw ->
          let hooks = {(hooks ~prepare ~deliver) with error=(fun ~keeper:_ _ -> ())} in
          ignore (Runner.start ~changed ~sw db hooks);
          Promise.await complete)));
    let order a b =
      List.rev !observed |> List.filter (fun id -> id=a.S.id || id=b.S.id) in
    if outage then (
      check "an unavailable transcript holds only its own next handoff"
        (!started && order head follow = [] && (find db follow.id).joined=None);
      check "nothing starts while the failed answer holds its room" (!next = []);
      check "parent order spans independently recorded replies" (order one two=[one.id;two.id]);
      check "both other destinations returned exactly once"
        (List.length !observed=4 && List.mem other.id !observed && List.mem discord.id !observed))
    else (
      check "the restarted transcript records the first answer" (List.rev !observed=[head.id]);
      check "then the runner starts the next speaker of the room" (!next=[follow.id])) in
  run ~outage:true;
  run ~outage:false
;;

let handoff_burst db reopen _ =
  let count = 24 in
  let requests = List.init count (fun index ->
    let id = string_of_int index in
    let input,auth = dialogue ~root:id id in
    ignore (create db input);
    delivery db auth (some (claim db)) "answer") in
  let db = reopen () in
  let waking,resume = Promise.create () and observed,again = Promise.create () in
  let done_,finish = Promise.create () in
  let wakes = ref 0 and delivered = ref [] in
  let deliver (r:S.row) ~receipt =
    Eio.Fiber.yield ();
    delivered := r.id :: !delivered;
    Ok receipt in
  let changed ~keeper:_ =
    if ok (S.owners db) = [] then ignore (Promise.try_resolve finish () : bool) in
  let released ~keeper:_ =
    incr wakes;
    if !wakes = 1 then Promise.await waking else ignore (Promise.try_resolve again () : bool) in
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn env#clock 20. (fun () -> Eio.Switch.run (fun sw ->
      let prepare _ = Alcotest.fail "delivery cannot compute" in
      ignore (Runner.start ~changed ~released ~sw db (hooks ~prepare ~deliver));
      Promise.await done_;
      Eio.Fiber.yield ();
      check "a busy owner has just one pending mailbox caller" (!wakes = 1);
      Promise.resolve resume ();
      Promise.await observed)));
  check "a single extra refresh covers all releases" (!wakes=2);
  check "all delivery ids attempted exactly once"
    (List.sort String.compare !delivered =
     List.sort String.compare (List.map (fun (r:S.row) -> r.id) requests))
;;

let observer_is_not_an_owner db _ _ =
  let row = input "observer" in
  let history = ref [] and deliveries = ref 0 in
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let done_, finish = Promise.create () in
  let changed ~keeper:name =
    let current = find db (F.id row) in
    history := (name, F.phase_name current.phase) :: !history;
    if current.joined <> None then Promise.resolve finish ();
    failwith "observer unavailable" in
  let prepare _ = Runner.Proposal (draft "ready") in
  let deliver _ ~receipt = incr deliveries; Ok receipt in
  let runner = Runner.start ~changed ~sw db
      { (hooks ~prepare ~deliver) with error=(fun ~keeper:_ _ -> ()) } in
  ignore (ok (Runner.submit runner row));
  Promise.await done_;
  check "observer sees only committed changes for the exact Keeper"
    (List.rev !history = List.map (fun phase -> keeper,phase) ["waiting";"running";"ready";"joined"]);
  check "observer failure cannot replay a delivery" (!deliveries = 1)
;;

let retired_waiter db _ _ =
  let older = create db { (input ~resource:"playlist" "old") with trace="retired" } in
  let live = create db (input ~resource:"playlist" "current") in
  check "a new lifetime skips older waiters" ((some (claim db)).id = live.id);
  check "an occupied resource spans lifetimes"
    (ok (S.claim db ~keeper ~trace:"retired" ~now:101.) = None);
  check "old work is still durable" ((find db older.id).phase = Waiting)
;;

let retired_hold db _ _ =
  ignore (create db (invitation "episode" "one"));
  let r = some (claim db) in
  let intent = step db r (Begin_effect (draft "private answer", Authorized)) in
  let old = step db intent (Outcome_unknown "receipt lost") in
  let new_input thread question = { (invitation thread question) with trace="next" } in
  let next = create db (new_input "episode" "two") in
  let independent = create db (new_input "another" "three") in
  let free, release = Promise.create () and done_, finish = Promise.create () in
  let started = ref [] and returned = ref [] in
  let prepare (row : S.row) =
    started := row.id :: !started;
    if row.id = independent.id then Promise.resolve release ();
    Runner.Proposal (draft row.id)
  in
  let observe (row : S.row) =
    check "the original occurrence" (row.id = old.id);
    Promise.await free;
    Some "the exact invitation is now closed"
  in
  let deliver (row : S.row) ~receipt =
    returned := row.id :: !returned;
    if row.id = next.id then Promise.resolve finish ();
    Ok receipt
  in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db { (hooks ~prepare ~deliver) with
        active_owner=(fun ~keeper:_ -> Some (owner "next")); observe });
      Promise.await done_));
  check "only new work was prepared" (List.rev !started = [independent.id; next.id]);
  check "only current results delivered" (not (List.mem old.id !returned));
  let settled = find db old.id in
  check "evidence releases resource and preserves the uncertain outcome"
    (settled.phase = old.phase && not (S.held settled))
;;

let retired_trace db _ _ =
  let retired = create db { (input "earlier") with trace="retired" } in
  let current = create db (input "current") in
  ignore (step db retired Cancel);
  ignore (step db current Cancel);
  let confirmed, confirm = Promise.create () in
  let delivered = ref [] in
  let deliver (r : S.row) ~receipt =
    delivered := r.id :: !delivered;
    ignore (Promise.try_resolve confirm () : bool);
    Ok receipt
  in
  let prepare _ = Alcotest.fail "nothing waits to start" in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db (hooks ~prepare ~deliver));
      Promise.await confirmed));
  check "only current lifetime returned" (!delivered = [current.id]);
  check "old outcome remains durable" ((find db retired.id).phase = Ready Cancelled)
;;

let parallel db _ _ =
  let one = create db (input ~resource:"episode" "slow") in
  let two = create db (input ~resource:"episode" "dependent") in
  let three = create db (input "ready") in
  let first, open_first = Promise.create () in
  let done_, finish = Promise.create () in
  let events = ref [] in
  let record stage id = events := (stage, id) :: !events in
  let prepare (r : S.row) =
    record "start" r.id;
    if r.id = one.id then Promise.await first;
    record "end" r.id;
    Runner.Proposal (draft r.id)
  in
  let deliver (r : S.row) ~receipt =
    record "join" r.id;
    if r.id = three.id then Promise.resolve open_first ();
    if r.id = two.id then Promise.resolve finish ();
    Ok receipt
  in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db (hooks ~prepare ~deliver));
      Promise.await done_));
  let order = List.rev !events in
  let index item = some (List.find_index ((=) item) order) in
  check "no head of line blocking" (index ("join",three.id) < index ("end",one.id));
  check "same resource never overlaps" (index ("end",one.id) < index ("start",two.id));
  check "sibling completed inside first lifetime" (index ("start",one.id) < index ("end",three.id));
  check "acknowledgements durably closed" (ok (S.pending db) = [])
;;

let worker_cancel db _ _ =
  let first = create db (input "stop") in
  let entered, started = Promise.create () in
  let done_, finish = Promise.create () in
  let cleaned = ref false and cleaned_at_return = ref false in
  let prepare (r : S.row) =
    Promise.resolve started r;
    Fun.protect ~finally:(fun () -> cleaned := true) Eio.Fiber.await_cancel
  in
  let deliver _ ~receipt =
    cleaned_at_return := !cleaned;
    Promise.resolve finish ();
    Ok receipt
  in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      let runner = Runner.start ~sw db (hooks ~prepare ~deliver) in
      let r = Promise.await entered in
      ignore (ok (Runner.cancel runner r));
      Promise.await done_));
  check "the stop returns after exact worker cleanup" !cleaned_at_return;
  check "one cancelled result" ((find db first.id).phase = Joined Cancelled)
;;

let lost_ack db reopen _ =
  let row = create db (invitation "thread" "ask") in
  let issued = ref 0 and stored = ref None in
  let prepare _ =
    Runner.Authorized_effect (draft "spoken words", fun _ ->
      let before = find db row.id in
      incr issued;
      match before.phase with
      | Dispatching _ -> Runner.Confirmed "segment"
      | _ -> Runner.Not_applied "missing durable intent")
  in
  let accepted, accept = Promise.create () in
  let deliver _ ~receipt =
    stored := Some receipt;
    Promise.resolve accept ();
    Eio.Fiber.await_cancel ()
  in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db (hooks ~prepare ~deliver));
      Promise.await accepted));
  let db = reopen () in
  check "result before unacknowledged delivery" ((find db row.id).phase =
         Ready (Applied (draft "spoken words","segment")));
  let done_, finish = Promise.create () in
  let deliver _ ~receipt:_ = Promise.resolve finish (); Ok (some !stored) in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db (hooks ~prepare ~deliver));
      Promise.await done_));
  check "no second external effect" (!issued = 1);
  check "same receipt closes on restart" ((find db row.id).phase =
         Joined (Applied (draft "spoken words","segment")))
;;

let hide_record path (r : S.row) =
  let handle = Sqlite3.db_open path in
  Sqlite3.Rc.check (Sqlite3.exec handle
      (Printf.sprintf "UPDATE forks SET pending=0 WHERE ticket=%Ld" r.ticket));
  check "active index fault injected" (Sqlite3.changes handle = 1 && Sqlite3.db_close handle)
;;

let damaged_partition db _ path =
  let head = create db (invitation "show" "a") in
  let tail = create db (invitation "show" "b") in
  let other = create db (input ~owner:"b" "other") in
  let r = some (claim db) in
  ignore (step db r (Begin_effect (draft "one", Authorized)));
  hide_record path head;
  check "an index cannot release the resource" (Result.is_error (S.claim db ~trace:"lifetime" ~keeper ~now:102.));
  let bad, record = Promise.create () and delivered, finish = Promise.create () in
  let prepare _ = Runner.Proposal (draft "ok") in
  let deliver (r : S.row) ~receipt =
    if r.id = other.id then Promise.resolve finish ();
    Ok receipt
  in
  let error ~keeper:name _ = if name = Some keeper then ignore (Promise.try_resolve record ()) in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db { (hooks ~prepare ~deliver) with error });
      Promise.await bad;
      Promise.await delivered));
  check "damaged partition still holds the next ticket" ((find db tail.id).phase = Waiting);
  check "independent keeper finishes" (ok (S.pending_for db ~keeper:"b") = [])
;;

(* The statements the changelog of #60624 gives an operator, with masc
   stopped: they delete every Slack conversation fork whose route tag is not
   the one a Keeper's own app writes, from the three tables, and nothing
   else. *)
let unreadable_slack_forks = {|
CREATE TEMP TABLE unread AS SELECT ticket FROM forks
 WHERE json_extract(input,'$[9][0]')='dialogue'
   AND json_extract(input,'$[9][1][0][0][0]')='slack'
   AND json_extract(input,'$[9][1][0][0][3]') IS NOT 'dedicated';
DELETE FROM fork_events WHERE ticket IN unread;
DELETE FROM fork_live WHERE ticket IN unread;
DELETE FROM forks WHERE ticket IN unread;
|}

let contains text part =
  let n = String.length part in
  let rec from i = i + n <= String.length text && (String.sub text i n = part || from (i + 1)) in
  from 0
;;

(* A Slack row with a route tag no Keeper app writes stops only its own
   Keeper's reads, and the error names the fork and the Keeper. *)
let unreadable_slack_route db _ path =
  let mine = create db (fst (dialogue ~root:"7" "mine")) in
  let theirs = create db { (fst (dialogue ~root:"8" "theirs")) with keeper = "other" } in
  let sql statements =
    let handle = Sqlite3.db_open path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close handle : bool))
      (fun () -> Sqlite3.Rc.check (Sqlite3.exec handle statements))
  in
  sql (Printf.sprintf
         "UPDATE forks SET input=json_replace(input,'$[9][1][0][0][3]','retired') WHERE ticket=%Ld"
         mine.ticket);
  let ids rows = List.map (fun (r : S.row) -> r.id) rows in
  (match S.pending_for db ~keeper with
   | Error (S.Corrupt detail) ->
     check "the error names the fork" (contains detail mine.id);
     check "the error names its Keeper" (contains detail keeper)
   | Error e -> Alcotest.fail (S.describe e)
   | Ok (_ : S.row list) -> Alcotest.fail "a Slack route with another tag was read");
  check "another Keeper still reads" (ids (ok (S.pending_for db ~keeper:"other")) = [ theirs.id ]);
  sql unreadable_slack_forks;
  check "the Keeper reads again" (ok (S.pending_for db ~keeper) = []);
  check "the other Keeper keeps its fork" (ids (ok (S.pending_for db ~keeper:"other")) = [ theirs.id ])
;;

let transient_partition db _ path =
  let question = create db (invitation "episode" "first") in
  let other = create db (input "independent") in
  let tail = create db (input "later") in
  let enter,started = Promise.create () and armed,go = Promise.create () in
  let restored,repair = Promise.create () and completed,finish = Promise.create () in
  let checks = ref 0 and done_ = ref 0 and order = ref [] in
  let prepare (r:S.row) =
    order := r.id :: !order;
    if r.id = other.id then (Promise.resolve started ();Promise.await armed);
    Runner.Proposal (draft "ok") in
  let panel ~owner:_ ~same_station:_ _ =
    incr checks;
    if !checks = 1 then (
      Promise.await enter;
      hide_record path question;
      Promise.resolve go ();
      Runner.Wait_for_station)
    else Runner.Prepared prepare in
  let deliver _ ~receipt =
    incr done_;
    if !done_ = 2 then Promise.resolve finish ();
    Ok receipt in
  let error ~keeper:name why =
    if name = Some keeper && not (Promise.is_resolved restored) then (
      let handle = Sqlite3.db_open path in
      Sqlite3.Rc.check (Sqlite3.exec handle
          (Printf.sprintf "UPDATE forks SET pending=1 WHERE ticket=%Ld" question.ticket));
      check "restored test index" (Sqlite3.changes handle = 1 && Sqlite3.db_close handle);
      Promise.resolve repair ())
    else Alcotest.fail why
  in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      let runner = Runner.start ~sw db {(hooks ~prepare ~deliver) with panel;error} in
      Promise.await restored;
      Runner.signal runner;
      Promise.await completed)));
  check "unrelated signal cannot retry an unready station" (!checks = 1);
  check "later work can still run" (List.rev !order = [other.id;tail.id])
;;

let journal_disappears ~missing db _ path =
  let r = create db (input "offline-read") in
  let armed = ref false and injected = ref 0 and attempts = ref 0 and errors = ref 0 in
  let complete,finish = Promise.create () and interrupted,observed = Promise.create () in
  let run f =
    if !armed && !injected < missing then (
      (* A different file cannot stand in for this journal. Restore the
         exact same inode before the attempted recovery transaction. *)
      incr injected;
      let parked = path ^ ".parked" in
      Unix.rename path parked;
      Fun.protect ~finally:(fun () -> Unix.rename parked path) f)
    else (
      let result = f () in
      if not !armed && (find db r.id).phase = Running then armed := true;
      result) in
  let prepare _ = incr attempts;Runner.Proposal (draft "one") in
  let deliver _ ~receipt = Promise.resolve finish ();Ok receipt in
  let error ~keeper:_ _ = incr errors; if !errors = 3 then Promise.resolve observed () in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      let runner = Runner.start ~sw db {(hooks ~prepare ~deliver) with error;io={run}} in
      if missing = 3 then (
        (* The exit signal has been consumed by one unavailable scan.
           Discovery may resume only on a new external hint. *)
        Promise.await interrupted;
        Eio.Fiber.yield ();
        check "no busy loop after a failed discovery" (!errors = 3 && !attempts = 0);
        Runner.pulse runner);
      Promise.await complete)));
  let final = find db r.id in
  check "first read outage retried without a maintenance wake"
    (!injected = missing && !attempts = 1 && !errors = missing && Option.is_some final.joined
     && Option.exists (fun (c:S.claims) -> c.count = 2) final.claims)
;;

let damaged_observation db _ path =
  ignore (create db (invitation "show" "a"));
  let r = some (claim db) in
  let intent = step db r (Begin_effect (draft "one", Authorized)) in
  let unknown = step db intent (Outcome_unknown "disconnected") |> ack db in
  hide_record path unknown;
  check "hidden unresolved effect still discoverable" (ok (S.owners db) = [keeper]);
  let tail = create db (invitation "show" "b") in
  check "held key cannot be released by a stale index" (Result.is_error (S.claim db ~trace:"lifetime" ~keeper ~now:102.));
  check "same key stays queued" ((find db tail.id).phase = Waiting)
;;

let cancellation_isolation db _ _ =
  let first = create db (input "a") in
  let second = create db (invitation "another" "b") in
  let third = create db (input "c") in
  let local_cancel () =
    Eio.Cancel.sub (fun scope ->
      Eio.Cancel.cancel scope (Failure "local call cancelled");
      Eio.Fiber.check ();
      Alcotest.fail "cancellation not propagated")
  in
  let prepare (r : S.row) =
    if r.id = first.id then local_cancel ()
    else if r.id = second.id then Runner.Authorized_effect (draft "panel", fun _ -> local_cancel ())
    else Runner.Proposal (draft "next")
  in
  let done_, finish = Promise.create () and remaining = ref [first.id; second.id; third.id] in
  let deliver (r : S.row) ~receipt =
    remaining := List.filter ((<>) r.id) !remaining;
    if !remaining = [] then Promise.resolve finish ();
    Ok receipt
  in
  Eio_main.run (fun _ ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db (hooks ~prepare ~deliver));
      Promise.await done_));
  check "model interruption is local" (match (find db first.id).phase with
      | Joined (Failed _) -> true | _ -> false);
  check "effect interruption retains uncertainty" (S.held (find db second.id));
  check "unrelated sibling delivered" ((find db third.id).phase = Joined (Proposed (draft "next")))
;;

let notify_cancellation db _ _ =
  let errors = ref [] in
  let mode = ref `Fail_both in
  let entered, notify_entered = Promise.create () in
  let error_entered, notify_error_entered = Promise.create () in
  let changed ~keeper:_ =
    match !mode with
    | `Fail_both | `Cancel_in_error -> failwith "observer unavailable"
    | `Cancel_in_changed ->
      ignore (Promise.try_resolve notify_entered () : bool);
      Eio.Fiber.await_cancel ()
  in
  let error ~keeper:name msg =
    errors := (name, msg) :: !errors;
    match !mode with
    | `Fail_both -> failwith "error hook unavailable"
    | `Cancel_in_error ->
      ignore (Promise.try_resolve notify_error_entered () : bool);
      Eio.Fiber.await_cancel ()
    | `Cancel_in_changed -> ()
  in
  let prepare _ = Alcotest.fail "no owner should claim work here" in
  let deliver _ ~receipt = Ok receipt in
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      Eio.Switch.run (fun sw ->
        let runner =
          Runner.start ~changed ~sw db
            { (hooks ~prepare ~deliver) with
              active_owner = (fun ~keeper:_ -> None); error }
        in
        (* Ordinary exceptions from both [changed] and [hooks.error] are
           caught and reported without failing admission. *)
        (match Runner.submit runner (input "ordinary-failure") with
         | Ok (S.Created _) -> ()
         | Ok (S.Existing _) | Error _ -> Alcotest.fail "ordinary observer failure broke submit");
        check "ordinary observer failure recorded"
          (!errors = [ Some keeper, "fork observer failed" ]);
        (* Caller cancellation raised inside [changed] propagates out of [submit]. *)
        mode := `Cancel_in_changed;
        let cancelled_in_changed = ref false in
        Eio.Fiber.first
          (fun () ->
             match Runner.submit runner (input "cancel-in-changed") with
             | _ -> Alcotest.fail "submit swallowed caller cancellation from changed"
             | exception (Eio.Cancel.Cancelled _ as exn) ->
               cancelled_in_changed := true;
               raise exn)
          (fun () -> Promise.await entered);
        check "caller cancellation from changed propagates" !cancelled_in_changed;
        check "caller cancellation is not misreported as observer failure"
          (List.length !errors = 1);
        (* Caller cancellation raised inside [hooks.error] after an ordinary
           [changed] failure also propagates instead of being swallowed. *)
        mode := `Cancel_in_error;
        let cancelled_in_error = ref false in
        Eio.Fiber.first
          (fun () ->
             match Runner.submit runner (input "cancel-in-error") with
             | _ -> Alcotest.fail "submit swallowed caller cancellation from hooks.error"
             | exception (Eio.Cancel.Cancelled _ as exn) ->
               cancelled_in_error := true;
               raise exn)
          (fun () -> Promise.await error_entered);
        check "caller cancellation from hooks.error propagates" !cancelled_in_error)))
;;

let release_notifier_error_cancellation db reopen _ =
  let ready pair =
    let pending = create db (fst pair) in
    let r = some (claim db) in
    check "claim ready dialogue" (r.id = pending.id);
    delivery db (snd pair) r "answer"
  in
  ignore (ready (dialogue ~root:"1" "1") : S.row);
  let second = ready (dialogue ~root:"2" "2") in
  let db = reopen () in
  let wake_entered, notify_wake_entered = Promise.create () in
  let second_joined, notify_second_joined = Promise.create () in
  let error_entered, notify_error_entered = Promise.create () in
  let wake_calls = ref 0 in
  let deliver (r : S.row) ~receipt =
    if r.id = second.id then Promise.await wake_entered;
    Ok receipt
  in
  let changed ~keeper:_ =
    if Option.is_some (find db second.id).joined then
      ignore (Promise.try_resolve notify_second_joined () : bool)
  in
  let released ~keeper:_ =
    incr wake_calls;
    if !wake_calls = 1 then (
      ignore (Promise.try_resolve notify_wake_entered () : bool);
      Promise.await second_joined;
      Eio.Fiber.yield ();
      failwith "release wake failed")
  in
  let error ~keeper:_ _ =
    ignore (Promise.try_resolve notify_error_entered () : bool);
    Eio.Fiber.await_cancel ()
  in
  let prepare _ = Alcotest.fail "delivery cannot compute" in
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      Eio.Switch.run (fun sw ->
        ignore
          (Runner.start ~changed ~released ~sw db
             { (hooks ~prepare ~deliver) with error });
        Promise.await error_entered)));
  check "cancelled release error reporting stops drain instead of looping"
    (!wake_calls = 1)
;;

let workspace db _ _ =
  let other = create db (input "same") in
  with_store (fun second _ _ ->
    let own = create second (input "same") in
    check "different database name space"
      (S.change second ~now:103. other Cancel = Error Stale_revision);
    check "original revision still held" ((find second own.id).phase = Waiting)) ()
;;

let envelope ask =
  let p = match (invitation "episode" ask).source with
    | Panel p -> p | _ -> Alcotest.fail "fixture requires a question" in
  let input = { (input ask) with
    parent=p.event; context=p.event;
    source=Panel_delivery {installation=p.installation; output=p.output; event=p.event}} in
  input, p
;;

let seal_once db reopen _ =
  let raw, p = envelope "first" in
  let received = create db raw in
  check "original event lives before any read" (received.phase = Awaiting_snapshot);
  check "an envelope cannot start the model" (claim db = None);
  check "an envelope cannot claim a write"
    (S.change db ~now:2. received (Begin_effect (draft "not yet", Authorized)) = Error Invalid_transition);
  check "wrong event is refused"
    (S.change db ~now:2. received (Capture ({p with event="other"}, "context")) = Error Invalid_transition);
  let db = reopen () in
  let sealed = step db received (Capture (p,"question")) in
  check "the asserted origin survives" (sealed.input = {raw with source=Panel p;context="question"});
  check "snapshot cannot change twice"
    (S.change db ~now:2. sealed (Capture (p,"new answer")) = Error Invalid_transition);
  check "late read cannot write over it"
    (S.change db ~now:2. received (Capture (p,"again")) = Error Stale_revision);
  let db = reopen () in
  (match ok (S.submit db ~now:12. raw) with
   | Existing r ->
     check "delivery replay sees the frozen question" (r.input = sealed.input && r.phase = Waiting)
   | Created _ -> Alcotest.fail "replayed invitation created a new row");
  check "post-seal redelivery cannot change the original header"
    (S.submit db ~now:12. {raw with persona="other"} = Error Input_conflict);
  let active = some (claim db) in
  let reservation = step db active (Begin_effect (draft "answer",Authorized)) in
  check "only the current dispatch can issue" (ok (S.can_issue db reservation Authorized));
  ignore (step db reservation (Outcome_unknown "lost acknowledgement"));
  check "late RPC cannot use a retired reservation" (not (ok (S.can_issue db reservation Authorized)))
;;

let cancel_after_capture db _ _ =
  let raw,p = envelope "cancel" in
  let original = create db raw in
  let _ = step db original (Capture (p,"sealed")) in
  check "stale writer cannot mutate a sealed invitation"
    (S.change db ~now:104. original Cancel = Error Stale_revision);
  let cancelled = ok (S.request_cancel db ~now:105. original) in
  check "stop still targets the same admission" (cancelled.phase = Ready Cancelled);
  check "cancellation is idempotent" ((ok (S.request_cancel db ~now:106. original)).revision = cancelled.revision)
;;

let slow_capture db _ _ =
  let first, p = envelope "first" and second, q = envelope "second" in
  let original = create db first and next = create db second in
  let independent = create db (input "independent") in
  let reading, begin_read = Promise.create () and work, reached_parent = Promise.create () in
  let all, done_ = Promise.create () in
  let same_thread = ref [] and arrivals = ref [] in
  let capture (row : S.row) =
    if row.id = original.id then (
      Promise.resolve begin_read ();
      Promise.await work;
      Runner.Question (p, "first snapshot"))
    else Runner.Question (q, "second snapshot")
  in
  let prepare (row : S.row) =
    if row.id = independent.id then Promise.await reading
    else same_thread := row.input.context :: !same_thread;
    Runner.Proposal (draft row.input.context)
  in
  let deliver (row : S.row) ~receipt =
    arrivals := row.id :: !arrivals;
    if row.id = independent.id then Promise.resolve reached_parent ();
    if row.id = next.id then Promise.resolve done_ ();
    Ok receipt
  in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db {(hooks ~prepare ~deliver) with capture});
      Promise.await all)));
  check "a slow station read does not hold up independent work" (List.rev !arrivals = [independent.id; original.id; next.id]);
  check "conversation resolved in ticket order" (List.rev !same_thread = ["first snapshot"; "second snapshot"])
;;

let station_fairness db _ _ =
  let invitation, p = envelope "one" and followup, q = envelope "two" in
  let remote, r = envelope "three" in
  let r = {r with installation="other"} in
  let remote = { remote with source=Panel_delivery
      {installation=r.installation; output=r.output; event=r.event} } in
  let first = create db invitation in
  let second = create db followup in
  let third = create db remote in
  let blocked, release = Promise.create () and opened, busy = Promise.create () in
  let remote_done, done_ = Promise.create () and all, finished = Promise.create () in
  let arrived = ref [] and seals = ref [] in
  let capture (row : S.row) =
    let snapshot = if row.id = first.id then (
        Promise.resolve busy ();
        Promise.await blocked;
        p)
      else if row.id = second.id then q else r in
    seals := row.id :: !seals;
    Runner.Question (snapshot,"question")
  in
  let prepare _ = Runner.Proposal (draft "consider this") in
  let deliver (row : S.row) ~receipt =
    arrived := row.id :: !arrived;
    if row.id = third.id then Promise.resolve done_ ();
    if row.id = second.id then Promise.resolve finished ();
    Ok receipt
  in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db {(hooks ~prepare ~deliver) with capture});
      Promise.await opened;
      Promise.await remote_done;
      check "same station still unsealed" ((find db second.id).phase = Awaiting_snapshot);
      Promise.resolve release ();
      Promise.await all)));
  check "independent read, then ordered questions" (List.rev !seals = [third.id;first.id;second.id]);
  check "one canonical sequence" (List.rev !arrived = [third.id;first.id;second.id])
;;

let revoked_capture db _ _ =
  let invitation, p = envelope "revoked" in
  let original = create db invitation in
  let current = ref (Some "lifetime") in
  let returned, finish = Promise.create () in
  let capture _ =
    current := Some "replacement";
    Promise.resolve finish ();
    Runner.Question (p,"private old question")
  in
  let prepare _ = Alcotest.fail "unexpected computation" in
  let deliver _ ~receipt:_ = Alcotest.fail "unexpected delivery" in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      ignore (Runner.start ~sw db {(hooks ~prepare ~deliver) with
        capture; active_owner=(fun ~keeper:_ -> Option.map owner !current)});
      Promise.await returned;
      Eio.Fiber.yield ())));
  let after = find db original.id in
  check "a later trace cannot seal the question"
    (after.phase = Awaiting_snapshot && after.input = invitation)
;;

let restart_readiness db reopen _ =
  let raw, p = envelope "recover" in
  let pending = create db raw in
  let db = reopen () in
  let personal = create db (input "while-down") in
  let reads = ref 0 and attempts = ref 0 and sends = ref 0 in
  let station_open = ref false and owner_ready = ref false in
  let first, observed = Promise.create () and second, deferred = Promise.create () in
  let work, work_done = Promise.create () and completed, finish = Promise.create () in
  let capture _ =
    incr reads;
    if not !station_open then (
      ignore (Promise.try_resolve observed () : bool);
      Runner.Not_available)
    else Runner.Question (p,"question")
  in
  let prepare (row : S.row) =
    if row.id = personal.id || row.input.keeper <> keeper then Runner.Proposal (draft "independent")
    else Runner.Authorized_effect (draft "answer",fun _ -> incr sends; Runner.Confirmed "done")
  in
  let panel ~owner:_ ~same_station:_ _ =
    incr attempts;
    if !attempts = 1 then (Promise.resolve deferred (); Runner.Wait_for_station)
    else Runner.Prepared prepare
  in
  let deliver (r : S.row) ~receipt =
    if r.id = personal.id then Promise.resolve work_done ()
    else if r.id = pending.id then Promise.resolve finish ();
    Ok receipt
  in
  let active_owner ~keeper:_ = if !owner_ready then Some (owner "lifetime") else None in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      let runner = Runner.start ~sw db {(hooks ~prepare ~deliver) with capture;active_owner;panel} in
      Eio.Fiber.yield ();
      owner_ready := true; Runner.pulse runner;
      Promise.await first;
      Promise.await work;
      check "unavailable worker retained the original event" ((find db pending.id).phase = Awaiting_snapshot);
      check "sibling does not start a retry loop" (!reads = 1);
      station_open := true; Runner.pulse runner;
      Promise.await second;
      Eio.Fiber.yield ();
      let waiting = find db pending.id in
      check "the deferred question waits again" (waiting.phase = Waiting);
      for n=1 to 8 do
        let input = input ~owner:"other" (string_of_int n) in
        let row = match ok (Runner.submit runner input) with
          | Created r -> r | Existing _ -> Alcotest.fail "duplicate" in
        if n mod 2 = 0 then ignore (ok (Runner.cancel runner row));
        Eio.Fiber.yield ()
      done;
      check "new work did not retry station" ((find db pending.id).revision = waiting.revision);
      Runner.pulse runner;
      Promise.await completed)));
  check "one successful read, one attempt suspended before inference" (!reads = 2 && !attempts = 2);
  check "dispatch exactly once" (!sends = 1 && ok (S.pending db) = [])
;;

let capture_after_station_return ~replacement db _ _ =
  let old_input, old_question = envelope "old-run" in
  let old = create db old_input in
  let next_input, next_question = envelope "new-run" in
  let unavailable, observed = Promise.create () in
  let delivered, finish = Promise.create () in
  let station_ready = ref false in
  let expected = ref old.id in
  let prepared = ref [] in
  let capture (row : S.row) =
    if not !station_ready then (
      ignore (Promise.try_resolve observed () : bool);
      Runner.Not_available)
    else if row.id = old.id then
      if replacement then Runner.Refusal "the original radio run ended"
      else Runner.Question (old_question, "original snapshot")
    else Runner.Question (next_question, "replacement snapshot")
  in
  let prepare (row : S.row) =
    prepared := row.id :: !prepared;
    Runner.Proposal (draft row.input.context)
  in
  let deliver (row : S.row) ~receipt =
    if row.id = !expected then Promise.resolve finish ();
    Ok receipt
  in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      let runner = Runner.start ~sw db {(hooks ~prepare ~deliver) with capture} in
      Promise.await unavailable;
      check "absent station retains the original invitation"
        ((find db old.id).phase = Awaiting_snapshot);
      station_ready := true;
      if replacement then (
        match ok (Runner.submit runner next_input) with
        | Created row -> expected := row.id
        | Existing _ -> Alcotest.fail "duplicate replacement invitation");
      Runner.pulse runner;
      Promise.await delivered)));
  check "only the serving run's invitation was prepared" (!prepared = [!expected]);
  if replacement then
    check "old invitation released the station without sealing a question"
      ((find db old.id).input = old_input && (find db old.id).phase <> Awaiting_snapshot)
;;

let confirmed_invitation_replaced db _ _ =
  let old_input, old_question = envelope "confirmed-old-run" in
  let next_input, next_question = envelope "confirmed-new-run" in
  let old = step db (create db old_input) (Capture (old_question, "original question")) in
  let next = step db (create db next_input) (Capture (next_question, "new question")) in
  check "the confirmed invitations share a conversation"
    (F.same_resource (F.resource old.input) (F.resource next.input));
  let unavailable, observed = Promise.create () in
  let delivered, finish = Promise.create () in
  let replacement_ready = ref false in
  let prepared = ref [] in
  let prepare (row : S.row) =
    prepared := row.id :: !prepared;
    Runner.Proposal (draft row.input.context)
  in
  let panel ~owner:_ ~same_station:_ (row : S.row) =
    if row.id <> old.id then Runner.Prepared prepare
    else if !replacement_ready then
      Runner.Prepared (fun _ -> Runner.Failed (Rejected "the original radio run ended"))
    else (
      ignore (Promise.try_resolve observed () : bool);
      Runner.Wait_for_station)
  in
  let deliver (row : S.row) ~receipt =
    if row.id = next.id then Promise.resolve finish ();
    Ok receipt
  in
  Eio_main.run (fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
    Eio.Switch.run (fun sw ->
      let runner = Runner.start ~sw db {(hooks ~prepare ~deliver) with panel} in
      Promise.await unavailable;
      check "temporarily missing worker leaves the sealed invitation waiting"
        ((find db old.id).phase = Waiting && !prepared = []);
      replacement_ready := true;
      Runner.station_changed runner ~installation:old_question.installation;
      Promise.await delivered)));
  check "only the new question used the model path" (!prepared = [next.id]);
  check "the old question settled as rejected"
    (L.settled (find db old.id).phase = Some (Failed "the original radio run ended"))
;;

let publication () =
  let directory = Filename.temp_dir "fork-publication-" "" in
  let path = Filename.concat directory "keeper-forks.sqlite3" in
  let touch name =
    Unix.close (Unix.openfile name [O_CREAT;O_EXCL;O_WRONLY;O_CLOEXEC] 0o600) in
  Fun.protect ~finally:(fun () ->
    Sys.readdir directory |> Array.iter (fun name -> Sys.remove (Filename.concat directory name));
    Unix.rmdir directory)
    (fun () ->
       (* A stopped initializer did not take the authoritative name. *)
       touch (Filename.concat directory ".keeper-forks-init-interrupted.sqlite3");
       check "unfinished staging is not a journal" (not (ok (S.exists ~directory)));
       let create_store () = S.open_store ~directory in
       let a = Domain.spawn create_store in
       let b = create_store () in
       let left = ok (Domain.join a) and right = ok b in
       let row = create left (input "one") in
       check "both writers opened the same complete journal" ((find right row.id).id = row.id);
       Unix.rename path (path ^ ".retired");
       touch path;
       check "a truncated journal cannot become a fresh one" (Result.is_error (create_store ()));
       check "the truncated file remains for diagnosis" ((Unix.stat path).st_size = 0))
;;

let interrupted_observation () =
  Eio_main.run (fun _ ->
    let pending, reading = Eio.Promise.create () in
    let attempts = ref 0 in
    let check_request = Keeper_fork_runner.request_guard (fun () ->
      incr attempts;
      match !attempts with
      | 1 -> Eio.Promise.resolve reading (); Eio.Fiber.await_cancel ()
      | 2 -> Ok ()
      | 3 -> Error "revoked"
      | _ -> Alcotest.fail "rechecked a retired walk") in
    Eio.Fiber.first
      (fun () -> ignore (check_request ()); Alcotest.fail "interrupted attempt returned")
      (fun () -> Eio.Promise.await pending);
    check "a cancelled read grants nothing and leaves the next check usable" (check_request () = Ok ());
    check "subsequent refusal" (check_request () = Error "revoked");
    check "another provider sees the same refusal" (check_request () = Error "revoked");
    check "no further admission" (!attempts = 3))
;;

let model_retry () =
  let permission = ref None and reads = ref 0 in
  let observe denial =
    permission := L.before_request !permission (fun () -> incr reads; denial) in
  observe None;
  check "initial preparation" (!permission = None);
  observe (Some "paused during handshake");
  observe None;
  observe (Some "another candidate");
  check "the original refusal survives retries" (!permission = Some "paused during handshake");
  check "no authority lookup can revive this walk" (!reads = 2)
;;

let intake_fairness () =
  let order ~periodic ~resume ~reactive ~proactive rows =
    L.intake_order ((=) `Schedule) ((=) `Carry) (List.mem `Fork rows)
      reactive proactive periodic resume rows in
  let rec permutations = function
    | [] -> [[]]
    | rows -> List.concat_map (fun x ->
        List.map (fun tail -> x :: tail)
          (permutations (List.filter ((<>) x) rows))) rows in
  List.iter (fun rows ->
    List.iter (fun (reactive, proactive, periodic, resume) ->
      let actual = order ~periodic ~resume ~reactive ~proactive rows in
      let expected =
        if reactive || resume || (periodic && proactive) then rows
        else if periodic then List.filter ((<>) `Fork) rows @ [`Fork]
        else `Schedule :: List.filter ((<>) `Schedule) rows in
      check "carry preserves its place whenever it has turn authority" (actual = expected))
      [false,false,true,false; false,false,false,false; false,true,false,false;
       false,true,true,false; true,false,false,false; false,false,false,true])
    (permutations [`Fork;`Carry;`Schedule]);
  check "the queue without exclusive work stays unchanged"
    (order ~periodic:false ~resume:false ~reactive:false ~proactive:false
       [`Carry;`Schedule] = [`Carry;`Schedule])
;;

let () =
  let case name f = Alcotest.test_case name `Quick (with_store f) in
  Alcotest.run "keeper fork" [
    "conversations", [case "scope, transcript and replay" conversations;
                      case "uncertain reply leaves its channel usable" unknown_dialogue;
                      case "delayed handoff and recovery" interrupted_handoff;
                      case "startup burst with a blocked owner mailbox" handoff_burst;
                      case "a Slack route no Keeper app writes stops only its Keeper"
                        unreadable_slack_route];
    "admission", [Alcotest.test_case "due work preserves the fair queue order" `Quick intake_fairness;
                  Alcotest.test_case "first refusal ends the entire walk" `Quick model_retry;
                  Alcotest.test_case "provider cancels an observation" `Quick interrupted_observation];
    "isolation", [case "observer failure cannot own a write" observer_is_not_an_owner;
                  case "damaged live partition and healthy owner" damaged_partition;
                  case "unresolved retirement must match journal" damaged_observation;
                  case "lost journal returns before write" (journal_disappears ~missing:1);
                  case "journal returns after failed recovery write" (journal_disappears ~missing:2);
                  case "ongoing outage waits for readiness" (journal_disappears ~missing:3);
                  case "deferred read survives a failed scan" transient_partition;
                  case "hook local cancellation" cancellation_isolation;
                  case "observer and error hook cancellation propagation" notify_cancellation;
                  case "release notifier error hook cancellation stops drain"
                    release_notifier_error_cancellation;
                  case "workspace incidence" workspace];
    "supervisor", [case "retired unresolved conversation" retired_hold;
                   case "retired waiting branch" retired_waiter;
                   case "retired lifetime does not block the current owner" retired_trace;
                   case "parallel hold and serial dependency" parallel;
                   case "cancel with worker cleanup" worker_cancel;
                   case "lost delivery acknowledgement" lost_ack];
    "capture", [case "one sealed snapshot" seal_once;
                case "stop the original delivery after capture" cancel_after_capture;
                case "independent work during a slow station read" slow_capture;
                case "separate stations, one conversation per station" station_fairness;
                case "owner changed during snapshot" revoked_capture;
                case "startup order and transient station loss" restart_readiness;
                case "replacement run releases the old invitation"
                  (capture_after_station_return ~replacement:true);
                case "original run resumes its invitation"
                  (capture_after_station_return ~replacement:false);
                case "a replaced confirmed invitation releases its conversation"
                  confirmed_invitation_replaced];
    "journal", [Alcotest.test_case "atomic initialization and recovery" `Quick publication;
                case "panel source across lifetimes" panel_replay;
                case "racing claims and origin ownership" concurrent;
                case "reverse completion and durable pockets" ordering;
                case "uncertain remote effect after restart" recovery;
                case "cancellation and late worker" cancellation;
                case "damaged journal cannot grant a new claim" damage]]
;;
