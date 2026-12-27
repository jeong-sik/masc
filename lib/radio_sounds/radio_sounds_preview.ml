module Config = Radio_station.Config
module Command = Radio_store.Command
module Date = Radio_store.Date
module Document = Radio_station.Document
module Forecast = Radio_sounds_forecast
module Instant = Radio_store.Instant
module Json = Addon_records.Json
module Laws = Radio_reel_laws
module Reel = Radio_sounds_reel
module Voice = Radio_sounds_voice

open Result.Syntax

type month = {
  name : string;
  edition : string;
  summary : Yojson.Safe.t;
  materials : Yojson.Safe.t list;
}

type report = {
  edition : string;
  months : month list;
}

type t = {
  day : int;
  revision : string;
  library : Reel.view;
  checked_at : float;
  reports : (string * report) list;
}

let checked_at t = t.checked_at
let editions t = List.map (fun (id, (report : report)) -> id, report.edition) t.reports

let stamp zone label = function
  | None -> Ok `Null
  | Some instant ->
    match Date.stamp zone instant, label with
    | Ok local, _ -> Ok (`String local)
    | Error _, Some approved -> Ok (`String approved)
    | Error why, None -> Error why

let material zone (item : Forecast.material) =
  let clip = item.clip in
  let* id = Json.digest_of_values [ `String "station-clip"; `String (clip.file : Voice.t :> string) ] in
  let* first = stamp zone clip.first_label clip.rule.first in
  let+ past = stamp zone clip.past_label clip.rule.past in
  let day select = Option.fold ~none:`Null ~some:(fun pair -> `String (Date.to_string (select pair))) item.days in
  let music = match clip.music_after with
    | None -> `Null
    | Some offset when clip.whole_offset -> `Int (int_of_float offset)
    | Some offset -> `Float offset in
  `Assoc [ "recording_id", `String id; "title", `String clip.title;
           "kind", `String (Reel.kind_name clip.kind); "notice", `String clip.notice;
           "seconds", `Float clip.seconds; "music_after", music;
           "minute", Option.fold ~none:`Null ~some:(fun m -> `Int m) clip.rule.minute;
           "starts_at", first; "ends_at", past; "first_playable_on", day fst; "last_playable_on", day snd;
           "new", `Bool item.fresh ]

(* Report dates are absolute. In the identity alone, a shortage
   already present today is relative to today's local midnight. *)
let shortage zone today (s : Forecast.shortage) =
  let minute = `Int s.minute and slots = `Int s.slots and recordings = `Int s.recordings in
  let kinds = `List (List.map (fun k -> `String (Reel.kind_name k)) s.kinds) in
  let* first = Date.stamp zone (float_of_int s.first_slot) in
  let+ last = Date.stamp zone (float_of_int s.last_slot) in
  let item =
    `Assoc [ "minute", minute; "kinds", kinds; "first_slot", `String first; "last_slot", `String last;
             "slots", slots; "recordings", recordings; "missing", `Int (Forecast.missing s) ] in
  let relative = Iana_zone.local_day zone s.first_slot = today in
  let key label instant =
    if not relative then `String label
    else
      let start = String.index label 'T' + 1 in
      let clock = String.sub label start (String.length label - start) in
      `List [ `Int (Iana_zone.local_day zone instant - today); `String clock ] in
  item, `List [ minute; kinds; slots; recordings; key first s.first_slot; key last s.last_slot ]

let counts keep items =
  let add known (item : Forecast.material) =
    if not (keep item) then known
    else
      let name = Reel.kind_name item.clip.kind in
      let before = Option.value ~default:0 (List.assoc_opt name known) in
      (name, before + 1) :: List.remove_assoc name known in
  `Assoc (List.rev_map (fun (name, n) -> name, `Int n) (List.fold_left add [] items))

let month zone today (row : Forecast.month) =
  let* items = Masc_result_list.map (material zone) row.materials in
  let+ shortages = Masc_result_list.map (shortage zone today) row.shortages in
  let inventory = counts (fun item -> Option.is_some item.days) row.materials in
  let new_ = counts (fun item -> item.fresh) row.materials in
  let dates ~key =
    let field (kind, day) =
      let name = if key && Date.day day = today then "ongoing" else Date.to_string day in
      Reel.kind_name kind, `String name in
    `Assoc (List.map field row.gaps) in
  let name = `String row.name in
  let summary =
    [ "month", name; "inventory", inventory; "new", new_; "first_day_without_material", dates ~key:false;
      "timed_shortages", `List (List.map fst shortages) ] in
  let key = `List [ name; inventory; new_; dates ~key:true; `List (List.map snd shortages) ] in
  (row.name, items), summary, key

let report station (ch : Config.channel) calendar (library : Reel.forecast) today =
  let* months = Forecast.project station ch calendar library ~today in
  let* rows = Masc_result_list.map (month station.zone (Date.day today)) months in
  let materials = `Assoc (List.map (fun ((name, rows), _, _) -> name, `List rows) rows) in
  let keys = `List (List.map (fun (_, _, key) -> key) rows) in
  let* edition = Json.digest_of_values [ `String ch.id; `Bool library.interrupted; materials; keys ] in
  let complete ((name, materials), summary, _) =
    let+ edition = Json.digest_of_values [ `String edition; `String name ] in
    { name; edition; summary = `Assoc (summary @ [ "edition", `String edition ]); materials } in
  let+ months = Masc_result_list.map complete rows in
  ch.id, { edition; months }

let build reel (station : Config.t) ~at =
  let* _ = Instant.exact "calendar preview" at in
  let* today = Date.at station.zone (Instant.second at) in
  let* revision = Document.revision station in
  let library = Reel.view reel station in
  let* stock = Reel.forecast library in
  match stock with
  | None -> Ok None
  | Some stock ->
    let scheduled (ch : Config.channel) =
      Laws.scheduled ch.air.ch_enabled (not (List.is_empty ch.air.ch_shows)) (Option.is_some ch.air.ch_default) in
    let channels = List.filter scheduled station.channels in
    let forecast ch = report station ch (Reel.calendar library) stock today in
    let+ reports = Masc_result_list.map forecast channels in
    Some { day = Date.day today; revision; library; checked_at = at; reports }

let current t (station : Config.t) ~at =
  let* _ = Instant.exact "calendar preview" at in
  let+ revision = Document.revision station in
  Laws.current (String.equal revision t.revision) (Reel.current t.library)
    (t.day = Iana_zone.local_day station.zone (Instant.second at))

type reader = Operator | Member of string

let admitted (station : Config.t) = function
  | Operator -> true
  | Member id -> List.mem id station.newsroom

let for_channel t station ~at ~channel =
  let+ valid = current t station ~at in
  if valid then List.assoc_opt channel t.reports else None

let status t station ~at ~reader ~channel =
  if not (admitted station reader) then Ok []
  else
    let+ known = for_channel t station ~at ~channel in
    match known with
    | None -> []
    | Some report ->
      [ "checked_at", `Float t.checked_at; "months", `List (List.map (fun row -> row.summary) report.months) ]

let page t station ~at ~reader ~channel ~month ~offset ~limit ~edition =
  if not (admitted station reader) then
    Command.refused "newsroom_only" "Only the newsroom and operator may inspect station material"
  else if offset < 0 || limit < 1 || limit > 100 then
    Command.refused "invalid_input" "Use a nonnegative offset and a limit from 1 to 100"
  else
    let* known = Command.failed (for_channel t station ~at ~channel) in
    match known with
    | None -> Command.refused "calendar_unavailable" "No current schedule forecast. Check radio_status later."
    | Some report ->
      match List.find_opt (fun row -> String.equal row.name month) report.months with
      | None -> Command.refused "invalid_month" "Choose a month listed by station_calendar.months."
      | Some row ->
        let same = Option.equal String.equal edition (Some row.edition) in
        if not (Laws.page (offset > 0) (Option.is_some edition) same) then
          Command.refused "calendar_changed" "Read the current month edition and restart from the first page."
        else
          let items = List.take limit (List.drop offset row.materials) in
          let total = List.length row.materials in
          let after = offset + List.length items in
          Ok (`Assoc [ "channel", `String channel; "month", `String month; "edition", `String row.edition;
                       "checked_at", `Float t.checked_at; "timezone", `String station.timezone;
                       "items", `List items; "total", `Int total;
                       "next_offset", (if after < total then `Int after else `Null) ])
