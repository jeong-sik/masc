(** The signal bridge calls [wanted]. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascSignalTopics Require Import SignalTopicLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "signal_topic_laws.ml" wanted.
