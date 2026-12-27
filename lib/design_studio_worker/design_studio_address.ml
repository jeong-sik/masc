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
  | Page of string * which * string
  | Element of string * which * element

let split letter text = match String.index_opt text letter with
  | None -> text, None
  | Some at -> String.sub text 0 at, Some (String.sub text (at + 1) (String.length text - at - 1))

let draft design n = Printf.sprintf "%s/%d" design n
let version { Laws.major; minor; patch } = Printf.sprintf "%d.%d.%d" major minor patch
let release design number = design ^ "@" ^ version number
let page draft name = draft ^ ":" ^ name
let mark = function On_the_page mark -> mark | In_a_part (part, mark) -> part ^ "/" ^ mark

(* The name of a page stands with the draft, and the mark behind both. *)
let element draft mark = match split ':' mark with
  | mark, None -> draft ^ "#" ^ mark
  | name, Some mark -> page draft name ^ "#" ^ mark

let page_of_mark mark = match split ':' mark with
  | name, Some (_ : string) -> Some name
  | _, None -> None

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

(* The engine knows which other names no page can have, and says so. *)
let is_page text = Option.is_some (words_of_a_name text) && not (is_mark text)

let element_of_text text =
  let on_a_page steps =
    if List.for_all is_mark (String.split_on_char '/' steps) then Some (On_the_page text) else None in
  match split ':' text, split '/' text with
  | (page, Some steps), _ -> if is_page page then on_a_page steps else None
  | (_, None), (part, Some mark) when is_part part && is_mark mark -> Some (In_a_part (part, mark))
  | (_, None), _ -> on_a_page text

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
  | None ->
    Error (quoted text ^ " is not the mark of an element. Write it as the outline has it, such as e12 or menu:e12")

let marks = Argument_shape.(checked (function
    | [ before; after ] -> Ok (before, after)
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Error "must be two marks") (many text))

(* -- An address. -- *)

let draft_of_text text = match split '/' text, split '@' text with
  | (design, Some number), (_, None) when is_design design ->
    Option.map (fun number -> design, Number number) (from_one number)
  | (_, None), (design, Some version) when is_design design ->
    Option.map (fun version -> design, Version version) (version_of_text version)
  | _, _ -> None

(* The outline of a drawing has menu:e12, so slow-bread/4#menu:e12 is read as
   slow-bread/4:menu#e12. *)
let of_text text =
  let before, mark = split '#' text in
  let draft, page = split ':' before in
  let on_it mark = Option.fold page ~none:mark ~some:(fun page -> page ^ ":" ^ mark) in
  let found = match draft_of_text draft, page, Option.map on_it mark with
    | Some (design, which), _, Some mark ->
      Option.map (fun element -> Element (design, which, element)) (element_of_text mark)
    | Some (design, which), Some page, None -> if is_page page then Some (Page (design, which, page)) else None
    | Some (design, which), None, None -> Some (Draft (design, which))
    | None, None, None -> if is_design text then Some (Design text) else None
    | None, _, _ -> None in
  Option.to_result found ~none:(
    quoted text ^ " is not an address. Write a design as slow-bread, a draft as slow-bread/4, a release as \
                   slow-bread@1.0.0, a page as slow-bread/4:menu, and an element as slow-bread/4#e12 or \
                   slow-bread/4:menu#e12")
