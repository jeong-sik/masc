From Stdlib Require Import ExtrOcamlBasic.
From MascRadioRecipients Require Import RadioRecipientsLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_recipients_laws.ml"
  route prepare returning guest together presenter booking cover reply heard_during in_break
  first_copy story_for audience announce calendar invite.
