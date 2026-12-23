(** Which events of a song sound in the next frames, and where the song is then.

    The sound thread asks for a few frames at a time. The song can be slowed
    down, a part of it can repeat, and a bar can be counted before it starts.
    Whatever is asked, every event that is passed sounds once, on its own frame,
    and a repeat neither waits nor drifts.

    Time is counted in frames of the song at full speed. The caller turns ticks
    into frames, keeps the events, and plays the ones that a piece names.

    Design: docs/rfc/RFC-music-plays-through-a-player-of-our-own.md §4. *)

From Stdlib Require Import Arith Bool List Lia.
Import ListNotations.

(** ---- What is played ---- *)

(** A speed is a number out of this. At [full_speed] a frame that is heard is a
    frame of the song. *)
Definition full_speed : nat := 100.

(** A lane is a line of events with an end: the song, or the bar that is counted
    before it. [onward] says where to go on when the end is reached, and nothing
    where the music is over. *)
Record plan (lane : Type) := {
  time : lane -> nat -> nat;
  count : lane -> nat;
  goal : lane -> nat;
  onward : lane -> option (lane * nat);
  speed : nat
}.
Arguments time {lane} _ _ _.
Arguments count {lane} _ _.
Arguments goal {lane} _ _.
Arguments onward {lane} _ _.
Arguments speed {lane} _.

(** [whole] and [part] are the place in the lane: frames, and hundredths of the
    next one. [waiting] says that the events of this frame have not sounded yet.
    [next] is the first event that has not. *)
Record place (lane : Type) := {
  on : lane;
  whole : nat;
  part : nat;
  waiting : bool;
  next : nat
}.
Arguments on {lane} _.
Arguments whole {lane} _.
Arguments part {lane} _.
Arguments waiting {lane} _.
Arguments next {lane} _.

(** Events [first] up to but not including [last] sound [offset] frames after
    the first frame that was asked for. *)
Record piece (lane : Type) := {
  offset : nat;
  from_lane : lane;
  first : nat;
  last : nat
}.
Arguments offset {lane} _.
Arguments from_lane {lane} _.
Arguments first {lane} _.
Arguments last {lane} _.

(** ---- Finding an event ---- *)

(** The first event from [i] on that does not lie before [w]. *)
Fixpoint scan (t : nat -> nat) (w left i : nat) : nat :=
  match left with
  | 0 => i
  | S left' => if t i <? w then scan t w left' (S i) else i
  end.

(** The same among all events, by halving. *)
Fixpoint search (t : nat -> nat) (w fuel low high : nat) : nat :=
  match fuel with
  | 0 => low
  | S fuel' =>
      if low <? high then
        let middle := low + Nat.div2 (high - low) in
        if t middle <? w then search t w fuel' (S middle) high
        else search t w fuel' low middle
      else low
  end.

Definition first_from {lane} (p : plan lane) (l : lane) (w : nat) : nat :=
  search (time p l) w (count p l) 0 (count p l).

(** ---- One frame ---- *)

(** The end of the events that are due where the place is. *)
Definition due {lane} (p : plan lane) (s : place lane) : nat :=
  if waiting s
  then scan (time p (on s)) (S (whole s)) (count p (on s) - next s) (next s)
  else next s.

Definition push {lane} (o : nat) (s : place lane) (j : nat)
    (pieces : list (piece lane)) : list (piece lane) :=
  if next s <? j
  then {| offset := o; from_lane := on s; first := next s; last := j |} :: pieces
  else pieces.

Definition arrive {lane} (p : plan lane) (l : lane) (rest : nat)
    : option (place lane) :=
  match onward p l with
  | None => None
  | Some (l', w) =>
      Some {| on := l'; whole := w; part := rest; waiting := true;
              next := first_from p l' w |}
  end.

(** Goes on by one frame that is heard, with [j] as the first event to come. *)
Definition move {lane} (p : plan lane) (s : place lane) (j : nat)
    : option (place lane) :=
  let total := part s + speed p in
  if total <? full_speed
  then Some {| on := on s; whole := whole s; part := total; waiting := false;
               next := j |}
  else if S (whole s) <? goal p (on s)
  then Some {| on := on s; whole := S (whole s); part := total - full_speed;
               waiting := true; next := j |}
  else arrive p (on s) (total - full_speed).

(** The plain meaning: frame after frame, what is due sounds and the place goes
    on. The newest piece comes first. *)
Fixpoint frames {lane} (p : plan lane) (n o : nat) (s : place lane)
    (pieces : list (piece lane)) : list (piece lane) * option (place lane) :=
  match n with
  | 0 => (pieces, Some s)
  | S n' =>
      let j := due p s in
      match move p s j with
      | None => (push o s j pieces, None)
      | Some s' => frames p n' (S o) s' (push o s j pieces)
      end
  end.

(** ---- Many frames at once ---- *)

(** The place [n] frames on, when nothing lies between. *)
Definition glided {lane} (p : plan lane) (s : place lane) (j n : nat)
    : place lane :=
  let total := part s + n * speed p in
  {| on := on s;
     whole := whole s + total / full_speed;
     part := total mod full_speed;
     waiting := total mod full_speed <? speed p;
     next := j |}.

(** Where something happens next: an event, or the end of the lane. *)
Definition stop {lane} (p : plan lane) (l : lane) (j : nat) : nat :=
  if j <? count p l then Nat.min (time p l j) (goal p l) else goal p l.

(** The frames that are heard until the place has gone on by [gap] frames of the
    song. *)
Definition frames_to (gap rest pace : nat) : nat :=
  (gap * full_speed - rest + (pace - 1)) / pace.

(** What the sound thread calls. It goes from one event to the next. *)
Fixpoint advance {lane} (p : plan lane) (fuel left o : nat) (s : place lane)
    (pieces : list (piece lane)) : list (piece lane) * option (place lane) :=
  match fuel with
  | 0 => (pieces, Some s)
  | S fuel' =>
      if left =? 0 then (pieces, Some s)
      else
        let j := due p s in
        let sounded := push o s j pieces in
        let there := stop p (on s) j in
        let gap := there - whole s in
        (* One frame goes on by one at most. This also keeps the numbers of
           [frames_to] small. *)
        if left <? gap then (sounded, Some (glided p s j left))
        else
          let k := frames_to gap (part s) (speed p) in
          if left <? k then (sounded, Some (glided p s j left))
          else
            let rest := part s + k * speed p - gap * full_speed in
            if there <? goal p (on s)
            then advance p fuel' (left - k) (o + k)
                   {| on := on s; whole := there; part := rest;
                      waiting := true; next := j |} sounded
            else
              match arrive p (on s) rest with
              | None => (sounded, None)
              | Some s' => advance p fuel' (left - k) (o + k) s' sounded
              end
  end.

(** The next [n] frames, the earliest piece first. *)
Definition play {lane} (p : plan lane) (n : nat) (s : place lane)
    : list (piece lane) * option (place lane) :=
  let (pieces, s') := advance p n n 0 s [] in (rev pieces, s').

(** ---- Starting, and changing the plan ---- *)

Definition start_at {lane} (p : plan lane) (l : lane) (w : nat) : place lane :=
  {| on := l; whole := w; part := 0; waiting := true;
     next := first_from p l w |}.

(** The same place under another plan: another speed, another repeat, or a song
    that was edited. What has sounded on this frame does not sound again. *)
Definition resume {lane} (p : plan lane) (s : place lane)
    : option (place lane) :=
  if whole s <? goal p (on s)
  then Some {| on := on s; whole := whole s; part := part s;
               waiting := waiting s;
               next := first_from p (on s)
                         (if waiting s then whole s else S (whole s)) |}
  else arrive p (on s) (part s).

(** ---- What holds of a plan and of a place ---- *)

Definition plan_ok {lane} (p : plan lane) : Prop :=
  0 < speed p <= full_speed /\
  (forall l l' w, onward p l = Some (l', w) -> w < goal p l') /\
  (forall l i j, i <= j -> j < count p l -> time p l i <= time p l j).

(** [r] is where the events before [w] end. *)
Definition splits (t : nat -> nat) (n w r : nat) : Prop :=
  r <= n /\ (forall i, i < r -> t i < w) /\ (forall i, r <= i < n -> w <= t i).

Definition place_ok {lane} (p : plan lane) (s : place lane) : Prop :=
  whole s < goal p (on s) /\ part s < full_speed /\
  splits (time p (on s)) (count p (on s))
    (if waiting s then whole s else S (whole s)) (next s).

(** ---- Finding is right ---- *)

Lemma splits_same : forall t n w r r',
  splits t n w r -> splits t n w r' -> r = r'.
Proof.
  intros t n w r r' (Hr & Hb & Ha) (Hr' & Hb' & Ha').
  destruct (Nat.lt_trichotomy r r') as [H | [H | H]].
  - specialize (Hb' r H). specialize (Ha r ltac:(lia)). lia.
  - exact H.
  - specialize (Hb r' H). specialize (Ha' r' ltac:(lia)). lia.
Qed.

Lemma scan_splits : forall t n w left i,
  (forall a b, a <= b -> b < n -> t a <= t b) ->
  left = n - i -> i <= n -> (forall a, a < i -> t a < w) ->
  splits t n w (scan t w left i).
Proof.
  intros t n w left. induction left as [| left IH]; intros i Hmono Hleft Hi Hb.
  - simpl. repeat split; [lia | exact Hb | lia].
  - simpl. destruct (Nat.ltb_spec (t i) w) as [Hlt | Hge].
    + apply IH; try lia; try exact Hmono.
      intros a Ha. destruct (Nat.eq_dec a i) as [-> | Hne]; [exact Hlt |].
      apply Hb. lia.
    + repeat split; [exact Hi | exact Hb |].
      intros a Ha. pose proof (Hmono i a ltac:(lia) ltac:(lia)). lia.
Qed.

Lemma scan_from : forall t w left i, i <= scan t w left i.
Proof.
  intros t w left. induction left as [| left IH]; intros i; simpl; [lia |].
  destruct (t i <? w); [| lia]. specialize (IH (S i)). lia.
Qed.

Lemma search_splits : forall t n w fuel low high,
  (forall a b, a <= b -> b < n -> t a <= t b) ->
  low <= high <= n -> high - low <= fuel ->
  (forall a, a < low -> t a < w) ->
  (forall a, high <= a < n -> w <= t a) ->
  splits t n w (search t w fuel low high).
Proof.
  intros t n w fuel. induction fuel as [| fuel IH];
    intros low high Hmono Hbound Hfuel Hb Ha.
  - simpl. repeat split; [lia | exact Hb |]. intros a H. apply Ha. lia.
  - simpl. destruct (Nat.ltb_spec low high) as [Hlt | Hge].
    + pose proof (Nat.lt_div2 (high - low) ltac:(lia)) as Hhalf.
      set (middle := low + Nat.div2 (high - low)) in *.
      assert (Hmid : low <= middle < high) by (unfold middle; lia).
      clearbody middle.
      destruct (Nat.ltb_spec (t middle) w) as [Hm | Hm].
      * apply IH; try lia; try exact Hmono; try exact Ha.
        intros a H. pose proof (Hmono a middle ltac:(lia) ltac:(lia)). lia.
      * apply IH; try lia; try exact Hmono; try exact Hb.
        intros a H. pose proof (Hmono middle a ltac:(lia) ltac:(lia)). lia.
    + repeat split; [lia | exact Hb |]. intros a H. apply Ha. lia.
Qed.

Lemma first_from_splits : forall lane (p : plan lane) l w,
  plan_ok p -> splits (time p l) (count p l) w (first_from p l w).
Proof.
  intros lane p l w (_ & _ & Hmono). unfold first_from.
  apply search_splits; try lia. intros a b. apply Hmono.
Qed.

Lemma due_splits : forall lane (p : plan lane) s,
  plan_ok p -> place_ok p s ->
  splits (time p (on s)) (count p (on s)) (S (whole s)) (due p s).
Proof.
  intros lane p s (_ & _ & Hmono) (_ & _ & Hs). unfold due.
  destruct (waiting s); [| exact Hs].
  destruct Hs as (Hn & Hb & _).
  apply scan_splits; try lia.
  - intros a b. apply Hmono.
  - intros a Ha. specialize (Hb a Ha). lia.
Qed.

Lemma due_from : forall lane (p : plan lane) s, next s <= due p s.
Proof.
  intros lane p s. unfold due. destruct (waiting s); [apply scan_from | lia].
Qed.

(** ---- A place stays a place ---- *)

Lemma arrive_ok : forall lane (p : plan lane) l rest s,
  plan_ok p -> rest < full_speed -> arrive p l rest = Some s -> place_ok p s.
Proof.
  intros lane p l rest s Hp Hrest H. unfold arrive in H.
  destruct (onward p l) as [[l' w] |] eqn:E; [| discriminate].
  injection H as <-. unfold place_ok. simpl.
  split; [| split; [exact Hrest | apply first_from_splits; exact Hp]].
  destruct Hp as (_ & Hon & _). exact (Hon _ _ _ E).
Qed.

Lemma splits_next : forall t n w r,
  splits t n (S w) r -> splits t n (if true then S w else w) r.
Proof. intros t n w r H. exact H. Qed.

Theorem move_keeps_the_place : forall lane (p : plan lane) s s',
  plan_ok p -> place_ok p s -> move p s (due p s) = Some s' -> place_ok p s'.
Proof.
  intros lane p s s' Hp Hs H.
  pose proof (due_splits _ p s Hp Hs) as Hdue.
  destruct Hs as (Hw & Hpart & _).
  pose proof Hp as ((Hslow & Hfast) & _ & _).
  unfold move in H.
  destruct (Nat.ltb_spec (part s + speed p) full_speed) as [Ht | Ht].
  - injection H as <-. unfold place_ok. simpl.
    split; [exact Hw | split; [exact Ht | exact Hdue]].
  - destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))) as [Hg | Hg].
    + injection H as <-. unfold place_ok. simpl.
      split; [exact Hg | split; [lia | exact Hdue]].
    + apply (arrive_ok _ p (on s) (part s + speed p - full_speed) s' Hp); [lia |].
      exact H.
Qed.

Theorem start_is_a_place : forall lane (p : plan lane) l w,
  plan_ok p -> w < goal p l -> place_ok p (start_at p l w).
Proof.
  intros lane p l w Hp Hw. unfold place_ok, start_at. simpl.
  split; [exact Hw | split; [unfold full_speed; lia |]].
  apply first_from_splits. exact Hp.
Qed.

Theorem resume_is_a_place : forall lane (p : plan lane) s s',
  plan_ok p -> part s < full_speed -> resume p s = Some s' -> place_ok p s'.
Proof.
  intros lane p s s' Hp Hpart H. unfold resume in H.
  destruct (Nat.ltb_spec (whole s) (goal p (on s))) as [Hw | Hw].
  - injection H as <-. unfold place_ok. simpl.
    split; [exact Hw | split; [exact Hpart |]].
    apply first_from_splits. exact Hp.
  - exact (arrive_ok _ p _ _ _ Hp Hpart H).
Qed.

(** ---- Many frames at once are the same as one after another ---- *)

Lemma frames_more : forall lane (p : plan lane) a b o s pieces,
  frames p (a + b) o s pieces =
  match frames p a o s pieces with
  | (pieces', None) => (pieces', None)
  | (pieces', Some s') => frames p b (o + a) s' pieces'
  end.
Proof.
  intros lane p a. induction a as [| a IH]; intros b o s pieces.
  - simpl. rewrite Nat.add_0_r. reflexivity.
  - simpl. destruct (move p s (due p s)) as [s' |]; [| reflexivity].
    rewrite IH. replace (S o + a) with (o + S a) by lia. reflexivity.
Qed.

Lemma hundredths : forall total pace,
  0 < pace <= full_speed ->
  let q := total / full_speed in
  let m := total mod full_speed in
  (m + pace < full_speed ->
     (total + pace) / full_speed = q /\ (total + pace) mod full_speed = m + pace) /\
  (full_speed <= m + pace ->
     (total + pace) / full_speed = S q /\
     (total + pace) mod full_speed = m + pace - full_speed).
Proof.
  intros total pace Hpace q m.
  assert (Hz : full_speed <> 0) by (unfold full_speed; lia).
  pose proof (Nat.div_mod total full_speed Hz) as Hd.
  pose proof (Nat.mod_upper_bound total full_speed Hz) as Hm.
  fold q in Hd. fold m in Hd, Hm.
  split; intros H.
  - assert (E : total + pace = full_speed * q + (m + pace)) by lia.
    split.
    + symmetry. apply (Nat.div_unique _ _ _ (m + pace)); [exact H | exact E].
    + symmetry. apply (Nat.mod_unique _ _ q); [exact H | exact E].
  - assert (E : total + pace = full_speed * S q + (m + pace - full_speed)) by lia.
    split.
    + symmetry. apply (Nat.div_unique _ _ _ (m + pace - full_speed)); [lia | exact E].
    + symmetry. apply (Nat.mod_unique _ _ (S q)); [lia | exact E].
Qed.

(** Nothing lies before [there] any more. *)
Definition clear {lane} (p : plan lane) (l : lane) (j there : nat) : Prop :=
  there <= goal p l /\ (j < count p l -> there <= time p l j).

Lemma stop_clear : forall lane (p : plan lane) l j, clear p l j (stop p l j).
Proof.
  intros lane p l j. unfold clear, stop.
  destruct (Nat.ltb_spec j (count p l)); split; lia.
Qed.

Lemma stop_ahead : forall lane (p : plan lane) s,
  plan_ok p -> place_ok p s -> whole s < stop p (on s) (due p s).
Proof.
  intros lane p s Hp Hs. pose proof (due_splits _ p s Hp Hs) as (_ & _ & Ha).
  destruct Hs as (Hw & _). unfold stop.
  destruct (Nat.ltb_spec (due p s) (count p (on s))) as [H | H]; [| exact Hw].
  specialize (Ha (due p s) ltac:(lia)). lia.
Qed.

Lemma due_clear : forall lane (p : plan lane) s j there,
  next s = j -> clear p (on s) j there -> whole s < there -> due p s = j.
Proof.
  intros lane p s j there Hn (_ & Hj) Hw. unfold due. rewrite Hn.
  destruct (waiting s); [| reflexivity].
  destruct (count p (on s) - j) as [| left] eqn:E; [reflexivity |].
  simpl. destruct (Nat.ltb_spec (time p (on s) j) (S (whole s))) as [H | H];
    [| reflexivity].
  specialize (Hj ltac:(lia)). lia.
Qed.

Lemma push_nothing : forall lane o (s : place lane) j pieces,
  next s = j -> push o s j pieces = pieces.
Proof.
  intros lane o s j pieces H. unfold push. rewrite H, Nat.ltb_irrefl.
  reflexivity.
Qed.

Lemma frames_glide : forall lane (p : plan lane) s there n o pieces,
  plan_ok p -> part s < full_speed ->
  clear p (on s) (due p s) there -> whole s < there ->
  0 < n -> part s + n * speed p < (there - whole s) * full_speed ->
  frames p n o s pieces =
    (push o s (due p s) pieces, Some (glided p s (due p s) n)).
Proof.
  intros lane p s there n o pieces Hp Hpart Hclear Hw Hn Hreach.
  pose proof Hp as (Hpace & _ & _).
  assert (Hz : full_speed <> 0) by (unfold full_speed; lia).
  destruct n as [| n]; [lia |]. clear Hn.
  revert Hreach. induction n as [| n IH]; intros Hreach.
  - simpl. unfold move, glided.
    replace (part s + 1 * speed p) with (part s + speed p) in * by lia.
    pose proof (hundredths (part s) (speed p) Hpace) as [Hsame Hover].
    rewrite (Nat.div_small (part s) full_speed Hpart) in *.
    rewrite (Nat.mod_small (part s) full_speed Hpart) in *.
    destruct (Nat.ltb_spec (part s + speed p) full_speed) as [H | H].
    + destruct (Hsame H) as [-> ->]. rewrite Nat.add_0_r.
      destruct (Nat.ltb_spec (part s + speed p) (speed p)); [lia | reflexivity].
    + destruct (Hover H) as [-> ->].
      assert (Hin : S (whole s) < there) by nia.
      destruct Hclear as [Hgoal _].
      destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))); [| lia].
      destruct (Nat.ltb_spec (part s + speed p - full_speed) (speed p)); [| lia].
      rewrite Nat.add_1_r. reflexivity.
  - replace (S (S n)) with (S n + 1) by lia. rewrite frames_more.
    rewrite IH by nia.
    set (total := part s + S n * speed p).
    assert (Htotal : part s + (S n + 1) * speed p = total + speed p)
      by (unfold total; lia).
    pose proof (hundredths total (speed p) Hpace) as [Hsame Hover].
    pose proof (Nat.div_mod total full_speed Hz) as Hd.
    pose proof (Nat.mod_upper_bound total full_speed Hz) as Hm.
    assert (Hreach' : total + speed p < (there - whole s) * full_speed)
      by (unfold total; lia).
    assert (Hin : whole s + total / full_speed < there) by nia.
    simpl frames.
    rewrite (due_clear _ p (glided p s (due p s) (S n)) (due p s) there);
      [| reflexivity | exact Hclear | exact Hin].
    rewrite push_nothing by reflexivity.
    unfold move. unfold glided at 1 2 3 4 5 6 7. cbn [on whole part waiting next].
    fold total.
    destruct (Nat.ltb_spec (total mod full_speed + speed p) full_speed) as [H | H].
    + destruct (Hsame H) as [Hq Hr]. unfold glided. rewrite Htotal, Hq, Hr.
      destruct (Nat.ltb_spec (total mod full_speed + speed p) (speed p)) as [Hl | Hl].
      * assert (total mod full_speed = 0 -> False) by lia. lia.
      * reflexivity.
    + destruct (Hover H) as [Hq Hr].
      assert (Hnext : S (whole s + total / full_speed) < there) by nia.
      destruct Hclear as [Hgoal _].
      destruct (Nat.ltb_spec (S (whole s + total / full_speed)) (goal p (on s)));
        [| lia].
      unfold glided. rewrite Htotal, Hq, Hr.
      destruct (Nat.ltb_spec (total mod full_speed + speed p - full_speed) (speed p));
        [| lia].
      rewrite Nat.add_succ_r. reflexivity.
Qed.

(** What a place becomes when it reaches [there]. *)
Definition reached {lane} (p : plan lane) (s : place lane) (j there rest : nat)
    : option (place lane) :=
  if there <? goal p (on s)
  then Some {| on := on s; whole := there; part := rest; waiting := true;
               next := j |}
  else arrive p (on s) rest.

Lemma frames_reach : forall lane (p : plan lane) s there k o pieces,
  plan_ok p -> part s < full_speed ->
  clear p (on s) (due p s) there -> whole s < there -> 0 < k ->
  part s + (k - 1) * speed p < (there - whole s) * full_speed ->
  (there - whole s) * full_speed <= part s + k * speed p ->
  frames p k o s pieces =
    (push o s (due p s) pieces,
     reached p s (due p s) there
       (part s + k * speed p - (there - whole s) * full_speed)).
Proof.
  intros lane p s there k o pieces Hp Hpart Hclear Hw Hk Hbefore Hafter.
  pose proof Hp as (Hpace & _ & _).
  assert (Hz : full_speed <> 0) by (unfold full_speed; lia).
  destruct k as [| k]; [lia |]. clear Hk.
  replace (S k - 1) with k in Hbefore by lia.
  destruct k as [| k].
  - (* The first frame gets there. *)
    simpl. unfold move, reached.
    replace (part s + 1 * speed p) with (part s + speed p) in * by lia.
    assert (Hone : there = S (whole s)) by nia. subst there.
    replace (S (whole s) - whole s) with 1 in * by lia.
    rewrite Nat.mul_1_l in *.
    destruct (Nat.ltb_spec (part s + speed p) full_speed); [lia |].
    destruct (S (whole s) <? goal p (on s)); [reflexivity |].
    destruct (arrive p (on s) (part s + speed p - full_speed)); reflexivity.
  - replace (S (S k)) with (S k + 1) by lia. rewrite frames_more.
    rewrite (frames_glide _ p s there) by (assumption || lia).
    set (total := part s + S k * speed p) in *.
    assert (Htotal : part s + (S k + 1) * speed p = total + speed p)
      by (unfold total; lia).
    replace (part s + S (S k) * speed p) with (total + speed p) in Hafter
      by (unfold total; lia).
    pose proof (Nat.div_mod total full_speed Hz) as Hd.
    pose proof (Nat.mod_upper_bound total full_speed Hz) as Hm.
    assert (Hq : S (whole s + total / full_speed) = there) by nia.
    assert (Hover : full_speed <= total mod full_speed + speed p) by nia.
    simpl frames.
    rewrite (due_clear _ p (glided p s (due p s) (S k)) (due p s) there);
      [| reflexivity | exact Hclear | simpl; fold total; lia].
    rewrite push_nothing by reflexivity.
    unfold move. unfold glided. cbn [on whole part waiting next].
    fold total.
    destruct (Nat.ltb_spec (total mod full_speed + speed p) full_speed); [lia |].
    rewrite Hq, Htotal. unfold reached.
    replace (total + speed p - (there - whole s) * full_speed)
      with (total mod full_speed + speed p - full_speed) by nia.
    destruct (there <? goal p (on s)); [reflexivity |].
    destruct (arrive p (on s) (total mod full_speed + speed p - full_speed));
      reflexivity.
Qed.

Lemma frames_to_reaches : forall gap rest pace,
  0 < pace -> 0 < gap -> rest < full_speed ->
  let k := frames_to gap rest pace in
  0 < k /\ rest + (k - 1) * pace < gap * full_speed /\
  gap * full_speed <= rest + k * pace.
Proof.
  intros gap rest pace Hpace Hgap Hrest k.
  set (need := gap * full_speed - rest).
  assert (Hneed : 0 < need) by (unfold need; nia).
  assert (Hback : gap * full_speed = need + rest) by (unfold need; nia).
  assert (Hk : k = (need + (pace - 1)) / pace) by reflexivity.
  pose proof (Nat.div_mod (need + (pace - 1)) pace ltac:(lia)) as Hd.
  pose proof (Nat.mod_upper_bound (need + (pace - 1)) pace ltac:(lia)) as Hm.
  rewrite <- Hk in Hd.
  assert (0 < k) by (destruct k; [nia | lia]).
  split; [assumption |]. rewrite Hback. split; [| nia].
  destruct k as [| k']; [lia |]. replace (S k' - 1) with k' by lia. nia.
Qed.

Theorem advance_is_frame_by_frame : forall lane (p : plan lane) fuel left o s pieces,
  plan_ok p -> place_ok p s -> left <= fuel ->
  advance p fuel left o s pieces = frames p left o s pieces.
Proof.
  intros lane p fuel. induction fuel as [| fuel IH];
    intros left o s pieces Hp Hs Hfuel.
  - replace left with 0 by lia. reflexivity.
  - simpl. destruct (Nat.eqb_spec left 0) as [-> | Hleft]; [reflexivity |].
    pose proof (stop_ahead _ p s Hp Hs) as Hahead.
    pose proof (stop_clear _ p (on s) (due p s)) as Hclear.
    pose proof (due_splits _ p s Hp Hs) as Hdue.
    pose proof Hs as (Hw & Hpart & _).
    pose proof Hp as (Hpace & _ & _).
    set (there := stop p (on s) (due p s)) in *.
    destruct (Nat.ltb_spec left (there - whole s)) as [Hfar | Hnear].
    { symmetry. apply (frames_glide _ p s there); try assumption; [lia |]. nia. }
    destruct (frames_to_reaches (there - whole s) (part s) (speed p)
                ltac:(lia) ltac:(lia) Hpart) as (Hk & Hbefore & Hafter).
    set (k := frames_to (there - whole s) (part s) (speed p)) in *.
    destruct (Nat.ltb_spec left k) as [Hshort | Hlong].
    { symmetry. apply (frames_glide _ p s there); try assumption; [lia |]. nia. }
    replace left with (k + (left - k)) at 2 by lia.
    rewrite frames_more.
    rewrite (frames_reach _ p s there k o pieces) by assumption.
    set (rest := part s + k * speed p - (there - whole s) * full_speed) in *.
    assert (Hrest : rest < full_speed) by (unfold rest; nia).
    unfold reached.
    destruct (Nat.ltb_spec there (goal p (on s))) as [Hin | Hend].
    + apply IH; try assumption; [| lia].
      unfold place_ok. simpl. split; [exact Hin | split; [exact Hrest |]].
      destruct Hdue as (Hn & Hb & _). destruct Hclear as [_ Hj].
      split; [exact Hn | split].
      * intros i Hi. specialize (Hb i Hi). lia.
      * intros i Hi. destruct Hp as (_ & _ & Hmono).
        specialize (Hmono (on s) (due p s) i ltac:(lia) ltac:(lia)).
        specialize (Hj ltac:(lia)). lia.
    + destruct (arrive p (on s) rest) as [s' |] eqn:E; [| reflexivity].
      apply IH; try assumption; [| lia].
      exact (arrive_ok _ p _ _ _ Hp Hrest E).
Qed.

(** ---- What is promised ---- *)

Theorem frames_keep_the_place : forall lane (p : plan lane) n o s pieces pieces' s',
  plan_ok p -> place_ok p s ->
  frames p n o s pieces = (pieces', Some s') -> place_ok p s'.
Proof.
  intros lane p n. induction n as [| n IH]; intros o s pieces pieces' s' Hp Hs H.
  - simpl in H. injection H as _ <-. exact Hs.
  - simpl in H. destruct (move p s (due p s)) as [s1 |] eqn:E; [| discriminate].
    exact (IH _ _ _ _ _ Hp (move_keeps_the_place _ p s s1 Hp Hs E) H).
Qed.

(** Asking for some frames and then for more is asking for all of them. *)
Theorem asking_in_parts_changes_nothing : forall lane (p : plan lane) a b o s pieces,
  plan_ok p -> place_ok p s ->
  advance p (a + b) (a + b) o s pieces =
  match advance p a a o s pieces with
  | (pieces', None) => (pieces', None)
  | (pieces', Some s') => advance p b b (o + a) s' pieces'
  end.
Proof.
  intros lane p a b o s pieces Hp Hs.
  rewrite !advance_is_frame_by_frame by (assumption || lia).
  rewrite frames_more.
  destruct (frames p a o s pieces) as [pieces' [s' |]] eqn:E; [| reflexivity].
  symmetry. apply advance_is_frame_by_frame; [exact Hp | | lia].
  exact (frames_keep_the_place _ p a o s pieces pieces' s' Hp Hs E).
Qed.

(** An event sounds when the place is on its own frame. *)
Theorem an_event_sounds_on_its_frame : forall lane (p : plan lane) s i,
  plan_ok p -> place_ok p s -> next s <= i < due p s ->
  time p (on s) i = whole s.
Proof.
  intros lane p s i Hp Hs Hi.
  pose proof (due_splits _ p s Hp Hs) as (_ & Hb & _).
  destruct Hs as (_ & _ & (_ & _ & Ha)).
  specialize (Hb i ltac:(lia)).
  unfold due in Hi. destruct (waiting s); [| lia].
  pose proof (due_splits _ p s Hp) as _.
  destruct (Nat.lt_ge_cases i (count p (on s))) as [Hc | Hc].
  - specialize (Ha i ltac:(lia)). lia.
  - exfalso. pose proof (scan_splits (time p (on s)) (count p (on s)) (S (whole s))
      (count p (on s) - next s) (next s)) as H.
    destruct Hp as (_ & _ & Hmono).
    destruct H as (H & _); try lia.
    + intros a b. apply Hmono.
    + intros a Ha'. destruct (Nat.lt_ge_cases (next s) (count p (on s))); lia.
Qed.

(** The numbers of the events that the pieces name, in the order in which they
    sound. *)
Definition numbers {lane} (pieces : list (piece lane)) : list nat :=
  flat_map (fun q => seq (first q) (last q - first q)) (rev pieces).

Lemma numbers_push : forall lane o (s : place lane) j pieces,
  next s <= j -> numbers (push o s j pieces) = numbers pieces ++ seq (next s) (j - next s).
Proof.
  intros lane o s j pieces Hj. unfold push, numbers.
  destruct (Nat.ltb_spec (next s) j) as [H | H].
  - simpl rev. rewrite flat_map_app. simpl. rewrite app_nil_r. reflexivity.
  - replace (j - next s) with 0 by lia. simpl. rewrite app_nil_r. reflexivity.
Qed.

(** One pass through a lane, from a place to the end, takes [k] frames. Every
    event from that place on sounds once and in order, and none from beyond the
    end. What is left of the last frame goes into the next pass. *)
Theorem a_pass_plays_every_event_once : forall lane (p : plan lane) k o s,
  plan_ok p -> place_ok p s ->
  part s + (k - 1) * speed p < (goal p (on s) - whole s) * full_speed ->
  (goal p (on s) - whole s) * full_speed <= part s + k * speed p ->
  exists pieces,
    frames p k o s [] =
      (pieces, arrive p (on s)
                 (part s + k * speed p - (goal p (on s) - whole s) * full_speed)) /\
    exists upto,
      splits (time p (on s)) (count p (on s)) (goal p (on s)) upto /\
      numbers pieces = seq (next s) (upto - next s).
Proof.
  intros lane p k o s Hp Hs.
  assert (G : forall k o s pieces,
    place_ok p s ->
    part s + (k - 1) * speed p < (goal p (on s) - whole s) * full_speed ->
    (goal p (on s) - whole s) * full_speed <= part s + k * speed p ->
    exists pieces' upto,
      frames p k o s pieces =
        (pieces', arrive p (on s)
           (part s + k * speed p - (goal p (on s) - whole s) * full_speed)) /\
      splits (time p (on s)) (count p (on s)) (goal p (on s)) upto /\
      next s <= upto /\
      numbers pieces' = numbers pieces ++ seq (next s) (upto - next s)).
  { clear k o s Hs. intros k. induction k as [| k IH];
      intros o s pieces Hs Hbefore Hafter.
    - destruct Hs as (Hw & Hpart & _). nia.
    - pose proof Hs as (Hw & Hpart & _).
      pose proof Hp as (Hpace & _ & _).
      pose proof (due_from _ p s) as Hfrom.
      pose proof (due_splits _ p s Hp Hs) as Hdue.
      simpl frames. unfold move.
      replace (S k - 1) with k in Hbefore by lia.
      destruct (Nat.ltb_spec (part s + speed p) full_speed) as [Ht | Ht].
      + (* Still on the same frame of the song. *)
        set (s1 := {| on := on s; whole := whole s; part := part s + speed p;
                      waiting := false; next := due p s |}).
        assert (Hs1 : place_ok p s1).
        { unfold place_ok, s1. simpl. split; [exact Hw | split; [exact Ht |]].
          exact Hdue. }
        destruct k as [| k]; [nia |].
        destruct (IH (S o) s1 (push o s (due p s) pieces) Hs1)
          as (pieces' & upto & Hf & Hsplit & Hle & Hnum).
        * unfold s1. simpl on. simpl whole. simpl part. nia.
        * unfold s1. simpl on. simpl whole. simpl part. nia.
        * exists pieces', upto. split.
          { rewrite Hf. unfold s1. simpl on. simpl whole. simpl part.
            f_equal. f_equal. nia. }
          unfold s1 in Hsplit, Hle, Hnum. simpl in Hsplit, Hle, Hnum.
          split; [exact Hsplit | split; [lia |]].
          rewrite Hnum, numbers_push by exact Hfrom.
          rewrite <- app_assoc. f_equal.
          replace (upto - next s) with ((due p s - next s) + (upto - due p s)) by lia.
          rewrite seq_app. f_equal. f_equal; lia.
      + destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))) as [Hg | Hg].
        * set (s1 := {| on := on s; whole := S (whole s);
                        part := part s + speed p - full_speed;
                        waiting := true; next := due p s |}).
          assert (Hs1 : place_ok p s1).
          { unfold place_ok, s1. simpl. split; [exact Hg | split; [lia |]].
            exact Hdue. }
          destruct k as [| k]; [nia |].
          destruct (IH (S o) s1 (push o s (due p s) pieces) Hs1)
            as (pieces' & upto & Hf & Hsplit & Hle & Hnum).
          -- unfold s1. simpl on. simpl whole. simpl part. nia.
          -- unfold s1. simpl on. simpl whole. simpl part. nia.
          -- exists pieces', upto. split.
             { rewrite Hf. unfold s1. simpl on. simpl whole. simpl part.
               f_equal. f_equal. nia. }
             unfold s1 in Hsplit, Hle, Hnum. simpl in Hsplit, Hle, Hnum.
             split; [exact Hsplit | split; [lia |]].
             rewrite Hnum, numbers_push by exact Hfrom.
             rewrite <- app_assoc. f_equal.
             replace (upto - next s) with ((due p s - next s) + (upto - due p s))
               by lia.
             rewrite seq_app. f_equal. f_equal; lia.
        * (* The end. *)
          assert (Hk : k = 0) by nia. subst k.
          exists (push o s (due p s) pieces), (due p s).
          assert (Hgoal : goal p (on s) = S (whole s)) by lia.
          rewrite Hgoal. split; [| split; [exact Hdue | split; [exact Hfrom |]]].
          { replace (part s + 1 * speed p - (S (whole s) - whole s) * full_speed)
              with (part s + speed p - full_speed) by lia.
            destruct (arrive p (on s) (part s + speed p - full_speed)); reflexivity. }
          apply numbers_push. exact Hfrom. }
  intros Hbefore Hafter.
  destruct (G k o s [] Hs Hbefore Hafter)
    as (pieces & upto & Hf & Hsplit & _ & Hnum).
  exists pieces. split; [exact Hf |]. exists upto. split; [exact Hsplit | exact Hnum].
Qed.

(** Another plan with the same events takes the place up as it is: a change of
    speed loses nothing and repeats nothing. *)
Theorem a_new_speed_keeps_the_place : forall lane (p p' : plan lane) s,
  plan_ok p' -> place_ok p s ->
  (forall i, time p' (on s) i = time p (on s) i) ->
  count p' (on s) = count p (on s) -> whole s < goal p' (on s) ->
  resume p' s = Some s.
Proof.
  intros lane p p' s Hp' (_ & _ & Hs) Htime Hcount Hgoal. unfold resume.
  destruct (Nat.ltb_spec (whole s) (goal p' (on s))); [| lia].
  f_equal. destruct s as [l w r b n]. simpl in *. f_equal.
  apply (splits_same (time p' l) (count p' l) (if b then w else S w)).
  - apply first_from_splits. exact Hp'.
  - rewrite Hcount. destruct Hs as (Hn & Hb & Ha).
    split; [exact Hn | split]; intros i Hi; rewrite Htime; auto.
Qed.

(** The numbers that the calls work with stay under what the caller allows:
    the place under the end of its lane, and the products of [frames_to] and
    [glided] under a hundred times the frames that were asked for. *)
Theorem numbers_stay_small : forall lane (p : plan lane) s j left most,
  plan_ok p -> place_ok p s -> goal p (on s) <= most ->
  whole s < most /\ part s < full_speed /\
  part s + left * speed p <= (left + 1) * full_speed /\
  (forall gap, gap <= left -> gap * full_speed <= left * full_speed) /\
  whole (glided p s j left) <= most + left + 1.
Proof.
  intros lane p s j left most Hp (Hw & Hpart & _) Hmost.
  destruct Hp as ((_ & Hfast) & _ & _).
  assert (Hz : full_speed <> 0) by (unfold full_speed; lia).
  assert (Hsum : part s + left * speed p <= (left + 1) * full_speed) by nia.
  split; [lia | split; [exact Hpart | split; [exact Hsum | split]]].
  - intros gap Hgap. nia.
  - unfold glided. simpl whole.
    pose proof (Nat.Div0.div_le_mono _ _ full_speed Hsum) as Hd.
    rewrite Nat.div_mul in Hd by exact Hz. lia.
Qed.

(** ---- The song and the bar that is counted before it ---- *)

Inductive lane :=
  | Count_in
  | Song.

(** Events by number, how many, and where they end. *)
Record line := { line_time : nat -> nat; line_count : nat; line_end : nat }.

(** [repeat] is where the repeated part begins and ends. *)
Record request := {
  song : line;
  count_in : line;
  repeat : option (nat * nat);
  asked_speed : nat
}.

(** A start outside the repeated part, or at the end of the song, is a start at
    the beginning. *)
Definition start_of (r : request) (w : nat) : nat :=
  match repeat r with
  | Some (from, upto) => if (from <=? w) && (w <? upto) then w else from
  | None => if w <? line_end (song r) then w else 0
  end.

(** [w] is where the song starts after the bar that is counted. *)
Definition plan_of (r : request) (w : nat) : plan lane :=
  {| time := fun l => match l with
                      | Count_in => line_time (count_in r)
                      | Song => line_time (song r)
                      end;
     count := fun l => match l with
                       | Count_in => line_count (count_in r)
                       | Song => line_count (song r)
                       end;
     goal := fun l => match l with
                      | Count_in => line_end (count_in r)
                      | Song => match repeat r with
                                | Some (_, upto) => upto
                                | None => line_end (song r)
                                end
                      end;
     onward := fun l => match l with
                        | Count_in => Some (Song, start_of r w)
                        | Song => match repeat r with
                                  | Some (from, _) => Some (Song, from)
                                  | None => None
                                  end
                        end;
     speed := asked_speed r |}.

(** Every event from [i] on lies after or with the one before it. *)
Fixpoint in_order (t : nat -> nat) (left i : nat) : bool :=
  match left with
  | 0 => true
  | S left' => if t i <=? t (S i) then in_order t left' (S i) else false
  end.

(** Events in order, all before the end, and the end not beyond [most]. *)
Definition line_ok (most : nat) (n : line) : bool :=
  (line_end n <=? most) &&
  match line_count n with
  | 0 => true
  | S before => in_order (line_time n) before 0 && (line_time n before <? line_end n)
  end.

Definition request_ok (most : nat) (r : request) : bool :=
  (0 <? asked_speed r) && (asked_speed r <=? full_speed) &&
  (0 <? line_end (song r)) && line_ok most (song r) && line_ok most (count_in r) &&
  match repeat r with
  | Some (from, upto) => (from <? upto) && (upto <=? line_end (song r))
  | None => true
  end.

(** Where the music begins: with the counted bar if there is one. *)
Definition begin (r : request) (w : nat) : place lane :=
  let p := plan_of r w in
  if 0 <? line_end (count_in r) then start_at p Count_in 0
  else start_at p Song (start_of r w).

Lemma in_order_right : forall t left i,
  in_order t left i = true ->
  forall a b, i <= a -> a <= b -> b <= i + left -> t a <= t b.
Proof.
  intros t left. induction left as [| left IH]; intros i H a b Ha Hab Hb.
  - replace b with a by lia. lia.
  - simpl in H. destruct (Nat.leb_spec (t i) (t (S i))) as [Hle | Hgt];
      [| discriminate].
    destruct (Nat.eq_dec a i) as [-> | Hne].
    + destruct (Nat.eq_dec b i) as [-> | Hne']; [lia |].
      specialize (IH (S i) H (S i) b ltac:(lia) ltac:(lia) ltac:(lia)). lia.
    + apply (IH (S i) H); lia.
Qed.

Lemma line_ok_right : forall most n,
  line_ok most n = true ->
  line_end n <= most /\
  forall a b, a <= b -> b < line_count n -> line_time n a <= line_time n b.
Proof.
  intros most n H. unfold line_ok in H. apply andb_prop in H as [He H].
  apply Nat.leb_le in He. split; [exact He |].
  destruct (line_count n) as [| before]; [lia |].
  apply andb_prop in H as [Ho _]. intros a b Hab Hb.
  apply (in_order_right _ _ _ Ho); lia.
Qed.

Lemma start_of_inside : forall most r w,
  request_ok most r = true -> start_of r w < goal (plan_of r w) Song.
Proof.
  intros most r w H. unfold request_ok in H.
  repeat (apply andb_prop in H as [H ?]).
  unfold start_of, plan_of. simpl.
  destruct (repeat r) as [[from upto] |].
  - match goal with K : (from <? upto) && _ = true |- _ =>
      apply andb_prop in K as [K _]; apply Nat.ltb_lt in K end.
    destruct (from <=? w); simpl; [| assumption].
    destruct (Nat.ltb_spec w upto); assumption.
  - match goal with K : (0 <? line_end (song r)) = true |- _ =>
      apply Nat.ltb_lt in K end.
    destruct (Nat.ltb_spec w (line_end (song r))); assumption.
Qed.

Theorem a_request_that_is_taken_is_a_plan : forall most r w,
  request_ok most r = true -> plan_ok (plan_of r w).
Proof.
  intros most r w H. pose proof (start_of_inside most r w H) as Hstart.
  unfold request_ok in H. repeat (apply andb_prop in H as [H ?]).
  split; [| split].
  - simpl. match goal with K : (asked_speed r <=? _) = true |- _ =>
      apply Nat.leb_le in K end.
    apply Nat.ltb_lt in H. lia.
  - intros l l' w' Hon. destruct l; simpl in Hon.
    + injection Hon as <- <-. exact Hstart.
    + simpl. destruct (repeat r) as [[from upto] |]; [| discriminate].
      injection Hon as <- <-. simpl.
      match goal with K : (_ <? _) && _ = true |- _ =>
        apply andb_prop in K as [K _]; apply Nat.ltb_lt in K; exact K end.
  - intros l a b Hab Hb. destruct l; simpl in *.
    + match goal with K : line_ok most (count_in r) = true |- _ =>
        apply line_ok_right in K as [_ K]; exact (K a b Hab Hb) end.
    + match goal with K : line_ok most (song r) = true |- _ =>
        apply line_ok_right in K as [_ K]; exact (K a b Hab Hb) end.
Qed.

Theorem the_beginning_is_a_place : forall most r w,
  request_ok most r = true -> place_ok (plan_of r w) (begin r w).
Proof.
  intros most r w H.
  pose proof (a_request_that_is_taken_is_a_plan most r w H) as Hp.
  unfold begin. destruct (Nat.ltb_spec 0 (line_end (count_in r))) as [Hc | Hc].
  - apply start_is_a_place; [exact Hp | exact Hc].
  - apply start_is_a_place; [exact Hp | exact (start_of_inside most r w H)].
Qed.

(** What sounds in one pass of the repeated part: the events in it, and only
    those. *)
Theorem a_repeat_plays_its_part : forall most r w k o from upto i,
  request_ok most r = true -> repeat r = Some (from, upto) ->
  let p := plan_of r w in
  let s := start_at p Song from in
  (k - 1) * asked_speed r < (upto - from) * full_speed ->
  (upto - from) * full_speed <= k * asked_speed r ->
  In i (numbers (fst (frames p k o s []))) <->
  i < line_count (song r) /\ from <= line_time (song r) i < upto.
Proof.
  intros most r w k o from upto i H Hrepeat p s Hbefore Hafter.
  pose proof (a_request_that_is_taken_is_a_plan most r w H) as Hp. fold p in Hp.
  assert (Hgoal : goal p Song = upto).
  { unfold p, plan_of. simpl. rewrite Hrepeat. reflexivity. }
  assert (Hin : from < goal p Song).
  { destruct Hp as (_ & Hon & _). apply (Hon Song Song from).
    unfold p, plan_of. simpl. rewrite Hrepeat. reflexivity. }
  assert (Hs : place_ok p s) by (apply start_is_a_place; assumption).
  destruct (a_pass_plays_every_event_once _ p k o s Hp Hs)
    as (pieces & Hf & upto' & (Hle & Hb & Ha) & Hnum).
  - unfold s. simpl on. simpl whole. simpl part. rewrite Hgoal. simpl speed. lia.
  - unfold s. simpl on. simpl whole. simpl part. rewrite Hgoal. simpl speed. lia.
  - rewrite Hf. simpl fst. rewrite Hnum, in_seq.
    destruct Hs as (_ & _ & (Hle' & Hb' & Ha')).
    unfold s in *. simpl on in *. simpl whole in *. simpl waiting in *.
    rewrite Hgoal in *.
    change (count p Song) with (line_count (song r)) in *.
    change (time p Song) with (line_time (song r)) in *.
    set (n := next (start_at p Song from)) in *.
    assert (Hn : n <= upto').
    { destruct (Nat.le_gt_cases n upto') as [| Hgt]; [assumption |].
      specialize (Hb' upto' Hgt). specialize (Ha upto' ltac:(lia)). lia. }
    split.
    + intros [Hlow Hhigh]. assert (Hi : i < upto') by lia.
      specialize (Hb i Hi). specialize (Ha' i ltac:(lia)). lia.
    + intros (Hi & Hfrom & Hupto). split.
      * destruct (Nat.le_gt_cases n i) as [| Hgt]; [assumption |].
        specialize (Hb' i Hgt). lia.
      * destruct (Nat.lt_ge_cases i upto') as [| Hge]; [lia |].
        specialize (Ha i ltac:(lia)). lia.
Qed.
