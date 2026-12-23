(** What is said of a browser command that did not succeed.

    A Keeper that hears "nothing was done" may send the command again. One that
    hears "not known" looks at the page first. So "nothing was done" may be said
    only when it is so, and a tab that was made must not be forgotten.

    The host starts a script in the process of ego and reads one answer line.
    The process can end at any point, and its line can be lost. *)

From Stdlib Require Import Bool List String.
Import ListNotations.

(** ---- A run that gave no result ---- *)

Inductive run_end :=
  | Never_started  (** The process was not started. *)
  | Refused_before  (** The script said that it stopped before it acted. *)
  | Space_not_opened  (** Ego did not open the Space, so the body did not run. *)
  | Cut_off  (** It exited, was ended, ran out of time, or its end was not seen. *)
  | Not_readable  (** Its answer is outside the frame. *)
  | Threw.  (** Something threw while the body ran. *)

Definition nothing_ran (how : run_end) : bool :=
  match how with
  | Never_started | Refused_before | Space_not_opened => true
  | Cut_off | Not_readable | Threw => false
  end.

Inductive told :=
  | Nothing_done  (** The page was not touched. *)
  | Not_known.  (** Look before the next step. Never send it again. *)

Definition without_a_result (how : run_end) : told :=
  if nothing_ran how then Nothing_done else Not_known.

(** What really happened, which the host cannot see. *)
Inductive really :=
  | No_process
  | Stopped_at_the_guard
  | Space_stayed_shut
  | Body_ran (touched : bool).

Definition was_touched (what : really) : bool :=
  match what with
  | Body_ran touched => touched
  | No_process | Stopped_at_the_guard | Space_stayed_shut => false
  end.

(** What the host can see of it. Any run can lose its line or its end. *)
Inductive seen_as : really -> run_end -> Prop :=
  | Not_started_is_seen : seen_as No_process Never_started
  | The_guard_says_so : seen_as Stopped_at_the_guard Refused_before
  | The_opening_says_so : seen_as Space_stayed_shut Space_not_opened
  | The_body_threw : forall touched, seen_as (Body_ran touched) Threw
  | The_end_is_lost : forall what, what <> No_process -> seen_as what Cut_off
  | The_line_is_lost : forall what, what <> No_process -> seen_as what Not_readable.

(** ---- A step that moves a page ---- *)

(** What the script says the move itself did. *)
Inductive word := It_went_through | It_threw | No_word.

Inductive moved :=
  | Done
  | Done_in_part  (** The tab is there, and the answer says what went wrong. *)
  | Move_not_known.

(** [listed]: ego lists the tab after the step. [downloads_read]: what the tab
    downloaded meanwhile could be read. *)
Definition after_a_move (said : word) (listed downloads_read : bool) : moved :=
  if downloads_read then
    match said with
    | It_went_through => if listed then Done else Move_not_known
    | It_threw => if listed then Done_in_part else Move_not_known
    | No_word => Move_not_known
    end
  else Move_not_known.

(** The same for a tab that the step made. It has a number from then on. *)
Definition after_a_new_tab (said : word) (listed downloads_read : bool) : moved :=
  if downloads_read then
    match said with
    | It_went_through => if listed then Done else Done_in_part
    | It_threw => Done_in_part
    | No_word => Move_not_known
    end
  else Done_in_part.

(** ---- A new tab that threw ---- *)

(** The tabs of the Space, by the id that the browser gave each. *)
Inductive tabs_read :=
  | Tabs (ids : list string)
  | Tabs_unread.

(** Asking ego for a new tab threw. It throws when it refuses, and nothing says
    that it cannot throw after it made the tab. The tabs were read before and
    after. *)
Definition after_a_new_tab_threw (before after : tabs_read) : told :=
  match before, after with
  | Tabs were, Tabs are =>
      if forallb (fun id => existsb (String.eqb id) were) are then Nothing_done else Not_known
  | Tabs _, Tabs_unread => Not_known
  | Tabs_unread, Tabs _ => Not_known
  | Tabs_unread, Tabs_unread => Not_known
  end.

(** ---- An edit inside the page ---- *)

(** The page's own script refused the edit. [effect_started] is its word on
    whether it had begun, when it gives one. *)
Definition after_a_page_refusal (effect_started : option bool) : told :=
  match effect_started with
  | Some false => Nothing_done
  | Some true => Not_known
  | None => Not_known
  end.

(** ---- Several steps in one command ---- *)

(** [finished_one]: a step with an effect ended well. [started_one]: a step with
    an effect was begun. *)
Inductive stopped :=
  | After_an_effect  (** Something was done, and the answer says what. *)
  | In_an_effect  (** An effect was begun and its end is not known. *)
  | Before_any_effect.

Definition after_a_stop (finished_one started_one : bool) : stopped :=
  if finished_one then After_an_effect
  else if started_one then In_an_effect
  else Before_any_effect.

(** The steps of a stopped command, in order. *)
Inductive step :=
  | A_look  (** A step without an effect. *)
  | An_effect (ended_well touched : bool).

Definition finished_one (steps : list step) : bool :=
  existsb (fun one => match one with An_effect ended_well _ => ended_well | A_look => false end) steps.
Definition started_one (steps : list step) : bool :=
  existsb (fun one => match one with An_effect _ _ => true | A_look => false end) steps.
Definition any_touched (steps : list step) : bool :=
  existsb (fun one => match one with An_effect _ touched => touched | A_look => false end) steps.

(** ---- Ending the whole task ---- *)

Inductive finishing :=
  | Working
  | End_not_known  (** The end was sent, and no answer settled it. *)
  | Ended.

(** The state is written before the end is sent, so a lost answer leaves
    [End_not_known]. *)
Definition when_the_end_is_sent : finishing := End_not_known.

Definition after_the_end_failed (how : run_end) : finishing :=
  if nothing_ran how then Working else End_not_known.

(** What a command needs of the task. *)
Inductive need :=
  | Only_facts  (** It asks about the browser or the Space, or repeats the end. *)
  | The_page.  (** It reads or acts on a Page, or changes who holds the Space. *)

Definition still_admitted (now : finishing) (wants : need) : bool :=
  match now with
  | Working => true
  | End_not_known | Ended => match wants with Only_facts => true | The_page => false end
  end.

(** Whether the end may be sent to ego. *)
Definition may_send_the_end (now : finishing) : bool :=
  match now with
  | Working => true
  | End_not_known => false
  | Ended => false
  end.

(** One task: ends are asked for one after another. Each entry is how the run
    ended, or [None] when ego confirmed. The number counts the runs in which ego
    may have ended the task. *)
Definition ask_to_end (at_ : finishing * nat) (how : option run_end) : finishing * nat :=
  let (now, sent) := at_ in
  if may_send_the_end now then
    match how with
    | None => (Ended, S sent)
    | Some failed => (after_the_end_failed failed, if nothing_ran failed then sent else S sent)
    end
  else at_.

(** ---- What a Keeper can count on ---- *)

(** "Nothing was done" is said only when the page was not touched. *)
Theorem nothing_done_is_true :
  forall what how,
    seen_as what how -> without_a_result how = Nothing_done -> was_touched what = false.
Proof.
  intros what how H. destruct H as [| | |touched|what Hwhat|what Hwhat]; cbn; intros E;
    try reflexivity; discriminate E.
Qed.

(** A run that touched the page and gave no result is said to be not known. *)
Theorem a_touched_page_is_never_denied :
  forall what how,
    seen_as what how -> was_touched what = true -> without_a_result how = Not_known.
Proof.
  intros what how H. destruct H as [| | |touched|what Hwhat|what Hwhat]; cbn; intros E;
    try reflexivity; discriminate E.
Qed.

(** What certainly did not run is not made into a doubt. *)
Theorem a_run_that_never_began_is_safe_to_repeat :
  without_a_result Never_started = Nothing_done
  /\ without_a_result Refused_before = Nothing_done
  /\ without_a_result Space_not_opened = Nothing_done.
Proof. repeat split. Qed.

(** A new tab is told to the caller whenever the script said how the move went,
    so no second tab is opened in its place. *)
Theorem a_new_tab_is_never_forgotten :
  forall said listed downloads_read,
    said <> No_word ->
    after_a_new_tab said listed downloads_read = Done
    \/ after_a_new_tab said listed downloads_read = Done_in_part.
Proof.
  intros [| |] [|] [|] H; cbn; auto. all: destruct (H eq_refl).
Qed.

(** When asking for a tab threw, "nothing was done" is said exactly when no tab
    is there that was not there before. A plain refusal keeps that answer. *)
Theorem a_tab_that_was_made_is_never_denied :
  forall before after,
    after_a_new_tab_threw before after = Nothing_done
    <-> exists were are, before = Tabs were /\ after = Tabs are /\ incl are were.
Proof.
  assert (L : forall were are,
    forallb (fun id => existsb (String.eqb id) were) are = true <-> incl are were).
  { intros were are. rewrite forallb_forall. split; intros H id Hin.
    - apply H in Hin. apply existsb_exists in Hin. destruct Hin as (other & Hin & E).
      apply String.eqb_eq in E. subst other. exact Hin.
    - apply existsb_exists. exists id. split; [apply H; exact Hin | apply String.eqb_refl]. }
  intros [were|] [are|]; unfold after_a_new_tab_threw;
    try (split; [discriminate | intros (x & y & Hx & Hy & _); discriminate]).
  split.
  - destruct (forallb (fun id => existsb (String.eqb id) were) are) eqn:E; [|discriminate].
    intros _. apply L in E. exists were, are. repeat split. exact E.
  - intros (x & y & Hx & Hy & H). injection Hx as <-. injection Hy as <-.
    apply L in H. rewrite H. reflexivity.
Qed.

Example a_tab_made_before_the_throw_is_told :
  after_a_new_tab_threw (Tabs ["T1"%string]) (Tabs ["T1"%string; "T2"%string]) = Not_known
  /\ after_a_new_tab_threw (Tabs ["T1"%string]) (Tabs ["T1"%string]) = Nothing_done.
Proof. split; reflexivity. Qed.

(** A step counts as done only when nothing threw and ego still lists the tab. *)
Theorem a_step_is_done_only_with_evidence :
  forall said listed downloads_read,
    after_a_move said listed downloads_read = Done
    \/ after_a_new_tab said listed downloads_read = Done ->
    said = It_went_through /\ listed = true /\ downloads_read = true.
Proof.
  intros [| |] [|] [|]; cbn; intros [H|H]; try discriminate H; repeat split.
Qed.

(** A stopped command says "nothing was done" only when no step of it touched
    the page, and never hides a step that ended well. *)
Theorem a_stopped_command_tells_the_truth :
  forall steps,
    (after_a_stop (finished_one steps) (started_one steps) = Before_any_effect -> any_touched steps = false)
    /\ (finished_one steps = true ->
        after_a_stop (finished_one steps) (started_one steps) = After_an_effect).
Proof.
  intros steps. split.
  - unfold after_a_stop. destruct (finished_one steps); [discriminate|].
    destruct (started_one steps) eqn:E; [discriminate|]. intros _.
    induction steps as [|[|well touched] rest IH]; [reflexivity | | discriminate E].
    cbn in E |- *. apply IH. exact E.
  - intros H. rewrite H. reflexivity.
Qed.

Lemma asking_again : forall asked now sent,
  may_send_the_end now = false -> fold_left ask_to_end asked (now, sent) = (now, sent).
Proof.
  induction asked as [|how rest IH]; intros now sent H; [reflexivity|].
  cbn [fold_left]. unfold ask_to_end at 2. rewrite H. apply IH. exact H.
Qed.

(** However often a task is asked to end, ego is asked again only while no
    earlier request can have ended it. *)
Theorem a_task_is_ended_at_most_once :
  forall asked, snd (fold_left ask_to_end asked (Working, 0)) <= 1.
Proof.
  assert (A : forall asked, snd (fold_left ask_to_end asked (Working, 0)) <= 1).
  { induction asked as [|how rest IH]; [cbn; auto|].
    cbn [fold_left]. unfold ask_to_end at 2. cbn [may_send_the_end].
    destruct how as [failed|].
    - unfold after_the_end_failed. destruct (nothing_ran failed); [exact IH|].
      rewrite asking_again; [cbn; auto | reflexivity].
    - rewrite asking_again; [cbn; auto | reflexivity]. }
  exact A.
Qed.

(** Once the end was sent, no command reaches a Page any more, unless the end
    certainly did not run. *)
Theorem no_page_after_the_end :
  forall how,
    still_admitted when_the_end_is_sent The_page = false
    /\ still_admitted Ended The_page = false
    /\ (still_admitted (after_the_end_failed how) The_page = true -> nothing_ran how = true).
Proof.
  intros how. repeat split. unfold after_the_end_failed.
  destruct (nothing_ran how); [reflexivity | intros H; discriminate H].
Qed.
