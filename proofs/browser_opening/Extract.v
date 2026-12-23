(** The server calls these when a caller asks for a Space by name, before it
    gives the connection of one, and when a caller asks for a lost Space without
    naming a connection. Disabling Extraction Optimize keeps every constructor
    named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascBrowserOpening Require Import BrowserOpeningLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "browser_opening_laws.ml"
  decide
  to_answer
  to_ask_back.
