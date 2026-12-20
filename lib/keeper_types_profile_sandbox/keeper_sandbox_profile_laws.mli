
val forallb : ('a1 -> bool) -> 'a1 list -> bool

type sandbox_profile =
| Prof_docker
| Prof_micro_vm
| Prof_remote_ssh

val all_sandbox_profiles : sandbox_profile list

type network_mode =
| Net_none
| Net_inherit
| Net_policy

val all_network_modes : network_mode list

val default_network_mode_for_profile : sandbox_profile -> network_mode

type observation_run =
| Obs_observe
| Obs_guest_local

val all_observation_runs : observation_run list

val default_observation_run : observation_run

type obs_rejection =
| Rej_docker_no_observation_run

val observation_run_rejection :
  sandbox_profile -> observation_run -> obs_rejection option

type net_rejection =
| Rej_remote_ssh_no_network_none
| Rej_remote_ssh_no_network_policy
| Rej_docker_no_network_policy

val network_mode_rejection :
  sandbox_profile -> network_mode -> net_rejection option

val command_is_offline : sandbox_profile -> network_mode -> bool

val runs_in_disposable_guest : sandbox_profile -> bool

type tree_location =
| Loc_shared_mount
| Loc_endpoint_owned

val tree_location_of_profile : sandbox_profile -> tree_location

module Evidence :
 sig
  type ('p, 'm, 'e) origin =
  | Ordinary
  | Declared of 'p
  | Current of 'm
  | Unresolved of 'e

  type 'e refusal =
  | Missing_snapshot
  | Wrong_producer
  | Unknown_profile of 'e

  type ('m, 'e) source =
  | Agent_tree
  | Shared_tree
  | Endpoint_tree of 'm
  | Refused of 'e refusal

  val select :
    ('a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> bool) -> ('a1, 'a2, 'a3) origin
    -> ('a2, 'a3) source

  type item =
  | Note
  | Collaboration
  | File_item
  | Invalid_reference

  val recorded : item -> bool

  type ('route, 'error) access =
  | Live of 'route
  | Evidence_only
  | Unavailable of 'error

  val choose_review : ('a1, 'a2) result -> item list -> ('a1, 'a2) access
 end
