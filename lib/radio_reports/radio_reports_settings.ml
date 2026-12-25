module Json = Addon_records.Json
module Text = Radio_station.Text

let ( let* ) = Result.bind
let most_bytes = 512 * 1024

(* The fields of a file, by name. *)
let fields path =
  let* text = Radio_station.File.read path ~most:most_bytes in
  match text with
  | None -> Ok None
  | Some text ->
    let* value = Json.of_string text in
    (match value with
     | `Assoc fields -> Ok (Some (List.sort (fun (a, _) (b, _) -> String.compare a b) fields))
     | _ -> Error (path ^ " is not an object"))

let channels names =
  let channel = function `String name -> Text.slug name | _ -> Error "a channel is named by its id" in
  Result.map (List.sort_uniq String.compare) (Masc_result_list.map channel names)

let weather_channels path =
  let* fields = fields path in
  match fields with
  | None -> Ok []
  | Some [ "channels", `List names; "version", `Int 1 ] -> channels names
  | Some _ -> Error (path ^ " takes version 1 and channels")

type traffic = {
  channels : string list;
  interval : int;
}

let traffic path =
  let* fields = fields path in
  match fields with
  | None -> Ok None
  | Some
      [ "channels", `List names; "interval_minutes", `Int minutes; "source", `String "seoul_topis";
        "version", `Int 1 ]
    when 5 <= minutes && minutes <= 1440 ->
    let* channels = channels names in
    Ok (if List.is_empty channels then None else Some { channels; interval = 60 * minutes })
  | Some _ -> Error (path ^ " takes version 1, source seoul_topis, channels and interval_minutes from 5 to 1440")
