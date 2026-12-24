(** What the signal bridge tells of something that it looks at again and again:
    the files of a folder, the running programs, the connected devices, a
    repository, an address on the web (add-on OCaml RFC #60623, layer 6).

    A look is a list of named things, each with what was seen of it, in
    ascending order of their names. What the bridge keeps is not its last look
    but what masc was told and took, so that what masc missed is told again.
    [heard] puts a whole run together, for the proofs. *)

From Stdlib Require Import Arith Bool Lia List Setoid Sorted.
Import ListNotations.

Section Watch.

Variable key value : Type.
Variable compare : key -> key -> comparison.
Variable same_value : value -> value -> bool.
Hypothesis compare_eq : forall one other, compare one other = Eq <-> one = other.
Hypothesis compare_flip : forall one other, compare one other = Gt -> compare other one = Lt.
Hypothesis compare_trans : forall one two three,
  compare one two = Lt -> compare two three = Lt -> compare one three = Lt.

Definition look := list (key * value).

Inductive news :=
| Appeared (what : key) (now : value)
| Gone (what : key) (last : value)
| Changed (what : key) (last now : value).

(** Both looks are read once, side by side. *)
Fixpoint changes (last now : look) : list news :=
  let fix against (now : look) : list news :=
    match last, now with
    | [], [] => []
    | [], (k, v) :: rest => Appeared k v :: against rest
    | (k, v) :: rest, [] => Gone k v :: changes rest []
    | (k, v) :: last', (k', v') :: now' =>
      match compare k k' with
      | Lt => Gone k v :: changes last' now
      | Gt => Appeared k' v' :: against now'
      | Eq => if same_value v v' then changes last' now' else Changed k v v' :: changes last' now'
      end
    end
  in against now.

(** What there is to tell when masc knows [told]. The first look tells nothing,
    and one that failed is as if it had not been made. *)
Definition to_tell (told now : option look) : list news :=
  match told with
  | None => []
  | Some told => match now with None => [] | Some now => changes told now end
  end.

Definition named (one : news) : key :=
  match one with Appeared k _ => k | Gone k _ => k | Changed k _ _ => k end.

Definition before (from : option key) (k : key) : bool :=
  match from with
  | None => false
  | Some from => match compare k from with Lt => true | Eq | Gt => false end
  end.

(** The news from this name on, and then those before it: a look goes on where
    the one before it had to stop, so what masc refuses again and again does
    not keep the rest waiting. *)
Definition in_turn (from : option key) (l : list news) : list news :=
  filter (fun one => negb (before from (named one))) l ++
  filter (fun one => before from (named one)) l.

(* -- What there is to tell of one thing between two looks. -- *)

Definition same_key (one other : key) : bool :=
  match compare one other with Eq => true | Lt | Gt => false end.

Fixpoint find (wanted : key) (l : look) : option value :=
  match l with
  | [] => None
  | (k, v) :: rest => if same_key wanted k then Some v else find wanted rest
  end.

Definition difference (what : key) (last now : option value) : list news :=
  match last, now with
  | None, None => []
  | None, Some v => [Appeared what v]
  | Some v, None => [Gone what v]
  | Some v, Some v' => if same_value v v' then [] else [Changed what v v']
  end.

Definition about (wanted : key) (one : news) : bool := same_key wanted (named one).

Definition below (one other : key * value) : Prop := compare (fst one) (fst other) = Lt.
Definition ascending (l : look) : Prop := StronglySorted below l.

Lemma changes_new k v rest : changes [] ((k, v) :: rest) = Appeared k v :: changes [] rest.
Proof. reflexivity. Qed.

Lemma changes_gone k v rest : changes ((k, v) :: rest) [] = Gone k v :: changes rest [].
Proof. reflexivity. Qed.

Lemma changes_both k v last k' v' now :
  changes ((k, v) :: last) ((k', v') :: now) =
  match compare k k' with
  | Lt => Gone k v :: changes last ((k', v') :: now)
  | Gt => Appeared k' v' :: changes ((k, v) :: last) now
  | Eq => if same_value v v' then changes last now else Changed k v v' :: changes last now
  end.
Proof. reflexivity. Qed.

Lemma told_head wanted one rest :
  filter (about wanted) (one :: rest) =
  if about wanted one then one :: filter (about wanted) rest else filter (about wanted) rest.
Proof. reflexivity. Qed.

Lemma find_head wanted k v rest :
  find wanted ((k, v) :: rest) = if same_key wanted k then Some v else find wanted rest.
Proof. reflexivity. Qed.

Lemma same_key_iff one other : same_key one other = true <-> one = other.
Proof.
  unfold same_key. rewrite <- (compare_eq one other).
  destruct (compare one other); split; intros E; congruence.
Qed.

Lemma same_key_refl one : same_key one one = true.
Proof. apply same_key_iff. reflexivity. Qed.

Lemma find_below wanted l :
  Forall (fun one => compare wanted (fst one) = Lt) l -> find wanted l = None.
Proof.
  induction l as [|[k v] rest IH]; intros F; [reflexivity|].
  pose proof (Forall_inv F) as H. cbn beta iota delta [fst] in H.
  rewrite find_head. unfold same_key. rewrite H. exact (IH (Forall_inv_tail F)).
Qed.

Lemma head_is_absent k v rest : ascending ((k, v) :: rest) -> find k rest = None.
Proof.
  intros A. apply StronglySorted_inv in A. destruct A as [_ F]. apply find_below. exact F.
Qed.

Lemma lower_is_absent wanted k v rest :
  compare wanted k = Lt -> ascending ((k, v) :: rest) -> find wanted ((k, v) :: rest) = None.
Proof.
  intros L A. apply StronglySorted_inv in A. destruct A as [_ F].
  apply find_below. constructor; [exact L|].
  eapply Forall_impl; [|exact F]. intros one H.
  exact (compare_trans wanted k (fst one) L H).
Qed.

(** Of each thing exactly the difference between the two looks is told. *)
Theorem each_difference_is_told_once wanted : forall last now,
  ascending last -> ascending now ->
  filter (about wanted) (changes last now) = difference wanted (find wanted last) (find wanted now).
Proof.
  induction last as [|[k v] last IHl]; intros now.
  - induction now as [|[k' v'] now IHn]; intros B A; [reflexivity|].
    pose proof (head_is_absent _ _ _ A) as N.
    pose proof (IHn B (proj1 (StronglySorted_inv A))) as I.
    rewrite changes_new, told_head, find_head.
    change (about wanted (Appeared k' v')) with (same_key wanted k').
    destruct (same_key wanted k') eqn:E; [|exact I].
    apply same_key_iff in E. subst k'. rewrite I, N. reflexivity.
  - induction now as [|[k' v'] now IHn]; intros B A;
      pose proof (head_is_absent _ _ _ B) as Nl;
      pose proof (proj1 (StronglySorted_inv B)) as B'.
    + pose proof (IHl [] B' A) as I.
      rewrite changes_gone, told_head, find_head.
      change (about wanted (Gone k v)) with (same_key wanted k).
      destruct (same_key wanted k) eqn:E; [|exact I].
      apply same_key_iff in E. subst k. rewrite I, Nl. reflexivity.
    + pose proof (head_is_absent _ _ _ A) as Nn.
      pose proof (proj1 (StronglySorted_inv A)) as A'.
      rewrite changes_both. destruct (compare k k') eqn:C.
      * apply compare_eq in C. subst k'. pose proof (IHl now B' A') as I.
        rewrite !find_head.
        destruct (same_value v v') eqn:V.
        -- destruct (same_key wanted k) eqn:E; [|exact I].
           apply same_key_iff in E. subst k. rewrite I, Nl, Nn. unfold difference. rewrite V. reflexivity.
        -- rewrite told_head. change (about wanted (Changed k v v')) with (same_key wanted k).
           destruct (same_key wanted k) eqn:E; [|exact I].
           apply same_key_iff in E. subst k. rewrite I, Nl, Nn. unfold difference. rewrite V. reflexivity.
      * pose proof (IHl ((k', v') :: now) B' A) as I.
        rewrite told_head, (find_head wanted k v last).
        change (about wanted (Gone k v)) with (same_key wanted k).
        destruct (same_key wanted k) eqn:E; [|exact I].
        apply same_key_iff in E. subst k.
        rewrite I, Nl, (lower_is_absent _ _ _ _ C A). reflexivity.
      * apply compare_flip in C. pose proof (IHn B A') as I.
        rewrite told_head, (find_head wanted k' v' now).
        change (about wanted (Appeared k' v')) with (same_key wanted k').
        destruct (same_key wanted k') eqn:E; [|exact I].
        apply same_key_iff in E. subst k'.
        rewrite I, Nn, (lower_is_absent _ _ _ _ C B). reflexivity.
Qed.

(* -- What masc knows after a look. -- *)

Section Settling.

(** Of which things masc took the news. *)
Variable takes : key -> bool.

Fixpoint settled (told now : look) : look :=
  let fix against (now : look) : look :=
    match told, now with
    | [], [] => []
    | [], (k, v) :: rest => if takes k then (k, v) :: against rest else against rest
    | (k, v) :: rest, [] => if takes k then settled rest [] else (k, v) :: settled rest []
    | (k, v) :: told', (k', v') :: now' =>
      match compare k k' with
      | Lt => if takes k then settled told' now else (k, v) :: settled told' now
      | Gt => if takes k' then (k', v') :: against now' else against now'
      | Eq => (k, if takes k then v' else v) :: settled told' now'
      end
    end
  in against now.

Definition settle (told now : option look) : option look :=
  match now with
  | None => told
  | Some now => match told with None => Some now | Some told => Some (settled told now) end
  end.

Lemma settled_new k v rest :
  settled [] ((k, v) :: rest) = if takes k then (k, v) :: settled [] rest else settled [] rest.
Proof. reflexivity. Qed.

Lemma settled_gone k v rest :
  settled ((k, v) :: rest) [] = if takes k then settled rest [] else (k, v) :: settled rest [].
Proof. reflexivity. Qed.

Lemma settled_both k v told k' v' now :
  settled ((k, v) :: told) ((k', v') :: now) =
  match compare k k' with
  | Lt => if takes k then settled told ((k', v') :: now) else (k, v) :: settled told ((k', v') :: now)
  | Gt => if takes k' then (k', v') :: settled ((k, v) :: told) now else settled ((k, v) :: told) now
  | Eq => (k, if takes k then v' else v) :: settled told now
  end.
Proof. reflexivity. Qed.

Lemma settled_finds wanted : forall told now, ascending told -> ascending now ->
  find wanted (settled told now) = if takes wanted then find wanted now else find wanted told.
Proof.
  induction told as [|[k v] told IHt]; intros now.
  - induction now as [|[k' v'] now IHn]; intros T A; [destruct (takes wanted); reflexivity|].
    pose proof (IHn T (proj1 (StronglySorted_inv A))) as I.
    rewrite settled_new, (find_head wanted k' v' now).
    destruct (same_key wanted k') eqn:E.
    + apply same_key_iff in E. subst k'. destruct (takes wanted) eqn:W.
      * cbn beta iota. rewrite (find_head wanted wanted v'), same_key_refl. reflexivity.
      * rewrite W in I. exact I.
    + destruct (takes k'); cbn beta iota; [rewrite (find_head wanted k' v'), E|]; exact I.
  - induction now as [|[k' v'] now IHn]; intros T A;
      pose proof (proj1 (StronglySorted_inv T)) as T'.
    + pose proof (IHt [] T' A) as I.
      rewrite settled_gone, (find_head wanted k v told).
      destruct (same_key wanted k) eqn:E.
      * apply same_key_iff in E. subst k. destruct (takes wanted) eqn:W.
        -- rewrite W in I. exact I.
        -- cbn beta iota. rewrite (find_head wanted wanted v), same_key_refl. reflexivity.
      * destruct (takes k); cbn beta iota; [|rewrite (find_head wanted k v), E]; exact I.
    + pose proof (proj1 (StronglySorted_inv A)) as A'.
      rewrite settled_both. destruct (compare k k') eqn:C.
      * apply compare_eq in C. subst k'. pose proof (IHt now T' A') as I.
        rewrite !find_head. destruct (same_key wanted k) eqn:E; [|exact I].
        apply same_key_iff in E. subst k. destruct (takes wanted); reflexivity.
      * pose proof (IHt ((k', v') :: now) T' A) as I.
        rewrite (find_head wanted k v told). destruct (same_key wanted k) eqn:E.
        -- apply same_key_iff in E. subst k. destruct (takes wanted) eqn:W.
           ++ rewrite W in I. exact I.
           ++ cbn beta iota. rewrite (find_head wanted wanted v), same_key_refl. reflexivity.
        -- destruct (takes k); cbn beta iota; [|rewrite (find_head wanted k v), E]; exact I.
      * pose proof (IHn T A') as I.
        rewrite (find_head wanted k' v' now). destruct (same_key wanted k') eqn:E.
        -- apply same_key_iff in E. subst k'. destruct (takes wanted) eqn:W.
           ++ cbn beta iota. rewrite (find_head wanted wanted v'), same_key_refl. reflexivity.
           ++ rewrite W in I. exact I.
        -- destruct (takes k'); cbn beta iota; [rewrite (find_head wanted k' v'), E|]; exact I.
Qed.

Lemma settled_above low : forall told now,
  Forall (fun one => compare low (fst one) = Lt) told ->
  Forall (fun one => compare low (fst one) = Lt) now ->
  Forall (fun one => compare low (fst one) = Lt) (settled told now).
Proof.
  induction told as [|[k v] told IHt]; intros now.
  - induction now as [|[k' v'] now IHn]; intros T A; [exact T|].
    pose proof (IHn T (Forall_inv_tail A)) as I. rewrite settled_new.
    destruct (takes k'); [constructor; [exact (Forall_inv A)|]|]; exact I.
  - induction now as [|[k' v'] now IHn]; intros T A.
    + pose proof (IHt [] (Forall_inv_tail T) A) as I. rewrite settled_gone.
      destruct (takes k); [|constructor; [exact (Forall_inv T)|]]; exact I.
    + rewrite settled_both. destruct (compare k k').
      * constructor; [exact (Forall_inv T)|].
        exact (IHt now (Forall_inv_tail T) (Forall_inv_tail A)).
      * pose proof (IHt ((k', v') :: now) (Forall_inv_tail T) A) as I.
        destruct (takes k); [|constructor; [exact (Forall_inv T)|]]; exact I.
      * pose proof (IHn T (Forall_inv_tail A)) as I.
        destruct (takes k'); [constructor; [exact (Forall_inv A)|]|]; exact I.
Qed.

Lemma settled_ascends : forall told now, ascending told -> ascending now -> ascending (settled told now).
Proof.
  induction told as [|[k v] told IHt]; intros now.
  - induction now as [|[k' v'] now IHn]; intros T A; [exact T|].
    destruct (StronglySorted_inv A) as [A' F]. pose proof (IHn T A') as I. rewrite settled_new.
    destruct (takes k'); [|exact I]. apply SSorted_cons; [exact I|].
    refine (settled_above k' [] now _ F). constructor.
  - induction now as [|[k' v'] now IHn]; intros T A; destruct (StronglySorted_inv T) as [T' G].
    + pose proof (IHt [] T' A) as I. rewrite settled_gone.
      destruct (takes k); [exact I|]. apply SSorted_cons; [exact I|].
      refine (settled_above k told [] G _). constructor.
    + destruct (StronglySorted_inv A) as [A' F]. rewrite settled_both. destruct (compare k k') eqn:C.
      * apply compare_eq in C. subst k'. apply SSorted_cons; [exact (IHt now T' A')|].
        exact (settled_above k told now G F).
      * pose proof (IHt ((k', v') :: now) T' A) as I.
        destruct (takes k); [exact I|]. apply SSorted_cons; [exact I|].
        refine (settled_above k told ((k', v') :: now) G _). constructor; [exact C|].
        eapply Forall_impl; [|exact F]. intros one H. exact (compare_trans k k' (fst one) C H).
      * apply compare_flip in C. pose proof (IHn T A') as I.
        destruct (takes k'); [|exact I]. apply SSorted_cons; [exact I|].
        refine (settled_above k' ((k, v) :: told) now _ F). constructor; [exact C|].
        eapply Forall_impl; [|exact G]. intros one H. exact (compare_trans k' k (fst one) C H).
Qed.

(** What masc took is not told again, and what it did not take is told against
    what it knows. *)
Theorem the_next_look_tells_the_rest wanted told now later :
  ascending told -> ascending now -> ascending later ->
  filter (about wanted) (changes (settled told now) later) =
  difference wanted (if takes wanted then find wanted now else find wanted told) (find wanted later).
Proof.
  intros T A L.
  rewrite (each_difference_is_told_once wanted _ later (settled_ascends told now T A) L).
  rewrite (settled_finds wanted told now T A). reflexivity.
Qed.

End Settling.

(* -- A whole run. -- *)

(** A look, [None] when it failed, whose news come first, and of which things
    masc took them. *)
Record round := Round { seen : option look; turn : option key; took : key -> bool }.

(** What the bridge keeps after the rounds. *)
Fixpoint kept (told : option look) (rounds : list round) : option look :=
  match rounds with
  | [] => told
  | one :: rest => kept (settle (took one) told (seen one)) rest
  end.

(** The news that masc took. *)
Fixpoint heard (told : option look) (rounds : list round) : list news :=
  match rounds with
  | [] => []
  | one :: rest =>
    filter (fun news => took one (named news)) (in_turn (turn one) (to_tell told (seen one))) ++
    heard (settle (took one) told (seen one)) rest
  end.

(** What masc knows of one thing when it hears news. *)
Definition learns (wanted : key) (known : option value) (one : news) : option value :=
  if about wanted one then
    match one with Appeared _ now => Some now | Gone _ _ => None | Changed _ _ now => Some now end
  else known.

Definition agrees (one other : option value) : Prop :=
  match one, other with
  | None, None => True
  | Some v, Some v' => same_value v v' = true
  | None, Some _ | Some _, None => False
  end.

Hypothesis same_refl : forall v, same_value v v = true.
Hypothesis same_trans : forall one two three,
  same_value one two = true -> same_value two three = true -> same_value one three = true.

Lemma only_its_news wanted l : forall known,
  fold_left (learns wanted) l known = fold_left (learns wanted) (filter (about wanted) l) known.
Proof.
  induction l as [|one rest IH]; intros known; [reflexivity|].
  rewrite told_head. destruct (about wanted one) eqn:E; cbn [fold_left].
  - apply IH.
  - assert (S : learns wanted known one = known) by (unfold learns; rewrite E; reflexivity).
    rewrite S. apply IH.
Qed.

Lemma taken_news_of wanted (takes : key -> bool) l :
  filter (about wanted) (filter (fun one => takes (named one)) l) =
  if takes wanted then filter (about wanted) l else [].
Proof.
  induction l as [|one rest IH]; [destruct (takes wanted); reflexivity|].
  rewrite (told_head wanted one rest). cbn [filter].
  destruct (about wanted one) eqn:E.
  - pose proof E as N. unfold about in N. apply same_key_iff in N. rewrite <- N.
    destruct (takes wanted) eqn:W; cbn beta iota.
    + rewrite told_head, E, IH, W. reflexivity.
    + rewrite IH, W. reflexivity.
  - destruct (takes (named one)); cbn beta iota; [rewrite told_head, E|]; exact IH.
Qed.

(** Whoever comes first, of each thing the same news are told in the same
    order. *)
Theorem a_turn_changes_no_news wanted from l :
  filter (about wanted) (in_turn from l) = filter (about wanted) l.
Proof.
  unfold in_turn. rewrite filter_app.
  pose proof (taken_news_of wanted (fun k => negb (before from k)) l) as A.
  pose proof (taken_news_of wanted (before from) l) as B.
  cbn beta in A, B. rewrite A, B.
  destruct (before from wanted); cbn [negb app]; [reflexivity|]. apply app_nil_r.
Qed.

Lemma a_difference_is_learned wanted known last now :
  agrees known last -> agrees (fold_left (learns wanted) (difference wanted last now) known) now.
Proof.
  intros K. destruct last as [v|], now as [v'|]; cbn [difference].
  - destruct (same_value v v') eqn:V.
    + cbn [fold_left]. destruct known as [u|]; [exact (same_trans u v v' K V)|exact (False_ind _ K)].
    + cbn [fold_left]. unfold learns, about. cbn [named]. rewrite same_key_refl. exact (same_refl v').
  - cbn [fold_left]. unfold learns, about. cbn [named]. rewrite same_key_refl. exact I.
  - cbn [fold_left]. unfold learns, about. cbn [named]. rewrite same_key_refl. exact (same_refl v').
  - exact K.
Qed.

Lemma nothing_in_turn from : in_turn from [] = [].
Proof. reflexivity. Qed.

Definition in_order (one : round) : Prop :=
  match seen one with None => True | Some now => ascending now end.

(** Whatever masc took and missed, it knows what the bridge keeps. [known] is
    what masc knows of the thing at the start. The bridge does not tell its
    first look, so there this is what was seen then. *)
Theorem masc_knows_what_the_bridge_keeps wanted : forall rounds told known,
  ascending told -> Forall in_order rounds -> agrees known (find wanted told) ->
  exists last, kept (Some told) rounds = Some last /\ ascending last /\
    agrees (fold_left (learns wanted) (heard (Some told) rounds) known) (find wanted last).
Proof.
  induction rounds as [|[[now|] from takes] rest IH]; intros told known T F K.
  - exists told. split; [reflexivity|]. split; [exact T|exact K].
  - pose proof (Forall_inv F) as A. unfold in_order in A. cbn [seen] in A.
    cbn [kept heard seen turn took to_tell settle].
    rewrite fold_left_app.
    apply (IH (settled takes told now)).
    + exact (settled_ascends takes told now T A).
    + exact (Forall_inv_tail F).
    + rewrite only_its_news, (taken_news_of wanted takes), (settled_finds takes wanted told now T A).
      destruct (takes wanted); [|exact K]. cbn beta iota.
      rewrite a_turn_changes_no_news, (each_difference_is_told_once wanted told now T A).
      apply a_difference_is_learned. exact K.
  - cbn [kept heard seen turn took to_tell settle]. rewrite nothing_in_turn. cbn [filter app].
    exact (IH told known T (Forall_inv_tail F) K).
Qed.

(** Once masc takes all the news of a look, it knows what was seen, whatever it
    missed before. *)
Theorem masc_catches_up wanted rounds told now from (takes : key -> bool) known :
  ascending told -> Forall in_order rounds -> ascending now ->
  agrees known (find wanted told) ->
  Forall (fun one => takes (named one) = true) (to_tell (kept (Some told) rounds) (Some now)) ->
  agrees (fold_left (learns wanted)
            (heard (kept (Some told) rounds) [Round (Some now) from takes])
            (fold_left (learns wanted) (heard (Some told) rounds) known))
         (find wanted now).
Proof.
  intros T F A K All.
  destruct (masc_knows_what_the_bridge_keeps wanted rounds told known T F K) as [last [E [L G]]].
  rewrite E in All |- *. cbn [heard seen turn took to_tell] in All |- *. rewrite app_nil_r.
  rewrite (only_its_news wanted (filter (fun one => takes (named one)) (in_turn from (changes last now)))).
  rewrite (taken_news_of wanted takes), a_turn_changes_no_news, (each_difference_is_told_once wanted last now L A).
  pose proof (a_difference_is_learned wanted _ _ (find wanted now) G) as D.
  destruct (takes wanted) eqn:W; [exact D|]. revert D.
  destruct (difference wanted (find wanted last) (find wanted now)) as [|one more] eqn:N; intros D; [exact D|].
  exfalso. rewrite <- (each_difference_is_told_once wanted last now L A) in N.
  assert (M : In one (filter (about wanted) (changes last now))) by (rewrite N; left; reflexivity).
  apply filter_In in M. destruct M as [M B]. unfold about in B. apply same_key_iff in B.
  rewrite Forall_forall in All. specialize (All one M). cbn beta in All.
  rewrite <- B, W in All. discriminate All.
Qed.

End Watch.

(* -- A battery that runs low. -- *)

(** [charge] is in percent, when the computer told it. *)
Record battery := Battery { plugged_in : bool; charge : option nat }.

(** Low at or under [low]; well again from [well] on, or on the mains. [warned]
    is [None] before the first look, which only finds out where things stand. *)
Definition battery_step (low well : nat) (warned : option bool) (now : battery) : bool * option bool :=
  let is_low := match charge now with None => false | Some percent => percent <=? low end in
  let is_well := plugged_in now ||
    match charge now with None => false | Some percent => well <=? percent end in
  match warned with
  | None => (false, Some (negb is_well && is_low))
  | Some warned =>
    if is_well then (false, Some false)
    else if is_low then (negb warned, Some true)
    else (false, Some warned)
  end.

(** What is kept of a look at the battery: a warning that masc did not take was
    not given. *)
Definition battery_told (took : bool) (low well : nat) (warned : option bool) (now : battery) : option bool :=
  let (rings, next) := battery_step low well warned now in
  if rings && negb took then warned else next.

Fixpoint battery_run (low well : nat) (warned : option bool) (looks : list battery) : list bool :=
  match looks with
  | [] => []
  | now :: rest =>
    fst (battery_step low well warned now) :: battery_run low well (snd (battery_step low well warned now)) rest
  end.

Definition well_again (well : nat) (now : battery) : Prop :=
  plugged_in now = true \/ exists percent, charge now = Some percent /\ well <= percent.

(** After a warning there is no other one until the battery was well again. *)
Theorem no_second_warning_without_a_recovery low well looks :
  Forall (fun now => ~ well_again well now) looks ->
  Forall (fun rings => rings = false) (battery_run low well (Some true) looks).
Proof.
  induction looks as [|now rest IH]; intros F; [constructor|].
  pose proof (Forall_inv F) as N. cbn beta in N. specialize (IH (Forall_inv_tail F)).
  assert (W : plugged_in now ||
    match charge now with None => false | Some percent => well <=? percent end = false).
  { apply orb_false_iff. split.
    - destruct (plugged_in now) eqn:P; [|reflexivity]. exfalso. apply N. left. exact P.
    - destruct (charge now) as [percent|] eqn:C; [|reflexivity].
      apply Nat.leb_gt. destruct (Nat.lt_ge_cases percent well) as [L|G]; [exact L|].
      exfalso. apply N. right. exists percent. split; [exact C|exact G]. }
  cbn [battery_run]. unfold battery_step at 1 2. rewrite W.
  destruct (match charge now with None => false | Some percent => percent <=? low end);
    cbn [fst snd negb]; constructor; try reflexivity; exact IH.
Qed.

(** A battery that was not low and runs low is told. *)
Theorem a_battery_that_runs_low_is_told low well now percent :
  low < well -> plugged_in now = false -> charge now = Some percent -> percent <= low ->
  battery_step low well (Some false) now = (true, Some true).
Proof.
  intros B P C L. unfold battery_step. rewrite P, C.
  assert (W : (well <=? percent) = false) by (apply Nat.leb_gt; lia).
  assert (Z : (percent <=? low) = true) by (apply Nat.leb_le; exact L).
  rewrite W, Z. reflexivity.
Qed.

(** A warning that masc did not take comes again while the battery is low. *)
Theorem a_missed_warning_comes_again low well now later percent :
  low < well -> plugged_in later = false -> charge later = Some percent -> percent <= low ->
  fst (battery_step low well (Some false) now) = true ->
  fst (battery_step low well (battery_told false low well (Some false) now) later) = true.
Proof.
  intros B P C L. unfold battery_told.
  destruct (battery_step low well (Some false) now) as [rings next]. cbn [fst]. intros R. subst rings.
  cbn [andb negb]. rewrite (a_battery_that_runs_low_is_told low well later percent B P C L). reflexivity.
Qed.
