(** What one cost window says about each Keeper's turns: the cost, tokens,
    cache and latency summed over the metrics rows that fall inside the
    window. [GET /api/v1/dashboard/keeper-costs] writes its JSON from this
    value with {!to_json}, so the REST document and any other reader answer
    one state the same way.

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

type reconciliation =
  { keeper_attributed_usd : float
  ; cost_reported_turns : int
        (** Turns that reported a cost above zero. *)
  ; subscription_zero_cost_turns : int
        (** Turns that reported [null] or $0. *)
  ; unread_cost_turns : int
  ; total_turns : int
  }
(** The window's totals over every listed Keeper. Non-Keeper system calls
    (verifier, librarian, harness, compaction) are not in them; they are in
    [GET /api/v1/models/metrics]. *)

type t =
  { keepers : keeper_row list
  ; window_minutes : int
  ; generated_at : float
  ; reconciliation : reconciliation
  }

val to_json : t -> Yojson.Safe.t
(** The REST document of [GET /api/v1/dashboard/keeper-costs]. *)
