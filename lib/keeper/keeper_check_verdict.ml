module Ending = Keeper_check_ending

type t =
  | Passed
  | Failed of Ending.failed_steps
  | Stopped of string

let line_max_bytes = 8 * 1024

let result_field = "result"
let steps_field = "steps"
let reason_field = "reason"

(* The check's own words in an error text. [%S] would write every byte of
   Korean text as [\ddd]. *)
let quoted text = Yojson.Safe.to_string (`String text)

let of_object ~steps:known (json : Yojson.Safe.t) =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    (* The object holds the fields its [result] names, each once, and nothing
       else: a line with a field the RFC does not name is not a verdict. *)
    (match List.assoc_opt result_field fields with
     | Some (`String "passed") ->
       let* () =
         Json_decode_fields.object_members
           ~context:"passed verdict"
           ~required:[ result_field ]
           fields
       in
       Ok Passed
     | Some (`String "failed") ->
       let* () =
         Json_decode_fields.object_members
           ~context:"failed verdict"
           ~required:[ result_field; steps_field ]
           fields
       in
       let* failed = Ending.failed_steps_of_yojson (List.assoc steps_field fields) in
       (match List.find_opt (fun step -> not (List.mem step known)) (Ending.step_names failed) with
        | Some step ->
          Error (Printf.sprintf "step %s is not one of the check's steps" (quoted step))
        | None -> Ok (Failed failed))
     | Some (`String "stopped") ->
       let* () =
         Json_decode_fields.object_members
           ~context:"stopped verdict"
           ~required:[ result_field; reason_field ]
           fields
       in
       (match List.assoc reason_field fields with
        | `String reason when String.trim reason <> "" -> Ok (Stopped reason)
        | `String _ -> Error "\"stopped\" has a blank reason"
        | _ -> Error "\"reason\" is not a string")
     | Some (`String other) ->
       Error (Printf.sprintf "result %s is not a verdict" (quoted other))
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
  | line when String.length line > line_max_bytes ->
    Error
      (Printf.sprintf "the last line is %d bytes; a verdict is at most %d"
         (String.length line) line_max_bytes)
  | line ->
    (match Yojson.Safe.from_string line with
     | json -> of_object ~steps json
     | exception Yojson.Json_error detail ->
       Error ("the last line is not JSON: " ^ detail))
;;
