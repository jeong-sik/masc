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

(** A speed is a number out of a hundred. At [full_speed] a frame that is heard
    is a frame of the song. *)
Definition full_speed : nat := 10 * 10.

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

(** [a / b] and [a mod b] in as many steps as [b] has to be doubled to pass [a].
    The library's own division counts one by one, and so would its extraction. *)
Fixpoint divide (fuel a b : nat) : nat * nat :=
  match fuel with
  | 0 => (0, a)
  | S fuel' =>
      if a <? b then (0, a)
      else
        let (q, r) := divide fuel' a (b + b) in
        if r <? b then (q + q, r) else (S (q + q), r - b)
  end.

(** The place [n] frames on, when nothing lies between. *)
Definition glided {lane} (p : plan lane) (s : place lane) (j n : nat)
    : place lane :=
  let total := part s + n * speed p in
  {| on := on s;
     whole := whole s + total / full_speed;
     part := total mod full_speed;
     waiting := total mod full_speed <? speed p;
     next := j |}.

(** The same by [divide]. *)
Definition glide {lane} (p : plan lane) (s : place lane) (j n : nat)
    : place lane :=
  let total := part s + n * speed p in
  let (q, r) := divide total total full_speed in
  {| on := on s; whole := whole s + q; part := r; waiting := r <? speed p;
     next := j |}.

(** Where something happens next: an event, or the end of the lane. *)
Definition stop {lane} (p : plan lane) (l : lane) (j : nat) : nat :=
  if j <? count p l then
    let t := time p l j in if t <? goal p l then t else goal p l
  else goal p l.

(** The frames that are heard until the place has gone on by [gap] frames of the
    song. *)
Definition frames_to (gap rest pace : nat) : nat :=
  let a := gap * full_speed - rest + (pace - 1) in fst (divide a a pace).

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
        if left <? gap then (sounded, Some (glide p s j left))
        else
          let k := frames_to gap (part s) (speed p) in
          if left <? k then (sounded, Some (glide p s j left))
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
  let (pieces, s') := advance p n n 0 s [] in (rev_append pieces [], s').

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

Local Arguments full_speed : simpl never.
Local Arguments Nat.div : simpl never.
Local Arguments Nat.modulo : simpl never.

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
      remember (Nat.div2 (high - low)) as half eqn:E. clear E.
      destruct (Nat.ltb_spec (t (low + half)) w) as [Hm | Hm].
      * apply IH; try lia; try exact Hmono; try exact Ha.
        intros a H. pose proof (Hmono a (low + half) ltac:(lia) ltac:(lia)). lia.
      * apply IH; try lia; try exact Hmono; try exact Hb.
        intros a H. pose proof (Hmono (low + half) a ltac:(lia) ltac:(lia)). lia.
    + repeat split; [lia | exact Hb |]. intros a H. apply Ha. lia.
Qed.

Lemma first_from_splits : forall lane (p : plan lane) l w,
  plan_ok p -> splits (time p l) (count p l) w (first_from p l w).
Proof.
  intros lane p l w (_ & _ & Hmono). unfold first_from.
  apply search_splits; try (intros; lia). intros a b. apply Hmono.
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

(** ---- Dividing is right ---- *)

Lemma divide_right : forall fuel a b,
  0 < b -> a < b + fuel ->
  a = b * fst (divide fuel a b) + snd (divide fuel a b) /\
  snd (divide fuel a b) < b.
Proof.
  intros fuel. induction fuel as [| fuel IH]; intros a b Hb Ha.
  - cbn [divide fst snd]. lia.
  - cbn [divide]. destruct (Nat.ltb_spec a b) as [Hlt | Hge].
    + cbn [fst snd]. lia.
    + destruct (IH a (b + b) ltac:(lia) ltac:(lia)) as [Hsum Hrest].
      destruct (divide fuel a (b + b)) as [q r]. cbn [fst snd] in Hsum, Hrest.
      destruct (Nat.ltb_spec r b) as [Hr | Hr]; cbn [fst snd]; lia.
Qed.

Lemma divide_is : forall a b,
  0 < b -> divide a a b = (a / b, a mod b).
Proof.
  intros a b Hb. destruct (divide_right a a b Hb ltac:(lia)) as [Hsum Hrest].
  destruct (divide a a b) as [q r]. cbn [fst snd] in Hsum, Hrest. f_equal.
  - exact (Nat.div_unique a b q r Hrest Hsum).
  - exact (Nat.mod_unique a b q r Hrest Hsum).
Qed.

Lemma glide_is : forall lane (p : plan lane) s j n, glide p s j n = glided p s j n.
Proof.
  intros lane p s j n. unfold glide, glided. cbv zeta.
  rewrite divide_is by (unfold full_speed; lia). reflexivity.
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

Theorem move_keeps_the_place : forall lane (p : plan lane) s s',
  plan_ok p -> place_ok p s -> move p s (due p s) = Some s' -> place_ok p s'.
Proof.
  intros lane p s s' Hp Hs H.
  pose proof (due_splits _ p s Hp Hs) as Hdue.
  destruct Hs as (Hw & Hpart & _).
  pose proof Hp as ((Hslow & Hfast) & _ & _).
  unfold move in H. cbv zeta in H. revert H.
  destruct (Nat.ltb_spec (part s + speed p) full_speed) as [Ht | Ht].
  - intros H. injection H as <-. unfold place_ok. simpl.
    split; [exact Hw | split; [exact Ht | exact Hdue]].
  - destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))) as [Hg | Hg]; intros H.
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
  intros lane p s s' Hp Hpart H. unfold resume in H. revert H.
  destruct (Nat.ltb_spec (whole s) (goal p (on s))) as [Hw | Hw]; intros H.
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
  intros lane p l j. unfold clear, stop. cbv zeta.
  destruct (Nat.ltb_spec j (count p l));
    [destruct (Nat.ltb_spec (time p l j) (goal p l)) |]; split; lia.
Qed.

Lemma stop_ahead : forall lane (p : plan lane) s,
  plan_ok p -> place_ok p s -> whole s < stop p (on s) (due p s).
Proof.
  intros lane p s Hp Hs. pose proof (due_splits _ p s Hp Hs) as (_ & _ & Ha).
  destruct Hs as (Hw & _). unfold stop. cbv zeta.
  destruct (Nat.ltb_spec (due p s) (count p (on s))) as [H | H]; [| exact Hw].
  specialize (Ha (due p s) ltac:(lia)).
  destruct (Nat.ltb_spec (time p (on s) (due p s)) (goal p (on s))); lia.
Qed.

Lemma due_clear : forall lane (p : plan lane) s j there,
  next s = j -> clear p (on s) j there -> whole s < there -> due p s = j.
Proof.
  intros lane p s j there Hn (_ & Hj) Hw. unfold due. rewrite Hn.
  destruct (waiting s); [| reflexivity].
  destruct (count p (on s) - j) as [| left] eqn:E; [reflexivity |].
  cbn [scan]. specialize (Hj ltac:(lia)).
  destruct (Nat.ltb_spec (time p (on s) j) (S (whole s))) as [H | H];
    [lia | reflexivity].
Qed.

Lemma push_nothing : forall lane o (s : place lane) j pieces,
  next s = j -> push o s j pieces = pieces.
Proof.
  intros lane o s j pieces H. unfold push. rewrite H, Nat.ltb_irrefl.
  reflexivity.
Qed.

Lemma under : forall a b f, a * f < b * f -> a < b.
Proof.
  intros a b f H. destruct (Nat.lt_ge_cases a b) as [| Hge]; [assumption |].
  pose proof (Nat.mul_le_mono_r b a f Hge). lia.
Qed.

Lemma one_more : forall k x, 0 < k -> k * x = (k - 1) * x + x.
Proof.
  intros k x H. destruct k as [| k]; [lia |].
  replace (S k - 1) with k by lia. lia.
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
  - cbn [frames]. unfold move, glided. cbv zeta.
    assert (Hone : part s + 1 * speed p = part s + speed p) by lia.
    rewrite Hone in *.
    pose proof (hundredths (part s) (speed p) Hpace) as [Hsame Hover].
    rewrite (Nat.div_small (part s) full_speed Hpart) in Hsame, Hover.
    rewrite (Nat.mod_small (part s) full_speed Hpart) in Hsame, Hover.
    destruct (Nat.ltb_spec (part s + speed p) full_speed) as [H | H].
    + destruct (Hsame H) as [-> ->]. rewrite Nat.add_0_r.
      destruct (Nat.ltb_spec (part s + speed p) (speed p)); [lia | reflexivity].
    + destruct (Hover H) as [-> ->].
      assert (Hin : 1 < there - whole s) by (apply (under _ _ full_speed); lia).
      destruct Hclear as [Hgoal _].
      destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))); [| lia].
      destruct (Nat.ltb_spec (part s + speed p - full_speed) (speed p)); [| lia].
      rewrite Nat.add_1_r. reflexivity.
  - replace (S (S n)) with (S n + 1) by lia. rewrite frames_more.
    rewrite IH by lia. cbn beta iota.
    set (total := part s + S n * speed p).
    assert (Htotal : part s + (S n + 1) * speed p = total + speed p)
      by (unfold total; lia).
    assert (Hreach' : total + speed p < (there - whole s) * full_speed)
      by (unfold total; lia).
    pose proof (hundredths total (speed p) Hpace) as [Hsame Hover].
    pose proof (Nat.div_mod total full_speed Hz) as Hd.
    pose proof (Nat.mod_upper_bound total full_speed Hz) as Hm.
    assert (Hin : total / full_speed < there - whole s)
      by (apply (under _ _ full_speed); lia).
    cbn [frames].
    rewrite (due_clear _ p (glided p s (due p s) (S n)) (due p s) there);
      [| reflexivity | exact Hclear | unfold glided; cbn [whole]; fold total; lia].
    rewrite push_nothing by reflexivity.
    unfold move, glided. cbn [on whole part waiting next]. fold total.
    rewrite Htotal.
    destruct (Nat.ltb_spec (total mod full_speed + speed p) full_speed) as [H | H].
    + destruct (Hsame H) as [-> ->].
      destruct (Nat.ltb_spec (total mod full_speed + speed p) (speed p));
        [lia | reflexivity].
    + destruct (Hover H) as [-> ->].
      assert (Hnext : S (total / full_speed) < there - whole s)
        by (apply (under _ _ full_speed); lia).
      destruct Hclear as [Hgoal _].
      destruct (Nat.ltb_spec (S (whole s + total / full_speed)) (goal p (on s)));
        [| lia].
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
    assert (Hgap : there - whole s < 2) by (apply (under _ _ full_speed); lia).
    assert (Hone : there = S (whole s)) by lia. subst there.
    replace (S (whole s) - whole s) with 1 in * by lia.
    cbn [frames]. unfold move, reached. cbv zeta.
    replace (part s + 1 * speed p - 1 * full_speed)
      with (part s + speed p - full_speed) by lia.
    destruct (Nat.ltb_spec (part s + speed p) full_speed); [lia |].
    destruct (S (whole s) <? goal p (on s)); [reflexivity |].
    destruct (arrive p (on s) (part s + speed p - full_speed)); reflexivity.
  - set (total := part s + S k * speed p) in *.
    assert (Htotal : part s + S (S k) * speed p = total + speed p)
      by (unfold total; lia).
    rewrite Htotal in *.
    replace (S (S k)) with (S k + 1) by lia. rewrite frames_more.
    rewrite (frames_glide _ p s there) by (assumption || lia).
    cbn beta iota.
    pose proof (Nat.div_mod total full_speed Hz) as Hd.
    pose proof (Nat.mod_upper_bound total full_speed Hz) as Hm.
    assert (Hlow : total / full_speed < there - whole s)
      by (apply (under _ _ full_speed); lia).
    assert (Hhigh : there - whole s < S (S (total / full_speed)))
      by (apply (under _ _ full_speed); lia).
    assert (Hgap : there - whole s = S (total / full_speed)) by lia.
    rewrite Hgap in *.
    assert (Hq : S (whole s + total / full_speed) = there) by lia.
    cbn [frames].
    rewrite (due_clear _ p (glided p s (due p s) (S k)) (due p s) there);
      [| reflexivity | exact Hclear | unfold glided; cbn [whole]; fold total; lia].
    rewrite push_nothing by reflexivity.
    unfold move, glided. cbn [on whole part waiting next]. fold total.
    destruct (Nat.ltb_spec (total mod full_speed + speed p) full_speed); [lia |].
    rewrite Hq. unfold reached.
    replace (total + speed p - S (total / full_speed) * full_speed)
      with (total mod full_speed + speed p - full_speed) by lia.
    destruct (there <? goal p (on s)); [reflexivity |].
    destruct (arrive p (on s) (total mod full_speed + speed p - full_speed));
      reflexivity.
Qed.

Lemma frames_to_reaches : forall gap rest pace,
  0 < pace -> 0 < gap -> rest < full_speed ->
  0 < frames_to gap rest pace /\
  rest + (frames_to gap rest pace - 1) * pace < gap * full_speed /\
  gap * full_speed <= rest + frames_to gap rest pace * pace.
Proof.
  intros gap rest pace Hpace Hgap Hrest. unfold frames_to. cbv zeta.
  rewrite divide_is by exact Hpace. cbn [fst].
  pose proof (Nat.mul_le_mono_r 1 gap full_speed Hgap) as Hfull.
  set (all := gap * full_speed) in *.
  assert (Hz : pace <> 0) by lia.
  pose proof (Nat.div_mod (all - rest + (pace - 1)) pace Hz) as Hd.
  pose proof (Nat.mod_upper_bound (all - rest + (pace - 1)) pace Hz) as Hm.
  set (k := (all - rest + (pace - 1)) / pace) in *. clearbody k all.
  destruct k as [| k]; [lia |].
  replace (S k - 1) with k by lia. split; [lia | split; lia].
Qed.

Theorem advance_is_frame_by_frame : forall lane (p : plan lane) fuel left o s pieces,
  plan_ok p -> place_ok p s -> left <= fuel ->
  advance p fuel left o s pieces = frames p left o s pieces.
Proof.
  intros lane p fuel. induction fuel as [| fuel IH];
    intros left o s pieces Hp Hs Hfuel.
  - replace left with 0 by lia. reflexivity.
  - cbn [advance].
    destruct (Nat.eqb_spec left 0) as [-> | Hleft]; [reflexivity |].
    pose proof (stop_ahead _ p s Hp Hs) as Hahead.
    pose proof (stop_clear _ p (on s) (due p s)) as Hclear.
    pose proof (due_splits _ p s Hp Hs) as Hdue.
    pose proof Hs as (Hw & Hpart & _).
    pose proof Hp as (Hpace & _ & _).
    set (there := stop p (on s) (due p s)) in *. clearbody there.
    destruct (frames_to_reaches (there - whole s) (part s) (speed p)
                ltac:(lia) ltac:(lia) Hpart) as (Hk & Hbefore & Hafter).
    set (k := frames_to (there - whole s) (part s) (speed p)) in *. clearbody k.
    destruct (Nat.ltb_spec left (there - whole s)) as [Hfar | Hnear].
    { rewrite glide_is. symmetry. apply (frames_glide _ p s there); try assumption; [lia |].
      pose proof (Nat.mul_le_mono_l (speed p) full_speed left ltac:(lia)).
      pose proof (Nat.mul_le_mono_r (S left) (there - whole s) full_speed Hfar).
      lia. }
    destruct (Nat.ltb_spec left k) as [Hshort | Hlong].
    { rewrite glide_is. symmetry. apply (frames_glide _ p s there); try assumption; [lia |].
      pose proof (Nat.mul_le_mono_r left (k - 1) (speed p) ltac:(lia)). lia. }
    assert (E : frames p left o s pieces = frames p (k + (left - k)) o s pieces)
      by (f_equal; lia).
    rewrite E, frames_more. clear E.
    rewrite (frames_reach _ p s there k o pieces) by assumption.
    cbn beta iota.
    pose proof (one_more k (speed p) Hk) as Hlast.
    assert (Hrest : part s + k * speed p - (there - whole s) * full_speed < full_speed)
      by lia.
    set (rest := part s + k * speed p - (there - whole s) * full_speed) in *.
    clearbody rest. unfold reached.
    destruct (Nat.ltb_spec there (goal p (on s))) as [Hin | Hend].
    + apply IH; [exact Hp | | lia].
      unfold place_ok. cbn [on whole part waiting next].
      split; [exact Hin | split; [exact Hrest |]].
      destruct Hdue as (Hn & Hb & _). destruct Hclear as [_ Hj].
      split; [exact Hn | split].
      * intros i Hi. specialize (Hb i Hi). lia.
      * intros i Hi. destruct Hp as (_ & _ & Hmono).
        specialize (Hmono (on s) (due p s) i ltac:(lia) ltac:(lia)).
        specialize (Hj ltac:(lia)). lia.
    + destruct (arrive p (on s) rest) as [s' |] eqn:E; [| reflexivity].
      apply IH; [exact Hp | exact (arrive_ok _ p _ _ _ Hp Hrest E) | lia].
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

(** What the sound thread gets is what sounds frame after frame. *)
Theorem play_is_frame_by_frame : forall lane (p : plan lane) n s,
  plan_ok p -> place_ok p s ->
  play p n s = (rev (fst (frames p n 0 s [])), snd (frames p n 0 s [])).
Proof.
  intros lane p n s Hp Hs. unfold play.
  rewrite advance_is_frame_by_frame by (assumption || lia).
  destruct (frames p n 0 s []) as [pieces s']. cbn [fst snd].
  rewrite rev_append_rev, app_nil_r. reflexivity.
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
  pose proof (due_splits _ p s Hp Hs) as (Hn & Hb & _).
  destruct Hs as (_ & _ & (_ & _ & Ha)).
  specialize (Hb i ltac:(lia)). specialize (Ha i ltac:(lia)).
  destruct (waiting s); lia.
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

Lemma numbers_go_on : forall lane o (s : place lane) j upto
    (pieces pieces' : list (piece lane)),
  next s <= j -> j <= upto ->
  numbers pieces' = numbers (push o s j pieces) ++ seq j (upto - j) ->
  numbers pieces' = numbers pieces ++ seq (next s) (upto - next s).
Proof.
  intros lane o s j upto pieces pieces' Hj Hupto ->.
  rewrite numbers_push by exact Hj. rewrite <- app_assoc. f_equal.
  replace (upto - next s) with ((j - next s) + (upto - j)) by lia.
  rewrite seq_app. f_equal. f_equal. lia.
Qed.

(** Anywhere in a pass, the events that have sounded are those from the place
    where it began up to the first that is still to come. So a change of speed
    in the middle, which keeps the place, loses none and repeats none. *)
Theorem what_was_passed_has_sounded_once : forall lane (p : plan lane) n o s pieces,
  plan_ok p -> place_ok p s ->
  part s + n * speed p < (goal p (on s) - whole s) * full_speed ->
  exists pieces' s',
    frames p n o s pieces = (pieces', Some s') /\
    on s' = on s /\ next s <= next s' /\
    numbers pieces' = numbers pieces ++ seq (next s) (next s' - next s).
Proof.
  intros lane p n. induction n as [| n IH]; intros o s pieces Hp Hs Hreach.
  - exists pieces, s. rewrite Nat.sub_diag. cbn [frames seq].
    rewrite app_nil_r. split; [reflexivity | split; [reflexivity |]].
    split; [lia | reflexivity].
  - pose proof Hs as (Hw & Hpart & _).
    pose proof Hp as (Hpace & _ & _).
    pose proof (due_from _ p s) as Hfrom.
    pose proof (due_splits _ p s Hp Hs) as Hdue.
    assert (Hgap : goal p (on s) - whole s = S (goal p (on s) - S (whole s))) by lia.
    cbn [frames]. unfold move. cbv zeta.
    destruct (Nat.ltb_spec (part s + speed p) full_speed) as [Ht | Ht].
    + set (s1 := {| on := on s; whole := whole s; part := part s + speed p;
                    waiting := false; next := due p s |}).
      assert (Hs1 : place_ok p s1).
      { split; [exact Hw | split; [exact Ht | exact Hdue]]. }
      destruct (IH (S o) s1 (push o s (due p s) pieces) Hp Hs1)
        as (pieces' & s' & Hf & Hon & Hle & Hnum).
      * unfold s1. cbn [on whole part]. lia.
      * exists pieces', s'. split; [exact Hf | split; [exact Hon |]].
        unfold s1 in Hle, Hnum. cbn [next] in Hle, Hnum. split; [lia |].
        exact (numbers_go_on _ o s _ _ _ _ Hfrom Hle Hnum).
    + destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))) as [Hg | Hg].
      * set (s1 := {| on := on s; whole := S (whole s);
                      part := part s + speed p - full_speed;
                      waiting := true; next := due p s |}).
        assert (Hs1 : place_ok p s1).
        { split; [exact Hg | split; [unfold s1; cbn [part]; lia | exact Hdue]]. }
        rewrite Hgap in Hreach.
        destruct (IH (S o) s1 (push o s (due p s) pieces) Hp Hs1)
          as (pieces' & s' & Hf & Hon & Hle & Hnum).
        -- unfold s1. cbn [on whole part]. lia.
        -- exists pieces', s'. split; [exact Hf | split; [exact Hon |]].
           unfold s1 in Hle, Hnum. cbn [next] in Hle, Hnum. split; [lia |].
           exact (numbers_go_on _ o s _ _ _ _ Hfrom Hle Hnum).
      * exfalso. replace (goal p (on s) - whole s) with 1 in Hreach by lia. lia.
Qed.

Lemma a_pass : forall lane (p : plan lane) k o s pieces,
  plan_ok p -> place_ok p s ->
  part s + k * speed p < (goal p (on s) - whole s) * full_speed ->
  (goal p (on s) - whole s) * full_speed <= part s + S k * speed p ->
  exists pieces' upto,
    frames p (S k) o s pieces =
      (pieces', arrive p (on s)
         (part s + S k * speed p - (goal p (on s) - whole s) * full_speed)) /\
    splits (time p (on s)) (count p (on s)) (goal p (on s)) upto /\
    next s <= upto /\
    numbers pieces' = numbers pieces ++ seq (next s) (upto - next s).
Proof.
  intros lane p k. induction k as [| k IH];
    intros o s pieces Hp Hs Hbefore Hafter;
    pose proof Hs as (Hw & Hpart & _);
    pose proof Hp as (Hpace & _ & _);
    pose proof (due_from _ p s) as Hfrom;
    pose proof (due_splits _ p s Hp Hs) as Hdue;
    assert (Hgap : goal p (on s) - whole s = S (goal p (on s) - S (whole s))) by lia.
  - (* One frame is left. *)
    assert (Hlast : goal p (on s) - whole s < 2)
      by (apply (under _ _ full_speed); lia).
    assert (Hgoal : goal p (on s) = S (whole s)) by lia.
    exists (push o s (due p s) pieces), (due p s).
    rewrite Hgoal in *. replace (S (whole s) - whole s) with 1 in * by lia.
    split; [| split; [exact Hdue | split; [exact Hfrom |]]].
    + cbn [frames]. unfold move. cbv zeta. rewrite Hgoal, Nat.ltb_irrefl.
      destruct (Nat.ltb_spec (part s + speed p) full_speed); [lia |].
      replace (part s + 1 * speed p - 1 * full_speed)
        with (part s + speed p - full_speed) by lia.
      destruct (arrive p (on s) (part s + speed p - full_speed)); reflexivity.
    + apply numbers_push. exact Hfrom.
  - remember (S k) as k1 eqn:Hk1. cbn [frames]. unfold move. cbv zeta.
    destruct (Nat.ltb_spec (part s + speed p) full_speed) as [Ht | Ht].
    + (* Still on the same frame of the song. *)
      set (s1 := {| on := on s; whole := whole s; part := part s + speed p;
                    waiting := false; next := due p s |}).
      assert (Hs1 : place_ok p s1).
      { split; [exact Hw | split; [exact Ht | exact Hdue]]. }
      subst k1.
      destruct (IH (S o) s1 (push o s (due p s) pieces) Hp Hs1)
        as (pieces' & upto & Hf & Hsplit & Hle & Hnum).
      * unfold s1. cbn [on whole part]. lia.
      * unfold s1. cbn [on whole part]. lia.
      * exists pieces', upto. split; [| split; [exact Hsplit | split]].
        -- rewrite Hf. unfold s1. cbn [on whole part]. f_equal. f_equal. lia.
        -- unfold s1 in Hle. cbn [next] in Hle. lia.
        -- exact (numbers_go_on _ o s _ _ _ _ Hfrom Hle Hnum).
    + destruct (Nat.ltb_spec (S (whole s)) (goal p (on s))) as [Hg | Hg].
      * set (s1 := {| on := on s; whole := S (whole s);
                      part := part s + speed p - full_speed;
                      waiting := true; next := due p s |}).
        assert (Hs1 : place_ok p s1).
        { split; [exact Hg | split; [unfold s1; cbn [part]; lia | exact Hdue]]. }
        subst k1. rewrite Hgap in Hbefore, Hafter.
        destruct (IH (S o) s1 (push o s (due p s) pieces) Hp Hs1)
          as (pieces' & upto & Hf & Hsplit & Hle & Hnum).
        -- unfold s1. cbn [on whole part]. lia.
        -- unfold s1. cbn [on whole part]. lia.
        -- exists pieces', upto. split; [| split; [exact Hsplit | split]].
           ++ rewrite Hf, Hgap. unfold s1. cbn [on whole part].
              f_equal. f_equal. lia.
           ++ unfold s1 in Hle. cbn [next] in Hle. lia.
           ++ exact (numbers_go_on _ o s _ _ _ _ Hfrom Hle Hnum).
      * exfalso. replace (goal p (on s) - whole s) with 1 in Hbefore by lia.
        subst k1. lia.
Qed.

(** One pass through a lane, from a place to the end, takes [S k] frames. Every
    event from that place on sounds once and in order, and none from beyond the
    end. What is left of the last frame goes into the next pass. *)
Theorem a_pass_plays_every_event_once : forall lane (p : plan lane) k o s,
  plan_ok p -> place_ok p s ->
  part s + k * speed p < (goal p (on s) - whole s) * full_speed ->
  (goal p (on s) - whole s) * full_speed <= part s + S k * speed p ->
  exists pieces,
    frames p (S k) o s [] =
      (pieces, arrive p (on s)
         (part s + S k * speed p - (goal p (on s) - whole s) * full_speed)) /\
    exists upto,
      splits (time p (on s)) (count p (on s)) (goal p (on s)) upto /\
      numbers pieces = seq (next s) (upto - next s).
Proof.
  intros lane p k o s Hp Hs Hbefore Hafter.
  destruct (a_pass _ p k o s [] Hp Hs Hbefore Hafter)
    as (pieces & upto & Hf & Hsplit & _ & Hnum).
  exists pieces. split; [exact Hf |].
  exists upto. split; [exact Hsplit | exact Hnum].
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
    [glide] under a hundred times the frames that were asked for. [divide]
    doubles a number only while it is not above the one that is divided. *)
Theorem numbers_stay_small : forall lane (p : plan lane) s j left most,
  plan_ok p -> place_ok p s -> goal p (on s) <= most ->
  whole s < most /\ part s < full_speed /\
  part s + left * speed p <= (left + 1) * full_speed /\
  (forall gap, gap <= left -> gap * full_speed <= left * full_speed) /\
  whole (glide p s j left) <= most + left + 1.
Proof.
  intros lane p s j left most Hp (Hw & Hpart & _) Hmost.
  destruct Hp as ((_ & Hfast) & _ & _).
  assert (Hz : full_speed <> 0) by (unfold full_speed; lia).
  assert (Hsum : part s + left * speed p <= (left + 1) * full_speed).
  { pose proof (Nat.mul_le_mono_l _ _ left Hfast). lia. }
  split; [lia | split; [exact Hpart | split; [exact Hsum | split]]].
  - intros gap Hgap. apply Nat.mul_le_mono_r. exact Hgap.
  - rewrite glide_is. unfold glided. simpl whole.
    pose proof (Nat.Div0.div_le_mono _ _ full_speed Hsum) as Hd.
    rewrite Nat.div_mul in Hd by exact Hz. lia.
Qed.

(** ---- The song and the bar that is counted before it ---- *)

Inductive lane :=
  | Count_in
  | Song.

(** Events by number, how many, and where they end. *)
Record line := { line_time : nat -> nat; line_count : nat; line_end : nat }.

(** [loop] is where the repeated part begins and ends. *)
Record request := {
  song : line;
  count_in : line;
  loop : option (nat * nat);
  asked_speed : nat
}.

(** A start outside the repeated part, or at the end of the song, is a start at
    the beginning. *)
Definition start_of (r : request) (w : nat) : nat :=
  match loop r with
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
                      | Song => match loop r with
                                | Some (_, upto) => upto
                                | None => line_end (song r)
                                end
                      end;
     onward := fun l => match l with
                        | Count_in => Some (Song, start_of r w)
                        | Song => match loop r with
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
  match loop r with
  | Some (from, upto) => (from <? upto) && (upto <=? line_end (song r))
  | None => true
  end.

(** Where the music begins: with the counted bar if there is one. *)
Definition opening (r : request) (w : nat) : place lane :=
  let p := plan_of r w in
  if 0 <? line_end (count_in r) then start_at p Count_in 0
  else start_at p Song (start_of r w).

(** How many events of the song lie behind a place. What they set is in force
    there. While a bar counts the song in, that is asked of the place where the
    song will begin. *)
Definition behind (r : request) (w : nat) (s : place lane) : nat :=
  match on s with
  | Count_in => first_from (plan_of r w) Song (start_of r w)
  | Song => next s
  end.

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
  destruct (line_count n) as [| before]; [intros; lia |].
  apply andb_prop in H as [Ho _]. intros a b Hab Hb.
  apply (in_order_right _ _ _ Ho); lia.
Qed.

Lemma request_ok_right : forall most r,
  request_ok most r = true ->
  0 < asked_speed r <= full_speed /\ 0 < line_end (song r) /\
  line_ok most (song r) = true /\ line_ok most (count_in r) = true /\
  forall from upto, loop r = Some (from, upto) ->
    from < upto <= line_end (song r).
Proof.
  intros most r H. unfold request_ok in H.
  rewrite !andb_true_iff in H.
  destruct H as (((((Hslow & Hfast) & Hend) & Hsong) & Hcount) & Hloop).
  apply Nat.ltb_lt in Hslow. apply Nat.leb_le in Hfast. apply Nat.ltb_lt in Hend.
  split; [lia | split; [exact Hend | split; [exact Hsong | split; [exact Hcount |]]]].
  intros from upto E. rewrite E in Hloop. apply andb_prop in Hloop.
  destruct Hloop as [Hfrom Hupto].
  apply Nat.ltb_lt in Hfrom. apply Nat.leb_le in Hupto. lia.
Qed.

Lemma start_of_inside : forall most r w,
  request_ok most r = true -> start_of r w < goal (plan_of r w) Song.
Proof.
  intros most r w H.
  destruct (request_ok_right most r H) as (_ & Hend & _ & _ & Hloop).
  unfold start_of, plan_of. cbn [goal].
  destruct (loop r) as [[from upto] |].
  - specialize (Hloop from upto eq_refl).
    destruct (Nat.leb_spec from w); cbn [andb]; [| lia].
    destruct (Nat.ltb_spec w upto); lia.
  - destruct (Nat.ltb_spec w (line_end (song r))); lia.
Qed.

Theorem a_request_that_is_taken_is_a_plan : forall most r w,
  request_ok most r = true -> plan_ok (plan_of r w).
Proof.
  intros most r w H. pose proof (start_of_inside most r w H) as Hstart.
  destruct (request_ok_right most r H) as (Hspeed & _ & Hsong & Hcount & Hloop).
  split; [exact Hspeed | split].
  - intros l l' w' Hon. destruct l; cbn [onward plan_of] in Hon.
    + injection Hon as <- <-. exact Hstart.
    + destruct (loop r) as [[from upto] |] eqn:E; [| discriminate].
      injection Hon as <- <-. cbn [goal plan_of]. rewrite E.
      exact (proj1 (Hloop from upto eq_refl)).
  - intros l a b Hab Hb. destruct l.
    + exact (proj2 (line_ok_right most _ Hcount) a b Hab Hb).
    + exact (proj2 (line_ok_right most _ Hsong) a b Hab Hb).
Qed.

Theorem the_beginning_is_a_place : forall most r w,
  request_ok most r = true -> place_ok (plan_of r w) (opening r w).
Proof.
  intros most r w H.
  pose proof (a_request_that_is_taken_is_a_plan most r w H) as Hp.
  unfold opening. cbv zeta.
  destruct (Nat.ltb_spec 0 (line_end (count_in r))) as [Hc | Hc].
  - apply start_is_a_place; [exact Hp | exact Hc].
  - apply start_is_a_place; [exact Hp | exact (start_of_inside most r w H)].
Qed.

(** They are the events before the place, and those on its frame once they have
    sounded. *)
Theorem what_lies_behind : forall most r w s,
  request_ok most r = true -> place_ok (plan_of r w) s ->
  splits (line_time (song r)) (line_count (song r))
    (match on s with
     | Count_in => start_of r w
     | Song => if waiting s then whole s else S (whole s)
     end)
    (behind r w s).
Proof.
  intros most r w s H (_ & _ & Hs).
  pose proof (a_request_that_is_taken_is_a_plan most r w H) as Hp.
  unfold behind. destruct (on s).
  - exact (first_from_splits _ (plan_of r w) Song (start_of r w) Hp).
  - exact Hs.
Qed.

(** Where a repeated part begins. *)
Definition in_the_loop (r : request) (s : place lane) : Prop :=
  forall from upto, loop r = Some (from, upto) -> on s = Song -> from <= whole s.

Lemma start_of_in_the_loop : forall r w from upto,
  loop r = Some (from, upto) -> from <= start_of r w.
Proof.
  intros r w from upto E. unfold start_of. rewrite E.
  destruct (Nat.leb_spec from w); cbn [andb]; [| lia].
  destruct (w <? upto); lia.
Qed.

Lemma move_stays_in_the_loop : forall r w s j s',
  in_the_loop r s -> move (plan_of r w) s j = Some s' -> in_the_loop r s'.
Proof.
  intros r w s j s' Hs H from upto E Hon. unfold move in H. cbv zeta in H.
  destruct (part s + speed (plan_of r w) <? full_speed).
  - injection H as <-. exact (Hs from upto E Hon).
  - destruct (S (whole s) <? goal (plan_of r w) (on s)).
    + injection H as <-. cbn [whole on] in *.
      specialize (Hs from upto E Hon). lia.
    + unfold arrive in H. destruct (on s); cbn [onward plan_of] in H.
      * injection H as <-. cbn [whole]. exact (start_of_in_the_loop r w from upto E).
      * rewrite E in H. injection H as <-. cbn [whole]. lia.
Qed.

(** The place that the page shows is in the repeated part from the first frame
    on, and before the end of the song without one. *)
Theorem the_place_stays_inside : forall most r w n pieces s,
  request_ok most r = true ->
  frames (plan_of r w) n 0 (opening r w) [] = (pieces, Some s) ->
  whole s < goal (plan_of r w) (on s) /\ in_the_loop r s.
Proof.
  intros most r w n pieces s H Hf.
  pose proof (a_request_that_is_taken_is_a_plan most r w H) as Hp.
  split.
  - destruct (frames_keep_the_place _ _ _ _ _ _ _ _ Hp
                (the_beginning_is_a_place most r w H) Hf) as (Hw & _).
    exact Hw.
  - assert (G : forall n o s0 pieces0 pieces' s',
      in_the_loop r s0 ->
      frames (plan_of r w) n o s0 pieces0 = (pieces', Some s') ->
      in_the_loop r s').
    { clear. intros n. induction n as [| n IH];
        intros o s0 pieces0 pieces' s' Hs0 Hf; cbn [frames] in Hf.
      - injection Hf as _ <-. exact Hs0.
      - destruct (move (plan_of r w) s0 (due (plan_of r w) s0)) as [s1 |] eqn:E;
          [| discriminate].
        exact (IH _ _ _ _ _ (move_stays_in_the_loop r w _ _ _ Hs0 E) Hf). }
    refine (G n 0 (opening r w) [] pieces s _ Hf).
    intros from upto E. unfold opening. cbv zeta.
    destruct (0 <? line_end (count_in r)); cbn [on whole start_at];
      [discriminate |].
    intros _. exact (start_of_in_the_loop r w from upto E).
Qed.

(** What sounds in one pass of the repeated part: the events in it, and only
    those. *)
Theorem a_repeat_plays_its_part : forall most r w k o from upto i,
  request_ok most r = true -> loop r = Some (from, upto) ->
  k * asked_speed r < (upto - from) * full_speed ->
  (upto - from) * full_speed <= S k * asked_speed r ->
  In i (numbers (fst (frames (plan_of r w) (S k) o
                        (start_at (plan_of r w) Song from) []))) <->
  i < line_count (song r) /\ from <= line_time (song r) i < upto.
Proof.
  intros most r w k o from upto i H Hrepeat Hbefore Hafter.
  pose proof (a_request_that_is_taken_is_a_plan most r w H) as Hp.
  destruct (request_ok_right most r H) as (_ & _ & _ & _ & Hloop).
  specialize (Hloop from upto Hrepeat).
  assert (Hgoal : goal (plan_of r w) Song = upto).
  { cbn [goal plan_of]. rewrite Hrepeat. reflexivity. }
  assert (Hs : place_ok (plan_of r w) (start_at (plan_of r w) Song from)).
  { apply start_is_a_place; [exact Hp | rewrite Hgoal; lia]. }
  destruct (a_pass_plays_every_event_once _ (plan_of r w) k o _ Hp Hs)
    as (pieces & Hf & upto' & Hsplit & Hnum).
  - cbn [on whole part start_at]. rewrite Hgoal. cbn [speed plan_of]. lia.
  - cbn [on whole part start_at]. rewrite Hgoal. cbn [speed plan_of]. lia.
  - rewrite Hf. cbn [fst]. rewrite Hnum, in_seq.
    change (splits (line_time (song r)) (line_count (song r))
              (goal (plan_of r w) Song) upto') in Hsplit.
    rewrite Hgoal in Hsplit. destruct Hsplit as (Hle & Hb & Ha).
    destruct Hs as (_ & _ & Hsplit).
    change (splits (line_time (song r)) (line_count (song r)) from
              (next (start_at (plan_of r w) Song from))) in Hsplit.
    set (n := next (start_at (plan_of r w) Song from)) in *. clearbody n.
    destruct Hsplit as (Hle' & Hb' & Ha').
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
