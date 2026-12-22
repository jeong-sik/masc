module Kind = Shared_types.Config_field_kind
module Number_unit = Shared_types.Number_unit

let usage_read_table = "usage-read"
let shared_dispatch_table = "shared-dispatch"
let capabilities_table = "capabilities"

type table =
  | Provider
  | Provider_usage_read
  | Provider_shared_dispatch
  | Model
  | Model_capabilities
  | Binding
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

let name = function
  | Max_context -> "max-context"
  | Connect_timeout_s -> "connect-timeout-s"
  | Exact_body_timeout_s -> "exact-body-timeout-s"
  | Admission_priority_run_limit -> "admission-priority-run-limit"
  | Explicit_context_cache_ttl_s -> "explicit-context-cache-ttl-s"
  | Usage_read_refresh_s -> "refresh-s"
  | Shared_dispatch_timeout_s -> "timeout-s"
  | Temperature -> "temperature"
  | Top_p -> "top-p"
  | Top_k -> "top-k"
  | Min_p -> "min-p"
  | Context_rollover_threshold -> "context-rollover-threshold"
  | Tail_window_messages -> "tail-window-messages"
  | Compaction_keep_ratio -> "compaction-keep-ratio"
  | Agent_compaction_threshold -> "agent-compaction-threshold"
  | Max_output_tokens -> "max-output-tokens"
  | Max_concurrent -> "max-concurrent"
  | Max_tokens -> "max-tokens"
  | Price_input -> "price-input"
  | Price_output -> "price-output"
  | Num_ctx -> "num-ctx"
  | Repeat_penalty -> "repeat-penalty"
  | Repeat_last_n -> "repeat-last-n"
;;

let tables = function
  | Max_context -> [ Provider; Model; Binding ]
  | Explicit_context_cache_ttl_s -> [ Provider; Model ]
  | Connect_timeout_s | Exact_body_timeout_s | Admission_priority_run_limit -> [ Provider ]
  | Usage_read_refresh_s -> [ Provider_usage_read ]
  | Shared_dispatch_timeout_s -> [ Provider_shared_dispatch ]
  | Temperature
  | Top_p
  | Top_k
  | Min_p
  | Context_rollover_threshold
  | Tail_window_messages
  | Compaction_keep_ratio
  | Agent_compaction_threshold -> [ Model ]
  | Max_output_tokens -> [ Model_capabilities ]
  | Max_concurrent -> [ Provider; Binding ]
  | Max_tokens
  | Price_input
  | Price_output
  | Num_ctx
  | Repeat_penalty
  | Repeat_last_n -> [ Binding ]
;;

type closed_range =
  { lowest : float
  ; highest : float
  }

let temperature_range = { lowest = 0.0; highest = 2.0 }
let probability_range = { lowest = 0.0; highest = 1.0 }

type literal =
  | Whole_literal
  | Fractional_literal
  | Either_literal

type declaration =
  { kind : Kind.t
  ; literal : literal
  }

let whole ?min unit =
  { kind = Kind.Integer { min_inclusive = min; max_inclusive = None; unit = Some unit }
  ; literal = Whole_literal
  }
;;

let fractional_kind ?lower ?upper unit : Kind.t =
  Kind.Float { lower; upper; unit = Some unit }
;;

(* Read with [Runtime_toml_base.strict_float_find]: 30 is refused. *)
let float_only ?lower unit =
  { kind = fractional_kind ?lower unit; literal = Fractional_literal }
;;

(* Read as any number: 1 and 1.0 are the same value. *)
let fractional ?lower ?upper unit =
  { kind = fractional_kind ?lower ?upper unit; literal = Either_literal }
;;

let declaration = function
  | Max_context | Max_output_tokens | Max_tokens | Num_ctx -> whole ~min:1 Number_unit.Tokens
  | Admission_priority_run_limit | Top_k | Tail_window_messages | Max_concurrent ->
    whole ~min:1 Number_unit.Count
  (* -1 reads the whole context and 0 turns the penalty window off. *)
  | Repeat_last_n -> whole ~min:(-1) Number_unit.Count
  | Explicit_context_cache_ttl_s -> whole ~min:1 Number_unit.Seconds
  | Connect_timeout_s | Exact_body_timeout_s | Shared_dispatch_timeout_s ->
    float_only ~lower:(Kind.Exclusive 0.0) Number_unit.Seconds
  | Usage_read_refresh_s -> float_only ~lower:(Kind.Exclusive 0.0) Number_unit.Seconds_between
  | Temperature ->
    fractional
      ~lower:(Kind.Inclusive temperature_range.lowest)
      ~upper:(Kind.Inclusive temperature_range.highest)
      Number_unit.Plain
  | Top_p | Min_p ->
    fractional
      ~lower:(Kind.Inclusive probability_range.lowest)
      ~upper:(Kind.Inclusive probability_range.highest)
      Number_unit.Plain
  (* Each of these is a share of another value its description names: the
     context window, the history kept, the lane's limit. *)
  | Context_rollover_threshold ->
    fractional ~lower:(Kind.Exclusive 0.0) ~upper:(Kind.Inclusive 1.0) Number_unit.Multiple
  | Compaction_keep_ratio ->
    fractional ~lower:(Kind.Inclusive 0.0) ~upper:(Kind.Exclusive 1.0) Number_unit.Multiple
  | Agent_compaction_threshold ->
    fractional ~lower:(Kind.Exclusive 0.0) ~upper:(Kind.Exclusive 1.0) Number_unit.Multiple
  (* A factor on repeated tokens; 1.0 leaves them alone. *)
  | Repeat_penalty -> fractional ~lower:(Kind.Exclusive 0.0) Number_unit.Multiple
  | Price_input | Price_output ->
    fractional ~lower:(Kind.Inclusive 0.0) Number_unit.Plain
;;

let kind number = (declaration number).kind
let literal number = (declaration number).literal

let in_table table key =
  List.find_opt
    (fun number ->
       String.equal (name number) key && List.exists (equal_table table) (tables number))
    all
;;
