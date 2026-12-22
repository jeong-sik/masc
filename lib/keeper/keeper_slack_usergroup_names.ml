(* Slack calls them user groups; the connector name store's [Role] scope holds
   the same thing for Discord: a name that stands for several people. *)
let scope = Keeper_connector_names.Role
let connector = Channel_gate_slack_state.channel

let named (group : Slack_rest_client.usergroup) =
  let label =
    match group.handle with
    | Some handle -> Some handle
    | None -> group.group_name
  in
  Option.map
    (fun name -> group.usergroup_id, name)
    (Option.bind label Keeper_connector_names.sanitize_display_name)

let learn ~base_dir ~keeper_name ~fetch =
  match fetch () with
  | Error error ->
    Log.Keeper.warn
      "slack: the Slack app of keeper=%s could not read the workspace's user groups \
       (needs usergroups:read): %s"
      keeper_name
      (Format.asprintf "%a" Slack_rest_client.pp_error error)
  | Ok groups ->
    Keeper_connector_names.remember_many ~base_dir ~connector ~scope
      (List.filter_map named groups)

let recall ~base_dir ~usergroup_id =
  Keeper_connector_names.recall ~base_dir ~connector ~scope ~id:usergroup_id
