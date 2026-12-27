include module type of struct include Keeper_types_profile_toml_normalizers end

val parse_profile_fields :
  Keeper_toml_loader.toml_doc ->
  (keeper_profile_defaults, Keeper_toml_key.t option * string) result
(** Unknown keys and operator-named MCP servers have no settings row. *)

val profile_defaults_of_toml :
  Keeper_toml_loader.toml_doc ->
  (keeper_profile_defaults, string) result
