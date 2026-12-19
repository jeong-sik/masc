(** Host-owned evidence for one actual exact-output walk over a lane's slots,
    HTTP and CLI alike, one step per slot the walk passed or ended on
    (RFC exact-lane-walks-one-slot-list 3.3, 3.7).
    This is not worker wire, execution authority, or a Memory disposition. *)
type t

(** The evidence of one AGENT_CORE flow: what it bound, sent, measured and
    observed. An HTTP step holds the flow of its one slot. *)
type http
type visit = private { ordinal:int; candidate_id:string }
type response_family = Responses_codec | Other_codec
(** [Other_codec] combines every non-Responses HTTP codec. *)
type observed_status = Queued | In_progress | Completed | Failed | Incomplete | Cancelled
  | Other_digest of string
type lifecycle = Observed_status of observed_status | Ambiguous_envelope | Unreadable_json
type response_observation = private { visit:visit; call_id:string; family:response_family;
  http_status:int option; body_sha256:string option; lifecycle:lifecycle option }

val http_success : ('accepted, 'rejection) Agent_core.Exact_output.validated_flow_success ->
  rejection_to_string:('rejection -> string) -> http
val http_failure :
  callback_error_to_string:('callback_error -> string) ->
  rejection_to_string:('rejection -> string) ->
  ('callback_error, 'rejection) Agent_core.Exact_output.validated_flow_error -> http
(** Capture real immutable flow, generation, measurement and semantic evidence.
    Diagnostic renderers never determine policy. *)

val http_failure_evidence : http -> Keeper_exact_walk_failure.t
(** What the flow's failed visits and rejected answers say about the input. *)
val http_generation_dispatch : http -> Agent_core.Exact_output.generation_dispatch_fact
(** HTTP generation only. Measurement and official-client dispatch remain
    separate observations, not provider acceptance/billing evidence. *)

val of_walk :
  callback_error_to_string:('record_error -> string) ->
  rejection_to_string:('rejection -> string) ->
  declared:Exact_lane_slots.t list ->
  excluded:string list ->
  ('accepted, 'rejection, 'record_error) Exact_lane_slots.walk_result ->
  (t, string) result
(** The receipt of one {!Exact_lane_slots.walk}. [declared] is the lane's
    complete effective declaration in its order, not current configuration.
    [excluded] names the declared HTTP slots left out before the walk: ones
    left out for a size refusal on record
    (RFC-exact-request-skips-a-slot-that-refused-its-input 3.2).

    Each slot the walk passed is a step in the order it passed them: held,
    passed as full, or visited and failed. A walk that answered or stopped
    ends on the step of that slot. A walk stopped because the lane failed to
    record a visit or the move to a slot ends on a step for that slot, which
    was sent nothing; no step follows it. An HTTP visit keeps its
    one-candidate flow evidence, same-attempt HTTP status, completed
    response-body digest and Responses lifecycle observations; missing
    observations stay missing and do not establish remote completion, and an
    unrecognized status is stored as a digest of its normalized wire value.
    The caller's original envelope separately binds physical ownership,
    request/schema and attempt. *)

val not_walked : declared:Exact_lane_slots.t list -> excluded:string list -> detail:string -> t
(** A call that walked no slot because masc lacked what a walk needs to run,
    such as the server execution context. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Strict version 3 receipt format produced by {!of_walk} and {!not_walked}.
    Receipts of an earlier version are refused. Closed normalized causes are
    classified again; unknown/missing/extra or internally inconsistent
    evidence refuses. Physical host receipt authority and original request
    binding belong to the caller. *)

val response_observations : t -> response_observation list
(** The response observations of every HTTP step, in step order, including
    attempts with no response. *)

type http_slot = { slot_id:string; target_fingerprint:string }
(** One HTTP slot as a walk bound it: its id and the
    [Exact_output.target_identity_fingerprint] of the target it named. *)

type http_slot_answer = Input_size_refused | Other_answer

val http_slot_answers : t -> (http_slot * http_slot_answer) list
(** What the provider behind each HTTP slot said to the generation request
    this walk sent it. [Input_size_refused] is a sent request the provider
    refused for its size, the observations
    {!Keeper_exact_walk_failure.of_api_observation} gives a named input
    refusal. [Other_answer] is any other sent request, answered or failed.
    A slot this walk sent nothing to is absent: excluded, held, passed as
    full, not reached, rejected locally, or failed before its dispatch. A
    walk lists a slot at most once
    (RFC-exact-request-skips-a-slot-that-refused-its-input 3.2). *)

val answered_slot : t -> string option
(** [Some slot] only for a walk that a slot answered and the host accepted;
    [None] for exhausted, stopped or unwalked calls. *)
