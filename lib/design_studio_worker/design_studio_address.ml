module Laws = Design_records_laws

type which =
  | Number of int
  | Version of Laws.version

type element =
  | On_the_page of string
  | In_a_part of string * string

type t =
  | Design of string
  | Draft of string * which
  | Element of string * which * element

let draft design n = Printf.sprintf "%s/%d" design n
let version { Laws.major; minor; patch } = Printf.sprintf "%d.%d.%d" major minor patch
let release design number = design ^ "@" ^ version number
let mark = function On_the_page mark -> mark | In_a_part (part, mark) -> part ^ "/" ^ mark
let element draft mark = draft ^ "#" ^ mark

let most_quoted = 80

let one_line = String.map (function '\n' | '\r' | '\t' -> ' ' | letter -> letter)

let quoted text =
  let text = one_line text in
  let shown = String_util.utf8_prefix ~max_bytes:most_quoted text in
  Printf.sprintf "\"%s%s\"" shown (if String.equal shown text then "" else "…")

(* -- A design. -- *)

let longest_design = 60
let is_small letter = 'a' <= letter && letter <= 'z'
let is_in_a_word letter = is_small letter || ('0' <= letter && letter <= '9')

let words_of_a_name text =
  let words = String.split_on_char '-' text in
  let is_word word = not (String.equal word "") && String.for_all is_in_a_word word in
  if List.for_all is_word words && is_small text.[0] then Some words else None

let is_design text = String.length text <= longest_design && Option.is_some (words_of_a_name text)

let is_part text = match words_of_a_name text with
  | Some (_ :: _ :: _) -> true
  | Some ([] | [ _ ]) | None -> false

(* "Slow Bread" was meant to be slow-bread. *)
let nearest_design text =
  let spaced = String.map (fun letter -> if is_in_a_word letter then letter else '-') (String.lowercase_ascii text) in
  let near = String.concat "-" (List.filter (fun word -> not (String.equal word "")) (String.split_on_char '-' spaced)) in
  if is_design near then near else "slow-bread"

let design_of_text text =
  if is_design text then Ok text
  else
    Error (Printf.sprintf "%s is not a name for a design. Write small letters, digits and hyphens, at most %d \
                           characters, such as %s" (quoted text) longest_design (nearest_design text))

(* -- Numbers. -- *)

(* As it is printed: without a sign, and without a zero in front. *)
let whole text = match int_of_string_opt text with
  | Some number when number >= 0 && String.equal (string_of_int number) text -> Some number
  | Some _ | None -> None

let from_one text = match whole text with
  | Some number when number > 0 -> Some number
  | Some _ | None -> None

let version_of_text text = match List.map whole (String.split_on_char '.' text) with
  | [ Some major; Some minor; Some patch ] -> Some { Laws.major; minor; patch }
  | _ -> None

(* -- An element. -- *)

let first_of_a_mark = 'e'

let is_mark word =
  String.length word > 1 && word.[0] = first_of_a_mark
  && Option.is_some (from_one (String.sub word 1 (String.length word - 1)))

let element_of_text text = match String.split_on_char '/' text with
  | [ part; mark ] when is_part part && is_mark mark -> Some (In_a_part (part, mark))
  | steps -> if List.for_all is_mark steps then Some (On_the_page text) else None

let on_the_page = function
  | On_the_page mark -> Ok mark
  | In_a_part (_, last) as element ->
    Error (Printf.sprintf "%s is in the text of a part. A picture shows it where the page asks for that part: name the \
                           place, such as e12/%s" (quoted (mark element)) last)

type place = Marked of string | Found of string

(* Whether a selector is one, and what it finds, is known to the browser alone. *)
let place_of_text text = match element_of_text text with
  | Some element -> Result.map (fun mark -> Marked mark) (on_the_page element)
  | None -> Ok (Found text)

let place_text = function Marked text | Found text -> text

let mark_of_text text = match element_of_text text with
  | Some element -> on_the_page element
  | None -> Error (quoted text ^ " is not the mark of an element. Write it as the outline has it, such as e12")

let marks = Argument_shape.(checked (function
    | [ before; after ] -> Ok (before, after)
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Error "must be two marks") (many text))

(* -- An address. -- *)

let split letter text = match String.index_opt text letter with
  | None -> text, None
  | Some at -> String.sub text 0 at, Some (String.sub text (at + 1) (String.length text - at - 1))

let draft_of_text text = match split '/' text, split '@' text with
  | (design, Some number), (_, None) when is_design design ->
    Option.map (fun number -> design, Number number) (from_one number)
  | (_, None), (design, Some version) when is_design design ->
    Option.map (fun version -> design, Version version) (version_of_text version)
  | _, _ -> None

let design_in = function
  | Design design | Draft (design, _) | Element (design, _, _) -> design

let of_text text =
  let before, mark = split '#' text in
  match draft_of_text before, Option.map element_of_text mark with
  | Some (design, which), None -> Ok (Draft (design, which))
  | Some (design, which), Some (Some element) -> Ok (Element (design, which, element))
  | None, None when is_design text -> Ok (Design text)
  | (Some _ | None), (Some _ | None) ->
    Error (quoted text ^ " is not an address. Write a design as slow-bread, a draft as slow-bread/4, a release as \
                          slow-bread@1.0.0 and an element as slow-bread/4#e12")
