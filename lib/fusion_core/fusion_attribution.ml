open Result.Syntax

module Models = Set.Make (String)

type scope =
  { direct : Models.t
  ; via_prior : Models.t
  }

type checked =
  { synthesis : Fusion_types.judge_synthesis
  ; inputs : scope
  ; cited : string list
  }

let scope ~panel ~priors =
  let direct =
    Fusion_types.answered_of panel
    |> List.map (fun (answer : Fusion_types.panel_answer) -> answer.model)
    |> Models.of_list
  in
  let via_prior =
    List.concat_map (fun (_, prior) -> prior.cited) priors |> Models.of_list
  in
  { direct; via_prior }
;;

let originals scope = Models.elements scope.direct
let inherited scope = Models.elements scope.via_prior

let check inputs (synthesis : Fusion_types.judge_synthesis) =
  let allowed = Models.union inputs.direct inputs.via_prior in
  let names path models =
    let rec next index seen = function
      | [] -> Ok seen
      | model :: rest ->
        let reject detail = Error (Printf.sprintf "%s[%d] %s" path index detail) in
        if String.trim model = "" then reject "has a blank panel identifier"
        else if not (Models.mem model allowed) then reject "is outside this judge's evidence"
        else if Models.mem model seen then reject "duplicates a panel identifier"
        else next (index + 1) (Models.add model seen) rest
    in
    match models with
    | [] -> Error (path ^ " needs an attributed panel")
    | _ :: _ -> next 0 Models.empty models
  in
  let collect field read accumulated rows =
    let rec loop index used = function
      | [] -> Ok used
      | item :: rest ->
        let* references = read (Printf.sprintf "judge.%s[%d]" field index) item in
        loop (index + 1) (Models.union used references) rest
    in
    loop 0 accumulated rows
  in
  let* cited =
    collect Fusion_judge_parse.wire_field_consensus (fun path (claim : Fusion_types.claim) ->
      names (path ^ "." ^ Fusion_judge_parse.wire_field_supporting_models) claim.supporting_models)
      Models.empty synthesis.consensus
  in
  let* cited =
    collect Fusion_judge_parse.wire_field_contradictions (fun path (item : Fusion_types.contradiction) ->
      names (path ^ "." ^ Fusion_judge_parse.wire_field_positions) (List.map fst item.positions))
      cited synthesis.contradictions
  in
  let* cited =
    collect Fusion_judge_parse.wire_field_partial_coverage (fun path (gap : Fusion_types.coverage_gap) ->
      match gap.addressed_by with
      | [] -> Ok Models.empty
      | models -> names (path ^ "." ^ Fusion_judge_parse.wire_field_addressed_by) models)
      cited synthesis.partial_coverage
  in
  let+ cited =
    collect Fusion_judge_parse.wire_field_unique_insights (fun path (item : Fusion_types.insight) ->
      names (path ^ "." ^ Fusion_judge_parse.wire_field_model) [item.from_model])
      cited synthesis.unique_insights
  in
  { synthesis; inputs; cited = Models.elements cited }
;;
