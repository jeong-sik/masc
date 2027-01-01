module Config = Radio_station.Config
module Clock = Radio_store.Clock
module Cues = Radio_store.Cues
module Database = Radio_store.Database
module Lines = Radio_store.Lines
module Presenters = Radio_store.Presenters
module Recipients = Radio_store.Recipients
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let at = 3590.
let mic = "mic-sangsu"
let back = "return-sangsu"
let connected = [ Signal.cue; mic; back ]

let station ~next ~elsewhere =
  ok (Config.of_toml (Printf.sprintf {|
[station]
timezone = "UTC"
handover_seconds = 60

[[channels]]
id = "main"
name = "Main"
shows = [
  { start_hour = 0, end_hour = 1, title = "First", host = "rin" },
  { start_hour = 1, end_hour = 2, title = "Second", host = %S },
]

[[channels]]
id = "side"
name = "Side"
shows = [ { start_hour = 0, end_hour = 1, title = "Early", host = %S } ]
|} next elsewhere))

let main (config : Config.t) =
  match List.find_opt (fun (ch : Config.channel) -> ch.id = "main") config.channels with
  | Some channel -> channel
  | None -> Alcotest.fail "missing main channel"

let context station place at =
  let+ programme = Presenters.key place in
  ({ station; place; programme; playing = None; at } : Clock.context)

let preparation db =
  let config = station ~next:"sangsu" ~elsewhere:"desk" in
  let returns = ok (Lines.returns config ~outputs:connected) in
  let wakes = ok (Database.transaction db (fun writer ->
    let* place, _ = Presenters.enter writer config (main config) ~now:at in
    let* ctx = context config place at in
    Cues.publish writer ctx ~current:true ~outputs:connected ~returns)) in
  Alcotest.(check bool) "publishing wakes the sender" true wakes;
  let waiting = ok (Signals.due db ~busy:[] ~early:false ~most:3 ~now:at) in
  let preparing (notice : Signal.kept) =
    notice.signal.sg_call.cl_kind = Signal.Laws.Shift_prepare in
  match List.filter preparing waiting with
  | [ notice ] ->
    Alcotest.(check string) "the scheduled microphone" mic notice.binding;
    Alcotest.(check string) "the original return line" back (Signal.line notice);
    notice.id
  | [] | _ :: _ :: _ -> Alcotest.fail "expected one private handover request"

let endings db config at =
  let outputs = Signal.programme_ended :: connected in
  let returns = ok (Lines.returns config ~outputs) in
  let (_ : bool) = ok (Database.transaction db (fun writer ->
    let* place, _ = Presenters.enter writer config (main config) ~now:at in
    let* ctx = context config place at in
    Cues.publish writer ctx ~current:true ~outputs ~returns)) in
  ok (Signals.due db ~busy:[] ~early:false ~most:10 ~now:at)
  |> List.filter (fun (notice : Signal.kept) -> String.equal notice.binding Signal.programme_ended)

let ending db =
  let tick = endings db (station ~next:"sangsu" ~elsewhere:"desk") in
  let slots notices = List.map (fun (notice : Signal.kept) ->
    ok (Radio_store.Fields.need Radio_store.Fields.as_whole "slot_start" notice.payload),
    ok (Radio_store.Fields.need Radio_store.Fields.as_whole "slot_end" notice.payload)) notices in
  let same = Alcotest.(check (list (pair int int))) in
  same "on the air" [] (slots (tick 100.));
  same "until the last second" [] (slots (tick 3599.));
  same "its time is over" [ 0, 3600 ] (slots (tick 3600.));
  same "one notice for one programme" [ 0, 3600 ] (slots (tick 3601.))

let outside_the_lineup db =
  let config = ok (Config.of_toml {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
|}) in
  let nothing at = Alcotest.(check int) "an hour is not a programme" 0 (List.length (endings db config at)) in
  nothing 100.;
  nothing 3600.;
  Alcotest.(check (list string)) "though its shift ended" [ "rin" ]
    (List.map (fun (kept : Radio_store.Shifts.kept) -> kept.shift.sh_host)
       (ok (Radio_store.Shifts.ended db ~channel:"main" ~at:3600.)))

let recheck id db =
  let decide ?(outputs = connected) ?(next = "sangsu") ?(elsewhere = "desk")
      ?(busy = []) label expected =
    let config = station ~next ~elsewhere in
    let actual = ok (Database.snapshot db (fun snapshot ->
      let* stored = Signal.find snapshot id in
      let* notice = Option.to_result ~none:"lost the recorded handover" stored in
      let* place = Presenters.now snapshot config (main config) ~at in
      let* ctx = context config place at in
      let* returns = Lines.returns config ~outputs in
      Recipients.incoming snapshot ctx notice ~current:true ~outputs ~returns
        ~reserved:(fun host -> Ok (List.mem host busy)))) in
    Alcotest.(check bool) label true (actual = expected) in
  decide ~outputs:[ Signal.cue; mic ] "never substitute the shared line" Recipients.Wait;
  decide ~outputs:[ Signal.cue; back ] "the return alone is not the original route" Recipients.Wait;
  decide "both ends have reconnected" Recipients.Deliver;
  decide ~elsewhere:"sangsu" "on the air in another booth" Recipients.Wait;
  decide ~busy:[ "sangsu" ] "a reserved guest cannot be interrupted" Recipients.Wait;
  decide "the same request can proceed when the presenter is free" Recipients.Deliver;
  decide ~next:"replacement" "the successor changed" Recipients.Retire;
  decide ~next:"replacement" ~outputs:[] "a missing wire cannot extend a stale offer" Recipients.Retire
