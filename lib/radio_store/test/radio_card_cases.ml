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

let sources ~directory db = with_notes directory (fun notes ->
  let id, key = add db 1 in
  let track = ok (Radio_station.Track.of_string id) in
  let artist = "11111111-1111-1111-1111-111111111111" in
  let work = "22222222-2222-2222-2222-222222222222" in
  let store key body = ok (Notes.keep notes key (`Assoc body) ~at:0.) in
  let people roles =
    `List [ `Assoc [ "name", `String "Guest"; "parts", `List (List.map (fun role -> `String role) roles) ] ] in
  let article page =
    `Assoc [ "title", `String page; "language", `String "en";
             "source", `String ("https://example.org/" ^ page); "licence", `String "Example";
             "sections", `List [ `Assoc [ "heading", `String ""; "text", `String "Example";
                                          "whole", `Bool true ] ]; "left_out", `List [] ] in
  let read ~whole =
    let _, fields = require "known track" (ok (Cards.lookup notes db ~now:100.
        ~activity:(fun _ -> Radio_notes_laws.Waiting) ~whole track)) in
    `Assoc fields in
  let open Yojson.Safe.Util in
  store key [ "artist", `String artist; "work", `String work; "people", people [ "reader" ] ];
  let partial = read ~whole:false in
  Alcotest.(check string) "recording with pending references" "looking_up" (member "state" partial |> to_string);
  Alcotest.(check bool) "partial content is external" true (member "untrusted_content" partial |> to_bool);
  store (Notes.Work (ok (Notes.entity work)))
    [ "people", people [ "reader"; "editor" ]; "article", article "story" ];
  store (Notes.Performer (ok (Notes.entity artist)))
    [ "name", `String "Guest"; "about", `String "private"; "article", article "profile";
      "albums", `List [ `Assoc [ "title", `String "Example"; "year", `Int 2026 ] ] ];
  let card = read ~whole:false in
  Alcotest.(check string) "all requested records arrived" "ready" (member "state" card |> to_string);
  let by = member "made_by" card in
  Alcotest.(check (list string)) "contributors in source order" [ "reader"; "editor" ]
    (member "people" by |> index 0 |> member "parts" |> to_list |> List.map to_string);
  Alcotest.(check (list string)) "both sources for a single person"
    [ "https://musicbrainz.org/isrc/ZZABC2600001"; "https://musicbrainz.org/work/" ^ work ]
    (member "sources" by |> to_list |> List.map to_string);
  Alcotest.(check string) "the work has attribution" "https://example.org/story"
    (member "song_article" card |> member "source" |> to_string);
  let short = member "performer" card in
  Alcotest.(check bool) "no second article or private profile" true
    (member "article" short = `Null && member "about" short = `Null);
  let full = read ~whole:true |> member "performer" in
  Alcotest.(check string) "whole card includes the performer's article" "profile"
    (member "article" full |> member "title" |> to_string);
  Alcotest.(check int) "album year" 2026
    (member "albums" full |> index 0 |> member "year" |> to_int))
