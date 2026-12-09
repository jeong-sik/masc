(** The smallest request MASC sends to tell a refused request from a scope
    that refuses every request (RFC
    quotas-says-who-works-what-is-usable-and-when-limits-free §4 Q1, (라)).

    Anthropic answers every request with HTTP 400 [invalid_request_error] and
    no [error_code] once a spend limit its user set is reached. A malformed
    request gets the same status and type, and only the message tells them
    apart. MASC does not read provider prose, so it reads the relation of two
    requests instead.

    - A Keeper attempt whose request is refused without a reason notes the
      scope [Refused_without_reason] and returns its error. It sends nothing
      more, so the walk moves on at once.
    - The next attempt on a noted scope sends the smallest request first. An
      answer clears the note and the attempt sends its own request. A refusal
      without a reason makes the note [Every_request_refused] and the attempt
      does not send its own. Any other failure decides nothing, and the
      attempt sends its own.

    No clock, cap or count decides this; the provider's answers do. *)

type outcome =
  | Answered  (** the provider answered the smallest request *)
  | Refused_without_reason of Agent_core.Error.t
      (** refused with no machine-readable reason, as {!refused_without_reason} reads it *)
  | Inconclusive of Agent_core.Error.t
      (** failed some other way (a timeout, a rate limit, a refused
          credential, an empty reply): it neither proves nor clears a note *)

val outcome_label : outcome -> string
(** ["answered"], ["refused_without_reason"] or ["inconclusive"], for the
    runtime manifest. *)

val refused_without_reason : Agent_core.Error.t -> bool
(** The provider refused the request body and the reply named nothing the
    classifier knows: [InvalidRequest] with [Unknown_invalid_request] (an
    HTTP 400 or 422). *)

val probe_request :
  Llm_provider.Provider_config.t ->
  Llm_provider.Provider_config.t * Llm_provider.Types.message list
(** The smallest request on [config]'s binding and credential: one user
    sentence, no system prompt, no tools, no tool choice, no output format or
    media, and no earlier response to continue. The rest is the binding's
    provider config as given: its output bound stays, and the turn's own
    thinking control is not applied. *)

val outcome_of_result :
  provider:string ->
  (Agent_core.Types.api_response, Llm_provider.Http_client.http_error) result ->
  outcome

val probe :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  provider:string ->
  Llm_provider.Provider_config.t ->
  outcome
(** Sends {!probe_request} through {!Keeper_provider_subcall.complete}, under
    the same resolved deadline as every Keeper sub-call. Without the process
    clock ({!Eio_context.get_clock}) nothing is sent and the outcome is
    [Inconclusive]. *)

val around_attempt :
  now:(unit -> float) ->
  scope:Runtime_quota_window.scope ->
  probe:(unit -> outcome) ->
  send:(unit -> 'r) ->
  error_of:('r -> Agent_core.Error.t option) ->
  skipped:(Agent_core.Error.t -> 'r) ->
  'r
(** One attempt on [scope], as the module comment says. [probe] runs only
    before [send] and only on a scope noted [Refused_without_reason] or
    [Every_request_refused]; [skipped e] is returned in place of [send] when
    the smallest request is refused without a reason. After [send], an error
    {!refused_without_reason} reads notes [Refused_without_reason] at
    [now ()], unless the scope is noted [Every_request_refused], which it
    keeps. *)
