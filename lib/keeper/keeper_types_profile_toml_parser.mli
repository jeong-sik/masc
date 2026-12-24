include module type of struct include Keeper_types_profile_toml_normalizers end

val profile_defaults_of_toml :
  Keeper_toml_loader.toml_doc ->
  (keeper_profile_defaults, string) result
val detect_unknown_keeper_toml_keys :
  Keeper_toml_loader.toml_doc -> string list
