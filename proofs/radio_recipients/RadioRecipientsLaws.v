(** Decide whether a station signal still belongs on its recorded
    line. Missing equipment can return. A different recipient cannot
    inherit an old question or a reminder. *)

From Stdlib Require Import Bool List.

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

(** A call made over station audio can cross a bulletin and survive
    the instant between a clip ending and the next clock observation. *)
Inductive interval := Silence | Covering | Between_cuts | Other_audio.
Inductive backlog := Empty | Bulletins | Committed.

Definition heard_during (air : interval) (quiet preferred reminder retried : bool) : decision :=
  match air with
  | Silence => route true (quiet && preferred)
  | Covering => route true preferred
  | Between_cuts => if reminder || retried then Wait else Retire
  | Other_audio => Wait
  end.

Definition in_break (valid occupied : bool) (queue : backlog) (air report : decision) : decision :=
  if valid && negb occupied then
    match queue with
    | Committed => Retire
    | Bulletins => Wait
    | Empty => together air report
    end
  else Retire.

Theorem no_delivery_in_unobserved_silence :
  forall preferred reminder retried,
    heard_during Silence false preferred reminder retried = Wait.
Proof. reflexivity. Qed.

Theorem between_cuts_only_a_fresh_call_is_lost :
  forall quiet preferred reminder retried,
    heard_during Between_cuts quiet preferred reminder retried = Retire <->
    reminder = false /\ retried = false.
Proof. intros quiet preferred [] []; cbn; intuition discriminate. Qed.

Theorem an_ordinary_queue_retires_the_call :
  forall valid occupied air report,
    in_break valid occupied Committed air report = Retire.
Proof. intros [] [] air report; reflexivity. Qed.

Theorem a_bulletin_can_only_delay_a_valid_call :
  forall valid occupied air report,
    in_break valid occupied Bulletins air report = Wait <->
    valid = true /\ occupied = false.
Proof. intros [] [] air report; cbn; intuition discriminate. Qed.

Theorem a_call_needs_its_original_break_and_a_current_report :
  forall valid occupied queue air report,
    in_break valid occupied queue air report = Deliver <->
    valid = true /\ occupied = false /\ queue = Empty /\ air = Deliver /\ report = Deliver.
Proof.
  intros [] [] [] air report; cbn; try solve [intuition discriminate].
  pose proof (delivery_requires_both_assignment_and_line air report). intuition.
Qed.

(** A story handed in at the station can have two audiences. The
    presenter goes first. Do not also notify that person at a desk. *)
Definition first_copy (writer already_told : bool) : bool :=
  negb (writer || already_told).

Theorem a_writer_never_gets_a_copy : forall seen, first_copy true seen = false.
Proof. intros; reflexivity. Qed.

Theorem a_second_role_never_gets_a_copy :
  forall writer, first_copy writer true = false.
Proof. intros writer. destruct writer; reflexivity. Qed.

(** Older notices did not name the recipient. Only a private line
    identifies their reader. Named notices must retain the role and
    the line they were issued for, including a shared fallback. *)
Inductive reader := At_mic | At_desk | Unnamed.

Definition story_for (who : reader) (open_now mic desk shared : bool) : decision :=
  let right :=
    match who with
    | At_mic => mic
    | At_desk => desk
    | Unnamed => negb shared && (mic || desk)
    end in
  route (open_now && right) true.

Theorem a_closed_story_cannot_be_sent :
  forall who mic desk shared, story_for who false mic desk shared = Retire.
Proof. intros; reflexivity. Qed.

Theorem a_shared_wire_does_not_name_a_reader :
  forall open_now mic desk, story_for Unnamed open_now mic desk true = Retire.
Proof. intros. destruct open_now; reflexivity. Qed.

Theorem a_desk_cannot_receive_a_presenters_notice :
  forall open_now desk shared, story_for At_mic open_now false desk shared = Retire.
Proof. intros. destruct open_now; reflexivity. Qed.

Theorem a_presenter_cannot_receive_a_desks_notice :
  forall open_now mic shared, story_for At_desk open_now mic false shared = Retire.
Proof. intros. destruct open_now; reflexivity. Qed.

Theorem a_named_desk_gets_a_current_story :
  forall mic shared, story_for At_desk true mic true shared = Deliver.
Proof. intros; reflexivity. Qed.

(** Preserve the lineup order. The first role for the current presenter
    is the one at the microphone, even on a station with a shared cue. *)
Definition audience {A : Type} (host : option A) (desks : list A) : list (A * bool) :=
  let rest := List.map (fun who => (who, false)) desks in
  match host with Some who => cons (who, true) rest | None => rest end.

Theorem the_presenter_precedes_every_desk :
  forall A (host : A) desks,
    audience (Some host) desks = cons (host, true) (audience None desks).
Proof. intros. reflexivity. Qed.

Theorem a_named_presenter_gets_a_current_story :
  forall desk shared, story_for At_mic true true desk shared = Deliver.
Proof. intros. reflexivity. Qed.

Theorem a_private_line_identifies_its_active_reader :
  forall mic desk, mic || desk = true -> story_for Unnamed true mic desk false = Deliver.
Proof. intros mic desk H. unfold story_for. rewrite H. reflexivity. Qed.

(** A calendar notice belongs to one editor and channel.
    A recovery to an older edition is a real change. Compare with
    the last delivery on this desk, never with a queued notice. *)
Inductive mailing := No_letter | First_edition | After_receipt.

Definition announce (live assigned : bool) (unchanged : option bool) : mailing :=
  if live && assigned then
    match unchanged with
    | None => First_edition
    | Some same => if same then No_letter else After_receipt
    end
  else No_letter.

Theorem a_calendar_never_calls_an_unassigned_desk :
  forall live unchanged, announce live false unchanged = No_letter.
Proof. destruct live; reflexivity. Qed.

Theorem the_first_edition_has_no_predecessor :
  forall live assigned unchanged,
    announce live assigned unchanged = First_edition <->
    live = true /\ assigned = true /\ unchanged = None.
Proof.
  intros live assigned [[|]|]; destruct live, assigned; cbn; intuition discriminate.
Qed.

Theorem an_unchanged_forecast_makes_no_new_call :
  forall live assigned, announce live assigned (Some true) = No_letter.
Proof. destruct live, assigned; reflexivity. Qed.

Theorem only_a_changed_edition_follows_a_receipt :
  forall live assigned unchanged,
    announce live assigned unchanged = After_receipt <->
    live = true /\ assigned = true /\ unchanged = Some false.
Proof.
  intros live assigned [[|]|]; destruct live, assigned; cbn; intuition discriminate.
Qed.

(** A restart can leave an intact notice awaiting today's forecast.
    If the station no longer has the library or the intended desk,
    that same notice can no longer be addressed to its recipient. *)
Definition calendar (fresh intended enabled : bool) (known : option bool) : decision :=
  if fresh then
    if intended && enabled then
      match known with
      | None => Wait
      | Some same => route same true
      end
    else Retire
  else Wait.

Theorem a_calendar_waits_for_readable_settings :
  forall intended enabled known,
    calendar false intended enabled known = Wait.
Proof. reflexivity. Qed.

Theorem a_calendar_waits_for_its_first_forecast :
  calendar true true true None = Wait.
Proof. reflexivity. Qed.

Theorem a_reassigned_desk_does_not_inherit_a_calendar :
  forall enabled known, calendar true false enabled known = Retire.
Proof. reflexivity. Qed.

Theorem only_the_current_forecast_can_be_delivered :
  forall fresh intended enabled known,
    calendar fresh intended enabled known = Deliver <->
    fresh = true /\ intended = true /\ enabled = true /\ known = Some true.
Proof.
  intros fresh intended enabled [[|]|].
  all: destruct fresh, intended, enabled; cbn; intuition discriminate.
Qed.

(** Reserve the guest's own line when a live question has no outlet.
    While a question is still private it can only use a wired panel
    line. An earlier receipt is checked before posting a live call. *)
Inductive invitation := No_call | Preview | Direct | Shared.

Definition invite (current aired early direct cue : bool) : invitation :=
  if current then
    if aired then
      if negb direct && cue then Shared else Direct
    else if early && direct then Preview else No_call
  else No_call.

Theorem no_stale_invitation : forall aired early direct cue,
    invite false aired early direct cue = No_call.
Proof. reflexivity. Qed.

Theorem an_early_invitation_is_private :
  forall current aired early direct cue,
    invite current aired early direct cue = Preview ->
    current = true /\ aired = false /\ early = true /\ direct = true.
Proof.
  intros [] [] [] [] []; simpl; intros; try discriminate; auto.
Qed.

Theorem shared_invitations_are_already_public :
  forall current aired early direct cue,
    invite current aired early direct cue = Shared ->
    current = true /\ aired = true /\ direct = false /\ cue = true.
Proof.
  intros [] [] [] [] []; simpl; intros; try discriminate; auto.
Qed.

Theorem an_unwired_live_call_keeps_its_owner :
  forall early, invite true true early false false = Direct.
Proof. reflexivity. Qed.
