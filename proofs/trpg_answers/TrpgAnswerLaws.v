(** What a TRPG table does with an answer that the host brings.

    The host keeps an answer until the table takes it. A story may be too long
    for the log or for the replies that show the table, and an answer that is
    never taken stops the campaign while the operator looks at a table that
    waits for nothing they can give. So something is always written: the answer
    as it came, or what stands for it, or the end of the campaign. The end has
    to fit then, so every write leaves room for it.

    Whether something fits is measured by the caller. Which lines hold an
    answer, and whose turn it is, are the rules of proofs/trpg_turns.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 4. *)

From Stdlib Require Import Arith Bool List Lia.
Import ListNotations.

(** ---- How a campaign ends before its end is decided ---- *)

Inductive escape :=
  | The_operator_stops
  | An_answer_does_not_fit    (** What a seat does, or how to go on. *)
  | No_decision_came
  | The_request_does_not_fit
  | The_story_does_not_fit.

Definition escapes : list escape :=
  [The_operator_stops; An_answer_does_not_fit; No_decision_came; The_request_does_not_fit; The_story_does_not_fit].

Lemma every_escape_is_listed : forall one, In one escapes.
Proof. intros []; cbn; tauto. Qed.

(** What the operator answers to a story that was refused. *)
Inductive decides := Goes_on | Stops | Never_came.

Inductive answered :=
  | A_story
  | A_picture
  | A_declaration
  | A_decision (what : decides)
  | A_next_story.

(** How the campaign ends when nothing of this answer fits. A picture never ends
    one, and the story of the next campaign comes after the end: the table
    leaves room for the refusal of both, see Composition.v. *)
Definition ends_as (what : answered) : escape :=
  match what with
  | A_story => The_story_does_not_fit
  | A_picture => The_story_does_not_fit
  | A_declaration => An_answer_does_not_fit
  | A_decision Goes_on => An_answer_does_not_fit
  | A_decision Stops => The_operator_stops
  | A_decision Never_came => No_decision_came
  | A_next_story => The_story_does_not_fit
  end.

Section Answers.
Context {table write reason decision : Type}.

(** A campaign whose tracks or party decided its end ends that way, whatever
    else ends it. *)
Inductive ending :=
  | As_decided (how : decision)
  | By_escape (how : escape).

(** What a write comes to: the table after it, or why it cannot be written. *)
Inductive measured :=
  | Fits (after : table)
  | Too_long (why : reason).

Inductive kept :=
  | Written (one : write) (after : table)
  | Not_written (why : reason).

Variable decided : table -> option decision.
Variable ended : table -> bool.
Variable measure : table -> write -> measured.
(** Why the end cannot be written, measured with the longest times it may hold. *)
Variable end_misfit : table -> ending -> option reason.
(** The line that ends the campaign now. *)
Variable end_now : ending -> write.

Definition ending_of (t : table) (otherwise : escape) : ending :=
  match decided t with
  | Some how => As_decided how
  | None => By_escape otherwise
  end.

(** Every end that may come next. *)
Definition ends (t : table) : list ending :=
  match decided t with
  | Some how => [As_decided how]
  | None => map By_escape escapes
  end.

Fixpoint first_misfit (t : table) (coming : list ending) : option reason :=
  match coming with
  | [] => None
  | one :: rest =>
    match end_misfit t one with
    | Some why => Some why
    | None => first_misfit t rest
    end
  end.

(** A write is taken when it fits, and leaves room for whatever ends the campaign. *)
Definition takes (t : table) (one : write) : measured :=
  match measure t one with
  | Too_long why => Too_long why
  | Fits after =>
    if ended after then Fits after
    else match first_misfit after (ends after) with
    | Some why => Too_long why
    | None => Fits after
    end
  end.

Definition written_or_not (t : table) (one : write) : kept :=
  match takes t one with
  | Fits after => Written one after
  | Too_long why => Not_written why
  end.

Definition end_it (t : table) (what : answered) : kept :=
  written_or_not t (end_now (ending_of t (ends_as what))).

(** [instead]: what stands for the answer once it is known why it does not fit. *)
Definition keep (t : table) (what : answered) (came : write) (instead : reason -> option write) : kept :=
  match takes t came with
  | Fits after => Written came after
  | Too_long why =>
    match instead why with
    | None => end_it t what
    | Some other =>
      match takes t other with
      | Fits after => Written other after
      | Too_long _ => end_it t what
      end
    end
  end.

(** ---- An answer is always kept ---- *)

Hypothesis the_end_ends : forall t one, end_misfit t one = None ->
  exists after, measure t (end_now one) = Fits after /\ ended after = true.

Definition roomy (t : table) : Prop :=
  ended t = true \/ forall one, In one (ends t) -> end_misfit t one = None.

(** The tables that a worker comes to: each write was taken. *)
Inductive reached (first : table) : table -> Prop :=
  | Opens : forall one t, takes first one = Fits t -> reached first t
  | Goes : forall t one after, reached first t -> takes t one = Fits after -> reached first after.

Lemma no_misfit : forall t coming, first_misfit t coming = None <-> forall one, In one coming -> end_misfit t one = None.
Proof.
  intros t coming. induction coming as [| first rest IH]; cbn [first_misfit].
  - split; [intros _ one [] | reflexivity].
  - destruct (end_misfit t first) eqn:E.
    + split; [discriminate |]. intros A. rewrite (A first (or_introl eq_refl)) in E. discriminate E.
    + destruct IH as [Forth Back]. split.
      * intros A one [I | I]; [subst first; exact E | exact (Forth A one I)].
      * intros A. apply Back. intros one I. exact (A one (or_intror I)).
Qed.

Lemma taking_leaves_room : forall t one after, takes t one = Fits after -> roomy after.
Proof.
  intros t one after T. unfold takes in T. destruct (measure t one) as [next | why]; [| discriminate T].
  destruct (ended next) eqn:E.
  - injection T as T. subst next. left. exact E.
  - destruct (first_misfit next (ends next)) eqn:M; [discriminate T |]. injection T as T. subst next.
    right. apply no_misfit. exact M.
Qed.

(** Whatever was written before, the end of the campaign can be written now. *)
Theorem there_is_always_room_for_the_end : forall first t, reached first t -> roomy t.
Proof. intros first t [one now T | now one after R T]; exact (taking_leaves_room _ _ _ T). Qed.

Lemma the_end_is_one_that_was_measured : forall t otherwise, In (ending_of t otherwise) (ends t).
Proof.
  intros t otherwise. unfold ending_of, ends. destruct (decided t) as [how |].
  - left. reflexivity.
  - apply in_map. apply every_escape_is_listed.
Qed.

Lemma the_end_is_taken : forall t what, roomy t -> ended t = false ->
  exists after, end_it t what = Written (end_now (ending_of t (ends_as what))) after /\ ended after = true.
Proof.
  intros t what [E | A] N; [rewrite E in N; discriminate N |].
  destruct (the_end_ends t _ (A _ (the_end_is_one_that_was_measured t (ends_as what)))) as [after [M E]].
  exists after. split; [| exact E]. unfold end_it, written_or_not, takes. rewrite M, E. reflexivity.
Qed.

(** An answer of the host is always kept, and the table goes on from there: the
    host never brings the same answer again and again to a campaign that stands
    still. *)
Theorem an_answer_is_always_kept : forall first t, reached first t -> ended t = false ->
  forall what came instead, exists one after, keep t what came instead = Written one after /\ reached first after.
Proof.
  intros first t R N what came instead.
  assert (Last : exists one after, end_it t what = Written one after /\ reached first after).
  { destruct (the_end_is_taken t what (there_is_always_room_for_the_end first t R) N) as [after [W _]].
    exists (end_now (ending_of t (ends_as what))), after. split; [exact W |].
    unfold end_it, written_or_not in W. destruct (takes t (end_now (ending_of t (ends_as what)))) as [next | why] eqn:T; [| discriminate W].
    injection W as W. subst next. exact (Goes first t _ after R T). }
  unfold keep. destruct (takes t came) as [after | why] eqn:C.
  - exists came, after. split; [reflexivity | exact (Goes first t came after R C)].
  - destruct (instead why) as [other |]; [| exact Last].
    destruct (takes t other) as [after | again] eqn:O; [| exact Last].
    exists other, after. split; [reflexivity | exact (Goes first t other after R O)].
Qed.

(** What was answered is what the log holds, as long as it fits. *)
Theorem an_answer_that_fits_is_kept_as_it_came : forall t what came instead after,
  takes t came = Fits after -> keep t what came instead = Written came after.
Proof. intros t what came instead after T. unfold keep. rewrite T. reflexivity. Qed.

(** An answer that does not fit ends the campaign only when what stands for it
    does not fit either. *)
Theorem a_long_answer_ends_a_campaign_last : forall t what came instead one after,
  keep t what came instead = Written one after ->
  one = came \/
  (exists why, takes t came = Too_long why /\
    (instead why = Some one \/
     one = end_now (ending_of t (ends_as what)) /\
     forall other, instead why = Some other -> exists again, takes t other = Too_long again)).
Proof.
  intros t what came instead one after K. unfold keep in K. destruct (takes t came) as [next | why] eqn:C.
  - injection K as K _. left. symmetry. exact K.
  - right. exists why. split; [reflexivity |].
    assert (Last : end_it t what = Written one after -> one = end_now (ending_of t (ends_as what))).
    { unfold end_it, written_or_not. destruct (takes t (end_now (ending_of t (ends_as what)))) as [next | again]; intros W; [| discriminate W].
      injection W as W _. symmetry. exact W. }
    destruct (instead why) as [other |] eqn:I.
    + destruct (takes t other) as [next | again] eqn:O.
      * injection K as K _. left. rewrite K. reflexivity.
      * right. split; [exact (Last K) |]. intros another A. injection A as A. subst another. exists again. exact O.
    + right. split; [exact (Last K) |]. intros another A. discriminate A.
Qed.

End Answers.
Arguments As_decided {decision} _.
Arguments By_escape {decision} _.
Arguments Fits {table reason} _.
Arguments Too_long {table reason} _.
Arguments Written {table write reason} _ _.
Arguments Not_written {table write reason} _.

(** ---- What the host is asked ---- *)

Section Requests.
Context {request : Type}.

Definition maybe (one : option request) : list request :=
  match one with
  | Some it => [it]
  | None => []
  end.

(** In this order. The operator may take a day to answer, and the host works
    through the list from its head. [seats]: what the other seats are asked.
    [next]: the story of the next campaign. *)
Definition listed (over : bool) (story picture : option request) (seats : list request)
    (decision declaration next : option request) : list request :=
  if over then maybe picture ++ maybe next
  else maybe story ++ maybe picture ++ seats ++ maybe decision ++ maybe declaration.

Lemma held_is : forall held one, In one (maybe held) <-> held = Some one.
Proof.
  intros [it |] one; cbn [maybe In]; split.
  - intros [E | []]. subst it. reflexivity.
  - intros E. injection E as E. left. exact E.
  - intros [].
  - discriminate.
Qed.

(** Nothing that comes back by itself waits behind a question to the operator:
    a scene, a picture or what another seat does. A picture is still drawn
    after the campaign ended, and the next campaign is asked for then. *)
Theorem nothing_waits_behind_the_operator : forall over story picture seats decision declaration next,
  exists by_itself of_the_operator,
    listed over story picture seats decision declaration next = by_itself ++ of_the_operator /\
    (forall one, In one of_the_operator -> decision = Some one \/ declaration = Some one) /\
    (forall one, picture = Some one -> In one by_itself) /\
    (over = true -> forall one, next = Some one -> In one by_itself) /\
    (over = false -> forall one, story = Some one \/ In one seats -> In one by_itself).
Proof.
  intros over story picture seats decision declaration next. unfold listed. destruct over.
  - exists (maybe picture ++ maybe next), []. rewrite app_nil_r. split; [reflexivity |]. split; [intros one [] |].
    split; [| split; [| discriminate]].
    + intros one P. apply in_or_app. left. apply held_is. exact P.
    + intros _ one P. apply in_or_app. right. apply held_is. exact P.
  - exists (maybe story ++ maybe picture ++ seats), (maybe decision ++ maybe declaration).
    split; [rewrite <- !app_assoc; reflexivity |]. split; [| split; [| split; [discriminate |]]].
    + intros one I. apply in_app_or in I. destruct I as [I | I]; [left | right]; apply held_is; exact I.
    + intros one P. apply in_or_app. right. apply in_or_app. left. apply held_is. exact P.
    + intros _ one [P | P]; apply in_or_app; [left; apply held_is; exact P | right].
      apply in_or_app. right. exact P.
Qed.

(** ---- How much of the list one answer carries ---- *)

(** Whether these requests fit together in the frame of one answer. *)
Variable together : list request -> bool.

Inductive listing := Sends (these : list request) | Blocked.

Fixpoint as_far_as_fits (before rest : list request) : list request :=
  match rest with
  | [] => before
  | one :: more => if together (before ++ [one]) then as_far_as_fits (before ++ [one]) more else before
  end.

Definition sent (requests : list request) : listing :=
  match requests with
  | [] => Sends []
  | first :: rest => if together [first] then Sends (as_far_as_fits [first] rest) else Blocked
  end.

Lemma as_far_as_fits_is_the_front : forall rest before, exists later,
  before ++ rest = as_far_as_fits before rest ++ later /\
  (forall next more, later = next :: more -> together (as_far_as_fits before rest ++ [next]) = false).
Proof.
  induction rest as [| one more IH]; intros before.
  - exists []. split; [reflexivity | intros next more E; discriminate E].
  - cbn [as_far_as_fits]. destruct (together (before ++ [one])) eqn:T.
    + destruct (IH (before ++ [one])) as [later [E N]]. exists later. split; [| exact N].
      rewrite <- E, <- app_assoc. reflexivity.
    + exists (one :: more). split; [reflexivity |]. intros next others E. injection E as E F. subst next. exact T.
Qed.

(** A request that does not fit now is never overtaken by one behind it. When
    even the first one does not fit alone, the host hears of that. *)
Theorem no_request_overtakes_another : forall requests,
  match sent requests with
  | Sends these => exists later, requests = these ++ later /\
      (forall next more, later = next :: more -> together (these ++ [next]) = false)
  | Blocked => exists first rest, requests = first :: rest /\ together [first] = false
  end.
Proof.
  intros [| first rest]; cbn [sent].
  - exists []. split; [reflexivity | intros next more E; discriminate E].
  - destruct (together [first]) eqn:T; [| exists first, rest; split; [reflexivity | exact T]].
    exact (as_far_as_fits_is_the_front rest [first]).
Qed.

End Requests.

(** ---- How much of the story a request tells ---- *)

(** The most rounds, up to this many, that a request can tell and still fit. *)
Fixpoint most_rounds (fits : nat -> bool) (rounds : nat) : nat :=
  match rounds with
  | O => O
  | S fewer => if fits rounds then rounds else most_rounds fits fewer
  end.

(** Whoever is asked is told of every round that fits. *)
Theorem no_round_is_left_out_that_fits : forall fits rounds,
  most_rounds fits rounds <= rounds /\
  (most_rounds fits rounds = 0 \/ fits (most_rounds fits rounds) = true) /\
  (forall more, most_rounds fits rounds < more <= rounds -> fits more = false).
Proof.
  intros fits rounds. induction rounds as [| fewer IH].
  - cbn [most_rounds]. split; [lia |]. split; [left; reflexivity | intros more B; lia].
  - cbn [most_rounds]. destruct (fits (S fewer)) eqn:E.
    + split; [lia |]. split; [right; exact E | intros more B; lia].
    + destruct IH as [L [F A]]. split; [lia |]. split; [exact F |]. intros more B.
      destruct (Nat.eq_dec more (S fewer)) as [Q | Q]; [subst more; exact E | apply A; lia].
Qed.
