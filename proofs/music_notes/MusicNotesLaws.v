(** When a note begins and when it ends.

    MIDI messages come in one after another. A key is struck and lifted, a pedal
    keeps notes whose keys were lifted, a hi-hat that is closed ends the open
    one, and a jump in the song takes up another moment of it. What comes out are
    orders for the arithmetic, which reads recordings and adds them up. It never
    begins or ends a note by itself, and it can follow every order: a note that
    is let go of or ended is one that sounds.

    Which recordings a key takes and how long each fades come from the font,
    through [instruments].

    Design: docs/rfc/RFC-music-plays-through-a-player-of-our-own.md §4. *)

From Stdlib Require Import Arith Bool List Lia.
Import ListNotations.

(** ---- What a message says ---- *)

Inductive message :=
  | Strikes (key velocity : nat)
  | Lifts (key : nat)
  | Lifts_all
  | Silences
  | Sets (which value : nat)
  | Resets
  | Takes_bank (value : nat)
  | Takes_program (value : nat)
  | Presses (value : nat)
  | Bends (low high : nat)
  | Says_nothing.

(** The numbers of the MIDI standard. The large ones are written as sums and
    products, since the extraction spells a number out one by one. *)
Definition drum_line : nat := 9.
Definition half : nat := 8 * 8.
Definition most : nat := 11 * 11 + 6.

Definition lift_kind : nat := 8.
Definition strike_kind : nat := 9.
Definition control_kind : nat := 11.
Definition program_kind : nat := 12.
Definition pressure_kind : nat := 13.
Definition wheel_kind : nat := 14.

Definition bank_control : nat := 0.
Definition vibrato_control : nat := 1.
Definition data_control : nat := 6.
Definition volume_control : nat := 7.
Definition pan_control : nat := 10.
Definition expression_control : nat := 11.
Definition fine_data_control : nat := 6 * 6 + 2.
Definition pedal_control : nat := 8 * 8.
Definition fine_maker_control : nat := 10 * 10 - 2.
Definition maker_control : nat := 10 * 10 - 1.
Definition fine_parameter_control : nat := 10 * 10.
Definition parameter_control : nat := 10 * 10 + 1.
Definition silence_control : nat := 12 * 10.
Definition reset_control : nat := 11 * 11.
Definition lift_all_control : nat := 11 * 11 + 2.

Definition read_control (which value : nat) : message :=
  if which =? bank_control then Takes_bank value
  else if which =? silence_control then Silences
  else if which =? reset_control then Resets
  else if which =? lift_all_control then Lifts_all
  else Sets which value.

(** [kind] is the upper half of the status byte. A strike without any force is
    a lift. *)
Definition read (kind first second : nat) : message :=
  if kind =? strike_kind then
    if second =? 0 then Lifts first else Strikes first second
  else if kind =? lift_kind then Lifts first
  else if kind =? control_kind then read_control first second
  else if kind =? program_kind then Takes_program first
  else if kind =? pressure_kind then Presses first
  else if kind =? wheel_kind then Bends first second
  else Says_nothing.

(** ---- What a channel remembers ---- *)

Section Table.
  Context {key held : Type} (same : key -> key -> bool).

  Fixpoint look (k : key) (l : list (key * held)) : option held :=
    match l with
    | [] => None
    | (k', v) :: l' => if same k k' then Some v else look k l'
    end.

  Fixpoint put (k : key) (v : held) (l : list (key * held)) : list (key * held) :=
    match l with
    | [] => [(k, v)]
    | (k', v') :: l' => if same k k' then (k, v) :: l' else (k', v') :: put k v l'
    end.
End Table.

(** Pairs are the coarse and the fine half of a value. [chosen] is the
    parameter that data entry sets. [reach] is how far the wheel goes, in
    semitones and cents. *)
Record channel := {
  bank : nat;
  program : nat;
  controls : list (nat * nat);
  pressure : nat;
  wheel : nat * nat;
  chosen : nat * nat;
  reach : nat * nat;
  fine : nat * nat;
  coarse : nat
}.

(** The bank of the drums, which the font keeps apart from the other banks. *)
Definition drum_bank : nat := half + half.

Definition fresh_channel (drums : bool) : channel :=
  {| bank := if drums then drum_bank else 0;
     program := 0;
     controls := [(volume_control, 10 * 10); (pan_control, half);
                  (expression_control, most)];
     pressure := 0;
     wheel := (half, 0);
     chosen := (most, most);
     reach := (2, 0);
     fine := (half, 0);
     coarse := half |}.

Definition with_controls (c : channel) (l : list (nat * nat)) : channel :=
  {| bank := bank c; program := program c; controls := l; pressure := pressure c;
     wheel := wheel c; chosen := chosen c; reach := reach c; fine := fine c;
     coarse := coarse c |}.
Definition with_sound (c : channel) (b p : nat) : channel :=
  {| bank := b; program := p; controls := controls c; pressure := pressure c;
     wheel := wheel c; chosen := chosen c; reach := reach c; fine := fine c;
     coarse := coarse c |}.
Definition with_touch (c : channel) (p : nat) (w : nat * nat) : channel :=
  {| bank := bank c; program := program c; controls := controls c; pressure := p;
     wheel := w; chosen := chosen c; reach := reach c; fine := fine c;
     coarse := coarse c |}.
Definition with_chosen (c : channel) (p : nat * nat) : channel :=
  {| bank := bank c; program := program c; controls := controls c;
     pressure := pressure c; wheel := wheel c; chosen := p; reach := reach c;
     fine := fine c; coarse := coarse c |}.
Definition with_tuning (c : channel) (r f : nat * nat) (s : nat) : channel :=
  {| bank := bank c; program := program c; controls := controls c;
     pressure := pressure c; wheel := wheel c; chosen := chosen c; reach := r;
     fine := f; coarse := s |}.

Definition pedal (c : channel) : bool :=
  match look Nat.eqb pedal_control (controls c) with
  | Some value => half <=? value
  | None => false
  end.

(** Data entry sets the parameter that was chosen: the reach of the wheel, the
    fine tuning or the coarse one. *)
Definition enter (c : channel) (coarsely : bool) (value : nat) : channel :=
  match chosen c with
  | (0, 0) =>
      with_tuning c
        (if coarsely then (value, snd (reach c)) else (fst (reach c), value))
        (fine c) (coarse c)
  | (0, 1) =>
      with_tuning c (reach c)
        (if coarsely then (value, snd (fine c)) else (fst (fine c), value))
        (coarse c)
  | (0, 2) => if coarsely then with_tuning c (reach c) (fine c) value else c
  | _ => c
  end.

Definition set_control (c : channel) (which value : nat) : channel :=
  let c := with_controls c (put Nat.eqb which value (controls c)) in
  if which =? parameter_control then with_chosen c (value, snd (chosen c))
  else if which =? fine_parameter_control then with_chosen c (fst (chosen c), value)
  else if (which =? maker_control) || (which =? fine_maker_control)
  then with_chosen c (most, most)
  else if which =? data_control then enter c true value
  else if which =? fine_data_control then enter c false value
  else c.

(** Volume, pan, sound and tuning stay (recommended practice 015). *)
Definition reset (c : channel) : channel :=
  let c := with_controls c
    (put Nat.eqb vibrato_control 0
      (put Nat.eqb expression_control most
        (put Nat.eqb pedal_control 0 (controls c)))) in
  with_chosen (with_touch c 0 (half, 0)) (most, most).

(** The key that sounds when this one is struck. *)
Definition tuned (c : channel) (key : nat) : nat :=
  let moved := key + coarse c - half in
  if moved <=? most then moved else most.

(** ---- What sounds ---- *)

(** A line is a port and one of its sixteen channels. *)
Definition line : Type := nat * nat.
Definition same_line (a b : line) : bool :=
  (fst a =? fst b) && (snd a =? snd b).

(** [Held]: the key is down. [Kept]: the key was lifted and the pedal keeps the
    note. [Falling]: it fades and is over in so many frames. *)
Inductive life :=
  | Held
  | Kept
  | Falling (remains : nat).

(** [number] is the note's own. [class] is zero, or what it shares with the
    notes that end each other. [fades] is how many frames it takes to fade. *)
Record note := {
  number : nat;
  home : line;
  key : nat;
  class : nat;
  fades : nat;
  now : life
}.

(** What the font has for a key. *)
Record recording := { which : nat; its_class : nat; its_fades : nat }.

(** [takes bank program key velocity] are the recordings of a strike.
    [cut_fades] is how long a note fades that another of its class ends. *)
Record instruments := {
  takes : nat -> nat -> nat -> nat -> list recording;
  cut_fades : nat
}.

Record state := {
  channels : list (line * channel);
  notes : list note;
  next_number : nat
}.

Definition silence : state := {| channels := []; notes := []; next_number := 0 |}.

Definition channel_of (s : state) (l : line) : channel :=
  match look same_line l (channels s) with
  | Some c => c
  | None => fresh_channel (snd l =? drum_line)
  end.

(** ---- What the arithmetic is told ---- *)

(** [Begin] names the note, its line, the key that was struck, the one that sounds,
    the velocity and the recording. [End] comes when a note has faded, or stops it at once. *)
Inductive order :=
  | Moves (l : line) (c : channel)
  | Begin (n : nat) (l : line) (struck key velocity which : nat)
  | Let_go (n : nat)
  | Cut_off (n : nat)
  | End (n : nat).

(** What a message does to a note that already sounds. *)
Inductive turn :=
  | Stays (l : life)
  | Falls (remains : nat)
  | Is_cut (remains : nat)
  | Is_over.

Definition with_life (n : note) (l : life) : note :=
  {| number := number n; home := home n; key := key n; class := class n;
     fades := fades n; now := l |}.

(** A note is cut once. It leaves its class, or a hi-hat struck again and again
    would start the fade of every earlier one anew. *)
Definition cut_short (n : note) (remains : nat) : note :=
  {| number := number n; home := home n; key := key n; class := 0;
     fades := fades n; now := Falling remains |}.

Definition says (n : note) (t : turn) : list order :=
  match t with
  | Stays _ => []
  | Falls _ => [Let_go (number n)]
  | Is_cut _ => [Cut_off (number n)]
  | Is_over => [End (number n)]
  end.

Definition becomes (n : note) (t : turn) : list note :=
  match t with
  | Stays l => [with_life n l]
  | Falls remains => [with_life n (Falling remains)]
  | Is_cut remains => [cut_short n remains]
  | Is_over => []
  end.

Fixpoint turn_all (f : note -> turn) (ns : list note) : list order * list note :=
  match ns with
  | [] => ([], [])
  | n :: rest =>
      let (orders, others) := turn_all f rest in
      (says n (f n) ++ orders, becomes n (f n) ++ others)
  end.

(** ---- Lifting, cutting, fading ---- *)

Definition lifted (down : bool) (lifts : note -> bool) (n : note) : turn :=
  match now n with
  | Held =>
      if lifts n then if down then Stays Kept else Falls (fades n) else Stays Held
  | Kept => Stays Kept
  | Falling remains => Stays (Falling remains)
  end.

(** The pedal of a line is up. *)
Definition freed (l : line) (n : note) : turn :=
  match now n with
  | Held => Stays Held
  | Kept => if same_line l (home n) then Falls (fades n) else Stays Kept
  | Falling remains => Stays (Falling remains)
  end.

Definition ends_class (classes : list nat) (n : note) : bool :=
  negb (class n =? 0) && existsb (Nat.eqb (class n)) classes.

Definition cut (i : instruments) (l : line) (classes : list nat) (n : note) : turn :=
  if same_line l (home n) && ends_class classes n then Is_cut (cut_fades i)
  else Stays (now n).

Definition silenced (l : line) (n : note) : turn :=
  if same_line l (home n) then Is_over else Stays (now n).

Definition faded (frames : nat) (n : note) : turn :=
  match now n with
  | Falling remains =>
      if remains <=? frames then Is_over else Stays (Falling (remains - frames))
  | l => Stays l
  end.

Fixpoint begin_all (l : line) (struck sounds velocity : nat)
    (recordings : list recording) (n : nat) : list order * list note :=
  match recordings with
  | [] => ([], [])
  | r :: rest =>
      let (orders, others) := begin_all l struck sounds velocity rest (S n) in
      (Begin n l struck sounds velocity (which r) :: orders,
       {| number := n; home := l; key := struck; class := its_class r;
          fades := its_fades r; now := Held |} :: others)
  end.

(** ---- One message ---- *)

Definition with_notes (s : state) (ns : list note) : state :=
  {| channels := channels s; notes := ns; next_number := next_number s |}.
Definition with_channel (s : state) (l : line) (c : channel) : state :=
  {| channels := put same_line l c (channels s); notes := notes s;
     next_number := next_number s |}.

(** The arithmetic hears of a line before it is used. *)
Definition meet (l : line) (s : state) : list order * state :=
  match look same_line l (channels s) with
  | Some _ => ([], s)
  | None => let c := channel_of s l in ([Moves l c], with_channel s l c)
  end.

Definition turned (f : note -> turn) (s : state) : list order * state :=
  let (orders, ns) := turn_all f (notes s) in (orders, with_notes s ns).

(** The channel has changed. Where its pedal is up no note is kept. *)
Definition moved (l : line) (c : channel) (s : state) : list order * state :=
  let s := with_channel s l c in
  if pedal c then ([Moves l c], s)
  else let (orders, s) := turned (freed l) s in (Moves l c :: orders, s).

Definition on_key (l : line) (k : nat) (n : note) : bool :=
  same_line l (home n) && (k =? key n).

(** A key that is struck again was lifted first. The notes of one strike do not
    end each other. *)
Definition struck (i : instruments) (l : line) (k velocity : nat) (s : state)
    : list order * state :=
  let c := channel_of s l in
  let (lifting, s1) := turned (lifted (pedal c) (on_key l k)) s in
  let recordings := takes i (bank c) (program c) (tuned c k) velocity in
  let (cutting, s2) := turned (cut i l (map its_class recordings)) s1 in
  let (beginning, new) :=
    begin_all l k (tuned c k) velocity recordings (next_number s) in
  (lifting ++ cutting ++ beginning,
   {| channels := channels s; notes := notes s2 ++ new;
      next_number := next_number s + length recordings |}).

Definition answer (i : instruments) (l : line) (m : message) (s : state)
    : list order * state :=
  let c := channel_of s l in
  match m with
  | Strikes k velocity => struck i l k velocity s
  | Lifts k => turned (lifted (pedal c) (on_key l k)) s
  | Lifts_all => turned (lifted (pedal c) (fun n => same_line l (home n))) s
  | Silences => turned (silenced l) s
  | Sets which value => moved l (set_control c which value) s
  | Resets => moved l (reset c) s
  | Takes_bank value =>
      if snd l =? drum_line then ([], s)
      else moved l (with_sound c value (program c)) s
  | Takes_program value => moved l (with_sound c (bank c) value) s
  | Presses value => moved l (with_touch c value (wheel c)) s
  | Bends low high => moved l (with_touch c (pressure c) (high, low)) s
  | Says_nothing => ([], s)
  end.

(** What the sound thread calls for each message. *)
Definition hear (i : instruments) (l : line) (m : message) (s : state)
    : list order * state :=
  let (meeting, s1) := meet l s in
  let (orders, s2) := answer i l m s1 in
  (meeting ++ orders, s2).

(** So many frames have sounded. *)
Definition pass (frames : nat) (s : state) : list order * state :=
  turned (faded frames) s.

(** ---- Another moment of the song ---- *)

(** What was heard before a moment, without a sound: which keys are down, which
    notes the pedal keeps, and how every channel is set. *)
Definition no_sound : instruments :=
  {| takes := fun _ _ _ _ => [{| which := 0; its_class := 0; its_fades := 0 |}];
     cut_fades := 0 |}.

Definition hear_silently (l : line) (m : message) (s : state) : state :=
  snd (pass 0 (snd (hear no_sound l m s))).

Definition is_held (n : note) : bool :=
  match now n with Held => true | Kept => false | Falling _ => false end.
Definition is_kept (n : note) : bool :=
  match now n with Held => false | Kept => true | Falling _ => false end.

(** A note that sounds takes the life that its key has in [e]. Without one it
    fades: the message that would have ended it is not coming any more. *)
Definition as_in (e : state) (n : note) : turn :=
  match now n with
  | Falling remains => Stays (Falling remains)
  | _ =>
      let same := on_key (home n) (key n) in
      if existsb (fun m => same m && is_held m) (notes e) then Stays Held
      else if existsb (fun m => same m && is_kept m) (notes e) then Stays Kept
      else Falls (fades n)
  end.

(** The song goes on from the moment [e]: after an edit, or, with no notes in
    [e], at the beginning of a repeated part. *)
Definition take_up (e s : state) : list order * state :=
  let (orders, ns) := turn_all (as_in e) (notes s) in
  (map (fun l => Moves l (channel_of e l)) (map fst (channels s ++ channels e))
     ++ orders,
   {| channels := channels e; notes := ns; next_number := next_number s |}).

Definition without_notes (s : state) : state := with_notes s [].

(** Every note stops at once: the music was stopped, or sought elsewhere. *)
Definition stop_all (s : state) : list order * state :=
  turned (fun _ => Is_over) s.

(** ---- What the arithmetic can follow ---- *)

(** What it knows: the notes that sound, and the lines it was told of. *)
Record picture := { sounding : list nat; known : list line }.

Definition knows (n : nat) (p : picture) : bool := existsb (Nat.eqb n) (sounding p).

(** An order that cannot be followed gives nothing. *)
Definition obey (p : picture) (o : order) : option picture :=
  match o with
  | Moves l _ => Some {| sounding := sounding p; known := l :: known p |}
  | Begin n l _ _ _ _ =>
      if knows n p then None
      else if existsb (same_line l) (known p)
      then Some {| sounding := n :: sounding p; known := known p |}
      else None
  | Let_go n | Cut_off n => if knows n p then Some p else None
  | End n =>
      if knows n p
      then Some {| sounding := remove Nat.eq_dec n (sounding p); known := known p |}
      else None
  end.

Fixpoint obey_all (p : picture) (orders : list order) : option picture :=
  match orders with
  | [] => Some p
  | o :: rest =>
      match obey p o with None => None | Some p' => obey_all p' rest end
  end.

Definition numbers (ns : list note) : list nat := map number ns.

(** The arithmetic and the rules agree on which notes sound. *)
Definition agrees (p : picture) (s : state) : Prop :=
  (forall n, In n (sounding p) <-> In n (numbers (notes s))) /\
  (forall l, In l (map fst (channels s)) -> In l (known p)).

(** What holds of every state. *)
Definition sound_state (s : state) : Prop :=
  NoDup (numbers (notes s)) /\
  (forall n, In n (notes s) -> number n < next_number s) /\
  (forall n, In n (notes s) -> now n = Kept -> pedal (channel_of s (home n)) = true).

(** ---- Tables ---- *)

Lemma same_line_is : forall a b, same_line a b = true <-> a = b.
Proof.
  intros [a1 a2] [b1 b2]. unfold same_line. cbn [fst snd].
  rewrite andb_true_iff, !Nat.eqb_eq. split.
  - intros [-> ->]. reflexivity.
  - intros H. injection H as -> ->. split; reflexivity.
Qed.

Lemma same_line_itself : forall a, same_line a a = true.
Proof. intros a. apply same_line_is. reflexivity. Qed.

Lemma look_put : forall held l l' (v : held) t,
  look same_line l (put same_line l' v t) =
  if same_line l l' then Some v else look same_line l t.
Proof.
  intros held l l' v t. induction t as [| [k u] t IH].
  - cbn [put look]. reflexivity.
  - cbn [put]. destruct (same_line l' k) eqn:E.
    + apply same_line_is in E. subst k. cbn [look].
      destruct (same_line l l'); reflexivity.
    + cbn [look]. rewrite IH. destruct (same_line l k) eqn:E1; [| reflexivity].
      destruct (same_line l l') eqn:E2; [| reflexivity].
      apply same_line_is in E1, E2. subst. rewrite same_line_itself in E.
      discriminate.
Qed.

Lemma put_lines : forall held l (v : held) t x,
  In x (map fst (put same_line l v t)) <-> x = l \/ In x (map fst t).
Proof.
  intros held l v t x. induction t as [| [k u] t IH].
  - cbn. intuition congruence.
  - cbn [put]. destruct (same_line l k) eqn:E.
    + apply same_line_is in E. subst k. cbn [map fst In]. intuition congruence.
    + cbn [map fst In]. rewrite IH. intuition congruence.
Qed.

Lemma look_known : forall held l (t : list (line * held)) v,
  look same_line l t = Some v -> In l (map fst t).
Proof.
  intros held l t v. induction t as [| [k u] t IH]; cbn [look]; [discriminate |].
  destruct (same_line l k) eqn:E.
  - intros _. apply same_line_is in E. left. symmetry. exact E.
  - intros H. right. exact (IH H).
Qed.

Lemma channel_after_put : forall s l c l',
  channel_of (with_channel s l c) l' = if same_line l' l then c else channel_of s l'.
Proof.
  intros s l c l'. unfold channel_of, with_channel. cbn [channels].
  rewrite look_put. destruct (same_line l' l); reflexivity.
Qed.

(** ---- Turning notes ---- *)

Lemma becomes_same : forall n t m,
  In m (becomes n t) ->
  number m = number n /\ home m = home n /\ key m = key n /\ fades m = fades n.
Proof.
  intros n t m H. destruct t; cbn [becomes In] in H; try contradiction;
    destruct H as [<- | []]; repeat split.
Qed.

(** A note that is not falling now was left as it is. *)
Lemma becomes_stays : forall n t m,
  In m (becomes n t) -> (forall remains, now m <> Falling remains) ->
  t = Stays (now m) /\ class m = class n.
Proof.
  intros n t m H Hnot. destruct t as [l | r | r |]; cbn [becomes In] in H;
    try contradiction; destruct H as [<- | []]; cbn [with_life cut_short now class] in *;
    [split; reflexivity | |]; exfalso; exact (Hnot r eq_refl).
Qed.

Lemma turn_all_in : forall f ns m,
  In m (snd (turn_all f ns)) -> exists n, In n ns /\ In m (becomes n (f n)).
Proof.
  intros f ns m. induction ns as [| n ns IH]; [intros [] |].
  cbn [turn_all]. destruct (turn_all f ns) as [orders others]. cbn [snd] in *.
  intros H. apply in_app_iff in H. destruct H as [H | H].
  - exists n. split; [left; reflexivity | exact H].
  - destruct (IH H) as (n0 & Hin & Hm). exists n0. split; [right; exact Hin | exact Hm].
Qed.

Lemma turn_all_numbers : forall f ns x,
  In x (numbers (snd (turn_all f ns))) -> In x (numbers ns).
Proof.
  intros f ns x H. unfold numbers in *. apply in_map_iff in H.
  destruct H as (m & <- & Hin). apply turn_all_in in Hin.
  destruct Hin as (n & Hin & Hm). apply becomes_same in Hm.
  destruct Hm as (-> & _). apply in_map. exact Hin.
Qed.

Lemma turn_all_once : forall f ns,
  NoDup (numbers ns) -> NoDup (numbers (snd (turn_all f ns))).
Proof.
  intros f ns. induction ns as [| n ns IH]; intros H; [constructor |].
  inversion H as [| x xs Hnot Hrest]. subst. specialize (IH Hrest).
  pose proof (turn_all_numbers f ns (number n)) as Hkept.
  cbn [turn_all]. destruct (turn_all f ns) as [orders others].
  cbn [snd] in IH, Hkept.
  destruct (f n); cbn [becomes app snd numbers map with_life cut_short number];
    try exact IH;
    (constructor; [intros Hin; apply Hnot; apply Hkept; exact Hin | exact IH]).
Qed.

Lemma knows_is : forall n p, knows n p = true <-> In n (sounding p).
Proof.
  intros n p. unfold knows. rewrite existsb_exists. split.
  - intros (x & Hin & E). apply Nat.eqb_eq in E. subst x. exact Hin.
  - intros H. exists n. split; [exact H | apply Nat.eqb_refl].
Qed.

Lemma obey_more : forall a p b,
  obey_all p (a ++ b) =
  match obey_all p a with None => None | Some p' => obey_all p' b end.
Proof.
  intros a. induction a as [| o a IH]; intros p b; [reflexivity |].
  cbn [app obey_all]. destruct (obey p o); [apply IH | reflexivity].
Qed.

(** Orders about notes that sound can be followed, and afterwards those that are
    not over still sound. *)
Lemma turn_all_obeyed : forall f ns p,
  NoDup (numbers ns) ->
  (forall x, In x (numbers ns) -> In x (sounding p)) ->
  exists p', obey_all p (fst (turn_all f ns)) = Some p' /\ known p' = known p /\
    forall x, In x (sounding p') <->
      In x (sounding p) /\ (In x (numbers ns) -> In x (numbers (snd (turn_all f ns)))).
Proof.
  intros f ns. induction ns as [| n ns IH]; intros p Honce Hin.
  - exists p. split; [reflexivity | split; [reflexivity |]]. intros x.
    cbn. tauto.
  - inversion Honce as [| y ys Hnot Hrest]. subst.
    assert (Hn : knows (number n) p = true) by (apply knows_is, Hin; left; reflexivity).
    pose proof (turn_all_numbers f ns) as Hkept.
    cbn [turn_all]. specialize (IH) as IH0.
    destruct (turn_all f ns) as [orders others]. cbn [fst snd] in IH0, Hkept.
    assert (Same : exists p', obey_all p orders = Some p' /\ known p' = known p /\
      forall x, In x (sounding p') <->
        In x (sounding p) /\ (In x (numbers ns) -> In x (numbers others))).
    { apply IH0; [exact Hrest |]. intros x Hx. apply Hin. right. exact Hx. }
    destruct (f n) as [l | r | r |]; cbn [says becomes app fst snd obey_all obey];
      rewrite ?Hn.
    1-3: destruct Same as (p' & Hobey & Hknown & Hiff); exists p';
      (split; [exact Hobey | split; [exact Hknown |]]);
      intros x; rewrite Hiff; cbn [numbers map with_life cut_short number In];
      fold (numbers ns); fold (numbers others);
      (split; [tauto |]);
      intros [Hp Hx]; (split; [exact Hp |]); intros Hns;
      destruct (Hx (or_intror Hns)) as [<- | Ho];
      [exfalso; apply Hnot; exact Hns | exact Ho].
    set (p1 := {| sounding := remove Nat.eq_dec (number n) (sounding p);
                  known := known p |}).
    destruct (IH0 p1 Hrest) as (p' & Hobey & Hknown & Hiff).
    { intros x Hx. unfold p1. cbn [sounding]. apply in_in_remove.
      - intros ->. apply Hnot. exact Hx.
      - apply Hin. right. exact Hx. }
    exists p'. split; [exact Hobey | split; [exact Hknown |]].
    intros x. rewrite Hiff. unfold p1. cbn [sounding numbers map In].
    fold (numbers ns). split.
    + intros [Hr Hx]. apply in_remove in Hr. destruct Hr as [Hp Hne].
      split; [exact Hp |]. intros [E | Hns]; [congruence | exact (Hx Hns)].
    + intros [Hp Hx]. split; [| tauto]. apply in_in_remove; [| exact Hp].
      intros ->. apply Hnot, Hkept, Hx. left. reflexivity.
Qed.

Lemma turned_channels : forall f s, channels (snd (turned f s)) = channels s.
Proof.
  intros f s. unfold turned. destruct (turn_all f (notes s)). reflexivity.
Qed.

Lemma turned_notes : forall f s, notes (snd (turned f s)) = snd (turn_all f (notes s)).
Proof.
  intros f s. unfold turned. destruct (turn_all f (notes s)). reflexivity.
Qed.

Lemma turned_number : forall f s, next_number (snd (turned f s)) = next_number s.
Proof.
  intros f s. unfold turned. destruct (turn_all f (notes s)). reflexivity.
Qed.

Lemma turned_channel_of : forall f s l,
  channel_of (snd (turned f s)) l = channel_of s l.
Proof. intros f s l. unfold channel_of. rewrite turned_channels. reflexivity. Qed.

Lemma turned_obeyed : forall f s p,
  sound_state s -> agrees p s ->
  exists p', obey_all p (fst (turned f s)) = Some p' /\ agrees p' (snd (turned f s)).
Proof.
  intros f s p (Honce & _ & _) (Hiff & Hknown).
  destruct (turn_all_obeyed f (notes s) p Honce) as (p' & Hobey & Hk & Hafter).
  { intros x Hx. apply Hiff. exact Hx. }
  exists p'. split.
  - unfold turned. destruct (turn_all f (notes s)). exact Hobey.
  - split.
    + intros x. rewrite Hafter, Hiff, turned_notes. split.
      * intros [Hx Hstill]. exact (Hstill Hx).
      * intros Hx. split; [| tauto]. exact (turn_all_numbers f _ _ Hx).
    + intros l. rewrite turned_channels, Hk. apply Hknown.
Qed.

(** A turn that keeps no note by itself keeps the state sound. *)
Lemma turned_sound : forall f s,
  sound_state s ->
  (forall n, In n (notes s) -> f n = Stays Kept ->
     now n = Kept \/ pedal (channel_of s (home n)) = true) ->
  sound_state (snd (turned f s)).
Proof.
  intros f s (Honce & Hless & Hkept) Hf. split; [| split].
  - rewrite turned_notes. apply turn_all_once. exact Honce.
  - intros m Hm. rewrite turned_notes in Hm. rewrite turned_number.
    apply turn_all_in in Hm. destruct Hm as (n & Hin & Hm).
    apply becomes_same in Hm. destruct Hm as (-> & _). exact (Hless n Hin).
  - intros m Hm Hnow. rewrite turned_notes in Hm. rewrite turned_channel_of.
    apply turn_all_in in Hm. destruct Hm as (n & Hin & Hm).
    pose proof (becomes_same _ _ _ Hm) as (_ & -> & _).
    apply becomes_stays in Hm; [| congruence]. rewrite Hnow in Hm.
    destruct (Hf n Hin (proj1 Hm)) as [H | H]; [exact (Hkept n Hin H) | exact H].
Qed.

(** ---- Beginning notes ---- *)

Lemma begin_all_numbers : forall l k t v rs n,
  numbers (snd (begin_all l k t v rs n)) = seq n (length rs).
Proof.
  intros l k t v rs. induction rs as [| r rs IH]; intros n; [reflexivity |].
  cbn [begin_all]. specialize (IH (S n)).
  destruct (begin_all l k t v rs (S n)) as [orders others]. cbn [snd] in *.
  cbn [numbers map number length seq]. fold (numbers others). rewrite IH.
  reflexivity.
Qed.

Lemma begin_all_notes : forall l k t v rs n m,
  In m (snd (begin_all l k t v rs n)) ->
  now m = Held /\ home m = l /\ key m = k /\
  exists r, In r rs /\ class m = its_class r /\ fades m = its_fades r.
Proof.
  intros l k t v rs. induction rs as [| r rs IH]; intros n m; [intros [] |].
  cbn [begin_all]. specialize (IH (S n) m).
  destruct (begin_all l k t v rs (S n)) as [orders others]. cbn [snd] in *.
  intros [<- | H].
  - cbn [now home key class fades]. repeat (split; [reflexivity |]).
    exists r. split; [left; reflexivity | split; reflexivity].
  - destruct (IH H) as (H1 & H2 & H3 & r' & Hr & H4).
    repeat (split; [assumption |]). exists r'. split; [right; exact Hr | exact H4].
Qed.

Lemma begin_all_obeyed : forall l k t v rs n p,
  In l (known p) -> (forall x, In x (sounding p) -> x < n) ->
  exists p', obey_all p (fst (begin_all l k t v rs n)) = Some p' /\
    known p' = known p /\
    forall x, In x (sounding p') <-> In x (sounding p) \/ n <= x < n + length rs.
Proof.
  intros l k t v rs. induction rs as [| r rs IH]; intros n p Hl Hless.
  - exists p. split; [reflexivity | split; [reflexivity |]]. intros x.
    cbn [length]. split; [tauto |]. intros [H | H]; [exact H | lia].
  - cbn [begin_all].
    set (p1 := {| sounding := n :: sounding p; known := known p |}).
    destruct (IH (S n) p1 Hl) as (p' & Hobey & Hk & Hiff).
    { unfold p1. cbn [sounding In]. intros x [<- | H]; [lia |].
      specialize (Hless x H). lia. }
    destruct (begin_all l k t v rs (S n)) as [orders others]. cbn [fst] in *.
    exists p'. split; [| split; [exact Hk |]].
    + cbn [obey_all obey].
      destruct (knows n p) eqn:E.
      { apply knows_is in E. specialize (Hless n E). lia. }
      assert (Hin : existsb (same_line l) (known p) = true).
      { apply existsb_exists. exists l. split; [exact Hl | apply same_line_itself]. }
      rewrite Hin. exact Hobey.
    + intros x. rewrite Hiff. unfold p1. cbn [sounding In length].
      split; [intros [[<- | H] | H] | intros [H | H]]; try lia; try tauto.
Qed.

(** ---- The pieces of an answer ---- *)

(** What a step does: its orders can be followed, and both sides still agree. *)
Definition follows (s : state) (result : list order * state) : Prop :=
  sound_state (snd result) /\
  forall p, agrees p s ->
    exists p', obey_all p (fst result) = Some p' /\ agrees p' (snd result).

Lemma follows_nothing : forall s, sound_state s -> follows s ([], s).
Proof.
  intros s H. split; [exact H |]. intros p Hp. exists p. split; [reflexivity | exact Hp].
Qed.

Lemma meet_follows : forall l s, sound_state s -> follows s (meet l s).
Proof.
  intros l s Hs. unfold meet.
  destruct (look same_line l (channels s)) as [c |] eqn:E.
  - apply follows_nothing. exact Hs.
  - cbv zeta. split; cbn [fst snd].
    + destruct Hs as (H1 & H2 & H3). split; [exact H1 | split; [exact H2 |]].
      intros n Hn Hnow. rewrite channel_after_put. cbn [with_channel notes] in Hn.
      destruct (same_line (home n) l) eqn:El; [| exact (H3 n Hn Hnow)].
      apply same_line_is in El. rewrite <- El. exact (H3 n Hn Hnow).
    + intros p (Hiff & Hknown). eexists. split; [reflexivity |].
      split; [exact Hiff |]. intros x Hx. cbn [known].
      cbn [with_channel channels] in Hx. apply put_lines in Hx.
      destruct Hx as [-> | Hx]; [left; reflexivity | right; exact (Hknown x Hx)].
Qed.

Lemma meet_knows : forall l s, In l (map fst (channels (snd (meet l s)))).
Proof.
  intros l s. unfold meet.
  destruct (look same_line l (channels s)) as [c |] eqn:E.
  - exact (look_known _ _ _ _ E).
  - cbv zeta. cbn [snd with_channel channels]. apply put_lines. left. reflexivity.
Qed.

Lemma meet_channel : forall l s l',
  channel_of (snd (meet l s)) l' = channel_of s l'.
Proof.
  intros l s l'. unfold meet.
  destruct (look same_line l (channels s)) as [c |] eqn:E; [reflexivity |].
  cbv zeta. cbn [snd]. rewrite channel_after_put.
  destruct (same_line l' l) eqn:El; [| reflexivity].
  apply same_line_is in El. subst l'. reflexivity.
Qed.

Lemma meet_notes : forall l s, notes (snd (meet l s)) = notes s.
Proof.
  intros l s. unfold meet. destruct (look same_line l (channels s)); reflexivity.
Qed.

Lemma lifted_follows : forall l lifts s,
  sound_state s ->
  (forall n, lifts n = true -> home n = l) ->
  follows s (turned (lifted (pedal (channel_of s l)) lifts) s).
Proof.
  intros l lifts s Hs Hl. split.
  - apply turned_sound; [exact Hs |]. intros n _. unfold lifted.
    destruct (now n) as [| | remains]; [| left; reflexivity | discriminate].
    destruct (lifts n) eqn:E; [| discriminate]. rewrite (Hl n E).
    destruct (pedal (channel_of s l)); [right; reflexivity | discriminate].
  - intros p Hp. exact (turned_obeyed _ s p Hs Hp).
Qed.

Lemma stays_follows : forall f s,
  sound_state s -> (forall n, f n = Stays Kept -> now n = Kept) ->
  follows s (turned f s).
Proof.
  intros f s Hs Hf. split.
  - apply turned_sound; [exact Hs |]. intros n _ H. left. exact (Hf n H).
  - intros p Hp. exact (turned_obeyed _ s p Hs Hp).
Qed.

Lemma moved_follows : forall l c s, sound_state s -> follows s (moved l c s).
Proof.
  intros l c s (H1 & H2 & H3). unfold moved. cbv zeta.
  set (s1 := with_channel s l c).
  assert (Told : forall p, agrees p s ->
    agrees {| sounding := sounding p; known := l :: known p |} s1).
  { intros p (Hiff & Hknown). split; [exact Hiff |]. intros x Hx.
    unfold s1 in Hx. cbn [with_channel channels] in Hx. apply put_lines in Hx.
    destruct Hx as [-> | Hx]; [left; reflexivity | right; exact (Hknown x Hx)]. }
  destruct (pedal c) eqn:E.
  - split; cbn [fst snd].
    + split; [exact H1 | split; [exact H2 |]]. intros n Hn Hnow. unfold s1.
      rewrite channel_after_put. destruct (same_line (home n) l); [exact E |].
      exact (H3 n Hn Hnow).
    + intros p Hp. eexists. split; [reflexivity | exact (Told p Hp)].
  - (* Without the pedal nothing on this line stays kept. *)
    assert (Hafter : sound_state (snd (turned (freed l) s1))).
    { split; [| split].
      - rewrite turned_notes. apply turn_all_once. exact H1.
      - intros m Hm. rewrite turned_notes in Hm. rewrite turned_number.
        apply turn_all_in in Hm. destruct Hm as (n & Hin & Hm).
        apply becomes_same in Hm. destruct Hm as (-> & _). exact (H2 n Hin).
      - intros m Hm Hnow. rewrite turned_notes in Hm. rewrite turned_channel_of.
        apply turn_all_in in Hm. destruct Hm as (n & Hin & Hm).
        pose proof (becomes_same _ _ _ Hm) as (_ & -> & _).
        apply becomes_stays in Hm; [| congruence]. rewrite Hnow in Hm.
        destruct Hm as [Hx _].
        unfold freed in Hx. destruct (now n) as [| | remains] eqn:En;
          [discriminate | | discriminate].
        destruct (same_line l (home n)) eqn:El; [discriminate |].
        unfold s1. rewrite channel_after_put.
        destruct (same_line (home n) l) eqn:El'; [| exact (H3 n Hin En)].
        apply same_line_is in El'. rewrite El', same_line_itself in El.
        discriminate. }
    assert (Honce : NoDup (numbers (notes s1))) by exact H1.
    destruct (turned (freed l) s1) as [orders s2] eqn:Et. cbn [snd] in Hafter.
    split; cbn [fst snd]; [exact Hafter |]. intros p Hp.
    specialize (Told p Hp). destruct Told as (Hiff & Hknown).
    destruct (turn_all_obeyed (freed l) (notes s1) _ Honce
                (fun x Hx => proj2 (Hiff x) Hx)) as (p' & Hobey & Hk & Hx).
    unfold turned in Et. destruct (turn_all (freed l) (notes s1)) as [os ns] eqn:Ea.
    injection Et as <- <-. cbn [fst snd] in Hobey, Hx.
    exists p'. split; [exact Hobey |]. split.
    + intros x. rewrite Hx, Hiff. cbn [with_notes notes]. split.
      * intros [Hin Hstill]. exact (Hstill Hin).
      * intros Hin. split; [| tauto].
        pose proof (turn_all_numbers (freed l) (notes s1) x) as Hsub.
        rewrite Ea in Hsub. exact (Hsub Hin).
    + intros x Hin. rewrite Hk. apply Hknown. exact Hin.
Qed.

Lemma struck_follows : forall i l k v s,
  sound_state s -> In l (map fst (channels s)) -> follows s (struck i l k v s).
Proof.
  intros i l k v s Hs Hl. unfold struck. cbv zeta.
  set (c := channel_of s l).
  set (rs := takes i (bank c) (program c) (tuned c k) v).
  destruct (lifted_follows l (on_key l k) s Hs) as (Hs1 & Ho1).
  { intros n Hn. apply andb_prop in Hn as [Hn _]. apply same_line_is in Hn.
    symmetry. exact Hn. }
  fold c in Hs1, Ho1.
  pose proof (turned_channels (lifted (pedal c) (on_key l k)) s) as Hc1.
  pose proof (turned_number (lifted (pedal c) (on_key l k)) s) as Hn1.
  destruct (turned (lifted (pedal c) (on_key l k)) s) as [lifting s1].
  cbn [fst snd] in *.
  destruct (stays_follows (cut i l (map its_class rs)) s1 Hs1) as (Hs2 & Ho2).
  { intros n. unfold cut. destruct (_ && _); [discriminate |].
    intros H. injection H as H. exact H. }
  pose proof (turned_channels (cut i l (map its_class rs)) s1) as Hc2.
  pose proof (turned_number (cut i l (map its_class rs)) s1) as Hn2.
  destruct (turned (cut i l (map its_class rs)) s1) as [cutting s2].
  cbn [fst snd] in *.
  pose proof (begin_all_numbers l k (tuned c k) v rs (next_number s)) as Hnew.
  pose proof (begin_all_notes l k (tuned c k) v rs (next_number s)) as Hheld.
  pose proof (begin_all_obeyed l k (tuned c k) v rs (next_number s)) as Hbegin.
  destruct (begin_all l k (tuned c k) v rs (next_number s)) as [beginning new].
  cbn [fst snd] in *. destruct Hs2 as (Honce & Hless & Hkept).
  rewrite Hn2, Hn1 in Hless.
  split; cbn [fst snd].
  - split; [| split]; cbn [notes next_number].
    + unfold numbers. rewrite map_app. fold (numbers (notes s2)) (numbers new).
      rewrite Hnew. apply NoDup_app; [exact Honce | apply seq_NoDup |].
      intros x Hx Hx'. apply in_seq in Hx'. unfold numbers in Hx.
      apply in_map_iff in Hx. destruct Hx as (n & <- & Hin).
      specialize (Hless n Hin). lia.
    + intros n Hn. apply in_app_iff in Hn. destruct Hn as [Hn | Hn].
      * specialize (Hless n Hn). lia.
      * assert (Hin : In (number n) (numbers new)) by (apply in_map; exact Hn).
        rewrite Hnew in Hin. apply in_seq in Hin. lia.
    + intros n Hn Hnow. apply in_app_iff in Hn. destruct Hn as [Hn | Hn].
      * specialize (Hkept n Hn Hnow). unfold channel_of in *. cbn [channels].
        rewrite Hc2, Hc1 in Hkept. exact Hkept.
      * destruct (Hheld n Hn) as (H & _). congruence.
  - intros p Hp. destruct (Ho1 p Hp) as (p1 & Hobey1 & Hp1).
    destruct (Ho2 p1 Hp1) as (p2 & Hobey2 & Hiff2 & Hknown2).
    destruct (Hbegin p2) as (p3 & Hobey3 & Hk3 & Hiff3).
    { apply Hknown2. rewrite Hc2, Hc1. exact Hl. }
    { intros x Hx. apply Hiff2 in Hx. unfold numbers in Hx.
      apply in_map_iff in Hx. destruct Hx as (n & <- & Hin). exact (Hless n Hin). }
    exists p3. split.
    + rewrite obey_more, Hobey1, obey_more, Hobey2. exact Hobey3.
    + split.
      * intros x. rewrite Hiff3, Hiff2. cbn [notes]. unfold numbers.
        rewrite map_app, in_app_iff. fold (numbers (notes s2)) (numbers new).
        rewrite Hnew, in_seq. reflexivity.
      * intros x Hx. rewrite Hk3. apply Hknown2. rewrite Hc2, Hc1. exact Hx.
Qed.

(** ---- What is promised ---- *)

Lemma answer_follows : forall i l m s,
  sound_state s -> In l (map fst (channels s)) -> follows s (answer i l m s).
Proof.
  intros i l m s Hs Hl. unfold answer. cbv zeta.
  destruct m; try (apply moved_follows; exact Hs).
  - apply struck_follows; assumption.
  - apply lifted_follows; [exact Hs |]. intros n Hn.
    apply andb_prop in Hn as [Hn _]. apply same_line_is in Hn. symmetry. exact Hn.
  - apply lifted_follows; [exact Hs |]. intros n Hn.
    apply same_line_is in Hn. symmetry. exact Hn.
  - apply stays_follows; [exact Hs |]. intros n. unfold silenced.
    destruct (same_line l (home n)); [discriminate |].
    intros H. injection H as H. exact H.
  - destruct (snd l =? drum_line);
      [apply follows_nothing; exact Hs | apply moved_follows; exact Hs].
  - apply follows_nothing. exact Hs.
Qed.

(** Whatever message comes, the arithmetic can follow what it is told, and both
    sides agree on the notes that sound. *)
Theorem every_message_can_be_followed : forall i l m s,
  sound_state s -> follows s (hear i l m s).
Proof.
  intros i l m s Hs. unfold hear.
  destruct (meet_follows l s Hs) as (Hs1 & Ho1).
  pose proof (meet_knows l s) as Hl.
  destruct (meet l s) as [meeting s1]. cbn [fst snd] in *.
  destruct (answer_follows i l m s1 Hs1 Hl) as (Hs2 & Ho2).
  destruct (answer i l m s1) as [orders s2]. cbn [fst snd] in *.
  split; cbn [fst snd]; [exact Hs2 |]. intros p Hp.
  destruct (Ho1 p Hp) as (p1 & Hobey1 & Hp1).
  destruct (Ho2 p1 Hp1) as (p2 & Hobey2 & Hp2).
  exists p2. split; [rewrite obey_more, Hobey1; exact Hobey2 | exact Hp2].
Qed.

Lemma faded_keeps : forall frames n, faded frames n = Stays Kept -> now n = Kept.
Proof.
  intros frames n. unfold faded. destruct (now n) as [| | remains];
    [discriminate | reflexivity |].
  destruct (remains <=? frames); discriminate.
Qed.

Theorem time_can_be_followed : forall frames s,
  sound_state s -> follows s (pass frames s).
Proof.
  intros frames s Hs. apply stays_follows; [exact Hs |].
  intros n. apply faded_keeps.
Qed.

Theorem silence_is_a_state : sound_state silence.
Proof.
  split; [constructor | split]; intros n [].
Qed.

Lemma existsb_found : forall (f : note -> bool) ns,
  existsb f ns = true -> exists n, In n ns /\ f n = true.
Proof. intros f ns H. apply existsb_exists. exact H. Qed.

Lemma as_in_finds : forall e n l,
  as_in e n = Stays l -> (forall remains, l <> Falling remains) ->
  exists m, In m (notes e) /\ home m = home n /\ key m = key n /\ now m = l.
Proof.
  intros e n l Hl Hnot.
  assert (Search : forall (f : note -> bool) found,
    (forall m, f m = true -> now m = found) ->
    existsb (fun m => on_key (home n) (key n) m && f m) (notes e) = true ->
    exists m, In m (notes e) /\ home m = home n /\ key m = key n /\ now m = found).
  { intros f found Hf Hs. apply existsb_found in Hs. destruct Hs as (m & Hm & Hs).
    apply andb_prop in Hs as [Hkey Hs]. apply andb_prop in Hkey as [Hline Hkey].
    apply same_line_is in Hline. apply Nat.eqb_eq in Hkey.
    exists m. split; [exact Hm | split; [symmetry; exact Hline |]].
    split; [symmetry; exact Hkey | exact (Hf m Hs)]. }
  assert (Hheld : forall m, is_held m = true -> now m = Held).
  { intros m. unfold is_held. destruct (now m); congruence. }
  assert (Hkept : forall m, is_kept m = true -> now m = Kept).
  { intros m. unfold is_kept. destruct (now m); congruence. }
  unfold as_in in Hl. cbv zeta in Hl.
  destruct (existsb (fun m => on_key (home n) (key n) m && is_held m) (notes e))
    eqn:Eh;
    [| destruct (existsb (fun m => on_key (home n) (key n) m && is_kept m) (notes e))
         eqn:Ek];
    destruct (now n) as [| | remains]; try discriminate;
    injection Hl as <-; try (exfalso; exact (Hnot remains eq_refl)).
  1-2: exact (Search is_held Held Hheld Eh).
  1-2: exact (Search is_kept Kept Hkept Ek).
Qed.

(** A jump can be followed too. *)
Theorem a_jump_can_be_followed : forall e s,
  sound_state e -> sound_state s -> follows s (take_up e s).
Proof.
  intros e s (_ & _ & He) (H1 & H2 & _). unfold take_up.
  pose proof (turn_all_once (as_in e) (notes s) H1) as Honce.
  pose proof (turn_all_in (as_in e) (notes s)) as Hin.
  pose proof (turn_all_numbers (as_in e) (notes s)) as Hsub.
  pose proof (turn_all_obeyed (as_in e) (notes s)) as Hobey.
  destruct (turn_all (as_in e) (notes s)) as [orders ns]. cbn [fst snd] in *.
  split; cbn [fst snd].
  - split; [exact Honce | split]; cbn [notes next_number].
    + intros m Hm. destruct (Hin m Hm) as (n & Hn & Hx).
      apply becomes_same in Hx. destruct Hx as (-> & _). exact (H2 n Hn).
    + intros m Hm Hnow. destruct (Hin m Hm) as (n & Hn & Hx).
      pose proof (becomes_same _ _ _ Hx) as (_ & -> & _).
      apply becomes_stays in Hx; [| congruence]. destruct Hx as [Hx _].
      rewrite Hnow in Hx. apply as_in_finds in Hx; [| discriminate].
      destruct Hx as (k & Hk & Hhome & _ & Hkept).
      change (channel_of {| channels := channels e; notes := ns;
                            next_number := next_number s |} (home n))
        with (channel_of e (home n)).
      rewrite <- Hhome. exact (He k Hk Hkept).
  - intros p (Hiff & Hknown).
    assert (Told : forall ls p0, exists p1,
      obey_all p0 (map (fun l => Moves l (channel_of e l)) ls) = Some p1 /\
      sounding p1 = sounding p0 /\
      forall x, In x ls \/ In x (known p0) -> In x (known p1)).
    { intros ls. induction ls as [| l ls IH]; intros p0.
      - exists p0. split; [reflexivity | split; [reflexivity |]].
        intros x [[] | H]. exact H.
      - cbn [map obey_all obey].
        destruct (IH {| sounding := sounding p0; known := l :: known p0 |})
          as (p1 & Hp1 & Hsame & Hall).
        exists p1. split; [exact Hp1 | split; [exact Hsame |]].
        intros x [[<- | H] | H]; apply Hall; cbn [known In]; tauto. }
    destruct (Told (map fst (channels s ++ channels e)) p)
      as (p1 & Hp1 & Hsame & Hall).
    destruct (Hobey p1 H1) as (p2 & Hp2 & Hk2 & Hiff2).
    { intros x Hx. rewrite Hsame. apply Hiff. exact Hx. }
    exists p2. split; [rewrite obey_more, Hp1; exact Hp2 |].
    split; cbn [notes channels].
    + intros x. rewrite Hiff2, Hsame, Hiff. split.
      * intros [Hx Hstill]. exact (Hstill Hx).
      * intros Hx. split; [exact (Hsub x Hx) | tauto].
    + intros x Hx. rewrite Hk2. apply Hall. left.
      rewrite map_app, in_app_iff. right. exact Hx.
Qed.

(** After a jump a note goes on only if its key or its pedal is down there. *)
Theorem after_a_jump_nothing_hangs : forall e s n,
  In n (notes (snd (take_up e s))) ->
  (exists remains, now n = Falling remains) \/
  exists m, In m (notes e) /\ home m = home n /\ key m = key n /\ now m = now n.
Proof.
  intros e s n. unfold take_up.
  pose proof (turn_all_in (as_in e) (notes s) n) as Hin.
  destruct (turn_all (as_in e) (notes s)) as [orders ns]. cbn [snd notes] in *.
  intros H. destruct (Hin H) as (n0 & _ & Hl).
  pose proof (becomes_same _ _ _ Hl) as (_ & -> & -> & _).
  destruct (now n) as [| | remains] eqn:Enow; [| | left; exists remains; reflexivity];
    right; (apply becomes_stays in Hl; [| congruence]); destruct Hl as [Hl _];
    rewrite Enow in Hl; (apply as_in_finds; [exact Hl | discriminate]).
Qed.

Theorem a_stop_stops_everything : forall s, notes (snd (stop_all s)) = [].
Proof.
  intros s. unfold stop_all. rewrite turned_notes.
  induction (notes s) as [| n ns IH]; [reflexivity |].
  cbn [turn_all]. destruct (turn_all (fun _ => Is_over) ns). exact IH.
Qed.

Theorem a_stop_can_be_followed : forall s, sound_state s -> follows s (stop_all s).
Proof. intros s Hs. apply stays_follows; [exact Hs | discriminate]. Qed.

(** A lifted key is held no more, and neither is any on a line that lifts all. *)
Theorem a_lifted_key_is_not_held : forall i l k s n,
  In n (notes (snd (hear i l (Lifts k) s))) ->
  home n = l -> key n = k -> now n <> Held.
Proof.
  intros i l k s n. unfold hear. destruct (meet l s) as [meeting s1].
  cbn [answer]. cbv zeta.
  pose proof (turned_notes (lifted (pedal (channel_of s1 l)) (on_key l k)) s1) as E.
  destruct (turned _ s1) as [orders s2]. cbn [snd] in *. rewrite E.
  intros Hn Hhome Hkey Hnow. apply turn_all_in in Hn. destruct Hn as (n0 & _ & Hx).
  pose proof (becomes_same _ _ _ Hx) as (_ & Eh & Ek & _).
  rewrite Eh in Hhome. rewrite Ek in Hkey.
  apply becomes_stays in Hx; [| congruence]. destruct Hx as [Hx _].
  rewrite Hnow in Hx. unfold lifted in Hx.
  destruct (now n0); [| discriminate | discriminate].
  unfold on_key in Hx. rewrite Hhome, Hkey, same_line_itself, Nat.eqb_refl in Hx.
  cbn [andb] in Hx. destruct (pedal (channel_of s1 l)); discriminate.
Qed.

Theorem lifting_all_holds_none : forall i l s n,
  In n (notes (snd (hear i l Lifts_all s))) -> home n = l -> now n <> Held.
Proof.
  intros i l s n. unfold hear. destruct (meet l s) as [meeting s1].
  cbn [answer]. cbv zeta.
  pose proof (turned_notes (lifted (pedal (channel_of s1 l))
                              (fun n => same_line l (home n))) s1) as E.
  destruct (turned _ s1) as [orders s2]. cbn [snd] in *. rewrite E.
  intros Hn Hhome Hnow. apply turn_all_in in Hn. destruct Hn as (n0 & _ & Hx).
  pose proof (becomes_same _ _ _ Hx) as (_ & Eh & _). rewrite Eh in Hhome.
  apply becomes_stays in Hx; [| congruence]. destruct Hx as [Hx _].
  rewrite Hnow in Hx. unfold lifted in Hx.
  destruct (now n0); [| discriminate | discriminate].
  rewrite Hhome, same_line_itself in Hx.
  destruct (pedal (channel_of s1 l)); discriminate.
Qed.

Theorem silencing_a_line_leaves_nothing_on_it : forall i l s n,
  In n (notes (snd (hear i l Silences s))) -> home n <> l.
Proof.
  intros i l s n. unfold hear. destruct (meet l s) as [meeting s1].
  cbn [answer]. cbv zeta.
  pose proof (turned_notes (silenced l) s1) as E.
  destruct (turned (silenced l) s1) as [orders s2]. cbn [snd] in *. rewrite E.
  intros Hn Hhome. apply turn_all_in in Hn. destruct Hn as (n0 & _ & Hx).
  pose proof (becomes_same _ _ _ Hx) as (_ & Eh & _). rewrite Eh in Hhome.
  unfold silenced in Hx. rewrite Hhome, same_line_itself in Hx. exact Hx.
Qed.

(** ---- A strike ---- *)

(** A strike begins one note for each recording, with the key down. The notes
    that sounded before keep their numbers under the new ones. Of those, none on
    this key is held any more, and none is left in a class of a new one. *)
Theorem a_strike_begins_its_notes_and_ends_its_class : forall i l k v s n,
  sound_state s ->
  In n (notes (snd (hear i l (Strikes k v) s))) ->
  let c := channel_of s l in
  let recordings := takes i (bank c) (program c) (tuned c k) v in
  if number n <? next_number s then
    (home n = l -> key n = k -> now n <> Held) /\
    (home n = l -> class n <> 0 -> ~ In (class n) (map its_class recordings))
  else now n = Held /\ home n = l /\ key n = k /\
       exists r, In r recordings /\ class n = its_class r.
Proof.
  intros i l k v s n Hs. unfold hear.
  destruct (meet_follows l s Hs) as (Hs1 & _).
  pose proof (meet_channel l s l) as Hc.
  assert (Hnum : next_number (snd (meet l s)) = next_number s).
  { unfold meet. destruct (look same_line l (channels s)); reflexivity. }
  destruct (meet l s) as [meeting s1]. cbn [snd] in *. cbn [answer]. cbv zeta.
  unfold struck. cbv zeta. rewrite Hc.
  set (c := channel_of s l).
  set (rs := takes i (bank c) (program c) (tuned c k) v).
  pose proof (turned_notes (lifted (pedal c) (on_key l k)) s1) as E1.
  destruct (turned (lifted (pedal c) (on_key l k)) s1) as [lifting s2].
  cbn [snd] in E1.
  pose proof (turned_notes (cut i l (map its_class rs)) s2) as E2.
  destruct (turned (cut i l (map its_class rs)) s2) as [cutting s3].
  cbn [snd] in E2.
  pose proof (begin_all_notes l k (tuned c k) v rs (next_number s1) n) as Hnew.
  pose proof (begin_all_numbers l k (tuned c k) v rs (next_number s1)) as Hnumbers.
  destruct (begin_all l k (tuned c k) v rs (next_number s1)) as [beginning new].
  cbn [snd notes] in *. intros Hn. apply in_app_iff in Hn.
  destruct Hn as [Hn | Hn].
  - rewrite E2 in Hn. apply turn_all_in in Hn. destruct Hn as (n2 & Hn2 & Hx2).
    rewrite E1 in Hn2. apply turn_all_in in Hn2. destruct Hn2 as (n1 & Hn1 & Hx1).
    pose proof (becomes_same _ _ _ Hx2) as (N2 & L2 & K2 & _).
    pose proof (becomes_same _ _ _ Hx1) as (N1 & L1 & K1 & _).
    destruct Hs1 as (_ & Hless & _). specialize (Hless n1 Hn1).
    rewrite Hnum in Hless.
    destruct (Nat.ltb_spec (number n) (next_number s)); [| lia]. split.
    + intros Hhome Hkey Hnow.
      apply becomes_stays in Hx2; [| congruence]. rewrite Hnow in Hx2.
      destruct Hx2 as [Hx2 _]. unfold cut in Hx2.
      destruct (_ && _); [discriminate |]. injection Hx2 as Hx2.
      apply becomes_stays in Hx1; [| congruence]. rewrite Hx2 in Hx1.
      destruct Hx1 as [Hx1 _]. unfold lifted, on_key in Hx1.
      rewrite <- L1, <- K1, <- L2, <- K2, Hhome, Hkey in Hx1.
      rewrite same_line_itself, Nat.eqb_refl in Hx1. cbn [andb] in Hx1.
      destruct (now n1); [destruct (pedal c) | |]; discriminate.
    + intros Hhome Hclass Hin. unfold cut in Hx2.
      rewrite <- L2, Hhome, same_line_itself in Hx2. cbn [andb] in Hx2.
      destruct (ends_class (map its_class rs) n2) eqn:Ecut;
        cbn [becomes In] in Hx2; destruct Hx2 as [<- | []];
        cbn [with_life cut_short class] in *; [exact (Hclass eq_refl) |].
      unfold ends_class in Ecut. apply andb_false_iff in Ecut.
      destruct Ecut as [Ecut | Ecut].
      * apply negb_false_iff, Nat.eqb_eq in Ecut. exact (Hclass Ecut).
      * assert (Hyes : existsb (Nat.eqb (class n2)) (map its_class rs) = true).
        { apply existsb_exists. exists (class n2).
          split; [exact Hin | apply Nat.eqb_refl]. }
        congruence.
  - assert (Hin : In (number n) (numbers new)) by (apply in_map; exact Hn).
    rewrite Hnumbers, Hnum in Hin. apply in_seq in Hin.
    destruct (Nat.ltb_spec (number n) (next_number s)); [lia |].
    destruct (Hnew Hn) as (H1 & H2 & H3 & r & Hr & H4 & _).
    split; [exact H1 | split; [exact H2 | split; [exact H3 |]]].
    exists r. split; [exact Hr | exact H4].
Qed.

(** ---- Every note ends ---- *)

(** No note fades longer than [longest]. *)
Definition ends_within (longest : nat) (s : state) : Prop :=
  forall n, In n (notes s) ->
    fades n <= longest /\ forall remains, now n = Falling remains -> remains <= longest.

Definition font_within (longest : nat) (i : instruments) : Prop :=
  cut_fades i <= longest /\
  forall b p k v r, In r (takes i b p k v) -> its_fades r <= longest.

Lemma turned_ends : forall f longest s,
  ends_within longest s ->
  (forall n remains, In n (notes s) ->
     f n = Stays (Falling remains) \/ f n = Falls remains \/ f n = Is_cut remains ->
     remains <= longest) ->
  ends_within longest (snd (turned f s)).
Proof.
  intros f longest s Hs Hf m Hm. rewrite turned_notes in Hm.
  apply turn_all_in in Hm. destruct Hm as (n & Hn & Hx).
  pose proof (becomes_same _ _ _ Hx) as (_ & _ & _ & ->).
  destruct (Hs n Hn) as [Hfades _]. split; [exact Hfades |].
  intros remains Hnow. apply (Hf n remains Hn).
  destruct (f n) as [x | r | r |]; cbn [becomes In] in Hx; try contradiction;
    destruct Hx as [<- | []]; cbn [with_life cut_short now] in Hnow.
  - left. congruence.
  - right. left. congruence.
  - right. right. congruence.
Qed.

Lemma moved_ends : forall longest l c s,
  ends_within longest s -> ends_within longest (snd (moved l c s)).
Proof.
  intros longest l c s Hs. unfold moved. cbv zeta.
  destruct (pedal c); [exact Hs |].
  pose proof (turned_ends (freed l) longest (with_channel s l c) Hs) as H.
  destruct (turned (freed l) (with_channel s l c)) as [orders s2].
  cbn [snd] in *. apply H. intros n remains Hn Hf. destruct (Hs n Hn) as [H1 H2].
  unfold freed in Hf. destruct (now n) as [| | rest'].
  - destruct Hf as [Hf | [Hf | Hf]]; discriminate.
  - destruct (same_line l (home n)); destruct Hf as [Hf | [Hf | Hf]];
      try discriminate. injection Hf as <-. exact H1.
  - destruct Hf as [Hf | [Hf | Hf]]; try discriminate. injection Hf as <-.
    apply H2. reflexivity.
Qed.

Lemma lifted_ends : forall longest down lifts s,
  ends_within longest s -> ends_within longest (snd (turned (lifted down lifts) s)).
Proof.
  intros longest down lifts s Hs. apply turned_ends; [exact Hs |].
  intros n remains Hn Hf. destruct (Hs n Hn) as [H1 H2]. unfold lifted in Hf.
  destruct (now n) as [| | rest'].
  - destruct (lifts n); [destruct down |]; destruct Hf as [Hf | [Hf | Hf]];
      try discriminate. injection Hf as <-. exact H1.
  - destruct Hf as [Hf | [Hf | Hf]]; discriminate.
  - destruct Hf as [Hf | [Hf | Hf]]; try discriminate. injection Hf as <-.
    apply H2. reflexivity.
Qed.

Theorem every_fade_has_a_limit : forall longest i l m s,
  font_within longest i -> ends_within longest s ->
  ends_within longest (snd (hear i l m s)).
Proof.
  intros longest i l m s (Hcut & Hfont) Hs. unfold hear.
  pose proof (meet_notes l s) as Hsame.
  assert (Hs1 : ends_within longest (snd (meet l s))).
  { intros n Hn. rewrite Hsame in Hn. exact (Hs n Hn). }
  destruct (meet l s) as [meeting s1]. cbn [snd] in Hs1. clear Hsame Hs.
  assert (G : ends_within longest (snd (answer i l m s1))).
  { unfold answer. cbv zeta.
    destruct m; try (apply moved_ends; exact Hs1);
      try (apply lifted_ends; exact Hs1); try exact Hs1.
    - unfold struck. cbv zeta. set (c := channel_of s1 l).
      set (rs := takes i (bank c) (program c) (tuned c key0) velocity).
      pose proof (lifted_ends longest (pedal c) (on_key l key0) s1 Hs1) as H1.
      destruct (turned (lifted (pedal c) (on_key l key0)) s1) as [lifting s2].
      cbn [snd] in H1.
      pose proof (turned_ends (cut i l (map its_class rs)) longest s2 H1) as H2.
      destruct (turned (cut i l (map its_class rs)) s2) as [cutting s3].
      cbn [snd] in H2.
      pose proof (begin_all_notes l key0 (tuned c key0) velocity rs (next_number s1))
        as H3.
      destruct (begin_all l key0 (tuned c key0) velocity rs (next_number s1))
        as [beginning new].
      cbn [snd] in *. intros n Hn. cbn [notes] in Hn. apply in_app_iff in Hn.
      destruct Hn as [Hn | Hn].
      + apply H2; [| exact Hn]. intros n2 remains Hn2 Hf. destruct (H1 n2 Hn2) as [_ H].
        unfold cut in Hf. destruct (_ && _); destruct Hf as [Hf | [Hf | Hf]];
          try discriminate; injection Hf as Hf; [lia | apply H; exact Hf].
      + destruct (H3 n Hn) as (Hnow & _ & _ & r & Hr & _ & Hfades).
        split; [rewrite Hfades; exact (Hfont _ _ _ _ r Hr) |].
        intros remains E. congruence.
    - apply turned_ends; [exact Hs1 |]. intros n remains Hn Hf.
      destruct (Hs1 n Hn) as [_ H]. unfold silenced in Hf.
      destruct (same_line l (home n)); destruct Hf as [Hf | [Hf | Hf]];
        try discriminate. injection Hf as Hf. apply H. exact Hf.
    - destruct (snd l =? drum_line); [exact Hs1 | apply moved_ends; exact Hs1]. }
  destruct (answer i l m s1). exact G.
Qed.

Lemma once_same : forall ns a b,
  NoDup (numbers ns) -> In a ns -> In b ns -> number a = number b -> a = b.
Proof.
  intros ns a b. induction ns as [| n ns IH]; intros Honce Ha Hb E; [contradiction |].
  inversion Honce as [| y ys Hnot Hrest]. subst.
  destruct Ha as [-> | Ha], Hb as [-> | Hb]; [reflexivity | | | exact (IH Hrest Ha Hb E)].
  - exfalso. apply Hnot. rewrite E. apply in_map. exact Hb.
  - exfalso. apply Hnot. rewrite <- E. apply in_map. exact Ha.
Qed.

(** [m] is what a falling note [n] can have become: it falls on, or it was cut,
    and then it has no class any more. *)
Definition falls_on (i : instruments) (remains : nat) (n m : note) : Prop :=
  (now m = Falling remains /\ class m = class n) \/
  (now m = Falling (cut_fades i) /\ class n <> 0 /\ class m = 0).

Definition leaves_falling (i : instruments) (f : note -> turn) : Prop :=
  forall n remains, now n = Falling remains ->
    f n = Stays (Falling remains) \/ f n = Is_over \/
    (f n = Is_cut (cut_fades i) /\ class n <> 0).

Lemma turned_falls_on : forall i f s n m remains,
  leaves_falling i f -> NoDup (numbers (notes s)) ->
  In n (notes s) -> now n = Falling remains ->
  In m (notes (snd (turned f s))) -> number m = number n ->
  falls_on i remains n m.
Proof.
  intros i f s n m remains Hf Honce Hn Hnow Hm E. rewrite turned_notes in Hm.
  apply turn_all_in in Hm. destruct Hm as (n0 & Hn0 & Hx).
  pose proof (becomes_same _ _ _ Hx) as (E0 & _).
  assert (n0 = n) as -> by (apply (once_same (notes s)); congruence).
  destruct (Hf n remains Hnow) as [Hc | [Hc | [Hc Hclass]]]; rewrite Hc in Hx;
    cbn [becomes In] in Hx; try contradiction; destruct Hx as [<- | []].
  - left. split; reflexivity.
  - right. split; [reflexivity | split; [exact Hclass | reflexivity]].
Qed.

Lemma falls_on_again : forall i r r' n m m',
  falls_on i r n m -> now m = Falling r' -> falls_on i r' m m' -> falls_on i r n m'.
Proof.
  intros i r r' n m m' [[H1 H2] | (H1 & H2 & H3)] Hnow [[H4 H5] | (H4 & H5 & H6)].
  - left. split; congruence.
  - right. split; [exact H4 | split; [congruence | exact H6]].
  - right. split; [congruence | split; [exact H2 | congruence]].
  - exfalso. exact (H5 H3).
Qed.

Lemma lifted_leaves : forall i down lifts, leaves_falling i (lifted down lifts).
Proof. intros i down lifts n r H. unfold lifted. rewrite H. left. reflexivity. Qed.

Lemma freed_leaves : forall i l, leaves_falling i (freed l).
Proof. intros i l n r H. unfold freed. rewrite H. left. reflexivity. Qed.

Lemma silenced_leaves : forall i l, leaves_falling i (silenced l).
Proof.
  intros i l n r H. unfold silenced. rewrite H.
  destruct (same_line l (home n)); [right; left | left]; reflexivity.
Qed.

Lemma cut_leaves : forall i l classes, leaves_falling i (cut i l classes).
Proof.
  intros i l classes n r H. unfold cut. rewrite H.
  destruct (same_line l (home n) && ends_class classes n) eqn:E;
    [right; right | left; reflexivity].
  split; [reflexivity |]. apply andb_prop in E as [_ E].
  apply andb_prop in E as [E _]. apply negb_true_iff, Nat.eqb_neq in E. exact E.
Qed.

(** No message makes a falling note last. Its fade goes on, or another note of
    its class cuts it, and that happens to a note once. *)
Theorem a_falling_note_falls_on : forall i l k s n m remains,
  sound_state s -> In n (notes s) -> now n = Falling remains ->
  In m (notes (snd (hear i l k s))) -> number m = number n ->
  falls_on i remains n m.
Proof.
  intros i l k s n m remains Hs Hn Hnow. unfold hear.
  destruct (meet_follows l s Hs) as (Hs1 & _).
  pose proof (meet_notes l s) as Hsame.
  destruct (meet l s) as [meeting s1]. cbn [snd] in *. rewrite <- Hsame in Hn.
  clear Hsame Hs s.
  assert (Asis : forall s, sound_state s -> In n (notes s) ->
            In m (notes s) -> number m = number n -> falls_on i remains n m).
  { intros s2 (Honce & _) Hn2 Hm2 E. left.
    rewrite (once_same (notes s2) m n Honce Hm2 Hn2 E).
    split; [exact Hnow | reflexivity]. }
  assert (Moved : forall c, In m (notes (snd (moved l c s1))) ->
            number m = number n -> falls_on i remains n m).
  { intros c. unfold moved. cbv zeta. destruct (pedal c); [exact (Asis s1 Hs1 Hn) |].
    pose proof (turned_falls_on i (freed l) (with_channel s1 l c) n m remains
                  (freed_leaves i l) (proj1 Hs1) Hn Hnow) as H.
    destruct (turned (freed l) (with_channel s1 l c)). exact H. }
  assert (G : In m (notes (snd (answer i l k s1))) -> number m = number n ->
              falls_on i remains n m).
  { unfold answer. cbv zeta. destruct k as [k v | k | | | which' value | | value |
                                             value | value | low high |];
      try exact (Moved _); try exact (Asis s1 Hs1 Hn).
    - unfold struck. cbv zeta. set (c := channel_of s1 l).
      set (rs := takes i (bank c) (program c) (tuned c k) v).
      destruct (lifted_follows l (on_key l k) s1 Hs1) as (Hs2 & _).
      { intros x Hx. apply andb_prop in Hx as [Hx _]. apply same_line_is in Hx.
        symmetry. exact Hx. }
      fold c in Hs2.
      pose proof (turned_falls_on i (lifted (pedal c) (on_key l k)) s1) as Hlift.
      pose proof (turned_notes (lifted (pedal c) (on_key l k)) s1) as E1.
      destruct (turned (lifted (pedal c) (on_key l k)) s1) as [lifting s2].
      cbn [snd] in Hs2, Hlift, E1.
      pose proof (turned_falls_on i (cut i l (map its_class rs)) s2) as Hcut.
      pose proof (turned_notes (cut i l (map its_class rs)) s2) as E2.
      destruct (turned (cut i l (map its_class rs)) s2) as [cutting s3].
      cbn [snd] in Hcut, E2.
      pose proof (begin_all_numbers l k (tuned c k) v rs (next_number s1)) as Hnew.
      destruct (begin_all l k (tuned c k) v rs (next_number s1)) as [beginning new].
      cbn [snd notes] in *. intros Hm E. apply in_app_iff in Hm.
      destruct Hm as [Hm | Hm].
      + pose proof Hm as Hback. rewrite E2 in Hback. apply turn_all_in in Hback.
        destruct Hback as (n2 & Hn2 & Hx2).
        apply becomes_same in Hx2. destruct Hx2 as (N2 & _).
        assert (H1 : falls_on i remains n n2).
        { apply (Hlift n n2 remains (lifted_leaves _ _ _) (proj1 Hs1) Hn Hnow Hn2).
          congruence. }
        assert (Hfall : exists r, now n2 = Falling r)
          by (destruct H1 as [[H1 _] | (H1 & _)]; eexists; exact H1).
        destruct Hfall as (r & Hr).
        apply (falls_on_again i remains r n n2 m H1 Hr).
        exact (Hcut n2 m r (cut_leaves _ _ _) (proj1 Hs2) Hn2 Hr Hm N2).
      + exfalso. assert (Hin : In (number m) (numbers new)) by (apply in_map; exact Hm).
        rewrite Hnew in Hin. apply in_seq in Hin.
        destruct Hs1 as (_ & Hless & _). specialize (Hless n Hn). lia.
    - exact (turned_falls_on i _ s1 n m remains (lifted_leaves _ _ _)
               (proj1 Hs1) Hn Hnow).
    - exact (turned_falls_on i _ s1 n m remains (lifted_leaves _ _ _)
               (proj1 Hs1) Hn Hnow).
    - exact (turned_falls_on i _ s1 n m remains (silenced_leaves _ _)
               (proj1 Hs1) Hn Hnow).
    - destruct (snd l =? drum_line); [exact (Asis s1 Hs1 Hn) | exact (Moved _)]. }
  destruct (answer i l k s1). exact G.
Qed.

(** With every key lifted and every pedal up, the last note is over after the
    longest fade. *)
Theorem after_the_last_key_it_is_quiet : forall longest s,
  sound_state s -> ends_within longest s ->
  (forall n, In n (notes s) -> now n <> Held) ->
  (forall l, pedal (channel_of s l) = false) ->
  notes (snd (pass longest s)) = [].
Proof.
  intros longest s (_ & _ & Hkept) Hends Hheld Hup. unfold pass.
  rewrite turned_notes.
  assert (Hall : forall n, In n (notes s) -> faded longest n = Is_over).
  { intros n Hn. unfold faded. destruct (now n) as [| | remains] eqn:E.
    - contradiction (Hheld n Hn E).
    - specialize (Hkept n Hn E). rewrite Hup in Hkept. discriminate.
    - destruct (Hends n Hn) as [_ H]. specialize (H remains E).
      destruct (Nat.leb_spec remains longest); [reflexivity | lia]. }
  revert Hall. generalize (notes s) as ns. intros ns Hall.
  induction ns as [| n ns IH]; [reflexivity |].
  cbn [turn_all]. rewrite (Hall n (or_introl eq_refl)).
  specialize (IH (fun m Hm => Hall m (or_intror Hm))).
  destruct (turn_all (faded longest) ns). exact IH.
Qed.

(** ---- Going somewhere else in the song ---- *)

(** How the channels are set does not depend on the instruments. So where a
    song is entered in the middle, every channel is as if it had been played up
    to there. *)
Lemma moved_channels : forall l c s,
  channels (snd (moved l c s)) = put same_line l c (channels s).
Proof.
  intros l c s. unfold moved. cbv zeta. destruct (pedal c); [reflexivity |].
  pose proof (turned_channels (freed l) (with_channel s l c)) as H.
  destruct (turned (freed l) (with_channel s l c)). exact H.
Qed.

Lemma hear_channels : forall i j l m s t,
  channels s = channels t ->
  channels (snd (hear i l m s)) = channels (snd (hear j l m t)).
Proof.
  intros i j l m s t H. unfold hear, meet, channel_of. rewrite H.
  assert (G : forall s t, channels s = channels t ->
    channels (snd (answer i l m s)) = channels (snd (answer j l m t))).
  { clear. intros s t H. unfold answer, channel_of. cbv zeta. rewrite H.
    destruct m; rewrite ?turned_channels, ?moved_channels; try exact H;
      try (rewrite H; reflexivity).
    - assert (E : forall i s, channels (snd (struck i l key0 velocity s)) = channels s).
      { clear. intros i s. unfold struck. cbv zeta.
        destruct (turned _ s) as [a s1]. destruct (turned _ s1) as [b s2].
        destruct (begin_all _ _ _ _ _ _) as [d new]. reflexivity. }
      rewrite !E. exact H.
    - destruct (snd l =? drum_line); [exact H |].
      rewrite !moved_channels, H. reflexivity. }
  destruct (look same_line l (channels t)) as [c |].
  - specialize (G s t H). destruct (answer i l m s), (answer j l m t). exact G.
  - cbv zeta.
    match goal with
    | |- context [with_channel s l ?c] =>
        assert (H' : channels (with_channel s l c) = channels (with_channel t l c))
          by (cbn [with_channel channels]; rewrite H; reflexivity);
        specialize (G _ _ H');
        destruct (answer i l m (with_channel s l c)),
                 (answer j l m (with_channel t l c)); exact G
    end.
Qed.

(** Messages one after another, each with its line. *)
Definition hear_all (i : instruments) (ms : list (line * message)) (s : state) : state :=
  fold_left (fun s m => snd (hear i (fst m) (snd m) s)) ms s.

Definition hear_all_silently (ms : list (line * message)) (s : state) : state :=
  fold_left (fun s m => hear_silently (fst m) (snd m) s) ms s.

Theorem a_moment_has_the_channels_of_the_song : forall i ms s t,
  channels s = channels t ->
  channels (hear_all_silently ms s) = channels (hear_all i ms t).
Proof.
  intros i ms. induction ms as [| [l m] ms IH]; intros s t H; [exact H |].
  cbn [hear_all_silently hear_all fold_left fst snd]. apply IH.
  unfold hear_silently, pass. rewrite turned_channels.
  apply hear_channels. exact H.
Qed.

Theorem a_moment_is_a_state : forall l m s,
  sound_state s -> sound_state (hear_silently l m s).
Proof.
  intros l m s Hs. unfold hear_silently.
  apply (time_can_be_followed 0).
  exact (proj1 (every_message_can_be_followed no_sound l m s Hs)).
Qed.
