(* See the interface. *)

let writer (caller : Auth_gate.authenticated) : Patchbay_toml.caller =
  match caller.Auth_gate.principal with
  | Authz_types.Principal.Service _ -> Patchbay_toml.Service
  | Authz_types.Principal.Human user_id -> (
      let owner =
        Patchbay_toml.Owner.of_string (Authz_types.User_id.to_string user_id)
      in
      match Auth_gate.holds caller Masc_domain.CanAdmin with
      | Ok _ -> Patchbay_toml.Operator owner
      | Error _ -> Patchbay_toml.Person owner)

let read_access (caller : Auth_gate.authenticated) : Lane_addon_sources.access =
  match (caller.Auth_gate.role, caller.Auth_gate.pat_binding) with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat ->
      if Result.is_ok (Auth_gate.holds caller Masc_domain.CanAdmin) then
        Lane_addon_sources.Operator_configuration
      else
        Lane_addon_sources.Keeper
          (Auth_gate.actor_of_principal caller.Auth_gate.principal)
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat _
  | ( Masc_domain.Worker,
      (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ) ->
      Lane_addon_sources.Keeper
        (Auth_gate.actor_of_principal caller.Auth_gate.principal)
  | ( Masc_domain.Player,
      (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ) ->
      Lane_addon_sources.Unauthenticated
