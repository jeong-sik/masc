module Foundation = Design_studio_foundation
module Laws = Design_records_laws
module Words = Design_studio_words

type t = (string, string) Laws.piece list

let piece what called says = { Laws.what; called; says }

(* A promise is known by all that it says. One with another bound is another one. *)
let of_a_line ({ key; sort; needs = _; text = { written; wrong = _ } } : Foundation.line) = match sort with
  | Foundation.Promise (_ : Foundation.facet option) -> piece Laws.A_promise written written
  | Top | Under (_ : Foundation.facet) -> piece Laws.A_name key written

let of_a_draft ({ lang; foundation; sheet; parts; pictures; fonts } : Words.t) ~pages ~frames ~round =
  let of_the_page = piece Laws.A_page in
  let decided = match foundation with
    | None -> []
    | Some { name; about; lines } ->
      of_the_page "the heading of its foundation" (String.concat " " (name :: Option.to_list about))
      :: List.map of_a_line lines in
  decided
  @ List.map (fun ({ part; markup } : Words.part) -> piece Laws.A_part ("the part " ^ part) markup) parts
  (* What stands in a file is told with the text that all of them come from. *)
  @ List.map (fun file -> piece Laws.A_part ("the file " ^ file) "") pages
  @ List.map (fun ({ called; media; bytes } : Words.picture) ->
      of_the_page ("the picture " ^ called) (media ^ " " ^ bytes)) pictures
  @ List.map (fun ({ family; media; bytes; weight; italic } : Words.font) ->
      let label = String.concat " " (family :: Option.to_list weight @ if italic then [ "italic" ] else []) in
      of_the_page ("the font " ^ label) (media ^ " " ^ bytes)) fonts
  @ [ of_the_page "the page" sheet; of_the_page "its language" lang;
      of_the_page "its frames" (String.concat ", " frames);
      piece Laws.A_choice "who chose it" (Option.fold round ~none:"nobody" ~some:string_of_int) ]

type difference = {
  gone : string list;
  promised : string list;
  added : string list;
  changed : string list;
}

let since last now =
  let same = String.equal in
  let called = List.map (fun (piece : (string, string) Laws.piece) -> piece.called) in
  let was_there, others = List.partition (Laws.is_there same last) now in
  let promised, added = List.partition (Laws.asks_for_more same same last) others in
  { gone = called (List.filter (fun piece -> not (Laws.is_there same now piece)) last);
    promised = called promised; added = called added;
    changed = called (List.filter (fun piece -> not (Laws.reads_the_same same same last piece)) was_there) }
