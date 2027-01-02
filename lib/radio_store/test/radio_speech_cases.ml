(* Two answers can belong to the same guest, thread and queue revision.
   Only the latest one is a new turn. Retrieving a receipt takes no turn. *)
open Radio_desk_fixture

module Clock = Radio_store.Clock
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Exchange = Radio_recap_cases
module Piece = Radio_store.Piece
module Programme = Radio_store.Script_programme
module Requests = Radio_store.Requests
module Script = Radio_store.Script
module Speech = Radio_store.Speech
module Studio = Radio_store.Studio
module Submission = Radio_store.Script_submission
module Verdict = Radio_store.Script_verdict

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

let receive ?recorded ?(writes = false) ?(inviting = true) db ~at proposal consume =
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
      let invited = Option.map (fun (i : Copy.invitation) -> i.guest) about.invites in
      Alcotest.(check (option string)) "chosen addressee"
        (if inviting then Some guest else None) invited;
      if Option.equal String.equal turn.ask.ak_reply (Some reply) then Ok ()
      else Command.refused "stale_reply" "The guest answered another question" in
    let desk (plan : Speech.plan) : Submission.desk =
      Alcotest.(check string) "speaker at submission" host plan.speaker;
      Alcotest.(check (option string)) "programme at submission" ctx.programme (Some plan.programme);
      { actions = { current_settings = true;
                    inputs = { current; usable = current; refusal = Fun.const None };
                    retire = (fun _ _ _ -> Ok ()) };
        outputs = []; limits = false; follow;
        question = (fun kept -> Ok (Radio_verdict_cases.question kept));
        origin = Radio_release_cases.origin reading;
        music = (fun song ~reserve ~planned ~for_request ->
          let selected = require "no selection in the plan" plan.selected in
          Alcotest.(check bool) "reserve the selected recording" true
            (reserve && not planned && Copy.matches selected song.recording);
          Alcotest.(check bool) "say when a listener asked for it" (Option.is_some plan.listener) for_request;
          Ok ()) } in
    let* intake = Speech.receive writer ctx ~checks ~actor:(Some host) ~desk
        ~mark_effect ~fits:(Fun.const true) ~recorded proposal in
    consume ~mark_effect intake in
  let result = Command.in_one_piece db ~now:(fun () -> at) invoke in
  Alcotest.(check int) "only a new filing or queue attempt writes" (Bool.to_int writes) !effects;
  result

let record ~mark_effect:_ = function
  | Speech.Record plan -> Ok plan
  | Preview _ | Immediate _ | Filed _ | Repeated _ -> Alcotest.fail "expected a recording request"

let booth order : Studio.booth = {
  prepare = false; lines = { outputs = [Signal.cue]; returns = Fun.const None };
  on_duty = (fun _ -> Alcotest.fail "the shared line must wait for playout");
  ready = Fun.const true; tick = 1.; order;
}

let recording turn : Radio_store.Script_release.recording =
  let line = require "missing speech" (Speech.planned turn).speech in
  { speaker = host; words = line.words; file = String.make 64 'e' ^ ".mp3"; seconds = 2. }

let publish ~at ~twice ~mark_effect = function
  | Speech.Immediate turn ->
    let audio = recording turn in
    let booth = booth (fun voice -> Ok (at, [voice])) in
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

let spoken_comment db =
  air db first 1 100.;
  let solo ?(delivery = [ "delivery", `String "scripted" ]) reply =
    accepted (Speech.request Speak (`Assoc (delivery @ [
      "text", `String "I would leave the silence in.";
      "consent", `Bool true; "thread_id", `String thread; "no_reply", `Bool true;
      "queue_revision", `String revision; "panel_reply_id", `String reply ]))) in
  let filed ~mark_effect:_ = function
    | Speech.Filed page -> Ok Yojson.Safe.Util.(member "script_id" page |> to_string)
    | Preview _ | Record _ | Immediate _ | Repeated _ -> Alcotest.fail "expected a new script" in
  List.iter (fun delivery ->
    refused "invalid_input" (receive ~inviting:false db ~at:now (solo ~delivery first) filed))
    [[]; [ "delivery", `String "ad_lib" ]];
  refused "stale_reply" (receive ~inviting:false db ~at:now (solo second) filed);
  let reason = "He asked about silence, so this answers him" in
  let explained = solo first ~delivery:[ "delivery", `String "scripted"; "break_note", `String reason ] in
  let id = accepted (receive ~inviting:false ~writes:true db ~at:now explained filed) in
  let draft = require "the comment was filed" (ok (Script.find db id)) in
  match draft.version.copy with
  | Copy.Presents { about; words; note; _ } ->
    Alcotest.(check (option string)) "the reason, without a song" (Some reason) note;
    Alcotest.(check string) "the host's own words" "I would leave the silence in." words;
    Alcotest.(check (option string)) "the answer" (Some first) about.continues;
    Alcotest.(check bool) "no song or follow-up" true
      (Option.is_none about.invites && Option.is_none about.song);
    Alcotest.(check (list string)) "no voice before review" [] (queued db)
  | Copy.Answers _ | Copy.Reads _ -> Alcotest.fail "expected a presenter comment"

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

type running_order = Displaced | Missing | On_time

let extra = "intervening-piece"
let intros db = Radio_release_cases.ids db "SELECT track_segment_id FROM track_intros"

let insert_extra db (ctx : Clock.context) =
  let programme = require "no show" ctx.programme in
  Exchange.voice ~programme db ~thread ~panel:false extra 111.

(* Both clips are already linked in this transaction. Move an unrelated
   second of audio from after the song to between the two clips. *)
let requested_order db ~ending ~track order =
  let piece id = require "missing queued piece" (ok (Piece.find db id)) in
  let reads = ref 0 in
  let current (voice : Piece.kept) =
    incr reads;
    let song = match intros db with
      | [id] -> piece id
      | [] | _ :: _ :: _ -> Alcotest.fail "expected one linked recording" in
    let time = ending -. voice.duration -. song.duration in
    Alcotest.(check (option string)) "the requested track" (Some track) song.track;
    Alcotest.(check bool) "request linked before placement" true
      (ok (Requests.carried db ~channel:"main" ~piece:song.piece.pc_id ~songs_only:true));
    let rest = piece extra in
    let items = match order with
      | Displaced -> [voice; rest; song]
      | Missing -> [voice; rest]
      | On_time -> [voice; song; rest] in
    Ok (time, items) in
  booth current, (fun () -> Alcotest.(check int) "one order for both pieces" 1 !reads)

let play_request db order =
  air db first 1 100.;
  let track = "apple:1220001003" in
  let selected = Radio_curation_cases.register db track 30 in
  let request = match write db (fun writer ->
      Requests.add writer ~channel:"main" ~listener:"listener" ~query:"Catalogue entry"
        ~note:"" ~song:track ~accepting:true ~at:110. ()) with
    | Requests.Added item -> item.id
    | Requests.Repeated _ | Requests.Submission_mismatch | Requests.Closed | Requests.Full ->
      Alcotest.fail "missing song request" in
  let intro = accepted (Speech.request Play (`Assoc [
    "track_id", `String track; "request_id", `String request;
    "intro", `String "For our listener, {song}."; "delivery", `String "ad_lib";
    "consent", `Bool true ])) in
  let ctx = Radio_assignment_cases.context db station now in
  insert_extra db ctx;
  let ending = require "no handover" (Clock.programme_end ctx) in
  let runtime, observed = requested_order db ~ending ~track order in
  let ready = accepted (receive db ~at:now intro record) in
  let admit ~mark_effect = function
    | Speech.Immediate turn ->
      let finish (queued : Studio.queued) =
        let voice = require "missing introduction" queued.voice in
        let song = require "missing requested recording" queued.song in
        Ok (voice.piece.pc_id, song.piece.pc_id) in
      Studio.direct turn runtime ~audio:(Some (recording turn)) ~mark_effect ~finish
    | Preview _ | Record _ | Filed _ | Repeated _ -> Alcotest.fail "expected immediate playback" in
  let result = receive ~recorded:ready ~writes:(order = On_time) db ~at:(now +. 1.) intro admit in
  observed ();
  let waiting () = List.map (fun (r : Requests.kept) -> r.id) (ok (Requests.unanswered db ())) in
  let check_ids = Alcotest.(check (list string)) in
  match order with
  | On_time ->
    let voice, song = accepted result in
    check_ids "only the attached track answers this listener" [song] (intros db);
    check_ids "the request has a reply" [] (waiting ());
    let carries piece = ok (Requests.carried db ~channel:"main" ~piece ~songs_only:false) in
    Alcotest.(check bool) "the song answers the request" true (carries song);
    Alcotest.(check bool) "the introduction is not the requested song" false (carries voice)
  | Missing | Displaced ->
    refused "no_airtime" result;
    check_ids "only the old entry remains" [extra] (queued db);
    check_ids "rolled back the pair" [] (intros db);
    check_ids "the listener still awaits that song" [request] (waiting ());
    check_ids "the same selection is pending" [Radio_station.Track.to_string selected.id]
      (ok (Requests.pending_tracks db ~channel:"main"))

let open_questions db = List.map (fun (asked : Verdict.asked) -> asked.request_id) (ok (Verdict.open_ db))

let submit db =
  air db first 1 100.;
  let filed ~mark_effect:_ = function
    | Speech.Filed page -> Ok Yojson.Safe.Util.(member "script_id" page |> to_string)
    | Preview _ | Record _ | Immediate _ | Repeated _ -> Alcotest.fail "expected a new receipt" in
  let id = accepted (receive ~writes:true db ~at:now (proposal "scripted" first) filed) in
  id, open_questions db

let reconnect (id, asked) db =
  air db second 3 121.;
  let old = proposal "scripted" first in
  let receipt ~mark_effect:_ = function
    | Speech.Repeated page -> Ok Yojson.Safe.Util.(member "script_id" page |> to_string)
    | Preview _ | Record _ | Immediate _ | Filed _ -> Alcotest.fail "expected the existing receipt" in
  let original = accepted (receive db ~at:125. old receipt) in
  Alcotest.(check string) "original script" id original;
  Alcotest.(check int) "one question" 1 (List.length asked);
  Alcotest.(check (list string)) "the original one" asked (open_questions db);
  Alcotest.(check (list string)) "one draft after reconnecting" [id]
    (Radio_release_cases.ids db "SELECT script_id FROM radio_scripts")
