module Digits = Radio_reports_digits
module Document = Markup_document
module Json = Addon_records.Json
module Laws = Radio_reports_laws
module Numbers = Set.Make (Int)
module Points = Radio_reports_points
module Spoken = Radio_reports_spoken
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type reading = {
  point : Points.t;
  tenths : int;
  humidity : int option;
  sky : string option;
}

type t = {
  observed : int;
  readings : reading list;
  cities : reading list;
}

(* -- Which station can represent each area, in broadcast order. -- *)

let candidates index =
  let point value = match Table.whole_of value with
    | None -> Table.error "Area %d needs integer station numbers" (index + 1)
    | Some number ->
      match Points.find number with
      | None -> Table.error "Area %d names unknown station %d" (index + 1) number
      | Some point -> Ok point.number in
  function
  | Otoml.TomlArray (_ :: _ as values) -> Masc_result_list.map point values
  | Otoml.(TomlArray [] | TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _
          | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _ | TomlTable _ | TomlInlineTable _
          | TomlTableArray _) -> Table.error "Area %d needs a nonempty list of stations" (index + 1)

let rec unique seen = function
  | [] -> Ok ()
  | number :: rest ->
    if Numbers.mem number seen then Table.error "Station %d occurs twice in areas" number
    else unique (Numbers.add number seen) rest

(* A linked row may omit the directory, but must name the same page. *)
let page_name uri =
  match List.rev (String.split_on_char '/' (Uri.path uri)) with
  | ("" | "." | "..") :: _ | [] -> None
  | page :: _ -> Some page

type coverage = {
  source : string;
  lasts : int;
  areas : int list list;
  most_kib : int;
  limits : Document.html_limits;
}

let coverage text =
  let* root = Otoml_strings.parse text in
  let* table = Table.table "weather-bulletin.toml" root in
  let* () = Table.only [ "source"; "valid_seconds"; "areas"; "max_page_kib"; "max_html_errors";
                          "max_parse_cpu_seconds"; "max_parse_allocated_mib" ] table in
  let bound name least most =
    match Option.bind (Table.find table name) Table.whole_of with
    | Some n when n >= least && n <= most -> Ok n
    | Some _ | None -> Table.error "%s must be an integer from %d to %d" name least most in
  (* The offline reader also accepts a JSON string with all bytes escaped. *)
  let* most_kib = bound "max_page_kib" 1 ((Sys.max_string_length - 1024) / 6144) in
  let* recoveries = bound "max_html_errors" 0 max_int in
  let* cpu_seconds = bound "max_parse_cpu_seconds" 1 max_int in
  let* allocated_mib = bound "max_parse_allocated_mib" 1 max_int in
  let limits = { Document.recoveries; cpu_seconds; allocated_mib } in
  let* source = Table.required Text.https_address table "source" in
  let* () = match page_name (Uri.of_string source) with
    | Some _ -> Ok ()
    | None -> Error "The observation source must name a page" in
  (* Adding the lifetime must fit even at the end of the observation calendar. *)
  let latest = int_of_float (Ptime.to_float_s Ptime.max) in
  let* lasts = bound "valid_seconds" 1 (max_int - latest) in
  let* groups = Table.items table "areas" in
  if List.is_empty groups then Error "The bulletin needs at least one area"
  else
    let* areas = Masc_result_list.mapi candidates groups in
    let+ () = unique Numbers.empty (List.concat areas) in
    { source; lasts; areas; most_kib; limits }

let { source; lasts; areas; most_kib; limits } = match coverage Radio_data.Weather_bulletin.text with
  | Ok bulletin -> bulletin
  | Error reason -> invalid_arg ("weather-bulletin.toml: " ^ reason)

let expires report = report.observed + lasts
let holds report ~at = Laws.holds lasts report.observed at

(* -- The page. -- *)

let the_only what = function
  | [ one ] -> Ok one
  | [] -> Error ("the page has no " ^ what)
  | _ :: _ :: _ -> Error ("the page has more than one " ^ what)

let is ~id node = Option.equal String.equal (Document.attribute "id" node) (Some id)

let has_class name node = match Document.attribute "class" node with
  | Some classes -> List.mem name (Document.html_space_tokens classes)
  | None -> false

(* The table is of a full hour, and the page says of which: 기상실황표 2026.12.25.09:00 *)
type hour = {
  year : int;
  month : int;
  day : int;
  hour : int;
}

let hour_of node =
  let open Option.Syntax in
  let* shown = Text.after "기상실황표" (String.concat "" (Json.words (Document.text_content node))) in
  match String.split_on_char '.' shown with
  | [ year; month; day; time ] ->
    let* hour = match String.split_on_char ':' time with
      | [ hour; "00" ] -> Digits.read ~least:2 ~most:2 hour
      | [] | _ :: _ -> None in
    let* year = Digits.read ~least:4 ~most:4 year in
    let* month = Digits.read ~least:2 ~most:2 month in
    let* day = Digits.read ~least:2 ~most:2 day in
    Some { year; month; day; hour }
  | [] | _ :: _ -> None

let second { year; month; day; hour } =
  match Ptime.of_date_time ((year, month, day), ((hour, 0, 0), Spoken.zone)) with
  | Some time -> Ok (int_of_float (Ptime.to_float_s time))
  | None -> Error "the table is of no real date"

(* The table heading is padded. A row can omit the leading zero of
   each of the month, day and hour independently. *)
let same_hour { year; month; day; hour } time =
  let matches value token = Digits.read ~least:1 ~most:2 token = Some value in
  match String.split_on_char '.' time with
  | [ y; m; d; clock ] ->
    Digits.read ~least:4 ~most:4 y = Some year && matches month m && matches day d &&
    (match String.split_on_char ':' clock with
     | [ h; "00" ] -> matches hour h
     | _ -> false)
  | _ -> false

let cells row = match row with
  | Document.Text _ -> []
  | Document.Element { children; _ } ->
    let is_cell node = match node with
      | Document.Element { name = "td" | "th"; _ } -> true
      | Document.Element _ | Document.Text _ -> false in
    List.filter is_cell children

type columns = {
  count : int;
  name : int;
  temperature : int;
  humidity : int;
  sky : int;
}

let columns header =
  let names = List.map (fun cell -> String.concat "" (Json.words (Document.text_content cell))) (cells header) in
  let column name =
    let there = List.filter (fun (_, there) -> String.equal there name) (List.mapi (fun at name -> at, name) names) in
    Result.map fst (the_only ("column " ^ name) there) in
  let* name = column "이름" in
  let* temperature = column "현재기온" in
  let* humidity = column "습도%" in
  let* sky = column "현재일기" in
  Ok { count = List.length names; name; temperature; humidity; sky }

(* -- Its rows. -- *)

let conditions =
  [ "맑음", "맑음"; "구름조금", "구름 조금"; "구름많음", "구름 많음"; "흐림", "흐림"; "비", "비"; "눈", "눈"; "안개", "안개";
    "박무", "옅은 안개"; "연무", "연무"; "소나기", "소나기"; "눈 끝", "눈 끝"; "비 끝", "비 끝"; "황사", "황사" ]

let sky shown = match List.assoc_opt shown conditions with
  | Some said -> Some said
  | None ->
    (match String.split_on_char ' ' shown with
     | [ ("약한" | "보통" | "강한") as strength; ("비" | "눈" | "진눈깨비" | "소나기") as what ]
     | [ ("약한" | "보통" | "강한") as strength; ("비" | "눈" | "진눈깨비" | "소나기") as what; ("연속적" | "단속적") ] ->
       Some (strength ^ " " ^ what)
     | [] | _ :: _ -> None)

let degrees shown = match Text.after "-" shown with
  | Some below -> Option.map Int.neg (Digits.tenths below)
  | None -> Digits.tenths shown

let percent shown = if String.equal shown "100" then Some 100 else Digits.read ~least:1 ~most:2 shown

let asked name link =
  List.filter_map (fun (key, values) -> if String.equal key name then Some (String.concat "," values) else None)
    (Uri.query link)

let observation_page = page_name (Uri.of_string source)

(* The point that a row is of, when its link leads to the table of this hour. *)
let point_of hour cell =
  let open Option.Syntax in
  let* anchor = List.nth_opt (List.rev (Document.elements_named "a" [ cell ])) 0 in
  let* href = Document.attribute "href" anchor in
  let link = Uri.of_string href in
  match asked "tm" link, asked "stn" link with
  | [ time ], [ number ] when same_hour hour time && Option.equal String.equal observation_page (page_name link) ->
    Option.bind (Digits.read ~least:2 ~most:3 number) Points.find
  | ([] | _ :: _), ([] | _ :: _) -> None

let add columns hour readings row =
  let shown = List.map (fun cell -> Json.stripped (Document.text_content cell)) (cells row) in
  let at column = List.nth shown column in
  match Option.bind (List.nth_opt (cells row) 0) (point_of hour) with
  | Some point when Int.equal (List.length shown) columns.count && String.equal point.name (at columns.name) ->
    if List.exists (fun reading -> Int.equal reading.point.number point.number) readings then
      Error (point.name ^ " is in the table twice")
    else
      let humidity = percent (at columns.humidity) and sky = sky (at columns.sky) in
      let reading tenths : reading = { point; tenths; humidity; sky } in
      Ok (Option.to_list (Option.map reading (degrees (at columns.temperature))) @ readings)
  | Some _ | None -> Ok readings

let place reading = reading.point.number
let named readings number = List.find_opt (fun reading -> Int.equal (place reading) number) readings

let table_at document ~id ~now =
  let tables = List.filter (is ~id) (Document.elements_named "table" document) in
  let headings = List.filter (has_class "cmp-table-topinfo") (Document.elements_named "div" document) in
  let* table = the_only "table of the cities" tables in
  let* hour = the_only "hour of the table" (List.filter_map hour_of headings) in
  let* observed = second hour in
  if observed < 0 || not (Laws.holds lasts observed (int_of_float (Float.floor now))) then
    Error "the table is of another hour"
  else
    let rows = Document.elements_named "tr" [ table ] in
    let* header = the_only "names of the columns" (List.filter (is ~id:"table_header2") rows) in
    let* columns = columns header in
    let add readings row = Result.bind readings (fun readings -> add columns hour readings row) in
    let* latest_first = List.fold_left add (Ok []) rows in
    let readings = List.rev latest_first in
    match Laws.one_of_each (List.map place readings) areas with
    | Some cities -> Ok { observed; readings; cities = List.filter_map (named readings) cities }
    | None -> Error "an area of the country has no reading"

type refusal = Source | Status | Size | Encoding | Clock | Html of Document.html_refusal | Table of string

let reason = function
  | Source -> "weather_source"
  | Status -> "weather_status"
  | Size -> "weather_size"
  | Encoding -> "weather_encoding"
  | Clock -> "weather_clock"
  | Html Allocation -> "html_allocation"
  | Html Cpu -> "html_cpu"
  | Html Recoveries -> "html_recoveries"
  | Html Depth -> "html_depth"
  | Html Unclosed -> "html_unclosed"
  | Table _ -> "weather_observation"

let observe page ~now =
  if String.length page > most_kib * 1024 then Error Size
  else if not (String.is_valid_utf_8 page) then Error Encoding
  else if not (Float.is_finite now && now >= 0. && Option.is_some (Ptime.of_float_s now)) then Error Clock
  else
  (* The transport limit applies to the whole response. HTML space at
     its edges supplies neither a heading nor a reading. Keep all text
     between elements so a second table or hour still disqualifies it. *)
    let id = "weather_table" in
    let* document =
      Document.parse_html_text_with_closed_element ~limits ~name:"table" ~id (String.trim page)
      |> Result.map_error (fun error -> Html error) in
    Result.map_error (fun message -> Table message) (table_at document ~id ~now)

let parse page ~now =
  let describe = function
    | Table message -> message
    | (Source | Status | Size | Encoding | Clock | Html _) as other -> reason other in
  Result.map_error describe (observe page ~now)

(* -- Words. -- *)

let temperature reading =
  Printf.sprintf "%s %s%s 도" reading.point.name (if reading.tenths < 0 then "영하 " else "")
    (Spoken.tenths (Int.abs reading.tenths))

let rec in_pairs = function
  | one :: two :: others -> Printf.sprintf "%s, %s입니다." (temperature one) (temperature two) :: in_pairs others
  | [ one ] -> [ temperature one ^ "입니다." ]
  | [] -> []

let national report =
  let hour = Spoken.hour (Spoken.time report.observed) in
  String.concat " " (Printf.sprintf "전국 날씨입니다. 기상청 %s 관측입니다." hour :: in_pairs report.cities)

(* The laws compare whole numbers from 0 on, and no reading is below -99.9. *)
let law reading = { Laws.rd_place = place reading; rd_warmth = reading.tenths + 1000 }

let closing report =
  let elsewhere = Laws.elsewhere (List.map place report.readings) areas in
  let others = List.filter_map (named report.readings) elsewhere in
  let extremes = Option.bind (Laws.extremes (List.map law others)) (fun ((low, high) : Laws.reading * Laws.reading) ->
    match named others low.rd_place, named others high.rd_place with
    | Some low, Some high -> Some (low, high)
    | (Some _ | None), (Some _ | None) -> None) in
  match extremes with
  | Some (low, high) -> Printf.sprintf "이어서 %s, %s입니다." (temperature low) (temperature high)
  | None -> "기상청 관측 지점에 따라 같은 도시 안에서도 기온은 다를 수 있습니다."

let local reading =
  Printf.sprintf "%s 관측소입니다.%s 기온 %s%s 도%s입니다." reading.point.name
    (match reading.sky with Some sky -> " " ^ sky ^ "," | None -> "")
    (if reading.tenths < 0 then "영하 " else "")
    (Spoken.tenths (Int.abs reading.tenths))
    (match reading.humidity with Some humidity -> ", 습도 " ^ Spoken.number humidity ^ " 퍼센트" | None -> "")

let local_order report =
  let places = List.sort Int.compare (List.map place report.readings) in
  let first = match Laws.elsewhere places areas with
    | [] -> 0
    | others -> List.nth others (report.observed / 3600 mod List.length others) in
  List.filter_map (named report.readings) (Laws.local_order first places areas)

let to_json { point; tenths; humidity; sky } =
  let latitude, longitude = match point.at with
    | Some (latitude, longitude) -> `Float latitude, `Float longitude
    | None -> `Null, `Null in
  `Assoc
    [ "id", `Int point.number; "name", `String point.name; "lat", latitude; "lon", longitude;
      "celsius", `Float (float_of_int tenths /. 10.);
      "humidity", (match humidity with Some percent -> `Int percent | None -> `Null);
      "sky", `String (Option.value sky ~default:"") ]
