open Radio_clock_laws

let ( let* ) = Result.bind

type entry = { air : playing; material : material; reading : bool }

let entry row =
  let* keys = Otoml.list_table_keys_result row in
  let attr key = Otoml.find_result row (Otoml.get_string ~strict:true) [ key ] in
  let optional key =
    if List.mem key keys then Result.map Option.some (attr key) else Ok None
  in
  if List.exists (fun k -> not (List.mem k [ "air"; "reading"; "material" ])) keys
  then Error "unknown station clock attribute"
  else
    let* air = attr "air" in
    let* air = Radio_clock_wire.Input.playing "station.air" (`String air) in
    let* tag = optional "material" in
    let* reading = optional "reading" in
    let* material =
      match tag with
      | None -> Ok M_other
      | Some "id" when air = PL_timed -> Ok M_id
      | Some "interlude" when air = PL_song -> Ok M_interlude
      | Some _ -> Error "invalid station clock material"
    in
    match reading with
    | None -> Ok { air; material; reading = false }
    | Some "unslotted" when air = PL_timed -> Ok { air; material; reading = true }
    | Some "chapter" when air = PL_song -> Ok { air; material; reading = true }
    | Some _ -> Error "invalid station reading rule"

let catalog =
  let* table = Otoml.Parser.from_string_result Radio_clock_material_data.script in
  let* keys = Otoml.list_table_keys_result table in
  let rec load acc = function
    | [] -> Ok acc
    | key :: rest ->
        let* row = Otoml.find_result table Fun.id [ key ] in
        let* value = entry row in
        load ((key, value) :: acc) rest
  in
  load [] keys

(* Slot and purpose remain in the station database. Only the possible
   material, not the missing context, can be checked from the log. *)
let classify action air station =
  let* entries = catalog in
  match station with
  | None ->
      if air = PL_news then Ok M_news
      else if action = A_timed then Ok M_id
      else Ok M_other
  | Some name ->
      match List.assoc_opt name entries with
      | None -> Error "unknown station category"
      | Some row when row.reading && air = PL_reading -> Ok M_other
      | Some row when row.air <> air -> Error "station category disagrees with the material on air"
      | Some row ->
          if action = A_song || action = A_timed then Ok row.material else Ok M_other
