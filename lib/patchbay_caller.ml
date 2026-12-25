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

let acts_as : Patchbay_toml.authority -> Keeper_access.caller = function
  | Patchbay_toml.Operator_authority -> Keeper_access.Operator_keeper_turn
  | Patchbay_toml.Owned owner ->
      Keeper_access.caller_of_person (Patchbay_toml.Owner.to_string owner)
  | Patchbay_toml.Shared -> Keeper_access.Unresolved_turn
