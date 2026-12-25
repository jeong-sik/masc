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
