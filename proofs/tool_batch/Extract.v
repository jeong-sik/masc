From Stdlib Require Import ExtrOcamlBasic.
From MascToolBatch Require Import ToolBatchLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.

(* List sizes and validated positive limits are machine integers at the OCaml
   boundary. The planner never allocates beyond those input bounds. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.min => "Stdlib.Int.min".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
(* Without extraction optimization, scalar dependencies of testbit would
   otherwise leave recursive unary arithmetic in the generated module. *)
Extract Inlined Constant PeanoNat.Nat.div2 => "(fun n -> n lsr 1)".
Extract Inlined Constant PeanoNat.Nat.even => "(fun n -> n land 1 = 0)".
Extract Inlined Constant PeanoNat.Nat.odd => "(fun n -> n land 1 <> 0)".
Extract Inlined Constant PeanoNat.Nat.testbit =>
  "(fun key bit -> bit < Sys.int_size && (key lsr bit) land 1 <> 0)".
Extract Inlined Constant tabulate => "Stdlib.List.init".
Extract Inlined Constant List.length => "Stdlib.List.length".
Extract Inlined Constant List.rev_append => "Stdlib.List.rev_append".
Extract Inlined Constant List.rev => "Stdlib.List.rev".
Extract Inlined Constant Datatypes.negb => "Stdlib.not".
Extract Inlined Constant List.existsb => "Stdlib.List.exists".
Extract Inlined Constant List.forallb => "Stdlib.List.for_all".
Extract Inlined Constant List.app => "Stdlib.List.append".
Extract Inlined Constant List.flat_map => "Stdlib.List.concat_map".
Extract Inlined Constant List.map => "Stdlib.List.map".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Extract Inlined Constant List.fold_left =>
  "(fun f rows seed -> Stdlib.List.fold_left f seed rows)".

Extraction "tool_batch_laws.ml"
  effective_limit
  collect_edge
  Resource.claims_conflict
  Resource.conflict
  Resource.group
  build_indexed_group
  build_scoped_group
  execution_batches
  terminal_admission
  plan_resources
  plan_admission
  create
  batch_values
  plan_values
  count_offset
  compute_batch_sizes.
