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

let add db id programme =
  let _kept = write db (fun w ->
    Script.add w ~id ~channel:"main" ~author:"sangsu" ~programme ~context:[]
      (Draft.presenter ()) ~at:102.) in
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
  add db another "another show";
  add db following "show";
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
