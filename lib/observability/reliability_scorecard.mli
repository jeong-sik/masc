(** Read-only projection of the v1 artifact written by scripts/bench/core/scorecard.py. *)
type sample =
  { episodes : int
  ; scored_episodes : int
  ; unscored_episodes : int
  ; passed : int
  ; run_pass_rate : float option
  }

type cohort =
  { suite_id : string
  ; harness : string
  ; arm : string
  ; profile_kind : string
  ; settings_id : string
  ; dataset_revisions : string list
    (** Revisions recorded by the producer. Older reports may list
        several in a cohort or omit them entirely. *)
  ; sample : sample
  ; k : int
  ; pass_at_1 : float option
  ; pass_at_k : float option
  ; pass_hat_k : float option
  }

type tier =
  { suites_count : int
  ; totals : sample
  ; safety_measured : int
  ; safety_violations : int
  ; cohorts : cohort list
  }

type t =
  { campaign_id : string
  ; generated_at : string
  ; official_external : tier
  ; internal_smoke : tier
  }

val read : base_path:string -> t option
(** Read the most recently written campaign scorecard under
    [artifacts/benchmarks/]. Missing or unusable evidence returns [None].
    No benchmark is run and no directories are created. *)

module For_testing : sig
  val with_cache_hit_hook : (unit -> unit) -> (unit -> 'a) -> 'a
  (** Observe each strict file-version cache hit in {!read}; restores the
      previous hook on return or exception. *)
end
