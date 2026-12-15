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

let enqueue ~base_path r ~receipt =
  let stimulus = require (Join.stimulus r ~receipt) in
  let already_delivered () = Alcotest.fail "calendar ledger should not handle fork replay" in
  let claim () = Ok (None : unit option) in
  match require (Queue.enqueue_or_claim_once_result ~base_path ~keeper_name:keeper
      ~claim ~already_delivered ~after_commit:ignore stimulus) with
  | Either.Left outcome -> outcome
  | Either.Right () -> Alcotest.fail "completion cannot be claimed as an input"
;;

let entries ~base_path =
  require (Queue.load_state_result ~base_path ~keeper_name:keeper)
  |> State.pending_selections
  |> List.sort (fun (a:State.pending_selection) b -> Int64.compare a.arrival b.arrival)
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

let with_workspace f () =
  let base_path = Filename.temp_dir "fork-parent-" ".workspace" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let directory = Filename.concat base_path ".masc" in
    Unix.mkdir directory 0o700;
    let open_db () = stored (S.open_store ~directory) in
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () -> f ~base_path ~open_db)))
;;

let proposal (r:S.row) =
  R.Proposal {text=r.id;runtime="fixture";input_tokens=None;output_tokens=None}
;;

let reverse ~base_path ~open_db =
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
  check "parent admission follows settlement" (List.map (pocket db) (entries ~base_path) = [fast.id;slow.id]);
  check "producer recorded both queue acknowledgements" (stored (S.pending db) = [])
;;

let lost_ack ~consumed ~base_path ~open_db =
  let db = open_db () in
  let ticket = submit db "one" in
  let admitted,stop = P.create () in
  let deliver r ~receipt =
    check "persisted before simulated crash" (enqueue ~base_path r ~receipt = Enqueued);
    P.resolve stop ();
    Eio.Fiber.await_cancel () in
  run db ~prepare:proposal ~deliver (fun () -> P.await admitted);
  let db = open_db () in
  check "parent durability precedes producer acceptance" ((load db ticket.id).joined = None);
  let selection = match entries ~base_path with
    | [entry] -> entry
    | _ -> Alcotest.fail "one admitted completion expected" in
  check "original result readable" (pocket db selection = ticket.id);
  if consumed then require (Queue.ack_pending_result ~base_path ~keeper_name:keeper ~selection ());
  let confirmed,finish = P.create () and deliveries = ref 0 in
  let retry r ~receipt =
    incr deliveries;
    check "replay matched existing evidence" (enqueue ~base_path r ~receipt = Already_present);
    P.resolve finish ();
    Ok receipt in
  let prepare _ = Alcotest.fail "settlement cannot rerun the model" in
  run db ~prepare ~deliver:retry (fun () -> P.await confirmed);
  let db = open_db () in
  check "accepted once" (!deliveries = 1 && (load db ticket.id).joined <> None);
  check "no resurrection after consumption" (entries ~base_path = (if consumed then [] else [selection]))
;;

let () =
  let case name f = Alcotest.test_case name `Quick (with_workspace f) in
  Alcotest.run "keeper fork timeline"
    ["parent", [case "independent admission before earlier sibling" reverse;
                case "producer restart with pending parent" (lost_ack ~consumed:false);
                case "producer restart after consumption" (lost_ack ~consumed:true)]]
;;
