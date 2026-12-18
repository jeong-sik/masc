(** A reader samples the writer on both sides of its read. The lookup
    that routes a write reads the same table entry as that sample, and
    [Librarian_writer.ask] returns only after the loop took the request
    or the writer ended. Both facts are stated on the sampled value.
    A turn also stands on one such read while it takes a rejected reply
    back out of its history. *)
From Stdlib Require Import List Bool Arith Lia.
From MascTurnLog Require TurnLogLaws.
From MascWriterRegistry Require WriterRegistryLaws.
From MascWriterObservation Require WriterObservationLaws.
Import ListNotations.
Set Implicit Arguments.

Module L := TurnLogLaws.
Module W := WriterRegistryLaws.
Module O := WriterObservationLaws.

(** One lookup of [Librarian_writers]. [sample] is its [observe] and
    [live] is the entry its [reserve] hands to the route. A writer
    reports its status first and its published interval only while
    open. The interval holds a stop or a stamp, never another notice. *)
Module Lookup.
Inductive status (Stop : Type) :=
| Booting | Open | Stopped (why : Stop) | Retired.
Arguments Booting {Stop}.
Arguments Open {Stop}.
Arguments Stopped {Stop} _.
Arguments Retired {Stop}.

Section Entry.
Context {Stop Stamp : Type}.
Definition writer := (status Stop * option (Stop + Stamp))%type.

Definition published (rest : Stop + Stamp) : O.observation Stop Stamp :=
  match rest with
  | inl stop => O.Unchecked (O.Stopped stop)
  | inr stamp => O.Published stamp
  end.

Definition own (w : writer) : O.observation Stop Stamp :=
  match fst w with
  | Booting => O.Unchecked O.Booting
  | Stopped why => O.Unchecked (O.Stopped why)
  | Retired => O.Unchecked O.Retired
  | Open =>
    match snd w with
    | Some rest => published rest
    | None => O.Unchecked O.Busy
    end
  end.

Definition live (entry : option writer) : option writer :=
  match entry with
  | Some (Retired, _) | None => None
  | Some w => Some w
  end.

Definition sample (closed : bool) (entry : option writer) :=
  if closed then O.Unchecked O.Offline else
  match entry with
  | None => O.Unchecked O.Not_started
  | Some w => own w
  end.

Theorem published_is_routed closed entry stamp (registered : unit -> bool) :
  sample closed entry = O.Published stamp ->
  exists w, entry = Some w /\ W.route closed (live entry) registered = W.Use w.
Proof.
  destruct closed; [discriminate|].
  destruct entry as [[[| |why|] between]|]; cbn; try discriminate.
  intros _. eexists. split; reflexivity.
Qed.

(** An unmarked read saw a writer that a write would also have used
    on both sides, without asking the registry. *)
Theorem unmarked_read_was_routed same matches c1 e1 c2 e2
    (r1 r2 : unit -> bool) :
  O.warning (O.decide same matches (sample c1 e1) (sample c2 e2)) = None ->
  exists w1 w2,
    W.route c1 (live e1) r1 = W.Use w1 /\ W.route c2 (live e2) r2 = W.Use w2.
Proof.
  intro U. apply O.unmarked_iff in U. destruct U as (a & b & A & B & _).
  destruct (published_is_routed c1 e1 r1 A) as (w1 & _ & R1).
  destruct (published_is_routed c2 e2 r2 B) as (w2 & _ & R2).
  exists w1, w2. split; assumption.
Qed.

(** A lookup that refuses names its reason with [explain]. The sample
    of the same entry carries the matching notice. *)
Theorem refused_lookup closed entry (registered : unit -> bool) :
  W.route closed (live entry) registered = W.Unavailable ->
  match W.explain closed with
  | W.Table_closed => sample closed entry = O.Unchecked O.Offline
  | W.Not_registered =>
      registered tt = false /\
      (sample closed entry = O.Unchecked O.Not_started \/
       sample closed entry = O.Unchecked O.Retired)
  end.
Proof.
  destruct closed; [reflexivity|].
  destruct entry as [[[| |why|] between]|]; cbn; try discriminate;
    destruct (registered tt); try discriminate; auto.
Qed.

(** A reservation is made only where the sample shows no usable writer. *)
Theorem reserved_lookup closed entry (registered : unit -> bool) :
  W.route closed (live entry) registered = W.Reserve ->
  closed = false /\ registered tt = true /\
  (sample closed entry = O.Unchecked O.Not_started \/
   sample closed entry = O.Unchecked O.Retired).
Proof.
  intro R. apply W.reserve_only in R. destruct R as [-> [L Reg]].
  split; [reflexivity|]. split; [exact Reg|].
  destruct entry as [[[| |why|] between]|]; cbn in *; try discriminate; auto.
Qed.

Lemma offline_is_closed closed entry :
  sample closed entry = O.Unchecked O.Offline -> closed = true.
Proof.
  destruct closed; [reflexivity|].
  destruct entry as [[[| |why|] [[stop|stamp]|]]|]; discriminate.
Qed.

Lemma not_started_is_empty closed entry :
  sample closed entry = O.Unchecked O.Not_started ->
  closed = false /\ entry = None.
Proof.
  destruct closed; [discriminate|].
  destruct entry as [[[| |why|] [[stop|stamp]|]]|]; try discriminate. auto.
Qed.

(** The two marked verdicts that still count as complete are the ones
    where neither lookup could have used a writer. *)
Theorem complete_without_writer same matches c1 e1 c2 e2 :
  O.warning (O.decide same matches (sample c1 e1) (sample c2 e2)) <> None ->
  O.incomplete (O.decide same matches (sample c1 e1) (sample c2 e2)) = false ->
  forall (registered : unit -> bool) w,
    W.route c1 (live e1) registered <> W.Use w /\
    W.route c2 (live e2) registered <> W.Use w.
Proof.
  intros Marked Complete registered w.
  apply O.conclusive in Complete.
  destruct Complete as [Clear|[[A B]|[A B]]]; [contradiction| |].
  - rewrite (offline_is_closed _ _ A), (offline_is_closed _ _ B).
    split; discriminate.
  - destruct (not_started_is_empty _ _ A) as [-> ->].
    destruct (not_started_is_empty _ _ B) as [-> ->].
    cbn. destruct (registered tt); split; discriminate.
Qed.
End Entry.
End Lookup.

(** One request in a writer's mailbox, with the window a reader samples.
    The request is queued while its writer is live. The loop clears the
    published interval after it dequeues an event and before it runs
    it, so [Take] closes the window. A loop cancelled between the
    dequeue and that clear has not taken the request: its caller sees
    the writer end, as for a request still queued. [Depart] is the end
    of a writer that still holds the request: it stores its retirement
    before it wakes the callers still queued, so [Depart] closes the
    window as well. Every other step of this request leaves the window
    to the rest of the loop. A request added to a writer that had
    already ended is not a run. Its caller reads the end at once, and
    the next writer's mailbox starts another. *)
Module Served.
Module M := W.Mailbox.
Module V := O.Window.

Definition hidden (w : V.state) :=
  match V.mode w with
  | V.Hidden _ => True
  | V.Quiet _ => False
  end.

Lemma joined a b c : V.path a b -> V.path b c -> V.path a c.
Proof.
  induction 1 as [|a b m F G IH]; [auto|].
  intro H. eapply V.Then; [exact F|exact (IH H)].
Qed.

(** A window that was closed shows a later interval when it opens. *)
Lemma reopened a b :
  V.path a b -> hidden a -> hidden b \/ V.issued a < V.issued b.
Proof.
  induction 1 as [|a b c F G IH]; [auto|].
  intro H. destruct F; cbn in *.
  - auto.
  - contradiction.
  - apply IH. exact I.
  - right. pose proof (V.monotone G) as N. cbn in N. lia.
Qed.

Definition shuts (e : M.event) :=
  match e with
  | M.Take | M.Depart _ => true
  | _ => false
  end.

Definition moves (e : M.event) (w v : V.state) :=
  if shuts e then V.step w v /\ hidden v else V.path w v.

(** A loop that left the window alone at every event. *)
Definition free (e : M.event) (w v : V.state) := V.path w v.

Section Request.
(** The reader's first sample. At some point at or after it the request
    waits in the mailbox. *)
Variable first : V.state.

Inductive run_with (rule : M.event -> V.state -> V.state -> Prop)
  : M.phase -> bool -> V.state -> Prop :=
| Queued m ahead w :
    V.path first w -> run_with rule (M.Waiting m ahead) false w
| Later p shut w b e q v :
    run_with rule p shut w -> M.step b e p q -> rule e w v ->
    run_with rule q (shut || shuts e) v.
Arguments Queued {rule m ahead w} _.
Arguments Later {rule p shut w b e q v} _ _ _.
Local Abbreviation run := (run_with moves).

Lemma position p shut w :
  run p shut w ->
  V.path first w /\
  (shut = false -> exists m ahead, p = M.Waiting m ahead) /\
  (shut = true -> hidden w \/ V.issued first < V.issued w).
Proof.
  induction 1 as [m ahead w P|p shut w b e q v R [P [Wt Sh]] T Mv].
  - split; [exact P|]. split; [eauto|discriminate].
  - assert (Pv : V.path w v).
    { unfold moves in Mv. destruct (shuts e); [|exact Mv].
      destruct Mv as [S _]. eapply V.Then; [exact S|apply V.Here]. }
    split; [exact (joined P Pv)|]. split.
    + intro E. apply orb_false_iff in E. destruct E as [E1 E2].
      destruct (Wt E1) as (m & ahead & ->).
      inversion T; subst; cbn in E2; try discriminate; eauto.
    + intro E. unfold moves in Mv. destruct (shuts e) eqn:Se.
      * left. exact (proj2 Mv).
      * rewrite orb_false_r in E. destruct (Sh E) as [H|H].
        -- destruct (reopened Mv H) as [H'|H']; [left; exact H'|right].
           pose proof (V.monotone P). lia.
        -- right. pose proof (V.monotone Mv). lia.
Qed.

(** A reader with an unmarked window knows where the request is: still
    in the mailbox, not taken, not answered and not handed back. *)
Theorem unmarked_request_still_waits p shut last seen :
  run p shut last ->
  O.warning (V.inspect first last seen) = None ->
  shut = false /\ exists m ahead, p = M.Waiting m ahead.
Proof.
  intros R U. destruct (position R) as [P [Wt Sh]].
  destruct shut; [|split; [reflexivity|apply Wt; reflexivity]].
  exfalso. unfold V.inspect in U. apply O.unmarked_iff in U.
  destruct U as (a & b & A & B & E & _).
  unfold V.sample in A, B.
  destruct (V.mode first) eqn:Mf; [discriminate|].
  destruct (V.mode last) eqn:Ml; [discriminate|].
  inversion A; inversion B; subst. cbn in E. apply Nat.eqb_eq in E.
  destruct (Sh eq_refl) as [H|H]; [|lia].
  unfold hidden in H. rewrite Ml in H. exact H.
Qed.

(** The caller is back: with a result, or looking for another writer. *)
Definition returned (p : M.phase) :=
  match p with
  | M.Looking | M.Done _ => True
  | _ => False
  end.

Theorem round_trip_is_marked p shut last seen :
  run p shut last -> returned p ->
  shut = true /\ O.warning (V.inspect first last seen) <> None.
Proof.
  intros R Back.
  assert (N : ~ exists m ahead, p = M.Waiting m ahead).
  { intros (m & ahead & ->). exact Back. }
  split.
  - destruct (position R) as [_ [Wt _]].
    destruct shut; [reflexivity|]. exfalso. apply N. apply Wt. reflexivity.
  - intro U. apply N. exact (proj2 (unmarked_request_still_waits seen R U)).
Qed.

(** [ask] hands [first_answer] the race winner and the reply cell. An
    answer means the request was taken, so no read holds it unmarked. *)
Theorem answer_is_marked p shut last seen won (r : M.result) :
  run p shut last ->
  (won = None \/ won = M.receipt p) ->
  W.first_answer won (fun _ => M.receipt p) = Some r ->
  (p = M.Answer r \/ p = M.Done r) /\
  O.warning (V.inspect first last seen) <> None.
Proof.
  intros R Won A.
  assert (Rc : M.receipt p = Some r).
  { destruct Won as [->| ->]; [exact A|].
    revert A. destruct (M.receipt p); cbn; [auto|discriminate]. }
  assert (Ph : p = M.Answer r \/ p = M.Done r).
  { destruct p; cbn in Rc; try discriminate; inversion Rc; auto. }
  split; [exact Ph|]. intro U.
  destruct (unmarked_request_still_waits seen R U) as [_ (m & ahead & E)].
  destruct Ph as [->| ->]; discriminate.
Qed.

(** No answer is the permission to resend. The writer has ended by
    then, and the read around that end is marked too. *)
Theorem ended_is_marked p shut w seen b why q v :
  run p shut w -> M.step b (M.Depart why) p q -> moves (M.Depart why) w v ->
  W.first_answer None (fun _ => M.receipt p) = None /\
  q = M.Looking /\
  O.warning (V.inspect first v seen) <> None.
Proof.
  intros R T Mv. destruct (M.retry_never_observes_an_answer T) as [A E].
  split; [exact A|]. split; [exact E|]. subst q.
  exact (proj2 (round_trip_is_marked seen (Later R T Mv) I)).
Qed.

Lemma counted p shut w : run p shut w -> exists n k, M.trace p n k.
Proof.
  induction 1 as [m ahead w _|p shut w b e q v _ (n & k & T) S _].
  - exists 0, 0. exact (M.Later M.Begin (M.Queue true m ahead)).
  - eexists. eexists. exact (M.Later T S).
Qed.

(** The registry counts one take and one append for a committed write.
    The window marks every read across them. *)
Theorem committed_is_one_marked_append shut last seen :
  run (M.Done M.Committed) shut last ->
  M.trace (M.Done M.Committed) 1 1 /\
  O.warning (V.inspect first last seen) <> None.
Proof.
  intro R. split.
  - destruct (counted R) as (n & k & T).
    destruct (M.exact_effect T) as [-> ->]. exact T.
  - exact (proj2 (round_trip_is_marked seen R I)).
Qed.
End Request.
Arguments Queued {first rule m ahead w} _.
Arguments Later {first rule p shut w b e q v} _ _ _.

(** A served write between two samples: the bytes on disk may even be
    the ones the reader expected, and the read is still marked. *)
Theorem committed_between_samples line next :
  let quiet := V.State 0 (V.Quiet line) in
  let after := V.State 1 (V.Quiet next) in
  run_with quiet moves (M.Done M.Committed) true after /\
  V.inspect quiet after (Some next) = O.warn O.Changed.
Proof.
  intros quiet after. split; [|reflexivity].
  set (busy := V.State 0 (V.Hidden O.Busy)).
  assert (R0 : run_with quiet moves (M.Waiting M.Running []) false quiet)
    by (apply Queued; apply V.Here).
  assert (R1 : run_with quiet moves (M.Taken M.Running) true busy).
  { refine (Later R0 (M.Receive true (m:=M.Running) _) _); [discriminate|].
    split; [apply V.Begin|exact I]. }
  assert (R2 : run_with quiet moves M.Changed true busy).
  { refine (Later R1 (M.Append true) _). apply V.Here. }
  assert (R3 : run_with quiet moves (M.Answer M.Committed) true busy).
  { refine (Later R2 (M.Acknowledge true) _). apply V.Here. }
  refine (Later R3 (b:=true) (e:=M.Collect) _ _).
  - apply M.Observe with (won:=None); auto.
  - eapply V.Then; [apply V.Publish|apply V.Here].
Qed.

(** A loop that did not close the window at [Take] would let the same
    committed write end inside a read that nothing marks. *)
Theorem take_must_close line :
  let quiet := V.State 0 (V.Quiet line) in
  run_with quiet free (M.Done M.Committed) true quiet /\
  O.warning (V.inspect quiet quiet (Some line)) = None.
Proof.
  intro quiet. split.
  - assert (R0 : run_with quiet free (M.Waiting M.Running []) false quiet)
      by (apply Queued; apply V.Here).
    assert (R1 : run_with quiet free (M.Taken M.Running) true quiet).
    { refine (Later R0 (M.Receive true (m:=M.Running) _) _);
        [discriminate|exact (V.Here quiet)]. }
    assert (R2 : run_with quiet free M.Changed true quiet).
    { refine (Later R1 (M.Append true) _). exact (V.Here quiet). }
    assert (R3 : run_with quiet free (M.Answer M.Committed) true quiet).
    { refine (Later R2 (M.Acknowledge true) _). exact (V.Here quiet). }
    refine (Later R3 (b:=true) (e:=M.Collect) _ _).
    + apply M.Observe with (won:=None); auto.
    + exact (V.Here quiet).
  - destruct line as [revision digest]. cbn.
    now rewrite !Nat.eqb_refl.
Qed.
End Served.

(** A reply the provider cut off at its output limit is taken back out
    of the history, and the turn may ask again with thinking off
    ([Keeper_turn_driver_try_provider.run_try_provider_with_truncation_recovery]).
    The turn ran [send] once, when it began. Each of its requests
    takes its working state from that read end and from the window the
    last request held. A request here is that working state and the
    messages sent after it, not the provider's parameters. A history is
    the list of messages. [front] and the read end are the positions of
    the messages that open their atoms. An assistant reply opens an
    atom of its own ([Runtime_model_input_tail_window.annotate]), so
    the cut splits no atom. *)
Module Withdrawn.
Module T := O.Turn.
Module G := L.Ledger.

Lemma within_closed {X} n (closed live : list X) :
  n <= length closed -> firstn n (closed ++ live) = firstn n closed.
Proof.
  intro H. rewrite firstn_app. replace (n - length closed) with 0 by lia.
  cbn. apply app_nil_r.
Qed.

Section Request.
Variables (F P S Text A : Type).
Variable render : nat * option S -> option Text.

(** The read end a request stands on ([librarian_point_of]). *)
Definition point (input : T.observed F P S) : option (nat * option S) :=
  T.send (fun _ => None) (fun atom state => Some (atom, state)) input.

(** The messages a working state stands in for. Without a read end it
    stands in for none. *)
Definition replaced (input : T.observed F P S) (history : list A) : list A :=
  T.send (fun _ => []) (fun atom _ => firstn atom history) input.

(** What a request sends: the working state ahead, then the messages
    from [front]. The read end, a seed or the turn boundary names
    [front]. [held] is what the window that stays last sent. *)
Definition request input (held : option (option Text)) (front : nat)
    (history : list A) :=
  (T.working_state render (point input) held, skipn front history).

(** With nothing stored between the request's history and the reply,
    the retry is composed as the request was. The cut is the history
    the request was composed from, and the held window returns what it
    carried. The window is held when [Keeper_model_input_ledger]
    recorded the rejected request and the retry opens no turn
    ([held_window]). The agent core runs [after_turn], where the ledger
    records, for every reply it collects, the rejected one included. A
    retry opens no turn under the turn boundary the rejected request
    ran under. Where the dispatch names no boundary, a retry that
    carries the turn context opens one, and the window then stays only
    while the size signal watches it. *)
Theorem retry_is_the_request (assistant : A -> bool)
    input held front history reply cut :
  L.before_rejected assistant (history ++ [reply]) = Some cut ->
  request input (Some (fst (request input held front history))) front cut =
  request input held front history.
Proof.
  intro C. apply L.withdrawn_exact in C. destruct C as [x [E _]].
  apply app_inj_tail in E. destruct E as [<- _].
  unfold request. cbn [fst]. f_equal.
  destruct (point input); reflexivity.
Qed.

(** The cut takes the reply alone. Rows the agent core stored ahead of
    it stay: a signed Anthropic reply keeps the context rows its
    request carried ([Pipeline.stage_collect]). The retry then carries
    the request's working state. While the front lies inside the
    request's history, the retry's range ends with those rows. *)
Theorem retry_keeps_stored_context (assistant : A -> bool)
    input held front history stored reply cut :
  L.before_rejected assistant (history ++ stored ++ [reply]) = Some cut ->
  front <= length history ->
  request input (Some (fst (request input held front history))) front cut =
  (fst (request input held front history),
   snd (request input held front history) ++ stored).
Proof.
  intros C Front. apply L.withdrawn_exact in C. destruct C as [x [E _]].
  rewrite app_assoc in E. apply app_inj_tail in E. destruct E as [<- _].
  unfold request. cbn [fst snd]. f_equal.
  - destruct (point input); reflexivity.
  - rewrite skipn_app. replace (front - length history) with 0 by lia.
    reflexivity.
Qed.

(** A withdrawal behind the read end and behind the front takes the
    reply off the end of the range. The working state and the messages
    it stands in for are those of the longer history. *)
Theorem only_the_reply_leaves (assistant : A -> bool)
    input held front history cut :
  L.before_rejected assistant history = Some cut ->
  (forall atom state, point input = Some (atom, state) -> atom <= length cut) ->
  front <= length cut ->
  exists reply, assistant reply = true /\
    replaced input history = replaced input cut /\
    request input held front history =
      (fst (request input held front cut),
       snd (request input held front cut) ++ [reply]).
Proof.
  intros C Within Front. apply L.withdrawn_exact in C.
  destruct C as [reply [-> Role]]. exists reply. split; [exact Role|]. split.
  - unfold replaced. destruct input as [why|[|why|atom] state]; cbn;
      try reflexivity.
    apply within_closed. exact (Within atom state eq_refl).
  - unfold request. cbn [fst snd]. f_equal. rewrite skipn_app.
    replace (front - length cut) with 0 by lia. reflexivity.
Qed.
End Request.

(** The text comes back only through the held window. A request that
    carried an older window's text is not repeated by a retry that lost
    the window: the read end's own state takes the text's place. *)
Theorem lost_window_changes_retry :
  let render := fun place : nat * option nat => snd place in
  let input := @T.View unit unit nat (T.Covered 2) (Some 9) in
  let history := [1; 2; 3] in
  L.before_rejected (Nat.eqb 4) (history ++ [4]) = Some history /\
  request render input (Some (Some 5)) 2 history = (Some 5, [3]) /\
  request render input None 2 history = (Some 9, [3]).
Proof. repeat split. Qed.

(** One stored row. The cut keeps it, and the retry sends it after the
    range the request sent. *)
Theorem stored_context_changes_retry :
  let render := fun place : nat * option nat => snd place in
  let input := @T.View unit unit nat (T.Covered 1) (Some 9) in
  L.before_rejected (Nat.eqb 4) ([1; 2] ++ [7] ++ [4]) = Some [1; 2; 7] /\
  request render input None 1 [1; 2] = (Some 9, [2]) /\
  request render input (Some (Some 9)) 1 [1; 2; 7] = (Some 9, [2; 7]).
Proof. repeat split. Qed.

(** The turn log's ledger of message occurrences. The hypothesis is
    that the read end lies within the closed messages:
    the Librarian's view counts closed messages, and
    [Keeper_covered_point] derives the read end from that count. A
    rejected reply is still open, so the working state never stands in
    for it, before the withdrawal or after it. *)
Theorem open_reply_is_not_summarized {F P S}
    (is_system is_assistant : nat -> bool) s t x (input : T.observed F P S) :
  G.reachable is_system is_assistant s ->
  G.transition is_system is_assistant (G.Rejected x) s t ->
  (forall atom state,
     point input = Some (atom, state) -> atom <= length (G.closed s)) ->
  L.before_rejected is_assistant (G.live s) = Some (G.live t) /\
  ~ In x (replaced input (G.head s)) /\
  replaced input (G.head t) = replaced input (G.head s).
Proof.
  intros R Step Within.
  destruct (G.only_temporary_reply_removed Step) as [Closed [Live [Cut _]]].
  split; [exact Cut|]. split.
  - unfold replaced. destruct input as [why|[|why|atom] state]; cbn;
      try (intros []).
    intro Summary. pose proof (Within atom state eq_refl) as Bound.
    unfold G.head in Summary.
    rewrite (@within_closed _ atom (G.closed s) (G.live s) Bound) in Summary.
    assert (Old : In x (G.closed s)).
    { rewrite <- (firstn_skipn atom (G.closed s)). apply in_or_app. now left. }
    assert (Open : In x (G.live s)).
    { rewrite Live. apply in_or_app. right. now left. }
    pose proof (G.head_holds_each_once R) as N.
    rewrite (NoDup_count_occ Nat.eq_dec) in N. specialize (N x).
    unfold G.head in N. rewrite count_occ_app in N.
    apply (count_occ_In Nat.eq_dec) in Old.
    apply (count_occ_In Nat.eq_dec) in Open. lia.
  - unfold replaced. destruct input as [why|[|why|atom] state]; cbn;
      try reflexivity.
    pose proof (Within atom state eq_refl) as Bound. unfold G.head.
    rewrite Closed.
    now rewrite (@within_closed _ atom (G.closed s) (G.live t) Bound),
      (@within_closed _ atom (G.closed s) (G.live s) Bound).
Qed.

(** A read end past the cut is what that bound excludes. The working
    state would go on standing in for the reply after the history gave
    it up, and the request would lose nothing. *)
Theorem summarized_reply_would_survive :
  let render := fun place : nat * option nat => snd place in
  let input := @T.View unit unit nat (T.Covered 4) (Some 9) in
  let history := [1; 2; 3; 4] in
  L.before_rejected (Nat.eqb 4) history = Some [1; 2; 3] /\
  In 4 (replaced input history) /\
  request render input None 4 history = request render input None 4 [1; 2; 3].
Proof.
  split; [reflexivity|]. split; [|reflexivity]. cbn. auto 8.
Qed.
End Withdrawn.
