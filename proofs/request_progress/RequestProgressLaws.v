(** What the host keeps about one request that a model judges, and how the
    judgment reaches the Task or the Goal it is about.

    The record is a list of facts. A fact is taken only when it follows what
    the record holds, and [add] is that table:
    [lib/lane_addon/lane_addon_request_progress.ml] asks it for every fact it
    writes and for every fact it reads back.

    The judgment then changes something that other people change too. [shown]
    says what a look at it means, and [ended] whether the look after the call
    showed an end. What that call answered is written down and decides
    nothing. The pass in [lib/lane_addon/lane_addon_request_commit.ml] asks
    both.

    [owes] says what a restart still has to do with a record.

    The host hands in the functions that compare values. No theorem assumes
    that they are equality. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** What was seen of a request that was sent and has no judgment yet. *)
Inductive sighting (J : Type) :=
  | Waiting (e : J)
  | Outcome_unknown (e : J)
  | Absent (e : J).
Arguments Waiting {J}. Arguments Outcome_unknown {J}. Arguments Absent {J}.

Inductive refusal_stage :=
  | Before_dispatch
  | Execution.

Record no_answer (J : Type) := { stage : refusal_stage; evidence : J }.
Arguments stage {J}. Arguments evidence {J}.

(** The state that a judgment starts from and the state it leads to. *)
Record edit (J : Type) := { before : J; after : J }.
Arguments before {J}. Arguments after {J}.

Record settling (J : Type) := { judgment : J; change : edit J }.
Arguments judgment {J}. Arguments change {J}.

(** The request that takes over from a refused one. *)
Record child (T : Type) := { request_id : T; request_digest : T }.
Arguments request_id {T}. Arguments request_digest {T}.

(** Where the request stands. *)
Inductive standing (J T : Type) :=
  | Captured
  | Admission_wait (e : J)
  | Dispatch_pending (seen : option (sighting J))
  | Judged (j : J)
  | Committing (c : settling J)
  | Commit_unknown (c : settling J) (e : J)
  | Finished (c : settling J)
  | Conflicted (c : settling J) (found : J)
  | Rejected (r : no_answer J)
  | Subdividing (r : no_answer J) (s : child T)
  | Subdivided (r : no_answer J) (s : child T).
Arguments Captured {J T}. Arguments Admission_wait {J T}. Arguments Dispatch_pending {J T}.
Arguments Judged {J T}. Arguments Committing {J T}. Arguments Commit_unknown {J T}.
Arguments Finished {J T}. Arguments Conflicted {J T}. Arguments Rejected {J T}.
Arguments Subdividing {J T}. Arguments Subdivided {J T}.

(** The two rows that the run registry gets about the request. Each is written
    into the record before it is published, and acknowledged by its digest. *)
Inductive observer_stage :=
  | Registration
  | Completion.

Inductive note (R T : Type) :=
  | Intended (s : observer_stage) (r : R)
  | Recorded (s : observer_stage) (d : T).
Arguments Intended {R T}. Arguments Recorded {R T}.

Inductive publication (R : Type) :=
  | Unobserved
  | Pending (r : R)
  | Acknowledged (r : R).
Arguments Unobserved {R}. Arguments Pending {R}. Arguments Acknowledged {R}.

Record notes (R : Type) := { registration : publication R; completion : publication R }.
Arguments registration {R}. Arguments completion {R}.

(** An approval that a request asked for before anything was sent. *)
Inductive approval_fact (A W : Type) :=
  | Intent_pending (i : A)
  | Waiting_for_approval (i : A) (w : W).
Arguments Intent_pending {A W}. Arguments Waiting_for_approval {A W}.

Inductive fact (J T A W R : Type) :=
  | Approval_intended (i : A)
  | Approval_wait_retained (w : W)
  | Transport_observed (e : J)
  | Dispatch_intended
  | Admission_declined (e : J)
  | Execution_observed (o : sighting J)
  | Judgment_retained (j : J)
  | Commit_intended (c : edit J)
  | Commit_uncertain (e : J)
  | Commit_retry_observed (b : J)
  | Commit_observed (a : J)
  | Commit_conflicted (o : J)
  | Refused (r : no_answer J)
  | Successor_intended (s : child T)
  | Successor_observed (id : T)
  | Observer (n : note R T).
Arguments Approval_intended {J T A W R}. Arguments Approval_wait_retained {J T A W R}.
Arguments Transport_observed {J T A W R}. Arguments Dispatch_intended {J T A W R}.
Arguments Admission_declined {J T A W R}. Arguments Execution_observed {J T A W R}.
Arguments Judgment_retained {J T A W R}. Arguments Commit_intended {J T A W R}.
Arguments Commit_uncertain {J T A W R}. Arguments Commit_retry_observed {J T A W R}.
Arguments Commit_observed {J T A W R}. Arguments Commit_conflicted {J T A W R}.
Arguments Refused {J T A W R}. Arguments Successor_intended {J T A W R}.
Arguments Successor_observed {J T A W R}. Arguments Observer {J T A W R}.

(** The record. [events_rev] holds the newest fact first. *)
Record kept (J T A W R : Type) := {
  events_rev : list (fact J T A W R);
  phase : standing J T;
  approval : option (approval_fact A W);
  transport : option J;
  observer : notes R
}.
Arguments events_rev {J T A W R}. Arguments phase {J T A W R}. Arguments approval {J T A W R}.
Arguments transport {J T A W R}. Arguments observer {J T A W R}.

(** Why a fact is not taken. *)
Inductive misfit :=
  | Out_of_order
  | Not_where_the_change_starts
  | Not_where_the_change_leads
  | No_other_state
  | Another_child
  | Not_over
  | Transport_known
  | Approval_unlinked
  | Note_out_of_order.

Inductive answer (S : Type) :=
  | Taken (now : S)
  | Left_out (why : misfit).
Arguments Taken {S}. Arguments Left_out {S}.

(** What a look at the Task or the Goal means for the change. *)
Inductive outcome (J : Type) :=
  | Made (v : J)
  | Overtaken (v : J).
Arguments Made {J}. Arguments Overtaken {J}.

Inductive view (J : Type) :=
  | Still_before (v : J)
  | Over (o : outcome J).
Arguments Still_before {J}. Arguments Over {J}.

(** What a restart still has to do. *)
Inductive owed :=
  | Nothing_owed
  | The_change
  | The_report.

Section Record.
Context {J T A W R : Type}.
Variable same : J -> J -> bool.
Variable same_text : T -> T -> bool.
Variable links : A -> W -> bool.
Variable digest_of : R -> T.

Local Abbreviation place := (standing J T).
Local Abbreviation event := (fact J T A W R).
Local Abbreviation record := (kept J T A W R).

(** Nothing more is sent, judged or changed for the request. *)
Definition is_over (p : place) : bool :=
  match p with
  | Finished _ | Conflicted _ _ | Rejected _ | Subdividing _ _ | Subdivided _ _ => true
  | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
  | Commit_unknown _ _ => false
  end.

Definition step (p : place) (f : event) : answer place :=
  match f with
  | Transport_observed _ => Taken p
  | Approval_intended _ | Approval_wait_retained _ =>
    match p with
    | Captured => Taken p
    | _ => Left_out Out_of_order
    end
  | Observer (Intended Completion _) => if is_over p then Taken p else Left_out Not_over
  | Observer (Intended Registration _) | Observer (Recorded _ _) => Taken p
  | Dispatch_intended =>
    match p with
    | Captured | Admission_wait _ => Taken (Dispatch_pending None)
    | _ => Left_out Out_of_order
    end
  | Admission_declined e =>
    match p with
    | Dispatch_pending None => Taken (Admission_wait e)
    | _ => Left_out Out_of_order
    end
  | Execution_observed o =>
    match p with
    | Dispatch_pending _ => Taken (Dispatch_pending (Some o))
    | _ => Left_out Out_of_order
    end
  | Judgment_retained j =>
    match p with
    | Dispatch_pending _ => Taken (Judged j)
    | _ => Left_out Out_of_order
    end
  | Commit_intended c =>
    match p with
    | Judged j => Taken (Committing {| judgment := j; change := c |})
    | _ => Left_out Out_of_order
    end
  | Commit_uncertain e =>
    match p with
    | Committing c | Commit_unknown c _ => Taken (Commit_unknown c e)
    | _ => Left_out Out_of_order
    end
  | Commit_retry_observed b =>
    match p with
    | Commit_unknown c _ =>
      if same b c.(change).(after) then Left_out Not_where_the_change_starts
      else if same b c.(change).(before) then Taken (Committing c)
      else Left_out Not_where_the_change_starts
    | _ => Left_out Out_of_order
    end
  | Commit_observed a =>
    match p with
    | Committing c | Commit_unknown c _ =>
      if same a c.(change).(after) then Taken (Finished c) else Left_out Not_where_the_change_leads
    | _ => Left_out Out_of_order
    end
  | Commit_conflicted o =>
    match p with
    | Committing c | Commit_unknown c _ =>
      if same o c.(change).(after) then Left_out No_other_state
      else if same o c.(change).(before) then Left_out No_other_state
      else Taken (Conflicted c o)
    | _ => Left_out Out_of_order
    end
  | Refused r =>
    match p, r.(stage) with
    | (Captured | Admission_wait _), Before_dispatch | Dispatch_pending _, Execution => Taken (Rejected r)
    | _, _ => Left_out Out_of_order
    end
  | Successor_intended s =>
    match p with
    | Rejected r => Taken (Subdividing r s)
    | _ => Left_out Out_of_order
    end
  | Successor_observed id =>
    match p with
    | Subdividing r s => if same_text id s.(request_id) then Taken (Subdivided r s) else Left_out Another_child
    | _ => Left_out Out_of_order
    end
  end.

(** A completion is noted after a registration, and each note is acknowledged
    by the digest of the row that it announced. *)
Definition write_note (n : notes R) (e : note R T) : option (notes R) :=
  match e with
  | Intended Registration r =>
    match n.(registration), n.(completion) with
    | Unobserved, Unobserved => Some {| registration := Pending r; completion := Unobserved |}
    | _, _ => None
    end
  | Intended Completion r =>
    match n.(registration), n.(completion) with
    | (Pending _ | Acknowledged _), Unobserved =>
      Some {| registration := n.(registration); completion := Pending r |}
    | _, _ => None
    end
  | Recorded Registration d =>
    match n.(registration) with
    | Pending r =>
      if same_text (digest_of r) d
      then Some {| registration := Acknowledged r; completion := n.(completion) |} else None
    | _ => None
    end
  | Recorded Completion d =>
    match n.(registration), n.(completion) with
    | Acknowledged _, Pending r =>
      if same_text (digest_of r) d
      then Some {| registration := n.(registration); completion := Acknowledged r |} else None
    | _, _ => None
    end
  end.

Definition transport_after (t : option J) (f : event) : option (option J) :=
  match f with
  | Transport_observed e => match t with None => Some (Some e) | Some _ => None end
  | _ => Some t
  end.

Definition approval_after (a : option (approval_fact A W)) (f : event)
  : option (option (approval_fact A W)) :=
  match f with
  | Approval_intended i => match a with None => Some (Some (Intent_pending i)) | Some _ => None end
  | Approval_wait_retained w =>
    match a with
    | Some (Intent_pending i) => if links i w then Some (Some (Waiting_for_approval i w)) else None
    | _ => None
    end
  | _ => Some a
  end.

Definition notes_after (n : notes R) (f : event) : option (notes R) :=
  match f with
  | Observer e => write_note n e
  | _ => Some n
  end.

Definition nothing_noted : notes R := {| registration := Unobserved; completion := Unobserved |}.

Definition captured : record :=
  {| events_rev := []; phase := Captured; approval := None; transport := None; observer := nothing_noted |}.

Definition add (k : record) (f : event) : answer record :=
  match transport_after k.(transport) f with
  | None => Left_out Transport_known
  | Some t =>
    match approval_after k.(approval) f with
    | None => Left_out Approval_unlinked
    | Some a =>
      match step k.(phase) f with
      | Left_out why => Left_out why
      | Taken p =>
        match notes_after k.(observer) f with
        | None => Left_out Note_out_of_order
        | Some n =>
          Taken {| events_rev := f :: k.(events_rev); phase := p; approval := a;
                   transport := t; observer := n |}
        end
      end
    end
  end.

(** A judgment, and a change under way, are finished by a restart. What is
    over is told to the registry until the registry's acknowledgement is in
    the record. *)
Definition owes (k : record) : owed :=
  match k.(phase) with
  | Judged _ | Committing _ | Commit_unknown _ _ => The_change
  | Finished _ | Conflicted _ _ =>
    match k.(observer).(completion) with
    | Acknowledged _ => Nothing_owed
    | Unobserved | Pending _ => The_report
    end
  | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _ | Subdividing _ _
  | Subdivided _ _ => Nothing_owed
  end.

(** * Every record is what its facts say *)

Fixpoint walk (k : record) (fs : list event) : option record :=
  match fs with
  | [] => Some k
  | f :: rest =>
    match add k f with
    | Taken k' => walk k' rest
    | Left_out _ => None
    end
  end.

Inductive reached : record -> Prop :=
  | At_first : reached captured
  | Then k f k' : reached k -> add k f = Taken k' -> reached k'.

Lemma add_parts k f k' :
  add k f = Taken k' ->
  transport_after k.(transport) f = Some k'.(transport) /\
  approval_after k.(approval) f = Some k'.(approval) /\
  step k.(phase) f = Taken k'.(phase) /\
  notes_after k.(observer) f = Some k'.(observer) /\
  k'.(events_rev) = f :: k.(events_rev).
Proof.
  unfold add. intros H.
  destruct (transport_after _ _) as [t |]; [| discriminate].
  destruct (approval_after _ _) as [a |]; [| discriminate].
  destruct (step _ _) as [p | why]; [| discriminate].
  destruct (notes_after _ _) as [n |]; [| discriminate].
  injection H as <-. repeat split; reflexivity.
Qed.

Lemma walk_app k a b :
  walk k (a ++ b) = match walk k a with Some k' => walk k' b | None => None end.
Proof.
  revert k. induction a as [| f a IH]; intros k; simpl; [reflexivity |].
  destruct (add k f) as [k' | why]; [apply IH | reflexivity].
Qed.

Lemma walk_split k a f b k' :
  walk k (a ++ f :: b) = Some k' ->
  exists k1 k2, walk k a = Some k1 /\ add k1 f = Taken k2 /\ walk k2 b = Some k'.
Proof.
  rewrite walk_app. destruct (walk k a) as [k1 |]; [| discriminate]. simpl.
  destruct (add k1 f) as [k2 | why] eqn:E; [| discriminate].
  intros H. exists k1, k2. repeat split; assumption.
Qed.

Lemma walk_reached k fs k' : reached k -> walk k fs = Some k' -> reached k'.
Proof.
  revert k. induction fs as [| f fs IH]; intros k Hk; simpl.
  - intros [= <-]. exact Hk.
  - destruct (add k f) as [k1 | why] eqn:E; [| discriminate].
    apply IH. exact (Then k f k1 Hk E).
Qed.

Lemma walk_events k fs k' :
  walk k fs = Some k' -> rev k'.(events_rev) = rev k.(events_rev) ++ fs.
Proof.
  revert k. induction fs as [| f fs IH]; intros k; simpl.
  - intros [= <-]. rewrite app_nil_r. reflexivity.
  - destruct (add k f) as [k1 | why] eqn:E; [| discriminate].
    intros H. rewrite (IH _ H). apply add_parts in E. destruct E as (_ & _ & _ & _ & ->).
    simpl. rewrite <- app_assoc. reflexivity.
Qed.

(** The record holds every fact that it took, in order. *)
Theorem a_record_holds_every_fact_it_took fs k :
  walk captured fs = Some k -> rev k.(events_rev) = fs.
Proof. intros H. rewrite (walk_events _ _ _ H). reflexivity. Qed.

(** Reading its facts back gives the same record. *)
Theorem a_record_read_back_is_the_same k :
  reached k -> walk captured (rev k.(events_rev)) = Some k.
Proof.
  induction 1 as [| k f k' Hk IH E]; [reflexivity |].
  pose proof E as P. apply add_parts in P. destruct P as (_ & _ & _ & _ & ->).
  simpl. rewrite walk_app, IH. simpl. rewrite E. reflexivity.
Qed.

(** Splits a step into the cases that the table takes. *)
Ltac by_the_table H :=
  unfold step in H; cbn in H; try discriminate H;
  repeat match type of H with
  | context [match ?x with _ => _ end] => destruct x eqn:?; cbn in H; try discriminate H
  end;
  inversion H; subst; clear H.

(** * One request, sent once *)

Definition can_send (p : place) : bool :=
  match p with
  | Captured | Admission_wait _ => true
  | _ => false
  end.

Definition declines (f : event) : bool :=
  match f with
  | Admission_declined _ => true
  | _ => false
  end.

Lemma sent_stays_sent p f p' :
  step p f = Taken p' -> can_send p = false -> declines f = false -> can_send p' = false.
Proof.
  intros H Hp Hf. destruct f; try discriminate Hf; destruct p; try discriminate Hp;
    by_the_table H; reflexivity.
Qed.

Fixpoint any_decline (fs : list event) : bool :=
  match fs with
  | [] => false
  | f :: rest => declines f || any_decline rest
  end.

Lemma any_decline_in fs : any_decline fs = true -> exists e, In (Admission_declined e) fs.
Proof.
  induction fs as [| f fs IH]; simpl; [discriminate |].
  destruct (declines f) eqn:E; simpl.
  - intros _. destruct f; try discriminate E. exists e. left. reflexivity.
  - intros H. destruct (IH H) as [e He]. exists e. right. exact He.
Qed.

Lemma walk_stays_sent k fs k' :
  walk k fs = Some k' -> can_send k.(phase) = false -> any_decline fs = false ->
  can_send k'.(phase) = false.
Proof.
  revert k. induction fs as [| f fs IH]; intros k; simpl.
  - intros [= <-] Hp _. exact Hp.
  - destruct (add k f) as [k1 | why] eqn:E; [| discriminate].
    intros H Hp Hd. apply orb_false_iff in Hd. destruct Hd as [Hf Hd].
    apply add_parts in E. destruct E as (_ & _ & Hs & _ & _).
    exact (IH _ H (sent_stays_sent _ _ _ Hs Hp Hf) Hd).
Qed.

(** Between two sends of one request the provider said that it had not taken
    the first. *)
Theorem a_request_is_sent_again_only_after_it_was_declined a b c k :
  walk captured (a ++ Dispatch_intended :: b ++ Dispatch_intended :: c) = Some k ->
  exists e, In (Admission_declined e) b.
Proof.
  intros H. apply walk_split in H. destruct H as (k1 & k2 & _ & Hsend & H).
  apply walk_split in H. destruct H as (k3 & k4 & Hb & Hagain & _).
  destruct (any_decline b) eqn:E; [exact (any_decline_in b E) | exfalso].
  apply add_parts in Hsend. destruct Hsend as (_ & _ & Hs & _ & _).
  assert (Hp : can_send k2.(phase) = false).
  { destruct k1.(phase); simpl in Hs; try discriminate Hs; injection Hs as <-; reflexivity. }
  pose proof (walk_stays_sent _ _ _ Hb Hp E) as Hq.
  apply add_parts in Hagain. destruct Hagain as (_ & _ & Hs' & _ & _).
  destruct k3.(phase); simpl in Hs', Hq; discriminate.
Qed.

(** It was seen to run, was judged or came to an end. *)
Definition past_sending (p : place) : bool :=
  match p with
  | Captured | Admission_wait _ | Dispatch_pending None => false
  | _ => true
  end.

Lemma past_sending_stays p f p' :
  step p f = Taken p' -> past_sending p = true -> past_sending p' = true.
Proof.
  intros H Hp. destruct f; destruct p as [| | [o' |] | | | | | | | |]; try discriminate Hp;
    by_the_table H; reflexivity.
Qed.

Lemma never_sent_past_sending k fs k' :
  walk k fs = Some k' -> past_sending k.(phase) = true -> ~ In Dispatch_intended fs.
Proof.
  revert k. induction fs as [| f fs IH]; intros k; simpl; [intros _ _ [] |].
  destruct (add k f) as [k1 | why] eqn:E; [| discriminate].
  intros H Hp [-> | Hin]; apply add_parts in E; destruct E as (_ & _ & Hs & _ & _).
  - destruct k.(phase); simpl in Hs, Hp; discriminate.
  - exact (IH _ H (past_sending_stays _ _ _ Hs Hp) Hin).
Qed.

(** A request that was seen to run is never sent again, whatever is heard of
    it later. *)
Theorem a_request_seen_to_run_is_never_sent_again a o b k :
  walk captured (a ++ Execution_observed o :: b) = Some k -> ~ In Dispatch_intended b.
Proof.
  intros H. apply walk_split in H. destruct H as (k1 & k2 & _ & E & H).
  apply (never_sent_past_sending _ _ _ H). apply add_parts in E. destruct E as (_ & _ & Hs & _ & _).
  destruct k1.(phase); simpl in Hs; try discriminate Hs. injection Hs as <-. reflexivity.
Qed.

Lemma captured_stays_behind p f : step p f = Taken Captured -> p = Captured.
Proof.
  intros H. destruct f; destruct p; try reflexivity; by_the_table H; discriminate.
Qed.

Definition asks_approval (f : event) : bool :=
  match f with
  | Approval_intended _ | Approval_wait_retained _ => true
  | _ => false
  end.

Lemma captured_sent_nothing k :
  reached k -> k.(phase) = Captured -> ~ In Dispatch_intended k.(events_rev).
Proof.
  induction 1 as [| k f k' Hk IH E]; intros Hp; [intros [] |].
  apply add_parts in E. destruct E as (_ & _ & Hs & _ & ->). rewrite Hp in Hs.
  pose proof (captured_stays_behind _ _ Hs) as Hq. rewrite Hq in Hs.
  intros [-> | Hin]; [discriminate Hs | exact (IH Hq Hin)].
Qed.

(** A person is asked before anything was sent, and not later. *)
Theorem an_approval_is_asked_before_the_first_send a f b k :
  walk captured (a ++ f :: b) = Some k -> asks_approval f = true -> ~ In Dispatch_intended a.
Proof.
  intros H Hf. apply walk_split in H. destruct H as (k1 & k2 & Ha & E & _).
  assert (Hr : reached k1) by exact (walk_reached _ _ _ At_first Ha).
  apply add_parts in E. destruct E as (_ & _ & Hs & _ & _).
  assert (Hp : k1.(phase) = Captured).
  { destruct f; try discriminate Hf; destruct k1.(phase); simpl in Hs; try discriminate Hs; reflexivity. }
  rewrite <- (a_record_holds_every_fact_it_took _ _ Ha).
  intros Hin. apply (captured_sent_nothing _ Hr Hp).
  revert Hin. generalize k1.(events_rev). intros l. induction l as [| x l IH]; simpl; [intros [] |].
  intros Hin. apply in_app_or in Hin. destruct Hin as [Hin | [-> | []]]; [right; exact (IH Hin) | left; reflexivity].
Qed.

(** The approval that a request waits for is the one it asked for. *)
Theorem a_wait_belongs_to_its_intent k i w :
  reached k -> k.(approval) = Some (Waiting_for_approval i w) -> links i w = true.
Proof.
  induction 1 as [| k f k' Hk IH E]; [discriminate |].
  apply add_parts in E. destruct E as (_ & Ha & _ & _ & _). intros Hw. rewrite Hw in Ha.
  destruct f; simpl in Ha; try (injection Ha as Ha; exact (IH Ha)).
  - destruct k.(approval); discriminate Ha.
  - destruct k.(approval) as [[i' | i' w'] |]; try discriminate Ha.
    destruct (links i' w0) eqn:L; [| discriminate Ha]. injection Ha as <- <-. exact L.
Qed.

(** * What was decided stays *)

Definition judgment_of (p : place) : option J :=
  match p with
  | Judged j => Some j
  | Committing c | Commit_unknown c _ | Finished c | Conflicted c _ => Some c.(judgment)
  | _ => None
  end.

Definition change_of (p : place) : option (edit J) :=
  match p with
  | Committing c | Commit_unknown c _ | Finished c | Conflicted c _ => Some c.(change)
  | _ => None
  end.

Lemma step_keeps_judgment p f p' j :
  step p f = Taken p' -> judgment_of p = Some j -> judgment_of p' = Some j.
Proof.
  intros H Hj. destruct f; destruct p; try discriminate Hj; by_the_table H; exact Hj.
Qed.

Lemma step_keeps_change p f p' c :
  step p f = Taken p' -> change_of p = Some c -> change_of p' = Some c.
Proof.
  intros H Hc. destruct f; destruct p; try discriminate Hc; by_the_table H; exact Hc.
Qed.

(** A judgment is never replaced, whatever is written after it. *)
Theorem a_judgment_is_never_replaced k fs k' j :
  walk k fs = Some k' -> judgment_of k.(phase) = Some j -> judgment_of k'.(phase) = Some j.
Proof.
  revert k. induction fs as [| f fs IH]; intros k; simpl.
  - intros [= <-] Hj. exact Hj.
  - destruct (add k f) as [k1 | why] eqn:E; [| discriminate].
    intros H Hj. apply add_parts in E. destruct E as (_ & _ & Hs & _ & _).
    exact (IH _ H (step_keeps_judgment _ _ _ _ Hs Hj)).
Qed.

(** Neither is the change that it was turned into. *)
Theorem an_intended_change_is_never_replaced k fs k' c :
  walk k fs = Some k' -> change_of k.(phase) = Some c -> change_of k'.(phase) = Some c.
Proof.
  revert k. induction fs as [| f fs IH]; intros k; simpl.
  - intros [= <-] Hc. exact Hc.
  - destruct (add k f) as [k1 | why] eqn:E; [| discriminate].
    intros H Hc. apply add_parts in E. destruct E as (_ & _ & Hs & _ & _).
    exact (IH _ H (step_keeps_change _ _ _ _ Hs Hc)).
Qed.

(** A change is called made only after a look that showed it. *)
Theorem a_finished_change_was_seen k c :
  reached k -> k.(phase) = Finished c ->
  exists v, In (Commit_observed v) k.(events_rev) /\ same v c.(change).(after) = true.
Proof.
  induction 1 as [| k f k' Hk IH E]; [discriminate |].
  apply add_parts in E. destruct E as (_ & _ & Hs & _ & ->). intros Hp. rewrite Hp in Hs.
  assert (Hold : k.(phase) = Finished c -> exists v, In (Commit_observed v) (f :: k.(events_rev)) /\ same v c.(change).(after) = true).
  { intros Hq. destruct (IH Hq) as (v & Hin & Hv). exists v. split; [right; exact Hin | exact Hv]. }
  destruct (k.(phase)) eqn:Q; destruct f; by_the_table Hs; try discriminate;
    first [apply Hold; reflexivity | eexists; split; [left; reflexivity | assumption]].
Qed.

(** A conflict is a state that is neither end of the change. *)
Theorem a_conflict_saw_another_state k c v :
  reached k -> k.(phase) = Conflicted c v ->
  same v c.(change).(after) = false /\ same v c.(change).(before) = false.
Proof.
  induction 1 as [| k f k' Hk IH E]; [discriminate |].
  apply add_parts in E. destruct E as (_ & _ & Hs & _ & _). intros Hp. rewrite Hp in Hs.
  destruct (k.(phase)) eqn:Q; destruct f; by_the_table Hs; try discriminate;
    first [apply IH; reflexivity | split; assumption].
Qed.

(** A made change, a conflict and a request that passed its work on stay so. *)
Theorem an_end_is_final p f p' :
  match p with Finished _ | Conflicted _ _ | Subdivided _ _ => True | _ => False end ->
  step p f = Taken p' -> p' = p.
Proof. intros Hp H. destruct p; try contradiction; destruct f; by_the_table H; reflexivity. Qed.

Lemma over_stays_over p f p' : step p f = Taken p' -> is_over p = true -> is_over p' = true.
Proof. intros H Hp. destruct f; destruct p; try discriminate Hp; by_the_table H; reflexivity. Qed.

(** * What a restart finds *)

(** Nothing is reported as complete before the request is over. *)
Theorem a_completion_waits_for_the_end k :
  reached k -> k.(observer).(completion) <> Unobserved -> is_over k.(phase) = true.
Proof.
  induction 1 as [| k f k' Hk IH E]; intros Hc; [exfalso; apply Hc; reflexivity |].
  apply add_parts in E. destruct E as (_ & _ & Hs & Hn & _).
  assert (Hold : k.(observer).(completion) <> Unobserved -> is_over k'.(phase) = true)
    by (intros Ho; exact (over_stays_over _ _ _ Hs (IH Ho))).
  destruct f as [| | | | | | | | | | | | | | | n]; simpl in Hn;
    try (injection Hn as Hn; rewrite Hn in Hold; exact (Hold Hc)).
  destruct n as [[|] r | [|] d]; unfold write_note in Hn.
  - destruct k.(observer).(registration), k.(observer).(completion); try discriminate Hn.
    injection Hn as Hn. rewrite <- Hn in Hc. exfalso. apply Hc. reflexivity.
  - simpl in Hs. destruct (is_over k.(phase)) eqn:O; [| discriminate Hs]. injection Hs as <-. exact O.
  - destruct k.(observer).(registration); try discriminate Hn.
    destruct (same_text _ _); [| discriminate Hn]. injection Hn as Hn. rewrite <- Hn in Hc. exact (Hold Hc).
  - destruct k.(observer).(registration), k.(observer).(completion) eqn:C; try discriminate Hn.
    apply Hold. discriminate.
Qed.

Lemma judged_is_held k j :
  reached k -> In (Judgment_retained j) k.(events_rev) -> judgment_of k.(phase) <> None.
Proof.
  induction 1 as [| k f k' Hk IH E]; [intros [] |].
  apply add_parts in E. destruct E as (_ & _ & Hs & _ & ->).
  intros [-> | Hin].
  - destruct k.(phase); simpl in Hs; try discriminate Hs. injection Hs as <-. discriminate.
  - specialize (IH Hin). destruct (judgment_of k.(phase)) as [j' |] eqn:Q; [| contradiction].
    rewrite (step_keeps_judgment _ _ _ _ Hs Q). discriminate.
Qed.

(** A judgment is owed until it reached its Task or Goal, or was overtaken
    there, and until the registry acknowledged that. *)
Theorem a_judgment_is_owed_until_it_is_told k j :
  reached k -> In (Judgment_retained j) k.(events_rev) -> owes k = Nothing_owed ->
  is_over k.(phase) = true /\ exists r, k.(observer).(completion) = Acknowledged r.
Proof.
  intros Hk Hin Ho. pose proof (judged_is_held _ _ Hk Hin) as Hj. unfold owes in Ho.
  destruct k.(phase); simpl in Hj; try discriminate Ho; try (exfalso; apply Hj; reflexivity);
    destruct k.(observer).(completion) as [| r | r]; try discriminate Ho;
    (split; [reflexivity | exists r; reflexivity]).
Qed.

(** * One pass over an intended change *)

(** What a look at the Task or the Goal says of the change. The end is asked
    for first, so a change whose two ends look alike is made. *)
Definition shown (c : edit J) (v : J) : view J :=
  if same v c.(after) then Over (Made v)
  else if same v c.(before) then Still_before v
  else Over (Overtaken v).

Definition fact_of (o : outcome J) : event :=
  match o with
  | Made v => Commit_observed v
  | Overtaken v => Commit_conflicted v
  end.

(** How the change ended, when a look shows that it did. [None] is a look that
    could not be taken. *)
Definition ended (c : edit J) (look : option J) : option (outcome J) :=
  match look with
  | None => None
  | Some v =>
    match shown c v with
    | Over o => Some o
    | Still_before _ => None
    end
  end.

(** What is written after the call. [look] is what the Task or the Goal showed
    then, and [why] what the call, or that look, answered. *)
Definition after_the_call (c : edit J) (why : J) (look : option J) : event :=
  match ended c look with
  | Some o => fact_of o
  | None => Commit_uncertain why
  end.

(** The facts of one pass. A record that says [Committing] was left by a pass
    that did not end, so the pass first says that the change may have been
    made ([doubt]). Then it looks. The call is made only where the change
    starts, and a second look says how it ended. *)
Definition pass (doubt : J) (p : place) (c : settling J) (first : option J) (why : J) (second : option J)
  : list event :=
  (match p with Committing _ => [Commit_uncertain doubt] | _ => [] end) ++
  match first with
  | None => []
  | Some v =>
    match shown c.(change) v with
    | Over o => [fact_of o]
    | Still_before b => [Commit_retry_observed b; after_the_call c.(change) why second]
    end
  end.

Definition under_way (p : place) (c : settling J) : Prop :=
  p = Committing c \/ exists e, p = Commit_unknown c e.

Lemma add_commit_fact k f p :
  match f with
  | Commit_uncertain _ | Commit_retry_observed _ | Commit_observed _ | Commit_conflicted _ => True
  | _ => False
  end ->
  step k.(phase) f = Taken p -> exists k', add k f = Taken k' /\ k'.(phase) = p.
Proof.
  intros Hf Hs. unfold add. destruct f; try contradiction; cbn [transport_after approval_after notes_after];
    rewrite Hs; eexists; split; reflexivity.
Qed.

Definition end_of (c : settling J) (o : outcome J) : place :=
  match o with
  | Made _ => Finished c
  | Overtaken v => Conflicted c v
  end.

Lemma a_look_that_ends_is_taken k c o v :
  under_way k.(phase) c -> shown c.(change) v = Over o ->
  exists k', add k (fact_of o) = Taken k' /\ k'.(phase) = end_of c o.
Proof.
  intros Hp L. apply add_commit_fact; [destruct o; exact I |]. unfold shown in L.
  destruct (same v c.(change).(after)) eqn:Ea.
  - injection L as <-. destruct Hp as [-> | [e ->]]; simpl; rewrite Ea; reflexivity.
  - destruct (same v c.(change).(before)) eqn:Eb; [discriminate L |].
    injection L as <-. destruct Hp as [-> | [e ->]]; simpl; rewrite Ea, Eb; reflexivity.
Qed.

(** Where a pass leaves the record. *)
Definition left_at (doubt : J) (p : place) (c : settling J) (first : option J) (why : J) (second : option J) : place :=
  match first with
  | None => match p with Commit_unknown _ _ => p | _ => Commit_unknown c doubt end
  | Some v =>
    match shown c.(change) v with
    | Over o => end_of c o
    | Still_before _ =>
      match option_map (shown c.(change)) second with
      | Some (Over o) => end_of c o
      | Some (Still_before _) | None => Commit_unknown c why
      end
    end
  end.

(** The record takes every fact of a pass, so a pass is never stopped by its
    own record. *)
Theorem every_fact_of_a_pass_is_taken k c doubt first why second :
  under_way k.(phase) c ->
  exists k', walk k (pass doubt k.(phase) c first why second) = Some k' /\
             k'.(phase) = left_at doubt k.(phase) c first why second.
Proof.
  intros Hp.
  assert (Hopen : exists k0 e0, walk k (match k.(phase) with Committing _ => [Commit_uncertain doubt] | _ => [] end) = Some k0
                  /\ k0.(phase) = Commit_unknown c e0
                  /\ Commit_unknown c e0 = match k.(phase) with Commit_unknown _ _ => k.(phase) | _ => Commit_unknown c doubt end).
  { destruct Hp as [Hp | [e Hp]]; rewrite Hp.
    - destruct (add_commit_fact k (Commit_uncertain doubt) (Commit_unknown c doubt) I) as (k0 & E & P0).
      { rewrite Hp. reflexivity. }
      exists k0, doubt. simpl. rewrite E. repeat split; assumption || reflexivity.
    - exists k, e. simpl. repeat split; assumption || reflexivity. }
  destruct Hopen as (k0 & e0 & Hw & P0 & Q). unfold pass, left_at. rewrite walk_app, Hw.
  destruct first as [v |]; [| exists k0; simpl; split; [reflexivity | rewrite P0; exact Q]].
  destruct (shown c.(change) v) as [b | o] eqn:L.
  - assert (Hb : step k0.(phase) (Commit_retry_observed b) = Taken (Committing c)).
    { rewrite P0. unfold shown in L. destruct (same v c.(change).(after)) eqn:Ea; [discriminate L |].
      destruct (same v c.(change).(before)) eqn:Eb; [| discriminate L].
      injection L as <-. simpl. rewrite Ea, Eb. reflexivity. }
    destruct (add_commit_fact k0 (Commit_retry_observed b) _ I Hb) as (k1 & E1 & P1).
    destruct (add_commit_fact k1 (Commit_uncertain why) (Commit_unknown c why) I) as (k2 & E2 & P2);
      [rewrite P1; reflexivity |].
    simpl. rewrite E1. unfold after_the_call, ended.
    destruct second as [w |]; simpl; [| exists k2; rewrite E2; split; [reflexivity | exact P2]].
    destruct (shown c.(change) w) as [b2 | o2] eqn:L2;
      [exists k2; rewrite E2; split; [reflexivity | exact P2] |].
    destruct (a_look_that_ends_is_taken k1 c o2 w (or_introl P1) L2) as (k3 & E3 & P3).
    exists k3. rewrite E3. split; [reflexivity | exact P3].
  - destruct (a_look_that_ends_is_taken k0 c o v (or_intror (ex_intro _ e0 P0)) L) as (k1 & E1 & P1).
    exists k1. simpl. rewrite E1. split; [reflexivity | exact P1].
Qed.

(** What the call answered decides nothing: two passes that saw the same end
    alike. *)
Theorem what_the_call_answered_decides_nothing doubt p c first second why why' :
  is_over (left_at doubt p c first why second) = is_over (left_at doubt p c first why' second) /\
  (is_over (left_at doubt p c first why second) = true ->
   left_at doubt p c first why second = left_at doubt p c first why' second).
Proof.
  unfold left_at. destruct first as [v |]; [| split; [reflexivity | intros _; reflexivity]].
  destruct (shown c.(change) v) as [b | o]; [| split; [reflexivity | intros _; reflexivity]].
  destruct (option_map (shown c.(change)) second) as [[b2 | o2] |];
    split; try reflexivity; try (intros _; reflexivity); discriminate.
Qed.

(** The call is made only after a look that showed where the change starts. *)
Theorem the_change_is_made_only_where_it_starts doubt p c first why second v :
  In (Commit_retry_observed v) (pass doubt p c first why second) ->
  first = Some v /\ same v c.(change).(before) = true /\ same v c.(change).(after) = false.
Proof.
  unfold pass. intros H. apply in_app_or in H. destruct H as [H | H].
  - destruct p; simpl in H; try contradiction. destruct H as [H | []]; discriminate H.
  - destruct first as [w |]; [| contradiction]. unfold shown in H.
    destruct (same w c.(change).(after)) eqn:Ea; [destruct H as [H | []]; discriminate H |].
    destruct (same w c.(change).(before)) eqn:Eb; [| destruct H as [H | []]; discriminate H].
    destruct H as [H | [H | []]].
    + injection H as <-. repeat split; assumption.
    + exfalso. revert H. unfold after_the_call, ended.
      destruct second as [w2 |]; [destruct (shown c.(change) w2) as [b2 | [m | m]] |]; discriminate.
Qed.

(** A pass that ends without an answer could not look, or saw the change not
    made yet. *)
Theorem a_pass_without_an_end_saw_none doubt p c first why second :
  is_over (left_at doubt p c first why second) = false ->
  first = None \/
  exists v, first = Some v /\ same v c.(change).(before) = true /\
    (second = None \/ exists w, second = Some w /\ same w c.(change).(before) = true).
Proof.
  unfold left_at, shown. destruct first as [v |]; [| intros _; left; reflexivity].
  destruct (same v c.(change).(after)); [discriminate |].
  destruct (same v c.(change).(before)) eqn:Eb; [| discriminate].
  intros H. right. exists v. split; [reflexivity |]. split; [exact Eb |].
  destruct second as [w |]; [right | left; reflexivity]. simpl in H.
  destruct (same w c.(change).(after)); [discriminate |].
  destruct (same w c.(change).(before)) eqn:Eb2; [| discriminate].
  exists w. split; [reflexivity | exact Eb2].
Qed.

(** A pass that cannot look adds nothing to a record that already says the
    change may have been made. *)
Theorem a_pass_that_cannot_look_writes_nothing doubt c e why second :
  pass doubt (Commit_unknown c e) c None why second = [].
Proof. reflexivity. Qed.

(** The rule that a Goal had: every pass that could not look said so again,
    and the record grew for as long as the Goals could not be read. *)
Definition goal_pass_before (why : J) (first : option J) : list event :=
  match first with
  | None => [Commit_uncertain why]
  | Some _ => []
  end.

Fixpoint passes_before (why : J) (n : nat) : list event :=
  match n with
  | 0 => []
  | S m => goal_pass_before why None ++ passes_before why m
  end.

Theorem the_rule_before_grew_with_every_pass why n : length (passes_before why n) = n.
Proof. induction n as [| n IH]; [reflexivity | simpl; rewrite IH; reflexivity]. Qed.

End Record.

(** * Passes, cuts and other people *)

(** The Task or the Goal through its whole life. [ours] is a call of a pass
    that took effect, [theirs] is anything else that changed it. The three
    conditions are what the store of the Task or the Goal has to keep; the
    composition shows them for a Task. *)
Section Life.
Variable D : Type.
Variable starts : D -> Prop.
Variable ours theirs : D -> D -> Prop.
Hypothesis taken_only_where_it_starts : forall d d', ours d d' -> starts d.
Hypothesis leaves_the_start : forall d d', ours d d' -> ~ starts d'.
Hypothesis nobody_leads_back : forall d d', theirs d d' -> starts d' -> starts d.

Inductive life : D -> nat -> D -> Prop :=
  | Still d : life d 0 d
  | Our_call d d1 n d2 : ours d d1 -> life d1 n d2 -> life d (S n) d2
  | Their_call d d1 n d2 : theirs d d1 -> life d1 n d2 -> life d n d2.

Lemma past_the_start d n d' : life d n d' -> ~ starts d -> n = 0.
Proof.
  induction 1 as [d | d d1 n d2 Ho Hl IH | d d1 n d2 Ht Hl IH]; intros Hs; [reflexivity | |].
  - exfalso. apply Hs. exact (taken_only_where_it_starts _ _ Ho).
  - apply IH. intros Hd. apply Hs. exact (nobody_leads_back _ _ Ht Hd).
Qed.

(** However many passes were cut, repeated or overtaken, one judgment changes
    its Task or Goal at most once. *)
Theorem a_change_is_made_at_most_once d n d' : life d n d' -> n <= 1.
Proof.
  induction 1 as [d | d d1 n d2 Ho Hl IH | d d1 n d2 Ht Hl IH]; [lia | | exact IH].
  rewrite (past_the_start _ _ _ Hl (leaves_the_start _ _ Ho)). lia.
Qed.
End Life.
