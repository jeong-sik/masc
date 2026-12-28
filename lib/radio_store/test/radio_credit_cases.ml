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

module Wiki = Radio_search.Wikipedia
module Json = Yojson.Safe.Util

let profile () =
  let artist = Radio_desk_fixture.ok (Notes.entity artist_id) in
  let respond uri =
    match Uri.path uri with
    | path when String.equal path ("/ws/2/artist/" ^ artist_id) ->
      let link = `Assoc [ "type", `String "wikidata"; "ended", `Bool false;
                          "url", `Assoc [ "resource", `String "https://www.wikidata.org/wiki/Q1" ] ] in
      `Assoc [ "id", `String artist_id; "name", `String "A"; "relations", `List [ link ] ]
    | "/ws/2/release-group" ->
      `Assoc [ "release-group-count", `Int 0; "release-group-offset", `Int 0; "release-groups", `List [] ]
    | _ -> Alcotest.fail "unexpected catalogue request" in
  with_catalogue respond (fun client -> require "linked artist" (read (Catalogue.artist client artist)))

let biography ~intro ~korean ~english ~photo ~illustrate artist =
  let reply json = Ok { Services.status = 200; body = Yojson.Safe.to_string json } in
  let page fields = reply (`Assoc [ "query", `Assoc [ "pages", `List [ `Assoc fields ] ] ]) in
  let text lang body extra =
    page ([ "title", `String lang; "fullurl", `String ("https://" ^ lang ^ ".wikipedia.org/wiki/A");
            "extract", `String body ] @ extra) in
  let send (request : Services.request) =
    let uri = Uri.of_string request.url in
    let query = Uri.get_query_param uri in
    match Uri.host uri, query "prop" with
    | Some "www.wikidata.org", None ->
      Alcotest.(check (option string)) "only the linked item" (Some "Q1") (query "ids");
      let link title = `Assoc [ "title", `String title ] in
      let languages = `Assoc [ "kowiki", link "A"; "enwiki", link "B" ] in
      reply (`Assoc [ "entities", `Assoc [ "Q1", `Assoc [ "sitelinks", languages ] ] ])
    | Some "ko.wikipedia.org", Some "extracts|pageimages|info" ->
      text "ko" intro [ "pageimage", `String "Photo.png" ]
    | Some "ko.wikipedia.org", Some "imageinfo" -> page [ "imageinfo", `List [ photo ] ]
    | Some "ko.wikipedia.org", Some "extracts|info" -> text "ko" korean []
    | Some "en.wikipedia.org", Some "extracts|info" -> text "en" english []
    | _ -> Alcotest.fail "unexpected article request" in
  read (Wiki.artist ~send ~language:"ko-KR" ~illustrate artist)

let text_field key item = Json.member key item |> Json.to_string
let no_picture _ = Alcotest.fail "a picture without reusable credits must not be requested"

let article ~state:_ ~file:_ =
  let artist = profile () in
  let letters count = String.concat "" (List.init count (fun _ -> "글")) in
  let notes korean english = biography ~intro:(letters 421) ~korean ~english ~photo:(`Assoc [])
      ~illustrate:no_picture artist in
  let tied = notes "가나다라" "four" in
  Alcotest.(check string) "local language wins a tie" "ko" (Json.member "article" tied |> text_field "language");
  let longer = notes "가나다라" "longer" in
  Alcotest.(check string) "count characters, not bytes" "en" (Json.member "article" longer |> text_field "language");
  let section n size = Printf.sprintf "== %d ==\n%s" n (letters size) in
  let body = String.concat "\n" [ section 1 1201; section 2 1200; section 3 1200; section 4 1200;
                                 section 5 1200; section 6 1000; section 7 1 ] in
  let result = notes body "short" in
  Alcotest.(check string) "the ellipsis also occupies a character" (letters 419 ^ "…")
    (Json.member "about" result |> text_field "text");
  let story = Json.member "article" result in
  Alcotest.(check string) "source of the chosen edition" "https://ko.wikipedia.org/wiki/A" (text_field "source" story);
  let kept = Json.member "sections" story |> Json.to_list in
  Alcotest.(check (list string)) "exactly 7000 characters"
    [ letters 1199 ^ "…"; letters 1200; letters 1200; letters 1200; letters 1200; letters 1000 ]
    (List.map (text_field "text") kept);
  Alcotest.(check (list bool)) "only the first paragraph was shortened" [false; true; true; true; true; true]
    (List.map (fun item -> Json.member "whole" item |> Json.to_bool) kept);
  Alcotest.(check (list string)) "name the omitted section" ["7"]
    (Json.member "left_out" story |> Json.to_list |> List.map Json.to_string)

let photograph ~state:_ ~file:_ =
  let artist = profile () in
  let url = "https://upload.wikimedia.org/thumb/Photo.png" in
  let source = "https://commons.wikimedia.org/wiki/File:Photo.png" in
  let value content = `Assoc ["value", content] in
  let author = "Artist", value (`String "<b>Pat</b>") in
  let licence = "LicenseShortName", value (`String "CC BY") in
  let picture illustrate thumbnail fields =
    let photo = `Assoc ["thumburl", `String thumbnail; "descriptionurl", `String source; "extmetadata", `Assoc fields] in
    biography ~intro:"Summary" ~korean:"Notes" ~english:"More" ~photo ~illustrate artist
    |> Json.member "about" |> Json.member "photo" in
  let refused thumbnail fields =
    Alcotest.(check bool) "omit the uncredited picture" true (picture no_picture thumbnail fields = `Null) in
  refused url [author];
  refused url [licence];
  refused url [author; licence; "NonFree", value (`Bool true)];
  refused "https://example.org/thumb/Photo.png" [author; licence];
  let key = Radio_aircheck_cases.id 9 in
  let illustrate thumb =
    Alcotest.(check string) "only the credited thumbnail" url (Wiki.url thumb);
    Ok (Some key) in
  let saved = picture illustrate url [author; licence] in
  Alcotest.(check string) "local key" key (text_field "key" saved);
  Alcotest.(check string) "source page" source (text_field "source" saved);
  Alcotest.(check string) "author without markup and terms" "Pat · CC BY" (text_field "credit" saved)
