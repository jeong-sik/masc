type counts =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int option
  ; cache_read_input_tokens : int option
  ; cost_usd : float option
  }

let counts_of_usage (usage : Agent_core.Types.api_usage)
    ~(reported : Agent_core.Types.reported_cache_usage) =
  { input_tokens = usage.input_tokens
  ; output_tokens = usage.output_tokens
  ; cache_creation_input_tokens = reported.cache_creation_input_tokens
  ; cache_read_input_tokens = reported.cache_read_input_tokens
  ; cost_usd = usage.cost_usd
  }
;;

let spend_usage (counts : counts) : Agent_core.Types.api_usage =
  { input_tokens = counts.input_tokens
  ; output_tokens = counts.output_tokens
  ; cache_creation_input_tokens = Option.value counts.cache_creation_input_tokens ~default:0
  ; cache_read_input_tokens = Option.value counts.cache_read_input_tokens ~default:0
  ; cost_usd = counts.cost_usd
  }
;;

type count =
  | Running_count of counts
  | Count_replaced

type t =
  { official_turn : int
  ; response_id : string
  ; model : string
  ; conversation_id : string
  ; position : Keeper_usage_resolution.cumulative_position
  ; usage_scope : Runtime_usage_scope.t
  ; count : count
  ; vendor_total_tokens : int option
  }
