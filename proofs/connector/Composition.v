From Stdlib Require Import Bool List.
Import ListNotations.
From MascConnector Require Import ConnectorLaws.
From MascOutsideText Require OutsideTextLaws.
From MascSlackTurnAdmission Require SlackTurnAdmissionLaws Composition.
From MascSlackAudience Require SlackAudienceLaws.
Module W := OutsideTextLaws.
Module A := SlackTurnAdmissionLaws.
Module Turn := MascSlackTurnAdmission.Composition.

(** [Keeper_call_destination.slack] asks with the bot it read together
    with the credential. Slack can answer after the installation changed.
    Each observation is either closed, or the two comparisons with that
    issuing app and workspace. A new token alone changes neither. *)
Module SlackDestination.
  Module S := SlackAudienceLaws.

  Definition current (seen : option (bool * bool)) :=
    match seen with
    | Some (app, team) => same_installation app team
    | None => false
    end.

  Lemma current_exact seen : current seen = true <-> seen = Some (true, true).
  Proof.
    unfold current. destruct seen as [[app team]|].
    - rewrite same_installation_exact.
      split; [intros [-> ->]; reflexivity | intro H; inversion H; auto].
    - split; discriminate.
  Qed.

  Definition audience after (a : S.answer) :=
    if current after then Some a else None.

  (** Discard the whole answer if the open installation changed. Otherwise
      even incomplete facts cannot rule out an actual reader. *)
  Theorem audience_after_lookup after c a who :
    S.describes c a -> S.reads c who = true ->
    match audience after a with
    | Some said => after = Some (true, true) /\
                   S.the_judge_is_told said who <> S.Does_not_read
    | None => after <> Some (true, true)
    end.
  Proof.
    intros described reads. unfold audience.
    destruct (current after) eqn:Now.
    - split.
      + now apply current_exact.
      + exact (S.no_reader_is_hidden_from_the_judge c a who described reads).
    - intro Same. subst after. discriminate.
  Qed.

  (** [owner] is the active manager returned by [Authz_state.slack_owner],
      if any. [at_link] is the open installation when the host checks that
      registration. [after] is the final check after both reads. *)
  Definition with_owner {U : Type} (same : U -> U -> bool) after at_link
      registered_app registered_team a (peer owner : option U) :=
    match audience after a with
    | None => None
    | Some said =>
      match S.kind_of said with
      | Some S.Direct_message =>
        let linked :=
          if current at_link && same_installation registered_app registered_team
          then owner else None in
        S.with_owner same said peer linked
      | Some (S.Group_message | S.Private_channel | S.Public_channel) | None => None
      end
    end.

  Theorem owner_dm_exact {U : Type} (same : U -> U -> bool) after at_link
      registered_app registered_team a peer owner :
    with_owner same after at_link registered_app registered_team a peer owner = Some true
    <-> after = Some (true, true) /\ at_link = Some (true, true) /\
        registered_app = true /\ registered_team = true /\
        S.kind_of a = Some S.Direct_message /\
        exists person registered, peer = Some person /\ owner = Some registered /\
          same person registered = true /\ S.other_organizations a <> Some true.
  Proof.
    unfold with_owner, audience. split.
    - destruct (current after) eqn:After; [|discriminate].
      cbn beta iota.
      destruct (S.kind_of a) as [[]|] eqn:Kind; try discriminate.
      intro Claim. apply S.with_the_owner_means_the_registered_account in Claim.
      destruct Claim as (person & registered & Peer & Link & Same & Sharing).
      destruct (current at_link && same_installation registered_app registered_team)
        eqn:At; [|discriminate Link].
      apply current_exact in After.
      rewrite andb_true_iff, current_exact, same_installation_exact in At.
      destruct At as (Open & App & Team).
      repeat split; try assumption.
      exists person, registered. repeat split; assumption.
    - intros (-> & -> & -> & -> & Kind & person & registered & -> & -> & Same & Sharing).
      cbn [current same_installation andb]. rewrite Kind.
      change (S.with_owner same a (Some person) (Some registered) = Some true).
      unfold S.with_owner. rewrite Same.
      destruct (S.other_organizations a) as [[|]|]; try reflexivity.
      exfalso. apply Sharing. reflexivity.
  Qed.
End SlackDestination.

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

(** A timed-out question has two keys. [Q] identifies the physical wait
    (workspace, Keeper, tool call and approval). [K] identifies a retry
    (workspace, Keeper, tool, scope and the fingerprint including the
    registration). The questions are distinct even when retries match.

    The journal is written oldest first. Here the newest row is at the
    head, so [List.find] reads the last change to one key. [valid] is
    the correspondence checked by [Keeper_late_approval.bind_to_journal].
    The host supplies decoded rows with exact key comparisons and
    [in_window duration start now] from [Keeper_late_approval.age_at].
    The duration comes only from the question stored at timeout. First the
    answer must be in the question's lifetime, then the retry must be in
    the answer's lifetime. A Slack answer has a reviewer. A delivery or
    warning acknowledgement closes an attempt and leaves both keys alone. *)
Module LateChat.
  Section History.
    Context {Q K R T D : Type}.
    Variable same_wait : Q -> Q -> bool.
    Variable same_retry : K -> K -> bool.
    Variable in_window : D -> T -> T -> bool.

    Inductive row :=
    | Noted (wait : Q) (key : K) (noted : T) (duration : D)
    | Answer (wait : Q) (key : K) (reviewer : R) (yes : bool) (answered : T)
    | Consume (key : K)
    | Close.

    Definition is_receipt r :=
      match r with
      | Consume _ | Close => true
      | Noted _ _ _ _ | Answer _ _ _ _ _ => false
      end.

    Definition changes_wait q r :=
      match r with
      | Noted w _ _ _ | Answer w _ _ _ _ => same_wait q w
      | Consume _ | Close => false
      end.

    Definition changes_retry k r :=
      match r with
      | Answer _ key _ _ _ | Consume key => same_retry k key
      | Noted _ _ _ _ | Close => false
      end.

    Definition question q older := List.find (changes_wait q) older.

    Fixpoint valid (rows : list row) : Prop :=
      match rows with
      | [] => True
      | Answer q k _ _ _ :: older =>
          (exists noted duration, question q older = Some (Noted q k noted duration)) /\ valid older
      | _ :: older => valid older
      end.

    (** A timestamp outside the interval does not damage unrelated
        questions. Like a refusal it takes precedence over older answers. *)
    Fixpoint approval k now (rows : list row) : option (Q * R) :=
      match rows with
      | [] => None
      | r :: older =>
          if changes_retry k r then
            match r with
            | Answer q _ who true answered =>
                match question q older with
                | Some (Noted _ _ noted duration) =>
                    if in_window duration noted answered && in_window duration answered now
                    then Some (q, who) else None
                | _ => None
                end
            | _ => None
            end
          else approval k now older
      end.

    (** Execution receipts survive retirement of the permission format.
        They can neither open a question nor authorize a retry. *)
    Theorem receipts_grant_nothing k now rows :
      approval k now (List.filter is_receipt rows) = None /\
      forall q, question q (List.filter is_receipt rows) = None.
    Proof.
      induction rows as [|r rest [Spent Closed]].
      - split; [reflexivity | intros; reflexivity].
      - destruct r as [w key stamp span|w key person yes answered|key|];
          cbn [List.filter is_receipt].
        + split; assumption.
        + split; assumption.
        + split.
          * cbn [approval changes_retry]. destruct (same_retry k key); [reflexivity | exact Spent].
          * intros q. exact (Closed q).
        + split; [exact Spent | exact Closed].
    Qed.

    Definition source k now rows q who : Prop :=
      exists newer older noted answered duration,
        rows = newer ++ Answer q k who true answered :: older /\
        Forall (fun r => changes_retry k r = false) newer /\
        question q older = Some (Noted q k noted duration) /\
        in_window duration noted answered = true /\ in_window duration answered now = true.

    Hypothesis retry_exact : forall a b, same_retry a b = true <-> a = b.

    Theorem approval_has_a_source k now rows q who :
      valid rows -> approval k now rows = Some (q, who) -> source k now rows q who.
    Proof.
      induction rows as [|r rest IH]; intros Valid Found; [discriminate|].
      cbn [approval] in Found.
      destruct (changes_retry k r) eqn:Changes.
      - destruct r as [w key stamp span|w key person yes answered|key|]; try discriminate Found.
        destruct yes; [|discriminate Found].
        cbn [changes_retry] in Changes. apply retry_exact in Changes. subst key.
        cbn [valid] in Valid. destruct Valid as [[noted [duration Asked]] _].
        cbv beta iota in Found. rewrite Asked in Found. cbv beta iota in Found.
        destruct (in_window duration noted answered && in_window duration answered now) eqn:Timely;
          [|discriminate Found].
        injection Found as Wait By. subst w person.
        exists [], rest, noted, answered, duration. split; [reflexivity|]. split; [constructor|].
        split; [exact Asked | exact (proj1 (andb_true_iff _ _) Timely)].
      - assert (Earlier : valid rest) by (destruct r; cbn [valid] in Valid; tauto).
        destruct (IH Earlier Found) as [newer [older [noted [answered [duration [Rows [Quiet Asked]]]]]]].
        exists (r :: newer), older, noted, answered, duration. split; [rewrite Rows; reflexivity|].
        split; [constructor; assumption | exact Asked].
    Qed.

    Theorem a_consume_remains_spent k now newer older :
      Forall (fun r => changes_retry k r = false) newer ->
      approval k now (newer ++ Consume k :: older) = None.
    Proof.
      intros Quiet.
      induction Quiet as [|r rest Unchanged _ IH].
      - cbn [app approval changes_retry].
        rewrite (proj2 (retry_exact k k) eq_refl). reflexivity.
      - cbn [app approval]. rewrite Unchanged. exact IH.
    Qed.

    Theorem recorded_intervals_exact k q who noted duration answered now older :
      question q older = Some (Noted q k noted duration) ->
      (approval k now (Answer q k who true answered :: older) = Some (q, who) <->
       in_window duration noted answered = true /\ in_window duration answered now = true).
    Proof.
      intros Asked. cbn [approval changes_retry].
      rewrite (proj2 (retry_exact k k) eq_refl), Asked.
      cbv beta iota. rewrite <- andb_true_iff.
      destruct (in_window duration noted answered && in_window duration answered now);
        intuition discriminate.
    Qed.

    Theorem an_untimely_answer_supersedes_earlier_approvals k q who noted duration answered now older :
      question q older = Some (Noted q k noted duration) ->
      in_window duration noted answered = false ->
      approval k now (Answer q k who true answered :: older) = None.
    Proof.
      intros Asked Late. cbn [approval changes_retry].
      rewrite (proj2 (retry_exact k k) eq_refl), Asked.
      cbv beta iota. rewrite Late. reflexivity.
    Qed.
  End History.
End LateChat.

(** A tool question in an invited Slack turn. A live answer passes
    [Keeper_tool_approval_registry.settle_reviewed]. A late answer comes
    from the journal. Both need the two checks around publishing the
    settlement in [Keeper_tool_approval_gate]. The Gate queue is separate. *)
Module LiveChat.
  Definition answered (checked : option W.reviewer_status) (same won yes : bool) :=
    let plan := W.plan_review checked in
    match plan with
    | W.Try_claim W.Answer_waiter => W.may_take_waiter plan same && won && yes
    | W.Try_claim W.Retire_waiter | W.Decline_reviewer | W.Defer_review | W.Consult_timeout =>
        false
    end.

  (** [same] is physical identity under the registry lock. [won] is the
      host's atomic claim. Retiring an obsolete wait also claims it. *)
  Lemma answered_exact : forall checked same won yes,
    answered checked same won yes = true <->
    checked = Some W.Authorized /\ same = true /\ won = true /\ yes = true.
  Proof. intros [[| |why|]|] [] [] []; cbn; intuition congruence. Qed.

  Section Invitation.
    Context {P S L G : Type}.
    Variable equal : StoredMessage.registration L G -> StoredMessage.registration L G -> bool.
    Hypothesis exact : forall a b, equal a b = true <-> a = b.
    Variables (p_eqb : P -> P -> bool) (s_eqb : S -> S -> bool).
    Variables (original : L) (invitation : G) (held : W.grant P S).
    Variable reviewer : W.identity P S.

    (** The host supplies a trusted snapshot per check. [owner] is present
        only for a live registration with management rights. [current] also
        requires an available app, the same linked sender and the same
        destination. The reviewer is the one who answered this wait. *)
    Record reading := Read
      { writer : A.writer P; link : L; grant : G; owner : option P
      ; accounts : S -> S -> W.account_fact P; managers : W.managers P
      ; writers : W.record_state P S; current : bool }.

    Definition same_question (r : reading) :=
      current r && W.grant_applies p_eqb s_eqb (managers r) (accounts r) held (writers r) W.Nobody.

    Definition accepts (r : reading) :=
      match StoredMessage.run_writer equal (StoredMessage.Invitation original invitation)
              (writer r) (link r) (grant r), owner r with
      | A.Guest, Some p => same_question r && W.same_as p_eqb (accounts r) (W.Person p) reviewer
      | _, _ => false
      end.

    Definition still_their_call (r : reading) : Prop :=
      writer r = A.Guest /\ link r = original /\ grant r = invitation /\
      same_question r = true /\
      exists p, owner r = Some p /\ W.same_as p_eqb (accounts r) (W.Person p) reviewer = true.

    Lemma accepts_exact r : accepts r = true <-> still_their_call r.
    Proof.
      unfold still_their_call, accepts.
      pose proof (proj1 (StoredMessage.guest_recheck_exact equal exact original invitation
                           (writer r) (link r) (grant r))) as Guest.
      set (now := StoredMessage.run_writer equal (StoredMessage.Invitation original invitation)
                    (writer r) (link r) (grant r)) in *.
      rewrite (proj1 (A.a_guest_turn_is_only_for_a_guest P now)) in Guest.
      split.
      - clearbody now. destruct now; try discriminate.
        destruct (owner r) as [p|]; [|discriminate].
        intros H. apply andb_prop in H as [Current Person].
        destruct (proj1 Guest eq_refl) as [Writer [Link Grant]].
        split; [exact Writer|]. split; [exact Link|]. split; [exact Grant|].
        split; [exact Current|]. exists p. split; [reflexivity | exact Person].
      - intros [Writer [Link [Grant [Current [p [Owner Person]]]]]].
        rewrite (proj2 Guest (conj Writer (conj Link Grant))), Owner, Current, Person.
        reflexivity.
    Qed.

    Theorem approval_across_settlement checked same won yes before after :
      answered checked same won yes && (accepts before && accepts after) = true <->
      (checked = Some W.Authorized /\ same = true /\ won = true /\ yes = true) /\
      (still_their_call before /\ still_their_call after).
    Proof. rewrite !andb_true_iff, answered_exact, !accepts_exact. reflexivity. Qed.

    (** After a positive decision, separate the two possible stops. The
        stream can already contain the approval in the second case. A
        release only permits dispatch, it says nothing about its result. *)
    Inductive release_stage := BeforePublication | AfterPublication | Released.

    Definition release (before after : reading) :=
      if accepts before then
        if accepts after then Released else AfterPublication
      else BeforePublication.

    Theorem release_exact before after :
      release before after = Released <->
      still_their_call before /\ still_their_call after.
    Proof.
      rewrite <- (accepts_exact before), <- (accepts_exact after). unfold release.
      destruct (accepts before), (accepts after); intuition discriminate.
    Qed.

    Theorem correction_exact before after :
      release before after = AfterPublication <->
      still_their_call before /\ ~ still_their_call after.
    Proof.
      rewrite <- (accepts_exact before), <- (accepts_exact after). unfold release.
      destruct (accepts before), (accepts after); intuition discriminate.
    Qed.

    (** A retry after timeout uses the recorded reviewer. A positive answer
        recovered from disk still has to pass both live checks surrounding
        publication. The caller supplies the same retry identity to the
        journal and to the two checks. *)
    Theorem a_late_approval_still_needs_the_owner {Q K T D : Type}
        (same_wait : Q -> Q -> bool) (same_retry : K -> K -> bool)
        (in_window : D -> T -> T -> bool)
        (retry_exact : forall a b, same_retry a b = true <-> a = b)
        (rows : list (@LateChat.row Q K (W.identity P S) T D)) k q now before after :
      LateChat.valid same_wait rows ->
      LateChat.approval same_wait same_retry in_window k now rows = Some (q, reviewer) ->
      accepts before && accepts after = true ->
      LateChat.source same_wait same_retry in_window k now rows q reviewer /\
      still_their_call before /\ still_their_call after.
    Proof.
      intros Valid Found Both. split.
      - eapply LateChat.approval_has_a_source; eassumption.
      - rewrite andb_true_iff, !accepts_exact in Both. exact Both.
    Qed.
  End Invitation.
End LiveChat.
