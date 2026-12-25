(** The rows the [masc_config] tool answers with: every setting of
    {!Keeper_runtime_setting_registry}, the settings of {!Env_config_imessage},
    and a few names only the process environment sets.

    A row holds [key] (the runtime.toml key, or null), [env] (the process
    variable the server also reads, or null), [description], [value] (null for
    a variable that is not set, or when the value cannot be read), [default],
    [source] ({!Keeper_runtime_setting_registry.source_label}) and, only when
    the value cannot be read, [error]. *)

val valid_config_category_strings : string list
(** Wire forms accepted by the [masc_config] tool's [category] enum. *)

val all_categories : unit -> (string * Yojson.Safe.t) list
(** Each category with the list of its rows, read when it is called. *)

val to_json :
  ?server_meta:Yojson.Safe.t ->
  ?generated_at:string ->
  ?cat:string ->
  unit ->
  Yojson.Safe.t
(** The rows under [categories], with [server_meta] and [generated_at] beside
    them when given. [cat] reads that one category; a name that is none of them
    gives an empty [categories]. *)
