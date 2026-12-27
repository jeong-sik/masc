module Config = Radio_station.Config
module Database = Radio_store.Database
module Presenters = Radio_store.Presenters
module Relief = Radio_store.Relief
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals
module Standby = Radio_store.Standby

open Result.Syntax

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let write db act = ok (Database.transaction db act)

let settings = {|
[station]
timezone = "UTC"
standby_failover_seconds = 90
standby_offer_timeout_seconds = 120

[participants]
hosts = ["rin", "desk"]
standby_hosts = ["lee", "park"]
panelists = ["yun"]

[[channels]]
id = "main"
name = "Main"
shows = [{ start_hour = 0, end_hour = 1, title = "First", host = "rin" }]

[[channels]]
id = "side"
name = "Side"
default_host = "desk"
|}

let since = 3300.
let invitation_at = 3500.
let shift_end = 3600.

let invite at writing =
  let* station = Config.of_toml settings in
  let channel = List.find_opt (fun (ch : Config.channel) -> ch.id = "main") station.channels in
  let* channel = Option.to_result ~none:"no main channel" channel in
  let* place = Presenters.now (Database.reading writing) station channel ~at in
  let outputs = [ Signal.cue; "mic-park"; "panel-yun" ] in
  Relief.invite writing station place ~since ~at ~busy:[ "desk" ] ~outputs ~returns:(fun _ -> None)

let pending db at = ok (Standby.awaited db ~channel:"main" ~now:at ())
let due db at = ok (Signals.due db ~busy:[] ~early:false ~most:2 ~now:at)

let only label = function
  | [ item ] -> item
  | [] | _ :: _ :: _ -> Alcotest.fail label

let only_offer db at ~who ~binding =
  let offer = only "expected one invitation" (pending db at) in
  let notice = only "expected one delivery" (due db at) in
  Alcotest.(check string) "available substitute" who offer.relief;
  Alcotest.(check (float 0.)) "cannot extend past the programme" shift_end offer.expires_at;
  Alcotest.(check string) "the substitute's line" binding notice.binding;
  Alcotest.(check (option string)) "the same invitation" (Some offer.id)
    (Signal.text_in notice.payload "offer_id");
  offer.id, notice

let reserve db =
  let other = write db (fun writing ->
    Standby.offer writing ~channel:"side" ~slot_start:0 ~primary:"desk" ~relief:"lee"
      ~programme:None ~expires_at:shift_end ~at:(invitation_at -. 1.)) in
  let rollback = Database.transaction db (fun writing ->
    let* wakes = invite invitation_at writing in
    if wakes then Error "cancel before commit" else Ok ()) in
  Alcotest.(check (result unit string)) "cancelled reservation" (Error "cancel before commit") rollback;
  Alcotest.(check bool) "no invitation or signal survived" true
    (pending db invitation_at = [] && due db invitation_at = []);
  Alcotest.(check bool) "the invitation wakes the sender" true (write db (invite invitation_at));
  let id, _ = only_offer db invitation_at ~who:"park" ~binding:"mic-park" in
  other.id, id

let after_restart (other, id) db =
  let now = invitation_at +. 1. in
  Alcotest.(check bool) "no second invitation while one is open" false (write db (invite now));
  let reopened, notice = only_offer db now ~who:"park" ~binding:"mic-park" in
  Alcotest.(check string) "same offer after reopening" id reopened;
  Alcotest.(check bool) "claim" true (write db (fun writing -> Signals.claim writing notice));
  Alcotest.(check bool) "receipt" true
    (write db (fun writing -> Signals.delivered writing notice.id ~receipt:"received" ~at:now));
  Alcotest.(check bool) "decline" true
    (write db (fun writing -> Standby.settle writing id (Standby.Passed "on a call") ~at:now));
  let next = now +. 1. in
  Alcotest.(check bool) "ask the panel after a decline" true (write db (invite next));
  let replacement, _ = only_offer db next ~who:"yun" ~binding:"panel-yun" in
  Alcotest.(check bool) "the decline remains a separate offer" false (String.equal id replacement);
  let elsewhere = ok (Standby.awaited db ~channel:"side" ~now:next ()) in
  Alcotest.(check (list string)) "the other channel keeps its invitation" [ other ]
    (List.map (fun (offer : Standby.kept) -> offer.id) elsewhere)
