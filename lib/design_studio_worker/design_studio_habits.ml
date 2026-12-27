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

let newest_drawn (kit : Kit.t) ((design : Designs.t), drafts) =
  List.find_map (fun (draft : Drafts.t) -> match Drawings.state kit.drawings { draft; brief = design.brief } with
      | Drawings.Drawn drawn -> Some (draft, drawn)
      | Being_drawn | Not_drawn _ | Never_drawn -> None) drafts

let others kit ~keeper (design : Designs.t) =
  let* drafts = Kit.records kit (fun db ->
      let* designs = Designs.open_to db ~keeper in
      Masc_result_list.map (fun (other : Designs.t) ->
          Result.map (fun drafts -> other, drafts) (Drafts.of_design db other.name))
        (List.filter (fun (other : Designs.t) -> not (String.equal other.name design.name)) designs)) in
  Masc_result_list.map (fun (draft, (drawn : Protocol.drawn)) ->
      let+ family = family kit draft in
      { family; habits = drawn.habits }) (List.filter_map (newest_drawn kit) drafts)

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
    [ Printf.sprintf "of %d other designs here, %d have %s too%s" all times say (String.concat "" more) ]
  | [] | _ :: _ -> []

let lines kit ~keeper design draft (drawn : Protocol.drawn) =
  Option.to_list drawn.usual
  @ (match shared kit ~keeper design draft drawn with
      | Ok lines -> lines
      (* The store tells its own trouble, and the page is drawn. *)
      | Error (Reply.Wrong _ | Down _) -> [])
