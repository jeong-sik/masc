(* The part of radio-store-driver that
   addons/tests/test_radio_presenters_in_ocaml.py asks. *)

module Config = Radio_station.Config
module Database = Radio_store.Database
module Presenters = Radio_store.Presenters
module Shifts = Radio_store.Shifts

open Result.Syntax

let or_null = Radio_shift_requests.or_null
let written = Radio_shift_requests.written
let shift kept : Yojson.Safe.t = or_null Radio_shift_requests.shift kept

let channel (station : Config.t) id =
  Option.to_result ~none:"no such channel"
    (List.find_opt (fun (channel : Config.channel) -> String.equal channel.id id) station.channels)

let said (now : Presenters.t) =
  let+ key = Presenters.key now in
  `Assoc
    [ "host", or_null written now.presenter; "shift", shift now.shift;
      "booking", or_null written (Option.bind now.shift (fun (kept : Shifts.kept) -> kept.booking));
      "start", `Int now.on_air.starts; "end", `Int now.on_air.ends; "key", or_null written key ]

(* What everybody is told after the tick, and what the tick itself went on with
   when somebody presents. *)
let tick db (station : Config.t) was_on_air now =
  let* () = match was_on_air with
    | Some was_on_air -> Presenters.tidy db station ~was_on_air ~now
    | None -> Ok () in
  let channels = List.filter (fun (channel : Config.channel) -> channel.air.ch_enabled) station.channels in
  let* entered =
    Masc_result_list.map (fun channel ->
      match Presenters.enter db station channel ~now with
      | Ok (entered, Some _) -> said entered
      | Ok (_, None) -> Ok `Null
      | Error reason -> Error reason) channels in
  Masc_result_list.map (fun ((channel : Config.channel), entered) ->
    let+ later = Result.bind (Presenters.now (Database.reading db) station channel ~at:now) said in
    `List [ `String channel.id; later; entered ]) (List.combine channels entered)

let act db = function
  | `List [ `String "who presents"; `String file; `String id; `Float at ] ->
    let* station = Config.load file in
    let* channel = channel station id in
    Result.bind (Presenters.now db station channel ~at) said
  | `List [ `String "their channel"; `String file; `String host; `Float at ] ->
    let* station = Config.load file in
    Result.map (or_null (fun (channel : Config.channel) -> `String channel.id))
      (Presenters.channel_of db station host ~at)
  | `List [ `String "their shift"; `String file; `String host; `Float at ] ->
    let* station = Config.load file in
    Result.map shift (Presenters.shift_of db station host ~at)
  | `List [ `String "elsewhere"; `String file; `String channel; `Float at ] ->
    let* station = Config.load file in
    Result.map Radio_shift_requests.names (Presenters.elsewhere db station ~channel ~at)
  | `List [ `String "has them"; `String file; `String host; `String channel; `Int start; `Int until ] ->
    let* station = Config.load file in
    Result.map (or_null written) (Presenters.in_the_way db station ~host ~channel ~start ~until)
  | `List [ `String "tick"; `String file; `Null; `Float now ] ->
    let* station = Config.load file in
    Result.map (fun entered -> `List entered) (Database.transaction db (fun db -> tick db station None now))
  | `List [ `String "tick"; `String file; `List was_on_air; `Float now ] ->
    let* station = Config.load file in
    let* was_on_air = Masc_result_list.map Radio_shift_requests.text was_on_air in
    Result.map (fun entered -> `List entered)
      (Database.transaction db (fun db -> tick db station (Some was_on_air) now))
  | request -> Radio_search_requests.act db request
