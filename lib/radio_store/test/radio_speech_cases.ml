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
module Studio = Radio_store.Studio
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

let receive ?recorded ?(writes = false) db ~at proposal consume =
  let effects = ref 0 in
  let mark_effect () = incr effects in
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
    let desk (plan : Speech.plan) : Submission.desk =
      Alcotest.(check string) "speaker at submission" host plan.speaker;
      Alcotest.(check (option string)) "programme at submission" ctx.programme (Some plan.programme);
      { actions = { current_settings = true;
                    inputs = { current; usable = current; refusal = Fun.const None };
                    retire = (fun _ _ _ -> Ok ()) };
        outputs = []; limits = false; follow;
        origin = (fun _ -> Alcotest.fail "no song credit");
        music = (fun _ ~reserve:_ ~planned:_ -> Alcotest.fail "no song reservation") } in
    let* intake = Speech.receive writer ctx ~checks ~actor:(Some host) ~desk ~installation:Draft.installation
        ~mark_effect ~fits:(Fun.const true) ~recorded proposal in
    consume ~mark_effect intake in
  let result = Command.in_one_piece db ~now:(fun () -> at) invoke in
  Alcotest.(check int) "only a new filing or queue attempt writes" (Bool.to_int writes) !effects;
  result

let record ~mark_effect:_ = function
  | Speech.Record plan -> Ok plan
  | Preview _ | Immediate _ | Filed _ | Repeated _ -> Alcotest.fail "expected a recording request"

let publish ~at ~twice ~mark_effect = function
  | Speech.Immediate turn ->
    let plan = Speech.planned turn in
    let line = require "missing speech" plan.speech in
    let audio : Radio_store.Script_release.recording = {
      speaker = host; words = line.words; file = String.make 64 'e' ^ ".mp3"; seconds = 2.
    } in
    let booth : Studio.booth = {
      prepare = false; lines = { outputs = [Signal.cue]; returns = Fun.const None };
      on_duty = (fun _ -> Alcotest.fail "the shared line must wait for playout");
      ready = Fun.const true; tick = 1.; order = (fun voice -> Ok (at, [voice]));
    } in
    let finish (queued : Studio.queued) =
      let voice = require "missing queued question" queued.voice in
      let ask = require "missing guest invitation" queued.ask in
      Alcotest.(check (option string)) "question on the same thread" (Some thread) voice.piece.pc_thread;
      Alcotest.(check (option string)) "invitation names the voice" (Some voice.piece.pc_id) ask.ask.ak_question;
      Ok voice.piece.pc_id in
    let admit () = Studio.direct turn booth ~audio:(Some audio) ~mark_effect ~finish in
    if twice then begin
      ignore (accepted (admit ()) : string);
      admit ()
    end else admit ()
  | Preview _ | Record _ | Filed _ | Repeated _ -> Alcotest.fail "expected a confirmed turn"

let queued db = Radio_release_cases.ids db "SELECT id FROM segments WHERE status = 'queued'"

let consumed_once db =
  air db first 1 100.;
  let invitations () = Radio_release_cases.ids db "SELECT id FROM panel_asks ORDER BY id" in
  let before = invitations () in
  let line = proposal "ad_lib" first in
  let recorded = accepted (receive db ~at:now line record) in
  let at = now +. 1. in
  (match receive ~recorded ~writes:true db ~at line (publish ~at ~twice:true) with
   | Error (Command.Failed _) -> ()
   | Error (Command.Refused _) | Ok _ -> Alcotest.fail "the same turn was admitted twice");
  Alcotest.(check (list string)) "a failed writer leaves no voice" [] (queued db);
  Alcotest.(check (list string)) "only the original invitation survives" before (invitations ());
  let id = accepted (receive ~recorded ~writes:true db ~at line (publish ~at ~twice:false)) in
  Alcotest.(check (list string)) "one question after a fresh attempt" [id] (queued db);
  let ask = require "missing new invitation" (ok (Radio_store.Ask.by_question db id)) in
  Alcotest.(check (list string)) "one new invitation after retry"
    (List.sort String.compare (ask.ask.ak_id :: before)) (invitations ())

let during_recording db =
  air db first 1 100.;
  let original = proposal "ad_lib" first in
  let recorded = accepted (receive db ~at:now original record) in
  air db second 3 121.;
  let stale ~mark_effect:_ _ = Alcotest.fail "the earlier answer retained the floor" in
  refused "stale_reply" (receive ~recorded db ~at:125. original stale);
  refused "stale_reply" (receive db ~at:125. original stale);
  refused "stale_reply" (receive db ~at:125. (proposal "scripted" first) stale);
  Alcotest.(check (list string)) "no stale question" [] (queued db);
  let latest = proposal "ad_lib" second in
  let fresh = accepted (receive db ~at:125. latest record) in
  let at = 126. in
  let id = accepted (receive ~recorded:fresh ~writes:true db ~at latest (publish ~at ~twice:false)) in
  Alcotest.(check (list string)) "only the current turn is queued" [id] (queued db);
  let ask = require "missing stored question" (ok (Radio_store.Ask.by_question db id)) in
  Alcotest.(check string) "same guest after recording" guest ask.ask.ak_guest;
  Alcotest.(check int) "follow the second answer" 3 ask.ask.ak_turn;
  Alcotest.(check (list string)) "no notice on the shared line before playout" []
    (Radio_release_cases.ids db "SELECT id FROM signals");
  Alcotest.(check (list string)) "no editorial drafts" []
    (Radio_release_cases.ids db "SELECT script_id FROM radio_scripts")

let submit db =
  air db first 1 100.;
  let filed ~mark_effect:_ = function
    | Speech.Filed page -> Ok Yojson.Safe.Util.(member "script_id" page |> to_string)
    | Preview _ | Record _ | Immediate _ | Repeated _ -> Alcotest.fail "expected a new receipt" in
  let id = accepted (receive ~writes:true db ~at:now (proposal "scripted" first) filed) in
  id, (Draft.latest_for db id).id

let reconnect (id, invitation) db =
  air db second 3 121.;
  let old = proposal "scripted" first in
  let receipt ~mark_effect:_ = function
    | Speech.Repeated page -> Ok Yojson.Safe.Util.(member "script_id" page |> to_string)
    | Preview _ | Record _ | Immediate _ | Filed _ -> Alcotest.fail "expected the existing receipt" in
  let original = accepted (receive db ~at:125. old receipt) in
  Alcotest.(check string) "original script" id original;
  let sent = Draft.latest_for db id in
  Alcotest.(check string) "original editor invitation" invitation sent.id;
  Draft.check_delivery db "still the first revision" sent (Some (id, 1));
  Alcotest.(check (list string)) "no second invitation" [invitation]
    (Radio_release_cases.ids db "SELECT id FROM signals WHERE kind = 'radio_script_review'");
  Alcotest.(check (list string)) "one draft after reconnecting" [id]
    (Radio_release_cases.ids db "SELECT script_id FROM radio_scripts")
