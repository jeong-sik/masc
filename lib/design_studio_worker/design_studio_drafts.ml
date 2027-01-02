module Address = Design_studio_address
module Foundation = Design_studio_foundation
module Imports = Design_studio_imports
module Laws = Design_records_laws
module Names = Design_studio_names
module Store = Design_studio_store

open Result.Syntax

type change = {
  marks : (string * string) list option;
  edited : string list;
  stayed : string list;
}

type t = {
  design : string;
  n : int;
  parent : int option;
  took : (Foundation.facet * string) list;
  wears : string option;
  words : string;
  frames : string list;
  note : string;
  who : string;
  at : float;
}

type call = { who : string; hash : string }

type fresh = {
  came_from : (int * change) option;
  took : (Foundation.facet * string) list;
  wears : string option;
  words : string;
  frames : string list;
  note : string;
  read_off : Imports.t option;
}

(* -- What stands in a row. -- *)

let took_shape = Foundation.by_facet Argument_shape.text

let took_json took : Yojson.Safe.t =
  `Assoc (List.map (fun (facet, address) -> Foundation.facet_text facet, `String address) took)

let change_shape = Argument_shape.(closed (
    let+ marks = may "marks" (many Design_studio_address.marks) and+ edited = need "edited" (many text)
    and+ stayed = need "stayed" (many text) in
    { marks; edited; stayed }))

let change_json { marks; edited; stayed } : Yojson.Safe.t =
  let texts list = `List (List.map (fun text -> `String text) list) in
  let marks = Option.map (fun marks ->
      "marks", `List (List.map (fun (before, after) -> texts [ before; after ]) marks)) marks in
  `Assoc (Option.to_list marks @ [ "edited", texts edited; "stayed", texts stayed ])

let columns = "design, n, parent, took, wears, words, frames, note, who, at"

let of_row row =
  let* design = Store.text_at row 0 in
  let* n = Store.number_at row 1 in
  let* parent = Store.number_or_null_at row 2 in
  let* took = Store.json_at took_shape row 3 in
  let* wears = Store.text_or_null_at row 4 in
  let* words = Store.text_at row 5 in
  let* frames = Store.texts_at row 6 in
  let* note = Store.text_at row 7 in
  let* who = Store.text_at row 8 in
  let* at = Store.real_at row 9 in
  Ok { design; n; parent; took; wears; words; frames; note; who; at }

(* -- Their numbers. -- *)

let same one other = String.equal one.who other.who && String.equal one.hash other.hash

let number db names ~design call =
  let* last = Names.last names design in
  let* calls = Store.rows db "SELECT n, who, call FROM drafts WHERE design = ?" [ Store.text design ] (fun row ->
      let* n = Store.number_at row 0 in
      let* who = Store.text_at row 1 in
      let* hash = Store.text_at row 2 in
      Ok (n, { who; hash })) in
  Ok (last, Laws.number same last.Names.draft calls call)

let made_before db names ~design call =
  let* _, numbered = number db names ~design call in
  Ok (match numbered with Laws.Already n -> Some n | Next _ -> None)

(* The number is given out last, so that a row that cannot be written uses none. *)
let keep db names ~design ~now call { came_from; took; wears; words; frames; note; read_off } =
  let* last, numbered = number db names ~design call in
  match numbered with
  | Laws.Already _ -> Ok numbered
  | Next n ->
    let* () = Store.add db
        "INSERT INTO drafts(design, n, parent, took, wears, words, frames, note, change, who, call, at) \
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        [ Store.text design; Store.number n; Store.number_or_null (Option.map fst came_from);
          Store.json (took_json took); Store.text_or_null wears; Store.text words; Store.texts frames; Store.text note;
          Store.text_or_null (Option.map (fun (_, change) -> Yojson.Safe.to_string (change_json change)) came_from);
          Store.text call.who; Store.text call.hash; Store.real now ] in
    let* () = match read_off with
      | None -> Ok ()
      | Some import -> Imports.keep db ~design n import in
    let+ () = Names.give_out names design { last with draft = n } in
    numbered

(* -- Reading them. -- *)

let select db more values = Store.rows db (Printf.sprintf "SELECT %s FROM drafts %s" columns more) values of_row

let find db ~design n =
  Store.first db (Printf.sprintf "SELECT %s FROM drafts WHERE design = ? AND n = ?" columns)
    [ Store.text design; Store.number n ] of_row

let change db ~design n =
  Result.map Option.join
    (Store.first db "SELECT change FROM drafts WHERE design = ? AND n = ?" [ Store.text design; Store.number n ]
       (fun row ->
          let* there = Store.text_or_null_at row 0 in
          match there with
          | None -> Ok None
          | Some (_ : string) -> Result.map Option.some (Store.json_at change_shape row 0)))

let of_design db design = select db "WHERE design = ? ORDER BY n DESC" [ Store.text design ]

let newest_of db design =
  Result.map Option.join
    (Store.first db "SELECT MAX(n) FROM drafts WHERE design = ?" [ Store.text design ]
       (fun row -> Store.number_or_null_at row 0))

let standing db ~design ~chosen ~turned_down =
  let* n = match chosen with
    | None -> newest_of db design
    | Some (chosen, asked) ->
      let+ newest_first = Store.rows db "WITH RECURSIVE line(n) AS (VALUES (?) UNION \
                                         SELECT drafts.n FROM drafts JOIN line ON drafts.parent = line.n \
                                         WHERE drafts.design = ? AND drafts.at > ?) SELECT n FROM line ORDER BY n DESC"
          [ Store.number chosen; Store.text design; Store.real asked ] (fun row -> Store.number_at row 0) in
      let wanted = List.find_opt (fun n -> not (List.mem n turned_down)) newest_first in
      Some (Option.value wanted ~default:chosen) in
  match n with
  | None -> Ok None
  | Some n -> find db ~design n

let newest db ~most = select db "ORDER BY seq DESC LIMIT ?" [ Store.number most ]

let newest_of_each db =
  Store.rows db (Printf.sprintf "SELECT %s, (SELECT COUNT(*) FROM drafts AS those WHERE those.design = drafts.design) \
                                 FROM drafts WHERE seq IN (SELECT MAX(seq) FROM drafts GROUP BY design) \
                                 ORDER BY seq DESC" columns) [] (fun row ->
      let* draft = of_row row in
      let* count = Store.number_at row 10 in
      Ok (draft, count))

let wearing db address = select db "WHERE wears = ? ORDER BY seq" [ Store.text address ]

let worn_by_each db =
  Store.rows db "SELECT design, wears FROM drafts WHERE seq IN (SELECT MAX(seq) FROM drafts WHERE wears IS NOT NULL \
                 AND SUBSTR(wears, 1, LENGTH(design) + 1) NOT IN (design || '/', design || '@') GROUP BY design)" []
    (fun row ->
      let* design = Store.text_at row 0 in
      let* wears = Store.text_at row 1 in
      let+ came_from = Address.of_text wears in
      design, Address.design_in came_from)

let also_from db ~design ~parent n =
  Store.rows db "SELECT n FROM drafts WHERE design = ? AND parent = ? AND n <> ? ORDER BY n"
    [ Store.text design; Store.number parent; Store.number n ] (fun row -> Store.number_at row 0)
