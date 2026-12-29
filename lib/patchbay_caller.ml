(* See the interface. *)

(* Both the stored TOML and the structured view carry seat instructions
   and Slack member IDs. A disabled draft needs the same protection. *)
let can_read ~access (doc : Patchbay_toml.patch_doc) =
  Lane_addon_visibility.can_read access Operator_only
  || (List.is_empty (Patchbay_fusion_wiring.presets ~utilities:doc.utilities)
      && List.for_all
           (fun (cable : Patchbay_signal.cable) ->
             Option.is_none (Patchbay_signal.slack_mentions cable.filter))
           doc.cables)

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
