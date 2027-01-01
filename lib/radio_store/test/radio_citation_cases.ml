open Radio_desk_fixture

module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Json = Yojson.Safe.Util
module Retake = Radio_retake_cases
module Submission = Radio_submission_cases
module Revision = Radio_revision_cases
module Script = Radio_store.Script
module Speech = Radio_store.Speech
module Studio = Radio_speech_cases

let words = "The last bus leaves at eight."
let fact = "Eight on weekdays"
let source ?(stamp = "checked_on") ?(day = "1970-01-01") ?(url = "https://example.org/bus") fact =
  `Assoc [ "publisher", `String "Transit"; stamp, `String day; "url", `String url; "fact", `String fact ]

let reference fact = "script_source", source fact

let view label wanted copy =
  let citation = Json.member "script_source" copy in
  Alcotest.(check (option string)) label wanted
    (if citation = `Null then None else Some (Json.to_string (Json.member "fact" citation)));
  if Option.is_some wanted then begin
    Alcotest.(check string) "local date of verification" "1970-01-01"
      (Json.to_string (Json.member "checked_on" citation));
    Alcotest.(check bool) "no publication date inferred" true (Json.member "published_on" citation = `Null)
  end

let submit ~inviting db =
  Studio.air db Studio.first 1 100.;
  let guest = if inviting then [ "ask_guest", `String Studio.guest ] else [] in
  let offer ?(delivery = "scripted") extra =
    Speech.request Speak (`Assoc ([
      "text", `String words; "consent", `Bool true; "delivery", `String delivery ] @ guest @ extra)) in
  List.iter (fun value -> refused "invalid_input" (offer [ "script_source", value ]))
    [ `Null; source ~stamp:"published_on" fact; source ~day:"1970-02-30" fact;
      source ~url:"http://example.org/bus" fact; source ~url:"https://admin@example.org/bus" fact ];
  refused "invalid_input" (offer [ reference fact; "panel_report", source ~stamp:"published_on" fact ]);
  let receive ?writes args =
    Studio.receive ?writes ~inviting db ~at:now (accepted args) (fun ~mark_effect:_ intake ->
      let page, fresh = match intake with
        | Speech.Filed page -> page, true
        | Repeated page -> page, false
        | Immediate _ | Preview _ | Record _ -> Alcotest.fail "the presenter bypassed the editor" in
      Alcotest.(check bool) "no private evidence in the receipt" true (Json.member "script_source" page = `Null);
      Ok (Json.to_string (Json.member "script_id" page), fresh)) in
  refused "invalid_input" (receive (offer ~delivery:"ad_lib" [ reference fact ]));
  refused "invalid_input" (receive (offer [ "script_source", source ~day:"1970-01-02" fact ]));
  let request = offer [ reference fact ] in
  let id, fresh = accepted (receive ~writes:true request) in
  Alcotest.(check bool) "one new draft" true fresh;
  let asked = Submission.open_ db in
  refused "pending_script" (receive (offer []));
  refused "pending_script" (receive (offer [ reference "Eight daily" ]));
  Alcotest.(check (pair string bool)) "retry the same words and evidence" (id, false) (accepted (receive request));
  Alcotest.(check int) "one question" 1 (List.length asked);
  Alcotest.(check (list string)) "the same one" asked (Submission.open_ db);
  Alcotest.(check (list string)) "no extra script" [id]
    (Radio_release_cases.ids db "SELECT script_id FROM radio_scripts");
  let kept = require "missing script" (ok (Script.find db id)) in
  view "the fact stays with the copy" (Some fact) (Copy.to_json kept.version.copy);
  Alcotest.(check bool) "the invitation stays on the proposal" inviting
    (Option.is_some (Copy.guest kept.version.copy));
  Alcotest.(check bool) "the guest does not get the editor's reference" true
    (Option.is_none (Copy.report kept.version.copy));
  let direct name = Radio_review_cases.read db (Some name) None [ "script_id", `String id ] in
  refused "unauthorized_participant" (direct Studio.guest);
  refused "unknown_script" (direct "editor");
  Alcotest.(check (list string)) "no recording before the review" [] (Studio.queued db)

let amend ~previous db =
  let original = Option.fold ~none:[] ~some:(fun value -> [reference value]) previous in
  let copy = ok (Copy.of_json (`Assoc (("text", `String words) :: original))) in
  let first = Revision.send_back db "host" copy in
  let amend extra = Revision.invoke db (Revision.edit ~words extra) in
  refused "invalid_input" (amend original);
  refused "invalid_input" (amend [ "script_source", source ~day:"1970-01-02" fact ]);
  refused "invalid_input" (amend [ "panel_report", source ~stamp:"published_on" fact ]);
  Revision.unchanged db Draft.draft first;
  let _ = accepted (amend [ reference fact ]) in
  let versions = ok (Script.versions db Draft.draft ~most:3 ()) in
  (match versions with
   | [fresh; earlier] ->
     view "new evidence" (Some fact) (Copy.to_json fresh.copy);
     view "original stays unchanged" previous (Copy.to_json earlier.copy);
     Alcotest.(check bool) "never a publication for the panel" true (Option.is_none (Copy.report fresh.copy))
   | _ -> Alcotest.fail "expected the revised and the returned version");
  Retake.empty "the question is still open" (Radio_store.Retakes.create db) 121.;
  let approve sources = Submission.settle db (Radio_verdict_cases.answer "approve" ~note:"Weekdays" ~sources) in
  approve [] ~at:122.;
  Retake.empty "nobody confirmed the source" (Radio_store.Retakes.create db) 122.;
  let _again = write db (fun w ->
    let open Result.Syntax in
    let* kept = Script.find (Database.reading w) Draft.draft in
    let kept = require "missing script" kept in
    Radio_store.Script_verdict.ask_again w kept (Radio_verdict_cases.question kept) ~at:123.) in
  approve [ "https://example.org/bus" ] ~at:124.;
  let take = Retake.only (Radio_store.Retakes.create db) 124. in
  Alcotest.(check (option string)) "record only the spoken words" (Some words) (Copy.words take.version.copy)

let invitation db =
  let copy = ok (Copy.of_json (`Assoc [ "text", `String words; "ask_guest", `String "guest" ])) in
  let notice = Revision.send_back db "host" copy in
  let edit entry = Revision.invoke db (Revision.edit ~words [ entry ]) in
  refused "invalid_input" (edit ("panel_report", source ~stamp:"published_on" fact));
  Revision.unchanged db Draft.draft notice;
  let _ = accepted (edit (reference fact)) in
  let fresh = (Revision.saved db Draft.draft).version.copy in
  let invite = require "missing guest" (Copy.guest fresh) in
  Alcotest.(check string) "still invited" "guest" invite.guest;
  Alcotest.(check bool) "no publication for the panel" true (Option.is_none (Copy.report fresh));
  view "same words with new evidence" (Some fact) (Copy.to_json fresh)
