(** A direct turn uses one writer observation. When that observation is a
    guest, the host must supply the outside-text speaker for an unverified
    channel person. This correspondence is an explicit premise. Neither
    decision module proves how the OCaml host builds a speaker. *)

From Stdlib Require Import List.
From MascSlackTurnAdmission Require SlackTurnAdmissionLaws.
From MascOutsideText Require OutsideTextLaws.

Module A := SlackTurnAdmissionLaws.
Module T := OutsideTextLaws.

Module Guest.
  Section Turn.
    Context {P S : Type}.
    Variable w : A.writer P.
    Variable sp : T.speaker P.
    Hypothesis same_message : w = A.Guest -> sp = T.Unverified_channel_person.
    Hypothesis admitted :
      A.judge_person w = A.Run_guest_turn \/ A.judge_operator w = A.Run_guest_turn.

    Theorem opening :
      T.principal_of sp = T.Nobody.
    Proof.
      destruct (A.a_guest_turn_is_only_for_a_guest P w) as [person operator].
      assert (guest : w = A.Guest).
      { destruct admitted as [H|H].
        - apply (proj1 person). exact H.
        - apply (proj1 operator). exact H. }
      rewrite (same_message guest).
      exact (proj1 (@T.unverified_speakers_have_no_principal P)).
    Qed.

    (** The account lookup here may have changed since admission. Even a
        newly established link cannot make the guest own a recorded writer
        on resumption. *)
    Theorem resumed_writer_visible
      (p_eqb : P -> P -> bool) (fact : S -> S -> T.account_fact P)
      (writer : T.identity P S) :
      T.standing_of p_eqb fact (T.principal_of (T.Resumed (T.principal_of sp))) writer
        <> None.
    Proof.
      destruct (@T.carried_principal_is_kept P (T.principal_of sp)) as [_ [_ resume]].
      rewrite resume, opening. apply T.nobody_sees_every_writer.
    Qed.

    (** A reusable approval must have been made for Nobody and cover every
        current writer. A person's approval and an operator's approval both
        fail the first condition, even for an identical record. *)
    Theorem approval_bound
      (p_eqb : P -> P -> bool) (s_eqb : S -> S -> bool)
      (peq : forall a b, p_eqb a b = true <-> a = b)
      (seq : forall a b, s_eqb a b = true <-> a = b)
      (g : T.grant P S) (now : T.record_state P S) :
      T.grant_applies p_eqb s_eqb g now (T.principal_of sp) = true ->
      T.granted_principal g = T.Nobody /\
      exists ids, now = T.Recorded ids /\ incl ids (T.granted_record g).
    Proof.
      rewrite opening. apply (@T.grant_holds_only_for_what_it_saw P S p_eqb peq s_eqb seq).
    Qed.
  End Turn.
End Guest.
