open Result.Syntax

(* A binding can refer to a resource on the host. Keep that check here,
   outside the pure validator shared with tool arguments and model output.
   Only direct string properties can opt in. Other formats, misplaced keys
   and duplicate members still reach the ordinary schema checks. *)
let shape schema =
  let* fields = Lane_addon_json.object_ schema in
  match List.assoc_opt "properties" fields with
  | Some (`Assoc properties) ->
      let extract zones = function
        | name, `Assoc rules
          when List.assoc_opt "type" rules = Some (`String "string")
            && List.assoc_opt "format" rules = Some (`String "iana-time-zone") ->
            name :: zones, (name, `Assoc (List.remove_assoc "format" rules))
        | property -> zones, property in
      let zones, properties = List.fold_left_map extract [] properties in
      let fields = ("properties", `Assoc properties) :: List.remove_assoc "properties" fields in
      Ok (`Assoc fields, List.rev zones)
  | None | Some _ -> Ok (schema, [])

let validate_schema schema =
  let* schema, (_ : string list) = shape schema in
  let* () = Lane_addon_action.validate_value_schema schema in
  let* fields = Lane_addon_json.object_ schema in
  if List.assoc_opt "type" fields = Some (`String "object") then Ok ()
  else Error "binding_schema must describe an object"

let validate ~schema binding =
  let* schema, zones = shape schema in
  let* binding = Lane_addon_action.validate_input ~schema ~name:"lane binding" binding in
  let* values = Lane_addon_json.object_ binding in
  Masc_result_list.iter (fun field ->
    match List.assoc_opt field values with
    | None -> Ok () (* A required property was already checked above. *)
    | Some (`String zone) when Result.is_ok (Iana_zone.load zone) -> Ok ()
    | Some _ -> Error ("binding." ^ field ^ " must name an IANA time zone, such as Asia/Seoul"))
    zones
