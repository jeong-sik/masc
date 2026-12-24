(* See tool_definition_toml.mli. *)

let sprintf = Printf.sprintf
open Result.Syntax
open Toml_access

(* ── Closed vocabularies ──────────────────────────────────────────────── *)

(* JSON Schema [type] values a param may declare. The vocabulary grows only
   when a consumer grows; an unknown value is a boot error, never a default. *)
type param_type = Llm_provider.Types.param_type

let param_type_to_string = Llm_provider.Types.param_type_to_string

let param_type_of_string raw =
  Llm_provider.Types.param_type_of_string raw
  |> Result.map_error (fun other -> sprintf "unknown type %S" other)
;;

(* ── TOML value accessors ─────────────────────────────────────────────── *)

let as_provider_portable_pattern ~context value =
  let* pattern = as_non_empty_string ~context value in
  let length = String.length pattern in
  if length >= 2 && Char.equal pattern.[0] '^' && Char.equal pattern.[length - 1] '$'
  then Ok pattern
  else
    Error
      (sprintf
         "%s must start with '^' and end with '$' for native Ollama tool-schema compatibility"
         context)
;;

(* ── Shared helpers ───────────────────────────────────────────────────── *)

let find_param_type ~context pairs =
  match List.assoc_opt "type" pairs with
  | None -> Error (sprintf "%s is missing the required key \"type\"" context)
  | Some value ->
    let* raw = as_string ~context:(sprintf "%s.type" context) value in
    (match param_type_of_string raw with
     | Ok declared -> Ok declared
     | Error message -> Error (sprintf "%s.type: %s" context message))
;;

let only_for ~context ~declared allowed =
  if declared = allowed
  then Ok ()
  else
    Error
      (sprintf
         "%s is only valid for type %s params, this param is type %s"
         context
         (param_type_to_string allowed)
         (param_type_to_string declared))
;;

let ensure_unique_names ~context names =
  let rec walk seen = function
    | [] -> Ok ()
    | name :: rest ->
      if List.exists (String.equal name) seen
      then Error (sprintf "%s declares %S twice" context name)
      else walk (name :: seen) rest
  in
  walk [] names
;;

(* Fold [pairs] in document order through [field], keeping the emitted JSON
   pairs in that same order. This is what makes a migrated definition
   byte-comparable with the OCaml literal it replaced. *)
let ordered_fields ~field pairs =
  let rec walk acc = function
    | [] -> Ok (List.rev acc)
    | (key, value) :: rest ->
      let* emitted = field key value in
      (match emitted with
       | None -> walk acc rest
       | Some pair -> walk (pair :: acc) rest)
  in
  walk [] pairs
;;

(* ── One parameter grammar, used at every depth ──────────────────────────
   A parameter can be an object with its own [params], and one of those can be
   an array whose [items] are objects with [params] again. The two shapes were
   separate functions with separate key sets, so a schema nested one level
   deeper than the writer anticipated was rejected as an unknown key rather
   than parsed. masc_add_task.contract, masc_transition.handoff_context and
   masc_batch_add_tasks.tasks are all that shape and could not move to TOML at
   all. The grammar is written once here and recurses; a level that JSON Schema
   allows is a level this reads. *)

(* What a string parameter's value is, beyond its JSON type. [Path_role] marks
   a file-system path: the runtime reports its value as a path the call
   touched ([Keeper_runtime_contract.action_radius_json]) instead of guessing
   from the spelling of the key (#49742). The role is declaration-only — it
   never reaches the emitted JSON Schema. Closed: a role the runtime does not
   consume is rejected like any other unknown value. *)
type param_role = Path_role

let param_role_of_string ~context = function
  | "path" -> Ok Path_role
  | other -> Error (sprintf "%s must be \"path\", got %S" context other)
;;

(* Whether a call may carry a key the declaration does not name. An object
   that declares its fields refuses such a key ([additionalProperties: false])
   unless its declaration says [additional_properties = true]. A nested object
   or array element with no declared fields stays unconstrained and does not
   use this type. *)
type undeclared_keys =
  | Refused
  | Admitted

(* What an absent flag means where the flag sits. The tool, its projections,
   and a nested object or array element that declares [params] are closed
   without it. A nested object or element with no [params] has no field list
   to close around, so without the flag it stays unconstrained. *)
type absent_flag =
  | Closes
  | Leaves_open

let absent_flag_of_nested pairs =
  if List.mem_assoc "params" pairs then Closes else Leaves_open
;;

(* The flag can only open an object. Where an absent flag closes, [false]
   would be a second way to write the default. Where it leaves the object
   open, [false] would admit only an empty object, which no declaration
   needs. The loader refuses [false] in both places and says the step that
   fits each, so following the refusal never opens an object by accident. *)
let admitted_of_flag ~absent ~context = function
  | true -> Ok Admitted
  | false ->
    (match absent with
     | Closes ->
       Error
         (sprintf "%s = false is refused: the object is closed without it; remove the line"
            context)
     | Leaves_open ->
       Error
         (sprintf
            "%s = false is refused: on an object with no params it would admit only an \
             empty object; to close the object, declare the keys it takes as params"
            context))
;;

let undeclared_keys_json = function
  | Refused -> `Bool false
  | Admitted -> `Bool true
;;

(* The flag on the tool itself or on one of its projections. A table value
   ([{ type = ... }]) is refused here; only a nested object or an array
   element may name the type an undeclared key must have. *)
let undeclared_keys_of_pairs ~key_context pairs =
  match List.assoc_opt "additional_properties" pairs with
  | None -> Ok Refused
  | Some value ->
    let* flag = as_bool ~context:key_context value in
    admitted_of_flag ~absent:Closes ~context:key_context flag
;;

(* A nested object or an array element that declares [params] is closed the
   same way the tool is, unless it carries the flag itself. *)
let with_undeclared_keys_default ~pairs fields =
  match List.assoc_opt "additional_properties" pairs with
  | Some _ -> fields
  | None -> fields @ [ "additionalProperties", undeclared_keys_json Refused ]
;;

type parsed_param =
  { param_name : string
  ; param_required : bool
  ; param_role : param_role option
  ; param_json : Yojson.Safe.t
  }

(* [role_allowed] is set only for the canonical tool's top-level [[params]]:
   that is the one place [path_params] reads roles from, and a role the
   runtime never reads (a projection, a nested object field) is refused like
   any other unconsumed key. *)
let rec param_of_pairs ~context ?(role_allowed = false) pairs =
  let* name =
    match List.assoc_opt "name" pairs with
    | None -> Error (sprintf "%s is missing the required key \"name\"" context)
    | Some value -> as_non_empty_string ~context:(sprintf "%s.name" context) value
  in
  let context = sprintf "%s (%s)" context name in
  let* required =
    match List.assoc_opt "required" pairs with
    | None -> Ok false
    | Some value -> as_bool ~context:(sprintf "%s.required" context) value
  in
  let* role =
    match List.assoc_opt "role" pairs with
    | None -> Ok None
    | Some _ when not role_allowed ->
      Error
        (sprintf
           "%s.role is only read on the tool's top-level params; a projection or nested param cannot declare one"
           context)
    | Some value ->
      let role_context = sprintf "%s.role" context in
      let* text = as_string ~context:role_context value in
      let* role = param_role_of_string ~context:role_context text in
      let* declared = find_param_type ~context pairs in
      (match declared with
       | Llm_provider.Types.String -> Ok (Some role)
       | Llm_provider.Types.Integer | Llm_provider.Types.Number | Llm_provider.Types.Boolean | Llm_provider.Types.Object | Llm_provider.Types.Array ->
         Error
           (sprintf
              "%s is only valid for type string params, this param is type %s"
              role_context
              (param_type_to_string declared)))
  in
  let* json = schema_json ~context
    (List.filter (fun (key, _) -> key <> "name" && key <> "required" && key <> "role") pairs) in
  Ok { param_name = name; param_required = required; param_role = role; param_json = json }

and schema_json ~context pairs =
  match List.assoc_opt "one_of" pairs with
  | None -> typed_schema_json ~context pairs
  | Some alternatives ->
    let* tables = match alternatives with
      | Otoml.TomlTableArray tables | Otoml.TomlArray tables -> Ok tables
      | (Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
        | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
        | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlTable _
        | Otoml.TomlInlineTable _) as other ->
        Error (sprintf "%s.one_of must be an array of schema tables, got %s" context (shape other)) in
    let rec collect index acc = function
      | [] -> Ok (List.rev acc)
      | table :: rest ->
        let context = sprintf "%s.one_of[%d]" context index in
        let* branch = as_table_pairs ~context table in
        let* json = schema_json ~context branch in
        collect (index + 1) (json :: acc) rest in
    let* branches = match tables with
      | [] -> Error (sprintf "%s.one_of must not be empty" context)
      | _ :: _ -> collect 0 [] tables in
    let field key value = match key with
      | "one_of" -> Ok (Some ("oneOf", `List branches))
      | "description" ->
        let* text = as_non_empty_string ~context:(context ^ ".description") value in
        Ok (Some (key, `String text))
      | other -> Error (sprintf "%s: key %S is not valid alongside one_of" context other) in
    let* fields = ordered_fields ~field pairs in
    Ok (`Assoc fields)

and typed_schema_json ~context pairs =
  let* declared = find_param_type ~context pairs in
  let* nullable =
    match List.assoc_opt "nullable" pairs with
    | None -> Ok false
    | Some value -> as_bool ~context:(context ^ ".nullable") value
  in
  let base_type = `String (param_type_to_string declared) in
  let schema_type = if nullable then `List [ base_type; `String "null" ] else base_type in
  let field key value =
    let key_context = sprintf "%s.%s" context key in
    match key with
    | "type" -> Ok (Some ("type", schema_type))
    | "nullable" -> Ok None
    | "description" ->
      let* text = as_non_empty_string ~context:key_context value in
      Ok (Some ("description", `String text))
    | "enum" ->
      (* Members carry the parameter's own type. tool_execute's [fd] enumerates
         1 and 2, and quoting those would declare a different schema than the
         executor reads. *)
      let* items =
        match declared with
        | Llm_provider.Types.String ->
          let* values = as_string_list ~context:key_context value in
          Ok (List.map (fun v -> `String v) values)
        | Llm_provider.Types.Integer ->
          let* values = as_int_list ~context:key_context value in
          Ok (List.map (fun v -> `Int v) values)
        | Llm_provider.Types.Number | Llm_provider.Types.Boolean | Llm_provider.Types.Object | Llm_provider.Types.Array ->
          Error
            (sprintf
               "%s is only valid for type string or integer params, this param is type %s"
               key_context
               (param_type_to_string declared))
      in
      let* () =
        match items with
        | [] -> Error (sprintf "%s must not be empty" key_context)
        | _ :: _ -> Ok ()
      in
      Ok (Some ("enum", `List items))
    | "default" ->
      (match declared with
       | Llm_provider.Types.Integer ->
         let* v = as_int ~context:key_context value in
         Ok (Some ("default", `Int v))
       | Llm_provider.Types.Boolean ->
         let* v = as_bool ~context:key_context value in
         Ok (Some ("default", `Bool v))
       | Llm_provider.Types.String ->
         (* A string default names which value a caller gets by omitting the
            key, the same way an integer one does. It was refused, so a tool
            that had one could not be declared here at all. *)
         let* v = as_non_empty_string ~context:key_context value in
         Ok (Some ("default", `String v))
       | Llm_provider.Types.Number | Llm_provider.Types.Object | Llm_provider.Types.Array ->
         Error
           (sprintf
              "%s is not supported for type %s"
              key_context
              (param_type_to_string declared)))
    | "minimum" | "maximum" ->
      (* The bound carries the parameter's own type: an integer bound
         serializes as 0 and a number bound as 0.0, and the two are different
         bytes on the wire. *)
      (match declared with
       | Llm_provider.Types.Integer ->
         let* v = as_int ~context:key_context value in
         Ok (Some (key, `Int v))
       | Llm_provider.Types.Number ->
         let* v = as_float ~context:key_context value in
         Ok (Some (key, `Float v))
       | Llm_provider.Types.String | Llm_provider.Types.Boolean | Llm_provider.Types.Object | Llm_provider.Types.Array ->
         Error
           (sprintf
              "%s is only valid for type integer or number params, this param is type %s"
              key_context
              (param_type_to_string declared)))
    | "exclusive_minimum" ->
      (* A [number] bound, not an [integer] one: tool_execute's timeout_sec and
         the keeper sandbox durations are seconds, and "greater than zero" is
         what they mean -- zero is not a timeout. *)
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Number in
      let* v = as_float ~context:key_context value in
      Ok (Some ("exclusiveMinimum", `Float v))
    | "exclusive_maximum" ->
      (* The upper end of the same [number] bound. masc_browser_interact's
         pointer coordinates are viewport fractions in [0,1), and
         Browser_pointer.point_of_json refuses 1.0 itself; [maximum] would
         advertise 1.0 as valid. *)
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Number in
      let* v = as_float ~context:key_context value in
      Ok (Some ("exclusiveMaximum", `Float v))
    | "max_length" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* v = as_int ~context:key_context value in
      Ok (Some ("maxLength", `Int v))
    | "min_length" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* v = as_int ~context:key_context value in
      Ok (Some ("minLength", `Int v))
    | "pattern" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* v = as_provider_portable_pattern ~context:key_context value in
      Ok (Some ("pattern", `String v))
    | "max_items" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Array in
      let* v = as_int ~context:key_context value in
      Ok (Some ("maxItems", `Int v))
    | "min_items" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Array in
      let* v = as_int ~context:key_context value in
      Ok (Some ("minItems", `Int v))
    | "unique_items" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Array in
      let* v = as_bool ~context:key_context value in
      Ok (Some ("uniqueItems", `Bool v))
    | "additional_properties" ->
      (* JSON Schema lets this be a boolean or a schema. [true] opens the
         object and [false] is refused (see [admitted_of_flag]); a schema says
         what an undeclared key must look like, which is how tool_execute's
         [env] admits any name and demands a string value. Only the value type
         is read here -- a nested [params] would be a different key. *)
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      (match value with
       | Otoml.TomlBoolean flag ->
         let* undeclared_keys =
           admitted_of_flag ~absent:(absent_flag_of_nested pairs) ~context:key_context flag
         in
         Ok (Some ("additionalProperties", undeclared_keys_json undeclared_keys))
       | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
         let* pairs = as_table_pairs ~context:key_context value in
         let* declared_type =
           match List.assoc_opt "type" pairs with
           | None ->
             Error (sprintf "%s as a schema must declare \"type\"" key_context)
           | Some v -> as_string ~context:(key_context ^ ".type") v
         in
         let* parsed = param_type_of_string declared_type in
         Ok (Some ("additionalProperties", `Assoc [ "type", `String (param_type_to_string parsed) ]))
       | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlOffsetDateTime _
       | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
       | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error
           (sprintf "%s must be a boolean or a table, got %s" key_context (shape value)))
    | "min_properties" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      let* v = as_int ~context:key_context value in
      Ok (Some ("minProperties", `Int v))
    | "max_properties" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      let* v = as_int ~context:key_context value in
      Ok (Some ("maxProperties", `Int v))
    | "params" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      let* parsed = params_of_value ~context:key_context value in
      Ok (Some ("properties", `Assoc (List.map (fun p -> p.param_name, p.param_json) parsed)))
    | "items" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Array in
      let* item_pairs = as_table_pairs ~context:key_context value in
      let* json = items_json ~context:key_context item_pairs in
      Ok (Some ("items", json))
    | other -> Error (sprintf "%s: unknown key %S" context other)
  in
  let* fields = ordered_fields ~field pairs in
  (* An array must say what its elements are. Gemini refuses the whole request
     over one array property without [items] ("...items: missing field", HTTP
     400); other providers accept it, so a deferred tool carried two such arrays
     unnoticed, and once #38588 declared every Antigravity tool eagerly, each
     Antigravity turn failed on it. *)
  let* () =
    match declared, List.mem_assoc "items" pairs with
    | Llm_provider.Types.Array, false ->
      Error (sprintf "%s: an array parameter must declare items" context)
    | Llm_provider.Types.Array, true
    | (Llm_provider.Types.String | Llm_provider.Types.Integer | Llm_provider.Types.Number | Llm_provider.Types.Boolean | Llm_provider.Types.Object), _ ->
      Ok ()
  in
  (* A nested object carries its children's [required] as a sibling list, the
     same way the top level does. The child's own [required = true] is read
     here rather than emitted into the child, so the list sits where JSON
     Schema puts it. *)
  let* fields =
    match declared, List.assoc_opt "params" pairs with
    | Llm_provider.Types.Object, Some value ->
      let* parsed = params_of_value ~context value in
      let fields = with_undeclared_keys_default ~pairs fields in
      (match List.filter (fun p -> p.param_required) parsed with
       | [] -> Ok fields
       | needed ->
         Ok
           (fields
            @ [ ( "required"
                , `List (List.map (fun p -> `String p.param_name) needed) )
              ]))
    | (Llm_provider.Types.Object, None)
    | ((Llm_provider.Types.String | (Llm_provider.Types.Integer | (Llm_provider.Types.Number | (Llm_provider.Types.Boolean | Llm_provider.Types.Array)))), _) -> Ok fields
  in
  Ok (`Assoc fields)

and params_of_value ~context ?(role_allowed = false) value =
  match value with
  | Otoml.TomlTableArray tables ->
    let element index table =
      let element_context = sprintf "%s[%d]" context index in
      let* pairs = as_table_pairs ~context:element_context table in
      param_of_pairs ~context:element_context ~role_allowed pairs
    in
    let rec collect index acc = function
      | [] -> Ok (List.rev acc)
      | table :: rest ->
        let* parsed = element index table in
        collect (index + 1) (parsed :: acc) rest
    in
    let* parsed = collect 0 [] tables in
    let* () = ensure_unique_names ~context (List.map (fun p -> p.param_name) parsed) in
    Ok parsed
  | Otoml.TomlArray [] ->
    Error (sprintf "%s must not be an empty array; omit the key instead" context)
  | ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
    | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
    | Otoml.TomlArray (_ :: _)
    | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) as other ->
    Error (sprintf "%s must be an array of tables, got %s" context (shape other))

and items_json ~context pairs =
  let* declared = find_param_type ~context pairs in
  let* () =
    match declared with
    | Llm_provider.Types.String | Llm_provider.Types.Integer | Llm_provider.Types.Object -> Ok ()
    | Llm_provider.Types.Number | Llm_provider.Types.Boolean | Llm_provider.Types.Array ->
      Error
        (sprintf
           "%s.type %s is not supported for items"
           context
           (param_type_to_string declared))
  in
  let field key value =
    let key_context = sprintf "%s.%s" context key in
    match key with
    | "type" -> Ok (Some ("type", `String (param_type_to_string declared)))
    (* An element carries the same constraints a parameter of that type does.
       The two key sets used to differ, so a string element could not say how
       short it may be even though a string parameter could. *)
    | "enum" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* values = as_string_list ~context:key_context value in
      let* () =
        match values with
        | [] -> Error (sprintf "%s must not be empty" key_context)
        | _ :: _ -> Ok ()
      in
      Ok (Some ("enum", `List (List.map (fun v -> `String v) values)))
    | "description" ->
      let* text = as_non_empty_string ~context:key_context value in
      Ok (Some ("description", `String text))
    | "minimum" | "maximum" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Integer in
      let* v = as_int ~context:key_context value in
      Ok (Some (key, `Int v))
    | "min_length" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* v = as_int ~context:key_context value in
      Ok (Some ("minLength", `Int v))
    | "max_length" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* v = as_int ~context:key_context value in
      Ok (Some ("maxLength", `Int v))
    | "pattern" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.String in
      let* v = as_provider_portable_pattern ~context:key_context value in
      Ok (Some ("pattern", `String v))
    | "additional_properties" ->
      (* JSON Schema lets this be a boolean or a schema. [true] opens the
         object and [false] is refused (see [admitted_of_flag]); a schema says
         what an undeclared key must look like, which is how tool_execute's
         [env] admits any name and demands a string value. Only the value type
         is read here -- a nested [params] would be a different key. *)
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      (match value with
       | Otoml.TomlBoolean flag ->
         let* undeclared_keys =
           admitted_of_flag ~absent:(absent_flag_of_nested pairs) ~context:key_context flag
         in
         Ok (Some ("additionalProperties", undeclared_keys_json undeclared_keys))
       | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
         let* pairs = as_table_pairs ~context:key_context value in
         let* declared_type =
           match List.assoc_opt "type" pairs with
           | None ->
             Error (sprintf "%s as a schema must declare \"type\"" key_context)
           | Some v -> as_string ~context:(key_context ^ ".type") v
         in
         let* parsed = param_type_of_string declared_type in
         Ok (Some ("additionalProperties", `Assoc [ "type", `String (param_type_to_string parsed) ]))
       | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlOffsetDateTime _
       | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
       | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error
           (sprintf "%s must be a boolean or a table, got %s" key_context (shape value)))
    | "min_properties" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      let* v = as_int ~context:key_context value in
      Ok (Some ("minProperties", `Int v))
    | "max_properties" ->
      let* () = only_for ~context:key_context ~declared Llm_provider.Types.Object in
      let* v = as_int ~context:key_context value in
      Ok (Some ("maxProperties", `Int v))
    | "params" ->
      (match declared with
       | Llm_provider.Types.Object ->
         let* parsed = params_of_value ~context:key_context value in
         Ok
           (Some
              ("properties", `Assoc (List.map (fun p -> p.param_name, p.param_json) parsed)))
       | Llm_provider.Types.String | Llm_provider.Types.Integer | Llm_provider.Types.Number | Llm_provider.Types.Boolean
       | Llm_provider.Types.Array ->
         Error (sprintf "%s is only valid when the items type is object" key_context))
    | other -> Error (sprintf "%s: unknown key %S" context other)
  in
  let* fields = ordered_fields ~field pairs in
  (* An object item may declare its fields or leave them open, the same as a
     top-level object parameter. The rule here used to demand [params], on the
     ground that an item with none is a shape no caller can satisfy; that is
     not what the surface does. keeper_surface_post carries Slack Block Kit
     blocks as bare {"type": "object"} items and checks their shape at run
     time, because the set of block types is Slack's to change, not ours. *)
  let* params, fields =
    match declared, List.assoc_opt "params" pairs with
    | Llm_provider.Types.Object, Some value ->
      let* parsed = params_of_value ~context value in
      Ok (parsed, with_undeclared_keys_default ~pairs fields)
    | (Llm_provider.Types.Object, None)
    | ((Llm_provider.Types.String | (Llm_provider.Types.Integer | (Llm_provider.Types.Number | (Llm_provider.Types.Boolean | Llm_provider.Types.Array)))), _) ->
      Ok ([], fields)
  in
  (* Same rule as a nested object: the item's required children are listed on
     the item, not marked on each child. *)
  let fields =
    match List.filter (fun p -> p.param_required) params with
    | [] -> fields
    | needed ->
      fields @ [ "required", `List (List.map (fun p -> `String p.param_name) needed) ]
  in
  Ok (`Assoc fields)
;;

(* ── Tool definition ──────────────────────────────────────────────────── *)

type help =
  { short_description : string option
  ; when_to_use : string option
  ; key_constraints : string list
  ; details_markdown : string option
  ; doc_refs : string list
  ; prompt_hints : string list
  ; examples : string list
  ; alternatives : string list
  }

type loading =
  | Always_loaded
  | Deferrable

let loading_to_string = function
  | Always_loaded -> "always_loaded"
  | Deferrable -> "deferrable"
;;

type same_turn_result =
  | Repeat_sent_whole
  | Repeat_sent_as_pointer

let same_turn_result_to_string = function
  | Repeat_sent_whole -> "repeat_sent_whole"
  | Repeat_sent_as_pointer -> "repeat_sent_as_pointer"
;;

type loaded =
  { schema : Masc_domain.tool_schema
  ; domain : Tool_domain.t
  ; title : string option
  ; identity_fields : string list option
  ; keeper_projection : Masc_domain.tool_schema option
  ; agent_core_projection : Masc_domain.tool_schema option
  ; help : help option
  ; loading : loading
  ; same_turn_result : same_turn_result
  ; operator_remote_description : string option
  ; shell_command : string list option
        (** The sub-command path this tool is
            reachable under inside a keeper's shell line ([board post get]
            makes [masc board post get p-1] callable without a provider
            round trip).  Stored word-split once here rather than split at
            every use.  Absent means the tool has no shell form. *)
  ; path_params : string list
        (** The top-level params declared [role = "path"], in file order.
            Declaration-only: never emitted into the schema (#49742). *)
  }

let help_of_pairs pairs =
  let optional_string key =
    match List.assoc_opt key pairs with
    | None -> Ok None
    | Some value ->
      let* text = as_non_empty_string ~context:("help." ^ key) value in
      Ok (Some text)
  in
  let string_list key =
    match List.assoc_opt key pairs with
    | None -> Ok []
    | Some value -> as_string_list ~context:("help." ^ key) value
  in
  let* short_description = optional_string "short_description" in
  let* when_to_use = optional_string "when_to_use" in
  let* details_markdown = optional_string "details_markdown" in
  let* key_constraints = string_list "key_constraints" in
  let* doc_refs = string_list "doc_refs" in
  let* prompt_hints = string_list "prompt_hints" in
  let* examples = string_list "examples" in
  let* alternatives = string_list "alternatives" in
  let* () =
    let known key =
      List.exists
        (String.equal key)
        [ "short_description"
        ; "when_to_use"
        ; "details_markdown"
        ; "key_constraints"
        ; "doc_refs"
        ; "prompt_hints"
        ; "examples"
        ; "alternatives"
        ]
    in
    let rec walk = function
      | [] -> Ok ()
      | (key, (_ : Otoml.t)) :: rest ->
        if known key then walk rest else Error (sprintf "unknown key \"help.%s\"" key)
    in
    walk pairs
  in
  let declares_nothing =
    short_description = None
    && when_to_use = None
    && details_markdown = None
    && key_constraints = []
    && doc_refs = []
    && prompt_hints = []
    && examples = []
    && alternatives = []
  in
  if declares_nothing
  then Error "help table declares nothing"
  else
    Ok
      { short_description
      ; when_to_use
      ; key_constraints
      ; details_markdown
      ; doc_refs
      ; prompt_hints
      ; examples
      ; alternatives
      }
;;

(* One admitted call shape: these fields present, those absent. [forbidden]
   says "none of these", which JSON Schema writes two ways -- [not: {required:
   [x]}] for a single name, and [not: {anyOf: [...]}] for several, because
   [not: {required: [a; b]}] would only forbid having *both*. The distinction
   is why the key is a list of names rather than a nested schema. *)
let alternative_json ~required ~forbidden ~description : Yojson.Safe.t =
  let one name = `Assoc [ "required", `List [ `String name ] ] in
  let negated =
    match forbidden with
    | [ single ] -> `Assoc [ "required", `List [ `String single ] ]
    | many -> `Assoc [ "anyOf", `List (List.map one many) ]
  in
  `Assoc
    [ "required", `List (List.map (fun name -> `String name) required)
    ; "not", negated
    ; "description", `String description
    ]
;;

(* [[one_of]] blocks, in file order. Each names the fields a call must carry
   and the ones it must not; the shape they build is documented on
   [alternative_json]. *)
let alternatives_of_pairs ~context pairs =
  let blocks =
    match List.assoc_opt "one_of" pairs with
    | None -> []
    | Some (Otoml.TomlTableArray items) -> items
    | Some
        (( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
         | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
         | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
         | Otoml.TomlInlineTable _ ) as other) -> [ other ]
  in
  let one index block =
    let ctx = sprintf "%s.one_of[%d]" context index in
    let* fields = as_table_pairs ~context:ctx block in
    let* required =
      match List.assoc_opt "required" fields with
      | None -> Error (sprintf "%s is missing the required key \"required\"" ctx)
      | Some value -> as_string_list ~context:(ctx ^ ".required") value
    in
    let* forbidden =
      match List.assoc_opt "forbidden" fields with
      | None -> Error (sprintf "%s is missing the required key \"forbidden\"" ctx)
      | Some value -> as_string_list ~context:(ctx ^ ".forbidden") value
    in
    let* description =
      match List.assoc_opt "description" fields with
      | None -> Error (sprintf "%s is missing the required key \"description\"" ctx)
      | Some value -> as_non_empty_string ~context:(ctx ^ ".description") value
    in
    let* () =
      match required, forbidden with
      | [], _ -> Error (sprintf "%s.required must not be empty" ctx)
      | _, [] -> Error (sprintf "%s.forbidden must not be empty" ctx)
      | _ :: _, _ :: _ -> Ok ()
    in
    let known key =
      List.exists (String.equal key) [ "required"; "forbidden"; "description" ]
    in
    let rec walk = function
      | [] -> Ok ()
      | (key, (_ : Otoml.t)) :: rest ->
        if known key then walk rest else Error (sprintf "%s: unknown key %S" ctx key)
    in
    let* () = walk fields in
    Ok (alternative_json ~required ~forbidden ~description)
  in
  let rec collect index acc = function
    | [] -> Ok (List.rev acc)
    | block :: rest ->
      let* json = one index block in
      collect (index + 1) (json :: acc) rest
  in
  collect 0 [] blocks
;;

let assemble_input_schema ~params ~undeclared_keys ~alternatives : Yojson.Safe.t =
  let properties = List.map (fun p -> p.param_name, p.param_json) params in
  let required =
    params
    |> List.filter (fun p -> p.param_required)
    |> List.map (fun p -> `String p.param_name)
  in
  `Assoc
    ([ "type", `String "object"; "properties", `Assoc properties ]
     @ (match required with
        | [] -> []
        | _ :: _ -> [ "required", `List required ])
     @ [ "additionalProperties", undeclared_keys_json undeclared_keys ]
     @ (match alternatives with
        | [] -> []
        | _ :: _ -> [ "oneOf", `List alternatives ]))
;;

(* The two projection tables — [keeper_projection] and
   [agent_core_projection] — share one grammar: a deliberately narrower
   description and input schema for one consumer surface, decoded with the
   same known-keys discipline as the file itself. *)
let projection_of_pairs ~context ~name pairs =
  let* description =
    match List.assoc_opt "description" pairs with
    | None -> Error (sprintf "%s is missing the required key \"description\"" context)
    | Some value ->
      as_non_empty_string ~context:(sprintf "%s.description" context) value
  in
  let* undeclared_keys =
    undeclared_keys_of_pairs
      ~key_context:(sprintf "%s.additional_properties" context)
      pairs
  in
  let* params =
    match List.assoc_opt "params" pairs with
    | None -> Ok []
    | Some value -> params_of_value ~context:(sprintf "%s.params" context) value
  in
  let* () =
    let known key =
      List.exists
        (String.equal key)
        [ "description"; "additional_properties"; "params" ]
    in
    let rec walk = function
      | [] -> Ok ()
      | (key, (_ : Otoml.t)) :: rest ->
        if known key
        then walk rest
        else Error (sprintf "%s: unknown key %S" context key)
    in
    walk pairs
  in
  Ok
    { Masc_domain.name
    ; description
    ; input_schema = assemble_input_schema ~params ~undeclared_keys ~alternatives:[]
    }
;;

let tool_of_pairs ~name pairs =
  let* declared_name =
    match List.assoc_opt "name" pairs with
    | None -> Error "missing the required key \"name\""
    | Some value -> as_non_empty_string ~context:"name" value
  in
  let* () =
    if String.equal declared_name name
    then Ok ()
    else
      Error
        (sprintf "declares name %S but the file name requires %S" declared_name name)
  in
  let* description =
    match List.assoc_opt "description" pairs with
    | None -> Error "missing the required key \"description\""
    | Some value -> as_non_empty_string ~context:"description" value
  in
  let* domain =
    match List.assoc_opt "domain" pairs with
    | None -> Error "missing the required key \"domain\""
    | Some value ->
      let* wire = as_non_empty_string ~context:"domain" value in
      match Tool_domain.of_wire wire with
      | Some domain -> Ok domain
      | None -> Error (sprintf "unknown domain %S" wire)
  in
  let* title =
    match List.assoc_opt "title" pairs with
    | None -> Ok None
    | Some value ->
      let* text = as_non_empty_string ~context:"title" value in
      Ok (Some text)
  in
  let* identity_fields =
    match List.assoc_opt "identity_fields" pairs with
    | None -> Ok None
    | Some value ->
      let* fields = as_string_list ~context:"identity_fields" value in
      Ok (Some fields)
  in
  let* undeclared_keys =
    undeclared_keys_of_pairs ~key_context:"additional_properties" pairs
  in
  let* params =
    match List.assoc_opt "params" pairs with
    | None -> Ok []
    | Some value -> params_of_value ~context:"params" ~role_allowed:true value
  in
  let* loading =
    match List.assoc_opt "defer_loading" pairs with
    | None -> Ok Always_loaded
    | Some value ->
      let* flag = as_bool ~context:"defer_loading" value in
      Ok (if flag then Deferrable else Always_loaded)
  in
  let* same_turn_result =
    match List.assoc_opt "same_turn_result_stub" pairs with
    | None -> Ok Repeat_sent_whole
    | Some value ->
      let* flag = as_bool ~context:"same_turn_result_stub" value in
      Ok (if flag then Repeat_sent_as_pointer else Repeat_sent_whole)
  in
  let* operator_remote_description =
    match List.assoc_opt "operator_remote_description" pairs with
    | None -> Ok None
    | Some value ->
      let* text = as_non_empty_string ~context:"operator_remote_description" value in
      Ok (Some text)
  in
  let* shell_command =
    match List.assoc_opt "shell_command" pairs with
    | None -> Ok None
    | Some value ->
      let* text = as_non_empty_string ~context:"shell_command" value in
      (* The shell path is matched word-for-word against argv pieces, so it
         is stored word-split here once rather than split at every use. *)
      let path = String.split_on_char ' ' text in
      if List.exists (fun word -> word = "") path
      then Error (sprintf "shell_command %S has an empty word" text)
      else Ok (Some path)
  in
  let* alternatives = alternatives_of_pairs ~context:"tool" pairs in
  let* keeper_projection =
    match List.assoc_opt "keeper_projection" pairs with
    | None -> Ok None
    | Some value ->
      let* projection_pairs = as_table_pairs ~context:"keeper_projection" value in
      let* projection =
        projection_of_pairs
          ~context:"keeper_projection"
          ~name:declared_name
          projection_pairs
      in
      Ok (Some projection)
  in
  let* agent_core_projection =
    match List.assoc_opt "agent_core_projection" pairs with
    | None -> Ok None
    | Some value ->
      let* projection_pairs = as_table_pairs ~context:"agent_core_projection" value in
      let* projection =
        projection_of_pairs
          ~context:"agent_core_projection"
          ~name:declared_name
          projection_pairs
      in
      Ok (Some projection)
  in
  let* help =
    match List.assoc_opt "help" pairs with
    | None -> Ok None
    | Some value ->
      let* help_pairs = as_table_pairs ~context:"help" value in
      let* help = help_of_pairs help_pairs in
      Ok (Some help)
  in
  let* () =
    let known key =
      List.exists
        (String.equal key)
        [ "name"
        ; "description"
        ; "domain"
        ; "title"
        ; "identity_fields"
        ; "additional_properties"
        ; "params"
        ; "one_of"
        ; "keeper_projection"
        ; "agent_core_projection"
        ; "help"
        ; "defer_loading"
        ; "same_turn_result_stub"
        ; "operator_remote_description"
        ; "shell_command"
        ]
    in
    let rec walk = function
      | [] -> Ok ()
      | (key, (_ : Otoml.t)) :: rest ->
        if known key then walk rest else Error (sprintf "unknown key %S" key)
    in
    walk pairs
  in
  Ok
    { schema =
        { Masc_domain.name = declared_name
        ; description
        ; input_schema =
            assemble_input_schema ~params ~undeclared_keys ~alternatives
        }
    ; domain
    ; title
    ; identity_fields
    ; keeper_projection
    ; agent_core_projection
    ; help
    ; loading
    ; same_turn_result
    ; operator_remote_description
    ; shell_command
    ; path_params =
        List.filter_map
          (fun p ->
             match p.param_role with
             | Some Path_role -> Some p.param_name
             | None -> None)
          params
    }
;;

let load ~name ~contents =
  match Otoml.Parser.from_string_result contents with
  | Error message -> Error (sprintf "tool definition %s: TOML parse error: %s" name message)
  | Ok (Otoml.TomlTable pairs) ->
    (match tool_of_pairs ~name pairs with
     | Ok schema -> Ok schema
     | Error message -> Error (sprintf "tool definition %s: %s" name message))
  | Ok
      ( ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
        | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
        | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
        | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
        | Otoml.TomlTableArray _ ) as other ) ->
    Error
      (sprintf "tool definition %s: top level must be a table, got %s" name (shape other))
;;

(* ── Embedded tree validation ─────────────────────────────────────────── *)

module By_name = Map.Make (String)

type tree =
  { by_name : loaded By_name.t
  ; declarations : loaded list
  }

let load_tree ~read ~files =
  let rec loop by_name rev = function
    | [] -> Ok { by_name; declarations = List.rev rev }
    | rel :: rest when not (String.starts_with ~prefix:"tools/" rel) ->
      loop by_name rev rest
    | rel :: _ when not (String.equal (Filename.dirname rel) "tools")
                    || not (String.equal rel ("tools/" ^ Filename.basename rel)) ->
      Error (sprintf "tool definitions must sit directly under tools/: %s" rel)
    | rel :: _ when not (String.equal (Filename.extension rel) ".toml") ->
      Error (sprintf "unexpected file in the embedded tool definition tree: %s" rel)
    | rel :: rest ->
      let name = Filename.remove_extension (Filename.basename rel) in
      if By_name.mem name by_name
      then Error (sprintf "duplicate embedded tool definition: %s" rel)
      else
        match read rel with
        | None -> Error (sprintf "embedded tool definition unreadable: %s" rel)
        | Some contents ->
          (match load ~name ~contents with
           | Error message -> Error (sprintf "%s: %s" rel message)
           | Ok definition ->
             loop (By_name.add name definition by_name) (definition :: rev) rest)
  in
  loop By_name.empty [] files
;;

let lookup tree name = By_name.find_opt name tree.by_name
let declarations tree = tree.declarations
