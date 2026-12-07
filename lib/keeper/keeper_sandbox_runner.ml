let effective_sandbox_profile ~(meta : Keeper_meta_contract.keeper_meta) =
  meta.sandbox_profile, meta.network_mode
;;

let sandbox_backend_via = "docker"
