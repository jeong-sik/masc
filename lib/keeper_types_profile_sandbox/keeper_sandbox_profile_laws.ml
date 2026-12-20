
(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

type sandbox_profile =
| Prof_docker
| Prof_micro_vm
| Prof_remote_ssh

(** val all_sandbox_profiles : sandbox_profile list **)

let all_sandbox_profiles =
  Prof_docker :: (Prof_micro_vm :: (Prof_remote_ssh :: []))

type network_mode =
| Net_none
| Net_inherit
| Net_policy

(** val all_network_modes : network_mode list **)

let all_network_modes =
  Net_none :: (Net_inherit :: (Net_policy :: []))

(** val default_network_mode_for_profile : sandbox_profile -> network_mode **)

let default_network_mode_for_profile = function
| Prof_docker -> Net_none
| Prof_micro_vm -> Net_none
| Prof_remote_ssh -> Net_inherit

type observation_run =
| Obs_observe
| Obs_guest_local

(** val all_observation_runs : observation_run list **)

let all_observation_runs =
  Obs_observe :: (Obs_guest_local :: [])

(** val default_observation_run : observation_run **)

let default_observation_run =
  Obs_observe

type obs_rejection =
| Rej_docker_no_observation_run

(** val observation_run_rejection :
    sandbox_profile -> observation_run -> obs_rejection option **)

let observation_run_rejection p r =
  match p with
  | Prof_docker ->
    (match r with
     | Obs_observe -> Some Rej_docker_no_observation_run
     | Obs_guest_local -> Some Rej_docker_no_observation_run)
  | Prof_micro_vm ->
    (match r with
     | Obs_observe -> None
     | Obs_guest_local -> None)
  | Prof_remote_ssh ->
    (match r with
     | Obs_observe -> None
     | Obs_guest_local -> None)

type net_rejection =
| Rej_remote_ssh_no_network_none
| Rej_remote_ssh_no_network_policy
| Rej_docker_no_network_policy

(** val network_mode_rejection :
    sandbox_profile -> network_mode -> net_rejection option **)

let network_mode_rejection p m =
  match p with
  | Prof_docker ->
    (match m with
     | Net_none -> None
     | Net_inherit -> None
     | Net_policy -> Some Rej_docker_no_network_policy)
  | Prof_micro_vm ->
    (match m with
     | Net_none -> None
     | Net_inherit -> None
     | Net_policy -> None)
  | Prof_remote_ssh ->
    (match m with
     | Net_none -> Some Rej_remote_ssh_no_network_none
     | Net_inherit -> None
     | Net_policy -> Some Rej_remote_ssh_no_network_policy)

(** val command_is_offline : sandbox_profile -> network_mode -> bool **)

let command_is_offline p m = match m with
| Net_none ->
  (match network_mode_rejection p m with
   | Some _ -> false
   | None -> true)
| Net_inherit -> false
| Net_policy -> false

(** val runs_in_disposable_guest : sandbox_profile -> bool **)

let runs_in_disposable_guest = function
| Prof_docker -> true
| Prof_micro_vm -> true
| Prof_remote_ssh -> false

type tree_location =
| Loc_shared_mount
| Loc_endpoint_owned

(** val tree_location_of_profile : sandbox_profile -> tree_location **)

let tree_location_of_profile = function
| Prof_docker -> Loc_shared_mount
| Prof_micro_vm -> Loc_endpoint_owned
| Prof_remote_ssh -> Loc_endpoint_owned

module Evidence =
 struct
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

  (** val select :
      ('a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> bool) -> ('a1, 'a2, 'a3)
      origin -> ('a2, 'a3) source **)

  let select endpoint profile owns = function
  | Ordinary -> Agent_tree
  | Declared p -> if endpoint p then Refused Missing_snapshot else Shared_tree
  | Current m ->
    if owns m
    then if endpoint (profile m) then Endpoint_tree m else Shared_tree
    else Refused Wrong_producer
  | Unresolved e -> Refused (Unknown_profile e)

  type item =
  | Note
  | Collaboration
  | File_item
  | Invalid_reference

  (** val recorded : item -> bool **)

  let recorded = function
  | Note -> true
  | Collaboration -> true
  | File_item -> false
  | Invalid_reference -> false

  type ('route, 'error) access =
  | Live of 'route
  | Evidence_only
  | Unavailable of 'error

  (** val choose_review :
      ('a1, 'a2) result -> item list -> ('a1, 'a2) access **)

  let choose_review resolved items =
    match resolved with
    | Ok route -> Live route
    | Error e ->
      (match items with
       | [] -> Unavailable e
       | _ :: _ ->
         if forallb recorded items then Evidence_only else Unavailable e)
 end
