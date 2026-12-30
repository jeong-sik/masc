(** The Space one installation of a browser source serves. The executable remains the
    configured host executable. The binding declares a Space the way
    [\[browser.live.ego.space\]] does; only a declaration that says
    [operator_space_id] lets the Keeper claim a Space the operator made. *)
type target = Workspace_default | Installation_space of Browser_configuration.admission
val target : Yojson.Safe.t -> (target, string) result
(** Read optional [binding.space]: one declaration. Absence alone selects the
    workspace default. Null, duplicate and invalid values fail, and so does a
    name or a number alone, the way a Space was once named. *)
val validate : Lane_addon_types.worker_service -> Yojson.Safe.t -> (unit, string) result
(** Validate Ego binding data before declaration publication or manual attach.
    Other services retain their package-defined binding contracts. *)
val table : Browser_lane.Backend.t -> Browser_configuration.live_ego Browser_configuration.source
(** The table of [runtime.toml] a source starts from. *)
val resolve : backend:Browser_lane.Backend.t -> default:Browser_configuration.live_ego -> target -> (Browser_configuration.served_ego, string) result
(** Resolve once for launch; preserve the configured command in either case.
    A binding's [space] replaces the workspace one. With neither declared
    nothing resolves, so no worker starts. *)
