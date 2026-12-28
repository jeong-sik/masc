open Radio_desk_fixture

module Approved = Radio_voices.Approved
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Fixture = Radio_voice_fixture
module Piece = Radio_store.Piece
module Queue = Radio_release_cases
module Release = Radio_store.Script_release
module Retake = Radio_retake_cases
module Retakes = Radio_store.Retakes
module Voice = Radio_sounds.Voice

let thread = "discussion"
let clock () = now

let front db : Approved.view =
  let context = Queue.context db in
  let playing = ok (Piece.playing db ~channel:"main") in
  let previous = ok (Piece.find db "answer") in
  { context = { context with playing }; previous }

let recording copy db exercise =
  let station = Queue.approve ~feedback:"Follow the guest" db ~author:"rin" copy in
  let programme = require "missing programme" (Queue.context db).programme in
  Draft.change db
    "INSERT INTO segments(id, channel, kind, status, is_panel, speaker, thread_id, programme_key, \
     text, audio_file, duration, created_at) VALUES ('answer', 'main', 'voice', 'queued', 1, \
     'guest', ?, ?, 'An answer', 'recording', 2, ?)"
    [ Addon_database.text thread; Addon_database.text programme; Addon_database.real (now -. 2.) ];
  Fixture.with_studio (fun ~folder service studio ->
    let script = Retake.only station now in
    let worked = Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds script (fun attempt ->
      let capture () =
        ok (Approved.capture studio attempt ~live:(Some C_turbo)
              ~current:(fun reading _ -> Ok (Some (front reading)))) in
      exercise ~folder service station capture;
      Ok Retakes.Settled) in
    Alcotest.(check bool) "held the approved turn" true (ok worked))

let spoken capture =
  match capture () with
  | Approved.Spoken take -> take
  | Changed -> Alcotest.fail "lost a current turn"
  | Unavailable -> Alcotest.fail "the offline reader did not supply the take"

let withhold label take (view : Approved.view) =
  let current _ = Ok (Some (view, ())) in
  let publish _ () _ = Alcotest.fail (label ^ " reached the queue writer") in
  let result = ok (Approved.commit take ~now:clock ~current publish) in
  Alcotest.(check bool) label true (Option.is_none result)

let enqueue station take =
  let current (approval : Release.approval) =
    let view = front (Database.reading approval.writer) in
    Ok (Some (view, view.context)) in
  let publish approval context recording =
    Release.enqueue approval context ~feeds:None ~desk:(Retake.desk station) recording in
  let result = ok (Approved.commit take ~now:clock ~current publish) in
  ignore (require "approved take did not queue" (Option.join result) : Radio_store.Script.kept)

let recordings folder = Array.to_list (Sys.readdir folder) |> List.filter_map Voice.of_string

let interrupted db =
  recording (Queue.presenter ~thread ()) db (fun ~folder service _station capture ->
    (* A second station write must be possible while the reader is answering. *)
    service.answer := (fun () ->
      Draft.change db "UPDATE segments SET status='cancelled' WHERE id='answer'" [];
      Ok Fixture.line);
    (match capture () with
     | Approved.Changed -> ()
     | Spoken _ | Unavailable -> Alcotest.fail "the pickup outlived the guest");
    Alcotest.(check int) "one service call" 1 !(service.calls);
    let files = recordings folder in
    Alcotest.(check int) "discarded before installing the file" 0 (List.length files);
    Alcotest.(check bool) "did not queue a recording" true (Option.is_none (Queue.latest db).voice))

let timed copy db =
  recording copy db (fun ~folder:_ service station capture ->
    let take = spoken capture in
    let queued = front db in
    let answer = require "missing guest" queued.previous in
    let p = answer.piece in
    let different label piece =
      withhold label take { queued with previous = Some { answer with piece } } in
    different "a song intervened" { p with pc_sort = Track };
    different "a presenter intervened" { p with pc_panel = false };
    different "another conversation" { p with pc_thread = Some "other" };
    different "another programme" { p with pc_programme = Some "evening" };
    different "another channel" { p with pc_channel = "second" };
    withhold "no previous speaker" take { queued with previous = None };
    withhold "the clock moved" take { queued with context = { queued.context with at = now -. 1. } };
    let language = if String.equal queued.context.station.language "en" then "ko" else "en" in
    let changed = { queued.context.station with language } in
    withhold "the language changed" take { queued with context = { queued.context with station = changed } };
    let number = !(service.number) in
    service.number := "secondVoiceId";
    withhold "the voice changed" take queued;
    service.number := number;
    Draft.change db
      "UPDATE segments SET status='playing', started_at=?, ends_at=?, start_seq=1 WHERE id='answer'"
      [ Addon_database.real now; Addon_database.real (now +. 2.) ];
    let playing = front db in
    let line = require "missing playing answer" playing.context.playing in
    withhold "the first instant after the guest" take
      { playing with previous = Some { line with ends_at = Some now } };
    withhold "not yet audible" take
      { playing with previous = Some { line with started_at = Some (now +. 1.) } };
    withhold "the station has no playing voice" take
      { playing with context = { playing.context with playing = None } };
    (* Queued and audible at the exact start both admit the same take. *)
    enqueue station take;
    let released = require "missing queued voice" (Queue.latest db).voice in
    Alcotest.(check (option string)) "same conversation" (Some thread) released.piece.pc_thread;
    Alcotest.(check int) "no second synthesis" 1 !(service.calls))

let question db = timed (Queue.presenter ~thread ()) db

let closing db =
  match Queue.presenter ~thread () with
  | Copy.Presents p -> timed (Copy.Presents { p with about = { p.about with invites = None } }) db
  | Answers _ | Reads _ -> Alcotest.fail "missing presenter"

let replaced db =
  recording (Queue.presenter ~thread ()) db (fun ~folder service station capture ->
    let take = spoken capture in
    let file = match recordings folder with
      | [ one ] -> one
      | _ -> Alcotest.fail "expected one measured file" in
    ok (Voice.save ~folder file "damaged");
    withhold "the measured file was replaced" take (front db);
    let calls = !(service.calls) in
    let fresh = Fixture.line ^ Fixture.frame in
    service.answer := (fun () -> Ok fresh);
    enqueue station (spoken capture);
    Alcotest.(check int) "asked the reader once more" (calls + 1) !(service.calls);
    let released = require "missing fresh recording" (Queue.latest db).voice in
    let queued = require "no file on the queued recording" released.file in
    Alcotest.(check string) "same recording name" (file :> string) queued;
    let bytes = In_channel.with_open_bin (Filename.concat folder queued) In_channel.input_all in
    Alcotest.(check bool) "the queued file contains the second response" true (String.equal fresh bytes))
