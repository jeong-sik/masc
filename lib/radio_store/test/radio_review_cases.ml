module Copy = Radio_store.Copy
module Db = Addon_database
module Json = Yojson.Safe.Util
module Pages = Radio_store.Script_pages
module Panel = Radio_store.Panel
module Programme = Radio_store.Script_programme
module Recap = Radio_recap_cases
module Review = Radio_store.Review_turns
module Script = Radio_store.Script
module Scripts = Radio_script_cases

open Result.Syntax
open Radio_desk_fixture

let station = Radio_aircheck_cases.schedule "host"
let thread = "discussion"
let at = 130.

let programme db =
  require "missing show" (Radio_assignment_cases.context db station at).programme

let exchange db ~shared ~question ~reply time =
  let programme = programme db in
  Recap.voice ~programme db ~thread ~panel:false question time;
  let asked = write db (fun w ->
    Panel.ask w ~question ~guest:"guest" ~prompt:"Private production note" ~review:false ~at:time) in
  Recap.voice ~programme db ~thread ~panel:true reply (time +. 1.);
  let id = asked.ask.ak_id in
  Recap.decide db id (Panel.Answers { reply; callout = None; shared }) (time +. 1.);
  id

let offer db ?repeat words =
  let fields = [ "text", `String words; "thread_id", `String thread; "ask_guest", `String "guest" ] in
  let copy = ok (Copy.of_json (`Assoc (match repeat with
    | Some id -> ("repeat_of_ask_id", `String id) :: fields
    | None -> fields))) in
  let queue = ok (Programme.of_context (Radio_assignment_cases.context db station at)) in
  let script = write db (fun w ->
    Script.add w ~id:Scripts.draft ~channel:"main" ~author:"host" ~programme:queue.id
      ~context:queue.context copy ~at:100.) in
  let _id = write db (fun w ->
    Script.invite_the_editor w ~installation:Scripts.installation script ~at:101. ()) in
  Scripts.latest db

(* Only the port's choice of field name is local to this test. Both lookups
   run inside the script page's read transaction, after admission. *)
let read ?(authored_guidance = "Own scripts") db actor grant fields =
  let request = accepted (Pages.request ~grant (`Assoc fields)) in
  let load reading =
    let* ctx = Command.failed (Radio_store.Clock.inspect reading station
        (Radio_recipient_cases.main station) ~at) in
    (* The prepared answer uses the playout key. A submitted script belongs
       to the editorial queue, which includes the programme's credits. *)
    let* queue = Command.failed (Programme.of_context ctx) in
    let current (kept : Script.kept) = Ok (String.equal queue.id kept.script.sc_programme) in
    let more detail =
      let+ found = Review.prepared reading ctx detail in
      match found with None -> [] | Some value -> [ "queued_answer", value ] in
    let context : Pages.context =
      { inputs = { current; usable = current; refusal = Fun.const None };
        authored_guidance; previous = Review.previous reading; more } in
    Ok (station, context) in
  Pages.read db ~load ~installation:Scripts.installation ~actor ~fits:(Fun.const true) request

let invited ?(editor = "editor") db notice =
  let grant = Scripts.event notice in
  read db (Some editor) (Some grant) [ "webhook_event_id", `String grant ]

let check label expected result =
  let page = accepted result in
  let answer = Json.member "queued_answer" page in
  let visible = match answer with
    | `Null -> None
    | json -> Some (Json.to_string (Json.member "guest" json), Json.to_string (Json.member "text" json)) in
  Alcotest.(check (option (pair string string))) label expected visible

let consent db =
  let id = exchange db ~shared:true ~question:"opening" ~reply:"first" 90. in
  let notice = offer db "Continue" in
  let shared = Some ("guest", "first") in
  let guidance result = Json.to_string_option (Json.member "guidance" (accepted result)) in
  let passage = "작성한 원고 {song}" in
  let list actor = read ~authored_guidance:passage db actor None [] in
  Alcotest.(check (option string)) "the author gets the supplied passage" (Some passage)
    (guidance (list (Some "host")));
  Alcotest.(check (option string)) "the operator gets no author passage" None (guidance (list None));
  let invitation = invited db notice in
  Alcotest.(check (option string)) "an invitation gets no author passage" None (guidance invitation);
  check "read the answer beside this invitation" shared invitation;
  let direct actor = read db actor None [ "script_id", `String Scripts.draft ] in
  refused "unauthorized_participant" (direct (Some "visitor"));
  check "the verified invitation admits an outside editor" shared (invited ~editor:"visitor" db notice);
  check "no guest draft on the author's shelf" None (direct (Some "host"));
  check "no guest draft on the operator's shelf" None (direct None);
  let mode value = write db (fun w -> Database.set_meta w "mode" value) in
  mode "rehearsal";
  check "not in rehearsal" None (invited db notice);
  mode "live";
  check "live again with the same grant" shared (invited db notice);
  Scripts.change db "UPDATE panel_asks SET share_for_review = 0 WHERE id = ?" [ Db.text id ];
  check "a stored reference does not keep consent alive" None (invited db notice)

let replacement db =
  let _first = exchange db ~shared:true ~question:"opening" ~reply:"first" 90. in
  let original = offer db "Continue" in
  deliver db original;
  let _id = write db (fun w ->
    Script.invite_again w ~installation:Scripts.installation Scripts.draft ~revision:1
      ~message:original.id ~at:121.) in
  let current = Scripts.latest db in
  refused "stale_script" (invited db original);
  check "the new invitation names the same turn" (Some ("guest", "first")) (invited db current);
  let _second = exchange db ~shared:true ~question:"next" ~reply:"second" 122. in
  check "neither a new answer nor a fallback to the old one" None (invited db current)

let broadcast db =
  let aired = exchange db ~shared:false ~question:"opening" ~reply:"on-air" 90. in
  Recap.air db "opening" 1 92.;
  Recap.air db "on-air" 2 94.;
  let _private = exchange db ~shared:false ~question:"next" ~reply:"not aired" 96. in
  let notice = offer db ~repeat:aired "opening" in
  let page = invited db notice in
  check "private queued words are absent" None page;
  let previous result =
    let entries = Json.to_list (Json.member "history" (accepted result)) in
    let entry = match entries with
      | [only] -> only
      | [] | _ :: _ :: _ -> Alcotest.fail "expected just the invited revision" in
    Json.member "previous_exchange" (Json.member "copy" entry) in
  let earlier = previous page in
  let text field = Json.to_string (Json.member field earlier) in
  Alcotest.(check string) "the referenced exchange" aired (text "ask_id");
  Alcotest.(check string) "only the public question" "opening" (text "question");
  Alcotest.(check string) "only the public answer" "on-air" (text "answer");
  Scripts.change db "UPDATE segments SET audio_file = NULL WHERE id = ?" [ Db.text "on-air" ];
  Alcotest.(check bool) "do not repeat a removed recording" true (previous (invited db notice) = `Null)
