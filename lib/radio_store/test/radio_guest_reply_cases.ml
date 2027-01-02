open Radio_desk_fixture

module Guest_reply = Radio_store.Guest_reply
module Invite = Radio_invitation_cases
module Json = Yojson.Safe.Util
module Revision = Radio_revision_cases
module Script = Radio_store.Script

(* The patch has the answer as soon as the guest submits it. No editor is
   invited, and the station needs no line to one. *)
let prepared db =
  let context = ok (Revision.context db now) in
  let programme = require "missing show" context.programme in
  Radio_recap_cases.voice ~programme db ~thread:Invite.thread ~panel:false "question" 95.;
  let item = write db (fun writer ->
    Radio_store.Panel.ask writer ~question:"question" ~guest:Invite.guest ~prompt:"Why?" ~review:true ~at:96.) in
  let seen : Guest_reply.observation =
    { context; preparing = true; revision = None; sources = []; can_mix = false; available = Fun.const (Ok false) } in
  let desk outputs : Guest_reply.desk =
    { current = true; station = context.station; lines = Invite.lines outputs;
      observe = (fun _ ~event:_ -> Ok (Some seen));
      question = (fun kept -> Ok (Radio_verdict_cases.question kept));
      refusal = Fun.const None } in
  let form = accepted (Guest_reply.request ~grant:None (`Assoc [
    "ask_id", `String item.ask.ak_id; "decision", `String "accept"; "consent", `Bool true;
    "submit_for_review", `Bool true; "text", `String "The room was still warm" ])) in
  let submit outputs = command db (fun writer ->
    Guest_reply.receive writer (desk outputs) ~installation:Invite.installation ~actor:(Some Invite.guest) ~at:now
      ~finish:(fun _ _ _ ~at:_ -> Alcotest.fail "no recording should change state")
      ~mark_effect:ignore ~fits:(Fun.const true) form) in
  refused "review_unavailable" (submit []);
  let id = match accepted (submit [ Invite.panel ]) with
    | Filed page -> Json.to_string (Json.member "script_id" page)
    | Record _ | Repeated _ | Declined _ -> Alcotest.fail "expected a new draft" in
  Revision.with_the_patch db id 1;
  Alcotest.(check bool) "nobody else is asked" true (Option.is_none (ok (Script.last_message db id)))
