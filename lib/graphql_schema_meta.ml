module StringMap = Map.Make (String)
module StringSet = Set.Make (String)

let ( let* ) = Result.bind

let max_query_depth = 16
let max_selection_visits = 2048

(* The field merge check (§5.3.2) charges its own collecting and comparing, and
   it repeats work the main walk does once, so it has a larger budget. *)
let max_merge_visits = max_selection_visits * 4

let min_int32 = -2147483648
let max_int32 = 2147483647

type type_ref =
  | Ref_named of string
  | Ref_list of type_ref
  | Ref_non_null of type_ref

type arg_meta = {
  arg_name : string;
  arg_type : type_ref;
  arg_default : string option;
}

type field_meta = {
  field_name : string;
  field_args : arg_meta list;
  field_type : type_ref;
}

type type_kind =
  | Kind_scalar
  | Kind_object
  | Kind_interface
  | Kind_union
  | Kind_enum
  | Kind_input_object

type type_meta = {
  type_name : string;
  type_kind : type_kind;
  type_fields : field_meta list;
  type_interfaces : string list;
  type_possible : string list;
  type_enum_values : string list;
  type_input_fields : arg_meta list;
}

type t = {
  types : type_meta StringMap.t;
  query_type : string option;
  mutation_type : string option;
  subscription_type : string option;
}

let builtin_scalar_names = [ "Boolean"; "Float"; "ID"; "Int"; "String" ]
let builtin_scalars = StringSet.of_list builtin_scalar_names

let introspection_query =
  {|
    {
      __schema {
        queryType {
          name
        }
        mutationType {
          name
        }
        subscriptionType {
          name
        }
        types {
          kind
          name
          fields {
            name
            args {
              name
              defaultValue
              type {
                kind
                name
                ofType {
                  kind
                  name
                  ofType {
                    kind
                    name
                    ofType {
                      kind
                      name
                      ofType {
                        kind
                        name
                        ofType {
                          kind
                          name
                          ofType {
                            kind
                            name
                            ofType {
                              kind
                              name
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
            type {
              kind
              name
              ofType {
                kind
                name
                ofType {
                  kind
                  name
                  ofType {
                    kind
                    name
                    ofType {
                      kind
                      name
                      ofType {
                        kind
                        name
                        ofType {
                          kind
                          name
                          ofType {
                            kind
                            name
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
          interfaces {
            name
          }
          possibleTypes {
            name
          }
          enumValues {
            name
          }
          inputFields {
            name
            defaultValue
            type {
              kind
              name
              ofType {
                kind
                name
                ofType {
                  kind
                  name
                  ofType {
                    kind
                    name
                    ofType {
                      kind
                      name
                      ofType {
                        kind
                        name
                        ofType {
                          kind
                          name
                          ofType {
                            kind
                            name
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  |}

(* ------------------------------------------------------------------------- *)
(* Introspection JSON decoding & built-in meta-types                         *)
(* ------------------------------------------------------------------------- *)

let basic_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let basic_string key json =
  match basic_member key json with
  | Some (`String s) -> Some s
  | _ -> None

let basic_list key json =
  match basic_member key json with
  | Some (`List items) -> items
  | _ -> []

let rec parse_type_ref json =
  match basic_string "kind" json with
  | Some "NON_NULL" ->
      (match basic_member "ofType" json with
       | Some inner -> Ref_non_null (parse_type_ref inner)
       | None -> invalid_arg "introspection NON_NULL missing ofType")
  | Some "LIST" ->
      (match basic_member "ofType" json with
       | Some inner -> Ref_list (parse_type_ref inner)
       | None -> invalid_arg "introspection LIST missing ofType")
  | Some _ ->
      (match basic_string "name" json with
       | Some name -> Ref_named name
       | None -> invalid_arg "introspection named type missing name")
  | None -> invalid_arg "introspection type missing kind"

let rec named_type_of_ref = function
  | Ref_named name -> name
  | Ref_list inner | Ref_non_null inner -> named_type_of_ref inner

let rec format_type_ref = function
  | Ref_named name -> name
  | Ref_list inner -> "[" ^ format_type_ref inner ^ "]"
  | Ref_non_null inner -> format_type_ref inner ^ "!"

let parse_arg_meta json =
  let arg_name = Option.value ~default:"" (basic_string "name" json) in
  let arg_type =
    match basic_member "type" json with
    | Some typ -> parse_type_ref typ
    | None -> invalid_arg ("introspection arg missing type: " ^ arg_name)
  in
  let arg_default = basic_string "defaultValue" json in
  { arg_name; arg_type; arg_default }

let parse_field_meta json =
  let field_name = Option.value ~default:"" (basic_string "name" json) in
  (* graphql 0.14.0's Introspection.args_to_list accumulates arguments without
     List.rev, reversing multi-arg fields in __schema. Sorting by arg_name keeps
     canonical SDL output independent of introspection list order. *)
  let field_args =
    List.map parse_arg_meta (basic_list "args" json)
    |> List.sort (fun (a : arg_meta) (b : arg_meta) ->
           String.compare a.arg_name b.arg_name)
  in
  let field_type =
    match basic_member "type" json with
    | Some typ -> parse_type_ref typ
    | None -> invalid_arg ("introspection field missing type: " ^ field_name)
  in
  { field_name; field_args; field_type }

let parse_type_meta json =
  match basic_string "name" json, basic_string "kind" json with
  | Some type_name, Some kind_str ->
      let type_kind =
        match kind_str with
        | "SCALAR" -> Some Kind_scalar
        | "OBJECT" -> Some Kind_object
        | "INTERFACE" -> Some Kind_interface
        | "UNION" -> Some Kind_union
        | "ENUM" -> Some Kind_enum
        | "INPUT_OBJECT" -> Some Kind_input_object
        | _ -> None
      in
      Option.map
        (fun type_kind ->
          let sorted_names key =
            basic_list key json
            |> List.filter_map (basic_string "name")
            |> List.sort_uniq String.compare
          in
          {
            type_name;
            type_kind;
            type_fields = List.map parse_field_meta (basic_list "fields" json);
            type_interfaces = sorted_names "interfaces";
            type_possible = sorted_names "possibleTypes";
            type_enum_values =
              basic_list "enumValues" json
              |> List.filter_map (basic_string "name");
            (* The library builds this list by consing, so introspection
               returns input fields in reverse declaration order. Restore the
               declaration order so the printed SDL keeps it. *)
            type_input_fields =
              basic_list "inputFields" json
              |> List.map parse_arg_meta
              |> List.rev;
          })
        type_kind
  | None, None | None, Some _ | Some _, None -> None

let mk_scalar name =
  {
    type_name = name;
    type_kind = Kind_scalar;
    type_fields = [];
    type_interfaces = [];
    type_possible = [];
    type_enum_values = [];
    type_input_fields = [];
  }

let mk_enum name values =
  {
    type_name = name;
    type_kind = Kind_enum;
    type_fields = [];
    type_interfaces = [];
    type_possible = [];
    type_enum_values = values;
    type_input_fields = [];
  }

let mk_field ?(args = []) name field_type =
  { field_name = name; field_args = args; field_type }

let mk_object name fields =
  {
    type_name = name;
    type_kind = Kind_object;
    type_fields = fields;
    type_interfaces = [];
    type_possible = [];
    type_enum_values = [];
    type_input_fields = [];
  }

(* graphql 0.14.0's Introspection.types_of_schema walks user-defined schema
   roots before attaching __schema and __type, so the built-in introspection
   types are omitted from __schema.types. Registering their exact graphql 0.14.0
   definitions here lets upfront validation check __schema / __type subtrees
   with the same rules as ordinary object fields. *)
let builtin_introspection_types : type_meta list =
  let non_null t = Ref_non_null t in
  let list_of t = Ref_list t in
  let named s = Ref_named s in
  let str_t = named "String" in
  let bool_t = named "Boolean" in
  let include_deprecated_args =
    [
      {
        arg_name = "includeDeprecated";
        arg_type = bool_t;
        arg_default = Some "false";
      };
    ]
  in
  [
    mk_enum "__TypeKind"
      [
        "SCALAR";
        "OBJECT";
        "INTERFACE";
        "UNION";
        "ENUM";
        "INPUT_OBJECT";
        "LIST";
        "NON_NULL";
      ];
    mk_object "__EnumValue"
      [
        mk_field "name" (non_null str_t);
        mk_field "description" str_t;
        mk_field "isDeprecated" (non_null bool_t);
        mk_field "deprecationReason" str_t;
      ];
    mk_object "__InputValue"
      [
        mk_field "name" (non_null str_t);
        mk_field "description" str_t;
        mk_field "type" (non_null (named "__Type"));
        mk_field "defaultValue" str_t;
      ];
    mk_object "__Type"
      [
        mk_field "kind" (non_null (named "__TypeKind"));
        mk_field "name" str_t;
        mk_field "description" str_t;
        mk_field ~args:include_deprecated_args "fields"
          (list_of (non_null (named "__Field")));
        mk_field "interfaces" (list_of (non_null (named "__Type")));
        mk_field "possibleTypes" (list_of (non_null (named "__Type")));
        mk_field "ofType" (named "__Type");
        mk_field ~args:include_deprecated_args "inputFields"
          (list_of (non_null (named "__InputValue")));
        mk_field ~args:include_deprecated_args "enumValues"
          (list_of (non_null (named "__EnumValue")));
      ];
    mk_object "__Field"
      [
        mk_field "name" (non_null str_t);
        mk_field "description" str_t;
        mk_field ~args:include_deprecated_args "args"
          (non_null (list_of (non_null (named "__InputValue"))));
        mk_field "type" (non_null (named "__Type"));
        mk_field "isDeprecated" (non_null bool_t);
        mk_field "deprecationReason" str_t;
      ];
    mk_enum "__DirectiveLocation"
      [
        "QUERY";
        "MUTATION";
        "SUBSCRIPTION";
        "FIELD";
        "FRAGMENT_DEFINITION";
        "FRAGMENT_SPREAD";
        "INLINE_FRAGMENT";
        "VARIABLE_DEFINITION";
      ];
    mk_object "__Directive"
      [
        mk_field "name" (non_null str_t);
        mk_field "description" str_t;
        mk_field "locations"
          (non_null (list_of (non_null (named "__DirectiveLocation"))));
        mk_field ~args:include_deprecated_args "args"
          (non_null (list_of (non_null (named "__InputValue"))));
      ];
    mk_object "__Schema"
      [
        mk_field "types" (non_null (list_of (non_null (named "__Type"))));
        mk_field "queryType" (non_null (named "__Type"));
        mk_field "mutationType" (named "__Type");
        mk_field "subscriptionType" (named "__Type");
        mk_field "directives"
          (non_null (list_of (non_null (named "__Directive"))));
      ];
  ]

let add_if_missing meta acc =
  if StringMap.mem meta.type_name acc then acc
  else StringMap.add meta.type_name meta acc

let of_introspection_response json =
  let schema_json =
    match basic_member "data" json with
    | Some data -> basic_member "__schema" data
    | None -> None
  in
  let types_json =
    match schema_json with
    | Some s -> basic_list "types" s
    | None -> []
  in
  let parsed_types =
    List.fold_left
      (fun acc item ->
        match parse_type_meta item with
        | Some meta -> StringMap.add meta.type_name meta acc
        | None -> acc)
      StringMap.empty types_json
  in
  let types =
    List.fold_left
      (fun acc scalar_name -> add_if_missing (mk_scalar scalar_name) acc)
      parsed_types builtin_scalar_names
    |> fun acc ->
    List.fold_left
      (fun acc meta -> add_if_missing meta acc)
      acc builtin_introspection_types
  in
  let root_type_name key =
    match schema_json with
    | None -> None
    | Some s ->
        (match basic_member key s with
         | Some obj -> basic_string "name" obj
         | None -> None)
  in
  let query_type =
    match root_type_name "queryType" with
    | Some _ as qt -> qt
    | None -> if StringMap.mem "Query" types then Some "Query" else None
  in
  let mutation_type = root_type_name "mutationType" in
  let subscription_type = root_type_name "subscriptionType" in
  { types; query_type; mutation_type; subscription_type }

(* ------------------------------------------------------------------------- *)
(* Schema for Hive usage coordinates                                         *)
(* ------------------------------------------------------------------------- *)

let rec coordinate_type_ref : type_ref -> Graphql_hive_coordinates.type_ref =
  function
  | Ref_named name -> Named name
  | Ref_list inner -> List (coordinate_type_ref inner)
  | Ref_non_null inner -> Non_null (coordinate_type_ref inner)

let coordinate_input (arg : arg_meta) : Graphql_hive_coordinates.input_value =
  { input_name = arg.arg_name; input_type = coordinate_type_ref arg.arg_type }

let coordinate_field (field : field_meta) : Graphql_hive_coordinates.field =
  {
    field_name = field.field_name;
    arguments = List.map coordinate_input field.field_args;
    field_type = coordinate_type_ref field.field_type;
  }

let coordinate_named_type (meta : type_meta) :
    Graphql_hive_coordinates.named_type =
  match meta.type_kind with
  | Kind_scalar -> Scalar
  | Kind_enum -> Enum meta.type_enum_values
  | Kind_input_object ->
      Input_object (List.map coordinate_input meta.type_input_fields)
  | Kind_object -> Object (List.map coordinate_field meta.type_fields)
  | Kind_interface -> Interface (List.map coordinate_field meta.type_fields)
  | Kind_union -> Union

let coordinate_schema (schema : t) =
  Graphql_hive_coordinates.schema ~query:schema.query_type
    ~mutation:schema.mutation_type ~subscription:schema.subscription_type
    (StringMap.bindings schema.types
    |> List.map (fun (name, meta) -> (name, coordinate_named_type meta)))

(* ------------------------------------------------------------------------- *)
(* Canonical SDL printer                                                     *)
(* ------------------------------------------------------------------------- *)

let format_arg (a : arg_meta) =
  let base = a.arg_name ^ ": " ^ format_type_ref a.arg_type in
  match a.arg_default with
  | None -> base
  | Some default -> base ^ " = " ^ default

let format_field (f : field_meta) =
  let args =
    match f.field_args with
    | [] -> ""
    | list -> "(" ^ String.concat ", " (List.map format_arg list) ^ ")"
  in
  "  " ^ f.field_name ^ args ^ ": " ^ format_type_ref f.field_type

let format_type_sdl (t : type_meta) =
  match t.type_kind with
  | Kind_scalar -> "scalar " ^ t.type_name
  | Kind_enum ->
      let body =
        t.type_enum_values
        |> List.map (fun v -> "  " ^ v)
        |> String.concat "\n"
      in
      Printf.sprintf "enum %s {\n%s\n}" t.type_name body
  | Kind_union ->
      Printf.sprintf "union %s = %s" t.type_name
        (String.concat " | " t.type_possible)
  | Kind_interface ->
      let body =
        t.type_fields |> List.map format_field |> String.concat "\n"
      in
      Printf.sprintf "interface %s {\n%s\n}" t.type_name body
  | Kind_object ->
      let impl =
        match t.type_interfaces with
        | [] -> ""
        | ifaces -> " implements " ^ String.concat " & " ifaces
      in
      let body =
        t.type_fields |> List.map format_field |> String.concat "\n"
      in
      Printf.sprintf "type %s%s {\n%s\n}" t.type_name impl body
  | Kind_input_object ->
      let body =
        t.type_input_fields
        |> List.map (fun a -> "  " ^ format_arg a)
        |> String.concat "\n"
      in
      Printf.sprintf "input %s {\n%s\n}" t.type_name body

let sdl (schema : t) =
  let is_user_type name =
    (not (String.starts_with ~prefix:"__" name))
    && not (StringSet.mem name builtin_scalars)
  in
  StringMap.bindings schema.types
  |> List.filter_map (fun (name, meta) ->
         if is_user_type name then Some (format_type_sdl meta) else None)
  |> String.concat "\n\n"
  |> fun s -> s ^ "\n"

(* ------------------------------------------------------------------------- *)
(* GraphQL October 2021 §5 pre-execution document validation                 *)
(* ------------------------------------------------------------------------- *)

let is_composite = function
  | Kind_object | Kind_interface | Kind_union -> true
  | Kind_scalar | Kind_enum | Kind_input_object -> false

let is_input_kind = function
  | Kind_scalar | Kind_enum | Kind_input_object -> true
  | Kind_object | Kind_interface | Kind_union -> false

let is_non_null = function
  | Ref_non_null _ -> true
  | Ref_named _ | Ref_list _ -> false

let rec type_ref_of_ast : Graphql_parser.typ -> type_ref = function
  | Graphql_parser.NamedType s -> Ref_named s
  | Graphql_parser.ListType inner -> Ref_list (type_ref_of_ast inner)
  | Graphql_parser.NonNullType inner -> Ref_non_null (type_ref_of_ast inner)

let rec value_of_const_value : Graphql_parser.const_value -> Graphql_parser.value
    = function
  | `Null -> `Null
  | `Int i -> `Int i
  | `Float f -> `Float f
  | `String s -> `String s
  | `Bool b -> `Bool b
  | `Enum e -> `Enum e
  | `List items -> `List (List.map value_of_const_value items)
  | `Assoc fields ->
      `Assoc (List.map (fun (k, v) -> (k, value_of_const_value v)) fields)

let concrete_types_of (t : type_meta) =
  match t.type_kind with
  | Kind_object -> StringSet.singleton t.type_name
  | Kind_interface | Kind_union -> StringSet.of_list t.type_possible
  | Kind_scalar | Kind_enum | Kind_input_object -> StringSet.empty

let type_condition_compatible ~(parent : type_meta) ~(cond : type_meta) =
  is_composite cond.type_kind
  && not (StringSet.disjoint (concrete_types_of parent) (concrete_types_of cond))

let has_non_null_default = function
  | None -> false
  | Some raw -> not (String.equal (String.trim raw) "null")

let is_int32 i = i >= min_int32 && i <= max_int32

(* GraphQL October 2021 §5.8.5 AreTypesCompatible & IsVariableUsageAllowed *)
let rec are_types_compatible ~(var_type : type_ref) ~(location_type : type_ref)
    =
  match location_type, var_type with
  | Ref_non_null loc_inner, Ref_non_null var_inner ->
      are_types_compatible ~var_type:var_inner ~location_type:loc_inner
  | Ref_non_null _, (Ref_named _ | Ref_list _) -> false
  | (Ref_named _ | Ref_list _), Ref_non_null var_inner ->
      are_types_compatible ~var_type:var_inner ~location_type
  | Ref_list loc_inner, Ref_list var_inner ->
      are_types_compatible ~var_type:var_inner ~location_type:loc_inner
  | Ref_list _, Ref_named _ | Ref_named _, Ref_list _ -> false
  | Ref_named loc_name, Ref_named var_name -> String.equal var_name loc_name

let is_variable_usage_allowed ~(var_type : type_ref)
    ~(var_default : Graphql_parser.const_value option)
    ~(location_type : type_ref) ~(has_location_default : bool) =
  match location_type, var_type with
  | Ref_non_null nullable_loc, (Ref_named _ | Ref_list _) ->
      let has_non_null_var_default =
        match var_default with
        | Some `Null | None -> false
        | Some
            ( `Int _ | `Float _ | `String _ | `Bool _ | `Enum _ | `List _
            | `Assoc _ ) ->
            true
      in
      if (not has_non_null_var_default) && not has_location_default then false
      else are_types_compatible ~var_type ~location_type:nullable_loc
  | Ref_non_null _, Ref_non_null _
  | (Ref_named _ | Ref_list _), (Ref_named _ | Ref_list _ | Ref_non_null _) ->
      are_types_compatible ~var_type ~location_type

let typename_field_meta : field_meta =
  mk_field "__typename" (Ref_non_null (Ref_named "String"))

let schema_field_meta : field_meta =
  mk_field "__schema" (Ref_non_null (Ref_named "__Schema"))

let type_field_meta : field_meta =
  mk_field
    ~args:
      [
        {
          arg_name = "name";
          arg_type = Ref_non_null (Ref_named "String");
          arg_default = None;
        };
      ]
    "__type" (Ref_named "__Type")

let directive_if_args : arg_meta list =
  [
    {
      arg_name = "if";
      arg_type = Ref_non_null (Ref_named "Boolean");
      arg_default = None;
    };
  ]

let lookup_field_meta (schema : t) ~(parent : type_meta) (name : string) =
  if String.equal name "__typename" then Some typename_field_meta
  else if
    Option.equal String.equal (Some parent.type_name) schema.query_type
    && String.equal name "__schema"
  then Some schema_field_meta
  else if
    Option.equal String.equal (Some parent.type_name) schema.query_type
    && String.equal name "__type"
  then Some type_field_meta
  else
    List.find_opt
      (fun (fm : field_meta) -> String.equal fm.field_name name)
      parent.type_fields

type var_binding = {
  var_type : type_ref;
  var_default : Graphql_parser.const_value option;
}

let rec validate_value ~(index : type_meta StringMap.t)
    ~(var_env : var_binding StringMap.t) ~(used_vars : StringSet.t ref)
    ~(location_type : type_ref) ~(has_location_default : bool)
    ~(context : string) (value : Graphql_parser.value) =
  match value with
  | `Variable var_name ->
      used_vars := StringSet.add var_name !used_vars;
      (match StringMap.find_opt var_name var_env with
       | None ->
           Error
             (Printf.sprintf "Variable \"$%s\" is not defined (%s)" var_name
                context)
       | Some binding ->
           if
             is_variable_usage_allowed ~var_type:binding.var_type
               ~var_default:binding.var_default ~location_type
               ~has_location_default
           then Ok ()
           else
             Error
               (Printf.sprintf
                  "Variable \"$%s\" of type %s used in position expecting %s \
                   (%s)"
                  var_name
                  (format_type_ref binding.var_type)
                  (format_type_ref location_type)
                  context))
  | `Null ->
      if is_non_null location_type then
        Error
          (Printf.sprintf "Null value is not valid for non-null type %s (%s)"
             (format_type_ref location_type)
             context)
      else Ok ()
  | ( `Int _ | `Float _ | `String _ | `Bool _ | `Enum _ | `List _ | `Assoc _ )
    as non_null_val ->
      (match location_type with
       | Ref_non_null inner ->
           validate_value ~index ~var_env ~used_vars ~location_type:inner
             ~has_location_default:false ~context non_null_val
       | Ref_list inner ->
           (match non_null_val with
            | `List items ->
                List.fold_left
                  (fun acc item ->
                    let* () = acc in
                    validate_value ~index ~var_env ~used_vars
                      ~location_type:inner ~has_location_default:false ~context
                      item)
                  (Ok ()) items
            | _ ->
                (* GraphQL §3.11 single non-null element coerces to 1-item list. *)
                validate_value ~index ~var_env ~used_vars ~location_type:inner
                  ~has_location_default:false ~context non_null_val)
       | Ref_named type_name ->
           (match StringMap.find_opt type_name index with
            | None ->
                Error
                  (Printf.sprintf "Unknown input type %S (%s)" type_name context)
            | Some tm ->
                (match tm.type_kind with
                 | Kind_object | Kind_interface | Kind_union ->
                     Error
                       (Printf.sprintf "Type %s is not an input type (%s)"
                          type_name context)
                 | Kind_scalar ->
                     (match type_name, non_null_val with
                      | "Int", `Int i when is_int32 i -> Ok ()
                      | "Int", _ ->
                          Error
                            (Printf.sprintf
                               "Expected 32-bit Int literal for %s" context)
                      | "Float", `Int _ -> Ok ()
                      | "Float", `Float f when Float.is_finite f -> Ok ()
                      | "Float", _ ->
                          Error
                            (Printf.sprintf "Expected Float literal for %s"
                               context)
                      | "String", `String _ -> Ok ()
                      | "String", _ ->
                          Error
                            (Printf.sprintf "Expected String literal for %s"
                               context)
                      | "Boolean", `Bool _ -> Ok ()
                      | "Boolean", _ ->
                          Error
                            (Printf.sprintf "Expected Boolean literal for %s"
                               context)
                      | "ID", `String _ -> Ok ()
                      | "ID", `Int i when is_int32 i -> Ok ()
                      | "ID", _ ->
                          Error
                            (Printf.sprintf "Expected ID literal for %s" context)
                      | _, _ -> Ok ())
                 | Kind_enum ->
                     (match non_null_val with
                      | `Enum ev
                        when List.exists (String.equal ev) tm.type_enum_values ->
                          Ok ()
                      | `Enum ev ->
                          Error
                            (Printf.sprintf
                               "Unknown enum value %S for %s (%s)" ev type_name
                               context)
                      | _ ->
                          Error
                            (Printf.sprintf
                               "Expected enum literal of type %s (%s)" type_name
                               context))
                 | Kind_input_object ->
                     (match non_null_val with
                      | `Assoc fields ->
                          validate_input_object_fields ~index ~var_env
                            ~used_vars ~type_name ~expected:tm.type_input_fields
                            fields
                      | _ ->
                          Error
                            (Printf.sprintf
                               "Expected input object literal of type %s (%s)"
                               type_name context)))))

and validate_input_object_fields ~(index : type_meta StringMap.t)
    ~(var_env : var_binding StringMap.t) ~(used_vars : StringSet.t ref)
    ~(type_name : string) ~(expected : arg_meta list)
    (provided : (string * Graphql_parser.value) list) =
  let* seen =
    List.fold_left
      (fun acc (k, v) ->
        let* seen = acc in
        if StringSet.mem k seen then
          Error
            (Printf.sprintf "Duplicate input field %S on input type %s" k
               type_name)
        else
          match
            List.find_opt
              (fun (am : arg_meta) -> String.equal am.arg_name k)
              expected
          with
          | None ->
              Error
                (Printf.sprintf "Unknown input field %S on input type %s" k
                   type_name)
          | Some am ->
              let* () =
                validate_value ~index ~var_env ~used_vars
                  ~location_type:am.arg_type
                  ~has_location_default:(has_non_null_default am.arg_default)
                  ~context:(Printf.sprintf "%s.%s" type_name k)
                  v
              in
              Ok (StringSet.add k seen))
      (Ok StringSet.empty) provided
  in
  List.fold_left
    (fun acc (am : arg_meta) ->
      let* () = acc in
      if
        is_non_null am.arg_type
        && Option.is_none am.arg_default
        && not (StringSet.mem am.arg_name seen)
      then
        Error
          (Printf.sprintf "Missing required input field %S on input type %s"
             am.arg_name type_name)
      else Ok ())
    (Ok ()) expected

let validate_arguments ~(index : type_meta StringMap.t)
    ~(var_env : var_binding StringMap.t) ~(used_vars : StringSet.t ref)
    ~(context : string) (expected : arg_meta list)
    (provided : (string * Graphql_parser.value) list) =
  let* seen =
    List.fold_left
      (fun acc (k, v) ->
        let* seen = acc in
        if StringSet.mem k seen then
          Error (Printf.sprintf "Duplicate argument %S on %s" k context)
        else
          match
            List.find_opt
              (fun (am : arg_meta) -> String.equal am.arg_name k)
              expected
          with
          | None -> Error (Printf.sprintf "Unknown argument %S on %s" k context)
          | Some am ->
              let* () =
                validate_value ~index ~var_env ~used_vars
                  ~location_type:am.arg_type
                  ~has_location_default:(has_non_null_default am.arg_default)
                  ~context:(Printf.sprintf "argument %S on %s" k context)
                  v
              in
              Ok (StringSet.add k seen))
      (Ok StringSet.empty) provided
  in
  List.fold_left
    (fun acc (am : arg_meta) ->
      let* () = acc in
      if
        is_non_null am.arg_type
        && Option.is_none am.arg_default
        && not (StringSet.mem am.arg_name seen)
      then
        Error (Printf.sprintf "Missing required argument %S on %s" am.arg_name context)
      else Ok ())
    (Ok ()) expected

let validate_selection_directives ~(index : type_meta StringMap.t)
    ~(var_env : var_binding StringMap.t) ~(used_vars : StringSet.t ref)
    (directives : Graphql_parser.directive list) =
  let* _seen =
    List.fold_left
      (fun acc (d : Graphql_parser.directive) ->
        let* seen = acc in
        match d.name with
        | "include" | "skip" ->
            if StringSet.mem d.name seen then
              Error (Printf.sprintf "Duplicate directive @%s" d.name)
            else
              let* () =
                validate_arguments ~index ~var_env ~used_vars
                  ~context:("directive @" ^ d.name)
                  directive_if_args d.arguments
              in
              Ok (StringSet.add d.name seen)
        | other -> Error (Printf.sprintf "Unknown directive @%s" other))
      (Ok StringSet.empty) directives
  in
  Ok ()

(* ------------------------------------------------------------------------- *)
(* GraphQL October 2021 §5.3.2 Field Selection Merging                       *)
(* ------------------------------------------------------------------------- *)

let rec equal_value (v1 : Graphql_parser.value) (v2 : Graphql_parser.value) =
  match v1, v2 with
  | `Null, `Null -> true
  | `Int a, `Int b -> Int.equal a b
  | `Float a, `Float b -> Float.equal a b
  | `String a, `String b -> String.equal a b
  | `Bool a, `Bool b -> Bool.equal a b
  | `Enum a, `Enum b -> String.equal a b
  | `Variable a, `Variable b -> String.equal a b
  | `List a, `List b -> List.equal equal_value a b
  | `Assoc a, `Assoc b -> equal_sorted_pairs a b
  | ( `Null | `Int _ | `Float _ | `String _ | `Bool _ | `Enum _ | `Variable _
    | `List _ | `Assoc _ ),
    _ ->
      false

and equal_sorted_pairs a b =
  let sort xs =
    List.sort (fun (k1, _) (k2, _) -> String.compare k1 k2) xs
  in
  List.equal
    (fun (k1, v1) (k2, v2) -> String.equal k1 k2 && equal_value v1 v2)
    (sort a) (sort b)

let rec same_response_shape ~(index : type_meta StringMap.t) (t1 : type_ref)
    (t2 : type_ref) =
  match t1, t2 with
  | Ref_non_null i1, Ref_non_null i2 -> same_response_shape ~index i1 i2
  | Ref_non_null _, (Ref_named _ | Ref_list _)
  | (Ref_named _ | Ref_list _), Ref_non_null _ ->
      false
  | Ref_list i1, Ref_list i2 -> same_response_shape ~index i1 i2
  | Ref_list _, Ref_named _ | Ref_named _, Ref_list _ -> false
  | Ref_named n1, Ref_named n2 ->
      (match StringMap.find_opt n1 index, StringMap.find_opt n2 index with
       | Some m1, Some m2 ->
           if is_composite m1.type_kind && is_composite m2.type_kind then true
           else String.equal n1 n2
       | None, None | None, Some _ | Some _, None -> String.equal n1 n2)

let parents_can_overlap (p1 : type_meta) (p2 : type_meta) =
  let distinct_objects =
    match p1.type_kind, p2.type_kind with
    | Kind_object, Kind_object -> not (String.equal p1.type_name p2.type_name)
    | ( ( Kind_object | Kind_interface | Kind_union | Kind_scalar | Kind_enum
        | Kind_input_object ),
        ( Kind_object | Kind_interface | Kind_union | Kind_scalar | Kind_enum
        | Kind_input_object ) ) ->
        false
  in
  (not distinct_objects)
  && not (StringSet.disjoint (concrete_types_of p1) (concrete_types_of p2))

type collected_field = {
  cf_parent : type_meta;
  cf_field : Graphql_parser.field;
  cf_meta : field_meta;
  cf_node : int;
      (** Where the parsed field sits in the document, see [node_id] in
          {!validate_fields_can_merge}. *)
}

let response_key (f : Graphql_parser.field) =
  match f.alias with
  | Some alias -> alias
  | None -> f.name

let add_grouped key item map =
  let existing =
    match StringMap.find_opt key map with
    | Some xs -> xs
    | None -> []
  in
  StringMap.add key (item :: existing) map

let validate_fields_can_merge ~(schema : t)
    ~(frag_map : Graphql_parser.fragment StringMap.t) ~(parent : type_meta)
    (selections : Graphql_parser.selection list) =
  let visits = ref 0 in
  let consume () =
    incr visits;
    if !visits > max_merge_visits then
      Error
        (Printf.sprintf "Query selection count exceeds maximum (%d)"
           max_merge_visits)
    else Ok ()
  in
  (* A selection list is named by where it sits in the document, never by its
     address or its contents. Hashing the contents would put every copy of a
     repeated fragment in one bucket, and the tables below would scan that
     bucket on every ask. The operation's own selections are list 0, a fragment
     body is numbered by the fragment's name, and the selections of a field or
     of an inline fragment are numbered as that node. A node is numbered by the
     list it is in and its index there, so a parsed field has one number however
     many spreads reach it. *)
  let root_list = 0 in
  let counter = ref root_list in
  let positions : (int * int, int) Hashtbl.t = Hashtbl.create 64 in
  let fragment_lists : (string, int) Hashtbl.t = Hashtbl.create 16 in
  let number table key =
    match Hashtbl.find_opt table key with
    | Some id -> id
    | None ->
        incr counter;
        Hashtbl.add table key !counter;
        !counter
  in
  let node_id ~list ~index = number positions (list, index) in
  let fragment_list name = number fragment_lists name in
  let rec collect ~visiting ~(parent : type_meta) ~list
      (sels : Graphql_parser.selection list) acc =
    List.fold_left
      (fun res (index, sel) ->
        let* acc = res in
        let* () = consume () in
        match sel with
        | Graphql_parser.Field f ->
            (match lookup_field_meta schema ~parent f.name with
             | None ->
                 Error
                   (Printf.sprintf "Unknown field %S on type %s" f.name
                      parent.type_name)
             | Some cf_meta ->
                 let entry =
                   { cf_parent = parent
                   ; cf_field = f
                   ; cf_meta
                   ; cf_node = node_id ~list ~index }
                 in
                 Ok (add_grouped (response_key f) entry acc))
        | Graphql_parser.InlineFragment inf ->
            let* next_parent =
              match inf.type_condition with
              | None -> Ok parent
              | Some cname ->
                  (match StringMap.find_opt cname schema.types with
                   | Some tm -> Ok tm
                   | None ->
                       Error (Printf.sprintf "Unknown type condition %S" cname))
            in
            collect ~visiting ~parent:next_parent
              ~list:(node_id ~list ~index) inf.selection_set acc
        | Graphql_parser.FragmentSpread spread ->
            if StringSet.mem spread.name visiting then Ok acc
            else
              (match StringMap.find_opt spread.name frag_map with
               | None ->
                   Error (Printf.sprintf "Unknown fragment %S" spread.name)
               | Some frag ->
                   (match StringMap.find_opt frag.type_condition schema.types with
                    | None ->
                        Error
                          (Printf.sprintf "Unknown type %S on fragment %S"
                             frag.type_condition frag.name)
                    | Some cond ->
                        collect
                          ~visiting:(StringSet.add spread.name visiting)
                          ~parent:cond ~list:(fragment_list spread.name)
                          frag.selection_set acc)))
      (Ok acc)
      (List.mapi (fun index sel -> (index, sel)) sels)
  in
  let target_composite (cf : collected_field) =
    let target_name = named_type_of_ref cf.cf_meta.field_type in
    match StringMap.find_opt target_name schema.types with
    | Some tm when is_composite tm.type_kind -> Some tm
    | Some _ | None -> None
  in
  (* A fragment spread in ten places reaches the same fragment body ten times,
     and every pair of fields that share a response key reaches the bodies
     again. [collected] keeps what [collect] found for a list, and [compared]
     the pairs that already passed, so the work follows the distinct lists and
     pairs of the document and not how often a fragment is spread. A cache miss
     is charged for its selections and every pair is charged when it is asked
     for, leaf or not, so a document that repeats one response key many times
     meets the budget. A pair that failed ended the validation, so a pair on
     record has passed. *)
  let collected : (int * string, collected_field list StringMap.t) Hashtbl.t =
    Hashtbl.create 64
  in
  let compared : (int * int * bool, unit) Hashtbl.t = Hashtbl.create 64 in
  let collect_root ~(parent : type_meta) ~list sels =
    let key = (list, parent.type_name) in
    match Hashtbl.find_opt collected key with
    | Some grouped -> Ok grouped
    | None ->
        let* grouped =
          collect ~visiting:StringSet.empty ~parent ~list sels StringMap.empty
        in
        Hashtbl.replace collected key grouped;
        Ok grouped
  in
  let rec check_selection_set ~(parent : type_meta) ~list
      (sels : Graphql_parser.selection list) =
    let* grouped = collect_root ~parent ~list sels in
    StringMap.fold
      (fun key rev_entries acc ->
        let* () = acc in
        let entries = List.rev rev_entries in
        let* () =
          List.fold_left
            (fun acc entry ->
              let* () = acc in
              match target_composite entry with
              | Some target ->
                  check_selection_set ~parent:target ~list:entry.cf_node
                    entry.cf_field.selection_set
              | None -> Ok ())
            (Ok ()) entries
        in
        check_pairs_in_list ~require_same_name_and_args:true key entries)
      grouped (Ok ())
  and check_pairs_in_list ~require_same_name_and_args key = function
    | [] | [ _ ] -> Ok ()
    | a :: rest ->
        let* () =
          List.fold_left
            (fun acc b ->
              let* () = acc in
              check_pair ~require_same_name_and_args key a b)
            (Ok ()) rest
        in
        check_pairs_in_list ~require_same_name_and_args key rest
  and check_pair ~require_same_name_and_args key (a : collected_field)
      (b : collected_field) =
    let* () = consume () in
    if not (same_response_shape ~index:schema.types a.cf_meta.field_type b.cf_meta.field_type)
    then
      Error
        (Printf.sprintf
           "Field conflict on response key %S: incompatible return types %s \
            and %s"
           key
           (format_type_ref a.cf_meta.field_type)
           (format_type_ref b.cf_meta.field_type))
    else
      let pair_overlaps =
        require_same_name_and_args && parents_can_overlap a.cf_parent b.cf_parent
      in
      let* () =
        if not pair_overlaps then Ok ()
        else if not (String.equal a.cf_field.name b.cf_field.name) then
          Error
            (Printf.sprintf
               "Field conflict on response key %S: %S and %S have different \
                field names"
               key a.cf_field.name b.cf_field.name)
        else if not (equal_sorted_pairs a.cf_field.arguments b.cf_field.arguments)
        then
          Error
            (Printf.sprintf
               "Field conflict on response key %S: arguments differ" key)
        else Ok ()
      in
      match target_composite a, target_composite b with
      | Some target_a, Some target_b ->
          let pair = (a.cf_node, b.cf_node, pair_overlaps) in
          if Hashtbl.mem compared pair then Ok ()
          else
            let* grouped_a =
              collect_root ~parent:target_a ~list:a.cf_node
                a.cf_field.selection_set
            in
            let* grouped_b =
              collect_root ~parent:target_b ~list:b.cf_node
                b.cf_field.selection_set
            in
            let* () =
              StringMap.fold
                (fun child_key entries_a acc ->
                  let* () = acc in
                  match StringMap.find_opt child_key grouped_b with
                  | None -> Ok ()
                  | Some entries_b ->
                      List.fold_left
                        (fun acc ca ->
                          let* () = acc in
                          List.fold_left
                            (fun acc cb ->
                              let* () = acc in
                              check_pair ~require_same_name_and_args:pair_overlaps
                                child_key ca cb)
                            (Ok ()) entries_b)
                        (Ok ()) entries_a)
                grouped_a (Ok ())
            in
            Hashtbl.replace compared pair ();
            Ok ()
      | Some _, None | None, Some _ | None, None -> Ok ()
  in
  check_selection_set ~parent ~list:root_list selections

(* ------------------------------------------------------------------------- *)
(* Document validation entrypoint                                            *)
(* ------------------------------------------------------------------------- *)

let check_fragment_cycles (frag_map : Graphql_parser.fragment StringMap.t) =
  let rec walk_selections ~visiting ~visited
      (sels : Graphql_parser.selection list) =
    List.fold_left
      (fun acc sel ->
        let* visited = acc in
        match sel with
        | Graphql_parser.Field f ->
            walk_selections ~visiting ~visited f.selection_set
        | Graphql_parser.InlineFragment inf ->
            walk_selections ~visiting ~visited inf.selection_set
        | Graphql_parser.FragmentSpread spread ->
            if StringSet.mem spread.name visiting then
              Error (Printf.sprintf "Cyclic fragment spread %S" spread.name)
            else if StringSet.mem spread.name visited then Ok visited
            else
              (match StringMap.find_opt spread.name frag_map with
               | None ->
                   Error (Printf.sprintf "Unknown fragment %S" spread.name)
               | Some frag ->
                   let* visited =
                     walk_selections
                       ~visiting:(StringSet.add spread.name visiting)
                       ~visited frag.selection_set
                   in
                   Ok (StringSet.add spread.name visited)))
      (Ok visited) sels
  in
  let* _visited =
    StringMap.fold
      (fun name (frag : Graphql_parser.fragment) acc ->
        let* visited = acc in
        if StringSet.mem name visited then Ok visited
        else
          let* visited =
            walk_selections ~visiting:(StringSet.singleton name) ~visited
              frag.selection_set
          in
          Ok (StringSet.add name visited))
      frag_map (Ok StringSet.empty)
  in
  Ok ()

let validate_document (schema : t) ?(allow_mutations = true) ?operation_name
    (doc : Graphql_parser.document) =
  let index = schema.types in
  let ops, frags =
    List.fold_left
      (fun (ops, frags) def ->
        match def with
        | Graphql_parser.Operation op -> (op :: ops, frags)
        | Graphql_parser.Fragment frag -> (ops, frag :: frags))
      ([], []) doc
  in
  let ops = List.rev ops in
  let frags = List.rev frags in
  (* §5.1.1.1 Operation Name Uniqueness *)
  let* _seen_op_names =
    List.fold_left
      (fun acc (op : Graphql_parser.operation) ->
        let* seen = acc in
        match op.name with
        | None -> Ok seen
        | Some name ->
            if StringSet.mem name seen then
              Error (Printf.sprintf "Duplicate operation %S" name)
            else Ok (StringSet.add name seen))
      (Ok StringSet.empty) ops
  in
  (* §5.1.2.1 Lone Anonymous Operation *)
  let* () =
    if
      List.length ops > 1
      && List.exists
           (fun (op : Graphql_parser.operation) -> Option.is_none op.name)
           ops
    then Error "Anonymous operation must be the only defined operation"
    else Ok ()
  in
  (* §5.5.1.1 Fragment Name Uniqueness *)
  let* frag_map =
    List.fold_left
      (fun acc (frag : Graphql_parser.fragment) ->
        let* m = acc in
        if StringMap.mem frag.name m then
          Error (Printf.sprintf "Duplicate fragment %S" frag.name)
        else Ok (StringMap.add frag.name frag m))
      (Ok StringMap.empty) frags
  in
  (* §5.5.1.2 Fragments on Composite Types & §5.7.2 directives on fragments *)
  let* () =
    StringMap.fold
      (fun _ (frag : Graphql_parser.fragment) acc ->
        let* () = acc in
        let* () =
          match frag.directives with
          | [] -> Ok ()
          | (d : Graphql_parser.directive) :: _ ->
              (match d.name with
               | "include" | "skip" ->
                   Error
                     (Printf.sprintf
                        "Directive @%s is not allowed on fragment definition %S"
                        d.name frag.name)
               | other -> Error (Printf.sprintf "Unknown directive @%s" other))
        in
        match StringMap.find_opt frag.type_condition index with
        | None ->
            Error
              (Printf.sprintf "Unknown type %S on fragment %S"
                 frag.type_condition frag.name)
        | Some cond ->
            if is_composite cond.type_kind then Ok ()
            else
              Error
                (Printf.sprintf
                   "Fragment %S cannot be defined on non-composite type %s"
                   frag.name frag.type_condition))
      frag_map (Ok ())
  in
  (* §5.5.2.2 No Fragment Cycles across all defined fragments *)
  let* () = check_fragment_cycles frag_map in
  (* Operation selection *)
  let* selected_op =
    match operation_name, ops with
    | (None | Some _), [] -> Error "Document contains no operation"
    | None, [ op ] -> Ok op
    | None, _ :: _ :: _ ->
        Error "Operation name is required for multi-operation document"
    | Some wanted, (_ :: _ as list) ->
        (match
           List.find_opt
             (fun (op : Graphql_parser.operation) ->
               Option.equal String.equal op.name (Some wanted))
             list
         with
         | Some op -> Ok op
         | None -> Error (Printf.sprintf "Unknown operation %S" wanted))
  in
  (* §5.2.1 GET mutation gate on the selected operation *)
  let* () =
    match selected_op.optype with
    | Graphql_parser.Mutation when not allow_mutations ->
        Error "Mutations are not permitted over GET"
    | Graphql_parser.Query | Graphql_parser.Mutation
    | Graphql_parser.Subscription ->
        Ok ()
  in
  let used_frags = ref StringSet.empty in
  let validate_operation (op : Graphql_parser.operation) =
    let* root_meta =
      match op.optype with
      | Graphql_parser.Subscription ->
          (match schema.subscription_type with
           | None | Some _ -> Error "Subscriptions are not supported")
      | Graphql_parser.Mutation ->
          (match schema.mutation_type with
           | None -> Error "Mutations are not supported"
           | Some name ->
               (match StringMap.find_opt name index with
                | Some m -> Ok m
                | None -> Error "Mutation root type missing from schema"))
      | Graphql_parser.Query ->
          (match schema.query_type with
           | None -> Error "Query root type missing from schema"
           | Some name ->
               (match StringMap.find_opt name index with
                | Some m -> Ok m
                | None -> Error "Query root type missing from schema"))
    in
    let* () =
      if op.directives <> [] then
        Error "Directives are not supported on operation definitions"
      else if op.selection_set = [] then
        Error "Query must select at least one field"
      else Ok ()
    in
    (* §5.8.1 Variable Uniqueness & §5.8.2 Variables Are Input Types *)
    let* var_env =
      List.fold_left
        (fun acc (vd : Graphql_parser.variable_definition) ->
          let* env = acc in
          if StringMap.mem vd.name env then
            Error (Printf.sprintf "Duplicate variable \"$%s\"" vd.name)
          else
            let var_type = type_ref_of_ast vd.typ in
            let named = named_type_of_ref var_type in
            let* () =
              match StringMap.find_opt named index with
              | None ->
                  Error
                    (Printf.sprintf "Unknown type %S on variable \"$%s\"" named
                       vd.name)
              | Some tm ->
                  if is_input_kind tm.type_kind then Ok ()
                  else
                    Error
                      (Printf.sprintf
                         "Variable \"$%s\" cannot have non-input type %s"
                         vd.name named)
            in
            let* () =
              match vd.default_value with
              | None -> Ok ()
              | Some cv ->
                  let dummy_used = ref StringSet.empty in
                  validate_value ~index ~var_env:StringMap.empty
                    ~used_vars:dummy_used ~location_type:var_type
                    ~has_location_default:false
                    ~context:(Printf.sprintf "default value for \"$%s\"" vd.name)
                    (value_of_const_value cv)
            in
            Ok
              (StringMap.add vd.name
                 { var_type; var_default = vd.default_value }
                 env))
        (Ok StringMap.empty) op.variable_definitions
    in
    let used_vars = ref StringSet.empty in
    let visits = ref 0 in
    let consume_visit () =
      incr visits;
      if !visits > max_selection_visits then
        Error
          (Printf.sprintf "Query selection count exceeds maximum (%d)"
             max_selection_visits)
      else Ok ()
    in
    let rec validate_selection_set ~visiting ~depth ~(parent : type_meta)
        (selections : Graphql_parser.selection list) =
      if depth > max_query_depth then
        Error (Printf.sprintf "Query depth exceeds maximum (%d)" max_query_depth)
      else
        List.fold_left
          (fun acc sel ->
            let* () = acc in
            validate_selection ~visiting ~depth ~parent sel)
          (Ok ()) selections
    and validate_selection ~visiting ~depth ~(parent : type_meta) = function
      | Graphql_parser.Field f ->
          (* Only field selections count toward the visit budget. Fragment
             spreads and inline fragments are transparent markers, matching
             the depth rule: Relay's generated union branches expand to many
             marker selections but only one variant's fields run per row. *)
          let* () = consume_visit () in
          let* () =
            validate_selection_directives ~index ~var_env ~used_vars f.directives
          in
          if String.equal f.name "__typename" then
            if not (is_composite parent.type_kind) then
              Error
                (Printf.sprintf "Cannot select \"__typename\" on leaf type %s"
                   parent.type_name)
            else if f.arguments <> [] then
              Error "Field \"__typename\" does not accept arguments"
            else if f.selection_set <> [] then
              Error "Field \"__typename\" must not have a selection set"
            else Ok ()
          else
            let is_root_introspection =
              Option.equal String.equal (Some parent.type_name)
                schema.query_type
              && (String.equal f.name "__schema" || String.equal f.name "__type")
            in
            let* fm =
              if is_root_introspection then
                Ok
                  (if String.equal f.name "__schema" then schema_field_meta
                   else type_field_meta)
              else
                match parent.type_kind with
                | Kind_union ->
                    Error
                      (Printf.sprintf
                         "Cannot select field %S directly on union type %s; \
                          use an inline fragment"
                         f.name parent.type_name)
                | Kind_scalar | Kind_enum | Kind_input_object ->
                    Error
                      (Printf.sprintf "Cannot select field %S on leaf type %s"
                         f.name parent.type_name)
                | Kind_object | Kind_interface ->
                    (match
                       List.find_opt
                         (fun (fm : field_meta) ->
                           String.equal fm.field_name f.name)
                         parent.type_fields
                     with
                     | None ->
                         Error
                           (Printf.sprintf "Unknown field %S on type %s" f.name
                              parent.type_name)
                     | Some fm -> Ok fm)
            in
            let* () =
              validate_arguments ~index ~var_env ~used_vars
                ~context:(Printf.sprintf "field %s.%s" parent.type_name f.name)
                fm.field_args f.arguments
            in
            let target_name = named_type_of_ref fm.field_type in
            (match StringMap.find_opt target_name index with
             | None ->
                 if f.selection_set <> [] then
                   Error
                     (Printf.sprintf
                        "Field %s.%s returns scalar %s and must not have a \
                         selection set"
                        parent.type_name f.name target_name)
                 else Ok ()
             | Some target ->
                 if is_composite target.type_kind then
                   if f.selection_set = [] then
                     Error
                       (Printf.sprintf
                          "Field %s.%s of type %s must have a selection set"
                          parent.type_name f.name target_name)
                   else
                     validate_selection_set ~visiting ~depth:(depth + 1)
                       ~parent:target f.selection_set
                 else if f.selection_set <> [] then
                   Error
                     (Printf.sprintf
                        "Field %s.%s of leaf type %s must not have a selection \
                         set"
                        parent.type_name f.name target_name)
                 else Ok ())
      | Graphql_parser.InlineFragment inf ->
          let* () =
            validate_selection_directives ~index ~var_env ~used_vars
              inf.directives
          in
          let* next_parent =
            match inf.type_condition with
            | None -> Ok parent
            | Some cond_name ->
                (match StringMap.find_opt cond_name index with
                 | None ->
                     Error
                       (Printf.sprintf "Unknown type condition %S" cond_name)
                 | Some cond ->
                     if type_condition_compatible ~parent ~cond then Ok cond
                     else
                       Error
                         (Printf.sprintf
                            "Fragment condition %s is incompatible with parent \
                             type %s"
                            cond_name parent.type_name))
          in
          (* Inline fragments are transparent to depth: only field nesting
             counts, so Relay's fragment-heavy selections do not inflate it. *)
          validate_selection_set ~visiting ~depth ~parent:next_parent
            inf.selection_set
      | Graphql_parser.FragmentSpread spread ->
          let* () =
            validate_selection_directives ~index ~var_env ~used_vars
              spread.directives
          in
          if StringSet.mem spread.name visiting then
            Error (Printf.sprintf "Cyclic fragment spread %S" spread.name)
          else
            (match StringMap.find_opt spread.name frag_map with
             | None -> Error (Printf.sprintf "Unknown fragment %S" spread.name)
             | Some (frag : Graphql_parser.fragment) ->
                 used_frags := StringSet.add spread.name !used_frags;
                 (match StringMap.find_opt frag.type_condition index with
                  | None ->
                      Error
                        (Printf.sprintf "Unknown type %S on fragment %S"
                           frag.type_condition frag.name)
                  | Some cond ->
                      if type_condition_compatible ~parent ~cond then
                        (* Fragment spreads are transparent to depth, like
                           inline fragments above. *)
                        validate_selection_set
                          ~visiting:(StringSet.add spread.name visiting)
                          ~depth ~parent:cond frag.selection_set
                      else
                        Error
                          (Printf.sprintf
                             "Fragment %S on %s cannot be spread on %s"
                             frag.name frag.type_condition parent.type_name)))
    in
    let* () =
      validate_selection_set ~visiting:StringSet.empty ~depth:0
        ~parent:root_meta op.selection_set
    in
    (* §5.8.4 All Variables Used *)
    let* () =
      List.fold_left
        (fun acc (vd : Graphql_parser.variable_definition) ->
          let* () = acc in
          if StringSet.mem vd.name !used_vars then Ok ()
          else Error (Printf.sprintf "Variable \"$%s\" is never used" vd.name))
        (Ok ()) op.variable_definitions
    in
    (* §5.3.2 Field Selection Merging *)
    validate_fields_can_merge ~schema ~frag_map ~parent:root_meta
      op.selection_set
  in
  let* () =
    List.fold_left
      (fun acc op ->
        let* () = acc in
        validate_operation op)
      (Ok ()) ops
  in
  (* §5.5.1.4 Fragments Must Be Used *)
  let* () =
    StringMap.fold
      (fun name _ acc ->
        let* () = acc in
        if StringSet.mem name !used_frags then Ok ()
        else Error (Printf.sprintf "Fragment %S is never used" name))
      frag_map (Ok ())
  in
  Ok selected_op

(* ------------------------------------------------------------------------- *)
(* GraphQL October 2021 §6.1.2 CoerceVariableValues                          *)
(* ------------------------------------------------------------------------- *)

let rec const_value_of_yojson : Yojson.Safe.t -> Graphql_parser.const_value =
  function
  | `Null -> `Null
  | `Bool b -> `Bool b
  | `Int i -> `Int i
  | `Intlit s ->
      (match int_of_string_opt s with
       | Some i -> `Int i
       | None -> `String s)
  | `Float f -> `Float f
  | `String s -> `String s
  | `Assoc fields ->
      `Assoc (List.map (fun (k, v) -> (k, const_value_of_yojson v)) fields)
  | `List items -> `List (List.map const_value_of_yojson items)

let index_unique_json_fields ~context (fields : (string * Yojson.Safe.t) list) =
  List.fold_left
    (fun acc (k, v) ->
      let* map = acc in
      if StringMap.mem k map then
        Error (Printf.sprintf "Duplicate key %S in %s" k context)
      else Ok (StringMap.add k v map))
    (Ok StringMap.empty) fields

let rec coerce_json_value ~(index : type_meta StringMap.t) ~(path : string)
    (expected : type_ref) (json : Yojson.Safe.t) :
    (Graphql_parser.const_value, string) result =
  match json with
  | `Null ->
      if is_non_null expected then
        Error
          (Printf.sprintf "Value at %s of non-null type %s must not be null"
             path (format_type_ref expected))
      else Ok `Null
  | ( `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ )
    as non_null_json ->
      (match expected with
       | Ref_non_null inner ->
           coerce_json_value ~index ~path inner non_null_json
       | Ref_list inner ->
           (match non_null_json with
            | `List items ->
                let* rev_items =
                  List.fold_left
                    (fun acc item ->
                      let* xs = acc in
                      let* cv =
                        coerce_json_value ~index ~path:(path ^ "[]") inner item
                      in
                      Ok (cv :: xs))
                    (Ok []) items
                in
                Ok (`List (List.rev rev_items))
            | _ ->
                (* GraphQL §3.11 single non-null element coerces to 1-item list. *)
                let* cv = coerce_json_value ~index ~path inner non_null_json in
                Ok (`List [ cv ]))
       | Ref_named type_name ->
           (match StringMap.find_opt type_name index with
            | None ->
                Error (Printf.sprintf "Unknown input type %S at %s" type_name path)
            | Some tm ->
                (match tm.type_kind with
                 | Kind_object | Kind_interface | Kind_union ->
                     Error
                       (Printf.sprintf "Type %s is not an input type at %s"
                          type_name path)
                 | Kind_scalar ->
                     (match type_name, non_null_json with
                      | "Int", `Int i when is_int32 i -> Ok (`Int i)
                      | "Int", `Intlit s ->
                          (match int_of_string_opt s with
                           | Some i when is_int32 i -> Ok (`Int i)
                           | Some _ | None ->
                               Error
                                 (Printf.sprintf
                                    "Variable %s expected 32-bit Int" path))
                      | "Int", _ ->
                          Error
                            (Printf.sprintf "Variable %s expected 32-bit Int"
                               path)
                      | "Float", `Float f when Float.is_finite f ->
                          Ok (`Float f)
                      | "Float", `Int i -> Ok (`Float (float_of_int i))
                      | "Float", `Intlit s ->
                          (match float_of_string_opt s with
                           | Some f when Float.is_finite f -> Ok (`Float f)
                           | Some _ | None ->
                               Error
                                 (Printf.sprintf
                                    "Variable %s expected finite Float" path))
                      | "Float", _ ->
                          Error
                            (Printf.sprintf "Variable %s expected finite Float"
                               path)
                      | "String", `String s -> Ok (`String s)
                      | "String", _ ->
                          Error
                            (Printf.sprintf "Variable %s expected String" path)
                      | "Boolean", `Bool b -> Ok (`Bool b)
                      | "Boolean", _ ->
                          Error
                            (Printf.sprintf "Variable %s expected Boolean" path)
                      | "ID", `String s -> Ok (`String s)
                      | "ID", `Int i when is_int32 i -> Ok (`Int i)
                      | "ID", `Intlit s ->
                          (match int_of_string_opt s with
                           | Some i when is_int32 i -> Ok (`Int i)
                           | Some _ | None ->
                               Error
                                 (Printf.sprintf "Variable %s expected ID" path))
                      | "ID", _ ->
                          Error (Printf.sprintf "Variable %s expected ID" path)
                      | _, _ -> Ok (const_value_of_yojson non_null_json))
                 | Kind_enum ->
                     (match non_null_json with
                      | `String s
                        when List.exists (String.equal s) tm.type_enum_values ->
                          Ok (`Enum s)
                      | `String s ->
                          Error
                            (Printf.sprintf
                               "Invalid enum value %S for %s at %s" s type_name
                               path)
                      | _ ->
                          Error
                            (Printf.sprintf
                               "Variable %s expected enum %s string" path
                               type_name))
                 | Kind_input_object ->
                     (match non_null_json with
                      | `Assoc fields ->
                          let* field_map =
                            index_unique_json_fields ~context:path fields
                          in
                          let* () =
                            StringMap.fold
                              (fun k _ acc ->
                                let* () = acc in
                                if
                                  List.exists
                                    (fun (am : arg_meta) ->
                                      String.equal am.arg_name k)
                                    tm.type_input_fields
                                then Ok ()
                                else
                                  Error
                                    (Printf.sprintf
                                       "Unknown input field %S on %s at %s" k
                                       type_name path))
                              field_map (Ok ())
                          in
                          let* rev_coerced =
                            List.fold_left
                              (fun acc (am : arg_meta) ->
                                let* coerced = acc in
                                let field_path = path ^ "." ^ am.arg_name in
                                match StringMap.find_opt am.arg_name field_map with
                                | None ->
                                    if
                                      is_non_null am.arg_type
                                      && Option.is_none am.arg_default
                                    then
                                      Error
                                        (Printf.sprintf
                                           "Missing required input field %S on \
                                            %s at %s"
                                           am.arg_name type_name path)
                                    else Ok coerced
                                | Some `Null ->
                                    if is_non_null am.arg_type then
                                      Error
                                        (Printf.sprintf
                                           "Input field %S on %s at %s must \
                                            not be null"
                                           am.arg_name type_name path)
                                    else Ok ((am.arg_name, `Null) :: coerced)
                                | Some v ->
                                    let* cv =
                                      coerce_json_value ~index ~path:field_path
                                        am.arg_type v
                                    in
                                    Ok ((am.arg_name, cv) :: coerced))
                              (Ok []) tm.type_input_fields
                          in
                          Ok (`Assoc (List.rev rev_coerced))
                      | _ ->
                          Error
                            (Printf.sprintf
                               "Variable %s expected input object %s" path
                               type_name)))))

let validate_variables (schema : t) (op : Graphql_parser.operation)
    (raw_vars : (string * Yojson.Safe.t) list) =
  let* raw_map = index_unique_json_fields ~context:"variables" raw_vars in
  let* rev_coerced =
    List.fold_left
      (fun acc (vd : Graphql_parser.variable_definition) ->
        let* coerced = acc in
        let var_type = type_ref_of_ast vd.typ in
        let path = "$" ^ vd.name in
        match StringMap.find_opt vd.name raw_map with
        | None ->
            (match vd.default_value with
             | Some dv -> Ok ((vd.name, dv) :: coerced)
             | None ->
                 if is_non_null var_type then
                   Error
                     (Printf.sprintf "Missing required variable \"$%s\"" vd.name)
                 else Ok coerced)
        | Some `Null ->
            if is_non_null var_type then
              Error
                (Printf.sprintf
                   "Variable \"$%s\" of non-null type %s must not be null"
                   vd.name (format_type_ref var_type))
            else Ok ((vd.name, `Null) :: coerced)
        | Some v ->
            let* cv = coerce_json_value ~index:schema.types ~path var_type v in
            Ok ((vd.name, cv) :: coerced))
      (Ok []) op.variable_definitions
  in
  Ok (List.rev rev_coerced)
