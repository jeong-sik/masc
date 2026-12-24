(** When knocking at ports in the right order rings (add-on OCaml RFC #60623,
    layer 6). *)

From Stdlib Require Import Arith Bool Lia List.
Import ListNotations.

Section Knocks.

Variable peer : Type.
Variable same_peer : peer -> peer -> bool.
Hypothesis same_peer_iff : forall one other, same_peer one other = true <-> one = other.

(** The port, and when. *)
Definition knock := (nat * nat)%type.

(** What each peer knocked, the newest first. The peer that knocked last comes
    first. *)
Definition held := list (peer * list knock).

Fixpoint knocks_of (who : peer) (h : held) : list knock :=
  match h with
  | [] => []
  | (one, knocks) :: rest => if same_peer who one then knocks else knocks_of who rest
  end.

Definition others (who : peer) (h : held) : held :=
  filter (fun one => negb (same_peer who (fst one))) h.

Fixpoint same_ports (one other : list nat) : bool :=
  match one, other with
  | [], [] => true
  | a :: one, b :: other => (a =? b) && same_ports one other
  | [], _ :: _ | _ :: _, [] => false
  end.

(** What counts now of what a peer knocked. *)
Definition recent (window now : nat) (knocks : list knock) : list knock :=
  filter (fun one => now - snd one <=? window) knocks.

(** The knocks from the oldest one at the first port on: what came before it
    begins nothing. *)
Fixpoint begun (first : nat) (knocks : list knock) : list knock :=
  match knocks with
  | [] => []
  | one :: older =>
    match begun first older with
    | [] => if fst one =? first then [one] else []
    | kept => one :: kept
    end
  end.

(** At most [most] peers are held. The one that was quiet longest goes. *)
Definition knocked (sequence : list nat) (window most : nat) (h : held)
    (who : peer) (port now : nat) : bool * held :=
  let knocks := firstn (length sequence) ((port, now) :: recent window now (knocks_of who h)) in
  if same_ports (map fst knocks) (rev sequence) then (true, others who h)
  else
    match begun (hd 0 sequence) knocks with
    | [] => (false, others who h)
    | kept => (false, firstn most ((who, kept) :: others who h))
    end.

(* -- Lists. -- *)

(** Some of a list, in its order. *)
Inductive part {A : Type} : list A -> list A -> Prop :=
| part_nil l : part [] l
| part_skip x l m : part l m -> part l (x :: m)
| part_take x l m : part l m -> part (x :: l) (x :: m).

Lemma part_filter {A} (f : A -> bool) l m : part l m -> part (filter f l) m.
Proof.
  induction 1 as [l|x l m H IH|x l m H IH]; cbn [filter].
  - apply part_nil.
  - apply part_skip. exact IH.
  - destruct (f x); [apply part_take|apply part_skip]; exact IH.
Qed.

Lemma part_firstn {A} l m : @part A l m -> forall n, part (firstn n l) m.
Proof.
  induction 1 as [l|x l m H IH|x l m H IH]; intros n.
  - rewrite firstn_nil. apply part_nil.
  - apply part_skip. exact (IH n).
  - destruct n as [|n]; cbn [firstn]; [apply part_nil|]. apply part_take. exact (IH n).
Qed.

Lemma part_begun first l m : part l m -> part (begun first l) m.
Proof.
  induction 1 as [l|x l m H IH|x l m H IH]; cbn [begun].
  - apply part_nil.
  - apply part_skip. exact IH.
  - destruct (begun first l) as [|y kept] eqn:K.
    + destruct (fst x =? first); [|apply part_nil]. apply part_take. apply part_nil.
    + apply part_take. exact IH.
Qed.

Lemma begun_from first l at_time : begun first (l ++ [(first, at_time)]) = l ++ [(first, at_time)].
Proof.
  induction l as [|x l IH]; cbn [app begun].
  - cbn [fst]. rewrite Nat.eqb_refl. reflexivity.
  - rewrite IH. destruct (l ++ [(first, at_time)]) eqn:E; [|reflexivity].
    apply app_eq_nil in E. destruct E as [_ E]. discriminate E.
Qed.

Lemma part_in {A} (l m : list A) x : part l m -> In x l -> In x m.
Proof.
  induction 1 as [l|y l m H IH|y l m H IH]; intros I.
  - destruct I.
  - right. exact (IH I).
  - destruct I as [E|I]; [left; exact E|right; exact (IH I)].
Qed.

Lemma part_same {A} (l : list A) : part l l.
Proof. induction l as [|x l IH]; [apply part_nil|apply part_take; exact IH]. Qed.

Lemma same_ports_iff : forall one other, same_ports one other = true <-> one = other.
Proof.
  induction one as [|a one IH]; intros [|b other]; cbn [same_ports];
    split; intros E; try reflexivity; try discriminate E.
  - apply andb_true_iff in E. destruct E as [P Q]. apply Nat.eqb_eq in P. apply IH in Q.
    subst b other. reflexivity.
  - injection E as P Q. subst b other. rewrite Nat.eqb_refl. apply IH. reflexivity.
Qed.

Lemma same_peer_refl who : same_peer who who = true.
Proof. apply same_peer_iff. reflexivity. Qed.

Lemma knocks_of_others who w h : same_peer who w = false -> knocks_of who (others w h) = knocks_of who h.
Proof.
  intros N. induction h as [|[one knocks] rest IH]; [reflexivity|].
  unfold others in *. cbn [filter fst]. destruct (same_peer w one) eqn:E; cbn [negb knocks_of].
  - apply same_peer_iff in E. subst one. rewrite N. exact IH.
  - rewrite IH. reflexivity.
Qed.

Lemma knocks_of_itself who h : knocks_of who (others who h) = [].
Proof.
  induction h as [|[one knocks] rest IH]; [reflexivity|].
  unfold others in *. cbn [filter fst]. destruct (same_peer who one) eqn:E; cbn [negb knocks_of]; [exact IH|].
  rewrite E. exact IH.
Qed.

Lemma knocks_of_firstn who h : forall n,
  knocks_of who (firstn n h) = knocks_of who h \/ knocks_of who (firstn n h) = [].
Proof.
  induction h as [|[one knocks] rest IH]; intros n; [left; rewrite firstn_nil; reflexivity|].
  destruct n as [|n]; [right; reflexivity|]. cbn [firstn knocks_of].
  destruct (same_peer who one); [left; reflexivity|exact (IH n)].
Qed.

(* -- Only the sequence rings. -- *)

Record event := Event { by_peer : peer; at_port : nat; at_time : nat }.

(** The history is newest first. *)
Fixpoint after (sequence : list nat) (window most : nat) (history : list event) : held :=
  match history with
  | [] => []
  | one :: before =>
    snd (knocked sequence window most (after sequence window most before)
           (by_peer one) (at_port one) (at_time one))
  end.

Definition mine (who : peer) (history : list event) : list knock :=
  map (fun one => (at_port one, at_time one)) (filter (fun one => same_peer who (by_peer one)) history).

Lemma kept_knocks_were_made sequence window most history who :
  part (knocks_of who (after sequence window most history)) (mine who history).
Proof.
  induction history as [|one before IH]; [apply part_nil|].
  cbn [after]. unfold mine in *. cbn [filter]. unfold knocked. cbv zeta.
  set (h := after sequence window most before) in *. clearbody h.
  set (knocks := firstn (length sequence) ((at_port one, at_time one) :: recent window (at_time one) (knocks_of (by_peer one) h))).
  assert (Gone : part (knocks_of who (others (by_peer one) h))
    (map (fun one => (at_port one, at_time one))
      (if same_peer who (by_peer one) then one :: filter (fun one => same_peer who (by_peer one)) before
       else filter (fun one => same_peer who (by_peer one)) before))).
  { destruct (same_peer who (by_peer one)) eqn:E.
    - apply same_peer_iff in E. subst who. rewrite knocks_of_itself. apply part_nil.
    - rewrite (knocks_of_others _ _ _ E). exact IH. }
  destruct (same_ports (map fst knocks) (rev sequence)); [exact Gone|].
  destruct (begun (hd 0 sequence) knocks) as [|newest older] eqn:Kept; [exact Gone|]. cbn [snd].
  destruct (same_peer who (by_peer one)) eqn:E; cbn [map].
  - destruct most as [|most']; cbn [firstn knocks_of]; [apply part_nil|]. rewrite E.
    apply same_peer_iff in E. subst who. rewrite <- Kept. apply part_begun. unfold knocks. apply part_firstn.
    apply part_take. unfold recent. apply part_filter. exact IH.
  - destruct most as [|most']; cbn [firstn knocks_of]; [apply part_nil|]. rewrite E.
    destruct (knocks_of_firstn who (others (by_peer one) h) most') as [K|K]; rewrite K; [|apply part_nil].
    rewrite (knocks_of_others _ _ _ E). exact IH.
Qed.

(** A ring means that this peer itself knocked the whole sequence, in its
    order, each knock no longer than the window ago. *)
Theorem only_the_sequence_rings sequence window most before who port now :
  fst (knocked sequence window most (after sequence window most before) who port now) = true ->
  exists knocks,
    map fst knocks = rev sequence /\
    part knocks (mine who (Event who port now :: before)) /\
    Forall (fun one => now - snd one <= window) knocks.
Proof.
  unfold knocked. cbv zeta.
  set (h := after sequence window most before).
  set (all := (port, now) :: recent window now (knocks_of who h)).
  destruct (same_ports (map fst (firstn (length sequence) all)) (rev sequence)) eqn:R;
    [intros _|destruct (begun (hd 0 sequence) (firstn (length sequence) all)); discriminate].
  apply same_ports_iff in R. exists (firstn (length sequence) all).
  split; [exact R|]. split.
  - apply part_firstn. unfold mine. cbn [filter by_peer]. rewrite same_peer_refl.
    cbn [map at_port at_time]. unfold all. apply part_take. unfold recent. apply part_filter.
    exact (kept_knocks_were_made sequence window most before who).
  - apply Forall_forall. intros one I.
    apply (part_in _ all one (part_firstn _ _ (part_same all) (length sequence))) in I.
    unfold all, recent in I. cbn [In] in I.
    destruct I as [E|I]; [subst one; cbn [snd]; lia|].
    apply filter_In in I. destruct I as [_ I]. apply Nat.leb_le. exact I.
Qed.

(** A ring uses its knocks up. *)
Theorem a_ring_starts_over sequence window most h who port now :
  fst (knocked sequence window most h who port now) = true ->
  knocks_of who (snd (knocked sequence window most h who port now)) = [].
Proof.
  unfold knocked. cbv zeta.
  destruct (same_ports _ (rev sequence)); cbn [fst snd].
  - intros _. apply knocks_of_itself.
  - destruct (begun _ _); discriminate.
Qed.

(* -- The sequence rings. -- *)

(** One peer's knocks, the oldest first, and what each of them did. *)
Fixpoint alone (sequence : list nat) (window most : nat) (h : held) (who : peer)
    (knocks : list knock) : list bool :=
  match knocks with
  | [] => []
  | (port, now) :: rest =>
    fst (knocked sequence window most h who port now) ::
    alone sequence window most (snd (knocked sequence window most h who port now)) who rest
  end.

Lemma recent_all window now knocks :
  Forall (fun one => now - snd one <= window) knocks -> recent window now knocks = knocks.
Proof.
  induction knocks as [|one rest IH]; intros F; [reflexivity|].
  pose proof (Forall_inv F) as H. cbn beta in H. unfold recent in *. cbn [filter].
  apply Nat.leb_le in H. rewrite H, (IH (Forall_inv_tail F)). reflexivity.
Qed.

Lemma the_rest_rings sequence window most who : 0 < most ->
  forall rest made h,
  sequence = map fst (made ++ rest) -> rest <> [] ->
  knocks_of who h = rev made ->
  (forall early late, In early (made ++ rest) -> In late (made ++ rest) -> snd late - snd early <= window) ->
  alone sequence window most h who rest = repeat false (length rest - 1) ++ [true].
Proof.
  intros M. induction rest as [|[port now] rest IH]; intros made h Q NE K W; [congruence|].
  cbn [alone]. unfold knocked. cbv zeta.
  assert (Rec : recent window now (knocks_of who h) = rev made).
  { rewrite K. apply recent_all. apply Forall_forall. intros one I. apply in_rev in I.
    assert (V : snd (port, now) - snd one <= window).
    { apply (W one (port, now)); apply in_or_app; [left; exact I|right; left; reflexivity]. }
    cbn [snd] in V. exact V. }
  rewrite Rec.
  assert (Len : length sequence = length made + S (length rest)).
  { rewrite Q, length_map, length_app. reflexivity. }
  assert (All : firstn (length sequence) ((port, now) :: rev made) = (port, now) :: rev made).
  { apply firstn_all2. cbn [length]. rewrite length_rev. lia. }
  rewrite All.
  destruct rest as [|next rest].
  - assert (R : same_ports (map fst ((port, now) :: rev made)) (rev sequence) = true).
    { apply same_ports_iff. rewrite Q, map_app, rev_app_distr. cbn [map]. rewrite map_rev. reflexivity. }
    rewrite R. reflexivity.
  - assert (R : same_ports (map fst ((port, now) :: rev made)) (rev sequence) = false).
    { destruct (same_ports _ _) eqn:R; [|reflexivity]. apply same_ports_iff in R.
      apply (f_equal (@length nat)) in R. rewrite length_map, length_rev in R.
      cbn [length] in R. rewrite length_rev in R. cbn [length] in Len. exfalso. lia. }
    rewrite R.
    assert (Start : exists kept, (port, now) :: rev made = kept ++ [(hd 0 sequence, snd (hd (port, now) made))]).
    { rewrite Q. destruct made as [|[p t] made]; [exists []; reflexivity|].
      exists ((port, now) :: rev made). reflexivity. }
    destruct Start as [kept Start]. rewrite Start, begun_from, <- Start.
    cbn [fst snd].
    rewrite (IH (made ++ [(port, now)]) _).
    + cbn [length Nat.sub repeat app]. rewrite Nat.sub_0_r. reflexivity.
    + rewrite <- app_assoc. exact Q.
    + discriminate.
    + destruct most as [|most']; [lia|]. cbn [firstn knocks_of]. rewrite same_peer_refl.
      rewrite rev_app_distr. reflexivity.
    + rewrite <- app_assoc. exact W.
Qed.

(** A peer that starts anew and knocks the sequence within the window rings
    with its last knock, and with no knock before it. *)
Theorem the_sequence_rings_once sequence window most h who knocks :
  0 < most -> sequence <> [] -> map fst knocks = sequence -> knocks_of who h = [] ->
  (forall early late, In early knocks -> In late knocks -> snd late - snd early <= window) ->
  alone sequence window most h who knocks = repeat false (length sequence - 1) ++ [true].
Proof.
  intros M NE Q K W.
  assert (N : knocks <> []) by (intros E; subst knocks; cbn in Q; congruence).
  rewrite <- Q, length_map.
  apply (the_rest_rings (map fst knocks) window most who M knocks [] h); try assumption. reflexivity.
Qed.

(** Another peer's knock takes nothing from this one while there is room. *)
Theorem another_peer_does_not_disturb sequence window most h who other port now :
  same_peer who other = false -> length (others other h) < most ->
  knocks_of who (snd (knocked sequence window most h other port now)) = knocks_of who h.
Proof.
  intros N R. unfold knocked. cbv zeta.
  generalize (firstn (length sequence) ((port, now) :: recent window now (knocks_of other h))).
  intros knocks. destruct (same_ports _ (rev sequence)); [exact (knocks_of_others _ _ _ N)|].
  destruct (begun (hd 0 sequence) knocks) as [|newest older]; cbn [snd].
  - exact (knocks_of_others _ _ _ N).
  - rewrite firstn_all2 by (cbn [length]; lia). cbn [knocks_of]. rewrite N.
    exact (knocks_of_others _ _ _ N).
Qed.

(** Nor does a peer that begins with another port than the first: it takes no
    place at all. *)
Theorem a_wrong_start_takes_no_place first rest window most h who port now :
  knocks_of who h = [] -> port <> first ->
  knocked (first :: rest) window most h who port now = (false, others who h).
Proof.
  intros K N. unfold knocked. cbv zeta. rewrite K. unfold recent. cbn [filter length firstn hd].
  rewrite firstn_nil. cbn [map fst].
  destruct (same_ports [port] (rev (first :: rest))) eqn:R.
  - apply same_ports_iff in R. apply (f_equal (@rev nat)) in R. rewrite rev_involutive in R.
    cbn in R. injection R as R _. congruence.
  - cbn [begun fst]. apply Nat.eqb_neq in N. rewrite N. reflexivity.
Qed.

End Knocks.
