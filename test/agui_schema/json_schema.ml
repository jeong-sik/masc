module String_map = Map.Make (String)
module String_set = Set.Make (String)

type json_type = Null | Boolean | Object | Array | Number | String | Integer

type compile_error = { at : string; problem : problem }

and problem =
  | Not_a_schema
  | Missing_dialect
  | Unsupported_keyword of string
  | Unsupported_dialect of string
  | Bad_keyword_value of string
  | Unsupported_ref of string
  | Unknown_def of string
  | Ref_cycle of string list
  | Bad_pattern of { source : string; reason : string }

let dialect = "https://json-schema.org/draft/2020-12/schema"

let problem_to_string = function
  | Not_a_schema -> "not a schema (an object or a boolean)"
  | Missing_dialect -> "the root has no $schema"
  | Unsupported_keyword keyword -> Printf.sprintf "keyword %S is not supported" keyword
  | Unsupported_dialect uri -> Printf.sprintf "$schema %S is not %s" uri dialect
  | Bad_keyword_value keyword -> Printf.sprintf "%S has a value that keyword does not take" keyword
  | Unsupported_ref reference -> Printf.sprintf "$ref %S is not #/$defs/<name>" reference
  | Unknown_def name -> Printf.sprintf "$ref names %S, which $defs does not define" name
  | Ref_cycle names ->
    Printf.sprintf "$ref cycle without an instance step: %s" (String.concat " -> " names)
  | Bad_pattern { source; reason } -> Printf.sprintf "pattern %S: %s" source reason

let compile_error_to_string { at; problem } =
  Printf.sprintf "schema %S: %s" at (problem_to_string problem)

type schema = Bool of bool | Node of node

and node = {
  types : json_type list option;
  const : Json_value.t option;
  enum : Json_value.t list option;
  minimum : Json_value.number option;
  maximum : Json_value.number option;
  min_items : int option;
  pattern : (string * Ecma_pattern.t) option;
  required : string list;
  properties : (string * schema) list;
  additional_properties : schema option;
  unevaluated_properties : schema option;
  items : schema option;
  all_of : schema list;
  one_of : schema list;
  not_ : schema option;
  ref_ : string option;
}

type t = { defs : schema String_map.t }

(* A def keeps the schema it came from, whose $defs its $refs resolve in. *)
type def = { owner : t; node : schema }

let find_def t name = Option.map (fun node -> { owner = t; node }) (String_map.find_opt name t.defs)

let empty_node = {
  types = None; const = None; enum = None; minimum = None; maximum = None;
  min_items = None; pattern = None; required = []; properties = [];
  additional_properties = None; unevaluated_properties = None; items = None;
  all_of = []; one_of = []; not_ = None; ref_ = None;
}

let ( let* ) = Result.bind
let fail at problem = Error { at; problem }

let fold_result f init items =
  List.fold_left (fun acc item -> let* acc = acc in f acc item) (Ok init) items

let map_result f items =
  fold_result (fun acc item -> let* value = f item in Ok (value :: acc)) [] items
  |> Result.map List.rev

let parse_type ~at : Json_value.t -> (json_type, compile_error) result = function
  | String "null" -> Ok Null
  | String "boolean" -> Ok Boolean
  | String "object" -> Ok Object
  | String "array" -> Ok Array
  | String "number" -> Ok Number
  | String "string" -> Ok String
  | String "integer" -> Ok Integer
  | Null | Bool _ | Number _ | String _ | Array _ | Object _ -> fail at (Bad_keyword_value "type")

let parse_types ~at : Json_value.t -> (json_type list, compile_error) result = function
  | Array (_ :: _ as names) -> map_result (parse_type ~at) names
  | (Null | Bool _ | Number _ | String _ | Array [] | Object _) as single ->
    let* ty = parse_type ~at single in
    Ok [ ty ]

(* A $ref this validator resolves is a fragment pointer to a root $defs
   member whose name needs no RFC 6901 or percent unescaping. *)
let parse_ref ~at ~def_names reference =
  match String.split_on_char '/' reference with
  | [ "#"; "$defs"; name ]
    when name <> "" && not (String.contains name '~' || String.contains name '%') ->
    if String_set.mem name def_names then Ok name else fail at (Unknown_def name)
  | [] | [ _ ] | [ _; _ ] | [ _; _; _ ] | _ :: _ :: _ :: _ :: _ -> fail at (Unsupported_ref reference)

let parse_required ~at : Json_value.t -> (string list, compile_error) result = function
  | Array names ->
    let* names =
      map_result (function
        | Json_value.String name -> Ok name
        | Null | Bool _ | Number _ | Array _ | Object _ -> fail at (Bad_keyword_value "required"))
        names
    in
    if String_set.cardinal (String_set.of_list names) = List.length names then Ok names
    else fail at (Bad_keyword_value "required")
  | Null | Bool _ | Number _ | String _ | Object _ -> fail at (Bad_keyword_value "required")

let parse_min_items ~at : Json_value.t -> (int, compile_error) result = function
  | Number count ->
    (match Json_value.to_int count with
     | Some count when count >= 0 -> Ok count
     | Some _ | None -> fail at (Bad_keyword_value "minItems"))
  | Null | Bool _ | String _ | Array _ | Object _ -> fail at (Bad_keyword_value "minItems")

let annotation_only = [ "title"; "description"; "$comment"; "$anchor"; "default"; "examples";
                        "deprecated"; "readOnly"; "writeOnly"; "contentEncoding"; "contentMediaType" ]

let rec compile_schema ~def_names ~at (value : Json_value.t) =
  match value with
  | Bool b -> Ok (Bool b)
  | Object members -> compile_members ~def_names ~at members
  | Null | Number _ | String _ | Array _ -> fail at Not_a_schema

and compile_members ~def_names ~at members =
  let* node = fold_result (compile_keyword ~def_names ~at) empty_node members in
  Ok (Node node)

and compile_list ~def_names ~at schemas =
  schemas
  |> List.mapi (fun index schema -> (index, schema))
  |> map_result (fun (index, schema) ->
    compile_schema ~def_names ~at:(Json_value.pointer_append at (string_of_int index)) schema)

and compile_keyword ~def_names ~at node (keyword, (value : Json_value.t)) =
  let here = Json_value.pointer_append at keyword in
  let sub () = compile_schema ~def_names ~at:here value in
  let bad () = fail here (Bad_keyword_value keyword) in
  if List.mem keyword annotation_only then Ok node
  else
    match keyword, value with
    | "type", _ -> let* types = parse_types ~at:here value in Ok { node with types = Some types }
    | "const", _ -> Ok { node with const = Some value }
    | "enum", Array (_ :: _ as values) -> Ok { node with enum = Some values }
    | "minimum", Number bound -> Ok { node with minimum = Some bound }
    | "maximum", Number bound -> Ok { node with maximum = Some bound }
    | "minItems", _ -> let* count = parse_min_items ~at:here value in Ok { node with min_items = Some count }
    | "pattern", String source ->
      (match Ecma_pattern.compile source with
       | Ok pattern -> Ok { node with pattern = Some (source, pattern) }
       | Error reason -> fail here (Bad_pattern { source; reason }))
    | "required", _ -> let* required = parse_required ~at:here value in Ok { node with required }
    | "properties", Object members ->
      let* properties =
        map_result (fun (name, schema) ->
          let* schema = compile_schema ~def_names ~at:(Json_value.pointer_append here name) schema in
          Ok (name, schema))
          members
      in
      Ok { node with properties }
    | "additionalProperties", _ -> let* s = sub () in Ok { node with additional_properties = Some s }
    | "unevaluatedProperties", _ -> let* s = sub () in Ok { node with unevaluated_properties = Some s }
    | "items", _ -> let* s = sub () in Ok { node with items = Some s }
    | "not", _ -> let* s = sub () in Ok { node with not_ = Some s }
    | "allOf", Array (_ :: _ as schemas) ->
      let* all_of = compile_list ~def_names ~at:here schemas in Ok { node with all_of }
    | "oneOf", Array (_ :: _ as schemas) ->
      let* one_of = compile_list ~def_names ~at:here schemas in Ok { node with one_of }
    | "$ref", String reference ->
      let* name = parse_ref ~at:here ~def_names reference in Ok { node with ref_ = Some name }
    | ("enum" | "minimum" | "maximum" | "pattern" | "properties" | "allOf" | "oneOf" | "$ref"),
      (Null | Bool _ | Number _ | String _ | Array _ | Object _) ->
      bad ()
    | _, (Null | Bool _ | Number _ | String _ | Array _ | Object _) ->
      fail here (Unsupported_keyword keyword)

(* The $defs a schema reaches without moving into the instance. *)
let rec in_place_refs = function
  | Bool _ -> []
  | Node node ->
    Option.to_list node.ref_
    @ List.concat_map in_place_refs (node.all_of @ node.one_of @ Option.to_list node.not_)

let check_cycles defs =
  let rec visit path finished name =
    if String_set.mem name finished then Ok finished
    else if List.mem name path then
      fail (Json_value.pointer_append "/$defs" name) (Ref_cycle (List.rev (name :: path)))
    else
      let* finished =
        fold_result (visit (name :: path)) finished (in_place_refs (String_map.find name defs))
      in
      Ok (String_set.add name finished)
  in
  let* _finished =
    fold_result (visit []) String_set.empty (List.map fst (String_map.bindings defs))
  in
  Ok ()

let is_root_keyword name = List.mem name [ "$schema"; "$id"; "$defs" ]

let compile (document : Json_value.t) =
  match document with
  | Object members ->
    let* () =
      match List.assoc_opt "$schema" members with
      | Some (String uri) when String.equal uri dialect -> Ok ()
      | Some (String uri) -> fail "/$schema" (Unsupported_dialect uri)
      | Some (Null | Bool _ | Number _ | Array _ | Object _) ->
        fail "/$schema" (Bad_keyword_value "$schema")
      | None -> fail "" Missing_dialect
    in
    let* () =
      match List.assoc_opt "$id" members with
      | None | Some (String _) -> Ok ()
      | Some (Null | Bool _ | Number _ | Array _ | Object _) -> fail "/$id" (Bad_keyword_value "$id")
    in
    let* def_members =
      match List.assoc_opt "$defs" members with
      | None -> Ok []
      | Some (Object defs) -> Ok defs
      | Some (Null | Bool _ | Number _ | String _ | Array _) ->
        fail "/$defs" (Bad_keyword_value "$defs")
    in
    let def_names = String_set.of_list (List.map fst def_members) in
    let* defs =
      fold_result (fun defs (name, schema) ->
        let* schema =
          compile_schema ~def_names ~at:(Json_value.pointer_append "/$defs" name) schema
        in
        Ok (String_map.add name schema defs))
        String_map.empty def_members
    in
    let* () = check_cycles defs in
    (* Frames are validated against a definition, never against the root. Its
       own keywords are still compiled, so one outside the supported set is
       refused here as it is inside a definition. *)
    let* (_ : schema) =
      compile_members ~def_names ~at:""
        (List.filter (fun (name, _) -> not (is_root_keyword name)) members)
    in
    Ok { defs }
  | Null | Bool _ | Number _ | String _ | Array _ -> fail "" Missing_dialect

type violation = { at : string; kind : kind }

and kind =
  | Type_mismatch of json_type list
  | Const_mismatch
  | Enum_mismatch
  | Below_minimum of Json_value.number
  | Above_maximum of Json_value.number
  | Too_few_items of int
  | Pattern_mismatch of string
  | Missing_required of string
  | Additional_properties of string list
  | Unevaluated_properties of string list
  | One_of_mismatch of int
  | Not_matched
  | False_schema

type outcome = { violations : violation list; evaluated : String_set.t }

let passed outcome = match outcome.violations with [] -> true | _ :: _ -> false

let has_type (value : Json_value.t) ty =
  match ty, value with
  | Null, Null | Boolean, Bool _ | Object, Object _ | Array, Array _ | String, String _
  | Number, Number _ ->
    true
  | Integer, Number n -> Json_value.is_integer n
  | (Null | Boolean | Object | Array | String | Number | Integer),
    (Null | Bool _ | Number _ | String _ | Array _ | Object _) ->
    false

let names members = String_set.of_list (List.map fst members)

let rec eval t schema ~at value =
  match schema with
  | Bool true -> { violations = []; evaluated = String_set.empty }
  | Bool false -> { violations = [ { at; kind = False_schema } ]; evaluated = String_set.empty }
  | Node node -> eval_node t node ~at value

(* One violation names every member [schema] rejects, the way
   additionalProperties and unevaluatedProperties report. *)
and rejected_members t schema ~at members ~report =
  match
    List.filter (fun (name, member) ->
      not (passed (eval t schema ~at:(Json_value.pointer_append at name) member)))
      members
  with
  | [] -> []
  | _ :: _ as rejected -> [ { at; kind = report (List.map fst rejected) } ]

and eval_node t node ~at (value : Json_value.t) =
  let check holds kind = if holds then [] else [ { at; kind } ] in
  let in_place schema = eval t schema ~at value in
  (* compile accepted a $ref only when $defs defines its name. *)
  let referenced = Option.map (fun name -> in_place (String_map.find name t.defs)) node.ref_ in
  let all_of = List.map in_place node.all_of in
  let one_of = List.map in_place node.one_of in
  let members = match value with Object members -> members | Null | Bool _ | Number _ | String _ | Array _ -> [] in
  let number = match value with Number n -> Some n | Null | Bool _ | String _ | Array _ | Object _ -> None in
  let bound limit holds kind =
    match limit, number with Some b, Some n -> check (holds (Json_value.compare_number n b)) (kind b) | None, _ | _, None -> []
  in
  let assertions =
    List.concat
      [ (match node.types with
         | Some types -> check (List.exists (has_type value) types) (Type_mismatch types)
         | None -> []);
        (match node.const with Some c -> check (Json_value.equal c value) Const_mismatch | None -> []);
        (match node.enum with
         | Some values -> check (List.exists (Json_value.equal value) values) Enum_mismatch
         | None -> []);
        bound node.minimum (fun c -> c >= 0) (fun b -> Below_minimum b);
        bound node.maximum (fun c -> c <= 0) (fun b -> Above_maximum b);
        (match node.min_items, value with
         | Some count, Array items -> check (List.length items >= count) (Too_few_items count)
         | Some _, (Null | Bool _ | Number _ | String _ | Object _) | None, _ -> []);
        (match node.pattern, value with
         | Some (source, pattern), String s -> check (Ecma_pattern.search pattern s) (Pattern_mismatch source)
         | Some _, (Null | Bool _ | Number _ | Array _ | Object _) | None, _ -> []);
        (match value with
         | Object _ ->
           List.concat_map (fun name -> check (List.mem_assoc name members) (Missing_required name))
             node.required
         | Null | Bool _ | Number _ | String _ | Array _ -> []) ]
  in
  let items =
    match node.items, value with
    | Some schema, Array elements ->
      List.concat
        (List.mapi (fun index element ->
           (eval t schema ~at:(Json_value.pointer_append at (string_of_int index)) element).violations)
           elements)
    | Some _, (Null | Bool _ | Number _ | String _ | Object _) | None, _ -> []
  in
  let declared, extras = List.partition (fun (name, _) -> List.mem_assoc name node.properties) members in
  let property_violations =
    List.concat_map (fun (name, member) ->
      match List.assoc_opt name node.properties with
      | Some schema -> (eval t schema ~at:(Json_value.pointer_append at name) member).violations
      | None -> [])
      declared
  in
  let additional_violations, additional_evaluated =
    match node.additional_properties with
    | Some schema ->
      ( rejected_members t schema ~at extras ~report:(fun rejected -> Additional_properties rejected),
        names extras )
    | None -> ([], String_set.empty)
  in
  let one_of_violations =
    match one_of with
    | [] -> []
    | _ :: _ ->
      let matched = List.length (List.filter passed one_of) in
      check (matched = 1) (One_of_mismatch matched)
  in
  let not_violations =
    match node.not_ with Some schema -> check (not (passed (in_place schema))) Not_matched | None -> []
  in
  (* Only a subschema that validates contributes the members it evaluated
     (core spec §7.7.1.2). *)
  let evaluated =
    List.fold_left
      (fun acc outcome -> if passed outcome then String_set.union acc outcome.evaluated else acc)
      (String_set.union (names declared) additional_evaluated)
      (Option.to_list referenced @ all_of @ one_of)
  in
  let unevaluated_violations, evaluated =
    match node.unevaluated_properties, value with
    | Some schema, Object _ ->
      ( rejected_members t schema ~at
          (List.filter (fun (name, _) -> not (String_set.mem name evaluated)) members)
          ~report:(fun rejected -> Unevaluated_properties rejected),
        names members )
    | Some _, (Null | Bool _ | Number _ | String _ | Array _) | None, _ -> ([], evaluated)
  in
  { violations =
      List.concat
        [ (match referenced with Some outcome -> outcome.violations | None -> []);
          assertions; items; property_violations; additional_violations;
          List.concat_map (fun outcome -> outcome.violations) all_of;
          one_of_violations; not_violations; unevaluated_violations ];
    evaluated }

let validate_def { owner; node } value = (eval owner node ~at:"" value).violations

let type_name = function
  | Null -> "null"
  | Boolean -> "boolean"
  | Object -> "object"
  | Array -> "array"
  | Number -> "number"
  | String -> "string"
  | Integer -> "integer"

let kind_keyword = function
  | Type_mismatch _ -> "type"
  | Const_mismatch -> "const"
  | Enum_mismatch -> "enum"
  | Below_minimum _ -> "minimum"
  | Above_maximum _ -> "maximum"
  | Too_few_items _ -> "minItems"
  | Pattern_mismatch _ -> "pattern"
  | Missing_required _ -> "required"
  | Additional_properties _ -> "additionalProperties"
  | Unevaluated_properties _ -> "unevaluatedProperties"
  | One_of_mismatch _ -> "oneOf"
  | Not_matched -> "not"
  | False_schema -> "false"
