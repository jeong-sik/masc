module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Text = Radio_station.Text

open Result.Syntax

(* Check the first non-space character, but keep every space in the cell. *)
let formula_marks = Text.scalars "=-+@＝－＋＠"

let protect text =
  match Json.stripped text with
  | "" -> text
  | trimmed ->
    let first = Uchar.utf_decode_uchar (String.get_utf_8_uchar trimmed 0) in
    if List.exists (Uchar.equal first) formula_marks then "'" ^ text else text

(* Intlit can exceed a machine integer. Only a decimal integer may bypass
   formula protection, even if a caller constructed the JSON directly. *)
let integer literal =
  let digits =
    if String.length literal > 0 && literal.[0] = '-' then String.drop_first 1 literal else literal in
  if digits <> "" && (String.length digits = 1 || digits.[0] <> '0') && String.for_all Char.Ascii.is_digit digits
  then Ok literal
  else Error "Invalid integer in the daily CSV"

let cell _ : Yojson.Safe.t -> (string, string) result = function
  | `Null -> Ok ""
  | `String text -> Ok (protect text)
  | `Intlit digits -> integer digits
  | (`Bool _ | `Int _ | `Float _) as number -> Ok (Json.str number)
  | `Assoc _ | `List _ -> Error "A daily CSV cell must be a scalar"

let field out text =
  if String.exists (function ',' | '"' | '\r' | '\n' -> true | _ -> false) text then begin
    Buffer.add_char out '"';
    String.iter (function '"' -> Buffer.add_string out "\"\"" | c -> Buffer.add_char out c) text;
    Buffer.add_char out '"'
  end else Buffer.add_string out text

let record out = function
  | [ "" ] -> Buffer.add_string out "\"\"\r\n"
  | fields ->
    List.iteri (fun i text ->
      if i > 0 then Buffer.add_char out ',';
      field out text) fields;
    Buffer.add_string out "\r\n"

let csv : Yojson.Safe.t -> (string, string) result = function
  | `List [ labels; `List rows ] ->
    let* headers = Fields.as_list Fields.as_text "daily CSV headers" labels in
    let out = Buffer.create 256 in
    Buffer.add_utf_8_uchar out Uchar.bom;
    record out headers;
    let row value =
      let* cells = Fields.as_list cell "daily CSV row" value in
      if List.compare_lengths headers cells <> 0 then Error "Daily CSV row does not match its columns"
      else Ok (record out cells) in
    let+ () = Masc_result_list.iter row rows in
    Buffer.contents out
  | `List _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    Error "A daily CSV sheet requires headers and rows"

let add ~mtime archive path contents =
  let* file = Zipc.File.deflate_of_binary_string contents
              |> Result.map_error (fun _ -> "Could not compress a daily file") in
  let+ member = Zipc.Member.make ~mtime ~path (Zipc.Member.File file)
                |> Result.map_error (fun _ -> "Could not create a daily ZIP entry") in
  Zipc.add member archive

let index = "index.html"

let rec sheets ~mtime archive = function
  | [] -> Zipc.to_binary_string ~first:index archive
          |> Result.map_error (fun _ -> "Could not encode the daily ZIP")
  | (path, data) :: rest ->
    match String.split_on_char '.' path with
    | [ stem; "csv" ] when Result.is_ok (Text.slug stem) ->
      let* contents = csv data in
      let* archive = add ~mtime archive path contents in
      sheets ~mtime archive rest
    | _ -> Error "A daily CSV name requires a station slug and the .csv suffix"

(* ZIP stores a wall time without a zone. Zipc encodes the UTC fields of
   its argument. Apply the station's offset at this instant exactly once
   and check the resulting local year before Zipc can clamp it. *)
let local_mtime ~timezone ~at =
  let invalid = Error "The edition time cannot be represented in a ZIP entry" in
  match Ptime.of_float_s (float_of_int at) with
  | None -> invalid
  | Some _ ->
    let* zone = Result.map_error (fun _ -> "Unknown station time zone") (Iana_zone.load timezone) in
    let wall = at + Iana_zone.offset_seconds zone at in
    match Ptime.of_float_s (float_of_int wall) with
    | None -> invalid
    | Some stamp ->
      let year, _, _ = Ptime.to_date stamp in
      if year < 1980 || year > 2107 then invalid else Ok wall

let make ~timezone ~at ~html input =
  let* mtime = local_mtime ~timezone ~at in
  if not (String.is_valid_utf_8 html) then Error "Invalid UTF-8 in the daily page"
  else
    let invalid = function
      | Json.Repeated_key _ -> "A daily CSV name occurs twice"
      | Json.Not_utf8 -> "Invalid UTF-8 in the daily sheets"
      | Json.Not_finite _ -> "A daily CSV number must be finite" in
    let* () = Result.map_error invalid (Json.writable input) in
    Fields.as_object (fun files ->
      let* archive = add ~mtime Zipc.empty index html in
      sheets ~mtime archive files) "daily sheets" input
