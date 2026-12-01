type absence = { keeper_name : string; operation_id : Keeper_operation_id.t }

let schema = "masc.keeper_chat_operation.error.v1"
let unknown_operation_code = "unknown_operation"
let field = "absent_operation"

let public_error_json ?absence ~code ~message ~incident_id () =
  let fields =
    [ "schema", `String schema; "error", `String code; "message", `String message;
      "incident_id", `String incident_id ]
  in
  match absence with
  | None -> `Assoc fields
  | Some { keeper_name; operation_id } ->
      `Assoc ((field, `Assoc ["keeper_name", `String keeper_name;
        "operation_id", `String (Keeper_operation_id.to_string operation_id)]) :: fields)

let one key fields =
  match List.filter (fun (name, _) -> String.equal name key) fields with
  | [_, value] -> Some value
  | [] | _ :: _ :: _ -> None

let nonblank key fields =
  match one key fields with
  | Some (`String value) -> String.trim value <> ""
  | _ -> false

let is_error_envelope fields =
  one "schema" fields = Some (`String schema)
  && nonblank "message" fields && nonblank "incident_id" fields

let confirms_absence expected json =
  match json with
  | `Assoc fields when is_error_envelope fields
                      && one "error" fields = Some (`String unknown_operation_code) ->
      (match one field fields with
       | Some (`Assoc scope) ->
           one "keeper_name" scope = Some (`String expected.keeper_name)
           && one "operation_id" scope = Some (`String (Keeper_operation_id.to_string expected.operation_id))
       | _ -> false)
  | _ -> false

type cursor_refusal = Offset_past_rows | Offset_inside_row | Cursor_pair_mismatch

let all_of_cursor_refusal = [Offset_past_rows; Offset_inside_row; Cursor_pair_mismatch]

let cursor_refusal_to_wire = function
  | Offset_past_rows -> "since_offset_past_rows"
  | Offset_inside_row -> "since_offset_inside_row"
  | Cursor_pair_mismatch -> "cursor_mismatch"

let cursor_refusal_of_body body =
  match Yojson.Safe.from_string body with
  | `Assoc fields when is_error_envelope fields ->
    (match one "error" fields with
     | Some (`String code) ->
       List.find_opt (fun refusal -> String.equal (cursor_refusal_to_wire refusal) code)
         all_of_cursor_refusal
     | Some _ | None -> None)
  | _ -> None
  | exception Yojson.Json_error _ -> None
