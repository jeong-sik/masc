module Bytes = Design_studio_bytes
module Foundation = Design_studio_foundation

type part = { part : string; markup : string }
type picture = { called : string; media : string; bytes : string }
type font = { family : string; media : string; bytes : string; weight : string option; italic : bool }

type t = {
  lang : string;
  foundation : Foundation.t option;
  sheet : string;
  parts : part list;
  pictures : picture list;
  fonts : font list;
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

let reserved_font_families =
  [ "serif"; "sans-serif"; "monospace"; "cursive"; "fantasy"; "system-ui"; "ui-serif"; "ui-sans-serif";
    "ui-monospace"; "ui-rounded"; "emoji"; "math"; "fangsong"; "inherit"; "initial"; "unset"; "revert";
    "revert-layer"; "default" ]

let is_font_family text =
  let len = String.length text in
  let is_edge letter = is_letter letter || is_digit letter in
  let is_inner letter = is_edge letter || letter = ' ' || letter = '-' || letter = '_' in
  between 1 80 text
  && is_edge text.[0]
  && is_edge text.[len - 1]
  && String.for_all is_inner text
  && not (List.mem (String.lowercase_ascii text) reserved_font_families)

let parse_weight_num text =
  if between 1 4 text && text.[0] <> '0' && String.for_all is_digit text then
    let n = int_of_string text in
    if n >= 1 && n <= 1000 then Some n else None
  else None

let is_font_weight text = match String.split_on_char ' ' text with
  | [ single ] -> Option.is_some (parse_weight_num single)
  | [ low; high ] ->
    (match parse_weight_num low, parse_weight_num high with
     | Some a, Some b -> a <= b
     | Some _, None | None, (Some _ | None) -> false)
  | [] | _ :: _ :: _ :: _ -> false

let lang = spelled is_lang "must be a language such as ko or en-GB"
let part_name = spelled is_part "must be small letters and digits with a hyphen in between, such as bread-day"
let picture_name = spelled is_picture "must be letters from a to z, digits, dots and hyphens, such as loaf.webp"
let font_family =
  spelled is_font_family "must be a CSS family name of letters, digits, spaces, hyphens or underscores, such as Pretendard"
let font_weight = spelled is_font_weight "must be a weight from 1 to 1000 or an ascending range, such as 400 or 100 900"

(* -- As JSON. -- *)

let shape = Argument_shape.(
    let part = closed (
        let+ part = need "name" part_name and+ markup = need "text" sha in
        { part; markup }) in
    let picture = closed (
        let+ called = need "name" picture_name and+ media = need "type" text and+ bytes = need "bytes" sha in
        { called; media; bytes }) in
    let font = closed (
        let+ family = need "family" font_family and+ media = need "type" text and+ bytes = need "bytes" sha
        and+ weight = may "weight" font_weight and+ italic = may "italic" flag in
        { family; media; bytes; weight; italic = Option.value italic ~default:false }) in
    closed (
      let+ lang = need "lang" lang and+ foundation = may "foundation" Foundation.shape and+ sheet = need "sheet" sha
      and+ parts = need "parts" (many part) and+ pictures = need "pictures" (many picture)
      and+ fonts = may "fonts" (many font) in
      { lang; foundation; sheet; parts; pictures; fonts = Option.value fonts ~default:[] }))

let texts fields : Yojson.Safe.t = `Assoc (List.map (fun (key, text) -> key, `String text) fields)

let font_json { family; media; bytes; weight; italic } : Yojson.Safe.t =
  `Assoc (
    [ "family", `String family; "type", `String media; "bytes", `String bytes ]
    @ Option.to_list (Option.map (fun w -> "weight", `String w) weight)
    @ (if italic then [ "italic", `Bool true ] else []))

let fields { lang; foundation; sheet; parts; pictures; fonts } : (string * Yojson.Safe.t) list =
  [ "lang", `String lang ]
  @ Option.to_list (Option.map (fun foundation -> "foundation", Foundation.to_json foundation) foundation)
  @ [ "sheet", `String sheet;
      "parts", `List (List.map (fun { part; markup } -> texts [ "name", part; "text", markup ]) parts);
      "pictures", `List (List.map (fun { called; media; bytes } ->
          texts [ "name", called; "type", media; "bytes", bytes ]) pictures) ]
  @ (match fonts with
     | [] -> []
     | _ :: _ -> [ "fonts", `List (List.map font_json fonts) ])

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
