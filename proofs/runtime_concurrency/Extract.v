From Stdlib Require Import ExtrOcamlBasic.
From MascRuntimeConcurrency Require Import RuntimeConcurrencyLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "runtime_concurrency_laws.ml"
  all_switch_resolutions
  resolve_switch_source
  resolve_switch_lazy fork_switch
  publish_while_current.
