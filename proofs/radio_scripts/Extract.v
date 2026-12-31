(** Pure decision extraction for the scripts of a radio station. Revisions and
    instants are nonnegative integers, so [nat] extracts to OCaml [int]. Ids,
    names and texts are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioScripts Require Import RadioScriptsLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Extract Inlined Constant Init.Nat.add => "(+)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_scripts_laws.ml"
  outstanding unjudged keeps_place to_record decided other_song_possible revised decides_anew queued
  withdrawn may_decide at_the_head for_the_editor brings delivery_of can_help
  may_be_replaced keeps_song keeps_request keeps_the_turn keeps_story
  still_asked unanswered asked_again fault_of
  shown_answer says_what_was_accepted may_recall only_news reviewed_intro
  full_hearing reusable on_shelf listed open_notice history_for pending_answer
  editing review_turn watch_review unread reissue read_copy
  may_change may_redispatch
  needs_note explained source_checked confirms other_picker
  conversation_for release adjust may_rewrite keep_observation answer_matches
  earlier_submission destination_for asks_permission check_reservation
  can_submit planned_break needs_report.
