(** Tool_input_validation — Pre-dispatch validation of one tool argument object.

    Property type/enum/const/required, including nested objects and array
    items, go to
    [Agent_core.Tool_input_validation.validate] with the tool's full input
    schema, so a node inside a composition and a top-level Agent-Core call are
    held to the same rule. A mistyped scalar (e.g. string for integer) is a
    deterministic rejection carrying the field name, not a silent repair.

    Tools without a registered schema are rejected fail-closed.  Empty
    schemas are accepted only for empty/no-arg calls. *)
let is_internal_marker_key key = String.length key > 0 && Char.equal key.[0] '_'

let strip_internal_marker_args (args : Yojson.Safe.t) : Yojson.Safe.t =
  match args with
  | `Assoc fields ->
    `Assoc (List.filter (fun (key, _) -> not (is_internal_marker_key key)) fields)
  | _ -> args
;;

type numeric_keyword = Tool_input_bounds.numeric_keyword =
  | Minimum
  | Maximum
  | Exclusive_minimum
  | Exclusive_maximum

type count_keyword = Tool_input_bounds.count_keyword =
  | Min_length
  | Max_length
  | Min_items
  | Max_items

type bound_keyword = Tool_input_bounds.bound_keyword =
  | Numeric_bound of numeric_keyword
  | Count_bound of count_keyword

type violation =
  | Schema_not_registered
  | Schema_declares_required_without_properties
  | Schema_unusable of { detail : string }
  | Schema_bound_malformed of
      { path : string
      ; keyword : bound_keyword
      }
  | Arguments_for_fieldless_schema
  | Retired_transition_alias of { fields : string list }
  | Arguments_did_not_arrive
  | Unsupported_fields of { fields : string list }
  | No_one_of_branch_matches
  | Several_one_of_branches_match
  | Field_errors of Agent_core.Tool_input_validation.field_error list
  | Argument_out_of_range of
      { path : string
      ; keyword : bound_keyword
      ; declared : Yojson.Safe.t
      }
  | Validation_raised of { exception_text : string }

type rejection =
  { tool_name : string
  ; schema : Yojson.Safe.t option
  ; violation : violation
  ; message : string
  }

let required_names schema =
  match Json_util.assoc_member_opt "required" schema with
  | Some (`List items) ->
    List.filter_map
      (function
        | `String name -> Some name
        | _ -> None)
      items
  | _ -> []
;;

let schema_properties schema =
  match Json_util.assoc_member_opt "properties" schema with
  | Some (`Assoc props) -> props
  | _ -> []
;;

let schema_property_names schema =
  List.map fst (schema_properties schema)
;;

type schema_shape =
  { properties : string list
  ; required : string list
  ; one_of_required : string list list
  ; errors : string list
  }

let validated_property_names schema =
  match Json_util.assoc_member_opt "properties" schema with
  | None -> [], []
  | Some (`Assoc properties) -> List.map fst properties, []
  | Some other ->
    ( []
    , [ Printf.sprintf
          "properties: expected object, got %s"
          (Json_util.kind_name other)
      ] )
;;

let validated_required_names ?(path = "required") schema =
  match Json_util.assoc_member_opt "required" schema with
  | None -> [], []
  | Some (`List values) ->
    let names_rev, errors_rev =
      List.fold_left
        (fun (names, errors) value ->
           match value with
           | `String name ->
             let name = String.trim name in
             if String.equal name ""
             then
               ( names
               , Printf.sprintf "%s: expected non-empty string, got string" path
                 :: errors )
             else name :: names, errors
           | other ->
             ( names
             , Printf.sprintf
                 "%s: expected non-empty string, got %s"
                 path
                 (Json_util.kind_name other)
               :: errors ))
        ([], [])
        values
    in
    List.rev names_rev, List.rev errors_rev
  | Some other ->
    ( []
    , [ Printf.sprintf
          "%s: expected string array, got %s"
          path
          (Json_util.kind_name other)
      ] )
;;

let validated_one_of_required_names schema =
  match Json_util.assoc_member_opt "oneOf" schema with
  | None -> [], []
  | Some (`List cases) ->
    let mapped_cases =
      List.mapi
        (fun index case ->
           match case with
           | `Assoc _ ->
             let required, errors =
               validated_required_names
                 ~path:(Printf.sprintf "oneOf[%d].required" index)
                 case
             in
             Some required, errors
           | other ->
             ( None
             , [ Printf.sprintf
                   "oneOf[%d]: expected object, got %s"
                   index
                   (Json_util.kind_name other)
               ] ))
        cases
    in
    let required_rev, errors_rev =
      List.fold_left
        (fun (required_acc, error_acc) (required, errors) ->
           ( match required with
             | Some required -> required :: required_acc
             | None -> required_acc )
           , List.rev_append errors error_acc)
        ([], [])
        mapped_cases
    in
    List.rev required_rev, List.rev errors_rev
  | Some other ->
    ( []
    , [ Printf.sprintf
          "oneOf: expected object array, got %s"
          (Json_util.kind_name other)
      ] )
;;

let schema_shape schema =
  let properties, property_errors = validated_property_names schema in
  let required, required_errors = validated_required_names schema in
  let one_of_required, one_of_errors = validated_one_of_required_names schema in
  { properties
  ; required
  ; one_of_required
  ; errors = property_errors @ required_errors @ one_of_errors
  }
;;

let schema_shape_json schema =
  let shape = schema_shape schema in
  let base =
    [ "properties", Json_util.json_string_list shape.properties
    ; "required", Json_util.json_string_list shape.required
    ]
  in
  let fields =
    if shape.one_of_required = []
    then base
    else
      ( "one_of_required"
      , `List (List.map Json_util.json_string_list shape.one_of_required) )
      :: base
  in
  let fields =
    if shape.errors = []
    then fields
    else ("schema_errors", Json_util.json_string_list shape.errors) :: fields
  in
  `Assoc fields
;;

let schema_has_properties = function
  | `Assoc fields ->
    (match List.assoc_opt "properties" fields with
     | Some (`Assoc (_ :: _)) -> true
     | _ ->
       (match List.assoc_opt "oneOf" fields with
        | Some (`List (_ :: _)) -> true
        | _ -> false))
  | _ -> false
;;

let property_names schema =
  schema_property_names schema
;;

let forbids_additional_properties schema =
  match Json_util.assoc_member_opt "additionalProperties" schema with
  | Some (`Bool false) -> true
  | _ -> false
;;

let unsupported_arg_names schema = function
  | `Assoc fields when forbids_additional_properties schema ->
    let properties = property_names schema in
    fields
    |> List.filter_map (fun (name, _) ->
      if List.mem name properties then None else Some name)
    |> List.sort_uniq String.compare
  | _ -> []
;;

type one_of_branch = {
  required : string list;
  consts : (string * Yojson.Safe.t) list;
  (* Each group is a conjunction: [not: {required: [a;b]}] forbids both
     together, whereas [not: {anyOf: [{required:[a]};{required:[b]}]}]
     forbids either field. Flattening these forms loses that distinction. *)
  forbidden_required_groups : string list list;
}

let negated_required_groups branch =
  let required_group = function
    | `Assoc ["required", `List items] as schema
      when List.for_all (function `String _ -> true | _ -> false) items ->
        Some (required_names schema)
    | _ -> None in
  match Json_util.assoc_member_opt "not" branch with
  | Some (`Assoc ["anyOf", `List alternatives]) ->
      let groups = List.filter_map required_group alternatives in
      if List.length groups = List.length alternatives then groups else []
  | Some schema ->
      (match required_group schema with Some group -> [group] | None -> [])
  | None -> []
(* This presence checker covers the exact forms emitted by [[one_of]] and
   composition node schemas. Other JSON Schema predicates remain outside
   its existing partial-validation contract; they are not parsed as prose. *)

let one_of_branch_constraints schema =
  match Json_util.assoc_member_opt "oneOf" schema with
  | Some (`List branches) ->
    let constraints =
      List.filter_map
        (fun branch ->
           let required = required_names branch in
           if required = []
           then None
           else
             let consts =
               match Json_util.assoc_member_opt "properties" branch with
               | Some (`Assoc props) ->
                 List.filter_map
                   (fun (name, prop_schema) ->
                      match prop_schema with
                      | `Assoc prop_fields ->
                        (match List.assoc_opt "const" prop_fields with
                         | Some const_value -> Some (name, const_value)
                         | None -> None)
                      | _ -> None)
                   props
               | _ -> []
             in
             let forbidden_required_groups = negated_required_groups branch in
             Some { required; consts; forbidden_required_groups })
        branches
    in
    if List.length constraints = List.length branches then constraints else []
  | _ -> []
;;

let branch_label b =
  let const_parts =
    List.map
      (fun (name, value) ->
         Printf.sprintf "%s=%s" name (Yojson.Safe.to_string value))
      b.consts
  in
  let req_without_consts =
    List.filter (fun name -> not (List.mem_assoc name b.consts)) b.required
  in
  String.concat "+" (const_parts @ req_without_consts)
;;

let one_of_required_shape_error schema = function
  | `Assoc fields ->
    let branches = one_of_branch_constraints schema in
    if branches = []
    then None
    else (
      (* JSON Schema required checks key presence. Nullability and collection
         length belong to the field schema, not alternative selection. *)
      let key_is_present name = List.mem_assoc name fields in
      let const_field_matches name expected =
        match List.assoc_opt name fields with
        | Some actual -> Yojson.Safe.equal actual expected
        | None -> true (* const is optional; absence does not disqualify *)
      in
      let branch_matches branch =
        List.for_all key_is_present branch.required
        && not (List.exists (List.for_all key_is_present) branch.forbidden_required_groups)
        && List.for_all
             (fun (name, expected) -> const_field_matches name expected)
             branch.consts
      in
      let matching = List.filter branch_matches branches in
      match matching with
      | [ _ ] -> None
      | [] ->
        let options =
          branches |> List.map branch_label |> String.concat " | "
        in
        Some
          ( No_one_of_branch_matches
          , Printf.sprintf "arguments must include exactly one of: %s" options )
      | _ :: _ :: _ ->
        let options =
          matching |> List.map branch_label |> String.concat " | "
        in
        Some
          ( Several_one_of_branches_match
          , Printf.sprintf
              "arguments match multiple mutually exclusive schemas: %s"
              options ))
  | _ -> None
;;

(* The rejection names the fields the schema does accept, so the model can
   correct the call from the message alone instead of guessing a new name
   (analyst, 2026-08-22: agent → agent_name → author before it found the
   declared shape). *)
let schema_shape_error schema args =
  match unsupported_arg_names schema args with
  | name :: names ->
    let names_text = String.concat ", " (name :: names) in
    let accepted =
      match property_names schema with
      | [] -> "(none)"
      | accepted -> String.concat ", " accepted
    in
    Some
      ( Unsupported_fields { fields = name :: names }
      , Printf.sprintf
          "received unsupported field(s): %s; accepted: %s"
          names_text
          accepted )
  | [] -> one_of_required_shape_error schema args
;;

let bound_keyword_json_name = Tool_input_bounds.bound_keyword_json_name
let bounds_comparable = Tool_input_bounds.bounds_comparable
let constraint_declaration_paths = Tool_input_bounds.constraint_declaration_paths

let retired_transition_alias_names ~name = function
  | `Assoc fields when String.equal name "masc_transition" ->
    fields
    |> List.filter_map (fun (field, _) ->
      if String.equal field "to" || String.equal field "note" then Some field else None)
    |> List.sort_uniq String.compare
  | _ -> []
;;

let empty_tool_args = function
  | `Null | `Assoc [] -> true
  | _ -> false
;;

(* Empty input is an observed shape, not evidence of a transport loss.
   Name the required fields and reject before dispatch without guessing
   whether the caller omitted the arguments or supplied an empty object.
   [one_of_branch_constraints] is [] unless every branch requires a field. *)
let empty_args_rejection schema args =
  if not (empty_tool_args args)
  then None
  else
    match required_names schema with
    | [] ->
      (match one_of_branch_constraints schema with
       | [] -> None
       | branches ->
         let options =
           branches |> List.map branch_label |> String.concat " | "
         in
         Some
           (Printf.sprintf
              "received an empty input object. The input must include exactly one of: %s. Re-emit the \
               tool call with the input object populated."
              options))
    | required ->
      Some
        (Printf.sprintf
           "received an empty input object. Required field(s): %s. Re-emit the tool call with the \
            input object populated."
           (String.concat ", " required))
;;

(* Why an argument object was accepted; the telemetry reason label. *)
type accepted =
  | Accepted_empty_schema
  | Accepted_valid
  | Accepted_normalized
  | Accepted_external_subset

let accepted_reason = function
  | Accepted_external_subset -> "external_schema_subset"
  | Accepted_empty_schema -> "empty_schema"
  | Accepted_valid -> "valid"
  | Accepted_normalized -> "normalized"
;;

let violation_class = function
  | Schema_not_registered
  | Arguments_for_fieldless_schema
  | Retired_transition_alias _
  | Arguments_did_not_arrive
  | Unsupported_fields _
  | No_one_of_branch_matches
  | Several_one_of_branches_match
  | Field_errors _
  | Argument_out_of_range _ -> Tool_result.Policy_rejection
  | Schema_declares_required_without_properties
  | Schema_unusable _
  | Schema_bound_malformed _
  | Validation_raised _ -> Tool_result.Runtime_failure
;;

let violation_reason = function
  | Schema_not_registered -> "missing_schema"
  | Schema_declares_required_without_properties
  | Schema_unusable _
  | Schema_bound_malformed _ -> "malformed_schema"
  | Arguments_for_fieldless_schema -> "empty_schema_args"
  | Arguments_did_not_arrive -> "empty_args_required"
  | Retired_transition_alias _
  | Unsupported_fields _
  | No_one_of_branch_matches
  | Several_one_of_branches_match
  | Field_errors _
  | Argument_out_of_range _ -> "invalid_args"
  | Validation_raised _ -> "validation_exception"
;;

let rejection_result (rejection : rejection) =
  let class_ = violation_class rejection.violation in
  let data =
    match rejection.violation with
    | Validation_raised { exception_text } ->
      `Assoc
        [ "error", `String rejection.message
        ; "validation", `String "agent_core_tool_middleware"
        ; "exception", `String exception_text
        ]
    | Schema_not_registered
    | Schema_declares_required_without_properties
    | Schema_unusable _
    | Schema_bound_malformed _
    | Arguments_for_fieldless_schema
    | Retired_transition_alias _
    | Arguments_did_not_arrive
    | Unsupported_fields _
    | No_one_of_branch_matches
    | Several_one_of_branches_match
    | Field_errors _
    | Argument_out_of_range _ ->
      let base_data =
        [ "error", `String rejection.message
        ; "validation", `String "agent_core_tool_middleware"
        ; "reason", `String (violation_reason rejection.violation)
        ; "failure_class", `String (Tool_result.tool_failure_class_to_string class_)
        ]
      in
      (match rejection.schema with
       | None -> `Assoc base_data
       | Some schema -> `Assoc (("schema_shape", schema_shape_json schema) :: base_data))
  in
  Tool_result.Failed
    { Tool_result.effect_disposition = Tool_result.Effect_outcome_unknown
    ; class_
    ; message = rejection.message
    ; data_source = Tool_result.Explicit_data data
    ; metadata = None
    ; tool_name = rejection.tool_name
    ; duration_ms = 0.0
    }
;;

type argument_contract = Host_tool | Declared_schema | External_export

let refuses_fieldless_arguments = function
  | Host_tool | Declared_schema -> true
  | External_export -> false
;;

let schema_unusable_message ~name detail =
  Printf.sprintf "Tool '%s' input schema cannot be validated: %s" name detail
;;

let check_arguments ~contract ~(schema : Yojson.Safe.t option) ~name ~args =
  let prepared_args = match contract with
    | Host_tool -> strip_internal_marker_args args
    | Declared_schema | External_export -> args
  in
  let reject ~schema violation message =
    Error { tool_name = name; schema; violation; message }
  in
  match schema with
  | None ->
    reject
      ~schema:None
      Schema_not_registered
      (Printf.sprintf
         "Tool '%s' has no registered input schema; refusing schema-less dispatch"
         name)
  | Some schema when refuses_fieldless_arguments contract && not (schema_has_properties schema) ->
    if required_names schema <> []
    then
      reject
        ~schema:(Some schema)
        Schema_declares_required_without_properties
        (Printf.sprintf
           "Tool '%s' schema declares required fields without input properties"
           name)
    else if empty_tool_args prepared_args
    then Ok (prepared_args, Accepted_empty_schema)
    else
      reject
        ~schema:(Some schema)
        Arguments_for_fieldless_schema
        (Printf.sprintf "Tool '%s' declares no input fields but received arguments" name)
  | Some schema ->
    let reject = reject ~schema:(Some schema) in
    let retired_aliases = match contract with
      | Host_tool -> retired_transition_alias_names ~name prepared_args
      | Declared_schema | External_export -> []
    in
    (match retired_aliases with
     | alias :: aliases ->
       reject
         (Retired_transition_alias { fields = alias :: aliases })
         (Printf.sprintf
            "Tool '%s' received retired transition alias field(s): %s; use action \
             and notes"
            name
            (String.concat ", " (alias :: aliases)))
     | [] ->
       (match empty_args_rejection schema prepared_args with
        | Some message ->
          reject Arguments_did_not_arrive (Printf.sprintf "Tool '%s' %s" name message)
        | None ->
          (match (match contract with
                  | Host_tool | Declared_schema -> schema_shape_error schema prepared_args
                  | External_export ->
                      (* The oneOf presence checker above models host-generated
                         exact forms, not arbitrary external alternatives. Only
                         reject a top-level closed-property violation here. *)
                      let unsupported =
                        match Json_util.assoc_member_opt "patternProperties" schema with
                        | Some _ -> [] (* Pattern acceptance belongs to the worker. *)
                        | None -> unsupported_arg_names schema prepared_args
                      in
                      (match unsupported with
                       | [] -> None
                       | fields -> Some (Unsupported_fields { fields },
                           "received fields forbidden by additionalProperties=false"))) with
           | Some (violation, message) ->
             reject violation (Printf.sprintf "Tool '%s' %s" name message)
           | None ->
             (* The full schema, not its parameter projection: the projection
                keeps name/type/required only, so a composition node validated
                through it passed an [enum] value Agent-Core refuses on a
                top-level call. *)
             (match
                Agent_core.Types.tool_schema_of_input_schema
                  ~name
                  ~description:""
                  ~input_schema:schema
                  ()
              with
              | Error detail ->
                reject
                  (Schema_unusable { detail })
                  (schema_unusable_message ~name detail)
              | Ok authoritative ->
                (* Declared ranges are checked only once agent core has accepted
                   the declared types, so a mistyped value reports its type
                   error rather than a confusing range error. Top-level closed
                   properties were already checked by [schema_shape_error] /
                   [unsupported_arg_names] above, so skip the duplicate
                   top-level [undeclared_errors] pass here. *)
                (match
                   Agent_core.Tool_input_validation.validate
                     ~check_undeclared:false
                     authoritative
                     prepared_args
                 with
                 | Agent_core.Tool_input_validation.Invalid errors ->
                   reject
                     (Field_errors errors)
                     (Agent_core.Tool_input_validation.format_errors_inline
                        ~tool_name:name
                        ~args:prepared_args
                        errors)
                 | Agent_core.Tool_input_validation.Valid _ ->
                   (match Tool_input_bounds.schema_constraint_failure schema prepared_args with
                    | Some (Tool_input_bounds.Out_of_range { path; keyword; declared; message }) ->
                      reject
                        (Argument_out_of_range { path; keyword; declared })
                        (Printf.sprintf "Tool '%s' %s" name message)
                    | Some (Tool_input_bounds.Malformed_bound { path; keyword; message }) ->
                      reject
                        (Schema_bound_malformed { path; keyword })
                        (Printf.sprintf "Tool '%s' %s" name message)
                    | None ->
                      match contract with
                      | External_export -> Ok (prepared_args, Accepted_external_subset)
                      | Declared_schema -> Ok (prepared_args, Accepted_valid)
                      | Host_tool ->
                          if Yojson.Safe.equal prepared_args args
                          then Ok (prepared_args, Accepted_valid)
                          else Ok (prepared_args, Accepted_normalized)))))))
;;
