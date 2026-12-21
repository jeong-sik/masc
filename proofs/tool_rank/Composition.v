(** The batch planner preserves the measured population for a fixed observation
    predicate on call identities. Executing every planned call or timing it
    successfully is not a premise we can derive from the planner. *)
From Stdlib Require Import List.
From MascToolBatch Require ToolBatchLaws.
From MascToolRank Require ToolRankLaws.
Module B := ToolBatchLaws.
Module R := ToolRankLaws.

Theorem measured_ranks_after_batching
    A Resource conflict scopes mode (calls : list A) (observed : A -> bool) p :
  R.rank p (length (filter observed (flat_map B.batch_values
    (@B.execution_batches A Resource conflict scopes mode calls)))) =
  R.rank p (length (filter observed calls)).
Proof. rewrite B.execution_batches_values. reflexivity. Qed.

Theorem no_observation_no_rank
    A Resource conflict scopes mode (calls : list A) (observed : A -> bool) p :
  filter observed calls = nil ->
  R.rank p (length (filter observed (flat_map B.batch_values
    (@B.execution_batches A Resource conflict scopes mode calls)))) = None.
Proof. intro H. rewrite measured_ranks_after_batching, H. reflexivity. Qed.

Theorem observed_coverage_after_batching
    A Resource conflict scopes mode (calls : list A) (observed : A -> bool) p :
  R.nearest_rank p (length (filter observed (flat_map B.batch_values
    (@B.execution_batches A Resource conflict scopes mode calls)))) =
  R.nearest_rank p (length (filter observed calls)).
Proof. rewrite B.execution_batches_values. reflexivity. Qed.
