(** The default runtime id, the check of a Keeper's name and a few readers
    shared by the Keeper modules. The settings themselves are in
    [Env_config_keeper], [File_setting] and [Keeper_runtime_setting_registry]. *)

(** {1 Core Constants} *)

(** Default runtime id for keeper turns. *)
val default_runtime_id : unit -> string

(** Validate one persisted/requested context override value. This is a
    structural invariant only: positive integers are accepted verbatim and no
    provider/model policy is applied here. *)
val validate_max_context_override_value : int -> (int, string) result

(** {1 Name Validation} *)

(** Validate a keeper name: the shared portable-name grammar without capital
    letters, bounded by {!Keeper_id.Keeper_name.max_length}, and not the
    directory name of a runtime store kept directly under [keepers/]
    ([Common.Keepers_root_scoped]). *)
val validate_name : string -> bool

val invalid_name_error : string -> string
(** Canonical explanation for a value rejected by {!validate_name}. *)

(** {1 UTF-8 Safety} *)

(** Replace invalid UTF-8 sequences with U+FFFD. *)
val utf8_repair_string : string -> string

(** {1 Settings of runtime.toml} *)

val keeper_tool_approval_timeout_sec_opt : unit -> float option
(** [[approval] wait_sec]: how long a held tool call waits for an operator
    before the gate times it out; [None] waits without an end. An answer that
    comes later still lands through the durable late-approval journal
    (task-1665 D2). *)

val keeper_batch_limit : unit -> int

val keeper_unified_temperature : unit -> float

val keeper_enable_thinking : unit -> bool option
(** Explicit fleet request override; absent configuration preserves provider defaults. *)
