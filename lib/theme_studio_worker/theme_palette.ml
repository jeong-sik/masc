module Shape = Argument_shape
open Result.Syntax

type t = {
  id : string;
  name : string;
  base : string;
  background : string;
  panel : string;
  text : string;
  accent : string;
  action : string;
}

type scheme = Dark | Light
type bases = (string * (string * scheme)) list

let bases ~schema json =
  let open Json_decode_fields in
  let* properties = required_object_field schema "properties" in
  let* base = required_object_field properties "base" in
  let* declared = require_string_list base "enum" in
  let* _ = object_fields ~context:"palette bases" ~required:["dark"; "light"] json in
  let* dark = require_string_list json "dark" in
  let* light = require_string_list json "light" in
  let all = List.sort String.compare (dark @ light) in
  if List.mem "dark" dark && List.mem "light" light
     && all = List.sort String.compare declared
     && all = List.sort_uniq String.compare all then
    let group scheme = List.map (fun name -> name, (name, scheme)) in
    Ok (group Dark dark @ group Light light)
  else Error "each declared palette base must belong to exactly one colour scheme"

let identifier =
  let alphanumeric = function 'a' .. 'z' | '0' .. '9' -> true | _ -> false in
  let allowed c = alphanumeric c || Char.equal c '-' in
  Shape.at_most 40 |> Shape.checked (fun id ->
      if alphanumeric id.[0] && String.for_all allowed id then Ok id
      else Error "must be a lowercase slug beginning with a letter or digit")

(* A generated name is plain display text. Only punctuation used inside
   names is admitted, excluding URL, markup and CSS delimiters. *)
let name_character scalar =
  match Uucp.Gc.general_category scalar with
  | `Ll | `Lm | `Lo | `Lt | `Lu | `Mc | `Me | `Mn | `Nd | `Nl | `No | `Pd | `So | `Zs -> true
  | `Pi | `Pf | `Po -> List.mem (Uchar.to_int scalar) [0x27; 0xb7; 0x2018; 0x2019]
  | `Cc | `Cf | `Cn | `Co | `Cs | `Pc | `Pe | `Ps | `Sc | `Sk | `Sm | `Zl | `Zp -> false

let display_name =
  Shape.at_most 60 |> Shape.checked (fun name ->
      let rec read index =
        if index = String.length name then Ok name
        else
          let scalar = String.get_utf_8_uchar name index in
          if name_character (Uchar.utf_decode_uchar scalar)
          then read (index + Uchar.utf_decode_length scalar)
          else Error "must be a plain display name" in
      (* The dashboard trims names on import, then compares the imported
         name to the row title. Keep both identical without rewriting it. *)
      if Shape.blank_at_an_end name then Error "has a blank at one end"
      else read 0)

let srgb byte =
  let c = float_of_int byte /. 255. in
  if c <= 0.04045 then c /. 12.92 else ((c +. 0.055) /. 1.055) ** 2.4

(* Every channel is a byte. The offset is included so dividing two values
   gives directional contrast, even against black. *)
let luminance rgb =
  let channel shift = srgb ((rgb lsr shift) land 0xff) in
  0.2126 *. channel 16 +. 0.7152 *. channel 8 +. 0.0722 *. channel 0 +. 0.05

let colour =
  let hex = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false in
  let invalid = Error "must be an sRGB colour in #RRGGBB" in
  Shape.text |> Shape.checked (fun value ->
      if String.length value <> 7 || value.[0] <> '#' then invalid
      else
        let digits = String.sub value 1 6 in
        if not (String.for_all hex digits) then invalid
        else match int_of_string_opt ("0x" ^ digits) with
          | Some rgb -> Ok (value, luminance rgb)
          | None -> invalid)

let contrast scheme paper ink =
  match scheme with Light -> paper /. ink | Dark -> ink /. paper

let of_json bases json =
  let fields =
    let open Shape in
    let+ id = need "id" identifier
    and+ name = need "name" display_name
    and+ base, scheme = need "base" (one_of bases)
    and+ background, page = need "background" colour
    and+ panel, card = need "panel" colour
    and+ text, body = need "text" colour
    and+ accent, highlight = need "accent" colour
    and+ action, button = need "action" colour in
    let legible surface =
      let ratio = contrast scheme surface in
      ratio body >= 7. && ratio highlight >= 4.5 && ratio button >= 4.5 in
    if legible page && legible card then
      Ok { id; name; base; background; panel; text; accent; action }
    else Error "palette has insufficient contrast or reversed colours" in
  let* checked = Shape.read (Shape.closed fields) "palette" json in
  checked

let to_json p : Yojson.Safe.t =
  `Assoc [ "id", `String p.id; "name", `String p.name; "base", `String p.base;
           "background", `String p.background; "panel", `String p.panel;
           "text", `String p.text; "accent", `String p.accent; "action", `String p.action ]
