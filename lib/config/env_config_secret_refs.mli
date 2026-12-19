(** Env_config_secret_refs — where the server reads 1Password references
    ([op://vault/item/field]) that a Keeper secret scope names in its
    [refs.toml]. *)

val op_store_name : string
val op_toml_key : string

val op_path : unit -> string option
(** The [op] executable. [None] when runtime.toml names none: a scope that
    holds a reference then refuses every Keeper above it. *)

val token_file_store_name : string
val token_file_toml_key : string

val token_file : unit -> string option
(** The file holding the service account token, passed to [op] alone as
    [OP_SERVICE_ACCOUNT_TOKEN]. [None] refuses every reference: without a
    token [op] asks the desktop app, which waits for a person. *)

val read_timeout_store_name : string
val read_timeout_toml_key : string

val read_timeout_sec : unit -> float
(** How long one [op read] may run. The runtime.toml loader refuses a value
    that is not more than zero or is more than 20 seconds. *)
