(* See the interface. *)

let inject_agent_name_into_body ~agent_name body_str =
  try
    let json = Yojson.Safe.from_string body_str in
    let method_name = Json_util.get_string json "method" in
    match method_name with
    | Some "tools/call" ->
        let params = Json_util.assoc_member_opt "params" json
          |> Option.value ~default:`Null in
        let args = Json_util.assoc_member_opt "arguments" params
          |> Option.value ~default:`Null in
        let new_args =
          match args with
          | `Assoc fields ->
              `Assoc
                (("_agent_name", `String agent_name)
                 :: List.filter (fun (key, _) -> not (String.equal key "_agent_name")) fields)
          | _ -> args
        in
        if new_args = args then
          body_str
        else
          let new_params =
            match params with
            | `Assoc fields ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                       if k = "arguments" then
                         (k, new_args)
                       else
                         (k, v))
                     fields)
            | _ -> params
          in
          let new_json =
            match json with
            | `Assoc fields ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                       if k = "params" then
                         (k, new_params)
                       else
                         (k, v))
                     fields)
            | _ -> json
          in
          Yojson.Safe.to_string new_json
    | _ -> body_str
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | _ -> body_str
