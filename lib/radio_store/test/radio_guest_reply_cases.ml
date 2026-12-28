(* Use the station database through the same single transaction as a guest.
   The caller supplies the view of the microphone, never a recorded decision. *)
open Radio_desk_fixture

module Guest = Radio_store.Guest_reply
module Invite = Radio_invitation_cases
module Recap = Radio_recap_cases
module Retraction = Radio_retraction_cases
module Script = Radio_store.Script
module Json = Yojson.Safe.Util

let station = { Radio_studio_cases.config with hosts = ["host"]; panelists = [Invite.guest; "other"] }
let mic = ok (Radio_station.Text.port "mic" "host")
let lines = Invite.lines [Invite.panel; mic; "script_review"]
let actor = Some Invite.guest
let turn = "question"
let revision = String.make 64 'b'
let context db at = Radio_assignment_cases.context db station at

let invite db ~review =
  let programme = require "no programme" (context db now).programme in
  Recap.voice db ~programme ~thread:Invite.thread ~panel:false turn 95.;
  write db (fun w ->
    Radio_store.Panel.ask w ~question:turn ~guest:Invite.guest ~prompt:"What changed?" ~review ~at:96.)

let desk ?(preparing = true) ?(sources = []) ?(seen = revision) db at : Guest.desk =
  let observe _ ~event =
    let view : Guest.observation = {
      context = context db at; preparing; revision = Option.map (Fun.const seen) event;
      sources; can_mix = false; available = (fun who -> Ok (String.equal who "other"))
    } in
    Ok (Some view) in
  { station; current = true; lines; observe; refusal = Fun.const None }

let words = "They moved the meeting to Monday."
let input ?grant id fields =
  Guest.request ~grant (`Assoc (("ask_id", `String id) :: fields))

let answer ?(text = words) ?(submit = false) ?(share = false) id =
  accepted (input id [
    "decision", `String "accept"; "text", `String text; "consent", `Bool true;
    "submit_for_review", `Bool submit; "share_for_review", `Bool share ])

let receive ?(as_guest = actor) ?(installation = Invite.installation) ?(fits = true)
    ?(finish = Retraction.untouched) db view request =
  let effects = ref 0 in
  let result = command db (fun writer ->
    Guest.receive writer view ~installation ~actor:as_guest ~at:now ~finish
      ~mark_effect:(fun () -> incr effects) ~fits:(Fun.const fits) request) in
  let changes = match result with
    | Ok (Guest.Declined _ | Filed _) -> 1
    | Ok (Record _ | Repeated _) | Error _ -> 0 in
  Alcotest.(check int) "only a fresh committed decision marks an effect" changes !effects;
  result

let recording = function
  | Guest.Record t -> t
  | Declined _ | Filed _ | Repeated _ -> Alcotest.fail "expected a recording request"

let state db id expected =
  let item = Retraction.exchange db id in
  Alcotest.(check string) "invitation" expected (Radio_store.Ask.state_to_string item.ask.ak_state)

let consent db =
  let id = (invite db ~review:false).ask.ak_id in
  let accept = "decision", `String "accept" and text = "text", `String words in
  let consent = "consent", `Bool true and decline = "decision", `String "decline" in
  List.iter (fun fields -> refused "invalid_input" (input id fields))
    [[accept; text]; [accept; consent]; [decline; text]; [decline; consent]];
  let view = desk db now in
  refused "invitation_changed" (receive ~as_guest:(Some "other") db view (answer id));
  refused "review_required" (receive db view (answer ~submit:true id));
  let r = recording (accepted (receive db view (answer id))) in
  Alcotest.(check string) "the guest's words" words r.words;
  state db id "open";
  Alcotest.(check bool) "nothing is queued for the editor" true (due db = [])

let recording_crosses_start db =
  let id = (invite db ~review:false).ask.ak_id in
  let programme = require "no programme" (context db now).programme in
  let previous = "prior-answer" in
  Recap.voice db ~programme ~thread:Invite.thread ~panel:true previous 98.;
  let before = desk ~sources:[previous] db now in
  let r = recording (accepted (receive db before (answer ~share:true id))) in
  Alcotest.(check bool) "explicit permission while preparing" true r.about.shared;
  Recap.air db turn 1 121.;
  let at = 123. in
  let live = desk ~preparing:false ~sources:["later"] db at in
  let recheck () = Guest.recheck db live ~installation:Invite.installation ~actor ~at r in
  ignore (accepted (recheck ()));
  Alcotest.(check (list string)) "only the evidence observed before recording" [previous] r.about.sources;
  Recap.change db "UPDATE segments SET status='cancelled' WHERE id=?" [Addon_database.text previous];
  refused "invitation_changed" (recheck ());
  state db id "open"

let refuse_draft db =
  let item = invite db ~review:true in
  let id = item.ask.ak_id and script = require "no answer reserved" item.review in
  let view = desk db now in
  refused "review_required" (receive db view (answer id));
  (match receive ~fits:false db view (answer ~submit:true id) with
   | Error (Command.Failed _) -> ()
   | Ok _ | Error (Command.Refused _) -> Alcotest.fail "the oversized receipt should abort after writing");
  Alcotest.(check bool) "the draft was rolled back" true (ok (Script.find db script) = None);
  Alcotest.(check bool) "the editor was not invited" true (ok (Script.last_message db script) = None);
  id, script

let submit_draft (id, script) db =
  state db id "open";
  let page = match accepted (receive db (desk db now) (answer ~submit:true id)) with
    | Guest.Filed page -> page
    | Record _ | Declined _ | Repeated _ -> Alcotest.fail "no first draft" in
  let invitation = Radio_script_cases.latest_for db script in
  id, script, page, invitation.id

let replay_draft (id, script, original, invitation) db =
  let view = desk db now in
  let again = match accepted (receive db view (answer ~submit:true id)) with
    | Guest.Repeated page -> page
    | Record _ | Declined _ | Filed _ -> Alcotest.fail "created another draft on retry" in
  Alcotest.(check bool) "same answer receipt after reopening" true (Yojson.Safe.equal original again);
  refused "pending_script" (receive db view (answer ~submit:true ~text:"Different answer" id));
  Alcotest.(check string) "the first invitation survived both retries" invitation
    (Radio_script_cases.latest_for db script).id;
  state db id "open"

let decline db =
  let id = (invite db ~review:false).ask.ak_id in
  let form = accepted (input id ["decision", `String "decline"]) in
  let view = desk db now in
  let fail_after_cancel writer piece ending ~at =
    ok (Retraction.finish writer piece ending ~at);
    Error "the station refused the queue change" in
  (match receive ~finish:fail_after_cancel db view form with
   | Error (Command.Failed _) -> ()
   | Ok _ | Error (Command.Refused _) -> Alcotest.fail "partial decline committed");
  state db id "open";
  Alcotest.(check string) "the question is still queued" "queued"
    (Radio_store.Piece.status_to_string (Retraction.segment db turn).piece.pc_status);
  Alcotest.(check bool) "no announcement after rollback" true (due db = []);
  (match accepted (receive ~finish:Retraction.finish db view form) with
   | Guest.Declined page -> Alcotest.(check string) "decision" "declined" (Json.to_string (Json.member "state" page))
   | Record _ | Filed _ | Repeated _ -> Alcotest.fail "no decision");
  state db id "declined";
  let notice = next db in
  Alcotest.(check string) "only the presenter gets the notice" mic notice.binding;
  refused "invitation_changed" (receive db view form);
  Alcotest.(check string) "no second notice" notice.id (next db).id

let delivered db =
  let id = (invite db ~review:false).ask.ak_id in
  Alcotest.(check bool) "invited" true (Invite.ask_now db [Invite.panel] 97.);
  let notice = Invite.only_preview db in
  let event = ok (Signal.event ~installation:Invite.installation ~output:(Signal.line notice) notice.id) in
  Invite.claim db notice;
  Invite.deliver_event db notice event;
  let fields = [ "webhook_event_id", `String event; "question_revision", `String revision;
                 "decision", `String "accept"; "text", `String words; "consent", `Bool true ] in
  refused "unverified_delivery" (input id fields);
  let form = accepted (input ~grant:event id fields) in
  let view = desk db now in
  refused "unknown_invitation" (receive ~installation:"another" db view form);
  refused "unknown_invitation" (receive ~as_guest:(Some "other") db view form);
  let changed = desk ~seen:(String.make 64 'c') db now in
  refused "invitation_changed" (receive db changed form);
  let r = recording (accepted (receive db view form)) in
  refused "invitation_changed"
    (Guest.recheck db changed ~installation:Invite.installation ~actor ~at:now r);
  let page = ok (Guest.receipt r []) in
  let delivery = Json.member "panel_delivery" page in
  List.iter (fun (key, expected) ->
    Alcotest.(check string) key expected (Json.to_string (Json.member key delivery)))
    ["webhook_event_id", event; "question_revision", revision; "guest", Invite.guest];
  state db id "open"
