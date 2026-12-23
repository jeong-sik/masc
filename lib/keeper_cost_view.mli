(** What one cost window says about each Keeper's turns: the cost, tokens,
    cache and latency summed over the metrics rows that fall inside the
    window. [Query.keeperCosts] answers from this value. Non-Keeper system
    calls (verifier, librarian, harness, compaction) are not in it; they are
    in [Query.modelsMetrics].

    A sum is [None] when no sample in the window reported it. A sample can say
    nothing about a value in two ways, and the counts keep them apart so an
    unknown value never reads as 0. *)

type sample_counts =
  { reported : int  (** The row carried the value. *)
  ; unreported : int
        (** The row's explicit [null]: the runtime gave no value (a
            subscription runtime gives no cost; some give no usage). *)
  ; unread : int
        (** The row's field is missing or in a shape the writer never
            produces. *)
  }

type metrics_read =
  | Read of
      { malformed_rows : int
            (** Rows that were not JSON, any of which may have been a turn. *)
      ; unread_turn_rows : int
            (** Rows that may have been a turn in the window but whose time
                or latency cannot be read, or whose kind this build does not
                know. *)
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
  ; cache_read_tokens : int option
  ; cache_creation_tokens : int option
  ; cache_hit_pct : float option
        (** Cache reads over input tokens in percent, between 0 and 100, from
            the samples that reported both with input tokens above 0. *)
  ; tokens_samples : sample_counts
  ; p50_latency_ms : float option
  ; p95_latency_ms : float option
  ; sample_count : int  (** Turn rows in the window with a readable latency. *)
  ; metrics_read : metrics_read
  }

type t =
  { keepers : keeper_row list
  ; window_minutes : int
  ; generated_at : float
  }
