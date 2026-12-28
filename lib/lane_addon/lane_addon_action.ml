open Result.Syntax
type state = Lane_action_laws.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown
type receipt = {
  instance_id : string; incarnation : string; request_id : string; requester : string;
  executor : Lane_addon_lifecycle.resource option; input_sha256 : string; action : Yojson.Safe.t;
  state : state; result : Yojson.Safe.t option; detail : string option;
}
type package_status = Lane_action_laws.package_status =
  | Package_confirmed | Package_failed_before_effect | Package_outcome_unknown
type package_result = { status : package_status; result : Yojson.Safe.t; output : Lane_addon_types.output option }
let state_name = function Queued -> "queued" | Running -> "running" | Confirmed -> "confirmed"
  | Failed_before_effect -> "failed_before_effect" | Outcome_unknown -> "outcome_unknown"
let to_json (r : receipt) = `Assoc ["instance_id", `String r.instance_id;
  "incarnation", `String r.incarnation; "request_id", `String r.request_id;
  "requester", `String r.requester; "executor", Json_encode.option Lane_addon_lifecycle.resource_to_json r.executor;
  "input_sha256", `String r.input_sha256; "action", r.action;
  "state", `String (state_name r.state); "result", Json_encode.option Fun.id r.result;
  "detail", Json_encode.option (fun value -> `String value) r.detail]
let text fields key = match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error ("missing non-blank " ^ key)
let object_ = function `Assoc fields -> Ok fields | _ -> Error "expected an object"
let unique = Lane_addon_json.unique
let exact ~context required = Json_decode_fields.object_fields ~context ~required
let canonical = Lane_addon_json.canonical
let input_digest json = Agent_core_sha256.hex (Yojson.Safe.to_string json)
let context instance_id = `Assoc ["instance_id", `String instance_id; "incarnation", `String instance_id]
let arguments ~instance_id ~request_id ~action = `Assoc ["context", context instance_id;
  "request_id", `String request_id; "action", action]
let of_json json =
  let* fields = exact ~context:"Add-on action" ["instance_id"; "incarnation"; "request_id"; "requester"; "executor";
    "input_sha256"; "action"; "state"; "result"; "detail"] json in
  let* instance_id = text fields "instance_id" in let* incarnation = text fields "incarnation" in
  let* request_id = text fields "request_id" in let* requester = text fields "requester" in
  let* input_sha256 = text fields "input_sha256" in
  let nullable_text name = match List.assoc name fields with `Null -> Ok None
    | _ -> text fields name |> Result.map Option.some in
  let* executor = match List.assoc "executor" fields with
    | `Null -> Ok None
    | value -> Lane_addon_lifecycle.resource_of_json value |> Result.map Option.some in
  let* detail = nullable_text "detail" in
  let* state = match List.assoc "state" fields with
    | `String "queued" -> Ok Queued | `String "running" -> Ok Running
    | `String "confirmed" -> Ok Confirmed | `String "failed_before_effect" -> Ok Failed_before_effect
    | `String "outcome_unknown" -> Ok Outcome_unknown | _ -> Error "invalid action state" in
  let* action = canonical (List.assoc "action" fields) in
  let* result = match List.assoc "result" fields with
    | `Null -> Ok None
    | `Assoc _ as value -> let* value = canonical value in Ok (Some value)
    | _ -> Error "retained action result must be an object or null" in
  let* () = match state,result with
    | Confirmed,None -> Error "confirmed action receipt requires a retained result"
    | Confirmed,Some _ | (Queued | Running | Failed_before_effect | Outcome_unknown),_ -> Ok () in
  let* normalized = canonical (arguments ~instance_id ~request_id ~action) in
  if incarnation <> instance_id || input_digest normalized <> input_sha256
  then Error "retained action identity or input digest mismatch"
  else Ok {instance_id;incarnation;request_id;requester;executor;input_sha256;action;state;result;detail}

(* Restrict advertised schemas to the subset the existing validator can
   enforce. Traverse containers here so nested required/additionalProperties
   and leaf enum/type constraints use the same validation path as host tools. *)
let schema_keys = ["type"; "properties"; "required"; "additionalProperties"; "items";
  "enum"; "const"; "description"; "title"; "oneOf"] @ Tool_input_bounds.keyword_names
type object_policy = Closed_objects | Declared_objects
type stored_file_scope = Disallowed | Root_container | In_member
let validate_stored_file_marker ~stored_file_scope ~kind fields =
  match List.assoc_opt Lane_addon_call_context.stored_file_marker fields, stored_file_scope with
  | None, (Disallowed | Root_container | In_member) -> Ok ()
  | Some (_ : Yojson.Safe.t), (Disallowed | Root_container) ->
      Error (Printf.sprintf "action schema declares an unsupported JSON Schema keyword %S"
        Lane_addon_call_context.stored_file_marker)
  | Some value, In_member ->
      (match kind, value with
       | "string", `Assoc [ "max_bytes", `Int max_bytes ]
         when 1 <= max_bytes && max_bytes <= Tool_blob_store.max_served_bytes ->
           Ok ()
       | _, (`Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) ->
           Error (Printf.sprintf {|%s goes on a string, as {"max_bytes": N} with N from 1 to %d|}
             Lane_addon_call_context.stored_file_marker Tool_blob_store.max_served_bytes))
let rec schema_node ~object_policy ~stored_file_scope schema =
  let* fields = object_ schema in let* () = unique fields in
  let allowed_key key =
    List.mem key schema_keys
    || (match stored_file_scope with
        | In_member -> String.equal key Lane_addon_call_context.stored_file_marker
        | Disallowed | Root_container -> false)
  in
  let* () =
    match List.find_opt (fun (key, _) -> not (allowed_key key)) fields with
    | None -> Ok ()
    | Some (key, _) ->
      Error (Printf.sprintf "action schema declares an unsupported JSON Schema keyword %S" key)
  in
  let* () =
    match Tool_input_bounds.malformed_declaration ~path:"schema" fields with
    | None -> Ok ()
    | Some defect -> Error defect.message
  in
  let* _ = Agent_core.Types.property_description schema in
  let* () = match List.assoc_opt "enum" fields with
    | None | Some (`List _) -> Ok () | Some _ -> Error "schema enum must be an array" in
  let* () = match List.assoc_opt "oneOf" fields with
    | None -> Ok ()
    | Some (`List (_ :: _ as branches)) ->
        let rec check index = function
          | [] -> Ok ()
          | branch :: rest ->
            (match schema_node ~object_policy ~stored_file_scope:Disallowed branch with
             | Error detail -> Error (Printf.sprintf "oneOf[%d]: %s" index detail)
             | Ok () -> check (index + 1) rest)
        in
        check 0 branches
    | Some _ -> Error "schema oneOf requires a nonempty array of supported schemas" in
  let* kind = text fields "type" in
  let* () = validate_stored_file_marker ~stored_file_scope ~kind fields in
  let member_scope = match stored_file_scope with
    | Disallowed -> Disallowed
    | Root_container | In_member -> In_member
  in
  match kind with
  | "object" when List.mem_assoc "oneOf" fields && not (List.mem_assoc "properties" fields) ->
      if List.mem_assoc "additionalProperties" fields || List.mem_assoc "required" fields
      then Error "object union constraints require declared properties"
      else Ok ()
  | "object" ->
      let* properties = match List.assoc_opt "properties" fields with
        | Some (`Assoc values) -> let* () = unique values in Ok values
        | _ -> Error "action object schema requires properties" in
      let* () = match List.assoc_opt "additionalProperties" fields with
        | Some (`Bool false) -> Ok ()
        | Some (`Bool true) -> (match object_policy with Declared_objects -> Ok ()
            | Closed_objects -> Error "action object schema requires additionalProperties=false")
        | Some _ | None -> Error "object schema requires an explicit additionalProperties policy" in
      let* () = match List.assoc_opt "required" fields with
        | None -> Ok ()
        | Some (`List values) -> let* names = Masc_result_list.map (function
            | `String name when List.mem_assoc name properties -> Ok name
            | _ -> Error "schema required must name declared properties") values in
            if List.length names = List.length (List.sort_uniq String.compare names) then Ok ()
            else Error "duplicate schema required member"
        | _ -> Error "schema required must be an array" in
      Masc_result_list.iter (fun (key, schema) ->
        match schema_node ~object_policy ~stored_file_scope:member_scope schema with
        | Ok () -> Ok ()
        | Error detail -> Error (Printf.sprintf "property %S: %s" key detail)) properties
  | "array" -> (match List.assoc_opt "items" fields with
      | Some schema -> Result.map_error (fun detail -> "items: " ^ detail)
                         (schema_node ~object_policy ~stored_file_scope:member_scope schema)
      | None -> Error "action array schema requires items")
  | "string" | "integer" | "number" | "boolean" -> Ok ()
  | _ -> Error "unsupported action schema type"
let validate_schema schema =
  let* _ = canonical schema in
  let* () = schema_node ~object_policy:Closed_objects ~stored_file_scope:Disallowed schema in
  let shape = Tool_input_contract.schema_shape schema in
  if shape.errors <> [] then Error (String.concat "; " shape.errors)
  else if List.sort String.compare shape.properties <> ["action"; "context"; "request_id"]
       || List.sort String.compare shape.required <> ["action"; "context"; "request_id"]
  then Error "action tool schema must require exactly context, request_id and action"
  else
    let* fields = object_ schema in
    let* properties = match List.assoc_opt "properties" fields with
      | Some (`Assoc fields) -> Ok fields | _ -> Error "missing action tool properties" in
    let kind name = match List.assoc_opt name properties with
      | Some (`Assoc fields) -> List.assoc_opt "type" fields | _ -> None in
    if kind "context" <> Some (`String "object") || kind "request_id" <> Some (`String "string")
       || kind "action" <> Some (`String "object")
    then Error "action tool requires object context, string request_id and object action"
    else let context = List.assoc "context" properties in
      let shape = Tool_input_contract.schema_shape context in
      if List.sort String.compare shape.properties <> ["incarnation"; "instance_id"]
         || List.sort String.compare shape.required <> ["incarnation"; "instance_id"]
      then Error "action context must require exactly instance_id and incarnation"
      else Ok ()
let describe_field_constraint
    ({ path; expected; actual } : Agent_core.Tool_input_validation.field_error) =
  let expectation = Agent_core.Tool_input_validation.describe_expected expected in
  match actual with
  | Missing -> Printf.sprintf "%s is required (%s)" path expectation
  | Received _ -> Printf.sprintf "%s requires %s" path expectation

let check_arguments ~include_input ~schema ~name ~args =
  Tool_input_contract.check_arguments ~contract:Declared_schema ~schema ~name ~args
  |> Result.map (fun _ -> ())
  |> Result.map_error (fun (rejection : Tool_input_contract.rejection) ->
    match include_input, rejection.violation with
    | false, Field_errors errors ->
        String.concat ", " (List.map describe_field_constraint errors)
    | false, Argument_out_of_range { path; keyword; declared } ->
        Printf.sprintf "%s must satisfy %s %s" path
          (Tool_input_contract.bound_keyword_json_name keyword)
          (Yojson.Safe.to_string declared)
    | true, _
    | false, (Schema_declares_required_without_properties
             | Schema_unusable _
             | Schema_bound_malformed _
             | Arguments_for_fieldless_schema
             | Retired_transition_alias _
             | Arguments_did_not_arrive
             | Unsupported_fields _
             | No_one_of_branch_matches
             | Several_one_of_branches_match
             | Validation_raised _) -> rejection.message)

let alternative_label index schema =
  let member key = Json_util.assoc_member_opt key schema in
  let title = List.find_map (fun key -> match member key with
    | Some (`String label) when String.trim label <> "" -> Some label
    | Some _ | None -> None) ["title"; "description"] in
  match title with
  | Some label -> label
  | None ->
      let constants = match member "properties" with
        | Some (`Assoc properties) ->
            List.filter_map (fun (key, property) ->
              Json_util.assoc_member_opt "const" property
              |> Option.map (fun value -> key ^ ": " ^ Yojson.Safe.to_string value)) properties
        | Some _ | None -> [] in
      match constants with
      | [] -> Printf.sprintf "Alternative %d" (index + 1)
      | _ :: _ -> String.concat " · " constants

let rec check_each f = function
  | [] -> Ok ()
  | item :: rest ->
    match f item with
    | Error _ as error -> error
    | Ok () -> check_each f rest

(* The host value check descends through properties and array items once,
   including closed objects and required fields. Its top-level tool oneOf
   convention is presence-based. Package alternatives instead count all
   successful value checks and keep branch diagnostics free of input. *)
let rec validate_node ?(include_input = true) ~name schema value =
  let* fields = object_ schema in
  let* () = alternatives ~name fields value in
  let property =
    if List.mem_assoc "oneOf" fields then `Assoc (List.remove_assoc "oneOf" fields)
    else schema
  in
  let wrapper = `Assoc ["type", `String "object"; "properties", `Assoc ["value", property];
    "required", `List [`String "value"]; "additionalProperties", `Bool false] in
  let* () = check_arguments ~include_input ~schema:wrapper ~name ~args:(`Assoc ["value", value]) in
  nested_constraints ~name fields value

and alternatives ~name fields value =
  match List.assoc_opt "oneOf" fields with
  | None -> Ok ()
  | Some (`List branches) ->
    let rec count index matched failures = function
      | [] ->
        let expected = name ^ " must match exactly one schema alternative" in
        (match matched with
         | 1 -> Ok ()
         | 0 ->
           let details = List.rev_map (fun (index, branch, reason) ->
             Printf.sprintf "%s: %s" (alternative_label index branch) reason) failures in
           Error (String.concat "\n" (expected :: details))
         | _ -> Error (Printf.sprintf "%s (%d matched)" expected matched))
      | branch :: rest ->
        match validate_node ~include_input:false ~name branch value with
        | Ok () -> count (index + 1) (matched + 1) [] rest
        | Error reason ->
          let failures = if matched = 0 then (index, branch, reason) :: failures else [] in
          count (index + 1) matched failures rest
    in
    count 0 0 [] branches
  | Some _ -> Error "schema oneOf requires an array"

and nested_constraints ~name fields value =
  (* Old package proofs can contain a malformed property description.
     A visited object projected every declared field, even absent options.
     An empty array never projected its item. Keep those branch decisions
     without projecting whole subtrees again. *)
  let description property =
    match Agent_core.Types.property_description property with
    | Ok _ -> Ok ()
    | Error detail -> Error (Tool_input_contract.schema_unusable_message ~name detail)
  in
  let visit ~project_item schema value =
    let* fields = object_ schema in
    let* () = alternatives ~name fields value in
    let* () = if project_item then description schema else Ok () in
    nested_constraints ~name fields value
  in
  match value with
  | `Assoc values ->
    (match List.assoc_opt "properties" fields with
     | Some (`Assoc properties) ->
       let* () = check_each (fun (_, child) -> description child) properties in
       check_each (fun (key, value) ->
         match List.assoc_opt key properties with
         | Some child -> visit ~project_item:false child value
         | None ->
           (match List.assoc_opt "additionalProperties" fields with
            | Some (`Bool true) -> Ok ()
            | Some _ | None -> Error ("unknown action field: " ^ key))) values
     | None when List.mem_assoc "oneOf" fields -> Ok ()
     | None | Some _ -> Error "object action requires declared properties")
  | `List values ->
    (match List.assoc_opt "items" fields, values with
     | Some _, [] -> Ok ()
     | Some schema, first :: rest ->
       let* () = visit ~project_item:true schema first in
       check_each (visit ~project_item:false schema) rest
     | None, _ -> Error "array action requires declared items")
  | _ -> Ok ()

let validate_value_schema schema =
  let* _ = canonical schema in
  schema_node ~object_policy:Declared_objects ~stored_file_scope:Root_container schema
let validate_input ~schema ~name input =
  let* input = canonical input in
  let* () = validate_node ~name schema input in Ok input
let validate_value ~schema ~name input =
  let* () = validate_value_schema schema in
  validate_input ~schema ~name input
let validate ~schema ~name input =
  let* () = validate_schema schema in
  validate_input ~schema ~name input
let decode_result ~store json =
  let* fields = exact ~context:"Add-on action answer" ["status"; "result"; "output"] json in
  let* status = Lane_action_wire.status_of_json (List.assoc "status" fields) in
  let* result = match List.assoc "result" fields with
    | `Assoc _ as value -> canonical value
    | _ -> Error "package action result must be an object" in
  let* output = match List.assoc "output" fields with
    | `Null ->
        (match status with
         | Package_confirmed -> Error "a confirmed action requires an observation"
         | Package_failed_before_effect | Package_outcome_unknown -> Ok None)
    | packet -> Result.map Option.some (Lane_addon_packet.decode ~store packet) in
  Ok {status; result; output}
