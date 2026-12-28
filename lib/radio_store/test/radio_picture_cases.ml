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
