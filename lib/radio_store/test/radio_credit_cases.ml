module Catalogue = Radio_search.Musicbrainz
module Notes = Radio_store.Notes
module Services = Radio_search.Services

let require = Radio_desk_fixture.require
let artist_id = "11111111-1111-1111-1111-111111111111"
let work_id = "22222222-2222-2222-2222-222222222222"
let other_id = "33333333-3333-3333-3333-333333333333"

let read = function
  | Ok value -> value
  | Error (Radio_search.Unanswered why | Radio_search.Malformed why) -> Alcotest.fail why

let with_catalogue respond run =
  Eio_mock.Backend.run_full (fun env ->
    let send (request : Services.request) =
      let uri = Uri.of_string request.url in
      let body = Yojson.Safe.to_string (respond uri) in
      Ok { Services.status = 200; body } in
    run (Catalogue.create ~mono:env#mono_clock ~send))

let credits ~state:_ ~file:_ =
  let code = "ZZABC2600001" in
  let recording = require "recording" (Radio_recording.isrc_of_string code) in
  let id value = `Assoc ["id", `String value] in
  let edition artist work =
    `Assoc ["artist-credit", `List [`Assoc ["artist", id artist]];
            "relations", `List [`Assoc ["work", id work];
                                `Assoc ["type", `String "producer";
                                        "artist", `Assoc ["name", `String "A"]]]] in
  let lookup returned copies =
    let respond uri =
      Alcotest.(check string) "recording path" ("/ws/2/isrc/" ^ code) (Uri.path uri);
      `Assoc ["isrc", `String returned; "recordings", `List copies] in
    with_catalogue respond (fun client -> Catalogue.recording client recording) in
  let first = edition artist_id work_id in
  let agreed = read (lookup code [first; first]) in
  let check field expected id =
    Alcotest.(check (option string)) field expected (Option.map Notes.name id) in
  check "same first artist" (Some artist_id) agreed.artist;
  check "same work" (Some work_id) agreed.work;
  let two_works = read (lookup code [first; edition artist_id other_id]) in
  check "the artist is still known" (Some artist_id) two_works.artist;
  check "do not pick one work" None two_works.work;
  let ambiguous = read (lookup code [first; edition other_id work_id]) in
  check "do not pick one artist" None ambiguous.artist;
  check "no work without an artist" None ambiguous.work;
  Alcotest.(check (list (pair string (list string)))) "no conflicting credits" [] ambiguous.credits;
  match lookup "ZZABC2600002" [first] with
  | Error (Radio_search.Malformed _) -> ()
  | Error (Radio_search.Unanswered _) | Ok _ -> Alcotest.fail "different recording"

let albums ~state:_ ~file:_ =
  let artist = Radio_desk_fixture.ok (Notes.entity artist_id) in
  let album id name date =
    `Assoc ["id", `String id; "title", `String name; "primary-type", `String "Album";
            "first-release-date", `String date] in
  let later = album work_id "Later" "2022-03" and earlier = album other_id "Earlier" "2020" in
  let page total offset row =
    `Assoc ["release-group-count", `Int total; "release-group-offset", `Int offset;
            "release-groups", `List [row]] in
  let lookup second =
    let respond uri =
      match Uri.path uri, Uri.get_query_param uri "offset" with
      | path, None when String.equal path ("/ws/2/artist/" ^ artist_id) ->
        `Assoc ["id", `String artist_id; "name", `String "A"]
      | "/ws/2/release-group", Some "0" -> page 2 0 later
      | "/ws/2/release-group", Some "1" -> second
      | _ -> Alcotest.fail "unexpected page" in
    with_catalogue respond (fun client ->
      let profile = require "artist" (read (Catalogue.artist client artist)) in
      Alcotest.(check string) "an incomplete catalogue does not remove the artist" "A" profile.name;
      List.map (fun (album : Catalogue.album) -> album.title) profile.albums) in
  let check = Alcotest.(check (list string)) in
  check "chronological across pages" ["Earlier"; "Later"] (lookup (page 2 1 earlier));
  check "same identifier on two pages" [] (lookup (page 2 1 later));
  check "changed total" [] (lookup (page 3 1 earlier));
  check "unexpected offset" [] (lookup (page 2 0 earlier))
