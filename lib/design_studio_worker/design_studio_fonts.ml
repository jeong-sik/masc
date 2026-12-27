module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Shared = Design_studio_shared
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

let max_font_bytes = 20 * 1024 * 1024

let u16_be bytes i = (Char.code bytes.[i] lsl 8) lor Char.code bytes.[i + 1]

let u32_be bytes i =
  (Char.code bytes.[i] lsl 24)
  lor (Char.code bytes.[i + 1] lsl 16)
  lor (Char.code bytes.[i + 2] lsl 8)
  lor Char.code bytes.[i + 3]

let is_ttf_flavor s = String.equal s "\x00\x01\x00\x00" || String.equal s "true"
let is_otf_flavor s = String.equal s "OTTO"

let has_sfnt_directory bytes =
  let len = String.length bytes in
  if len < 12 then false
  else
    let num_tables = u16_be bytes 4 in
    num_tables > 0 && 12 + (num_tables * 16) <= len

let is_valid_woff2 bytes =
  let len = String.length bytes in
  if len < 48 || not (String.starts_with ~prefix:"wOF2" bytes) then false
  else
    let flavor = String.sub bytes 4 4 in
    let declared_len = u32_be bytes 8 in
    let num_tables = u16_be bytes 12 in
    let reserved = u16_be bytes 14 in
    (is_ttf_flavor flavor || is_otf_flavor flavor)
    && declared_len = len
    && num_tables > 0
    && reserved = 0

let detect_media bytes =
  let len = String.length bytes in
  if len < 12 then None
  else if is_valid_woff2 bytes then Some "font/woff2"
  else
    let magic = String.sub bytes 0 4 in
    if is_ttf_flavor magic && has_sfnt_directory bytes then Some "font/ttf"
    else if is_otf_flavor magic && has_sfnt_directory bytes then Some "font/otf"
    else None

let font (kit : Kit.t) { Tools.family; file; weight; italic } =
  let* content = Shared.file kit file in
  if String.length content > max_font_bytes then
    Error
      (Reply.Wrong
         (Printf.sprintf "%s is larger than %d MB, the limit for a font file." (Address.quoted file)
            (max_font_bytes / (1024 * 1024))))
  else
    match detect_media content with
    | None -> Error (Reply.Wrong (Address.quoted file ^ " is not a valid WOFF2, TTF or OTF font file."))
    | Some media ->
      let+ bytes = Kit.down (Bytes.put kit.kept content) in
      { Words.family; media; bytes; weight; italic }

let given kit = function
  | None -> Ok None
  | Some files -> Result.map Option.some (Masc_result_list.map (font kit) files)
