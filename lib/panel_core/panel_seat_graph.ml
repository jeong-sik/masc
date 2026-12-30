open Result.Syntax

module Ids = Map.Make (String)
module Names = Set.Make (String)
module Levels = Map.Make (Int)

type model = {
  order : string;
  instructions : string;
  web_tools : bool;
  max_output_tokens : int option;
  timeout_s : float option;
}

type 'a operation =
  | Input
  | Model of 'a
  | Collect of int
  | Compare of 'a
  | Output

type 'a declaration = {
  id : string;
  kind : 'a operation;
  inputs : string list;
}

type step_kind = model operation
type step = model declaration

type plan = {
  waves : step list list;
  output_id : string;
}

type error =
  | Invalid_declaration of string
  | Duplicate_step of string
  | Input_count of int
  | Output_count of int
  | Unknown_input of { source : string; target : string }
  | Invalid_cable of { source : string; target : string }
  | Duplicate_cable of { source : string; target : string }
  | Missing_input of string
  | Multiple_inputs of string
  | Insufficient_answers of { id : string; required : int; available : int }
  | Cycle of string
  | Panel_results_mismatch of { expected : string list; actual : string list }

let error_to_string = function
  | Invalid_declaration detail -> detail
  | Duplicate_step id -> "duplicate utility " ^ id
  | Input_count n -> Printf.sprintf "expected one panel_input, found %d" n
  | Output_count n -> Printf.sprintf "expected one panel_output, found %d" n
  | Unknown_input { source; target } -> "unknown input " ^ source ^ " for " ^ target
  | Invalid_cable { source; target } -> "incompatible panel cable: " ^ source ^ " -> " ^ target
  | Duplicate_cable { source; target } -> "duplicate panel cable: " ^ source ^ " -> " ^ target
  | Missing_input id -> "missing input for " ^ id
  | Multiple_inputs id -> "expected a single input for " ^ id
  | Insufficient_answers { id; required; available } ->
      Printf.sprintf "%s needs %d answers, but only %d calls feed it" id required available
  | Cycle id -> "cycle through utility " ^ id
  | Panel_results_mismatch { expected; actual } ->
      Printf.sprintf "panel returned [%s], expected [%s]"
        (String.concat ", " actual) (String.concat ", " expected)

let index declarations =
  let rec add steps inputs outputs = function
    | [] ->
        if inputs <> 1 then Error (Input_count inputs)
        else (match outputs with
          | [ output ] -> Ok (steps, output)
          | [] | _ :: _ :: _ -> Error (Output_count (List.length outputs)))
    | step :: rest ->
        if String.trim step.id = "" then Error (Invalid_declaration "blank utility id")
        else if Ids.mem step.id steps then Error (Duplicate_step step.id)
        else
          let steps = Ids.add step.id step steps in
          match step.kind with
          | Input -> add steps (inputs + 1) outputs rest
          | Output -> add steps inputs (step :: outputs) rest
          | Collect n when n <= 0 ->
              Error (Invalid_declaration (step.id ^ " needs a positive min_answered"))
          | Collect _ | Compare _ | Model _ -> add steps inputs outputs rest
  in
  add Ids.empty 0 [] declarations

let accepts ~source ~target =
  match source with
  | Output -> false
  | Input ->
      (match target with
       | Model _ | Collect _ -> true
       | Input | Compare _ | Output -> false)
  | Model _ | Compare _ ->
      (match target with
       | Model _ | Collect _ | Output -> true
       | Input | Compare _ -> false)
  | Collect _ ->
      (match target with
       | Model _ | Compare _ | Output -> true
       | Input | Collect _ -> false)

let check_count ~active ~answers step =
  match step.kind with
  | Input -> Ok ()
  | Collect required ->
      if active && answers < required then
        Error (Insufficient_answers { id = step.id; required; available = answers })
      else Ok ()
  | Model _ | Compare _ | Output ->
      (match step.inputs with
       | [] when active -> Error (Missing_input step.id)
       | [] | [ _ ] -> Ok ()
       | _ :: _ :: _ -> Error (Multiple_inputs step.id))

(* Visit the output first. Every dependency of a live call must itself have
   a complete input path, even if a collection could meet its quorum without
   it. A second pass checks the remaining cables without scheduling drafts. *)
let active_levels steps output declarations =
  let rec visit ~active path levels step =
    let target = step.id in
    match Ids.find_opt target levels with
    | Some level -> Ok (levels, level)
    | None when Names.mem target path -> Error (Cycle target)
    | None ->
        let path = Names.add target path in
        let rec parents levels seen level answers = function
          | [] ->
              let+ () = check_count ~active ~answers step in
              Ids.add target level levels, level
          | source :: _ when Names.mem source seen ->
              Error (Duplicate_cable { source; target })
          | source :: rest ->
              let* parent = Ids.find_opt source steps
                |> Option.to_result ~none:(Unknown_input { source; target }) in
              if not (accepts ~source:parent.kind ~target:step.kind) then
                Error (Invalid_cable { source; target })
              else
                let* levels, parent_level = visit ~active path levels parent in
                let answers = match parent.kind with
                  | Model _ | Compare _ -> answers + 1
                  | Input | Collect _ | Output -> answers in
                parents levels (Names.add source seen) (max level (parent_level + 1))
                  answers rest
        in
        parents levels Names.empty 0 0 step.inputs
  in
  let* active, _ = visit ~active:true Names.empty Ids.empty output in
  let rec check_rest levels = function
    | [] -> Ok active
    | step :: rest ->
        let* levels, _ = visit ~active:false Names.empty levels step in
        check_rest levels rest
  in
  check_rest active declarations

let resolve_step ~resolve { id; kind; inputs } =
  let call settings =
    let* model = resolve ~id settings in
    let invalid detail = Error (Invalid_declaration (id ^ " " ^ detail)) in
    if String.trim model.order = "" then invalid "needs a model order"
    else if String.trim model.instructions = "" then invalid "needs instructions"
    else if not (Panel_policy.valid_max_output_tokens model.max_output_tokens) then
      invalid "needs a positive max_output_tokens"
    else if not (Panel_policy.valid_timeout_s model.timeout_s) then
      invalid "needs a finite positive timeout_s"
    else Ok model
  in
  let+ kind =
    match kind with
    | Input -> Ok Input
    | Output -> Ok Output
    | Collect minimum -> Ok (Collect minimum)
    | Model settings -> let+ model = call settings in Model model
    | Compare settings -> let+ model = call settings in Compare model
  in
  { id; kind; inputs }

let compile_with ~resolve declarations =
  let* steps, output = index declarations in
  let* active = active_levels steps output declarations in
  let rec schedule waves = function
    | [] ->
        let waves = Levels.bindings waves |> List.map (fun (_, wave) -> List.rev wave) in
        Ok { waves; output_id = output.id }
    | step :: rest ->
        match Ids.find_opt step.id active with
        | None -> schedule waves rest
        | Some level ->
            let* step = resolve_step ~resolve step in
            let prepend wave = Some (step :: Option.value ~default:[] wave) in
            schedule (Levels.update level prepend waves) rest
  in
  schedule Levels.empty declarations

let compile steps = compile_with ~resolve:(fun ~id:_ model -> Ok model) steps
