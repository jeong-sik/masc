module Designs = Design_studio_designs
module Store = Design_studio_store

open Result.Syntax

(* It stands in one line, among others. *)
let longest = 60
let is_on_a_line = String.for_all (fun letter -> letter >= ' ' && letter <> '\127')

let name = Argument_shape.(checked (fun name ->
    if is_on_a_line name && not (blank_at_an_end name) then Ok name
    else Error "must be the name of a project: one line, without blanks around it") (at_most longest))

(* Of what was said about a design, the last word counts. *)
let of_design db design =
  Result.map Option.join
    (Store.first db "SELECT project FROM projects WHERE design = ? ORDER BY seq DESC LIMIT 1" [ Store.text design ]
       (fun row -> Store.text_or_null_at row 0))

let put db ~design ~by ~now project =
  let* there = of_design db design in
  if Option.equal String.equal there project then Ok false
  else
    let+ () = Store.add db "INSERT INTO projects(design, project, who, at) VALUES (?, ?, ?, ?)"
        [ Store.text design; Store.text_or_null project; Store.text_or_null by; Store.real now ] in
    true

let placed db =
  Store.rows db "SELECT design, project FROM projects AS said WHERE project IS NOT NULL AND seq = \
                 (SELECT MAX(seq) FROM projects WHERE design = said.design) \
                 ORDER BY (SELECT MAX(seq) FROM drafts WHERE design = said.design) DESC" [] (fun row ->
      let* design = Store.text_at row 0 in
      let+ project = Store.text_at row 1 in
      design, project)

let designs db name =
  let* placed = placed db in
  Masc_result_list.map (fun (design, (_ : string)) ->
      let* found = Designs.find db design in
      Option.to_result found ~none:(design ^ " belongs to a project and is not written down"))
    (List.filter (fun (_, project) -> String.equal project name) placed)

let each placed =
  let names = List.fold_left (fun names ((_ : string), project) ->
      if List.mem project names then names else project :: names) [] placed in
  let designs_of name =
    List.filter_map (fun (design, project) -> if String.equal project name then Some design else None) placed in
  List.rev_map (fun name -> name, designs_of name) names
