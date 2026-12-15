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

let keeper = "host"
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
    { now=Unix.gettimeofday; slots=(fun ~keeper:_ -> 2); io={run=(fun f -> f ())};
      active_owner=(fun ~keeper:_ -> Some {trace;current=(fun () -> true)});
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

let late_confirmation ~base_path ~open_db ~child:_ =
  let db = open_db () in
  let guest = { (request "episode") with
    source=Panel {installation="fm";output="panel-host";event="offer";channel_id="a";
                  thread="show";ask="one";revision="r1"} } in
  ignore (stored (S.submit db ~now:1. guest));
  let running = Option.get (stored (S.claim db ~keeper ~trace ~slots:1 ~now:2.)) in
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

let () = match Array.to_list Sys.argv with
| [_;"--fork-emit";root] -> Eio_main.run (fun _ -> emit root)
| [_;"--fork-recover";root] -> Eio_main.run (fun _ -> recover root)
| _ ->
  let case name f = Alcotest.test_case name `Quick (with_workspace f) in
  Alcotest.run "keeper fork timeline"
    ["parent", [case "independent admission before earlier sibling" reverse;
                case "late confirmation after outbox retirement" late_confirmation;
                case "producer restart with pending parent" (lost_ack ~consumed:false);
                case "producer restart after consumption" (lost_ack ~consumed:true)]]
;;
