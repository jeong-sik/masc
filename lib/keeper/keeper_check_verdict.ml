type failed_steps = string Failure_progress_laws.items

let step_names = Failure_progress_laws.named

type t =
  | Passed
  | Failed of failed_steps
  | Stopped of string

let result_field = "result"
let steps_field = "steps"
let reason_field = "reason"

(* The object holds the fields its [result] names, each once, and nothing
   else: a line with a field the RFC does not name is not a verdict. *)
let exact_fields ~result expected fields =
  let names = List.map fst fields in
  if List.length names <> List.length (List.sort_uniq String.compare names)
  then Error "a field is given twice"
  else (
    let expected = result_field :: expected in
    match List.find_opt (fun name -> not (List.mem name expected)) names with
    | Some extra -> Error (Printf.sprintf "%S has a field %S it does not take" result extra)
    | None ->
      (match List.find_opt (fun name -> not (List.mem name names)) expected with
       | Some missing -> Error (Printf.sprintf "%S needs a field %S" result missing)
       | None -> Ok ()))
;;

let failed_steps_to_yojson failed =
  `List (List.map (fun step -> `String step) (step_names failed))
;;

let failed_steps_of_yojson = function
  | `List items ->
    let rec collect seen = function
      | [] ->
        (match List.rev seen with
         | [] -> Error "no failed step is named"
         | step :: rest -> Ok (Failure_progress_laws.Items (step, rest)))
      | `String step :: _ when List.mem step seen ->
        Error (Printf.sprintf "step %S is named twice" step)
      | `String step :: rest -> collect (step :: seen) rest
      | _ :: _ -> Error "a failed step is not a string"
    in
    collect [] items
  | _ -> Error "the failed steps are not a list"
;;

let of_object ~steps:known (json : Yojson.Safe.t) =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    (match List.assoc_opt result_field fields with
     | Some (`String "passed") ->
       let* () = exact_fields ~result:"passed" [] fields in
       Ok Passed
     | Some (`String "failed") ->
       let* () = exact_fields ~result:"failed" [ steps_field ] fields in
       let* failed = failed_steps_of_yojson (List.assoc steps_field fields) in
       (match List.find_opt (fun step -> not (List.mem step known)) (step_names failed) with
        | Some step ->
          Error (Printf.sprintf "step %S is not one of the check's steps" step)
        | None -> Ok (Failed failed))
     | Some (`String "stopped") ->
       let* () = exact_fields ~result:"stopped" [ reason_field ] fields in
       (match List.assoc reason_field fields with
        | `String reason when String.trim reason <> "" -> Ok (Stopped reason)
        | `String _ -> Error "\"stopped\" has a blank reason"
        | _ -> Error "\"reason\" is not a string")
     | Some (`String other) -> Error (Printf.sprintf "result %S is not a verdict" other)
     | Some _ -> Error "\"result\" is not a string"
     | None -> Error "the object has no \"result\"")
  | _ -> Error "the last line is not a JSON object"
;;

let last_line stdout =
  let body =
    match String.ends_with ~suffix:"\n" stdout with
    | true -> String.sub stdout 0 (String.length stdout - 1)
    | false -> stdout
  in
  match String.rindex_opt body '\n' with
  | Some index -> String.sub body (index + 1) (String.length body - index - 1)
  | None -> body
;;

let of_output ~steps stdout =
  match last_line stdout with
  | "" -> Error "the output's last line is empty"
  | line ->
    (match Yojson.Safe.from_string line with
     | json -> of_object ~steps json
     | exception Yojson.Json_error detail ->
       Error ("the last line is not JSON: " ^ detail))
;;
