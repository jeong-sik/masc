module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_audience_laws
module Track = Radio_station.Track

open Result.Syntax

(* -- What a receiver says. -- *)

type playing =
  | Nothing
  | Voice
  | Station_recording
  | Song of Track.source

let playing_to_string = function
  | Nothing -> "idle"
  | Voice -> "voice"
  | Station_recording -> "station"
  | Song source -> Track.source_to_string source

let playing_of_string = function
  | "idle" -> Some Nothing
  | "voice" -> Some Voice
  | "station" -> Some Station_recording
  | name -> Option.map (fun source -> Song source) (Track.source_of_string name)

type listening = { channel : string; hidden : bool; apple : bool; playing : playing }
type report = { receiver : string; listens : listening option }

let key_length = 22

let is_key text =
  String.length text = key_length
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true | _ -> false) text

let in_order fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields

let read_report ~channel (body : Yojson.Safe.t) = match body with
  | `Assoc fields ->
    (match in_order fields with
     | [ "apple", `Bool apple; "channel", `String asked; "hidden", `Bool hidden; "listening", `Bool listening;
         "receiver", `String receiver; "source", `String source ] ->
       let* () = if is_key receiver then Ok () else Error "receiver must be 22 URL-safe characters" in
       let* () = if String.equal asked "" then Error "channel must be a non-empty string" else Ok () in
       let* playing = Option.to_result (playing_of_string source) ~none:"source is not a known one" in
       if listening then
         let* channel = channel asked in
         Ok { receiver; listens = Some { channel; hidden; apple; playing } }
       else Ok { receiver; listens = None }
     | _ ->
       Error "A listener report needs exactly: the texts channel, receiver and source, and the booleans apple, \
              hidden and listening")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "A listener report is an object"

(* -- The receivers. -- *)

type t = { tabs : listening Laws.tab list; counts_from : int option }

let nobody = { tabs = []; counts_from = None }

let interrupt_sampling audience = { audience with counts_from = None }

(* Chrome may run a hidden, silent page's timer only once a minute, so a report on
   a period of one minute can come a minute late. *)
let periods_before_gone = 3

let gone (limits : Config.listener_limits) = Instant.parts (float_of_int (limits.period * periods_before_gone))

type counts = { listening : int; hidden : int; apple : int; station_recording : int }

let counts ~limits ~now t =
  let tabs = Laws.still_here (gone limits) (Instant.parts now) t.tabs in
  let of_those chosen = Laws.counted chosen tabs in
  { listening = of_those (fun _ -> true);
    hidden = of_those (fun (listens : listening) -> listens.hidden);
    apple = of_those (fun (listens : listening) -> listens.apple);
    station_recording =
      of_those (fun listens -> match listens.playing with
        | Station_recording -> true
        | Nothing | Voice | Song _ -> false) }

(* -- How long was listened in each hour. -- *)

let seconds_in_an_hour = 3600
let hour = Instant.parts (float_of_int seconds_in_an_hour)
let start_of number = number * seconds_in_an_hour
let hour_start at = start_of (Instant.second at / seconds_in_an_hour)

let add_time db (listens : listening) number parts =
  Database.change db
    "INSERT INTO listener_hours(channel, hour_start, hidden, apple, source, seconds) VALUES(?, ?, ?, ?, ?, ?) \
     ON CONFLICT(channel, hour_start, hidden, apple, source) DO UPDATE SET seconds = seconds + excluded.seconds"
    [ Db.text listens.channel; Db.number (start_of number); Db.number (Bool.to_int listens.hidden);
      Db.number (Bool.to_int listens.apple); Db.text (playing_to_string listens.playing);
      Db.real (Instant.instant parts) ]

(* From the hour of [heard] to the hour of [now], so all of the time is in them. *)
let add_since db (tab : listening Laws.tab) now =
  let first = tab.tb_heard / hour in
  let later = max 0 (now / hour - first) in
  Masc_result_list.iter (fun number ->
    match Laws.within hour tab.tb_heard now number with
    | 0 -> Ok 0
    | parts -> add_time db tab.tb_state number parts)
    (List.init (later + 1) (fun nth -> first + nth))

type counted =
  | Counted of t
  | Full

let report file ~(limits : Config.listener_limits) ~now t { receiver; listens } =
  let now = Instant.parts now in
  let tabs = Laws.still_here (gone limits) now t.tabs in
  match Laws.takes limits.tabs receiver now listens tabs with
  | None -> Ok Full
  | Some after ->
    let* () = match List.find_opt (Laws.own receiver) tabs with
      | None -> Ok ()
      | Some tab -> Database.transaction file (fun db -> add_since db tab now) in
    Ok (Counted { t with tabs = after })

(* -- How many there were in each hour. -- *)

type numbers = { samples : int; low : int; high : int; total : int }

let numbers row =
  let* samples = Db.number_at row 0 in
  let* low = Db.number_at row 1 in
  let* high = Db.number_at row 2 in
  let* total = Db.number_at row 3 in
  Ok { samples; low; high; total }

let with_one_more before n =
  let was field = Option.map field before in
  { samples = Laws.added (was (fun numbers -> numbers.samples)) 1;
    low = Laws.lowest (was (fun numbers -> numbers.low)) n;
    high = Laws.highest (was (fun numbers -> numbers.high)) n;
    total = Laws.added (was (fun numbers -> numbers.total)) n }

type place = { table : string; columns : string list; values : Db.value list }

let of_station number =
  { table = "listener_station_samples"; columns = [ "hour_start" ]; values = [ Db.number (start_of number) ] }

let of_channel number channel =
  { table = "listener_channel_samples"; columns = [ "channel"; "hour_start" ];
    values = [ Db.text channel; Db.number (start_of number) ] }

let add_sample db { table; columns; values } n =
  let* before =
    Database.rows (Database.reading db)
      (Printf.sprintf "SELECT samples, low, high, total FROM %s WHERE %s" table
         (String.concat " AND " (List.map (fun column -> column ^ " = ?") columns)))
      values numbers in
  let next = with_one_more (List.nth_opt before 0) n in
  let names = String.concat ", " columns in
  Database.change db
    (Printf.sprintf
       "INSERT INTO %s(samples, low, high, total, %s) VALUES(?, ?, ?, ?, %s) ON CONFLICT(%s) DO UPDATE SET \
        samples = excluded.samples, low = excluded.low, high = excluded.high, total = excluded.total"
       table names (String.concat ", " (List.map (fun _ -> "?") columns)) names)
    (List.map Db.number [ next.samples; next.low; next.high; next.total ] @ values)

let sample file ~limits ~channels ~now t = match limits with
  | None -> Ok nobody
  | Some limits ->
    let now = Instant.parts now in
    let gone = gone limits in
    let from = Laws.counts_from gone now t.counts_from in
    let tabs = Laws.still_here gone now t.tabs in
    let t = { tabs; counts_from = Some from } in
    if not (Laws.due from now) then Ok t
    else
      let number = now / hour in
      let listened = List.map (fun (tab : listening Laws.tab) -> tab.tb_state.channel) tabs in
      let channels = List.sort_uniq String.compare (channels @ listened) in
      let* () = Database.transaction file (fun db ->
        let* _ = add_sample db (of_station number) (Laws.counted (fun _ -> true) tabs) in
        Masc_result_list.iter (fun channel ->
          add_sample db (of_channel number channel)
            (Laws.counted (fun (listens : listening) -> String.equal channel listens.channel) tabs))
          channels) in
      Ok t

(* -- Reading them. -- *)

type hour = { start : int; samples : int; low : int; high : int; total : int }

let average (hour : hour) = float_of_int hour.total /. float_of_int hour.samples

let hour_of row =
  let* ({ samples; low; high; total } : numbers) = numbers row in
  let* start = Db.number_at row 4 in
  Ok { start; samples; low; high; total }

let within ~first ~last = [ Db.number first; Db.number last ]

let station_hours file ~first ~last =
  Database.rows file
    "SELECT samples, low, high, total, hour_start FROM listener_station_samples WHERE hour_start BETWEEN ? AND ? \
     ORDER BY hour_start" (within ~first ~last) hour_of

let channel_hours file ~first ~last =
  let* rows =
    Database.rows file
      "SELECT samples, low, high, total, hour_start, channel FROM listener_channel_samples \
       WHERE hour_start BETWEEN ? AND ? ORDER BY hour_start" (within ~first ~last)
      (fun row ->
        let* hour = hour_of row in
        let* channel = Db.text_at row 5 in
        Ok (channel, hour)) in
  let channels = List.sort_uniq String.compare (List.map fst rows) in
  Ok (List.map (fun channel ->
      channel, List.filter_map (fun (name, hour) -> if String.equal name channel then Some hour else None) rows)
    channels)
