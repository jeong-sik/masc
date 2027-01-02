module Assignments = Radio_store.Assignments
module Command = Radio_store.Command
module Config = Radio_station.Config
module Database = Radio_store.Database
module Desk = Radio_desk_fixture
module Panel = Radio_store.Panel
module Presenters = Radio_store.Presenters
module Recipients = Radio_store.Recipients
module Requests = Radio_store.Requests
module Rota = Radio_store.Rota
module Shifts = Radio_store.Shifts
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

let book_request ~host ~index =
  accepted (Rota.request (`Assoc [
    "action", `String "book"; "channel", `String channel; "host", `String host; "slot_index", `Int index ]))

let accept_request id =
  accepted (Rota.request (`Assoc [ "action", `String "accept"; "shift_id", `String id ]))

let shift_id page = Yojson.Safe.Util.(page |> member "shift" |> member "id" |> to_string)

let booking db =
  let station = settings "Second" in
  let later = context db station 3600. in
  let index = match later.place.on_air.show with
    | Some show -> show.sh_about.index
    | None -> Alcotest.fail "the second programme is missing" in
  let request = book_request ~host:"sangsu" ~index in
  let microphone host = ok (Radio_station.Text.port "mic" host) in
  ignore (accepted (Rota.answer db station ~by:(Some "rin") ~mic:microphone
    ~returns:(fun _ -> None) ~now:(fun () -> now) request));
  let notice = Radio_relief_cases.only "one invitation" (Radio_relief_cases.due db now) in
  let check station at =
    Assignments.booking db (context db station at) notice ~outputs:[ Signal.cue; microphone "sangsu" ] in
  decision "the original invitation" Recipients.Deliver (check station now);
  decision "a replacement in the same hours" Recipients.Retire (check (settings "Replacement") now);
  decision "the shift has already started" Recipients.Retire (check station 3600.)

let wired_booking db =
  let station = settings "Second" and host = "Mina.K" in
  let mic = ok (Radio_station.Text.port "mic" host) in
  let back = ok (Radio_station.Text.port "return" host) in
  let outputs = [ Signal.cue; mic; back ] in
  let file = ok (Result.bind (Database.rows db
      "SELECT file FROM pragma_database_list WHERE name = 'main'" [] (fun row -> Addon_database.text_at row 0))
      Addon_database.only) in
  let load () =
    let other = Sqlite3.db_open ~mode:`NO_CREATE ~cache:`PRIVATE file in
    let rc = Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close other : bool))
        (fun () -> Sqlite3.exec other "BEGIN IMMEDIATE") in
    Alcotest.(check bool) "the writer is held before reading the roster" true (rc = Sqlite3.Rc.BUSY);
    Ok station in
  let effects = ref 0 and sent = ref [] in
  let signal_ready () =
    (* A fresh transaction on the same connection can start only after COMMIT. *)
    let pending = ok (Database.snapshot db (fun reading ->
      Signals.due reading ~busy:[] ~early:false ~most:2 ~now)) in
    let notice = Radio_relief_cases.only "one committed invitation" pending in
    sent := notice.id :: !sent in
  let invoke by = Rota.invoke_wired db ~load ~by:(Some by) ~outputs ~now:(fun () -> now)
      ~fits:(Fun.const true) ~mark_effect:(fun () -> incr effects) ~signal_ready in
  let invite = book_request ~host ~index:1 in
  Desk.refused "invalid_host" (invoke "rin" invite);
  let show start title presenter =
    Otoml.TomlTable [
      "start_hour", Otoml.TomlInteger start; "end_hour", Otoml.TomlInteger (start + 1);
      "title", Otoml.TomlString title; "host", Otoml.TomlString presenter ] in
  let table = ok (Radio_station.Lineup.timetable channel
      [ show 0 "New presenter" host; show 1 "Changed title" "rin" ]) in
  write db (fun writer -> Radio_store.Channels.set_timetable writer channel table ~at:now);
  let id = shift_id (accepted (invoke "rin" invite)) in
  let notice = Desk.next db in
  Alcotest.(check string) "dedicated invitation" mic notice.binding;
  Alcotest.(check (option string)) "invitation belongs to this booking" (Some id)
    (Signal.text_in notice.payload "shift_id");
  Alcotest.(check (option string)) "the current timetable supplies the programme" (Some "Changed title")
    (Signal.text_in notice.payload "show_title");
  Alcotest.(check string) "a retry retains its shift" id (shift_id (accepted (invoke "rin" invite)));
  Alcotest.(check int) "the unchanged booking did not write" 1 !effects;
  Alcotest.(check (list string)) "only the new invitation wakes the sender" [ notice.id ] !sent;
  let accept = accept_request id in
  ignore (accepted (invoke host accept));
  Alcotest.(check int) "the presenter from the new timetable can accept" 2 !effects;
  ignore (write db (fun writer -> Radio_store.Channels.clear_timetable writer channel) : int);
  Desk.refused "unauthorized_participant" (invoke host accept);
  Alcotest.(check int) "a former presenter cannot write" 2 !effects;
  Alcotest.(check (list string)) "acceptance never posts an invitation" [ notice.id ] !sent

let booking_rollback db =
  let station = settings "Second" in
  let effects = ref 0 and wakes = ref 0 in
  let invoke ?(fits = Fun.const true) by =
    Rota.invoke_wired db ~load:(fun () -> Ok station) ~by:(Some by) ~outputs:[] ~now:(fun () -> now)
      ~fits ~mark_effect:(fun () -> incr effects) ~signal_ready:(fun () -> incr wakes) in
  let invite = book_request ~host:"sangsu" ~index:1 in
  let no_booking () =
    Alcotest.(check bool) "no shift was kept" true (Option.is_none (ok (Shifts.at_place db ~channel ~start:3600)));
    Alcotest.(check bool) "no invitation was kept" true (List.is_empty (Desk.due db));
    Alcotest.(check int) "the sender was not woken" 0 !wakes in
  let too_large page =
    let id = shift_id page in
    Alcotest.(check bool) "measured the receipt of the actual transaction" true
      (Option.is_some (ok (Shifts.find db id)));
    false in
  Desk.refused "response_too_large" (invoke ~fits:too_large "rin" invite);
  no_booking ();
  Alcotest.(check int) "an oversized booking never reached commit" 0 !effects;
  (* The outbox accepts the row and the reply fits. Only COMMIT fails. *)
  let sql command = ignore (write db (fun writer -> Database.change writer command []) : int) in
  sql "CREATE TEMP TABLE delayed (id TEXT PRIMARY KEY, needed TEXT REFERENCES delayed(id) DEFERRABLE INITIALLY DEFERRED)";
  sql {|CREATE TEMP TRIGGER delay_invite AFTER INSERT ON main.signals
        BEGIN INSERT INTO delayed VALUES (NEW.id, 'missing'); END|};
  (match invoke "rin" invite with
   | Error (Command.Failed _) -> ()
   | Error (Command.Refused { code; _ }) -> Alcotest.failf "commit failure became a refusal: %s" code
   | Ok _ -> Alcotest.fail "a failed commit cannot confirm a booking");
  Alcotest.(check int) "the transaction attempted to commit" 1 !effects;
  no_booking ();
  sql "DROP TRIGGER delay_invite";
  let id = shift_id (accepted (invoke "rin" invite)) in
  let notice = Desk.next db in
  Alcotest.(check string) "unreported outputs retain the presenter line" "mic-sangsu" notice.binding;
  let accept = accept_request id in
  Desk.refused "response_too_large" (invoke ~fits:too_large "sangsu" accept);
  let saved = Desk.require "the invitation disappeared" (ok (Shifts.find db id)) in
  Alcotest.(check string) "a refused acceptance keeps the invitation open"
    "invited" (Shifts.status_to_string saved.shift.sh_status);
  Alcotest.(check int) "a refused acceptance does not attempt to commit" 2 !effects;
  Alcotest.(check int) "only one invitation was committed" 1 !wakes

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
