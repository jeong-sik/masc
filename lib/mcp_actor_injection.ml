(* See the interface. *)

let caller_key = "_agent_name"

let name_arguments ~agent_name = function
  | `Assoc fields ->
    `Assoc
      ((caller_key, `String agent_name)
       :: List.filter (fun (key, _) -> not (String.equal key caller_key)) fields)
  | arguments -> arguments
;;

(* A [tools/call]'s params with [agent_name] as the caller. A call without
   arguments gets an object holding only the name: the decoder reads absent
   arguments as {}, and without the name the executor would take one an
   earlier call left in its MCP session. Arguments of another shape stay as
   they are; the decoder refuses them. *)
let params_with_caller ~agent_name = function
  | `Assoc fields when List.mem_assoc "arguments" fields ->
    `Assoc
      (List.map
         (fun (key, value) ->
            if String.equal key "arguments"
            then key, name_arguments ~agent_name value
            else key, value)
         fields)
  | `Assoc fields -> `Assoc (fields @ [ "arguments", name_arguments ~agent_name (`Assoc []) ])
  | params -> params
;;

let inject_agent_name_into_body ~agent_name body_str =
  match Yojson.Safe.from_string body_str with
  | exception Yojson.Json_error _ -> body_str
  | json ->
    (match json, Json_util.get_string json "method" with
     | `Assoc fields, Some "tools/call" ->
       Yojson.Safe.to_string
         (`Assoc
            (List.map
               (fun (key, value) ->
                  if String.equal key "params"
                  then key, params_with_caller ~agent_name value
                  else key, value)
               fields))
     | _ -> body_str)
;;
