(** TypeSafe AI System One adapter for Board Attention Candidate judgment.
    Evaluates relevance in one System One request that returns a choice with
    its confidence, bypassing free-text LLM generation. *)

type assessment =
  | Decided of Keeper_board_attention_judgment.t
  | Needs_review of string
(** An explicit uncertainty answer requests the full judgment lane. *)

type judged =
  { assessment : assessment
  ; provenance : Keeper_board_attention_candidate.system_one_provenance
      (** The configured destination, exact request-body digest, and the model
          the System One response says answered. *)
  ; confidence : float
      (** Validated 0..1 confidence. The Board attention flow sends a decision
          below its settle floor to the LLM lane. *)
  }

type review_reason = Low_confidence | Comment_relevance
type settlement = Settle | Review of review_reason

val settlement :
  floor:float ->
  confidence:float ->
  signal:Board_dispatch.board_signal ->
  Keeper_board_attention_judgment.t ->
  settlement
(** Only candidates selected for discovery reach this policy. A positive
    comment needs the full lane to establish who should act on it. Direct
    addresses use their ordinary delivery path. *)

val judge_candidate :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  destinations:Typesafeai_config.destinations ->
  candidate:Keeper_board_attention_candidate.candidate ->
  unit ->
  (judged, string) result
(** Evaluates the current signal with explicit relevant, not_relevant and
    uncertain choices. Uncertainty is [Needs_review]. For a decision the
    caller checks {!settlement}. Returns [Error] for transport, invalid
    response or unoffered choice. *)

val judge_candidates :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  destinations:Typesafeai_config.destinations ->
  candidates:Keeper_board_attention_candidate.candidate list ->
  unit ->
  ((Keeper_board_attention_candidate.candidate * (judged, string) result) list, string) result
(** Evaluate one signal with one question per candidate. All candidates must
    carry the same signal and distinct identities. Empty input makes no call.
    Transport failures and structurally malformed responses affect the batch.
    Missing answers and decoded but unoffered choices affect only their candidate. Callers apply keeper exclusions before calling. *)
