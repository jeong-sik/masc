open Argument_shape
module Laws = Madeof_ideas_laws

(* -- Facts. -- *)

type sheet = { text : string; ids : string list }

(* A question carries the whole sheet, and it has to fit into one reply. *)
let most_bytes = 256 * 1024

module Inline = Cmarkit.Inline
module Block = Cmarkit.Block

(* Accept a number on its own, optionally wrapped in emphasis or code.
   Do not assemble an identifier by deleting punctuation or interior spaces. *)
let rec fact_number = function
  | Inline.Text (id, _) -> Some id
  | Inline.Code_span (code, _) -> Some (Inline.Code_span.code code)
  | Inline.Emphasis (em, _) | Inline.Strong_emphasis (em, _) -> fact_number (Inline.Emphasis.inline em)
  | Inline.Inlines ([ one ], _) -> fact_number one
  | _ -> None

let nonblank value = Result.is_ok (Argument_shape.read Argument_shape.text "fact" (`String value))

let has_words (cell, _) =
  Inline.to_plain_text ~break_on_soft:false cell
  |> List.exists (List.exists nonblank)

let spellings text cell id =
  (* Either the number as read, or exactly what was written in its cell.
     For example F2 and **F2** name the same row, but F*2 does not. *)
  let loc = Cmarkit.Meta.textloc (Inline.meta cell) in
  if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc then [ id ]
  else
    let first = Cmarkit.Textloc.first_byte loc and last = Cmarkit.Textloc.last_byte loc in
    let source = String.trim (String.sub text first (last - first + 1)) in
    if String.equal source id then [ id ] else [ id; source ]

module Number_map = Map.Make (String)

(* A table may not interrupt a paragraph. A missing closing pipe can
   therefore turn the rest of the table into prose. Only Cmarkit can
   admit a row. Check that it accounted for every apparent row too. *)
let fact_rows text =
  let lines =
    String_util.replace_substring ~needle:"\r\n" ~by:"\n" text
    |> String.map (function '\r' -> '\n' | c -> c)
    |> String.split_on_char '\n'
  in
  let rows = Array.of_list (List.map (fun line ->
      if String.starts_with ~prefix:"|" (String.trim line) then
        Error "is outside a table. Leave a blank line after prose and put | at both ends of every row"
      else Ok []) lines) in
  let mark meta result =
    let loc = Cmarkit.Meta.textloc meta in
    let first = fst (Cmarkit.Textloc.first_line loc) and last = fst (Cmarkit.Textloc.last_line loc) in
    Array.fill rows (first - 1) (last - first + 1) result
  in
  let row ((kind, meta), _) = match kind with
    | `Header _ | `Sep _ -> mark meta (Ok [])
    | `Data ((cell, _) :: others) when List.exists has_words others ->
      (match fact_number cell with
       | Some id when nonblank id -> mark meta (Ok (spellings text cell (String.trim id)))
       | Some _ | None -> mark meta (Error "needs a plain fact number, optionally in emphasis or inline code"))
    | `Data _ -> mark meta (Error "needs content after the fact number")
  in
  let block _folder () = function
    | Block.Ext_table (table, _) -> List.iter row (Block.Table.rows table); Cmarkit.Folder.ret ()
    | Block.Code_block (_, meta) | Block.Ext_math_block (_, meta) -> mark meta (Ok []); Cmarkit.Folder.ret ()
    | _ -> Cmarkit.Folder.default
  in
  Cmarkit.Doc.of_string ~strict:false ~locs:true text |> Cmarkit.Folder.fold_doc (Cmarkit.Folder.make ~block ()) ();
  rows

let fact_numbers text =
  let rows = fact_rows text in
  let rec visit i seen ids =
    if i = Array.length rows then Ok (List.rev ids) else
    let line = i + 1 in
    match rows.(i) with
    | Error why -> Error (Printf.sprintf "line %d %s" line why)
    | Ok names ->
      match List.find_map (fun name ->
          Option.map (fun prior -> name, prior) (Number_map.find_opt name seen)) names with
      | Some (name, prior) ->
        Error (Printf.sprintf "line %d repeats fact number “%s” from line %d" line name prior)
      | None ->
        let seen = List.fold_left (fun seen name -> Number_map.add name line seen) seen names in
        visit line seen (List.rev_append names ids) in
  visit 0 Number_map.empty []

let sheet text =
  if String.length text > most_bytes then Error (Printf.sprintf "must have at most %d bytes" most_bytes)
  else if not (String_util.is_valid_utf8 text) then Error "must be UTF-8 text"
  else match fact_numbers text with
    | Error why -> Error why
    | Ok [] -> Error "must have a Markdown table with a numbered fact"
    | Ok ids -> Ok { text; ids }

(* -- Answers. -- *)

let rounds = [ Laws.Forwards; Backwards ]
let parts = List.map (fun slot -> Laws.Idea slot) Laws.slots @ List.map (fun round -> Laws.Ranking round) rounds

let part_name = function
  | Laws.Idea One -> "idea_1"
  | Idea Two -> "idea_2"
  | Idea Three -> "idea_3"
  | Ranking Forwards -> "pick_1"
  | Ranking Backwards -> "pick_2"

let part_of_name name = List.find_opt (fun part -> String.equal name (part_name part)) parts

let output = function
  | Laws.Idea _ as part -> part_name part
  | Ranking _ -> "pick"

type idea = { name : string; opening : string; sent : (string * Yojson.Safe.t) list }
type note = { strong : string; weak : string }
type ranking = { order : Laws.slot list; notes : (Laws.slot * note) list }
type answer = (idea, ranking, string) Laws.news

let facts_of { ids; _ } = checked (fun named ->
    match Laws.unknown_fact String.equal ids (List.map String.trim named) with
    | None -> Ok named
    | Some one ->
      Error (Printf.sprintf "has %s, which the sheet does not have. It has %s" one (String.concat ", " ids)))
    (many ~least:1 text)

let idea_from sheet =
  let others = List.fold_left (fun before line -> let+ () = before and+ (_ : string) = need line text in ()) nothing
      [ "insight"; "act"; "change"; "hardest"; "phone"; "only_here"; "risk" ] in
  let fields =
    let+ name = need "name" text
    and+ opening = need "opening" text
    and+ () = others
    and+ (_ : string list) = need "facts" (facts_of sheet) in
    name, opening in
  closed (let+ (name, opening), sent = as_sent fields in { name; opening; sent })

(* What an idea is called where it is ranked. *)
let labels = [ "가"; "나"; "다" ]

let roll ~seed =
  let dice = Digestif.SHA256.(to_raw_string (digest_string seed)) in
  fun turn sides -> Char.code dice.[turn] mod sides

let reading_order ~gathering round = List.combine labels (Laws.reading_order (roll ~seed:gathering) round)

let ranking_from read_as =
  let named = one_of read_as in
  let note = closed (
      let+ slot = need "idea" named and+ strong = need "strong" text and+ weak = need "weak" text in
      slot, { strong; weak }) in
  let each_once slot_of = checked (fun told ->
      if Laws.places_all (List.map slot_of told) then Ok told else Error "must name each idea once") in
  closed (
    let+ order = need "order" (each_once Fun.id (many named))
    and+ notes = need "notes" (each_once fst (many note)) in
    { order; notes })

let read sheet ~gathering part json =
  let the_answer shape = Argument_shape.read shape "the answer" json in
  match part with
  | Laws.Idea slot -> Result.map (fun idea -> Laws.Of_idea (slot, Said idea)) (the_answer (idea_from sheet))
  | Ranking round ->
    Result.map (fun ranking -> Laws.Of_ranking (round, Said ranking))
      (the_answer (ranking_from (reading_order ~gathering round)))

let missed part why how = match part with
  | Laws.Idea slot -> Laws.Of_idea (slot, Missed (why, how))
  | Ranking round -> Of_ranking (round, Missed (why, how))

(* -- A page. -- *)

type t = (idea, ranking, string) Laws.state

let next : t -> string Laws.next = Laws.next_of (fun { order; _ } -> order)
let idea (state : t) slot = (Laws.idea_at state slot).came
let notes (state : t) slot = List.filter_map (fun { notes; _ } -> List.assoc_opt slot notes) (Laws.rankings state)

let misses (state : t) =
  let of_part part missed = List.rev_map (fun why -> part, why) missed in
  List.concat_map (fun slot -> of_part (Laws.Idea slot) (Laws.idea_at state slot).missed) Laws.slots
  @ List.concat_map (fun round -> of_part (Laws.Ranking round) (Laws.ranking_at state round).missed) rounds
