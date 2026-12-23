(** Keeper_owner selects a line from the published inventory. The new chat
    child subsequently asks the Owner to claim from a second snapshot.
    No equality between snapshots, operation bodies or FIFO heads is assumed.
    The second snapshot is after revalidation and placement of due rows.
    This path assumes a confirmed claim, an injective live token allocator,
    serialized mailbox transitions and the batch freeze contract of Claim. *)
From Stdlib Require Import List Bool.
From MascReceiptWaitState Require ReceiptWaitStateLaws.
From MascChatOperationReducer Require ChatOperationReducerLaws Composition.
From MascKeeperScheduling Require KeeperSchedulingLaws.
Import ListNotations.
Module S := KeeperSchedulingLaws.
Module P := S.Permit.
Module C := ChatOperationReducerLaws.
Module Q := MascChatOperationReducer.Composition.Claim.
Module A := MascChatOperationReducer.Composition.A.
Module Answer := MascChatOperationReducer.Composition.Answer.

Module Handoff.
Section Mapping.
Context {Token : Type}.
Variable same : Token -> Token -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.

Definition ready (open_for_chat running : bool) rows :=
  if open_for_chat then S.is_some_bool (Q.select running rows) else false.

Definition winner choice last open_for_chat running rows (parked : option unit) :=
  S.select_slot_winner choice last
    (if ready open_for_chat running rows then Some tt else None) parked.

(** The token is minted after line selection and can only be used while
    its chat child owns the slot. The other two outcomes do not start
    a chat executor. *)
Definition reserve fresh choice last open_for_chat running rows parked : @P.holder Token :=
  match winner choice last open_for_chat running rows parked with
  | S.Ss_chat _ => P.Reserved fresh
  | S.Ss_autonomous _ => P.Busy
  | S.Ss_none => P.Free
  end.

Definition take slot caller admitted running rows :=
  if admitted && P.access same slot caller then Q.select running rows else None.

Definition after_claim (slot : @P.holder Token) (row : option Q.row) :=
  match slot, row with
  | P.Reserved _, Some _ => P.Busy
  | _, _ => slot
  end.

Theorem reserved_iff fresh choice last gate running rows parked token :
  reserve fresh choice last gate running rows parked = P.Reserved token <->
  fresh = token /\
    S.pick_slot_line choice last (ready gate running rows)
      (S.is_some_bool parked) = Some S.Sl_chat.
Proof.
  unfold reserve, winner.
  destruct S.slot_selection_refines_pick_and_laws as [Refines _].
  specialize (Refines unit unit choice last
      (if ready gate running rows then Some tt else None) parked).
  replace (ready gate running rows) with
    (S.is_some_bool (if ready gate running rows then Some tt else None)) at 2
    by (destruct (ready gate running rows); reflexivity).
  rewrite <- Refines.
  destruct (S.select_slot_winner _ _ _ _); simpl; intuition congruence.
Qed.

Theorem current_row slot caller admitted running rows x :
  take slot (Some caller) admitted running rows = Some x <->
  slot = P.Reserved caller /\ admitted = true /\ running = false /\
    exists prefix suffix, rows = prefix ++ x :: suffix /\
      Forall (fun y => Q.eligible y = false) prefix /\ Q.eligible x = true.
Proof.
  rewrite <- Q.position.
  assert (Match : P.access same slot (Some caller) = true <-> slot = P.Reserved caller).
  { rewrite P.access_iff by assumption.
    split; [intros [[_ Bad]|[who [? ?]]]; congruence|eauto]. }
  unfold take, Q.select.
  destruct (P.access _ _ _), admitted, running; simpl in *; intuition congruence.
Qed.

Theorem from_selection fresh choice last gate busy seen parked
    caller admitted running rows x :
  take (reserve fresh choice last gate busy seen parked) (Some caller)
    admitted running rows = Some x ->
  fresh = caller /\ gate = true /\ busy = false /\
  (exists offered, Q.first seen = Some offered) /\
  admitted = true /\ running = false /\ Q.first rows = Some x /\
  C.decide_command (Q.role x) C.St_queued (C.Cmd_start true) = C.Outcome_ok C.Eff_start /\
  C.effect_input_policy C.Eff_start = C.Input_preserve /\
  Q.eligible x = true.
Proof.
  rewrite current_row, reserved_iff, <- Q.position.
  intros [[Same Won] [Admit [Free Now]]].
  assert (Can : ready gate busy seen = true).
  { destruct (ready gate busy seen), (S.is_some_bool parked);
      simpl in Won; auto; discriminate. }
  unfold ready, Q.select in Can.
  destruct gate, busy; try discriminate.
  destruct (Q.first seen) as [offered|] eqn:Offer; try discriminate.
  pose proof (Q.starts false rows x Now) as (_ & _ & Start & _ & Keep & _).
  pose proof (proj1 (Q.position rows x) Now) as (p & s & _ & _ & Eligible).
  split; [exact Same|]. split; [reflexivity|]. split; [reflexivity|].
  split; [exists offered; reflexivity|]. auto 8.
Qed.

Theorem one_claim slot caller admitted running rows x :
  take slot (Some caller) admitted running rows = Some x ->
  forall later admitted' running' rows',
    take (after_claim slot (Some x)) later admitted' running' rows' = None.
Proof.
  intro Took. apply current_row in Took. destruct Took as [-> _].
  intros later [] running' rows'; reflexivity.
Qed.

Theorem retired old fresh :
  old <> fresh ->
  forall admitted running rows,
    take (P.Reserved fresh) (Some old) admitted running rows = None /\
    take (P.Reserved fresh) None admitted running rows = None /\
    take P.Free (Some old) admitted running rows = None.
Proof.
  intros Other [] running rows; unfold take;
    rewrite ?(P.refuses_replacement same exact old fresh Other); repeat split; reflexivity.
Qed.

(** All earlier rows may be waiting. An answer can restore the original's
    eligibility without taking the autonomous line's turn. Between these
    two selections the caller supplies the unchanged queue and two open
    slots. There is no unconditional scheduler liveness assumption. *)
Theorem answered_turn id role obs consumed peers (token : Token) :
  role <> C.Role_batch_member ->
  Answer.move obs consumed = true ->
  Q.first peers = None ->
  let rows := peers ++ [Q.make id role (Answer.next_phase consumed) obs] in
  reserve token S.Cs_lines_alternate (Some S.Sl_chat) true false rows (Some tt) = P.Busy /\
  take (reserve token S.Cs_lines_alternate (Some S.Sl_autonomous)
      true false rows (Some tt)) (Some token) true false rows =
    Some (Q.make id role (Answer.next_phase consumed) obs).
Proof.
  intros Role Move Earlier rows.
  destruct (Answer.appends_once id role obs peers consumed Role Move) as [_ [_ First]].
  fold rows in First. rewrite Earlier in First.
  unfold take, reserve, winner, ready. rewrite First.
  cbn [S.is_some_bool S.select_slot_winner P.access].
  rewrite (proj2 (exact token token) eq_refl). split; reflexivity.
Qed.

(** A successful claim can see a different head than the ready check.
    Replaying the original choice would start a newly blocked row. *)
Theorem rechecked token id other :
  let offered := Q.make id C.Role_standalone A.Plain [] in
  let blocked := Q.make id C.Role_standalone A.Await_input [] in
  let next := Q.make other C.Role_standalone A.Saved [] in
  let slot := reserve token S.Cs_operator_chose_chat (Some S.Sl_chat)
                true false [offered; next] (Some tt) in
  take slot (Some token) true false [blocked; next] = Some next /\
  take slot (Some token) true false [blocked] = None /\
  take slot (Some token) false false [offered; next] = None /\
  take slot (Some token) true true [offered; next] = None.
Proof.
  intros offered blocked next slot.
  assert (Own : slot = P.Reserved token) by reflexivity.
  rewrite Own.
  unfold take. cbn [P.access]. rewrite (proj2 (exact token token) eq_refl).
  repeat split; reflexivity.
Qed.

Theorem revoked current active spent :
  active = false \/ spent = true ->
  forall caller admitted running rows,
  take (P.during current active spent) caller admitted running rows = None.
Proof.
  intro Revoked. intros caller admitted running rows.
  unfold take. destruct (P.access _ _ _) eqn:Grant.
  - apply P.during_iff in Grant; [intuition congruence|assumption].
  - now destruct admitted.
Qed.
End Mapping.
End Handoff.

(** The intake of an autonomous turn reads the row of a decision, and a waiting
    chat request reads the same decision from the store. Both ask for the
    approvals that the request's stored run names. *)
Module Decision.
Module W := MascReceiptWaitState.ReceiptWaitStateLaws.Approvals.
Module L := S.Decision_line.
Section Reads.
Context {name kept : Type}.
Variable same : name -> name -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.
(** [store]: what the approval store says of one approval. [of_approval]: the
    approval that an answer belongs to. *)
Variable store : name -> W.reading kept.
Variable of_approval : kept -> name.
Hypothesis own : forall one its,
  store one = W.Decided its \/ store one = W.Lost its -> of_approval its = one.

Definition shown_run at_stage owed which :=
  Some (L.asked at_stage (existsb (same which) owed)).

(** What releases a waiting request opens no turn while the request stands in
    the queue or runs. Once the request is over a turn takes it, unless a person
    called the request off. *)
Theorem an_answer_waits_for_its_request at_stage owed its :
  W.answer (map store owed) = Some its ->
  L.whose (shown_run at_stage owed (of_approval its)) =
  match at_stage with
  | L.Stands | L.Runs => L.Not_yet
  | L.Ended => L.A_turn
  | L.Called_off => L.Nobody
  end.
Proof.
  intro Taken.
  assert (Named : In (of_approval its) owed).
  { destruct (W.a_lost_approval_answers_last _ _ Taken) as [Read|[Read _]];
      apply in_map_iff in Read; destruct Read as (one & Says & Owed);
      rewrite (own one its); auto. }
  unfold shown_run, L.whose. cbn [L.names L.at_stage].
  rewrite (proj2 (existsb_exists _ _)); [now destruct at_stage|].
  exists (of_approval its). split; [exact Named | now apply exact].
Qed.
End Reads.

(** The request stopped for the approvals 0 and 1, and 1 is approved. A question
    that it posted elsewhere is the approval 2, which holds nobody. *)
Example the_request_and_a_turn_each_get_their_own :
  let store := fun one => match one with 1 => W.Decided (1, true) | _ => W.Undecided end in
  W.answer (map store [0; 1]) = Some (1, true) /\
  L.whose (shown_run Nat.eqb L.Stands [0; 1] 1) = L.Not_yet /\
  L.whose (shown_run Nat.eqb L.Stands [0; 1] 2) = L.A_turn /\
  L.whose (shown_run Nat.eqb L.Ended [0; 1] 1) = L.A_turn.
Proof. repeat split. Qed.
End Decision.
