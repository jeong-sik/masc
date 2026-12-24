(** A command that goes on after its turn, and the one receipt it owes.

    [Keeper_msg_async] keeps two files for such a run. The open record says
    that a receipt is owed, and whether the command was handed over. The end
    record says how the run ended. A run is settled in one order: save the
    end, write the receipt, remove the open record.

    The worker that just finished, the maintenance pulse and the start of the
    server all settle through [Keeper_msg_async_settlement], and all three take
    the end from [end_to_settle].

    A save can fail. It can also land without being confirmed
    ([Keeper_fs.durable_write_error] with [renamed]): its bytes can be read
    now, and a power loss can take them back. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** What this server process holds about a run. [Ended_here] is an end the
    worker reached and nobody has saved yet. *)
Inductive worker (E : Type) :=
  | No_worker
  | Working
  | Ended_here (e : E).
Arguments No_worker {E}.
Arguments Working {E}.
Arguments Ended_here {E} e.

(** The end a run is settled with, or [None] while its worker runs.

    [opened] is what the open record says and [saved] what the end record
    says. A saved end comes before the one this process holds, because a
    receipt may already say it. With neither, the worker is gone, and [absence]
    says what the open record alone can tell. *)
Definition end_to_settle {S E : Type} (absence : S -> E)
    (w : worker E) (opened : S) (saved : option E) : option E :=
  match w with
  | Working => None
  | No_worker =>
    match saved with
    | Some e => Some e
    | None => Some (absence opened)
    end
  | Ended_here e =>
    match saved with
    | Some earlier => Some earlier
    | None => Some e
    end
  end.

Section Run.
Variable answer : Type.

(** The open record: accepted, or handed over to the sandbox. *)
Inductive opened := Not_handed_over | Handed_over.

(** How a run ended. [Cut_off] leaves the effect of the command unknown. *)
Inductive ending :=
  | Answered (a : answer)
  | Never_started
  | Cut_off.

(** A run without a worker and without a saved end. *)
Definition absence (o : opened) : ending :=
  match o with
  | Not_handed_over => Never_started
  | Handed_over => Cut_off
  end.

(** One write of a file. *)
Inductive save := Kept | Unsure | Failed.

(** The end record. [Maybe] can be read and is not confirmed. *)
Inductive end_file := No_end | Maybe (e : ending) | Sure (e : ending).

Definition read_end (f : end_file) : option ending :=
  match f with
  | No_end => None
  | Maybe e | Sure e => Some e
  end.

Record run := {
  holds : worker ending;
  owes : option opened;   (* the open record, [None] once it is removed *)
  ended : end_file;
  handed : bool;          (* the sandbox has been given the command *)
  told : list ending      (* the receipts written, the newest first *)
}.

Definition accepted : run :=
  {| holds := Working; owes := Some Not_handed_over; ended := No_end;
     handed := false; told := [] |}.

(** - [Starts s]: the worker saves [Handed_over], and hands the command over
      only when that save is confirmed.
    - [Worker_ends (Some a)]: the command came back with [a].
      [Worker_ends None]: the worker was cut, or raised.
    - [Settles s written removed]: one pass over the run. [s] is the save of
      the end. The receipt and the removal follow only what went well before
      them.
    - [Server_stops lost back]: the process is gone. After a power loss,
      [lost] takes an unconfirmed end away and [back] shows the open record as
      it was last confirmed. *)
Inductive event :=
  | Starts (s : save)
  | Worker_ends (a : option answer)
  | Settles (s : save) (written removed : bool)
  | Server_stops (lost back : bool).

Definition the_end (a : option answer) : ending :=
  match a with
  | Some a => Answered a
  | None => Cut_off
  end.

Definition starts (r : run) (s : save) : run :=
  match holds r, handed r with
  | Working, false =>
    match s with
    | Kept => {| holds := Working; owes := Some Handed_over; ended := ended r;
                 handed := true; told := told r |}
    | Unsure => {| holds := Ended_here Never_started; owes := Some Handed_over;
                   ended := ended r; handed := false; told := told r |}
    | Failed => {| holds := Ended_here Never_started; owes := owes r;
                   ended := ended r; handed := false; told := told r |}
    end
  | _, _ => r
  end.

Definition worker_ends (r : run) (a : option answer) : run :=
  match holds r, handed r with
  | Working, true => {| holds := Ended_here (the_end a); owes := owes r;
                        ended := ended r; handed := true; told := told r |}
  | _, _ => r
  end.

Definition settles (r : run) (s : save) (written removed : bool) : run :=
  match owes r with
  | None => r
  | Some o =>
    match end_to_settle absence (holds r) o (read_end (ended r)) with
    | None => r
    | Some e =>
      match s with
      | Failed => r
      | Unsure =>
        {| holds := holds r; owes := owes r;
           ended := match ended r with Sure f => Sure f | No_end | Maybe _ => Maybe e end;
           handed := handed r; told := told r |}
      | Kept =>
        {| holds := No_worker;
           owes := if written && removed then None else owes r;
           ended := Sure e; handed := handed r;
           told := if written then e :: told r else told r |}
      end
    end
  end.

Definition server_stops (r : run) (lost back : bool) : run :=
  {| holds := No_worker;
     owes := if back
             then Some (if handed r then Handed_over else Not_handed_over)
             else owes r;
     ended := match ended r with
              | Maybe e => if lost then No_end else Maybe e
              | No_end => No_end
              | Sure e => Sure e
              end;
     handed := handed r; told := told r |}.

Definition after (r : run) (e : event) : run :=
  match e with
  | Starts s => starts r s
  | Worker_ends a => worker_ends r a
  | Settles s written removed => settles r s written removed
  | Server_stops lost back => server_stops r lost back
  end.

Definition history (h : list event) : run := fold_left after h accepted.

(** ** What holds after every history *)

Record sound (r : run) : Prop := {
  told_is_saved : forall e, In e (told r) -> ended r = Sure e;
  removed_after_telling : owes r = None -> told r <> [];
  handed_is_recorded : handed r = true -> owes r <> Some Not_handed_over;
  a_worker_has_no_end :
    holds r = Working -> ended r = No_end /\ owes r <> None;
  a_held_start_is_right : holds r = Ended_here Never_started -> handed r = false;
  a_saved_start_is_right :
    read_end (ended r) = Some Never_started -> handed r = false
}.

Lemma accepted_is_sound : sound accepted.
Proof. split; cbn; intros; try discriminate; try contradiction. split; [reflexivity|discriminate]. Qed.

Lemma decided_start_is_right r o e :
  sound r -> owes r = Some o ->
  end_to_settle absence (holds r) o (read_end (ended r)) = Some e ->
  e = Never_started -> handed r = false.
Proof.
  intros S O D ->. unfold end_to_settle in D.
  destruct (holds r) as [| |f] eqn:H; [|discriminate|].
  - destruct (read_end (ended r)) as [g|] eqn:R.
    + injection D as ->. exact (a_saved_start_is_right _ S R).
    + injection D as D. destruct o; [|discriminate].
      destruct (handed r) eqn:G; [|reflexivity].
      exfalso. exact (handed_is_recorded _ S G O).
  - destruct (read_end (ended r)) as [g|] eqn:R.
    + injection D as ->. exact (a_saved_start_is_right _ S R).
    + injection D as ->. exact (a_held_start_is_right _ S H).
Qed.

(** An end that a receipt already says is the end of every later pass. *)
Lemma decided_end_is_the_told_one r o e f :
  sound r -> end_to_settle absence (holds r) o (read_end (ended r)) = Some e ->
  In f (told r) -> e = f.
Proof.
  intros S D T. rewrite (told_is_saved _ S _ T) in D. cbn in D.
  destruct (holds r); [|discriminate|]; injection D as <-; reflexivity.
Qed.

Lemma every_step_stays_sound r e : sound r -> sound (after r e).
Proof.
  intros S. destruct e as [s|a|s written removed|lost back]; cbn [after].
  - unfold starts. destruct (holds r) eqn:H, (handed r) eqn:G; try exact S.
    destruct (a_worker_has_no_end _ S H) as [N O].
    assert (T : forall e, ~ In e (told r))
      by (intros e I; rewrite (told_is_saved _ S _ I) in N; discriminate).
    destruct s; split; cbn; intros; try discriminate; try reflexivity;
      try (exfalso; eapply T; eassumption);
      try (split; [exact N|discriminate]).
    + rewrite N in *. discriminate.
    + exfalso. exact (O H0).
  - unfold worker_ends. destruct (holds r) eqn:H, (handed r) eqn:G; try exact S.
    split; cbn; intros; try discriminate.
    + exact (told_is_saved _ S _ H0).
    + exact (removed_after_telling _ S H0).
    + exact (handed_is_recorded _ S G).
    + destruct a; discriminate.
    + destruct (a_worker_has_no_end _ S H) as [N _]. rewrite N in *. discriminate.
  - unfold settles. destruct (owes r) as [o|] eqn:O; [|exact S].
    destruct (end_to_settle absence (holds r) o (read_end (ended r))) as [e|] eqn:D;
      [|exact S].
    destruct s; [| |exact S].
    + split; cbn; intros.
      * destruct written.
        -- destruct H as [<- | I]; [reflexivity|].
           rewrite (decided_end_is_the_told_one _ _ _ _ S D I). reflexivity.
        -- rewrite (decided_end_is_the_told_one _ _ _ _ S D H). reflexivity.
      * destruct written; [discriminate|]. cbn in H. discriminate.
      * destruct (written && removed); [discriminate|].
        rewrite <- O. exact (handed_is_recorded _ S H).
      * discriminate.
      * discriminate.
      * injection H as ->. exact (decided_start_is_right _ _ _ S O D eq_refl).
    + assert (W : holds r <> Working)
        by (intro H; rewrite H in D; discriminate).
      split; cbn; intros.
      * rewrite (told_is_saved _ S _ H). reflexivity.
      * discriminate.
      * rewrite <- O. exact (handed_is_recorded _ S H).
      * contradiction.
      * exact (a_held_start_is_right _ S H).
      * destruct (ended r) as [|f|f] eqn:E; cbn in H; injection H as ->.
        -- rewrite <- E in D. exact (decided_start_is_right _ _ _ S O D eq_refl).
        -- rewrite <- E in D. exact (decided_start_is_right _ _ _ S O D eq_refl).
        -- apply (a_saved_start_is_right _ S). rewrite E. reflexivity.
  - unfold server_stops. split; cbn; intros; try discriminate.
    + rewrite (told_is_saved _ S _ H). reflexivity.
    + destruct back; [discriminate|]. exact (removed_after_telling _ S H).
    + destruct back.
      * rewrite H. discriminate.
      * exact (handed_is_recorded _ S H).
    + apply (a_saved_start_is_right _ S).
      destruct (ended r) as [|f|f]; [exact H| |exact H].
      destruct lost; [discriminate|exact H].
Qed.

Lemma sound_from h : forall r, sound r -> sound (fold_left after h r).
Proof.
  induction h as [|e h IH]; intros r S; [exact S|].
  cbn. apply IH, every_step_stays_sound, S.
Qed.

Lemma every_history_is_sound h : sound (history h).
Proof. exact (sound_from h accepted accepted_is_sound). Qed.

(** All receipts of a run say the same end, however often a crash, a failed
    write or a power loss had it told again. *)
Theorem a_run_tells_one_story h e f :
  In e (told (history h)) -> In f (told (history h)) -> e = f.
Proof.
  intros A B. pose proof (every_history_is_sound h) as S.
  pose proof (told_is_saved _ S _ A) as X. rewrite (told_is_saved _ S _ B) in X.
  injection X as ->. reflexivity.
Qed.

(** The open record is the debt. Once it is gone the receipt was written, so
    a reader that finds only the end record knows that nothing more comes. *)
Theorem what_owes_nothing_was_told h :
  owes (history h) = None -> told (history h) <> [].
Proof. exact (removed_after_telling _ (every_history_is_sound h)). Qed.

Theorem a_running_command_is_left_alone r s written removed :
  holds r = Working -> settles r s written removed = r.
Proof. intros H. unfold settles. rewrite H. destruct (owes r); reflexivity. Qed.

(** ** Where each receipt comes from *)

Definition comes_from (h : list event) (e : ending) : Prop :=
  match e with
  | Answered a => In (Worker_ends (Some a)) h
  | Never_started => True
  | Cut_off =>
    In (Worker_ends None) h \/ exists lost back, In (Server_stops lost back) h
  end.

Lemma comes_from_later h k e : comes_from h e -> comes_from (h ++ k) e.
Proof.
  destruct e as [a| |]; cbn; intros H.
  - apply in_or_app. left. exact H.
  - exact I.
  - destruct H as [H|(l & b & H)];
      [left|right; exists l, b]; apply in_or_app; left; exact H.
Qed.

Record traced (h : list event) (r : run) : Prop := {
  held_end_is_traced : forall e, holds r = Ended_here e -> comes_from h e;
  saved_end_is_traced : forall e, read_end (ended r) = Some e -> comes_from h e;
  a_lost_worker_is_traced :
    holds r = No_worker -> told r = [] -> read_end (ended r) = None ->
    exists lost back, In (Server_stops lost back) h
}.

Lemma every_history_is_traced h : traced h (history h).
Proof.
  induction h as [|e h IH] using rev_ind.
  - split; cbn; intros; discriminate.
  - unfold history. rewrite fold_left_app. cbn [fold_left]. fold (history h).
    pose proof (every_history_is_sound h) as S. remember (history h) as r eqn:Er. clear Er.
    destruct IH as [H E L].
    assert (H' : forall f, holds r = Ended_here f -> comes_from (h ++ [e]) f)
      by (intros f F; apply comes_from_later, H, F).
    assert (E' : forall f, read_end (ended r) = Some f -> comes_from (h ++ [e]) f)
      by (intros f F; apply comes_from_later, E, F).
    assert (L' : holds r = No_worker -> told r = [] -> read_end (ended r) = None ->
                 exists lost back, In (Server_stops lost back) (h ++ [e]))
      by (intros A B C; destruct (L A B C) as (l & b & I);
          exists l, b; apply in_or_app; left; exact I).
    assert (Same : traced (h ++ [e]) r) by (split; assumption).
    destruct e as [s|a|s written removed|lost back]; cbn [after].
    + unfold starts. destruct (holds r) eqn:W, (handed r); try exact Same.
      destruct s; split; cbn; intros; try discriminate; try (apply E'; assumption);
        injection H0 as <-; exact I.
    + unfold worker_ends. destruct (holds r) eqn:W, (handed r); try exact Same.
      split; cbn; intros; try discriminate; [|apply E'; assumption].
      injection H0 as <-. destruct a as [a|]; cbn; [|left];
        apply in_or_app; right; left; reflexivity.
    + unfold settles. destruct (owes r) as [o|] eqn:O; [|exact Same].
      destruct (end_to_settle absence (holds r) o (read_end (ended r))) as [f|] eqn:D;
        [|exact Same].
      destruct s; [| |exact Same].
      * assert (F : comes_from (h ++ [Settles Kept written removed]) f).
        { unfold end_to_settle in D. destruct (holds r) as [| |g] eqn:W; [|discriminate|].
          - destruct (read_end (ended r)) as [g|] eqn:R; injection D as <-; [apply E'; reflexivity|].
            destruct o; cbn; [exact I|]. right.
            assert (N : told r = []).
            { destruct (told r) as [|t ts] eqn:T; [reflexivity|].
              assert (K : In t (told r)) by (rewrite T; left; reflexivity).
              rewrite (told_is_saved _ S _ K) in R. discriminate. }
            exact (L' eq_refl N eq_refl).
          - destruct (read_end (ended r)) as [k|] eqn:R; injection D as <-;
              [apply E'|apply H']; reflexivity. }
        split; cbn; intros; try discriminate. injection H0 as <-. exact F.
      * assert (F : comes_from (h ++ [Settles Unsure written removed]) f).
        { unfold end_to_settle in D. destruct (holds r) as [| |g] eqn:W; [|discriminate|].
          - destruct (read_end (ended r)) as [g|] eqn:R; injection D as <-; [apply E'; reflexivity|].
            destruct o; cbn; [exact I|]. right.
            assert (N : told r = []).
            { destruct (told r) as [|t ts] eqn:T; [reflexivity|].
              assert (K : In t (told r)) by (rewrite T; left; reflexivity).
              rewrite (told_is_saved _ S _ K) in R. discriminate. }
            exact (L' eq_refl N eq_refl).
          - destruct (read_end (ended r)) as [k|] eqn:R; injection D as <-;
              [apply E'|apply H']; reflexivity. }
        split; cbn; intros.
        -- apply H'. assumption.
        -- destruct (ended r) as [|g|g] eqn:G; cbn in H0; injection H0 as <-;
             [exact F|exact F|apply E'; reflexivity].
        -- destruct (ended r); discriminate.
    + unfold server_stops. split; cbn; intros; try discriminate.
      * apply E'. destruct (ended r) as [|g|g]; [exact H0| |exact H0].
        destruct lost; [discriminate|exact H0].
      * exists lost, back. apply in_or_app. right. left. reflexivity.
Qed.

(** What each receipt lets its reader conclude. An answer is the one the
    command gave. "Never started" is said only of a command that nobody
    handed over, so it can be run again. "Cut off" follows a cut worker or a
    stopped server, never an answer that was only not recorded. *)
Theorem every_receipt_is_true h e :
  In e (told (history h)) ->
  match e with
  | Answered a => In (Worker_ends (Some a)) h
  | Never_started => handed (history h) = false
  | Cut_off =>
    In (Worker_ends None) h \/ exists lost back, In (Server_stops lost back) h
  end.
Proof.
  intros T. pose proof (every_history_is_sound h) as S.
  pose proof (told_is_saved _ S _ T) as E.
  assert (R : read_end (ended (history h)) = Some e) by (rewrite E; reflexivity).
  pose proof (saved_end_is_traced _ _ (every_history_is_traced h) _ R) as F.
  destruct e as [a| |]; [exact F| |exact F].
  exact (a_saved_start_is_right _ S R).
Qed.

(** ** The receipt comes *)

(** One pass in which nothing fails tells the run and closes it, whatever went
    wrong before it. *)
Theorem one_pass_without_a_fault_is_enough h :
  holds (history h) <> Working ->
  let r := settles (history h) Kept true true in
  owes r = None /\ told r <> [].
Proof.
  intros W. cbn zeta. pose proof (every_history_is_sound h) as S.
  unfold settles. destruct (owes (history h)) as [o|] eqn:O.
  - unfold end_to_settle.
    destruct (holds (history h)) as [| |f]; [|contradiction|];
      destruct (read_end (ended (history h))); cbn; split;
      try reflexivity; discriminate.
  - split; [exact O|]. exact (removed_after_telling _ S O).
Qed.

Lemma a_gone_worker_stays_gone r e :
  holds r <> Working -> holds (after r e) <> Working.
Proof.
  intros W. destruct e as [s|a|s written removed|lost back]; cbn [after].
  - unfold starts. destruct (holds r) eqn:H; [| contradiction |]; rewrite H; exact W.
  - unfold worker_ends. destruct (holds r) eqn:H; [| contradiction |]; rewrite H; exact W.
  - unfold settles. destruct (owes r) as [o|]; [|exact W].
    destruct (end_to_settle absence (holds r) o (read_end (ended r))); [|exact W].
    destruct s; cbn; [discriminate|exact W|exact W].
  - cbn. discriminate.
Qed.

Lemma what_was_told_stays_told r e : incl (told r) (told (after r e)).
Proof.
  intros f I. destruct e as [s|a|s written removed|lost back]; cbn [after].
  - unfold starts. destruct (holds r), (handed r); try exact I; destruct s; exact I.
  - unfold worker_ends. destruct (holds r), (handed r); exact I.
  - unfold settles. destruct (owes r) as [o|]; [|exact I].
    destruct (end_to_settle absence (holds r) o (read_end (ended r))); [|exact I].
    destruct s; cbn; [|exact I|exact I]. destruct written; [right|]; exact I.
  - exact I.
Qed.

(** The run after the first [n] events of a history without an end. *)
Fixpoint upto (h : nat -> event) (n : nat) : run :=
  match n with
  | 0 => accepted
  | S k => after (upto h k) (h k)
  end.

Lemma upto_is_a_history h n : exists l, upto h n = history l.
Proof.
  induction n as [|n (l & IH)]; [exists []; reflexivity|].
  exists (l ++ [h n]). cbn [upto]. rewrite IH. unfold history.
  rewrite fold_left_app. reflexivity.
Qed.

Lemma gone_later h n m :
  n <= m -> holds (upto h n) <> Working -> holds (upto h m) <> Working.
Proof.
  intros L W. induction L as [|m L IH]; [exact W|].
  cbn [upto]. apply a_gone_worker_stays_gone, IH.
Qed.

Lemma told_later h n m : n <= m -> told (upto h n) <> [] -> told (upto h m) <> [].
Proof.
  intros L T. induction L as [|m L IH]; [exact T|]. cbn [upto].
  destruct (told (upto h m)) as [|e es] eqn:E; [contradiction|].
  assert (I : In e (told (after (upto h m) (h m))))
    by (apply what_was_told_stays_told; rewrite E; left; reflexivity).
  intro N. rewrite N in I. exact I.
Qed.

(** The maintenance pulse passes again and again. If its passes go through at
    some time after any time, a run whose worker is gone is told and closed.
    Nothing else is asked for: no restart, no second try by the worker. *)
Theorem a_run_whose_worker_is_gone_is_told h n :
  (forall k, exists m, k <= m /\ h m = Settles Kept true true) ->
  holds (upto h n) <> Working ->
  exists m, n < m /\ owes (upto h m) = None /\ told (upto h m) <> [].
Proof.
  intros P W. destruct (P n) as (m & L & E). exists (S m). split; [lia|].
  pose proof (gone_later h n m L W) as G.
  destruct (upto_is_a_history h m) as (l & U). cbn [upto]. rewrite E, U in *.
  exact (one_pass_without_a_fault_is_enough l G).
Qed.

(** ** The worker is looked at before the files *)

(** The pulse reads what the process holds first and the two files after it.
    More can happen in between. A worker that was gone stays gone, so the
    decision is the one for the run as it is when the files are read. *)
Lemma no_worker_stays r e : holds r = No_worker -> holds (after r e) = No_worker.
Proof.
  intros W. destruct e as [s|a|s written removed|lost back]; cbn [after].
  - unfold starts. rewrite W. exact W.
  - unfold worker_ends. rewrite W. exact W.
  - unfold settles. destruct (owes r) as [o|]; [|exact W].
    destruct (end_to_settle absence (holds r) o (read_end (ended r))); [|exact W].
    destruct s; cbn; [reflexivity|exact W|exact W].
  - reflexivity.
Qed.

Theorem the_worker_first_and_the_files_after r h o :
  holds r = No_worker ->
  let later := fold_left after h r in
  end_to_settle absence (holds r) o (read_end (ended later)) =
  end_to_settle absence (holds later) o (read_end (ended later)).
Proof.
  intros W. cbn zeta. enough (L : holds (fold_left after h r) = No_worker)
    by (rewrite W, L; reflexivity).
  revert r W. induction h as [|e h IH]; intros r W; [exact W|].
  cbn. apply IH, no_worker_stays, W.
Qed.

(** The other order calls a finished run cut off: the files are read while the
    command runs, it ends and is told, and only then is the worker found gone. *)
Theorem the_files_first_can_miss_the_end a :
  let early := history [Starts Kept] in
  let late := history [Starts Kept; Worker_ends (Some a); Settles Kept true true] in
  told late = [Answered a] /\
  end_to_settle absence (holds late) Handed_over (read_end (ended early)) = Some Cut_off.
Proof. split; reflexivity. Qed.

(** ** Two orders that do not work *)

(** The receipt before the end record. The worker tells its answer, the save
    of the end fails, the server stops, and the next pass finds only the open
    record. *)
Definition receipt_first (r : run) (s : save) : run :=
  match holds r with
  | Ended_here e =>
    {| holds := No_worker; owes := owes r;
       ended := match s with Kept => Sure e | Unsure => Maybe e | Failed => ended r end;
       handed := handed r; told := e :: told r |}
  | No_worker | Working => r
  end.

Theorem a_receipt_before_the_end_tells_two_stories a :
  let r := receipt_first (history [Starts Kept; Worker_ends (Some a)]) Failed in
  told (fold_left after [Server_stops false false; Settles Kept true true] r)
  = [Cut_off; Answered a].
Proof. reflexivity. Qed.

(** An end that was read and not confirmed. The receipt says it, a power loss
    takes it back, and the next pass finds only the open record. *)
Definition told_as_read (r : run) : run :=
  match read_end (ended r) with
  | Some e => {| holds := No_worker; owes := owes r; ended := ended r;
                 handed := handed r; told := e :: told r |}
  | None => r
  end.

Theorem an_unconfirmed_end_tells_two_stories a :
  let r := told_as_read
             (history [Starts Kept; Worker_ends (Some a); Settles Unsure true true]) in
  told (fold_left after [Server_stops true false; Settles Kept true true] r)
  = [Cut_off; Answered a].
Proof. reflexivity. Qed.

(** A command handed over before [Handed_over] is confirmed. The record can
    still say that nobody handed it over. *)
Theorem a_command_before_its_record_is_called_never_started :
  let r := {| holds := Working; owes := Some Not_handed_over; ended := No_end;
              handed := true; told := [] |} in
  told (fold_left after [Server_stops false false; Settles Kept true true] r)
  = [Never_started].
Proof. reflexivity. Qed.
End Run.
