(** One growth request travels through the writer's existing coalescing
    mailbox. The budget of a file proposal is checked before committing.
    An ordinary edit has already committed when its verdict is consumed. *)
From Stdlib Require Import List Bool Arith Lia.
From MascWriterProgress Require WriterProgressLaws.
From MascWriterBudget Require WriterBudgetLaws.
From MascTurnFsm Require TurnFsmLaws.
From MascRowFacts Require Composition.
Import ListNotations.

Module B := WriterBudgetLaws.
Module P := WriterProgressLaws.
Module M := P.Molt.
Module H := P.Handoff.
Module S := P.Schedule.

Module Growth.
Definition notice total soft := M.Held None (Some (M.Growth total soft)).
Definition needed (read : option nat) (g : M.measurement) :=
  B.Payload.retained (M.threshold_bytes g) read.

(** The two stores publish under separate locks. The source only
    requests work after the rename. A quiet proposal may need a second
    sample of ordinary memory. *)
Definition after_save {Fault} soft before total (v : B.verdict Fault)
    (read : unit -> option nat) :=
  match v with
  | B.Refuse _ _ => None
  | B.Wake => Some (notice total soft)
  | B.Quiet =>
    B.Crossing.confirm soft before total
      (fun _ => option_map (fun n => (n, notice n soft)) (read tt))
  end.
Definition source {Fault} limit soft before total (unavailable : unit -> option Fault) :=
  after_save soft before total (B.classify limit soft before total unavailable).
Definition ordinary {Fault} limit soft before total (unavailable : unit -> option Fault) :=
  match B.classify limit soft before total unavailable with
  | B.Quiet => None
  | B.Wake | B.Refuse _ _ => Some (notice total soft)
  end.

Theorem ordinary_iff {Fault} limit soft before total (unavailable : unit -> option Fault) :
  ordinary limit soft before total unavailable = Some (notice total soft) <->
  soft < total /\ before < total.
Proof.
  assert (G : B.classify limit soft before total unavailable <> B.Quiet <->
              soft < total /\ before < total).
  { unfold not. rewrite B.quiet_exactly. lia. }
  rewrite <- G. unfold ordinary. destruct (B.classify _ _ _ _ _);
    split; intros; congruence.
Qed.

Theorem source_iff {Fault} limit soft before total (unavailable : unit -> option Fault) read h :
  source limit soft before total unavailable read = Some h <->
  (B.classify limit soft before total unavailable = B.Wake /\ h = notice total soft) \/
  (before < total <= soft /\ exists n, read tt = Some n /\ soft < n /\ h = notice n soft).
Proof.
  pose proof (B.quiet_exactly limit soft before total unavailable) as Quiet.
  unfold source, after_save. destruct (B.classify _ _ _ _ _) as [| |n reason] eqn:C.
  - rewrite B.Crossing.exactly. destruct (read tt) as [n|]; simpl.
    + split.
      * intros [Bound [m [E Over]]]. inversion E; subst. right. split; eauto.
      * intros [[E _]|[Bound [m [E [Over ->]]]]]; [discriminate|].
        inversion E; subst. split; eauto.
    + split.
      * intros [_ [? [E _]]]. discriminate.
      * intros [[E _]|[_ [? [E _]]]]; discriminate.
  - split; [intro E; inversion E; auto|].
    intros [[_ ->]|[Bound _]]; [reflexivity|]. exfalso.
    assert (@B.Wake Fault = B.Quiet) by (apply Quiet; lia). discriminate.
  - split; [discriminate|].
    intros [[E _]|[Bound _]]; [discriminate|].
    assert (B.Refuse n reason = B.Quiet) by (apply Quiet; lia). discriminate.
Qed.

Module Pub := B.Publication.
(** Only a confirmed rename installs a revision with its budget outcome.
    Reading the receipt consumes it before any observer can reenter. *)
Definition commit {Revision Fault} (renamed : option Revision) (v : B.verdict Fault) :=
  match renamed, v with
  | None, _ | _, B.Refuse _ _ => Pub.Not_written
  | Some revision, _ => Pub.Saved (revision, v)
  end.

Definition published {Revision Fault} soft before total read
    (stage : @Pub.boundary (Revision * B.verdict Fault)) :=
  match snd (Pub.publish stage) with
  | None => None
  | Some (_, v) => after_save soft before total v read
  end.

Theorem saved_iff {Revision Fault} (rename : option Revision) limit soft before total
    (unavailable : unit -> option Fault) read h :
  let v := B.classify limit soft before total unavailable in
  published soft before total read (commit rename v) = Some h <->
    (exists revision, rename = Some revision) /\
    source limit soft before total unavailable read = Some h.
Proof.
  intros v. unfold source. fold v. destruct rename, v; cbn [published after_save commit
    Pub.publish snd]; split; intros H; try discriminate; intuition eauto; firstorder congruence.
Qed.

Theorem observer_reentry {Revision Fault} soft before total read
    (stage : @Pub.boundary (Revision * B.verdict Fault)) :
  published soft before total read (fst (Pub.publish stage)) = None.
Proof. unfold published. now rewrite Pub.at_most_once. Qed.

(** A fixed threshold during coalescing is required for this implication.
    The trigger carries an actual measurement. The writer retests it with
    current rendered bytes or retains its request on an unreadable store. *)
Definition stable soft h :=
  forall g, M.growth h = Some g -> M.threshold_bytes g = soft.

Lemma join_stable soft a b :
  stable soft a -> stable soft b -> stable soft (M.join a b).
Proof.
  unfold stable. destruct a as [e [x|]], b as [f [y|]]; cbn;
    intros A B g E; try discriminate; eauto.
  unfold M.larger in E. destruct (M.above x y); eauto.
Qed.

Lemma notice_stable total soft : stable soft (notice total soft).
Proof. intros g E. now inversion E. Qed.

Section Scheduling.
Context {Lane : Type}.
Definition spent (lane : Lane) h measured :=
  S.schedule (needed measured) (Some lane) h = S.Hold M.bottom.

Theorem releases_iff lane h measured soft total :
  stable soft h -> M.includes h (notice total soft) ->
  (spent lane h measured <->
   M.compaction_epoch h = None /\ exists n, measured = Some n /\ n <= soft).
Proof.
  intros Common Includes.
  destruct (M.unspent_growth Includes) as [g [E Larger]].
  unfold spent, S.schedule, S.trim. rewrite E. unfold needed. rewrite (Common g E).
  rewrite <- B.Payload.release_exact.
  destruct h as [[epoch|] growth]; cbn in E; subst growth;
    destruct (B.Payload.retained soft measured); simpl; intuition discriminate.
Qed.

Theorem dispatch (lane : Lane) h measured soft total :
  stable soft h -> M.includes h (notice total soft) ->
  B.Payload.retained soft measured = true ->
  let chosen := S.schedule (needed measured) (Some lane) h in
  (exists n, M.compaction_epoch h = Some n /\ chosen = S.Launch lane (S.Epoch n)) \/
  (exists g, M.growth h = Some g /\ total <= M.current_bytes g /\
     M.threshold_bytes g = soft /\ chosen = S.Launch lane (S.Growth_request g)).
Proof.
  intros Common Includes Live chosen.
  destruct (M.compaction_epoch h) as [epoch|] eqn:E.
  - left. exists epoch. split; [reflexivity|]. apply S.compaction_first, E.
  - right. destruct (M.unspent_growth Includes) as [g [G Larger]].
    exists g. split; [exact G|]. split.
    + apply M.above_spec in Larger. cbn in Larger. lia.
    + split; [auto|]. apply S.only_growth. unfold needed. rewrite (Common g G). auto.
Qed.

(** A sealed mailbox is transferred to the next writer. The sender may
    have shared the wake with a previous publication. *)
Theorem accepted_to_dispatch queued pending next wake lane soft total measured :
  stable soft queued -> stable soft pending ->
  H.send (H.Receiving queued) (notice total soft) = Some (next,wake) ->
  let handed := H.carry (H.seal pending next) in
  let taken := snd (H.take (fst (H.seed handed))) in
  snd (H.seed handed) = true /\
  (spent lane taken measured <->
     M.compaction_epoch taken = None /\ exists n, measured = Some n /\ n <= soft) /\
  (B.Payload.retained soft measured = true ->
    exists why, S.schedule (needed measured) (Some lane) taken = S.Launch lane why).
Proof.
  intros Q D Sent handed taken.
  pose proof (proj2 (@H.accepted_survives _ _ _ _ pending Sent)) as Inc.
  assert (Same : stable soft taken).
  { unfold taken, handed. inversion Sent; subst. simpl.
    apply join_stable; [exact D|apply join_stable; auto using notice_stable]. }
  change (M.includes taken (notice total soft)) in Inc.
  split.
  - destruct (M.unspent_growth Inc) as [g [G _]].
    change (M.growth handed = Some g) in G.
    unfold H.seed, M.vacant. simpl. rewrite G. destruct (M.compaction_epoch handed); reflexivity.
  - split; [exact (releases_iff lane _ _ _ _ Same Inc)|].
    intro Live. destruct (dispatch lane _ _ _ _ Same Inc Live)
      as [[n [_ Launch]]|[g [_ [_ [_ Launch]]]]]; eauto.
Qed.

(** No intervening take or discharge before the seal. Boot takes the
    inherited batch with no lane. The declaration schedules it later. *)
Theorem committed_source {Revision Fault} (rename : option Revision) limit soft before total (unavailable : unit -> option Fault)
    read incoming queued pending next wake (lane : Lane) :
  published soft before total read
    (commit rename (B.classify limit soft before total unavailable)) = Some incoming ->
  stable soft queued -> stable soft pending ->
  H.send (H.Receiving queued) incoming = Some (next,wake) ->
  let handed := H.carry (H.seal pending next) in
  let received := snd (H.take (fst (H.seed handed))) in
  (exists revision, rename = Some revision) /\
  exists bytes, incoming = notice bytes soft /\ soft < bytes /\
    snd (H.seed handed) = true /\
    (forall measured, B.Payload.retained soft measured = true ->
       exists why, S.schedule (needed measured) (Some lane)
         (M.join M.bottom received) = S.Launch lane why).
Proof.
  intros Published Q D Sent handed received.
  apply saved_iff in Published as [Saved Published].
  split; [exact Saved|]. rewrite M.unit_left.
  assert (Measured : exists bytes, incoming = notice bytes soft /\ soft < bytes).
  { apply source_iff in Published. destruct Published as [[Wake Same]|[_ [n [_ [Over Same]]]]].
    - exists total. split; [exact Same|].
      assert (Grow : ordinary limit soft before total unavailable = Some (notice total soft)).
      { unfold ordinary. now rewrite Wake. }
      now apply ordinary_iff in Grow as [Over _].
    - eauto. }
  destruct Measured as [bytes [-> Over]].
  exists bytes. split; [reflexivity|]. split; [exact Over|]. split.
  - exact (proj1 (accepted_to_dispatch queued pending next wake lane soft bytes None Q D Sent)).
  - intros measured Live.
    exact (proj2 (proj2 (accepted_to_dispatch queued pending next wake lane soft
                         bytes measured Q D Sent)) Live).
Qed.

(** The ordinary writer issues the whole batch on a ticket. Before
    transfer to the asking fiber, recovery includes even the growth
    hidden by a structural label. The next writer measures again. *)
Theorem interrupted_ordinary {Fault} limit soft before total (unavailable : unit -> option Fault)
    prior taken published fresh (lane : Lane) :
  before < total -> soft < total ->
  stable soft prior -> stable soft taken -> stable soft published -> stable soft fresh ->
  let trigger := ordinary limit soft before total unavailable in
  let starting := match trigger with
                  | Some batch => M.join taken batch
                  | None => taken
                  end in
  let recovered := P.Dispatch.pending P.Dispatch.Before_follow prior starting published in
  let handed := H.carry (H.seal recovered (H.Receiving fresh)) in
  (exists why, S.schedule (needed None) (Some lane) handed = S.Launch lane why) /\
  (forall measured, spent lane handed (Some measured) ->
     measured <= soft /\ M.compaction_epoch handed = None).
Proof.
  intros Growing Over A C D F.
  rewrite (proj2 (ordinary_iff limit soft before total unavailable) (conj Over Growing)).
  intros trigger starting recovered handed.
  assert (Inc : M.includes handed (notice total soft)).
  { pose proof (P.Dispatch.interrupted_before prior starting published fresh) as Covered.
    eapply M.inherits; [exact (proj1 (proj2 Covered))|].
    exact (proj2 (M.unite taken _)). }
  assert (Same : stable soft handed).
  { unfold handed, recovered, starting, trigger. cbn [P.Dispatch.pending
      M.recover H.seal H.carry].
    repeat apply join_stable; auto using notice_stable. }
  split.
  - destruct (dispatch lane _ None _ _ Same Inc (B.Payload.keep_on_error soft))
      as [[n [_ Launch]]|[g [_ [_ [_ Launch]]]]]; eauto.
  - intros n Quiet. apply (releases_iff lane handed _ _ _ Same Inc) in Quiet.
    destruct Quiet as [NoEpoch [m [E Small]]]. inversion E; auto.
Qed.

End Scheduling.

(** The file proposal and the ordinary commit each see a payload under
    the soft limit. The second source sample sees both and sends the
    growth. A failed read by the successor cannot release that work.
    Rechecking equality at the limit can. *)
Theorem joined_recheck :
  let measured := B.Payload.bytes (B.Payload.join 64 (Some 6) (Some 5)) in
  let source_result := source 64 10 0 5 (fun _ => @None unit) (fun _ => Some measured) in
  let offer := option_map (fun b => H.send (H.Receiving M.bottom) b) source_result in
  let work := notice measured 10 in
  let lane := Some tt in
  source_result = Some work /\
  offer = Some (Some (H.Receiving work, true)) /\
  S.schedule (needed None) lane work = S.Launch tt (S.Growth_request (M.Growth 12 10)) /\
  S.schedule (needed (Some 10)) lane work = S.Hold M.bottom /\
  S.schedule (needed (Some 10)) lane (M.join work (M.Held (Some 3) None)) =
    S.Launch tt (S.Epoch 3).
Proof. repeat split. Qed.

Theorem missed_confirmation_mutant :
  source 64 10 0 5 (fun _ => @None unit) (fun _ => None) = None /\
  source 64 10 0 5 (fun _ => @None unit) (fun _ => Some 12) = Some (notice 12 10) /\
  source 64 10 6 41 (fun _ => Some tt) (fun _ => Some 45) = None /\
  ordinary 64 10 6 41 (fun _ => Some tt) = Some (notice 41 10).
Proof. repeat split. Qed.

(** The mailbox retains the largest actual measurement. If thresholds
    change, the selected request may legitimately have a higher limit. *)
Theorem unstable_threshold :
  let small := notice 12 10 in
  let large := notice 20 18 in
  S.schedule (needed (Some 15)) (Some tt) small =
    S.Launch tt (S.Growth_request (M.Growth 12 10)) /\
  S.schedule (needed (Some 15)) (Some tt) (M.join small large) = S.Hold M.bottom.
Proof. split; reflexivity. Qed.
End Growth.

(** The receipt guard runs before taking the source lock. [current] and
    [pending] are the snapshot read under that lock. A Save here is a
    proposal to replace that snapshot. Disk failures remain possible. *)
Module CommittedNotices.
Module F := TurnFsmLaws.Finish.
Module R := B.Retirement.
Module V := B.Revision.
Section Return.
Context {Store Item Snapshot Answer Failure Detail : Type}.
Variable same : Store -> Store -> bool.
Variable matches : Item -> Item -> bool.
Variable fail : Detail -> Failure.
Variables original body : Answer + Failure.
Variable append : unit + Detail.
Variable limit : nat.
Variable store : Store.
Variable previous : Snapshot.
Variable rebuild : nat -> list Item -> Snapshot.

Definition decide current delivered pending :=
  if F.may_retire original (F.settle fail body append) then
    V.plan limit current
      (fst (R.edit same matches store current delivered pending previous rebuild))
  else V.Unchanged previous.

Theorem failed current delivered pending :
  F.succeeded original = false \/ F.succeeded body = false \/ append <> inl tt ->
  decide current delivered pending = V.Unchanged previous.
Proof.
  intro H. unfold decide.
  destruct (F.may_retire _ _) eqn:Allowed; [|reflexivity].
  unfold F.may_retire in Allowed. rewrite andb_true_iff, F.success_iff in Allowed.
  intuition congruence.
Qed.

Theorem stale current origin version shown pending :
  same store origin = false \/ current <> version ->
  decide current (R.capture origin version shown) pending = V.Unchanged previous.
Proof.
  intro Old. unfold decide.
  destruct (F.may_retire _ _); [|reflexivity].
  rewrite (@R.stale Store Item same matches Snapshot store current origin version shown pending previous rebuild Old).
  reflexivity.
Qed.

(** Even when every visible field recurs after a rebind, one successful
    write suffices. There may be any number of refused or no-op edits. *)
Theorem intervening_save version events current shown pending :
  V.trace limit version events current -> V.receipts events <> [] ->
  decide current (R.capture store version shown) pending = V.Unchanged previous.
Proof.
  intros Trace Saved. apply stale. right. pose proof (V.history Trace) as [H _].
  destruct (V.receipts events); [contradiction|]. simpl in H. lia.
Qed.

Theorem fresh_iff current pending row :
  same store store = true -> (forall item, matches item item = true) ->
  pending <> [] -> F.succeeded original = F.succeeded body ->
  (decide current (R.capture store current pending) pending = V.Save row <->
   F.succeeded original = true /\ append = inl tt /\
   S current <= limit /\ rebuild (S current) [] = row).
Proof.
  intros Refl Matches Nonempty Agree.
  pose proof (@F.retirement_iff Answer Failure Detail fail original body append Agree) as Gate.
  unfold decide. destruct (F.may_retire _ _) eqn:Allowed.
  - rewrite (@R.delivered Store Item same matches Snapshot store current pending previous rebuild Refl Matches Nonempty).
    cbn [fst]. rewrite V.save_exact. tauto.
  - split; [discriminate|]. intros [OK [Saved _]].
    pose proof (proj2 Gate (conj OK Saved)). discriminate.
Qed.

Theorem exhausted current pending :
  same store store = true -> (forall item, matches item item = true) ->
  pending <> [] -> F.succeeded original = F.succeeded body ->
  F.succeeded original = true -> append = inl tt -> limit <= current ->
  decide current (R.capture store current pending) pending = V.Exhausted.
Proof.
  intros Refl Matches Nonempty Agree OK Saved Last.
  unfold decide. rewrite (proj2 (@F.retirement_iff Answer Failure Detail fail original body append Agree) (conj OK Saved)).
  rewrite (@R.delivered Store Item same matches Snapshot store current pending previous rebuild Refl Matches Nonempty).
  apply V.last_preserved. exact Last.
Qed.
End Return.

(** The two stores have independent locks. A receipt may be current at
    publication even though a source save has already invalidated the
    notice delivered in the prompt. As in [Returns.committed_return],
    the body had an ordinary save or failed before attempting one. *)
Module G := MascRowFacts.Composition.
Module X := G.Returns.
Module E := G.Receipt.
Module D := G.D.

Theorem recorded_retirement_iff {Store Item Snapshot Answer Failure Detail Id entry candidate reference : Type}
    (same : Store -> Store -> bool) (matches : Item -> Item -> bool)
    (decorate : Answer -> Answer) (fail : Detail -> Failure)
    (identity : Id -> Id -> bool) (link : entry -> reference)
    (encode : Answer + Failure -> entry) disk (s : @E.store entry) seen body
    (active : option candidate) (tail : list (F.notice candidate reference))
    (x : @X.H.stamp Id) gap limit store (previous : Snapshot)
    (rebuild : nat -> list Item -> Snapshot) version events current shown pending row :
  (forall a b, identity a b = true <-> a = b) ->
  D.reached D.latest E.select disk s -> D.pending s = [] ->
  seen <= D.epoch s -> In F.Close tail ->
  same store store = true -> (forall item, matches item item = true) ->
  shown <> [] -> V.trace limit version events current ->
  (V.receipts events = [] -> pending = shown) ->
  let e := encode body in
  let '(_, (observed, recorded)) :=
    E.committed link s (D.rows s ++ [E.parsed e]) seen false e active tail in
  observed = Some e /\ recorded = (None, [F.Recorded (link e)]) /\
  (decide same matches fail body (X.enrich decorate body) (inl tt)
     limit store previous rebuild current (R.capture store version shown) pending = V.Save row <->
   In (X.L.Close x (Some X.S.Label.Completed))
     (X.finish decorate fail identity body (inl tt) (Some x) (X.L.Written (Some x)) gap
        (if F.succeeded body then X.L.Closing_save X.S.Saved else X.L.Nothing_saved)
        false (fun _ => None)) /\
   V.receipts events = [] /\ S current <= limit /\ rebuild (S current) [] = row).
Proof.
  intros Exactly Trace Quiet Before Close Refl Matches Delivered Source Unchanged.
  pose proof (X.committed_return decorate fail identity Exactly link encode disk s seen body
                active tail x gap Trace Quiet Before Close) as Published.
  cbv zeta. cbv zeta in Published.
  destruct (E.committed link s _ seen false (encode body) active tail)
    as [next [at_entry finish_row]].
  destruct Published as [Visible [Recorded [_ [_ Closed]]]].
  split; [exact Visible|]. split; [exact Recorded|].
  destruct (V.receipts events) as [|j rest] eqn:History.
  - pose proof (V.history Source) as [Current _]. rewrite History in Current. simpl in Current.
    replace current with version in * by lia. rewrite (Unchanged eq_refl).
    rewrite (fresh_iff same matches fail body (X.enrich decorate body) (inl tt)
                limit store previous rebuild version shown row Refl Matches Delivered
                (eq_sym (X.preserved decorate body))).
    split.
    + intros [Ok [_ [Bounds Eq]]]. rewrite Ok in Closed |- *. split; [exact Closed|auto].
    + intros [Done [_ [Bounds Eq]]].
      apply (X.completed_iff decorate fail identity Exactly) in Done. tauto.
  - rewrite (intervening_save same matches fail body (X.enrich decorate body) (inl tt)
                limit store previous rebuild version events current shown pending Source
                ltac:(rewrite History; discriminate)).
    split; [discriminate|]. intros [_ [Bad _]]. discriminate.
Qed.

(** [Keeper_agent_run] tries retirement before control returns to
    [Keeper_turn_log_turn.around]. Missing admission suppresses every
    named log close without inhibiting the earlier proposal. *)
Theorem proposal_without_log {Store Item Snapshot Answer Failure Detail Id : Type}
    (same : Store -> Store -> bool) (matches : Item -> Item -> bool)
    (decorate : Answer -> Answer) (fail : Detail -> Failure) (answer : Answer)
    (identity : Id -> Id -> bool) file gap limit store (previous : Snapshot)
    (rebuild : nat -> list Item -> Snapshot) current pending :
  (forall a b, identity a b = true <-> a = b) ->
  same store store = true -> (forall item, matches item item = true) ->
  pending <> [] -> S current <= limit ->
  let body : Answer + Failure := inl answer in
  decide same matches fail body (X.enrich decorate body) (inl tt)
    limit store previous rebuild current (R.capture store current pending) pending =
    V.Save (rebuild (S current) []) /\
  forall x why, ~ In (X.L.Close x (Some why))
    (X.finish decorate fail identity body (inl tt) None file gap
       (X.L.Closing_save X.S.Saved) false (fun _ => None)).
Proof.
  intros Exactly Refl Matches Delivered Bound body. split.
  - apply (proj2 (fresh_iff same matches fail body (X.enrich decorate body) (inl tt)
              limit store previous rebuild current pending _ Refl Matches Delivered
              (eq_sym (X.preserved decorate body)))).
    repeat split; auto.
  - intros x why. unfold X.finish. rewrite (X.H.names_own_turn identity Exactly).
    intros [Impossible _]. discriminate.
Qed.
End CommittedNotices.


(** The range branch of [Librarian_machine.ended_read]. The answer
    changes the snapshot, the store accepts the plan for append, and
    the lane is still present, with neither pending work nor chunks.
    [row] builds the candidate for that question, slot and plan. A
    direct append receipt includes sync. On an uncertain append only
    [Synced_row] supplies a recorded digest. *)
From MascLibrarianBottom Require Composition.
From MascWriterRegistry Require WriterRegistryLaws.
From MascTurnDelivery Require TurnDeliveryLaws.
From MascWriterRecovery Require WriterRecoveryLaws.

Module ReadCommit.
Module C := MascLibrarianBottom.Composition.
Module W := WriterRegistryLaws.
Module D := TurnDeliveryLaws.
Module R := WriterRecoveryLaws.Opening.

Inductive attempt (Row : Type) :=
| Appended
| Recheck (receipt : @D.observation Row).
Arguments Appended {Row}.
Arguments Recheck {Row} _.

Inductive result :=
| Late
| Malformed
| Stopped (reason : R.stop)
| Scheduled (plan : S.plan unit).

Section Save.
Context {Row : Type}.
Variable same : Row -> Row -> bool.
Variable offset : nat.
Variable previous : option Row.
Variable candidate : Row.

Definition failure (io : attempt Row) (published : bool) : option (W.recovery R.stop Row) :=
  let written := if published then None else Some (W.Snapshot_pending candidate) in
  match io with
  | Appended => written
  | Recheck evidence =>
    match D.reconcile same offset previous candidate evidence with
    | D.Committed _ => written
    | D.Need_boot => Some (W.Append_unconfirmed R.Unwritable)
    | D.Broken => Some (W.Append_unconfirmed R.Lost)
    | D.Conflict _ => Some (W.Append_unconfirmed R.Diverged)
    end
  end.

Definition durable io :=
  match io with
  | Appended => True
  | Recheck evidence =>
    exists past actual,
      evidence = D.Synced_row offset past actual /\ offset < past /\ same actual candidate = true
  end.

Theorem stored_iff io published :
  failure io published = None <-> durable io /\ published = true.
Proof.
  destruct io as [|e]; cbn [failure durable].
  - destruct published; intuition discriminate.
  - assert (K : (exists past actual,
        e = D.Synced_row offset past actual /\ offset < past /\ same actual candidate = true)
        <-> exists past, D.reconcile same offset previous candidate e = D.Committed past).
    { split; intros [p H]; exists p; [now apply D.requires_sync|now apply D.requires_sync in H]. }
    rewrite K. destruct (D.reconcile _ _ _ _ _) as [past| | |old].
    + destruct published; [split; eauto|intuition discriminate].
    + split; [discriminate|intros [[? E] _]; discriminate].
    + split; [discriminate|intros [[? E] _]; discriminate].
    + split; [discriminate|intros [[? E] _]; discriminate].
Qed.

Definition damaged io :=
  match io with
  | Appended => False
  | Recheck e =>
    match D.reconcile same offset previous candidate e with
    | D.Broken | D.Conflict _ => True
    | _ => False
    end
  end.

Theorem repair_iff io published :
  (exists receipt, failure io published = Some receipt /\
    R.permitted (W.recovery_stop R.Unwritable receipt) = true) <->
  damaged io.
Proof.
  destruct io as [|e]; cbn [failure damaged].
  2: destruct (D.reconcile _ _ _ _ _).
  all: destruct published; split; try (intros _; eexists; split; reflexivity);
    try contradiction; intros [r [E G]]; inversion E; subst; discriminate.
Qed.
End Save.

Section Budget.
Context {Fault : Type}.
Variables limit soft before total : nat.
Variable unavailable : unit -> option Fault.
Variable measured : option nat.

Definition reconsider :=
  let held :=
    match Growth.ordinary limit soft before total unavailable with
    | Some h => M.join M.bottom h
    | None => M.bottom
    end in
  S.schedule (Growth.needed measured) (Some tt) held.

Definition launch := S.Launch tt (S.Growth_request (M.Growth total soft)).
Definition needed :=
  soft < total /\ before < total /\ (forall n, measured = Some n -> soft < n).

Theorem launch_iff : reconsider = launch <-> needed.
Proof.
  unfold reconsider, launch, needed. rewrite S.only_growth.
  pose proof (Growth.ordinary_iff limit soft before total unavailable) as A.
  assert (K : Growth.needed measured (M.Growth total soft) = true <->
    forall n, measured = Some n -> soft < n).
  { change (B.Payload.retained soft measured = true <-> forall n, measured = Some n -> soft < n).
    unfold B.Payload.retained. destruct measured as [x|].
    - rewrite Nat.ltb_lt. split; [intros H n E; inversion E; subst; assumption|auto].
    - split; [intros _ n E; discriminate|auto]. }
  rewrite K. unfold Growth.ordinary in *.
  destruct (B.classify limit soft before total unavailable); cbn;
    try rewrite M.unit_left; cbn; intuition congruence.
Qed.

Section Callback.
Context {Ticket Question Slot Row : Type}.
Variable ticket : Ticket -> Ticket -> bool.
Hypothesis ticket_eq : forall a b, ticket a b = true <-> a = b.
Variable question : Question -> Question -> bool.
Hypothesis question_eq : forall a b, question a b = true <-> a = b.
Variable slot : Slot -> Slot -> bool.
Hypothesis slot_eq : forall a b, slot a b = true <-> a = b.
Variable issued : list Slot.
Variables held returned : Ticket.
Variables sent reported : C.B.request.
Variables units items : nat.
Variables asked echoed : Question.
Variable who : Slot.
Variable row : Question -> Slot -> Row.
Variable same : Row -> Row -> bool.
Variable offset : nat.
Variable previous : option Row.

Definition route := C.Callback.answer ticket question slot issued held returned
  sent reported C.B.With_memory units items asked echoed who.
Definition accepted := held = returned /\
  C.B.fits sent reported C.B.With_memory units items = true /\
  asked = echoed /\ In who issued.

Lemma delivered : route = C.E.Deliver <-> accepted.
Proof. unfold route, accepted. apply C.Callback.answer_iff; assumption. Qed.

Definition finish io published :=
  match route with
  | C.E.Late => Late
  | C.E.Reject => Malformed
  | C.E.Deliver =>
    match failure same offset previous (row asked who) io published with
    | None => Scheduled reconsider
    | Some evidence => Stopped (W.recovery_stop R.Unwritable evidence)
    end
  end.

Theorem launch_after_read io published :
  finish io published = Scheduled launch <->
  accepted /\ durable same offset (row asked who) io /\ published = true /\ needed.
Proof.
  unfold finish. rewrite <- delivered, <- launch_iff.
  assert (F := stored_iff same offset previous (row asked who) io published).
  destruct route, (failure same offset previous (row asked who) io published);
    intuition congruence.
Qed.

Theorem may_adopt_after_read io published :
  (exists why, finish io published = Stopped why /\ R.permitted why = true) <->
  accepted /\ damaged same offset previous (row asked who) io.
Proof.
  unfold finish. rewrite <- delivered, <- (repair_iff same offset previous (row asked who) io published).
  destruct route; try (split; [intros [? [E _]]|intros [E _]]; discriminate).
  destruct (failure same offset previous (row asked who) io published) as [e|].
  - split.
    + intros [why [E G]]. inversion E; subst. eauto.
    + intros [_ [r [E P]]]. inversion E; subst. eauto.
  - split; [intros [? [E _]]|intros [_ [? [E _]]]]; discriminate.
Qed.
End Callback.
End Budget.
Definition same_pair (a b : nat * nat) :=
  Nat.eqb (fst a) (fst b) && Nat.eqb (snd a) (snd b).
Definition sample returned who measured :=
  finish 50 10 8 12 (fun _ => @None unit) measured Nat.eqb Nat.eqb Nat.eqb
    [5] 7 returned C.B.Unbounded C.B.Unbounded 1 1 3 3 who
    (@pair nat nat) same_pair 4 (Some (2,5)).

Theorem resampled_growth :
  let sent := Scheduled (S.Launch tt (S.Growth_request (M.Growth 12 10))) in
  let row := Recheck (D.Synced_row 4 6 (3,5)) in
  sample 7 5 None row true = sent /\
  sample 7 5 (Some 12) Appended true = sent /\
  sample 7 5 (Some 10) row true = Scheduled (S.Hold M.bottom) /\
  sample 7 5 None row false = Stopped R.Unwritable /\
  sample 6 5 None row true = Late /\
  sample 7 4 None row true = Malformed.
Proof. repeat split. Qed.

Theorem predecessor_is_not_a_receipt :
  let observed := fun at_line past content =>
    sample 7 5 None (Recheck (D.Synced_row at_line past content)) true in
  observed 2 4 (2,5) = Stopped R.Unwritable /\
  observed 4 6 (3,6) = Stopped R.Diverged /\
  sample 7 5 None (Recheck D.Unreadable) false = Stopped R.Lost /\
  sample 7 5 None (Recheck D.Unconfirmed) false = Stopped R.Unwritable.
Proof. repeat split. Qed.
End ReadCommit.
