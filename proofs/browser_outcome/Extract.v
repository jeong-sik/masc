(** The browser worker calls these. What really happened, the counted history of
    a task and the life of a connection are only for the proofs and stay out of
    the extracted module. Disabling Extraction Optimize keeps every constructor
    named in each match. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascBrowserOutcome Require Import BrowserOutcomeLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "browser_outcome_laws.ml"
  nothing_ran
  without_a_result
  after_a_move
  after_a_new_tab
  after_a_new_tab_threw
  after_a_page_refusal
  after_a_stop
  when_the_end_is_sent
  after_the_end_failed
  still_admitted
  may_send_the_end
  after_a_claim
  is_looked_up_again
  is_followed_by_a_look
  after_a_command.
