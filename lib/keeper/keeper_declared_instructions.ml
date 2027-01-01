let membership ~base_path (declared : Keeper_types_profile.keeper_profile_defaults) =
  match declared.group with
  | None -> Keeper_group_config.No_group
  | Some _ as raw_group ->
    Keeper_group_config.load_membership
      ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
      ~raw_group
;;

let group ~base_path declared =
  match membership ~base_path declared with
  | Keeper_group_config.Member group -> Some group
  | Keeper_group_config.No_group
  | Keeper_group_config.Missing_group _
  | Keeper_group_config.Invalid_group_reference _
  | Keeper_group_config.Unreadable_group _ -> None
;;

type turn_group = { definition : Keeper_group_config.t option }

let for_turn ~base_path (declared : Keeper_types_profile.keeper_profile_defaults) =
  match declared.group with
  | None -> { definition = None }
  | Some _ ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
    { definition = group ~base_path declared }
;;

let goal_ids snapshot =
  match snapshot.definition with None -> [] | Some definition -> definition.goals
;;

type group_context =
  | Standalone of Keeper_group_config.t option
  | With_world of turn_group

type t =
  { keeper : string
  ; group : string option
  }

let group_instructions ~base_path declared =
  let unread error = Error (Keeper_group_config.stored_group_error_to_string error) in
  match membership ~base_path declared with
  | Keeper_group_config.No_group -> Ok None
  | Keeper_group_config.Member group -> Ok (String_util.trim_nonempty group.instructions)
  | Keeper_group_config.Missing_group id -> unread (Keeper_group_config.No_group_file id)
  | Keeper_group_config.Invalid_group_reference raw ->
    Error (Printf.sprintf "keeper.group %S is not a group id" raw)
  | Keeper_group_config.Unreadable_group (id, error) ->
    unread (Keeper_group_config.Unreadable_group_file (id, error))
;;

let read ~base_path ~keeper_name =
  let open Result.Syntax in
  let* (declared : Keeper_types_profile.keeper_profile_defaults) =
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path
      keeper_name
    |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string
  in
  let* keeper =
    String_util.option_trim declared.instructions
    |> Option.to_result ~none:"its declaration holds no instructions"
  in
  let+ group = group_instructions ~base_path declared in
  { keeper; group }
;;
