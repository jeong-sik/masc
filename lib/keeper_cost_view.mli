(** What one cost window says about each Keeper's turns: the cost, tokens,
    cache and latency summed over the metrics rows that fall inside the
    window. [Query.keeperCosts] answers from this value. Non-Keeper system
    calls (verifier, librarian, harness, compaction) are not in it; they are
    in [Query.modelsMetrics].

    A sum is [None] when absent or unrepresentable. A sample can say
    nothing about a value in two ways, and the counts keep them apart so an
    unknown value never reads as 0. *)

type sample_counts =
  { reported : int  (** The row contributed to a representable subtotal. *)
  ; unreported : int
        (** The row's explicit [null]: the runtime gave no value (a
            subscription runtime gives no cost; some give no usage). *)
  ; unread : int
        (** The field was missing, malformed or could not be included
            because the sum was out of range. *)
  }

type metrics_read =
  | Read of
      { malformed_rows : int
            (** Rows that were not JSON, any of which may have been a turn. *)
      ; unread_turn_rows : int
            (** Rows whose time or kind cannot be read, plus identifiable
                turns whose latency is unreadable. For the latter the cost
                and usage readings remain independent. *)
      }
      (** The whole window was read. A sum beside a non-zero count is a
          floor. *)
  | Failed of { reason : string }
      (** The Keeper's metrics store could not be read: its sums are [None],
          its counts are 0, and neither says anything about the window. *)

type keeper_row =
  { keeper_name : string
  ; total_cost_usd : float option
  ; cost_samples : sample_counts
  ; total_input_tokens : int option
  ; total_output_tokens : int option
  ; total_tokens : int option
  ; cache_hit_pct : float option
        (** Cache reads over input tokens in percent, between 0 and 100, from
            the settled readings that reported both with input above 0.
            Unknown when no consistent pairs exist or their sum overflows. *)
  ; tokens_samples : sample_counts
  ; p50_latency_ms : float option
  ; p95_latency_ms : float option
  ; sample_count : int  (** Identifiable turn rows in the window, regardless of latency. *)
  ; metrics_read : metrics_read
  }

type t =
  { keepers : keeper_row list
  ; window_minutes : int
  ; generated_at : float
  }
