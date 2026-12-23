(** The saves of a shared machine: which one a call names, whether a new one
    fits, which ones are the machine's own, and which ones a page of the list
    shows.

    The DOS machine and the MSX machine keep their saves under names that
    callers choose. Everybody at the machine uses the same names, so a save
    that goes without being named is somebody else's game. A save that the list
    leaves out is a game that nobody can go back to. *)

From Stdlib Require Import List Bool Arith Lia Sorted Permutation.
Import ListNotations.

(** ---- What a call asks for ---- *)

(** The words of a call. [Beside_a_slot]: a word that the machine takes only
    together with a slot. *)
Inductive word (text : Type) :=
  | Slot
  | Cursor
  | Limit
  | Beside_a_slot (which : text)
  | Unknown_word (which : text).
Arguments Slot {text}. Arguments Cursor {text}. Arguments Limit {text}.
Arguments Beside_a_slot {text}. Arguments Unknown_word {text}.

Inductive refusal (text : Type) :=
  | Pages_a_list
  | Goes_with_a_slot (which : text)
  | Not_of_a_restore (which : text)
  | Not_of_a_list (which : text)
  | Not_of_a_delete (which : word text)
  | Not_of_a_save (which : word text)
  | Names_nothing
  | Names_several.
Arguments Pages_a_list {text}. Arguments Goes_with_a_slot {text}. Arguments Not_of_a_restore {text}.
Arguments Not_of_a_list {text}. Arguments Not_of_a_delete {text}. Arguments Not_of_a_save {text}.
Arguments Names_nothing {text}. Arguments Names_several {text}.

Inductive restore_asked (text value : Type) :=
  | Restores (named : value)
  | Lists (from at_most : option value)
  | Restore_refused (why : refusal text).
Arguments Restores {text value}. Arguments Lists {text value}. Arguments Restore_refused {text value}.

Inductive delete_asked (text value : Type) :=
  | Deletes (named : value)
  | Delete_refused (why : refusal text).
Arguments Deletes {text value}. Arguments Delete_refused {text value}.

(** [Saves_as None]: the machine's own name for a save that nobody named. *)
Inductive save_asked (text value : Type) :=
  | Saves_as (named : option value)
  | Save_refused (why : refusal text).
Arguments Saves_as {text value}. Arguments Save_refused {text value}.

Section Calls.
Context {text value : Type}.

Fixpoint value_of (wanted : word text -> bool) (words : list (word text * value)) : option value :=
  match words with
  | [] => None
  | (one, its) :: rest => if wanted one then Some its else value_of wanted rest
  end.

Definition is_slot (one : word text) : bool :=
  match one with Slot => true | Cursor | Limit | Beside_a_slot _ | Unknown_word _ => false end.
Definition is_cursor (one : word text) : bool :=
  match one with Cursor => true | Slot | Limit | Beside_a_slot _ | Unknown_word _ => false end.
Definition is_limit (one : word text) : bool :=
  match one with Limit => true | Slot | Cursor | Beside_a_slot _ | Unknown_word _ => false end.

(** What the first word that does not belong says. *)
Fixpoint first_refused (stray : word text -> option (refusal text)) (words : list (word text * value))
  : option (refusal text) :=
  match words with
  | [] => None
  | (one, _) :: rest => match stray one with Some why => Some why | None => first_refused stray rest end
  end.

Definition stray_in_a_restore (one : word text) : option (refusal text) :=
  match one with
  | Slot | Beside_a_slot _ => None
  | Cursor | Limit => Some Pages_a_list
  | Unknown_word which => Some (Not_of_a_restore which)
  end.

Definition stray_in_a_list (one : word text) : option (refusal text) :=
  match one with
  | Slot | Cursor | Limit => None
  | Beside_a_slot which => Some (Goes_with_a_slot which)
  | Unknown_word which => Some (Not_of_a_list which)
  end.

Definition stray_in_a_delete (one : word text) : option (refusal text) :=
  match one with
  | Slot => None
  | Cursor | Limit | Beside_a_slot _ | Unknown_word _ => Some (Not_of_a_delete one)
  end.

Definition stray_in_a_save (one : word text) : option (refusal text) :=
  match one with
  | Slot => None
  | Cursor | Limit | Beside_a_slot _ | Unknown_word _ => Some (Not_of_a_save one)
  end.

(** A restore replaces the game that everybody watches. Without a slot the call
    only lists what there is. *)
Definition restore_call (words : list (word text * value)) : restore_asked text value :=
  match value_of is_slot words with
  | Some named =>
    match first_refused stray_in_a_restore words with
    | Some why => Restore_refused why
    | None => Restores named
    end
  | None =>
    match first_refused stray_in_a_list words with
    | Some why => Restore_refused why
    | None => Lists (value_of is_cursor words) (value_of is_limit words)
    end
  end.

Definition delete_call (words : list (word text * value)) : delete_asked text value :=
  match first_refused stray_in_a_delete words with
  | Some why => Delete_refused why
  | None =>
    match words with
    | [] => Delete_refused Names_nothing
    | [(_, named)] => Deletes named
    | _ :: _ :: _ => Delete_refused Names_several
    end
  end.

Definition save_call (words : list (word text * value)) : save_asked text value :=
  match first_refused stray_in_a_save words with
  | Some why => Save_refused why
  | None =>
    match words with
    | [] => Saves_as None
    | [(_, named)] => Saves_as (Some named)
    | _ :: _ :: _ => Save_refused Names_several
    end
  end.

Lemma nothing_strays :
  forall stray words, first_refused stray words = None -> forall one its, In (one, its) words -> stray one = None.
Proof.
  intros stray words. induction words as [|(first, v) rest IH]; intros H one its I; [destruct I|].
  cbn [first_refused] in H. destruct (stray first) eqn:S; [discriminate H|].
  destruct I as [E | I]; [injection E as <- _; exact S | exact (IH H one its I)].
Qed.

(** A save goes only when the call names it, and names nothing else. *)
Theorem nothing_is_deleted_without_its_name :
  forall words named, delete_call words = Deletes named -> words = [(Slot, named)].
Proof.
  intros words named H. unfold delete_call in H.
  destruct (first_refused stray_in_a_delete words) eqn:F; [discriminate H|].
  destruct words as [|(one, its) [|other rest]]; try discriminate H. injection H as <-.
  pose proof (nothing_strays _ _ F one its (or_introl eq_refl)) as S.
  destruct one; try discriminate S. reflexivity.
Qed.

(** The running game is replaced only by a save that the call names. A word
    that the restore does not take stops it. *)
Theorem nothing_is_restored_without_its_name :
  forall words named, restore_call words = Restores named ->
    In (Slot, named) words
    /\ forall one its, In (one, its) words -> one = Slot \/ exists which, one = Beside_a_slot which.
Proof.
  intros words named H. unfold restore_call in H. destruct (value_of is_slot words) as [found|] eqn:V.
  - destruct (first_refused stray_in_a_restore words) eqn:F; [discriminate H|]. injection H as <-. split.
    + clear F. induction words as [|(first, v) rest IH]; [discriminate V|]. cbn [value_of] in V.
      destruct first; cbn [is_slot] in V; try (right; exact (IH V)). injection V as <-. left. reflexivity.
    + intros one its I. pose proof (nothing_strays _ _ F one its I) as S.
      destruct one as [| | |which|which]; try discriminate S; [left; reflexivity | right; exists which; reflexivity].
  - destruct (first_refused stray_in_a_list words); discriminate H.
Qed.

(** A save goes under the name that the call gives. It goes under the machine's
    own name only when the call says nothing at all. *)
Theorem a_save_goes_where_the_call_said :
  forall words named, save_call words = Saves_as named ->
    words = match named with Some its => [(Slot, its)] | None => [] end.
Proof.
  intros words named H. unfold save_call in H.
  destruct (first_refused stray_in_a_save words) eqn:F; [discriminate H|].
  destruct words as [|(one, its) [|other rest]]; try discriminate H; injection H as <-; [reflexivity|].
  pose proof (nothing_strays _ _ F one its (or_introl eq_refl)) as S.
  destruct one; try discriminate S. reflexivity.
Qed.

(** A word that nobody knows is said to the caller. The call then deletes,
    restores, lists and saves nothing. *)
Theorem a_word_that_nobody_knows_stops_the_call :
  forall words which its, In (Unknown_word which, its) words ->
    (exists why, restore_call words = Restore_refused why) /\ (exists why, delete_call words = Delete_refused why)
    /\ exists why, save_call words = Save_refused why.
Proof.
  intros words which its I. split; [|split].
  - unfold restore_call. destruct (value_of is_slot words).
    + destruct (first_refused stray_in_a_restore words) as [why|] eqn:F; [exists why; reflexivity|].
      pose proof (nothing_strays _ _ F _ _ I) as S. discriminate S.
    + destruct (first_refused stray_in_a_list words) as [why|] eqn:F; [exists why; reflexivity|].
      pose proof (nothing_strays _ _ F _ _ I) as S. discriminate S.
  - unfold delete_call. destruct (first_refused stray_in_a_delete words) as [why|] eqn:F; [exists why; reflexivity|].
    pose proof (nothing_strays _ _ F _ _ I) as S. discriminate S.
  - unfold save_call. destruct (first_refused stray_in_a_save words) as [why|] eqn:F; [exists why; reflexivity|].
    pose proof (nothing_strays _ _ F _ _ I) as S. discriminate S.
Qed.

End Calls.

(** ---- Whether a new save fits ---- *)

Inductive counted (reason : Type) :=
  | Counted (kept : nat)
  | Not_counted (why : reason).
Arguments Counted {reason}. Arguments Not_counted {reason}.

(** [to_free]: how many saves must go before a new one fits. *)
Inductive room (reason : Type) :=
  | Fits
  | Is_full (kept to_free : nat)
  | Cannot_tell (why : reason).
Arguments Fits {reason}. Arguments Is_full {reason}. Arguments Cannot_tell {reason}.

(** [there]: the name is saved already, so the file is written over. The saves
    are counted only for a new name. *)
Definition room_for {reason : Type} (there : bool) (cap : nat) (count : unit -> counted reason) : room reason :=
  if there then Fits
  else match count tt with
       | Not_counted why => Cannot_tell why
       | Counted kept => match S kept - cap with 0 => Fits | S more => Is_full kept (S more) end
       end.

(** A game that was saved once can be saved again, however many saves there are
    and whether or not they can be counted. *)
Theorem saving_again_needs_no_room :
  forall (reason : Type) cap (count : unit -> counted reason), room_for true cap count = Fits.
Proof. reflexivity. Qed.

(** After a new save there are never more than the limit. Saves that could not
    be counted are never taken for room. *)
Theorem a_new_save_stays_under_the_limit :
  forall (reason : Type) cap (count : unit -> counted reason),
    room_for false cap count = Fits -> exists kept, count tt = Counted kept /\ S kept <= cap.
Proof.
  intros reason cap count H. unfold room_for in H. destruct (count tt) as [kept | why]; [|discriminate H].
  exists kept. split; [reflexivity|]. destruct (S kept - cap) eqn:E; [lia | discriminate H].
Qed.

(** The caller is told how many saves to delete. That many are enough, and
    fewer are not. *)
Theorem deleting_that_many_makes_room :
  forall (reason : Type) cap kept to_free,
    room_for false cap (fun _ => @Counted reason kept) = Is_full kept to_free ->
    forall gone, gone <= kept ->
      (room_for false cap (fun _ => @Counted reason (kept - gone)) = Fits <-> to_free <= gone).
Proof.
  intros reason cap kept to_free H gone G. unfold room_for in H.
  destruct (S kept - cap) as [|more] eqn:E; [discriminate H|]. injection H as <-. unfold room_for.
  destruct (S (kept - gone) - cap) as [|some] eqn:D.
  - split; [intros _; lia | reflexivity].
  - split; [discriminate | intros L; exfalso; lia].
Qed.

(** ---- Whose a save is ---- *)

Section Owners.
Context {name : Type}.
(** Whether two names are one. *)
Variable same : name -> name -> bool.

(** A machine writes some saves by itself, under the names in [own]. Everybody
    can list, read and restore them. No caller saves under such a name or
    deletes it, and it does not count towards the limit. *)
Definition callers_own (own : list name) (chosen : name) : option name :=
  if existsb (same chosen) own then None else Some chosen.

(** The saves that count. *)
Definition counting (own files : list name) : list name :=
  filter (fun one => match callers_own own one with Some _ => true | None => false end) files.

Lemma counting_in_any_order :
  forall own some others, Permutation some others -> length (counting own some) = length (counting own others).
Proof.
  intros own some others P. unfold counting.
  induction P as [|one a b P IH|one other a|a b c P IH Q JH]; cbn [filter].
  - reflexivity.
  - destruct (callers_own own one); cbn [length]; rewrite IH; reflexivity.
  - destruct (callers_own own one), (callers_own own other); reflexivity.
  - rewrite IH. exact JH.
Qed.

(** Whoever hears that there is no room can make some. As many saves as the
    refusal names are there that a caller may delete, and any that many are
    enough. *)
Theorem a_caller_can_always_make_room :
  forall (reason : Type) own cap files kept to_free,
    1 <= cap ->
    room_for false cap (fun _ => @Counted reason (length (counting own files))) = Is_full kept to_free ->
    to_free <= length (counting own files)
    /\ forall gone left,
         Permutation files (gone ++ left) ->
         (forall one, In one gone -> callers_own own one <> None) ->
         to_free <= length gone ->
         room_for false cap (fun _ => @Counted reason (length (counting own left))) = Fits.
Proof.
  intros reason own cap files kept to_free C H. unfold room_for in H.
  destruct (S (length (counting own files)) - cap) as [|more] eqn:E; [discriminate H|].
  injection H as <- <-. split; [lia|]. intros gone left P G L.
  assert (All : counting own gone = gone).
  { clear - G. induction gone as [|one rest IH]; [reflexivity|]. unfold counting in *. cbn [filter].
    destruct (callers_own own one) eqn:O.
    - rewrite IH; [reflexivity|]. intros other I. apply G. right. exact I.
    - exfalso. exact (G one (or_introl eq_refl) O). }
  rewrite (counting_in_any_order own _ _ P) in E. unfold counting in E.
  rewrite filter_app, length_app in E. fold (counting own gone) in E. fold (counting own left) in E.
  rewrite All in E. unfold room_for.
  destruct (S (length (counting own left)) - cap) eqn:D; [reflexivity | exfalso; lia].
Qed.

End Owners.

(** A machine that counted a save of its own would tell a caller to delete one
    where a caller may delete none. *)
Example a_save_that_nobody_may_delete_does_not_count :
  room_for false 1 (fun _ => @Counted unit (length [7])) = Is_full 1 1 /\ counting Nat.eqb [7] [7] = [].
Proof. split; reflexivity. Qed.

(** ---- Which saves a page of the list shows ---- *)

Section Listing.
Context {row place : Type}.
Variable place_of : row -> place.
(** The newest save is first. Saves of one instant go by their names. *)
Variable before : place -> place -> bool.

Fixpoint first_of (rows : list row) : option row :=
  match rows with
  | [] => None
  | one :: rest =>
    match first_of rest with
    | None => Some one
    | Some other => if before (place_of other) (place_of one) then Some other else Some one
    end
  end.

Definition later (from : option place) (rows : list row) : list row :=
  match from with
  | None => rows
  | Some here => filter (fun one => before here (place_of one)) rows
  end.

(** The rows of one page, and the place to go on from when more are left. *)
Fixpoint next_rows (at_most : nat) (last : option place) (rows : list row) : list row * option place :=
  match first_of rows with
  | None => ([], None)
  | Some one =>
    match at_most with
    | 0 => ([], last)
    | S fewer =>
      let here := place_of one in
      let (shown, next) := next_rows fewer (Some here) (later (Some here) rows) in
      (one :: shown, next)
    end
  end.

Definition page (from : option place) (at_most : nat) (rows : list row) : list row * option place :=
  next_rows at_most None (later from rows).

Hypothesis never_before_itself : forall a, before a a = false.
Hypothesis goes_on : forall a b c, before a b = true -> before b c = true -> before a c = true.
Hypothesis one_goes_first : forall a b, before a b = false -> before b a = false -> a = b.

Definition in_order (one other : row) : Prop := before (place_of one) (place_of other) = true.

Lemma first_is_there : forall rows one, first_of rows = Some one -> In one rows.
Proof.
  intros rows. induction rows as [|first rest IH]; intros one H; [discriminate H|]. cbn [first_of] in H.
  destruct (first_of rest) as [other|].
  - destruct (before (place_of other) (place_of first)); injection H as <-.
    + right. apply IH. reflexivity.
    + left. reflexivity.
  - injection H as <-. left. reflexivity.
Qed.

Lemma none_is_first : forall rows, first_of rows = None -> rows = [].
Proof.
  intros [|first rest] H; [reflexivity|]. cbn [first_of] in H. destruct (first_of rest) as [other|].
  - destruct (before (place_of other) (place_of first)); discriminate H.
  - discriminate H.
Qed.

Lemma first_goes_first :
  forall rows one, first_of rows = Some one ->
    forall other, In other rows -> place_of other = place_of one \/ in_order one other.
Proof.
  unfold in_order. intros rows. induction rows as [|first rest IH]; intros one H other I; [destruct I|].
  cbn [first_of] in H. destruct (first_of rest) as [found|] eqn:F.
  - destruct (before (place_of found) (place_of first)) eqn:B; injection H as <-.
    + destruct I as [<- | I]; [right; exact B | exact (IH found eq_refl other I)].
    + destruct I as [<- | I]; [left; reflexivity|].
      destruct (before (place_of first) (place_of found)) eqn:C.
      * right. destruct (IH found eq_refl other I) as [E | L]; [rewrite E; exact C | exact (goes_on _ _ _ C L)].
      * pose proof (one_goes_first _ _ B C) as E. rewrite <- E. exact (IH found eq_refl other I).
  - injection H as <-. apply none_is_first in F. subst rest. destruct I as [<- | []]. left. reflexivity.
Qed.

Lemma one_row_a_place :
  forall rows one other, NoDup (map place_of rows) -> In one rows -> In other rows ->
    place_of one = place_of other -> one = other.
Proof.
  intros rows one other. induction rows as [|first rest IH]; intros N I J E; [destruct I|].
  cbn [map] in N. inversion N as [|p l Fresh Rest]. subst.
  destruct I as [<- | I]; destruct J as [<- | J].
  - reflexivity.
  - exfalso. apply Fresh. rewrite E. apply in_map. exact J.
  - exfalso. apply Fresh. rewrite <- E. apply in_map. exact I.
  - exact (IH Rest I J E).
Qed.

Lemma still_one_a_place :
  forall keep rows, NoDup (map place_of rows) -> NoDup (map place_of (filter keep rows)).
Proof.
  intros keep rows. induction rows as [|first rest IH]; intros N; cbn [filter map]; [constructor|].
  cbn [map] in N. inversion N as [|p l Fresh Rest]. subst. destruct (keep first); [|exact (IH Rest)].
  cbn [map]. constructor; [|exact (IH Rest)]. intros I. apply Fresh. apply in_map_iff in I.
  destruct I as (one & E & I). apply filter_In in I. rewrite <- E. apply in_map. exact (proj1 I).
Qed.

Lemma one_page :
  forall at_most last rows shown next,
    next_rows at_most last rows = (shown, next) ->
    NoDup (map place_of rows) ->
    (forall here, last = Some here -> forall one, In one rows -> before here (place_of one) = true) ->
    (at_most = 0 -> last <> None) ->
    StronglySorted in_order shown
    /\ (forall one, In one shown -> In one rows)
    /\ (next = None -> forall one, In one rows -> In one shown)
    /\ (forall here, next = Some here ->
          (forall one, In one rows -> In one shown \/ before here (place_of one) = true)
          /\ (forall one, In one shown -> place_of one = here \/ before (place_of one) here = true)
          /\ ((last = Some here /\ shown = []) \/ exists one, In one shown /\ place_of one = here)).
Proof.
  intros at_most. induction at_most as [|fewer IH]; intros last rows shown next H N After Room; cbn [next_rows] in H.
  - destruct (first_of rows) as [first|] eqn:F.
    + injection H as <- <-. split; [constructor|]. split; [intros one []|]. split.
      * intros E. exfalso. exact (Room eq_refl E).
      * intros here E. split; [intros one I; right; exact (After here E one I)|]. split; [intros one []|].
        left. split; [exact E | reflexivity].
    + injection H as <- <-. apply none_is_first in F. subst rows.
      split; [constructor|]. split; [intros one []|]. split; [intros _ one []|]. intros here E. discriminate E.
  - destruct (first_of rows) as [first|] eqn:F.
    + destruct (next_rows fewer (Some (place_of first)) (later (Some (place_of first)) rows)) as (more, on) eqn:R.
      injection H as <- <-.
      assert (Split : forall one, In one rows -> one = first \/ In one (later (Some (place_of first)) rows)).
      { intros one I. destruct (first_goes_first _ _ F one I) as [E | L].
        - left. exact (one_row_a_place rows one first N I (first_is_there _ _ F) E).
        - right. cbn [later]. apply filter_In. split; [exact I | exact L]. }
      assert (Inside : forall one, In one (later (Some (place_of first)) rows) ->
                In one rows /\ before (place_of first) (place_of one) = true)
        by (intros one I; cbn [later] in I; apply filter_In in I; exact I).
      destruct (IH (Some (place_of first)) (later (Some (place_of first)) rows) more on R) as (S1 & S2 & S3 & S4).
      * cbn [later]. apply still_one_a_place. exact N.
      * intros here E one I. injection E as <-. exact (proj2 (Inside one I)).
      * intros _ E. discriminate E.
      * split; [|split; [|split]].
        -- constructor; [exact S1|]. apply Forall_forall. intros one I. exact (proj2 (Inside one (S2 one I))).
        -- intros one [<- | I]; [exact (first_is_there _ _ F) | exact (proj1 (Inside one (S2 one I)))].
        -- intros E one I. destruct (Split one I) as [-> | J]; [left; reflexivity | right; exact (S3 E one J)].
        -- intros here E. destruct (S4 here E) as (T1 & T2 & T3). split; [|split].
           ++ intros one I. destruct (Split one I) as [-> | J]; [left; left; reflexivity|].
              destruct (T1 one J) as [K | K]; [left; right; exact K | right; exact K].
           ++ intros one [<- | I]; [|exact (T2 one I)]. destruct T3 as [(L & _) | (z & I & P)].
              ** injection L as L. left. exact L.
              ** right. rewrite <- P. exact (proj2 (Inside z (S2 z I))).
           ++ right. destruct T3 as [(L & _) | (z & I & P)].
              ** injection L as L. exists first. split; [left; reflexivity | exact L].
              ** exists z. split; [right; exact I | exact P].
    + injection H as <- <-. apply none_is_first in F. subst rows.
      split; [constructor|]. split; [intros one []|]. split; [intros _ one []|]. intros here E. discriminate E.
Qed.

(** What a caller sees that asks for the next page until there is none. *)
Fixpoint reading_on (pages at_most : nat) (from : option place) (rows : list row) : list row :=
  match pages with
  | 0 => []
  | S fewer =>
    let (shown, next) := page from at_most rows in
    shown ++ match next with None => [] | Some here => reading_on fewer at_most (Some here) rows end
  end.

Lemma shorter :
  forall (keep : row -> bool) rows one, In one rows -> keep one = false -> length (filter keep rows) < length rows.
Proof.
  intros keep rows one. induction rows as [|first rest IH]; intros I K; [destruct I|]. cbn [filter length].
  pose proof (filter_length_le keep rest) as L. destruct I as [<- | I].
  - rewrite K. lia.
  - pose proof (IH I K) as M. destruct (keep first); cbn [length]; lia.
Qed.

Lemma sorted_together :
  forall front back, StronglySorted in_order front -> StronglySorted in_order back ->
    (forall one other, In one front -> In other back -> in_order one other) -> StronglySorted in_order (front ++ back).
Proof.
  intros front back S T. induction S as [|first rest S IH A]; intros Across; [exact T|]. cbn [app]. constructor.
  - apply IH. intros one other I J. apply Across; [right; exact I | exact J].
  - apply Forall_app. split; [exact A|]. apply Forall_forall. intros other J.
    apply Across; [left; reflexivity | exact J].
Qed.

Lemma reading_on_reads_the_rest :
  forall pages at_most from rows,
    NoDup (map place_of rows) -> 1 <= at_most -> length (later from rows) <= pages ->
    (forall one, In one (reading_on pages at_most from rows) <-> In one (later from rows))
    /\ StronglySorted in_order (reading_on pages at_most from rows).
Proof.
  intros pages. induction pages as [|fewer IH]; intros at_most from rows N M L.
  - destruct (later from rows); [|cbn [length] in L; lia]. cbn [reading_on]. split; [intros one; reflexivity | constructor].
  - cbn [reading_on]. unfold page. destruct (next_rows at_most None (later from rows)) as (shown, next) eqn:E.
    assert (N' : NoDup (map place_of (later from rows)))
      by (destruct from as [here|]; [cbn [later]; apply still_one_a_place; exact N | exact N]).
    destruct (one_page _ _ _ _ _ E N') as (S1 & S2 & S3 & S4).
    + intros here H. discriminate H.
    + intros Z. lia.
    + destruct next as [here|].
      * destruct (S4 here eq_refl) as (T1 & T2 & T3). destruct T3 as [(Z & _) | (z & I & P)]; [discriminate Z|].
        assert (Same : later (Some here) rows = filter (fun one => before here (place_of one)) (later from rows)).
        { destruct from as [start|]; [|reflexivity]. cbn [later].
          assert (Start : before start here = true).
          { pose proof (S2 z I) as J. cbn [later] in J. apply filter_In in J. rewrite <- P. exact (proj2 J). }
          clear - Start goes_on. induction rows as [|first rest IH]; [reflexivity|]. cbn [filter].
          destruct (before start (place_of first)) eqn:B.
          - cbn [filter]. rewrite IH. reflexivity.
          - destruct (before here (place_of first)) eqn:C; [|exact IH].
            rewrite (goes_on _ _ _ Start C) in B. discriminate B. }
        destruct (IH at_most (Some here) rows N M) as (R1 & R2).
        { rewrite Same.
          assert (K : before here (place_of z) = false) by (rewrite P; apply never_before_itself).
          pose proof (shorter (fun one => before here (place_of one)) (later from rows) z (S2 z I) K). lia. }
        split.
        -- intros one. rewrite in_app_iff, R1, Same, filter_In. split.
           ++ intros [J | (J & _)]; [exact (S2 one J) | exact J].
           ++ intros J. destruct (T1 one J) as [K | K]; [left; exact K | right; split; [exact J | exact K]].
        -- apply sorted_together; [exact S1 | exact R2|]. intros one other I1 I2. apply R1 in I2. cbn [later] in I2.
           apply filter_In in I2. destruct I2 as (_ & Later). unfold in_order.
           destruct (T2 one I1) as [K | K]; [rewrite K; exact Later | exact (goes_on _ _ _ K Later)].
      * rewrite app_nil_r. split; [|exact S1]. intros one. split; [exact (S2 one) | exact (S3 eq_refl one)].
Qed.

(** Whoever reads the list to its last page sees every save, each one once, and
    the newest first. *)
Theorem reading_on_shows_every_save_once :
  forall rows at_most pages,
    NoDup (map place_of rows) -> 1 <= at_most -> length rows <= pages ->
    (forall one, In one (reading_on pages at_most None rows) <-> In one rows)
    /\ NoDup (reading_on pages at_most None rows)
    /\ StronglySorted in_order (reading_on pages at_most None rows).
Proof.
  intros rows at_most pages N M L. destruct (reading_on_reads_the_rest pages at_most None rows N M L) as (A & B).
  split; [exact A|]. split; [|exact B]. clear - B never_before_itself.
  induction B as [|first rest B IH F]; constructor; [|exact IH]. intros I. rewrite Forall_forall in F.
  pose proof (F first I) as Z. unfold in_order in Z. rewrite never_before_itself in Z. discriminate Z.
Qed.

End Listing.
