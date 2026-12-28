module Cards = Radio_store.Cards
module Database = Radio_store.Database
module Db = Addon_database
module Fields = Radio_store.Fields
module Lookups = Radio_search.Lookups
module Track = Radio_station.Track

let ok = Radio_desk_fixture.ok
let require = Radio_desk_fixture.require
let change = Radio_break_cases.change

let songs db count =
  let ids = List.init count (fun i ->
    let id, _ = Radio_card_cases.add db (i + 1) in
    ok (Track.of_string id)) in
  let tracks = ok (Cards.tracks db ids) in
  let find n =
    List.find_opt (fun (track : Cards.track) ->
      String.equal (Track.to_string track.id) ("apple:" ^ string_of_int n)) tracks
    |> require "track in the station catalogue" in
  fun n -> (find n).song

let state queue db n =
  let id = ok (Track.of_string ("apple:" ^ string_of_int n)) in
  let _, fields = require "known song" (ok (Database.snapshot db (fun db ->
    Lookups.lookup queue db ~now:100. ~whole:false id))) in
  ok (Fields.need Fields.as_text "state" fields)

(* The collector stops at each request until the station has had its turn.
   All sleeps, including the deadline for a missing request, use the mock clock. *)
let exercise ~directory start drive = Radio_card_cases.with_notes directory (fun notes ->
  Eio_mock.Backend.run_full (fun env ->
    let clock = env#clock in
    let zero = Eio.Time.now clock in
    let now () = 100. +. (Eio.Time.now clock -. zero) in
    let queue = Lookups.create notes in
    let db = start queue in
    let calls = Eio.Stream.create 0 in
    let reports = ref [] in
    let report reason = reports := reason :: !reports in
    let collect _ ~now song =
      let answer, send = Eio.Promise.create () in
      Eio.Stream.add calls (song, now, Eio.Promise.resolve send);
      Eio.Promise.await answer in
    let expect expected =
      let song, at, respond = Eio.Stream.take calls in
      Alcotest.(check bool) "the station chose this recording" true (song = expected);
      at, respond in
    let run () = ok (Lookups.run queue db ~clock ~now ~report ~collect) in
    let station () = drive queue clock expect (fun () -> List.rev !reports) in
    match Eio.Time.with_timeout clock 180. (fun () -> Eio.Fiber.first run station; Ok ()) with
    | Error `Timeout -> Alcotest.fail "the next recording did not arrive"
    | Ok () -> ()))

let priority ~directory db =
  let song = songs db 9 in
  let segment name status id at =
    change db
      "INSERT INTO segments(id,kind,status,track_id,duration,created_at) \
       VALUES(?,'track',?,?,120,?)"
      [ Db.text name; Db.text status; Db.text id; Db.real at ] in
  segment "next" "queued" "apple:6" 10.;
  segment "current" "playing" "apple:5" 20.;
  let slot position id until =
    change db
      "INSERT INTO show_songs(channel,slot_start,position,slot_end,programme,track_id,reason,chosen_by,chosen_at) \
       VALUES('main',0,?,?,'station',?,'listener','desk',0)"
      [ Db.number position; Db.number until; Db.text id ] in
  slot 1 "apple:8" 100;
  slot 2 "apple:7" 200;
  let start queue =
    Lookups.request queue (List.map song [1; 1; 2; 3; 4]);
    db in
  exercise ~directory start (fun queue _ expect reports ->
    let _, respond = expect (song 1) in
    Alcotest.(check string) "only three different search hits" "not_looked_up" (state queue db 4);
    Alcotest.(check string) "the programme ended at this instant" "not_looked_up" (state queue db 8);
    (* If the collector holds its read transaction, this write cannot finish. *)
    ok (Database.transaction db (fun tx -> Database.set_meta tx "while-reading" "yes"));
    Lookups.request queue [song 9; song 2];
    respond (Lookups.Valid_until 300.);
    List.iter (fun n ->
      let at, answer = expect (song n) in
      Alcotest.(check (float 0.)) "no wait while work is ready" 100. at;
      answer (Lookups.Valid_until 300.)) [9; 2; 3; 5; 6; 7];
    Alcotest.(check (list string)) "no lookup failures" [] (reports ()))

let timing ~directory db =
  let song = songs db 3 in
  let start queue = Lookups.request queue (List.map song [1; 2; 3]); db in
  exercise ~directory start (fun queue _ expect reports ->
    let _, first = expect (song 1) in
    first (Lookups.Valid_until 110.);
    let _, second = expect (song 2) in
    second (Lookups.Unanswered "offline");
    let _, third = expect (song 3) in
    third (Lookups.Malformed "bad answer");
    let expired, renew = expect (song 1) in
    Alcotest.(check (float 0.)) "first answer expires" 110. expired;
    Alcotest.(check string) "the broken answer is no longer pending" "unreadable" (state queue db 3);
    renew (Lookups.Valid_until 300.);
    let retry, _ = expect (song 2) in
    Alcotest.(check (float 0.)) "retry the temporary failure only" 160. retry;
    Alcotest.(check (list string)) "both causes reach the station" ["offline"; "bad answer"] (reports ()))

let delayed ~reply ~directory db =
  let song = songs db 1 in
  let start queue = Lookups.request queue [song 1]; db in
  exercise ~directory start (fun _ clock expect _ ->
    let first, respond = expect (song 1) in
    let elapsed = 65. in
    Eio.Time.sleep clock elapsed;
    respond (reply (first +. elapsed));
    let retry, _ = expect (song 1) in
    Alcotest.(check (float 0.)) "a minute after the reply" (first +. elapsed +. 60.) retry)

let slow_failure = delayed ~reply:(fun _ -> Lookups.Unanswered "slow connection")
let expired_on_arrival = delayed ~reply:(fun finished -> Lookups.Valid_until finished)
