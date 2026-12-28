(* Two answers can belong to the same guest, thread and queue revision.
   Only the latest one is a new turn. Retrieving a receipt takes no turn. *)
open Radio_desk_fixture

module Clock = Radio_store.Clock
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Exchange = Radio_recap_cases
module Programme = Radio_store.Script_programme
module Script = Radio_store.Script
module Speech = Radio_store.Speech
module Submission = Radio_store.Script_submission

let host = "host"
let guest = "guest"
let station = Radio_aircheck_cases.schedule host
let thread = String.make 64 'a'
let revision = String.make 64 'b'
let first = String.make 64 'c'
let second = String.make 64 'd'

let air db reply order at =
  let programme = require "missing programme" (Radio_assignment_cases.context db station at).programme in
  let question = Exchange.ask ~programme db ~thread ("question-" ^ reply) order at in
  Exchange.answer ~programme db ~thread question reply (at +. 1.);
  Exchange.air db reply (order + 1) (at +. 2.)

let proposal delivery reply =
  accepted (Speech.request Speak (`Assoc [
    "text", `String "What changed after that recording?";
    "delivery", `String delivery; "consent", `Bool true;
    "thread_id", `String thread; "ask_guest", `String guest;
    "queue_revision", `String revision; "panel_reply_id", `String reply ]))

let receive ?recorded ?(writes = false) db ~at proposal =
  let effects = ref 0 in
  let invoke writer ~now =
    let open Result.Syntax in
    let reading = Database.reading writer in
    let* ctx = Command.failed (Clock.inspect reading station (Radio_recipient_cases.main station) ~at:now) in
    let* programme = Command.failed (Programme.of_context ctx) in
    let current (kept : Script.kept) = Ok (String.equal kept.script.sc_programme programme.id) in
    let matches (piece : Radio_store.Piece.kept) =
      Ok (Option.equal String.equal ctx.programme piece.piece.pc_programme) in
    let* turn = Command.failed (Radio_store.Talk.continuing reading ~channel:ctx.place.channel.id
        ~thread ~now ~matches) in
    let turn = require "the thread must still be open" turn in
    let checks : Speech.checks = {
      revision; needs_intro = false;
      before = (fun () -> Alcotest.fail "not a song introduction");
      guest = (fun who -> Ok (String.equal who turn.ask.ak_guest));
      thread = (fun id -> Ok (String.equal id turn.ask.ak_thread));
      excerpt = (fun _ -> Alcotest.fail "not an excerpt");
    } in
    let follow (about : Copy.presenter) ~reply =
      Alcotest.(check (option string)) "the requested thread" (Some thread) about.thread;
      let invite = require "missing follow-up" about.invites in
      Alcotest.(check string) "the same guest" guest invite.guest;
      if Option.equal String.equal turn.ask.ak_reply (Some reply) then Ok ()
      else Command.refused "stale_reply" "The guest answered another question" in
    let desk : Submission.desk = {
      actions = { current_settings = true;
                  inputs = { current; usable = current; refusal = Fun.const None };
                  retire = (fun _ _ _ -> Ok ()) };
      outputs = []; limits = false; follow;
      origin = (fun _ -> Alcotest.fail "no song credit");
      music = (fun _ ~reserve:_ ~planned:_ -> Alcotest.fail "no song reservation");
    } in
    Speech.receive writer ctx ~checks ~actor:(Some host) ~desk ~installation:Draft.installation
      ~mark_effect:(fun () -> incr effects) ~fits:(Fun.const true) ~recorded proposal in
  let result = Command.in_one_piece db ~now:(fun () -> at) invoke in
  Alcotest.(check int) "only a new filing writes" (Bool.to_int writes) !effects;
  result

let immediate result =
  match accepted result with
  | Speech.Immediate plan -> plan
  | Preview _ | Filed _ | Repeated _ -> Alcotest.fail "expected an immediate turn"

let during_recording db =
  air db first 1 100.;
  let original = proposal "ad_lib" first in
  let recorded = immediate (receive db ~at:now original) in
  air db second 3 121.;
  refused "stale_reply" (receive ~recorded db ~at:125. original);
  refused "stale_reply" (receive db ~at:125. original);
  refused "stale_reply" (receive db ~at:125. (proposal "scripted" first));
  let latest = proposal "ad_lib" second in
  let fresh = immediate (receive db ~at:125. latest) in
  ignore (immediate (receive ~recorded:fresh db ~at:126. latest) : Speech.plan);
  Alcotest.(check (list string)) "no editorial drafts" []
    (Radio_release_cases.ids db "SELECT script_id FROM radio_scripts")

let submit db =
  air db first 1 100.;
  match accepted (receive ~writes:true db ~at:now (proposal "scripted" first)) with
  | Speech.Filed page ->
    let id = Yojson.Safe.Util.(member "script_id" page |> to_string) in
    id, (Draft.latest_for db id).id
  | Preview _ | Immediate _ | Repeated _ -> Alcotest.fail "expected a new receipt"

let reconnect (id, invitation) db =
  air db second 3 121.;
  let old = proposal "scripted" first in
  (match accepted (receive db ~at:125. old) with
   | Speech.Repeated page ->
     Alcotest.(check string) "original script" id Yojson.Safe.Util.(member "script_id" page |> to_string)
   | Preview _ | Immediate _ | Filed _ -> Alcotest.fail "expected the existing receipt");
  let sent = Draft.latest_for db id in
  Alcotest.(check string) "original editor invitation" invitation sent.id;
  Draft.check_delivery db "still the first revision" sent (Some (id, 1));
  Alcotest.(check (list string)) "no second invitation" [invitation]
    (Radio_release_cases.ids db "SELECT id FROM signals WHERE kind = 'radio_script_review'");
  Alcotest.(check (list string)) "one draft after reconnecting" [id]
    (Radio_release_cases.ids db "SELECT script_id FROM radio_scripts")
