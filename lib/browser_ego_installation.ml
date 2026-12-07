open Result.Syntax

type target = Workspace_default | Installation_spaces of Browser_configuration.admission list
let target = function
  | `Assoc fields ->
      (match List.filter (fun (name, _) -> name = "spaces") fields with
       | [] -> Ok Workspace_default
       | [_, value] ->
           let* spaces = Browser_configuration.admissions_of_json value
             |> Result.map_error (fun detail -> "binding.spaces " ^ detail) in
           Ok (Installation_spaces spaces)
       | _ :: _ :: _ -> Error "binding.spaces is duplicated")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "Ego installation binding requires an object"
let validate service binding = match service with
  | Lane_addon_types.Browser_service Browser_lane.Backend.Ego -> target binding |> Result.map (fun _ -> ())
  | Mcp_tools -> Ok ()
let resolve ~(default : Browser_configuration.live_ego) = function
  | Workspace_default -> default
  | Installation_spaces spaces -> {default with spaces}
