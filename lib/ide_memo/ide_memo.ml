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

let known_markers : markers list =
  [ Line "//"
  ; Line "#"
  ; Line "--"
  ; Block { opens = "(*"; closes = "*)" }
  ; Block { opens = "<!--"; closes = "-->" }
  ; Block { opens = "/*"; closes = "*/" }
  ]
;;

let parse_body raw =
  let without_cr = String_util.strip_trailing_cr raw in
  if String.contains without_cr '\n' || String.contains without_cr '\r'
  then None
  else (
    let body = String.trim without_cr in
    let head_len = String.length head in
    if not (String.starts_with ~prefix:head body)
    then None
    else (
      match String.index_from_opt body head_len ')' with
      | None -> None
      | Some close_paren ->
        let author = String.sub body head_len (close_paren - head_len) in
        let after_paren = close_paren + 1 in
        let len = String.length body in
        if after_paren >= len
        then None
        else (
          let kind_and_colon =
            if Char.equal body.[after_paren] ':'
            then Some (Agent_observation.Comment, after_paren)
            else if Char.equal body.[after_paren] ' '
            then (
              let word_start = after_paren + 1 in
              match String.index_from_opt body word_start ':' with
              | None -> None
              | Some colon ->
                let word = String.sub body word_start (colon - word_start) in
                Option.map (fun kind -> kind, colon) (kind_of_word word))
            else None
          in
          match kind_and_colon with
          | None -> None
          | Some (kind, colon) ->
            let text = String.sub body (colon + 1) (len - colon - 1) in
            Result.to_option (make ~author ~kind ~text))))
;;

let strip_markers markers line =
  match markers with
  | Line opens ->
    let open_len = String.length opens in
    if open_len > 0 && String.starts_with ~prefix:opens line
    then Some (String.sub line open_len (String.length line - open_len))
    else None
  | Block { opens; closes } ->
    let open_len = String.length opens in
    let close_len = String.length closes in
    let line_len = String.length line in
    if
      open_len > 0
      && close_len > 0
      && line_len >= open_len + close_len
      && String.starts_with ~prefix:opens line
      && String.ends_with ~suffix:closes line
    then Some (String.sub line open_len (line_len - open_len - close_len))
    else None
;;

let parse_with_markers markers trimmed =
  match strip_markers markers trimmed with
  | None -> None
  | Some inner ->
    (match parse_body inner with
     | None -> None
     | Some memo ->
       (match breaks_comment markers memo with
        | None -> Some memo
        | Some _ -> None))
;;

let parse_line ?markers line =
  let without_cr = String_util.strip_trailing_cr line in
  if String.contains without_cr '\n' || String.contains without_cr '\r'
  then None
  else (
    let trimmed = String.trim without_cr in
    if String.equal trimmed ""
    then None
    else (
      match markers with
      | Some m -> parse_with_markers m trimmed
      | None -> List.find_map (fun m -> parse_with_markers m trimmed) known_markers))
;;

type located =
  { line : int
  ; memo : t
  }

type scan_result =
  { entries : located list
  ; truncated : bool
  }

let default_scan_max_bytes = 262_144
let default_scan_max_lines = 10_000
let default_scan_max_entries = 200

let index_nl_bounded s ~pos ~limit =
  let rec go i =
    if i >= limit
    then None
    else if Char.equal s.[i] '\n'
    then Some i
    else go (i + 1)
  in
  go pos
;;

let scan_content
    ?markers
    ?(max_bytes = default_scan_max_bytes)
    ?(max_lines = default_scan_max_lines)
    ?(max_entries = default_scan_max_entries)
    content
  =
  let content_len = String.length content in
  let byte_cap = max 0 max_bytes in
  let line_cap = max 0 max_lines in
  let entry_cap = max 0 max_entries in
  let limit_len = min content_len byte_cap in
  let byte_truncated = content_len > byte_cap in
  let nl_search_limit = min content_len (limit_len + 1) in
  let rec loop pos line_no count acc =
    if pos >= limit_len
    then { entries = List.rev acc; truncated = byte_truncated }
    else if line_no > line_cap
    then { entries = List.rev acc; truncated = true }
    else (
      match index_nl_bounded content ~pos ~limit:nl_search_limit with
      | Some nl ->
        let raw_line = String.sub content pos (nl - pos) in
        let next_pos = nl + 1 in
        (match parse_line ?markers raw_line with
         | None -> loop next_pos (line_no + 1) count acc
         | Some memo ->
           if count >= entry_cap
           then { entries = List.rev acc; truncated = true }
           else loop next_pos (line_no + 1) (count + 1) ({ line = line_no; memo } :: acc))
      | None ->
        if byte_truncated
        then { entries = List.rev acc; truncated = true }
        else (
          let raw_line = String.sub content pos (limit_len - pos) in
          match parse_line ?markers raw_line with
          | None -> { entries = List.rev acc; truncated = false }
          | Some memo ->
            if count >= entry_cap
            then { entries = List.rev acc; truncated = true }
            else { entries = List.rev ({ line = line_no; memo } :: acc); truncated = false }))
  in
  loop 0 1 0 []
;;
