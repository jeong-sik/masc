(** Host-owned evidence for one actual exact-output walk over a lane's slots,
    HTTP and CLI alike, one step per slot the walk passed or ended on
    (RFC exact-lane-walks-one-slot-list 3.3, 3.7).
    This is not worker wire, execution authority, or a Memory disposition. *)
type t

type visit = private { ordinal:int; candidate_id:string }
type response_family = Responses_codec | Other_codec
(** [Other_codec] combines every non-Responses HTTP codec. *)
type observed_status = Queued | In_progress | Completed | Failed | Incomplete | Cancelled
  | Other_digest of string
type lifecycle = Observed_status of observed_status | Ambiguous_envelope | Unreadable_json
type response_observation = private { visit:visit; call_id:string; family:response_family;
  http_status:int option; body_sha256:string option; lifecycle:lifecycle option }

val of_walk :
  callback_error_to_string:('record_error -> string) ->
  rejection_to_string:('rejection -> string) ->
  declared:Exact_lane_slots.t list ->
  excluded:string list ->
  ('accepted, 'rejection, 'record_error, 'wait_end) Exact_lane_slots.walk_result ->
  (t, string) result
(** The receipt of one {!Exact_lane_slots.walk}. [declared] is the lane's
    complete effective declaration in its order, not current configuration.
    [excluded] names the declared HTTP slots left out before the walk: for
    the Add-on host, targets without the requested image capability or
    ones left out for a size refusal on record
    (RFC-exact-request-skips-a-slot-that-refused-its-input 3.2); for the
    working-context Librarian, ones the request could not be written for.

    Each slot the walk passed is a step in the order it passed them: held,
    passed as full, or visited and failed. A walk that answered or stopped
    ends on the step of that slot. A walk stopped because the lane failed to
    record a visit or the move to a slot ends on a step for that slot, which
    was sent nothing; no step follows it. So a lane that keeps a receipt does
    not stop its walk in [on_failed]: the slot there was called, and that step
    would say it was not. An HTTP visit keeps its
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
    A guarded CLI reroute ends on its dispatched slot. Older readers do
    not recognize that step. Existing version 3 steps retain their meaning.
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

val rerouted : t -> bool
(** The walk stopped on a dispatched client that reported a model change. *)

val failure_evidence : t -> Keeper_exact_walk_failure.t
(** What the walk's steps say about the input, combined in step order: a
    held slot as its account's rest, an HTTP flow as its failed visits and
    rejected answers, a failed CLI slot as its observation. A slot passed as
    full, unfit, or stopped at without a visit says nothing about it.
    Diagnostic renderers never determine this evidence. *)

val input_answers : t -> Keeper_exact_walk_failure.input_answer list
(** Whether each slot of the walk refused the input itself, in step order. A
    slot that answered, or that was not asked, refused nothing. *)

val generation_dispatch : t -> Agent_core.Exact_output.generation_dispatch_fact
(** [Generation_dispatch_started] when the walk asked any slot: an HTTP
    step's flow sent a generation request, or the walk started an official
    client. A measurement request alone is not one. This is not provider
    acceptance or billing evidence. *)

val last_dispatched_slot : t -> string option
(** The last slot the walk asked, in the sense of {!generation_dispatch}, of
    either kind (RFC exact-lane-walks-one-slot-list 3.7). [None] when it
    asked none. *)
