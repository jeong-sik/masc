(** The madeof worker calls these. A page has five questions and few ways to be
    drawn, so [nat] extracts to OCaml [int]. Disabling Extraction Optimize keeps
    every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascMadeofIdeas Require Import MadeofIdeasLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "madeof_ideas_laws.ml"
  slots
  idea_at
  ranking_at
  recorded
  came_to
  rankings
  is_ranked
  places_all
  next_of
  when_called
  unknown_fact
  reading_order
  deal.
