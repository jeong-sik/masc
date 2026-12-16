type t =
  | Passed
  | Failed of string list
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

let failed_steps ~step_known = function
  | `List [] -> Error "\"failed\" names no step"
  | `List items ->
    let rec collect seen = function
      | [] -> Ok (Failed (List.rev seen))
      | `String step :: rest ->
        if List.mem step seen
        then Error (Printf.sprintf "step %S is named twice" step)
        else if not (step_known step)
        then Error (Printf.sprintf "step %S is not one of the check's steps" step)
        else collect (step :: seen) rest
      | _ :: _ -> Error "\"steps\" holds a value that is not a string"
    in
    collect [] items
  | _ -> Error "\"steps\" is not a list"
;;

let of_object ~step_known (json : Yojson.Safe.t) =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    (match List.assoc_opt result_field fields with
     | Some (`String "passed") ->
       let* () = exact_fields ~result:"passed" [] fields in
       Ok Passed
     | Some (`String "failed") ->
       let* () = exact_fields ~result:"failed" [ steps_field ] fields in
       failed_steps ~step_known (List.assoc steps_field fields)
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
     | json -> of_object ~step_known:(fun step -> List.mem step steps) json
     | exception Yojson.Json_error detail ->
       Error ("the last line is not JSON: " ^ detail))
;;

let to_yojson = function
  | Passed -> `Assoc [ result_field, `String "passed" ]
  | Failed steps ->
    `Assoc
      [ result_field, `String "failed"
      ; steps_field, `List (List.map (fun step -> `String step) steps)
      ]
  | Stopped reason -> `Assoc [ result_field, `String "stopped"; reason_field, `String reason ]
;;

let of_yojson json = of_object ~step_known:(fun _ -> true) json
