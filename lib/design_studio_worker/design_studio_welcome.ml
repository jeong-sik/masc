module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Projects = Design_studio_projects
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Said = Design_studio_said
module Tools = Design_studio_tools
module Went_out = Design_studio_went_out

open Result.Syntax

let older count call = if count > 0 then [ Printf.sprintf "%d older ones: %s" count call ] else []

(* -- What people chose. -- *)

let most_chosen = 5

(* They begin the text of all choices, so a byte of the one is the same byte of
   the other. *)
let chosen (kit : Kit.t) =
  let+ all = Kit.records kit (Rounds.newest_taken ~most:max_int) in
  match List.take most_chosen all with
  | [] -> []
  | newest ->
    let text = Said.choices newest and call from = Tools.to_read_on ~what:Tools.Answers ~from () in
    [ Reply.Long { title = Some "What people chose, open to everybody:"; text; from = 0; call };
      Lines (older (List.length all - List.length newest) (call (String.length text + 1))) ]

(* -- The projects, and the designs of the Keeper that are in none. -- *)

let most_listed = 20

let project (name, designs) = Reply.clipped (Printf.sprintf "  %s: %s" name (Reply.some designs))

let line db (design : Designs.t) =
  let+ newest = Drafts.newest_of db design.name in
  let newest = match newest with
    | Some n -> "newest " ^ Address.draft design.name n
    | None -> "no draft yet" in
  Reply.clipped (Printf.sprintf "  %s, %s: %s" design.name newest (Address.quoted design.brief))

(* One list, which goes on by the number of its lines. A design that belongs to
   a project stands in the line of that one. *)
let there (kit : Kit.t) ~keeper ~from =
  let+ placed, projects, designs, more = Kit.records kit (fun db ->
      let* placed = Projects.placed db in
      let* open_ = Designs.open_to db ~keeper in
      let is_alone (design : Designs.t) = not (List.mem_assoc design.name placed) in
      let all = List.map Either.left (Projects.each placed) @ List.map Either.right (List.filter is_alone open_) in
      let further = List.drop from all in
      let here = List.take most_listed further in
      let projects, alone = List.partition_map Fun.id here in
      let+ designs = Masc_result_list.map (line db) alone in
      placed, projects, designs, List.length further - List.length here) in
  let call from = Tools.to_read_on ~from () in
  let after_the_projects = from + List.length projects in
  let in_projects = match projects with
    | [] -> []
    | (first, (_ : string list)) :: _ ->
      let title = Printf.sprintf "The projects, each with its designs. The foundations, the parts and the designs of \
                                  one: %s" (Tools.to_read_project first) in
      Reply.items title (List.map project projects) ~from ~call in
  let alone =
    let title = if placed = [] then "The designs that you may enter:" else "The designs in no project that you may enter:" in
    Reply.items title designs ~from:after_the_projects ~call in
  match in_projects @ alone with
  | [] when from > 0 -> [ Reply.Lines [ "There are no other projects, and no other designs that you may enter." ] ]
  | [] -> [ Reply.Lines [ "You have no design yet. design_draw begins one." ] ]
  | _ :: _ as lists -> lists @ [ Reply.Lines (older more (call (after_the_projects + List.length designs))) ]

let answer (kit : Kit.t) ~guide ~keeper ~from = match from with
  | Some from -> Result.map Reply.only (there kit ~keeper ~from)
  | None ->
    (* Whoever reads how to write a page is about to draw one. *)
    Engine.wake kit.engine;
    let* there = there kit ~keeper ~from:0 in
    let* chosen = chosen kit in
    let+ went_out = Went_out.newest kit in
    (* Most of the room is for the guide. What is there comes first in what is left. *)
    Reply.only (there @ chosen @ [ Reply.Lines (went_out @ [ guide ]) ])
