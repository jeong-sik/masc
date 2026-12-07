open Result.Syntax

type target = Workspace_default | Installation_spaces of Browser_configuration.admission list
(* WORKAROUND: the owner and the supervisor hold one connection per worker until
   they are made per Space, so a worker is started only with one declared Space.
   The refusal happens here, where the declaration is saved or the worker is
   launched, instead of in the worker after it started.
   根本 해결: RFC-browser-ego-spaces §6, PRs 2 and 3 remove this check. *)
let serves_one = function
  | [ _ ] -> Ok ()
  | [] -> Error "no ego Space is declared; declare one with name and profile, agent_space_id or operator_space_id in [[browser.live.ego.spaces]] or the installation's binding.spaces"
  | _ :: _ :: _ -> Error "several ego Spaces are declared, and a worker serves one until the supervisor serves several"
let target = function
  | `Assoc fields ->
      if List.mem_assoc "space" fields
      then Error "binding.space is no longer read; declare binding.spaces, an array of Space declarations"
      else
      (match List.filter (fun (name, _) -> name = "spaces") fields with
       | [] -> Ok Workspace_default
       | [_, value] ->
           let* spaces = Browser_configuration.admissions_of_json value
             |> Result.map_error (fun detail -> "binding.spaces " ^ detail) in
           let* () = serves_one spaces in
           Ok (Installation_spaces spaces)
       | _ :: _ :: _ -> Error "binding.spaces is duplicated")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "Ego installation binding requires an object"
let validate service binding = match service with
  | Lane_addon_types.Browser_service Browser_lane.Backend.Ego -> target binding |> Result.map (fun _ -> ())
  | Mcp_tools -> Ok ()
let resolve ~(default : Browser_configuration.live_ego) target =
  let live_ego = match target with
    | Workspace_default -> default
    | Installation_spaces spaces -> {default with spaces} in
  Result.map (fun () -> live_ego) (serves_one live_ego.spaces)
