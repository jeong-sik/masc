(** Whether a direct Keeper turn that came from a chat runs, and as whom.

    A direct turn with no dashboard person names at most the chat account
    that wrote its message. The gateway judged that account when the message
    arrived, only to decide whether to queue it and which notice to send.
    When the turn starts, the same account is judged again against the link
    log and the guest grants as they are then. A link or a grant taken back
    while the message waited stops the turn. Renewing an invitation does
    not revive queued work. The gateway and turn host compare the saved
    reference with the current admission before constructing [writer].

    [StoredMessage.guest_recheck_exact] in [proofs/connector/Composition.v]
    gives the conditions for a stored invitation to reach this judgment.

    The OCaml side reads [writer] from [Slack_sender_access.decision] and the
    turn's continuation, and maps the verdict to the turn owner. Both maps are
    exhaustive matches. Each Keeper kind has its own judgment, so a verdict
    names only what that kind can do: a person Keeper runs as the person the
    link log allows, and an operator Keeper runs as itself. The person still
    reaches the account judgment of the turn as before. Whether the Runtime
    a guest borrows is the owner's own is judged there too, at every account
    request of the turn, and not here. *)

(** The message's writer, as the access judgment reads it when the turn
    starts. [P] is a person of the account log.

    - [Allowed p]: the linked person [p], who may run this Keeper.
    - [Guest]: an account still holding its original code grant.
    - [Refused]: not linked, linked but not allowed, or a guest whose grant
      no longer covers the message.
    - [Zone_unreadable]: the account zone could not be read, so nobody knows
      whether the writer is allowed or a guest.
    - [Links_off]: an explicitly injected test operator.
    - [No_environment]: the process has no access zone, before publication
      or as a host tool.
    - [Not_slack]: the turn has no chat continuation, or one that is not a
      chat this judgment reads. *)
Inductive writer (P : Type) :=
  | Allowed (p : P)
  | Guest
  | Refused
  | Zone_unreadable
  | Links_off
  | No_environment
  | Not_slack.

Arguments Allowed {P} p.
Arguments Guest {P}.
Arguments Refused {P}.
Arguments Zone_unreadable {P}.
Arguments Links_off {P}.
Arguments No_environment {P}.
Arguments Not_slack {P}.

Inductive reason :=
  | Invocation_not_allowed
  | Authorization_uncertain.

(** [Run r] runs an ordinary turn as [r]: a person for a person Keeper, and
    nothing more than the Keeper itself for an operator Keeper. *)
Inductive verdict (R : Type) :=
  | Run (r : R)
  | Run_guest_turn
  | Refuse (why : reason).

Arguments Run {R} r.
Arguments Run_guest_turn {R}.
Arguments Refuse {R} why.

Definition judge_person {P : Type} (w : writer P) : verdict P :=
  match w with
  | Allowed p => Run p
  | Guest => Run_guest_turn
  | Refused => Refuse Invocation_not_allowed
  | Zone_unreadable => Refuse Authorization_uncertain
  | Links_off => Refuse Invocation_not_allowed
  | No_environment => Refuse Authorization_uncertain
  | Not_slack => Refuse Invocation_not_allowed
  end.

Definition judge_operator {P : Type} (w : writer P) : verdict unit :=
  match w with
  | Allowed _ => Run tt
  | Guest => Run_guest_turn
  | Refused => Refuse Invocation_not_allowed
  | Zone_unreadable => Refuse Authorization_uncertain
  | Links_off => Run tt
  | No_environment => Refuse Authorization_uncertain
  | Not_slack => Run tt
  end.

(** * The tables this judgment replaces *)

(** A person Keeper's chat turn before guests entered the queue
    ([person_of_slack_route] in [lib/keeper/keeper_agent_run.ml]). A guest
    was answered outside the Keeper's turns, so a guest's queued message ran
    for nobody. *)
Definition person_keeper_before {P : Type} (w : writer P) : verdict P :=
  match w with
  | Allowed p => Run p
  | Guest => Refuse Invocation_not_allowed
  | Refused => Refuse Invocation_not_allowed
  | Zone_unreadable => Refuse Authorization_uncertain
  | Links_off => Refuse Invocation_not_allowed
  | No_environment => Refuse Authorization_uncertain
  | Not_slack => Refuse Invocation_not_allowed
  end.

(** An operator Keeper's direct turn without a dashboard person ran without
    reading its writer. *)
Definition operator_keeper_before {P : Type} (w : writer P) : verdict unit :=
  match w with
  | Allowed _ => Run tt
  | Guest => Run tt
  | Refused => Run tt
  | Zone_unreadable => Run tt
  | Links_off => Run tt
  | No_environment => Run tt
  | Not_slack => Run tt
  end.

(** * What holds *)

(** A writer the judgment refuses, or whom the zone cannot place, never
    opens a turn of either kind. A link or a grant taken back while the
    message waited refuses that saved writer. *)
Theorem a_refused_or_unplaced_writer_never_runs :
  forall P : Type,
    judge_person (@Refused P) = Refuse Invocation_not_allowed
    /\ judge_person (@Zone_unreadable P) = Refuse Authorization_uncertain
    /\ judge_operator (@Refused P) = Refuse Invocation_not_allowed
    /\ judge_operator (@Zone_unreadable P) = Refuse Authorization_uncertain.
Proof.
  intros P; repeat split.
Qed.

(** Only a guest runs a guest turn, and a guest runs nothing else. *)
Theorem a_guest_turn_is_only_for_a_guest :
  forall (P : Type) (w : writer P),
    (judge_person w = Run_guest_turn <-> w = Guest)
    /\ (judge_operator w = Run_guest_turn <-> w = Guest).
Proof.
  intros P w; destruct w; simpl; split; split; intro H;
    solve [ reflexivity | discriminate H ].
Qed.

(** A person Keeper runs an ordinary turn only as the person the link log
    allows. A guest, a refused writer and a message from outside the chat
    never run as anyone. That the allowed person is the owner is not proved
    here: the access judgment allows only the owner within one zone read, and
    the turn's account judgment compares the person with the owner again. *)
Theorem a_person_keeper_runs_only_as_the_allowed_person :
  forall (P : Type) (w : writer P) (p : P),
    judge_person w = Run p <-> w = Allowed p.
Proof.
  intros P w p; destruct w; simpl; split; intro H;
    solve [ discriminate H | injection H as H; subst; reflexivity ].
Qed.

(** For a person Keeper the guest is the only change. *)
Theorem a_person_keeper_changes_only_for_a_guest :
  forall (P : Type) (w : writer P),
    judge_person w <> person_keeper_before w <-> w = Guest.
Proof.
  intros P w; destruct w; simpl; split; intro H;
    solve [ reflexivity | discriminate | exfalso; apply H; reflexivity ].
Qed.

(** An operator Keeper now reads its writer. It changes only for a guest,
    who gets a guest turn, and for a writer it refuses or cannot place. A
    writer it allows, a test operator, and a turn from outside the chat
    run as before. Missing access state refuses a Slack writer. *)
Theorem an_operator_keeper_changes_only_for_a_guest_or_a_refused_or_unplaced_writer :
  forall (P : Type) (w : writer P),
    judge_operator w <> operator_keeper_before w
    <-> w = Guest \/ w = Refused \/ w = Zone_unreadable \/ w = No_environment.
Proof.
  intros P w; destruct w; simpl; split; intro H;
    solve [ discriminate | auto | exfalso; apply H; reflexivity
          | destruct H as [H | [H | [H | H]]]; discriminate H ].
Qed.

(** A refusal says the authorization is uncertain only when the judgment
    could not be read. Every other refusal says the invocation is not
    allowed: a writer the judgment refused, or, for a person Keeper, a turn
    with no links in force or from outside the chat. *)
Theorem uncertainty_is_only_for_an_unread_judgment :
  forall (P : Type) (w : writer P),
    (judge_person w = Refuse Authorization_uncertain
     <-> w = Zone_unreadable \/ w = No_environment)
    /\ (judge_operator w = Refuse Authorization_uncertain
        <-> w = Zone_unreadable \/ w = No_environment).
Proof.
  intros P w; destruct w; simpl; split; split; intro H;
    solve [ auto | discriminate H | destruct H as [H | H]; discriminate H ].
Qed.

(** * Who the turn's input says spoke *)

(** Who sent the request that opened a turn: another Keeper, an agent
    session, or the route itself. A route carries the chat account of the
    message, and [named] says whether that account has an id. A dashboard
    message has none. *)
Inductive sender (K S C : Type) :=
  | Sent_by_keeper (k : K)
  | Sent_by_session (s : S)
  | Sent_by_route (account : C) (named : bool).

Arguments Sent_by_keeper {K S C} k.
Arguments Sent_by_session {K S C} s.
Arguments Sent_by_route {K S C} account named.

(** The speaker that the turn puts on its input message.

    - [By_owner_account]: the Keeper's owner, from the chat account they
      registered with it. The link log allows no one else ([Allowed]).
    - [By_account]: any other chat account. When its message opened a turn,
      nobody checked whose it is
      ([a_bare_account_that_opens_a_turn_was_not_judged]).
    - [By_owner]: a message that names no chat account, as the dashboard's. *)
Inductive spoken_by (K S C : Type) :=
  | By_keeper (k : K)
  | By_session (s : S)
  | By_guest (account : C)
  | By_owner_account (account : C)
  | By_account (account : C)
  | By_owner.

Arguments By_keeper {K S C} k.
Arguments By_session {K S C} s.
Arguments By_guest {K S C} account.
Arguments By_owner_account {K S C} account.
Arguments By_account {K S C} account.
Arguments By_owner {K S C}.

Definition spoken_by_of {P K S C : Type} (from : sender K S C) (w : writer P)
    : spoken_by K S C :=
  match from with
  | Sent_by_keeper k => By_keeper k
  | Sent_by_session s => By_session s
  | Sent_by_route account named =>
      match w with
      | Guest => By_guest account
      | Allowed _ => By_owner_account account
      | Refused | Zone_unreadable | Links_off | No_environment
      | Not_slack => if named then By_account account else By_owner
      end
  end.

(** The person a chat account speaks for: the one the link log allows. *)
Definition person_of {P : Type} (w : writer P) : option P :=
  match w with
  | Allowed p => Some p
  | Guest | Refused | Zone_unreadable | Links_off | No_environment
  | Not_slack => None
  end.

(** The writer that the judgment names a guest speaks as one and is never
    taken for the owner, whatever the route's account field holds. Nobody
    else speaks as a guest. *)
Theorem only_a_guest_speaks_as_a_guest :
  forall (P K S C : Type) (w : writer P) (account : C) named,
    spoken_by_of (@Sent_by_route K S C account named) w = By_guest account
    <-> w = Guest.
Proof.
  intros P K S C w account named; destruct w, named; simpl; split; intro H;
    solve [ reflexivity | discriminate H ].
Qed.

(** The writer that the judgment allows speaks as the Keeper's owner, and
    nobody else does. *)
Theorem only_an_allowed_writer_speaks_as_the_owners_account :
  forall (P K S C : Type) (w : writer P) (account : C) named,
    spoken_by_of (@Sent_by_route K S C account named) w = By_owner_account account
    <-> exists p, w = Allowed p.
Proof.
  intros P K S C w account named; destruct w, named; simpl; split; intro H;
    solve [ reflexivity | discriminate H | eexists; reflexivity
          | destruct H as [p H]; discriminate H ].
Qed.

(** A message that names only a chat account and opens a turn all the same
    never came through a judgment of that account: it is not from Slack, or the
    test operator let it in. So whoever reads the bare account is reading
    neither a writer that the judgment allowed nor one that it refused. It can
    still be the owner's own account in a place where nobody looks. A person's
    Keeper runs no such message. *)
Theorem a_bare_account_that_opens_a_turn_was_not_judged :
  forall (P K S C : Type) (w : writer P) (account : C) named,
    spoken_by_of (@Sent_by_route K S C account named) w = By_account account ->
    (judge_operator w = Run tt -> w = Links_off \/ w = Not_slack)
    /\ forall p, judge_person w <> Run p.
Proof.
  intros P K S C w account named spoken; split; [ intros run | intros p ];
    destruct w, named; simpl in *;
    solve [ discriminate spoken | discriminate run | auto | discriminate ].
Qed.

(** A guest, a refused writer and a writer nobody could place name no
    person. *)
Theorem only_an_allowed_writer_is_a_person :
  forall (P : Type) (w : writer P) (p : P),
    person_of w = Some p <-> w = Allowed p.
Proof.
  intros P w p; destruct w; simpl; split; intro H;
    solve [ discriminate H | injection H as H; subst; reflexivity ].
Qed.
