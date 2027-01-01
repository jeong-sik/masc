(** The newsroom of a radio station.

    Publishers' feeds can bring the same article, each with its own headline,
    date and deadline. The station keeps one lead for an address. This says
    when a lead is new, when it is disputed and leaves the desk, which feed gets
    the credit, how long a story may be used, and what it can still become.
    Instants are numbers that are only compared with each other. *)

From Stdlib Require Import String List Bool Arith Lia.
Import ListNotations.

(** ---- Stories ---- *)

Inductive kind :=
| Bulletin
| Spot
| Pitch
| Schedule_note.

Inductive state :=
| Pending
| Approved
| Queued
| Aired
| Dismissed
| Expired.

(** Somebody can still take it. *)
Definition undecided (s : state) : bool :=
  match s with
  | Pending | Approved => true
  | Queued | Aired | Dismissed | Expired => false
  end.

Definition is_open (s : state) : bool :=
  match s with
  | Pending | Approved | Queued => true
  | Aired | Dismissed | Expired => false
  end.

Definition aired (s : state) : bool :=
  match s with
  | Aired => true
  | Pending | Approved | Queued | Dismissed | Expired => false
  end.

Definition airs (s : state) : bool :=
  match s with
  | Queued => true
  | Pending | Approved | Aired | Dismissed | Expired => false
  end.

(** Its piece is taken off, before or while it plays. *)
Definition stops (s : state) : bool :=
  match s with
  | Queued | Aired => true
  | Pending | Approved | Dismissed | Expired => false
  end.

(** What a presenter or the desk makes of a story. *)
Definition moves (to from : state) : bool :=
  undecided from
  && match to with
     | Approved | Queued | Aired | Dismissed => true
     | Pending | Expired => false
     end.

(** ---- Credit ---- *)

(** A feed that brought the article, and when its edition is over. *)
Record credit := {
  cr_source : string;
  cr_publisher : string;
  cr_until : nat
}.

Definition same_feed (a b : credit) : bool :=
  String.eqb (cr_source a) (cr_source b).

Definition one_of (names : list string) (c : credit) : bool :=
  existsb (String.eqb (cr_source c)) names.

Definition in_time (now : nat) (c : credit) : bool := now <? cr_until c.

Definition longer (best : option credit) (c : credit) : option credit :=
  match best with
  | Some b => if cr_until b <? cr_until c then Some c else Some b
  | None => Some c
  end.

Fixpoint longest (best : option credit) (others : list credit)
  : option credit :=
  match others with
  | [] => best
  | c :: rest => longest (longer best c) rest
  end.

(** Among the feeds that the channel takes now, the one that lasts longest. Its
    own feed keeps the credit when another one lasts just as long. Without a
    choice of feeds nothing changes. *)
Definition credited (allowed : option (list string)) (own : credit)
    (others : list credit) : option credit :=
  match allowed with
  | Some names =>
      longest (if one_of names own then Some own else None)
        (filter (one_of names) others)
  | None => Some own
  end.

(** ---- Deadlines ---- *)

Definition until_of (own : option credit) : option nat :=
  match own with
  | Some c => Some (cr_until c)
  | None => None
  end.

(** Only a bulletin gets old. One that no feed brought [lasts] so long. *)
Definition deadline (lasts : nat) (k : kind) (until : option nat)
    (created : nat) : option nat :=
  match k with
  | Bulletin =>
      match until with
      | Some t => Some t
      | None => Some (created + lasts)
      end
  | Spot | Pitch | Schedule_note => None
  end.

Definition over (now : nat) (instant : option nat) : bool :=
  match instant with
  | Some t => t <=? now
  | None => false
  end.

Record story := {
  st_kind : kind;
  st_state : state;
  st_created : nat;
  st_own : option credit;
  st_others : list credit   (* other feeds that brought it too *)
}.

Definition lapses (lasts now : nat) (own : option credit) (st : story) : bool :=
  over now (deadline lasts (st_kind st) (until_of own) (st_created st)).

(** How a story looks before the records say that it is over. *)
Definition seen (lasts now : nat) (allowed : option (list string)) (st : story)
  : state * option credit :=
  if is_open (st_state st)
  then match st_own st with
       | Some own =>
           match credited allowed own (st_others st) with
           | Some c =>
               if lapses lasts now (Some c) st
               then (Expired, Some c)
               else (st_state st, Some c)
           | None => (Dismissed, Some own)
           end
       | None =>
           if lapses lasts now None st
           then (Expired, None)
           else (st_state st, None)
       end
  else (st_state st, st_own st).

Inductive fate :=
| Stays
| Credited (to : credit)
| Ends.

(** When its deadline comes, another feed can still cover a story. *)
Definition retires (lasts now : nat) (allowed : option (list string))
    (st : story) : fate :=
  if is_open (st_state st) && lapses lasts now (st_own st) st
  then match st_own st with
       | Some own =>
           match credited allowed own (st_others st) with
           | Some c => if in_time now c then Credited c else Ends
           | None => Ends
           end
       | None => Ends
       end
  else Stays.

(** When the channel takes other feeds. *)
Definition follows (now : nat) (names : list string) (own : credit)
    (others : list credit) : fate :=
  match credited (Some names) own others with
  | Some c =>
      if in_time now c
      then if same_feed own c then Stays else Credited c
      else if one_of names own then Stays else Ends
  | None => Ends
  end.

(** A disputed article is given up when no feed that brought it is left. *)
Definition gives_up (names sources : list string) : bool :=
  negb (existsb (fun name => existsb (String.eqb name) sources) names).

(** ---- What the desk is offered ---- *)

Record lead := {
  ld_id : string;
  ld_state : state;
  ld_published : nat;
  ld_long : bool;          (* its address does not fit in the list *)
  ld_own : credit;
  ld_others : list credit
}.

Definition offered (now : nat) (allowed : option (list string)) (l : lead)
  : option credit :=
  if undecided (ld_state l) && (ld_published l <=? now)
  then match credited allowed (ld_own l) (ld_others l) with
       | Some c => if in_time now c then Some c else None
       | None => None
       end
  else None.

Definition without (name : string) (names : list string) : list string :=
  filter (fun other => negb (String.eqb name other)) names.

(** The first lead of each feed. An article of several feeds counts for one
    that has none yet. *)
Fixpoint one_each (now : nat) (names : list string) (leads : list lead)
  : list (lead * credit) :=
  match leads with
  | [] => []
  | l :: rest =>
      if ld_long l
      then one_each now names rest
      else match offered now (Some names) l with
           | Some c => (l, c) :: one_each now (without (cr_source c) names) rest
           | None => one_each now names rest
           end
  end.

(** The editor recommends an approved story for a while. *)
Record pick := {
  pk_editor : option string;
  pk_checked : nat;
  pk_from : nat;
  pk_until : nat
}.

Definition by_editor (editor : option string) (p : pick) : bool :=
  match pk_editor p with
  | Some name =>
      match editor with
      | Some wanted => String.eqb name wanted
      | None => false
      end
  | None => true
  end.

Definition recommended (now : nat) (editor : option string) (s : state)
    (p : pick) : bool :=
  match s with
  | Approved =>
      by_editor editor p && (pk_checked p <=? now) && (pk_from p <=? now)
      && (now <? pk_until p)
  | Pending | Queued | Aired | Dismissed | Expired => false
  end.

(** ---- Several copies of one article ---- *)

(** As one feed brings it. The blanks of the headline are single ones. *)
Record copy := {
  cp_credit : credit;
  cp_title : string;
  cp_published : nat
}.

Definition current (now : nat) (c : copy) : bool :=
  (cp_published c <=? now) && in_time now (cp_credit c).

Definition nobody (copies : list copy) : bool :=
  match copies with
  | [] => true
  | _ :: _ => false
  end.

Definition same_instant (times : list nat) : bool :=
  match times with
  | [] => true
  | t :: rest => forallb (Nat.eqb t) rest
  end.

Definition headline (copies : list copy) : option string :=
  match copies with
  | [] => None
  | c :: rest =>
      if forallb (fun d => String.eqb (cp_title c) (cp_title d)) rest
      then Some (cp_title c)
      else None
  end.

(** The headline of the current copies, when all copies have one date. *)
Definition agreed (times : list nat) (live : list copy) : option string :=
  if same_instant times then headline live else None.

(** An article whose copies differed when it first came. *)
Record dispute := {
  ds_published : nat;
  ds_withdrawn : bool
}.

(** The lead that the station has for the address. *)
Record standing := {
  sd_state : state;
  sd_held : bool;            (* disputed, and off the desk *)
  sd_title : string;
  sd_until : nat;
  sd_published : nat;
  sd_former : list string    (* the headlines that it replaced *)
}.

Inductive known :=
| Unknown
| First_disputed (d : dispute)
| Known (l : standing).

Inductive verdict :=
| Ignore
| Repeat             (* a feed lags behind with a former headline *)
| Correct            (* a story that was on the air changed *)
| Open_dispute
| Keep_dispute
| Hold (archive : bool)
| First
| Replace (archive : bool)
| Confirm.

Definition reissues (on_air complete : bool) (l : standing) : verdict :=
  if on_air && complete
  then Replace (negb (sd_held l))
  else Hold (negb (sd_held l)).

Definition rewrites (on_air complete : bool) (l : standing) (title : string)
  : verdict :=
  if String.eqb title (sd_title l)
  then if aired (sd_state l)
       then Ignore
       else if sd_held l
            then reissues on_air complete l
            else if on_air then Confirm else Ignore
  else if aired (sd_state l)
       then Correct
       else if existsb (String.eqb title) (sd_former l)
            then Repeat
            else reissues on_air complete l.

Definition revises (on_air complete : bool) (l : standing) (times : list nat)
    (live : list copy) : verdict :=
  match agreed (sd_published l :: times) live with
  | Some title => rewrites on_air complete l title
  | None =>
      if same_instant (sd_published l :: times) && nobody live
      then Ignore
      else if aired (sd_state l) then Correct else Hold (negb (sd_held l))
  end.

(** A finished reading can still acquire a correction after its deadline.
    The deadline continues to bind the desk and all disputed leads. *)
Definition usable (now : nat) (l : standing) : bool :=
  aired (sd_state l) ||
  ((sd_held l || is_open (sd_state l)) && (now <? sd_until l)).

(** What the copies of one address mean. [on_air]: a programme is on.
    [complete]: every feed of the channel answered. *)
Definition reconciles (now : nat) (on_air complete : bool) (k : known)
    (times : list nat) (live : list copy) : verdict :=
  match k with
  | Unknown =>
      if on_air && negb (nobody live)
      then match agreed times live with
           | Some _ => First
           | None => Open_dispute
           end
      else Ignore
  | First_disputed d =>
      if on_air && negb (nobody live) && negb (ds_withdrawn d)
      then match agreed (ds_published d :: times) live with
           | Some _ => if complete then First else Keep_dispute
           | None => Keep_dispute
           end
      else Ignore
  | Known l =>
      if usable now l then revises on_air complete l times live else Ignore
  end.

Definition judges (now : nat) (on_air complete : bool) (k : known)
    (copies : list copy) : verdict :=
  let heard := match k with
               | Known l => aired (sd_state l)
               | Unknown | First_disputed _ => false
               end in
  reconciles now on_air complete k (map cp_published copies)
    (filter (fun c => heard || current now c) copies).

Definition earlier (a b : nat) : nat := if a <=? b then a else b.

(** No feed gets more time than when it first brought the article. *)
Definition bounded (bounds : list credit) (c : credit) : credit :=
  match find (same_feed c) bounds with
  | Some b =>
      {| cr_source := cr_source c; cr_publisher := cr_publisher c;
         cr_until := earlier (cr_until b) (cr_until c) |}
  | None => c
  end.

(** The feeds that get the credit for a new headline. *)
Definition edition (now : nat) (own : credit) (others : list credit)
    (live : list copy) : list credit :=
  filter (in_time now)
    (map (bounded (own :: others)) (map cp_credit live)).

Definition another (own : credit) (published : nat) (c : copy) : bool :=
  negb (same_feed own (cp_credit c)) && (cp_published c =? published).

(** Other feeds that brought the same edition as this one. *)
Definition joins (own : credit) (published : nat) (live : list copy)
  : list credit :=
  map cp_credit (filter (another own published) live).

(** ---- Theorems: stories ---- *)

(** Only an approved story can be taken again. *)
Theorem a_story_is_taken_once : forall to from next,
  moves to from = true -> moves next to = true -> to = Approved.
Proof.
  intros to from next H Hn. unfold moves in H, Hn.
  destruct from, to;
    solve [reflexivity | discriminate H | discriminate Hn].
Qed.

Theorem what_ended_stays_ended : forall s,
  s = Dismissed \/ s = Expired ->
  (forall to, moves to s = false)
  /\ airs s = false /\ stops s = false /\ is_open s = false.
Proof.
  intros s H. destruct H as [H | H]; subst s;
    (split; [intros to; reflexivity |]);
    (split; [reflexivity |]); split; reflexivity.
Qed.

(** ---- Theorems: credit ---- *)

Lemma longer_means : forall best o,
  exists b, longer best o = Some b
    /\ (best = Some b \/ b = o)
    /\ cr_until o <= cr_until b
    /\ (forall x, best = Some x -> cr_until x <= cr_until b).
Proof.
  intros best o. unfold longer. destruct best as [x |].
  - destruct (cr_until x <? cr_until o) eqn:E.
    + apply Nat.ltb_lt in E. exists o.
      split; [reflexivity |]. split; [right; reflexivity |].
      split; [lia |]. intros y Hy. injection Hy as Hy. subst y. lia.
    + apply Nat.ltb_ge in E. exists x.
      split; [reflexivity |]. split; [left; reflexivity |].
      split; [exact E |]. intros y Hy. injection Hy as Hy. subst y. lia.
  - exists o. split; [reflexivity |]. split; [right; reflexivity |].
    split; [lia |]. intros y Hy. discriminate Hy.
Qed.

Lemma longest_means : forall others best c,
  longest best others = Some c ->
  (best = Some c \/ In c others)
  /\ (forall b, best = Some b -> cr_until b <= cr_until c)
  /\ (forall o, In o others -> cr_until o <= cr_until c).
Proof.
  induction others as [| o rest IH]; intros best c H.
  - change (best = Some c) in H. split; [left; exact H |]. split.
    + intros b Hb. rewrite H in Hb. injection Hb as Hb. subst b. lia.
    + intros o Ho. destruct Ho.
  - change (longest (longer best o) rest = Some c) in H.
    destruct (longer_means best o) as [b [Hl [Hor [Ho Hx]]]].
    rewrite Hl in H. apply IH in H. destruct H as [Hin [Hb Hr]].
    specialize (Hb b eq_refl). split; [| split].
    + destruct Hin as [Hin | Hin].
      * injection Hin as Hin. subst b.
        destruct Hor as [Hor | Hor]; [left; exact Hor |].
        right. left. symmetry. exact Hor.
      * right. right. exact Hin.
    + intros x Hs. apply Hx in Hs. lia.
    + intros y Hy. destruct Hy as [Hy | Hy].
      * subst y. lia.
      * apply Hr. exact Hy.
Qed.

Lemma longest_of_none : forall others best,
  longest best others = None -> best = None /\ others = [].
Proof.
  induction others as [| o rest IH]; intros best H.
  - change (best = None) in H. split; [exact H | reflexivity].
  - change (longest (longer best o) rest = None) in H.
    apply IH in H. destruct H as [H _].
    destruct (longer_means best o) as [b [Hl _]].
    rewrite Hl in H. discriminate H.
Qed.

Theorem a_credit_is_of_a_chosen_feed : forall names own others c,
  credited (Some names) own others = Some c ->
  one_of names c = true /\ (c = own \/ In c others).
Proof.
  intros names own others c H. unfold credited in H.
  apply longest_means in H. destruct H as [H _]. destruct H as [H | H].
  - destruct (one_of names own) eqn:E; [| discriminate H].
    injection H as H. subst c. split; [exact E | left; reflexivity].
  - apply filter_In in H. destruct H as [Hi Ho].
    split; [exact Ho | right; exact Hi].
Qed.

Theorem no_chosen_feed_lasts_longer : forall names own others c,
  credited (Some names) own others = Some c ->
  (one_of names own = true -> cr_until own <= cr_until c)
  /\ (forall o, In o others -> one_of names o = true ->
                cr_until o <= cr_until c).
Proof.
  intros names own others c H. unfold credited in H.
  apply longest_means in H. destruct H as [_ [Hb Hr]]. split.
  - intros E. apply Hb. rewrite E. reflexivity.
  - intros o Hi Ho. apply Hr. apply filter_In. split; assumption.
Qed.

(** A story that ends had no time left with any feed that the channel takes. *)
Theorem a_covered_story_does_not_end : forall now names own others c,
  follows now names own others = Ends ->
  c = own \/ In c others -> one_of names c = true -> cr_until c <= now.
Proof.
  intros now names own others c H Hc Ho. unfold follows in H.
  destruct (credited (Some names) own others) as [d |] eqn:E.
  - destruct (in_time now d) eqn:Eu.
    + destruct (same_feed own d); discriminate H.
    + unfold in_time in Eu. apply Nat.ltb_ge in Eu.
      apply no_chosen_feed_lasts_longer in E.
      destruct E as [Hown Hothers]. destruct Hc as [Hc | Hc].
      * subst c. apply Hown in Ho. lia.
      * specialize (Hothers c Hc Ho). lia.
  - unfold credited in E. apply longest_of_none in E.
    destruct E as [Hown Hothers]. destruct Hc as [Hc | Hc].
    + subst c. rewrite Ho in Hown. discriminate Hown.
    + assert (Hin : In c (filter (one_of names) others))
        by (apply filter_In; split; assumption).
      rewrite Hothers in Hin. destruct Hin.
Qed.

(** ---- Theorems: deadlines ---- *)

Theorem an_open_bulletin_is_in_time : forall lasts now allowed st s c,
  seen lasts now allowed st = (s, c) -> is_open s = true ->
  st_kind st = Bulletin ->
  match c with
  | Some x => now < cr_until x
  | None => now < st_created st + lasts
  end.
Proof.
  intros lasts now allowed st s c H Ho Hk. unfold seen in H.
  destruct (is_open (st_state st)) eqn:Eo.
  - destruct (st_own st) as [own |].
    + destruct (credited allowed own (st_others st)) as [d |].
      * destruct (lapses lasts now (Some d) st) eqn:El.
        -- injection H as Hs Hc. subst s. discriminate Ho.
        -- injection H as Hs Hc. subst c. unfold lapses in El.
           rewrite Hk in El. unfold deadline, until_of, over in El.
           apply Nat.leb_gt in El. exact El.
      * injection H as Hs Hc. subst s. discriminate Ho.
    + destruct (lapses lasts now None st) eqn:El.
      * injection H as Hs Hc. subst s. discriminate Ho.
      * injection H as Hs Hc. subst c. unfold lapses in El.
        rewrite Hk in El. unfold deadline, until_of, over in El.
        apply Nat.leb_gt in El. exact El.
  - injection H as Hs Hc. subst s. rewrite Eo in Ho. discriminate Ho.
Qed.

Theorem a_lead_is_offered_in_time : forall now allowed l c,
  offered now allowed l = Some c ->
  undecided (ld_state l) = true /\ ld_published l <= now /\ now < cr_until c.
Proof.
  intros now allowed l c H. unfold offered in H.
  destruct (undecided (ld_state l) && (ld_published l <=? now)) eqn:E;
    [| discriminate H].
  apply andb_true_iff in E. destruct E as [Es Ep]. apply Nat.leb_le in Ep.
  destruct (credited allowed (ld_own l) (ld_others l)) as [d |];
    [| discriminate H].
  destruct (in_time now d) eqn:Eu; [| discriminate H].
  unfold in_time in Eu. apply Nat.ltb_lt in Eu. injection H as H. subst d.
  split; [exact Es |]. split; [exact Ep | exact Eu].
Qed.

(** ---- Theorems: one lead for each feed ---- *)

Lemma an_offer_names_its_feed : forall now names l c,
  offered now (Some names) l = Some c -> In (cr_source c) names.
Proof.
  intros now names l c H. unfold offered in H.
  destruct (undecided (ld_state l) && (ld_published l <=? now));
    [| discriminate H].
  destruct (credited (Some names) (ld_own l) (ld_others l)) as [d |] eqn:Ec;
    [| discriminate H].
  destruct (in_time now d); [| discriminate H].
  injection H as H. subst d.
  apply a_credit_is_of_a_chosen_feed in Ec. destruct Ec as [Ec _].
  unfold one_of in Ec. apply existsb_exists in Ec.
  destruct Ec as [name [Hin He]]. apply String.eqb_eq in He.
  rewrite He. exact Hin.
Qed.

Definition feed_of (offer : lead * credit) : string := cr_source (snd offer).

Lemma the_offers_name_these_feeds : forall now leads names name,
  In name (map feed_of (one_each now names leads)) -> In name names.
Proof.
  intros now leads. induction leads as [| l rest IH]; intros names name H.
  - destruct H.
  - cbn [one_each] in H. destruct (ld_long l).
    + apply IH. exact H.
    + destruct (offered now (Some names) l) as [c |] eqn:E.
      * cbn [map In] in H. destruct H as [H | H].
        -- subst name. exact (an_offer_names_its_feed now names l c E).
        -- apply IH in H. unfold without in H. apply filter_In in H.
           destruct H as [H _]. exact H.
      * apply IH. exact H.
Qed.

Theorem no_feed_is_offered_twice : forall now leads names,
  NoDup (map feed_of (one_each now names leads)).
Proof.
  intros now leads. induction leads as [| l rest IH]; intros names.
  - cbn. constructor.
  - cbn [one_each]. destruct (ld_long l); [apply IH |].
    destruct (offered now (Some names) l) as [c |]; [| apply IH].
    cbn [map]. constructor; [| apply IH].
    intros H. apply the_offers_name_these_feeds in H.
    unfold without in H. apply filter_In in H. destruct H as [_ H].
    change (negb (String.eqb (cr_source c) (cr_source c)) = true) in H.
    rewrite String.eqb_refl in H. discriminate H.
Qed.

(** ---- Theorems: several copies ---- *)

Lemma one_instant : forall times,
  same_instant times = true ->
  forall a b, In a times -> In b times -> a = b.
Proof.
  intros times H a b Ha Hb. destruct times as [| t rest]; [destruct Ha |].
  assert (All : forall x, In x (t :: rest) -> x = t).
  { intros x Hx. destruct Hx as [Hx | Hx]; [symmetry; exact Hx |].
    pose proof (proj1 (forallb_forall (Nat.eqb t) rest) H x Hx) as He.
    apply Nat.eqb_eq in He. symmetry. exact He. }
  rewrite (All a Ha), (All b Hb). reflexivity.
Qed.

Lemma one_headline : forall copies title,
  headline copies = Some title ->
  forall c, In c copies -> cp_title c = title.
Proof.
  intros copies title H c Hc. destruct copies as [| d rest]; [destruct Hc |].
  unfold headline in H.
  destruct (forallb (fun e => String.eqb (cp_title d) (cp_title e)) rest)
    eqn:E; [| discriminate H].
  injection H as H. destruct Hc as [Hc | Hc].
  - subst c. exact H.
  - pose proof (proj1 (forallb_forall _ rest) E c Hc) as He.
    cbn beta in He. apply String.eqb_eq in He. rewrite <- He. exact H.
Qed.

Lemma agreement : forall times live title,
  agreed times live = Some title ->
  same_instant times = true /\ headline live = Some title.
Proof.
  intros times live title H. unfold agreed in H.
  destruct (same_instant times); [| discriminate H].
  split; [reflexivity | exact H].
Qed.

Definition issues (v : verdict) : bool :=
  match v with
  | First | Replace _ => true
  | Ignore | Repeat | Correct | Open_dispute | Keep_dispute | Hold _
  | Confirm => false
  end.

Lemma who_agreed : forall now on_air complete k times live,
  issues (reconciles now on_air complete k times live) = true ->
  exists before title, agreed (before ++ times) live = Some title.
Proof.
  intros now on_air complete k times live H. unfold reconciles in H.
  destruct k as [| d | l].
  - destruct (on_air && negb (nobody live)); [| discriminate H].
    destruct (agreed times live) as [title |] eqn:E; [| discriminate H].
    exists [], title. exact E.
  - destruct (on_air && negb (nobody live) && negb (ds_withdrawn d));
      [| discriminate H].
    destruct (agreed (ds_published d :: times) live) as [title |] eqn:E;
      [| discriminate H].
    exists [ds_published d], title. exact E.
  - destruct (usable now l); [| discriminate H]. unfold revises in H.
    destruct (agreed (sd_published l :: times) live) as [title |] eqn:E.
    + exists [sd_published l], title. exact E.
    + destruct (same_instant (sd_published l :: times) && nobody live);
        [discriminate H |].
      destruct (aired (sd_state l)); discriminate H.
Qed.

(** A new headline goes to the desk only when all copies have one date and the
    current ones one headline. *)
Theorem a_new_headline_is_agreed_on : forall now on_air complete k copies,
  issues (judges now on_air complete k copies) = true ->
  (forall c d, In c copies -> In d copies -> cp_published c = cp_published d)
  /\ (forall c d, In c copies -> In d copies ->
        current now c = true -> current now d = true ->
        cp_title c = cp_title d).
Proof.
  intros now on_air complete k copies H. unfold judges in H.
  apply who_agreed in H. destruct H as [before [title H]].
  apply agreement in H. destruct H as [Hi Hh]. split.
  - intros c d Hc Hd. apply (one_instant _ Hi); apply in_or_app; right;
      apply in_map; assumption.
  - intros c d Hc Hd Ec Ed.
    assert (Tc : cp_title c = title)
      by (apply (one_headline _ _ Hh); apply filter_In; split; [exact Hc |];
          apply Bool.orb_true_iff; right; exact Ec).
    assert (Td : cp_title d = title)
      by (apply (one_headline _ _ Hh); apply filter_In; split; [exact Hd |];
          apply Bool.orb_true_iff; right; exact Ed).
    rewrite Tc, Td. reflexivity.
Qed.

(** All observed copies count for an aired report, even when both the
    original and the new copies are too old to put on the air. *)
Theorem an_aired_story_checks_every_copy : forall now on_air complete l copies,
  sd_state l = Aired ->
  judges now on_air complete (Known l) copies =
  revises on_air complete l (map cp_published copies) copies.
Proof.
  intros now on_air complete l copies H.
  unfold judges. cbv beta iota zeta. rewrite H.
  assert (All : filter (fun c => aired Aired || current now c) copies = copies).
  { induction copies as [| c rest IH]; [reflexivity |].
    cbn [filter aired orb]. f_equal. exact IH. }
  rewrite All. unfold reconciles, usable. rewrite H. reflexivity.
Qed.

(** The recorded edition is the comparison point. Even a feed reverting
    to a headline replaced before broadcast must leave a discrepancy. *)
Theorem a_changed_copy_marks_the_aired_story : forall now on_air complete l copies c,
  sd_state l = Aired -> In c copies ->
  (cp_title c <> sd_title l \/ cp_published c <> sd_published l) ->
  judges now on_air complete (Known l) copies = Correct.
Proof.
  intros now on_air complete l copies c Ha Hc Hdiff.
  rewrite (an_aired_story_checks_every_copy _ _ _ _ _ Ha).
  unfold revises.
  destruct (agreed (sd_published l :: map cp_published copies) copies) as [title |] eqn:E.
  - apply agreement in E. destruct E as [Hi Hh].
    unfold rewrites. rewrite Ha.
    destruct (String.eqb title (sd_title l)) eqn:Et; [| reflexivity].
    apply String.eqb_eq in Et. exfalso. destruct Hdiff as [Ht | Hp].
    + apply Ht. rewrite (one_headline _ _ Hh c Hc). exact Et.
    + apply Hp. apply (one_instant _ Hi).
      * right. apply in_map. exact Hc.
      * left. reflexivity.
  - assert (Has : nobody copies = false).
    { destruct copies; [destruct Hc | reflexivity]. }
    rewrite Has, Bool.andb_false_r, Ha. reflexivity.
Qed.

(** What listeners heard is not taken back, only marked as corrected. *)
Theorem an_aired_story_stays : forall now on_air complete l times live,
  sd_state l = Aired ->
  In (reconciles now on_air complete (Known l) times live)
    [Ignore; Correct].
Proof.
  intros now on_air complete l times live H. unfold reconciles.
  destruct (usable now l); [| left; reflexivity]. unfold revises.
  destruct (agreed (sd_published l :: times) live) as [title |].
  - unfold rewrites. rewrite H.
    destruct (String.eqb title (sd_title l)); [left | right; left]; reflexivity.
  - destruct (same_instant (sd_published l :: times) && nobody live);
      [left; reflexivity |].
    rewrite H. right. left. reflexivity.
Qed.

(** The desk closed it, or its time is over. *)
Theorem a_closed_story_stays_closed : forall now on_air complete l times live,
  sd_held l = false -> sd_state l = Dismissed \/ sd_state l = Expired ->
  reconciles now on_air complete (Known l) times live = Ignore.
Proof.
  intros now on_air complete l times live Hh Hs.
  unfold reconciles, usable. rewrite Hh.
  destruct Hs as [Hs | Hs]; rewrite Hs; reflexivity.
Qed.

Theorem a_dispute_ends_with_every_feed :
  forall now on_air complete d times live,
    reconciles now on_air complete (First_disputed d) times live = First ->
    complete = true /\ ds_withdrawn d = false.
Proof.
  intros now on_air complete d times live H. unfold reconciles in H.
  destruct (on_air && negb (nobody live) && negb (ds_withdrawn d)) eqn:E;
    [| discriminate H].
  apply andb_true_iff in E. destruct E as [_ E]. apply negb_true_iff in E.
  destruct (agreed (ds_published d :: times) live); [| discriminate H].
  destruct complete; [| discriminate H]. split; [reflexivity | exact E].
Qed.

(** A lagging feed cannot bring a headline back that the station replaced. *)
Theorem a_former_headline_does_not_return :
  forall now on_air complete l times live archive,
    reconciles now on_air complete (Known l) times live = Replace archive ->
    complete = true
    /\ (forall c, In c live ->
          cp_title c = sd_title l
          \/ existsb (String.eqb (cp_title c)) (sd_former l) = false).
Proof.
  intros now on_air complete l times live archive H. unfold reconciles in H.
  destruct (usable now l); [| discriminate H]. unfold revises in H.
  destruct (agreed (sd_published l :: times) live) as [title |] eqn:E.
  - apply agreement in E. destruct E as [_ Hh].
    unfold rewrites, reissues in H.
    destruct (String.eqb title (sd_title l)) eqn:Et.
    + apply String.eqb_eq in Et. split.
      * destruct (aired (sd_state l)); [discriminate H |].
        destruct (sd_held l), on_air, complete;
          solve [reflexivity | discriminate H].
      * intros c Hc. left. rewrite <- Et.
        exact (one_headline _ _ Hh c Hc).
    + destruct (aired (sd_state l)); [discriminate H |].
      destruct (existsb (String.eqb title) (sd_former l)) eqn:Ef;
        [discriminate H |].
      split.
      * destruct on_air, complete; solve [reflexivity | discriminate H].
      * intros c Hc. right. rewrite (one_headline _ _ Hh c Hc). exact Ef.
  - destruct (same_instant (sd_published l :: times) && nobody live);
      [discriminate H |].
    destruct (aired (sd_state l)); discriminate H.
Qed.

Theorem a_new_edition_gets_no_more_time : forall now own others live c b,
  In c (edition now own others live) ->
  find (same_feed c) (own :: others) = Some b ->
  now < cr_until c /\ cr_until c <= cr_until b.
Proof.
  intros now own others live c b H Hb. unfold edition in H.
  apply filter_In in H. destruct H as [H Hn].
  unfold in_time in Hn. apply Nat.ltb_lt in Hn.
  split; [exact Hn |].
  apply in_map_iff in H. destruct H as [d [Hd _]]. unfold bounded in Hd.
  destruct (find (same_feed d) (own :: others)) as [e |] eqn:E.
  - subst c. change (find (same_feed d) (own :: others) = Some b) in Hb.
    rewrite E in Hb. injection Hb as Hb. subst e.
    cbn [cr_until]. unfold earlier.
    destruct (cr_until b <=? cr_until d) eqn:El; [lia |].
    apply Nat.leb_gt in El. lia.
  - subst c. rewrite E in Hb. discriminate Hb.
Qed.

(** ---- Reading a sentence of the station's own ---- *)

(** The caller looks at [seen] first. A publisher's lead always belongs to
    a presenter, even after approval. So does any story that a script keeps.
    The headline and body are deliberately not inputs to this function. *)
Definition station_words (st : story) (staff held : bool)
    (words : option string) : option string :=
  match st_kind st, st_state st, st_own st with
  | Bulletin, Approved, None => if staff && negb held then words else None
  | _, _, _ => None
  end.

Theorem the_station_reads_only_its_own_approved_sentence :
  forall st staff held words sentence,
    station_words st staff held words = Some sentence ->
    st_kind st = Bulletin /\ st_state st = Approved /\ st_own st = None /\
    staff = true /\ held = false /\ words = Some sentence.
Proof.
  intros [k s at' own others] staff held words sentence.
  destruct k, s, own; cbn; try discriminate.
  destruct staff, held; cbn; try discriminate. intros H. repeat split; exact H.
Qed.

Theorem a_presenters_script_keeps_the_story :
  forall st staff words, station_words st staff true words = None.
Proof.
  intros [k s at' own others] staff words.
  destruct k, s, own; cbn; try reflexivity. destruct staff; reflexivity.
Qed.

(** A recording is current only for the very same sentence, language,
    voice and file. A recording which is merely too long must not be
    commissioned again. A missing or superseded one may be replaced. *)
Inductive reading := Read_now | Record_again | Leave_out.

Definition reading_for (ready fits may_record : bool) : reading :=
  if ready then if fits then Read_now else Leave_out
  else if may_record then Record_again else Leave_out.

Theorem the_voice_and_time_must_both_agree :
  forall ready fits may_record,
    reading_for ready fits may_record = Read_now <->
    ready = true /\ fits = true.
Proof.
  intros ready fits may_record. destruct ready, fits, may_record; cbn; intuition discriminate.
Qed.

Theorem only_a_missing_recording_needs_a_voice :
  forall ready fits may_record,
    reading_for ready fits may_record = Record_again <->
    ready = false /\ may_record = true.
Proof.
  intros ready fits may_record. destruct ready, fits, may_record; cbn; intuition discriminate.
Qed.

(** Yesterday's credit cannot be changed by a new edition or by a
    different publisher of the same article. This is a listening note,
    never permission to broadcast the story again. *)
Definition current_notice (whole fresh : bool) := whole && fresh.

Definition as_aired (names : list string) (now : nat) (whole checked corrected : bool)
    (original : credit) :=
  current_notice whole (in_time now original) && one_of names original &&
  checked && negb corrected.

Theorem an_interrupted_or_expired_notice_is_not_current :
  forall whole fresh, current_notice whole fresh = true <->
    whole = true /\ fresh = true.
Proof. intros. apply andb_true_iff. Qed.

Theorem the_original_credit_must_still_belong_to_the_channel :
  forall names now whole checked corrected original,
    as_aired names now whole checked corrected original = true <->
    whole = true /\ in_time now original = true /\ one_of names original = true /\
    checked = true /\ corrected = false.
Proof.
  intros. unfold as_aired, current_notice.
  rewrite !andb_true_iff, negb_true_iff. tauto.
Qed.

Theorem a_correction_retires_the_words_that_were_heard :
  forall names now whole checked original,
    as_aired names now whole checked true original = false.
Proof. intros. unfold as_aired. apply andb_false_r. Qed.

(** A stored credit can remain on an expired or dismissed edition.
    Only the effective state grants permission to read the copy. *)
Inductive publication :=
| Retired_copy
| Not_yet_published
| May_read.

Definition for_script (same published : bool) (effective : state) : publication :=
  if same && undecided effective then
    if published then May_read else Not_yet_published
  else Retired_copy.

Theorem a_reading_requires_its_published_edition : forall same published effective,
    for_script same published effective = May_read <->
    same = true /\ published = true /\ undecided effective = true.
Proof.
  intros same published effective. unfold for_script.
  destruct same, published, (undecided effective); simpl; intuition congruence.
Qed.

Theorem a_credit_cannot_reopen_a_closed_edition : forall same published effective,
    undecided effective = false -> for_script same published effective = Retired_copy.
Proof. intros same published effective H. unfold for_script. rewrite H, andb_false_r. reflexivity. Qed.

Theorem an_unpublished_story_can_still_wait : forall s,
    undecided s = true -> for_script true false s = Not_yet_published.
Proof. intros s H. unfold for_script. rewrite H. reflexivity. Qed.
