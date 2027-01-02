open Radio_clock_laws

open Result.Syntax

type entry = { kind : string; air : playing; material : material; reading : reading_rule }

let entry row =
  let* keys = Otoml.list_table_keys_result row in
  let attr key = Otoml.find_result row (Otoml.get_string ~strict:true) [ key ] in
  let optional key =
    if List.mem key keys then Result.map Option.some (attr key) else Ok None
  in
  if List.exists (fun k -> not (List.mem k [ "kind"; "air"; "reading"; "material" ])) keys
  then Error "unknown station clock attribute"
  else
    let* kind = attr "kind" in
    let* air = attr "air" in
    let* air = Radio_clock_wire.Input.playing "station.air" (`String air) in
    let* tag = optional "material" in
    let* reading = optional "reading" in
    let* material =
      match tag with
      | None when air = PL_timed -> Error "missing timed station material"
      | None -> Ok M_other
      | Some "id" when air = PL_timed -> Ok M_id
      | Some "booking" when air = PL_timed -> Ok M_booking
      | Some "interlude" when air = PL_song -> Ok M_interlude
      | Some _ -> Error "invalid station clock material"
    in
    match reading with
    | None -> Ok { kind; air; material; reading = Ordinary }
    | Some "unslotted" when air = PL_timed -> Ok { kind; air; material; reading = Unslotted }
    | Some "chapter" when air = PL_song -> Ok { kind; air; material; reading = Chapter }
    | Some _ -> Error "invalid station reading rule"

let rec traverse f = function
  | [] -> Ok []
  | x :: rest ->
      let* value = f x in
      let* tail = traverse f rest in
      Ok (value :: tail)

let catalog =
  let* doc = Otoml.Parser.from_string_result Radio_data.Clock_material.text in
  let entries name read =
    let* section = Otoml.find_result doc Fun.id [ name ] in
    let* keys = Otoml.list_table_keys_result section in
    traverse (fun key ->
      let* value = read [ name; key ] in
      Ok (key, value)) keys
  in
  let* station = entries "station" (fun path ->
    let* row = Otoml.find_result doc Fun.id path in
    entry row)
  in
  let* unlabelled = entries "unlabelled" (fun path ->
    let* names = Otoml.find_result doc (Otoml.get_array (Otoml.get_string ~strict:true)) path in
    traverse (fun air -> Radio_clock_wire.Input.playing "unlabelled" (`String air)) names)
  in
  Ok (station, unlabelled)

let marked entries ~kind name =
  match List.assoc_opt name entries with
  | None -> Error "unknown station category"
  | Some row when row.kind <> kind -> Error "segment kind disagrees with station category"
  | Some row -> Ok row

let allowed unlabelled ~kind air =
  match List.assoc_opt kind unlabelled with
  | Some choices when List.mem air choices -> Ok air
  | Some _ | None -> Error "segment kind disagrees with unlabelled material"

let station ~kind ~name ~booked ~chapter =
  let* entries, _ = catalog in
  let* row = marked entries ~kind name in
  Option.to_result (station_sound row.air row.reading booked chapter)
    ~none:"segment purpose disagrees with station category"

let unlabelled ~kind air =
  let* _, choices = catalog in
  allowed choices ~kind air

(* Slot and purpose remain in the station database. Only the possible
   material, not the missing context, can be checked from the log. *)
let classify ~kind action air station =
  let* entries, unlabelled = catalog in
  match station with
  | None ->
      let* air = allowed unlabelled ~kind air in
      if air = PL_news then Ok M_news
      else if action = A_timed then Ok M_id
      else Ok M_other
  | Some name ->
      let* row = marked entries ~kind name in
      if row.reading <> Ordinary && air = PL_reading then Ok M_other
      else if row.air <> air then Error "station category disagrees with the material on air"
      else if action = A_song || action = A_timed then Ok row.material else Ok M_other
