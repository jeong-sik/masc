(** The server calls this when a caller asks for a Space by name. Disabling
    Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascBrowserOpening Require Import BrowserOpeningLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "browser_opening_laws.ml"
  decide.
