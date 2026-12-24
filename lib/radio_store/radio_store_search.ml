module Database = Radio_store_database
module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

let ( let* ) = Result.bind

(* -- Words. They are compared by their letters and digits, in one case. -- *)

let scalars text =
  let rec from at kept =
    if at >= String.length text then List.rev kept
    else
      let decoded = String.get_utf_8_uchar text at in
      from (at + Uchar.utf_decode_length decoded) (Uchar.utf_decode_uchar decoded :: kept) in
  from 0 []

let counts scalar =
  match Uucp.Gc.general_category scalar with
  | `Ll | `Lm | `Lo | `Lt | `Lu -> true
  | `Cc | `Cf | `Cn | `Co | `Cs | `Mc | `Me | `Mn | `Nd | `Nl | `No | `Pc | `Pd | `Pe | `Pf | `Pi | `Po | `Ps
  | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs ->
    (match Uucp.Num.numeric_type scalar with
     | `De | `Di | `Nu -> true
     | `None -> false)

let normal text =
  let kept = Buffer.create (String.length text) in
  let keep scalar = if counts scalar then Buffer.add_utf_8_uchar kept scalar in
  List.iter (fun scalar ->
    match Uucp.Case.Fold.fold scalar with
    | `Self -> keep scalar
    | `Uchars folded -> List.iter keep folded) (scalars text);
  Buffer.contents kept

let words text =
  let word = Buffer.create 16 in
  let finished found =
    let read = Buffer.contents word in
    Buffer.clear word;
    if read = "" then found else read :: found in
  let found = List.fold_left (fun found scalar ->
      if Uucp.White.is_white_space scalar then finished found
      else (Buffer.add_utf_8_uchar word scalar; found)) [] (scalars text) in
  List.filter (fun word -> word <> "") (List.rev_map normal (finished found))

let is_ascii = String.for_all (fun c -> Char.code c < 128)

(* What many titles have and nobody looks for. *)
let fillers =
  [ "the"; "and"; "for"; "with"; "from"; "of"; "in"; "on"; "to"; "at"; "by"; "ost"; "mv"; "official"; "audio";
    "video"; "lyrics"; "live"; "version" ]

let says word = not (List.mem word fillers) && not (is_ascii word && String.length word < 2)

(* -- Songs. A short Latin word is looked for alone: many others hold it. -- *)

let short = 3

let rank ~needle ~asked text =
  let all = normal text in
  let apart = lazy (words text) in
  let has word =
    if is_ascii word && String.length word <= short then List.mem word (Lazy.force apart)
    else Json.contains all ~sub:word in
  Laws.rank_of (Json.contains all ~sub:needle) (List.map has asked)

let texts db source =
  let condition, values = match source with
    | None -> "", []
    | Some source -> " WHERE source = ?", [ Db.text (Track.source_to_string source) ] in
  Database.rows db
    (Printf.sprintf "SELECT id, artist, title, channel, tags_json FROM tracks%s ORDER BY added_at DESC" condition)
    values
    (fun row ->
      let* id = Result.bind (Db.text_at row 0) Track.of_string in
      let* artist = Db.text_at row 1 in
      let* title = Db.text_at row 2 in
      let* channel = Db.text_at row 3 in
      let* tags = Radio_store_column.texts_at row 4 in
      Ok (id, String.concat " " (artist :: title :: channel :: tags)))

let songs db ?source query =
  match normal query with
  | "" -> Tracks.recent db ?source ~most:max_int ~without:[] ()
  | needle ->
    let asked = Laws.looked_for says (words query) in
    let* texts = texts db source in
    let ranked = List.filter_map (fun (id, text) ->
        Option.map (fun rank -> rank, id) (rank ~needle ~asked text)) texts in
    let order (a, _) (b, _) = if Laws.before a b then -1 else if Laws.before b a then 1 else 0 in
    Tracks.by_ids db (List.map snd (List.stable_sort order ranked))
