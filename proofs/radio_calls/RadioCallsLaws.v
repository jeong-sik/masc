(** What a radio station says when it calls a presenter, and what it learns from
    the answer.

    A call goes to MASC, which keeps it and hands it to a Keeper. It says that
    something waits at the station and never what: the line of a script, a
    question and a name stay at the station, where the presenter reads them.
    When nobody knows whether MASC has a call, the station makes the same one
    again and MASC keeps it once. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** ---- What a call says ---- *)

Inductive call :=
| C_script                (** News of a script *)
| C_music                 (** Music plays, and it ends *)
| C_reminder
| C_desk                  (** Work for an editor *)
| C_guest                 (** A question to a guest, or the answer *)
| C_other.

(** Why. The station has more reasons, and those are its own. *)
Inductive reason :=
| R_ready                 (** There is time to prepare something *)
| R_now
| R_desk
| R_fill.                 (** The station itself fills the time *)

(** What the station has for a word of a call. *)
Inductive value :=
| V_id                    (** Of a channel or a script *)
| V_number
| V_yes
| V_reason (r : reason)
| V_private.              (** Nothing, or anything else *)

Inductive word :=
| W_script | W_revision | W_channel | W_start | W_stop | W_reason
| W_unfilled | W_panel | W_requests | W_story.

Definition tells (c : call) (r : reason) : bool :=
  match r with
  | R_ready => true
  | R_now => true
  | R_desk => match c with C_desk => true | _ => false end
  | R_fill => match c with C_reminder => true | _ => false end
  end.

(** What the presenter can do until the music ends, or that nobody else does. *)
Definition asked (c : call) (r : reason) : list word :=
  match r with
  | R_ready =>
    match c with C_music => [W_panel; W_requests; W_story] | _ => [] end
  | R_fill => match c with C_reminder => [W_unfilled] | _ => [] end
  | R_now => []
  | R_desk => []
  end.

Definition why (c : call) (v : value) : list word :=
  match v with
  | V_reason r => if tells c r then W_reason :: asked c r else []
  | _ => []
  end.

Definition words (c : call) (v : value) : list word :=
  match c with
  | C_script => [W_script; W_revision; W_channel]
  | C_guest => [W_channel]
  | _ => W_channel :: W_start :: W_stop :: why c v
  end.

Definition fits (w : word) (v : value) : bool :=
  match v with
  | V_id => match w with W_script => true | W_channel => true | _ => false end
  | V_number =>
    match w with
    | W_revision => true
    | W_start => true
    | W_stop => true
    | _ => false
    end
  | V_yes =>
    match w with
    | W_unfilled => true
    | W_panel => true
    | W_requests => true
    | W_story => true
    | _ => false
    end
  | V_reason _ => match w with W_reason => true | _ => false end
  | V_private => false
  end.

(** The words of a call, when [has] is what the station has for each. *)
Definition said (c : call) (has : word -> value) : list word :=
  filter (fun w => fits w (has w)) (words c (has W_reason)).

(** ---- What the answer tells ---- *)

Inductive receipt :=
| T_own                   (** For this call *)
| T_other                 (** For another one *)
| T_none.

Inductive status := S_kept | S_refused | S_another.

Inductive answer :=
| A_no_line               (** Not a byte of the call left the station *)
| A_nothing               (** It may have left, and there was no whole answer *)
| A_said (s : status) (t : receipt).

Inductive outcome :=
| O_arrived
| O_taken_for_another
| O_refused
| O_unknown
| O_never_left.

Definition learned (a : answer) : outcome :=
  match a with
  | A_no_line => O_never_left
  | A_nothing => O_unknown
  | A_said s t =>
    match s with
    | S_kept =>
      match t with
      | T_own => O_arrived
      | T_other => O_taken_for_another
      | T_none => O_unknown
      end
    | S_refused => O_refused
    | S_another => O_unknown
    end
  end.

(** Nobody can have a call that was [unsent] before this attempt either, so the
    station may still change it or ask somebody else. *)
Definition unsent_yet (unsent : bool) (o : outcome) : bool :=
  match o with
  | O_never_left => unsent
  | _ => false
  end.

(** ---- Theorems ---- *)

Lemma said_iff : forall c has w,
  In w (said c has) <->
  In w (words c (has W_reason)) /\ fits w (has w) = true.
Proof. intros c has w. unfold said. apply filter_In. Qed.

(** Whatever the station has, a call has only ids, numbers, a yes and one of the
    known reasons. *)
Theorem nothing_private_is_said : forall c has w,
  In w (said c has) -> has w <> V_private.
Proof.
  intros c has w H E. apply said_iff in H. destruct H as [_ F].
  rewrite E in F. discriminate F.
Qed.

Theorem a_guest_hears_only_the_channel : forall has w,
  In w (said C_guest has) -> w = W_channel.
Proof.
  intros has w H. apply said_iff in H. destruct H as [H _].
  cbn in H. destruct H as [H | []]. symmetry. exact H.
Qed.

Theorem news_of_a_script_only_names_it : forall has w,
  In w (said C_script has) -> In w [W_script; W_revision; W_channel].
Proof.
  intros has w H. apply said_iff in H. destruct H as [H _]. exact H.
Qed.

(** The reasons of an editor's work are for editors, and that the station fills
    the time is for the one who is reminded. *)
Theorem a_reason_is_said_where_it_belongs : forall c has,
  In W_reason (said c has) ->
  exists r, has W_reason = V_reason r /\ tells c r = true.
Proof.
  intros c has H. apply said_iff in H. destruct H as [H _].
  destruct c, (has W_reason) as [| | | r |]; try destruct r; cbn in H;
    first
      [ eexists; split; reflexivity
      | exfalso;
        repeat match goal with
               | K : _ \/ _ |- _ => destruct K as [K | K]
               | K : _ = _ |- _ => discriminate K
               | K : False |- _ => exact K
               end ].
Qed.

Lemma only_a_yes_fits : forall w v,
  In w [W_panel; W_requests; W_story] -> fits w v = true -> v = V_yes.
Proof.
  intros w v A F. cbn in A.
  destruct A as [A | [A | [A | []]]]; subst w; destruct v; cbn in F;
    first [reflexivity | discriminate F].
Qed.

(** A presenter is asked to prepare something only while there is time. *)
Theorem only_a_call_with_time_asks_to_prepare : forall c has w,
  In w (said c has) -> In w [W_panel; W_requests; W_story] ->
  c = C_music /\ has W_reason = V_reason R_ready /\ has w = V_yes.
Proof.
  intros c has w H A. apply said_iff in H. destruct H as [H F].
  pose proof (only_a_yes_fits w (has w) A F) as Y.
  destruct c, (has W_reason) as [| | | r |]; try destruct r; cbn in H, A;
    first
      [ split; [reflexivity | split; [reflexivity | exact Y]]
      | exfalso;
        repeat match goal with
               | K : _ \/ _ |- _ => destruct K as [K | K]
               | K : False |- _ => exact K
               end; subst w; discriminate ].
Qed.

Theorem nothing_is_said_twice : forall c has, NoDup (said c has).
Proof.
  intros c has. unfold said. apply NoDup_filter.
  destruct c, (has W_reason) as [| | | r |]; try destruct r; cbn;
    repeat constructor; cbn; intros H;
    repeat match goal with
           | K : _ \/ _ |- _ => destruct K as [K | K]
           | K : _ = _ |- _ => discriminate K
           | K : False |- _ => exact K
           end.
Qed.

(** A call has arrived when MASC says that it keeps this very call. *)
Theorem arrived_only_with_its_own_receipt : forall a,
  learned a = O_arrived <-> a = A_said S_kept T_own.
Proof.
  intros a; split.
  - destruct a as [| | s t]; [| | destruct s, t]; cbn; intros H;
      first [reflexivity | discriminate H].
  - intros H. rewrite H. reflexivity.
Qed.

Theorem refused_only_when_told_so : forall a,
  learned a = O_refused <-> exists t, a = A_said S_refused t.
Proof.
  intros a; split.
  - destruct a as [| | s t]; [| | destruct s, t]; cbn; intros H;
      first [discriminate H | eexists; reflexivity].
  - intros [t H]. rewrite H. reflexivity.
Qed.

(** After an answer that was lost, somebody else is not asked the same. *)
Theorem only_a_call_that_nobody_has_is_free : forall unsent a,
  unsent_yet unsent (learned a) = true <-> unsent = true /\ a = A_no_line.
Proof.
  intros unsent a; split.
  - destruct a as [| | s t]; [| | destruct s, t]; cbn; intros H;
      first [split; [exact H | reflexivity] | discriminate H].
  - intros [U H]. rewrite U, H. reflexivity.
Qed.
