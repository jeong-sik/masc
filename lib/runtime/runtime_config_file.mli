(** The runtime.toml file: where it is, its text and revision, its lock, the receipt of a commit, and one Keeper's assignment as the file has it. *)

val with_keeper_assignment_transaction :
  ?runtime_config_path:string ->
  keeper_name:string ->
  (Runtime_config_projection.keeper_assignment_transaction -> 'a) ->
  ('a Runtime_config_projection.config_lock_receipt, string) result
(** Hold the process-wide and durable [runtime.toml] locks while observing and
    acting on one Keeper assignment. Callers that also hold a Keeper manifest
    lock must always acquire that manifest lock first. An unresolved journal
    rejects the callback before it observes or mutates the assignment. *)

val keeper_assignment_revision :
  Runtime_config_projection.keeper_assignment_transaction -> Runtime_config_projection.keeper_assignment_revision

val keeper_assignment_orders :
  Runtime_config_projection.keeper_assignment_transaction -> string list
(** The orders the file declares, which is what an assignment can name. *)

val keeper_assignment_transaction_path :
  Runtime_config_projection.keeper_assignment_transaction -> string option

val config_path : unit -> string option
(** Path to the runtime config TOML, or [None] if unresolved. Delegates to
    [Config_dir_resolver]. *)

val runtime_config_path_missing_message : string
(** The one spelling of "no runtime config path resolves", shared by both
    error producers and the dashboard route that maps it to 404. Consumers
    that need to BRANCH on the condition use {!config_path} (or the typed
    results) rather than matching this sentence. *)

val load_config_observation :
  ?runtime_config_path:string -> unit -> (Runtime_config_projection.config_observation, string) result
(** Load one immutable runtime.toml observation, including its exact source
    revision. *)

val with_config_lock :
  runtime_config_path:string -> (unit -> ('a, string) result) -> ('a, string) result
(** Serialize an owner configuration activation with the existing file writers.
    Reject an unresolved configuration journal before invoking the action.
    The action must not recursively invoke a config writer. *)

val with_config_lock_observed : runtime_config_path:string -> (unit -> 'a) ->
  ('a Runtime_config_projection.config_lock_receipt, string) result
(** The same writer admission, retaining completed action values and lock-release
    warnings separately. The action must not recursively invoke a config writer. *)

val attach_lock_warnings :
  Runtime_config_projection.config_lock_warning list ->
  Runtime_config_projection.config_commit_receipt ->
  Runtime_config_projection.config_commit_receipt
(** Attach the owning lock's observed release warnings to its completed commit. *)

val with_manifest_config_lock :
  runtime_config_path:string -> manifest_path:string ->
  (unit -> ('a, string) result) -> ('a, string) result
(** Manifest-only mutations use the same manifest-then-runtime lock order as
    composite Keeper configuration writes. The action must not reacquire either
    lock. Both locks cover the authoritative read and mutation. *)

val runtime_config_path_result : ?runtime_config_path:string -> unit -> (string, string) result

val load_file_result : string -> (string, string) result

val forget_config_observation_cache : string -> unit

val runtime_parse_errors_to_string : Runtime_toml.parse_error list -> string

val committed_receipt :
  observation:Runtime_config_projection.config_observation ->
  durability:Runtime_config_projection.config_durability ->
  exact_output_registry:Runtime_config_projection.exact_output_registry_application ->
  Runtime_config_projection.config_commit_receipt

val with_runtime_config_lock_using :
  (lock_path:string -> 'a -> 'b File_lock_eio.durable_lock_observation) -> string -> 'a ->
  ('b Runtime_config_projection.config_lock_receipt, string) result

val with_runtime_config_write_lock_using :
  ?require_resolved:(runtime_config_path:string -> (unit, string) result) ->
  (lock_path:string -> (unit -> ('a, string) result) -> ('b, string) result File_lock_eio.durable_lock_observation) ->
  string -> (unit -> 'a) -> ('b Runtime_config_projection.config_lock_receipt, string) result

val with_runtime_config_write_lock :
  string -> (unit -> 'a) -> ('a Runtime_config_projection.config_lock_receipt, string) result

val with_keeper_assignment_transaction_using :
  with_lock:(string -> (unit -> ('a, string) result) -> (('a, string) result Runtime_config_projection.config_lock_receipt, string) result) ->
  ?runtime_config_path:string -> keeper_name:string ->
  (Runtime_config_projection.keeper_assignment_transaction -> 'a) ->
  ('a Runtime_config_projection.config_lock_receipt, string) result

val closed_edit : ('a, Toml_line_editor.refusal) result -> ('a, string) result
