(** A Task's flaw rejections over its whole life.

    The backlog commits one Task event at a time. A rejection that names flaws
    writes a row to the Task's chain (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D5). The
    chain holds no pass: an approval writes no row. A group check's chain
    needs its passes, because a check can pass and fail again. A Task cannot:
    an approval makes it [Done], and [Done] takes no later verdict. So the rows
    give every rejection the progress that a chain with the approval as its
    pass would give, and the bound of the progress laws covers every rejection
    that the Task ever has.

    A log pairs each committed event with the flaws that a rejection named.
    Only a rejection's flaws are read. The Task's chain starts empty when the
    Task is created. A release keeps it, and so does a new claim. *)
From Stdlib Require Import List Bool Arith Lia.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascPatchbayHeardAt Require PatchbayHeardAtLaws.
From MascPatchbayLoop Require PatchbayLoopLaws.
From MascPatchWalk Require PatchWalkLaws.
From MascFailureProgress Require FailureProgressLaws.
Import ListNotations.
Module T := TaskLifecycleLaws.
Module F := FailureProgressLaws.

Section Life.
Context {actor task_id stamp verification text A K : Type}.
Variable key : A -> K.
Variable eqb : K -> K -> bool.
Hypothesis eqb_spec : forall x y, eqb x y = true <-> x = y.

Local Abbreviation task_step := (T.step actor task_id stamp verification text).
Local Abbreviation task_trace := (T.trace actor task_id stamp verification text).
Local Abbreviation written := (F.written A K key eqb).

(** The chain with the approval as its pass. *)
Definition with_pass (e : T.lifecycle_event) (flaws : option (F.items A))
  : list (F.outcome A) :=
  match e, flaws with
  | T.Ev_verdict T.Verdict_approved, _ => [F.Pass A]
  | T.Ev_verdict (T.Verdict_rejected _), Some failed => [F.Fail A failed]
  | T.Ev_verdict (T.Verdict_rejected _), None => []
  | T.Ev_agent _, _ => []
  | T.Ev_operator_cancel, _ => []
  end.

(** The rows that the backlog writes. *)
Definition row (e : T.lifecycle_event) (flaws : option (F.items A))
  : list (F.outcome A) :=
  match e, flaws with
  | T.Ev_verdict T.Verdict_approved, _ => []
  | T.Ev_verdict (T.Verdict_rejected _), Some failed => [F.Fail A failed]
  | T.Ev_verdict (T.Verdict_rejected _), None => []
  | T.Ev_agent _, _ => []
  | T.Ev_operator_cancel, _ => []
  end.

Fixpoint chain (log : list (T.lifecycle_event * option (F.items A))) :=
  match log with
  | [] => []
  | (e, flaws) :: rest => with_pass e flaws ++ chain rest
  end.

Fixpoint rows (log : list (T.lifecycle_event * option (F.items A))) :=
  match log with
  | [] => []
  | (e, flaws) :: rest => row e flaws ++ rows rest
  end.

Lemma trace_cons st e evs q :
  task_trace st (e :: evs) q -> exists next, task_step st e next /\ task_trace next evs q.
Proof. intros Ht. inversion Ht; subst. eauto. Qed.

(** [Done] takes no verdict, and every event it takes keeps it. *)
Lemma done_takes_no_verdict a c n e next :
  task_step (T.Done a c n) e next ->
  next = T.Done a c n /\ forall v, e <> T.Ev_verdict v.
Proof.
  intros Hs. inversion Hs as
    [new_vid same_agent agent_name tid now reason act st d Hd
    | op now reason st d Hd
    | auth_ok vrf_eqb v tid exp_vid now notes st vd Hd]; subst.
  - apply T.no_agent_action_enters_done in Hd.
    destruct Hd as [_ Hdone]. destruct (Hdone a c n eq_refl) as [-> _].
    split; [reflexivity | discriminate].
  - discriminate Hd.
  - discriminate Hd.
Qed.

Lemma done_trace_has_no_verdict a c n evs q :
  task_trace (T.Done a c n) evs q -> forall v, ~ In (T.Ev_verdict v) evs.
Proof.
  revert q. induction evs as [| e rest IH]; intros q Ht v Hin; [contradiction |].
  destruct (trace_cons _ _ _ _ Ht) as (next & Hs & Hrest).
  destruct (done_takes_no_verdict _ _ _ _ _ Hs) as [-> Hnv].
  destruct Hin as [Heq | Hin]; [exact (Hnv v Heq) | exact (IH _ Hrest v Hin)].
Qed.

Lemma approval_ends_in_done st next :
  task_step st (T.Ev_verdict T.Verdict_approved) next -> exists a c n, next = T.Done a c n.
Proof.
  intros Hs. inversion Hs as [| | auth_ok vrf_eqb v tid exp_vid now notes st0 vd Hd]; subst.
  destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in Hd; try discriminate Hd.
  destruct (vrf_eqb exp_vid vid); [| discriminate Hd].
  destruct auth_ok; [| discriminate Hd].
  injection Hd as <-. simpl. eauto.
Qed.

Lemma no_verdict_writes_nothing log :
  (forall v, ~ In (T.Ev_verdict v) (map fst log)) -> chain log = [] /\ rows log = [].
Proof.
  induction log as [| [e flaws] rest IH]; intros Hnv; [split; reflexivity |].
  assert (Hrest : forall v, ~ In (T.Ev_verdict v) (map fst rest)).
  { intros v Hin. exact (Hnv v (or_intror Hin)). }
  destruct e as [act | | v]; simpl; [exact (IH Hrest) | exact (IH Hrest) |].
  exfalso. exact (Hnv v (or_introl eq_refl)).
Qed.

(** An approval is the last thing that the chain can hold. *)
Theorem a_pass_ends_the_chain st log q :
  task_trace st (map fst log) q ->
  Forall (F.not_pass A) (chain log) \/
  exists before, chain log = before ++ [F.Pass A] /\ Forall (F.not_pass A) before.
Proof.
  revert st. induction log as [| [e flaws] rest IH]; intros st Ht; [left; constructor |].
  destruct (trace_cons _ _ _ _ Ht) as (next & Hs & Hrest).
  destruct e as [act | | [| reason]]; simpl; [exact (IH _ Hrest) | exact (IH _ Hrest) | |].
  - destruct (approval_ends_in_done _ _ Hs) as (a & c & n & ->).
    destruct (no_verdict_writes_nothing _ (done_trace_has_no_verdict _ _ _ _ _ Hrest))
      as [-> _].
    right. exists []. split; [reflexivity | constructor].
  - destruct flaws as [failed |]; [simpl | exact (IH _ Hrest)].
    destruct (IH _ Hrest) as [Hnp | (before & -> & Hnp)].
    + left. constructor; [exact I | exact Hnp].
    + right. exists (F.Fail A failed :: before).
      split; [reflexivity | constructor; [exact I | exact Hnp]].
Qed.

Lemma rows_agree_from st log q history :
  task_trace st (map fst log) q -> written history (chain log) = written history (rows log).
Proof.
  revert st history. induction log as [| [e flaws] rest IH]; intros st history Ht;
    [reflexivity |].
  destruct (trace_cons _ _ _ _ Ht) as (next & Hs & Hrest).
  destruct e as [act | | [| reason]]; simpl; [exact (IH _ _ Hrest) | exact (IH _ _ Hrest) | |].
  - destruct (approval_ends_in_done _ _ Hs) as (a & c & n & ->).
    destruct (no_verdict_writes_nothing _ (done_trace_has_no_verdict _ _ _ _ _ Hrest))
      as [-> ->].
    reflexivity.
  - destruct flaws as [failed |]; [simpl | exact (IH _ _ Hrest)].
    f_equal. apply (IH _ _ Hrest).
Qed.

(** The rows lose nothing by holding no pass: each rejection gets the progress
    that the chain with the approval as its pass gives it. *)
Theorem the_rows_need_no_pass st log q :
  task_trace st (map fst log) q -> written [] (chain log) = written [] (rows log).
Proof. intros Ht. exact (rows_agree_from _ _ _ [] Ht). Qed.

Lemma first_failure_before_a_pass before :
  F.first_failure A (before ++ [F.Pass A]) = F.first_failure A before.
Proof.
  induction before as [| o rest IH]; [reflexivity |].
  destruct o; simpl; [exact IH | reflexivity | exact IH | exact IH].
Qed.

(** D5 over a Task's whole life: the rejections that count are no more than
    the flaws that the first rejection with flaws names. A group check's bound
    holds only until its chain passes. *)
Theorem counted_rejections_within_the_first st log q first :
  task_trace st (map fst log) q ->
  F.first_failure A (chain log) = Some first ->
  F.count A (written [] (chain log)) <= length (F.named A first).
Proof.
  intros Ht Hfirst.
  destruct (a_pass_ends_the_chain _ _ _ Ht) as [Hnp | (before & Heq & Hnp)].
  - exact (F.counted_within_first_failure A K key eqb eqb_spec [] _ first eq_refl Hnp Hfirst).
  - rewrite Heq in *. rewrite first_failure_before_a_pass in Hfirst.
    rewrite F.written_app. simpl. rewrite app_nil_r.
    exact (F.counted_within_first_failure A K key eqb eqb_spec [] _ first eq_refl Hnp Hfirst).
Qed.

End Life.

(** A patch can wire [check_failed] to a Keeper that mends the work, and the
    check then runs again in the same chain: one Task, one definition, one
    set of file paths ([Keeper_check_chain]). The loop reader takes a check
    jack as [OP_Other] ([Patchbay_loop.read_out_port]), because a Keeper
    asked for the run. Such a round is no ground to refuse a save or to hold
    a delivery back.

    The chain's rule bounds how often that cable starts. [progress_of]
    compares a failure with the last one that counted since the last pass.
    The result picks [check_failed] or [check_stopped]
    ([Keeper_check_chain.verdict], [Patchbay_signal.check_port]).
    [heard_decide] says where the end is heard ([Patchbay_signal.heard_at]).

    Only the starts of a cable and the walks that a receipt lets start are
    counted. Filters, gates and the delivery come after a cable's start. masc
    also wakes the Keeper that started a run at every end
    ([Keeper_check_run_wake]). Nothing here bounds that: after
    [check_stopped] a Keeper can start the check again. *)
Module FixLoop.
Import FailureProgressLaws.
Module H := PatchbayHeardAtLaws.
Module L := PatchbayLoopLaws.
Module C := L.Cable.
Module W := PatchWalkLaws.

Inductive address (Group Keeper Site : Type) :=
| Of_group (g : Group)
| Of_keeper (k : Keeper)
| Elsewhere (m : Site).
Arguments Of_group {Group Keeper Site}.
Arguments Of_keeper {Group Keeper Site}.
Arguments Elsewhere {Group Keeper Site}.

(** The jacks a check's end can ring. *)
Inductive jack := Check_passed | Check_failed | Check_stopped | Check_invalid.
Definition same_jack a b :=
  match a, b with
  | Check_passed, Check_passed | Check_failed, Check_failed
  | Check_stopped, Check_stopped | Check_invalid, Check_invalid => true
  | _, _ => false
  end.

Lemma fewer {X} (f g : X -> bool) l :
  (forall x, f x = true -> g x = true) ->
  length (filter f l) <= length (filter g l).
Proof.
  intro Sub. induction l as [|x l IH]; [reflexivity|]. cbn.
  destruct (f x) eqn:F; [rewrite (Sub _ F); cbn; lia|].
  destruct (g x); cbn; lia.
Qed.

Section Chain.
Local Arguments progress_of : simpl never.
Local Arguments count : simpl never.
Context {Step Group Keeper Site : Type}.
Variable eqb : Step -> Step -> bool.
Hypothesis step_exact : forall x y, eqb x y = true <-> x = y.
Variable same :
  address Group Keeper Site -> address Group Keeper Site -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.

(** A step is its own key. *)
Local Abbreviation own := (fun s : Step => s).
Local Abbreviation progress_at := (progress_of Step Step own eqb).
Local Abbreviation next := (write Step Step own eqb).
Local Abbreviation later := (after Step Step own eqb).
Local Abbreviation decided := (written Step Step own eqb).
Local Abbreviation keys_of := (keys Step Step own).
Local Abbreviation size_of := (size Step Step own eqb step_exact).

(** The steps of the check's definition. *)
Variable steps : list Step.

(** How one run ended ([Keeper_check_run_record.outcome]). [whole] says
    that the record replayed to its end with every row read when the
    failure was compared ([Keeper_check_chain.read]). [Stopped] is the
    command's own word. [No_verdict] is output without a verdict, or a run
    that ran out of time. [Cut_off] is a run that was cancelled or
    interrupted, or that the box or masc could not carry out. *)
Inductive ending :=
| Passed
| Failed (at_steps : items Step) (whole : bool)
| Stopped
| No_verdict
| Cut_off.

(** The chain names no group and no Keeper. Two groups whose checks have one
    definition share it, and any member may start a run, so each run names
    its own. *)
Record run := { group : Group; starter : Keeper; ended : ending }.

(** The run as a row of its chain ([Keeper_check_chain.entry_of_run]). *)
Definition kept r : outcome Step :=
  match ended r with
  | Passed => Pass Step
  | Failed s true => Fail Step s
  | Failed s false => Fail_unread Step s
  | Stopped | No_verdict | Cut_off => Other Step
  end.

(** The jack a run rings. A run that was cut off is recorded and sends
    nothing ([Keeper_check_run_record.ending]). *)
Definition rings history r : option jack :=
  match ended r with
  | Passed => Some Check_passed
  | Failed s whole =>
      match progress_at
              (if whole then Record_read Step history else Record_unread Step)
              s with
      | First _ | Shrunk _ | Unread _ => Some Check_failed
      | Not_shrinking _ _ => Some Check_stopped
      end
  | Stopped => Some Check_stopped
  | No_verdict => Some Check_invalid
  | Cut_off => None
  end.

Record event := { source : Group; actor : Keeper; rang : jack }.

(** What the runs of one chain send, oldest first. A chain runs one check
    at a time and refuses the next until the last end is written
    ([Check_running]), so each run is decided from every earlier row. *)
Fixpoint events history runs : list event :=
  match runs with
  | [] => []
  | r :: rest =>
      match rings history r with
      | Some j => [{| source := group r; actor := starter r; rang := j |}]
      | None => []
      end ++ events (next history (kept r)) rest
  end.

(** The source is the group whose check it is, and the actor is the Keeper
    that started the run. [wider] is what the adapter adds for any other
    shape. *)
Definition heard_at
    (wider : H.heard_shape -> list (address Group Keeper Site)) e :=
  Of_group (source e) ::
  match H.heard_decide H.SK_Group H.FK_Check_ended true with
  | H.HS_Source_only => []
  | H.HS_Source_and_keeper => [Of_keeper (actor e)]
  | shape => wider shape
  end.

(** Where a cable starts. [None] is the [out.all] jack. *)
Record cable := { owner : address Group Keeper Site; port : option jack }.
Definition takes c e :=
  match port c with None => true | Some j => same_jack j (rang e) end.

(** [known] uses the rosters as read and [assumed] a membership they could
    not settle, as in [Patchbay_engine]'s [origin]. *)
Variables known assumed :
  H.heard_shape -> list (address Group Keeper Site).
Definition origin c e :=
  if takes c e then
    C.hearing (existsb (same (owner c)) (heard_at known e))
      (fun _ => existsb (same (owner c)) (heard_at assumed e))
  else C.Silent.
Definition starts c e :=
  match origin c e with
  | C.Silent => false
  | C.Heard | C.Possible => true
  end.
Definition started c history runs := filter (starts c) (events history runs).

(** What the loop reader takes the same cable for. *)
Variable site_kind : Site -> L.owner_kind.
Definition judged c f :=
  L.hears
    (match owner c with
     | Of_group _ => L.OK_Group
     | Of_keeper _ => L.OK_Keeper
     | Elsewhere m => site_kind m
     end)
    (match port c with None => L.OP_All | Some _ => L.OP_Other end) f.

(** The runs up to the next pass: the check has not passed. *)
Definition before_a_pass := Forall (fun r => ended r <> Passed).
Definition unread runs :=
  length (filter
    (fun r => match ended r with Failed _ false => true | _ => false end)
    runs).
Definition failures := filter (fun e => same_jack Check_failed (rang e)).

(** Every failure names steps of the definition
    ([Keeper_check_verdict.of_output]). *)
Definition in_definition r := within Step Step own steps (kept r).

(** The end is heard at the group and at the Keeper that started the run,
    under any rosters, and nowhere else. *)
Lemma starts_iff c e :
  starts c e = true <->
  (owner c = Of_group (source e) \/ owner c = Of_keeper (actor e)) /\
  takes c e = true.
Proof.
  rewrite <- !exact. unfold starts, origin, C.hearing. cbn.
  destruct (takes c e), (same (owner c) (Of_group _)),
    (same (owner c) (Of_keeper _)); cbn; intuition discriminate.
Qed.

Lemma only_failed c e :
  port c = Some Check_failed -> starts c e = true -> rang e = Check_failed.
Proof.
  intros P S. apply starts_iff in S as [_ T]. unfold takes in T.
  rewrite P in T. destruct (rang e); easy.
Qed.

Lemma who history runs e :
  In e (events history runs) ->
  exists r, In r runs /\ source e = group r /\ actor e = starter r.
Proof.
  revert history. induction runs as [|r runs IH]; intros history I; [easy|].
  cbn in I. apply in_app_iff in I as [I|I].
  - exists r. destruct (rings history r); [|easy].
    destruct I as [<-|[]]. cbn. auto.
  - destruct (IH _ I) as [x [J E]]. exists x. cbn. auto.
Qed.

(** [check_failed] rings once for each failure that counts and once for
    each that was compared with no record. *)
Lemma failures_exact runs : forall history,
  length (failures (events history runs)) =
  count Step (decided history (map kept runs)) + unread runs.
Proof.
  induction runs as [|[g k e] runs IH]; intro history; [reflexivity|].
  unfold failures, count, unread in *. cbn [events map].
  rewrite filter_app, length_app, IH.
  destruct e as [|s [|]| | |]; unfold rings; cbn; try reflexivity.
  - destruct (progress_at (Record_read Step history) s) eqn:P; cbn;
      try reflexivity.
    apply (unread_iff_the_record_did_not_read Step Step own eqb) in P.
    discriminate.
  - change (progress_at (Record_unread Step) s) with (Unread Step). cbn. lia.
Qed.

Lemma never_passed runs :
  before_a_pass runs -> Forall (not_pass Step) (map kept runs).
Proof.
  intro N. apply Forall_map. revert N. apply Forall_impl. intros r N.
  unfold kept. destruct (ended r) as [|s [|]| | |]; easy.
Qed.

(** The loop reader draws no way on through a cable that leaves a
    [check_failed] jack. The progress rule bounds that cable. From the start
    of a chain, or from a pass ([a_pass_clears_the_baseline]), and until the
    next pass, it starts at most as many times as the definition has steps. A
    failure whose record did not read is outside the bound. *)
Theorem fix_loop_bound c history runs :
  port c = Some Check_failed ->
  baseline Step history = None ->
  before_a_pass runs -> Forall in_definition runs ->
  (forall f work same_action start exclude is_actor,
    L.continues work (judged c f) same_action start exclude is_actor = false) /\
  length (started c history runs) <= length steps + unread runs.
Proof.
  intros Port Base Never Named. split.
  - intros f work a s x r. unfold judged. rewrite Port.
    destruct (owner c) as [g|k|m]; [| |destruct (site_kind m)];
      destruct f, work; reflexivity.
  - transitivity (length (failures (events history runs))).
    + apply fewer. intros e S. now rewrite (only_failed _ _ Port S).
    + rewrite failures_exact. apply Nat.add_le_mono_r.
      apply (counted_within_definition_steps Step Step own eqb step_exact);
        [assumption|now apply never_passed|now apply Forall_map].
Qed.

(** The bound does not come from lost signals. When every run belongs to
    one group, a cable at that group's jack starts on every failure that
    counts and on every unread one. *)
Theorem group_hears_each_failure g history runs :
  Forall (fun r => group r = g) runs ->
  length (started {| owner := Of_group g; port := Some Check_failed |}
    history runs) =
  count Step (decided history (map kept runs)) + unread runs.
Proof.
  intro Mine. rewrite <- failures_exact. unfold started, failures. f_equal.
  apply filter_ext_in. intros e I. apply who in I as [r [I [G _]]].
  rewrite Forall_forall in Mine. apply Mine in I.
  apply eq_true_iff_eq. rewrite starts_iff. cbn. rewrite G, I. intuition.
Qed.

(** Leave the unread failures out. Once [check_failed] has rung as often as
    the definition has steps, every later failure whose record reads rings
    [check_stopped] until the check passes. The group and the Keeper that
    started the run both hear it. *)
Theorem then_stopped history runs more r s :
  baseline Step history = None ->
  before_a_pass (runs ++ more) -> Forall in_definition (runs ++ more) ->
  length (failures (events history runs)) = length steps + unread runs ->
  ended r = Failed s true -> in_definition r ->
  exists e, events (later history (map kept (runs ++ more))) [r] = [e] /\
    starts {| owner := Of_group (group r); port := Some Check_stopped |} e
      = true /\
    starts {| owner := Of_keeper (starter r); port := Some Check_stopped |} e
      = true.
Proof.
  intros Base Never Named Full End Mine. rewrite failures_exact in Full.
  apply never_passed in Never.
  apply (proj2 (Forall_map kept (within Step Step own steps) _)) in Named.
  rewrite map_app in *.
  unfold in_definition, kept in Mine. rewrite End in Mine. cbn in Mine.
  destruct (after_the_definitions_steps_none_has_shrunk Step Step own eqb
    step_exact history (map kept runs) (map kept more) steps s Base Never Named
    Mine) as [p P]; [lia|].
  eexists. cbn [events]. unfold rings. rewrite End, P. split; [reflexivity|].
  split; apply starts_iff; cbn; auto.
Qed.

(** A patch can wire [check_failed] to a walk, which calls models. The
    walk's host ([Patchbay_walk_host]) keeps one receipt per event for the
    walk in that patch. The event of a check's end is named by its run
    ([Patchbay_producer.check_event_id]), and a send that failed is repeated
    under that name. *)
Section Walk.
Context {Run : Type}.
Variable same_run : Run -> Run -> bool.
Hypothesis run_exact : forall a b, same_run a b = true <-> a = b.

(** [asks] are the steps asked of the receipts of the chain's ends, in the
    order the store decides them. [taken] are the runs whose claim a receipt
    let through. The host starts the walk for those and for no other. *)
Fixpoint taken (receipts : Run -> W.receipt) asks : list Run :=
  match asks with
  | [] => []
  | (i, s) :: rest =>
      match W.receipt_next (receipts i) s with
      | None => taken receipts rest
      | Some r =>
          match s with
          | W.Step_claim => [i]
          | W.Step_settle | W.Step_emit _ => []
          end ++ taken (fun j => if same_run j i then r else receipts j) rest
      end
  end.

Lemma taken_once asks : forall receipts,
  NoDup (taken receipts asks) /\
  forall i, In i (taken receipts asks) ->
    receipts i = W.Receipt_absent /\ In (i, W.Step_claim) asks.
Proof.
  induction asks as [|[i s] asks IH]; intro receipts; [now split; [constructor|]|].
  cbn. destruct (W.receipt_next (receipts i) s) as [r|] eqn:Next.
  2: { destruct (IH receipts) as [Once From]. split; [assumption|].
       intros j J. apply From in J. tauto. }
  pose proof (W.receipts_move_one_step_forward _ _ _ Next) as Moved.
  destruct (IH (fun j => if same_run j i then r else receipts j))
    as [Once From].
  assert (forall j, In j (taken
      (fun j => if same_run j i then r else receipts j) asks) ->
    j <> i /\ receipts j = W.Receipt_absent /\ In (j, W.Step_claim) asks)
    as Later.
  { intros j J. apply From in J as [Absent Asked].
    destruct (same_run j i) eqn:Same.
    - rewrite Absent in Moved. discriminate.
    - repeat split; try assumption. intro E. apply run_exact in E. congruence. }
  destruct s as [| |ss]; cbn.
  - split.
    + constructor; [|assumption]. intro I. now apply Later in I as [I _].
    + intros j [<-|J]; [|apply Later in J; tauto]. split; [|now left].
      apply (proj1 (W.a_walk_runs_again_only_without_a_result _ true)).
      rewrite Next. discriminate.
  - split; [assumption|]. intros j J. apply Later in J. tauto.
  - split; [assumption|]. intros j J. apply Later in J. tauto.
Qed.

Lemma labelled {X Y} (f : Y -> bool) (l : list (X * Y)) :
  length (map fst (filter (fun x => f (snd x)) l)) =
  length (filter f (map snd l)).
Proof.
  rewrite length_map. induction l as [|[x y] l IH]; [reflexivity|]. cbn.
  destruct (f y); cbn; now rewrite IH.
Qed.

(** When only [check_failed] cables lead to the walk, the host starts it at
    most as often as [fix_loop_bound] lets one cable start, no matter how many
    such cables there are and how often one event is sent. The store may
    already hold any [receipts]. A walk that a restart runs again keeps its
    receipt and is counted once. *)
Theorem walk_bound receipts history runs (named : list (Run * event)) asks :
  baseline Step history = None ->
  before_a_pass runs -> Forall in_definition runs ->
  map snd named = events history runs ->
  (forall i, In (i, W.Step_claim) asks -> exists c e,
    port c = Some Check_failed /\ In (i, e) named /\ starts c e = true) ->
  length (taken receipts asks) <= length steps + unread runs.
Proof.
  intros Base Never Named Ends Brought.
  destruct (taken_once asks receipts) as [Once From].
  transitivity (length (failures (events history runs))).
  - rewrite <- Ends. unfold failures. rewrite <- labelled.
    apply NoDup_incl_length; [assumption|]. intros i I.
    apply From in I as [_ Asked]. apply Brought in Asked as [c [e [P [N St]]]].
    apply in_map_iff. exists (i, e). split; [reflexivity|].
    apply filter_In. split; [assumption|]. cbn.
    now rewrite (only_failed _ _ P St).
  - rewrite failures_exact. apply Nat.add_le_mono_r.
    apply (counted_within_definition_steps Step Step own eqb step_exact);
      [assumption|now apply never_passed|now apply Forall_map].
Qed.
End Walk.
End Chain.

(** The group 0 and the Keeper 7 that starts every run. *)
Definition same_address (a b : address nat nat nat) :=
  match a, b with
  | Of_group x, Of_group y | Of_keeper x, Of_keeper y
  | Elsewhere x, Elsewhere y => Nat.eqb x y
  | _, _ => false
  end.
Definition round whole s rest :=
  {| group := 0; starter := 7; ended := Failed (Items nat s rest) whole |}.
Definition back j := {| owner := @Of_group nat nat nat 0; port := Some j |}.

(** Three steps, one mended in each round: the cable starts three times,
    which is the bound. The last failure then comes back four times and rings
    [check_stopped] each time, so the bound is not for that jack. *)
Theorem three_rounds :
  let none := fun _ => [] in
  let runs := [round true 1 [2; 3]; round true 2 [3]; round true 3 []] ++
    repeat (round true 3 []) 4 in
  let starting j := length (started Nat.eqb same_address none none (back j)
    [] runs) in
  map rang (events Nat.eqb [] runs) =
    repeat Check_failed 3 ++ repeat Check_stopped 4 /\
  starting Check_failed = 3 /\ starting Check_stopped = 4.
Proof. repeat split. Qed.

(** While the record does not read, no failure is compared. A check with one
    step then starts the cable at every round and never stops. *)
Theorem unread_never_stops n :
  let none := fun _ => [] in
  let runs := repeat (round false 1 []) n in
  length (started Nat.eqb same_address none none (back Check_failed) [] runs)
    = n /\
  started Nat.eqb same_address none none (back Check_stopped) [] runs = [].
Proof.
  cbn zeta. unfold started. generalize (@nil (entry nat)).
  induction n as [|n IH]; intro history; [split; reflexivity|].
  cbn [repeat events]. destruct (IH (write nat nat (fun s => s) Nat.eqb history
    (kept (round false 1 [])))) as [A B].
  rewrite !filter_app, length_app, A, B. split; reflexivity.
Qed.

(** The bound comes from the receipt and not from the number of sends. One
    end that is sent [n] more times asks for the walk each time and gets it
    once. *)
Theorem repeated_send_takes_one_walk n :
  taken Nat.eqb (fun _ => W.Receipt_absent) (repeat (4, W.Step_claim) (S n)) =
    [4].
Proof.
  cbn. f_equal. induction n as [|n IH]; [reflexivity|]. exact IH.
Qed.
End FixLoop.
