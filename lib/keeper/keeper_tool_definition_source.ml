let resolve name = Tool_help_registry.definition_source name

let annotate_row row =
  match row with
  | `Assoc fields ->
    (* Indexes and failure masks belong to the original execution page.
       The list and search surfaces only need a hint for filtering. *)
    let fields = match List.assoc_opt "mcp_view" fields with
      | None -> fields
      | Some raw ->
          let public = List.filter (fun (k,_) -> k <> "mcp_view" && k <> "has_mcp_view") fields in
          if List.assoc_opt "wire_outcome" fields = Some (`String "ok")
             && Option.fold ~none:false ~some:Keeper_mcp_view.has_shared_output (Keeper_mcp_view.of_json raw)
          then ("has_mcp_view", `Bool true)::public else public in
    let row = `Assoc fields in
    (match Safe_ops.json_string_opt "tool" row with
     | None -> row
     | Some tool_name ->
       (match resolve tool_name with
        | None -> row
        | Some rel -> `Assoc (fields @ [ "definition_source", `String rel ])))
  | _ -> row
;;
