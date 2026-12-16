module F = Keeper_fork
module S = Keeper_fork_store
module R = Keeper_fork_report
module Radio = Keeper_fork_radio
module J = Yojson.Safe.Util

let ok = function Ok x -> x | Error e -> Alcotest.fail (S.describe e)
let check msg value = Alcotest.(check bool) msg true value
let keeper = "host"
let with_directory f () =
  let directory = Filename.temp_dir "keeper-report-" ".store" in
  Fun.protect
    ~finally:(fun () ->
      Sys.readdir directory |> Array.iter (fun name -> Sys.remove (Filename.concat directory name));
      Unix.rmdir directory)
    (fun () -> f directory)
;;

let inspect ?(limit=10) ?before ?(enrollment=R.Configured 2) directory =
  ok (R.inspect ~directory ~keeper ~enrollment ~limit ~before)
;;

let admission ?(owner=keeper) call : F.input =
  { keeper=owner; trace="private-trace"; parent="turn:12"; basis=Some "private-basis";
    task=Some "task-a"; persona="private-persona"; route="private-route";
    subject="private-subject"; context="private-context";
    source=Thought {turn="turn:12"; call; resource=None; channel=None} }
;;

let panel : F.invitation =
  { installation="fm"; output="panel-host"; channel_id="one"; event="event:1";
    ask="ask-1"; thread="private-thread"; revision="revision-2" }
;;

let draft : F.draft =
  { text="private-draft"; runtime="private-model"; input_tokens=Some 0; output_tokens=None }
;;

let submit db input =
  match ok (S.submit db ~now:2. input) with
  | Created r -> r
  | Existing _ -> Alcotest.fail "unexpected duplicate admission"
;;

let claim db now =
  ok (S.claim db ~keeper ~trace:"private-trace" ~slots:2 ~now) |> Option.get
;;

let change db now r op = ok (S.change db ~now r op)

let no_journal directory =
  let report = inspect ~enrollment:R.Unconfigured directory in
  check "no initialization" (Sys.readdir directory = [||]);
  check "no synthetic rows" (J.member "rows" report = `List []);
  check "no file" (J.member "journal" report = `String "absent");
  check "unreadable policy is not zero"
    (J.member "configured_slots" (inspect ~enrollment:R.Unreadable directory) = `Null);
  check "invalid page" (Result.is_error (S.inspect ~directory ~keeper ~before:None ~limit:0));
  check "invalid cursor" (Result.is_error (S.inspect ~directory ~keeper ~before:(Some 0L) ~limit:1));
  Out_channel.with_open_bin (Filename.concat directory "keeper-forks.sqlite3")
    (fun oc -> output_string oc "unreadable");
  check "failure is not absence" (Result.is_error (S.inspect ~directory ~keeper ~before:None ~limit:1))
;;

let page directory =
  let db = ok (S.open_store ~directory) in
  let a = submit db (admission "private-call-1") in
  let b = submit db (admission "private-call-2") in
  ignore (submit db (admission ~owner:"another" "private-call-3"));
  let active = claim db 3. in
  let faster = claim db 4. in
  let ready = change db 5. faster (Propose draft) in
  ignore (change db 6. ready (Acknowledge (Option.get (S.receipt ready))));
  let later = change db 7. active (Propose draft) in
  let result = inspect ~limit:1 directory in
  let token = J.member "next_before" result |> J.to_string |> Int64.of_string in
  check "cursor is last visible admission" (token = b.ticket);
  check "pending off page" (J.member "awaiting_handoff" (J.member "outstanding" result) = `Int 1);
  let only page =
    match J.member "rows" page with `List [r] -> r | _ -> Alcotest.fail "expected one row" in
  let first = only result in
  check "most recent ticket" (J.member "fork_id" first = `String b.id);
  let sequence row = J.member "sequence" row |> J.to_string |> Int64.of_string in
  check "first settlement" (sequence first = fst (Option.get ready.settled));
  check "admission delay" (J.member "created_to_first_claim_s" first = `Float 2.);
  check "handoff time" (J.member "handoff_s" first = `Float 1.);
  let usage = J.member "retained_draft_usage" first in
  check "true zero" (J.member "input_tokens" usage = `Int 0);
  check "no token estimate" (J.member "output_tokens" usage = `Null);
  let previous = inspect ~limit:1 ~before:token directory in
  check "next page" (J.member "fork_id" (only previous) = `String a.id);
  check "reverse completion"
    (sequence (only previous) = fst (Option.get later.settled)
     && Int64.compare (sequence first) (sequence (only previous)) < 0);
  check "no trailing empty page" (J.member "next_before" previous = `Null);
  let rec content_free = function
    | `String s -> not (String.starts_with ~prefix:"private-" s)
    | `Assoc fields -> List.for_all (fun (_,v) -> content_free v) fields
    | `List values -> List.for_all content_free values
    | _ -> true in
  check "excludes all private envelope and proposal fields" (content_free result)
;;

let uncertainty directory =
  let db = ok (S.open_store ~directory) in
  ignore (submit db { (admission "radio") with source=Panel panel });
  let r = claim db 1. in
  let sending = change db 3. r (Begin_effect (draft, Authorized)) in
  let unknown = change db 4. sending (Outcome_unknown "private-failure") in
  ignore (change db 5. unknown (Acknowledge (Option.get (S.receipt unknown))));
  let page = inspect ~enrollment:(R.Configured 0) directory in
  check "paused" (J.member "enrollment" page = `String "paused");
  let count key = J.member key (J.member "outstanding" page) in
  check "held after intake" (count "held_destinations" = `Int 1 && count "total" = `Int 1);
  check "held does not use compute capacity" (count "occupied" = `Int 0);
  let row = J.member "rows" page |> J.index 0 in
  check "wall clock reversal" (J.member "created_to_first_claim_s" row = `Null);
  check "unknown is not confirmation" (J.member "station_state" row = `Null);
  check "no forwarded fault text" (J.member "result" row = `String "uncertain")
;;

let recovered directory =
  let db = ok (S.open_store ~directory) in
  ignore (submit db (admission "recovered"));
  let first = claim db 3. in
  ignore (change db 4. first (Writer_exited "restarted"));
  let waiting = ok (R.dashboard ~directory ~keeper ~enrollment:(Configured 1)
    ~before:None ~limit:1 ~view:Outstanding ~trace:None ~evidence:(fun () -> Unavailable)
    ~now:(fun () -> 39.)) in
  check "retry waits from the worker exit" (J.member "first_waiting_at" waiting = `Float 4.);
  let retry = claim db 40. in
  check "new claim clears the last release" (Option.bind retry.claims (fun c -> c.returned) = None);
  let returned = change db 41. retry (Writer_exited "restarted again") in
  ignore (change db 51. returned Cancel);
  let row = inspect directory |> J.member "rows" |> J.index 0 in
  check "two claims" (J.member "claim_count" row = `Int 2);
  check "first reservation" (J.member "first_claim_at" row = `Float 3.);
  check "last reservation" (J.member "last_claim_at" row = `Float 40.);
  check "wait excludes recovery" (J.member "created_to_first_claim_s" row = `Float 1.);
  check "elapsed includes time since recovery" (J.member "last_claim_to_settlement_s" row = `Float 11.);
  let page = ok (R.dashboard ~directory ~keeper ~enrollment:(Configured 1)
    ~before:None ~limit:1 ~view:Recent ~trace:None ~evidence:(fun () -> Unavailable)
    ~now:(fun () -> 100.)) in
  let row = J.index 0 (J.member "rows" page) in
  check "cancelling a waiting retry does not extend the claim"
    (J.member "last_returned_at" row = `Float 41.)
;;

let broken_history directory =
  let db = ok (S.open_store ~directory) in
  let archived = submit db (admission "done") in
  let settled = change db 3. archived Cancel in
  ignore (change db 4. settled (Acknowledge (Option.get (S.receipt settled))));
  let active = submit db (admission "active") in
  let handle = Sqlite3.db_open (Filename.concat directory "keeper-forks.sqlite3") in
  Sqlite3.Rc.check (Sqlite3.exec handle "UPDATE forks SET input='broken' WHERE pending=0");
  check "one damaged ticket" (Sqlite3.changes handle = 1 && Sqlite3.db_close handle);
  check "history refuses a corrupt row"
    (Result.is_error (S.inspect ~directory ~keeper ~before:None ~limit:10));
  match ok (S.inspect_active ~directory ~keeper) with
  | Some {outstanding=[row];recent=[];next_before=None} ->
    check "the pending set is independently readable" (row.id = active.id)
  | _ -> Alcotest.fail "lost live ticket"
;;

let missing_table directory =
  ignore (ok (S.open_store ~directory));
  let handle = Sqlite3.db_open (Filename.concat directory "keeper-forks.sqlite3") in
  Sqlite3.Rc.check (Sqlite3.exec handle "DROP TABLE fork_events");
  check "dropped events" (Sqlite3.db_close handle);
  check "no synthetic empty page for broken journal"
    (Result.is_error (S.inspect ~directory ~keeper ~before:None ~limit:10));
  check "no writer can open broken store" (Result.is_error (S.open_store ~directory))
;;

let receipts () =
  let parse = Radio.disposition panel in
  check "reviewed draft"
    (parse {|{"script_id":"s","revision":2,"state":"in_review","ask_id":"ask-1","webhook_event_id":"event:1"}|}
      = Some In_review);
  check "no claim without segment evidence"
    (parse {|{"state":"recorded","ask_id":"ask-1","webhook_event_id":"event:1"}|} = None);
  check "recorded"
    (parse {|{"state":"recorded","ask_id":"ask-1","segment_id":"id","webhook_event_id":"event:1"}|}
      = Some Recorded);
  check "different invitation"
    (parse {|{"state":"declined","ask_id":"other","webhook_event_id":"event:1"}|} = None);
  check "contradictory receipt"
    (parse {|{"state":"recorded","state":"declined","ask_id":"ask-1","webhook_event_id":"event:1"}|} = None)
;;

let () =
  Alcotest.run "fork operator readback"
    ["journal",
       [ Alcotest.test_case "absent and damaged" `Quick (with_directory no_journal)
       ; Alcotest.test_case "isolated cursor and completion order" `Quick (with_directory page)
       ; Alcotest.test_case "held across intake and clock reversal" `Quick (with_directory uncertainty)
       ; Alcotest.test_case "recovery and cancellation" `Quick (with_directory recovered)
       ; Alcotest.test_case "active set survives damaged history" `Quick (with_directory broken_history)
       ; Alcotest.test_case "missing event table" `Quick (with_directory missing_table)
       ; Alcotest.test_case "exact disposition" `Quick receipts
       ]]
