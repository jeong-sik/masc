module Muse_log = Runtime_muse_session_log

type measurement =
  { usage : Agent_core.Types.api_usage
  ; cache : Agent_core.Types.reported_cache_usage
  }

(* Agent Core's additive record requires integers. Keep the parallel report
   for every place that needs to distinguish omission from a measured zero. *)
let measurement ~driver raw =
  let counts = Runtime_acp_usage.normalize_usage driver raw in
  match counts.input, counts.output with
  | Some input_tokens, Some output_tokens ->
    let usage : Agent_core.Types.api_usage =
      { input_tokens
      ; output_tokens
      ; cache_read_input_tokens = Option.value counts.cache_read ~default:0
      ; cache_creation_input_tokens = Option.value counts.cache_write ~default:0
      ; cost_usd = None
      }
    in
    let cache : Agent_core.Types.reported_cache_usage =
      { cache_read_input_tokens = counts.cache_read
      ; cache_creation_input_tokens = counts.cache_write
      }
    in
    Some { usage; cache }
  | None, _ | Some _, None -> None
;;

(* What the host's counts cover, as the spend ledger reads them. A session's
   running total is a conversation counter: the turn spent its difference from
   the count the turn before it left, not the whole total again. *)
let usage_scope_of_driver driver =
  match (Runtime_acp_profile.profile_of_driver driver).usage_count_span with
  | Runtime_acp_driver.Counts_per_prompt -> Runtime_usage_scope.Turn_total
  | Runtime_acp_driver.Counts_per_session -> Runtime_usage_scope.Conversation_cumulative
;;

(* A host count as the spend ledger's report, or [None] without both
   primary counts. The stream's [usage_update] frames and the prompt result both
   report through here. The ledger keys a session's running total by its
   conversation and a prompt's total by its response, so if the two read one
   count under different spans the turn would be settled twice. *)
let client_usage_report
      ~driver
      ~official_turn
      ~response_id
      ~model
      ~conversation_id
      ~position
      (raw : Runtime_acp_usage.usage)
  =
  let usage_scope = usage_scope_of_driver driver in
  match measurement ~driver raw with
  | None -> None
  | Some { usage; _ }
    when usage_scope = Runtime_usage_scope.Conversation_cumulative
         && usage.input_tokens = 0 && usage.output_tokens = 0 -> None
  | Some { usage; cache } ->
    Some { Keeper_client_usage_report.official_turn
      ; response_id
      ; model
      ; conversation_id
      ; position
      ; usage_scope = usage_scope_of_driver driver
      ; count =
          Keeper_client_usage_report.Running_count
            (Keeper_client_usage_report.counts_of_usage usage ~reported:cache)
      ; vendor_total_tokens = raw.total_tokens
      }
;;

(* A Muse turn's token counts come from the host's session journal. The ledger
   and the response hold the sum of the model requests, the approval reviews
   and the observers' requests; this line is where the three can be told
   apart. An observer still running or linked without a journal adds nothing,
   and the line counts them. A journal that could not be read leaves the turn
   without counts, and the line says why. *)
let log_usage_source ~keeper_name ~turn_id (source : Runtime_acp_client.usage_source) =
  match source with
  | Runtime_acp_client.Usage_from_acp -> ()
  | Runtime_acp_client.Usage_from_muse_journal turn ->
    let main = turn.Muse_log.main
    and review = turn.Muse_log.review
    and observers = turn.Muse_log.observers in
    let observer_counts = observers.Muse_log.counts in
    Log.Keeper.info
      ~keeper_name
      "Muse turn usage turn_id=%s requests=%d input=%d cache_read=%d output=%d reasoning=%d \
       reviews=%d review_input=%d review_cache_read=%d review_output=%d review_reasoning=%d \
       observers=%d observers_running=%d observers_without_journal=%d observer_input=%d \
       observer_cache_read=%d observer_output=%d observer_reasoning=%d"
      turn_id
      turn.Muse_log.main_requests
      main.Muse_log.input_tokens
      main.Muse_log.cache_read_tokens
      main.Muse_log.output_tokens
      main.Muse_log.reasoning_tokens
      turn.Muse_log.reviews
      review.Muse_log.input_tokens
      review.Muse_log.cache_read_tokens
      review.Muse_log.output_tokens
      review.Muse_log.reasoning_tokens
      observers.Muse_log.finished
      observers.Muse_log.running
      observers.Muse_log.without_journal
      observer_counts.Muse_log.input_tokens
      observer_counts.Muse_log.cache_read_tokens
      observer_counts.Muse_log.output_tokens
      observer_counts.Muse_log.reasoning_tokens
  | Runtime_acp_client.Usage_unreadable err ->
    Log.Keeper.warn
      ~keeper_name
      "Muse turn usage unreadable turn_id=%s: %s"
      turn_id
      (Muse_log.error_to_string err)
;;

(* What the session holds after the turn, as the host counted it: ACP's
   [usage_update.used] ("tokens currently in context"), or for Muse the newest
   request's counted input plus output from its journal
   ({!Runtime_acp_driver.usage_channel}). The rollover rule, the ledger and the
   gauge all read this count. The turn's [inputTokens] is no size: it sums
   every model request of the turn (and, on Muse, reviews and observers), and
   ACP keeps per-turn token accounting an open question apart from the
   session's context (End-Turn Token Usage RFD, Draft). No count, no rollover. *)
let effective_context_used (u : Runtime_acp_usage.usage) =
  match u.context_used with
  | Some used when used > 0 -> Some used
  | Some _ | None -> None
;;

(* The gauge's reading of that count. The window stays the configured one:
   [usage_update.size] is the agent's model window, which can be larger than
   the limit the operator declared for this lane. *)
let held_context_of_usage (u : Runtime_acp_usage.usage) : Runtime_observation.request_context option =
  Option.map
    (fun used ->
       { Runtime_observation.input_tokens = used
       ; cache = None
       ; output_tokens = None
       ; provenance = Turn_input_provenance.Agent_held_context
       })
    (effective_context_used u)
;;

let stop_reason_of_acp_stop_reason : Runtime_acp_protocol.stop_reason -> Agent_core.Types.stop_reason = function
  | Runtime_acp_protocol.End_turn -> Agent_core.Types.EndTurn
  | Runtime_acp_protocol.Max_tokens -> Agent_core.Types.MaxTokens
  | Runtime_acp_protocol.Refusal -> Agent_core.Types.Refusal
  | Runtime_acp_protocol.Max_turn_requests -> Agent_core.Types.PauseTurn
  | Runtime_acp_protocol.Cancelled -> Agent_core.Types.PauseTurn
  | Runtime_acp_protocol.Other_stop_reason _ -> Agent_core.Types.PauseTurn
;;

let provider_turn_identity ~session_id ~turn_count =
  Printf.sprintf "acp:%s:%d" session_id turn_count
;;
