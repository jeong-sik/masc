(** Values on one collection's input cables. The original question is
    present only if it was explicitly connected. Only the IDs of missing inputs reach a model.
    Their causes remain in the execution record. Replies retain their relative cable order. *)
type response =
  | Text of Panel_types.panel_answer
  | Analysis of string * Panel_attribution.checked

type t = {
  question : string option;
  replies : response list;
  missing : Panel_types.missing_input list;
}

let reference = function
  | Text answer -> Panel_types.Panel_seat answer.model
  | Analysis (id, _) -> Panel_types.Judge_seat (Panel_types.Comparison id)

let strings values = `List (List.map (fun value -> `String value) values)

let response_json = function
  | Text answer ->
      `Assoc ["id", `String answer.model; "answer", `String answer.answer]
  | Analysis (id, checked) ->
      `Assoc [
        "id", `String id;
        "comparison", Panel_judge_parse.synthesis_to_wire checked.synthesis;
        "source_scope", `Assoc [
          "original_models", strings (Panel_attribution.originals checked.inputs);
          "prior_attributions", strings (Panel_attribution.inherited checked.inputs);
          "cited_models", strings checked.cited;
        ];
      ]

let to_yojson {question; replies; missing} =
  let ids = List.map (fun (row : Panel_types.missing_input) -> row.input_id) missing in
  let fields = ["missing", strings ids; "responses", `List (List.map response_json replies)] in
  match question with
  | None -> `Assoc fields
  | Some text -> `Assoc (("question", `String text) :: fields)

let scope input =
  let panel, priors =
    List.partition_map (function
      | Text answer -> Either.Left (Panel_types.Answered answer)
      | Analysis (id, checked) -> Either.Right (id, checked)) input.replies
  in
  Panel_attribution.scope ~panel ~priors
