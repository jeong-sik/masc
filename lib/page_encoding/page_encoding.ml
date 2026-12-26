module Tables = Page_encoding_tables

type t =
  | Utf_8
  | Utf_16be
  | Utf_16le
  | Table of string

(* https://encoding.spec.whatwg.org/#names-and-labels *)
let of_name name =
  match String.lowercase_ascii name with
  | "unicode-1-1-utf-8" | "unicode11utf8" | "unicode20utf8" | "utf-8" | "utf8" | "x-unicode20utf8" ->
    Some Utf_8
  | "unicodefffe" | "utf-16be" -> Some Utf_16be
  | "csunicode" | "iso-10646-ucs-2" | "ucs-2" | "unicode" | "unicodefeff" | "utf-16" | "utf-16le" ->
    Some Utf_16le
  | "cseuckr" | "csksc56011987" | "euc-kr" | "iso-ir-149" | "korean" | "ks_c_5601-1987"
  | "ks_c_5601-1989" | "ksc5601" | "ksc_5601" | "windows-949" -> Some (Table Tables.euc_kr)
  | "chinese" | "csgb2312" | "csiso58gb231280" | "gb2312" | "gb_2312" | "gb_2312-80" | "gbk"
  | "iso-ir-58" | "x-gbk" -> Some (Table Tables.gbk)
  | "big5" | "big5-hkscs" | "cn-big5" | "csbig5" | "x-x-big5" -> Some (Table Tables.big5)
  | "csshiftjis" | "ms932" | "ms_kanji" | "shift-jis" | "shift_jis" | "sjis" | "windows-31j"
  | "x-sjis" -> Some (Table Tables.shift_jis)
  | "cp1251" | "windows-1251" | "x-cp1251" -> Some (Table Tables.windows_1251)
  | "ansi_x3.4-1968" | "ascii" | "cp1252" | "cp819" | "csisolatin1" | "ibm819" | "iso-8859-1"
  | "iso-ir-100" | "iso8859-1" | "iso88591" | "iso_8859-1" | "iso_8859-1:1987" | "l1" | "latin1"
  | "us-ascii" | "windows-1252" | "x-cp1252" -> Some (Table Tables.windows_1252)
  | "csisolatin9" | "iso-8859-15" | "iso8859-15" | "iso885915" | "iso_8859-15" | "l9" ->
    Some (Table Tables.iso_8859_15)
  | _ -> None

let characters line =
  let rec from at read =
    if at >= String.length line then Array.of_list (List.rev read)
    else
      let decoded = String.get_utf_8_uchar line at in
      from (at + Uchar.utf_decode_length decoded) (Uchar.utf_decode_uchar decoded :: read)
  in
  from 0 []

let first_beyond_ascii = 0x80
let first_second_byte = 0x40
let no_letter = Uchar.of_char '.'

(* The first line of a table has the letters of single bytes, from 0x80 on. Line
   [n] after it has the letters of two bytes, the first of which is [0x80 + n], by
   the second, from 0x40 on. A [.] is a place without a letter. An empty line is a
   byte that starts no letter. U+FFFD is a letter that nobody can read: a control
   code, or one that Unicode leaves for private use. *)
let read_table table bytes =
  let lines = String.split_on_char '\n' table |> List.map characters |> Array.of_list in
  let letter_at place letters =
    if place < 0 || place >= Array.length letters || Uchar.equal letters.(place) no_letter
    then None
    else Some letters.(place)
  in
  let length = String.length bytes in
  let text = Buffer.create length in
  let rec read at =
    if at < length then
      match bytes.[at] with
      | '\x00' .. '\x7F' as ascii ->
        Buffer.add_char text ascii;
        read (at + 1)
      | first ->
        let line = Char.code first - first_beyond_ascii in
        let pairs = if line > 0 && line < Array.length lines then lines.(line) else [||] in
        (match letter_at line lines.(0) with
         | Some letter ->
           Buffer.add_utf_8_uchar text letter;
           read (at + 1)
         | None when Array.length pairs = 0 || at + 1 = length ->
           Buffer.add_utf_8_uchar text Uchar.rep;
           read (at + 1)
         | None ->
           let second = bytes.[at + 1] in
           (match letter_at (Char.code second - first_second_byte) pairs with
            | Some letter ->
              Buffer.add_utf_8_uchar text letter;
              read (at + 2)
            | None ->
              Buffer.add_utf_8_uchar text Uchar.rep;
              (* An ASCII byte is read once more for itself. It can be the [<]
                 of the tag after a letter that was cut in two. *)
              read (if Char.Ascii.is_valid second then at + 1 else at + 2)))
  in
  read 0;
  Buffer.contents text

let read_utf_16 character_at bytes =
  let text = Buffer.create (String.length bytes) in
  let rec read at =
    if at < String.length bytes then (
      let decoded = character_at bytes at in
      Buffer.add_utf_8_uchar text (Uchar.utf_decode_uchar decoded);
      read (at + Uchar.utf_decode_length decoded))
  in
  read 0;
  Buffer.contents text

let read encoding bytes =
  match encoding with
  | Utf_8 -> bytes
  | Utf_16be -> read_utf_16 String.get_utf_16be_uchar bytes
  | Utf_16le -> read_utf_16 String.get_utf_16le_uchar bytes
  | Table table -> read_table table bytes

(* The word after [name] and "=", as in [text/html; charset=EUC-KR] and
   [<?xml version="1.0" encoding="EUC-KR"?>]. *)
let value_of name text =
  let quote_or_space = function '"' | '\'' | ' ' | '\t' | '\r' | '\n' -> true | _ -> false in
  let ends byte = quote_or_space byte || Char.equal byte ';' in
  match String.split_first ~sep:name (String.lowercase_ascii text) with
  | None -> None
  | Some (_, after) ->
    (match String.split_first ~sep:"=" after with
     | Some (between, value) when String_util.is_blank between ->
       value
       |> String.drop_first_while quote_or_space
       |> String.take_first_while (Fun.negate ends)
       |> String_util.trim_nonempty
     | Some _ | None -> None)

let named_in_meta meta =
  let attribute name =
    Option.bind (Markup_document.attribute name meta) String_util.trim_nonempty
  in
  match attribute "charset", attribute "http-equiv", attribute "content" with
  | (Some _ as name), _, _ -> name
  | None, Some header, Some value when String_util.equals_ci header "content-type" ->
    value_of "charset" value
  | None, _, _ -> None

(* The tags of a page are ASCII in every encoding that it can name inside itself.
   They are read here without its letters, because a parser that takes the bytes
   of a letter for the start of another takes the [<] after them along. The
   doctype makes the parser read a page that starts with [<meta>] as a page. *)
let named_in_markup bytes =
  let tags = String.map (fun byte -> if Char.Ascii.is_valid byte then byte else ' ') bytes in
  let head = Markup_document.html_head ("<!DOCTYPE html>" ^ tags) in
  match List.find_map named_in_meta (Markup_document.elements_named "meta" head) with
  | Some _ as name -> name
  | None ->
    (match String.split_first ~sep:"?>" tags with
     | Some (declaration, _) when String.starts_with ~prefix:"<?xml" declaration ->
       value_of "encoding" declaration
     | Some _ | None -> None)

(* [iso-2022-jp] writes its letters in ASCII bytes after an escape code, so its
   bytes are always valid UTF-8. *)
let is_utf_8_text bytes = String.is_valid_utf_8 bytes && not (String.contains bytes '\x1B')

let byte_order_marks = [ "\xEF\xBB\xBF", Utf_8; "\xFE\xFF", Utf_16be; "\xFF\xFE", Utf_16le ]

(* https://encoding.spec.whatwg.org/#decode and
   https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding *)
let text_of ~content_type ~named_inside bytes =
  match List.find_opt (fun (mark, _) -> String.starts_with ~prefix:mark bytes) byte_order_marks with
  | Some (mark, encoding) -> Ok (read encoding (String.drop_first (String.length mark) bytes))
  | None ->
    let by_server = Option.bind content_type (value_of "charset") in
    (match Option.bind by_server of_name with
     | Some encoding -> Ok (read encoding bytes)
     | None ->
       let by_page = named_inside bytes in
       (match Option.bind by_page of_name, by_server, by_page with
        | Some (Table _ as encoding), _, _ -> Ok (read encoding bytes)
        (* A name that was read as ASCII is not written in UTF-16. *)
        | Some (Utf_8 | Utf_16be | Utf_16le), _, _ | None, None, None -> Ok bytes
        | None, Some name, _ | None, None, Some name ->
          if is_utf_8_text bytes then Ok bytes else Error name))

let read_markup ~content_type bytes = text_of ~content_type ~named_inside:named_in_markup bytes
let read_text ~content_type bytes = text_of ~content_type ~named_inside:(Fun.const None) bytes
