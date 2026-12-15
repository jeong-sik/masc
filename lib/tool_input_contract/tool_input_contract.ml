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

type numeric_keyword =
  | Minimum
  | Maximum
  | Exclusive_minimum
  | Exclusive_maximum

type count_keyword =
  | Min_length
  | Max_length
  | Min_items
  | Max_items

type bound_keyword =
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

(* ---------------------------------------------------------------- *)
(* Declared range/length constraints                                  *)
(*                                                                    *)
(* Agent-Core's check reads type/enum/const/required and closed        *)
(* objects. Every bound reachable through properties and object        *)
(* items is read here and by no other tool-input checker on the        *)
(* check_arguments path. An identity-attached remote tool's schema     *)
(* never reaches it and is bounded by its server.                      *)
(* ---------------------------------------------------------------- *)

let numeric_keyword_json_name = function
  | Minimum -> "minimum"
  | Maximum -> "maximum"
  | Exclusive_minimum -> "exclusiveMinimum"
  | Exclusive_maximum -> "exclusiveMaximum"
;;

let count_keyword_json_name = function
  | Min_length -> "minLength"
  | Max_length -> "maxLength"
  | Min_items -> "minItems"
  | Max_items -> "maxItems"
;;

let numeric_keywords = [ Minimum; Maximum; Exclusive_minimum; Exclusive_maximum ]
let count_keywords = [ Min_length; Max_length; Min_items; Max_items ]

let constraint_keyword_json_names =
  List.map numeric_keyword_json_name numeric_keywords
  @ List.map count_keyword_json_name count_keywords
;;

let bound_keyword_json_name = function
  | Numeric_bound keyword -> numeric_keyword_json_name keyword
  | Count_bound keyword -> count_keyword_json_name keyword
;;

(** A rejection caused by declared constraints. [Out_of_range] is the
    caller's fault; [Malformed_bound] is masc's — a declared bound that
    cannot be read. Both fail closed, and both keep the field path and the
    keyword so the message names what to change. *)
type constraint_failure =
  | Out_of_range of
      { path : string
      ; keyword : bound_keyword
      ; declared : Yojson.Safe.t
      ; message : string
      }
  | Malformed_bound of
      { path : string
      ; keyword : bound_keyword
      ; message : string
      }

type numeric_value =
  | Numeric_int of int
  | Numeric_float of float

let numeric_of_json : Yojson.Safe.t -> numeric_value option = function
  | `Int value -> Some (Numeric_int value)
  | `Float value when Float.is_finite value -> Some (Numeric_float value)
  | `Intlit literal ->
    (match int_of_string_opt literal with
     | Some value -> Some (Numeric_int value)
     | None -> None)
  | `Float _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ -> None
;;

let integer_magnitude_limit = Float.ldexp 1.0 (Sys.int_size - 1)

(* Compare one native integer with one finite float without first rounding
   the integer to IEEE-754. [float_of_int] loses units above 2^53, which can
   otherwise make [maximum=9007199254740992.0] accept the integer one above
   it. OCaml ints occupy [Sys.int_size - 1] value bits; the positive limit is
   not itself representable as an int, while the negative limit is [min_int]. *)
let compare_int_float integer floating =
  if floating >= integer_magnitude_limit
  then -1
  else if floating < -.integer_magnitude_limit
  then 1
  else
    let integral_part = int_of_float floating in
    let comparison = Int.compare integer integral_part in
    if comparison <> 0
    then comparison
    else Float.compare (Float.of_int integer) floating
;;

let numeric_compare left right =
  match left, right with
  | Numeric_int left, Numeric_int right -> Int.compare left right
  | Numeric_int left, Numeric_float right -> compare_int_float left right
  | Numeric_float left, Numeric_int right -> -(compare_int_float right left)
  | Numeric_float left, Numeric_float right -> Float.compare left right
;;

let numeric_to_string = function
  | Numeric_int value -> string_of_int value
  | Numeric_float value -> Printf.sprintf "%g" value
;;

let count_bound_of_json : Yojson.Safe.t -> int option = function
  | `Int value when value >= 0 -> Some value
  | `Float value
    when Float.is_integer value
         && value >= 0.0
         && value < integer_magnitude_limit -> Some (int_of_float value)
  | `Intlit literal ->
    (match int_of_string_opt literal with
     | Some value when value >= 0 -> Some value
     | Some _ | None -> None)
  | `Int _
  | `Float _
  | `Null
  | `Bool _
  | `String _
  | `Assoc _
  | `List _
  -> None
;;

let schema_value_to_diagnostic_string = function
  | `Float value when not (Float.is_finite value) ->
    (match classify_float value with
     | FP_nan -> "NaN"
     | FP_infinite when value > 0.0 -> "Infinity"
     | FP_infinite -> "-Infinity"
     | FP_normal | FP_subnormal | FP_zero -> Printf.sprintf "%g" value)
  | value -> Yojson.Safe.to_string value
;;

let malformed_bound ~path ~keyword ~declared =
  Malformed_bound
    { path
    ; keyword
    ; message =
        Printf.sprintf
          "schema declares an unreadable %s for %s: %s"
          (bound_keyword_json_name keyword)
          path
          (schema_value_to_diagnostic_string declared)
    }
;;

(* A value whose JSON kind the keyword does not apply to is left alone:
   the declared [type] is enforced by the AGENT_CORE hook that already ran, so a
   surviving mismatch means the schema itself pairs a keyword with an
   incompatible type. [test_tool_input_validation] pins that no masc
   schema does. *)
let numeric_constraint_failure ~path ~keyword ~declared value =
  match numeric_of_json declared with
  | None -> Some (malformed_bound ~path ~keyword:(Numeric_bound keyword) ~declared)
  | Some bound ->
    let out_of_range message =
      Out_of_range { path; keyword = Numeric_bound keyword; declared; message }
    in
    (match numeric_of_json value with
     | None ->
       (match value with
        | `Float value when not (Float.is_finite value) ->
          Some (out_of_range (Printf.sprintf "%s must be a finite number" path))
        | `Intlit literal ->
          Some
            (out_of_range
               (Printf.sprintf
                  "%s integer literal %s is outside the native exact-comparison range"
                  path
                  literal))
        | `Int _ | `Float _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ ->
          None)
     | Some actual ->
       let comparison = numeric_compare actual bound in
       let violated =
         match keyword with
         | Minimum -> comparison < 0
         | Exclusive_minimum -> comparison <= 0
         | Maximum -> comparison > 0
         | Exclusive_maximum -> comparison >= 0
       in
       if not violated
       then None
       else (
         let actual_text = numeric_to_string actual in
         let bound_text = numeric_to_string bound in
         Some
           (out_of_range
              (match keyword with
               | Minimum ->
                 Printf.sprintf
                   "%s %s is below minimum %s"
                   path
                   actual_text
                   bound_text
               | Exclusive_minimum ->
                 Printf.sprintf
                   "%s %s is not greater than exclusiveMinimum %s"
                   path
                   actual_text
                   bound_text
               | Maximum ->
                 Printf.sprintf
                   "%s %s exceeds maximum %s"
                   path
                   actual_text
                   bound_text
               | Exclusive_maximum ->
                 Printf.sprintf
                   "%s %s is not less than exclusiveMaximum %s"
                   path
                   actual_text
                   bound_text))))
;;

let count_constraint_failure ~path ~keyword ~declared value =
  let measured =
    match keyword, value with
    | (Min_length | Max_length), `String text -> Some (String_util.utf8_length text)
    | (Min_items | Max_items), `List items -> Some (List.length items)
    | (Min_length | Max_length | Min_items | Max_items), _ -> None
  in
  match measured with
  | None -> None
  | Some actual ->
    (match count_bound_of_json declared with
     | None -> Some (malformed_bound ~path ~keyword:(Count_bound keyword) ~declared)
     | Some bound ->
       let violated =
         match keyword with
         | Min_length | Min_items -> actual < bound
         | Max_length | Max_items -> actual > bound
       in
       if not violated
       then None
       else
         Some
           (Out_of_range
              { path
              ; keyword = Count_bound keyword
              ; declared
              ; message =
              (match keyword with
               | Min_length ->
                 Printf.sprintf
                   "%s has %d character(s), below minLength %d"
                   path
                   actual
                   bound
               | Max_length ->
                 Printf.sprintf
                   "%s has %d character(s), above maxLength %d"
                   path
                   actual
                   bound
               | Min_items ->
                 Printf.sprintf
                   "%s has %d item(s), below minItems %d"
                   path
                   actual
                   bound
               | Max_items ->
                 Printf.sprintf
                   "%s has %d item(s), above maxItems %d"
                   path
                   actual
                   bound)
              }))
;;

let child_property_path parent name =
  if String.equal parent "" then name else parent ^ "." ^ name
;;

let rec constraint_failures ~path schema value =
  match schema with
  | `Assoc schema_fields ->
    let declared_here =
      List.filter_map
        (fun keyword ->
           match
             List.assoc_opt (numeric_keyword_json_name keyword) schema_fields
           with
           | None -> None
           | Some declared -> numeric_constraint_failure ~path ~keyword ~declared value)
        numeric_keywords
      @ List.filter_map
          (fun keyword ->
             match
               List.assoc_opt (count_keyword_json_name keyword) schema_fields
             with
             | None -> None
             | Some declared -> count_constraint_failure ~path ~keyword ~declared value)
          count_keywords
    in
    let nested =
      match value with
      | `Assoc value_fields ->
        (match List.assoc_opt "properties" schema_fields with
         | Some (`Assoc property_schemas) ->
           List.concat_map
             (fun (property_name, property_schema) ->
                match List.assoc_opt property_name value_fields with
                | None -> []
                | Some property_value ->
                  constraint_failures
                    ~path:(child_property_path path property_name)
                    property_schema
                    property_value)
             property_schemas
         | _ -> [])
      | `List items ->
        (match List.assoc_opt "items" schema_fields with
         | Some (`Assoc _ as item_schema) ->
           List.concat
             (List.mapi
                (fun index item ->
                   constraint_failures
                     ~path:(Printf.sprintf "%s[%d]" path index)
                     item_schema
                     item)
                items)
         | _ -> [])
      | _ -> []
    in
    declared_here @ nested
  | _ -> []
;;

(** Malformed declarations are schema defects independently of whether the
    corresponding optional argument was supplied. Checking them in a separate
    schema-only walk keeps an omitted field from turning fail-closed validation
    into a silent pass. *)
let rec malformed_schema_bound_failures ~path schema =
  match schema with
  | `Assoc schema_fields ->
    let declared_here =
      List.filter_map
        (fun keyword ->
           match
             List.assoc_opt (numeric_keyword_json_name keyword) schema_fields
           with
           | None -> None
           | Some declared ->
             (match numeric_of_json declared with
              | Some _ -> None
              | None ->
                Some
                  (malformed_bound ~path ~keyword:(Numeric_bound keyword) ~declared)))
        numeric_keywords
      @ List.filter_map
          (fun keyword ->
             match
               List.assoc_opt (count_keyword_json_name keyword) schema_fields
             with
             | None -> None
             | Some declared ->
               (match count_bound_of_json declared with
                | Some _ -> None
                | None ->
                  Some
                    (malformed_bound ~path ~keyword:(Count_bound keyword) ~declared)))
          count_keywords
    in
    let nested_properties =
      match List.assoc_opt "properties" schema_fields with
      | Some (`Assoc property_schemas) ->
        List.concat_map
          (fun (property_name, property_schema) ->
             malformed_schema_bound_failures
               ~path:(child_property_path path property_name)
               property_schema)
          property_schemas
      | _ -> []
    in
    let nested_items =
      match List.assoc_opt "items" schema_fields with
      | Some (`Assoc _ as item_schema) ->
        malformed_schema_bound_failures ~path:(path ^ "[]") item_schema
      | _ -> []
    in
    declared_here @ nested_properties @ nested_items
  | _ -> []
;;

let bounds_comparable ~schema value =
  let rec supports schema value =
    match schema with
    | `Assoc fields ->
      let allowed name check =
        match List.assoc_opt name fields with
        | None -> true
        | Some declared -> check declared in
      List.for_all (fun keyword ->
        allowed (numeric_keyword_json_name keyword) (fun declared ->
          Option.is_some (numeric_of_json declared)
          && match value with
             | `Intlit _ | `Float _ -> Option.is_some (numeric_of_json value)
             | _ -> true)) numeric_keywords
      && List.for_all (fun keyword ->
           allowed (count_keyword_json_name keyword) (fun declared ->
             Option.is_some (count_bound_of_json declared))) count_keywords
      && allowed "oneOf" (function
           | `List branches -> List.for_all (fun branch -> supports branch value) branches
           | _ -> false)
      && allowed "properties" (function
           | `Assoc props -> List.for_all (fun (k,child) ->
               supports child (Option.value (Json_util.assoc_member_opt k value) ~default:`Null)) props
           | _ -> false)
      && allowed "items" (fun items -> match value with
           | `List (_ :: _ as values) -> List.for_all (supports items) values
           | _ -> supports items `Null)
    | _ -> true
  in
  supports schema value
;;

(** First declared-constraint failure for [args], or [None]. A malformed
    bound is reported ahead of an out-of-range argument: masc's own schema
    defect must not be blamed on the caller. *)
let schema_constraint_failure schema args =
  match malformed_schema_bound_failures ~path:"" schema with
  | malformed :: _ -> Some malformed
  | [] ->
    let failures = constraint_failures ~path:"" schema args in
    (match failures with
     | [] -> None
     | first :: _ -> Some first)
;;

(** Every constraint declaration {!constraint_failures} can reach, as
    ["<field path>:<keyword>"]. Compared in tests against a raw scan of the
    whole schema so a declaration placed where the walker does not descend
    (a [oneOf] branch, a tuple-form [items]) is caught instead of silently
    unenforced. *)
let rec constraint_declaration_paths_at ~path schema =
  match schema with
  | `Assoc schema_fields ->
    let declared_here =
      List.filter_map
        (fun keyword_name ->
           if List.mem_assoc keyword_name schema_fields
           then Some (Printf.sprintf "%s:%s" path keyword_name)
           else None)
        constraint_keyword_json_names
    in
    let nested_properties =
      match List.assoc_opt "properties" schema_fields with
      | Some (`Assoc property_schemas) ->
        List.concat_map
          (fun (property_name, property_schema) ->
             constraint_declaration_paths_at
               ~path:(child_property_path path property_name)
               property_schema)
          property_schemas
      | _ -> []
    in
    let nested_items =
      match List.assoc_opt "items" schema_fields with
      | Some (`Assoc _ as item_schema) ->
        constraint_declaration_paths_at ~path:(path ^ "[]") item_schema
      | _ -> []
    in
    declared_here @ nested_properties @ nested_items
  | _ -> []
;;

let constraint_declaration_paths schema =
  constraint_declaration_paths_at ~path:"" schema
;;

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
                  (Printf.sprintf "Tool '%s' input schema cannot be validated: %s" name detail)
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
                   (match schema_constraint_failure schema prepared_args with
                    | Some (Out_of_range { path; keyword; declared; message }) ->
                      reject
                        (Argument_out_of_range { path; keyword; declared })
                        (Printf.sprintf "Tool '%s' %s" name message)
                    | Some (Malformed_bound { path; keyword; message }) ->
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
