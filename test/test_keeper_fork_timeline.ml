(** The actual fork journal and the parent's persistent queue. A model,
    a live Owner and a completed turn are deliberately outside this test. *)
module F = Keeper_fork
module S = Keeper_fork_store
module R = Keeper_fork_runner
module Join = Masc.Keeper_fork_join
module Q = Keeper_event_queue
module Queue = Keeper_event_queue_persistence
module State = Keeper_event_queue_state
module C = Keeper_continuation_channel
module P = Eio.Promise
module J = Yojson.Safe.Util

let keeper = "guest-c"
let trace = "lifetime"
let stored = function Ok value -> value | Error why -> Alcotest.fail (S.describe why)
let require = function Ok value -> value | Error why -> Alcotest.fail why
let check label = Alcotest.(check bool) label true
let channel thread_id = require (C.dashboard ~thread_id)

let request call : F.input =
  { keeper;trace;parent="turn-4";task=Some "outline";basis=Some "episode-1"
  ; route="presenter";persona="private traits";subject="review an opening";context="private raw notes"
  ; source=Thought {turn="turn-4";call;resource=None;channel=Some (C.to_yojson (channel call))} }
;;

let submit db call = match stored (S.submit db ~now:1. (request call)) with
  | Created row -> row
  | Existing _ -> Alcotest.fail "repeated invocation"
;;

let load db id = Option.get (stored (S.get db ~keeper ~id))

let enqueue ?(replay=false) ~base_path r ~receipt =
  let stimulus = require (Join.stimulus r ~receipt) in
  let already_delivered () = Alcotest.fail "calendar ledger should not handle fork replay" in
  let claim () =
    if replay then Alcotest.fail "a duplicate may not reach fresh admission";
    Ok (None : unit option) in
  match require (Queue.enqueue_or_claim_once_result ~base_path ~keeper_name:keeper
      ~claim ~already_delivered ~after_commit:ignore stimulus) with
  | Either.Left outcome -> outcome
  | Either.Right () -> Alcotest.fail "completion cannot be claimed as an input"
;;

let entries ~base_path =
  require (Queue.load_state_result ~base_path ~keeper_name:keeper)
  |> State.intake_ordered_selections
;;

let pocket db (e:State.pending_selection) =
  let c = Option.get (Q.fork_completion e.source) in
  let row = load db c.fk_id in
  let read = Join.pocket row ~keeper ~trace ~post_id:e.source.post_id in
  let p = require (read ~basis:(Some "episode-2") c) in
  check "moved parent reads an attributed memory" (J.member "basis" p = `String "historical");
  check "intact parent can use as current"
    (J.member "basis" (require (read ~basis:row.input.basis c)) = `String "current");
  check "missing basis is historical"
    (J.member "basis" (require (read ~basis:None c)) = `String "historical");
  check "cannot read under a different owner"
    (Result.is_error (Join.pocket row ~keeper:"another" ~trace ~post_id:e.source.post_id ~basis:None c));
  check "cannot read under a different lifetime"
    (Result.is_error (Join.pocket row ~keeper ~trace:"later" ~post_id:e.source.post_id ~basis:None c));
  check "cannot retarget"
    (Result.is_error (read ~basis:None {c with fk_channel=channel "different"}));
  check "cannot substitute a receipt"
    (Result.is_error (read ~basis:None {c with fk_receipt=String.make 64 '0'}));
  check "the parent task is recorded at admission" (J.member "task_at_fork" p = `String "outline");
  check "no raw snapshot in parent" (J.member "context" p = `Null && J.member "persona" p = `Null);
  check "an immutable result" (J.member "result" p |> J.member "answer" |> J.member "text" = `String row.id);
  row.id
;;

let run db ~prepare ~deliver f =
  let hooks : R.hooks =
    { now=Unix.gettimeofday; io={run=(fun f -> f ())};
      active_owner=(fun ~keeper:_ -> Some {trace;uid=None;current=(fun () -> true)});
      panel=(fun ~owner:_ ~same_station:_ _ -> Alcotest.fail "not a panel");
      capture=(fun _ -> Alcotest.fail "not an invitation");
      prepare=(fun ~owner:_ -> prepare); deliver; observe=(fun _ -> None);
      error=(fun ~keeper:_ detail -> Alcotest.fail detail) } in
  Eio.Switch.run (fun sw -> ignore (R.start ~sw db hooks); f ())
;;

let database base_path =
  stored (S.open_store ~directory:(Filename.concat base_path ".masc"))
;;

let with_workspace f () =
  let base_path = Filename.temp_dir "fork-parent-" ".workspace" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let directory = Filename.concat base_path ".masc" in
    Unix.mkdir directory 0o700;
    let open_db () = database base_path in
    Eio_main.run (fun env ->
      let child stage expected =
        Eio.Switch.run (fun sw ->
          let process = Eio.Process.spawn ~sw env#process_mgr
              [Sys.executable_name; stage; base_path] in
          match Eio.Process.await process with
          | `Exited status -> Alcotest.(check int) stage expected status
          | `Signaled signal -> Alcotest.failf "child signal %d" signal) in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 20. (fun () -> f ~base_path ~open_db ~child)))
;;

let proposal (r:S.row) =
  R.Proposal {text=r.id;runtime="fixture";input_tokens=None;output_tokens=None}
;;

let reverse ~base_path ~open_db ~child:_ =
  let db = open_db () in
  let slow = submit db "slow" in
  let fast = submit db "fast" in
  let persisted,first = P.create () and released,go = P.create () and finished,second = P.create () in
  let prepare (r:S.row) = if r.id = slow.id then P.await released; proposal r in
  let deliver (r:S.row) ~receipt =
    check "new admission" (enqueue ~base_path r ~receipt = Enqueued);
    P.resolve (if r.id = fast.id then first else second) ();
    Ok receipt in
  run db ~prepare ~deliver (fun () ->
    P.await persisted;
    check "first sibling still running" ((load db slow.id).phase = Running);
    check "fast sibling can reach the parent" (List.map (pocket db) (entries ~base_path) = [fast.id]);
    P.resolve go ();
    P.await finished);
  let db = open_db () in
  check "ticket order" (slow.ticket < fast.ticket);
  let selected = entries ~base_path in
  check "stored arrivals increase" (match selected with [a;b] -> a.arrival < b.arrival | _ -> false);
  check "next actual intake follows settlement" (List.map (pocket db) selected = [fast.id;slow.id]);
  check "producer recorded both queue acknowledgements" (stored (S.pending db) = [])
;;

let restored_context ~base_path ~open_db ~child:_ =
  let db = open_db () in
  let submit ?(parent="turn-4") ?(owner=keeper) ?(life=trace) ?(task="outline")
      ?(target=Some (channel "one")) call =
    let source = F.Thought {turn=parent;call;resource=None;channel=Option.map C.to_yojson target} in
    let input = { (request call) with parent; keeper=owner;trace=life;source;task=Some task } in
    ignore (stored (S.submit db ~now:1. input));
    let running = Option.get (stored (S.claim db ~keeper:owner ~trace:life ~now:2.)) in
    check "claimed the requested occurrence" (running.id = F.id input);
    running in
  let finish ?(answer=true) (r:S.row) =
    let result = if answer then S.Propose {text=r.id;runtime="test";input_tokens=None;output_tokens=None}
      else S.Refused "not an answer" in
    let ready = stored (S.change db ~now:3. r result) in
    stored (S.change db ~now:4. ready (Acknowledge (Option.get (S.receipt ready)))) in
  let receive ?(basis=Some "episode-1") (r:S.row) =
    let current = load (open_db ()) r.id in
    let receipt = Option.get (S.receipt current) in
    let stimulus = require (Join.stimulus current ~receipt) in
    let completion = Option.get (Q.fork_completion stimulus) in
    require (Join.restore current ~keeper ~trace ~post_id:stimulus.post_id
               ~basis completion) in
  let slow = submit "slow" in
  let fast = finish (submit "fast") in
  let prior = finish (submit "third") in
  let other = finish (submit ~target:(Some (channel "other")) "another-thread") in
  ignore (finish (submit ~parent:"other-turn" "another-turn"));
  ignore (finish (submit ~owner:"other" "another-keeper"));
  ignore (finish (submit ~life:"other" "another-life"));
  ignore (finish (submit ~target:None "private"));
  ignore (finish ~answer:false (submit "failed"));
  let last = finish slow in
  let future = finish (submit "future") in
  let previous r = J.member "previous_proposal" (receive r) in
  check "cannot read a future sibling" (previous fast = `Null);
  check "settlement sequence, not admission order" (J.member "fork_id" (previous prior) = `String fast.id);
  let known = previous last in
  check "latest verified sibling after reopen" (J.member "fork_id" known = `String prior.id);
  check "the actual earlier result reaches the current pocket"
    (J.member "result" known |> J.member "answer" |> J.member "text" = `String prior.id);
  check "no transitive nesting, original context or persona"
    (List.for_all (fun key -> J.member key known = `Null) ["previous_proposal";"context";"persona"]);
  check "fresh evidence" (J.member "basis" known = `String "current");
  List.iter (fun basis ->
    let link = J.member "previous_proposal" (receive ~basis last) in
    check "historical evidence has a reference without the stale subject or value"
      (J.member "basis" link = `String "historical" && J.member "fork_id" link = `String prior.id
       && J.member "subject" link = `Null && J.member "result" link = `Null))
    [Some "episode-2";None];
  let changed = finish (submit ~task:"edit" "new-task") in
  check "a changed task cannot inherit old answers"
    (J.member "result" (previous changed) = `Null && J.member "basis" (previous changed) = `String "historical");
  let sql stmt =
    let file = Filename.concat (Filename.concat base_path ".masc") "keeper-forks.sqlite3" in
    let h = Sqlite3.db_open file in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close h : bool))
      (fun () -> Sqlite3.Rc.check (Sqlite3.exec h stmt)) in
  sql "DROP INDEX fork_family_route; DROP INDEX fork_positions;";
  check "existing v1 receipts are found after upgrade" (previous last = known);
  sql (Printf.sprintf "UPDATE fork_events SET event='{' WHERE ticket=%Ld" future.ticket);
  check "future damage cannot block a verified proposal" (previous last = known);
  let unavailable () = J.member "previous_proposal_status" (receive last) = `String "unavailable" in
  sql (Printf.sprintf "UPDATE forks SET digest='wrong' WHERE ticket=%Ld" other.ticket);
  check "a corrupt interval cannot prove which route was edited" (unavailable ());
  sql (Printf.sprintf "UPDATE forks SET digest='%s' WHERE ticket=%Ld" other.admission_digest other.ticket);
  check "the repaired route is independent" (previous last = known);
  sql (Printf.sprintf "UPDATE forks SET keeper='elsewhere' WHERE ticket=%Ld" prior.ticket);
  check "a moved keeper column cannot hide a newer sibling" (unavailable ());
  sql (Printf.sprintf "UPDATE forks SET keeper='%s' WHERE ticket=%Ld" keeper prior.ticket);
  check "the original keeper is restored" (previous last = known);
  let seq = fst (Option.get prior.settled) in
  sql (Printf.sprintf {|UPDATE fork_events SET event='["refused","edited"]' WHERE sequence=%Ld|} seq);
  check "a plausible refusal cannot bypass the original acknowledgement" (unavailable ());
  sql (Printf.sprintf "DROP INDEX fork_family_route; DROP INDEX fork_positions;
         UPDATE fork_events SET event='{' WHERE sequence=%Ld" (fst (Option.get prior.settled)));
  check "no superseded fallback after migration past a damaged result"
    (J.member "previous_proposal_status" (receive last) = `String "unavailable");
  sql (Printf.sprintf "UPDATE fork_events SET event='[]' WHERE sequence=%Ld" (fst (Option.get prior.settled)));
  check "empty event cannot select an older result" (previous last = `Null);
  sql (Printf.sprintf "UPDATE forks SET digest='wrong' WHERE ticket=%Ld" prior.ticket);
  let degraded = receive last in
  check "damaged prior does not hide or substitute the current result"
    (J.member "fork_id" degraded = `String last.id
     && J.member "previous_proposal" degraded = `Null
     && J.member "previous_proposal_status" degraded = `String "unavailable");
  let event = require (Join.stimulus last ~receipt:(Option.get (S.receipt last))) in
  let c = Option.get (Q.fork_completion event) in
  let reject altered =
    check "damaged prior cannot relax current receipt validation"
      (Result.is_error (Join.restore last ~keeper ~trace ~post_id:event.post_id ~basis:None altered)) in
  reject {c with fk_receipt="wrong"};
  reject {c with fk_channel=channel "other"}
;;

let late_confirmation ~base_path ~open_db ~child:_ =
  let db = open_db () in
  let guest = { (request "episode") with
    source=Panel {installation="fm";output="panel-" ^ keeper;event="offer";channel_id="a";
                  thread="show";ask="one";revision="r1"} } in
  ignore (stored (S.submit db ~now:1. guest));
  let running = Option.get (stored (S.claim db ~keeper ~trace ~now:2.)) in
  let draft : F.draft = {text="response";runtime="fixture";input_tokens=None;output_tokens=None} in
  let sent = stored (S.change db ~now:3. running (Begin_effect (draft,Authorized))) in
  let result = stored (S.change db ~now:4. sent (Outcome_unknown "no station receipt")) in
  let admitted,queued = P.create () and retired,resume = P.create () in
  let deliveries = ref 0 in
  let deliver (r:S.row) ~receipt =
    incr deliveries;
    check "one original publication" (enqueue ~base_path r ~receipt = Enqueued);
    P.resolve queued ();
    P.await retired;
    check "publication revision is now old" (r.revision < (load db r.id).revision);
    Ok receipt in
  let prepare _ = Alcotest.fail "a station attempt may not be replayed" in
  run db ~prepare ~deliver (fun () ->
    P.await admitted;
    let selection = match entries ~base_path with
      | [entry] -> entry | _ -> Alcotest.fail "one pending result expected" in
    ignore (require (Queue.terminalize_pending_turn_completed_result
        ~base_path ~keeper_name:keeper ~selection ~applied_at:5. ()));
    let projected = ref 0 in
    let append_before_retire _ _ = incr projected;Ok () in
    ignore (require (Queue.project_transition_outbox_result ~base_path ~keeper_name:keeper
        ~append_before_retire ~retain_previous:(fun _ -> false)));
    check "queue already consumed the pocket" (!projected = 1 && entries ~base_path = []);
    let closed = stored (S.confirm_closed db ~now:6. result "station closed invitation") in
    check "readback closes the destination only" (not (S.held closed) && closed.joined = None);
    P.resolve resume ();
    let rec accepted () =
      if (load db result.id).joined = None then (Eio.Fiber.yield ();accepted ()) in
    accepted ());
  let db = open_db () in
  let joined = load db result.id in
  check "one delivery, immutable result" (!deliveries = 1 && joined.settled = result.settled
    && S.receipt joined = S.receipt result && not (S.held joined));
  match joined.phase with
  | Joined (Uncertain _) -> ()
  | _ -> Alcotest.fail "a delayed parent ACK cannot certify a station decision"
;;

let crash_exit = 47

(* Model an actual process loss at the asymmetric commit boundary. *)
let emit base_path =
  let db = database base_path in
  ignore (submit db "one");
  let deliver r ~receipt =
    if enqueue ~base_path r ~receipt <> Enqueued then failwith "missing first admission";
    Unix._exit crash_exit in
  run db ~prepare:proposal ~deliver Eio.Fiber.await_cancel
;;

let recover base_path =
  let db = database base_path in
  let confirmed,finish = P.create () and deliveries = ref 0 in
  let id = F.id (request "one") in
  let original = Option.get (S.receipt (load db id)) in
  let retry r ~receipt =
    incr deliveries;
    if not (String.equal original receipt) then failwith "different original receipt";
    if enqueue ~replay:true ~base_path r ~receipt <> Already_present then
      failwith "missing durable receipt";
    P.resolve finish ();
    Ok receipt in
  let prepare _ = failwith "settlement cannot rerun the model" in
  run db ~prepare ~deliver:retry (fun () ->
    P.await confirmed;
    let rec flushed () = match (load db id).joined with
      | Some _ -> ()
      | None -> Eio.Fiber.yield ();flushed () in
    flushed ());
  let accepted = load (database base_path) id in
  match accepted.phase with
  | Joined (Proposed _) when !deliveries = 1 && S.receipt accepted = Some original
                            && stored (S.pending db) = [] -> ()
  | _ -> failwith "unsettled recovery"
;;

let lost_ack ~consumed ~base_path ~open_db ~child =
  child "--fork-emit" crash_exit;
  let db = open_db () in
  let id = F.id (request "one") in
  let prior = load db id in
  check "parent durability precedes producer acceptance" (prior.joined = None);
  let selection = match entries ~base_path with
    | [entry] -> entry
    | _ -> Alcotest.fail "one admitted completion expected" in
  check "original result readable" (pocket db selection = id);
  if consumed then require (Queue.ack_pending_result ~base_path ~keeper_name:keeper ~selection ());
  let revision () = require (Queue.load_state_result ~base_path ~keeper_name:keeper)
      |> State.revision in
  let before = revision () in
  child "--fork-recover" 0;
  check "replay does not advance the parent queue" (revision () = before);
  let db = open_db () in
  let after = load db id in
  check "accepted once" (after.joined <> None && after.claims = prior.claims
    && S.receipt after = S.receipt prior && after.settled = prior.settled);
  check "no resurrection after consumption" (entries ~base_path = (if consumed then [] else [selection]))
;;

(* Optional peer for addons/tests/keeper_fork_station.py. The original
   private proposal stays blocked until the real Radio worker has made a
   decision and the parent can read that result from its own queue. *)
let station ~base_path ~open_db ~child:_ =
  let module Radio = Keeper_fork_radio in
  let read () = Yojson.Safe.from_string (read_line ()) in
  let send json = print_endline (Yojson.Safe.to_string json) in
  let call tool arguments =
    send (`Assoc ["tool", `String tool; "arguments", arguments]);
    let result = read () in
    check "station accepted the request" (J.member "isError" result = `Bool false);
    J.member "structuredContent" result in
  let setup = read () in
  let field name = J.member name setup |> J.to_string in
  let installation = "radio" and event = field "event" and output = field "output" in
  let lose_ack = J.member "lose_ack" setup |> J.to_bool in
  let wire = match Radio.wire ~keeper ~installation ~event ~output ~body:(field "body") with
    | Some wire -> wire
    | None -> Alcotest.fail "the station sent an invalid panel envelope" in
  let inbox () = call "radio_inbox" (Radio.inbox wire) in
  let input = { (request "panel") with parent=event; subject="radio_panel_ask"; context=event;
                source=Panel_delivery {installation;event;output} } in
  let id = F.id input and db = open_db () in
  let private_work = submit db "internal" in
  let started, enter = P.create () and release, resume = P.create () in
  let accepted, panel_arrived = P.create () and finished, private_arrived = P.create () in
  let prepare row =
    P.resolve enter ();
    P.await release;
    proposal row in
  let capture _ =
    let snap = require (Radio.snapshot wire (inbox ())) in
    R.Question (snap.invitation, snap.context) in
  let computed = ref 0 in
  let compute (row : S.row) () =
    match Radio.revalidate wire row (inbox ()) with
    | Error why -> Error (R.Rejected why)
    | Ok () ->
      incr computed;
      send (`Assoc ["model_input", Yojson.Safe.from_string row.input.context]);
      let text = Yojson.Safe.to_string (read ()) in
      Ok F.{text; runtime="fixture"; input_tokens=None; output_tokens=None} in
  let post intent args =
    check "intent durable before station write" (stored (S.can_issue db intent Authorized));
    let response = call "radio_panel_reply" args in
    if lose_ack then Error (Radio.Unknown "lost station acknowledgement")
    else Ok response in
  let panel ~owner:_ ~same_station:_ _ =
    let response = inbox () in
    R.Prepared (fun row ->
      Radio.prepare wire row ~read:(fun () -> Ok response) ~compute:(compute row) ~send:post) in
  let deliver (row : S.row) ~receipt =
    check "one parent publication" (enqueue ~base_path row ~receipt = Enqueued);
    check "exact replay only" (enqueue ~replay:true ~base_path row ~receipt = Already_present);
    P.resolve (if row.id = id then panel_arrived else private_arrived) ();
    Ok receipt in
  let failed, report = P.create () in
  let hooks : R.hooks =
    { now=Unix.gettimeofday; io={run=(fun f -> f ())};
      active_owner=(fun ~keeper:_ -> Some {trace;uid=None;current=(fun () -> true)});
      prepare=(fun ~owner:_ -> prepare); panel; capture; deliver;
      observe=(fun row ->
        check "only a lost station reply needs evidence" (lose_ack && S.held row);
        Radio.closure_evidence wire row (inbox ()));
      error=(fun ~keeper:_ detail -> ignore (P.try_resolve report detail : bool)) } in
  let read_panel db (entry:State.pending_selection) =
    let result = Option.get (Q.fork_completion entry.source) in
    check "original panel" (result.fk_id = id);
    require (Join.pocket (load db id) ~keeper ~trace ~post_id:entry.source.post_id
      ~basis:(Some "later") result) in
  let exercise () = Eio.Switch.run (fun sw ->
    let runner = R.start ~sw db hooks in
    P.await started;
    ignore (stored (R.submit runner input));
    P.await accepted;
    check "private computation still in progress" ((load db private_work.id).phase = Running);
    let readable = match entries ~base_path with
      | [entry] -> read_panel db entry
      | _ -> Alcotest.fail "expected a readable panel while private work is blocked" in
    P.resolve resume ();
    P.await finished;
    let rec drain () =
      if stored (S.pending db) <> [] then (Eio.Fiber.yield (); drain ()) in
    drain ();
    readable) in
  let early = Eio.Fiber.first exercise (fun () -> Alcotest.fail (P.await failed)) in
  let db = open_db () in
  check "replay after reopening stays joined"
    (match stored (S.submit db ~now:(Unix.gettimeofday ()) input) with
     | Existing row ->
       row.id = id && row.joined <> None && not (S.held row)
       && Option.is_some row.resolution = lose_ack
     | Created _ -> false);
  match entries ~base_path with
  | [panel_entry; other] ->
    check "original ticket, opposite settlement order"
      (private_work.ticket < (load db id).ticket && pocket db other = private_work.id);
    let pocket = read_panel db panel_entry in
    check "reopening preserved the same pocket" (Yojson.Safe.equal early pocket);
    send (`Assoc ["pocket",pocket; "model_calls",`Int !computed])
  | _ -> Alcotest.fail "expected exactly two durable results"
;;

let sqlite_exec file stmt =
  let h = Sqlite3.db_open file in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close h : bool))
    (fun () -> Sqlite3.Rc.check (Sqlite3.exec h stmt))
;;

let sqlite_query_int64 file sql =
  let h = Sqlite3.db_open file in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close h : bool)) (fun () ->
    let stmt = Sqlite3.prepare h sql in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      let rc, values =
        Sqlite3.fold stmt ~init:[] ~f:(fun acc data ->
          match data.(0) with
          | Sqlite3.Data.INT n -> n :: acc
          | Sqlite3.Data.(NONE | NULL | FLOAT _ | TEXT _ | BLOB _) ->
            Alcotest.failf "expected integer result from %s" sql)
      in
      Sqlite3.Rc.check rc;
      match values with
      | [ n ] -> n
      | _ -> Alcotest.failf "expected exactly one row from %s" sql))
;;

let sqlite_indexes file =
  let h = Sqlite3.db_open file in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close h : bool)) (fun () ->
    let stmt = Sqlite3.prepare h "SELECT name FROM sqlite_master WHERE type = 'index'" in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      let rc, names =
        Sqlite3.fold stmt ~init:[] ~f:(fun acc data ->
          match data.(0) with
          | Sqlite3.Data.TEXT name -> name :: acc
          | Sqlite3.Data.(NONE | NULL | INT _ | FLOAT _ | BLOB _) -> acc)
      in
      Sqlite3.Rc.check rc;
      names))
;;

let world_memory_indexes_and_auto_vacuum ~base_path ~open_db:_ ~child:_ =
  let module WT = Masc.World_memory_types in
  let scope_str = "workspace" in
  let scope = require (WT.scope_of_string scope_str) in
  let wm_ok label = function
    | Ok v -> v
    | Error err -> Alcotest.failf "%s: %s" label (Masc.World_memory_db.error_to_string err)
  in
  let upsert ~now ~claim =
    let fact_id = WT.fact_id_of_claim ~scope ~claim in
    ignore
      (wm_ok claim
         (Masc.World_memory_facts.put ~base_path ~now ~actor:"wm-index-test" ~fact_id ~claim
            ~category:Masc.Keeper_memory_os_types.Fact ~facets:[ "ops" ]
            ~scope:scope_str
            ~provenance:(WT.Proposed_by { keeper_id = "wm-index-test"; source_fact_ids = [] })
            ~lifecycle:WT.Canonical));
    fact_id
  in
  let f1 = upsert ~now:100. ~claim:"world memory index fact one" in
  let f2 = upsert ~now:101. ~claim:"world memory index fact two" in
  ignore
    (wm_ok "add edge"
       (Masc.World_memory_facts.add_edge ~base_path ~now:102. ~actor:"wm-index-test"
          ~from_fact_id:f2 ~to_fact_id:f1 ~kind:WT.Refines ~reason:"refines fact one"));
  let db_file = Masc.World_memory_db.db_path ~base_path in
  Alcotest.(check int64) "world_memory auto_vacuum is INCREMENTAL (2)" 2L
    (sqlite_query_int64 db_file "PRAGMA auto_vacuum");
  let expected_indexes =
    [ "idx_world_edges_to_fact"
    ; "idx_world_edges_created_seq"
    ; "idx_world_facts_updated_seq"
    ]
  in
  let check_indexes label =
    let present = sqlite_indexes db_file in
    List.iter
      (fun name ->
         check (Printf.sprintf "%s: %s exists" label name) (List.mem name present))
      expected_indexes
  in
  check_indexes "fresh db";
  sqlite_exec db_file
    "DROP INDEX idx_world_edges_to_fact;\
     DROP INDEX idx_world_edges_created_seq;\
     DROP INDEX idx_world_facts_updated_seq;";
  ignore (upsert ~now:103. ~claim:"world memory index fact three");
  check_indexes "reopened existing db";
  Alcotest.(check int64) "facts preserved on index backfill" 3L
    (sqlite_query_int64 db_file "SELECT COUNT(*) FROM world_facts");
  Alcotest.(check int64) "edges preserved on index backfill" 1L
    (sqlite_query_int64 db_file "SELECT COUNT(*) FROM world_edges")
;;

let fork_sqlite_auto_vacuum_and_maintain ~base_path ~open_db ~child:_ =
  let db = open_db () in
  let row = submit db "keep-me" in
  let file = Filename.concat (Filename.concat base_path ".masc") S.database_filename in
  Alcotest.(check int64) "fork db auto_vacuum is INCREMENTAL (2)" 2L
    (sqlite_query_int64 file "PRAGMA auto_vacuum");
  let forks_before = sqlite_query_int64 file "SELECT COUNT(*) FROM forks" in
  let events_before = sqlite_query_int64 file "SELECT COUNT(*) FROM fork_events" in
  Alcotest.(check int64) "one fork ticket recorded" 1L forks_before;
  stored (S.maintain db ~pages:16 ());
  stored (S.maintain db ());
  Alcotest.(check int64) "maintain keeps all fork tickets" forks_before
    (sqlite_query_int64 file "SELECT COUNT(*) FROM forks");
  Alcotest.(check int64) "maintain keeps all fork events" events_before
    (sqlite_query_int64 file "SELECT COUNT(*) FROM fork_events");
  check "maintained fork row remains readable" (Option.is_some (stored (S.get db ~keeper ~id:row.id)))
;;

let runner_pulse_maintains_without_deleting_rows ~base_path ~open_db ~child:_ =
  let db = open_db () in
  let submitted = submit db "pulse-keep" in
  let running = Option.get (stored (S.claim db ~keeper ~trace ~now:2.)) in
  let ready =
    stored
      (S.change db ~now:3. running
         (S.Propose { text = "ok"; runtime = "fixture"; input_tokens = None; output_tokens = None }))
  in
  let joined = stored (S.change db ~now:4. ready (S.Acknowledge (Option.get (S.receipt ready)))) in
  check "fork joined before runner pulse" (Option.is_some joined.joined && submitted.id = joined.id);
  let file = Filename.concat (Filename.concat base_path ".masc") S.database_filename in
  let forks_before = sqlite_query_int64 file "SELECT COUNT(*) FROM forks" in
  let events_before = sqlite_query_int64 file "SELECT COUNT(*) FROM fork_events" in
  let io_calls = ref 0 and fail_next_io = ref false and errors = ref [] in
  let io : R.io =
    { run =
        (fun f ->
          let result =
            if !fail_next_io then (
              fail_next_io := false;
              let parked = file ^ ".parked" in
              Unix.rename file parked;
              Fun.protect ~finally:(fun () -> Unix.rename parked file) f)
            else f ()
          in
          incr io_calls;
          result)
    }
  in
  let hooks : R.hooks =
    { now = Unix.gettimeofday
    ; io
    ; active_owner = (fun ~keeper:_ -> Some { trace; uid = None; current = (fun () -> true) })
    ; capture = (fun _ -> Alcotest.fail "unexpected capture")
    ; panel = (fun ~owner:_ ~same_station:_ _ -> Alcotest.fail "unexpected panel")
    ; prepare = (fun ~owner:_ _ -> Alcotest.fail "unexpected prepare")
    ; deliver = (fun _ ~receipt:_ -> Alcotest.fail "unexpected deliver")
    ; observe = (fun _ -> None)
    ; error = (fun ~keeper:_ detail -> errors := detail :: !errors)
    }
  in
  let wait_for count =
    while !io_calls < count do
      Eio.Fiber.yield ()
    done;
    Eio.Fiber.yield ()
  in
  Eio.Switch.run (fun sw ->
    let runner = R.start ~sw db hooks in
    wait_for 2;
    Alcotest.(check int) "initial pulse invokes maintain and owners" 2 !io_calls;
    R.signal runner;
    wait_for 3;
    Alcotest.(check int) "signal skips maintain and invokes only owners" 3 !io_calls;
    R.pulse runner;
    wait_for 5;
    Alcotest.(check int) "pulse invokes maintain and owners" 5 !io_calls;
    Alcotest.(check int) "healthy pulse emits no errors" 0 (List.length !errors);
    fail_next_io := true;
    R.pulse runner;
    wait_for 7;
    Alcotest.(check int) "failed maintain reports once and discovery continues" 1 (List.length !errors));
  Alcotest.(check int64) "runner pulse keeps all fork tickets" forks_before
    (sqlite_query_int64 file "SELECT COUNT(*) FROM forks");
  Alcotest.(check int64) "runner pulse keeps all fork events" events_before
    (sqlite_query_int64 file "SELECT COUNT(*) FROM fork_events");
  check "fork row remains readable and joined"
    (Option.is_some (load db joined.id).joined && stored (S.pending db) = [])
;;

let () = match Array.to_list Sys.argv with
| [_;"--station"] -> with_workspace station ()
| [_;"--fork-emit";root] -> Eio_main.run (fun _ -> emit root)
| [_;"--fork-recover";root] -> Eio_main.run (fun _ -> recover root)
| _ ->
  let case name f = Alcotest.test_case name `Quick (with_workspace f) in
  Alcotest.run "keeper fork timeline"
    ["parent", [case "restore one earlier sibling on the original route" restored_context;
                case "independent admission before earlier sibling" reverse;
                case "late confirmation after outbox retirement" late_confirmation;
                case "producer restart with pending parent" (lost_ack ~consumed:false);
                case "producer restart after consumption" (lost_ack ~consumed:true)];
     "sqlite", [case "world memory auto_vacuum and query indexes" world_memory_indexes_and_auto_vacuum;
                case "fork store auto_vacuum and non-destructive maintain" fork_sqlite_auto_vacuum_and_maintain;
                case "runner pulse maintains best-effort without deleting rows" runner_pulse_maintains_without_deleting_rows]]
;;
