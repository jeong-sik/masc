From MascConnector Require Import ConnectorLaws.
From MascOutsideText Require OutsideTextLaws.
From MascSlackTurnAdmission Require SlackTurnAdmissionLaws Composition.
Module W := OutsideTextLaws.
Module A := SlackTurnAdmissionLaws.
Module Turn := MascSlackTurnAdmission.Composition.

(** Even if a caller supplies a principal, a code grant cannot certify
    that Slack writer as the principal of an owner turn. *)
Theorem guest_writer {P S : Type} (eqb : P -> P -> bool)
    (managers : W.managers P)
    (principal : W.principal P) (team user : S) active grant :
  let fact := fun _ _ : S =>
    if guest_permitted active grant then W.Admitted_guest else W.No_grant in
  W.standing_of eqb managers fact principal (W.Slack_account (Some team) user) =
    Some (if guest_permitted active grant then W.Guest else W.Stranger).
Proof. destruct principal, active, grant; reflexivity. Qed.

(** A guest's message that is stored and runs, once or again. The host stores
    a registration with the message and judges the writer at each run
    ([check_saved] in [lib/slack_sender_access.ml]). *)
Module StoredMessage.
  (** What lets a writer in: the link of the Keeper's owner, or one invitation
      made under that link. The host stores a digest of it
      ([owner_registration] and [guest_registration] in
      [lib/slack_sender_access.ml]) and takes equal digests for the same
      registration. *)
  Inductive registration (L G : Type) :=
  | Owners_link (link : L)
  | Invitation (link : L) (grant : G).
  Arguments Owners_link {L G} link.
  Arguments Invitation {L G} link grant.

  Definition by_registration {P : Type} (w : A.writer P) : bool :=
    match w with
    | A.Allowed _ | A.Guest => true
    | A.Refused | A.Zone_unreadable | A.Links_off | A.No_environment
    | A.Not_slack => false
    end.

  (** The registration that comes with a judgment ([judged_registration]). *)
  Definition live_of {P L G : Type} (w : A.writer P) (link : L) (grant : G)
      : option (registration L G) :=
    match w with
    | A.Allowed _ => Some (Owners_link link)
    | A.Guest => Some (Invitation link grant)
    | A.Refused | A.Zone_unreadable | A.Links_off | A.No_environment
    | A.Not_slack => None
    end.

  Section Run.
    Context {P L G K S C : Type}.
    Variable equal : registration L G -> registration L G -> bool.
    Hypothesis exact : forall a b, equal a b = true <-> a = b.

    (** The writer of one run, from the registration stored with the message
        and what the accounts say now. *)
    Definition run_writer (stored : registration L G) (w : A.writer P)
        (link : L) (grant : G) : A.writer P :=
      judged_again equal by_registration A.Refused (Some stored) w
        (live_of w link grant).

    (** A saved invitation admits a guest turn exactly while the guest,
        owner link and invitation still match. This check does not depend
        on which effects a patch selects for review. *)
    Theorem guest_recheck_exact invited_under invitation w link grant :
      let now := run_writer (Invitation invited_under invitation) w link grant in
      let live := w = A.Guest /\ link = invited_under /\ grant = invitation in
      (A.judge_person now = A.Run_guest_turn <-> live) /\
      (A.judge_operator now = A.Run_guest_turn <-> live).
    Proof.
      intros now live.
      destruct (A.a_guest_turn_is_only_for_a_guest P now) as [person operator].
      rewrite person, operator.
      assert (H : now = A.Guest <-> live); [| exact (conj H H)].
      unfold now, live, run_writer, judged_again, same_registration.
      destruct w; cbn; try (split; [discriminate | intros [E _]; discriminate]).
      - destruct (equal (Invitation invited_under invitation) (Owners_link link));
          (split; [discriminate | intros [E _]; discriminate]).
      - destruct (equal (Invitation invited_under invitation) (Invitation link grant)) eqn:Same.
        + apply exact in Same. inversion Same. intuition.
        + split; [discriminate|]. intros [_ [-> ->]].
          rewrite (proj2 (exact (Invitation invited_under invitation) _) eq_refl) in Same.
          discriminate.
    Qed.

    (** A message that came in by an invitation names no person at any run,
        although its account may be linked by then. *)
    Theorem a_guests_message_names_no_person invited_under invitation w link grant p :
      run_writer (Invitation invited_under invitation) w link grant <> A.Allowed p.
    Proof.
      unfold run_writer, judged_again, same_registration.
      destruct w; cbn; try discriminate;
        match goal with
        | |- context [equal ?a ?b] =>
            destruct (equal a b) eqn:Same; [| discriminate]
        end;
        [apply exact in Same; discriminate Same | discriminate].
    Qed.

    (** So every turn that the message opens or resumes acts for nobody. On a
        person's Keeper that leaves out its owner too. *)
    Theorem a_guests_message_acts_for_nobody
      invited_under invitation w link grant keeper_owner (account : C)
      verified accountless :
      let now := run_writer (Invitation invited_under invitation) w link grant in
      let owner := Turn.owner_of_run keeper_owner now in
      let from := @A.Sent_by_route K S C account true in
      Turn.acts_for owner from now verified accountless = W.Nobody /\
      Turn.resumed_for owner from now verified accountless = W.Nobody.
    Proof.
      intros now owner from.
      assert (No_person : forall p, now <> A.Allowed p)
        by (intro p; apply a_guests_message_names_no_person).
      assert (Nobody : Turn.acts_for owner from now verified accountless = W.Nobody).
      { subst owner from. clearbody now.
        destruct now; [destruct (No_person p); reflexivity | | | | | |];
          destruct keeper_owner; reflexivity. }
      split; [exact Nobody |].
      unfold Turn.resumed_for. rewrite Nobody. reflexivity.
    Qed.
  End Run.
End StoredMessage.
