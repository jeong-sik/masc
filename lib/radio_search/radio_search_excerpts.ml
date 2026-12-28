module Credits = Radio_store.Credits
module Json = Addon_records.Json
module Laws = Radio_articles_laws
module Text = Radio_station.Text

let intro_limit = 420
let section_limit = 1200
let article_limit = 7000

(* Both the language comparison and the excerpt budgets count Unicode
   scalar values. Only advance a byte position by a whole character. *)
let length text =
  let rec count pos n =
    if pos >= String.length text then n
    else
      let read = String.get_utf_8_uchar text pos in
      count (pos + Uchar.utf_decode_length read) (n + 1) in
  count 0 0

let punctuation = function
  | 0x21 | 0x2e | 0x3f | 0x3002 -> true
  | _ -> false

let quotation limit raw =
  let line = String.concat " " (Json.words raw) in
  let size = String.length line in
  let rec positions pos n stop word =
    if pos >= size || n >= limit then
      (* Knowing that at least one more character exists is enough. *)
      let total = if pos >= size then n else n + 1 in
      Laws.quote total limit stop word
    else
      let read = String.get_utf_8_uchar line pos in
      let scalar = Uchar.to_int (Uchar.utf_decode_uchar read) in
      let after = pos + Uchar.utf_decode_length read in
      let end_of_word = after = size || Char.equal line.[after] ' ' in
      let stop = if end_of_word && punctuation scalar then n + 1 else stop in
      let word = if Char.equal line.[pos] ' ' then n else word in
      positions after (n + 1) stop word in
  match positions 0 0 0 0 with
  | Laws.Whole -> line, true
  | Laws.Sentence most -> Text.beginning ~most line, false
  | Laws.Ellipsis most -> Text.beginning ~most line ^ "…", false

let opening text =
  let text = Json.stripped text in
  let first = match String.index_opt text '\n' with
    | None -> text
    | Some stop -> String.sub text 0 stop in
  fst (quotation intro_limit first)

(* With exsectionformat=wiki both sets of equals signs must match
   and the name must be separated from them by single spaces. *)
let heading line =
  let rec marks n =
    if n < String.length line && Char.equal line.[n] '=' then marks (n + 1) else n in
  let depth = marks 0 in
  let offset = depth + 1 in
  let size = String.length line - (2 * offset) in
  if depth < 2 || depth > 6 || size <= 0 || not (Char.equal line.[depth] ' ') then None
  else if not (String.ends_with ~suffix:(" " ^ String.make depth '=') line) then None
  else Some (depth - 2, String.sub line offset size)

let sections text =
  let fragment = Buffer.create 512 in
  let trail = ref [] and remaining = ref article_limit in
  let kept = ref [] and omitted = ref [] in
  let finish () =
    let value = Buffer.contents fragment in
    Buffer.clear fragment;
    if not (Json.is_blank value) then (
      let heading = String.concat " / " !trail in
      let body, whole = quotation section_limit value in
      match Laws.include_section !remaining (length body) with
      | None -> omitted := heading :: !omitted
      | Some space ->
        remaining := space;
        kept := { Credits.heading; body; whole } :: !kept) in
  let add line =
    match heading line with
    | None -> Buffer.add_string fragment line; Buffer.add_char fragment '\n'
    | Some (level, name) ->
      finish ();
      trail := List.take level !trail @ [ name ] in
  List.iter add (String.split_on_char '\n' text);
  finish ();
  List.rev !kept, List.rev !omitted
