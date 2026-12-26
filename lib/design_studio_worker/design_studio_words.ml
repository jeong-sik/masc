module Bytes = Design_studio_bytes
module Foundation = Design_studio_foundation

type part = { part : string; markup : string }
type picture = { called : string; media : string; bytes : string }

type t = {
  lang : string;
  foundation : Foundation.t option;
  sheet : string;
  parts : part list;
  pictures : picture list;
}

(* -- How they are written. -- *)

let spelled holds otherwise = Argument_shape.(checked (fun text -> if holds text then Ok text else Error otherwise) text)
let sha = spelled String_util.is_lowercase_sha256_hex "must be a SHA-256 in small hex digits"

let is_letter = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false
let is_digit = function '0' .. '9' -> true | _ -> false
let between least most text = least <= String.length text && String.length text <= most

let is_lang text = match String.split_on_char '-' text with
  | language :: more ->
    between 2 3 language && String.for_all is_letter language
    && List.for_all (fun word ->
        between 2 8 word && String.for_all (fun letter -> is_letter letter || is_digit letter) word) more
  | [] -> false

let is_part text = match Design_studio_address.words_of_a_name text with
  | Some (_ :: _ :: _) -> true
  | Some ([] | [ _ ]) | None -> false

let is_picture text =
  let is_first letter = is_letter letter || is_digit letter || letter = '_' || letter = '-' in
  is_first text.[0] && String.for_all (fun letter -> is_first letter || letter = '.' || letter = '/') text

let lang = spelled is_lang "must be a language such as ko or en-GB"
let part_name = spelled is_part "must be small letters and digits with a hyphen in between, such as bread-day"
let picture_name = spelled is_picture "must be letters from a to z, digits, dots and hyphens, such as loaf.webp"

(* -- As JSON. -- *)

let shape = Argument_shape.(
    let part = closed (
        let+ part = need "name" part_name and+ markup = need "text" sha in
        { part; markup }) in
    let picture = closed (
        let+ called = need "name" picture_name and+ media = need "type" text and+ bytes = need "bytes" sha in
        { called; media; bytes }) in
    closed (
      let+ lang = need "lang" lang and+ foundation = may "foundation" Foundation.shape and+ sheet = need "sheet" sha
      and+ parts = need "parts" (many part) and+ pictures = need "pictures" (many picture) in
      { lang; foundation; sheet; parts; pictures }))

let texts fields : Yojson.Safe.t = `Assoc (List.map (fun (key, text) -> key, `String text) fields)

let fields { lang; foundation; sheet; parts; pictures } : (string * Yojson.Safe.t) list =
  [ "lang", `String lang ]
  @ Option.to_list (Option.map (fun foundation -> "foundation", Foundation.to_json foundation) foundation)
  @ [ "sheet", `String sheet;
      "parts", `List (List.map (fun { part; markup } -> texts [ "name", part; "text", markup ]) parts);
      "pictures", `List (List.map (fun { called; media; bytes } ->
          texts [ "name", called; "type", media; "bytes", bytes ]) pictures) ]

let to_ask words ~order : Yojson.Safe.t =
  `Assoc (fields words @ [ "order", `List (List.map (fun name -> `String name) order) ])

(* -- Where they are kept. -- *)

let put kept words = Bytes.put kept (Yojson.Safe.to_string (`Assoc (fields words)))

let get kept name =
  let told why =
    let why = "the stored text " ^ why in
    prerr_endline (Printf.sprintf "Design Studio cannot read what a draft says, %s: %s" name why);
    why in
  match Bytes.get kept name with
  | Error why -> Error (told why)
  | Ok text ->
    (match Yojson.Safe.from_string text with
     | value -> Result.map_error (fun why -> told ("cannot be read: " ^ why)) (Argument_shape.read shape "a draft" value)
     | exception Yojson.Json_error why -> Error (told ("cannot be read: " ^ why)))
