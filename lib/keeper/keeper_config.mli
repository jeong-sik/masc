(** The check of a Keeper's name and a few readers shared by the Keeper
    modules. The settings themselves are in [Env_config_keeper],
    [File_setting] and [Keeper_runtime_setting_registry]. *)

(** {1 Core Constants} *)

(** Validate one persisted/requested context override value. This is a
    structural invariant only: positive integers are accepted verbatim and no
    provider/model policy is applied here. *)
val validate_max_context_override_value : int -> (int, string) result

(** {1 Name Validation} *)

(** Whether {!Keeper_id.Keeper_name.of_string} accepts the name. *)
val validate_name : string -> bool

val invalid_name_error : string -> string
(** Canonical explanation for a value rejected by {!validate_name}. *)

(** {1 UTF-8 Safety} *)

(** Replace invalid UTF-8 sequences with U+FFFD. *)
val utf8_repair_string : string -> string

(** {1 Settings of runtime.toml} *)

val keeper_tool_approval_timeout_sec_opt : unit -> float option
(** [[approval] wait_sec] supplies the live deadline. With [None], an
    ordinary chat question waits for an answer and a Patchbay question
    for a person goes to the Gate. Only a live timeout can create an
    entry in the late-approval journal. *)

val keeper_batch_limit : unit -> int

val keeper_unified_temperature : unit -> float

val keeper_enable_thinking : unit -> bool option
(** Explicit fleet request override; absent configuration preserves provider defaults. *)
