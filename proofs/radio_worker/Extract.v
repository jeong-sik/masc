From Stdlib Require Import ExtrOcamlBasic.
From MascRadioWorker Require Import RadioWorkerLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_worker_laws.ml" ask after_call refresh for_status service_setting.
