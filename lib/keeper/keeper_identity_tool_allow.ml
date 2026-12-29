(* See the .mli for why this axis exists and why it is static. *)

module String_set = Set.Make (String)

type outcome =
  { kept : Keeper_identity_tools.offered_tool list
  ; unnamed : string list
  }

let apply ~allow (offered : Keeper_identity_tools.offered_tool list) =
  match allow with
  | None -> { kept = offered; unnamed = [] }
  | Some names ->
    let wanted = List.to_seq names |> String_set.of_seq in
    let kept =
      List.filter
        (fun (tool : Keeper_identity_tools.offered_tool) ->
           String_set.mem tool.Keeper_identity_tools.schema.name wanted)
        offered
    in
    let held =
      List.to_seq kept
      |> Seq.map (fun (tool : Keeper_identity_tools.offered_tool) ->
           tool.Keeper_identity_tools.schema.name)
      |> String_set.of_seq
    in
    { kept; unnamed = String_set.diff wanted held |> String_set.elements }
;;

let kept_by_profile ~base_path ~keeper_name offered =
  let open Result.Syntax in
  let+ profile =
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper_name
    |> Result.map_error (fun error ->
      Printf.sprintf "cannot read which attached tools %s's profile keeps: %s" keeper_name
        (Keeper_types_profile.keeper_toml_load_error_to_string error))
  in
  (apply ~allow:profile.Keeper_types_profile.attached_tool_allow offered).kept
;;
