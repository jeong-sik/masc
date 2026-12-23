type t =
  { author : string
  ; kind : Agent_observation.annotation_kind
  ; text : string
  }

let head = "masc("

(* The kind words. The printer and the runtime's error message read them here. The enum in config/tools/keeper_ide_annotate.toml is
   written there, and test_agent_observation_bridge compares the two. *)
let word_of_kind = function
  | Agent_observation.Comment -> "comment"
  | Agent_observation.Decision -> "decision"
  | Agent_observation.Question -> "question"
  | Agent_observation.Bookmark -> "bookmark"
;;

let kind_words = List.map word_of_kind Agent_observation.all_annotation_kinds

(* The printer leaves the plain kind's word out. *)
let kind_word = function
  | Agent_observation.Comment -> None
  | (Agent_observation.Decision | Agent_observation.Question | Agent_observation.Bookmark) as kind ->
    Some (word_of_kind kind)
;;

let kind_of_word word =
  List.find_opt
    (fun kind -> String.equal (word_of_kind kind) word)
    Agent_observation.all_annotation_kinds
;;

let is_author_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '.' | '-' -> true
  | _ -> false
;;

type markers =
  | Block of
      { opens : string
      ; closes : string
      }
  | Line of string

(* An empty marker marks nothing, so it is never found. *)
let contains ~sub text = (not (String.equal sub "")) && String_util.contains_substring text sub
;;

(* What ends a line for some reader a memo lands in. A lone CR ends a [//]
   comment in JS and TS, which also end one at U+2028 and U+2029; NEL
   (U+0085) is a line end in Unicode-aware readers. The other C0 controls
   and DEL have no place in one line of text. A tab is text. *)
let line_break_in text =
  String.exists
    (fun c -> (not (Char.equal c '\t')) && (Char.code c < 0x20 || Char.code c = 0x7f))
    text
  || contains ~sub:"\xc2\x85" text
  || contains ~sub:"\xe2\x80\xa8" text
  || contains ~sub:"\xe2\x80\xa9" text
;;

let make ~author ~kind ~text =
  let text = String.trim text in
  if String.equal author ""
  then Error "the author is empty"
  else if not (String.for_all is_author_char author)
  then Error "the author may use letters, digits, _ . -"
  else if String.equal text ""
  then Error "the memo has no text"
  else if line_break_in text
  then Error "a memo is one line: the text has a line break or a control character"
  else Ok { author; kind; text }
;;

(* A line comment runs to the end of the line, and [make] keeps line breaks
   out of the text. A block comment ends at its closer, and in OCaml a
   second opener nests, so either inside the text leaves the rest of the
   line, or of the file, outside the comment. *)
let breaks_comment markers t =
  match markers with
  | Line _ -> None
  | Block { opens; closes } ->
    (* HTML also ends a comment at [--!>]. *)
    let early_closes = if String.equal closes "-->" then [ closes; "--!>" ] else [ closes ] in
    match List.find_opt (fun closer -> contains ~sub:closer t.text) early_closes with
    | Some closer -> Some (Printf.sprintf "the text has %s, which ends the comment early" closer)
    | None ->
      if contains ~sub:opens t.text
      then Some (Printf.sprintf "the text has %s, which opens a comment inside the memo" opens)
      else None
;;

let to_body t =
  let word =
    match kind_word t.kind with
    | None -> ""
    | Some word -> " " ^ word
  in
  head ^ t.author ^ ")" ^ word ^ ": " ^ t.text
;;

let to_line markers t =
  match markers with
  | Block { opens; closes } -> opens ^ " " ^ to_body t ^ " " ^ closes
  | Line opens -> opens ^ " " ^ to_body t
;;
