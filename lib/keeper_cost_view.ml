type sample_counts =
  { reported : int
  ; unreported : int
  ; unread : int
  }

type metrics_read =
  | Read of
      { malformed_rows : int
      ; unread_turn_rows : int
      }
  | Failed of { reason : string }

type keeper_row =
  { keeper_name : string
  ; total_cost_usd : float option
  ; cost_samples : sample_counts
  ; total_input_tokens : int option
  ; total_output_tokens : int option
  ; total_tokens : int option
  ; cache_read_tokens : int option
  ; cache_creation_tokens : int option
  ; cache_hit_pct : float option
  ; tokens_samples : sample_counts
  ; p50_latency_ms : float option
  ; p95_latency_ms : float option
  ; sample_count : int
  ; metrics_read : metrics_read
  }

type t =
  { keepers : keeper_row list
  ; window_minutes : int
  ; generated_at : float
  }
