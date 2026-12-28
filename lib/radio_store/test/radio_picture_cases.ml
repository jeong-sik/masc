module Notes = Radio_store.Notes
module Pictures = Radio_web.Pictures
module Reply = Radio_web.Reply
module Server = Radio_web.Server

let ok = Radio_desk_fixture.ok
let require = Radio_desk_fixture.require
let with_notes = Radio_card_cases.with_notes

let video = "testvideo01"
let address = Notes.Cover video
let url = ok (Notes.cover_url video)
let png = "\x89PNG\r\n\x1a\n"
let image url bytes = require "recognised signature" (ok (Notes.image ~url bytes))

let playlist ~directory db = with_notes directory (fun shelf ->
  let module Listener = Radio_web.Listener in
  let module Json = Yojson.Safe.Util in
  let now () = 1000. in
  let services = Radio_search.Services.create
      ~send:(fun _ -> Alcotest.fail "unexpected catalogue request") ~yt_dlp:None ~now
      ~apple:(fun () -> None) ~spotify:(fun () -> None) in
  let station : Listener.station =
    { records = db; services; config = (fun () -> Radio_aircheck_cases.station);
      outputs = (fun () -> []); wake = (fun () -> Alcotest.fail "playlist wrote to the station");
      now; warn = (fun reason -> Alcotest.fail reason) } in
  let id, _ = Radio_card_cases.add db 1 in
  Radio_card_cases.broadcast db id ~sequence:1 ~at:100.;
  Eio_mock.Backend.run_full (fun env -> Eio.Switch.run (fun connection ->
    let path = ["playlist"] in
    let request notes =
      let listener = Listener.create ?notes ~mono:env#mono_clock station (Radio_web.Live.create ()) in
      match Listener.page listener path with
      | Server.Shown get ->
        let reply = get { Server.path; query = (fun _ -> None); client = "listener"; range = None; connection } in
        Alcotest.(check int) "playlist available" 200 reply.status;
        (match reply.body with
         | Reply.Whole bytes -> Yojson.Safe.from_string bytes |> Json.member "items" |> Json.to_list
         | Pieces _ | Stream _ -> Alcotest.fail "expected a JSON page")
      | Nothing | Followed _ | Changed _ -> Alcotest.fail "expected a playlist" in
    let read () =
      let items = request None in
      Alcotest.(check bool) "an empty shelf cannot change the broadcast" true
        (List.equal Yojson.Safe.equal items (request (Some shelf)));
      items in
    let check_link expected =
      let row = match read () with
        | [row] -> row
        | [] | _ :: _ :: _ -> Alcotest.fail "expected one aired song" in
      Alcotest.(check string) "original artist" "Guest" (Json.member "performer" row |> Json.to_string);
      Alcotest.(check string) "original title" "Example 1" (Json.member "title" row |> Json.to_string);
      Alcotest.(check bool) "can follow the catalogue link" expected (Json.member "track" row <> `Null) in
    check_link true;
    let change sql = Radio_card_cases.change db sql [] in
    change "UPDATE tracks SET title='Another recording' WHERE id='apple:1'";
    check_link false;
    change "UPDATE tracks SET title='Example 1',artist='Other' WHERE id='apple:1'";
    check_link false;
    change "DELETE FROM tracks WHERE id='apple:1'";
    check_link false;
    change "INSERT INTO segments(id,kind,status,title,duration,created_at,started_at,ends_at,start_seq) \
            VALUES ('intro','voice','finished','Station title',30,0,950,980,2)";
    change "INSERT INTO interludes(segment_id,music_at) VALUES ('intro',957)";
    match read () with
    | [first; _] ->
      Alcotest.(check bool) "station original" true (Json.member "station_original" first |> Json.to_bool);
      Alcotest.(check string) "station title" "Station title" (Json.member "title" first |> Json.to_string);
      Alcotest.(check bool) "no borrowed performer" true (Json.member "performer" first = `Null)
    | [] | [_] | _ :: _ :: _ :: _ -> Alcotest.fail "expected both broadcasts")))

let current_story ~directory ~file ~change_file db = with_notes directory (fun shelf ->
  let module Listener = Radio_web.Listener in
  let module Config = Radio_station.Config in
  let module Json = Yojson.Safe.Util in
  let module Db = Addon_database in
  let change = Radio_card_cases.change db in
  let song = Radio_aircheck_cases.id 1 and spoken = Radio_aircheck_cases.id 2 in
  let programme = Radio_aircheck_cases.id 3 in
  change "INSERT INTO tracks(id,source,artist,title,seconds,added_at) \
          VALUES(?,'youtube','Guest','Opening',120,0)" [ Db.text video ];
  change "INSERT INTO segments(id,kind,status,speaker,speaker_name,text,audio_file,duration,programme_key, \
                               created_at,started_at,ends_at,start_seq) \
          VALUES (?,'voice','finished','host','Presenter','Introduction','clip',5,?,100,120,125,1)"
    [ Db.text spoken; Db.text programme ];
  change "INSERT INTO segments(id,kind,status,track_id,duration,created_at,started_at,start_seq) \
          VALUES(?,'track','finished',?,120,0,140,2)" [ Db.text song; Db.text video ];
  change "INSERT INTO track_air_credits(segment_id,artist,title) VALUES (?,'Guest','Opening')" [ Db.text song ];
  change "INSERT INTO track_intros(track_segment_id,intro_segment_id) VALUES (?,?)"
    [ Db.text song; Db.text spoken ];
  let picture = image url png in
  ok (Notes.keep ~picture shelf address (`String picture.key) ~at:10.);
  let initial = Radio_aircheck_cases.station in
  let config = ref initial in
  let close (channel : Config.channel) =
    { channel with air = { channel.air with ch_enabled = false } } in
  let services = Radio_search.Services.create
      ~send:(fun _ -> Alcotest.fail "unexpected external request") ~yt_dlp:None ~now:(fun () -> 300.)
      ~apple:(fun () -> None) ~spotify:(fun () -> None) in
  Eio_mock.Backend.run_full (fun env -> Eio.Switch.run (fun connection ->
    let path = [ "notes"; song ] in
    let request ~opened after =
      let first = ref true in
      let now () =
        if !first then (first := false; opened)
        else after () in
      let station : Listener.station =
        { records = db; services; config = (fun () -> !config); outputs = (fun () -> []);
          wake = (fun () -> Alcotest.fail "notes wrote to the station");
          now; warn = (fun reason -> Alcotest.fail reason) } in
      let listener = Listener.create ~notes:shelf ~mono:env#mono_clock station (Radio_web.Live.create ()) in
      match Listener.page listener path with
      | Server.Shown get ->
        get { Server.path; query = (fun _ -> None); client = "listener"; range = None; connection }
      | Nothing | Followed _ | Changed _ -> Alcotest.fail "expected the listener's notes page" in
    let page after =
      let reply = request ~opened:300. after in
      Alcotest.(check int) "the song is still available" 200 reply.status;
      match reply.body with
      | Reply.Whole bytes -> Yojson.Safe.from_string bytes
      | Pieces _ | Stream _ -> Alcotest.fail "expected a JSON page" in
    let before = page (fun () -> 300.) in
    Alcotest.(check string) "original words" "Introduction"
      (before |> Json.member "story" |> Json.member "text" |> Json.to_string);
    let cover = Json.member "cover" before |> Json.to_string in
    Alcotest.(check string) "linked to the stored picture" (ok (Pictures.path picture.key)) cover;
    let after = page (fun () ->
      change_file file "UPDATE segments SET text=NULL WHERE kind='voice'"; 301.) in
    Alcotest.(check bool) "retracted while reading the picture" true (Json.member "story" after = `Null);
    Alcotest.(check string) "same cover" cover (Json.member "cover" after |> Json.to_string);
    let replaced = page (fun () ->
      change_file file "UPDATE tracks SET title='Replacement'"; 302.) in
    Alcotest.(check string) "broadcast name" "Opening" (Json.member "title" replaced |> Json.to_string);
    Alcotest.(check bool) "no borrowed picture" true (Json.member "cover" replaced = `Null);
    let expired = 8. *. 86400. in
    let hidden label opened after =
      Alcotest.(check int) label 404 (request ~opened after).status in
    hidden "retention ends" 300. (fun () -> expired);
    hidden "a clock reversal cannot reopen an expired page" expired (fun () -> 300.);
    hidden "channel closed during the lookup" 300. (fun () ->
      config := { initial with channels = List.map close initial.channels }; 303.))))

let answer notes key ~now =
  let entry = ok (Notes.read notes ~now (fun read -> read key)) in
  Option.map (fun (row : Notes.entry) -> row.body) entry

let rollback ~change_file ~state ~file:_ =
  let picture = image url png in
  let keep notes =
    Notes.keep ~picture notes address (`String picture.key) ~at:10. in
  with_notes state (fun notes ->
    ok (Notes.keep notes address `Null ~at:0.);
    change_file (Filename.concat state "song-notes.sqlite3")
      "CREATE TRIGGER refuse_answer BEFORE INSERT ON answers \
       BEGIN SELECT RAISE(ABORT,'cannot write this answer'); END";
    Alcotest.(check bool) "the second write failed" true (Result.is_error (keep notes)));
  with_notes state (fun notes ->
    Alcotest.(check bool) "the previous answer survived reopening" true
      (answer notes address ~now:20. = Some `Null);
    Alcotest.(check bool) "the first write rolled back too" true
      (Option.is_none (ok (Notes.picture notes ~now:20. picture.key))))

let associations ~state ~file:_ = with_notes state (fun notes ->
  let picture = image "https://example.org/portrait" "GIF89a" in
  let invalid key body =
    Alcotest.(check bool) "the reference cannot name this picture" true
      (Result.is_error (Notes.keep ~picture notes key body ~at:10.));
    Alcotest.(check bool) "no answer" true (Option.is_none (answer notes key ~now:11.));
    Alcotest.(check bool) "no picture" true (Option.is_none (ok (Notes.picture notes ~now:11. picture.key))) in
  let performer = Notes.Performer (ok (Notes.entity "11111111-1111-1111-1111-111111111111")) in
  let portrait key = `Assoc ["about", `Assoc ["photo", `Assoc ["key", `String key]]] in
  invalid address (`String picture.key);
  invalid performer (portrait (image url png).key);
  ok (Notes.keep ~picture notes performer (portrait picture.key) ~at:10.);
  let kept, _ = require "a matching portrait" (ok (Notes.picture notes ~now:11. picture.key)) in
  Alcotest.(check string) "portrait media type" "image/gif" kept.mime;
  Alcotest.(check bool) "the matching answer" true
    (answer notes performer ~now:11. = Some (portrait picture.key)))

let page ~change_file ~state ~file:_ = with_notes state (fun notes ->
  let full = png ^ String.make (Notes.max_picture_bytes - String.length png) '\x00' in
  let picture = image url full in
  Alcotest.(check bool) "over the byte limit" true
    (Option.is_none (ok (Notes.image ~url (full ^ "x"))));
  ok (Notes.keep ~picture notes address (`String picture.key) ~at:100.);
  Eio_mock.Backend.run_full (fun env -> Eio.Switch.run (fun connection ->
    let clock = ref (100., 100.) and warnings = ref [] in
    let now () =
      let opened, completed = !clock in
      clock := (completed, completed);
      opened in
    let service = Pictures.create ~mono:env#mono_clock ~now
        ~warn:(fun reason -> warnings := reason :: !warnings) (Some notes) in
    let path = ["notes"; "pictures"; picture.key] in
    let read ?completed opened =
      clock := (opened, Option.value ~default:opened completed);
      match Pictures.page service path with
      | Server.Shown get ->
        get { Server.path; query = (fun _ -> None); client = "listener"; range = None; connection }
      | Nothing | Followed _ | Changed _ -> Alcotest.fail "expected a page for the picture" in
    let fresh = read 101. in
    Alcotest.(check int) "the full byte limit is accepted" 200 fresh.status;
    Alcotest.(check string) "one day at most" "public, max-age=86400"
      (List.assoc "Cache-Control" fresh.headers);
    Alcotest.(check string) "type of the bytes" "image/png" (List.assoc "Content-Type" fresh.headers);
    (match fresh.body with
     | Reply.Whole bytes -> Alcotest.(check bool) "all bytes" true (String.equal bytes full)
     | Pieces _ | Stream _ -> Alcotest.fail "missing picture bytes");
    let expires = 100. +. Notes.lifetime in
    Alcotest.(check string) "never cache past the answer" "public, max-age=1"
      (List.assoc "Cache-Control" (read (expires -. 1.5)).headers);
    let late = read ~completed:expires (expires -. 1.) in
    Alcotest.(check int) "expired during the read" 404 late.status;
    Alcotest.(check bool) "no picture cache on a miss" false
      (List.mem_assoc "Cache-Control" late.headers);
    let slow = read ~completed:(expires -. 1.5) (expires -. 80.) in
    Alcotest.(check int) "still available after a slow read" 200 slow.status;
    Alcotest.(check string) "cache only the whole seconds left at completion" "public, max-age=1"
      (List.assoc "Cache-Control" slow.headers);
    let earlier = read ~completed:(expires -. 20.) (expires -. 0.5) in
    Alcotest.(check int) "still available after a clock reversal" 200 earlier.status;
    Alcotest.(check string) "clock reversal cannot extend the answer" "public, max-age=0"
      (List.assoc "Cache-Control" earlier.headers);
    Alcotest.(check int) "unavailable at expiry without sweeping" 404 (read expires).status;
    Alcotest.(check bool) "answer expires with its picture" true (Option.is_none (answer notes address ~now:expires));
    Alcotest.(check int) "missing is not a storage failure" 0 (List.length !warnings);
    change_file (Filename.concat state "song-notes.sqlite3") "UPDATE pictures SET kind='image/gif'";
    Alcotest.(check int) "never serve bytes under the wrong type" 500 (read 101.).status;
    Alcotest.(check int) "the station hears why" 1 (List.length !warnings))))
