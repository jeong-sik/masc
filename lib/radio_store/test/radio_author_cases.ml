open Radio_desk_fixture

module Actions = Radio_store.Script_actions
module Draft = Radio_script_cases
module Script = Radio_store.Script
module Json = Yojson.Safe.Util

let station = Radio_assignment_cases.settings "Second"
let author = Some "rin"
let fields revision = [ "script_id", `String Draft.draft; "revision", `Int revision ]
let cancel revision = accepted (Actions.request Cancel (`Assoc (fields revision)))

let reissue (notice : Signal.kept) =
  accepted (Actions.request Redispatch
    (`Assoc (("delivery_id", `String notice.id) :: fields 1)))

let unexpected _ = Alcotest.fail "the command did not need a review turn"

let invoke ?(actor = author) ?(usable = unexpected)
    ?(retire = fun _ _ _ -> Alcotest.fail "unexpected retirement")
    ?(fits = Fun.const true) db request =
  let desk : Actions.desk = {
    inputs = { current = unexpected; usable; refusal = Fun.const None };
    current_settings = true;
    retire;
  } in
  let load _ ~at =
    Alcotest.(check (float 0.)) "the writer's clock" now at;
    Ok (station, desk) in
  let marked = ref false in
  let answer = Actions.invoke db ~load ~installation:Draft.installation ~actor
      ~now:(fun () -> now) ~mark_effect:(fun () -> marked := true) ~fits request in
  let attempted = match answer with
    | Error (Command.Refused _) -> false
    | Ok _ | Error (Command.Failed _) -> true in
  Alcotest.(check bool) "refuse before the first write" attempted !marked;
  answer

let failed detail = function
  | Error (Command.Failed reason) -> Alcotest.(check string) "storage failure" detail reason
  | Error (Command.Refused _) | Ok _ -> Alcotest.fail "the writer should have rolled back"

let bulletin = Radio_store.Copy.Reads {
  words = "The morning bulletin"; note = None;
  story = { origin = Private { created_at = 90. }; channel = "main"; title = "Morning"; kind = Bulletin;
            author = "newsroom"; priority = 1 } }

let add ?copy db id programme =
  let copy = Option.value copy ~default:(Draft.presenter ()) in
  let _kept = write db (fun w ->
    Script.add w ~id ~channel:"main" ~author:"sangsu" ~programme ~context:[] copy ~at:102.) in
  ()

let no_invitation db id =
  Alcotest.(check bool) "no invitation for this script" true
    (Option.is_none (ok (Script.last_message db id)))

let presenter_line = "next presenter"

let waiting_presenter db =
  let call = write db (fun w ->
    Signals.post w ~binding:"mic-sangsu" Listener_request
      ["channel", `String "main"; "request_id", `String (String.make 64 'c')]
      ~key:"waiting" ~coalesce:presenter_line ~returns:(Fun.const None) ~at:103. ()) in
  fun () ->
    let signal = require "missing presenter call" (ok (Signal.find db call.id)) in
    Signal.Laws.waits signal.signal

let retire_presenter w = Signals.call_back w ~coalesce:presenter_line ~at:now

let cancel_and_advance db =
  let notice = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  let another = String.make 64 'a' and following = String.make 64 'b' in
  add db ~copy:bulletin another "another show";
  add db ~copy:bulletin following "show";
  let waiting = waiting_presenter db in
  let identify (kept : Script.kept) = kept.script.sc_id in
  let usable kept = Ok (String.equal following (identify kept)) in
  let retire w kept pending =
    Alcotest.(check string) "invite the next speaker" following (identify kept);
    Alcotest.(check (list string)) "only the same programme" [following] (List.map identify pending);
    retire_presenter w in
  let unchanged () =
    Alcotest.(check bool) "the presenter's call still waits" true (waiting ());
    Draft.check_delivery db "original invitation still valid" notice (Some (Draft.draft, 1));
    no_invitation db following;
    no_invitation db another in
  let request = cancel 1 in
  refused "unknown_script" (invoke ~actor:(Some "sangsu") db request);
  refused "unauthorized_participant" (invoke ~actor:(Some "outside") db request);
  refused "stale_script" (invoke db (cancel 2));
  unchanged ();
  let refuse w kept pending =
    Result.bind (retire w kept pending) (fun () -> Error "cannot retire the presenter") in
  failed "cannot retire the presenter" (invoke ~usable ~retire:refuse db request);
  unchanged ();
  let reject page =
    Alcotest.(check string) "the full result was staged" "cancelled"
      (Json.to_string (Json.member "state" page));
    false in
  failed "The script summary exceeds the reply limit"
    (invoke ~usable ~retire ~fits:reject db request);
  unchanged ();
  let page = accepted (invoke ~usable ~retire db request) in
  Alcotest.(check string) "cancellation reason" "withdrawn"
    (Json.to_string (Json.member "cancellation_reason" page));
  Alcotest.(check bool) "the presenter no longer waits" false (waiting ());
  Draft.check_delivery db "the former invitation cannot leave" notice None;
  refused "stale_script" (invoke db request);
  Draft.check_delivery db "one new editor invitation" (next db) (Some (following, 1));
  no_invitation db another

(* The next presenter's script was asked about when it was filed. *)
let cancel_before_a_presenter db =
  let _notice = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  let following = String.make 64 'b' in
  add db following "show";
  let waiting = waiting_presenter db in
  let retire w (kept : Script.kept) _ =
    Alcotest.(check string) "the next speaker has written already" following kept.script.sc_id;
    retire_presenter w in
  let _page = accepted (invoke ~usable:(Fun.const (Ok true)) ~retire db (cancel 1)) in
  Alcotest.(check bool) "the presenter no longer waits" false (waiting ());
  no_invitation db following

(* The editor has nothing to do with a script that a patch judges. *)
let news_beside_a_question db =
  let presenter = write db (fun w ->
    Script.add w ~id:Draft.draft ~channel:"main" ~author:"rin" ~programme:"show" ~context:[]
      (Draft.presenter ()) ~at:100.) in
  let news = String.make 64 'b' in
  add db ~copy:bulletin news "show";
  let reads id = ok (Script.for_the_editor db (require "missing script" (ok (Script.find db id)))) in
  Alcotest.(check (pair bool bool)) "one at a time, the older one first" (true, false) (reads Draft.draft, reads news);
  let _asked = write db (fun w ->
    Radio_store.Script_verdict.ask w presenter { text = "Judge this"; sources = [] } ~at:103.) in
  Alcotest.(check (pair bool bool)) "the bulletin does not wait for the patch" (false, true)
    (reads Draft.draft, reads news)

(* The presenter's script goes back to its place in front of a bulletin that
   the editor was already invited to read. *)
let news_behind_a_question db =
  let module Verdict = Radio_store.Script_verdict in
  let presenter = write db (fun w ->
    Script.add w ~id:Draft.draft ~channel:"main" ~author:"rin" ~programme:"show" ~context:[]
      (Draft.presenter ()) ~at:100.) in
  let asked = write db (fun w -> Verdict.ask w presenter (Radio_verdict_cases.question presenter) ~at:100.) in
  let _asked, presenter = Radio_verdict_cases.settle db asked (`Assoc [ "status", `String "outcome_unknown" ]) in
  let id = String.make 64 'b' in
  let notice = Draft.submit ~id db ~author:"newsroom" bulletin in
  let again = write db (fun w ->
    Verdict.ask_again w presenter (Radio_verdict_cases.question presenter) ~at:103.) in
  let news () = require "missing script" (ok (Script.find db id)) in
  Draft.check_delivery db "the invitation still counts" notice (Some (id, 1));
  Alcotest.(check bool) "and opens the bulletin" true (ok (Script.may_be_opened db (news ())));
  let decided = write db (fun w ->
    Script.decide w id ~revision:1 (Script.Accepts { feedback = None }) ~by:"editor"
      ~event:(Draft.event notice) ~at:104.) in
  Alcotest.(check bool) "the editor accepts it" true (Script.Laws.to_record decided.script);
  Alcotest.(check bool) "it is recorded after the presenter" false (ok (Script.at_the_head db (news ())));
  let _asked, presenter = Radio_verdict_cases.settle db again (Radio_verdict_cases.answer "approve") in
  Alcotest.(check bool) "whose answer came last" true (Script.Laws.to_record presenter.script)

(* The editor still reads an older script when the patch returns the bulletin. *)
let news_back_from_a_patch db =
  let _notice = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  let id = String.make 64 'b' in
  add db ~copy:bulletin id "show";
  let news = require "missing script" (ok (Script.find db id)) in
  let asked = Radio_verdict_cases.ask db news in
  Alcotest.(check bool) "closed while the patch has it" false (ok (Script.may_be_opened db news));
  let _asked, news = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "revise") in
  Alcotest.(check bool) "its author can open it at once" true (ok (Script.may_be_opened db news))

let cancel_news_before_both db =
  let _notice = Draft.submit db ~author:"rin" bulletin in
  let presenter = String.make 64 'a' and news = String.make 64 'b' in
  add db presenter "show";
  let asked = require "missing script" (ok (Script.find db presenter)) in
  let _asked = write db (fun w ->
    Radio_store.Script_verdict.ask w asked { text = "Judge this"; sources = [] } ~at:103.) in
  add db ~copy:bulletin news "show";
  let retired = ref [] in
  let retire _ (kept : Script.kept) _ = retired := kept.script.sc_id :: !retired; Ok () in
  let _page = accepted (invoke ~usable:(Fun.const (Ok true)) ~retire db (cancel 1)) in
  Alcotest.(check (list string)) "the presenter in front has written" [presenter] !retired;
  no_invitation db presenter;
  Draft.check_delivery db "the editor gets the bulletin behind it" (next db) (Some (news, 1))

let out_of_slot db =
  let notice = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  let following = String.make 64 'e' in
  add db following "show";
  let page = accepted (invoke ~actor:None ~usable:(Fun.const (Ok false)) db (cancel 1)) in
  Alcotest.(check string) "an operator can still cancel" "cancelled"
    (Json.to_string (Json.member "state" page));
  Draft.check_delivery db "cancelled programme" notice None;
  no_invitation db following

let received db first =
  Alcotest.(check bool) "reserve the original" true (write db (fun w -> Signals.claim w first));
  Alcotest.(check bool) "acknowledge the editor's event" true
    (write db (fun w -> Signals.delivered w first.id ~receipt:(Draft.event first) ~at:104.))

let unrelated_delivery db =
  let first = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  received db first;
  (* Keep the outbox id, reservation and delivery status. None of them
     proves that the envelope still names this version on this channel. *)
  Draft.change db "UPDATE signals SET payload_json = json_set(payload_json, '$.channel', 'other') WHERE id = ?"
    [Addon_database.text first.id];
  refused "stale_script" (invoke db (reissue first));
  Alcotest.(check string) "no new notice" first.id (Draft.latest db).id;
  Alcotest.(check int) "nothing to send" 0 (List.length (due db))

let redispatch db =
  let first = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  let request = reissue first in
  refused "stale_script" (invoke db request);
  received db first;
  refused "unknown_script" (invoke ~actor:(Some "sangsu") db request);
  refused "stale_script" (invoke ~usable:(Fun.const (Ok false)) db request);
  let mode name = write db (fun w -> Database.set_meta w "mode" name) in
  mode "rehearsal";
  refused "stale_script" (invoke db request);
  mode "live";
  let run actor request =
    let answer = accepted (invoke ~actor ~usable:(Fun.const (Ok true))
        ~retire:(fun _ _ _ -> Ok ()) db request) in
    let delivery = Json.member "delivery" answer in
    let current = next db in
    Alcotest.(check string) "returned the only pending message" current.id
      (Json.to_string (Json.member "delivery_id" delivery));
    Draft.check_delivery db "same draft and revision" current (Some (Draft.draft, 1));
    current in
  let replacement = run author request in
  Alcotest.(check bool) "new delivery" false (String.equal first.id replacement.id);
  Alcotest.(check bool) "reserve it" true (write db (fun w -> Signals.claim w replacement));
  write db (fun w -> Signals.failed w replacement.id (Signals.Refused "declined") ~at:now);
  refused "stale_script" (invoke db request);
  let final = run None (reissue replacement) in
  Alcotest.(check bool) "the failed invitation was replaced" false
    (String.equal final.id replacement.id)
