(** Keeper_status_bridge_blocker — Blocker class classification and
    runtime blocker surface construction.

    Extracted from [keeper_status_bridge.ml] during godfile decomposition.
    telemetry surface: blocker_class labels flow to dashboard gauges via
    [runtime_blocker_fields_json] in [keeper_status_bridge.ml].

    @since God file decomposition *)

open Keeper_types
open Keeper_types_profile

(* ── Runtime blocker surface ───────────────────────────────── *)

type runtime_blocker_class =
  | Blocked_by_heartbeat_failures
  | Blocked_by_turn_failures
  | Blocked_by_runtime_exhaustion
  | Blocked_by_provider_runtime_error
  | Blocked_by_effect_review
  | Blocked_by_turn_configuration_error
  | Blocked_by_unresolved_fiber
  | Blocked_by_exception
  | Blocked_by_operator_interrupt
  | Blocked_by_sandbox_lane
[@@deriving enumerate]

let runtime_blocker_class_to_string = function
  | Blocked_by_heartbeat_failures -> "heartbeat_failures"
  | Blocked_by_turn_failures -> "turn_failures"
  | Blocked_by_runtime_exhaustion -> "runtime_exhausted"
  | Blocked_by_provider_runtime_error -> "provider_runtime_error"
  | Blocked_by_effect_review -> Keeper_turn_disposition.effect_review_kind
  | Blocked_by_turn_configuration_error -> "turn_configuration_error"
  | Blocked_by_unresolved_fiber -> "fiber_unresolved"
  | Blocked_by_exception -> "exception"
  | Blocked_by_operator_interrupt -> "operator_interrupt"
  | Blocked_by_sandbox_lane -> "sandbox_lane_failed"
;;

type diagnostic =
  | Provider_signature of string
  | Effect_review of
      { reason : Keeper_terminal_reason.effect_review_reason
      ; code : string
      ; detail : string option
      }

(* [summary] and [headline] say one fault to two readers. [summary] quotes what
   the Keeper was doing: the newest failed turn's error, or the words of a tool,
   a provider, an endpoint or an exception. [headline] is for a reader who may
   not read the Keeper, so it is made of closed labels and counts alone. It has
   no [code] either: an error's code can copy a provider's text
   ([Keeper_terminal_reason.code_of_core_error]). Where the newest receipt
   decides whether the next attempt or a person ends the fault, the headline
   says neither; [attention] does.

   Forcing [summary] may perform a durable-store read: the turn-failure arm
   reads the newest execution receipt at render time, not at surface build
   time.  Consumers that only need the class or signature stay unforced. *)
type runtime_blocker_surface =
  { blocker_class : runtime_blocker_class
  ; headline : string
  ; summary : string Lazy.t
  ; diagnostic : diagnostic option
  }

let runtime_blocker_signature blocker =
  match blocker.diagnostic with
  | Some (Provider_signature signature) -> Some signature
  | Some (Effect_review { code; detail = Some detail; _ }) -> Some (code ^ ": " ^ detail)
  | Some (Effect_review { detail = None; _ }) | None -> None
;;

(* A review keeps its reason, a closed type the next action is read from. *)
let runtime_blocker_without_words blocker =
  { blocker with
    summary = Lazy.from_val blocker.headline
  ; diagnostic =
      (match blocker.diagnostic with
       | Some (Effect_review { reason; code = _; detail = _ }) ->
         let code = Keeper_terminal_reason.effect_review_reason_to_wire reason in
         Some (Effect_review { reason; code; detail = None })
       | Some (Provider_signature _) | None -> None)
  }
;;

let effect_review_blocker ~reason ~code ~detail ~runtime_id =
  let headline = Keeper_turn_disposition.effect_review_summary reason in
  { blocker_class = Blocked_by_effect_review
  ; headline
  ; summary = lazy (
      let from = Option.fold runtime_id ~none:"" ~some:(Printf.sprintf " Runtime %s.") in
      let suffix = Option.fold detail ~none:"" ~some:(fun text -> " " ^ text) in
      headline ^ from ^ suffix)
  ; diagnostic = Some (Effect_review { reason; code; detail })
  }
;;

let turn_failures_headline ~count =
  Printf.sprintf "Keeper turn failed %d consecutive cycle(s)" count
;;

(* The streak is a count and survives a restart without its cause (the
   registry is rebuilt from [Keeper_turn_failure_streak_store], which stores
   only the number). The execution receipt of the failed turn is durable and
   already names the cause, so the summary reads it instead of telling the
   operator to go and find it. The window this fills runs from boot until
   the next successful turn resets the streak.

   The cause rides whole, not previewed: this summary is the only carrier of
   the cause for every reader of the runtime-trust timeline and the blocker
   fields -- the goal timeline, the keeper detail pane, the dashboard -- and
   a byte cap cut it here for all of them at once, mid-token, with no way
   back. Measured on the live receipts (2026-11-10, 14,578 error messages)
   47% ran past the old 220-byte preview and a third carried a JSON error
   body whose truncation left it unreadable and unparseable. A reader that
   wants one short line previews at its own edge (the operator digest does).
   The upper bound is the receipt writer's own: the largest message in that
   sample was 3.3 kB. The candidate clause below adds one line per candidate
   the walk called, so a lane of N candidates can add up to N - 1 more of
   those; the candidate the turn ended on is named by its failure kind only,
   because the cause already carries its message.

   Only a newest receipt the failure path wrote is presented as the cause:
   [`Error], and [`Cancelled], which the same path writes for a provider
   wall-clock timeout and for required input
   ([Keeper_agent_error.receipt_outcome_kind_of_core_error]) and which
   advances the streak like any other failure. A cycle that crashed before
   writing a receipt, or a later [`Ok]/[`Skipped] receipt that did not reset
   the streak, would otherwise put a stale or unrelated cause next to this
   count. *)
(* The cause above is the error the walk ended on. A walk that tried
   several candidates, or left some uncalled because each was inside a time
   its provider stated (RFC-provider-path-rest 6.1, K5), had more to say:
   with the cause alone the streak read as the lane stopping at one failure
   while it had nowhere left to go (#57730). The same receipt row names the
   candidates the walk called and the ones it left waiting, so the sentence
   ends with them, in walk order. A candidate the walk never reached because
   it stopped for another reason (a refusal that does not move on, an effect
   fence) is in neither list, and the clause's lead says which two it holds.

   The candidate the turn ended on is matched by its position in the walk
   ([runtime_id] and [attempt] together; one id may sit at two positions),
   and named by its failure kind, since the cause already gives its
   message. *)
let walk_candidates_clause (lane : Keeper_execution_receipt.runtime_lane_observation) =
  match lane with
  | Keeper_execution_receipt.Runtime_lane_not_observed _ -> None
  | Keeper_execution_receipt.Runtime_lane_unreadable { field; turn = _ } ->
    Some (Printf.sprintf "the receipt's candidate walk is unreadable (%s)" field)
  | Keeper_execution_receipt.Runtime_lane_observed { evidence; turn = _ } ->
    let ended_on, held, checked_waits =
      match evidence.terminal with
      | Keeper_runtime_walk_evidence.Terminal_not_observed -> None, [], []
      | Keeper_runtime_walk_evidence.Candidate_terminal
          { runtime_id; attempt; held; checked_waits; failure = _ } ->
        Some (runtime_id, attempt), held, checked_waits
    in
    let called =
      List.map
        (fun (tried : Keeper_runtime_walk_evidence.failure) ->
           match ended_on with
           | Some (runtime_id, attempt)
             when String.equal runtime_id tried.runtime_id && Int.equal attempt tried.attempt ->
             Printf.sprintf
               "%s ended the turn (%s)"
               tried.runtime_id
               (Keeper_request_failure.Failure_kind.to_wire
                  (Keeper_request_failure.failure_kind tried.failure))
           | Some _ | None ->
             Printf.sprintf
               "%s failed: %s"
               tried.runtime_id
               (Keeper_request_failure.summary tried.failure))
        evidence.failures
    in
    let waiting how (wait : Keeper_runtime_walk_evidence.held) =
      Printf.sprintf "%s %s: its provider stated it waits until %s"
        wait.runtime_id how (Runtime_candidate_standing.provider_hold_until_text wait.until)
    in
    (match called @ List.map (waiting "checked") checked_waits @ List.map (waiting "not called") held with
     | [] -> None
     | clauses ->
       Some ("candidates the walk called or left waiting: " ^ String.concat "; " clauses))
;;

let turn_failures_summary ~count (latest_receipt : Keeper_execution_receipt.latest_receipt_reading)
  =
  let streak = turn_failures_headline ~count in
  let named_cause ~ended (receipt : Keeper_execution_receipt.latest_receipt_summary) =
    Printf.sprintf
      "%s; %s %s with %s%s%s"
      streak
      ended
      receipt.latest_ended_at
      receipt.latest_terminal_reason_code
      (match receipt.latest_error_message with
       | Some message -> ": " ^ message
       | None -> " (the receipt has no error.message)")
      (match walk_candidates_clause receipt.latest_runtime_lane with
       | Some clause -> "; " ^ clause
       | None -> "")
  in
  match latest_receipt with
  | Keeper_execution_receipt.Latest_receipt
      ({ Keeper_execution_receipt.latest_outcome = `Error; _ } as receipt) ->
    named_cause ~ended:"last failed turn ended" receipt
  | Keeper_execution_receipt.Latest_receipt
      ({ Keeper_execution_receipt.latest_outcome = `Cancelled; _ } as receipt) ->
    named_cause ~ended:"last turn was cancelled; it ended" receipt
  | Keeper_execution_receipt.Latest_receipt
      { Keeper_execution_receipt.latest_outcome = (`Ok | `Skipped) as outcome
      ; latest_terminal_reason_code
      ; latest_ended_at
      ; latest_error_message = _
      ; latest_runtime_lane = _
      } ->
    Printf.sprintf
      "%s; the newest execution receipt (%s %s, ended %s) is not a failed turn, so no \
       receipt names this failure's cause"
      streak
      (Keeper_execution_receipt.outcome_kind_to_string outcome)
      latest_terminal_reason_code
      latest_ended_at
  | Keeper_execution_receipt.No_receipt ->
    Printf.sprintf "%s; no execution receipt names the cause" streak
  | Keeper_execution_receipt.Latest_receipt_undecodable { field } ->
    Printf.sprintf
      "%s; the newest execution receipt has no readable %s, so no cause is shown"
      streak
      field
  | Keeper_execution_receipt.Receipt_store_unreadable err ->
    Printf.sprintf
      "%s; execution receipts could not be read (%s)"
      streak
      (Dated_jsonl.read_error_to_string err)
;;

(* The one sentence the p-d8153cc02a535b82b6b1e3b5bca9add4 operator could
   have acted on, plus the fact the empty-turn decision added
   (c-ff6ec9f3168e1c677318c91bc0795c3b): the fence means this failure never
   rotates to a fallback, so retrying means messaging the keeper again. The
   machine wire stays on the row as the signature and in the receipt, so log
   searches keep what they key on. *)
let empty_turn_sentence runtime_id =
  Printf.sprintf
    "Model runtime %s returned an empty assistant turn, so this attempt made no progress; message the keeper again to retry. This runtime does not switch to another runtime automatically."
    runtime_id
;;

let runtime_blocker_surface_of_failure_reason
      ~(latest_receipt : unit -> Keeper_execution_receipt.latest_receipt_reading)
      (reason : Keeper_registry.failure_reason)
  =
  match reason with
  | Keeper_registry.Turn_consecutive_failures count ->
    Some
      { blocker_class = Blocked_by_turn_failures
      ; headline = turn_failures_headline ~count
      ; summary = lazy (turn_failures_summary ~count (latest_receipt ()))
      ; diagnostic = None
      }
  (* The registry wraps runtime exhaustion in [Provider_runtime_error] with the
     typed reason alongside it ([keeper_unified_turn_types.ml:100-112]). Reading
     the code and dropping the reason is what made the status bridge's
     [runtime_exhausted] arm unreachable: every exhaustion arrived labelled
     "provider_runtime_error" (#30447). *)
  | Keeper_registry.Provider_runtime_error { reason = Some reason; code; detail; _ } ->
    Some
      { blocker_class = Blocked_by_runtime_exhaustion
      ; headline = "Runtime attempts exhausted; inspect the attempt chain before retry."
      ; summary = lazy (
          Printf.sprintf
            "Runtime attempts exhausted (%s): %s; inspect the attempt chain before retry."
            code
            detail)
      ; diagnostic = None
      }
  | Keeper_registry.Provider_runtime_error
      { code; detail; agent_core_timeout = None
      ; fenced_empty_turn_runtime = Some runtime_id; _ } ->
    (* Marked at write time ([keeper_unified_turn_types]): the typed empty
       assistant turn behind this fence. The timeout guard stays explicit:
       a timeout tells the operator to retry with provider cooldown, and
       that reading must not lose to this display arm, so a record carrying
       both falls through to the timeout-first arm below. [runtime_blocker_signature]
       carries the machine wire the summary replaced, so log searches keep
       their key. *)
    Some
      { blocker_class = Blocked_by_provider_runtime_error
      ; headline =
          "Model runtime returned an empty assistant turn, so this attempt made no \
           progress; message the keeper again to retry."
      ; summary = lazy (empty_turn_sentence runtime_id)
      ; diagnostic = Some (Provider_signature (code ^ ": " ^ detail))
      }
  | Keeper_registry.Provider_runtime_error { code; detail; agent_core_timeout; runtime_id; _ } ->
    (* The runtime is the candidate whose error ended the turn, recorded at
       write time; a record written without one names none. *)
    let from_runtime =
      match runtime_id with
      | Some runtime_id -> " from " ^ runtime_id
      | None -> ""
    in
    (match
       Keeper_provider_runtime_boundary.classify_provider_runtime_error_record
         ?agent_core_timeout
         ~code
         ()
     with
     | Keeper_provider_runtime_boundary.Provider_timeout { source; phase } ->
       let source_label =
         match source with
         | Agent_core_api -> "API"
         | Agent_core_provider -> "Provider"
       in
       let phase_suffix =
         match phase with
         | None -> ""
         | Some phase ->
           " during " ^ Llm_provider.Http_error.timeout_phase_to_label phase
       in
       Some
         { blocker_class = Blocked_by_provider_runtime_error
         ; headline =
             Printf.sprintf
               "%s timeout%s; keeper can soft-fail and retry with provider cooldown."
               source_label
               phase_suffix
         ; summary = lazy (
             Printf.sprintf
               "%s timeout%s%s (%s): %s; keeper can soft-fail and retry with provider cooldown."
               source_label
               phase_suffix
               from_runtime
               code
               detail)
         ; diagnostic = None
         }
     | Keeper_provider_runtime_boundary.No_timeout_observed ->
       (* The record already says what happened: [code] is the typed wire
          ([provider_error_wire:...], [provider_error_rate_limited],
          ...) and [detail] is the provider boundary's own sentence, which for
          a lane failure also says where the input went next. The summary
          used to call this a catch-all and tell the operator to go and find
          a typed cause, which was wrong whenever the code was typed. *)
       Some
         { blocker_class = Blocked_by_provider_runtime_error
         ; headline = "Provider runtime error"
         ; summary =
             lazy
               (Printf.sprintf "Provider runtime error%s (%s): %s" from_runtime code
                  detail)
         ; diagnostic = None
         })
  | Keeper_registry.Turn_effect_review { reason; code; detail; runtime_id } ->
    Some (effect_review_blocker ~reason ~code ~detail:(Some detail) ~runtime_id)
  | Keeper_registry.Turn_configuration_error { code; field; detail } ->
    Some
      { blocker_class = Blocked_by_turn_configuration_error
      ; headline =
          "Keeper configuration error; operator configuration change is required."
      ; summary = lazy (
          Printf.sprintf
            "Keeper configuration error (%s%s): %s; operator configuration change is required."
            code
            (Option.fold field ~none:"" ~some:(Printf.sprintf " field=%s"))
            detail)
      ; diagnostic = None
      }
  | Keeper_registry.Fiber_unresolved _ ->
    let headline =
      "Keeper fiber did not resolve a terminal outcome; supervisor cleanup is required."
    in
    Some
      { blocker_class = Blocked_by_unresolved_fiber
      ; headline
      ; summary = Lazy.from_val headline
      ; diagnostic = None
      }
  | Keeper_registry.Exception detail ->
    Some
      { blocker_class = Blocked_by_exception
      ; headline = "Keeper runtime exception; inspect the Keeper before retrying."
      ; summary = lazy (Printf.sprintf "Keeper runtime exception: %s" detail)
      ; diagnostic = None
      }
  | Keeper_registry.Operator_interrupt ->
    let headline = "Current turn was cancelled by explicit operator request." in
    Some
      { blocker_class = Blocked_by_operator_interrupt
      ; headline
      ; summary = Lazy.from_val headline
      ; diagnostic = None
      }
;;

let runtime_blocker_surface_of_heartbeat_failure
      (failure : Keeper_registry.heartbeat_failure)
  =
  let headline =
    Printf.sprintf
      "Heartbeat failed %d consecutive cycle(s); supervisor recovery is required."
      failure.consecutive
  in
  { blocker_class = Blocked_by_heartbeat_failures
  ; headline
  ; summary = Lazy.from_val headline
  ; diagnostic = None
  }
;;

(* ── What a Keeper surface says about a fault ──────────────── *)

type attention =
  | Attention_clear
  | Attention_retrying
  | Attention_blocked of { headline : string; summary : string Lazy.t }

let attention_without_words = function
  | (Attention_clear | Attention_retrying) as attention -> attention
  | Attention_blocked { headline; summary = _ } ->
    Attention_blocked { headline; summary = Lazy.from_val headline }
;;

type fault_owner =
  | Owner_nobody
  | Owner_next_attempt
  | Owner_person

(* Who ends a blocker. A person who interrupted a turn stopped it on purpose,
   so nothing is wrong. A stalled stream, a refused credit or a run of failed
   turns ends one attempt, and the Keeper's next wake tries again. The other
   classes stay until a person acts: a spent runtime, a broken configuration,
   a fiber or exception the runtime could not settle, a heartbeat the
   supervisor must restart, an execution lane whose endpoint stopped
   answering. *)
let owner_of_class = function
  | Blocked_by_operator_interrupt -> Owner_nobody
  | Blocked_by_turn_failures
  | Blocked_by_provider_runtime_error -> Owner_next_attempt
  | Blocked_by_effect_review
  | Blocked_by_heartbeat_failures
  | Blocked_by_runtime_exhaustion
  | Blocked_by_turn_configuration_error
  | Blocked_by_unresolved_fiber
  | Blocked_by_sandbox_lane
  | Blocked_by_exception -> Owner_person
;;

(* A spent runtime reaches the registry as a typed exhaustion only on the
   typed-error path. A turn that stopped with every attempt spent records an
   untyped provider error, while its receipt names the exhaustion on both
   paths. *)
let reason_spends_the_runtime = function
  | Keeper_execution_receipt.Reason_runtime_exhausted -> true
  | Keeper_execution_receipt.Reason_healthy
  | Keeper_execution_receipt.Reason_config_invalid
  | Keeper_execution_receipt.Reason_authorization_refused
  | Keeper_execution_receipt.Reason_degraded_retry
  | Keeper_execution_receipt.Reason_runtime_fallback
  | Keeper_execution_receipt.Reason_transient_runtime_retry
  | Keeper_execution_receipt.Reason_provider_runtime_error
  | Keeper_execution_receipt.Reason_internal_error
  | Keeper_execution_receipt.Reason_input_required
  | Keeper_execution_receipt.Reason_cancelled
  | Keeper_execution_receipt.Reason_phase_skipped
  | Keeper_execution_receipt.Reason_transcript_corruption
  | Keeper_execution_receipt.Reason_official_client_session_refused
  | Keeper_execution_receipt.Reason_provider_attempt_effect_fenced
  | Keeper_execution_receipt.Reason_tool_correction_lost
  | Keeper_execution_receipt.Reason_accept_rejected
  | Keeper_execution_receipt.Reason_terminal_effect_failed
  | Keeper_execution_receipt.Reason_unmapped_runtime_state -> false
;;

(* The newest receipt keeps a fault red that its class alone would leave to
   the next attempt: a disposition only a person resolves, or a spent
   runtime. *)
let receipt_waits_on_person = function
  | None -> false
  | Some (kind, reason) ->
    Keeper_execution_receipt.needs_operator_broadcast kind
    || reason_spends_the_runtime reason
;;

(* A fault the next attempt clears says [retrying] only while the Keeper
   wakes on its own. A paused Keeper, or one whose keepalive is off, already
   says so on its row; the fault waits for the wake a person gives it. *)
let attention_of_blocker ~disposition ~wakes_on_its_own blocker =
  match blocker with
  | None -> Attention_clear
  | Some { blocker_class; headline; summary; diagnostic = _ } ->
    (match owner_of_class blocker_class with
     | Owner_nobody -> Attention_clear
     | Owner_person -> Attention_blocked { headline; summary }
     | Owner_next_attempt ->
       if receipt_waits_on_person disposition
       then Attention_blocked { headline; summary }
       else if wakes_on_its_own
       then Attention_retrying
       else Attention_clear)
;;

let attention_to_yojson = function
  | Attention_clear -> `Assoc [ "state", `String "clear" ]
  | Attention_retrying -> `Assoc [ "state", `String "retrying" ]
  | Attention_blocked { headline = _; summary } ->
    `Assoc [ "state", `String "blocked"; "summary", `String (Lazy.force summary) ]
;;

(* The lane is not a registry failure: the Keeper's turns keep completing while
   every Execute fails, so no turn or heartbeat reason is ever written for it.
   The summary carries the endpoint's own failure text whole, as the cause
   readers of the blocker fields otherwise have to go and find. *)
let runtime_blocker_surface_of_lane_failure ~endpoint ~detail =
  { blocker_class = Blocked_by_sandbox_lane
  ; headline =
      "The execution lane did not deliver the last request; Execute fails until its \
       endpoint answers. Inspect the endpoint."
  ; summary =
      Lazy.from_val
        (Printf.sprintf
           "Execution lane %s did not deliver the last request (%s); Execute fails \
            until the endpoint answers. Inspect the endpoint."
           endpoint
           detail)
  ; diagnostic = None
  }
;;
