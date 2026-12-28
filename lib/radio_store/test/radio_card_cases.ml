module Cards = Radio_store.Cards
module Db = Addon_database
module Fields = Radio_store.Fields
module Notes = Radio_store.Notes

open Radio_desk_fixture

let with_notes directory f =
  let notes = ok (Notes.open_ ~directory) in
  Fun.protect ~finally:(fun () -> Notes.close notes) (fun () -> f notes)

let change = Radio_break_cases.change

let recording n =
  let code = Printf.sprintf "ZZABC26%05d" n in
  let id = require "recording number" (Radio_recording.isrc_of_string code) in
  code, Notes.Recording id

let add db n =
  let id = "apple:" ^ string_of_int n in
  let code, key = recording n in
  change db
    "INSERT INTO tracks(id,source,artist,title,seconds,added_at,isrc) \
     VALUES(?,'apple_music','Guest',?,120,0,?)"
    [ Db.text id; Db.text ("Example " ^ string_of_int n); Db.text code ];
  id, key

let recent ~directory db = with_notes directory (fun notes ->
  let artist = "11111111-1111-1111-1111-111111111111" in
  let profile = Notes.Performer (ok (Notes.entity artist)) in
  ok (Notes.keep notes profile `Null ~at:0.);
  let contributor = `Assoc [ "name", `String "Guest"; "parts", `List [ `String "reader" ] ] in
  let start n at =
    let id, key = add db n in
    let answer = `Assoc [ "artist", `String artist; "work", `Null; "people", `List [ contributor ] ] in
    ok (Notes.keep notes key answer ~at:0.);
    change db
      "INSERT INTO segments(id,kind,status,track_id,duration,created_at,started_at,start_seq) \
       VALUES(?1,'track','finished',?1,120,0,?2,?3)"
      [ Db.text id; Db.real at; Db.number n ];
    change db
      "INSERT INTO track_air_credits(segment_id,artist,title) SELECT id,artist,title FROM tracks WHERE id=?"
      [ Db.text id ] in
  let read () =
    let activity _ = Alcotest.fail "both replies are present" in
    let cards = ok (Database.snapshot db (fun db ->
      Cards.recent notes db ~channel:"main" ~now:4000. ~activity)) in
    List.map (fun card -> ok (Fields.as_object (Fields.need Fields.as_text "track_id") "card" card)) cards in
  let check = Alcotest.(check (list string)) in
  start 1 400.;
  start 2 900.;
  check "one hour exactly" [ "apple:2"; "apple:1" ] (read ());
  start 3 700.;
  check "playout order after clock reversal" [ "apple:3"; "apple:2" ] (read ());
  change db "UPDATE tracks SET title='Other' WHERE id='apple:2'" [];
  check "a mismatched credit still counts" [ "apple:3" ] (read ());
  (* ON DELETE SET NULL leaves the start and its original credit on file. *)
  change db "DELETE FROM tracks WHERE id='apple:2'" [];
  check "a missing catalogue id still counts" [ "apple:3" ] (read ()))

let replies ~directory db = with_notes directory (fun notes ->
  let id, key = add db 1 in
  let track = ok (Radio_station.Track.of_string id) in
  let check label expected activity now =
    let _, fields = require "known track" (ok (Cards.lookup notes db ~now
      ~activity:(fun _ -> activity) ~whole:false track)) in
    Alcotest.(check string) label expected (ok (Fields.need Fields.as_text "state" fields)) in
  check "not yet asked" "not_looked_up" Unlisted 100.;
  check "working" "looking_up" Waiting 100.;
  check "finished but missing" "unreadable" Settled 100.;
  ok (Notes.keep notes key `Null ~at:100.);
  let expires = 100. +. Notes.lifetime in
  check "a reply without notes" "none" Settled (expires -. 1.);
  check "at expiry before cleanup" "not_looked_up" Unlisted expires;
  ok (Notes.forget notes ~now:expires);
  check "cleanup removed the expired reply" "looking_up" Waiting (expires -. 1.))
