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

    A provider that refused payment (HTTP 402) without a reset gets the
    same small request while the existing account observation is live.
    A second 402 skips the turn and carries the new error, including any
    wait it states, to the ordinary failure handler. An answer clears the
    original observation and the turn proceeds immediately. A different
    failure does not confirm that the account still refuses payment.

    An answer to either check says the account serves, so a view stops
    showing what it refused before the request was sent
    ({!Runtime_quota_window.note_small_request_answered}).
    Neither check changes candidate order or sets a new deadline. *)

type outcome =
  | Answered  (** the provider answered the smallest request *)
  | Refused_without_reason of Agent_core.Error.t
      (** refused with no machine-readable reason, as {!refused_without_reason} reads it *)
  | Payment_refused of Agent_core.Error.t
      (** The small request received a typed HTTP 402 without a stated wait. *)
  | Wait_stated of Agent_core.Error.t
      (** A rate or quota response named a usable wait. The walk handles it. *)
  | Inconclusive of Agent_core.Error.t
      (** failed some other way (a timeout, a rate limit, a refused
          credential, an empty reply): it neither proves nor clears a note *)

val outcome_label : outcome -> string
(** ["answered"], ["refused_without_reason"], ["payment_refused"],
    ["provider_wait"] or ["inconclusive"], for the runtime manifest. *)

val refused_without_reason : Agent_core.Error.t -> bool
(** The provider refused the request body and the reply named nothing the
    classifier knows: [InvalidRequest] with [Unknown_invalid_request] (an
    HTTP 400 or 422). *)

val probe_request :
  Llm_provider.Provider_config.t ->
  Llm_provider.Provider_config.t * Llm_provider.Types.message list
(** The smallest request on [config]'s binding and credential: one user
    sentence, no system prompt, no tools, no tool choice, no output format or
    media, no turn cache key, cache retention or explicit cache creation
    and no earlier response to continue. The probe opts out of response
    storage even when the binding stores the real turn. The rest is the binding's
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
  result_time:(unit -> float) ->
  scope:Runtime_quota_window.scope ->
  candidate:Runtime_candidate_backpressure.candidate ->
  waiting_error:(release_at:float -> Agent_core.Error.t) ->
  probe:(unit -> outcome) ->
  send:(unit -> 'r) ->
  error_of:('r -> Agent_core.Error.t option) ->
  skipped:(Agent_core.Error.t -> 'r) ->
  'r
(** One attempt on [scope], as the module comment says. At most one [probe]
    runs before [send], even if the scope has both reasons for checking.
    [skipped e] takes a repeated refusal or a new provider-stated wait.
    [waiting_error] projects a deadline learned by another attempt during
    the probe. A rejected credential does not trigger a probe.
    After [send], a refusal that {!refused_without_reason} recognizes is
    recorded at [result_time ()] unless [Every_request_refused] already
    holds. [now ()] is the live clock for checking holds. *)
