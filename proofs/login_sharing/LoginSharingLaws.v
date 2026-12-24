(** One login of a service, used by several Keepers.

    A Keeper's account at a service gets its token from one of two places: the
    Keeper's own secrets, or a login that several Keepers share. A record per
    Keeper says that it uses the shared one. Everything here is about one
    service and one account name; two of them never meet.

    The first part is about files. A change of place takes several writes, and
    the process can stop between any two of them. The steps are given in an
    order that is safe at every such point.

    The second part is about time. Many services replace the refresh token on
    every renewal, and the old one is dead from then on. A renewal that was sent
    has to be stored, whatever happened to the Keeper that sent it. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** ---- What is decided ---- *)

(** What was found on the disk. A file that cannot be read is never taken for
    an absent one: the Keeper's old account would come back. *)
Inductive found := Absent | Present | Unreadable.

(** [Not_the_operators]: Keepers whose definition the operator may not change. *)
Inductive refusal (keeper : Type) :=
  | Not_the_operators (these : list keeper)
  | Nothing_to_share
  | Name_taken (users : list keeper)
  | Shared_login_missing
  | Cannot_read.
Arguments Not_the_operators {keeper}. Arguments Nothing_to_share {keeper}.
Arguments Name_taken {keeper}. Arguments Shared_login_missing {keeper}. Arguments Cannot_read {keeper}.

Inductive sharing_answer (keeper : Type) :=
  | Share_its_own
  | Join_the_shared
  | Wait_for_the_renewal
  | Do_not_share (why : refusal keeper).
Arguments Share_its_own {keeper}. Arguments Join_the_shared {keeper}.
Arguments Wait_for_the_renewal {keeper}. Arguments Do_not_share {keeper}.

(** [refused]: the chosen Keepers that the operator may not change. [record]:
    whether the Keeper already uses the shared login. [its_own]: its own token.
    [users]: every Keeper with a record, [None] when they cannot be listed.
    [renewing]: a renewal of its own token was sent and is not answered. *)
Definition to_share {keeper : Type} (refused : list keeper) (record its_own shared : found)
    (users : option (list keeper)) (renewing : bool) : sharing_answer keeper :=
  match refused with
  | _ :: _ => Do_not_share (Not_the_operators refused)
  | [] =>
    match record with
    | Unreadable => Do_not_share Cannot_read
    | Present =>
      match shared with
      | Present => Join_the_shared
      | Absent => Do_not_share Shared_login_missing
      | Unreadable => Do_not_share Cannot_read
      end
    | Absent =>
      match its_own with
      | Absent => Do_not_share Nothing_to_share
      | Unreadable => Do_not_share Cannot_read
      | Present =>
        match users with
        | None => Do_not_share Cannot_read
        | Some these =>
          match shared, these with
          | Unreadable, _ => Do_not_share Cannot_read
          | Present, _ | Absent, _ :: _ => Do_not_share (Name_taken these)
          | Absent, [] => if renewing then Wait_for_the_renewal else Share_its_own
          end
        end
      end
    end
  end.

Inductive login_answer (keeper : Type) :=
  | Store_its_own
  | Start_a_shared_one
  | Replace_the_shared_one
  | Do_not_log_in (why : refusal keeper).
Arguments Store_its_own {keeper}. Arguments Start_a_shared_one {keeper}.
Arguments Replace_the_shared_one {keeper}. Arguments Do_not_log_in {keeper}.

(** Where a new login goes. It is asked when the login starts and again when
    its tokens arrive, because another one may have taken the name meanwhile. *)
Definition to_log_in {keeper : Type} (refused : list keeper) (record shared : found)
    (users : option (list keeper)) (with_others : bool) : login_answer keeper :=
  match refused with
  | _ :: _ => Do_not_log_in (Not_the_operators refused)
  | [] =>
    match record with
    | Unreadable => Do_not_log_in Cannot_read
    | Present => Replace_the_shared_one
    | Absent =>
      if with_others then
        match users with
        | None => Do_not_log_in Cannot_read
        | Some these =>
          match shared, these with
          | Unreadable, _ => Do_not_log_in Cannot_read
          | Present, _ | Absent, _ :: _ => Do_not_log_in (Name_taken these)
          | Absent, [] => Start_a_shared_one
          end
        end
      else Store_its_own
    end
  end.

(** Whether the service is asked to revoke the login when a Keeper is taken off
    it. The operator asks for it; masc never does on its own. *)
Inductive goodbye := Only_here | Ask_the_service | Others_use_it.
Definition to_take_off (asked shared : bool) : goodbye :=
  if asked then if shared then Others_use_it else Ask_the_service else Only_here.

(** How what a call captured stands now. [same_link]: the Keeper was not taken
    off since, and its token comes from the same place. *)
Inductive standing := Current | Renewed | Replaced | Taken_off.
Definition standing_of (same_link same_login same_token : bool) : standing :=
  if same_link then
    if same_login then if same_token then Current else Renewed else Replaced
  else Taken_off.

(** Whether what the service said about a token is written down: its new token,
    or that it refused the old one. The Keeper that asked is not looked at. *)
Definition keeps_answer (same_login same_token : bool) : bool := same_login && same_token.

Inductive renewing := Ask_now | Wait_for_the_other | Take_the_new_token | Stop.
Definition to_renew (now : standing) (on_its_way : bool) : renewing :=
  match now with
  | Current => if on_its_way then Wait_for_the_other else Ask_now
  | Renewed => Take_the_new_token
  | Replaced | Taken_off => Stop
  end.

(** A session that is open already goes on with the token it has when only a
    renewal came in between. *)
Definition session_goes_on (now : standing) : bool :=
  match now with
  | Current | Renewed => true
  | Replaced | Taken_off => false
  end.

(** ---- The writes, in order ---- *)

Inductive step (keeper : Type) :=
  | Write_login
  | Write_use (who : keeper)
  | Clear_own (who : keeper)
  | Clear_use (who : keeper)
  | Clear_login.
Arguments Write_login {keeper}. Arguments Write_use {keeper}. Arguments Clear_own {keeper}.
Arguments Clear_use {keeper}. Arguments Clear_login {keeper}.

Fixpoint join_steps {keeper : Type} (chosen : list keeper) : list (step keeper) :=
  match chosen with
  | [] => []
  | who :: rest => Write_use who :: Clear_own who :: join_steps rest
  end.

(** The Keeper that had the login comes first: it stops reading its own copy
    before anybody reads the shared one. *)
Definition share_steps {keeper : Type} (source : keeper) (others : list keeper) : list (step keeper) :=
  Write_login :: join_steps (source :: others).

Definition replace_steps {keeper : Type} (others : list keeper) : list (step keeper) :=
  Write_login :: join_steps others.

(** A token of its own that an interrupted change left behind goes first. While
    the record is there nobody reads it. *)
Definition leave_steps {keeper : Type} (who : keeper) : list (step keeper) := [Clear_own who; Clear_use who].

Fixpoint delete_steps {keeper : Type} (users : list keeper) : list (step keeper) :=
  match users with
  | [] => [Clear_login]
  | who :: rest => Clear_own who :: Clear_use who :: delete_steps rest
  end.

(** ---- Files: what holds wherever the process stops ---- *)

Section Files.
Context {keeper login : Type}.
Variable same_keeper : keeper -> keeper -> bool.
Hypothesis same_keeper_is_equal : forall a b, same_keeper a b = true <-> a = b.

Record disk := A_disk { shared_file : option login; uses : keeper -> bool; own : keeper -> option login }.

Definition reads (d : disk) (k : keeper) : option login := if uses d k then shared_file d else own d k.

Definition put {A : Type} (f : keeper -> A) (k : keeper) (v : A) : keeper -> A :=
  fun x => if same_keeper x k then v else f x.

Definition do_step (l : login) (d : disk) (s : step keeper) : disk :=
  match s with
  | Write_login => A_disk (Some l) (uses d) (own d)
  | Write_use k => A_disk (shared_file d) (put (uses d) k true) (own d)
  | Clear_own k => A_disk (shared_file d) (uses d) (put (own d) k None)
  | Clear_use k => A_disk (shared_file d) (put (uses d) k false) (own d)
  | Clear_login => A_disk None (uses d) (own d)
  end.

Definition do_steps (l : login) (these : list (step keeper)) (d : disk) : disk := fold_left (do_step l) these d.

Lemma nothing_done : forall l d, do_steps l [] d = d.
Proof. reflexivity. Qed.

Lemma one_more_done : forall l s more d, do_steps l (s :: more) d = do_steps l more (do_step l d s).
Proof. reflexivity. Qed.

(** The process did [those] of the steps and stopped. *)
Definition stopped_in (all those : list (step keeper)) : Prop := exists rest, all = those ++ rest.

Lemma put_same : forall A (f : keeper -> A) k v, put f k v k = v.
Proof. intros A f k v. unfold put. replace (same_keeper k k) with true; [reflexivity|]. symmetry. apply same_keeper_is_equal. reflexivity. Qed.

Lemma put_other : forall A (f : keeper -> A) k v x, x <> k -> put f k v x = f x.
Proof.
  intros A f k v x N. unfold put. destruct (same_keeper x k) eqn:E; [|reflexivity].
  apply same_keeper_is_equal in E. contradiction.
Qed.

Lemma keeper_or_not : forall a b : keeper, a = b \/ a <> b.
Proof.
  intros a b. destruct (same_keeper a b) eqn:E.
  - left. apply same_keeper_is_equal. exact E.
  - right. intros H. apply same_keeper_is_equal in H. rewrite H in E. discriminate E.
Qed.

Lemma chosen_or_not : forall (k : keeper) these, In k these \/ ~ In k these.
Proof.
  intros k these. induction these as [|a rest IH]; [right; intros []|].
  destruct (keeper_or_not a k) as [E|N]; [left; left; exact E|].
  destruct IH as [H|H]; [left; right; exact H|right; intros [E|H']; contradiction].
Qed.

Lemma a_stop_in_a_list :
  forall (s : step keeper) all those, stopped_in (s :: all) those ->
    those = [] \/ exists more, those = s :: more /\ stopped_in all more.
Proof.
  intros s all those (rest & H). destruct those as [|t more]; [left; reflexivity|].
  injection H as <- H. right. exists more. split; [reflexivity|]. exists rest. exact H.
Qed.

(** Whatever two writes for one Keeper keep, also between them, the whole
    change keeps wherever it stops. *)
Lemma throughout_a_join :
  forall l (P : disk -> Prop),
    (forall d k, P d -> P (do_step l d (Write_use k)) /\ P (do_step l (do_step l d (Write_use k)) (Clear_own k))) ->
    forall chosen those d, stopped_in (join_steps chosen) those -> P d -> P (do_steps l those d).
Proof.
  intros l P K chosen. induction chosen as [|k rest IH]; intros those d S H.
  - destruct S as (r & S). destruct those; [exact H|discriminate S].
  - cbn in S. apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [exact H|].
    apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)].
    + apply K. exact H.
    + rewrite !one_more_done. apply IH; [exact S|]. apply K. exact H.
Qed.

Lemma a_join_leaves_the_rest :
  forall l chosen those d k, stopped_in (join_steps chosen) those -> ~ In k chosen ->
    shared_file (do_steps l those d) = shared_file d
    /\ uses (do_steps l those d) k = uses d k /\ own (do_steps l those d) k = own d k.
Proof.
  intros l chosen. induction chosen as [|a rest IH]; intros those d k S N.
  - destruct S as (r & S). destruct those; [auto|discriminate S].
  - cbn in S. assert (A : k <> a) by (intros ->; apply N; left; reflexivity).
    assert (N' : ~ In k rest) by (intros I; apply N; right; exact I).
    apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [auto|].
    apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)].
    + rewrite one_more_done, nothing_done. cbn. rewrite put_other by exact A. auto.
    + rewrite !one_more_done.
      destruct (IH more' (do_step l (do_step l d (Write_use a)) (Clear_own a)) k S N') as (Sh & U & O).
      rewrite Sh, U, O. cbn. rewrite !put_other by exact A. auto.
Qed.

(** What was admitted: the name is free, so nobody has a record. *)
Definition name_is_free (d : disk) : Prop := shared_file d = None /\ forall k, uses d k = false.

(** A Keeper that was not chosen keeps exactly what it had, wherever the change
    stops. *)
Theorem sharing_touches_only_the_chosen :
  forall l source others those d k,
    name_is_free d -> stopped_in (share_steps source others) those -> ~ In k (source :: others) ->
    reads (do_steps l those d) k = reads d k.
Proof.
  intros l source others those d k (F & U) S N. unfold share_steps in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [reflexivity|].
  destruct (a_join_leaves_the_rest l _ more (do_step l d Write_login) k S N) as (_ & Us & O).
  rewrite one_more_done. unfold reads. rewrite Us, O. cbn. rewrite U. reflexivity.
Qed.

(** A chosen Keeper has what it had or the shared login, never nothing in
    between. *)
Theorem a_chosen_keeper_is_never_left_without :
  forall l source others those d k,
    name_is_free d -> stopped_in (share_steps source others) those ->
    reads (do_steps l those d) k = reads d k \/ reads (do_steps l those d) k = Some l.
Proof.
  intros l source others those d k (F & U) S. unfold share_steps in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [left; reflexivity|].
  set (P := fun x => shared_file x = Some l /\ (uses x k = true \/ (uses x k = false /\ own x k = own d k))).
  assert (H : P (do_steps l more (do_step l d Write_login))).
  { apply throughout_a_join with (chosen := source :: others); [|exact S|].
    - intros x a (Sh & H). unfold P. cbn. destruct (keeper_or_not k a) as [->|N].
      + rewrite put_same. auto.
      + rewrite !put_other by exact N. auto.
    - unfold P. cbn. split; [reflexivity|]. right. split; [apply U|reflexivity]. }
  destruct H as (Sh & H). rewrite one_more_done. unfold reads.
  destruct H as [H|(H & O)]; rewrite H; [right; exact Sh|]. left. rewrite U. exact O.
Qed.

Lemma stopped_at_the_end : forall all, stopped_in all all.
Proof. intros all. exists []. symmetry. apply app_nil_r. Qed.

Lemma everybody_joined :
  forall l chosen d k, In k chosen ->
    uses (do_steps l (join_steps chosen) d) k = true /\ own (do_steps l (join_steps chosen) d) k = None.
Proof.
  intros l chosen. induction chosen as [|a rest IH]; intros d k I; [destruct I|].
  destruct (chosen_or_not k rest) as [In'|Out].
  - cbn [join_steps]. rewrite !one_more_done. apply IH. exact In'.
  - destruct I as [->|I]; [|contradiction].
    destruct (a_join_leaves_the_rest l rest (join_steps rest)
      (do_step l (do_step l d (Write_use k)) (Clear_own k)) k (stopped_at_the_end _) Out) as (_ & U & O).
    cbn [join_steps]. rewrite !one_more_done, U, O. cbn. rewrite !put_same. auto.
Qed.

(** When it is done, every chosen Keeper reads the one shared login and has no
    copy of its own. *)
Theorem then_they_all_read_the_same :
  forall l source others d k,
    In k (source :: others) ->
    reads (do_steps l (share_steps source others) d) k = Some l
    /\ own (do_steps l (share_steps source others) d) k = None.
Proof.
  intros l source others d k I. unfold share_steps.
  rewrite one_more_done.
  destruct (everybody_joined l (source :: others) (do_step l d Write_login) k I) as (U & O).
  split; [|exact O]. unfold reads. rewrite U.
  set (P := fun x => shared_file x = Some l).
  apply (throughout_a_join l P) with (chosen := source :: others);
    [intros x a H; split; exact H|apply stopped_at_the_end|reflexivity].
Qed.

(** One refresh token is never renewed from two places. As soon as anybody
    reads the shared login, the Keeper it came from reads it too. *)
Theorem a_login_is_read_from_one_place :
  forall l source others those d k,
    name_is_free d -> stopped_in (share_steps source others) those ->
    uses (do_steps l those d) k = true -> uses (do_steps l those d) source = true.
Proof.
  intros l source others those d k (F & U) S H. unfold share_steps in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [cbn in H; rewrite U in H; discriminate H|].
  cbn [join_steps] in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)]; [cbn in H; rewrite U in H; discriminate H|].
  assert (K : forall these x, uses x source = true -> stopped_in (join_steps others) these ->
    uses (do_steps l these x) source = true).
  { intros these x Hx Sx. apply (throughout_a_join l (fun y => uses y source = true)) with (chosen := others); [|exact Sx|exact Hx].
    intros y a Hy. cbn. destruct (keeper_or_not source a) as [->|N]; [rewrite put_same; auto|rewrite put_other by exact N; auto]. }
  apply a_stop_in_a_list in S. destruct S as [->|(rest & -> & S)]; [cbn; apply put_same|].
  rewrite !one_more_done. apply K; [cbn; apply put_same|exact S].
Qed.

(** More Keepers joining, or a new login under the same name, changes nothing
    for a Keeper that neither uses the login nor was chosen. *)
Theorem a_new_login_reaches_only_its_users :
  forall l others those d k,
    stopped_in (replace_steps others) those -> uses d k = false -> ~ In k others ->
    reads (do_steps l those d) k = reads d k.
Proof.
  intros l others those d k S U N. unfold replace_steps in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [reflexivity|].
  destruct (a_join_leaves_the_rest l others more (do_step l d Write_login) k S N) as (_ & Us & O).
  rewrite one_more_done. unfold reads. rewrite Us, O. cbn. rewrite U. reflexivity.
Qed.

(** A Keeper that is taken off has what it had, or nothing. No account of its
    own from before comes back. *)
Theorem leaving_brings_nothing_back :
  forall l who those d,
    stopped_in (leave_steps who) those ->
    reads (do_steps l those d) who = reads d who \/ reads (do_steps l those d) who = None.
Proof.
  intros l who those d S. unfold leave_steps in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [left; reflexivity|].
  apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)].
  - cbn. unfold reads. cbn. rewrite put_same. destruct (uses d who); auto.
  - destruct S as (r & S). destruct more'; [|discriminate S].
    cbn. unfold reads. cbn. rewrite !put_same. auto.
Qed.

Theorem leaving_is_complete :
  forall l who d, reads (do_steps l (leave_steps who) d) who = None.
Proof. intros l who d. cbn. unfold reads. cbn. rewrite !put_same. reflexivity. Qed.

Theorem leaving_changes_nobody_else :
  forall l who those d k,
    stopped_in (leave_steps who) those -> k <> who ->
    reads (do_steps l those d) k = reads d k.
Proof.
  intros l who those d k S N. unfold leave_steps in S.
  apply a_stop_in_a_list in S. destruct S as [->|(more & -> & S)]; [reflexivity|].
  apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)].
  - cbn. unfold reads. cbn. rewrite put_other by exact N. reflexivity.
  - destruct S as (r & S). destruct more'; [|discriminate S].
    cbn. unfold reads. cbn. rewrite !put_other by exact N. reflexivity.
Qed.

(** What a deletion leaves for one Keeper: nothing new, and no old account. *)
Definition only_less (d0 d : disk) (k : keeper) : Prop :=
  (uses d k = true /\ uses d0 k = true /\ (shared_file d = shared_file d0 \/ shared_file d = None))
  \/ (uses d k = false /\ own d k = None)
  \/ (uses d k = false /\ uses d0 k = false /\ own d k = own d0 k).

Lemma only_less_reads : forall d0 d k, only_less d0 d k -> reads d k = reads d0 k \/ reads d k = None.
Proof.
  intros d0 d k H. unfold reads. destruct H as [(U & U0 & [S|S])|[(U & O)|(U & U0 & O)]]; rewrite U.
  - left. rewrite U0. exact S.
  - right. exact S.
  - right. exact O.
  - left. rewrite U0. exact O.
Qed.

Lemma deleting_only_takes :
  forall l d0 k users those d, stopped_in (delete_steps users) those -> only_less d0 d k ->
    only_less d0 (do_steps l those d) k.
Proof.
  intros l d0 k users. induction users as [|a rest IH]; intros those d S H; cbn in S;
    apply a_stop_in_a_list in S; destruct S as [->|(more & -> & S)]; try exact H.
  - destruct S as (r & S). destruct more; [|discriminate S]. cbn.
    destruct H as [(U & U0 & _)|[H|H]]; [left; cbn; auto|right; left; exact H|right; right; exact H].
  - assert (M : only_less d0 (do_step l d (Clear_own a)) k).
    { unfold only_less in *. cbn. destruct (keeper_or_not k a) as [->|N].
      - rewrite put_same. destruct H as [H|[(U & _)|(U & _)]]; [left; exact H|right; left; auto|right; left; auto].
      - rewrite put_other by exact N. exact H. }
    apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)]; [exact M|].
    rewrite !one_more_done. apply IH; [exact S|]. unfold only_less in *. cbn in *. destruct (keeper_or_not k a) as [->|N].
    + rewrite !put_same. right. left. auto.
    + rewrite !put_other in * by exact N. exact M.
Qed.

Theorem deleting_brings_nothing_back :
  forall l users those d k,
    stopped_in (delete_steps users) those ->
    reads (do_steps l those d) k = reads d k \/ reads (do_steps l those d) k = None.
Proof.
  intros l users those d k S. apply only_less_reads. apply (deleting_only_takes l d k users); [exact S|].
  unfold only_less. destruct (uses d k); auto 6.
Qed.

Lemma nobody_after_the_last :
  forall l users those d,
    stopped_in (delete_steps users) those -> shared_file d <> None ->
    (forall k, uses d k = true -> In k users) ->
    shared_file (do_steps l those d) = None -> forall k, uses (do_steps l those d) k = false.
Proof.
  intros l users. induction users as [|a rest IH]; intros those d S F A G k; cbn in S;
    apply a_stop_in_a_list in S; destruct S as [->|(more & -> & S)]; try (cbn in G; contradiction).
  - destruct S as (r & S). destruct more; [|discriminate S]. cbn.
    destruct (uses d k) eqn:E; [destruct (A k E)|reflexivity].
  - apply a_stop_in_a_list in S. destruct S as [->|(more' & -> & S)]; [cbn in G; contradiction|].
    rewrite !one_more_done in *.
    apply (IH more' (do_step l (do_step l d (Clear_own a)) (Clear_use a)) S); [exact F| |exact G].
    intros x U. cbn in U. destruct (keeper_or_not x a) as [->|N]; [rewrite put_same in U; discriminate U|].
    rewrite put_other in U by exact N. destruct (A x U) as [->|I]; [contradiction|exact I].
Qed.

(** No record outlives its login. A login that is made later under the same
    name is read by nobody until somebody is chosen for it. *)
Theorem a_later_login_reaches_nobody :
  forall l later users those d k,
    stopped_in (delete_steps users) those -> shared_file d <> None ->
    (forall x, uses d x = true -> In x users) ->
    shared_file (do_steps l those d) = None ->
    reads (do_step later (do_steps l those d) Write_login) k = reads (do_steps l those d) k.
Proof.
  intros l later users those d k S F A G. pose proof (nobody_after_the_last l users those d S F A G k) as U.
  unfold reads. cbn. rewrite U. reflexivity.
Qed.

(** The answer to a request and the state that the theorems start from. *)
Definition on_disk (d : disk) (record its_own shared : found) (source : keeper) (users : option (list keeper)) : Prop :=
  (record = Absent <-> uses d source = false) /\ (record = Present <-> uses d source = true)
  /\ (its_own = Present <-> own d source <> None) /\ (shared = Absent <-> shared_file d = None)
  /\ (forall these, users = Some these -> forall k, uses d k = true <-> In k these).

Theorem a_shared_name_was_free :
  forall d record its_own shared source users renewing refused,
    on_disk d record its_own shared source users ->
    to_share refused record its_own shared users renewing = Share_its_own ->
    refused = [] /\ renewing = false /\ own d source <> None /\ name_is_free d.
Proof.
  intros d record its_own shared source users renewing refused (R & _ & O & Sh & U) H. unfold to_share in H.
  destruct refused; [|discriminate H]. destruct record; [|destruct shared; discriminate H|discriminate H].
  destruct its_own; try discriminate H. destruct users as [these|]; [|discriminate H].
  destruct shared; try discriminate H. destruct these; [|discriminate H]. destruct renewing; [discriminate H|].
  split; [reflexivity|]. split; [reflexivity|]. split; [apply O; reflexivity|]. split; [apply Sh; reflexivity|].
  intros k. destruct (uses d k) eqn:E; [|reflexivity]. apply (U [] eq_refl) in E. destruct E.
Qed.

Theorem a_shared_login_starts_on_a_free_name :
  forall d record its_own shared source users with_others refused,
    on_disk d record its_own shared source users ->
    to_log_in refused record shared users with_others = Start_a_shared_one ->
    refused = [] /\ with_others = true /\ name_is_free d.
Proof.
  intros d record its_own shared source users with_others refused (R & _ & _ & Sh & U) H. unfold to_log_in in H.
  destruct refused; [|discriminate H]. destruct record; try discriminate H.
  destruct with_others; [|discriminate H]. destruct users as [these|]; [|discriminate H].
  destruct shared; try discriminate H. destruct these; [|discriminate H].
  split; [reflexivity|]. split; [reflexivity|]. split; [apply Sh; reflexivity|].
  intros k. destruct (uses d k) eqn:E; [|reflexivity]. apply (U [] eq_refl) in E. destruct E.
Qed.

(** A login that is stored for one Keeper only is stored only when that Keeper
    has no record; otherwise its new token would never be read. *)
Theorem its_own_login_is_the_one_it_reads :
  forall d record its_own shared source users with_others refused,
    on_disk d record its_own shared source users ->
    to_log_in refused record shared users with_others = Store_its_own ->
    uses d source = false /\ with_others = false.
Proof.
  intros d record its_own shared source users with_others refused (R & _) H. unfold to_log_in in H.
  destruct refused; [|discriminate H]. destruct record; try discriminate H.
  destruct with_others.
  - destruct users as [[|a these]|]; destruct shared; discriminate H.
  - split; [apply R; reflexivity|reflexivity].
Qed.

End Files.

(** The service is asked to revoke only when the operator asked, and never for
    a login that others may still use. *)
Theorem nothing_is_revoked_unasked :
  forall asked shared, to_take_off asked shared = Ask_the_service -> asked = true /\ shared = false.
Proof. intros [|] [|] H; try discriminate H; auto. Qed.

(** ---- Time: renewals, new logins and Keepers that come and go ---- *)

Section Time.
Context {keeper : Type}.
Variable same_keeper : keeper -> keeper -> bool.
Hypothesis same_keeper_is_equal : forall a b, same_keeper a b = true <-> a = b.

Inductive holder := Its_own (who : keeper) | The_shared.

Definition same_holder (a b : holder) : bool :=
  match a, b with
  | Its_own x, Its_own y => same_keeper x y
  | The_shared, The_shared => true
  | Its_own _, The_shared | The_shared, Its_own _ => false
  end.

Lemma same_holder_is_equal : forall a b, same_holder a b = true <-> a = b.
Proof.
  intros [x|] [y|]; cbn; split; intros H; try discriminate H; try reflexivity.
  - apply same_keeper_is_equal in H. subst. reflexivity.
  - injection H as ->. apply same_keeper_is_equal. reflexivity.
Qed.

Lemma holder_or_not : forall a b : holder, a = b \/ a <> b.
Proof.
  intros a b. destruct (same_holder a b) eqn:E.
  - left. apply same_holder_is_equal. exact E.
  - right. intros H. apply same_holder_is_equal in H. rewrite H in E. discriminate E.
Qed.

(** Numbers stand for identities: a new one is one that never was. *)
Record credential := A_credential { login_of : nat; token_of : nat }.

Definition same_credential (a b : credential) : bool :=
  keeps_answer (login_of a =? login_of b) (token_of a =? token_of b).

Lemma same_credential_is_equal : forall a b, same_credential a b = true <-> a = b.
Proof.
  intros [l t] [l' t']. unfold same_credential, keeps_answer. cbn. rewrite andb_true_iff, !Nat.eqb_eq.
  split; [intros (-> & ->); reflexivity|intros H; injection H as -> ->; auto].
Qed.

(** A renewal that was sent: for whose login, with which token, and the token
    that the service gave for it. *)
Record sent := A_sent { sent_for : holder; sent_with : credential; answer : nat }.

(** [live]: the only refresh token that the service still takes. This is the
    strict kind of service; one that keeps the old token alive asks for less. *)
Record world := A_world {
  link : keeper -> nat;
  sharing : keeper -> bool;
  stored : holder -> option credential;
  live : holder -> nat;
  on_the_way : list sent;
  next : nat
}.

Definition holder_of (w : world) (k : keeper) : holder := if sharing w k then The_shared else Its_own k.

Definition set {A : Type} (f : holder -> A) (h : holder) (v : A) : holder -> A :=
  fun x => if same_holder x h then v else f x.

Definition chosen_in (these : list keeper) (k : keeper) : bool := existsb (same_keeper k) these.

Definition is_renewing (w : world) (h : holder) (c : credential) : bool :=
  existsb (fun s => same_holder (sent_for s) h && same_credential (sent_with s) c) (on_the_way w).

(** The chosen Keepers get a new link, use the shared login, and lose what they
    had of their own. *)
Definition link_after (w : world) (these : list keeper) : keeper -> nat :=
  fun k => if chosen_in these k then next w else link w k.
Definition without_own (f : holder -> option credential) (these : list keeper) : holder -> option credential :=
  fun h => match h with
           | Its_own k => if chosen_in these k then None else f h
           | The_shared => f h
           end.

Definition answered (w : world) (s : sent) : world :=
  A_world (link w) (sharing w)
    (match stored w (sent_for s) with
     | Some c => if same_credential c (sent_with s)
                 then set (stored w) (sent_for s) (Some (A_credential (login_of c) (answer s)))
                 else stored w
     | None => stored w
     end)
    (live w)
    (filter (fun other => negb (answer other =? answer s)) (on_the_way w))
    (next w).

Definition joined (w : world) (these : list keeper) : world :=
  A_world (link_after w these) (fun k => if chosen_in these k then true else sharing w k)
    (without_own (stored w) these) (live w) (on_the_way w) (S (next w)).

Definition left_by (w : world) (these : list keeper) : world :=
  A_world (link_after w these) (fun k => if chosen_in these k then false else sharing w k)
    (without_own (stored w) these) (live w) (on_the_way w) (S (next w)).

Definition with_login (w : world) (h : holder) (c : credential) (token : nat) (upto : nat) : world :=
  A_world (link w) (sharing w) (set (stored w) h (Some c)) (set (live w) h token) (on_the_way w) upto.

Inductive happens (w : world) : world -> Prop :=
  | A_renewal_is_sent : forall k c,
      stored w (holder_of w k) = Some c -> to_renew Current (is_renewing w (holder_of w k) c) = Ask_now ->
      happens w (A_world (link w) (sharing w) (stored w) (set (live w) (holder_of w k) (next w))
        (A_sent (holder_of w k) c (next w) :: on_the_way w) (S (next w)))
  | A_renewal_is_answered : forall s, In s (on_the_way w) -> happens w (answered w s)
  | Somebody_logs_in : forall k,
      happens w (with_login w (holder_of w k) (A_credential (next w) (S (next w))) (S (next w)) (S (S (next w))))
  | A_login_is_shared : forall source others c,
      stored w (Its_own source) = Some c -> is_renewing w (Its_own source) c = false ->
      happens w (joined (with_login w The_shared (A_credential (next w) (token_of c)) (live w (Its_own source)) (S (next w)))
        (source :: others))
  | A_shared_login_is_made : forall these,
      happens w (joined (with_login w The_shared (A_credential (next w) (S (next w))) (S (next w)) (S (S (next w)))) these)
  | Keepers_join : forall these, happens w (joined w these)
  | Keepers_leave : forall these, happens w (left_by w these)
  | A_shared_login_is_deleted : forall these,
      happens w (let gone := left_by w these in
        A_world (link gone) (sharing gone) (set (stored gone) The_shared None) (live gone) (on_the_way gone) (next gone)).

Inductive comes_to (w : world) : world -> Prop :=
  | At_once : comes_to w w
  | And_then : forall x y, comes_to w x -> happens x y -> comes_to w y.

Definition at_first (w : world) : Prop :=
  (forall h, stored w h = None) /\ on_the_way w = [] /\ (forall k, link w k < next w).

Record sound (w : world) : Prop := {
  links_are_old : forall k, link w k < next w;
  credentials_are_old : forall h c, stored w h = Some c -> login_of c < next w /\ token_of c < next w;
  what_was_sent_is_old : forall s, In s (on_the_way w) ->
    login_of (sent_with s) < next w /\ token_of (sent_with s) < next w /\ answer s < next w;
  answers_differ : forall s t, In s (on_the_way w) -> In t (on_the_way w) -> answer s = answer t -> s = t;
  no_answer_was_sent : forall s t, In s (on_the_way w) -> In t (on_the_way w) -> answer s <> token_of (sent_with t);
  no_answer_is_stored : forall s h c, In s (on_the_way w) -> stored w h = Some c -> token_of c <> answer s;
  what_is_stored_works : forall h c, stored w h = Some c ->
    (exists s, In s (on_the_way w) /\ sent_for s = h /\ sent_with s = c /\ live w h = answer s
       /\ forall t, In t (on_the_way w) -> sent_for t = h -> sent_with t = c -> t = s)
    \/ ((forall s, In s (on_the_way w) -> sent_for s = h -> sent_with s <> c) /\ token_of c = live w h)
}.

Lemma set_same : forall A (f : holder -> A) h v, set f h v h = v.
Proof. intros. unfold set. replace (same_holder h h) with true; [reflexivity|]. symmetry. apply same_holder_is_equal. reflexivity. Qed.

Lemma set_other : forall A (f : holder -> A) h v x, x <> h -> set f h v x = f x.
Proof.
  intros A f h v x N. unfold set. destruct (same_holder x h) eqn:E; [|reflexivity].
  apply same_holder_is_equal in E. contradiction.
Qed.

Lemma not_renewing :
  forall w h c, is_renewing w h c = false -> forall s, In s (on_the_way w) -> sent_for s = h -> sent_with s <> c.
Proof.
  intros w h c H s I F C. unfold is_renewing in H.
  assert (T : existsb (fun s => same_holder (sent_for s) h && same_credential (sent_with s) c) (on_the_way w) = true).
  { apply existsb_exists. exists s. split; [exact I|]. apply andb_true_iff. split.
    - apply same_holder_is_equal. exact F.
    - apply same_credential_is_equal. exact C. }
  rewrite H in T. discriminate T.
Qed.

Lemma still_there : forall w these h c,
  without_own (stored w) these h = Some c -> stored w h = Some c.
Proof. intros w these [k|] c H; cbn in H; [destruct (chosen_in these k); [discriminate H|exact H]|exact H]. Qed.

Lemma a_sound_link : forall w these k, sound w -> link_after w these k < S (next w).
Proof. intros w these k G. unfold link_after. destruct (chosen_in these k); [lia|]. pose proof (links_are_old w G k). lia. Qed.

(** Fewer logins and newer links keep everything sound. *)
Lemma fewer_is_sound :
  forall w links shares keeps upto,
    sound w -> next w <= upto -> (forall k, links k < upto) -> (forall h c, keeps h = Some c -> stored w h = Some c) ->
    sound (A_world links shares keeps (live w) (on_the_way w) upto).
Proof.
  intros w links shares keeps upto G U L K. constructor; cbn.
  - exact L.
  - intros h c H. destruct (credentials_are_old w G h c (K h c H)). lia.
  - intros s I. destruct (what_was_sent_is_old w G s I) as (A & B & C). lia.
  - exact (answers_differ w G).
  - exact (no_answer_was_sent w G).
  - intros s h c I H. exact (no_answer_is_stored w G s h c I (K h c H)).
  - intros h c H. exact (what_is_stored_works w G h c (K h c H)).
Qed.

(** A login that was never seen before, or the only copy of one that nobody is
    renewing, can be stored anywhere. *)
Lemma a_login_is_sound :
  forall w h c token upto,
    sound w -> next w <= upto -> next w <= login_of c < upto -> token_of c < upto -> token_of c = token ->
    (forall s, In s (on_the_way w) -> token_of c <> answer s) ->
    sound (with_login w h c token upto).
Proof.
  intros w h c token upto G U L T E N. constructor; cbn.
  - intros k. pose proof (links_are_old w G k). lia.
  - intros x d H. destruct (holder_or_not x h) as [->|D].
    + rewrite set_same in H. injection H as <-. lia.
    + rewrite set_other in H by exact D. destruct (credentials_are_old w G x d H). lia.
  - intros s I. destruct (what_was_sent_is_old w G s I) as (A & B & C). lia.
  - exact (answers_differ w G).
  - exact (no_answer_was_sent w G).
  - intros s x d I H. destruct (holder_or_not x h) as [->|D].
    + rewrite set_same in H. injection H as <-. exact (N s I).
    + rewrite set_other in H by exact D. exact (no_answer_is_stored w G s x d I H).
  - intros x d H. destruct (holder_or_not x h) as [->|D].
    + rewrite set_same in H. injection H as <-. right. rewrite set_same. split; [|exact E].
      intros s I _ C. destruct (what_was_sent_is_old w G s I) as (A & _). rewrite C in A. lia.
    + rewrite set_other in H by exact D. rewrite set_other by exact D. exact (what_is_stored_works w G x d H).
Qed.

Lemma an_answer_is_sound : forall w s, sound w -> In s (on_the_way w) -> sound (answered w s).
Proof.
  intros w s G I. set (rest := filter (fun other => negb (answer other =? answer s)) (on_the_way w)).
  assert (R : forall t, In t rest <-> In t (on_the_way w) /\ answer t <> answer s).
  { intros t. unfold rest. rewrite filter_In, negb_true_iff, Nat.eqb_neq. reflexivity. }
  assert (Same : forall h c, stored w h = Some c -> ~ (h = sent_for s /\ c = sent_with s) ->
    (exists t, In t rest /\ sent_for t = h /\ sent_with t = c /\ live w h = answer t
       /\ forall u, In u rest -> sent_for u = h -> sent_with u = c -> u = t)
    \/ ((forall t, In t rest -> sent_for t = h -> sent_with t <> c) /\ token_of c = live w h)).
  { intros h c H D. destruct (what_is_stored_works w G h c H) as [(t & It & F & C & L & Q)|(Q & L)].
    - left. exists t. split.
      + apply R. split; [exact It|]. intros E. apply (answers_differ w G t s It I) in E. subst t. apply D. auto.
      + repeat split; try assumption. intros u Iu. apply R in Iu. destruct Iu as (Iu & _). apply Q. exact Iu.
    - right. split; [|exact L]. intros t It. apply R in It. destruct It as (It & _). apply Q. exact It. }
  unfold answered. fold rest.
  assert (Drop : (forall c, stored w (sent_for s) = Some c -> c <> sent_with s) ->
    sound (A_world (link w) (sharing w) (stored w) (live w) rest (next w))).
  { intros D. constructor; cbn.
    - exact (links_are_old w G).
    - exact (credentials_are_old w G).
    - intros t It. apply R in It. exact (what_was_sent_is_old w G t (proj1 It)).
    - intros t u It Iu. apply R in It, Iu. exact (answers_differ w G t u (proj1 It) (proj1 Iu)).
    - intros t u It Iu. apply R in It, Iu. exact (no_answer_was_sent w G t u (proj1 It) (proj1 Iu)).
    - intros t h c It H. apply R in It. exact (no_answer_is_stored w G t h c (proj1 It) H).
    - intros h c H. apply Same; [exact H|]. intros (-> & E). exact (D c H E). }
  destruct (stored w (sent_for s)) as [c|] eqn:H; [|apply Drop; intros c E; discriminate E].
  destruct (same_credential c (sent_with s)) eqn:E.
  2:{ apply Drop. intros d Hd C. injection Hd as <-. apply same_credential_is_equal in C. rewrite C in E. discriminate E. }
  apply same_credential_is_equal in E. subst c.
  assert (Live : live w (sent_for s) = answer s).
  { destruct (what_is_stored_works w G _ _ H) as [(t & It & F & C & L & Q)|(Q & _)].
    - rewrite L. rewrite (Q s I eq_refl eq_refl). reflexivity.
    - exfalso. exact (Q s I eq_refl eq_refl). }
  destruct (what_was_sent_is_old w G s I) as (A1 & A2 & A3).
  constructor; cbn.
  - exact (links_are_old w G).
  - intros h c Hc. destruct (holder_or_not h (sent_for s)) as [->|D].
    + rewrite set_same in Hc. injection Hc as <-. cbn. lia.
    + rewrite set_other in Hc by exact D. exact (credentials_are_old w G h c Hc).
  - intros t It. apply R in It. exact (what_was_sent_is_old w G t (proj1 It)).
  - intros t u It Iu. apply R in It, Iu. exact (answers_differ w G t u (proj1 It) (proj1 Iu)).
  - intros t u It Iu. apply R in It, Iu. exact (no_answer_was_sent w G t u (proj1 It) (proj1 Iu)).
  - intros t h c It Hc. apply R in It. destruct (holder_or_not h (sent_for s)) as [->|D].
    + rewrite set_same in Hc. injection Hc as <-. cbn. intros E. apply (proj2 It). symmetry. exact E.
    + rewrite set_other in Hc by exact D. exact (no_answer_is_stored w G t h c (proj1 It) Hc).
  - intros h c Hc. destruct (holder_or_not h (sent_for s)) as [->|D].
    + rewrite set_same in Hc. injection Hc as <-. right. cbn. split; [|symmetry; exact Live].
      intros t It _ C. apply R in It. apply (no_answer_was_sent w G s t I (proj1 It)). rewrite C. reflexivity.
    + rewrite set_other in Hc by exact D. apply Same; [exact Hc|]. intros (E & _). contradiction.
Qed.

Lemma whatever_happens_is_sound : forall w x, sound w -> happens w x -> sound x.
Proof.
  intros w x G H. destruct H as [k c H N|s I|k|source others c H N|these|these|these|these].
  - set (h := holder_of w k) in *. cbn in N. destruct (is_renewing w h c) eqn:E; [discriminate N|]. clear N.
    pose proof (not_renewing w h c E) as Free. destruct (credentials_are_old w G h c H) as (C1 & C2).
    constructor; cbn.
    + intros a. pose proof (links_are_old w G a). lia.
    + intros a d Hd. destruct (credentials_are_old w G a d Hd). lia.
    + intros s [<-|I]; [cbn; lia|]. destruct (what_was_sent_is_old w G s I) as (A & B & C). lia.
    + intros s t [<-|Is] [<-|It] Q; [reflexivity| | |exact (answers_differ w G s t Is It Q)]; cbn in Q.
      * destruct (what_was_sent_is_old w G t It) as (_ & _ & B). lia.
      * destruct (what_was_sent_is_old w G s Is) as (_ & _ & B). lia.
    + intros s t [<-|Is] [<-|It]; cbn.
      * lia.
      * destruct (what_was_sent_is_old w G t It) as (_ & B & _). lia.
      * intros Q. exact (no_answer_is_stored w G s h c Is H (eq_sym Q)).
      * exact (no_answer_was_sent w G s t Is It).
    + intros s a d [<-|Is] Hd; cbn; [destruct (credentials_are_old w G a d Hd); lia|exact (no_answer_is_stored w G s a d Is Hd)].
    + intros a d Hd. destruct (holder_or_not a h) as [->|D].
      * rewrite H in Hd. injection Hd as <-. left. exists (A_sent h c (next w)). cbn. rewrite set_same.
        repeat split; try reflexivity; [left; reflexivity|]. intros t [<-|It] F C; [reflexivity|].
        exfalso. exact (Free t It F C).
      * rewrite set_other by exact D. destruct (what_is_stored_works w G a d Hd) as [(s & Is & F & C & L & Q)|(Q & L)].
        -- left. exists s. repeat split; try assumption; [right; exact Is|]. intros t [<-|It] F' C'; [exfalso; apply D; symmetry; exact F'|exact (Q t It F' C')].
        -- right. split; [|exact L]. intros s [<-|Is] F'; [exfalso; apply D; symmetry; exact F'|exact (Q s Is F')].
  - apply an_answer_is_sound; assumption.
  - apply a_login_is_sound; cbn; try lia; [exact G|]. intros s I.
    destruct (what_was_sent_is_old w G s I) as (_ & _ & B). lia.
  - destruct (credentials_are_old w G _ _ H) as (C1 & C2).
    assert (T : token_of c = live w (Its_own source)).
    { destruct (what_is_stored_works w G _ _ H) as [(s & I & F & C & _)|(_ & L)]; [|exact L].
      exfalso. exact (not_renewing w _ _ N s I F C). }
    set (y := with_login w The_shared (A_credential (next w) (token_of c)) (live w (Its_own source)) (S (next w))).
    assert (Y : sound y).
    { apply a_login_is_sound; cbn; try lia; [exact G|]. intros s I. exact (no_answer_is_stored w G s _ c I H). }
    unfold joined. apply (fewer_is_sound y); [exact Y|lia|intros a; apply a_sound_link; exact Y|apply still_there].
  - set (y := with_login w The_shared (A_credential (next w) (S (next w))) (S (next w)) (S (S (next w)))).
    assert (Y : sound y).
    { apply a_login_is_sound; cbn; try lia; [exact G|]. intros s I.
      destruct (what_was_sent_is_old w G s I) as (_ & _ & B). lia. }
    unfold joined. apply (fewer_is_sound y); [exact Y|lia|intros a; apply a_sound_link; exact Y|apply still_there].
  - unfold joined. apply (fewer_is_sound w); [exact G|lia|intros a; apply a_sound_link; exact G|apply still_there].
  - unfold left_by. apply (fewer_is_sound w); [exact G|lia|intros a; apply a_sound_link; exact G|apply still_there].
  - cbn. apply (fewer_is_sound w); [exact G|lia|intros a; apply a_sound_link; exact G|].
    intros h c Hc. destruct (holder_or_not h The_shared) as [->|D]; [rewrite set_same in Hc; discriminate Hc|].
    rewrite set_other in Hc by exact D. exact (still_there w these h c Hc).
Qed.

Lemma everything_is_sound : forall w x, at_first w -> comes_to w x -> sound x.
Proof.
  intros w x (Sn & W & L) C. induction C as [|x y C IH H]; [|exact (whatever_happens_is_sound x y IH H)].
  constructor.
  - exact L.
  - intros h c H. rewrite Sn in H. discriminate H.
  - rewrite W. intros s I. destruct I.
  - rewrite W. intros s t I. destruct I.
  - rewrite W. intros s t I. destruct I.
  - rewrite W. intros s h c I. destruct I.
  - intros h c H. rewrite Sn in H. discriminate H.
Qed.

(** A login that masc keeps is one that the service still takes, whoever left,
    joined, logged in or was deleted while its renewal was on the way. *)
Theorem a_kept_login_still_works :
  forall w x h c,
    at_first w -> comes_to w x -> stored x h = Some c -> is_renewing x h c = false -> token_of c = live x h.
Proof.
  intros w x h c F C H N. pose proof (everything_is_sound w x F C) as G.
  destruct (what_is_stored_works x G h c H) as [(s & I & Fr & Cr & _)|(_ & L)]; [|exact L].
  exfalso. exact (not_renewing x h c N s I Fr Cr).
Qed.

(** Why the Keeper that asked is not looked at: to drop the answer for a token
    that is still the stored one ends the login for everybody. *)
Theorem a_dropped_answer_ends_the_login :
  forall w x s,
    at_first w -> comes_to w x -> In s (on_the_way x) -> stored x (sent_for s) = Some (sent_with s) ->
    token_of (sent_with s) <> live x (sent_for s).
Proof.
  intros w x s F C I H. pose proof (everything_is_sound w x F C) as G.
  destruct (what_is_stored_works x G _ _ H) as [(t & It & _ & _ & L & Q)|(Q & _)].
  - rewrite L. rewrite <- (Q s I eq_refl eq_refl). exact (no_answer_is_stored x G s _ _ I H).
  - exfalso. exact (Q s I eq_refl eq_refl).
Qed.

(** What a call captured, and how it stands in a later world. *)
Record captured := A_capture { who : keeper; its_link : nat; its_credential : credential }.

Definition stands_in (w : world) (c : captured) : standing :=
  match stored w (holder_of w (who c)) with
  | None => Taken_off
  | Some now =>
    standing_of (link w (who c) =? its_link c) (login_of now =? login_of (its_credential c))
      (token_of now =? token_of (its_credential c))
  end.

Local Arguments chosen_in : simpl never.

Lemma a_link_is_kept_or_new :
  forall w x k, happens w x ->
    next w <= next x /\ ((link x k = link w k /\ sharing x k = sharing w k) \/ next w <= link x k < next x).
Proof.
  intros w x k H. destruct H as [a c _ _|s _|a|source others c _ _|these|these|these|these]; cbn;
    unfold link_after; cbn; try (split; [lia|left; split; reflexivity]).
  all: match goal with |- context [if ?b then _ else _] => destruct b end; (split; [lia|]); [right; lia|left; split; reflexivity].
Qed.

Lemma a_link_never_returns :
  forall w x k, comes_to w x ->
    next w <= next x /\ ((link x k = link w k /\ sharing x k = sharing w k) \/ next w <= link x k).
Proof.
  intros w x k C. induction C as [|x y C (N & IH) H]; [split; [lia|left; auto]|].
  destruct (a_link_is_kept_or_new x y k H) as (N' & [(L & S)|L]); split; try lia.
  destruct IH as [(L' & S')|L']; [left; split; congruence|right; lia].
Qed.

(** As long as a Keeper's link is the same, its token comes from the same
    place, so a call may remember the place with the link. *)
Theorem the_same_link_reads_the_same_place :
  forall w x k, link w k < next w -> comes_to w x -> link x k = link w k -> holder_of x k = holder_of w k.
Proof.
  intros w x k O C L. destruct (a_link_never_returns w x k C) as (_ & [(_ & S)|N]); [|lia].
  unfold holder_of. rewrite S. reflexivity.
Qed.

(** A call of a Keeper that was taken off stays taken off, also when the Keeper
    is given the login again. *)
Theorem whoever_was_taken_off_stays_off :
  forall w x these c,
    In (who c) these -> its_link c = link w (who c) -> link w (who c) < next w ->
    comes_to (left_by w these) x -> stands_in x c = Taken_off.
Proof.
  intros w x these c I L O C. unfold stands_in. destruct (stored x (holder_of x (who c))) as [now|]; [|reflexivity].
  assert (Ch : chosen_in these (who c) = true).
  { apply existsb_exists. exists (who c). split; [exact I|]. apply same_keeper_is_equal. reflexivity. }
  destruct (a_link_never_returns _ x (who c) C) as (_ & [(K & _)|K]); cbn in K; unfold link_after in K.
  - rewrite Ch in K. replace (link x (who c) =? its_link c) with false; [reflexivity|]. symmetry. apply Nat.eqb_neq. lia.
  - replace (link x (who c) =? its_link c) with false; [reflexivity|]. symmetry. apply Nat.eqb_neq. lia.
Qed.

(** The calls of the others do not notice that a Keeper was taken off. *)
Theorem the_others_go_on :
  forall w these c, ~ In (who c) these -> stands_in (left_by w these) c = stands_in w c.
Proof.
  intros w these c N.
  assert (Ch : chosen_in these (who c) = false).
  { destruct (chosen_in these (who c)) eqn:E; [|reflexivity]. apply existsb_exists in E. destruct E as (k & I & S).
    apply same_keeper_is_equal in S. subst k. contradiction. }
  unfold stands_in, holder_of, left_by, link_after, without_own. cbn. rewrite Ch.
  destruct (sharing w (who c)); [reflexivity|]. cbn. rewrite Ch. reflexivity.
Qed.

(** One renewal reaches every Keeper of the login. Nobody is told that its call
    was passed over; each one takes the new token. *)
Theorem one_renewal_reaches_everybody :
  forall w x s c,
    at_first w -> comes_to w x -> In s (on_the_way x) -> holder_of x (who c) = sent_for s ->
    stored x (sent_for s) = Some (sent_with s) -> stands_in x c = Current ->
    to_renew (stands_in (answered x s) c) false = Take_the_new_token.
Proof.
  intros w x s c F C I P H N. pose proof (everything_is_sound w x F C) as G.
  unfold stands_in in *. rewrite P, H in N. unfold answered, holder_of in *. cbn.
  rewrite H. rewrite P. replace (same_credential (sent_with s) (sent_with s)) with true
    by (symmetry; apply same_credential_is_equal; reflexivity).
  rewrite set_same. cbn. unfold standing_of in *.
  destruct (link x (who c) =? its_link c); [|discriminate N].
  destruct (login_of (sent_with s) =? login_of (its_credential c)); [|discriminate N].
  destruct (token_of (sent_with s) =? token_of (its_credential c)) eqn:T; [|discriminate N].
  apply Nat.eqb_eq in T. replace (answer s =? token_of (its_credential c)) with false; [reflexivity|].
  symmetry. apply Nat.eqb_neq. rewrite <- T. intros E. exact (no_answer_was_sent x G s s I I E).
Qed.

(** A new login may be another account. No earlier call goes on with it, no
    earlier answer or refusal is written over it. *)
Theorem a_new_login_is_never_taken_for_a_renewal :
  forall w x k c,
    at_first w -> comes_to w x -> holder_of x (who c) = holder_of x k -> login_of (its_credential c) < next x ->
    let after := with_login x (holder_of x k) (A_credential (next x) (S (next x))) (S (next x)) (S (S (next x))) in
    session_goes_on (stands_in after c) = false
    /\ same_credential (A_credential (next x) (S (next x))) (its_credential c) = false.
Proof.
  intros w x k c F C P O after. unfold stands_in, after, with_login, holder_of in *. cbn. rewrite P, set_same. cbn.
  assert (D : (next x =? login_of (its_credential c)) = false) by (apply Nat.eqb_neq; lia).
  unfold same_credential, keeps_answer. cbn [login_of token_of]. rewrite D.
  split; [|reflexivity]. unfold standing_of. destruct (link x (who c) =? its_link c); reflexivity.
Qed.

End Time.
