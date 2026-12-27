(* An opening spot is on air. The broadcaster normally writes that row.
   The plan, catalogue, invitations and receipts go through the station. *)
module Clock = Radio_store.Clock
module Command = Radio_store.Command
module Copy = Radio_store.Copy
module Curation = Radio_store.Curation
module Database = Radio_store.Database
module Plan = Radio_store.Reserve_plan
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let require why = function Some value -> value | None -> Alcotest.fail why
let write db act = ok (Database.transaction db act)
let now = 120.
let command db act = Command.in_one_piece db ~now:(fun () -> now) (fun writer ~now:_ -> act writer)

let accepted = function
  | Ok value -> value
  | Error (Command.Refused { code; reason }) -> Alcotest.failf "%s: %s" code reason
  | Error (Command.Failed detail) -> Alcotest.fail detail

let refused expected = function
  | Error (Command.Refused { code; _ }) -> Alcotest.(check string) "refusal" expected code
  | Error (Command.Failed detail) -> Alcotest.fail detail
  | Ok _ -> Alcotest.failf "expected %s" expected

let publish_plan ?(curator = "sol") home =
  let path = Filename.concat home "music-reserve.json" in
  Out_channel.with_open_text path (fun channel ->
    Printf.fprintf channel
      {|{"version":1,"channels":["main"],"retry_seconds":15,"min_seconds":60,
         "introductions":["{artist} {title}"],"curator":%S}|} curator);
  require "the station has a plan" (ok (Plan.read ~home))

let station () = ok (Radio_station.Config.of_toml {|
[station]
timezone = "UTC"
prefer_auto_sources = false
[participants]
hosts = ["rin"]
newsroom = ["sol", "yun"]
[[channels]]
id = "main"
name = "Studio"
default_host = "rin"
|})

let start db =
  let changed = write db (fun writer ->
    Database.change writer
      "INSERT INTO segments(id,channel,kind,status,text,audio_file,duration,created_at,started_at,ends_at) \
       VALUES ('opening','main','spot','playing','Opening','opening',60,99,100,160)" []) in
  Alcotest.(check int) "one spot on air" 1 changed

let context db =
  let at = now and station = station () in
  let place = ok (Radio_store.Presenters.now db station (Radio_recipient_cases.main station) ~at) in
  let programme = ok (Radio_store.Presenters.key place) in
  let playing = ok (Radio_store.Piece.playing db ~channel:"main") in
  { Clock.station; place; programme; playing; at }

let no_links _ = Ok []
let inputs : Curation.inputs =
  { outputs = [ "desk-sol"; "desk-yun"; "mic-rin"; "script_review"; "script-rin" ];
    current = true; library = true; step = 1.; handoff = Some 160.; stage = false; listener = false;
    promised = false; busy = false; pickup = false; stocked = (fun () -> Ok false);
    held = (fun _ -> Ok false); links = no_links }

let next db =
  match ok (Signals.due db ~busy:[] ~early:false ~most:2 ~now) with
  | [ notice ] -> notice
  | notices -> Alcotest.failf "expected one notice, got %d" (List.length notices)

let deliver db (notice : Signal.kept) =
  Alcotest.(check bool) "the sender reserves the request" true
    (write db (fun writer -> Signals.claim writer notice));
  Alcotest.(check bool) "the desk receives it" true
    (write db (fun writer -> Signals.delivered writer notice.id ~receipt:"desk-receipt" ~at:now))

let view db ctx plan input viewer =
  ok (Curation.view db ctx ~plan input ~viewer ~returning:false)

let invite ~home db =
  start db;
  let plan = publish_plan home and ctx = context db in
  let ask input = write db (fun writer -> Curation.request writer ctx ~plan input) in
  let suspended = { inputs with library = false; stocked = (fun () ->
    Alcotest.fail "a suspended library cannot answer a stock check") } in
  List.iter (fun input -> Alcotest.(check bool) "leave the request line alone" false (ask input))
    [ { inputs with listener = true }; { inputs with promised = true };
      { inputs with stocked = (fun () -> Ok true) }; { inputs with current = false }; suspended ];
  let during_talk = { inputs with busy = true } in
  Alcotest.(check bool) "a private request can go to the curator" true (ask during_talk);
  Alcotest.(check bool) "another tick does not duplicate it" false (ask during_talk);
  let notice = next db in
  Alcotest.(check string) "private desk" "desk-sol" notice.binding;
  Radio_assignment_cases.decision "suspension also stops a queued request" Radio_store.Recipients.Retire
    (Curation.check db ctx notice ~plan suspended);
  Alcotest.(check bool) "no stale assignment to display" true
    (Option.is_none (view db ctx plan suspended (Member "sol")));
  Alcotest.(check bool) "the presenter is still talking" true
    (Option.is_none (view db ctx plan during_talk (Member "rin")));
  deliver db notice;
  notice.id

let reissue ~home first db =
  let plan = require "the plan survives a restart" (ok (Plan.read ~home)) and ctx = context db in
  let receipt viewer =
    let open Yojson.Safe.Util in
    require "missing assignment" (view db ctx plan inputs viewer) |> member "retained_request" in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the operator sees the receipt" first
    (receipt Operator |> member "delivery_id" |> to_string);
  Alcotest.(check bool) "the desk cannot reissue" true (receipt (Member "sol") = `Null);
  Alcotest.(check bool) "an unrelated member cannot see the assignment" true
    (Option.is_none (view db ctx plan inputs (Member "yun")));
  let retry mark_effect = command db (fun writer ->
    Curation.redispatch writer ctx ~plan inputs ~delivery_id:first ~mark_effect) in
  let response = accepted (retry ignore) in
  let second = next db in
  Alcotest.(check string) "the returned id names the new signal" second.id
    (response.response |> member "delivery_id" |> to_string);
  Alcotest.(check (option string)) "replaces the first delivery" (Some first)
    (Signal.text_in second.payload "replaces");
  let change_desk curator =
    let plan = publish_plan ~curator home in
    Alcotest.(check bool) "a new private delivery is due" true
      (write db (fun writer -> Curation.request writer ctx ~plan inputs));
    next db in
  let alternate = change_desk "yun" in
  Alcotest.(check string) "the intervening desk" "desk-yun" alternate.binding;
  let restored = change_desk "sol" in
  Alcotest.(check string) "restore the same reissue" second.id restored.id;
  Radio_assignment_cases.decision "the former desk cannot receive the restored request"
    Radio_store.Recipients.Retire (Curation.check db ctx alternate ~plan inputs);
  deliver db restored;
  refused "reserve_changed" (retry (fun () -> Alcotest.fail "the old receipt started a write"));
  Alcotest.(check string) "the latest receipt remains" second.id
    (receipt Operator |> member "delivery_id" |> to_string)

let register db id seconds =
  let place = ok (Track.place (ok (Track.of_string id))) in
  let song = ok (Tracks.song place
    { de_artist = "Fixture"; de_title = "Catalogue entry"; de_seconds = seconds;
      de_channel = None; de_tags = []; de_album = None; de_year = None; de_file = None; de_isrc = None }) in
  write db (fun writer -> Tracks.add writer song ~by:None ~at:100.)

let recommend ~home db =
  let _first = invite ~home db in
  let plan = require "plan" (ok (Plan.read ~home)) and ctx = context db in
  let seconds = 120 in
  let song = register db "fixture0001" seconds in
  let linked = register db "fixture0002" seconds in
  let unrelated = register db "fixture0003" seconds in
  let longer = register db "fixture0004" (seconds + 1) in
  let input = { inputs with busy = true; links = (fun _ ->
    Ok [ Track.to_string linked.id; Track.to_string longer.id ]) } in
  let assignment = require "the curator sees the request" (view db ctx plan input (Member "sol")) in
  let edition = Yojson.Safe.Util.(assignment |> member "edition" |> to_string) in
  let offer ?(input = input) actor body mark_effect = command db (fun writer ->
    Curation.offer writer ctx ~plan input ~actor ~edition ~track:song.id ~body ~mark_effect) in
  let no_write () = Alcotest.fail "a refusal or repeat attempted a write" in
  let note = "For the next interval" in
  refused "unauthorized_host" (offer "rin" note no_write);
  refused "reserve_changed" (offer ~input:{ input with library = false } "sol" note no_write);
  Alcotest.(check bool) "the presenter is not interrupted" false (accepted (offer "sol" note ignore)).wakes;
  Alcotest.(check bool) "the same submission is idempotent" false (accepted (offer "sol" note no_write)).wakes;
  refused "offer_exists" (offer "sol" "Different instructions" no_write);
  Alcotest.(check bool) "the presenter receives the offer when free" true
    (write db (fun writer -> Curation.request writer ctx ~plan inputs));
  let notice = next db in
  Alcotest.(check string) "private handoff" "mic-rin" notice.binding;
  Radio_assignment_cases.decision "the same presenter can receive it" Radio_store.Recipients.Deliver
    (Curation.check db ctx notice ~plan inputs);
  Radio_assignment_cases.decision "a listener's request takes priority" Radio_store.Recipients.Retire
    (Curation.check db ctx notice ~plan { inputs with listener = true });
  let origin ?prior track =
    Curation.origin db ctx ~current:true ~host:"rin" ~track ~links:no_links ~prior in
  Alcotest.(check bool) "metadata alone does not link recordings" true
    (Option.is_none (ok (origin unrelated)));
  Alcotest.(check bool) "an explicit link cannot change duration" true (Result.is_error (origin longer));
  let original = require "missing recommendation" (ok (origin song)) in
  let renamed = { song with about = { song.about with de_title = "Other entry" } } in
  Alcotest.(check bool) "a reused id with another title cannot take the credit" true
    (Result.is_error (origin renamed));
  let linked_credit = require "the stored link applies before any edit" (ok (origin linked)) in
  Alcotest.(check bool) "the link carries the original credit" true (linked_credit = original);
  let earlier = { original with deadline = original.deadline - 1 } in
  let revised = require "credit lost after an edit" (ok (origin ~prior:earlier linked)) in
  Alcotest.(check int) "the earlier deadline wins" earlier.deadline revised.deadline;
  Alcotest.(check (list (pair string string))) "one credit after an edit" [ edition, "sol" ]
    (List.map (fun (p : Copy.proposal) -> p.edition, p.curator) revised.proposals)
