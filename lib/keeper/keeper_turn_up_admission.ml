module Config = Keeper_turn_up_config_persistence

type intent =
  | Upsert
  | Create_only
  | Start_declaration of string

type 'meta decision =
  | Already_exists
  | Conflict of Config.conflict
  | Create of Config.config_revision
  | Update of Config.config_revision * 'meta

let decide ~intent ~snapshot ~(observed : Config.config_revision) meta =
  let manifest =
    match snapshot with
    | Keeper_types_profile.Declarative_manifest_missing -> Config.Missing
    | Keeper_types_profile.Declarative_manifest_present { sha256; _ } -> Config.Sha256 sha256
  in
  (* The parser has not read the Runtime assignment. Its first observation
     is here, whereas replacing the parsed manifest with this later read
     would accept a concurrent edit or recreate a deleted file. *)
  let expected = { observed with manifest } in
  match intent, meta, observed.manifest with
  | (Create_only | Start_declaration _), Some _, (Config.Missing | Config.Sha256 _)
  | Create_only, None, Config.Sha256 _ -> Already_exists
  | Start_declaration sha256, None, current when current <> Config.Sha256 sha256 ->
    Conflict { expected = { observed with manifest = Config.Sha256 sha256 }; observed }
  | (Upsert | Create_only | Start_declaration _), None, current ->
    if manifest <> current then Conflict { expected; observed } else Create expected
  | Upsert, Some old, current ->
    if manifest <> current then Conflict { expected; observed } else Update (expected, old)
;;
