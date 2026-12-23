(** What is said of a browser command that did not succeed.

    A Keeper that hears "nothing was done" may send the command again. One that
    hears "not known" looks at the page first. So "nothing was done" may be said
    only when it is so, and a tab that was made must not be forgotten.

    The host starts a script in the process of ego and reads one answer line.
    The process can end at any point, and its line can be lost. *)

From Stdlib Require Import Bool List.
Import ListNotations.

(** What a caller is told. *)
Inductive phase :=
  | Nothing_done  (** The page was not touched. *)
  | Partly_done  (** Something was done, and the answer says what. *)
  | Not_known.  (** Look before the next step. Never send it again. *)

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

Definition without_a_result (how : run_end) : phase :=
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

(** [listed]: ego lists the tab after the step. [downloads_read]: what the tab
    downloaded meanwhile could be read. [None]: the step succeeded. *)
Definition after_a_move (said : word) (listed downloads_read : bool) : option phase :=
  if downloads_read then
    match said with
    | It_went_through => if listed then None else Some Not_known
    | It_threw => if listed then Some Partly_done else Some Not_known
    | No_word => Some Not_known
    end
  else Some Not_known.

(** The same for a tab that the step made. It has a number from then on. *)
Definition after_a_new_tab (said : word) (listed downloads_read : bool) : option phase :=
  if downloads_read then
    match said with
    | It_went_through => if listed then None else Some Partly_done
    | It_threw => Some Partly_done
    | No_word => Some Not_known
    end
  else Some Partly_done.

(** ---- An edit inside the page ---- *)

(** The page's own script refused the edit. [effect_started] is its word on
    whether it had begun, when it gives one. *)
Definition after_a_page_refusal (effect_started : option bool) : phase :=
  match effect_started with
  | Some false => Nothing_done
  | Some true => Not_known
  | None => Not_known
  end.

(** ---- Several steps in one command ---- *)

(** [finished_one]: a step with an effect ended well. [started_one]: a step with
    an effect was begun. *)
Definition after_a_stop (finished_one started_one : bool) : phase :=
  if finished_one then Partly_done
  else if started_one then Not_known
  else Nothing_done.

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

(** After a move was sent, a failure never says that nothing was done. *)
Theorem a_move_that_was_sent_is_never_denied :
  forall said listed downloads_read,
    after_a_move said listed downloads_read <> Some Nothing_done
    /\ after_a_new_tab said listed downloads_read <> Some Nothing_done.
Proof. intros [| |] [|] [|]; split; discriminate. Qed.

(** A new tab is told to the caller whenever the script said how the move went,
    so no second tab is opened in its place. *)
Theorem a_new_tab_is_never_forgotten :
  forall said listed downloads_read,
    said <> No_word ->
    after_a_new_tab said listed downloads_read = None
    \/ after_a_new_tab said listed downloads_read = Some Partly_done.
Proof.
  intros [| |] [|] [|] H; cbn; auto. all: destruct (H eq_refl).
Qed.

(** A step counts as done only when nothing threw and ego still lists the tab. *)
Theorem a_step_is_done_only_with_evidence :
  forall said listed downloads_read,
    after_a_move said listed downloads_read = None
    \/ after_a_new_tab said listed downloads_read = None ->
    said = It_went_through /\ listed = true /\ downloads_read = true.
Proof.
  intros [| |] [|] [|]; cbn; intros [H|H]; try discriminate H; repeat split.
Qed.

(** A stopped command says "nothing was done" only when no step of it touched
    the page, and never hides a step that ended well. *)
Theorem a_stopped_command_tells_the_truth :
  forall steps,
    (after_a_stop (finished_one steps) (started_one steps) = Nothing_done -> any_touched steps = false)
    /\ (finished_one steps = true ->
        after_a_stop (finished_one steps) (started_one steps) = Partly_done).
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
