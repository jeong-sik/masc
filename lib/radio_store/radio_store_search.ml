module Database = Radio_store_database
module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Song = Radio_store_song
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax

(* -- Words. They are compared by their letters and digits, in one case. -- *)

let normal text =
  let kept = Buffer.create (String.length text) in
  List.iter (fun scalar -> if Text.letter_or_number scalar then Buffer.add_utf_8_uchar kept scalar)
    (Text.scalars (Text.folded text));
  Buffer.contents kept

let words text =
  let word = Buffer.create 16 in
  let finished found =
    let read = Buffer.contents word in
    Buffer.clear word;
    if read = "" then found else read :: found in
  let found = List.fold_left (fun found scalar ->
      if Uucp.White.is_white_space scalar then finished found
      else (Buffer.add_utf_8_uchar word scalar; found)) [] (Text.scalars text) in
  List.filter (fun word -> word <> "") (List.rev_map normal (finished found))

let is_ascii = String.for_all (fun c -> Char.code c < 128)

module Terms = Set.Make (String)

type matching = {
  ignore_with_other_terms : Terms.t;
  minimum_ascii_length : int;
  whole_ascii_through : int;
  rank_line_bytes : int;
}

let read_matching document =
  let module Table = Radio_station.Table in
  let* document = Otoml.Parser.from_string_result document in
  let* fields = Table.table "catalogue-search.toml" document in
  let* () = Table.only [ "minimum_ascii_length"; "whole_ascii_through"; "ignore_with_other_terms";
                         "rank_timeout_seconds"; "rank_line_bytes" ] fields in
  let count name =
    match Option.bind (Table.find fields name) Table.whole_of with
    | Some n when n >= 0 -> Ok n
    | None | Some _ -> Table.error "%s must be a nonnegative integer" name in
  let* minimum_ascii_length = count "minimum_ascii_length" in
  let* whole_ascii_through = count "whole_ascii_through" in
  let* seconds = count "rank_timeout_seconds" in
  let* rank_line_bytes = count "rank_line_bytes" in
  let* () = if seconds > 0 && rank_line_bytes > 0 then Ok () else Error "Expected positive ranking limits" in
  let term word =
    if word <> "" && String.equal (normal word) word then Ok word
    else Error "expected a nonempty, folded word of letters and digits" in
  let* () = match Table.find fields "ignore_with_other_terms" with
    | Some _ -> Ok ()
    | None -> Error "missing ignore_with_other_terms" in
  let+ ignored = Table.texts term fields "ignore_with_other_terms" in
  { ignore_with_other_terms = Terms.of_list ignored; minimum_ascii_length; whole_ascii_through; rank_line_bytes }

let matching =
  match read_matching Radio_data.Catalogue_search.text with
  | Ok rules -> rules
  | Error why -> invalid_arg ("catalogue-search.toml: " ^ why)

let rank_line_bytes = matching.rank_line_bytes

let says word =
  not (Terms.mem word matching.ignore_with_other_terms) &&
  (not (is_ascii word) || String.length word >= matching.minimum_ascii_length)

(* The input can hold both dotted initials and names next to another
   script. Keep the initials and collect runs of Latin letters, marks and
   digits. An accent never exposes the middle of a Latin name as a word. *)
let short_words text =
  let word = Buffer.create 16 in
  let finish found =
    if Buffer.length word = 0 then found
    else (
      let term = Buffer.contents word in
      Buffer.clear word;
      Terms.add term found) in
  let same_word scalar =
    match Uucp.Gc.general_category scalar with
    | `Mn | `Mc | `Me -> Buffer.length word > 0
    | `Nd -> true
    | _ -> Uucp.Script.script scalar = `Latn && Text.letter_or_number scalar in
  let add found scalar =
    if same_word scalar then (Buffer.add_utf_8_uchar word scalar; found)
    else finish found in
  finish (List.fold_left add (Terms.of_list (words text)) (Text.scalars (Text.folded text)))

let rank ~needle ~single ~asked text =
  let all = normal text in
  let apart = lazy (short_words text) in
  let has word =
    if is_ascii word && String.length word <= matching.whole_ascii_through then Terms.mem word (Lazy.force apart)
    else Json.contains all ~sub:word in
  let whole = if single then has needle else Json.contains all ~sub:needle in
  Laws.rank_of whole (List.map has asked)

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

let ranked needle query rows =
  let terms = words query in
  let single = List.compare_length_with terms 1 = 0 in
  let asked = Laws.looked_for says terms in
  let ranked = List.filter_map (fun (item, text) ->
      Option.map (fun rank -> rank, item) (rank ~needle ~single ~asked text)) rows in
  let order (a, _) (b, _) = if Laws.before a b then -1 else if Laws.before b a then 1 else 0 in
  List.map snd (List.stable_sort order ranked)

let validate_matching document = Result.map ignore (read_matching document)

let positions ~query labels =
  let rows = List.mapi (fun index label -> index, label) labels in
  match normal query with
  | "" -> List.map fst rows
  | needle -> ranked needle query rows

let songs db ?source query =
  match normal query with
  | "" -> Tracks.recent db ?source ~most:max_int ~without:[] ()
  | needle ->
    let* rows = texts db source in
    Tracks.by_ids db (ranked needle query rows)

(* An offer needs a decodable public record. Reject only that candidate,
   before ranking or taking the page. SQL errors still leave [Database.rows]
   as errors, including a missing column in an incompatible catalogue. *)
type 'a selection = { selected : 'a; unreadable : int }

let public_candidate row first =
  let valid = String.is_valid_utf_8 in
  let label = function Some value -> valid value | None -> true in
  match Song.public_at row first with
  | Ok (Some song) when valid song.artist && valid song.title && valid song.address
                        && label song.channel && label song.album -> Some song
  | Ok _ | Error _ -> None

let selection rows =
  let selected, unreadable = List.fold_left (fun (kept, count) -> function
      | Some row -> row :: kept, count
      | None -> kept, count + 1) ([], 0) rows in
  { selected = List.rev selected; unreadable }

let public_link db id =
  let+ rows = Database.rows db
      ("SELECT " ^ Song.public_columns ^ " FROM tracks t WHERE t.id = ?")
      [ Db.text (Track.to_string id) ] (fun row -> Ok (public_candidate row 0)) in
  let { selected; unreadable } = selection rows in
  { selected = List.nth_opt selected 0; unreadable }

(* One read captures the searchable words and their public credits. Tags
   help match a name but never appear in an offer. Older catalogues can
   have unreadable tags, in which case only the public names are indexed. *)
let public_matches db ~most query =
  let read row =
    let song = public_candidate row 1 in
    Ok (Option.map (fun (item : Song.t) ->
        let names = [item.artist; item.title; Option.value item.channel ~default:""] in
        let words = match Radio_store_column.texts_at row 0 with
          | Ok tags -> names @ List.filter String.is_valid_utf_8 tags
          | Error _ -> names in
        item, String.concat " " words) song) in
  let+ rows = Database.rows db
      ("SELECT t.tags_json," ^ Song.public_columns ^ " FROM tracks t ORDER BY t.added_at DESC") [] read in
  let { selected = rows; unreadable } = selection rows in
  let matches = match normal query with
    | "" -> List.map fst rows
    | needle -> ranked needle query rows in
  { selected = List.take most matches; unreadable }
