(* See the [.mli]. *)

type outcome =
  | Answered
  | Refused_without_reason of Agent_core.Error.t
  | Payment_refused of Agent_core.Error.t
  | Inconclusive of Agent_core.Error.t

let outcome_label = function
  | Answered -> "answered"
  | Refused_without_reason (_ : Agent_core.Error.t) -> "refused_without_reason"
  | Payment_refused (_ : Agent_core.Error.t) -> "payment_refused"
  | Inconclusive (_ : Agent_core.Error.t) -> "inconclusive"

let refused_without_reason = function
  | Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest { reason; _ }) ->
    (match reason with
     | Llm_provider.Retry.Unknown_invalid_request -> true
     | Llm_provider.Retry.Json_parse_error
     | Llm_provider.Retry.Attempt_rejected
     | Llm_provider.Retry.Request_body_refused_by_provider _
     | Llm_provider.Retry.Refusal_body_not_received
     | Llm_provider.Retry.Unclassified_status _ -> false)
  | Agent_core.Error.Api
      ( Llm_provider.Retry.RateLimited _
      | Llm_provider.Retry.Overloaded _
      | Llm_provider.Retry.ServerError _
      | Llm_provider.Retry.AuthError _
      | Llm_provider.Retry.AuthorizationError _
      | Llm_provider.Retry.PaymentRequired _
      | Llm_provider.Retry.NotFound _
      | Llm_provider.Retry.ContextOverflow _
      | Llm_provider.Retry.InputCapacity _
      | Llm_provider.Retry.NetworkError _
      | Llm_provider.Retry.Connect_failed _
      | Llm_provider.Retry.Timeout _ )
  | Agent_core.Error.Provider _ | Agent_core.Error.Agent _ | Agent_core.Error.Mcp _
  | Agent_core.Error.Config _ | Agent_core.Error.Serialization _ | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _ | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> false

let probe_sentence = "Reply with OK."

let probe_request (config : Llm_provider.Provider_config.t) =
  (* The binding's provider config as it is: its output bound and reasoning
     effort stay, and the turn's own thinking control (applied later, by the
     Agent_core run) is not. A smaller bound can be refused next to a thinking
     setting, which would read as a refusal without a reason and hold a scope
     that answers. A turn refused for its own thinking setting is a fault of
     the request, and the smallest request answering says exactly that. A
     one-sentence answer ends long before the bound. *)
  ( { config with
      system_prompt = None
    ; system_prompt_cache_prefix = None
    ; explicit_context_cache_ttl_s = None
    ; cache_session_key = None
    ; tool_choice = None
    ; response_format = Llm_provider.Types.Off
    ; output_media = None
    ; previous_response_id = None
    }
  , [ { Llm_provider.Types.origin = Llm_provider.Types.Conversation
      ; role = Llm_provider.Types.User
      ; content = [ Llm_provider.Types.Text probe_sentence ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ] )

let outcome_of_result ~provider = function
  | Ok (_ : Agent_core.Types.api_response) -> Answered
  | Error http_error ->
    let error =
      Agent_core.Provider_failure_attribution.core_error_of_http_error ~provider http_error
    in
    (match Keeper_runtime_failure_route.hard_quota_source error with
     | Some Keeper_runtime_failure_route.Payment_refused -> Payment_refused error
     | Some Keeper_runtime_failure_route.Provider_quota_refused | None ->
       if refused_without_reason error then Refused_without_reason error else Inconclusive error)

let probe ~sw ~net ~provider config =
  match Eio_context.get_clock () with
  | Error reason -> Inconclusive (Agent_core.Error.Internal reason)
  | Ok clock ->
    let config, messages = probe_request config in
    outcome_of_result ~provider
      (Keeper_provider_subcall.complete ~sw ~net ~clock ~config ~messages ())

(* An answer to the smallest request is an answer on the scope, the same
   observation a turn's answer leaves. *)
let answered ~scope =
  Runtime_candidate_standing.observe ~candidate:None ~quota_scope:(Some scope)
    (Runtime_candidate_standing.Answered { started_at = None })

let note_after_send ~now ~scope ~error_of result =
  (match error_of result with
   | Some error when refused_without_reason error ->
     Runtime_credential_refusal.note_refused ~scope ~at:(now ())
       Runtime_credential_refusal.Refused_without_reason
   | Some (_ : Agent_core.Error.t) | None -> ());
  result

let around_attempt ~now ~scope ~probe ~send ~error_of ~skipped =
  let send_and_note () = note_after_send ~now ~scope ~error_of (send ()) in
  match Runtime_credential_refusal.refused ~scope with
  | Some (Runtime_credential_refusal.Credential_rejected, _) -> send_and_note ()
  | (Some ((Runtime_credential_refusal.Refused_without_reason
           | Runtime_credential_refusal.Every_request_refused), _) | None) as refusal ->
    let payment = Runtime_quota_window.observed_payment ~scope ~now:(now ()) in
    if Option.is_none refusal && Option.is_none payment then send_and_note ()
    else
      (* Both facts can refer to the same scope. Send one small request and
         suppress the turn only if that request repeats a known refusal. *)
      match probe () with
      | Answered ->
        (match payment with
         | None -> answered ~scope
         | Some observation ->
           Runtime_quota_window.payment_answered observation;
           if Option.is_some refusal then Runtime_credential_refusal.note_answered ~scope);
        send_and_note ()
      | Payment_refused error when Option.is_some payment -> skipped error
      | Refused_without_reason error when Option.is_some refusal ->
        Runtime_credential_refusal.note_refused ~scope ~at:(now ())
          Runtime_credential_refusal.Every_request_refused;
        skipped error
      | Payment_refused _ | Refused_without_reason _ | Inconclusive _ -> send_and_note ()
