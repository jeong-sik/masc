module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Db = Addon_database
module Script = Radio_store.Script
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let write db act = ok (Database.transaction db act)
let installation = "station"
let draft = String.make 64 'd'
let presenter () = ok (Copy.of_string {|{"text":"Back to the studio"}|})

let latest_for db id =
  match ok (Script.last_message db id) with
  | None -> Alcotest.fail "missing script notice"
  | Some sent -> sent.signal

let latest db = latest_for db draft

let event (notice : Signal.kept) =
  ok (Signal.event ~installation ~output:notice.binding notice.id)

let submit ?recover ?(id = draft) ?(programme = "show") db ~author copy =
  let script = write db (fun writing ->
    Script.add writing ~id ~channel:"main" ~author ~programme ~context:[] copy ~at:100.) in
  let message = write db (fun writing ->
    Script.invite_the_editor writing ~installation script ?recover ~at:101. ()) in
  let invitation = latest_for db id in
  Alcotest.(check string) "the editor's invitation" message invitation.id;
  invitation

(* The sender reads inside the reservation transaction. A valid notice must
   return the script to check next, including its exact revision. *)
let check_delivery ?(installation = installation) db label notice expected =
  let found = write db (fun writing ->
    Script.for_delivery (Database.reading writing) ~installation notice) in
  let identity (kept : Script.kept) = kept.script.sc_id, kept.version.revision in
  Alcotest.(check (option (pair string int))) label expected (Option.map identity found)

let change db sql values =
  Alcotest.(check int) "one stored record" 1
    (write db (fun writing -> Database.change writing sql values))

let reinvitation db =
  let first = submit db ~author:"rin" (presenter ()) in
  check_delivery db "the first invitation" first (Some (draft, 1));
  check_delivery ~installation:"another" db "another installation" first None;
  Alcotest.(check bool) "claim" true (write db (fun writing -> Signals.claim writing first));
  Alcotest.(check bool) "receipt" true (write db (fun writing ->
    Signals.delivered writing first.id ~receipt:(event first) ~at:102.));
  check_delivery db "already delivered" first None;
  let id = write db (fun writing ->
    Script.invite_again writing ~installation draft ~revision:1 ~message:first.id ~at:103.) in
  let next = latest db in
  Alcotest.(check string) "replacement is last" id next.id;
  Alcotest.(check bool) "different invitation" false (String.equal first.id next.id);
  check_delivery db "same revision, earlier invitation" first None;
  check_delivery db "same revision, current invitation" next (Some (draft, 1));
  (* A pending signal alone cannot stand in for the editor's reservation. *)
  change db "UPDATE radio_script_versions SET review_event_id = ? WHERE script_id = ? AND revision = 1"
    [ Db.text (event first); Db.text draft ];
  check_delivery db "only the old event is reserved" next None

let retry db =
  let first = submit db ~author:"rin" (presenter ()) in
  let claim notice = Alcotest.(check bool) "claimed" true
      (write db (fun writing -> Signals.claim writing notice)) in
  claim first;
  let lost = Signals.Lost { reconnected = false; never_left = None } in
  write db (fun writing -> Signals.failed writing first.id lost ~at:102.);
  let retry = latest db in
  Alcotest.(check string) "retry keeps the invitation" first.id retry.id;
  check_delivery db "a missing receipt allows a retry" retry (Some (draft, 1));
  claim retry;
  let at = retry.next_attempt_at in
  write db (fun writing -> Signals.failed writing retry.id (Signals.Refused "declined") ~at);
  check_delivery db "a refusal ends this invitation" (latest db) None;
  let _id = write db (fun writing ->
    Script.invite_again writing ~installation draft ~revision:1 ~message:retry.id ~at:(at +. 1.)) in
  let next = latest db in
  check_delivery db "a separate invitation after refusal" next (Some (draft, 1));
  Alcotest.(check bool) "withdrawn" true
    (write db (fun writing -> Script.withdraw writing draft ~reason:"cancelled" ~at:(at +. 2.)));
  check_delivery db "a withdrawn script recalls its invitation" next None

let send_back db invitation =
  let verdict = Script.Wants_changes { other_song = false; feedback = "Shorter"; suggestion = None } in
  let returned = write db (fun writing ->
    Script.decide writing draft ~revision:1 verdict ~by:"editor" ~event:(event invitation) ~at:102.) in
  check_delivery db "already decided" invitation None;
  write db (fun writing -> Script.tell_the_author writing returned ~queued:false ~at:103.);
  latest db

let read_notice db notice ~more =
  let module Desk = Radio_desk_fixture in
  let module Pages = Radio_store.Script_pages in
  let grant = event notice in
  let request = Desk.accepted (Pages.request ~grant:(Some grant)
      (`Assoc [ "webhook_event_id", `String grant ])) in
  let context : Pages.context =
    { inputs = { current = (fun _ -> Alcotest.fail "unexpected collection read");
                 usable = (fun kept -> Ok (String.equal kept.script.sc_programme "show"));
                 refusal = Fun.const None };
      authored_guidance = "Author shelf";
      previous = (fun _ _ _ -> Alcotest.fail "no quoted exchange");
      more } in
  fun station actor ->
    Pages.read db ~load:(fun _ -> Ok (station, context)) ~installation ~actor:(Some actor)
      ~fits:(Fun.const true) request

let check_author db notice revision =
  let module Desk = Radio_desk_fixture in
  let module Field = Radio_store.Fields in
  (* Keep the delivery and the script eligible in both snapshots. The only
     difference that should decide this read is the current roster. *)
  let read = read_notice db notice ~more:(fun detail ->
    Alcotest.(check bool) "returning a decision is not an invitation" false detail.invited;
    Ok []) in
  let included = Radio_assignment_cases.settings "Second" in
  let page = Desk.accepted (read included "rin") in
  let actual = ok (Field.as_object (Field.need Field.as_whole "revision") "script" page) in
  Alcotest.(check int) "current author can open the decision" revision actual;
  Desk.refused "stale_script" (read included "sangsu");
  Desk.refused "unauthorized_participant" (read (Radio_aircheck_cases.schedule "sangsu") "rin")

let check_history db invitation =
  let module Pages = Radio_store.Script_pages in
  let module Field = Radio_store.Fields in
  let module Desk = Radio_desk_fixture in
  let station = Radio_assignment_cases.settings "Second" in
  let loads = ref 0 and extras = ref 0 in
  let context : Pages.context =
    { inputs = { current = (fun _ -> Alcotest.fail "unexpected collection read");
                 usable = (fun _ -> Ok true); refusal = Fun.const None };
      previous = (fun _ _ _ -> Alcotest.fail "no quoted exchange");
      authored_guidance = "Author shelf";
      more = (fun _ -> incr extras; Ok ["context", `String "이전 편에 쓴 \"내용\""]) } in
  let read ?(fits = Fun.const true) actor grant fields =
    let request = Desk.accepted (Pages.request ~grant (`Assoc fields)) in
    loads := 0;
    extras := 0;
    Pages.read db ~load:(fun _ -> incr loads; Ok (station, context)) ~installation ~actor ~fits request in
  let check ?next label expected result =
    let page = ok (Field.as_object Result.ok "script" (Desk.accepted result)) in
    let version = Field.as_object (fun fields ->
      let open Result.Syntax in
      let* number = Field.need Field.as_whole "revision" fields in
      let+ feedback = Field.may Field.as_text "feedback" fields in
      number, feedback) in
    Alcotest.(check (list (pair int (option string)))) label expected
      (ok (Field.need (Field.as_list version) "history" page));
    Alcotest.(check (option int)) "older page" next
      (ok (Field.may Field.as_whole "next_before_revision" page)) in
  let grant = event invitation in
  let invited fields = read (Some "editor") (Some grant) (("webhook_event_id", `String grant) :: fields) in
  check "only the offered draft" [ 2, None ] (invited []);
  Desk.refused "invalid_input" (invited [ "before_revision", `Int 2 ]);
  let own = [ "script_id", `String draft ] in
  let full = read (Some "rin") None own in
  check "the author keeps the feedback" [ 2, None; 1, Some "Shorter" ] full;
  let fields = ok (Field.as_object Result.ok "script" (Desk.accepted full)) in
  let revisions = ok (Field.need (Field.as_list (fun _ value -> Ok value)) "history" fields) in
  let newest = match revisions with
    | [latest; _] -> latest
    | [] | [_] | _ :: _ :: _ :: _ -> Alcotest.fail "expected both revisions" in
  let one_page = `Assoc (["history", `List [newest]; "next_before_revision", `Int 2]
                         @ List.remove_assoc "history" fields) in
  let bytes value = String.length (Yojson.Safe.to_string value) in
  let budget = bytes one_page in
  let fits limit value = bytes value <= limit in
  let first = read ~fits:(fits budget) (Some "rin") None own in
  check ~next:2 "one complete revision at the byte limit" [2, None] first;
  Alcotest.(check (pair int int)) "load and enrich once even when shortening" (1, 1) (!loads, !extras);
  let reply = ok (Field.as_object Result.ok "script" (Desk.accepted first)) in
  Alcotest.(check string) "keep the context" "이전 편에 쓴 \"내용\""
    (ok (Field.need Field.as_text "context" reply));
  let cursor = ok (Field.need Field.as_whole "next_before_revision" reply) in
  check "resume before the last visible revision" [1, Some "Shorter"]
    (read (Some "rin") None (("before_revision", `Int cursor) :: own));
  check "an exhausted page has no cursor" []
    (read (Some "rin") None (("before_revision", `Int 1) :: own));
  Desk.refused "response_too_large" (read ~fits:(fits (budget - 1)) (Some "rin") None own);
  Alcotest.(check (pair int int)) "refusal did not repeat the lookup" (1, 1) (!loads, !extras);
  check "the operator can read the first draft" [ 1, Some "Shorter" ]
    (read None None (("before_revision", `Int 2) :: own))

let revision db =
  let changes = send_back db (submit db ~author:"rin" (presenter ())) in
  Alcotest.(check string) "the presenter's script line" (ok (Radio_station.Text.port "script" "rin"))
    changes.binding;
  check_delivery db "the author needs to revise" changes (Some (draft, 1));
  check_author db changes 1;
  let copy = ok (Copy.of_string {|{"text":"Back"}|}) in
  let revised = write db (fun writing -> Script.revise writing draft ~revision:1 copy ~at:104.) in
  check_delivery db "already revised, no newer notice yet" changes None;
  let _id = write db (fun writing -> Script.invite_the_editor writing ~installation revised ~at:105. ()) in
  let review = latest db in
  check_delivery db "the second revision" review (Some (draft, 2));
  check_history db review;
  let approved = write db (fun writing ->
    Script.decide writing draft ~revision:2 (Script.Accepts { feedback = None })
      ~by:"editor" ~event:(event review) ~at:106.) in
  let second_invitation = Database.transaction db (fun writing ->
    Script.invite_the_editor writing ~installation approved ~at:107. ()) in
  Alcotest.(check bool) "the recording has already been approved" true (Result.is_error second_invitation);
  Alcotest.(check string) "there is no new invitation" review.id (latest db).id;
  change db
    "INSERT INTO segments(id, kind, status, speaker, text, duration, created_at) \
     VALUES ('voice', 'voice', 'queued', 'rin', 'Back', 2, 107)" [];
  let queued = write db (fun writing -> Script.queue writing draft ~revision:2 ~voice:"voice" ()) in
  write db (fun writing -> Script.tell_the_author writing queued ~queued:true ~at:108.);
  let notice = latest db in
  check_delivery db "the queue notice is for the recorded revision" notice (Some (draft, 2));
  check_author db notice 2

let guest db =
  let reply = Copy.Answers {
    words = Some "Good evening"; reflection = None; note = None;
    about = { ask = "question"; in_thread = "discussion"; callout = None; aside = None;
              shared = false; sources = [] } } in
  let changes = send_back db (submit db ~author:"guest" reply) in
  let line prefix = ok (Radio_station.Text.port prefix "guest") in
  Alcotest.(check string) "a guest's panel line" (line "panel") changes.binding;
  check_delivery db "the guest receives feedback" changes (Some (draft, 1));
  (* Re-read the altered row each time. Checking a stale in-memory candidate
     alone would only exercise the comparison with the last message. *)
  let route binding back =
    change db "UPDATE signals SET binding = ?, return_binding = ? WHERE id = ?"
      [ Db.text binding; Db.text_or_null back; Db.text changes.id ] in
  route (line "script") None;
  check_delivery db "a guest's script line cannot substitute" (latest db) None;
  route changes.binding (Some (line "script"));
  check_delivery db "no answer over a return line" (latest db) None;
  route changes.binding None;
  check_delivery db "restoring the original line" (latest db) (Some (draft, 1));
  let other = ok (Signal.id ~binding:changes.binding Signal.Laws.Script_changes ~key:"other") in
  change db "UPDATE signals SET id = ? WHERE id = ?" [ Db.text other; Db.text changes.id ];
  check_delivery db "another message on the same line" (latest db) None
