(** What is said of a browser command that did not succeed.

    A Keeper that hears "nothing was done" may send the command again. One that
    hears "not known" looks at the page first. So "nothing was done" may be said
    only when it is so, and a tab that was made must not be forgotten.

    The host starts a script in the process of ego and reads one answer line.
    The process can end at any point, and its line can be lost.

    A task ends the same way: by an answer, by ego's list of Spaces, or without
    a word. So does a claim of a Space that the operator holds. The last part
    says how long the connection of a task is offered to a caller. *)

From Stdlib Require Import Bool List String.
Import ListNotations.

(** ---- A run that gave no result ---- *)

Inductive run_end :=
  | Never_started  (** The process was not started. *)
  | Refused_before  (** The script said that it stopped before it acted. *)
  | Space_not_opened  (** Ego did not open the Space, so the body did not run. *)
  | Process_left  (** It ended by itself before it answered. *)
  | Cut_off  (** It was ended, ran out of time, or its end was not seen. *)
  | Not_readable  (** Its answer is outside the frame. *)
  | Threw.  (** Something threw while the body ran. *)

Definition nothing_ran (how : run_end) : bool :=
  match how with
  | Never_started | Refused_before | Space_not_opened => true
  | Process_left | Cut_off | Not_readable | Threw => false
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
  | It_left_without_a_word : forall what, what <> No_process -> seen_as what Process_left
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

(** [closed]: ego closed the Space with its task. A Space that is not closed
    went to the operator, with the Pages that were kept. [its]: what the host
    keeps of the answer. *)
Inductive finishing (receipt : Type) :=
  | Working
  | End_not_known  (** The end was sent, and no answer settled it. *)
  | Ended (closed : bool) (its : receipt).
Arguments Working {receipt}.
Arguments End_not_known {receipt}.
Arguments Ended {receipt} closed its.

(** The state is written before the end is sent, so a lost answer leaves
    [End_not_known]. *)
Definition when_the_end_is_sent {receipt : Type} : finishing receipt := End_not_known.

Definition after_the_end_failed {receipt : Type} (how : run_end) : finishing receipt :=
  if nothing_ran how then Working else End_not_known.

(** What a command needs of the task. *)
Inductive need :=
  | Only_facts  (** It asks about the browser or the Space, or repeats the end. *)
  | The_page.  (** It reads or acts on a Page, or changes who holds the Space. *)

Definition still_admitted {receipt : Type} (now : finishing receipt) (wants : need) : bool :=
  match now with
  | Working => true
  | End_not_known | Ended _ _ => match wants with Only_facts => true | The_page => false end
  end.

(** Whether the end may be sent to ego. *)
Definition may_send_the_end {receipt : Type} (now : finishing receipt) : bool :=
  match now with
  | Working => true
  | End_not_known => false
  | Ended _ _ => false
  end.

(** One request to end the task. *)
Inductive end_run (receipt : Type) :=
  | Confirmed (closed : bool) (its : receipt)
  | No_result (how : run_end).
Arguments Confirmed {receipt} closed its.
Arguments No_result {receipt} how.

Definition after_the_end {receipt : Type} (run : end_run receipt) : finishing receipt :=
  match run with
  | Confirmed closed its => Ended closed its
  | No_result how => after_the_end_failed how
  end.

(** Whether ego may have ended the task in that run. *)
Definition may_have_ended {receipt : Type} (run : end_run receipt) : bool :=
  match run with
  | Confirmed _ _ => true
  | No_result how => negb (nothing_ran how)
  end.

(** One task: ends are asked for one after another. The number counts the runs in
    which ego may have ended the task. *)
Definition ask_to_end {receipt : Type} (at_ : finishing receipt * nat) (run : end_run receipt)
    : finishing receipt * nat :=
  let (now, sent) := at_ in
  if may_send_the_end now then (after_the_end run, if may_have_ended run then S sent else sent)
  else at_.

(** ---- Claiming a Space that the operator holds ---- *)

(** The one run that asks ego for the Space. [as_asked]: ego answered with the
    Space that was asked for, and the agent holds it now. [its]: the Space in
    that answer. *)
Inductive claim_run (space : Type) :=
  | Ego_answered (as_asked : bool) (its : space)
  | No_answer (how : run_end).
Arguments Ego_answered {space} as_asked its.
Arguments No_answer {space} how.

Inductive claimed (space : Type) :=
  | Claimed (its : space)
  | Not_confirmed (what : told).
Arguments Claimed {space} its.
Arguments Not_confirmed {space} what.

(** An answer about another Space or another holder does not say what the claim
    did. *)
Definition after_a_claim {space : Type} (run : claim_run space) : claimed space :=
  match run with
  | Ego_answered as_asked its => if as_asked then Claimed its else Not_confirmed Not_known
  | No_answer how => Not_confirmed (without_a_result how)
  end.

(** Whether ego's list is read again after a claim that was not confirmed. The
    worker publishes why nobody serves the Space, and a take_over can be asked
    while it does. A claim that may have run can have made that reason wrong. So
    the reason goes, and nobody can ask for a second claim before the worker has
    started again. *)
Definition is_looked_up_again (what : told) : bool :=
  match what with
  | Nothing_done => false
  | Not_known => true
  end.

(** ---- How long a connection is offered ---- *)

(** What is known of ego's list of Spaces when a command is over. *)
Inductive sighting :=
  | Listed_as_the_agents  (** Also while a person holds it for a hand-over. *)
  | Listed_as_the_operators  (** Its task is over. Only a claim brings it back. *)
  | No_longer_listed
  | Not_learned.  (** The list was not read, or could not be. *)

(** Whether ego's list is read after a run that gave no result, to learn who has
    the Space now. One that is gone does not open. A process that left may have
    met one whose task is over. The other ends have another reason as a rule. *)
Definition is_followed_by_a_look (how : run_end) : bool :=
  match how with
  | Space_not_opened | Process_left => true
  | Never_started | Refused_before | Cut_off | Not_readable | Threw => false
  end.

(** What becomes of the connection after the command. *)
Inductive fate :=
  | Goes_on
  | Its_space_is_gone
  | Its_space_is_the_operators
  | Its_end_is_not_known.

(** An end that ego confirmed says itself where the Space went. *)
Definition after_a_command {receipt : Type} (now : finishing receipt) (seen : sighting) : fate :=
  match now with
  | Ended closed _ => if closed then Its_space_is_gone else Its_space_is_the_operators
  | Working =>
      match seen with
      | Listed_as_the_agents | Not_learned => Goes_on
      | Listed_as_the_operators => Its_space_is_the_operators
      | No_longer_listed => Its_space_is_gone
      end
  | End_not_known =>
      match seen with
      | Listed_as_the_agents | Not_learned => Its_end_is_not_known
      | Listed_as_the_operators => Its_space_is_the_operators
      | No_longer_listed => Its_space_is_gone
      end
  end.

(** One command: the end it asked for, if it did, and what was known of ego's
    list when it was over. *)
Record command (receipt : Type) := { asks_to_end : option (end_run receipt); seen : sighting }.
Arguments asks_to_end {receipt}. Arguments seen {receipt}.

(** The one connection of a worker. A caller that asks for the Space is given the
    connection that the worker lists. *)
Inductive connection (receipt : Type) :=
  | Listed (now : finishing receipt)
  | Over (why : fate).
Arguments Listed {receipt} now. Arguments Over {receipt} why.

Section Life.
Context {receipt : Type}.
Variable rule : finishing receipt -> sighting -> fate.

Definition task_after (now : finishing receipt) (one : command receipt) : finishing receipt :=
  match asks_to_end one with
  | Some run => if may_send_the_end now then after_the_end run else now
  | None => now
  end.

Definition serve_one (at_ : connection receipt) (one : command receipt) : connection receipt :=
  match at_ with
  | Over why => Over why
  | Listed now =>
      let next := task_after now one in
      match rule next (seen one) with
      | Goes_on => Listed next
      | Its_space_is_gone => Over Its_space_is_gone
      | Its_space_is_the_operators => Over Its_space_is_the_operators
      | Its_end_is_not_known => Over Its_end_is_not_known
      end
  end.

(** From the opening of the Space, one command after another. *)
Definition life_under (commands : list (command receipt)) : connection receipt :=
  fold_left serve_one commands (Listed Working).
End Life.

Definition life {receipt : Type} (commands : list (command receipt)) : connection receipt :=
  life_under after_a_command commands.

(** ---- What a Keeper can count on ---- *)

(** "Nothing was done" is said only when the page was not touched. *)
Theorem nothing_done_is_true :
  forall what how,
    seen_as what how -> without_a_result how = Nothing_done -> was_touched what = false.
Proof.
  intros what how H. destruct H as [| | |touched|what Hwhat|what Hwhat|what Hwhat]; cbn; intros E;
    try reflexivity; discriminate E.
Qed.

(** A run that touched the page and gave no result is said to be not known. *)
Theorem a_touched_page_is_never_denied :
  forall what how,
    seen_as what how -> was_touched what = true -> without_a_result how = Not_known.
Proof.
  intros what how H. destruct H as [| | |touched|what Hwhat|what Hwhat|what Hwhat]; cbn; intros E;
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

Lemma asking_again : forall (receipt : Type) (asked : list (end_run receipt)) now sent,
  may_send_the_end now = false -> fold_left ask_to_end asked (now, sent) = (now, sent).
Proof.
  intros receipt. induction asked as [|run rest IH]; intros now sent H; [reflexivity|].
  cbn [fold_left]. unfold ask_to_end at 2. rewrite H. apply IH. exact H.
Qed.

(** However often a task is asked to end, ego is asked again only while no
    earlier request can have ended it. *)
Theorem a_task_is_ended_at_most_once :
  forall (receipt : Type) (asked : list (end_run receipt)),
    snd (fold_left ask_to_end asked (Working, 0)) <= 1.
Proof.
  intros receipt. induction asked as [|run rest IH]; [cbn; auto|].
  cbn [fold_left]. unfold ask_to_end at 2. cbn [may_send_the_end].
  destruct run as [closed its|how]; cbn [after_the_end may_have_ended].
  - rewrite asking_again; [cbn; auto | reflexivity].
  - unfold after_the_end_failed. destruct (nothing_ran how); cbn [negb]; [exact IH|].
    rewrite asking_again; [cbn; auto | reflexivity].
Qed.

(** Once the end was sent, no command reaches a Page any more, unless the end
    certainly did not run. *)
Theorem no_page_after_the_end :
  forall (receipt : Type) (closed : bool) (its : receipt) how,
    still_admitted (@when_the_end_is_sent receipt) The_page = false
    /\ still_admitted (Ended closed its) The_page = false
    /\ (still_admitted (@after_the_end_failed receipt how) The_page = true -> nothing_ran how = true).
Proof.
  intros receipt closed its how. repeat split. unfold after_the_end_failed.
  destruct (nothing_ran how); [reflexivity | intros H; discriminate H].
Qed.

(** ---- From the opening of a Space to its end ---- *)

(** The command says nothing against the Space: ego lists it with the agent or
    was not asked, and no end was sent that ego may have carried out. *)
Definition leaves_it_open {receipt : Type} (one : command receipt) : Prop :=
  (seen one = Listed_as_the_agents \/ seen one = Not_learned)
  /\ forall run, asks_to_end one = Some run -> may_have_ended run = false.

(** What the command showed when it ended the connection for that reason. *)
Definition shows {receipt : Type} (why : fate) (one : command receipt) : Prop :=
  match why with
  | Goes_on => False
  | Its_space_is_gone =>
      seen one = No_longer_listed \/ exists its, asks_to_end one = Some (Confirmed true its)
  | Its_space_is_the_operators =>
      seen one = Listed_as_the_operators \/ exists its, asks_to_end one = Some (Confirmed false its)
  | Its_end_is_not_known =>
      (seen one = Listed_as_the_agents \/ seen one = Not_learned)
      /\ exists how, asks_to_end one = Some (No_result how) /\ nothing_ran how = false
  end.

Lemma one_more_command : forall (receipt : Type) (one : command receipt),
  (leaves_it_open one /\ serve_one after_a_command (Listed Working) one = Listed Working)
  \/ exists why, shows why one /\ serve_one after_a_command (Listed Working) one = Over why.
Proof.
  intros receipt [[[closed its|how]|] what]; unfold leaves_it_open, serve_one, task_after;
    cbn [asks_to_end seen may_send_the_end after_the_end].
  - right. destruct closed; [exists Its_space_is_gone | exists Its_space_is_the_operators];
      (split; [right; exists its; reflexivity | reflexivity]).
  - unfold after_the_end_failed. destruct (nothing_ran how) eqn:E.
    + destruct what; cbn [after_a_command].
      * left. split; [split; [left; reflexivity|] | reflexivity].
        intros run H. injection H as <-. cbn. rewrite E. reflexivity.
      * right. exists Its_space_is_the_operators. split; [left; reflexivity | reflexivity].
      * right. exists Its_space_is_gone. split; [left; reflexivity | reflexivity].
      * left. split; [split; [right; reflexivity|] | reflexivity].
        intros run H. injection H as <-. cbn. rewrite E. reflexivity.
    + right. destruct what; cbn [after_a_command].
      * exists Its_end_is_not_known. split; [|reflexivity].
        split; [left; reflexivity | exists how; split; [reflexivity | exact E]].
      * exists Its_space_is_the_operators. split; [left; reflexivity | reflexivity].
      * exists Its_space_is_gone. split; [left; reflexivity | reflexivity].
      * exists Its_end_is_not_known. split; [|reflexivity].
        split; [right; reflexivity | exists how; split; [reflexivity | exact E]].
  - destruct what; cbn [after_a_command].
    + left. split; [split; [left; reflexivity | intros run H; discriminate H] | reflexivity].
    + right. exists Its_space_is_the_operators. split; [left; reflexivity | reflexivity].
    + right. exists Its_space_is_gone. split; [left; reflexivity | reflexivity].
    + left. split; [split; [right; reflexivity | intros run H; discriminate H] | reflexivity].
Qed.

Lemma what_ends_it_does_not_leave_it_open : forall (receipt : Type) (one : command receipt) why,
  shows why one -> leaves_it_open one -> False.
Proof.
  intros receipt one why H (Seen & Sent). destruct why; cbn [shows] in H.
  - exact H.
  - destruct H as [H | (its & H)].
    + rewrite H in Seen. destruct Seen as [Seen|Seen]; discriminate Seen.
    + discriminate (Sent _ H).
  - destruct H as [H | (its & H)].
    + rewrite H in Seen. destruct Seen as [Seen|Seen]; discriminate Seen.
    + discriminate (Sent _ H).
  - destruct H as (_ & how & H & E). specialize (Sent _ H). cbn in Sent. rewrite E in Sent. discriminate Sent.
Qed.

Lemma over_is_over : forall (receipt : Type) (rule : finishing receipt -> sighting -> fate) commands why,
  fold_left (serve_one rule) commands (Over why) = Over why.
Proof. intros receipt rule commands why. induction commands as [|one rest IH]; [reflexivity | exact IH]. Qed.

(** A caller is offered a connection only while a Page can be reached in it and
    its task has not been ended. A finished one is offered to nobody. *)
Theorem a_listed_connection_can_be_worked_in :
  forall (receipt : Type) (commands : list (command receipt)) now,
    life commands = Listed now ->
    still_admitted now The_page = true /\ may_send_the_end now = true.
Proof.
  intros receipt commands now. unfold life, life_under.
  induction commands as [|one rest IH]; cbn [fold_left]; intros H.
  - injection H as <-. split; reflexivity.
  - destruct (one_more_command _ one) as [(_ & E) | (why & _ & E)]; rewrite E in H.
    + exact (IH H).
    + rewrite over_is_over in H. discriminate H.
Qed.

(** A connection stays as long as nothing speaks against its Space. One that
    somebody uses, or whose list could not be read, is not taken away. *)
Theorem a_connection_stays_until_something_ended_it :
  forall (receipt : Type) (commands : list (command receipt)),
    (exists now, life commands = Listed now) <-> Forall leaves_it_open commands.
Proof.
  intros receipt commands. unfold life, life_under.
  induction commands as [|one rest IH]; cbn [fold_left].
  - split; [intros _; constructor | intros _; exists Working; reflexivity].
  - destruct (one_more_command _ one) as [(Open & E) | (why & Shown & E)]; rewrite E.
    + rewrite IH. split; [intros H; constructor; assumption | intros H; inversion H; assumption].
    + rewrite over_is_over. split.
      * intros (now & H). discriminate H.
      * intros H. inversion H as [|? ? Open _]. subst. destruct (what_ends_it_does_not_leave_it_open _ _ _ Shown Open).
Qed.

(** The reason that is published is the one that the ending command showed. *)
Theorem a_connection_ends_for_the_reason_it_gives :
  forall (receipt : Type) (commands : list (command receipt)) why,
    life commands = Over why ->
    exists before one after,
      commands = before ++ one :: after /\ Forall leaves_it_open before /\ shows why one.
Proof.
  intros receipt commands why. unfold life, life_under.
  induction commands as [|one rest IH]; cbn [fold_left]; intros H; [discriminate H|].
  destruct (one_more_command _ one) as [(Open & E) | (its & Shown & E)]; rewrite E in H.
  - destruct (IH H) as (before & last & after & -> & All & Shown).
    exists (one :: before), last, after. split; [reflexivity|]. split; [constructor; assumption | exact Shown].
  - rewrite over_is_over in H. injection H as <-.
    exists [], one, rest. split; [reflexivity|]. split; [constructor | exact Shown].
Qed.

(** What is known of ego's list after a run that ended so. [listed]: what the
    list says when it is read. *)
Definition known_after (how : run_end) (listed : sighting) : sighting :=
  if is_followed_by_a_look how then listed else Not_learned.

(** How a step ends on a Space that the agent does not have any more. The first
    two were measured (E11 and E1 in docs/rfc/browser-ego-spaces-measurements.md).
    In the last one ego went away and came back without the Space. The script can
    also refuse a Space that the operator has. That is not counted here: it
    refuses for other reasons too, and the connection stays until the next look. *)
Inductive ends_on_a_lost_space : sighting -> run_end -> Prop :=
  | A_space_that_is_gone_stays_shut : ends_on_a_lost_space No_longer_listed Space_not_opened
  | A_task_that_is_over_ends_the_process : ends_on_a_lost_space Listed_as_the_operators Process_left
  | So_does_ego_when_it_goes_away : ends_on_a_lost_space No_longer_listed Process_left.

(** A step that meets a Space which the agent lost is the last one on its
    connection, also when the step was the end of the task. No later command
    meets the same. ego's list has to be read for it. *)
Theorem a_lost_space_is_met_once :
  forall (receipt : Type) (commands : list (command receipt)) now lost how asked,
    life commands = Listed now -> ends_on_a_lost_space lost how ->
    asked = None \/ asked = Some (No_result how) ->
    exists why, life (commands ++ [{| asks_to_end := asked; seen := known_after how lost |}]) = Over why.
Proof.
  intros receipt commands now lost how asked L Lost Asked.
  destruct (a_listed_connection_can_be_worked_in _ _ _ L) as (_ & Open).
  destruct now as [| |closed its]; try discriminate Open.
  unfold life, life_under in *. rewrite fold_left_app, L. cbn [fold_left].
  destruct Lost, Asked as [-> | ->]; cbn; eexists; reflexivity.
Qed.

(** The operator ended the task. The process of the next step leaves, and the
    look ends the connection. Without the look the connection stays, and every
    later step meets the same. *)
Example a_task_that_the_operator_ended :
  life [ {| asks_to_end := None; seen := known_after Process_left Listed_as_the_operators |} ]
    = @Over unit Its_space_is_the_operators
  /\ life [ {| asks_to_end := None; seen := Not_learned |} ] = @Listed unit Working.
Proof. split; reflexivity. Qed.

(** One life: a page is worked on, an end is refused before it ran, ego's list is
    read, and the task ends. *)
Example from_the_opening_to_the_end :
  life [ {| asks_to_end := None; seen := Not_learned |};
         {| asks_to_end := Some (No_result Refused_before); seen := Not_learned |};
         {| asks_to_end := None; seen := Listed_as_the_agents |};
         {| asks_to_end := Some (Confirmed true tt); seen := Not_learned |} ]
  = Over Its_space_is_gone.
Proof. reflexivity. Qed.

(** A worker that asks only ego's list keeps offering a connection whose task it
    ended itself, and no Page can be reached in it. *)
Example the_list_alone_offers_a_finished_connection :
  let by_the_list := fun (_ : finishing unit) (seen : sighting) =>
    match seen with
    | No_longer_listed => Its_space_is_gone
    | Listed_as_the_agents | Listed_as_the_operators | Not_learned => Goes_on
    end in
  life_under by_the_list [ {| asks_to_end := Some (Confirmed true tt); seen := Not_learned |} ]
    = Listed (Ended true tt)
  /\ still_admitted (Ended true tt) The_page = false.
Proof. split; reflexivity. Qed.
