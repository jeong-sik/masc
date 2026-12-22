module String_set = Set.Make (String)
module String_map = Map.Make (String)

let ( let* ) = Result.bind

type type_ref =
  | Named of string
  | List of type_ref
  | Non_null of type_ref

type input_value = {
  input_name : string;
  input_type : type_ref;
}

type field = {
  field_name : string;
  arguments : input_value list;
  field_type : type_ref;
}

type named_type =
  | Scalar
  | Enum of string list
  | Input_object of input_value list
  | Object of field list
  | Interface of field list
  | Union

type schema = {
  query : string option;
  mutation : string option;
  subscription : string option;
  types : named_type String_map.t;
}

let schema ~query ~mutation ~subscription bindings =
  let types =
    List.fold_left
      (fun types (name, named_type) -> String_map.add name named_type types)
      String_map.empty bindings
  in
  { query; mutation; subscription; types }

(* The names of the variables that are set. *)
type variables = String_set.t

let is_set : Yojson.Safe.t -> bool = function
  | `Null -> false
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ -> true

let variables bindings =
  List.fold_left
    (fun latest (name, value) -> String_map.add name (is_set value) latest)
    String_map.empty bindings
  |> String_map.filter (fun _ set -> set)
  |> String_map.to_seq |> Seq.map fst |> String_set.of_seq

let set_names variables = String_set.elements variables

type error =
  | No_parent_type of string
  | Unknown_field of { parent : string; field : string }
  | Unknown_argument of { parent : string; field : string; argument : string }
  | Unknown_type of string
  | Not_an_input_type of string
  | Not_an_input_object of { position : type_ref; field : string }

let rec type_ref_to_string = function
  | Named name -> name
  | List inner -> "[" ^ type_ref_to_string inner ^ "]"
  | Non_null inner -> type_ref_to_string inner ^ "!"

let error_to_string = function
  | No_parent_type field -> Printf.sprintf "field %s has no object, interface or union around it" field
  | Unknown_field { parent; field } -> Printf.sprintf "type %s has no field %s" parent field
  | Unknown_argument { parent; field; argument } ->
      Printf.sprintf "field %s.%s has no argument %s" parent field argument
  | Unknown_type name -> Printf.sprintf "the schema has no type %s" name
  | Not_an_input_type name -> Printf.sprintf "type %s is not an input type" name
  | Not_an_input_object { position; field } ->
      Printf.sprintf "an object literal with field %s sits at type %s" field
        (type_ref_to_string position)

let rec named = function
  | Named name -> name
  | List inner | Non_null inner -> named inner

let rec of_typ : Graphql_parser.typ -> type_ref = function
  | NamedType name -> Named name
  | ListType inner -> List (of_typ inner)
  | NonNullType inner -> Non_null (of_typ inner)

let find schema name =
  match String_map.find_opt name schema.types with
  | Some named_type -> Ok named_type
  | None -> Error (Unknown_type name)

let rec fold_result f state = function
  | [] -> Ok state
  | item :: rest ->
      (match f state item with
       | Ok state -> fold_result f state rest
       | Error _ as error -> error)

let coordinate parts = String.concat "." parts

(* The type whose fields a selection set picks from. A union has only the
   meta field [__typename]. *)
type parent = {
  parent_name : string;
  selectable : field list;
}

let parent_of name = function
  | Object fields | Interface fields -> Some { parent_name = name; selectable = fields }
  | Union -> Some { parent_name = name; selectable = [] }
  | Scalar | Enum _ | Input_object _ -> None

(* graphql-js TypeInfo gives a type condition naming no type, or a leaf
   type, no parent type; a field under it then fails. *)
let parent_named schema name =
  Option.bind (String_map.find_opt name schema.types) (parent_of name)

(* graphql-js TypeInfo takes a root type only when it is an object type. *)
let root_parent schema = function
  | None -> None
  | Some name ->
      (match String_map.find_opt name schema.types with
       | Some (Object fields) -> Some { parent_name = name; selectable = fields }
       | Some (Scalar | Enum _ | Input_object _ | Interface _ | Union) | None -> None)

(* The meta fields of graphql-js type/introspection.js. *)
let non_null_string = Non_null (Named "String")

let typename_field =
  { field_name = "__typename"; arguments = []; field_type = non_null_string }

let schema_field =
  { field_name = "__schema"; arguments = []; field_type = Non_null (Named "__Schema") }

let type_field =
  {
    field_name = "__type";
    arguments = [ { input_name = "name"; input_type = non_null_string } ];
    field_type = Named "__Type";
  }

let field_named name fields = List.find_opt (fun f -> String.equal f.field_name name) fields

let field_definition schema parent name =
  let on_query_root =
    match schema.query with
    | Some query -> String.equal query parent.parent_name
    | None -> false
  in
  let meta_fields =
    if on_query_root then [ typename_field; schema_field; type_field ] else [ typename_field ]
  in
  match field_named name meta_fields with
  | Some meta -> Some meta
  | None -> field_named name parent.selectable

(* How an input type is used: whole, or only some of its fields or enum
   values. *)
type usage =
  | Whole
  | Members of String_set.t

type state = {
  entries : String_set.t;
  inputs : usage String_map.t;
  written : String_set.t;
      (** Input fields an object literal gives a value: anything but [null]
          or an unset variable. *)
}

let add state entry = { state with entries = String_set.add entry state.entries }

let use_whole state type_name =
  { state with inputs = String_map.add type_name Whole state.inputs }

let use_member state type_name member =
  let usage =
    match String_map.find_opt type_name state.inputs with
    | Some Whole -> Whole
    | Some (Members members) -> Members (String_set.add member members)
    | None -> Members (String_set.singleton member)
  in
  { state with inputs = String_map.add type_name usage state.inputs }

let has_value variables : Graphql_parser.value -> bool = function
  | `Null -> false
  | `Variable name -> String_set.mem name variables
  | `Int _ | `Float _ | `String _ | `Bool _ | `Enum _ | `List _ | `Assoc _ -> true

(* collectNode: what a value adds for the type of its own position. *)
let use_value state position : Graphql_parser.value -> state = function
  | `Enum value -> use_member state (named position) value
  | `List _ | `Assoc _ -> state
  | `Variable _ | `Null | `Int _ | `Float _ | `String _ | `Bool _ -> use_whole state (named position)

(* graphql-js TypeInfo: a list literal's items take the list's item type,
   or the position's own type when it is not a list. *)
let list_item position =
  let nullable =
    match position with
    | Non_null inner -> inner
    | (Named _ | List _) as nullable -> nullable
  in
  match nullable with
  | List item -> item
  | (Named _ | Non_null _) as itself -> itself

let is_bare_scalar schema = function
  | Named name ->
      (match String_map.find_opt name schema.types with
       | Some Scalar -> true
       | Some (Enum _ | Input_object _ | Object _ | Interface _ | Union) | None -> false)
  | List _ | Non_null _ -> false

let input_field_type schema position field =
  let not_an_object = Error (Not_an_input_object { position; field }) in
  let* named_type = find schema (named position) in
  match named_type with
  | Input_object fields ->
      (match List.find_opt (fun f -> String.equal f.input_name field) fields with
       | Some input_field -> Ok input_field.input_type
       | None -> not_an_object)
  | Scalar | Enum _ | Object _ | Interface _ | Union -> not_an_object

(* The ListValue and ObjectField visitors, for a value at [position]. *)
let rec walk_value schema variables state position : Graphql_parser.value -> (state, error) result =
  function
  | `List items ->
      let item = list_item position in
      let state =
        List.fold_left
          (fun state (value : Graphql_parser.value) ->
            match value with
            | `Enum enum_value -> use_member state (named item) enum_value
            | `Assoc _ -> state
            | `List _ | `Variable _ | `Null | `Int _ | `Float _ | `String _ | `Bool _ ->
                use_whole state (named item))
          state items
      in
      fold_result (fun state value -> walk_value schema variables state item value) state items
  | `Assoc fields -> fold_result (object_field schema variables position) state fields
  | `Enum _ | `Variable _ | `Null | `Int _ | `Float _ | `String _ | `Bool _ -> Ok state

and object_field schema variables position state (name, value) =
  if is_bare_scalar schema position then
    (* A nullable custom scalar takes the object whole; Hive does not look
       inside it. *)
    Ok (use_whole state (named position))
  else
    let parent = named position in
    let state =
      if has_value variables value then
        { state with written = String_set.add (coordinate [ parent; name ]) state.written }
      else state
    in
    let* field_type = input_field_type schema position name in
    let state = use_member (use_value state field_type value) parent name in
    walk_value schema variables state field_type value

let argument schema variables parent (definition : field) state (name, value) =
  match List.find_opt (fun a -> String.equal a.input_name name) definition.arguments with
  | None ->
      Error
        (Unknown_argument
           { parent = parent.parent_name; field = definition.field_name; argument = name })
  | Some input ->
      let id = coordinate [ parent.parent_name; definition.field_name; name ] in
      let state = add state id in
      let state = if has_value variables value then add state (id ^ "!") else state in
      walk_value schema variables (use_value state input.input_type value) input.input_type value

let add_enum_values state type_name values =
  List.fold_left (fun state value -> add state (coordinate [ type_name; value ])) state values

(* Directives add nothing: Hive drops their arguments before it visits
   them. *)
let rec selection_set schema variables parent state selections =
  fold_result (selection schema variables parent) state selections

and selection schema variables parent state : Graphql_parser.selection -> (state, error) result =
  function
  | Field node ->
      let* parent = Option.to_result ~none:(No_parent_type node.name) parent in
      let* definition =
        Option.to_result
          ~none:(Unknown_field { parent = parent.parent_name; field = node.name })
          (field_definition schema parent node.name)
      in
      let state = add state (coordinate [ parent.parent_name; definition.field_name ]) in
      let type_name = named definition.field_type in
      let* field_type = find schema type_name in
      let state =
        match field_type with
        | Enum values -> add_enum_values state type_name values
        | Scalar | Input_object _ | Object _ | Interface _ | Union -> state
      in
      let* state = fold_result (argument schema variables parent definition) state node.arguments in
      selection_set schema variables (parent_of type_name field_type) state node.selection_set
  | FragmentSpread _ -> Ok state
  | InlineFragment fragment ->
      let parent =
        match fragment.type_condition with
        | Some type_name -> parent_named schema type_name
        | None -> parent
      in
      selection_set schema variables parent state fragment.selection_set

let variable_definition schema variables state (variable : Graphql_parser.variable_definition) =
  let position = of_typ variable.typ in
  let type_name = named position in
  let* named_type = find schema type_name in
  match named_type with
  | Scalar | Enum _ | Input_object _ ->
      let state = use_whole state type_name in
      (match variable.default_value with
       | Some default ->
           walk_value schema variables state position (default :> Graphql_parser.value)
       | None -> Ok state)
  | Object _ | Interface _ | Union -> Error (Not_an_input_type type_name)

let definition schema variables state : Graphql_parser.definition -> (state, error) result =
  function
  | Operation operation ->
      let* state =
        fold_result (variable_definition schema variables) state operation.variable_definitions
      in
      let root =
        match operation.optype with
        | Query -> schema.query
        | Mutation -> schema.mutation
        | Subscription -> schema.subscription
      in
      selection_set schema variables (root_parent schema root) state operation.selection_set
  | Fragment fragment ->
      selection_set schema variables
        (parent_named schema fragment.type_condition)
        state fragment.selection_set

(* markAsUsed: an input field that got a value also adds its [!] form. *)
let mark written entries id =
  let entries = String_set.add id entries in
  if String_set.mem id written then String_set.add (id ^ "!") entries else entries

(* markEntireTypeAsUsed, for input types. [visited] stops recursive input
   objects. *)
let rec mark_whole schema written (entries, visited) type_name =
  if String_set.mem type_name visited then Ok (entries, visited)
  else
    let visited = String_set.add type_name visited in
    let* named_type = find schema type_name in
    match named_type with
    | Scalar -> Ok (mark written entries type_name, visited)
    | Enum values ->
        Ok
          ( List.fold_left
              (fun entries value -> mark written entries (coordinate [ type_name; value ]))
              entries values,
            visited )
    | Input_object fields ->
        fold_result
          (fun (entries, visited) input ->
            let entries = mark written entries (coordinate [ type_name; input.input_name ]) in
            mark_whole schema written (entries, visited) (named input.input_type))
          (entries, visited) fields
    | Object _ | Interface _ | Union -> Error (Not_an_input_type type_name)

let mark_inputs schema state =
  let* entries, _visited =
    fold_result
      (fun (entries, visited) (type_name, usage) ->
        match usage with
        | Whole -> mark_whole schema state.written (entries, visited) type_name
        | Members members ->
            Ok
              ( String_set.fold
                  (fun member entries ->
                    mark state.written entries (coordinate [ type_name; member ]))
                  members entries,
                visited ))
      (state.entries, String_set.empty)
      (String_map.bindings state.inputs)
  in
  Ok entries

let collect schema variables document =
  let empty =
    { entries = String_set.empty; inputs = String_map.empty; written = String_set.empty }
  in
  let* state = fold_result (definition schema variables) empty document in
  let* entries = mark_inputs schema state in
  Ok (String_set.elements entries)
