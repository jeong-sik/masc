(** A number a provider, model or binding table of runtime.toml holds: its
    TOML key, the tables it belongs to, and what it measures. The runtime
    parsers read each key by {!name}, and the settings projection gives a
    written one the kind from {!kind}, so a settings screen shows its unit
    (「1,048,576 토큰」) instead of a bare 1048576. *)

val usage_read_table : string
(** ["usage-read"], the table under a provider that says how to read its
    usage. *)

val shared_dispatch_table : string
(** ["shared-dispatch"], the table under a provider that sends its calls
    through a shared dispatcher. *)

val capabilities_table : string
(** ["capabilities"], the table under a model that states what it can do. *)

(** Where a key sits. *)
type table =
  | Provider  (** [\[providers.<id>\]] *)
  | Provider_usage_read  (** [\[providers.<id>.usage-read\]] *)
  | Provider_shared_dispatch  (** [\[providers.<id>.shared-dispatch\]] *)
  | Model  (** [\[models.<id>\]] *)
  | Model_capabilities  (** [\[models.<id>.capabilities\]] *)
  | Binding  (** [\[<provider>.<model>\]] *)
[@@deriving eq]

type t =
  | Max_context
  | Connect_timeout_s
  | Exact_body_timeout_s
  | Admission_priority_run_limit
  | Explicit_context_cache_ttl_s
  | Usage_read_refresh_s
  | Shared_dispatch_timeout_s
  | Temperature
  | Top_p
  | Top_k
  | Min_p
  | Context_rollover_threshold
  | Tail_window_messages
  | Compaction_keep_ratio
  | Agent_compaction_threshold
  | Max_output_tokens
  | Max_concurrent
  | Max_tokens
  | Price_input
  | Price_output
  | Num_ctx
  | Repeat_penalty
  | Repeat_last_n
[@@deriving enumerate, eq]

val name : t -> string
(** The TOML key, such as ["max-context"]. *)

val tables : t -> table list
(** The tables that read the key. [max-context] is read in a provider, a
    model and a binding table. *)

(** The lowest and highest value a bounded number takes, both included. *)
type closed_range =
  { lowest : float
  ; highest : float
  }

val temperature_range : closed_range
(** [temperature]: 0.0 (greedy) to 2.0, the range OpenAI, Kimi and DeepSeek
    accept. A value outside is a config error, never clamped. *)

val probability_range : closed_range
(** [top-p] and [min-p]: 0.0 to 1.0. *)

val kind : t -> Shared_types.Config_field_kind.t
(** Whole or fractional, the unit, and the bounds the parser holds the value
    to where the kind can say them. An upper bound the parser keeps open, as
    [compaction-keep-ratio < 1.0], is left out: the parser still refuses the
    value on save. *)

(** The TOML literal the parser takes. A whole number is always
    {!Whole_literal}; a fractional one is read either strictly or as any
    number. *)
type literal =
  | Whole_literal  (** [8192]; [8192.0] is refused. *)
  | Fractional_literal  (** [30.0]; [30] is refused. *)
  | Either_literal  (** [1] and [1.0] read as the same number. *)

val literal : t -> literal

val in_table : table -> string -> t option
(** The key named [key] in [table], if it is one of these numbers. *)
