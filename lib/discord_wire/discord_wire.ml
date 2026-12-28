module Snowflake = struct
  type t = int64

  let to_string id = Printf.sprintf "%Lu" id
  let max_digits = String.length (to_string Int64.minus_one)

  let of_string source =
    if String.length source > max_digits then None
    else
      match Int64.of_string_opt ("0u" ^ source) with
      | Some id when id <> 0L && String.equal (to_string id) source -> Some id
      | Some _ | None -> None

  let is_valid source = Option.is_some (of_string source)
end

module Emoji = struct
  (* Discord's ComponentEmojiForRequest and custom emoji names. *)
  let name_limit = 32

  let custom_name name =
    let length = String.length name in
    length >= 2 && length <= name_limit
    && String.for_all
         (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false)
         name

  (* UTS #51, ED-13 through ED-17 and Annex C.1. Consume a whole
     sequence without normalising it. Discord owns its emoji catalogue.
     https://unicode.org/reports/tr51/#def_emoji_sequence *)
  let unicode text =
    let length = String.length text in
    let next i =
      if i = length then None
      else
        let decoded = String.get_utf_8_uchar text i in
        Some (Uchar.utf_decode_uchar decoded, i + Uchar.utf_decode_length decoded)
    in
    let regional u = Uucp.Break.grapheme_cluster u = `RI in
    let keycap u =
      Uchar.is_char u
      && (match Uchar.to_char u with '0' .. '9' | '#' | '*' -> true | _ -> false)
    in
    let variation i =
      match next i with
      | Some (u, j) when Uchar.to_int u = 0xfe0f -> j
      | Some _ | None -> i
    in
    (* A subdivision flag consists of a black flag, one or more tag
       digits or lowercase letters, then CANCEL TAG. The 32 scalar limit
       includes both ends. Never accept invisible tags on arbitrary text. *)
    let flag_tag u =
      let code = Uchar.to_int u in
      (0xe0030 <= code && code <= 0xe0039) || (0xe0061 <= code && code <= 0xe007a)
    in
    let rec flag count i =
      match next i with
      | Some (u, j) when flag_tag u && count < 32 - 2 -> flag (count + 1) j
      | Some (u, j) -> Uchar.to_int u = 0xe007f && j = length
      | None -> false
    in
    (* A joiner keeps two pictographs in one grapheme (UAX #29, GB11).
       A keycap or a regional indicator cannot follow that joiner. *)
    let rec pictographs i =
      match next i with
      | Some (u, j) when Uucp.Emoji.is_emoji u && Uucp.Emoji.is_extended_pictographic u ->
        let after =
          match next j with
          | Some (v, k) when Uucp.Emoji.is_emoji_modifier_base u && Uucp.Emoji.is_emoji_modifier v -> k
          | Some _ | None -> variation j
        in
        (match next after with
         | None -> true
         | Some (v, k) -> Uchar.to_int v = 0x200d && pictographs k)
      | Some _ | None -> false
    in
    match next 0 with
    | Some (u, j) when regional u ->
      (match next j with Some (v, k) -> regional v && k = length | None -> false)
    | Some (u, j) when keycap u ->
      (* Both the fully qualified keycap and its unqualified form. *)
      (match next (variation j) with
       | Some (v, k) -> Uchar.to_int v = 0x20e3 && k = length
       | None -> false)
    | Some (u, j) when Uchar.to_int u = 0x1f3f4 ->
      (match next j with
       | Some (v, k) when flag_tag v -> flag 1 k
       | Some _ | None -> pictographs 0)
    | Some _ -> pictographs 0
    | None -> false

  let valid ~id ~name =
    match id with
    | Some id -> Snowflake.is_valid id && custom_name name
    | None -> unicode name
end

let max_files_per_message = 10
