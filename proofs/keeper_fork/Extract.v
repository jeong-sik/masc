From Stdlib Require Import ExtrOcamlBasic.
From MascKeeperFork Require Import KeeperForkLaws.

(* Counts are positive slot counts, lengths of in-memory lists or elapsed
   monotonic ticks with room for one successor. *)
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun z s n -> if n = 0 then z () else s (n - 1))".
Extract Inlined Constant PeanoNat.Nat.max => "Stdlib.Int.max".
Extract Inlined Constant PeanoNat.Nat.leb => "(<=)".
Extract Inlined Constant PeanoNat.Nat.ltb => "(<)".
Extract Inlined Constant List.app => "Stdlib.List.append".
Extract Inlined Constant List.filter => "Stdlib.List.filter".
Extract Inlined Constant List.length => "Stdlib.List.length".
Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "keeper_fork_laws.ml" original_turn turn_record new_turn_key
  handoff_capacity signal_release finish_release
  same_dialogue_owner room_predecessor writer_left_room retry_observation
  native_route may_claim_turn
  channel_history handed_back
  shares_destination
  check_reply
  same_conversation same_reader route_operation dialogue_grant
  body_decision local_retry
  unique_goal seal_evidence
  observe_round tool_followup
  retained_basis
  project_previous read_proposal
  recallable
  schedule eligible intake_order allow_peek relevance_of occupied settled transition quarantined held replay_delivery issue_allowed reserve prepared may_launch
  model_admission before_request question_guard next_grace lost_read recovery_committed can_recheck.
