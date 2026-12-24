(** A turn is a number that is only compared, so a machine integer stands for
    a natural number without a bound to check. Disabling Extraction Optimize
    keeps every constructor named in each match, so the module compiles under
    MASC's warning policy. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascLeaseLine Require Import LeaseLineLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "workspace_lease_line_laws.ml" nobody ask ask_without_waiting leave.
