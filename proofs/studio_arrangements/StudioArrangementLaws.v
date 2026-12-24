(** What the Music Studio worker decides (add-on OCaml RFC #60623, layer 7).

    A musician selects some bars of a song and asks a Keeper for a phrase to go
    with them. The Keeper hands one in, the musician hears it, and either has it
    saved or lets the request go. The song is written by another program, which
    can end without saying whether it saved. Two workers can share the records.

    [happens] puts the steps of such a request together, for the proofs. *)

From Stdlib Require Import Arith Bool Lia List.
Import ListNotations.

(** ---- Who opens a song ---- *)

Inductive caller := A_keeper | Somebody_else.

(** What the list of shared songs says of one Keeper and one song. *)
Inductive sharing := Shared | Not_shared | Cannot_read.

Inductive entry := Comes_in | Stays_out | Nobody_can_tell.

Definition enters (who : caller) (listed : sharing) : entry :=
  match who with
  | Somebody_else => Stays_out
  | A_keeper =>
    match listed with
    | Shared => Comes_in
    | Not_shared => Stays_out
    | Cannot_read => Nobody_can_tell
    end
  end.

Theorem only_a_keeper_it_is_shared_with_opens_a_song :
  forall who listed, enters who listed = Comes_in <-> who = A_keeper /\ listed = Shared.
Proof.
  intros who listed. split.
  - intro H. destruct who; [|discriminate H]. destruct listed; [split; reflexivity | discriminate H | discriminate H].
  - intros [-> ->]. reflexivity.
Qed.

(** ---- How a call ended ---- *)

Inductive outcome := Done | Nothing_happened | Nobody_knows.

Inductive doing := Only_reads | May_change.

(** What came back from the program that has the songs. *)
Inductive came_back := Said_done | Said_not_done | Said_unsure | Said_nothing.

(** [fits]: whether the caller's reply can carry the answer. *)
Definition told (what : doing) (said : came_back) (fits : bool) : outcome :=
  let unheard := match what with Only_reads => Nothing_happened | May_change => Nobody_knows end in
  match said with
  | Said_done => if fits then Done else unheard
  | Said_not_done => Nothing_happened
  | Said_unsure => unheard
  | Said_nothing => unheard
  end.

Theorem nothing_happened_is_said_only_when_it_is_so :
  forall said fits, told May_change said fits = Nothing_happened -> said = Said_not_done.
Proof.
  intros said fits H. destruct said; [destruct fits; discriminate H | reflexivity | discriminate H | discriminate H].
Qed.

Theorem done_is_said_only_of_what_was_done :
  forall what said fits, told what said fits = Done -> said = Said_done /\ fits = true.
Proof.
  intros what said fits H.
  destruct said; [|discriminate H|destruct what; discriminate H|destruct what; discriminate H].
  destruct fits; [split; reflexivity | destruct what; discriminate H].
Qed.

(** ---- A request for a phrase ---- *)

Section Arrangement.

Variable selection phrase revision name : Type.
Variable same_selection : selection -> selection -> bool.
Variable same_phrase : phrase -> phrase -> bool.
Variable same_name : name -> name -> bool.
Variable asked_of : selection -> name.
(** Where the selected bars start, and where they end. *)
Variable range_of : selection -> nat * nat.
(** Where each note starts, and how long it sounds. *)
Variable notes_of : phrase -> list (nat * nat).

Inductive progress :=
  | Requested
  | Proposed (what : phrase)
  | Applying (what : phrase)
  | Applied (what : phrase) (saved_as : revision)
  | Let_go (last : option phrase).

Inductive refusal :=
  | Another_selection
  | Nothing_selected
  | Nothing_there
  | Not_asked_of_you
  | No_longer_waiting
  | Outside_the_range
  | On_its_way
  | Nothing_to_save.

(** Whether nothing was sent to the song before this save. *)
Inductive turn := First_time | Again.

Inductive step :=
  | Say
  | Keep (now : progress)
  (** Once the program that has the song finds nothing against it, and a reply
      can carry it. *)
  | Keep_once_checked (now : progress)
  (** Written together with a claim of this save's own. The worker lets go of
      the records and looks at them again before it sends anything. *)
  | Set_out (now : progress) (which : turn)
  | Refuse (why : refusal).

Definition new_request (held : option (selection * progress)) (asked : selection) : step :=
  match held with
  | Some (before, _) => if same_selection before asked then Say else Refuse Another_selection
  | None =>
    if fst (range_of asked) <? snd (range_of asked)
    then Keep_once_checked Requested
    else Refuse Nothing_selected
  end.

Definition inside (range : nat * nat) (notes : list (nat * nat)) : bool :=
  forallb (fun note => (fst range <=? fst note) && (fst note + snd note <=? snd range)) notes.

(** The Keeper [who] reads the request. *)
Definition keeper_reads (who : name) (held : option (selection * progress)) : step :=
  match held with
  | None => Refuse Not_asked_of_you
  | Some (selected, _) => if same_name (asked_of selected) who then Say else Refuse Not_asked_of_you
  end.

(** The Keeper [who] hands in a phrase. *)
Definition hand_in (who : name) (held : option (selection * progress)) (what : phrase) : step :=
  match held with
  | None => Refuse Not_asked_of_you
  | Some (selected, now) =>
    if same_name (asked_of selected) who then
      match now with
      | Requested =>
        if inside (range_of selected) (notes_of what)
        then Keep_once_checked (Proposed what)
        else Refuse Outside_the_range
      | Proposed before => if same_phrase before what then Say else Refuse No_longer_waiting
      | Applying before => if same_phrase before what then Say else Refuse No_longer_waiting
      | Applied before _ => if same_phrase before what then Say else Refuse No_longer_waiting
      | Let_go _ => Refuse No_longer_waiting
      end
    else Refuse Not_asked_of_you
  end.

(** The musician lets the request go. *)
Definition let_it_go (held : option (selection * progress)) : step :=
  match held with
  | None => Refuse Nothing_there
  | Some (_, now) =>
    match now with
    | Requested => Keep (Let_go None)
    | Proposed what => Keep (Let_go (Some what))
    | Applying _ => Refuse On_its_way
    | Applied _ _ => Refuse On_its_way
    | Let_go _ => Say
    end
  end.

(** The musician has the phrase saved. *)
Definition save_it (held : option (selection * progress)) : step :=
  match held with
  | None => Refuse Nothing_there
  | Some (_, now) =>
    match now with
    | Requested => Refuse Nothing_to_save
    | Proposed what => Set_out (Applying what) First_time
    | Applying what => Set_out (Applying what) Again
    | Applied _ _ => Say
    | Let_go _ => Refuse Nothing_to_save
    end
  end.

Inductive go := Send (what : phrase) | It_is_saved | It_may_be_saved | It_changed.

(** The look before sending. [mine]: whether this save's claim still stands. *)
Definition go_ahead (mine : bool) (now : progress) : go :=
  match now with
  | Requested => It_changed
  | Proposed _ => It_changed
  | Applying what => if mine then Send what else It_may_be_saved
  | Applied _ _ => It_is_saved
  | Let_go _ => It_changed
  end.

(** What the program that has the song said of a save. It can prove that a
    phrase was never saved and never will be: another save took its place. *)
Inductive heard :=
  | Saved_as (number : revision)
  | Can_never_be_saved
  | Was_not_saved
  | No_answer.

Definition after_saving (which : turn) (what : phrase) (said : heard) : progress * outcome :=
  match said with
  | Saved_as number => (Applied what number, Done)
  | Can_never_be_saved => (Proposed what, Nothing_happened)
  | Was_not_saved =>
    match which with
    | First_time => (Proposed what, Nothing_happened)
    | Again => (Applying what, Nobody_knows)
    end
  | No_answer => (Applying what, Nobody_knows)
  end.

(** ---- A request over time ---- *)

Variable selected : selection.

(** [claimed] is the claim in the records, [under_way] the saves that wrote one
    and have not ended. [chosen], [sent] and [in_the_song] are not written
    anywhere: what the musician had saved, what was sent to the song, and
    whether the phrase may be in it. *)
Record world := World {
  now_is : progress;
  claimed : option nat;
  next_claim : nat;
  under_way : list (nat * turn);
  chosen : list phrase;
  sent : list phrase;
  in_the_song : bool
}.

Definition asked_for : world := World Requested None 0 [] [] [] false.

Definition mine (claim : option nat) (id : nat) : bool :=
  match claim with Some one => one =? id | None => false end.

Definition without (id : nat) (way : list (nat * turn)) : list (nat * turn) :=
  filter (fun one => negb (fst one =? id)) way.

(** What the other program says is true. *)
Definition true_to (said : heard) (before after : bool) : Prop :=
  match said with
  | Saved_as _ => after = true
  | Can_never_be_saved => before = false /\ after = false
  | Was_not_saved => after = before
  | No_answer => before = true -> after = true
  end.

(** Two things are taken for granted. What the other program says is [true_to]
    the song. And [A_worker_saves] is one step: from the look at its claim until
    the answer is kept, a worker lets no other worker write the records. *)
Inductive happens (w : world) : world -> Prop :=
  | A_phrase_comes_in who what now :
      hand_in who (Some (selected, now_is w)) what = Keep_once_checked now ->
      happens w (World now (claimed w) (next_claim w) (under_way w) (chosen w) (sent w) (in_the_song w))
  | The_musician_lets_go now :
      let_it_go (Some (selected, now_is w)) = Keep now ->
      happens w (World now (claimed w) (next_claim w) (under_way w) (chosen w) (sent w) (in_the_song w))
  | The_musician_chooses what which :
      save_it (Some (selected, now_is w)) = Set_out (Applying what) which ->
      happens w (World (Applying what) (Some (next_claim w)) (S (next_claim w))
        ((next_claim w, which) :: under_way w) (what :: chosen w) (sent w) (in_the_song w))
  | A_worker_gives_up id :
      happens w (World (now_is w) (claimed w) (next_claim w) (without id (under_way w))
        (chosen w) (sent w) (in_the_song w))
  | A_worker_saves id which what said after :
      In (id, which) (under_way w) ->
      go_ahead (mine (claimed w) id) (now_is w) = Send what ->
      true_to said (in_the_song w) after ->
      happens w (World (fst (after_saving which what said)) None (next_claim w) (without id (under_way w))
        (chosen w) (what :: sent w) after)
  | A_worker_dies_while_saving id which what after :
      In (id, which) (under_way w) ->
      go_ahead (mine (claimed w) id) (now_is w) = Send what ->
      (in_the_song w = true -> after = true) ->
      happens w (World (now_is w) (claimed w) (next_claim w) (without id (under_way w))
        (chosen w) (what :: sent w) after).

Inductive later (w : world) : world -> Prop :=
  | Still : later w w
  | And_then v u : later w v -> happens v u -> later w u.

(** ---- What each step does ---- *)

Definition lies_inside (what : phrase) : Prop := inside (range_of selected) (notes_of what) = true.

Lemma a_phrase_comes_in_once :
  forall who was what now, hand_in who (Some (selected, was)) what = Keep_once_checked now ->
    was = Requested /\ now = Proposed what /\ lies_inside what.
Proof.
  intros who was what now E. unfold hand_in in E.
  destruct (same_name (asked_of selected) who); [|discriminate E].
  destruct was as [|before|before|before number|last].
  - destruct (inside (range_of selected) (notes_of what)) eqn:Fits; [|discriminate E].
    injection E as <-. split; [reflexivity|]. split; [reflexivity | exact Fits].
  - destruct (same_phrase before what); discriminate E.
  - destruct (same_phrase before what); discriminate E.
  - destruct (same_phrase before what); discriminate E.
  - discriminate E.
Qed.

Lemma letting_go :
  forall was now, let_it_go (Some (selected, was)) = Keep now ->
    (was = Requested /\ now = Let_go None) \/ (exists what, was = Proposed what /\ now = Let_go (Some what)).
Proof.
  intros was now E. unfold let_it_go in E. destruct was as [|what|what|what number|last].
  - injection E as <-. left. split; reflexivity.
  - injection E as <-. right. exists what. split; reflexivity.
  - discriminate E.
  - discriminate E.
  - discriminate E.
Qed.

Lemma choosing :
  forall was what which, save_it (Some (selected, was)) = Set_out (Applying what) which ->
    (was = Proposed what /\ which = First_time) \/ (was = Applying what /\ which = Again).
Proof.
  intros was what which E. unfold save_it in E. destruct was as [|before|before|before number|last].
  - discriminate E.
  - injection E as <- <-. left. split; reflexivity.
  - injection E as <- <-. right. split; reflexivity.
  - discriminate E.
  - discriminate E.
Qed.

Lemma going_ahead :
  forall own was what, go_ahead own was = Send what -> own = true /\ was = Applying what.
Proof.
  intros own was what E. unfold go_ahead in E. destruct was as [|before|before|before number|last].
  - discriminate E.
  - discriminate E.
  - destruct own; [|discriminate E]. injection E as <-. split; reflexivity.
  - discriminate E.
  - discriminate E.
Qed.

Lemma it_is_mine : forall claim id, mine claim id = true -> claim = Some id.
Proof.
  intros claim id E. unfold mine in E. destruct claim as [one|]; [|discriminate E].
  apply Nat.eqb_eq in E. subst one. reflexivity.
Qed.

Lemma left_under_way :
  forall id one which way, In (one, which) (without id way) -> In (one, which) way /\ one <> id.
Proof.
  intros id one which way K. unfold without in K. apply filter_In in K. destruct K as [K N].
  split; [exact K|]. cbn [fst] in N. apply negb_true_iff in N. apply Nat.eqb_neq in N. exact N.
Qed.

(** ---- What stays true ---- *)

(** Nothing is on its way into the song. *)
Definition is_free (now : progress) : bool :=
  match now with
  | Requested => true
  | Proposed _ => true
  | Applying _ => false
  | Applied _ _ => false
  | Let_go _ => true
  end.

Definition on_its_way (now : progress) : option phrase :=
  match now with
  | Requested => None
  | Proposed _ => None
  | Applying what => Some what
  | Applied what _ => Some what
  | Let_go _ => None
  end.

Definition holds (now : progress) : option phrase :=
  match now with
  | Requested => None
  | Proposed what => Some what
  | Applying what => Some what
  | Applied what _ => Some what
  | Let_go last => last
  end.

Record sound (w : world) : Prop := {
  free_means_not_saved : is_free (now_is w) = true -> in_the_song w = false;
  the_first_finds_nothing :
    forall id, In (id, First_time) (under_way w) -> claimed w = Some id -> in_the_song w = false;
  claims_are_numbered : forall id which, In (id, which) (under_way w) -> id < next_claim w;
  what_is_held_lies_inside : forall what, holds (now_is w) = Some what -> lies_inside what;
  what_is_on_its_way_was_chosen : forall what, on_its_way (now_is w) = Some what -> In what (chosen w);
  what_was_sent_was_chosen : forall what, In what (sent w) -> In what (chosen w) /\ lies_inside what
}.

Lemma it_starts_sound : sound asked_for.
Proof.
  constructor; cbn.
  - intros _. reflexivity.
  - intros id [].
  - intros id which [].
  - intros what K. discriminate K.
  - intros what K. discriminate K.
  - intros what [].
Qed.

Lemma saving_holds :
  forall which what said, holds (fst (after_saving which what said)) = Some what.
Proof. intros which what said. destruct said; [| |destruct which|]; reflexivity. Qed.

Lemma one_step_keeps_it_sound : forall w v, sound w -> happens w v -> sound v.
Proof.
  intros [was claim next way chose went song] v S H.
  destruct S as [Free First Numbers Inside Way Sent].
  cbn [now_is claimed next_claim under_way chosen sent in_the_song] in Free, First, Numbers, Inside, Way, Sent.
  destruct H as [who what now E|now E|what which E|id|id which what said after Under E T|id which what after Under E T];
    cbn [now_is claimed next_claim under_way chosen sent in_the_song] in *.
  - destruct (a_phrase_comes_in_once _ _ _ _ E) as (-> & -> & Fits).
    constructor; cbn [now_is claimed next_claim under_way chosen sent in_the_song].
    + intros _. exact (Free eq_refl).
    + exact First.
    + exact Numbers.
    + intros one K. injection K as <-. exact Fits.
    + intros one K. discriminate K.
    + exact Sent.
  - destruct (letting_go _ _ E) as [(-> & ->)|(what & -> & ->)];
      constructor; cbn [now_is claimed next_claim under_way chosen sent in_the_song].
    + intros _. exact (Free eq_refl).
    + exact First.
    + exact Numbers.
    + intros one K. discriminate K.
    + intros one K. discriminate K.
    + exact Sent.
    + intros _. exact (Free eq_refl).
    + exact First.
    + exact Numbers.
    + exact Inside.
    + intros one K. discriminate K.
    + exact Sent.
  - assert (Numbers' : forall one kind, In (one, kind) ((next, which) :: way) -> one < S next).
    { intros one kind [K|K].
      - injection K as <- <-. lia.
      - specialize (Numbers _ _ K). lia. }
    assert (Sent' : forall one, In one went -> In one (what :: chose) /\ lies_inside one).
    { intros one K. destruct (Sent _ K) as [C F]. split; [right; exact C | exact F]. }
    destruct (choosing _ _ _ E) as [(-> & ->)|(-> & ->)];
      constructor; cbn [now_is claimed next_claim under_way chosen sent in_the_song].
    + intro K. discriminate K.
    + intros one _ _. exact (Free eq_refl).
    + exact Numbers'.
    + exact Inside.
    + intros one K. injection K as <-. left. reflexivity.
    + exact Sent'.
    + intro K. discriminate K.
    + intros one [K|K] C; exfalso.
      * discriminate K.
      * injection C as <-. specialize (Numbers _ _ K). lia.
    + exact Numbers'.
    + exact Inside.
    + intros one K. injection K as <-. left. reflexivity.
    + exact Sent'.
  - constructor; cbn [now_is claimed next_claim under_way chosen sent in_the_song].
    + exact Free.
    + intros one K C. exact (First _ (proj1 (left_under_way _ _ _ _ K)) C).
    + intros one kind K. exact (Numbers _ _ (proj1 (left_under_way _ _ _ _ K))).
    + exact Inside.
    + exact Way.
    + exact Sent.
  - destruct (going_ahead _ _ _ E) as (M & ->). apply it_is_mine in M. subst claim.
    constructor; cbn [now_is claimed next_claim under_way chosen sent in_the_song].
    + intro K. destruct said as [number| | |]; cbn [true_to] in T.
      * discriminate K.
      * exact (proj2 T).
      * destruct which; [rewrite T; exact (First _ Under eq_refl) | discriminate K].
      * discriminate K.
    + intros one K C. discriminate C.
    + intros one kind K. exact (Numbers _ _ (proj1 (left_under_way _ _ _ _ K))).
    + intros one K. pose proof (eq_trans (eq_sym (saving_holds which what said)) K) as L.
      injection L as <-. exact (Inside _ eq_refl).
    + intros one K. destruct said as [number| | |]; [| |destruct which|];
        first [discriminate K | injection K as <-; exact (Way _ eq_refl)].
    + intros one [<-|K]; [|exact (Sent _ K)]. split; [exact (Way _ eq_refl) | exact (Inside _ eq_refl)].
  - destruct (going_ahead _ _ _ E) as (M & ->). apply it_is_mine in M. subst claim.
    constructor; cbn [now_is claimed next_claim under_way chosen sent in_the_song].
    + intro K. discriminate K.
    + intros one K C. injection C as <-. destruct (left_under_way _ _ _ _ K) as [_ N]. destruct (N eq_refl).
    + intros one kind K. exact (Numbers _ _ (proj1 (left_under_way _ _ _ _ K))).
    + exact Inside.
    + exact Way.
    + intros one [<-|K]; [|exact (Sent _ K)]. split; [exact (Way _ eq_refl) | exact (Inside _ eq_refl)].
Qed.

Lemma it_stays_sound : forall w, later asked_for w -> sound w.
Proof.
  intros w L. induction L as [|v u L IH H]; [exact it_starts_sound | exact (one_step_keeps_it_sound _ _ IH H)].
Qed.

(** ---- What the musician and the Keepers can count on ---- *)

(** One id is one request, however often it is sent. *)
Theorem a_request_is_made_once :
  forall held asked now, new_request held asked = Keep_once_checked now ->
    held = None /\ now = Requested /\ fst (range_of asked) < snd (range_of asked).
Proof.
  intros held asked now E. unfold new_request in E. destruct held as [[before was]|].
  - destruct (same_selection before asked); discriminate E.
  - destruct (fst (range_of asked) <? snd (range_of asked)) eqn:Some_bars; [|discriminate E].
    injection E as <-. split; [reflexivity|]. split; [reflexivity|]. apply Nat.ltb_lt. exact Some_bars.
Qed.

Theorem a_keeper_cannot_tell_the_request_of_another_from_none :
  forall who asked now what, same_name (asked_of asked) who = false ->
    keeper_reads who (Some (asked, now)) = keeper_reads who None
    /\ hand_in who (Some (asked, now)) what = hand_in who None what.
Proof.
  intros who asked now what N. unfold keeper_reads, hand_in. rewrite N. split; reflexivity.
Qed.

Theorem only_a_phrase_that_was_chosen_is_saved :
  forall w what, later asked_for w -> In what (sent w) ->
    In what (chosen w)
    /\ forall note, In note (notes_of what) ->
         fst (range_of selected) <= fst note /\ fst note + snd note <= snd (range_of selected).
Proof.
  intros w what L K. destruct (what_was_sent_was_chosen _ (it_stays_sound _ L) _ K) as [C F].
  split; [exact C|]. intros note N. unfold lies_inside, inside in F.
  pose proof (proj1 (forallb_forall _ _) F note N) as Fits. cbv beta in Fits.
  apply andb_true_iff in Fits. destruct Fits as [A B].
  apply Nat.leb_le in A. apply Nat.leb_le in B. split; [exact A | exact B].
Qed.

(** What may be in the song cannot be let go, so the musician never loses sight
    of a phrase that was saved. *)
Theorem what_may_be_in_the_song_is_not_let_go :
  forall w, later asked_for w -> in_the_song w = true ->
    let_it_go (Some (selected, now_is w)) = Refuse On_its_way.
Proof.
  intros w L K. pose proof (free_means_not_saved _ (it_stays_sound _ L)) as Free. rewrite K in Free.
  unfold let_it_go. destruct (now_is w) as [|what|what|what number|last].
  - discriminate (Free eq_refl).
  - discriminate (Free eq_refl).
  - reflexivity.
  - reflexivity.
  - discriminate (Free eq_refl).
Qed.

Lemma one_step_keeps_the_phrase :
  forall w v what, happens w v -> holds (now_is w) = Some what -> holds (now_is v) = Some what.
Proof.
  intros [was claim next way chose went song] v what H K. cbn [now_is] in K.
  destruct H as [who handed now E|now E|picked which E|id|id which picked said after Under E T|id which picked after Under E T];
    cbn [now_is] in *.
  - destruct (a_phrase_comes_in_once _ _ _ _ E) as (-> & _ & _). discriminate K.
  - destruct (letting_go _ _ E) as [(-> & _)|(handed & -> & ->)]; [discriminate K | exact K].
  - destruct (choosing _ _ _ E) as [(-> & _)|(-> & _)]; exact K.
  - exact K.
  - destruct (going_ahead _ _ _ E) as (_ & ->). exact (eq_trans (saving_holds _ _ _) K).
  - exact K.
Qed.

(** So what is saved is what the musician heard. *)
Theorem what_was_handed_in_is_not_exchanged :
  forall w v what, later w v -> holds (now_is w) = Some what -> holds (now_is v) = Some what.
Proof.
  intros w v what L K. induction L as [|v u L IH H]; [exact K | exact (one_step_keeps_the_phrase _ _ _ H IH)].
Qed.

Lemma one_step_keeps_it_saved :
  forall w v what number, happens w v -> now_is w = Applied what number -> now_is v = Applied what number.
Proof.
  intros [was claim next way chose went song] v what number H K. cbn [now_is] in K. subst was.
  destruct H as [who handed now E|now E|picked which E|id|id which picked said after Under E T|id which picked after Under E T];
    cbn [now_is] in *.
  - destruct (a_phrase_comes_in_once _ _ _ _ E) as (N & _ & _). discriminate N.
  - destruct (letting_go _ _ E) as [(N & _)|(handed & N & _)]; discriminate N.
  - destruct (choosing _ _ _ E) as [(N & _)|(N & _)]; discriminate N.
  - reflexivity.
  - destruct (going_ahead _ _ _ E) as (_ & N). discriminate N.
  - reflexivity.
Qed.

Theorem a_saved_phrase_stays_saved :
  forall w v what number, later w v -> now_is w = Applied what number -> now_is v = Applied what number.
Proof.
  intros w v what number L K.
  induction L as [|v u L IH H]; [exact K | exact (one_step_keeps_it_saved _ _ _ _ H IH)].
Qed.

(** After a lost answer the musician can ask again, and learns what was saved. *)
Theorem a_lost_answer_is_asked_for_again :
  forall asked which what number,
    fst (after_saving which what No_answer) = Applying what
    /\ save_it (Some (asked, Applying what)) = Set_out (Applying what) Again
    /\ go_ahead true (Applying what) = Send what
    /\ after_saving Again what (Saved_as number) = (Applied what number, Done).
Proof.
  intros asked which what number. split; [reflexivity|]. split; [reflexivity|]. split; reflexivity.
Qed.

End Arrangement.

(** ---- How many rows one reply shows ---- *)

(** A reply shows the start of one or more lists: the tracks of a song, the
    notes of a part, the changes of its tempo. Each list goes on where the last
    reply ended. Sizes are bytes, with the comma. *)

Fixpoint total (sizes : list nat) : nat :=
  match sizes with [] => 0 | one :: rest => one + total rest end.

(** How many rows of one list fit, and the room that is left. *)
Fixpoint take (room : nat) (sizes : list nat) : nat * nat :=
  match sizes with
  | [] => (0, room)
  | one :: rest =>
    if one <=? room then let (many, spare) := take (room - one) rest in (S many, spare) else (0, room)
  end.

(** The first row of every list. *)
Fixpoint firsts (lists : list (list nat)) : nat :=
  match lists with
  | [] => 0
  | sizes :: rest => match sizes with [] => 0 | one :: _ => one end + firsts rest
  end.

Fixpoint fill (room : nat) (lists : list (list nat)) : list nat :=
  match lists with
  | [] => []
  | sizes :: rest =>
    match sizes with
    | [] => 0 :: fill room rest
    | _ :: more => let (many, spare) := take room more in S many :: fill spare rest
    end
  end.

(** How many rows of each list. [None]: even the first rows do not fit. *)
Definition share (room : nat) (lists : list (list nat)) : option (list nat) :=
  if firsts lists <=? room then Some (fill (room - firsts lists) lists) else None.

Fixpoint widest (sizes : list nat) : nat :=
  match sizes with [] => 0 | one :: rest => Nat.max one (widest rest) end.

(** Whether a reply can show any row of these lists next to any row of the
    others. *)
Definition carries (room : nat) (lists : list (list nat)) : bool :=
  total (map widest lists) <=? room.

Fixpoint shown (counts : list nat) (lists : list (list nat)) : nat :=
  match counts with
  | [] => 0
  | many :: counts =>
    match lists with
    | [] => 0
    | sizes :: rest => total (firstn many sizes) + shown counts rest
    end
  end.

Lemma taken_fits :
  forall sizes room many spare, take room sizes = (many, spare) ->
    total (firstn many sizes) + spare = room /\ many <= length sizes.
Proof.
  induction sizes as [|one rest IH]; intros room many spare E; cbn [take] in E.
  - injection E as <- <-. cbn. split; lia.
  - destruct (one <=? room) eqn:Fits.
    + destruct (take (room - one) rest) as [n s] eqn:Rest. injection E as <- <-.
      destruct (IH _ _ _ Rest) as [A B]. apply Nat.leb_le in Fits. cbn [firstn total length]. split; lia.
    + injection E as <- <-. cbn [firstn total length]. split; lia.
Qed.

Lemma filled_fits :
  forall lists room,
    shown (fill room lists) lists <= room + firsts lists
    /\ Forall2 (fun many sizes => many <= length sizes /\ (sizes <> [] -> 0 < many)) (fill room lists) lists.
Proof.
  induction lists as [|sizes rest IH]; intros room.
  - cbn. split; [lia | constructor].
  - destruct sizes as [|one more]; cbn [fill firsts].
    + destruct (IH room) as [A B]. cbn [shown firstn total]. split; [lia|].
      constructor; [|exact B]. split; [cbn; lia | intro N; destruct (N eq_refl)].
    + destruct (take room more) as [many spare] eqn:More.
      destruct (taken_fits _ _ _ _ More) as [A B]. destruct (IH spare) as [C D].
      cbn [shown firstn total]. split; [lia|].
      constructor; [|exact D]. split; [cbn [length]; lia | intros _; lia].
Qed.

Theorem a_reply_holds_the_rows_it_shows :
  forall room lists counts, share room lists = Some counts -> shown counts lists <= room.
Proof.
  intros room lists counts E. unfold share in E. destruct (firsts lists <=? room) eqn:Fits; [|discriminate E].
  injection E as <-. apply Nat.leb_le in Fits.
  destruct (filled_fits lists (room - firsts lists)) as [A _]. lia.
Qed.

(** Asking for the next rows again and again comes to the end of every list. *)
Theorem every_list_goes_on :
  forall room lists counts, share room lists = Some counts ->
    Forall2 (fun many sizes => many <= length sizes /\ (sizes <> [] -> 0 < many)) counts lists.
Proof.
  intros room lists counts E. unfold share in E. destruct (firsts lists <=? room); [|discriminate E].
  injection E as <-. exact (proj2 (filled_fits lists (room - firsts lists))).
Qed.

Lemma all_taken :
  forall sizes room, total sizes <= room -> take room sizes = (length sizes, room - total sizes).
Proof.
  induction sizes as [|one rest IH]; intros room Fits; cbn [take total length] in *.
  - f_equal. lia.
  - rewrite (proj2 (Nat.leb_le one room)) by lia. rewrite IH by lia. cbv beta iota. f_equal. lia.
Qed.

Lemma firsts_are_part : forall lists, firsts lists <= total (map total lists).
Proof.
  induction lists as [|sizes rest IH]; cbn [firsts map total]; [lia|].
  destruct sizes as [|one more]; cbn [total]; lia.
Qed.

Lemma all_filled :
  forall lists room, total (map total lists) <= room + firsts lists ->
    fill room lists = map (@length nat) lists.
Proof.
  induction lists as [|sizes rest IH]; intros room Fits; [reflexivity|].
  pose proof (firsts_are_part rest) as Part.
  destruct sizes as [|one more]; cbn [fill firsts map total length] in *.
  - rewrite IH by lia. reflexivity.
  - rewrite all_taken by lia. cbv beta iota. rewrite IH by lia. reflexivity.
Qed.

Theorem what_fits_is_shown_whole :
  forall room lists, total (map total lists) <= room -> share room lists = Some (map (@length nat) lists).
Proof.
  intros room lists Fits. pose proof (firsts_are_part lists) as Part. unfold share.
  rewrite (proj2 (Nat.leb_le (firsts lists) room)) by lia. rewrite all_filled by lia. reflexivity.
Qed.

Lemma none_is_wider : forall one sizes, In one sizes -> one <= widest sizes.
Proof.
  intros one sizes. induction sizes as [|first rest IH]; intro K; [destruct K|].
  cbn [widest]. destruct K as [<-|K]; [lia|]. specialize (IH K). lia.
Qed.

(** So a request whose source was checked can be read to its end, whatever rows
    of its lists come together. *)
Theorem what_was_checked_can_always_be_read :
  forall room lists pages, carries room lists = true ->
    Forall2 (fun page sizes => incl page sizes) pages lists -> share room pages <> None.
Proof.
  intros room lists pages C P. unfold carries in C. apply Nat.leb_le in C.
  assert (Least : firsts pages <= total (map widest lists)).
  { clear C. induction P as [|page sizes others rest Within P IH]; [cbn; lia|].
    destruct page as [|one more]; cbn [firsts map total]; [lia|].
    pose proof (none_is_wider one sizes (Within one (or_introl eq_refl))) as Wide. lia. }
  unfold share. rewrite (proj2 (Nat.leb_le (firsts pages) room)) by lia. intro N. discriminate N.
Qed.
