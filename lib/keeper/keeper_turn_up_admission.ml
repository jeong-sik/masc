module Config = Keeper_turn_up_config_persistence

type 'meta decision =
  | Already_exists
  | Conflict of Config.conflict
  | Create of Config.config_revision
  | Update of Config.config_revision * 'meta

let decide ~create_only ~snapshot ~(observed : Config.config_revision) meta =
  let manifest =
    match snapshot with
    | Keeper_types_profile.Declarative_manifest_missing -> Config.Missing
    | Keeper_types_profile.Declarative_manifest_present { sha256; _ } -> Config.Sha256 sha256
  in
  (* The parser has not read the Runtime assignment. Its first observation
     is here, whereas replacing the parsed manifest with this later read
     would accept a concurrent edit or recreate a deleted file. *)
  let expected = { observed with manifest } in
  match meta, observed.manifest with
  | (Some _, _ | None, Config.Sha256 _) when create_only -> Already_exists
  | _ when manifest <> observed.manifest -> Conflict { expected; observed }
  | None, (Config.Missing | Config.Sha256 _) -> Create expected
  | Some old, (Config.Missing | Config.Sha256 _) -> Update (expected, old)
;;
