module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply

open Result.Syntax

(* Among fewer designs, what two of them have says nothing. *)
let fewest = 4
let most_told = 3

type other = { family : string option;  (* The name of its foundation. *) habits : Protocol.habit list }

let family kit draft =
  let+ words = Kit.words kit draft in
  Option.map (fun (foundation : Foundation.t) -> foundation.name) words.foundation

let newest_of_others kit ~keeper (design : Designs.t) =
  Kit.records kit (fun db ->
      let* designs = Designs.open_to db ~keeper in
      let+ newest = Drafts.newest_of_each db in
      let is_another (one : Designs.t) = not (String.equal one.name design.name) in
      let newest_of (one : Designs.t) =
        List.find_map (fun ((draft : Drafts.t), (_ : int)) ->
            if String.equal draft.design one.name then Some { Drawings.draft; brief = one.brief } else None) newest in
      List.filter_map newest_of (List.filter is_another designs))

let others (kit : Kit.t) ~keeper design =
  let* newest = newest_of_others kit ~keeper design in
  let drawn (asked : Drawings.asked) = match Drawings.state kit.drawings asked with
    | Drawings.Drawn { habits; _ } -> Some (asked.draft, habits)
    | Being_drawn | Not_drawn _ | Never_drawn -> None in
  Masc_result_list.map (fun (draft, habits) ->
      let+ family = family kit draft in
      { family; habits }) (List.filter_map drawn newest)

let shared kit ~keeper design draft (drawn : Protocol.drawn) =
  let* own = family kit draft in
  let+ others = others kit ~keeper design in
  let is_alike_on_purpose other = Option.is_some own && Option.equal String.equal own other.family in
  let others = List.filter (fun other -> not (is_alike_on_purpose other)) others in
  let all = List.length others in
  let counted (habit : Protocol.habit) =
    let has_it other = List.exists (fun (one : Protocol.habit) -> String.equal one.key habit.key) other.habits in
    List.length (List.filter has_it others), habit.say in
  let often = List.filter (fun (times, _) -> 2 * times >= all) (List.map counted drawn.habits) in
  match List.take most_told (List.stable_sort (fun (one, _) (other, _) -> Int.compare other one) often) with
  | (times, say) :: more when all >= fewest ->
    let more = List.map (fun (times, say) -> Printf.sprintf ", %d %s" times say) more in
    [ Printf.sprintf "of %d other designs that you may enter, %d have %s too%s" all times say (String.concat "" more) ]
  | [] | _ :: _ -> []

let lines kit ~keeper design draft (drawn : Protocol.drawn) =
  Option.to_list drawn.usual
  @ (match shared kit ~keeper design draft drawn with
      | Ok lines -> lines
      | Error (Reply.Wrong why | Down why) ->
        prerr_endline ("Design Studio could not count what its designs have in common: " ^ why);
        [])
