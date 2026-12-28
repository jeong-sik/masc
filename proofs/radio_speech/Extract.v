From Stdlib Require Import ExtrOcamlBasic.
From MascRadioSpeech Require Import RadioSpeechLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_speech_laws.ml" intention suggestion substitution
  unintroduced previous.
