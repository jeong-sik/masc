module Cards = Radio_store.Cards
module Db = Addon_database
module Fields = Radio_store.Fields
module Notes = Radio_store.Notes
module Page = Radio_store.Song_page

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

let broadcast db id ~sequence ~at =
  change db
    "INSERT INTO segments(id,kind,status,track_id,duration,created_at,started_at,start_seq) \
     VALUES(?1,'track','finished',?1,120,0,?2,?3)"
    [ Db.text id; Db.real at; Db.number sequence ];
  change db
    "INSERT INTO track_air_credits(segment_id,artist,title) SELECT id,artist,title FROM tracks WHERE id=?"
    [ Db.text id ]

let recent ~directory db = with_notes directory (fun notes ->
  let artist = "11111111-1111-1111-1111-111111111111" in
  let profile = Notes.Performer (ok (Notes.entity artist)) in
  ok (Notes.keep notes profile `Null ~at:0.);
  let contributor = `Assoc [ "name", `String "Guest"; "parts", `List [ `String "reader" ] ] in
  let start n at =
    let id, key = add db n in
    let answer = `Assoc [ "artist", `String artist; "work", `Null; "people", `List [ contributor ] ] in
    ok (Notes.keep notes key answer ~at:0.);
    broadcast db id ~sequence:n ~at in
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

let page db segment ~now =
  ok (Page.read db ~enabled:(String.equal "main") ~now segment)

let programme db =
  let id, _ = add db 1 in
  change db
    "INSERT INTO segments(id,kind,status,speaker,speaker_name,text,audio_file,duration,programme_key, \
                          created_at,started_at,ends_at,start_seq) \
     VALUES ('intro','voice','finished','host','Presenter','Introduction','clip',5,'morning',100,120,125,1)" [];
  (* The clock went back between the introduction and the recording. *)
  broadcast db id ~sequence:2 ~at:110.;
  change db "INSERT INTO track_intros(track_segment_id,intro_segment_id) VALUES (?,'intro')" [ Db.text id ];
  id

let story db id ~now =
  let aired = require "the track was broadcast" (page db id ~now) in
  Option.map (fun (intro : Page.introduction) -> intro.speaker, intro.words) aired.introduction

let page_after_clock_change db =
  let id = programme db in
  let read now = (require "the page opens" (page db id ~now)).broadcast.name in
  Alcotest.(check string) "before clock change" "Example 1" (read 300.);
  Alcotest.(check string) "a positive start sequence survives clock reversal" "Example 1" (read 90.);
  let week = 7. *. 86400. in
  Alcotest.(check string) "last instant of the replay window" "Example 1" (read (110. +. week));
  Alcotest.(check bool) "the page still expires" true
    (Option.is_none (page db id ~now:(111. +. week)))

let introduction_after_clock_change db =
  let id = programme db in
  let check = Alcotest.(check (option (pair (option string) string))) in
  let shown = Some (Some "Presenter", "Introduction") in
  check "finished" shown (story db id ~now:300.);
  check "still finished after clock reversal" shown (story db id ~now:115.)

let introduction_filter db =
  let id = programme db in
  let check label expected =
    Alcotest.(check bool) label expected (Option.is_some (story db id ~now:300.)) in
  check "the attached introduction" true;
  change db "UPDATE segments SET ends_at=124 WHERE id='intro'" [];
  check "cut one second short" false;
  change db "UPDATE segments SET ends_at=125,channel='other' WHERE id='intro'" [];
  check "a different channel" false;
  change db "UPDATE segments SET channel='main',start_seq=3 WHERE id='intro'" [];
  check "a later voice" false;
  change db "UPDATE segments SET start_seq=1 WHERE id='intro'" [];
  check "the original channel and order" true;
  change db "INSERT INTO newsroom_host_reads(segment_id,shift_id) VALUES ('intro','morning')" [];
  check "the presenter read the news" false;
  Alcotest.(check bool) "a disabled channel has no page" true
    (Option.is_none (ok (Page.read db ~enabled:(Fun.const false) ~now:300. id)))

let original_credits db =
  let start n at =
    let id, _ = add db n in
    broadcast db id ~sequence:n ~at in
  List.iteri (fun index -> start (index + 1)) [100.; 200.; 300.; 400.; 600.; 500.; 700.; 800.; 900.];
  change db "UPDATE segments SET channel='other' WHERE id='apple:7'" [];
  change db "UPDATE segments SET status='skipped' WHERE id='apple:8'" [];
  let read () = require "a retained start" (page db "apple:9" ~now:1000.) in
  let latest () =
    match ok (Radio_store.History.playlist db ~channel:"main" ~now:1000. ~before:None ~most:1) with
    | [song] -> song
    | [] | _ :: _ :: _ -> Alcotest.fail "expected the latest broadcast in the playlist" in
  let check_link label expected =
    let played = latest () in
    let credit = require "stored credit" played.credit in
    Alcotest.(check (pair string string)) "playlist credit" ("Guest", "Example 9")
      (credit.performer, credit.title);
    Alcotest.(check bool) label expected (Option.is_some played.recording) in
  Alcotest.(check bool) "the original recording is available" true
    (Option.is_some (read ()).broadcast.current);
  check_link "the music link matches the broadcast" true;
  change db "UPDATE tracks SET artist='Other' WHERE id='apple:9'" [];
  check_link "same title, different artist" false;
  change db "UPDATE tracks SET title='New title',artist='Guest' WHERE id='apple:9'" [];
  check_link "same artist, different title" false;
  Alcotest.(check bool) "no artwork from another recording" true
    (Option.is_none (read ()).broadcast.current);
  change db "DELETE FROM tracks WHERE id='apple:9'" [];
  check_link "a deleted recording leaves the start without a link" false;
  change db "DELETE FROM tracks WHERE id='apple:6'" [];
  let heard = read () in
  Alcotest.(check (pair string string)) "original credits" ("Guest", "Example 9")
    (heard.broadcast.performer, heard.broadcast.name);
  Alcotest.(check int) "all earlier plays by this artist in this channel" 6 heard.count;
  Alcotest.(check (list string)) "the latest five in start order"
    ["Example 6"; "Example 5"; "Example 4"; "Example 3"; "Example 2"]
    (List.map (fun (play : Page.play) -> play.title) heard.recent);
  change db
    "INSERT INTO segments(id,kind,status,title,duration,created_at,started_at,ends_at,start_seq) \
     VALUES ('intro','voice','finished','Station title',30,0,950,980,10)" [];
  change db "INSERT INTO interludes(segment_id,music_at) VALUES ('intro',957)" [];
  let original = latest () in
  Alcotest.(check bool) "station original" true original.original;
  Alcotest.(check (option string)) "the station supplies the title" (Some "Station title")
    original.piece.title;
  Alcotest.(check bool) "no borrowed catalogue credit" true
    (Option.is_none original.credit && Option.is_none original.recording);
  Alcotest.(check (float 0.)) "original starts after its introduction" 957. original.started;
  Alcotest.(check (float 0.)) "only the music counts" 23. original.duration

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
