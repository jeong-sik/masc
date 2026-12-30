type target = Workspace_default | Installation_space of Browser_configuration.admission
let target = function
  | `Assoc fields ->
      (match List.filter (fun (name, _) -> name = "space") fields with
       | [] -> Ok Workspace_default
       | [_, value] ->
           Browser_configuration.admission_of_json value
           |> Result.map (fun admission -> Installation_space admission)
           |> Result.map_error (fun detail -> "binding.space " ^ detail)
       | _ :: _ :: _ -> Error "binding.space is duplicated")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "Ego installation binding requires an object"
let validate service binding = match service with
  | Lane_addon_types.Browser_service (Browser_lane.Backend.Ego | Masc) -> target binding |> Result.map (fun _ -> ())
  | Mcp_tools -> Ok ()
let table = function
  | Browser_lane.Backend.Ego -> Browser_configuration.Live_ego
  | Masc -> Browser_configuration.Live_masc
let resolve ~backend ~(default : Browser_configuration.live_ego) target =
  match target, default.space with
  | Installation_space admission, (Some _ | None) | Workspace_default, Some admission ->
      Ok { Browser_configuration.executable = default.command; admission }
  | Workspace_default, None ->
      Error (Printf.sprintf "no Space is declared: add a [%s.space] table to runtime.toml, or a space table to this installation's binding"
        (Browser_configuration.source_path (table backend)))
