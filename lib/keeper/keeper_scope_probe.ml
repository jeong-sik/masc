(* See the [.mli]. *)

type outcome =
  | Answered
  | Refused_without_reason of Agent_core.Error.t
  | Inconclusive of Agent_core.Error.t

let outcome_label = function
  | Answered -> "answered"
  | Refused_without_reason (_ : Agent_core.Error.t) -> "refused_without_reason"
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
    if refused_without_reason error then Refused_without_reason error else Inconclusive error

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
  | Some
      ( ( Runtime_credential_refusal.Refused_without_reason
        | Runtime_credential_refusal.Every_request_refused )
      , (_ : float) ) ->
    (match probe () with
     | Answered ->
       answered ~scope;
       send_and_note ()
     | Refused_without_reason error ->
       Runtime_credential_refusal.note_refused ~scope ~at:(now ())
         Runtime_credential_refusal.Every_request_refused;
       skipped error
     | Inconclusive (_ : Agent_core.Error.t) -> send_and_note ())
  | Some (Runtime_credential_refusal.Credential_rejected, (_ : float)) | None -> send_and_note ()
