type t = { tool : string; field : string; default : bool }

let of_schema (schema : Masc_domain.tool_schema) =
  let invalid () =
    invalid_arg
      (Printf.sprintf "%s requires a closed object with one optional boolean and its default"
         schema.name)
  in
  (* [Tool_definition_toml] owns the declaration grammar. A handler that
     takes a flag cannot implement a required field, a nullable union or
     alternative sets of arguments. *)
  let open String_assoc in
  let absent fields key =
    match find key fields with Missing -> true | One _ | Duplicate -> false
  in
  match schema.input_schema with
  | `Assoc fields ->
      (match unique "type" fields, unique "properties" fields,
             unique "additionalProperties" fields with
       | Some (`String "object"), Some (`Assoc [field, `Assoc parameter]),
         Some (`Bool false) when absent fields "required" && absent fields "oneOf" ->
           (match unique "type" parameter, unique "default" parameter with
            | Some (`String "boolean"), Some (`Bool default) ->
                { tool = schema.name; field; default }
            | _ -> invalid ())
       | _ -> invalid ())
  | _ -> invalid ()

let read { tool; field; default } : Yojson.Safe.t -> (bool, string) result = function
  | `Assoc fields ->
      let open String_assoc in
      let rec read_fields current = function
        | (key, value) :: rest when String.equal field key ->
            read_fields (observe current value) rest
        | (key, _) :: _ ->
            Error (Printf.sprintf "%s does not accept %s (accepted: %s)" tool key field)
        | [] ->
            match current with
            | Missing -> Ok default
            | One (`Bool value) -> Ok value
            | One _ -> Error (Printf.sprintf "%s: %s must be true or false" tool field)
            | Duplicate -> Error (Printf.sprintf "%s: %s was supplied more than once" tool field)
      in
      read_fields Missing fields
  | _ -> Error (Printf.sprintf "%s arguments must be an object" tool)
