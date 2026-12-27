(** A verified Slack application can serve at most one Keeper. Conflicting
    configurations remain witnesses when their sockets have been closed. *)
Inductive socket_identity := No_socket_app | Wrong_socket_app | Verified_socket_app.
Inductive other_claim (K : Type) :=
| Free_app | Open_peer (name : K) | Conflicting_peer (name : K).
Arguments Free_app {K}.
Arguments Open_peer {K} _.
Arguments Conflicting_peer {K} _.

Inductive hello_action (K : Type) :=
| Reject_absent | Reject_wrong | Open_here | Close_both (name : K) | Stay_closed (name : K).
Arguments Reject_absent {K}.
Arguments Reject_wrong {K}.
Arguments Open_here {K}.
Arguments Close_both {K} _.
Arguments Stay_closed {K} _.

Definition settle_hello {K} (seen : socket_identity) (other : other_claim K) : hello_action K :=
  match seen, other with
  | No_socket_app, _ => Reject_absent
  | Wrong_socket_app, _ => Reject_wrong
  | Verified_socket_app, Free_app => Open_here
  | Verified_socket_app, Open_peer peer => Close_both peer
  | Verified_socket_app, Conflicting_peer peer => Stay_closed peer
  end.

Theorem single_app_exact : forall K seen (other : other_claim K),
  settle_hello seen other = Open_here <-> seen = Verified_socket_app /\ other = Free_app.
Proof. intros K [] []; simpl; intuition discriminate. Qed.

Theorem close_peer_exact : forall K seen (other : other_claim K) peer,
  settle_hello seen other = Close_both peer <->
  seen = Verified_socket_app /\ other = Open_peer peer.
Proof. intros K [] [] peer; simpl; split; intro H; try discriminate;
  try (destruct H; discriminate); intuition congruence. Qed.

Theorem conflict_survives : forall K seen (peer : K),
  settle_hello seen (Conflicting_peer peer) <> Open_here /\
  forall k, settle_hello seen (Conflicting_peer peer) <> Close_both k.
Proof. intros K [] peer; simpl; split; discriminate. Qed.

(** A personal Slack link alone confers no ownership. Both Keeper app OAuth
    and the manager's DM code reach [register]. The host verifies the
    session and installation and supplies the account comparison. *)
Inductive binding := Vacant | Same_account | Different_account.
Inductive registration := Bind | Refuse.
Definition register (manager : bool) (previous : binding) : registration :=
  match manager, previous with
  | true, Vacant | true, Same_account => Bind
  | true, Different_account | false, _ => Refuse
  end.

(** The verified installation and personal links have separate client
    registries. An absent registration cannot borrow a personal client. *)
Inductive login_source := Shared_login | Installed_login.
Inductive login_target (C : Type) :=
| Personal_link | Owner_registration (local : option C).
Arguments Personal_link {C}.
Arguments Owner_registration {C} _.

Definition select_login {C} (shared : option C) (target : login_target C)
  : option (login_source * C) :=
  match target with
  | Owner_registration (Some client) => Some (Installed_login, client)
  | Owner_registration None => None
  | Personal_link =>
    match shared with
    | Some client => Some (Shared_login, client)
    | None => None
    end
  end.

Theorem personal_login_exact : forall C (shared : option C) source client,
  select_login shared Personal_link = Some (source, client) <->
  source = Shared_login /\ shared = Some client.
Proof. intros C [] source client; simpl; split; intros H; intuition congruence. Qed.

Theorem owner_login_exact : forall C (common local : option C) source client,
  select_login common (Owner_registration local) = Some (source, client) <->
  source = Installed_login /\ local = Some client.
Proof. intros C common [] source client; simpl; split; intros H; intuition congruence. Qed.

Theorem unconfigured_login : forall C (common local : option C),
  select_login common (Owner_registration local) = None <-> local = None.
Proof. intros C common []; simpl; intuition discriminate. Qed.

Definition may_exchange (original selected : login_source)
  (same_id same_redirect same_installation : bool) : bool :=
  match original, selected with
  | Installed_login, Installed_login | Shared_login, Shared_login =>
    andb same_id (andb same_redirect same_installation)
  | Installed_login, Shared_login | Shared_login, Installed_login => false
  end.

Theorem exchange_exact : forall original selected id redirect installed,
  may_exchange original selected id redirect installed = true <->
    original = selected /\ id = true /\ redirect = true /\ installed = true.
Proof. intros [] [] [] [] []; simpl; intuition discriminate. Qed.

Theorem owner_login_independent_of_shared : forall C (a b local : option C),
  select_login a (Owner_registration local) = select_login b (Owner_registration local).
Proof. intros C a b []; reflexivity. Qed.

(** Guest invitations belong to a continuous registration on one app.
    Reauthorizing the same account on a replacement app starts a new one. *)
Definition invitation_scope {K} (current : K) (previous : option K)
    (same_link same_app : bool) : K :=
  match previous, same_link, same_app with
  | Some prior, true, true => prior
  | _, _, _ => current
  end.

Theorem invitation_scope_stable : forall K (old new : K),
  invitation_scope new (Some old) true true = old.
Proof. reflexivity. Qed.

Theorem invitation_scope_renewed : forall K (old : option K) new link app,
  (old = None \/ link = false \/ app = false) ->
  invitation_scope new old link app = new.
Proof. intros K [] new [] []; simpl; intuition discriminate. Qed.

Definition same_installation (same_app same_workspace : bool) :=
  andb same_app same_workspace.

Theorem same_installation_exact : forall app workspace,
  same_installation app workspace = true <-> app = true /\ workspace = true.
Proof. intros [] []; simpl; intuition discriminate. Qed.

(** Old routes without a reference, and new routes without a live owner,
    cannot be resumed. No absent value equals another absent value here. *)
Definition same_registration {K} (equal : K -> K -> bool) (saved live : option K) :=
  match saved, live with
  | Some original, Some current => equal original current
  | _, _ => false
  end.

Theorem same_registration_exact : forall K (equal : K -> K -> bool) saved live,
  same_registration equal saved live = true <->
  exists original current,
    saved = Some original /\ live = Some current /\ equal original current = true.
Proof.
  intros K eq [x|] [y|]; simpl; split.
  - intros H. exists x, y. auto.
  - intros [a [b [Ha [Hb H]]]]. congruence.
  - discriminate.
  - intros [a [b [_ [H _]]]]. discriminate.
  - discriminate.
  - intros [a [b [H _]]]. discriminate.
  - discriminate.
  - intros [a [b [H _]]]. discriminate.
Qed.

(** A stored message is judged again each time it runs. A judgment that lets
    its writer in by a registration counts only while that is the
    registration stored with the message. The owner's link and a guest's
    invitation are different registrations. So a guest whose account became
    the owner's is not taken for the owner: the message has [lapsed]. *)
Definition judged_again {K D} (equal : K -> K -> bool)
    (by_registration : D -> bool) (lapsed : D)
    (saved : option K) (judged : D) (live : option K) : D :=
  if by_registration judged then
    if same_registration equal saved live then judged else lapsed
  else judged.

Theorem a_writer_is_let_in_only_by_the_stored_registration :
  forall K D (equal : K -> K -> bool) (by_registration : D -> bool) lapsed
    saved judged live,
    by_registration lapsed = false ->
    by_registration
      (judged_again equal by_registration lapsed saved judged live) = true ->
    judged_again equal by_registration lapsed saved judged live = judged /\
    same_registration equal saved live = true.
Proof.
  intros K D equal by_registration lapsed saved judged live Lapsed.
  unfold judged_again.
  destruct (by_registration judged) eqn:In_by; [| congruence].
  destruct (same_registration equal saved live); [auto | congruence].
Qed.

(** Only an authorized operator's private click reaches this check.
    A prior registration can explain the refusal to the current owner.
    Absent evidence does not establish a change of registration. *)
Inductive prompt_binding (R : Type) :=
  | Matching_prompt
  | Earlier_prompt (recipient : R)
  | Unknown_prompt_binding.
Arguments Matching_prompt {R}.
Arguments Earlier_prompt {R} _.
Arguments Unknown_prompt_binding {R}.

Definition bind_prompt {R} (equal : R -> R -> bool) (saved live : option R) :=
  match saved, live with
  | Some _, Some current =>
      if same_registration equal saved live
      then Matching_prompt
      else Earlier_prompt current
  | _, _ => Unknown_prompt_binding
  end.

Theorem matching_prompt_exact : forall R (equal : R -> R -> bool) saved live,
  bind_prompt equal saved live = Matching_prompt <->
  same_registration equal saved live = true.
Proof.
  intros R eq [x|] [y|]; simpl; try destruct (eq x y); intuition discriminate.
Qed.

Theorem earlier_prompt_exact : forall R (equal : R -> R -> bool) saved live current,
  bind_prompt equal saved live = Earlier_prompt current <->
  exists prior, saved = Some prior /\ live = Some current /\ equal prior current = false.
Proof.
  intros R eq [x|] [y|] now; simpl.
  - destruct (eq x y) eqn:E.
    + split; [discriminate|intros [a [A [B C]]]; congruence].
    + split.
      * intro H. injection H as H. subst now. exists x. auto.
      * intros [a [A [B C]]]. congruence.
  - split; [discriminate|intros [a [_ [H _]]]; discriminate].
  - split; [discriminate|intros [a [H _]]; discriminate].
  - split; [discriminate|intros [a [H _]]; discriminate].
Qed.

Theorem prompt_evidence_missing : forall R (equal : R -> R -> bool) saved live,
  bind_prompt equal saved live = Unknown_prompt_binding <->
  saved = None \/ live = None.
Proof.
  intros R eq [x|] [y|]; simpl; try destruct (eq x y); intuition discriminate.
Qed.

(** The owner link and grant have independent revocation histories. *)
Inductive invitation := No_code | Another_owner_link | Held | Current.
Definition guest_permitted (owner_active : bool) (grant : invitation) : bool :=
  match owner_active, grant with
  | true, Current => true
  | true, No_code | true, Another_owner_link | true, Held | false, _ => false
  end.

(** This invitation is a guest code. The host handles owner registration
    codes separately. A clock rollback cannot redeem an invitation early.
    Its issuer may still withdraw it. The store serializes these decisions
    with removal of the entry. *)
Inductive code_lifetime := Absent_code | Before_issue | Live_code.
Inductive code_scope := Outside_scope | Same_owner | Receiving_app.
Inductive code_request := List_code | Withdraw_code | Redeem_code.
Inductive code_result := Hidden_code | Listed_code | Withdrawn_code | Spent_code.

Definition code_step (state : code_lifetime) (scope : code_scope) (request : code_request)
  : code_result * code_lifetime :=
  match state, scope, request with
  | Live_code, Same_owner, List_code => (Listed_code, state)
  | (Before_issue | Live_code), Same_owner, Withdraw_code => (Withdrawn_code, Absent_code)
  | Live_code, Receiving_app, Redeem_code => (Spent_code, Absent_code)
  | _, _, _ => (Hidden_code, state)
  end.

Theorem invitation_visible_exact : forall state scope,
  fst (code_step state scope List_code) = Listed_code <->
  state = Live_code /\ scope = Same_owner.
Proof. intros [] []; simpl; intuition discriminate. Qed.

Theorem invitation_withdrawal_exact : forall state scope,
  fst (code_step state scope Withdraw_code) = Withdrawn_code <->
  state <> Absent_code /\ scope = Same_owner.
Proof. intros [] []; simpl; intuition discriminate. Qed.

Theorem invitation_redemption_exact : forall state scope,
  fst (code_step state scope Redeem_code) = Spent_code <->
  state = Live_code /\ scope = Receiving_app.
Proof. intros [] []; simpl; intuition discriminate. Qed.

Theorem invitation_one_use : forall state scope request next_scope next_request,
  let result := code_step state scope request in
  fst result = Withdrawn_code \/ fst result = Spent_code ->
  code_step (snd result) next_scope next_request = (Hidden_code, Absent_code).
Proof. intros [] [] [] next_scope next_request; simpl; intuition discriminate. Qed.

Theorem foreign_invitation_untouched : forall state request,
  code_step state Outside_scope request = (Hidden_code, state).
Proof. intros [] []; reflexivity. Qed.

(** [Isolated_reply] identifies a reply bound to the guest's grant. The
    guest uses the Keeper's chat queue and shares its conversation and
    memory. Observation and management remain owner surfaces. *)
Inductive role := Owner | Code_guest | Outside.
Inductive surface := Conversation | Observation | Management.
Inductive route := Owner_turn | Isolated_reply | Decline.
Definition route_for (who : role) (where_ : surface) : route :=
  match who, where_ with
  | Owner, _ => Owner_turn
  | Code_guest, Conversation => Isolated_reply
  | Code_guest, Observation | Code_guest, Management | Outside, _ => Decline
  end.

(** A Slack action may affect an existing session only through the same
    live installation. A stop has an additional check on each operation,
    including operations that move from the queue to the running slot. *)
Definition admit_control (who : role) (live same_team : bool) : bool :=
  match route_for who Management with
  | Owner_turn => live && same_team
  | Isolated_reply | Decline => false
  end.

(** A writer can withdraw their own conversation request. The reference
    is tied to a live owner registration or an individual invitation. *)
Definition admit_own_stop (who : role) (bound : bool) : bool :=
  match route_for who Conversation with
  | Owner_turn | Isolated_reply => bound
  | Decline => false
  end.

Definition stop_target (same_actor same_thread not_later : bool) : bool :=
  same_actor && same_thread && not_later.

Theorem control_iff p a w :
  admit_control p a w = true <-> p = Owner /\ a = true /\ w = true.
Proof. destruct p, a, w; simpl; intuition discriminate. Qed.

Theorem own_stop_iff p bound a t before :
  andb (admit_own_stop p bound) (stop_target a t before) = true <->
    (p = Owner \/ p = Code_guest) /\ bound = true /\
    a = true /\ t = true /\ before = true.
Proof. destruct p, bound, a, t, before; simpl; intuition discriminate. Qed.

Theorem stopping_grants_no_controls bound live team :
  admit_own_stop Code_guest bound = true ->
  admit_control Code_guest live team = false.
Proof. intros _. reflexivity. Qed.

Theorem stop_iff u t before :
  stop_target u t before = true <-> u = true /\ t = true /\ before = true.
Proof. destruct u, t, before; simpl; intuition discriminate. Qed.

(** Old work cannot use an invitation issued after revocation. *)
Definition resume_guest (who : role) (same_grant : bool) : bool :=
  match route_for who Conversation with
  | Isolated_reply => same_grant
  | Owner_turn | Decline => false
  end.

Theorem first_owner m b :
  register m b = Bind <-> m = true /\ b <> Different_account.
Proof. destruct m, b; simpl; intuition discriminate. Qed.

Theorem no_takeover m : register m Different_account = Refuse.
Proof. destruct m; reflexivity. Qed.

Theorem invitation_exact a g :
  guest_permitted a g = true <-> a = true /\ g = Current.
Proof. destruct a, g; simpl; intuition discriminate. Qed.

Theorem owner_only p s : route_for p s = Owner_turn <-> p = Owner.
Proof. destruct p, s; simpl; intuition discriminate. Qed.

Theorem guest_only p s :
  route_for p s = Isolated_reply <-> p = Code_guest /\ s = Conversation.
Proof. destruct p, s; simpl; intuition discriminate. Qed.

Theorem no_outside s : route_for Outside s = Decline.
Proof. reflexivity. Qed.

Theorem no_guest_management p :
  route_for p Management <> Decline -> p = Owner.
Proof. destruct p; simpl; intuition. Qed.

Theorem exact_grant p g :
  resume_guest p g = true <-> p = Code_guest /\ g = true.
Proof. destruct p, g; simpl; intuition discriminate. Qed.

(** A button is an immediate answer. Multiple choices always require a
    complete provider selection, never the first click of a multi-select.
    Each transport computes its own fit from its public protocol limits. *)
Inductive control := Buttons | Menu | Dashboard.
Definition draw (multiple buttons_fit menu_fits : bool) : control :=
  match multiple, buttons_fit, menu_fits with
  | false, true, _ => Buttons
  | _, _, true => Menu
  | _, _, false => Dashboard
  end.

(** Slack requires the registered owner. Discord uses only the actor
    who started the recorded conversation. Evidence is read afresh when
    the action is applied, independently of its wire representation. *)
Inductive source := SlackActor (who : role) | DiscordActor (opener : bool).
Inductive verdict := WrongActor | WrongMessage | WrongSelection | Record.
Definition may_answer (actor : source) : bool :=
  match actor with
  | SlackActor Owner | DiscordActor true => true
  | SlackActor Code_guest | SlackActor Outside | DiscordActor false => false
  end.
Definition answer (actor : source) (same_message valid_selection : bool) : verdict :=
  match may_answer actor, same_message, valid_selection with
  | false, _, _ => WrongActor
  | true, false, _ => WrongMessage
  | true, true, false => WrongSelection
  | true, true, true => Record
  end.

Theorem no_partial_multi b m : draw true b m <> Buttons.
Proof. destruct b, m; discriminate. Qed.

Theorem buttons_exact multiple b m :
  draw multiple b m = Buttons <-> multiple = false /\ b = true.
Proof. destruct multiple, b, m; simpl; intuition discriminate. Qed.

Theorem record_exact a m s :
  answer a m s = Record <->
  (a = SlackActor Owner \/ a = DiscordActor true) /\ m = true /\ s = true.
Proof. destruct a as [[]|[]], m, s; simpl; intuition discriminate. Qed.

Theorem guest_cannot_answer m s :
  answer (SlackActor Code_guest) m s = WrongActor.
Proof. reflexivity. Qed.

(** A delta is replaceable. Erasing text from a retired attempt and
    settling the final message are obligations. A platform's Retry-After
    is independent of our local batching interval. *)
Inductive write_intent := Preview | Retire | Settle.
Inductive pacing := Write_now | Coalesce | Wait_then_write.

Definition pace (intent : write_intent) (limited cooling : bool) : pacing :=
  match intent with
  | Preview => if limited then Coalesce
               else if cooling then Coalesce else Write_now
  | Retire | Settle => if limited then Wait_then_write else Write_now
  end.

Theorem coalesce_only_preview : forall intent limited cooling,
  pace intent limited cooling = Coalesce -> intent = Preview.
Proof. destruct intent, limited, cooling; simpl; congruence. Qed.

Theorem honor_backoff : forall intent cooling,
  pace intent true cooling <> Write_now.
Proof. destruct intent, cooling; discriminate. Qed.

Theorem required_writes_skip_batching : forall cooling,
  pace Settle false cooling = Write_now /\ pace Retire false cooling = Write_now.
Proof. split; reflexivity. Qed.

(** The previous preview, including its title and arguments, is never a
    fallback when an attempt has been retired. If the provider has a
    draft, overwrite even when the remaining trail is empty. *)
Inductive refresh := No_change | Replace_trail | Clear_text.
Definition retire (visible trail : bool) : refresh :=
  if visible then (if trail then Replace_trail else Clear_text) else No_change.

Theorem retirement_required : forall trail,
  retire true trail <> No_change.
Proof. destruct trail; discriminate. Qed.

Theorem retirement_not_dropped : forall trail limited cooling,
  retire true trail <> No_change /\ pace Retire limited cooling <> Coalesce.
Proof. destruct trail, limited, cooling; split; discriminate. Qed.

(** Public errors carry a category, never provider diagnostics. Where an
    effect may already have landed, checking it takes priority over any
    advice to change the request. A known commit is stronger than an
    uncertain attempt. *)
Inductive reason :=
  | Timeout | Conversation_full | Input_limit | Busy | Interrupted
  | Unavailable | No_answer | Unspecified.
Inductive effect_evidence := No_evidence | Uncertain | Committed.
Inductive issue := Explain (why : reason) | Check_effect | Already_done.

Definition notice (why : reason) (prior : effect_evidence) : issue :=
  match prior with
  | No_evidence => Explain why
  | Uncertain => Check_effect
  | Committed => Already_done
  end.

Definition combine_effect (outer inner : effect_evidence) : effect_evidence :=
  match outer, inner with
  | Committed, _ | _, Committed => Committed
  | Uncertain, _ | _, Uncertain => Uncertain
  | No_evidence, No_evidence => No_evidence
  end.

Theorem no_replay_advice : forall why prior cause,
  notice why prior = Explain cause -> prior = No_evidence /\ why = cause.
Proof. destruct prior; simpl; intros; now inversion H. Qed.

Theorem preserve_commit : forall cause prior,
  notice cause (combine_effect prior Committed) = Already_done /\
  notice cause (combine_effect Committed prior) = Already_done.
Proof. destruct prior; split; reflexivity. Qed.

Theorem effects_associate : forall a b c,
  combine_effect a (combine_effect b c) = combine_effect (combine_effect a b) c.
Proof. destruct a, b, c; reflexivity. Qed.

Theorem no_uncertainty_loss : forall prior,
  combine_effect prior Uncertain <> No_evidence /\
  combine_effect Uncertain prior <> No_evidence.
Proof. destruct prior; split; discriminate. Qed.

From Stdlib Require Import List.
Import ListNotations.

(** A scheduled Keeper works for itself. Its result may name an old
    Slack route. Each row must be a schedule bearing a receipt issued to
    this Keeper's owner. An empty list denotes no such batch. *)
Inductive tool_origin := Sender_required | Owner_schedules.

Definition tool_origin_of {Row} (owner_schedule : Row -> bool) (rows : list Row) :=
  match rows with
  | [] => Sender_required
  | _ :: _ => if forallb owner_schedule rows then Owner_schedules else Sender_required
  end.

Definition recheck_sender (origin : tool_origin) (review : bool) :=
  match origin with
  | Sender_required => true
  | Owner_schedules => review
  end.

Theorem only_owner_schedules_skip_recheck {Row} (owner_schedule : Row -> bool) rows review :
  recheck_sender (tool_origin_of owner_schedule rows) review = false <->
  review = false /\ rows <> [] /\ Forall (fun r => owner_schedule r = true) rows.
Proof.
  rewrite Forall_forall, <- forallb_forall.
  destruct rows as [|r rs].
  - split; [discriminate | intros [_ [H _]]; contradiction].
  - unfold tool_origin_of. destruct (forallb owner_schedule (r :: rs));
      destruct review; cbn; intuition discriminate.
Qed.
Definition all_issues : list issue :=
  Explain Unspecified :: Explain Timeout :: Explain Conversation_full ::
  Explain Input_limit :: Explain Busy :: Explain Interrupted ::
  Explain Unavailable :: Explain No_answer :: Check_effect :: Already_done :: nil.

Theorem issue_coverage : forall i, In i all_issues.
Proof. intros [ [] | | ]; simpl; tauto. Qed.

(** The operation store records a notice from this execution. An open
    native call that has to be closed without a disposition, or its existing
    unknown-effect receipt, is an additional reason to check before retrying.
    An earlier turn's journal is never an input. *)
Definition settlement_issue (current : option issue) (unresolved : bool)
    : option issue :=
  match unresolved, current with
  | false, _ => current
  | true, Some Already_done => Some Already_done
  | true, _ => Some Check_effect
  end.

Theorem settlement_preserves_current : forall current,
  settlement_issue current false = current.
Proof. reflexivity. Qed.

Theorem settlement_committed_iff : forall current unresolved,
  settlement_issue current unresolved = Some Already_done <->
  current = Some Already_done.
Proof. intros [ [] | ] []; simpl; split; congruence. Qed.

Theorem settlement_check_required : forall current,
  current <> Some Already_done ->
  settlement_issue current true = Some Check_effect.
Proof. intros [ [] | ]; simpl; congruence. Qed.

Theorem settlement_tracks_unresolved : forall current a b,
  settlement_issue (settlement_issue current a) b =
  settlement_issue current (orb a b).
Proof. intros [ [] | ] [] []; reflexivity. Qed.

(** A private notice that no answer was sent is safe only after the store
    settles the turn. Silence is also required for an intentional stop. *)
Definition may_report_unanswered (settled : option issue) : bool :=
  match settled with
  | Some (Explain (Timeout | Conversation_full | Input_limit | Busy
                   | Unavailable | No_answer | Unspecified)) => true
  | Some (Explain Interrupted | Check_effect | Already_done) | None => false
  end.

Theorem unanswered_exact outcome :
  may_report_unanswered outcome = true <->
  exists why, outcome = Some (Explain why) /\ why <> Interrupted.
Proof.
  split.
  - destruct outcome as [[why| |]|]; try discriminate.
    intro H. exists why. split; [reflexivity|]. intro stop. now subst.
  - intros [why [-> running]]. destruct why; simpl; congruence.
Qed.

Theorem unanswered_after_settlement why evidence unresolved :
  may_report_unanswered (settlement_issue (Some (notice why evidence)) unresolved) = true <->
  why <> Interrupted /\ evidence = No_evidence /\ unresolved = false.
Proof. destruct why, evidence, unresolved; simpl; intuition discriminate. Qed.

Theorem unresolved_never_reports_failure current :
  may_report_unanswered (settlement_issue current true) = false.
Proof. destruct current as [[]|]; reflexivity. Qed.

(** The runner returned a failure and its switch then raised. The exception
    determines how this operation stopped. It cannot retract evidence of
    an effect, or establish that no answer went out. *)
Definition teardown_issue (current : option issue) : option issue :=
  match current with
  | Some (Explain _) | None => None
  | Some Check_effect => Some Check_effect
  | Some Already_done => Some Already_done
  end.

Theorem teardown_preserves_effects current unresolved :
  let final := settlement_issue (teardown_issue current) unresolved in
  (final = Some Already_done <-> current = Some Already_done) /\
  (final = Some Check_effect <->
     current = Some Check_effect \/ (current <> Some Already_done /\ unresolved = true)).
Proof. destruct current as [[why| |]|], unresolved; simpl; intuition discriminate. Qed.

Theorem teardown_cannot_report_unanswered current unresolved :
  may_report_unanswered (settlement_issue (teardown_issue current) unresolved) = false.
Proof. destruct current as [[why| |]|], unresolved; reflexivity. Qed.

(** A wake retains its admission and rank. While the connector verifies,
    withhold all rows at a location with a bound request. An older row
    without a binding cannot overtake that request. The host supplies an
    ordered set and the destination of each row in one queue snapshot. *)
Section WakeSelection.
  Context {E D S : Type}.
  Variable scope : E -> option (D * bool).
  Variable empty : S.
  Variable add : D -> S -> S.
  Variable member : D -> S -> bool.

  Definition waiting_step (s : S * bool) (item : E) :=
    match scope item with
    | Some (dest, true) => (add dest (fst s), true)
    | _ => s
    end.

  Definition waiting_index (rows : list E) := fold_left waiting_step rows (empty, false).

  Definition eligible (held : S) (item : E) :=
    match scope item with
    | None => true
    | Some (dest, _) => negb (member dest held)
    end.

  Definition keep_wake (held : S) (acc : list E) (item : E) :=
    if eligible held item then item :: acc else acc.

  Definition available_wakes (checking : bool) (rows : list E) : list E * bool :=
    if checking then
      let '(held, waiting) := waiting_index rows in
      if waiting then (rev_append (fold_left (keep_wake held) rows []) [], true)
      else (rows, false)
    else (rows, false).

  Theorem verification_settled rows : available_wakes false rows = (rows, false).
  Proof. reflexivity. Qed.

  Theorem wake_wait_exact rows :
    snd (available_wakes true rows) = true <->
    exists dest, In (Some (dest, true)) (map scope rows).
  Proof.
    assert (A : forall s, snd (fold_left waiting_step rows s) = true <->
      snd s = true \/ exists dest, In (Some (dest, true)) (map scope rows)).
    { induction rows as [|x xs IH]; intros [s b]; simpl.
      - split; [now left | intros [H | [d H]]; auto; contradiction].
      - rewrite IH. unfold waiting_step at 1.
        destruct (scope x) as [[d []]|]; simpl.
        + split; [intros; right; exists d; now left | intros; now left].
        + split.
          * intros [H | [k H]]; [now left | right; exists k; now right].
          * intros [H | [k [H|H]]]; [now left|discriminate|right; now exists k].
        + split.
          * intros [H | [k H]]; [now left | right; exists k; now right].
          * intros [H | [k [H|H]]]; [now left|discriminate|right; now exists k]. }
    specialize (A (empty, false)). unfold available_wakes, waiting_index.
    destruct (fold_left waiting_step rows (empty, false)) as [s []]; simpl in *; intuition discriminate.
  Qed.

  Hypothesis empty_spec : forall dest, member dest empty = false.
  Hypothesis add_spec : forall dest key held,
    member dest (add key held) = true <-> dest = key \/ member dest held = true.

  Theorem held_location_exact rows dest :
    member dest (fst (waiting_index rows)) = true <->
    In (Some (dest, true)) (map scope rows).
  Proof.
    assert (A : forall s, member dest (fst (fold_left waiting_step rows s)) = true <->
      member dest (fst s) = true \/ In (Some (dest,true)) (map scope rows)).
    { induction rows as [|x xs IH]; intros [s b]; simpl.
      - tauto.
      - rewrite IH. unfold waiting_step at 1.
        destruct (scope x) as [[d []]|]; simpl; try rewrite add_spec; intuition congruence. }
    specialize (A (empty,false)). unfold waiting_index.
    rewrite A. simpl. rewrite empty_spec. intuition discriminate.
  Qed.

  Theorem ranked_wake_order rows :
    fst (available_wakes true rows) = filter (eligible (fst (waiting_index rows))) rows.
  Proof.
    destruct (waiting_index rows) as [held wait] eqn:W.
    unfold available_wakes. rewrite W. destruct wait.
    - assert (A : forall l acc, fold_left (keep_wake held) l acc =
                       rev_append (filter (eligible held) l) acc).
      { induction l as [|x xs IH]; intro acc; simpl; [reflexivity|].
        unfold keep_wake at 2. destruct (eligible held x); apply IH. }
      change (rev_append (fold_left (keep_wake held) rows []) [] = filter (eligible held) rows).
      rewrite A, !rev_append_rev, !app_nil_r, rev_involutive. reflexivity.
    - assert (all : forall item, eligible held item = true).
      { intro x. unfold eligible. destruct (scope x) as [[d b]|]; [|reflexivity].
        pose proof (held_location_exact rows d) as Eq. rewrite W in Eq. simpl in Eq.
        destruct (member d held); [|reflexivity]. exfalso.
        assert (snd (available_wakes true rows) = true) as H.
        { apply wake_wait_exact. exists d. now apply Eq. }
        unfold available_wakes in H. rewrite W in H. discriminate. }
      change (rows = filter (eligible held) rows).
      clear W. induction rows as [|x xs IH]; simpl; [reflexivity|].
      now rewrite all, <- IH.
  Qed.

  Theorem independent_wake_progress rows item :
    scope item = None -> In item rows -> In item (fst (available_wakes true rows)).
  Proof.
    intros independent present. rewrite ranked_wake_order, filter_In.
    split; [assumption|]. unfold eligible. now rewrite independent.
  Qed.

  Theorem bound_location_waits rows item dest binding :
    scope item = Some (dest,binding) ->
    In (Some (dest, true)) (map scope rows) ->
    ~ In item (fst (available_wakes true rows)).
  Proof.
    intros at_dest bound. rewrite ranked_wake_order, filter_In.
    apply held_location_exact in bound. unfold eligible.
    rewrite at_dest, bound. simpl. intuition discriminate.
  Qed.
End WakeSelection.

(** Tool approval displays the question and the arguments. A shared
    conversation never receives this private operator UI. *)
Definition show_approval (who : role) (operator private_room : bool) : bool :=
  match route_for who Management with
  | Owner_turn => andb operator private_room
  | Isolated_reply | Decline => false
  end.

Theorem private_owner_only : forall who operator private_room,
  show_approval who operator private_room = true <->
  who = Owner /\ operator = true /\ private_room = true.
Proof.
  destruct who, operator, private_room; simpl; split; intros; intuition discriminate.
Qed.

(** One receipt flag per still-pending question. A visible button
    settles its question only. No live question means no approval hint. *)
Inductive approval_hint := On_cards | On_dashboard.

Definition approval_hint_for (receipts : list bool) : option approval_hint :=
  match receipts with
  | [] => None
  | _ :: _ => Some (if existsb negb receipts then On_dashboard else On_cards)
  end.

Theorem no_approval_hint receipts :
  approval_hint_for receipts = None <-> receipts = [].
Proof. destruct receipts; simpl; intuition discriminate. Qed.

Theorem dashboard_hint_exact receipts :
  approval_hint_for receipts = Some On_dashboard <-> In false receipts.
Proof.
  destruct receipts as [|x xs].
  - simpl. intuition discriminate.
  - unfold approval_hint_for.
    assert (E : existsb negb (x :: xs) = true <-> In false (x :: xs)).
    { rewrite existsb_exists. split.
      - intros [[|] [H G]]; [discriminate|exact H].
      - intro H. exists false. auto. }
    rewrite <- E. destruct (existsb negb (x :: xs)); intuition discriminate.
Qed.

Theorem card_hint_exact receipts :
  approval_hint_for receipts = Some On_cards <->
  receipts <> [] /\ ~ In false receipts.
Proof.
  rewrite <- (no_approval_hint receipts), <- (dashboard_hint_exact receipts).
  destruct (approval_hint_for receipts) as [[|]|]; intuition discriminate.
Qed.

(** Every network attempt observes current authority, including after a
    rate-limit wait and before sharing bytes that have already uploaded.
    The owner reply, grant-bound guest reply and private tool prompt
    have distinct authority checks. *)
Inductive delivery :=
  | Ordinary_answer
  | Isolated_answer (same_grant : bool)
  | Approval_prompt (operator private_room : bool)
  | Approval_update (operator : bool)
  | Question_receipt.

Definition permit_delivery (who : role) (current_app : bool) (what : delivery) : bool :=
  if current_app then
    match what with
    | Ordinary_answer =>
      match route_for who Conversation with
      | Owner_turn => true
      | Isolated_reply | Decline => false
      end
    | Isolated_answer fresh => resume_guest who fresh
    | Approval_prompt op dm => show_approval who op dm
    | Approval_update op =>
      match route_for who Management with
      | Owner_turn => op
      | Isolated_reply | Decline => false
      end
    | Question_receipt => may_answer (SlackActor who)
    end
  else false.

(** Reading a file or the conversation and notifying the writer share
    one admission check. Posting and approvals have their own checks.
    An owner's Slack account
    must belong to the receiving workspace. For an invited writer the
    original grant binds the sending account, including on Slack Connect. *)
Definition permit_writer_access (who : role) (current_app same_team original : bool) : bool :=
  match route_for who Conversation with
  | Owner_turn => original && permit_delivery who (current_app && same_team) Ordinary_answer
  | Isolated_reply => permit_delivery who current_app (Isolated_answer original)
  | Decline => false
  end.

Theorem writer_access_exact : forall who app team original,
  permit_writer_access who app team original = true <->
  app = true /\ original = true /\
  ((who = Owner /\ team = true) \/ who = Code_guest).
Proof. destruct who, app, team, original; simpl; intuition discriminate. Qed.

(** By whose message a turn in a Slack conversation reads Slack. A message
    sent to the Keeper has a writer to judge. A channel message the Keeper only
    observed opens a turn too. Nobody asked for a read with it, so no access of
    a person can end, and the turn reads on the condition it posts on: [stands]
    says that the message was the registered owner's or called them, under the
    registration they still hold. *)
Inductive read_basis :=
| Direct_writer (who : role) (same_team original : bool)
| Observed_message (stands : bool)
| Accounts_unread.

Inductive read_refusal :=
| Read_withdrawn
| Read_unavailable.

Definition refuse_read (current_app : bool) (basis : read_basis) : option read_refusal :=
  match basis with
  | Direct_writer who same_team original =>
      if permit_writer_access who current_app same_team original then None
      else Some Read_withdrawn
  | Observed_message stands =>
      if andb current_app stands then None else Some Read_withdrawn
  | Accounts_unread => Some Read_unavailable
  end.

Theorem what_opens_a_read : forall app basis,
  refuse_read app basis = None <->
  (exists who team original, basis = Direct_writer who team original /\
    permit_writer_access who app team original = true) \/
  (app = true /\ basis = Observed_message true).
Proof.
  intros app basis. split.
  - destruct basis as [who team original|stands|]; simpl; try discriminate.
    + destruct (permit_writer_access who app team original) eqn:Access; [|discriminate].
      intros _. left. exists who, team, original. split; [reflexivity | exact Access].
    + destruct app, stands; simpl; try discriminate. intros _. right. split; reflexivity.
  - intros [[who [team [original [-> Access]]]] | [-> ->]]; simpl; [rewrite Access|]; reflexivity.
Qed.

(** Accounts that could not be read say nothing about the access of anybody. *)
Theorem unread_accounts_withdraw_nothing : forall app basis,
  refuse_read app basis = Some Read_unavailable <-> basis = Accounts_unread.
Proof.
  intros app basis. split.
  - destruct basis as [who team original|stands|]; simpl; [| |reflexivity].
    + destruct (permit_writer_access who app team original); discriminate.
    + destruct app, stands; discriminate.
  - intros ->. reflexivity.
Qed.

Example an_unlinked_writers_read_is_withdrawn :
  refuse_read true (Direct_writer Outside true true) = Some Read_withdrawn.
Proof. reflexivity. Qed.

(** An observed message carries no workspace of its writer. Judged as a direct
    one, that writer is an outsider, so a Keeper called into a thread could
    post there and not read it. *)
Definition refuse_read_as_direct (current_app : bool) (basis : read_basis) : option read_refusal :=
  refuse_read current_app
    match basis with
    | Direct_writer who same_team original => Direct_writer who same_team original
    | Observed_message _ => Direct_writer Outside false true
    | Accounts_unread => Accounts_unread
    end.

Theorem bug_an_observed_message_judged_as_direct_never_reads :
  (forall app stands, refuse_read_as_direct app (Observed_message stands) = Some Read_withdrawn) /\
  refuse_read true (Observed_message true) = None.
Proof. split; reflexivity. Qed.

Theorem stopped_app_cannot_post : forall who what,
  permit_delivery who false what = false.
Proof. reflexivity. Qed.

Theorem answer_authority : forall who app,
  permit_delivery who app Ordinary_answer = true <-> who = Owner /\ app = true.
Proof. destruct who, app; simpl; intuition discriminate. Qed.

Theorem isolated_authority : forall who app grant,
  permit_delivery who app (Isolated_answer grant) = true <->
  who = Code_guest /\ app = true /\ grant = true.
Proof. destruct who, app, grant; simpl; intuition discriminate. Qed.

Theorem prompt_authority : forall who app op dm,
  permit_delivery who app (Approval_prompt op dm) = true <->
  who = Owner /\ app = true /\ op = true /\ dm = true.
Proof. destruct who, app, op, dm; simpl; intuition discriminate. Qed.

Theorem no_authority_after_revocation : forall app what,
  permit_delivery Outside app what = false.
Proof. destruct app, what; reflexivity. Qed.

(** A refusal only tells a caller how to obtain access. An acknowledgement
    of a decision instead requires the speaker to retain access when the
    work is issued. *)
Theorem decision_authority : forall who app op,
  permit_delivery who app (Approval_update op) = true <->
  who = Owner /\ app = true /\ op = true.
Proof. destruct who, app, op; simpl; intuition discriminate. Qed.

Theorem receipt_authority : forall who app,
  permit_delivery who app Question_receipt = true <-> who = Owner /\ app = true.
Proof. destruct who, app; simpl; intuition discriminate. Qed.

(** A failed multipart reply can be called unsent only if none of its
    requests is known or suspected to have reached the conversation. *)
Inductive failed_reply := Nothing_visible | Possibly_visible.
Definition failure_after (prior : effect_evidence) : failed_reply :=
  match prior with
  | No_evidence => Nothing_visible
  | Uncertain | Committed => Possibly_visible
  end.

Theorem nothing_visible_exact : forall prior current,
  failure_after (combine_effect prior current) = Nothing_visible <->
  prior = No_evidence /\ current = No_evidence.
Proof. destruct prior, current; simpl; intuition discriminate. Qed.

Theorem preserve_partial : forall prior current,
  failure_after prior = Possibly_visible ->
  failure_after (combine_effect prior current) = Possibly_visible.
Proof. destruct prior, current; simpl; intuition discriminate. Qed.

(** An append that lost its acknowledgement can leave either the old
    text or the attempted text visible. Prefixes belong to one response.
    Exact copies matter even across responses if cleanup cannot be confirmed. *)
Inductive preview_observation :=
| No_preview
| Accepted_preview (prefix exact : bool)
| Uncertain_preview (accepted_prefix attempted_prefix accepted_exact attempted_exact : bool).

Record preview_plan := {
  on_upload : effect_evidence;
  on_removal : effect_evidence;
  may_repeat : bool
}.

Definition plan_preview (selected : bool) (seen : preview_observation) : preview_plan :=
  let copy :=
    match seen with
    | No_preview => false
    | Accepted_preview _ exact => exact
    | Uncertain_preview _ _ old full => orb old full
    end in
  let evidence :=
    match seen with
    | No_preview => No_evidence
    | Accepted_preview prefix _ =>
      if andb selected prefix then Committed else No_evidence
    | Uncertain_preview written attempted _ _ =>
      if andb selected written then Committed
      else if orb copy (andb selected attempted) then Uncertain else No_evidence
    end in
  {| on_upload := evidence;
     on_removal := if copy then combine_effect evidence Uncertain else evidence;
     may_repeat := copy |}.

Theorem either_copy_prevents_repost : forall chosen written attempted old full,
  may_repeat (plan_preview chosen (Uncertain_preview written attempted old full)) = true
  <-> old = true \/ full = true.
Proof. intros chosen written attempted [] []; simpl; intuition discriminate. Qed.

Theorem only_selected_prefix_commits : forall chosen seen,
  on_upload (plan_preview chosen seen) = Committed <->
  chosen = true /\ match seen with
  | No_preview => False
  | Accepted_preview prefix _ | Uncertain_preview prefix _ _ _ => prefix = true
  end.
Proof. intros [] [|[] []|[] [] [] []]; simpl; intuition discriminate. Qed.

Theorem copy_visible_on_removal : forall chosen seen,
  may_repeat (plan_preview chosen seen) = true ->
  failure_after (on_removal (plan_preview chosen seen)) = Possibly_visible.
Proof. intros [] [|[] []|[] [] [] []]; simpl; intuition discriminate. Qed.

Theorem unrelated_preview_stays_separate : forall seen,
  may_repeat (plan_preview false seen) = false ->
  on_upload (plan_preview false seen) = No_evidence /\
  on_removal (plan_preview false seen) = No_evidence.
Proof. intros [|[] []|[] [] [] []]; simpl; intuition discriminate. Qed.

(** An interrupted final write has only three possible observations. A
    complete answer stays complete during optional feedback and cleanup.
    Deleting a draft can remove its prefix, never the effects of another
    write. [A] is the optional answer identity of text or a status. *)
Inductive pending_reply (A : Type) :=
| No_pending_reply
| Awaiting_reply (preview : effect_evidence)
| Confirmed_reply (answer : A).
Arguments No_pending_reply {A}.
Arguments Awaiting_reply {A} _.
Arguments Confirmed_reply {A} _.

Definition await_reply {A} preview (pending : pending_reply A) :=
  match pending with
  | No_pending_reply | Awaiting_reply _ => Awaiting_reply preview
  | Confirmed_reply _ => pending
  end.

Definition confirm_reply {A} (answer : A) (pending : pending_reply A) :=
  match pending with
  | Awaiting_reply _ => Confirmed_reply answer
  | No_pending_reply | Confirmed_reply _ => pending
  end.

(** A stream can acknowledge prose before the stop carrying its charts
    or table rows. Those blocks replace part of the source. Feedback and
    supplementary attachments do not. A block failure prevents later
    pages only when the current page needs those blocks. *)
Inductive head_remainder := Pending_blocks | Pending_pages | Head_complete.

Definition after_prose (has_prose has_visuals has_pages : bool) : head_remainder :=
  match has_prose, has_visuals, has_pages with
  | false, _, _ | true, true, _ => Pending_blocks
  | true, false, true => Pending_pages
  | true, false, false => Head_complete
  end.

Theorem head_complete_exact : forall prose visuals pages,
  after_prose prose visuals pages = Head_complete <->
    prose = true /\ visuals = false /\ pages = false.
Proof. destruct prose, visuals, pages; simpl; intuition discriminate. Qed.

Theorem pending_blocks_exact : forall prose visuals pages,
  after_prose prose visuals pages = Pending_blocks <->
    prose = false \/ visuals = true.
Proof. destruct prose, visuals, pages; simpl; intuition discriminate. Qed.

Definition retract_preview {A} (pending : pending_reply A) :=
  match pending with
  | Awaiting_reply _ => Awaiting_reply No_evidence
  | No_pending_reply | Confirmed_reply _ => pending
  end.

Inductive interruption (A : Type) :=
| Silent | Completed (answer : A) | Incomplete (reason : failed_reply).
Arguments Silent {A}.
Arguments Completed {A} _.
Arguments Incomplete {A} _.

Definition interrupt_reply {A} prior (pending : pending_reply A) :=
  match pending with
  | No_pending_reply => Silent
  | Confirmed_reply answer => Completed answer
  | Awaiting_reply part => Incomplete (failure_after (combine_effect prior part))
  end.

Theorem silent_exact {A} prior (pending : pending_reply A) :
  interrupt_reply prior pending = Silent <-> pending = No_pending_reply.
Proof. destruct pending; simpl; intuition discriminate. Qed.

Theorem completed_exact {A} prior answer (pending : pending_reply A) :
  interrupt_reply prior pending = Completed answer <-> pending = Confirmed_reply answer.
Proof. destruct pending; simpl; intuition congruence. Qed.

Theorem interrupted_unsent_exact {A} prior (pending : pending_reply A) :
  interrupt_reply prior pending = Incomplete Nothing_visible <->
  prior = No_evidence /\ pending = Awaiting_reply No_evidence.
Proof. destruct pending as [|[]|], prior; simpl; intuition discriminate. Qed.

Theorem confirmation_survives_cleanup {A} (answer other : A) prior preview :
  interrupt_reply prior
    (confirm_reply other (await_reply preview (retract_preview (Confirmed_reply answer))))
  = Completed answer.
Proof. reflexivity. Qed.

Theorem deletion_preserves_other_effects {A} prior preview :
  @interrupt_reply A prior (retract_preview (Awaiting_reply preview)) =
    Incomplete (failure_after prior).
Proof. destruct prior; reflexivity. Qed.

Theorem confirmation_requires_pending {A} (answer : A) prior :
  interrupt_reply prior (confirm_reply answer No_pending_reply) = Silent /\
  forall preview, interrupt_reply prior (confirm_reply answer (Awaiting_reply preview)) =
    Completed answer.
Proof. split; [reflexivity|intros; reflexivity]. Qed.

(** A checkpoint and an approval wait close the run that produced the files.
    The run that continues will not announce them again, so they leave with
    this one. A restart discards the run's payload. A request that goes to the
    Keeper's next turn has nothing to send: that turn answers. *)
Inductive turn_outcome :=
  | Visible_reply | Continuation_checkpoint | Input_restart
  | Terminal_effect_settled | Awaiting_gate_approval | Handed_to_next_turn
  | No_visible_reply.
Inductive media_disposition := Include_media | Omit_media.

(** [text] has already passed the producer's nonblank check. A visible answer
    keeps it as the answer. A turn that stops for an approval keeps it as what
    the Keeper said while it waits, which is not the answer yet. An empty
    answer may still carry a file. *)
Inductive reply_body (A : Type) :=
  | Answer_text (value : A) | Waiting_text (value : A)
  | Show_checkpoint | Show_approval | No_body.
Arguments Answer_text {A} _.
Arguments Waiting_text {A} _.
Arguments Show_checkpoint {A}.
Arguments Show_approval {A}.
Arguments No_body {A}.

Definition reply_plan {A : Type} (outcome : turn_outcome) (text : option A)
  : reply_body A * media_disposition :=
  match outcome with
  | Visible_reply =>
      (match text with Some value => Answer_text value | None => No_body end,
       Include_media)
  | No_visible_reply => (No_body, Include_media)
  | Continuation_checkpoint => (Show_checkpoint, Include_media)
  | Awaiting_gate_approval =>
      (match text with Some value => Waiting_text value | None => Show_approval end,
       Include_media)
  | Input_restart | Terminal_effect_settled | Handed_to_next_turn => (No_body, Omit_media)
  end.

(** Restarting an attempt retires its attachments but does not revoke a
    decision that has already been settled. Never create one on restart. *)
Definition retire_settlement {A : Type} (settled : option (A * media_disposition))
  : option (A * media_disposition) :=
  match settled with
  | Some (body, _) => Some (body, Omit_media)
  | None => None
  end.

Theorem answer_text_exact : forall A outcome (text : option A) value,
  fst (reply_plan outcome text) = Answer_text value <->
  outcome = Visible_reply /\ text = Some value.
Proof. intros A [] [] value; simpl; intuition congruence. Qed.

Theorem checkpoint_exact : forall A outcome (text : option A),
  fst (reply_plan outcome text) = Show_checkpoint <-> outcome = Continuation_checkpoint.
Proof. intros A [] []; simpl; intuition discriminate. Qed.

(** What the Keeper said before it stopped is never replaced by a status. *)
Theorem waiting_text_exact : forall A outcome (text : option A) value,
  fst (reply_plan outcome text) = Waiting_text value <->
  outcome = Awaiting_gate_approval /\ text = Some value.
Proof. intros A [] [] value; simpl; intuition congruence. Qed.

Theorem approval_exact : forall A outcome (text : option A),
  fst (reply_plan outcome text) = Show_approval <->
  outcome = Awaiting_gate_approval /\ text = None.
Proof. intros A [] []; simpl; intuition discriminate. Qed.

Theorem silent_without_media_exact : forall A outcome (text : option A),
  reply_plan outcome text = (No_body, Omit_media) <->
  outcome = Input_restart \/ outcome = Terminal_effect_settled \/
  outcome = Handed_to_next_turn.
Proof. intros A [] []; simpl; intuition discriminate. Qed.

Theorem retry_keeps_decision : forall A (settled : option (A * media_disposition)),
  option_map fst (retire_settlement settled) = option_map fst settled.
Proof. intros A [[body media]|]; reflexivity. Qed.

Theorem retry_drops_media : forall A (settled : option (A * media_disposition)) body media,
  retire_settlement settled = Some (body,media) -> media = Omit_media.
Proof. intros A [[a m]|] body media H; inversion H; reflexivity. Qed.

Theorem repeated_retry_stable : forall A (settled : option (A * media_disposition)),
  retire_settlement (retire_settlement settled) = retire_settlement settled.
Proof. intros A [[body media]|]; reflexivity. Qed.

Theorem media_only_at_settlement : forall A outcome (text : option A),
  snd (reply_plan outcome text) = Include_media <->
  outcome = Visible_reply \/ outcome = No_visible_reply \/
  outcome = Continuation_checkpoint \/ outcome = Awaiting_gate_approval.
Proof. intros A [] []; simpl; intuition discriminate. Qed.

(** Accumulate only the parts required for a particular receipt. A failed
    attachment is required when it holds part of the answer, or the whole
    reply is media. An optional figure has its own transport diagnosis.
    No_receipt describes a silent turn. It is never a failed send. *)
Inductive reply_receipt :=
  | No_receipt | Reply_complete | Reply_failed (failure : failed_reply).

Definition record_part (prior : reply_receipt) (part : effect_evidence) : reply_receipt :=
  match prior, part with
  | No_receipt, Committed | Reply_complete, Committed => Reply_complete
  | No_receipt, No_evidence | Reply_failed Nothing_visible, No_evidence =>
    Reply_failed Nothing_visible
  | _, _ => Reply_failed Possibly_visible
  end.

Definition receipt_of (parts : list effect_evidence) :=
  fold_left record_part parts No_receipt.

Theorem part_order_irrelevant : forall prior first second,
  record_part (record_part prior first) second =
  record_part (record_part prior second) first.
Proof. intros [| |[]] [] []; reflexivity. Qed.

Theorem partial_cannot_be_erased : forall parts,
  fold_left record_part parts (Reply_failed Possibly_visible) =
  Reply_failed Possibly_visible.
Proof. induction parts as [|[] rest IH]; simpl; auto. Qed.

Theorem no_receipt_without_silence : forall parts,
  receipt_of parts = No_receipt <-> parts = [].
Proof.
  intros parts. unfold receipt_of.
  induction parts as [|part rest IH] using rev_ind.
  - split; reflexivity.
  - rewrite fold_left_app. simpl. split.
    + destruct (fold_left record_part rest No_receipt) as [| |[]], part; discriminate.
    + intros empty. apply app_eq_nil in empty as [_ wrong]. discriminate.
Qed.

(** A complete delivery and a definite refusal require a uniform sequence
    of results. Unlike either case, uncertainty survives mixed evidence. *)
Theorem uniform_receipt : forall expected parts,
  expected <> Uncertain ->
  (receipt_of parts = No_receipt \/
   receipt_of parts = record_part No_receipt expected) <->
  Forall (fun part => part = expected) parts.
Proof.
  intros expected parts known.
  induction parts as [|part rest IH] using rev_ind.
  - split; [intros; constructor | intros; left; reflexivity].
  - replace (receipt_of (rest ++ [part])) with (record_part (receipt_of rest) part)
      by (unfold receipt_of; rewrite fold_left_app; reflexivity).
    rewrite Forall_app, Forall_cons_iff, <- IH.
    assert (base : Forall (fun part => part = expected) []) by constructor.
    destruct expected, (receipt_of rest) as [| |[]], part; simpl; intuition discriminate.
Qed.

Theorem complete_exact : forall parts,
  receipt_of parts = Reply_complete <->
  parts <> [] /\ Forall (fun part => part = Committed) parts.
Proof.
  intros parts. rewrite <- (uniform_receipt Committed) by discriminate.
  pose proof (no_receipt_without_silence parts).
  destruct (receipt_of parts) as [| |[]]; simpl; intuition discriminate.
Qed.

(** A supplemental post can follow a complete body. A file-only answer
    has no body to wait for. A count of missing files was never part of
    a reviewed answer, so it cannot follow one. *)
Definition body_complete (r : reply_receipt) : bool :=
  match r with Reply_complete => true | No_receipt | Reply_failed _ => false end.

Definition may_follow_body (files_only complete : bool) := orb files_only complete.

Definition may_report_missing (reviewed files_only complete : bool) :=
  andb (negb reviewed) (may_follow_body files_only complete).

Theorem report_missing_exact reviewed files_only complete :
  may_report_missing reviewed files_only complete = true <->
    reviewed = false /\ (files_only = true \/ complete = true).
Proof. destruct reviewed, files_only, complete; simpl; intuition discriminate. Qed.

Theorem reviewed_reply_excludes_missing_notice files_only complete :
  may_report_missing true files_only complete = false.
Proof. reflexivity. Qed.

Theorem missing_notice_after_text parts :
  may_report_missing false false (body_complete (receipt_of parts)) = true <->
  parts <> [] /\ Forall (fun part => part = Committed) parts.
Proof.
  rewrite <- complete_exact. destruct (receipt_of parts); simpl; intuition discriminate.
Qed.

Theorem refusal_exact : forall parts,
  receipt_of parts = Reply_failed Nothing_visible <->
  parts <> [] /\ Forall (fun part => part = No_evidence) parts.
Proof.
  intros parts. rewrite <- (uniform_receipt No_evidence) by discriminate.
  pose proof (no_receipt_without_silence parts).
  destruct (receipt_of parts) as [| |[]]; simpl; intuition discriminate.
Qed.

(** Discord Components V2. A presentation may contain links or client-side
    disclosures. Only a question issued by the host has a response path.
    The decoder distinguishes a link from a callback before admission. *)
Inductive component_slot :=
| At_root | In_container | In_fold | In_section | As_accessory | In_row | In_menu.
Inductive component_kind :=
| Action_row | Section_layout | Text_display | Thumbnail | Media_gallery | File_display
| Separator | Container | Collapsible | Overflow | Link_button | Link_item
| Callback | Unsupported.

Definition can_place (slot : component_slot) (node : component_kind) : bool :=
  match node with
  | Callback | Unsupported => false
  | Action_row | Section_layout | Media_gallery | File_display | Separator =>
    match slot with At_root | In_container | In_fold => true | _ => false end
  | Text_display =>
    match slot with At_root | In_container | In_fold | In_section => true | _ => false end
  | Container => match slot with At_root => true | _ => false end
  | Collapsible => match slot with At_root | In_container => true | _ => false end
  | Thumbnail => match slot with As_accessory => true | _ => false end
  | Link_button | Overflow =>
    match slot with As_accessory | In_row => true | _ => false end
  | Link_item => match slot with In_menu => true | _ => false end
  end.

Theorem presentation_without_callbacks slot :
  can_place slot Callback = false /\ can_place slot Unsupported = false.
Proof. split; reflexivity. Qed.

Theorem links_in_controls slot :
  (can_place slot Link_button = true <-> slot = As_accessory \/ slot = In_row) /\
  (can_place slot Link_item = true <-> slot = In_menu).
Proof. destruct slot; simpl; intuition discriminate. Qed.

Theorem top_level_groups slot :
  (can_place slot Container = true <-> slot = At_root) /\
  (can_place slot Collapsible = true <-> slot = At_root \/ slot = In_container).
Proof. destruct slot; simpl; intuition discriminate. Qed.

Theorem section_shape node :
  (can_place In_section node = true <-> node = Text_display) /\
  (can_place As_accessory node = true <->
     node = Thumbnail \/ node = Link_button \/ node = Overflow).
Proof. destruct node; simpl; intuition discriminate. Qed.

(** Child slots strictly decrease in rank. No accepted path can cycle,
    including through containers, menus or disclosure items. *)
Definition parent_for (slot : component_slot) : option component_kind :=
  match slot with
  | At_root => None
  | In_container => Some Container | In_fold => Some Collapsible
  | In_section | As_accessory => Some Section_layout
  | In_row => Some Action_row | In_menu => Some Overflow
  end.

Definition slot_rank (slot : component_slot) : nat :=
  match slot with
  | At_root => 4 | In_container => 3 | In_fold => 2
  | In_section | As_accessory | In_row => 1 | In_menu => 0
  end.

Theorem decreasing_layout_rank slot child parent :
  parent_for child = Some parent -> can_place slot parent = true ->
  slot_rank child < slot_rank slot.
Proof.
  destruct child; simpl; intros E; try discriminate; inversion E; subst;
    destruct slot; simpl; try discriminate; intros _; repeat constructor.
Qed.

(** Generated reply files may span several Discord messages. The encoder
    checks the full wire cost. A file that cannot fit by itself has a
    distinct refusal, so nothing in the admitted sequence disappears. *)
Section UploadGroups.
  Context {F E : Type}.
  Variable check : F -> list F -> option E.

  Inductive upload_group :=
    | Upload_batch (first : F) (rest : list F)
    | Upload_refused (file : F) (reason : E).

  Definition start_upload file :=
    match check file [] with
    | None => Upload_batch file []
    | Some reason => Upload_refused file reason
    end.

  (** The current group is at the head. Only that group's bounded list
      is copied. The result is reversed exactly once. *)
  Definition add_upload groups file :=
    match groups with
    | Upload_batch first rest :: earlier =>
      let next := rest ++ [file] in
      match check first next with
      | None => Upload_batch first next :: earlier
      | Some _ => start_upload file :: groups
      end
    | _ => start_upload file :: groups
    end.

  Definition group_uploads (files : list F) :=
    rev_append (fold_left add_upload files []) [].

  Definition upload_members group :=
    match group with
    | Upload_batch first rest => first :: rest
    | Upload_refused file _ => [file]
    end.

  Definition upload_order groups := flat_map upload_members (rev groups).
  Lemma start_upload_keeps_file file : upload_members (start_upload file) = [file].
  Proof. unfold start_upload. destruct (check file []); reflexivity. Qed.

  Lemma add_upload_at_end groups file :
    upload_order (add_upload groups file) = upload_order groups ++ [file].
  Proof.
    unfold upload_order. destruct groups as [|[first rest|item reason] earlier].
    - cbn [add_upload rev app flat_map]. rewrite start_upload_keeps_file. reflexivity.
    - cbn [add_upload]. destruct (check first (rest ++ [file])).
      + cbn [rev]. rewrite flat_map_app. cbn [flat_map].
        now rewrite start_upload_keeps_file, app_nil_r.
      + cbn [rev]. rewrite !flat_map_app. cbn [flat_map upload_members].
        rewrite !app_nil_r, <- app_assoc. reflexivity.
    - cbn [add_upload]. cbn [rev]. rewrite flat_map_app. cbn [flat_map].
      now rewrite start_upload_keeps_file, app_nil_r.
  Qed.

  Lemma append_uploads files :
    forall groups, upload_order (fold_left add_upload files groups) = upload_order groups ++ files.
  Proof.
    induction files as [|file rest IH]; intros groups; cbn [fold_left].
    - now rewrite app_nil_r.
    - rewrite IH, add_upload_at_end, <- app_assoc. reflexivity.
  Qed.

  Theorem upload_order_exact files :
    flat_map upload_members (group_uploads files) = files.
  Proof.
    unfold group_uploads. rewrite rev_append_rev, app_nil_r.
    exact (append_uploads files []).
  Qed.

  Definition checked_upload group :=
    match group with
    | Upload_batch first rest => check first rest = None
    | Upload_refused file reason => check file [] = Some reason
    end.

  Lemma start_checked file : checked_upload (start_upload file).
  Proof. unfold start_upload. destruct (check file []) eqn:Echeck; exact Echeck. Qed.

  Lemma add_checked groups file :
    Forall checked_upload groups -> Forall checked_upload (add_upload groups file).
  Proof.
    intros H. destruct groups as [|[first rest|item reason] earlier]; cbn [add_upload].
    - constructor; [ apply start_checked | assumption ].
    - destruct (check first (rest ++ [file])) eqn:Hnext.
      + constructor; [ apply start_checked | assumption ].
      + constructor; [ exact Hnext | inversion H; assumption ].
    - constructor; [ apply start_checked | assumption ].
  Qed.

  Lemma append_checked files :
    forall groups, Forall checked_upload groups ->
      Forall checked_upload (fold_left add_upload files groups).
  Proof.
    induction files as [|file rest IH]; intros groups H; cbn [fold_left].
    - assumption.
    - apply IH. now apply add_checked.
  Qed.

  Theorem upload_decisions_exact files : Forall checked_upload (group_uploads files).
  Proof.
    unfold group_uploads. rewrite rev_append_rev, app_nil_r.
    apply Forall_rev, append_checked. constructor.
  Qed.
End UploadGroups.

(** Uploads that carry the answer (including table overflow) participate in
    its receipt. A supplementary image has its own receipt. Only a confirmed
    publication may carry a provider reference. *)
Inductive upload_status (R : Type) :=
  | Unshared
  | Share_unknown
  | Shared (reference : R).

Arguments Unshared {R}.
Arguments Share_unknown {R}.
Arguments Shared {R} _.

Section UploadReceipts.
  Context {R : Type}.

  Definition upload_effect (report : upload_status R) :=
    match report with
    | Unshared => No_evidence
    | Share_unknown => Uncertain
    | Shared _ => Committed
    end.

  Definition interrupted_upload (in_flight : bool) : upload_status R :=
    if in_flight then Share_unknown else Unshared.

  Definition record_upload (required : bool) prior (report : upload_status R) :=
    if required then record_part prior (upload_effect report) else prior.

  (** Slack can share files before the answer. If a later write fails,
      replaying the conversation could duplicate even a supplementary file. *)
  Definition record_upload_visibility prior (report : upload_status R) :=
    combine_effect prior (upload_effect report).

  (** Discord can replace a rejected upload with the approved rows.
      An acknowledged or ambiguous upload must never be repeated as text. *)
  Definition restore_table (withdrawn : bool) (report : upload_status R) : bool :=
    match report with
    | Unshared => negb withdrawn
    | Share_unknown | Shared _ => false
    end.

  Theorem restore_table_exact withdrawn (report : upload_status R) :
    restore_table withdrawn report = true <->
    withdrawn = false /\ report = Unshared.
  Proof. destruct report, withdrawn; simpl; intuition discriminate. Qed.

  Theorem unconfirmed_table_after_summary reviewed withdrawn :
    let table : upload_status R := Share_unknown in
    record_upload true Reply_complete table = Reply_failed Possibly_visible /\
    restore_table withdrawn table = false /\
    may_report_missing reviewed false (body_complete Reply_complete) = negb reviewed.
  Proof. destruct reviewed; repeat split; reflexivity. Qed.

  Theorem upload_reference_exact (report : upload_status R) :
    upload_effect report = Committed <-> exists id, report = Shared id.
  Proof.
    destruct report as [| |id]; split; try discriminate;
      try (intros [? H]; discriminate); auto. intros _. now exists id.
  Qed.

  Theorem interrupted_never_confirms pending :
    upload_effect (interrupted_upload pending) <> Committed.
  Proof. destruct pending; discriminate. Qed.

  Theorem interrupt_in_flight prior :
    record_upload true prior (interrupted_upload true) = Reply_failed Possibly_visible.
  Proof. destruct prior as [| |[]]; reflexivity. Qed.

  Theorem interrupt_between_requests prior :
    record_upload true prior (interrupted_upload false) = Reply_failed Nothing_visible <->
    prior = No_receipt \/ prior = Reply_failed Nothing_visible.
  Proof. destruct prior as [| |[]]; simpl; intuition discriminate. Qed.

  Theorem supplementary_preserves_answer prior report :
    record_upload false prior report = prior.
  Proof. reflexivity. Qed.

  Theorem nothing_visible_after_upload_exact prior report later :
    failure_after (combine_effect (record_upload_visibility prior report) later)
      = Nothing_visible <->
    prior = No_evidence /\ report = Unshared /\ later = No_evidence.
  Proof.
    rewrite nothing_visible_exact.
    destruct prior, report; simpl; intuition discriminate.
  Qed.

  Theorem supplementary_before_refusal (report : upload_status R) :
    report <> Unshared ->
    record_part (record_upload false No_receipt report) No_evidence =
      Reply_failed Nothing_visible /\
    failure_after (combine_effect (record_upload_visibility No_evidence report) No_evidence) =
      Possibly_visible.
  Proof. destruct report; simpl; intuition discriminate. Qed.

  Definition take_report (prior : reply_receipt) (entry : bool * upload_status R) :=
    record_upload (fst entry) prior (snd entry).

  Fixpoint required_parts (reports : list (bool * upload_status R)) :=
    match reports with
    | [] => []
    | (true, report) :: rest => upload_effect report :: required_parts rest
    | (false, _) :: rest => required_parts rest
    end.

  Lemma account_required reports : forall prior,
    fold_left take_report reports prior = fold_left record_part (required_parts reports) prior.
  Proof.
    induction reports as [|[[] report] rest IH]; intros prior; simpl;
      [reflexivity | apply IH | apply IH].
  Qed.

  Theorem complete_uploads_exact reports :
    fold_left take_report reports No_receipt = Reply_complete <->
      required_parts reports <> [] /\
      Forall (fun part => part = Committed) (required_parts reports).
  Proof. rewrite account_required. apply complete_exact. Qed.

  Theorem unshared_uploads_exact reports :
    fold_left take_report reports No_receipt = Reply_failed Nothing_visible <->
      required_parts reports <> [] /\
      Forall (fun part => part = No_evidence) (required_parts reports).
  Proof. rewrite account_required. apply refusal_exact. Qed.
End UploadReceipts.

(** Only a turn's own activity may change Slack session status. A confirmed
    close retires all turns already attached to the thread. They still have
    to stop their streams, but must preserve the last acknowledged status
    (the close, or a status from a later turn). *)
Inductive session_status :=
| Session_processing | Session_active | Session_suspended | Session_closed.

Definition session_activity (preserve previous : option session_status)
    (requested : session_status) : option session_status :=
  match preserve, previous, requested with
  | Some _, _, _
  | None, Some Session_processing, Session_processing
  | None, Some Session_active, Session_active
  | None, Some Session_suspended, Session_suspended
  | None, Some Session_closed, Session_closed => None
  | None, _, _ => Some requested
  end.

Definition session_stop (preserve : option session_status) (requested : session_status) :=
  match preserve with
  | Some latest => latest
  | None => requested
  end.

Theorem retired_turn_preserves_status latest previous requested :
  session_activity (Some latest) previous requested = None /\
  session_stop (Some latest) requested = latest.
Proof. split; reflexivity. Qed.

Theorem session_activity_exact preserve previous requested sent :
  session_activity preserve previous requested = Some sent <->
  preserve = None /\ previous <> Some requested /\ sent = requested.
Proof.
  destruct preserve as [held|].
  - simpl; intuition congruence.
  - destruct previous as [prior|], requested, sent;
      try destruct prior; simpl; intuition congruence.
Qed.

Theorem open_session_stop requested : session_stop None requested = requested.
Proof. reflexivity. Qed.

(** The registered owner can let their Keeper read a post that calls them.
    A cable names the channels. The post becomes something the Keeper has
    seen. Its writer gets no turn and no standing from it. *)
Inductive channel_choice (C : Type) := Every_channel | These_channels (chosen : list C).
Arguments Every_channel {C}.
Arguments These_channels {C} _.

Record channel_post (C A : Type) := {
  post_channel : C;
  post_in_channel : bool;
  post_by_person : bool;
  post_writer : A;
  post_calls : list A;
  post_calls_keeper : bool }.
Arguments post_channel {C A} _.
Arguments post_in_channel {C A} _.
Arguments post_by_person {C A} _.
Arguments post_writer {C A} _.
Arguments post_calls {C A} _.
Arguments post_calls_keeper {C A} _.

Inductive owner_call := Owner_call_dropped | Owner_call_observed.

Definition channel_chosen {C} (same : C -> C -> bool)
    (choice : channel_choice C) (channel : C) : bool :=
  match choice with
  | Every_channel => true
  | These_channels chosen => existsb (same channel) chosen
  end.

Definition calls_owner {C A} (same : A -> A -> bool) (owner : A)
    (post : channel_post C A) : bool :=
  post_in_channel post && post_by_person post && negb (post_calls_keeper post)
  && negb (same owner (post_writer post)) && existsb (same owner) (post_calls post).

Definition owner_call_for {C A} (same_channel : C -> C -> bool)
    (same_account : A -> A -> bool) (cable : option (channel_choice C))
    (owner : A) (post : channel_post C A) : owner_call :=
  match cable with
  | None => Owner_call_dropped
  | Some choice =>
      if (calls_owner same_account owner post
          && channel_chosen same_channel choice (post_channel post))%bool
      then Owner_call_observed
      else Owner_call_dropped
  end.

Theorem no_cable_drops_owner_calls {C A} same_channel same_account owner
    (post : channel_post C A) :
  owner_call_for same_channel same_account None owner post = Owner_call_dropped.
Proof. reflexivity. Qed.

Theorem channel_chosen_exact {C} (same : C -> C -> bool)
    (reads : forall x y, same x y = true <-> x = y) choice channel :
  channel_chosen same choice channel = true <->
  choice = Every_channel \/
  exists chosen, choice = These_channels chosen /\ In channel chosen.
Proof.
  destruct choice as [|chosen]; simpl.
  - intuition.
  - rewrite existsb_exists. split.
    + intros [seen [H E]]. apply reads in E. subst. eauto.
    + intros [H | [other [E H]]]; [discriminate|].
      injection E as <-. exists channel. split; [exact H|]. apply reads. reflexivity.
Qed.

Theorem owner_call_exact {C A} same_channel same_account
    (channels : forall x y : C, same_channel x y = true <-> x = y)
    (accounts : forall x y : A, same_account x y = true <-> x = y)
    cable owner (post : channel_post C A) :
  owner_call_for same_channel same_account cable owner post = Owner_call_observed <->
  post_in_channel post = true /\ post_by_person post = true /\
  post_calls_keeper post = false /\ post_writer post <> owner /\
  In owner (post_calls post) /\
  exists choice, cable = Some choice /\
    (choice = Every_channel \/
     exists chosen, choice = These_channels chosen /\ In (post_channel post) chosen).
Proof.
  assert (called : existsb (same_account owner) (post_calls post) = true <->
                   In owner (post_calls post)).
  { rewrite existsb_exists. split.
    - intros [x [H E]]. apply accounts in E. subst. exact H.
    - intros H. exists owner. split; [exact H|]. apply accounts. reflexivity. }
  assert (own : same_account owner (post_writer post) = false <-> post_writer post <> owner).
  { split.
    - intros E H. rewrite (proj2 (accounts _ _) (eq_sym H)) in E. discriminate.
    - intros H. destruct (same_account owner (post_writer post)) eqn:E; [|reflexivity].
      apply accounts in E. congruence. }
  destruct cable as [choice|]; simpl.
  - destruct (calls_owner same_account owner post
              && channel_chosen same_channel choice (post_channel post))%bool eqn:E.
    + split; [intros _|reflexivity].
      unfold calls_owner in E. rewrite !Bool.andb_true_iff, !Bool.negb_true_iff in E.
      destruct E as [[[[[I P] K] O] M] S].
      apply own in O. apply called in M.
      apply (channel_chosen_exact same_channel channels) in S. eauto 9.
    + split; [discriminate|]. intros [I [P [K [O [M [other [H S]]]]]]].
      injection H as <-. apply own in O. apply called in M.
      apply (channel_chosen_exact same_channel channels) in S.
      unfold calls_owner in E. rewrite I, P, K, O, M, S in E. discriminate.
  - split; [discriminate|]. intros [_ [_ [_ [_ [_ [choice [H _]]]]]]]. discriminate.
Qed.
