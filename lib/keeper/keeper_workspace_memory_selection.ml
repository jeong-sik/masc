module Types = Typesafeai_types

type candidate = { id : string; summary : string }
type use = For_current_decision | For_comparison

let use_to_string = function
  | For_current_decision -> "current_decision"
  | For_comparison -> "comparison"

let use_of_string = function
  | "current_decision" -> Some For_current_decision
  | "comparison" -> Some For_comparison
  | _ -> None

type evaluation_error = Capacity_refused of string | Unavailable of string

type deferred =
  | Evaluation_failed of string
  | Capacity_unresolved of string
  | Invalid_answer of string
  | Source_unavailable of string
  | Applicability_unresolved

type outcome =
  | Selected of { candidate : candidate; use : use; source_detail : Yojson.Safe.t }
  | Not_needed of candidate
  | Deferred of { candidate : candidate; reason : deferred }

type evaluate =
  state:Yojson.Safe.t -> questions:(string * Types.question) list ->
  (Types.eval_response, evaluation_error) result

type decision = Include of use | Inspect_source | Omit

let label = function
  | Include use -> use_to_string use
  | Inspect_source -> "inspect_source"
  | Omit -> "not_needed"

let choice_prompt = function
  | Include For_current_decision -> Prompt_names.keeper_memory_selection_current_decision
  | Include For_comparison -> Prompt_names.keeper_memory_selection_comparison
  | Inspect_source -> Prompt_names.keeper_memory_selection_inspect_source
  | Omit -> Prompt_names.keeper_memory_selection_not_needed

let load_choices () =
  let open Result.Syntax in
  let options = [Include For_current_decision; Include For_comparison; Inspect_source; Omit] in
  let* descriptions = List.fold_right (fun choice prepared ->
    let* prepared = prepared in
    let+ description = Prompt_registry.render_prompt_template (choice_prompt choice) []
      |> Result.map String.trim
      |> Result.map_error (fun detail -> Evaluation_failed ("memory selection criterion: " ^ detail)) in
    (choice, description) :: prepared) options (Ok []) in
  Types.choice_set ~options ~label ~describe:(fun choice -> List.assoc_opt choice descriptions)
  |> Result.map_error (fun detail -> Invalid_answer detail)

let instruction_error detail = Evaluation_failed ("memory selection prompt: " ^ detail)

let load_instructions () =
  Prompt_registry.render_prompt_template Prompt_names.keeper_memory_selection []
  |> Result.map String.trim
  |> Result.map_error instruction_error

let load_batch_instructions ~question_id () =
  let open Result.Syntax in
  let* instructions = load_instructions () in
  let* choices = load_choices () in
  let+ scope_prompt, _ = Prompt_registry.resolve_and_render_prompt_template
    ~required_variables:["question_id"]
    Prompt_names.keeper_memory_selection_candidate ["question_id", question_id]
    |> Result.map_error instruction_error in
  instructions, choices, scope_prompt

let assess ~choices ~instructions ~evaluate ~purpose ~candidate ~source_detail =
  let state = `Assoc
    ["current_purpose", purpose;
     "candidate", `Assoc ["id", `String candidate.id; "summary", `String candidate.summary];
     "source_detail", (match source_detail with None -> `Null | Some detail -> detail)] in
  let questions = ["selection", Types.choice_of_set choices ~instructions] in
  match evaluate ~state ~questions with
  | Error (Unavailable detail) -> Error (Evaluation_failed detail)
  | Error (Capacity_refused detail) -> Error (Capacity_unresolved detail)
  | Ok response ->
    match response.Types.answers with
    | ["selection", answer] ->
      Types.decode_choice choices answer
      |> Result.map (fun (judgment : decision Types.decoded_choice) -> judgment.choice)
      |> Result.map_error (fun detail -> Invalid_answer detail)
    | _ -> Error (Invalid_answer "memory selection requires exactly one selection answer")

let select ~evaluate ~resolve ~purpose candidate =
  let deferred reason = Deferred {candidate; reason} in
  match load_instructions () with
  | Error reason -> deferred reason
  | Ok instructions ->
  match load_choices () with
  | Error reason -> deferred reason
  | Ok choices ->
  match assess ~choices ~instructions ~evaluate ~purpose ~candidate ~source_detail:None with
  | Error reason -> deferred reason
  | Ok Omit -> Not_needed candidate
  | Ok (Include _ | Inspect_source) ->
    match resolve ~id:candidate.id with
    | Error detail -> deferred (Source_unavailable detail)
    | Ok source_detail ->
      match assess ~choices ~instructions ~evaluate ~purpose ~candidate ~source_detail:(Some source_detail) with
      | Error reason -> deferred reason
      | Ok Omit -> Not_needed candidate
      | Ok Inspect_source -> deferred Applicability_unresolved
      | Ok (Include use) -> Selected {candidate; use; source_detail}

let rec assess_batch ~choices ~instructions ~scope_prompt ~evaluate ~purpose rows =
  match rows with
  | [] -> []
  | _ when List.length (List.sort_uniq String.compare
      (List.map (fun (candidate,_) -> candidate.id) rows)) <> List.length rows ->
    List.map (fun _ -> Error (Invalid_answer "duplicate candidate IDs in selection batch")) rows
  | _ ->
    let questions = List.fold_right (fun (candidate,_) prepared ->
      let open Result.Syntax in
      let* prepared = prepared in
      let id = candidate.id in
      let+ scope = Prompt_registry.render_resolved_prompt_template
        Prompt_names.keeper_memory_selection_candidate scope_prompt ["question_id", id]
        |> Result.map_error instruction_error in
      (id, Types.choice_of_set choices
        ~instructions:(instructions ^ " " ^ String.trim scope)) :: prepared) rows (Ok []) in
    match questions with
    | Error reason -> List.map (fun _ -> Error reason) rows
    | Ok questions ->
    let state = `Assoc
      ["current_purpose",purpose;
       "candidates",`List (List.map (fun (candidate,source_detail) -> `Assoc
         ["question_id",`String candidate.id;
          "candidate",`Assoc ["id",`String candidate.id;"summary",`String candidate.summary];
          "source_detail",(match source_detail with None -> `Null | Some detail -> detail)]) rows)] in
    match evaluate ~state ~questions with
    | Error (Unavailable detail) -> List.map (fun _ -> Error (Evaluation_failed detail)) rows
    | Error (Capacity_refused detail) ->
      (match rows with
       | [] | [_] -> List.map (fun _ -> Error (Capacity_unresolved detail)) rows
       | _ :: _ :: _ ->
         let half = List.length rows / 2 in
         let left = assess_batch ~choices ~instructions ~scope_prompt ~evaluate ~purpose (List.take half rows) in
         let right = assess_batch ~choices ~instructions ~scope_prompt ~evaluate ~purpose (List.drop half rows) in
         left @ right)
    | Ok response ->
      let answer_ids = List.map fst response.Types.answers in
      if List.length (List.sort_uniq String.compare answer_ids) <> List.length answer_ids
         || List.exists (fun id -> not (List.mem_assoc id questions)) answer_ids then
        List.map (fun _ -> Error (Invalid_answer "batch response has duplicate or unknown answer IDs")) rows
      else List.map (fun (id,_) ->
        match List.assoc_opt id response.answers with
        | None -> Error (Invalid_answer ("missing batch answer: " ^ id))
        | Some answer -> Types.decode_choice choices answer
          |> Result.map (fun (judgment : decision Types.decoded_choice) -> judgment.choice)
          |> Result.map_error (fun detail -> Invalid_answer detail)) questions

let select_many ~evaluate ~resolve ~purpose candidates =
  match candidates with
  | [] -> []
  | first :: _ ->
  match load_batch_instructions ~question_id:first.id () with
  | Error reason -> List.map (fun candidate -> Deferred {candidate; reason}) candidates
  | Ok (instructions, choices, scope_prompt) ->
  let initial = assess_batch ~choices ~instructions ~scope_prompt ~evaluate ~purpose
      (List.map (fun candidate -> candidate,None) candidates) in
  let staged = List.map2 (fun candidate decision ->
    let defer reason = Deferred {candidate;reason} in
    match decision with
    | Error reason -> Either.Left (defer reason)
    | Ok Omit -> Either.Left (Not_needed candidate)
    | Ok (Include _ | Inspect_source) ->
      match resolve ~id:candidate.id with
      | Error detail -> Either.Left (defer (Source_unavailable detail))
      | Ok detail -> Either.Right (candidate,detail)) candidates initial in
  let sources = List.filter_map (function Either.Left _ -> None | Right row -> Some row) staged in
  let answers = assess_batch ~choices ~instructions ~scope_prompt ~evaluate ~purpose
      (List.map (fun (candidate,detail) -> candidate,Some detail) sources) in
  let rec finish staged answers = match staged,answers with
    | [], [] -> []
    | Either.Left outcome :: rest, _ -> outcome :: finish rest answers
    | Either.Right (candidate,source_detail) :: rest, answer :: tail ->
      let outcome = match answer with
        | Error reason -> Deferred {candidate;reason}
        | Ok Omit -> Not_needed candidate
        | Ok Inspect_source -> Deferred {candidate;reason=Applicability_unresolved}
        | Ok (Include use) -> Selected {candidate;use;source_detail} in
      outcome :: finish rest tail
    | [], _ :: _ | Either.Right _ :: _, [] ->
      (* assess_batch returns one result per submitted row. *)
      invalid_arg "memory selection batch result cardinality" in
  finish staged answers

let select_resolved_many ~evaluate ~purpose rows =
  match rows with
  | [] -> []
  | (first, _) :: _ ->
  match load_batch_instructions ~question_id:first.id () with
  | Error reason -> List.map (fun (candidate,_) -> Deferred {candidate; reason}) rows
  | Ok (instructions, choices, scope_prompt) ->
  let answers = assess_batch ~choices ~instructions ~scope_prompt ~evaluate ~purpose
      (List.map (fun (candidate,detail) -> candidate,Some detail) rows) in
  List.map2 (fun (candidate,source_detail) answer ->
    match answer with
    | Error reason -> Deferred {candidate;reason}
    | Ok Omit -> Not_needed candidate
    | Ok Inspect_source -> Deferred {candidate;reason=Applicability_unresolved}
    | Ok (Include use) -> Selected {candidate;use;source_detail}) rows answers
