(** Eval_harness — scenario, run and suite records, pass@k / pass^k and the text
    report of the coding evaluation.

    The coding-eval report ([test/coding_eval_report.ml]) is the only
    caller. It decides each run's score and [passed]; {!summarize_runs} counts
    them and {!report_to_string} prints them.

    @since 2.73.0 *)

(** {1 Scenario} *)

type scenario = {
  id : string;
  name : string;
  category : string;
}

(** {1 Result types} *)

type eval_run = {
  scenario_id : string;
  run_index : int;
  trace_id : string;
  weighted_score : float;
  passed : bool;
  tool_calls_made : string list;
  total_turns : int;
  total_cost_usd : float option;
  (** [None] when this run's full cost was not observed. *)
  duration_ms : int;
  outcome : Trajectory.trajectory_outcome;
  error : string option;
}

type eval_result = {
  scenario : scenario;
  runs : eval_run list;
  passed_runs : int;
  run_pass_rate : float option;
  (** Fraction of individual runs that passed. [None] for no runs. *)
  k : int;
  pass_at_k : float option;
  (** Probability of a pass in a size-[k] sample, if the sample exists. *)
  pass_hat_k : float option;
  (** Probability that all [k] runs in a size-[k] sample pass (strict multi-run
      reliability, [C(c, k) / C(n, k)]). [None] outside [1 <= k <= n]. *)
  mean_score : float;
  consistency : float;
  total_cost_usd : float option;
  (** Full cost of every run, including failures. [None] for no runs or when
      any run's cost is unreported; a known subtotal is not a total. *)
  ci95_low : float;
  ci95_high : float;
  min_runs_met : bool;
}

type eval_suite_result = {
  suite_name : string;
  started_at : float;
  ended_at : float;
  results : eval_result list;
  overall_pass_rate : float;
  (** Fraction of all recorded runs that passed, weighted by run count. *)
  total_cost_usd : float option;
  total_runs : int;
}

(** {1 Pass@k, pass^k + summary} *)

val compute_pass_at_k : k:int -> n:int -> c:int -> float option
(** The chance that a [k]-run sample drawn from the [n] recorded runs, [c] of
    which passed, contains at least one pass: [1 - C(n-c, k) / C(n, k)].

    The draw is without replacement, so a single failing run cannot fill more
    than one slot of the sample. That is what separates this from
    [1 - (1 - c/n)^k], which reads the same counts with replacement and
    therefore never reports more than this one does. A draw requires
    [1 <= k <= n] and [0 <= c <= n]. Outside that domain return [None]. *)

val compute_pass_hat_k : k:int -> n:int -> c:int -> float option
(** The chance that all [k] runs in a [k]-run sample drawn without replacement
    from the [n] recorded runs, [c] of which passed, succeed:
    [C(c, k) / C(n, k)] (strict multi-run reliability, Yao et al. / ICML 2026).

    Because the draw is without replacement, a single passing run cannot fill
    more than one slot: when [c < k] the result is [Some 0.0], when [c = n] it
    is [Some 1.0], and at [k = 1] it equals [compute_pass_at_k]. A draw
    requires [1 <= k <= n] and [0 <= c <= n]; outside that domain return
    [None]. *)

val summarize_runs :
  scenario:scenario -> k:int -> eval_run list -> eval_result
(** Aggregate the runs of a single scenario into an
    {!eval_result} (pass@k, pass^k, mean score, consistency, total cost). The
    caller must first separate model/configuration/experiment cohorts. Missing
    run costs remain unknown in the result rather than forming a partial total. *)

(** {1 Reporting} *)

val report_to_string : eval_suite_result -> string
(** Pretty-print a suite result as a human-readable report
    (observed successes and run count, sample size and probability).
    Only individual runs carry the runner's pass verdict. *)
