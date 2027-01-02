module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Foundation = Design_studio_foundation
module Rounds = Design_studio_rounds
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

type stands = { draft : Drafts.t; chosen : int option }

let stands db ({ name = design; _ } : Designs.t) =
  let* chosen = Rounds.last_taken db design in
  let* turned_down = Rounds.turned_down db design in
  let+ draft = Drafts.standing db ~design ~chosen ~turned_down in
  Option.map (fun draft -> { draft; chosen = Option.map fst chosen }) draft

type one = { design : Designs.t; draft : Drafts.t; address : string; words : Words.t }
type 'what shared = { what : 'what; first : one; others : one list }

let all_of { first; others; what = _ } = first :: others

let rec add what one = function
  | [] -> [ { what; first = one; others = [] } ]
  | shared :: after when shared.what = what -> { shared with others = shared.others @ [ one ] } :: after
  | shared :: after -> shared :: add what one after

let shared said all =
  let oldest_first = List.stable_sort (fun one other -> Float.compare one.design.at other.design.at) all in
  let each = List.concat_map (fun one -> List.map (fun what -> what, one) (said one)) oldest_first in
  let in_most_first one other = List.compare_lengths other.others one.others in
  List.stable_sort in_most_first (List.fold_left (fun shared (what, one) -> add what one shared) [] each)

let foundations = shared (fun one -> Option.to_list one.words.foundation)
let parts = shared (fun one -> List.map (fun (part : Words.part) -> part.part) one.words.parts)

let is_written_alike { what = name; first; others } =
  let markup one =
    List.find_map (fun ({ part; markup } : Words.part) -> if String.equal part name then Some markup else None)
      one.words.parts in
  List.for_all (fun one -> Option.equal String.equal (markup one) (markup first)) others
