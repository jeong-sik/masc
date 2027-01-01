module Assignments = Radio_store.Assignments
module Command = Radio_store.Command
module Config = Radio_station.Config
module Database = Radio_store.Database
module Panel = Radio_store.Panel
module Presenters = Radio_store.Presenters
module Recipients = Radio_store.Recipients
module Requests = Radio_store.Requests
module Rota = Radio_store.Rota
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals
module Standby = Radio_store.Standby

open Result.Syntax

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let write db act = ok (Database.transaction db act)
let accepted = function
  | Ok value -> value
  | Error (Command.Refused { code; reason }) -> Alcotest.failf "%s: %s" code reason
  | Error (Command.Failed reason) -> Alcotest.fail reason

let channel = "main"
let now = 120.
let settings next = ok (Config.of_toml (Printf.sprintf {|
[station]
timezone = "UTC"
[participants]
hosts = ["rin", "sangsu"]
panelists = ["yun"]
[[channels]]
id = "main"
name = "Main"
shows = [
  { start_hour = 0, end_hour = 1, title = "First", host = "rin" },
  { start_hour = 1, end_hour = 2, title = %S, host = "rin" },
]
|} next))

let context db station at =
  let main = Radio_recipient_cases.main station in
  let place = ok (Presenters.now db station main ~at) in
  ok (Radio_recipient_cases.context station place at)

let decision label (expected : Recipients.decision) result =
  let show = function
    | Recipients.Deliver -> "deliver"
    | Recipients.Retire -> "retire"
    | Recipients.Wait -> "wait" in
  Alcotest.(check string) label (show expected) (show (ok result))

let post ?(at = now) db kind ~binding fields =
  let posted = write db (fun writer ->
    Signals.post writer ~binding kind (("channel", `String channel) :: fields)
      ~key:"notice" ~returns:(fun _ -> None) ~at ()) in
  match ok (Signal.find db posted.id) with
  | Some notice -> notice
  | None -> Alcotest.fail "the posted notice disappeared"

let new_request db ~channel ~listener ~query ~at =
  match write db (fun writer ->
    Requests.add writer ~channel ~listener ~query ~note:"" ~accepting:true ~at ()) with
  | Requests.Added request -> request.id
  | Requests.Full -> Alcotest.fail Requests.full_message
  | Requests.Closed -> Alcotest.fail "the test inbox should accept new requests"
  | Requests.Repeated _ | Requests.Submission_mismatch ->
    Alcotest.fail "a request without a submission id cannot replay an earlier receipt"

let listener db =
  let station = settings "Second" in
  let add = new_request db ~channel ~listener:"listener" ~query:"A request" in
  let dismiss id at =
    let request = accepted (Requests.reply (`Assoc [ "request_id", `String id; "status", `String "dismissed" ])) in
    ignore (accepted (Requests.answer db station ~by:None ~now:(fun () -> at) ~mark_effect:ignore request)) in
  let first = add ~at:(now -. 2.) in
  let last = add ~at:(now -. 1.) in
  Alcotest.(check bool) "identical requests without submission ids stay separate"
    false (String.equal first last);
  let notice = post db Listener_request ~binding:"mic-rin" [ "request_id", `String last ] in
  let check at outputs = Assignments.listener db (context db station at) notice ~outputs in
  let outputs = [ Signal.cue; "mic-rin" ] in
  dismiss last (now +. 1.);
  decision "an older request still needs the host" Recipients.Deliver (check (now +. 2.) outputs);
  decision "do not redirect the private notice" Recipients.Retire (check (now +. 2.) [ Signal.cue ]);
  dismiss first (now +. 3.);
  decision "no pending request remains" Recipients.Retire (check (now +. 4.) outputs);
  let arrival = post db Listener_request ~binding:Signal.request_received [ "request_id", `String last ] in
  let received outputs = Assignments.listener db (context db station (now +. 5.)) arrival ~outputs in
  decision "an answered request still arrived" Recipients.Deliver (received [ Signal.request_received ]);
  decision "no output is left to carry it" Recipients.Retire (received outputs)

let booking db =
  let station = settings "Second" in
  let later = context db station 3600. in
  let index = match later.place.on_air.show with
    | Some show -> show.sh_about.index
    | None -> Alcotest.fail "the second programme is missing" in
  let request = accepted (Rota.request (`Assoc [
    "action", `String "book"; "channel", `String channel; "host", `String "sangsu"; "slot_index", `Int index ])) in
  let microphone host = ok (Radio_station.Text.port "mic" host) in
  ignore (accepted (Rota.answer db station ~by:(Some "rin") ~mic:microphone
    ~returns:(fun _ -> None) ~now:(fun () -> now) request));
  let notice = Radio_relief_cases.only "one invitation" (Radio_relief_cases.due db now) in
  let check station at =
    Assignments.booking db (context db station at) notice ~outputs:[ Signal.cue; microphone "sangsu" ] in
  decision "the original invitation" Recipients.Deliver (check station now);
  decision "a replacement in the same hours" Recipients.Retire (check (settings "Replacement") now);
  decision "the shift has already started" Recipients.Retire (check station 3600.)

let substitute ~expired db =
  let module Offers = Radio_relief_cases in
  let station = ok (Config.of_toml Offers.settings) in
  let _, id = Offers.reserve db in
  let notice = Offers.only "the private offer" (Offers.due db Offers.invitation_at) in
  let outputs = [ Signal.cue; "mic-park" ] in
  let check at busy =
    Assignments.substitute db (context db station at) notice ~outputs
      ~busy:(fun name -> Ok (List.mem name busy)) ~closing:(fun () -> Ok false) ~room:(fun () -> Ok true) in
  decision "a free substitute" Recipients.Deliver (check Offers.invitation_at []);
  let at = if expired then Offers.shift_end else Offers.invitation_at +. 1. in
  let busy = if expired then [] else [ "park" ] in
  decision "an expired or reassigned substitute" Recipients.Retire (check at busy);
  write db (fun writer ->
    let* () = Assignments.cancel_offer writer notice ~at in
    let+ (_ : bool) = Signals.hold writer notice.id ~expired:true ~outputs ~returns:(fun _ -> None) ~at in ());
  let saved = match ok (Standby.find db id) with
    | Some offer -> offer
    | None -> Alcotest.fail "the offer disappeared" in
  Alcotest.(check (option string)) "the first terminal reason survives cancellation"
    (Some (if expired then "timeout" else "assignment_changed")) saved.reason;
  decision "the old offer cannot be sent after the substitute is free" Recipients.Retire (check at [])

let invite db programme =
  write db (fun writer ->
    let* (_ : int) = Database.change writer
      "INSERT INTO segments(id, channel, kind, status, speaker, thread_id, programme_key, text, \
       audio_file, duration, created_at) VALUES ('question', 'main', 'voice', 'queued', 'rin', \
       'discussion', ?, 'A question', 'voice', 2, ?)"
      [ Addon_database.text programme; Addon_database.real (now -. 2.) ] in
    Panel.ask writer ~question:"question" ~guest:"yun" ~prompt:"Your thoughts?" ~review:false ~at:(now -. 1.))

let early_decline db =
  let station = settings "Second" in
  let ctx = context db station now in
  let programme = ok (Option.to_result ~none:"missing programme" ctx.programme) in
  let ask = invite db programme in
  let changed = write db (fun writer ->
    let* decided = Panel.decide writer ask.ask.ak_id (Declines "pass") ~at:now in
    let+ removed = Database.change writer
      "UPDATE segments SET status = 'cancelled' WHERE id = 'question' AND started_at IS NULL" [] in
    decided, removed) in
  Alcotest.(check (pair bool int)) "declined before airing" (true, 1) changed;
  let notice = post db Panel_reply ~binding:"mic-rin"
      [ "ask_id", `String ask.ask.ak_id; "prepared", `Bool true ] in
  let unused _ = Alcotest.fail "an unheard, withdrawn question cannot reserve a guest or airtime" in
  let check () = Assignments.panel db ctx notice ~outputs:[ Signal.cue; "mic-rin" ] ~early:true
      ~on_duty:unused ~fits:unused ~matches:unused in
  decision "the host learns of an early refusal" Recipients.Deliver (check ());
  write db (fun writer -> Radio_store.Talk.close writer ~channel);
  decision "a closed conversation cannot be revived" Recipients.Retire (check ())

let cancelled_reply db =
  let station = settings "Second" in
  let programme = ok (Option.to_result ~none:"missing programme" (context db station now).programme) in
  let ask = invite db programme in
  let decided = write db (fun writer ->
    let* (_ : int) = Database.change writer
      "UPDATE segments SET status = 'finished', started_at = ?1, ends_at = ?2, start_seq = 1 \
       WHERE id = 'question'" [ Addon_database.real now; Addon_database.real (now +. 2.) ] in
    let* (_ : int) = Database.change writer
      "INSERT INTO segments(id, channel, kind, status, is_panel, speaker, thread_id, programme_key, \
       text, audio_file, duration, created_at) VALUES ('answer', 'main', 'voice', 'queued', 1, \
       'yun', 'discussion', ?, 'An answer', 'recording', 2, ?)"
      [ Addon_database.text programme; Addon_database.real (now +. 3.) ] in
    Panel.decide writer ask.ask.ak_id
      (Answers { reply = "answer"; callout = None; shared = false }) ~at:(now +. 3.)) in
  Alcotest.(check bool) "guest answered after the question aired" true decided;
  let notice = post ~at:(now +. 3.) db Panel_reply ~binding:"mic-rin"
      [ "ask_id", `String ask.ask.ak_id ] in
  let unused _ = Alcotest.fail "a reply does not request another guest slot" in
  let check at =
    Assignments.panel db (context db station at) notice ~outputs:[ Signal.cue; "mic-rin" ]
      ~early:false ~on_duty:unused ~fits:unused
      ~matches:(fun question -> Ok (String.equal question.piece.pc_id "question")) in
  decision "the original answer is queued" Recipients.Deliver (check (now +. 4.));
  let removed = write db (fun writer ->
    Database.change writer
      "UPDATE segments SET status = 'cancelled' WHERE id = 'answer' AND started_at IS NULL" []) in
  Alcotest.(check int) "only the unheard answer was withdrawn" 1 removed;
  decision "the decision alone cannot announce the answer" Recipients.Retire (check (now +. 5.))
