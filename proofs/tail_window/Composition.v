(** A smaller provider request does not start a new conversation.

    [Runtime_model_input_tail_window] cuts a copy of the history.
    [Keeper_outside_text.check] consults the lines that [Keeper_session_record]
    kept as the text entered. Even a reader given all the writers of each
    surviving atom cannot in general reconstruct that decision. *)
From Stdlib Require Import List Arith.
From MascTailWindow Require TailWindowLaws.
From MascConversationStart Require ConversationStartLaws.
From MascOutsideText Require OutsideTextLaws.
Import ListNotations.
Module W := TailWindowLaws.
Module C := ConversationStartLaws.
Module T := OutsideTextLaws.

Section Request.
  Context {A : Type}.
  Variable measure : A -> W.atom.

  Definition retained quantum room (history : list A) :=
    skipn (W.cut quantum 0 room (map measure history)) history.

  Lemma past_prefix (older newer : list A) n :
    skipn (length older + n) (older ++ newer) = skipn n newer.
  Proof. induction older as [|a rest IH]; [reflexivity | exact IH]. Qed.

  Lemma same_end quantum first room older newer :
    W.splits_at first (map measure older) (map measure newer) ->
    room < W.weight (map measure newer) ->
    retained quantum room (older ++ newer)
    = skipn (W.cut quantum first room (map measure newer)) newer.
  Proof.
    intros split_at over. unfold retained. rewrite map_app.
    rewrite (W.an_end_that_does_not_fit_is_cut_as_the_whole_history_is
      quantum first room _ _ split_at over), length_map.
    apply past_prefix.
  Qed.

  Context {P S K : Type}.
  Variable writers : A -> list (T.identity P S).
  Variable prior : list (C.line nat nat (T.identity P S)).

  (** An interval of entries without a history clear. The earlier file
      may itself include clears. These are logical entries. The store
      writes only missing names, skipping empty entries. The law needs
      membership of a writer, never its multiplicity or file position. *)
  Definition entry (a : A) : C.line nat nat (T.identity P S) := C.Entered (writers a).
  Definition named history :=
    C.here (C.known_of T.Unknown_writer (prior ++ map entry history)).

  Lemma stays writer rest : forall known,
    In writer (C.here known) ->
    In writer (C.here (fold_left (C.know T.Unknown_writer) (map entry rest) known)).
  Proof.
    induction rest as [|a rest IH]; intros known present; [exact present |].
    cbn [map fold_left]. apply IH. cbn [entry C.know C.here].
    apply in_or_app. right. exact present.
  Qed.

  Lemma has_name a history writer :
    In a history -> In writer (writers a) -> In writer (named history).
  Proof.
    intros member wrote. apply in_split in member as (before & after & ->).
    unfold named, C.known_of. rewrite map_app, !fold_left_app.
    cbn [map fold_left]. apply stays. cbn [entry C.know C.here].
    apply in_or_app. left. exact wrote.
  Qed.

  Variable p_eqb : P -> P -> bool.
  Variable k_eqb : K -> K -> bool.
  Hypothesis k_eqb_eq : forall a b, k_eqb a b = true <-> a = b.
  Variable mgr : T.managers P.
  Variable fact : S -> S -> T.account_fact P.
  Variable keeper : K.
  Variable rules : list (T.rule K).
  Variable principal : T.principal P.
  Variable effect : T.effect_kind.

  Definition answer history :=
    T.decide p_eqb k_eqb mgr keeper (T.Rules_read rules)
      (T.Recorded (named history)) fact principal effect.

  (** Two histories share an end which itself exceeds the byte budget.
      One earlier author requires approval, the other history can run.
      Even with the same current accounts, principal, tool and rules, no
      function of the retained inputs alone can give both right answers. *)
  Theorem retained_inputs_cannot_decide quantum first room older other newer
      a writer standing row (read_window : list A -> T.verdict) :
    W.splits_at first (map measure older) (map measure newer) ->
    W.splits_at first (map measure other) (map measure newer) ->
    room < W.weight (map measure newer) ->
    In a older -> In writer (writers a) ->
    T.standing_of p_eqb mgr fact principal writer = Some standing ->
    In row rules -> T.rule_keeper row = keeper ->
    In standing (T.rule_writers row) ->
    In effect (T.rule_ask row) -> T.askable effect = true ->
    answer (other ++ newer) = T.Run ->
    ~ (forall history, read_window (retained quantum room history) = answer history).
  Proof.
    intros left_cut right_cut over member wrote stands chosen owner named_by
      asked askable runs agrees.
    assert (asks : answer (older ++ newer) = T.Ask).
    { unfold answer.
      apply (T.rule_is_enforced p_eqb k_eqb k_eqb_eq mgr keeper rules _ fact
        principal effect row standing chosen owner named_by); [| exact asked | exact askable].
      apply T.standings_In. exists writer. split; [| exact stands].
      apply (has_name a); [apply in_or_app; left; exact member | exact wrote]. }
    pose proof (agrees (older ++ newer)) as one.
    pose proof (agrees (other ++ newer)) as two.
    rewrite (same_end quantum first room older newer left_cut over), asks in one.
    rewrite (same_end quantum first room other newer right_cut over), runs in two.
    rewrite one in two. discriminate.
  Qed.
End Request.

(** A nonempty common request. An invited Slack account wrote the first
    message of one history. The principal wrote every other message. *)
Definition item := (W.atom * T.identity nat nat)%type.
Definition message (at_message : nat) (who : T.identity nat nat) : item :=
  ({| W.opens := at_message; W.bytes := 1 |}, who).
Definition own n := message n (T.Masc_person 0).
Definition guest := message 0 (T.Slack_account (Some 1) 2).
Definition ask_about_execution :=
  answer (fun i : item => [snd i]) [C.Started] Nat.eqb Nat.eqb T.no_manager
    (fun _ _ => T.Admitted_guest) 0 [T.mk_rule 0 [T.Guest] [T.Runs_code]] T.me T.Runs_code.

Theorem same_last_request_different_approvals :
  let mixed := [guest; own 1; own 2] in
  let alone := [own 0; own 1; own 2] in
  retained fst 1 1 mixed = [own 2] /\ retained fst 1 1 alone = [own 2] /\
  ask_about_execution mixed = T.Ask /\ ask_about_execution alone = T.Run.
Proof. repeat split; reflexivity. Qed.
