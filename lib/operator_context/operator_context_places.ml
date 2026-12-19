(* See the interface. *)

type place =
  { name : string
  ; latitude : float
  ; longitude : float
  ; radius_m : float
  }

type key =
  | Name
  | Latitude
  | Longitude
  | Radius_m

type invalid =
  | Blank_name
  | Name_not_utf_8
  | Outside_range of key

(* The bounds of WGS 84 degrees, which the Geolocation API reports. *)
let latitude_bound = 90.0
let longitude_bound = 180.0

let latitude_in_range value =
  Float.is_finite value && Float.abs value <= latitude_bound
;;

let longitude_in_range value =
  Float.is_finite value && Float.abs value <= longitude_bound
;;

(* -0.0 is written as -0, which TOML reads back as the integer 0: adding
   +0.0 makes it +0.0 first, so the place's digest stays the same after a
   save. *)
let without_negative_zero value = value +. 0.0

let make ~name ~latitude ~longitude ~radius_m =
  let name = String.trim name in
  let latitude = without_negative_zero latitude in
  let longitude = without_negative_zero longitude in
  if String.equal name ""
  then Error Blank_name
  else if not (String.is_valid_utf_8 name)
  then Error Name_not_utf_8
  else if not (latitude_in_range latitude)
  then Error (Outside_range Latitude)
  else if not (longitude_in_range longitude)
  then Error (Outside_range Longitude)
  else if not (Float.is_finite radius_m && radius_m > 0.0)
  then Error (Outside_range Radius_m)
  else Ok { name; latitude; longitude; radius_m }
;;

type error =
  | Not_toml of { parser_message : string }
  | Unknown_top_level_key of { key : string }
  | Not_a_place_list
  | Unknown_key of { entry : int; key : string }
  | Missing_key of { entry : int; key : key }
  | Wrong_type of { entry : int; key : key }
  | Empty_name of { entry : int }
  | Name_not_utf_8 of { entry : int }
  | Duplicate_name of { name : string }
  | Out_of_range of { entry : int; key : key }

let place_table_key = "place"

let key_of_name = function
  | "name" -> Some Name
  | "latitude" -> Some Latitude
  | "longitude" -> Some Longitude
  | "radius_m" -> Some Radius_m
  | (_ : string) -> None
;;

let name_of_key = function
  | Name -> "name"
  | Latitude -> "latitude"
  | Longitude -> "longitude"
  | Radius_m -> "radius_m"
;;

type fields =
  { name : string option
  ; latitude : float option
  ; longitude : float option
  ; radius_m : float option
  }

let no_fields = { name = None; latitude = None; longitude = None; radius_m = None }

let number = function
  | Otoml.TomlInteger value -> Some (Float.of_int value)
  | Otoml.TomlFloat value -> Some value
  | Otoml.TomlString _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ -> None
;;

let text = function
  | Otoml.TomlString value -> Some value
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ -> None
;;

let add_field ~entry fields (name, value) =
  let wrong key = Error (Wrong_type { entry; key }) in
  match key_of_name name with
  | None -> Error (Unknown_key { entry; key = name })
  | Some Name -> (
    match text value with
    | Some name -> Ok { fields with name = Some name }
    | None -> wrong Name)
  | Some Latitude -> (
    match number value with
    | Some latitude -> Ok { fields with latitude = Some latitude }
    | None -> wrong Latitude)
  | Some Longitude -> (
    match number value with
    | Some longitude -> Ok { fields with longitude = Some longitude }
    | None -> wrong Longitude)
  | Some Radius_m -> (
    match number value with
    | Some radius_m -> Ok { fields with radius_m = Some radius_m }
    | None -> wrong Radius_m)
;;

let place_of_fields ~entry = function
  | { name = None; _ } -> Error (Missing_key { entry; key = Name })
  | { latitude = None; _ } -> Error (Missing_key { entry; key = Latitude })
  | { longitude = None; _ } -> Error (Missing_key { entry; key = Longitude })
  | { radius_m = None; _ } -> Error (Missing_key { entry; key = Radius_m })
  | { name = Some name; latitude = Some latitude; longitude = Some longitude; radius_m = Some radius_m }
    -> (
    match make ~name ~latitude ~longitude ~radius_m with
    | Ok place -> Ok place
    | Error Blank_name -> Error (Empty_name { entry })
    | Error Name_not_utf_8 -> Error (Name_not_utf_8 { entry })
    | Error (Outside_range key) -> Error (Out_of_range { entry; key }))
;;

let place_of_entry ~entry table =
  let rec gather fields = function
    | [] -> place_of_fields ~entry fields
    | field :: rest -> Result.bind (add_field ~entry fields field) (fun fields -> gather fields rest)
  in
  gather no_fields table
;;

let table_fields = function
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> Some fields
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> None
;;

(* [[place]] tables, or the same list written inline as [place = [{...}]]. *)
let entry_tables = function
  | Otoml.TomlTableArray entries | Otoml.TomlArray entries ->
    let tables = List.filter_map table_fields entries in
    if List.compare_lengths tables entries = 0 then Some tables else None
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ -> None
;;

let places_of_entries tables =
  let rec gather entry seen places = function
    | [] -> Ok (List.rev places)
    | table :: rest ->
      Result.bind (place_of_entry ~entry table) (fun (place : place) ->
        if List.exists (String.equal place.name) seen
        then Error (Duplicate_name { name = place.name })
        else gather (entry + 1) (place.name :: seen) (place :: places) rest)
  in
  gather 1 [] [] tables
;;

let places_of_top fields =
  let rec gather found = function
    | [] -> Ok found
    | (key, value) :: rest ->
      if String.equal key place_table_key
      then (
        match entry_tables value with
        | Some tables -> gather tables rest
        | None -> Error Not_a_place_list)
      else Error (Unknown_top_level_key { key })
  in
  Result.bind (gather [] fields) places_of_entries
;;

let parse source =
  match Otoml_strings.parse source with
  | Error parser_message -> Error (Not_toml { parser_message })
  | Ok document -> (
    match table_fields document with
    | Some fields -> places_of_top fields
    | None -> Error (Not_toml { parser_message = "the document is not a table" }))
;;

(* A TOML basic string: quote, backslash and control characters escaped. *)
let basic_string value =
  let buffer = Buffer.create (String.length value + 2) in
  Buffer.add_char buffer '"';
  String.iter
    (function
      | '"' -> Buffer.add_string buffer "\\\""
      | '\\' -> Buffer.add_string buffer "\\\\"
      | '\n' -> Buffer.add_string buffer "\\n"
      | '\t' -> Buffer.add_string buffer "\\t"
      | '\r' -> Buffer.add_string buffer "\\r"
      | ('\000' .. '\031' | '\127') as control ->
        Printf.bprintf buffer "\\u%04X" (Char.code control)
      | other -> Buffer.add_char buffer other)
    value;
  Buffer.add_char buffer '"';
  Buffer.contents buffer
;;

(* Seventeen significant digits read back as the same double. The value is
   finite, so the text is a TOML integer or float. *)
let number_text value = Printf.sprintf "%.17g" value

let encode places =
  places
  |> List.map (fun (place : place) ->
    String.concat ""
      [ "[[place]]\n"
      ; Printf.sprintf "%s = %s\n" (name_of_key Name) (basic_string place.name)
      ; Printf.sprintf "%s = %s\n" (name_of_key Latitude) (number_text place.latitude)
      ; Printf.sprintf "%s = %s\n" (name_of_key Longitude) (number_text place.longitude)
      ; Printf.sprintf "%s = %s\n" (name_of_key Radius_m) (number_text place.radius_m)
      ])
  |> String.concat "\n"
;;

let upsert (place : place) places =
  let same (other : place) = String.equal other.name place.name in
  if List.exists same places
  then List.map (fun other -> if same other then place else other) places, true
  else places @ [ place ], false
;;

let remove ~name places =
  let name = String.trim name in
  let kept = List.filter (fun (place : place) -> not (String.equal place.name name)) places in
  if List.compare_lengths kept places = 0 then None else Some kept
;;
