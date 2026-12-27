(** Decide whether a station signal still belongs on its recorded
    line. Missing equipment can return. A different recipient cannot
    inherit an old question or a reminder. *)

From Stdlib Require Import Bool.

Inductive decision := Deliver | Wait | Retire.

Definition route (intended installed : bool) : decision :=
  if intended then if installed then Deliver else Wait else Retire.

Definition prepare (successor own connected speaking committed queued : bool) : decision :=
  route (successor && own)
        (connected && negb speaking && negb committed && negb queued).

Theorem a_preparation_reaches_only_a_free_successor :
  forall successor own connected speaking committed queued,
    prepare successor own connected speaking committed queued = Deliver <->
    successor = true /\ own = true /\ connected = true /\
    speaking = false /\ committed = false /\ queued = false.
Proof.
  intros. unfold prepare, route.
  destruct (successor && own) eqn:S.
  - apply andb_true_iff in S.
    destruct (connected && negb speaking && negb committed && negb queued) eqn:W.
    + apply andb_true_iff in W as [L Q].
      apply andb_true_iff in L as [L B].
      apply andb_true_iff in L as [C H].
      apply negb_true_iff in H. apply negb_true_iff in B.
      apply negb_true_iff in Q. intuition.
    + split; [discriminate|]. intros [_ [_ [C [H [B Q]]]]].
      rewrite C, H, B, Q in W. discriminate.
  - split; [discriminate|]. intros [H [W _]]. rewrite H, W in S. discriminate.
Qed.

Theorem missing_equipment_never_reassigns_a_preparation :
  forall speaking committed queued,
    prepare true true false speaking committed queued = Wait.
Proof. reflexivity. Qed.

(** A private return line belongs to exactly one participant, also
    when a person appears both on the panel and as a presenter. *)
Definition returning (same_role same_person connected : bool) : decision :=
  route (same_role && same_person) connected.

Theorem a_return_does_not_change_person :
  forall role connected, returning role false connected = Retire.
Proof. intros [] connected; reflexivity. Qed.

(** Once the question airs the original return may still be wired
    after the panel output disappears. Before then the guest needs
    their own preparation line. *)
Definition guest (shared started early back panel named usable ready : bool) : decision :=
  if shared then
    route (started && negb early && negb back) ready
  else if negb panel || negb named then Retire
  else if started then route true ready
  else if early then route true usable else Retire.

Theorem an_unheard_question_never_uses_the_shared_line :
  forall early back panel named usable ready,
    guest true false early back panel named usable ready = Retire.
Proof. reflexivity. Qed.

Theorem a_preparation_is_never_shared :
  forall started back panel named usable ready,
    guest true started true back panel named usable ready = Retire.
Proof. intros [] back panel named usable ready; reflexivity. Qed.

Theorem a_private_question_requires_its_own_line :
  forall early back panel named usable ready,
    guest false false early back panel named usable ready = Deliver ->
    early = true /\ panel = true /\ named = true /\ usable = true.
Proof.
  intros [] back [] [] [] ready H; try discriminate H. repeat split.
Qed.

(** If the sender has a return line, a valid request still needs its
    original destination. A deferral cannot revive a retired request. *)
Definition together (assignment link : decision) : decision :=
  match assignment with
  | Deliver => link
  | Wait => match link with Retire => Retire | _ => Wait end
  | Retire => Retire
  end.

Theorem delivery_requires_both_assignment_and_line :
  forall assignment link,
    together assignment link = Deliver <-> assignment = Deliver /\ link = Deliver.
Proof. intros [] []; cbn; intuition discriminate. Qed.

(** A studio microphone belongs to this occurrence. Only a continuous
    channel can span rows with different synthetic slot times. *)
Definition presenter (same scheduled shift fresh programme : bool) : bool :=
  same && (if scheduled then shift && fresh else programme).

Theorem a_past_shift_cannot_reach_a_new_presenter :
  forall same shift programme, presenter same true shift false programme = false.
Proof. intros [] [] programme; reflexivity. Qed.

Theorem continuous_calls_belong_to_one_programme :
  forall same shift fresh, presenter same false shift fresh false = false.
Proof. intros [] shift fresh; reflexivity. Qed.

(** A booking is an invitation for one future shift. A standby offer,
    by contrast, is for one break during a programme already on air. *)
Definition booking (invited future assigned allowed original : bool) : decision :=
  route (invited && future && assigned && allowed && original) true.

Theorem no_booking_after_the_start :
  forall invited assigned allowed original,
    booking invited false assigned allowed original = Retire.
Proof. intros [] assigned allowed original; reflexivity. Qed.

Theorem no_transfer_of_a_booking :
  forall invited future allowed original,
    booking invited future false allowed original = Retire.
Proof. intros [] [] allowed original; reflexivity. Qed.

Definition cover (awaited same eligible busy closing room : bool) : decision :=
  route (awaited && same && eligible && negb busy && negb closing && room) true.

Theorem a_substitute_needs_the_same_break_and_time_to_speak :
  forall awaited same eligible busy closing room,
    cover awaited same eligible busy closing room = Deliver <->
    awaited = true /\ same = true /\ eligible = true /\
    busy = false /\ closing = false /\ room = true.
Proof.
  intros. unfold cover, route.
  destruct (awaited && same && eligible && negb busy && negb closing && room) eqn:E.
  - apply andb_true_iff in E as [E R]. apply andb_true_iff in E as [E C].
    apply andb_true_iff in E as [E B]. apply andb_true_iff in E as [E A].
    apply andb_true_iff in E. apply negb_true_iff in B. apply negb_true_iff in C.
    intuition.
  - split; [discriminate|]. intros [O [S [A [B [C R]]]]].
    rewrite O, S, A, B, C, R in E. discriminate.
Qed.

(** A private decline may cancel the unheard question it answers.
    The decision is still owed to the presenter. A cancellation cannot
    be announced as an acceptance. *)
Definition reply (early declined decision_recorded current answer : bool) : decision :=
  if early && declined then route decision_recorded true
  else route (current && (declined || answer)) true.

Theorem a_recorded_early_decline_reaches_its_presenter :
  forall current answer, reply true true true current answer = Deliver.
Proof. reflexivity. Qed.

Theorem an_acceptance_needs_its_answer :
  forall early decision_recorded current, reply early false decision_recorded current false = Retire.
Proof. intros [] decision_recorded []; reflexivity. Qed.

Theorem a_decline_cannot_outlive_its_record :
  forall current answer, reply true true false current answer = Retire.
Proof. reflexivity. Qed.
