(** One judgment for one request.

    The server asks an add-on worker to have a model judge something: how hard a
    finished goal was, for one. It pays from the answer. The worker keeps the
    request under its id, lists it until the host brings the judgment, and keeps
    that judgment. The process can stop at any moment, and a write can end
    without anyone knowing whether it reached the disk.

    A request counts by its id. When the server lost an answer it asks the same
    question under another id, and that is another request here. *)

From Stdlib Require Import List Bool Arith Lia Sorted.
Import ListNotations.

(** ---- What is kept ---- *)

(** A judged request keeps only the mark of what was sent, the digest of all of
    it. A waiting one is kept whole. *)
Inductive held (request mark judgment : Type) :=
  | Waiting (sent : request)
  | Judged (its_mark : mark) (its : judgment).
Arguments Waiting {request mark judgment}. Arguments Judged {request mark judgment}.

(** What the worker knows of one id. [Sees None]: this was never asked.
    [Unsure]: a record could not be read, or a write ended and nobody knows
    how. *)
Inductive sight (request mark judgment : Type) :=
  | Sees (what : option (held request mark judgment))
  | Unsure.
Arguments Sees {request mark judgment}. Arguments Unsure {request mark judgment}.

Inductive caller := The_operator | Somebody_else.

(** A call about one id. Sizes are bytes of a reply: [alone] of the page that
    lists only this request, [told] of the answer that carries the judgment.
    [limit] is the most that one reply holds. [too_large] is the judgment of a
    request that no page can carry. The worker makes the last call itself when it
    starts, for each request that waits: a new version may hold less in a reply. *)
Inductive call (request judgment : Type) :=
  | Judge_this (who : caller) (sent : request) (alone limit : nat) (too_large : judgment) (told : nat)
  | What_came_of_it
  | Here_is_the_judgment (its : judgment) (told limit : nat)
  | Does_it_still_fit (alone limit : nat) (too_large : judgment) (told : nat).
Arguments Judge_this {request judgment}. Arguments What_came_of_it {request judgment}.
Arguments Here_is_the_judgment {request judgment}. Arguments Does_it_still_fit {request judgment}.

Inductive refusal :=
  | Only_the_operator_asks
  | Another_input
  | Nobody_asked
  | Another_judgment
  | Too_large_to_tell
  | Cannot_tell.

Inductive step (request mark judgment : Type) :=
  | Say (what : option (held request mark judgment))
  | Write (what : held request mark judgment)
  | Refuse (why : refusal).
Arguments Say {request mark judgment}. Arguments Write {request mark judgment}.
Arguments Refuse {request mark judgment}.

(** How a write ended. *)
Inductive written := Safely_on_disk | In_doubt.

Inductive reply (request mark judgment : Type) :=
  | Says (what : option (held request mark judgment))
  | Refuses (why : refusal).
Arguments Says {request mark judgment}. Arguments Refuses {request mark judgment}.

Section Keeping.
Context {request mark judgment : Type}.
Variable mark_of : request -> mark.
Variable same_mark : mark -> mark -> bool.
Variable same_judgment : judgment -> judgment -> bool.

(** The first step of a call. *)
Definition first_step (seen : sight request mark judgment) (asked : call request judgment)
    : step request mark judgment :=
  match seen with
  | Unsure => Refuse Cannot_tell
  | Sees now =>
    match asked with
    | What_came_of_it => Say now
    | Judge_this Somebody_else _ _ _ _ _ => Refuse Only_the_operator_asks
    | Judge_this The_operator sent alone limit too_large told =>
      match now with
      | None =>
        if alone <=? limit then Write (Waiting sent)
        else if told <=? limit then Write (Judged (mark_of sent) too_large)
        else Refuse Too_large_to_tell
      | Some (Waiting before) => if same_mark (mark_of before) (mark_of sent) then Say now else Refuse Another_input
      | Some (Judged before _) => if same_mark before (mark_of sent) then Say now else Refuse Another_input
      end
    | Here_is_the_judgment its told limit =>
      match now with
      | None => Refuse Nobody_asked
      | Some (Waiting sent) =>
        if told <=? limit then Write (Judged (mark_of sent) its) else Refuse Too_large_to_tell
      | Some (Judged _ before) => if same_judgment before its then Say now else Refuse Another_judgment
      end
    | Does_it_still_fit alone limit too_large told =>
      match now with
      | Some (Waiting sent) =>
        if alone <=? limit then Say now
        else if told <=? limit then Write (Judged (mark_of sent) too_large)
        else Refuse Too_large_to_tell
      | None | Some (Judged _ _) => Say now
      end
    end
  end.

(** Then, for a [Write]: what is answered, and what the worker knows. *)
Definition after_write (how : written) (what : held request mark judgment)
    : reply request mark judgment * sight request mark judgment :=
  match how with
  | Safely_on_disk => (Says (Some what), Sees (Some what))
  | In_doubt => (Refuses Cannot_tell, Unsure)
  end.

(** ---- The request over time ---- *)

(** The disk, and what the running worker knows of it. *)
Definition world : Type := (option (held request mark judgment) * sight request mark judgment)%type.

(** [landed]: whether a write that ended in doubt reached the disk after all. *)
Inductive event :=
  | Called (asked : call request judgment) (how : written) (landed : bool)
  | Started_again.

Definition happens (w : world) (what : event) : world * option (reply request mark judgment) :=
  let (disk, seen) := w in
  match what with
  | Started_again => ((disk, Sees disk), None)
  | Called asked how landed =>
    match first_step seen asked with
    | Say now => (w, Some (Says now))
    | Refuse why => (w, Some (Refuses why))
    | Write next =>
      let (said, knows) := after_write how next in
      ((match how with
        | Safely_on_disk => Some next
        | In_doubt => if landed then Some next else disk
        end, knows), Some said)
    end
  end.

Fixpoint afterwards (w : world) (events : list event) : world :=
  match events with
  | [] => w
  | first :: rest => afterwards (fst (happens w first)) rest
  end.

Fixpoint replies (w : world) (events : list event) : list (reply request mark judgment) :=
  match events with
  | [] => []
  | first :: rest =>
    match snd (happens w first) with
    | Some said => said :: replies (fst (happens w first)) rest
    | None => replies (fst (happens w first)) rest
    end
  end.

Definition nothing_yet : world := (None, Sees None).

End Keeping.
Arguments event : clear implicits.
Arguments world : clear implicits.

(** ---- The pages of the list ---- *)

Section Listing.
Context {name : Type}.
Variable before : name -> name -> bool.

(** The host names the last request of the page it read. The next page starts
    right above that. *)
Definition still_to_list {size : Type} (after : option name) (waiting : list (name * size)) : list (name * size) :=
  match after with
  | None => waiting
  | Some last => filter (fun one => before last (fst one)) waiting
  end.

(** The requests that a page of their own can carry. [empty]: the bytes of a page
    without a request. *)
Definition what_fits (limit empty : nat) (waiting : list (name * nat)) : list (name * nat) :=
  filter (fun one => empty + snd one <=? limit) waiting.

(** [used]: the bytes of the page so far. A comma stands between two requests. *)
Fixpoint fill (limit used : nat) (is_first : bool) (waiting : list (name * nat)) : list name :=
  match waiting with
  | [] => []
  | (one, size) :: rest =>
    let total := used + size + (if is_first then 0 else 1) in
    if total <=? limit then one :: fill limit total false rest else []
  end.

(** One page. *)
Definition page (limit empty : nat) (after : option name) (waiting : list (name * nat)) : list name :=
  fill limit empty true (still_to_list after (what_fits limit empty waiting)).

Fixpoint last_of (these : list name) : option name :=
  match these with
  | [] => None
  | one :: rest => match last_of rest with Some later => Some later | None => Some one end
  end.

(** The host reads page after page until one is empty. *)
Fixpoint pages (turns limit empty : nat) (after : option name) (waiting : list (name * nat)) : option (list (list name)) :=
  match turns with
  | 0 => None
  | S more =>
    let these := page limit empty after waiting in
    match last_of these with
    | None => Some []
    | Some last => option_map (cons these) (pages more limit empty (Some last) waiting)
    end
  end.

End Listing.

(** ---- What the server can count on ---- *)

Section What_holds.
Context {request mark judgment : Type}.
Variable mark_of : request -> mark.
Variable same_mark : mark -> mark -> bool.
Variable same_judgment : judgment -> judgment -> bool.
Hypothesis mark_is_equal : forall a b, same_mark a b = true <-> a = b.
Hypothesis judgment_is_equal : forall a b, same_judgment a b = true <-> a = b.

Abbreviation state := (option (held request mark judgment)).
Abbreviation next_step := (@first_step request mark judgment mark_of same_mark same_judgment).
Abbreviation one_event := (@happens request mark judgment mark_of same_mark same_judgment).
Abbreviation after := (@afterwards request mark judgment mark_of same_mark same_judgment).
Abbreviation said_in := (@replies request mark judgment mark_of same_mark same_judgment).
Abbreviation empty_disk := (@nothing_yet request mark judgment).

(** The worker is unsure, or it knows what is on the disk. *)
Definition honest (w : world request mark judgment) : Prop :=
  match snd w with Sees what => what = fst w | Unsure => True end.

(** How one state can follow another. *)
Inductive leads_to : state -> state -> Prop :=
  | It_stays what : leads_to what what
  | It_is_taken sent : leads_to None (Some (Waiting sent))
  | It_is_too_large its_mark its : leads_to None (Some (Judged its_mark its))
  | It_is_judged sent its : leads_to (Some (Waiting sent)) (Some (Judged (mark_of sent) its)).

Lemma leads_on : forall a b c, leads_to a b -> leads_to b c -> leads_to a c.
Proof.
  intros a b c H. revert c. destruct H; intros c K; [exact K | | | ]; inversion K; subst; constructor.
Qed.

Lemma a_judgment_stays :
  forall its_mark its b, leads_to (Some (Judged its_mark its)) b -> b = Some (Judged its_mark its).
Proof. intros its_mark its b H. inversion H; subst; reflexivity. Qed.

Lemma a_write_leads_on :
  forall now asked next, next_step (Sees now) asked = Write next -> leads_to now (Some next).
Proof.
  intros now asked next H. cbn [first_step] in H.
  destruct asked as [who sent alone limit too_large told| |its told limit|alone limit too_large told].
  - destruct who; [|discriminate H]. destruct now as [[before|before its]|].
    + destruct (same_mark (mark_of before) (mark_of sent)); discriminate H.
    + destruct (same_mark before (mark_of sent)); discriminate H.
    + destruct (alone <=? limit); [injection H as <-; constructor|].
      destruct (told <=? limit); [injection H as <-; constructor | discriminate H].
  - discriminate H.
  - destruct now as [[sent|its_mark before]|].
    + destruct (told <=? limit); [injection H as <-; constructor | discriminate H].
    + destruct (same_judgment before its); discriminate H.
    + discriminate H.
  - destruct now as [[sent|its_mark before]|]; [|discriminate H|discriminate H].
    destruct (alone <=? limit); [discriminate H|].
    destruct (told <=? limit); [injection H as <-; constructor | discriminate H].
Qed.

Lemma what_is_said_is_known :
  forall seen asked what, next_step seen asked = Say what -> seen = Sees what.
Proof.
  intros seen asked what H. destruct seen as [now|]; [|discriminate H]. cbn [first_step] in H.
  destruct asked as [who sent alone limit too_large told| |its told limit|alone limit too_large told].
  - destruct who; [|discriminate H]. destruct now as [[before|before its]|].
    + destruct (same_mark (mark_of before) (mark_of sent)); [injection H as <-; reflexivity | discriminate H].
    + destruct (same_mark before (mark_of sent)); [injection H as <-; reflexivity | discriminate H].
    + destruct (alone <=? limit); [discriminate H|]. destruct (told <=? limit); discriminate H.
  - injection H as <-. reflexivity.
  - destruct now as [[sent|its_mark before]|].
    + destruct (told <=? limit); discriminate H.
    + destruct (same_judgment before its); [injection H as <-; reflexivity | discriminate H].
    + discriminate H.
  - destruct now as [[sent|its_mark before]|];
      [|injection H as <-; reflexivity|injection H as <-; reflexivity].
    destruct (alone <=? limit); [injection H as <-; reflexivity|].
    destruct (told <=? limit); discriminate H.
Qed.

Lemma unsure_writes_nothing : forall asked next, next_step Unsure asked <> Write next.
Proof. intros asked next H. discriminate H. Qed.

Lemma one_event_keeps_the_rules :
  forall w what, honest w ->
    honest (fst (one_event w what))
    /\ leads_to (fst w) (fst (fst (one_event w what)))
    /\ (forall it, snd (one_event w what) = Some (Says it) -> fst (fst (one_event w what)) = it).
Proof.
  intros [disk seen] what H. destruct what as [asked how landed|]; cbn [happens].
  - destruct (next_step seen asked) as [now|next|why] eqn:F.
    + cbn [fst snd]. split; [exact H|]. split; [constructor|].
      intros it E. injection E as <-. apply what_is_said_is_known in F. subst seen. symmetry. exact H.
    + destruct seen as [now|]; [|destruct (unsure_writes_nothing _ _ F)].
      unfold honest in H. cbn [fst snd] in H. subst now. pose proof (a_write_leads_on _ _ _ F) as L.
      destruct how; cbn [after_write fst snd].
      * split; [exact eq_refl|]. split; [exact L|]. intros it E. injection E as <-. reflexivity.
      * split; [exact I|]. split; [destruct landed; [exact L | constructor]|]. intros it E. discriminate E.
    + cbn [fst snd]. split; [exact H|]. split; [constructor|]. intros it E. discriminate E.
  - cbn [fst snd]. split; [exact eq_refl|]. split; [constructor|]. intros it E. discriminate E.
Qed.

Lemma events_keep_the_rules :
  forall events w, honest w -> honest (after w events) /\ leads_to (fst w) (fst (after w events)).
Proof.
  induction events as [|one rest IH]; intros w H; cbn [afterwards]; [split; [exact H | constructor]|].
  destruct (one_event_keeps_the_rules w one H) as (H1 & L1 & _). destruct (IH _ H1) as (H2 & L2).
  split; [exact H2 | exact (leads_on _ _ _ L1 L2)].
Qed.

Lemma whatever_is_said_was_on_the_disk :
  forall events w it, honest w -> In (Says it) (said_in w events) ->
    leads_to (fst w) it /\ leads_to it (fst (after w events)).
Proof.
  induction events as [|one rest IH]; intros w it H Heard; [destruct Heard|]. cbn [replies] in Heard. cbn [afterwards].
  destruct (one_event_keeps_the_rules w one H) as (H1 & L1 & S1).
  destruct (events_keep_the_rules rest _ H1) as (_ & L2).
  assert (Later : In (Says it) (said_in (fst (one_event w one)) rest) ->
    leads_to (fst w) it /\ leads_to it (fst (after (fst (one_event w one)) rest))).
  { intros J. destruct (IH _ it H1 J) as (A & B). split; [exact (leads_on _ _ _ L1 A) | exact B]. }
  destruct (snd (one_event w one)) as [said|]; [|exact (Later Heard)].
  destruct Heard as [-> | Heard]; [|exact (Later Heard)].
  specialize (S1 it eq_refl). subst it. split; [exact L1 | exact L2].
Qed.

Lemma it_starts_honest : honest empty_disk.
Proof. exact eq_refl. Qed.

(** One request has one judgment. Whatever stops in between, and whoever asks,
    every answer that tells a judgment of this request tells the same one. *)
Theorem a_request_has_one_judgment :
  forall events its_mark its its_mark' its',
    In (Says (Some (Judged its_mark its))) (said_in empty_disk events) ->
    In (Says (Some (Judged its_mark' its'))) (said_in empty_disk events) ->
    its_mark = its_mark' /\ its = its'.
Proof.
  intros events its_mark its its_mark' its' A B.
  destruct (whatever_is_said_was_on_the_disk _ _ _ it_starts_honest A) as (_ & A2).
  destruct (whatever_is_said_was_on_the_disk _ _ _ it_starts_honest B) as (_ & B2).
  apply a_judgment_stays in A2. apply a_judgment_stays in B2. rewrite A2 in B2.
  injection B2 as E F. split; [exact E | exact F].
Qed.

(** The answers in the order given: a later one never takes an earlier one
    back. What was taken is not unknown again, what was judged does not wait
    again, and the input stays the one that was sent. *)
Theorem no_answer_is_taken_back :
  forall sooner later one other,
    In (Says one) (said_in empty_disk sooner) ->
    In (Says other) (said_in (after empty_disk sooner) later) ->
    leads_to one other.
Proof.
  intros sooner later one other A B.
  destruct (whatever_is_said_was_on_the_disk _ _ _ it_starts_honest A) as (_ & A2).
  destruct (events_keep_the_rules sooner _ it_starts_honest) as (H & _).
  destruct (whatever_is_said_was_on_the_disk _ _ _ H B) as (B1 & _).
  exact (leads_on _ _ _ A2 B1).
Qed.

(** The operator sent this request. *)
Definition was_asked (events : list (event request judgment)) (sent : request) : Prop :=
  exists alone limit too_large told how landed,
    In (Called (Judge_this The_operator sent alone limit too_large told) how landed) events.

(** The host brought this judgment, or it is the one of a request that no page
    can carry, and none could: when it was sent, or at a later start. *)
Definition was_given (events : list (event request judgment)) (its : judgment) : Prop :=
  (exists told limit how landed, In (Called (Here_is_the_judgment its told limit) how landed) events)
  \/ (exists sent alone limit told how landed,
        In (Called (Judge_this The_operator sent alone limit its told) how landed) events /\ limit < alone)
  \/ (exists alone limit told how landed,
        In (Called (Does_it_still_fit alone limit its told) how landed) events /\ limit < alone).

Definition is_accounted_for (events : list (event request judgment)) (what : state) : Prop :=
  match what with
  | None => True
  | Some (Waiting sent) => was_asked events sent
  | Some (Judged its_mark its) =>
    (exists sent, mark_of sent = its_mark /\ was_asked events sent) /\ was_given events its
  end.

Lemma more_events_account_for_more :
  forall events more what, is_accounted_for events what -> is_accounted_for (events ++ more) what.
Proof.
  assert (A : forall events more sent, was_asked events sent -> was_asked (events ++ more) sent).
  { intros events more sent (alone & limit & too_large & told & how & landed & G).
    exists alone, limit, too_large, told, how, landed. apply in_app_iff. left. exact G. }
  intros events more what H. destruct what as [[sent|its_mark its]|]; cbn [is_accounted_for] in *.
  - exact (A _ _ _ H).
  - destruct H as ((sent & M & H1) & H2).
    split; [exists sent; split; [exact M | exact (A _ _ _ H1)]|]. destruct H2 as [G | [G | G]].
    + left. destruct G as (told & limit & how & landed & G). exists told, limit, how, landed.
      apply in_app_iff. left. exact G.
    + right. left. destruct G as (other & alone & limit & told & how & landed & G & L).
      exists other, alone, limit, told, how, landed. split; [apply in_app_iff; left; exact G | exact L].
    + right. right. destruct G as (alone & limit & told & how & landed & G & L).
      exists alone, limit, told, how, landed. split; [apply in_app_iff; left; exact G | exact L].
  - exact I.
Qed.

Lemma a_write_is_accounted_for :
  forall events now asked next how landed,
    next_step (Sees now) asked = Write next -> is_accounted_for events now ->
    is_accounted_for (events ++ [Called asked how landed]) (Some next).
Proof.
  intros events now asked next how landed F K.
  assert (Last : In (Called asked how landed) (events ++ [Called asked how landed]))
    by (apply in_app_iff; right; left; reflexivity).
  apply (more_events_account_for_more _ [Called asked how landed]) in K. cbn [first_step] in F.
  destruct asked as [who sent alone limit too_large told| |its told limit|alone limit too_large told].
  - destruct who; [|discriminate F]. destruct now as [[before|before its]|].
    + destruct (same_mark (mark_of before) (mark_of sent)); discriminate F.
    + destruct (same_mark before (mark_of sent)); discriminate F.
    + assert (Asked : was_asked (events ++ [Called (Judge_this The_operator sent alone limit too_large told) how landed]) sent)
        by (exists alone, limit, too_large, told, how, landed; exact Last).
      destruct (alone <=? limit) eqn:A.
      * injection F as <-. exact Asked.
      * destruct (told <=? limit); [|discriminate F]. injection F as <-. cbn [is_accounted_for]. split.
        -- exists sent. split; [reflexivity | exact Asked].
        -- right. left. exists sent, alone, limit, told, how, landed. split; [exact Last | apply Nat.leb_gt; exact A].
  - discriminate F.
  - destruct now as [[sent|its_mark before]|].
    + destruct (told <=? limit); [|discriminate F]. injection F as <-. cbn [is_accounted_for] in *.
      split; [exists sent; split; [reflexivity | exact K]|]. left. exists told, limit, how, landed. exact Last.
    + destruct (same_judgment before its); discriminate F.
    + discriminate F.
  - destruct now as [[sent|its_mark before]|]; [|discriminate F|discriminate F].
    destruct (alone <=? limit) eqn:A; [discriminate F|].
    destruct (told <=? limit); [|discriminate F]. injection F as <-. cbn [is_accounted_for] in *.
    split; [exists sent; split; [reflexivity | exact K]|].
    right. right. exists alone, limit, told, how, landed. split; [exact Last | apply Nat.leb_gt; exact A].
Qed.

Lemma the_disk_is_accounted_for :
  forall later sooner w, honest w -> is_accounted_for sooner (fst w) ->
    is_accounted_for (sooner ++ later) (fst (after w later)).
Proof.
  induction later as [|one rest IH]; intros sooner w H K; cbn [afterwards].
  - rewrite app_nil_r. exact K.
  - destruct (one_event_keeps_the_rules w one H) as (H1 & _ & _).
    replace (sooner ++ one :: rest) with ((sooner ++ [one]) ++ rest) by (rewrite <- app_assoc; reflexivity).
    apply IH; [exact H1|]. clear H1 IH. destruct w as [disk seen]. destruct one as [asked how landed|]; cbn [happens].
    + destruct (next_step seen asked) as [now|next|why] eqn:F.
      * apply more_events_account_for_more. exact K.
      * destruct seen as [now|]; [|destruct (unsure_writes_nothing _ _ F)].
        unfold honest in H. cbn [fst snd] in H. subst now. cbn [fst] in K.
        pose proof (a_write_is_accounted_for sooner disk asked next how landed F K) as N.
        destruct how; cbn [after_write fst snd]; [exact N|].
        destruct landed; [exact N | apply more_events_account_for_more; exact K].
      * apply more_events_account_for_more. exact K.
    + cbn [fst snd]. apply more_events_account_for_more. exact K.
Qed.

(** The worker makes nothing up. A waiting request is the one that the operator
    sent. A judged one was sent too, and its judgment is one that the host
    brought, or the fixed one for a request too large for any page. *)
Theorem nothing_is_made_up :
  forall events what,
    In (Says what) (said_in empty_disk events) -> is_accounted_for events what.
Proof.
  assert (Found : forall what events w, honest w -> In (Says what) (said_in w events) ->
    exists sooner later, events = sooner ++ later /\ fst (after w sooner) = what).
  { intros what events. induction events as [|one rest IH]; intros w H Heard; [destruct Heard|].
    cbn [replies] in Heard. destruct (one_event_keeps_the_rules w one H) as (H1 & _ & S1).
    assert (Later : In (Says what) (said_in (fst (one_event w one)) rest) ->
      exists sooner later, one :: rest = sooner ++ later /\ fst (after w sooner) = what).
    { intros J. destruct (IH _ H1 J) as (sooner & later & E & D). exists (one :: sooner), later.
      split; [rewrite E; reflexivity | exact D]. }
    destruct (snd (one_event w one)) as [said|]; [|exact (Later Heard)].
    destruct Heard as [-> | Heard]; [|exact (Later Heard)].
    exists [one], rest. split; [reflexivity | exact (S1 what eq_refl)]. }
  intros events what Heard.
  destruct (Found what events empty_disk it_starts_honest Heard) as (sooner & later & E & D).
  subst events what. apply more_events_account_for_more.
  exact (the_disk_is_accounted_for sooner [] empty_disk it_starts_honest I).
Qed.

(** Asking again is harmless: a request that is kept answers the same call
    with what became of it, and nothing is written. *)
Theorem asking_again_changes_nothing :
  forall sent alone limit too_large told its,
    next_step (Sees (Some (Waiting sent))) (Judge_this The_operator sent alone limit too_large told)
      = Say (Some (Waiting sent))
    /\ next_step (Sees (Some (Judged (mark_of sent) its))) (Judge_this The_operator sent alone limit too_large told)
      = Say (Some (Judged (mark_of sent) its))
    /\ next_step (Sees (Some (Judged (mark_of sent) its))) (Here_is_the_judgment its told limit)
      = Say (Some (Judged (mark_of sent) its)).
Proof.
  intros sent alone limit too_large told its. cbn [first_step].
  rewrite (proj2 (mark_is_equal (mark_of sent) (mark_of sent)) eq_refl), (proj2 (judgment_is_equal its its) eq_refl).
  repeat split.
Qed.

(** An id keeps its input and its judgment: the same id with something else is
    refused, not overwritten. *)
Theorem an_id_is_not_used_twice :
  forall sent other alone limit too_large told its its',
    (mark_of sent <> mark_of other ->
     next_step (Sees (Some (Waiting sent))) (Judge_this The_operator other alone limit too_large told)
       = Refuse Another_input
     /\ next_step (Sees (Some (Judged (mark_of sent) its))) (Judge_this The_operator other alone limit too_large told)
       = Refuse Another_input)
    /\ (its <> its' ->
        next_step (Sees (Some (Judged (mark_of sent) its))) (Here_is_the_judgment its' told limit)
          = Refuse Another_judgment).
Proof.
  intros sent other alone limit too_large told its its'. cbn [first_step]. split.
  - intros N. destruct (same_mark (mark_of sent) (mark_of other)) eqn:E;
      [apply mark_is_equal in E; destruct (N E)|]. split; reflexivity.
  - intros N. destruct (same_judgment its its') eqn:E; [apply judgment_is_equal in E; destruct (N E)|]. reflexivity.
Qed.

(** Once unsure, the worker tells nothing until it is started again. It never
    says that a request was not asked because it could not read a record. *)
Theorem an_unsure_worker_tells_nothing :
  forall events (disk : state),
    (forall one, In one events -> one <> Started_again) ->
    forall said, In said (said_in (disk, Unsure) events) -> said = Refuses Cannot_tell.
Proof.
  induction events as [|one rest IH]; intros disk N said Heard; [destruct Heard|].
  destruct one as [asked how landed|]; [|destruct (N Started_again (or_introl eq_refl) eq_refl)].
  cbn [replies happens first_step fst snd] in Heard. destruct Heard as [<- | Heard]; [reflexivity|].
  apply (IH disk); [|exact Heard]. intros other J. apply N. right. exact J.
Qed.

(** A request that waits was measured: a page of its own carries it. *)
Theorem a_request_that_waits_can_be_listed :
  forall asked sent, next_step (Sees None) asked = Write (Waiting sent) ->
    exists alone limit too_large told,
      asked = Judge_this The_operator sent alone limit too_large told /\ alone <= limit.
Proof.
  intros asked sent H. cbn [first_step] in H.
  destruct asked as [who its alone limit too_large told| |its told limit|alone limit too_large told];
    [|discriminate H|discriminate H|discriminate H].
  destruct who; [|discriminate H]. destruct (alone <=? limit) eqn:A.
  - injection H as <-. exists alone, limit, too_large, told. split; [reflexivity | apply Nat.leb_le; exact A].
  - destruct (told <=? limit); discriminate H.
Qed.

(** It waits only while that stays so. A request that no page can carry any more
    is told so, as one that was too large when it was sent. *)
Theorem a_request_waits_only_while_it_fits :
  forall sent alone limit too_large told,
    (alone <= limit ->
     next_step (Sees (Some (Waiting sent))) (Does_it_still_fit alone limit too_large told)
       = Say (Some (Waiting sent)))
    /\ (limit < alone -> told <= limit ->
        next_step (Sees (Some (Waiting sent))) (Does_it_still_fit alone limit too_large told)
          = Write (Judged (mark_of sent) too_large)).
Proof.
  intros sent alone limit too_large told. cbn [first_step]. split.
  - intros A. rewrite (proj2 (Nat.leb_le _ _) A). reflexivity.
  - intros A T. rewrite (proj2 (Nat.leb_gt _ _) A), (proj2 (Nat.leb_le _ _) T). reflexivity.
Qed.

End What_holds.

Section What_the_pages_show.
Context {name : Type}.
Variable before : name -> name -> bool.
Hypothesis never_before_itself : forall a, before a a = false.
Hypothesis before_is_passed_on : forall a b c, before a b = true -> before b c = true -> before a c = true.

Abbreviation waiting_list := (list (name * nat)).

(** The list is kept in rising order, each name once. *)
Definition in_order (waiting : waiting_list) : Prop :=
  StronglySorted (fun a b => before (fst a) (fst b) = true) waiting.

Lemma what_fits_stays_in_order :
  forall limit empty (waiting : waiting_list), in_order waiting -> in_order (what_fits limit empty waiting).
Proof.
  intros limit empty waiting. unfold in_order, what_fits.
  induction waiting as [|one others IH]; intros S; cbn [filter]; [constructor|].
  apply StronglySorted_inv in S. destruct S as (S & F).
  destruct (empty + snd one <=? limit); [|exact (IH S)].
  constructor; [exact (IH S)|]. rewrite Forall_forall in F. apply Forall_forall.
  intros other J. apply filter_In in J. exact (F other (proj1 J)).
Qed.

Lemma what_fits_is_no_longer :
  forall limit empty (waiting : waiting_list), length (what_fits limit empty waiting) <= length waiting.
Proof.
  intros limit empty waiting. unfold what_fits. induction waiting as [|one others IH]; cbn [filter length]; [lia|].
  destruct (empty + snd one <=? limit); cbn [length]; lia.
Qed.

Lemma a_page_is_the_beginning :
  forall limit (waiting : waiting_list) used is_first,
    exists read rest, waiting = read ++ rest /\ map fst read = fill limit used is_first waiting.
Proof.
  intros limit waiting. induction waiting as [|(one, size) others IH]; intros used is_first; cbn [fill].
  - exists [], []. split; reflexivity.
  - destruct (used + size + (if is_first then 0 else 1) <=? limit).
    + destruct (IH (used + size + (if is_first then 0 else 1)) false) as (read & rest & E & M).
      exists ((one, size) :: read), rest.
      split; [rewrite E; reflexivity | cbn [map fst]; f_equal; exact M].
    + exists [], ((one, size) :: others). split; reflexivity.
Qed.

Lemma a_page_is_not_empty :
  forall limit empty (one : name) size others,
    empty + size <= limit -> exists more, fill limit empty true ((one, size) :: others) = one :: more.
Proof.
  intros limit empty one size others H. cbn [fill]. rewrite Nat.add_0_r.
  rewrite (proj2 (Nat.leb_le _ _) H). exists (fill limit (empty + size) false others). reflexivity.
Qed.

Lemma last_is_in : forall these (one : name), last_of these = Some one ->
  exists sooner, these = sooner ++ [one].
Proof.
  induction these as [|head rest IH]; intros one H; [discriminate H|]. cbn [last_of] in H.
  destruct (last_of rest) as [later|] eqn:L.
  - injection H as <-. assert (K : exists sooner, rest = sooner ++ [later]) by (apply IH; first [reflexivity | exact L]).
    destruct K as (sooner & E). exists (head :: sooner). rewrite E. reflexivity.
  - injection H as <-. destruct rest as [|next more]; [exists []; reflexivity|].
    cbn [last_of] in L. destruct (last_of more); discriminate L.
Qed.

Lemma what_comes_after_the_last :
  forall (read rest : waiting_list) last,
    in_order (read ++ rest) -> last_of (map fst read) = Some last ->
    filter (fun one => before last (fst one)) (read ++ rest) = rest.
Proof.
  intros read rest last S L. destruct (last_is_in _ _ L) as (names & E).
  assert (Shape : exists sooner size, read = sooner ++ [(last, size)]).
  { destruct (rev read) as [|(one, size) back] eqn:R.
    - assert (Z : read = []) by (rewrite <- (rev_involutive read), R; reflexivity). subst read.
      destruct names; discriminate E.
    - assert (Z : read = rev back ++ [(one, size)]) by (rewrite <- (rev_involutive read), R; reflexivity).
      subst read. rewrite map_app in E. cbn [map fst] in E. apply app_inj_tail in E. destruct E as (_ & E). subst one.
      exists (rev back), size. reflexivity. }
  destruct Shape as (sooner & size & ->). clear names E L.
  rewrite <- app_assoc in S. rewrite <- app_assoc. cbn [app] in S. cbn [app]. unfold in_order in S.
  induction sooner as [|(one, bytes) others IH]; cbn [app] in S; apply StronglySorted_inv in S;
    destruct S as (S1 & F); cbn [app filter fst].
  - rewrite never_before_itself. clear S1. induction rest as [|next more IHr]; [reflexivity|]. cbn [filter].
    pose proof (Forall_inv F) as N. cbn [fst] in N. rewrite N. f_equal. exact (IHr (Forall_inv_tail F)).
  - assert (B : before one last = true).
    { rewrite Forall_forall in F. refine (F (last, size) _). apply in_app_iff. right. left. reflexivity. }
    destruct (before last one) eqn:X; [|exact (IH S1)].
    pose proof (before_is_passed_on _ _ _ B X) as Z. rewrite never_before_itself in Z. discriminate Z.
Qed.

Lemma pages_go_on :
  forall turns limit empty after (waiting sooner rest : waiting_list),
    in_order (what_fits limit empty waiting) -> what_fits limit empty waiting = sooner ++ rest ->
    still_to_list before after (what_fits limit empty waiting) = rest -> length rest < turns ->
    exists read, pages before turns limit empty after waiting = Some read /\ concat read = map fst rest.
Proof.
  induction turns as [|turns IH]; intros limit empty after waiting sooner rest Rising E N L; [lia|].
  cbn [pages]. unfold page. rewrite N. destruct rest as [|(one, size) others].
  - exists []. split; reflexivity.
  - assert (Fits : empty + size <= limit).
    { assert (K : In (one, size) (what_fits limit empty waiting))
        by (rewrite E; apply in_app_iff; right; left; reflexivity).
      unfold what_fits in K. apply filter_In in K. destruct K as (_ & K). cbn [snd] in K.
      apply Nat.leb_le. exact K. }
    destruct (a_page_is_not_empty limit empty one size others Fits) as (more & F).
    destruct (a_page_is_the_beginning limit ((one, size) :: others) empty true) as (read & left_ & Split & Names).
    rewrite F in Names. rewrite F. cbv beta iota.
    destruct (last_of (one :: more)) as [last|] eqn:Last;
      [|cbn [last_of] in Last; destruct (last_of more); discriminate Last].
    assert (Whole : what_fits limit empty waiting = (sooner ++ read) ++ left_)
      by (rewrite <- app_assoc, <- Split; exact E).
    assert (Last' : last_of (map fst (sooner ++ read)) = Some last).
    { rewrite map_app, Names. clear - Last. induction (map fst sooner) as [|head tail IHt]; [exact Last|].
      cbn [app last_of]. rewrite IHt. reflexivity. }
    assert (Next : still_to_list before (Some last) (what_fits limit empty waiting) = left_).
    { cbn [still_to_list]. rewrite Whole. apply what_comes_after_the_last; [rewrite <- Whole; exact Rising | exact Last']. }
    assert (Shorter : length left_ < turns).
    { assert (Sum : length ((one, size) :: others) = length read + length left_) by (rewrite Split; apply length_app).
      assert (Some_read : length read = length (one :: more)) by (rewrite <- Names; symmetry; apply length_map).
      cbn [length] in Sum, Some_read, L. lia. }
    destruct (IH limit empty (Some last) waiting (sooner ++ read) left_ Rising Whole Next Shorter) as (rest_of & P & C).
    rewrite P. exists ((one :: more) :: rest_of). split; [reflexivity|]. cbn [concat].
    rewrite C, Split, map_app, Names. reflexivity.
Qed.

(** Reading page after page shows, once and in order, every waiting request that
    a page of its own can carry, and it ends. No request hides another, however
    large or many they are. *)
Theorem every_waiting_request_is_listed_once :
  forall limit empty waiting,
    in_order waiting ->
    exists read, pages before (S (length waiting)) limit empty None waiting = Some read
      /\ concat read = map fst (what_fits limit empty waiting).
Proof.
  intros limit empty waiting Rising.
  assert (Enough : length (what_fits limit empty waiting) < S (length waiting))
    by (apply Nat.lt_succ_r; apply what_fits_is_no_longer).
  exact (pages_go_on (S (length waiting)) limit empty None waiting [] (what_fits limit empty waiting)
           (what_fits_stays_in_order limit empty waiting Rising) eq_refl eq_refl Enough).
Qed.

(** What a page holds stays within the limit. *)
Theorem a_page_fits_its_reply :
  forall limit empty after waiting,
    empty <= limit ->
    exists read rest, still_to_list before after (what_fits limit empty waiting) = read ++ rest
      /\ map fst read = page before limit empty after waiting
      /\ empty + list_sum (map snd read) + pred (length read) <= limit.
Proof.
  intros limit empty after waiting B. unfold page.
  generalize (still_to_list before after (what_fits limit empty waiting)) as items.
  assert (G : forall (items : waiting_list) used is_first, used <= limit ->
    exists read rest, items = read ++ rest /\ map fst read = fill limit used is_first items
      /\ used + list_sum (map snd read) + (if is_first then pred (length read) else length read) <= limit).
  { induction items as [|(one, size) others IH]; intros used is_first U; cbn [fill].
    - exists [], []. repeat split. destruct is_first; cbn; lia.
    - destruct (used + size + (if is_first then 0 else 1) <=? limit) eqn:T.
      + apply Nat.leb_le in T. destruct (IH _ false T) as (read & rest & E & M & Z). cbv beta iota in Z.
        exists ((one, size) :: read), rest. split; [rewrite E; reflexivity|]. split; [cbn [map fst]; f_equal; exact M|].
        change (list_sum (map snd ((one, size) :: read))) with (size + list_sum (map snd read)).
        cbn [length]. destruct is_first; cbv iota in *; lia.
      + exists [], ((one, size) :: others). repeat split. destruct is_first; cbn; lia. }
  intros items. exact (G items empty true B).
Qed.

End What_the_pages_show.
