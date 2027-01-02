module Laws = Studio_arrangement_laws
module Names = Design_studio_names
module Store = Design_studio_store

open Result.Syntax

type t = {
  name : string;
  brief : string;
  lang : string;
  frames : string list;
  owner : string;
  at : float;
}

type made = Made | Used_before of Names.last

let make db names { name; brief; lang; frames; owner; at } =
  let* claim = Names.claim names name in
  match claim with
  | Names.Used last -> Ok (Used_before last)
  | Ours ->
    let+ () = Store.add db "INSERT INTO designs(name, brief, lang, frames, owner, at) VALUES (?, ?, ?, ?, ?, ?)"
        [ Store.text name; Store.text brief; Store.text lang; Store.texts frames; Store.text owner; Store.real at ] in
    Made

let columns = "name, brief, lang, frames, owner, at"

let of_row row =
  let* name = Store.text_at row 0 in
  let* brief = Store.text_at row 1 in
  let* lang = Store.text_at row 2 in
  let* frames = Store.texts_at row 3 in
  let* owner = Store.text_at row 4 in
  let* at = Store.real_at row 5 in
  Ok { name; brief; lang; frames; owner; at }

let let_in db ~design ~keeper ~now enabled =
  Store.add db "INSERT INTO readers(design, keeper, enabled, at) VALUES (?, ?, ?, ?)"
    [ Store.text design; Store.text keeper; Store.number (Bool.to_int enabled); Store.real now ]

(* Of what was said about a Keeper, the last word counts. *)
let readers db design =
  Store.rows db "SELECT keeper FROM readers AS said WHERE design = ? AND enabled = 1 AND seq = \
                 (SELECT MAX(seq) FROM readers WHERE design = said.design AND keeper = said.keeper) ORDER BY keeper"
    [ Store.text design ] (fun row -> Store.text_at row 0)

type invited = Comes_in_now | Came_in_before | Taken_out

(* Only the operator takes a Keeper out. *)
let invite db { name = design; owner; _ } keeper ~now =
  let* said = Store.first db "SELECT enabled FROM readers WHERE design = ? AND keeper = ? ORDER BY seq DESC LIMIT 1"
      [ Store.text design; Store.text keeper ] (fun row -> Store.number_at row 0) in
  match said with
  | Some 0 -> Ok Taken_out
  | Some _ -> Ok Came_in_before
  | None when String.equal keeper owner -> Ok Came_in_before
  | None -> let+ () = let_in db ~design ~keeper ~now true in Comes_in_now

type door =
  | Open of t
  | Closed of t
  | Nothing_there

(* The Keeper that made the design, and those that were let in. *)
let inside db design = Result.map (List.cons design.owner) (readers db design.name)

let enters keeper inside =
  let listed = if List.exists (String.equal keeper) inside then Laws.Shared else Laws.Not_shared in
  match Laws.enters Laws.A_keeper listed with
  | Laws.Comes_in -> true
  | Stays_out | Nobody_can_tell -> false

let comes_in db ~keeper design = Result.map (enters keeper) (inside db design)

let enter_all db designs =
  let+ lists = Masc_result_list.map (inside db) designs in
  List.filter (fun keeper -> List.for_all (enters keeper) lists) (List.sort_uniq String.compare (List.concat lists))

let let_in_to_all db designs keeper ~now =
  Masc_result_list.iter (fun design ->
      let* comes_in = comes_in db ~keeper design in
      if comes_in then Ok () else let_in db ~design:design.name ~keeper ~now true) designs

let find db name =
  Store.first db (Printf.sprintf "SELECT %s FROM designs WHERE name = ?" columns) [ Store.text name ] of_row

let door db ~keeper name =
  let* found = find db name in
  match found with
  | None -> Ok Nothing_there
  | Some design ->
    let* comes_in = comes_in db ~keeper design in
    Ok (if comes_in then Open design else Closed design)

let open_to db ~keeper =
  let* all = Store.rows db (Printf.sprintf "SELECT %s FROM designs ORDER BY at DESC, name" columns) [] of_row in
  List.fold_right (fun design rest ->
      let* rest = rest in
      let* comes_in = comes_in db ~keeper design in
      Ok (if comes_in then design :: rest else rest)) all (Ok [])
