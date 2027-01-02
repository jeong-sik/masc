(** Wire codec and request path builder for GraphQL [Query.reliabilityScorecard].

    Strictly separates [official_external] and [internal_smoke] tiers and
    represents [UNAVAILABLE] and [None] rates explicitly without synthesizing
    zeros or blending tiers. *)

type cohort = {
  suite_id : string;
  harness : string;
  arm : string;
  profile_kind : string;
  settings_id : string;
  dataset_revisions : string list;
  k : int;
  pass_at_1 : float option;
  pass_at_k : float option;
  pass_hat_k : float option;
  episodes : int;
  scored_episodes : int;
  unscored_episodes : int;
  passed : int;
  run_pass_rate : float option;
}

type tier = {
  suites_count : int;
  safety_measured : int;
  safety_violations : int;
  cohorts : cohort list;
  episodes : int;
  scored_episodes : int;
  unscored_episodes : int;
  passed : int;
  run_pass_rate : float option;
}

type available_scorecard = {
  campaign_id : string option;
  generated_at : string option;
  official_external : tier option;
  internal_smoke : tier option;
}

type scorecard =
  | Available of available_scorecard
  | Unavailable

type error_class =
  | Error_forbidden
  | Error_invalid_request
  | Error_unavailable

type scorecard_read =
  | Scorecard_ready of scorecard
  | Scorecard_refused of {
      kind : error_class;
      message : string;
    }

val reliability_scorecard_path : string
(** Percent-encoded [GET /graphql?query=...] path for [Query.reliabilityScorecard]. *)

val decode_reliability_scorecard_read :
  Yojson.Safe.t -> (scorecard_read, string) result
(** Decode a GraphQL envelope for [Query.reliabilityScorecard]. Typed GraphQL
    errors become [Ok (Scorecard_refused _)] so the executor preserves HTTP
    retryability; malformed envelopes or invalid counts/rates return [Error _]. *)
