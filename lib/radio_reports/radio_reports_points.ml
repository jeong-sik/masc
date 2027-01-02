module Digits = Radio_reports_digits
module Table = Radio_station.Table
module Stations = Map.Make (Int)

open Result.Syntax

type t = {
  number : int;
  name : string;
  at : (float * float) option;
}

let point (code, value) =
  let* number = match Digits.read ~least:2 ~most:3 code with
    | Some n when String.equal (string_of_int n) code -> Ok n
    | Some _ | None -> Table.error "Invalid KMA station number %s" code in
  let* row = Table.table code value in
  let* () = Table.only [ "name"; "latitude"; "longitude" ] row in
  let* name = Table.required Result.ok row "name" in
  if String.trim name = "" then Table.error "Station %s has no name" code
  else
    let+ at = match Table.find row "latitude", Table.find row "longitude" with
      | None, None -> Ok None
      | Some lat, Some lon ->
        (match Table.number_of lat, Table.number_of lon with
         | Some latitude, Some longitude when Float.abs latitude <= 90. && Float.abs longitude <= 180. ->
           Ok (Some (latitude, longitude))
         | (None | Some _), (None | Some _) -> Table.error "Invalid coordinates for station %s" code)
      | Some _, None | None, Some _ -> Table.error "Incomplete coordinates for station %s" code in
    { number; name; at }

let read text =
  let* root = Otoml_strings.parse text in
  let* table = Table.table "weather-points.toml" root in
  if List.is_empty table.fields then Error "No KMA observation points"
  else
    let+ points = Masc_result_list.map point table.fields in
    List.fold_left (fun stations point -> Stations.add point.number point stations) Stations.empty points

(* Only the bundled catalogue can supply names and coordinates. An invalid
   catalogue is a packaging error, distinct from an unknown observation. *)
let all = match read Radio_data.Weather_points.text with
  | Ok stations -> stations
  | Error reason -> invalid_arg ("weather-points.toml: " ^ reason)

let find number = Stations.find_opt number all
