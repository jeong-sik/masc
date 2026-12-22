(** The handles of Slack user groups, so a group mention Slack left
    unlabelled reads as [@handle].

    The handles are kept in the connector name store, as people's and
    channels' names are: they outlive the process, so a read that fails after
    a restart leaves the names seen before. Group ids do not repeat across
    workspaces, so every app reads one table. *)

val learn :
  base_dir:string ->
  keeper_name:string ->
  fetch:
    (unit -> (Slack_rest_client.usergroup list, Slack_rest_client.error) result) ->
  unit
(** Reads the workspace's groups once and keeps each handle, or the group's
    name where it has none. A failed read, such as an app without
    [usergroups:read], logs one warning and keeps what was there. *)

val recall : base_dir:string -> usergroup_id:string -> string option
