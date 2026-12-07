(** Per-installation Ego Space declarations. The executable remains the
    configured host executable. The binding declares Spaces the way
    [\[\[browser.live.ego.spaces\]\]] does; only a declaration that says
    [operator_space_id] lets the Keeper claim a Space the operator made. *)
type target = Workspace_default | Installation_spaces of Browser_configuration.admission list
val target : Yojson.Safe.t -> (target, string) result
(** Read optional [binding.spaces]: an array of declarations. Absence alone
    selects the workspace default. Null, duplicate and invalid values fail. *)
val validate : Lane_addon_types.worker_service -> Yojson.Safe.t -> (unit, string) result
(** Validate Ego binding data before declaration publication or manual attach.
    Other services retain their package-defined binding contracts. *)
val resolve : default:Browser_configuration.live_ego -> target -> Browser_configuration.live_ego
(** Resolve once for launch; preserve the configured command in either case.
    A binding's [spaces] replace the workspace list as a whole. *)
