(** System One adapter for Board Attention Candidate judgment.
    Evaluates relevance as a choice, with confidence only for decision servers. *)

type assessment =
  | Decided of Keeper_board_attention_judgment.t
  | Needs_review of string
(** An explicit uncertainty answer requests the full judgment lane. *)

type judged =
  { assessment : assessment
  ; confidence : float option
      (** A server reports confidence in [0,1]. A model order
          has no numeric confidence. Both can request review. *)
  }

type receipt
(** One for the whole successful request, even when only some of the
    individual answers from a decision server decode. *)

val provenance : receipt -> Keeper_board_attention_candidate.system_one_provenance
val receipt_fields : receipt -> (string * Yojson.Safe.t) list
(** Selected route, requested model, confirmed model or null, request
    digest and earlier destinations in visit order. *)

type answer_error
val answer_error_to_string : answer_error -> string
(** Fixed classes. They cannot include a label supplied by a decision server. *)

type failure
val before_request : System_one_config.unavailable_reason -> failure
val failure_detail : failure -> string
val failure_fields : failure -> (string * Yojson.Safe.t) list
(** A failure before sending has no attempts. A route that produced no
    answer carries visits. An invalid choice retains the answering receipt. *)

type review_reason = Low_confidence | Comment_relevance
type settlement = Settle | Review of review_reason

val settlement :
  floor:float ->
  confidence:float option ->
  signal:Board_dispatch.board_signal ->
  Keeper_board_attention_judgment.t ->
  settlement
(** Only candidates selected for discovery reach this policy. A positive
    comment needs the full lane to establish who should act on it. Direct
    addresses use their ordinary delivery path. *)

val judge_candidate :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  destinations:System_one_config.destinations ->
  candidate:Keeper_board_attention_candidate.candidate ->
  unit ->
  (receipt * judged, failure) result
(** Evaluates the current signal with explicit relevant, not_relevant and
    uncertain choices. Uncertainty is [Needs_review]. For a decision the
    caller checks {!settlement}. Returns [Error] for transport, invalid
    response or unoffered choice. *)

val judge_candidates :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  destinations:System_one_config.destinations ->
  candidates:(Keeper_board_attention_candidate.candidate * Keeper_board_attention_candidate.candidate list) ->
  unit ->
  (receipt * (Keeper_board_attention_candidate.candidate * (judged, answer_error) result) list, failure) result
(** Evaluate one signal with one question per candidate. All candidates must
    carry the same signal and distinct identities. The first candidate
    supplies the signal, and each candidate gets one answer by ID.
    Transport failures and structurally malformed responses affect the batch.
    For an order, an incomplete or unoffered set of choices advances
    the whole batch. A direct server response is assessed per candidate.
    Callers apply Keeper exclusions before calling. *)
