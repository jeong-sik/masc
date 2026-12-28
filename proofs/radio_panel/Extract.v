(** Pure decision extraction for the conversations of a radio station.
    Instants, places and turns are nonnegative integers, so [nat] extracts to
    OCaml [int]. Ids, names and texts are an OCaml [string]. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNativeString.
From MascRadioPanel Require Import RadioPanelLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n <= 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant PeanoNat.Nat.eqb => "(=)".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "radio_panel_laws.ml"
  expires never_played invites next_turn decides answered question reply usable overdue reserves
  may_air context_holds stands belongs has_the_floor hands_back quoted
  said_before ended_by took_part returns_after decided_early called addressed duty_of standalone
  continues reported missed_turn shows_answer on_record mention
  response_within recap_turn resume_from latest_answer reads_return
  before_question preview_for prepared_lines heard_by opens_for
  retract cancel_question retire_answer
  consent_for guest_route guest_options shared_reply.
