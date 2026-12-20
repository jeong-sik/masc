(** The prompt lookup and the replay scan use the same caller test over
    original history occurrences. [Prompt.verify] certifies a specific
    occurrence. It may still have been superseded by a later request.
    Keep the no-later-caller premise explicit.

    The classifier, coordinate assignment and host comparison are supplied
    by Agent Core. Fingerprint and prompt comparison remain abstract. *)
From Stdlib Require Import List PeanoNat.
From MascAgentLifecycle Require AgentLifecycleLaws.
From MascReasoningReplay Require ReasoningReplayLaws.
Import ListNotations.
Module P := AgentLifecycleLaws.Prompt.
Module R := ReasoningReplayLaws.

Section BoundTurn.
  Context {Message Digest Content : Type}.
  Variable caller : Message -> bool.
  Variable fingerprint : nat -> Message -> Digest.
  Variable same : Digest -> Digest -> bool.
  Variable matches : Message -> Content -> bool.

  Definition coordinate (row : nat * Message) :=
    if caller (snd row) then Some (fst row) else None.

  Definition lookup (rows : list (nat * Message)) (i : nat) :=
    match nth_error rows i with
    | None => None
    | Some (_, message) => if caller message then Some message else None
    end.

  Definition bound rows index digest prompt :=
    P.verify (lookup rows) fingerprint same matches
      (Some (index, digest)) (Some prompt) = P.Valid.

  Definition position rows index :=
    R.position_at Nat.ltb index (R.newest_caller coordinate (rev rows)).

  Variable prefix : list (nat * Message).
  Variable stored : Message.
  Variable suffix : list (nat * Message).
  Let anchor := length prefix.
  Let rows := prefix ++ (anchor, stored) :: suffix.

  Theorem verified_boundary digest prompt :
    bound rows anchor digest prompt ->
    Forall (fun row => caller (snd row) = false) suffix ->
    R.newest_caller coordinate (rev rows) = Some anchor.
  Proof.
    unfold bound. intros valid tail. apply P.prompted_iff in valid.
    destruct valid as [i [d [m [binding [found _]]]]].
    injection binding as E _. subst i.
    unfold lookup, rows, anchor in found.
    rewrite P.append_position in found.
    rewrite R.newest_caller_correct. unfold rows.
    apply R.last_caller_at.
    - unfold coordinate. cbn. destruct (caller stored); [reflexivity|discriminate].
    - induction tail as [|row rest Hrow _ IH].
      + constructor.
      + constructor; [unfold coordinate; now rewrite Hrow|exact IH].
  Qed.

  Theorem verified_position digest prompt index :
    bound rows anchor digest prompt ->
    Forall (fun row => caller (snd row) = false) suffix ->
    (position rows index = R.Open_exchange <-> anchor < index).
  Proof.
    intros valid tail. unfold position. rewrite (verified_boundary _ _ valid tail).
    rewrite R.open_exchange_iff. apply Nat.ltb_lt.
  Qed.

  Theorem verified_required_replay {A : Type} digest prompt index change obligation
      policy tool_call (source : R.stored_source A) :
    bound rows anchor digest prompt ->
    Forall (fun row => caller (snd row) = false) suffix ->
    anchor < index ->
    policy <> R.Provider_opaque_state ->
    R.requires obligation policy tool_call R.Open_exchange = true ->
    R.admitted (R.check_continuity change R.Provider_dispatch obligation policy
      tool_call (position rows index) source) = true ->
    R.project_reasoning policy tool_call (position rows index) source = R.Replay_reasoning.
  Proof.
    intros valid tail later not_opaque required accepted.
    pose proof (proj2 (verified_position _ _ _ valid tail) later) as open_turn.
    rewrite open_turn in accepted |- *.
    eapply (R.admitted_required_open_message_is_replayed A change obligation);
      [exact not_opaque|discriminate|exact required|exact accepted].
  Qed.

  Theorem earlier_source_may_change {A : Type} digest prompt index obligation
      policy tool_call (foreign : A) :
    bound rows anchor digest prompt ->
    Forall (fun row => caller (snd row) = false) suffix ->
    index < anchor ->
    R.check_continuity R.Exclude_unselected R.Provider_dispatch obligation policy
      tool_call (position rows index) (R.Source_incompatible foreign)
      = R.Admit_excluded foreign.
  Proof.
    intros valid tail earlier. unfold position.
    rewrite (verified_boundary _ _ valid tail).
    assert (closed : R.position_at Nat.ltb index (Some anchor) = R.Closed_prior).
    { apply R.closed_prior_iff. apply Nat.ltb_ge. now apply Nat.lt_le_incl. }
    rewrite closed. apply R.closed_prior_source_change_is_excluded.
  Qed.
  (** A later actual caller, even with exactly the same content, closes
      the exchange. The saved prompt still proves where that turn began. *)
  Theorem appended_caller_closes_exchange digest prompt index next message :
    bound rows anchor digest prompt ->
    Forall (fun row => caller (snd row) = false) suffix ->
    anchor < index -> index < next ->
    caller message = true ->
    position rows index = R.Open_exchange /\
    position (rows ++ [(next, message)]) index = R.Closed_prior.
  Proof.
    intros valid tail inside before_next new_caller. split.
    - now apply (proj2 (verified_position _ _ _ valid tail)).
    - unfold position. rewrite rev_app_distr. cbn [rev app R.newest_caller].
      unfold coordinate. cbn. rewrite new_caller.
      apply R.closed_prior_iff. apply Nat.ltb_ge. now apply Nat.lt_le_incl.
  Qed.

  (** Placement can filter old controls and prepend a new System message.
      Each caller keeps its original coordinate. *)
  Theorem placed_prompt_position digest prompt keep header index :
    bound rows anchor digest prompt ->
    Forall (fun row => caller (snd row) = false) suffix ->
    (forall row i, coordinate row = Some i -> keep row = true) ->
    coordinate header = None ->
    (position (header :: filter keep rows) index = R.Open_exchange <-> anchor < index).
  Proof.
    intros valid tail retains control.
    rewrite <- (verified_position _ _ _ valid tail). unfold position.
    rewrite !R.newest_caller_correct.
    unfold R.latest_caller at 1. cbn [R.latest_from]. rewrite control.
    fold (R.latest_caller coordinate (filter keep rows)).
    rewrite (R.filter_preserves_boundary coordinate keep rows retains). reflexivity.
  Qed.
End BoundTurn.
