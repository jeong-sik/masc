let request ~request_id ~output ~system ~schema told : Yojson.Safe.t =
  let text value : Yojson.Safe.t = `String value in
  `Assoc [ "kind", text "exact_output"; "request_id", text request_id; "output", text output; "system", text system;
           "schema", schema;
           "messages", `List [ `Assoc [ "role", text "user"; "text", text (Yojson.Safe.to_string (Yojson.Safe.sort told)) ] ] ]

let longest ~fits body most = body (Trpg_answer_laws.most_rounds (fun count -> fits (body count)) most)

let rec within path keywords (schema : Yojson.Safe.t) : Yojson.Safe.t =
  match path, schema with
  | [], `Assoc fields -> `Assoc (List.filter (fun (name, _) -> not (List.mem_assoc name keywords)) fields @ keywords)
  | key :: rest, `Assoc fields ->
    `Assoc (List.map (fun (name, value) ->
        if String.equal name key then name, within rest keywords value else name, value) fields)
  | ([] | _ :: _), (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) -> schema
