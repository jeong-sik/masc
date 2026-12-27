module Laws = Design_records_laws

type which =
  | Number of int
  | Version of Laws.version

type t =
  | Design of string
  | Draft of string * which
  | Element of string * which * string

let draft design n = Printf.sprintf "%s/%d" design n
let version { Laws.major; minor; patch } = Printf.sprintf "%d.%d.%d" major minor patch
let release design number = design ^ "@" ^ version number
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

let is_word word = not (String.equal word "") && String.for_all is_in_a_word word

let words_of_a_name text =
  let words = String.split_on_char '-' text in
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

let is_in_a_text word =
  String.length word > 1 && word.[0] = first_of_a_mark
  && Option.is_some (from_one (String.sub word 1 (String.length word - 1)))

(* The second kind of a part, under the pointer: act-button:2:hover. *)
let is_of_a_part word = match String.split_on_char ':' word with
  | part :: more -> is_part part && List.for_all is_word more
  | [] -> false

(* By its form alone. Whether there is such an element, and at which frame, the
   engine knows. *)
let is_mark text =
  let first, inner = match String.split_on_char '/' text with
    | first :: inner -> first, inner
    | [] -> "", [] in
  List.for_all is_in_a_text inner
  && (match String.split_on_char '@' first with
      | [ word ] -> is_in_a_text word || is_of_a_part word
      (* What the page puts into a part, where that is shown by itself. *)
      | [ given; place ] -> is_in_a_text given && is_of_a_part place
      | [] | _ :: _ :: _ :: _ -> false)

let mark_of_text text =
  if is_mark text then Ok text
  else Error (quoted text ^ " is not the mark of an element. Write it as the outline has it, such as e12")

type place = Marked of string | Found of string

(* Whether a selector is one, and what it finds, is known to the browser alone. *)
let place_of_text text = if is_mark text then Marked text else Found text
let place_text = function Marked text | Found text -> text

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

let of_text text =
  let before, mark = split '#' text in
  match draft_of_text before, mark with
  | Some (design, which), None -> Ok (Draft (design, which))
  | Some (design, which), Some mark when is_mark mark -> Ok (Element (design, which, mark))
  | None, None when is_design text -> Ok (Design text)
  | (Some _ | None), (Some _ | None) ->
    Error (quoted text ^ " is not an address. Write a design as slow-bread, a draft as slow-bread/4, a release as \
                          slow-bread@1.0.0 and an element as slow-bread/4#e12")
