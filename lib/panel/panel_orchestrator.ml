(** Evaluate one immutable patch plan. The caller admits the run before
    invoking any model and stores its terminal evidence after evaluation. *)

type comparison =
  (Panel_attribution.checked * Panel_types.usage,
   Panel_types.judge_failure * Panel_types.usage) result

type calls = {
  model : id:string -> model:Panel_seat_graph.model -> prompt:string ->
    Panel_model_call.seat_result;
  compare : id:string -> model:Panel_seat_graph.model ->
    question:string option -> missing:string list -> input_order:string list ->
    answers:Panel_types.panel_outcome list ->
    priors:(string * Panel_attribution.checked) list ->
    comparison * Panel_types.tool_trace list * Panel_types.seat_route list;
}

module G = Panel_seat_graph
module T = Panel_types
module By_id = Map.Make (String)
open Result.Syntax

type response =
  | Text of T.panel_answer
  | Analysis of string * Panel_attribution.checked

type collection = {
  question : string option;
  replies : response list;
  missing : string list;
}

type value =
  | Original of string
  | Reply of response
  | Batch of collection
  | Missing of T.blocked

type observation =
  | Model_call of T.panel_outcome
  | Comparison_call of T.judge_outcome

type completed = {
  value : value;
  observed : observation option;
  traces : T.tool_trace list;
  routes : T.seat_route list;
}

let pure value = {value; observed = None; traces = []; routes = []}

let reference = function
  | Text a -> T.Panel_seat a.model
  | Analysis (id, _) -> T.Judge_seat (T.Comparison id)

let response_json = function
  | Text a -> `Assoc ["id", `String a.model; "answer", `String a.answer]
  | Analysis (id, checked) ->
      `Assoc ["id", `String id;
              "comparison", Panel_judge_parse.synthesis_to_wire checked.synthesis]

(* Only an explicit input cable puts the original question into the batch.
   A failed predecessor contributes its ID, never private provider details. *)
let context_fields question missing =
  (match question with None -> [] | Some text -> ["question", `String text])
  @ ["missing", `List (List.map (fun id -> `String id) missing)]

let batch_prompt {question; replies; missing} =
  Yojson.Safe.to_string
    (`Assoc (context_fields question missing @ ["responses", `List (List.map response_json replies)]))

let collect ~collector ~required parents =
  let rec gather batch = function
    | [] ->
        let count = List.length batch.replies in
        if count >= required then Ok (pure (Batch batch))
        else
          let shortage =
            if count = 0 then T.No_panel_answers {total = List.length batch.missing}
            else T.Quorum_shortfall {answered = count; required}
          in
          Ok (pure (Missing (T.Too_few_inputs {collector; shortage})))
    | (_, Original text) :: rest ->
        gather {batch with question = Some text} rest
    | (_, Reply response) :: rest ->
        gather {batch with replies = response :: batch.replies} rest
    | (id, Missing _) :: rest ->
        gather {batch with missing = id :: batch.missing} rest
    | (id, Batch _) :: _ -> Error (G.Invalid_declaration ("nested collection: " ^ id))
  in
  gather {question = None; replies = []; missing = []} (List.rev parents)

let call_model calls ~id model prompt =
  let {Panel_model_call.outcome; traces; route} = calls.model ~id ~model ~prompt in
  let returned, value =
    match outcome with
    | T.Answered answer -> answer.model, Reply (Text answer)
    | T.Failed failure -> failure.failed_model, Missing (T.Failed_input (T.Panel_seat id))
  in
  if not (String.equal returned id) then
    Error (G.Panel_results_mismatch {expected = [id]; actual = [returned]})
  else if not (T.equal_seat route.seat (T.Panel_seat id))
          || not (String.equal route.route model.order) then
    Error (G.Invalid_declaration ("wrong model route for " ^ id))
  else Ok {value; observed = Some (Model_call outcome); traces; routes = [route]}

let call_comparison calls ~id model batch =
  let input_order = List.map (function
    | Text a -> a.model
    | Analysis (name, _) -> name) batch.replies in
  let answers, priors = List.partition_map (function
    | Text answer -> Either.Left (T.Answered answer)
    | Analysis (name, checked) -> Either.Right (name, checked)) batch.replies
  in
  let result, traces, routes =
    calls.compare ~id ~model ~question:batch.question ~missing:batch.missing ~input_order ~answers ~priors
  in
  let role = T.Comparison id in
  let value, node =
    match result with
    | Ok (checked, usage) ->
        Reply (Analysis (id, checked)), T.Synthesized {role; synthesis = checked.synthesis; usage}
    | Error (failure, usage) ->
        Missing (T.Failed_input (T.Judge_seat role)), T.Judge_failed {failed_role = role; failure; usage}
  in
  match routes with
  | [route] when T.equal_seat route.seat (T.Judge_seat role)
             && String.equal route.route model.order ->
      Ok {value; observed = Some (Comparison_call node); traces; routes}
  | [] | _ :: _ -> Error (G.Invalid_declaration ("wrong comparison route for " ^ id))

let evaluate_step calls ~question prior (step:G.step) =
  let id = step.id in
  let rec parents acc = function
    | [] -> Ok (List.rev acc)
    | source :: rest ->
        (match By_id.find_opt source prior with
         | None -> Error (G.Unknown_input {source; target = id})
         | Some value -> parents ((source, value)::acc) rest)
  in
  let* parents = parents [] step.inputs in
  let+ completed =
    match step.kind, parents with
    | G.Input, [] -> Ok (pure (Original question))
    | G.Collect required, inputs -> collect ~collector:id ~required inputs
    | G.Output, [_, value] -> Ok (pure value)
    | (G.Model _ | G.Compare _), [_, Missing failure] -> Ok (pure (Missing failure))
    | G.Model model, [_, Original prompt] -> call_model calls ~id model prompt
    | G.Model model, [_, Reply (Text answer)] -> call_model calls ~id model answer.answer
    | G.Model model, [_, Reply (Analysis _ as response)] ->
        call_model calls ~id model (Yojson.Safe.to_string (response_json response))
    | G.Model model, [_, Batch batch] -> call_model calls ~id model (batch_prompt batch)
    | G.Compare model, [_, Batch batch] -> call_comparison calls ~id model batch
    | G.Compare _, [_, (Original _ | Reply _)] | G.Input, _ :: _
    | (G.Model _ | G.Compare _ | G.Output), ([] | _ :: _ :: _) ->
        Error (G.Invalid_declaration ("invalid inputs for " ^ id))
  in
  id, completed

let evaluate ~calls ~plan:(plan:G.plan) ~question =
  let rec execute prior observations = function
    | [] ->
        let+ output =
          match By_id.find_opt plan.output_id prior with
          | Some (Reply answer) -> Ok (T.Returned (reference answer))
          | Some (Batch batch) -> Ok (T.Collected (List.map reference batch.replies))
          | Some (Missing blocked) -> Ok (T.Blocked blocked)
          | Some (Original _) | None -> Error (G.Missing_input plan.output_id)
        in
        let observations = List.rev observations in
        let panel, judges =
          List.filter_map (fun row -> row.observed) observations
          |> List.partition_map (function
            | Model_call item -> Either.Left item
            | Comparison_call item -> Either.Right item)
        in
        { T.question; panel; judges; output;
          panel_usage = T.panel_total panel; judge_usage = T.judge_total judges;
          tool_trace = T.merge_tool_traces (List.concat_map (fun row -> row.traces) observations);
          seat_routes = List.concat_map (fun row -> row.routes) observations }
    | wave :: rest ->
        (* The immutable map belongs to just this admitted invocation. Even
           identical step IDs in concurrent runs can never share answers. *)
        let completed = Eio.Fiber.List.map (evaluate_step calls ~question prior) wave in
        let add result row =
          let* map, observations = result in
          let+ id, step = row in
          By_id.add id step.value map, step :: observations
        in
        let* map, observations = List.fold_left add (Ok (prior, observations)) completed in
        execute map observations rest
  in
  execute By_id.empty [] plan.waves

let compute_for_patch ~base_dir ~sw ~net ~plan
    ~(invocation:Patchbay_panel_receipt.patchbay_panel_invocation) =
  let model = Panel_model_call.run ~base_dir ~sw ~net in
  let compare ~id ~model:(spec:G.model) ~question ~missing ~input_order ~answers ~priors =
    let role = T.Comparison id in
    let traces = ref [] and routes = ref [] in
    let record cell entry = cell := entry :: !cell in
    let run = match priors with
      | [] -> Panel_judge.run
      | _ :: _ -> Panel_judge.run_meta ~priors
    in
    let result = run ~base_dir ~sw ~net
        ?max_tokens:spec.max_output_tokens ?timeout_s:spec.timeout_s
        ~judge_system_prompt:spec.instructions ~judge_model:spec.order
        ~question:(Yojson.Safe.to_string (`Assoc
          (("input_order", `List (List.map (fun id -> `String id) input_order))
           :: context_fields question missing)))
        ~panel:answers ~web_tools:spec.web_tools
        ~tool_trace:(T.Judge_actor {role; identity = id}, record traces)
        ~seat_route:(role, record routes) ()
    in
    result, List.rev !traces, List.rev !routes
  in
  let+ evidence = evaluate ~calls:{model; compare} ~plan ~question:invocation.prompt in
  List.iter Panel_metrics.record_judge_execution evidence.judges;
  evidence
