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

type reconciliation =
  { keeper_attributed_usd : float
  ; cost_reported_turns : int
  ; subscription_zero_cost_turns : int
  ; unread_cost_turns : int
  ; total_turns : int
  }

type t =
  { keepers : keeper_row list
  ; window_minutes : int
  ; generated_at : float
  ; reconciliation : reconciliation
  }

let sample_counts_fields prefix (counts : sample_counts) =
  [ prefix ^ "_reported_samples", `Int counts.reported
  ; prefix ^ "_unreported_samples", `Int counts.unreported
  ; prefix ^ "_unread_samples", `Int counts.unread
  ]

let metrics_read_json = function
  | Failed { reason } ->
      `Assoc [ "state", `String "failed"; "reason", `String reason ]
  | Read { malformed_rows; unread_turn_rows } ->
      `Assoc
        [ "state", `String "read"
        ; "malformed_rows", `Int malformed_rows
        ; "unread_turn_rows", `Int unread_turn_rows
        ]

let keeper_row_json (row : keeper_row) =
  `Assoc
    ([ "keeper_name", `String row.keeper_name
     ; "total_cost_usd", Json_util.float_opt_to_json row.total_cost_usd
     ]
     @ sample_counts_fields "cost" row.cost_samples
     @ [ "total_input_tokens", Json_util.int_opt_to_json row.total_input_tokens
       ; "total_output_tokens", Json_util.int_opt_to_json row.total_output_tokens
       ; "total_tokens", Json_util.int_opt_to_json row.total_tokens
       ; "cache_read_tokens", Json_util.int_opt_to_json row.cache_read_tokens
       ; "cache_creation_tokens", Json_util.int_opt_to_json row.cache_creation_tokens
       ; "cache_hit_pct", Json_util.float_opt_to_json row.cache_hit_pct
       ]
     @ sample_counts_fields "tokens" row.tokens_samples
     @ [ "p50_latency_ms", Json_util.float_opt_to_json row.p50_latency_ms
       ; "p95_latency_ms", Json_util.float_opt_to_json row.p95_latency_ms
       ; "sample_count", `Int row.sample_count
       ; "metrics_read", metrics_read_json row.metrics_read
       ])

let reconciliation_note (r : reconciliation) =
  let unread_suffix =
    if r.unread_cost_turns > 0
    then Printf.sprintf "; %d turn(s) had unreadable cost fields" r.unread_cost_turns
    else ""
  in
  if r.subscription_zero_cost_turns > 0
  then
    Printf.sprintf
      "Per-keeper metrics attribute $%.2f across %d metered turn(s); %d of %d turn(s) had null/$0 subscription cost%s, and non-keeper system calls (verifier, librarian, harness, compaction) are reported only in /api/v1/models/metrics."
      r.keeper_attributed_usd
      r.cost_reported_turns
      r.subscription_zero_cost_turns
      r.total_turns
      unread_suffix
  else
    Printf.sprintf
      "Per-keeper metrics attribute $%.2f across %d metered turn(s)%s; non-keeper system calls (verifier, librarian, harness, compaction) are reported only in /api/v1/models/metrics."
      r.keeper_attributed_usd
      r.cost_reported_turns
      unread_suffix

let to_json (t : t) : Yojson.Safe.t =
  let r = t.reconciliation in
  `Assoc
    [ "keepers", `List (List.map keeper_row_json t.keepers)
    ; "window_minutes", `Int t.window_minutes
    ; "generated_at", `Float t.generated_at
    ; ( "reconciliation"
      , `Assoc
          [ "keeper_attributed_usd", `Float r.keeper_attributed_usd
          ; "cost_reported_turns", `Int r.cost_reported_turns
          ; "subscription_zero_cost_turns", `Int r.subscription_zero_cost_turns
          ; "unread_cost_turns", `Int r.unread_cost_turns
          ; "total_turns", `Int r.total_turns
          ; "note", `String (reconciliation_note r)
          ] )
    ]
