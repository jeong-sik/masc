(** What a programme's team prepares on a radio station.

    The team of one occurrence of a programme keeps notes for its presenter.
    Every save is a new version and none is written over. A name stands for the
    programme, its hours and its presenter together. When the timetable gives
    the hour to something else, the name is another one, and the notes that were
    there are not for it. The versions of an hour are given newest first. *)

From Stdlib Require Import String List Bool Arith Lia.
Import ListNotations.

(** ---- Versions ---- *)

(** What the music editor has found out for the programme. *)
Inductive research : Type :=
| Nothing_yet
| Working
| Ready
| Called_off.

Record version := {
  vr_for : string;
  vr_number : nat;
  vr_written : bool;
  vr_research : research
}.

Definition own (name : string) (v : version) : bool :=
  String.eqb name (vr_for v).

(** The notes that count now. *)
Definition current (name : string) (versions : list version)
  : option version :=
  match versions with
  | v :: _ => if own name v && vr_written v then Some v else None
  | [] => None
  end.

Definition last_number (versions : list version) : nat :=
  match versions with
  | v :: _ => vr_number v
  | [] => 0
  end.

(** ---- The plan of a day ---- *)

Inductive plan : Type :=
| Prepared
| Withdrawn
| Missing.

Definition plan_of (name : string) (versions : list version) : plan :=
  match current name versions with
  | Some _ => Prepared
  | None =>
    match find (own name) versions with
    | Some v => if vr_written v then Missing else Withdrawn
    | None => Missing
    end
  end.

(** ---- What a music editor is asked for ---- *)

Definition settled (r : research) : bool :=
  match r with
  | Nothing_yet => false
  | Working => false
  | Ready => true
  | Called_off => true
  end.

Definition closes (name : string) (v : version) : bool :=
  negb (own name v) || negb (vr_written v) || settled (vr_research v).

(** The number of the version after which the editor was asked, while the
    work is still open. *)
Definition commission (name : string) (versions : list version)
  : option nat :=
  match find (closes name) versions with
  | Some v => if own name v then None else Some (vr_number v)
  | None => Some 0
  end.

(** ---- Saving ---- *)

Inductive edit : Type :=
| Withdraws
| Leaves_the_sources
| Calls_off
| Brings (still_working : option bool).

Inductive refusal : Type :=
| Nothing_to_withdraw
| Not_the_editor
| Needs_a_mark.

Inductive outcome : Type :=
| Saves (v : version)
| Refuses (why : refusal).

Definition is_asked (asked author : option string) : bool :=
  match asked, author with
  | Some editor, Some name => String.eqb editor name
  | _, _ => false
  end.

Definition research_now (name : string) (versions : list version)
  : research :=
  match current name versions with
  | Some v => vr_research v
  | None => Nothing_yet
  end.

(** Words alone do not repeat that the sources were called off. The version
    that did it still says so. *)
Definition carried (r : research) : research :=
  match r with
  | Called_off => Nothing_yet
  | Nothing_yet => Nothing_yet
  | Working => Working
  | Ready => Ready
  end.

Definition numbered (name : string) (n : nat) (written : bool)
  (r : research) : version :=
  {| vr_for := name; vr_number := n; vr_written := written;
     vr_research := r |}.

Definition next (name : string) (versions : list version)
  (written : bool) (r : research) : outcome :=
  Saves (numbered name (S (last_number versions)) written r).

(** [asked] is the music editor who has been asked for this programme. *)
Definition save (asked author : option string) (name : string)
  (versions : list version) (c : edit) : outcome :=
  match c with
  | Withdraws =>
    match current name versions, asked with
    | None, None => Refuses Nothing_to_withdraw
    | _, _ => next name versions false Nothing_yet
    end
  | Leaves_the_sources =>
    next name versions true (carried (research_now name versions))
  | Calls_off => next name versions true Called_off
  | Brings (Some true) =>
    if is_asked asked author then next name versions true Working
    else Refuses Not_the_editor
  | Brings (Some false) => next name versions true Ready
  | Brings None =>
    match research_now name versions with
    | Working => Refuses Needs_a_mark
    | _ => next name versions true Ready
    end
  end.

(** How many songs come before the presenter's story. A guest does not wait
    for songs. *)
Definition songs_first (alone : bool) (said : option nat) (earlier : nat)
  : option nat :=
  match said with
  | Some songs => if alone || (songs =? 0) then Some songs else None
  | None => if alone || (earlier =? 0) then Some earlier else None
  end.

(** A passage of a recording, in milliseconds. *)
Definition is_a_part (start past whole : nat) : bool :=
  (start <? past) && (past <=? whole) && ((0 <? start) || (past <? whole)).

(** ---- Asking the music editors ---- *)

(** The programmes of a channel that need a music editor, the next one first.
    [None] is a programme that needs none. *)
Record desk := {
  dk_start : nat;
  dk_commission : string
}.

Definition edition_of (commission : string)
  (editions : list (string * string)) : option string :=
  match find (fun e => String.eqb commission (fst e)) editions with
  | Some e => Some (snd e)
  | None => None
  end.

(** Only the editor of the next programme is asked. *)
Definition asked_now (unused : string) (editions : list (string * string))
  (desks : list (option desk)) : option (desk * string) :=
  match desks with
  | Some d :: _ =>
    match edition_of (dk_commission d) editions with
    | Some e => Some (d, e)
    | None => Some (d, unused)
    end
  | None :: _ => None
  | [] => None
  end.

(** Another programme came in between. The editors who were asked before that
    keep what they were asked. *)
Definition asked_before (editions : list (string * string))
  (desks : list (option desk)) : list (desk * string) :=
  match desks with
  | _ :: later =>
    flat_map (fun place =>
      match place with
      | Some d =>
        match edition_of (dk_commission d) editions with
        | Some e => [(d, e)]
        | None => []
        end
      | None => []
      end) later
  | [] => []
  end.

(** What the station remembers of a channel afterwards. *)
Definition remembered (unused : string) (editions : list (string * string))
  (desks : list (option desk)) : list (string * string) :=
  map (fun a => (dk_commission (fst a), snd a))
    (match asked_now unused editions desks with
     | Some a => a :: asked_before editions desks
     | None => asked_before editions desks
     end).

(** ==== The laws ==== *)

Lemma own_means : forall name v, own name v = true <-> name = vr_for v.
Proof. intros name v. unfold own. apply String.eqb_eq. Qed.

Lemma current_is_the_newest : forall name versions v,
  current name versions = Some v ->
  own name v = true /\ vr_written v = true
  /\ exists older, versions = v :: older.
Proof.
  intros name [| w older] v H; simpl in H; [discriminate |].
  destruct (own name w) eqn:O1; destruct (vr_written w) eqn:W;
    simpl in H; try discriminate.
  injection H as <-. repeat split; try assumption. exists older. reflexivity.
Qed.

(** Notes are shown only to the programme they were written for, and only the
    newest. *)
Theorem the_notes_are_the_newest_and_its_own : forall name versions v,
  current name versions = Some v ->
  vr_for v = name /\ vr_written v = true
  /\ exists older, versions = v :: older.
Proof.
  intros name versions v H.
  destruct (current_is_the_newest name versions v H) as (O1 & W & E).
  apply own_means in O1.
  split; [symmetry; exact O1 | split; [exact W | exact E]].
Qed.

(** A programme that gets its hour back does not get its old notes back. *)
Theorem another_programme_ends_the_notes : forall name v older,
  vr_for v <> name -> current name (v :: older) = None.
Proof.
  intros name v older H. simpl.
  destruct (own name v) eqn:O1; [| reflexivity].
  apply own_means in O1. exfalso. apply H. symmetry. exact O1.
Qed.

Lemma find_after : forall (f : version -> bool) newer v older,
  Forall (fun w => f w = false) newer -> f v = true ->
  find f (newer ++ v :: older) = Some v.
Proof.
  intros f newer v older H F. induction H as [| w rest W _ IH]; cbn [app find].
  - rewrite F. reflexivity.
  - cbv beta in W. rewrite W. exact IH.
Qed.

(** Once a team took its notes back, nobody is asked to write some for that
    programme, whatever had the hour since. *)
Theorem a_withdrawal_stays : forall name newer v older,
  Forall (fun w => vr_for w <> name) newer ->
  vr_for v = name -> vr_written v = false ->
  plan_of name (newer ++ v :: older) = Withdrawn.
Proof.
  intros name newer v older H V W.
  assert (V2 : own name v = true) by (apply own_means; symmetry; exact V).
  assert (F : find (own name) (newer ++ v :: older) = Some v).
  { apply find_after; [| exact V2].
    eapply Forall_impl; [| exact H]. intros w N. cbv beta in N |- *.
    destruct (own name w) eqn:O1; [| reflexivity].
    apply own_means in O1. exfalso. apply N. symmetry. exact O1. }
  unfold plan_of. rewrite F. cbv beta iota. rewrite W.
  destruct (current name (newer ++ v :: older)) as [u |] eqn:C;
    [| reflexivity].
  exfalso. destruct (current_is_the_newest _ _ _ C) as (O1 & W1 & rest & E).
  destruct newer as [| w more]; simpl in E; injection E as E1 _; subst u.
  - rewrite W in W1. discriminate.
  - apply Forall_inv in H. cbv beta in H. apply H. symmetry.
    apply own_means. exact O1.
Qed.

(** The plan calls a programme prepared exactly when its team has notes. *)
Theorem prepared_means_notes : forall name versions,
  plan_of name versions = Prepared
  <-> exists v, current name versions = Some v.
Proof.
  intros name versions. unfold plan_of.
  destruct (current name versions) as [v |].
  - split; [intros _; exists v; reflexivity | reflexivity].
  - split.
    + destruct (find (own name) versions) as [v |]; [| discriminate].
      destruct (vr_written v); discriminate.
    + intros [v H]. discriminate.
Qed.

(** ---- Saving ---- *)

Lemma saved_is : forall asked author name versions c v,
  save asked author name versions c = Saves v ->
  vr_for v = name /\ vr_number v = S (last_number versions)
  /\ vr_written v = match c with Withdraws => false | _ => true end.
Proof.
  intros asked author name versions c v H. unfold save, next in H.
  destruct c as [| | | [[|] |]]; cbv beta iota in H.
  - destruct (current name versions); destruct asked; cbv beta iota in H;
      try discriminate; injection H as <-; repeat split.
  - injection H as <-; repeat split.
  - injection H as <-; repeat split.
  - destruct (is_asked asked author); [| discriminate].
    injection H as <-; repeat split.
  - injection H as <-; repeat split.
  - destruct (research_now name versions); try discriminate;
      injection H as <-; repeat split.
Qed.

(** What was saved is what the team reads next. After a withdrawal it reads
    nothing. *)
Theorem the_team_reads_what_was_saved : forall asked author name versions c v,
  save asked author name versions c = Saves v ->
  current name (v :: versions)
  = match c with Withdraws => None | _ => Some v end.
Proof.
  intros asked author name versions c v H.
  destruct (saved_is _ _ _ _ _ _ H) as (F & _ & W). simpl.
  assert (V : own name v = true) by (apply own_means; symmetry; exact F).
  rewrite V, W. destruct c; reflexivity.
Qed.

(** Every version has a number that no older one has. *)
Theorem a_new_version_has_a_new_number : forall asked author name versions c v,
  save asked author name versions c = Saves v ->
  Forall (fun w => vr_number w <= last_number versions) versions ->
  Forall (fun w => vr_number w < vr_number v) versions
  /\ Forall (fun w => vr_number w <= last_number (v :: versions))
       (v :: versions).
Proof.
  intros asked author name versions c v H B.
  destruct (saved_is _ _ _ _ _ _ H) as (_ & N & _). cbn [last_number].
  split; [| constructor; [apply le_n |]];
    (eapply Forall_impl; [| exact B]);
    intros w L; cbv beta in L |- *; rewrite N; lia.
Qed.

(** ---- Commissions ---- *)

Lemma open_version : forall name v versions,
  own name v = true -> vr_written v = true ->
  settled (vr_research v) = false ->
  commission name (v :: versions) = commission name versions.
Proof.
  intros name v versions O1 W R.
  assert (C : closes name v = false)
    by (unfold closes; rewrite O1, W, R; reflexivity).
  unfold commission. cbn [find]. rewrite C. reflexivity.
Qed.

Lemma closed_version : forall name v versions,
  own name v = true -> closes name v = true ->
  commission name (v :: versions) = None.
Proof.
  intros name v versions O1 C. unfold commission. cbn [find].
  rewrite C. cbv beta iota. rewrite O1. reflexivity.
Qed.

(** An editor who is still working is not asked a second time, and a copy edit
    neither ends the work nor asks for it again. *)
Theorem unfinished_work_stays_one_commission :
  forall asked author name versions c v,
  c = Leaves_the_sources \/ c = Brings (Some true) ->
  save asked author name versions c = Saves v ->
  commission name versions <> None ->
  commission name (v :: versions) = commission name versions.
Proof.
  intros asked author name versions c v C H N.
  destruct (saved_is _ _ _ _ _ _ H) as (F & _ & W).
  assert (V : own name v = true) by (apply own_means; symmetry; exact F).
  destruct C as [C | C]; subst c; simpl in W.
  - apply open_version; [exact V | exact W |].
    unfold save, next in H. injection H as <-.
    change (settled (carried (research_now name versions)) = false).
    unfold research_now. destruct (current name versions) as [u |] eqn:U;
      [| reflexivity].
    destruct (current_is_the_newest _ _ _ U) as (O1 & W1 & older & E).
    destruct (vr_research u) eqn:R; try reflexivity.
    exfalso. apply N. rewrite E. apply closed_version; [exact O1 |].
    unfold closes. rewrite R. simpl. apply orb_true_r.
  - apply open_version; [exact V | exact W |].
    unfold save, next in H. destruct (is_asked asked author); [| discriminate].
    injection H as <-. reflexivity.
Qed.

(** Work that was handed in, called off or taken back is not asked for again
    while the programme keeps its hour. *)
Theorem finished_work_is_not_asked_for_again : forall name newer v older,
  Forall (fun w => vr_for w = name) newer ->
  vr_for v = name ->
  vr_written v = false \/ settled (vr_research v) = true ->
  commission name (newer ++ v :: older) = None.
Proof.
  intros name newer v older H V D.
  assert (V2 : own name v = true) by (apply own_means; symmetry; exact V).
  assert (C : closes name v = true).
  { unfold closes. destruct D as [D | D]; rewrite D;
      [simpl; rewrite orb_true_r; reflexivity | apply orb_true_r]. }
  induction H as [| w rest W _ IH]; cbn [app].
  - apply closed_version; assumption.
  - cbv beta in W.
    assert (W2 : own name w = true) by (apply own_means; symmetry; exact W).
    destruct (closes name w) eqn:K; [apply closed_version; assumption |].
    unfold commission. cbn [find]. rewrite K. exact IH.
Qed.

(** When another programme had the hour, the work is a new commission. *)
Theorem another_programme_ends_a_commission : forall name v versions,
  vr_for v <> name ->
  (forall w, In w versions -> vr_number w < vr_number v) ->
  0 < vr_number v ->
  commission name (v :: versions) = Some (vr_number v)
  /\ commission name versions <> Some (vr_number v).
Proof.
  intros name v versions H N P.
  assert (V : own name v = false).
  { destruct (own name v) eqn:O1; [| reflexivity].
    apply own_means in O1. exfalso. apply H. symmetry. exact O1. }
  split.
  - assert (C : closes name v = true)
      by (unfold closes; rewrite V; reflexivity).
    unfold commission. cbn [find]. rewrite C. cbv beta iota.
    rewrite V. reflexivity.
  - unfold commission.
    destruct (find (closes name) versions) as [w |] eqn:F.
    + apply find_some in F. destruct F as [I _]. specialize (N w I).
      destruct (own name w); [discriminate |].
      intros E. injection E as E. lia.
    + intros E. injection E as E. lia.
Qed.

(** Only the editor who was asked can keep the work open. *)
Theorem only_the_editor_keeps_it_open : forall asked author name versions v,
  save asked author name versions (Brings (Some true)) = Saves v ->
  exists editor, asked = Some editor /\ author = Some editor.
Proof.
  intros asked author name versions v H. unfold save in H.
  destruct asked as [editor |]; destruct author as [writer |]; simpl in H;
    try discriminate.
  destruct (String.eqb editor writer) eqn:E; [| discriminate].
  apply String.eqb_eq in E. subst writer. exists editor. split; reflexivity.
Qed.

(** New sources do not end unfinished work without a word. *)
Theorem unfinished_work_needs_a_mark : forall asked author name versions,
  research_now name versions = Working ->
  save asked author name versions (Brings None) = Refuses Needs_a_mark.
Proof.
  intros asked author name versions H. unfold save. rewrite H. reflexivity.
Qed.

(** ---- Songs and passages ---- *)

Theorem a_guest_waits_for_no_song : forall said earlier songs,
  songs_first false said earlier = Some songs -> songs = 0.
Proof.
  intros [n |] earlier songs H; simpl in H;
    [destruct (n =? 0) eqn:E | destruct (earlier =? 0) eqn:E];
    try discriminate; injection H as <-; apply Nat.eqb_eq; exact E.
Qed.

(** A passage is inside its recording and is never all of it. *)
Theorem a_passage_is_a_part : forall start past whole,
  is_a_part start past whole = true ->
  start < past /\ past <= whole /\ past - start < whole.
Proof.
  intros start past whole H. unfold is_a_part in H.
  apply andb_true_iff in H. destruct H as [H L].
  apply andb_true_iff in H. destruct H as [A B].
  apply Nat.ltb_lt in A. apply Nat.leb_le in B.
  apply orb_true_iff in L.
  repeat split; [exact A | exact B |].
  destruct L as [L | L]; apply Nat.ltb_lt in L; lia.
Qed.

(** ---- Asking ---- *)

(** Who was asked is not asked again. *)
Theorem the_same_work_keeps_its_edition : forall unused editions d later e,
  edition_of (dk_commission d) editions = Some e ->
  asked_now unused editions (Some d :: later) = Some (d, e).
Proof.
  intros unused editions d later e H. unfold asked_now. cbv beta iota.
  rewrite H. reflexivity.
Qed.

(** Nobody but the editor of the next programme is asked for something new. *)
Theorem a_later_editor_is_not_asked : forall editions desks d e,
  In (d, e) (asked_before editions desks) ->
  edition_of (dk_commission d) editions = Some e.
Proof.
  intros editions [| next_one later] d e I; simpl in I; [contradiction |].
  apply in_flat_map in I. destruct I as (place & _ & I).
  destruct place as [w |]; simpl in I; [| contradiction].
  destruct (edition_of (dk_commission w) editions) as [f |] eqn:E;
    simpl in I; [| contradiction].
  destruct I as [I | []]. injection I as -> ->. exact E.
Qed.

Lemma remembered_editions : forall unused editions desks c e f,
  edition_of c editions = Some e ->
  In (c, f) (remembered unused editions desks) -> f = e.
Proof.
  intros unused editions desks c e f H I. unfold remembered in I.
  apply in_map_iff in I. destruct I as ([d g] & P & I). simpl in P.
  injection P as P <-.
  assert (K : edition_of (dk_commission d) editions = Some g).
  { destruct (asked_now unused editions desks) as [a |] eqn:A;
      [destruct I as [I | I] |];
      try (apply (a_later_editor_is_not_asked editions desks); exact I).
    subst a. destruct desks as [| [w |] later]; simpl in A; try discriminate.
    destruct (edition_of (dk_commission w) editions) as [h |] eqn:W.
    - injection A as -> ->. exact W.
    - injection A as -> ->. rewrite P, H in W. discriminate. }
  rewrite P, H in K. injection K as K. symmetry. exact K.
Qed.

Lemma edition_found : forall c e editions,
  In (c, e) editions -> exists f, edition_of c editions = Some f
  /\ In (c, f) editions.
Proof.
  intros c e editions I. unfold edition_of.
  destruct (find (fun p => String.eqb c (fst p)) editions) as [[k f] |] eqn:F.
  - apply find_some in F. destruct F as [J K]. simpl in K.
    apply String.eqb_eq in K. subst k. exists f. split; [reflexivity | exact J].
  - exfalso. pose proof (find_none _ _ F _ I) as K. simpl in K.
    rewrite String.eqb_refl in K. discriminate.
Qed.

(** Another programme can come in between and go away again. Whoever was asked
    keeps the same work through all of it. *)
Theorem a_moved_programme_keeps_its_edition : forall unused editions desks d e,
  In (Some d) desks ->
  edition_of (dk_commission d) editions = Some e ->
  edition_of (dk_commission d) (remembered unused editions desks) = Some e.
Proof.
  intros unused editions desks d e I H.
  assert (J : In (dk_commission d, e) (remembered unused editions desks)).
  { unfold remembered. apply in_map_iff. exists (d, e).
    split; [reflexivity |].
    destruct desks as [| first_one later]; [contradiction |].
    destruct I as [I | I].
    - subst first_one.
      rewrite (the_same_work_keeps_its_edition unused editions d later e H).
      left. reflexivity.
    - assert (B : In (d, e) (asked_before editions (first_one :: later))).
      { unfold asked_before. cbv beta iota. apply in_flat_map.
        exists (Some d). split; [exact I |]. cbv beta iota.
        rewrite H. left. reflexivity. }
      destruct (asked_now unused editions (first_one :: later));
        [right; exact B | exact B]. }
  destruct (edition_found _ _ _ J) as (f & F & K). rewrite F.
  rewrite (remembered_editions unused editions desks _ e f H K). reflexivity.
Qed.

(** ---- Who edits the programme and its ordered song list ---- *)

Definition occurrence (current_settings hosted : bool) (start actual : nat) : bool :=
  current_settings && hosted && (start =? actual).

Theorem a_team_needs_the_exact_start :
  forall ok hosted start actual,
    occurrence ok hosted start actual = true <->
    ok = true /\ hosted = true /\ start = actual.
Proof.
  intros. unfold occurrence. rewrite !andb_true_iff, Nat.eqb_eq. tauto.
Qed.

(** Confirmation by the scheduled presenter leaves their team's copy
    intact. A substitute gets the copy of this particular booking. *)
Definition assignment (scheduled : option string) (host : string)
  (booking : option string) : option string :=
  if is_asked scheduled (Some host) then None else booking.

Theorem only_a_substitute_uses_the_booking :
  forall scheduled host booking,
    assignment scheduled host (Some booking) = Some booking <->
    scheduled <> Some host.
Proof.
  intros [name|] host booking; unfold assignment, is_asked.
  - destruct (String.eqb name host) eqn:E.
    + apply String.eqb_eq in E. subst name. intuition discriminate.
    + apply String.eqb_neq in E. intuition congruence.
  - intuition discriminate.
Qed.

Definition editor_line (member wired : bool) : bool :=
  member && wired.

Theorem an_unwired_or_removed_editor_has_no_line :
  forall member wired, editor_line member wired = true <->
    member = true /\ wired = true.
Proof. intros. apply andb_true_iff. Qed.

Definition active_desk (live : bool) (first start : nat) : bool :=
  live && (first =? start).

Theorem only_the_next_desk_is_active :
  forall live first start,
    active_desk live first start = true <-> live = true /\ first = start.
Proof.
  intros. unfold active_desk. rewrite andb_true_iff, Nat.eqb_eq. reflexivity.
Qed.

Inductive access := Ended | Outside_team | May_edit.

Definition open_to_edit (now past : nat) (newsroom : bool)
  (actor : option string) (host : string) : access :=
  if now <? past
  then match actor with
       | None => May_edit
       | Some name =>
           if newsroom || String.eqb name host then May_edit else Outside_team
       end
  else Ended.

Theorem only_the_team_edits_a_show_that_has_not_ended :
  forall now past newsroom actor host,
    open_to_edit now past newsroom actor host = May_edit <->
    now < past /\ (actor = None \/ newsroom = true \/ actor = Some host).
Proof.
  intros now past newsroom actor host. unfold open_to_edit.
  destruct (now <? past) eqn:E.
  - apply Nat.ltb_lt in E. destruct actor as [name|]; [|intuition].
    destruct (newsroom || String.eqb name host) eqn:A.
    + rewrite orb_true_iff, String.eqb_eq in A. intuition congruence.
    + rewrite orb_false_iff, String.eqb_neq in A. intuition congruence.
  - apply Nat.ltb_ge in E. split; [discriminate|intros [H _]; lia].
Qed.

(** Report every unavailable song in the proposed order. Even the last
    failure rules out writing a prefix over the old list. *)
Definition unavailable (known : string -> bool) (songs : list string) : list string :=
  filter (fun id => negb (known id)) songs.

Theorem unavailable_names_exactly_the_missing_songs :
  forall known songs id,
    In id (unavailable known songs) <-> In id songs /\ known id = false.
Proof.
  intros. unfold unavailable. rewrite filter_In, negb_true_iff. reflexivity.
Qed.

Theorem a_list_is_ready_only_as_a_whole :
  forall known songs,
    unavailable known songs = [] <-> forall id, In id songs -> known id = true.
Proof.
  intros known songs. split.
  - intros E id I. destruct (known id) eqn:K; [reflexivity|].
    assert (H : In id (unavailable known songs)).
    { apply unavailable_names_exactly_the_missing_songs. auto. }
    rewrite E in H. contradiction.
  - intros H. destruct (unavailable known songs) as [|id rest] eqn:E; [reflexivity|].
    assert (I : In id (unavailable known songs)) by (rewrite E; left; reflexivity).
    apply unavailable_names_exactly_the_missing_songs in I as [I K].
    rewrite H in K by exact I. discriminate K.
Qed.

(** Follow the station's local broadcast dates even when an hour is
    repeated or skipped. An earlier clock reading cannot revoke a
    completed observation that the day began. *)
Definition planning (live fresh : bool) := live && fresh.

Definition production_day (live fresh editor : bool) :=
  planning live fresh && editor.

Theorem a_day_requires_a_live_editor :
  forall live fresh editor, production_day live fresh editor = true <->
    live = true /\ fresh = true /\ editor = true.
Proof. intros [] [] []; cbn; intuition discriminate. Qed.

Definition still_ahead (begun first : nat) (heartbeat observed : bool) :=
  (begun <? first) && negb heartbeat && negb observed.

Theorem an_observed_day_cannot_be_reopened :
  forall begun first heartbeat observed,
    still_ahead begun first heartbeat observed = true <->
    begun < first /\ heartbeat = false /\ observed = false.
Proof.
  intros begun first heartbeat observed. unfold still_ahead.
  destruct (begun <? first) eqn:C.
  - apply Nat.ltb_lt in C. destruct heartbeat, observed; cbn; intuition discriminate.
  - apply Nat.ltb_ge in C. split; [discriminate|intros [H _]; lia].
Qed.

Definition in_day (first past start finish : nat) :=
  (first <=? start) && (start <? finish) && (finish <=? past).

Theorem a_plan_contains_only_real_occurrences :
  forall first past start finish, in_day first past start finish = true <->
    first <= start /\ start < finish /\ finish <= past.
Proof.
  intros first past start finish. unfold in_day. split.
  - intros H. apply andb_true_iff in H as [H C]. apply andb_true_iff in H as [A B].
    apply Nat.leb_le in A. apply Nat.ltb_lt in B. apply Nat.leb_le in C. auto.
  - intros [A [B C]]. apply andb_true_iff. split.
    + apply andb_true_iff. split; [apply Nat.leb_le | apply Nat.ltb_lt]; assumption.
    + apply Nat.leb_le. exact C.
Qed.

Theorem a_missing_hour_cannot_move_a_programme_into_tomorrow :
  forall first past start, in_day first past start start = false.
Proof. intros. unfold in_day. rewrite Nat.ltb_irrefl, andb_false_r. reflexivity. Qed.

(** Consulting tomorrow's plan does not depend on receiving a notice.
    A disabled desk has no work in the personal summary. The operator
    and the assigned editor can still read a plan without a cable. *)
Inductive consultation := Private_plan | No_plan | Read_plan.

Definition consult (operator assigned member current_settings enabled : bool)
    : consultation :=
  if operator || (assigned && member) then
    if current_settings && enabled && member then Read_plan else No_plan
  else Private_plan.

Theorem a_plan_is_private_to_its_editor :
  forall assigned member current_settings enabled,
    consult false assigned member current_settings enabled = Read_plan ->
    assigned = true /\ member = true.
Proof.
  intros a m c e H. unfold consult in H. cbn in H.
  destruct (a && m) eqn:A; [apply andb_true_iff in A; exact A | discriminate].
Qed.

Theorem an_unreadable_roster_cannot_release_a_plan :
  forall operator assigned member enabled,
    consult operator assigned member false enabled <> Read_plan.
Proof.
  intros. unfold consult. destruct (operator || (assigned && member)); discriminate.
Qed.

Theorem the_operator_can_read_the_current_plan :
  forall assigned, consult true assigned true true true = Read_plan.
Proof. reflexivity. Qed.

(** Show incomplete work from the current editions. A receipt stops
    a duplicate notice, not the work. No receipt is an input here. *)
Definition remind (eligible : bool) (missing : nat) : bool :=
  eligible && (0 <? missing).

Theorem no_reminder_without_missing_work :
  forall eligible missing, remind eligible missing = true <->
    eligible = true /\ 0 < missing.
Proof. intros. unfold remind. rewrite andb_true_iff, Nat.ltb_lt. tauto. Qed.

Inductive research_status := Unassigned | Assigned | In_progress.

Definition progress (active asked : bool) (evidence : research)
    : research_status :=
  if active && asked then
    match evidence with
    | Nothing_yet => Assigned
    | Working => In_progress
    | Ready | Called_off => Unassigned
    end
  else Unassigned.

Theorem no_research_from_an_earlier_assignment :
  forall active evidence, progress active false evidence = Unassigned.
Proof. intros active evidence. destruct active; reflexivity. Qed.

Theorem working_means_a_current_research_note :
  forall active asked evidence, progress active asked evidence = In_progress <->
    active = true /\ asked = true /\ evidence = Working.
Proof. destruct active, asked, evidence; cbn; intuition discriminate. Qed.

Theorem a_commission_ends_with_its_research :
  forall evidence, progress true true evidence = Unassigned <->
    settled evidence = true.
Proof. destruct evidence; cbn; intuition discriminate. Qed.

Theorem no_plan_after_removal :
  forall operator assigned current_settings enabled,
    consult operator assigned false current_settings enabled <> Read_plan.
Proof.
  intros. unfold consult. destruct (operator || (assigned && false));
    rewrite ?andb_false_r; discriminate.
Qed.

(** Reading a show's working copy is not a grant to edit it. A
    presenter covering a different channel cannot use a guest seat
    here to see the notes. A newsroom role is independent of a seat. *)
Definition may_read_brief (operator newsroom host guest busy : bool) :=
  operator || newsroom || host || (guest && negb busy).

Theorem a_guest_reads_only_when_available :
  forall guest busy, may_read_brief false false false guest busy = true <->
    guest = true /\ busy = false.
Proof. intros [] []; cbn; intuition discriminate. Qed.

Theorem a_brief_stays_with_the_team :
  forall operator newsroom host guest busy,
    may_read_brief operator newsroom host guest busy = true <->
    operator = true \/ newsroom = true \/ host = true \/ (guest = true /\ busy = false).
Proof.
  intros operator newsroom host guest busy. unfold may_read_brief.
  rewrite !orb_true_iff, andb_true_iff, negb_true_iff. tauto.
Qed.

Theorem the_host_keeps_their_brief_even_if_listed_as_a_guest :
  forall operator newsroom guest busy,
    may_read_brief operator newsroom true guest busy = true.
Proof. intros. unfold may_read_brief. rewrite orb_true_r. reflexivity. Qed.

Definition include_guest (excluded busy repeated : bool) :=
  negb (excluded || busy || repeated).

Theorem the_panel_has_only_free_distinct_guests :
  forall excluded busy repeated, include_guest excluded busy repeated = true <->
    excluded = false /\ busy = false /\ repeated = false.
Proof. intros [] [] []; cbn; intuition discriminate. Qed.
