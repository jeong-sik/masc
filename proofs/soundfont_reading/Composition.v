(** Where the rules of the music player meet. [music_notes] decides which notes sound,
    [music_stages] how long their stages last, and [soundfont_reading] what a font has
    for a key. tools/music-rules/sounder.ml puts them together by hand. The first part of
    this file says what it does, the second what the arithmetic makes of the orders. *)

From Stdlib Require Import Bool List Lia PeanoNat BinNat BinInt Nnat.
From MascMusicNotes Require MusicNotesLaws.
From MascMusicStages Require MusicStagesLaws.
From MascSoundfontReading Require SoundfontReadingLaws.
Import ListNotations.

Module Notes := MusicNotesLaws.
Module Stages := MusicStagesLaws.
Module Font := SoundfontReadingLaws.

Section Player.
Variable rate : N.

(** ---- What sounder.ml does ---- *)

(** Where the eight settings of the volume begin. [Font.recording_of] writes a value for
    every setting, so none is missing. *)
Definition volume_settings : nat := 33.
Definition volume (key : nat) (r : Font.recording) : Stages.lengths :=
  let setting i := nth (volume_settings + i) (Font.values r) 0%Z in
  Stages.volume_lengths rate (N.of_nat key)
    {| Stages.delay := setting 0; Stages.attack := setting 1; Stages.hold := setting 2;
       Stages.decay := setting 3; Stages.loses := setting 4; Stages.release := setting 5;
       Stages.hold_by_key := setting 6; Stages.decay_by_key := setting 7 |}.

(** The stages are counted in blocks, the life of a note in frames. *)
Definition frames (blocks : N) : nat := N.to_nat (blocks * Stages.block).

(** One preset of a font on its way in. [prepare] gives a list of steps, and the page runs
    them in this order, with other calls between them if it likes. Each step finds the
    recordings of [steps] next in line. *)
Record preparation := {
  its_font : Font.font;
  called : nat * nat;
  found : list (N * Font.recording);
  steps : list (list Font.recording)
}.

(** sounder.ml does not keep the font beside the recordings of a preset. It is here so
    that the theorems can name it. *)
Record player := {
  presets : list ((nat * nat) * (Font.font * list (N * Font.recording)));
  recordings : list (N * Font.recording);
  preparations : list preparation;
  state : Notes.state
}.

Definition new : player :=
  {| presets := []; recordings := []; preparations := []; state := Notes.silence |}.

Definition finds (p : player) (which : nat) : option Font.recording :=
  Notes.look N.eqb (N.of_nat which) (recordings p).

Definition kept (p : player) (bank program : nat)
    : option (Font.font * list (N * Font.recording)) :=
  Notes.look Notes.same_line (bank, program) (presets p).

Definition of_preset (f : Font.font) (bank program : nat) : list Font.recording :=
  match Font.preset_for f (N.of_nat bank) (N.of_nat program) with
  | None => []
  | Some x => Font.recordings f x
  end.

(** Each step asks for the recordings of a font that has one zone of the preset and one
    zone of its instrument. *)
Definition one_by_one (f : Font.font) (x : Font.preset) : list (list Font.recording) :=
  flat_map (fun o =>
    match Font.entry (Font.instruments f) (fst o) with
    | None => []
    | Some i =>
        map (fun n =>
          Font.recordings
            {| Font.sound_at := Font.sound_at f; Font.sound_size := Font.sound_size f;
               Font.headers := Font.headers f;
               Font.instruments :=
                 [{| Font.for_all := Font.for_all i; Font.single := [n] |}];
               Font.presets := Font.presets f |}
            {| Font.bank := Font.bank x; Font.program := Font.program x;
               Font.parts :=
                 {| Font.for_all := Font.for_all (Font.parts x);
                    Font.single := [(0%N, snd o)] |} |}) (Font.single i)
    end) (Font.single (Font.parts x)).

Definition prepared (f : Font.font) (bank program : nat) : preparation :=
  {| its_font := f; called := (bank, program); found := [];
     steps :=
       match Font.preset_for f (N.of_nat bank) (N.of_nat program) with
       | None => []
       | Some x => one_by_one f x
       end |}.

Definition instead {A} (which : nat) (now : list A) (l : list A) : list A :=
  firstn which l ++ now ++ skipn (S which) l.

(** The recordings that a step teaches with their numbers, and the tables after that. The
    last step teaches none. It puts the instrument there. *)
Definition step (p : player) (which : nat) : list (N * Font.recording) * player :=
  match nth_error (preparations p) which with
  | None => ([], p)
  | Some q =>
      match steps q with
      | [] =>
          ([], {| presets :=
                    Notes.put Notes.same_line (called q) (its_font q, found q) (presets p);
                  recordings := recordings p;
                  preparations := instead which [] (preparations p);
                  state := state p |})
      | now :: later =>
          let learned := Font.numbered (N.of_nat (length (recordings p))) now in
          (learned,
            {| presets := presets p;
               recordings :=
                 fold_left (fun t r => Notes.put N.eqb (fst r) (snd r) t) learned
                   (recordings p);
               preparations :=
                 instead which
                   [{| its_font := its_font q; called := called q;
                       found := found q ++ learned; steps := later |}] (preparations p);
               state := state p |})
      end
  end.

Definition instruments (p : player) : Notes.instruments :=
  {| Notes.takes := fun bank program key velocity =>
       map (fun r =>
              {| Notes.which := N.to_nat (fst r);
                 Notes.its_class := N.to_nat (Font.ending (snd r));
                 Notes.its_fades := frames (Stages.fades (volume key (snd r))) |})
         (Font.struck
            (match kept p bank program with Some (_, known) => known | None => [] end)
            (N.of_nat key) (N.of_nat velocity));
     Notes.cut_fades := frames (Stages.cut_blocks rate) |}.

Inductive call :=
  | Prepare (f : Font.font) (bank program : nat)
  | Step (which : nat)
  | Hear (port status first second : nat)
  | Pass (passed : nat)
  | Take_up (moment : Notes.state)
  | Stop
  | Release.

Definition line_of (port status : nat) : Notes.line := (port, status mod 16).
Definition message_of (status first second : nat) : Notes.message :=
  Notes.read (status / 16) first second.

(** The channel, the key and the velocity, if the call asks for a strike. *)
Definition asks (p : player) (c : call) : option (Notes.channel * nat * nat) :=
  match c with
  | Hear port status first second =>
      match message_of status first second with
      | Notes.Strikes k velocity =>
          Some (Notes.channel_of (state p) (line_of port status), k, velocity)
      | _ => None
      end
  | _ => None
  end.

(** The same, if the instrument is there. The rules ask what a key takes once in a strike
    and never else. *)
Definition strike (p : player) (c : call) : option (Notes.channel * nat * nat) :=
  match asks p c with
  | Some (d, k, velocity) =>
      match kept p (Notes.bank d) (Notes.program d) with
      | Some _ => Some (d, k, velocity)
      | None => None
      end
  | None => None
  end.

(** What the rules answer. A strike of an instrument that nobody prepared raises
    [Not_prepared] before the state is written: no order comes, and nothing changes. *)
Definition ruled (p : player) (c : call) : list Notes.order * Notes.state :=
  match c with
  | Prepare _ _ _ | Step _ => ([], state p)
  | Hear port status first second =>
      match asks p c, strike p c with
      | Some _, None => ([], state p)
      | _, _ =>
          Notes.hear (instruments p) (line_of port status) (message_of status first second)
            (state p)
      end
  | Pass passed => Notes.pass passed (state p)
  | Take_up moment => Notes.take_up moment (state p)
  | Stop => Notes.stop_all (state p)
  | Release => Notes.take_up (Notes.without_notes (state p)) (state p)
  end.

(** What the arithmetic is taught before the orders come, and the tables after that. *)
Definition taught (p : player) (c : call) : list (N * Font.recording) * player :=
  match c with
  | Prepare f bank program =>
      ([], {| presets := presets p; recordings := recordings p;
              preparations := preparations p ++ [prepared f bank program];
              state := state p |})
  | Step which => step p which
  | _ => ([], p)
  end.

Definition after (p : player) (c : call) : player :=
  {| presets := presets (snd (taught p c)); recordings := recordings (snd (taught p c));
     preparations := preparations (snd (taught p c)); state := snd (ruled p c) |}.

(** ---- What the arithmetic in tools/sound makes of it ---- *)

(** It keeps the recordings in a row and refuses every number but the next. *)
Definition learns (known : option (list Font.recording)) (lesson : N * Font.recording)
    : option (list Font.recording) :=
  match known with
  | None => None
  | Some l =>
      if (fst lesson =? N.of_nat (length l))%N then Some (l ++ [snd lesson]) else None
  end.

(** What is left of the fade of a note, in frames: all of it until the note is let go,
    less from then on. It is told for a note at full volume. A quieter one is silent
    sooner. *)
Inductive voice := Will_fade (fade : nat) | Fades (remains : nat).

Definition follows (p : player) (n : nat) (v : option voice) (o : Notes.order)
    : option voice :=
  match o with
  | Notes.Moves _ _ => v
  | Notes.Begin n' _ _ key _ which =>
      if n' =? n
      then option_map (fun r => Will_fade (frames (Stages.fades (volume key r))))
             (finds p which)
      else v
  | Notes.Let_go n' =>
      if n' =? n
      then option_map (fun v => match v with Will_fade f | Fades f => Fades f end) v
      else v
  | Notes.Cut_off n' =>
      if n' =? n then Some (Fades (frames (Stages.cut_blocks rate))) else v
  | Notes.End n' => if n' =? n then None else v
  end.

Definition passed (c : call) : nat := match c with Pass passed => passed | _ => 0 end.
Definition later (passed : nat) (v : voice) : voice :=
  match v with Will_fade f => Will_fade f | Fades remains => Fades (remains - passed) end.

(** The frames of a call have sounded before its orders come. *)
Definition heard (p : player) (c : call) (w : nat -> option voice) (n : nat)
    : option voice :=
  fold_left (follows (after p c) n) (fst (ruled p c))
    (option_map (later (passed c)) (w n)).

(** ---- What the page can ask ---- *)

(** tools/music-rules/sounding.ml refuses data above 127, and every moment that it takes
    up began with silence. *)
Inductive moment : Notes.state -> Prop :=
  | The_beginning : moment Notes.silence
  | Heard_on : forall e port status first second,
      moment e -> second <= Notes.most ->
      moment (Notes.hear_silently (line_of port status)
                (message_of status first second) e)
  | Without_notes : forall e, moment e -> moment (Notes.without_notes e).

Definition possible (c : call) : Prop :=
  match c with
  | Hear _ _ _ second => second <= Notes.most
  | Take_up e => moment e
  | Prepare _ _ _ | Step _ | Pass _ | Stop | Release => True
  end.

(** A player that the page can bring about, and what the arithmetic was told until then of
    each number. *)
Inductive reached : player -> (nat -> option voice) -> Prop :=
  | At_first : reached new (fun _ => None)
  | After : forall p w c,
      reached p w -> possible c -> reached (after p c) (heard p c w).

(** ---- The tables ---- *)

Definition row (p : player) : list Font.recording := map snd (recordings p).

(** The numbers are 0, 1, 2 and so on. What is kept for a preset is what its font has for
    it, under numbers of the table. What a preparation has found and has yet to find is
    together what its font has. *)
Definition tidy (p : player) : Prop :=
  recordings p = Font.numbered 0 (row p) /\
  (forall bank program f known,
    kept p bank program = Some (f, known) ->
    map snd known = of_preset f bank program /\ incl known (recordings p)) /\
  (forall q, In q (preparations p) ->
    map snd (found q) ++ concat (steps q) =
      of_preset (its_font q) (fst (called q)) (snd (called q)) /\
    incl (found q) (recordings p)).

Lemma numbered_app : forall a b n,
  Font.numbered n (a ++ b) =
  Font.numbered n a ++ Font.numbered (n + N.of_nat (length a)) b.
Proof.
  intros a b. induction a as [| x a IH]; intros n.
  - cbn. rewrite N.add_0_r. reflexivity.
  - cbn [app Font.numbered length]. rewrite IH. do 3 f_equal. lia.
Qed.

Lemma numbered_row : forall l n, map snd (Font.numbered n l) = l.
Proof.
  intros l. induction l as [| x l IH]; intros n; [reflexivity |].
  cbn [Font.numbered map snd]. rewrite IH. reflexivity.
Qed.

Lemma put_next : forall l n r,
  Notes.put N.eqb (n + N.of_nat (length l))%N r (Font.numbered n l) =
  Font.numbered n (l ++ [r]).
Proof.
  intros l. induction l as [| x l IH]; intros n r.
  - cbn. rewrite N.add_0_r. reflexivity.
  - cbn [app Font.numbered Notes.put length].
    destruct (N.eqb_spec (n + N.of_nat (S (length l))) n); [lia |].
    replace (n + N.of_nat (S (length l)))%N with (n + 1 + N.of_nat (length l))%N by lia.
    rewrite IH. reflexivity.
Qed.

(** The host's table and the arithmetic's row grow alike. *)
Lemma both_learn : forall rs l,
  let lessons := Font.numbered (N.of_nat (length l)) rs in
  fold_left learns lessons (Some l) = Some (l ++ rs) /\
  fold_left (fun t r => Notes.put N.eqb (fst r) (snd r) t) lessons (Font.numbered 0 l) =
    Font.numbered 0 l ++ lessons.
Proof.
  intros rs l. cbv zeta. pose proof (numbered_app l rs 0) as App. cbn [N.add] in App.
  rewrite <- App. clear App. revert l.
  induction rs as [| r rs IH]; intros l; [rewrite app_nil_r; split; reflexivity |].
  destruct (IH (l ++ [r])) as [H1 H2]. rewrite <- app_assoc in H1, H2.
  rewrite length_app, Nat2N.inj_add in H1, H2.
  cbn [Font.numbered fold_left learns fst snd]. rewrite N.eqb_refl.
  pose proof (put_next l 0 r) as Next. cbn [N.add] in Next. rewrite Next.
  split; [exact H1 | exact H2].
Qed.

Lemma look_numbered : forall l n i,
  Notes.look N.eqb (n + i)%N (Font.numbered n l) = Font.entry l i.
Proof.
  intros l. induction l as [| x l IH]; intros n i; [reflexivity |].
  cbn [Font.numbered Notes.look Font.entry].
  destruct (N.eqb_spec (n + i) n), (N.eqb_spec i 0); try lia; [reflexivity |].
  replace (n + i)%N with (n + 1 + (i - 1))%N by lia. apply IH.
Qed.

Lemma finds_it : forall p r,
  tidy p -> In r (recordings p) -> finds p (N.to_nat (fst r)) = Some (snd r).
Proof.
  intros p [i r] (Hrow & _) H. unfold finds. cbn [fst snd]. rewrite Hrow in H |- *.
  apply Font.a_number_finds_its_recording in H. destruct H as [_ H].
  rewrite N.sub_0_r in H. rewrite N2Nat.id. exact (eq_trans (look_numbered _ 0 i) H).
Qed.

(** The steps together find what the font has for the preset, in the same order. *)
Lemma step_by_step : forall f x, concat (one_by_one f x) = Font.recordings f x.
Proof.
  intros f x. unfold one_by_one, Font.recordings at 2.
  induction (Font.single (Font.parts x)) as [| o zones IH]; [reflexivity |].
  cbn [flat_map]. rewrite concat_app, IH. f_equal.
  destruct (Font.entry (Font.instruments f) (fst o)) as [i |]; [| reflexivity].
  induction (Font.single i) as [| n ns IHn]; [reflexivity |].
  cbn [map concat flat_map]. rewrite IHn. f_equal.
  unfold Font.recordings. cbn. rewrite !app_nil_r. reflexivity.
Qed.

Lemma in_instead : forall A which now (l : list A) x,
  In x (instead which now l) -> In x now \/ In x l.
Proof.
  intros A which now l x H. unfold instead in H. rewrite !in_app_iff in H.
  destruct H as [H | [H | H]]; [right | left; exact H | right].
  - rewrite <- (firstn_skipn which l). apply in_or_app. left. exact H.
  - rewrite <- (firstn_skipn (S which) l). apply in_or_app. right. exact H.
Qed.

Lemma inside_the_font : forall f bank program r,
  In r (of_preset f bank program) -> Font.lies_inside (Font.sound_size f) r.
Proof.
  intros f bank program r H. unfold of_preset in H.
  destruct (Font.preset_for f _ _) as [x |]; [| contradiction].
  apply in_flat_map in H. destruct H as (o & _ & H).
  destruct (Font.entry (Font.instruments f) (fst o)) as [z |]; [| contradiction].
  apply in_flat_map in H. destruct H as (m & _ & H).
  destruct (Font.entry (Font.headers f) (fst m)) as [h |]; [| contradiction].
  exact (Font.recording_inside _ _ _ _ _ H).
Qed.

(** The font that the lessons of a call come from. *)
Definition source (p : player) (c : call) : option Font.font :=
  match c with
  | Step which => option_map its_font (nth_error (preparations p) which)
  | _ => None
  end.

Lemma teaching : forall p c,
  tidy p -> tidy (after p c) /\
  fold_left learns (fst (taught p c)) (Some (row p)) = Some (row (after p c)) /\
  forall r, In r (map snd (fst (taught p c))) ->
    exists f, source p c = Some f /\ Font.lies_inside (Font.sound_size f) r.
Proof.
  intros p c Ht.
  assert (Same : tidy (after p c) /\ row (after p c) = row p /\ fst (taught p c) = [] ->
    tidy (after p c) /\
    fold_left learns (fst (taught p c)) (Some (row p)) = Some (row (after p c)) /\
    forall r, In r (map snd (fst (taught p c))) ->
      exists f, source p c = Some f /\ Font.lies_inside (Font.sound_size f) r).
  { intros (H & Hr & He). rewrite He, Hr. split; [exact H | split; [reflexivity |]].
    intros r []. }
  destruct Ht as (Hrow & Hkept & Hfound).
  destruct c as [f bank program | which | | | | |];
    try (apply Same; split; [exact (conj Hrow (conj Hkept Hfound)) | split; reflexivity]).
  - apply Same. split; [| split; reflexivity].
    split; [exact Hrow | split; [exact Hkept |]]. intros q Hq. cbn in Hq.
    apply in_app_iff in Hq. destruct Hq as [Hq | [<- | []]]; [exact (Hfound q Hq) |].
    split; [| intros r []]. cbn [prepared found steps its_font called map app fst snd].
    unfold of_preset. destruct (Font.preset_for f _ _) as [x |]; [| reflexivity].
    apply step_by_step.
  - unfold after, taught, source, step in *.
    destruct (nth_error (preparations p) which) as [q |] eqn:Eq;
      [| apply Same; split; [exact (conj Hrow (conj Hkept Hfound)) | split; reflexivity]].
    destruct (Hfound q (nth_error_In _ _ Eq)) as [Hall Hin].
    destruct (steps q) as [| now later] eqn:Es.
    + apply Same. split; [| split; reflexivity].
      cbn [concat] in Hall. rewrite app_nil_r in Hall.
      split; [exact Hrow | split].
      * intros b g f known Hk. unfold kept in Hk. cbn [snd presets] in Hk.
        rewrite Notes.look_put in Hk.
        destruct (Notes.same_line (b, g) (called q)) eqn:El; [| exact (Hkept _ _ _ _ Hk)].
        apply Notes.same_line_is in El. rewrite <- El in Hall. injection Hk as <- <-.
        split; [exact Hall | exact Hin].
      * intros q' Hq'. apply in_instead in Hq'. destruct Hq' as [[] | Hq'].
        exact (Hfound q' Hq').
    + clear Same. cbn [fst snd presets recordings preparations option_map].
      replace (length (recordings p)) with (length (row p)) by apply length_map.
      destruct (both_learn now (row p)) as [Learned Kept].
      rewrite <- Hrow in Kept.
      set (lessons := Font.numbered (N.of_nat (length (row p))) now) in *.
      assert (Row : map snd (recordings p ++ lessons) = row p ++ now)
        by (unfold lessons; rewrite map_app, numbered_row; reflexivity).
      split; [split; [| split] | split].
      * unfold row. cbn [recordings]. rewrite Kept, Row, numbered_app, <- Hrow.
        reflexivity.
      * intros b g f known Hk. destruct (Hkept _ _ _ _ Hk) as [H1 H2].
        split; [exact H1 |]. cbn [recordings]. rewrite Kept. exact (incl_appl _ H2).
      * intros q' Hq'. cbn [preparations recordings] in *. rewrite Kept.
        apply in_instead in Hq'. destruct Hq' as [[<- | []] | Hq'].
        -- cbn [found steps its_font called]. split.
           ++ rewrite map_app. unfold lessons. rewrite numbered_row, <- app_assoc.
              exact Hall.
           ++ apply incl_app; [apply incl_appl, Hin | apply incl_appr, incl_refl].
        -- destruct (Hfound q' Hq') as [H1 H2].
           split; [exact H1 | exact (incl_appl _ H2)].
      * rewrite Learned. unfold row at 2. cbn [recordings]. rewrite Kept, Row. reflexivity.
      * intros r Hr. unfold lessons in Hr. rewrite numbered_row in Hr.
        exists (its_font q). split; [reflexivity |].
        apply (inside_the_font _ (fst (called q)) (snd (called q))). rewrite <- Hall.
        apply in_or_app. right. cbn [concat]. apply in_or_app. left. exact Hr.
Qed.

(** ---- The states ---- *)

(** The tenth channel of a port has the drum bank, and no other channel has it. *)
Definition drums_apart (s : Notes.state) : Prop :=
  forall l,
    Notes.bank (Notes.channel_of s l) = Notes.drum_bank <-> snd l = Notes.drum_line.

Lemma same_channels_apart : forall s t,
  Notes.channels t = Notes.channels s -> drums_apart s -> drums_apart t.
Proof. intros s t H Hs l. unfold Notes.channel_of. rewrite H. exact (Hs l). Qed.

Lemma controls_leave_the_bank : forall c which value,
  Notes.bank (Notes.set_control c which value) = Notes.bank c.
Proof.
  assert (Entering : forall c coarsely value,
    Notes.bank (Notes.enter c coarsely value) = Notes.bank c).
  { intros c coarsely value. unfold Notes.enter.
    destruct (Notes.chosen c) as [[| a] [| [| [| b]]]], coarsely; reflexivity. }
  intros c which value. unfold Notes.set_control. cbv zeta.
  repeat match goal with |- context [if ?b then _ else _] => destruct b end;
    rewrite ?Entering; reflexivity.
Qed.

Lemma hearing_keeps_drums_apart : forall i l status first second s,
  second <= Notes.most -> drums_apart s ->
  drums_apart (snd (Notes.hear i l (message_of status first second) s)).
Proof.
  intros i l status first second s Hsecond Hs. unfold Notes.hear.
  assert (Bank : forall b, message_of status first second = Notes.Takes_bank b ->
                 b <> Notes.drum_bank).
  { intros b. unfold message_of, Notes.read, Notes.read_control, Notes.most in *.
    repeat match goal with |- context [if ?t then _ else _] => destruct t end;
      try discriminate. intros H. injection H as <-. cbn. lia. }
  generalize dependent (message_of status first second). intros m Bank.
  assert (Hs1 : drums_apart (snd (Notes.meet l s)))
    by (intros l'; rewrite Notes.meet_channel; exact (Hs l')).
  destruct (Notes.meet l s) as [meeting s1]. cbn [snd] in Hs1.
  assert (Moved : forall c,
    (Notes.bank c = Notes.drum_bank <-> snd l = Notes.drum_line) ->
    drums_apart (snd (Notes.moved l c s1))).
  { intros c Hc l'. unfold Notes.channel_of. rewrite Notes.moved_channels, Notes.look_put.
    destruct (Notes.same_line l' l) eqn:E; [| exact (Hs1 l')].
    apply Notes.same_line_is in E. subst l'. exact Hc. }
  assert (G : drums_apart (snd (Notes.answer i l m s1))).
  { pose proof (Hs1 l) as Here. unfold Notes.answer. cbv zeta.
    destruct m as [k v | k | | | which value | | value | value | value | low high |];
      try exact Hs1; try (apply Moved; exact Here);
      try exact (same_channels_apart s1 _ (Notes.turned_channels _ _) Hs1).
    - apply (same_channels_apart s1); [| exact Hs1]. unfold Notes.struck. cbv zeta.
      destruct (Notes.turned _ s1) as [a t1]. destruct (Notes.turned _ t1) as [b t2].
      destruct (Notes.begin_all _ _ _ _ _ _). reflexivity.
    - apply Moved. rewrite controls_leave_the_bank. exact Here.
    - destruct (Nat.eqb_spec (snd l) Notes.drum_line) as [| Hl]; [exact Hs1 |].
      apply Moved. pose proof (Bank value eq_refl). split; intros H0; contradiction. }
  destruct (Notes.answer i l m s1). exact G.
Qed.

Lemma a_moment_is_apart : forall e, moment e -> Notes.sound_state e /\ drums_apart e.
Proof.
  intros e H.
  induction H as [| e port status first second He [IH1 IH2] Hd | e He [IH1 IH2]].
  - split; [exact Notes.silence_is_a_state |]. intros l. unfold Notes.channel_of. cbn.
    destruct (Nat.eqb_spec (snd l) Notes.drum_line); cbn; split; intros H; congruence.
  - split; [apply Notes.a_moment_is_a_state; exact IH1 |].
    refine (same_channels_apart _ _ (Notes.turned_channels _ _) _).
    apply hearing_keeps_drums_apart; assumption.
  - split; [| exact IH2]. split; [constructor | split]; intros n [].
Qed.

(** No font and no cut can ask for a longer fade. *)
Definition longest_fade : nat := frames (Stages.fade rate Stages.longest).

Lemma no_fade_is_longer : forall time, frames (Stages.fade rate time) <= longest_fade.
Proof.
  intros time. unfold longest_fade, frames, Stages.fade, Stages.whole.
  assert (H : (Stages.half_blocks rate time <= Stages.half_blocks rate Stages.longest)%N).
  { rewrite !Stages.half_blocks_is. apply N.Div0.div_le_mono, N.mul_le_mono_r.
    apply Stages.power_grows; [exact (Stages.steps_small time) | apply N.le_refl]. }
  apply (N.Div0.div_le_mono _ _ 2) in H. nia.
Qed.

Lemma every_font_keeps_to_it : forall p, Notes.font_within longest_fade (instruments p).
Proof.
  intros p. split; [apply no_fade_is_longer |]. intros b q k v r H.
  apply in_map_iff in H. destruct H as (x & <- & _). apply no_fade_is_longer.
Qed.

Lemma what_is_reached : forall p w,
  reached p w ->
  Notes.sound_state (state p) /\ drums_apart (state p) /\
  Notes.ends_within longest_fade (state p) /\ tidy p.
Proof.
  intros p w H. induction H as [| p w c Hp (Hs & Hd & He & Ht) Hc].
  - destruct (a_moment_is_apart _ The_beginning) as [Hs Hd].
    split; [exact Hs | split; [exact Hd |]]. split; [intros n [] |].
    split; [reflexivity | split; [| intros q []]].
    intros bank program f known H. discriminate H.
  - assert (Jump : forall e, Notes.sound_state e -> drums_apart e ->
      Notes.sound_state (snd (Notes.take_up e (state p))) /\
      drums_apart (snd (Notes.take_up e (state p))) /\
      Notes.ends_within longest_fade (snd (Notes.take_up e (state p)))).
    { intros e Hes Hed.
      split; [exact (proj1 (Notes.a_jump_can_be_followed _ _ Hes Hs)) | split].
      - refine (same_channels_apart e _ _ Hed).
        unfold Notes.take_up. destruct (Notes.turn_all _ _). reflexivity.
      - assert (Same : Notes.notes (snd (Notes.take_up e (state p))) =
                       Notes.notes (snd (Notes.turned (Notes.as_in e) (state p))))
          by (unfold Notes.take_up, Notes.turned; destruct (Notes.turn_all _ _);
              reflexivity).
        unfold Notes.ends_within. rewrite Same. apply Notes.turned_ends; [exact He |].
        intros n remains Hn Hf. destruct (He n Hn) as [Hall H].
        unfold Notes.as_in in Hf. cbv zeta in Hf. destruct (Notes.now n) as [| | r];
          repeat match type of Hf with context [if ?b then _ else _] => destruct b end;
          destruct Hf as [Hf | [Hf | Hf]]; try discriminate; injection Hf as <-;
          [exact Hall | exact Hall | exact (H r eq_refl)]. }
    assert (Goes : Notes.sound_state (state (after p c)) /\
                   drums_apart (state (after p c)) /\
                   Notes.ends_within longest_fade (state (after p c)));
      [| destruct Goes as (G1 & G2 & G3); split; [exact G1 | split; [exact G2 |]];
         split; [exact G3 | exact (proj1 (teaching p c Ht))]].
    cbn [after state].
    destruct c as [f bank program | which | port status first second | k | e | |];
      cbn [ruled]; try exact (conj Hs (conj Hd He)).
    + assert (Heard :
        Notes.sound_state (snd (Notes.hear (instruments p) (line_of port status)
                                  (message_of status first second) (state p))) /\
        drums_apart (snd (Notes.hear (instruments p) (line_of port status)
                                  (message_of status first second) (state p))) /\
        Notes.ends_within longest_fade
          (snd (Notes.hear (instruments p) (line_of port status)
                  (message_of status first second) (state p)))).
      { split; [exact (proj1 (Notes.every_message_can_be_followed _ _ _ _ Hs)) | split].
        - exact (hearing_keeps_drums_apart _ _ _ _ _ _ Hc Hd).
        - exact (Notes.every_fade_has_a_limit _ _ _ _ _ (every_font_keeps_to_it p) He). }
      destruct (asks _ _); [destruct (strike _ _) |];
        [exact Heard | exact (conj Hs (conj Hd He)) | exact Heard].
    + split; [exact (proj1 (Notes.time_can_be_followed k _ Hs)) | split].
      * exact (same_channels_apart _ _ (Notes.turned_channels _ _) Hd).
      * apply Notes.turned_ends; [exact He |]. intros n remains Hn Hf.
        destruct (He n Hn) as [_ H]. unfold Notes.faded in Hf.
        destruct (Notes.now n) as [| | r]; [| | destruct (r <=? k)];
          destruct Hf as [Hf | [Hf | Hf]]; try discriminate.
        injection Hf as <-. specialize (H r eq_refl). lia.
    + destruct (a_moment_is_apart _ Hc) as [Hes Hed]. exact (Jump e Hes Hed).
    + split; [exact (proj1 (Notes.a_stop_can_be_followed _ Hs)) | split].
      * exact (same_channels_apart _ _ (Notes.turned_channels _ _) Hd).
      * intros n Hn. rewrite Notes.a_stop_stops_everything in Hn. contradiction.
    + apply Jump; [| exact Hd]. split; [constructor | split]; intros n [].
Qed.

(** ---- Quiet, drums and lessons ---- *)

Lemma passing_by : forall passes p longest,
  (forall n, In n (Notes.notes (state p)) ->
     exists remains, Notes.now n = Notes.Falling remains /\ remains <= longest) ->
  passes <> [] -> longest <= list_sum passes ->
  Notes.notes (state (fold_left (fun q k => after q (Pass k)) passes p)) = [].
Proof.
  intros passes. induction passes as [| k passes IH]; intros p longest Hall Hsome Hsum;
    [contradiction Hsome; reflexivity |].
  assert (Left : forall m, In m (Notes.notes (state (after p (Pass k)))) ->
    exists remains, Notes.now m = Notes.Falling remains /\
                    remains <= longest - k /\ k < longest).
  { intros m Hm. cbn [after state ruled] in Hm. unfold Notes.pass in Hm.
    rewrite Notes.turned_notes in Hm. apply Notes.turn_all_in in Hm.
    destruct Hm as (n & Hn & Hm). destruct (Hall n Hn) as (r & Hr & Hle).
    unfold Notes.faded in Hm. rewrite Hr in Hm.
    destruct (Nat.leb_spec r k); [contradiction |]. destruct Hm as [<- | []].
    exists (r - k). split; [reflexivity | lia]. }
  change (list_sum (k :: passes)) with (k + list_sum passes) in Hsum. cbn [fold_left].
  destruct passes as [| k' passes].
  - cbn [fold_left]. cbn in Hsum.
    destruct (Notes.notes (state (after p (Pass k)))) as [| m ms]; [reflexivity |].
    destruct (Left m (or_introl eq_refl)) as (r & _ & _ & H). lia.
  - apply (IH _ (longest - k)); [| discriminate | lia].
    intros m Hm. destruct (Left m Hm) as (r & Hr & Hle & _). exists r. split; assumption.
Qed.

(** With every key and every pedal up nothing sounds after the longest fade, whatever the
    font says and in however many calls the frames pass. *)
Theorem with_every_key_and_pedal_up_it_gets_quiet : forall p w passes,
  reached p w ->
  (forall n, In n (Notes.notes (state p)) -> Notes.now n <> Notes.Held) ->
  (forall l, Notes.pedal (Notes.channel_of (state p) l) = false) ->
  longest_fade <= list_sum passes ->
  Notes.notes (state (fold_left (fun q k => after q (Pass k)) passes p)) = [].
Proof.
  intros p w passes H Hheld Hup Hsum.
  destruct (what_is_reached _ _ H) as ((_ & _ & Hkept) & _ & He & _).
  apply (passing_by passes p longest_fade); [| | exact Hsum].
  - intros n Hn. destruct (Notes.now n) as [| | r] eqn:E.
    + contradiction (Hheld n Hn E).
    + specialize (Hkept n Hn E). rewrite Hup in Hkept. discriminate.
    + exists r. split; [reflexivity | exact (proj2 (He n Hn) r E)].
  - intros ->. change (list_sum []) with 0 in Hsum.
    unfold longest_fade, frames, Stages.fade, Stages.block in Hsum. lia.
Qed.

(** What a font gives the tenth channel of a port is a drum kit, or nothing. No other
    channel is ever given a kit. *)
Theorem only_the_tenth_channel_gets_a_kit : forall f p w port channel x,
  reached p w ->
  let c := Notes.channel_of (state p) (port, channel) in
  Font.preset_for f (N.of_nat (Notes.bank c)) (N.of_nat (Notes.program c)) = Some x ->
  (Font.bank x = Font.drums <-> channel = Notes.drum_line).
Proof.
  intros f p w port channel x H. cbv zeta.
  destruct (what_is_reached _ _ H) as (_ & Hd & _).
  specialize (Hd (port, channel)). cbn [snd] in Hd. rewrite <- Hd.
  generalize (Notes.channel_of (state p) (port, channel)). intros c.
  assert (Called : forall b q (y : Font.preset),
    find (Font.is_called b q) (Font.presets f) = Some y -> Font.bank y = b).
  { intros b q y Hy. apply find_some in Hy. destruct Hy as [_ Hy].
    apply andb_prop in Hy as [Hy _]. exact (proj1 (N.eqb_eq _ _) Hy). }
  assert (Kit : N.of_nat (Notes.bank c) = Font.drums <-> Notes.bank c = Notes.drum_bank)
    by (change Font.drums with (N.of_nat Notes.drum_bank); lia).
  unfold Font.preset_for. rewrite <- Kit. intros Hx.
  destruct (find (Font.is_called (N.of_nat (Notes.bank c)) _) _) as [y |] eqn:E.
  - injection Hx as <-. rewrite (Called _ _ _ E). reflexivity.
  - destruct (N.eqb_spec (N.of_nat (Notes.bank c)) Font.drums) as [Hb | Hb];
      rewrite (Called _ _ _ Hx); [split; intros _; [exact Hb | reflexivity] |].
    split; intros H0; [discriminate H0 | contradiction].
Qed.

(** Every recording is taught under the number that the arithmetic expects next, so the
    host and the arithmetic have the same ones under the same numbers. Each lies inside
    the samples of the font that it comes from, whichever fonts are prepared and however
    their steps take turns. One that did not, or a wrong number, would stop the sound for
    good (sound.rs, [obey]). *)
Theorem the_arithmetic_takes_every_recording : forall p w c,
  reached p w ->
  fold_left learns (fst (taught p c)) (Some (row p)) = Some (row (after p c)) /\
  forall r, In r (map snd (fst (taught p c))) ->
    exists f, source p c = Some f /\ Font.lies_inside (Font.sound_size f) r.
Proof.
  intros p w c H. destruct (what_is_reached _ _ H) as (_ & _ & _ & Ht).
  exact (proj2 (teaching p c Ht)).
Qed.

(** ---- What the orders say ---- *)

(** What the rules have left of a note. *)
Definition left_of (x : Notes.note) : voice :=
  match Notes.now x with
  | Notes.Held | Notes.Kept => Will_fade (Notes.fades x)
  | Notes.Falling remains => Fades remains
  end.

Definition sounding (ns : list Notes.note) (n : nat) : option voice :=
  option_map left_of (find (fun x => Notes.number x =? n) ns).

Lemma sounding_app : forall a b n,
  sounding (a ++ b) n =
  match sounding a n with Some v => Some v | None => sounding b n end.
Proof.
  intros a b n. unfold sounding. induction a as [| x a IH]; [reflexivity |].
  cbn [app find]. destruct (Notes.number x =? n); [reflexivity | exact IH].
Qed.

Lemma not_sounding : forall ns n, ~ In n (Notes.numbers ns) -> sounding ns n = None.
Proof.
  intros ns n H. unfold sounding. destruct (find _ ns) as [y |] eqn:E; [| reflexivity].
  apply find_some in E. destruct E as [Hy E]. apply Nat.eqb_eq in E. subst n.
  contradiction H. exact (in_map _ _ _ Hy).
Qed.

(** The recordings that orders name. *)
Definition begun (os : list Notes.order) : list nat :=
  flat_map
    (fun o => match o with Notes.Begin _ _ _ _ _ which => [which] | _ => [] end) os.

Lemma begun_app : forall a b, begun (a ++ b) = begun a ++ begun b.
Proof. intros a b. apply flat_map_app. Qed.

Definition only_moves (os : list Notes.order) : Prop :=
  Forall (fun o => match o with Notes.Moves _ _ => True | _ => False end) os.

Lemma moves_leave_notes_alone : forall os,
  only_moves os -> begun os = [] /\ forall p n v, fold_left (follows p n) os v = v.
Proof.
  intros os H. induction H as [| o os Ho H [IH1 IH2]]; [split; reflexivity |].
  destruct o; try contradiction. split; [exact IH1 | exact IH2].
Qed.

(** The orders of one note lead from what was left of it to what is left now. *)
Definition told_right (passed : nat) (x : Notes.note) (t : Notes.turn) : Prop :=
  forall p, fold_left (follows p (Notes.number x)) (Notes.says x t)
              (Some (later passed (left_of x))) =
            option_map left_of (hd_error (Notes.becomes x t)).

Lemma turning_tells_right : forall k f ns,
  NoDup (Notes.numbers ns) -> (forall x, told_right k x (f x)) ->
  begun (fst (Notes.turn_all f ns)) = [] /\
  (forall p n v, ~ In n (Notes.numbers ns) ->
     fold_left (follows p n) (fst (Notes.turn_all f ns)) v = v) /\
  forall p n, fold_left (follows p n) (fst (Notes.turn_all f ns))
                (option_map (later k) (sounding ns n)) =
              sounding (snd (Notes.turn_all f ns)) n.
Proof.
  intros k f ns Hns Hf.
  assert (Others : forall p x t n v,
    Notes.number x <> n -> fold_left (follows p n) (Notes.says x t) v = v).
  { intros p x t n v H. apply Nat.eqb_neq in H.
    destruct t; cbn [Notes.says fold_left follows]; rewrite ?H; reflexivity. }
  induction ns as [| x ns IH]; [repeat split |].
  inversion Hns as [| a b Hnot Hrest]. subst.
  destruct (IH Hrest) as (Begun & Alone & Told).
  pose proof (Notes.turn_all_numbers f ns) as Kept.
  cbn [Notes.turn_all]. destruct (Notes.turn_all f ns) as [os others].
  cbn [fst snd] in *. split; [| split].
  - rewrite begun_app, Begun. destruct (f x); reflexivity.
  - intros p n v Hn. cbn [Notes.numbers map In] in Hn.
    rewrite fold_left_app, Others, Alone by tauto. reflexivity.
  - intros p n. rewrite fold_left_app, sounding_app. unfold sounding at 1. cbn [find].
    pose proof (fun y => Notes.becomes_same x (f x) y) as Same.
    destruct (Nat.eqb_spec (Notes.number x) n) as [<- | Hn].
    + cbn [option_map]. rewrite (Hf x p), Alone by exact Hnot.
      rewrite (not_sounding others) by (intros H; exact (Hnot (Kept _ H))).
      destruct (Notes.becomes x (f x)) as [| y ys]; [reflexivity |].
      destruct (Same y (or_introl eq_refl)) as (Hy & _).
      unfold sounding. cbn [find hd_error option_map]. rewrite Hy, Nat.eqb_refl.
      reflexivity.
    + fold (sounding ns n). rewrite Others, Told by exact Hn.
      rewrite (not_sounding (Notes.becomes x (f x))); [reflexivity |].
      intros H. apply in_map_iff in H. destruct H as (y & Hy & Hin).
      destruct (Same y Hin) as (Hx & _). congruence.
Qed.

Definition stays (x : Notes.note) : Notes.turn := Notes.Stays (Notes.now x).

Lemma staying : forall ns, Notes.turn_all stays ns = ([], ns).
Proof.
  intros ns. induction ns as [| x ns IH]; [reflexivity |].
  cbn [Notes.turn_all]. rewrite IH. destruct x. reflexivity.
Qed.

(** For each life of a note the orders of [f] say what [f] does. *)
Ltac note_by_note f :=
  let x := fresh in let p := fresh in
  intros x p; unfold f, left_of; destruct (Notes.now x) eqn:?;
  repeat match goal with |- context [if ?b then _ else _] => destruct b end;
  cbn; rewrite ?Nat.eqb_refl, ?Nat.sub_0_r;
  repeat match goal with H : Notes.now _ = _ |- _ => rewrite H end;
  reflexivity.

(** A call that is no strike, or a strike of an instrument that is not there, moves
    channels and turns notes. *)
Lemma no_strike_is : forall p c,
  strike p c = None ->
  exists moves f,
    only_moves moves /\ (forall x, told_right (passed c) x (f x)) /\
    fst (ruled p c) = moves ++ fst (Notes.turn_all f (Notes.notes (state p))) /\
    Notes.notes (snd (ruled p c)) = snd (Notes.turn_all f (Notes.notes (state p))).
Proof.
  intros p c Hc. set (ns := Notes.notes (state p)).
  assert (Stays : forall x, told_right 0 x (stays x)) by note_by_note stays.
  assert (Same : exists moves f,
    only_moves moves /\ (forall x, told_right 0 x (f x)) /\
    [] = moves ++ fst (Notes.turn_all f ns) /\ ns = snd (Notes.turn_all f ns)).
  { exists [], stays. rewrite staying. repeat split; [constructor | exact Stays]. }
  assert (Jump : forall e, exists moves f,
    only_moves moves /\ (forall x, told_right 0 x (f x)) /\
    fst (Notes.take_up e (state p)) = moves ++ fst (Notes.turn_all f ns) /\
    Notes.notes (snd (Notes.take_up e (state p))) = snd (Notes.turn_all f ns)).
  { intros e. exists (map (fun l => Notes.Moves l (Notes.channel_of e l))
              (map fst (Notes.channels (state p) ++ Notes.channels e))), (Notes.as_in e).
    unfold Notes.take_up. fold ns. destruct (Notes.turn_all _ ns). repeat split.
    - apply Forall_forall. intros o Ho. apply in_map_iff in Ho.
      destruct Ho as (line & <- & _). exact I.
    - note_by_note Notes.as_in. }
  destruct c as [f bank program | which | port status first second | k | e | |];
    cbn [ruled passed]; [exact Same | exact Same | | | exact (Jump e) | | apply Jump].
  - rewrite Hc. unfold strike in Hc.
    destruct (asks p (Hear port status first second)) as [[[d k] velocity] |] eqn:Asks;
      [exact Same |].
    clear Hc Same Jump. rename Asks into Hc. cbn [asks] in Hc.
    set (l := line_of port status) in *. unfold Notes.hear.
    pose proof (Notes.meet_notes l (state p)) as Hns. fold ns in Hns.
    assert (Hmeet : only_moves (fst (Notes.meet l (state p))))
      by (unfold Notes.meet; destruct (Notes.look _ _ _); repeat constructor).
    destruct (Notes.meet l (state p)) as [meeting s1]. cbn [fst snd] in Hns, Hmeet.
    set (good := fun r : list Notes.order * Notes.state => exists moves f,
      only_moves moves /\ (forall x, told_right 0 x (f x)) /\
      meeting ++ fst r = moves ++ fst (Notes.turn_all f ns) /\
      Notes.notes (snd r) = snd (Notes.turn_all f ns)).
    assert (Nothing : good ([], s1)).
    { exists meeting, stays. rewrite staying. repeat split; assumption. }
    assert (Turned : forall f,
      (forall x, told_right 0 x (f x)) -> good (Notes.turned f s1)).
    { intros f Hf. exists meeting, f. unfold Notes.turned. rewrite Hns.
      destruct (Notes.turn_all f ns). repeat split; assumption. }
    assert (Moved : forall d, good (Notes.moved l d s1)).
    { intros d. exists (meeting ++ [Notes.Moves l d]). unfold Notes.moved. cbv zeta.
      assert (Hmoves : only_moves (meeting ++ [Notes.Moves l d]))
        by (apply Forall_app; split; [exact Hmeet | repeat constructor]).
      destruct (Notes.pedal d); [exists stays | exists (Notes.freed l)].
      - rewrite staying, app_nil_r. repeat split; assumption.
      - unfold Notes.turned. cbn [Notes.with_channel Notes.notes]. rewrite Hns.
        rewrite <- app_assoc. destruct (Notes.turn_all _ ns).
        repeat split; [exact Hmoves | note_by_note Notes.freed]. }
    set (m := message_of status first second) in *.
    enough (G : good (Notes.answer (instruments p) l m s1))
      by (destruct (Notes.answer _ _ _ _); exact G).
    unfold Notes.answer. cbv zeta.
    destruct m; try discriminate Hc; try apply Moved; try exact Nothing;
      try (apply Turned; note_by_note Notes.lifted).
    + apply Turned. note_by_note Notes.silenced.
    + destruct (snd l =? Notes.drum_line); [exact Nothing | apply Moved].
  - exists [], (Notes.faded k). unfold Notes.pass, Notes.turned. fold ns.
    destruct (Notes.turn_all _ ns). repeat split; [constructor |].
    note_by_note Notes.faded.
  - exists [], (fun _ => Notes.Is_over). unfold Notes.stop_all, Notes.turned. fold ns.
    destruct (Notes.turn_all _ ns). repeat split; [constructor |].
    intros x q. cbn. rewrite Nat.eqb_refl. reflexivity.
Qed.

(** A strike lifts its key, cuts its class and begins its notes. *)
Lemma a_strike_is : forall p c d k velocity,
  strike p c = Some (d, k, velocity) ->
  let key := Notes.tuned d k in
  let rs := Notes.takes (instruments p) (Notes.bank d) (Notes.program d) key velocity in
  exists moves f g l,
    let once := Notes.turn_all f (Notes.notes (state p)) in
    let twice := Notes.turn_all g (snd once) in
    let begins := Notes.begin_all l k key velocity rs (Notes.next_number (state p)) in
    only_moves moves /\
    (forall x, told_right 0 x (f x)) /\ (forall x, told_right 0 x (g x)) /\
    fst (ruled p c) = moves ++ fst once ++ fst twice ++ fst begins /\
    Notes.notes (snd (ruled p c)) = snd twice ++ snd begins.
Proof.
  intros p c d k velocity Hc.
  destruct c as [| | port status first second | | | |]; try discriminate Hc.
  cbn [ruled]. rewrite Hc. unfold strike in Hc.
  destruct (asks p (Hear port status first second)) as [[[d' k'] velocity'] |] eqn:Asks;
    [| discriminate Hc].
  destruct (kept p _ _); [| discriminate Hc]. injection Hc as -> -> ->.
  rename Asks into Hc. cbn [asks] in Hc. set (l := line_of port status) in *.
  destruct (message_of status first second); try discriminate Hc.
  injection Hc as Hd -> ->.
  unfold Notes.hear. pose proof (Notes.meet_notes l (state p)) as Hns.
  assert (Hnext : Notes.next_number (snd (Notes.meet l (state p))) =
                  Notes.next_number (state p))
    by (unfold Notes.meet; destruct (Notes.look _ _ _); reflexivity).
  assert (Hmeet : only_moves (fst (Notes.meet l (state p))))
    by (unfold Notes.meet; destruct (Notes.look _ _ _); repeat constructor).
  pose proof (Notes.meet_channel l (state p) l) as Hl. rewrite Hd in Hl.
  destruct (Notes.meet l (state p)) as [meeting s1]. cbn [fst snd] in *.
  unfold Notes.answer, Notes.struck. cbv zeta. rewrite Hl.
  set (rs := Notes.takes _ _ _ _ _).
  exists meeting, (Notes.lifted (Notes.pedal d) (Notes.on_key l k)),
    (Notes.cut (instruments p) l (map Notes.its_class rs)), l.
  unfold Notes.turned. rewrite Hns, Hnext.
  destruct (Notes.turn_all _ (Notes.notes (state p))) as [a once].
  cbn [fst snd Notes.with_notes Notes.notes].
  destruct (Notes.turn_all _ once) as [b twice].
  cbn [fst snd Notes.with_notes Notes.notes].
  destruct (Notes.begin_all _ _ _ _ _ _) as [begins new'].
  repeat split; [exact Hmeet | note_by_note Notes.lifted | note_by_note Notes.cut].
Qed.

Lemma beginning_tells_right : forall p l k key velocity rs m ns,
  (forall r, In r rs -> exists known,
     finds p (Notes.which r) = Some known /\
     Notes.its_fades r = frames (Stages.fades (volume key known))) ->
  (forall x, In x ns -> Notes.number x < m) ->
  forall n, fold_left (follows p n) (fst (Notes.begin_all l k key velocity rs m))
              (sounding ns n) =
            sounding (ns ++ snd (Notes.begin_all l k key velocity rs m)) n.
Proof.
  intros p l k key velocity rs. induction rs as [| r rs IH]; intros m ns Hrs Hns n.
  - cbn. rewrite app_nil_r. reflexivity.
  - cbn [Notes.begin_all].
    set (x := {| Notes.number := m; Notes.home := l; Notes.key := k;
                 Notes.class := Notes.its_class r; Notes.fades := Notes.its_fades r;
                 Notes.now := Notes.Held |}).
    specialize (IH (S m) (ns ++ [x]) (fun r' Hr => Hrs r' (or_intror Hr))).
    destruct (Notes.begin_all l k key velocity rs (S m)) as [os others].
    cbn [fst snd fold_left] in *. rewrite <- app_assoc in IH. cbn [app] in IH.
    rewrite <- IH.
    + f_equal. rewrite sounding_app. unfold sounding at 3.
      cbn [find follows Notes.number x].
      destruct (Nat.eqb_spec m n) as [<- |]; [| destruct (sounding ns n); reflexivity].
      rewrite not_sounding.
      * destruct (Hrs r (or_introl eq_refl)) as (known & -> & Hfades).
        unfold left_of. cbn [option_map Notes.now Notes.fades x]. rewrite Hfades.
        reflexivity.
      * intros H. apply in_map_iff in H. destruct H as (y & Hy & Hin).
        specialize (Hns y Hin). lia.
    + intros y Hy. apply in_app_iff in Hy. destruct Hy as [Hy | [<- | []]]; [| cbn; lia].
      specialize (Hns y Hy). lia.
Qed.

(** A strike finds its instrument, and all recordings of it are in the table. *)
Lemma a_strike_looks_up : forall p c d k velocity,
  tidy p -> strike p c = Some (d, k, velocity) ->
  exists f known,
    kept p (Notes.bank d) (Notes.program d) = Some (f, known) /\
    map snd known = of_preset f (Notes.bank d) (Notes.program d) /\
    forall r, In r known -> finds (after p c) (N.to_nat (fst r)) = Some (snd r).
Proof.
  intros p c d k velocity Ht Hc.
  destruct c as [| | port status first second | | | |]; try discriminate Hc.
  unfold strike in Hc. destruct (asks _ _) as [[[d' k'] velocity'] |]; [| discriminate Hc].
  destruct (kept p (Notes.bank d') (Notes.program d')) as [[f known] |] eqn:Hk;
    [| discriminate Hc].
  injection Hc as -> -> ->. exists f, known. rewrite Hk.
  destruct (proj1 (proj2 Ht) _ _ _ _ Hk) as [Hall Hin].
  split; [reflexivity | split; [exact Hall |]].
  intros r Hr. exact (finds_it p r Ht (Hin r Hr)).
Qed.

(** What the font names for a strike: the recordings of the zones that take the tuned key
    and the velocity, in the preset for the bank and program of the channel. The font is
    the one that gave this instrument last. *)
Definition named (p : player) (c : call) : list Font.recording :=
  match strike p c with
  | None => []
  | Some (d, k, velocity) =>
      match kept p (Notes.bank d) (Notes.program d) with
      | None => []
      | Some (f, _) =>
          match Font.preset_for f (N.of_nat (Notes.bank d)) (N.of_nat (Notes.program d))
          with
          | None => []
          | Some x =>
              Font.zone_by_zone f x (N.of_nat (Notes.tuned d k)) (N.of_nat velocity)
          end
      end
  end.

Lemma struck_picks : forall l key velocity,
  map snd (Font.struck l key velocity) = filter (Font.gets key velocity) (map snd l).
Proof.
  intros l key velocity. unfold Font.struck. induction l as [| r l IH]; [reflexivity |].
  cbn [filter map]. destruct (Font.gets key velocity (snd r)); cbn [map]; rewrite IH;
    reflexivity.
Qed.

(** The notes that a call begins play these recordings, one each and in this order, and no
    others. A number always finds its recording, so the host never looks in vain. *)
Theorem every_note_plays_what_the_font_names : forall p w c,
  reached p w ->
  map (finds (after p c)) (begun (fst (ruled p c))) = map Some (named p c).
Proof.
  intros p w c H. destruct (what_is_reached _ _ H) as ((Honce & _) & _ & _ & Ht).
  unfold named. destruct (strike p c) as [[[d k] velocity] |] eqn:Hc.
  - destruct (a_strike_looks_up p c d k velocity Ht Hc)
      as (f0 & known & Hk & Hall & Hfinds).
    rewrite Hk. destruct (a_strike_is p c d k velocity Hc)
      as (moves & f & g & l & Hm & Hf & Hg & -> & _).
    destruct (turning_tells_right 0 f _ Honce Hf) as (B1 & _).
    destruct (turning_tells_right 0 g _ (Notes.turn_all_once f _ Honce) Hg) as (B2 & _).
    destruct (moves_leave_notes_alone moves Hm) as [B0 _].
    rewrite !begun_app, B0, B1, B2. cbn [app instruments Notes.takes]. rewrite Hk.
    set (picked := Font.struck known (N.of_nat (Notes.tuned d k)) (N.of_nat velocity)).
    transitivity (map (fun r => finds (after p c) (N.to_nat (fst r))) picked).
    { generalize (Notes.next_number (state p)) as m. generalize picked as rs. intros rs.
      induction rs as [| r rs IH]; intros m; [reflexivity |]. cbn [map Notes.begin_all].
      specialize (IH (S m)). destruct (Notes.begin_all _ _ _ _ _ (S m)) as [os others].
      cbn [fst begun flat_map app map Notes.which] in *. f_equal. exact IH. }
    transitivity (map Some (map snd picked)).
    + rewrite map_map. apply map_ext_in. intros r Hr. apply filter_In in Hr.
      exact (Hfinds r (proj1 Hr)).
    + unfold picked. rewrite struck_picks, Hall. unfold of_preset.
      destruct (Font.preset_for f0 _ _) as [x |]; [| reflexivity].
      f_equal. rewrite <- (Font.picking_is_zone_by_zone f0 x 0), struck_picks, numbered_row.
      reflexivity.
  - destruct (no_strike_is p c Hc) as (moves & f & Hm & Hf & -> & _).
    destruct (turning_tells_right _ f _ Honce Hf) as (B & _).
    destruct (moves_leave_notes_alone moves Hm) as [B0 _].
    rewrite begun_app, B0, B. reflexivity.
Qed.

Lemma no_time : forall v, option_map (later 0) v = v.
Proof. intros [[f | r] |]; cbn; rewrite ?Nat.sub_0_r; reflexivity. Qed.

(** For every note the rules count the frames that the arithmetic was told: 64 for each
    block of its fade, or of a cut. So they end it when that fade has sounded in full, not
    in the middle of it and not later. *)
Theorem the_rules_count_the_fade_that_was_told : forall p w n,
  reached p w -> w n = sounding (Notes.notes (state p)) n.
Proof.
  intros p w n H. revert n. induction H as [| p w c Hp IH _]; [reflexivity |].
  intros n. destruct (what_is_reached _ _ Hp) as ((Honce & Hless & _) & _ & _ & Ht).
  unfold heard. rewrite IH. cbn [after state].
  destruct (strike p c) as [[[d k] velocity] |] eqn:Hc.
  - destruct (a_strike_looks_up p c d k velocity Ht Hc) as (f0 & known & Hk & _ & Hfinds).
    destruct (a_strike_is p c d k velocity Hc)
      as (moves & f & g & l & Hm & Hf & Hg & Orders & ->).
    rewrite Orders, !fold_left_app, (proj2 (moves_leave_notes_alone moves Hm)).
    pose proof (Notes.turn_all_once f _ Honce) as Honce'.
    destruct (turning_tells_right 0 f _ Honce Hf) as (_ & _ & T1).
    destruct (turning_tells_right 0 g _ Honce' Hg) as (_ & _ & T2).
    replace (passed c) with 0 by (destruct c; try discriminate Hc; reflexivity).
    rewrite T1, <- (no_time (sounding _ n)), T2.
    apply beginning_tells_right.
    + intros r Hr. cbn [instruments Notes.takes] in Hr. rewrite Hk in Hr.
      apply in_map_iff in Hr.
      destruct Hr as (it & <- & Hit). apply filter_In in Hit. exists (snd it).
      split; [exact (Hfinds it (proj1 Hit)) | reflexivity].
    + intros x Hx. apply (in_map Notes.number) in Hx.
      apply Notes.turn_all_numbers, Notes.turn_all_numbers in Hx.
      apply in_map_iff in Hx. destruct Hx as (y & <- & Hy). exact (Hless y Hy).
  - destruct (no_strike_is p c Hc) as (moves & f & Hm & Hf & -> & ->).
    destruct (turning_tells_right _ f _ Honce Hf) as (_ & _ & Told).
    rewrite fold_left_app, (proj2 (moves_leave_notes_alone moves Hm)). apply Told.
Qed.

End Player.

(** ---- Examples ---- *)

(** One sample, one instrument with these zones, and one preset that plays it. *)
Definition a_font (bank : N) (zones : list Font.zone) : Font.font :=
  {| Font.sound_at := 0; Font.sound_size := 100;
     Font.headers :=
       [{| Font.begins := 0; Font.ends := 90; Font.turns_from := 0; Font.turns_at := 0;
           Font.speed := 44100; Font.root := 60; Font.tuning := 0; Font.kind := 1 |}];
     Font.instruments :=
       [{| Font.for_all := []; Font.single := map (fun z => (0%N, z)) zones |}];
     Font.presets :=
       [{| Font.bank := bank; Font.program := 0;
           Font.parts :=
             {| Font.for_all := [];
                Font.single :=
                  [(0%N, {| Font.settings := []; Font.movers := [] |})] |} |}] |}.

Definition played (calls : list call) : player := fold_left (after 44100) calls new.
Definition lives (p : player) : list Notes.life := map Notes.now (Notes.notes (state p)).

(** A closed and an open hi-hat of one class, so each ends the other. *)
Definition hats : Font.font :=
  let hat key :=
    {| Font.settings := [(Font.key_range, key + 256 * key); (Font.names_class, 1)]%N;
       Font.movers := [] |} in
  a_font Font.drums [hat 42%N; hat 46%N].
(** The kit, one step for each zone and the last one. The first channel gets nothing for
    bank 127, but the page prepares that too. *)
Definition kit_there : list call := [Prepare hats 128 0; Step 0; Step 0; Step 0].
Definition nothing_there : list call := [Prepare hats 127 0; Step 0].
Definition strike_open : call := Hear 0 153 46 100.
Definition lift_open : call := Hear 0 137 46 64.
Definition strike_closed : call := Hear 0 153 42 100.

(** [with_every_key_and_pedal_up_it_gets_quiet] speaks of states like this one: no key is
    down, and a note fades for 11 more blocks. At this rate the longest fade has 70,004,
    which is 102 seconds. *)
Example a_lifted_hat_only_fades :
  let p := played (kit_there ++ [strike_open; lift_open]) in
  (exists w, reached 44100 p w) /\ lives p = [Notes.Falling (frames 11)] /\
  (forall l, Notes.pedal (Notes.channel_of (state p) l) = false) /\
  Stages.fade 44100 Stages.longest = 70004%N.
Proof.
  cbv zeta. split; [| split; [vm_compute; reflexivity |]].
  - eexists. unfold played. cbn [fold_left app kit_there].
    repeat (eapply After; [| first [exact I | apply Nat.leb_le; reflexivity]]).
    apply At_first.
  - split; [| vm_compute; reflexivity]. intros [[| port] channel]; [| reflexivity].
    do 10 (destruct channel as [| channel]; [reflexivity |]). reflexivity.
Qed.

(** A fade that has begun can still get longer. The open hi-hat was let go and has 11
    blocks left, 16 thousandths of a second. The closed one cuts it, and a cut lasts 218
    blocks: a listener can hear the open one ring on under the closed one for up to 316
    thousandths. *)
Example a_cut_can_make_a_note_ring_longer :
  lives (played (kit_there ++ [strike_open; lift_open; strike_closed])) =
    [Notes.Falling (frames 218); Notes.Held].
Proof. vm_compute. reflexivity. Qed.

(** Until the last step the kit is not there, and a strike changes nothing. Prepared
    again it is taught again, and a strike takes the new recordings: the open hi-hat is
    number 1 the first time and number 3 after that. *)
Example a_kit_is_there_after_its_last_step :
  let begins calls := begun (fst (ruled 44100 (played calls) strike_open)) in
  begins [] = [] /\ begins [Prepare hats 128 0; Step 0; Step 0] = [] /\
  begins kit_there = [1] /\ begins (kit_there ++ kit_there) = [3].
Proof. vm_compute. repeat split; reflexivity. Qed.

(** Nothing above says that the stages follow all that a zone asks for. This one fixes its
    key at 60, and dies away faster the higher the key. The pitch follows the fixed key
    (voice.rs, [follow]), but the stages take the key that was struck: a listener hears
    key 96 at the same pitch as key 60, and gone in 86 blocks, an eighth of a second,
    instead of 689. *)
Example a_fixed_key_does_not_fix_the_stages :
  let zone :=
    {| Font.settings := [(46, 60); (36, 0); (37, 1000); (40, 100)]%N;
       Font.movers := [] |} in
  map (fun r => (nth 46 (Font.values r) 0%Z,
                 Stages.sinks (volume 44100 60 r), Stages.sinks (volume 44100 96 r)))
    (of_preset (a_font 0 [zone]) 0 0) = [(60%Z, 689%N, 86%N)].
Proof. vm_compute. reflexivity. Qed.

(** Nor do they follow a mover. This one aims at the time of the rise, so that a softer
    strike rises more slowly. It is taught to the arithmetic, which has no use for it
    (voice.rs, [follow]), and the stages come from the settings alone: a listener hears
    soft and hard strikes rise equally fast. *)
Example a_mover_that_aims_at_a_time_changes_no_stage :
  let recordings_with movers :=
    of_preset (a_font 0 [{| Font.settings := []; Font.movers := movers |}]) 0 0 in
  let slower := {| Font.source := 258; Font.target := 34; Font.amount := 6000%Z;
                   Font.scaled_by := 0; Font.transform := 0 |}%N in
  map (fun r => existsb (fun m => Font.target m =? 34)%N (Font.moves r))
    (recordings_with [slower]) = [true] /\
  map (volume 44100 60) (recordings_with [slower]) =
    map (volume 44100 60) (recordings_with []).
Proof. vm_compute. split; reflexivity. Qed.

(** Data above 127 would break the drums: after a bank of 128 the first channel plays the
    kit. *)
Example a_bank_of_128_would_give_the_first_channel_a_kit :
  let strike_after bank :=
    lives (played (kit_there ++ nothing_there ++
                   [Hear 0 176 0 bank; Hear 0 144 46 100])) in
  strike_after 127 = [] /\ strike_after 128 = [Notes.Held].
Proof. vm_compute. split; reflexivity. Qed.

(** Blocks handed over as frames would break the count: the rules would end the open
    hi-hat after 11 of the 704 frames that it takes to fade. *)
Example blocks_handed_over_as_frames_would_end_it_too_soon :
  let i := {| Notes.takes := fun _ _ _ _ =>
                [{| Notes.which := 1; Notes.its_class := 1; Notes.its_fades := 11 |}];
              Notes.cut_fades := 218 |} in
  let hear m s := snd (Notes.hear i (0, 9) m s) in
  let lifted := hear (Notes.Lifts 46) (hear (Notes.Strikes 46 100) Notes.silence) in
  fst (Notes.pass 11 lifted) = [Notes.End 0] /\ frames 11 = 704.
Proof. vm_compute. split; reflexivity. Qed.
