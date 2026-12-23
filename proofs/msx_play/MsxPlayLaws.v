(** What the shared MSX machine does with keys and with the disk in its drive.

    A caller presses several keys in one call. Half of them would be a move that
    nobody made. A key that stays down goes on moving after the call.

    A game writes on the disk that is in the drive. When a caller puts in
    another disk, what the game wrote must be there when the first disk comes
    back, and the game as it was must be there for whoever wants it back. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** ---- Keys ---- *)

Inductive deed (key : Type) :=
  | Press (which : key)
  | Release (which : key)
  | Run (frames : nat).
Arguments Press {key}. Arguments Release {key}. Arguments Run {key}.

Inductive refusal (key : Type) :=
  | No_keys
  | Hold_out_of_range
  | Frames_out_of_range
  | Held_longer_than_the_call
  | No_such_key (which : key).
Arguments No_keys {key}. Arguments Hold_out_of_range {key}. Arguments Frames_out_of_range {key}.
Arguments Held_longer_than_the_call {key}. Arguments No_such_key {key}.

Inductive pressing (key : Type) :=
  | Do_all (deeds : list (deed key))
  | Refused (why : refusal key).
Arguments Do_all {key}. Arguments Refused {key}.

Section Keys.
Context {key : Type}.

Fixpoint tap_each (hold frames : nat) (keys : list key) : list (deed key) :=
  match keys with
  | [] => []
  | one :: rest => Press one :: Run hold :: Release one :: Run (frames - hold) :: tap_each hold frames rest
  end.

Definition hold_together (hold frames : nat) (keys : list key) : list (deed key) :=
  map Press keys ++ Run hold :: map Release keys ++ [Run (frames - hold)].

Definition in_range (most frames : nat) : bool := (1 <=? frames) && (frames <=? most).

(** [has_a_place]: the machine's keyboard or joystick has this key. [in_turn]:
    one key after the other, each with its own frames. *)
Definition press (most : nat) (in_turn : bool) (hold frames : nat) (has_a_place : key -> bool) (keys : list key)
  : pressing key :=
  match keys with
  | [] => Refused No_keys
  | _ :: _ =>
    if in_range most hold then
      if in_range most frames then
        if hold <=? frames then
          match find (fun one => negb (has_a_place one)) keys with
          | Some one => Refused (No_such_key one)
          | None => Do_all (if in_turn then tap_each hold frames keys else hold_together hold frames keys)
          end
        else Refused Held_longer_than_the_call
      else Refused Frames_out_of_range
    else Refused Hold_out_of_range
  end.

(** The keys that go down, in their order. *)
Fixpoint pressed (deeds : list (deed key)) : list key :=
  match deeds with
  | [] => []
  | Press one :: rest => one :: pressed rest
  | (Release _ | Run _) :: rest => pressed rest
  end.

Fixpoint released (deeds : list (deed key)) : list key :=
  match deeds with
  | [] => []
  | Release one :: rest => one :: released rest
  | (Press _ | Run _) :: rest => released rest
  end.

Fixpoint frames_run (deeds : list (deed key)) : nat :=
  match deeds with
  | [] => 0
  | Run frames :: rest => frames + frames_run rest
  | (Press _ | Release _) :: rest => frames_run rest
  end.

Lemma pressed_app : forall a b, pressed (a ++ b) = pressed a ++ pressed b.
Proof. intros a b. induction a as [|[one|one|n] a IH]; cbn [app pressed]; rewrite ?IH; reflexivity. Qed.

Lemma released_app : forall a b, released (a ++ b) = released a ++ released b.
Proof. intros a b. induction a as [|[one|one|n] a IH]; cbn [app released]; rewrite ?IH; reflexivity. Qed.

Lemma frames_app : forall a b, frames_run (a ++ b) = frames_run a + frames_run b.
Proof. intros a b. induction a as [|[one|one|n] a IH]; cbn [app frames_run]; rewrite ?IH; lia. Qed.

Lemma presses_only : forall keys, pressed (map Press keys) = keys /\ released (map Press keys) = [] /\ frames_run (map Press keys) = 0.
Proof.
  intros keys. induction keys as [|one rest (A & B & C)]; [repeat split; reflexivity|].
  cbn [map pressed released frames_run]. rewrite A, B, C. repeat split; reflexivity.
Qed.

Lemma releases_only :
  forall keys, pressed (map Release keys) = [] /\ released (map Release keys) = keys /\ frames_run (map Release keys) = 0.
Proof.
  intros keys. induction keys as [|one rest (A & B & C)]; [repeat split; reflexivity|].
  cbn [map pressed released frames_run]. rewrite A, B, C. repeat split; reflexivity.
Qed.

Lemma together :
  forall hold frames keys, hold <= frames ->
    pressed (hold_together hold frames keys) = keys /\ released (hold_together hold frames keys) = keys
    /\ frames_run (hold_together hold frames keys) = frames.
Proof.
  intros hold frames keys L. unfold hold_together. destruct (presses_only keys) as (A & B & C).
  destruct (releases_only keys) as (D & E & F).
  rewrite !pressed_app, !released_app, !frames_app. cbn [pressed released frames_run].
  rewrite !pressed_app, !released_app, !frames_app. cbn [pressed released frames_run].
  rewrite A, B, C, D, E, F. cbn [app]. rewrite !app_nil_r. split; [reflexivity|]. split; [reflexivity | lia].
Qed.

Lemma each :
  forall hold frames keys, hold <= frames ->
    pressed (tap_each hold frames keys) = keys /\ released (tap_each hold frames keys) = keys
    /\ frames_run (tap_each hold frames keys) = length keys * frames.
Proof.
  intros hold frames keys L. induction keys as [|one rest (A & B & C)]; [repeat split; reflexivity|].
  cbn [tap_each pressed released frames_run length]. rewrite A, B, C.
  split; [reflexivity|]. split; [reflexivity | lia].
Qed.

Lemma what_is_done :
  forall most in_turn hold frames has_a_place keys deeds,
    press most in_turn hold frames has_a_place keys = Do_all deeds ->
    keys <> [] /\ 1 <= hold <= frames /\ frames <= most /\ (forall one, In one keys -> has_a_place one = true)
    /\ deeds = (if in_turn then tap_each hold frames keys else hold_together hold frames keys).
Proof.
  intros most in_turn hold frames has_a_place keys deeds H. unfold press in H.
  destruct keys as [|first rest] eqn:K; [discriminate H|]. rewrite <- K in *.
  destruct (in_range most hold) eqn:R1; [|discriminate H]. destruct (in_range most frames) eqn:R2; [|discriminate H].
  destruct (hold <=? frames) eqn:R3; [|discriminate H].
  destruct (find (fun one => negb (has_a_place one)) keys) as [one|] eqn:F; [discriminate H|]. injection H as <-.
  unfold in_range in R1, R2. apply andb_true_iff in R1, R2. destruct R1 as (R1 & _). destruct R2 as (_ & R2).
  apply Nat.leb_le in R1, R2, R3. split; [rewrite K; discriminate|]. split; [lia|]. split; [exact R2|].
  split; [|reflexivity]. intros one I. pose proof (find_none _ _ F one I) as Z. cbv beta in Z.
  destruct (has_a_place one); [reflexivity | discriminate Z].
Qed.

(** Either every key of the call goes down, in the order it was given, or none
    does and the machine does not move. *)
Theorem all_the_keys_go_in_or_none :
  forall most in_turn hold frames has_a_place keys,
    match press most in_turn hold frames has_a_place keys with
    | Do_all deeds => pressed deeds = keys /\ forall one, In one keys -> has_a_place one = true
    | Refused _ => True
    end
    /\ ((exists one, In one keys /\ has_a_place one = false) ->
        exists why, press most in_turn hold frames has_a_place keys = Refused why).
Proof.
  intros most in_turn hold frames has_a_place keys.
  destruct (press most in_turn hold frames has_a_place keys) as [deeds | why] eqn:P.
  - destruct (what_is_done _ _ _ _ _ _ _ P) as (_ & L & _ & Places & E). split.
    + split; [|exact Places]. subst deeds. destruct in_turn; [apply each | apply together]; lia.
    + intros (one & I & N). rewrite (Places one I) in N. discriminate N.
  - split; [exact I|]. intros _. exists why. reflexivity.
Qed.

(** The keys that are down after these deeds, when [down] were down before. *)
Variable same : key -> key -> bool.

Fixpoint down_after (down : list key) (deeds : list (deed key)) : list key :=
  match deeds with
  | [] => down
  | Press one :: rest => down_after (one :: down) rest
  | Release one :: rest => down_after (filter (fun other => negb (same one other)) down) rest
  | Run _ :: rest => down_after down rest
  end.

Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.

Lemma down_app : forall a b down, down_after down (a ++ b) = down_after (down_after down a) b.
Proof. intros a. induction a as [|[one|one|n] a IH]; intros b down; cbn [app down_after]; [reflexivity|apply IH..]. Qed.

Lemma down_together : forall keys down, down_after down (map Press keys) = rev keys ++ down.
Proof.
  intros keys. induction keys as [|one rest IH]; intros down; [reflexivity|]. cbn [map down_after rev].
  rewrite IH, <- app_assoc. reflexivity.
Qed.

Lemma up_again :
  forall keys down other, In other (down_after down (map Release keys)) -> In other down /\ ~ In other keys.
Proof.
  intros keys. induction keys as [|one rest IH]; intros down other I; [split; [exact I | intros []]|].
  cbn [map down_after] in I. destruct (IH _ _ I) as (J & N). apply filter_In in J. destruct J as (J & D).
  split; [exact J|]. intros [E | K]; [|exact (N K)]. subst other.
  assert (T : same one one = true) by (apply same_is_equal; reflexivity). rewrite T in D. discriminate D.
Qed.

Lemma alone_goes_up : forall one, filter (fun other => negb (same one other)) [one] = [].
Proof.
  intros one. cbn [filter]. assert (T : same one one = true) by (apply same_is_equal; reflexivity).
  rewrite T. reflexivity.
Qed.

(** After the call no key is down. *)
Theorem no_key_stays_down :
  forall most in_turn hold frames has_a_place keys deeds,
    press most in_turn hold frames has_a_place keys = Do_all deeds -> down_after [] deeds = [].
Proof.
  intros most in_turn hold frames has_a_place keys deeds P. destruct (what_is_done _ _ _ _ _ _ _ P) as (_ & _ & _ & _ & ->).
  clear P. destruct in_turn.
  - induction keys as [|one rest IH]; [reflexivity|]. cbn [tap_each down_after]. rewrite alone_goes_up. exact IH.
  - unfold hold_together. rewrite down_app, down_together, app_nil_r. cbn [down_after]. rewrite down_app.
    cbn [down_after]. destruct (down_after (rev keys) (map Release keys)) as [|other more] eqn:D; [reflexivity|].
    exfalso. assert (I : In other (down_after (rev keys) (map Release keys))) by (rewrite D; left; reflexivity).
    apply up_again in I. destruct I as (I & N). apply N. apply in_rev. exact I.
Qed.

(** Keys given in turn are never down together, so "down, then return" is a
    choice in a menu. Keys given together are all down while the machine runs. *)
Theorem in_turn_is_one_by_one_and_together_is_together :
  forall most in_turn hold frames has_a_place keys deeds,
    press most in_turn hold frames has_a_place keys = Do_all deeds ->
    if in_turn then forall before after, deeds = before ++ after -> length (down_after [] before) <= 1
    else exists before after, deeds = before ++ Run hold :: after /\ forall one, In one keys -> In one (down_after [] before).
Proof.
  intros most in_turn hold frames has_a_place keys deeds P. destruct (what_is_done _ _ _ _ _ _ _ P) as (_ & _ & _ & _ & ->).
  clear P. destruct in_turn.
  - induction keys as [|one rest IH]; intros before after E.
    + cbn [tap_each] in E. symmetry in E. apply app_eq_nil in E. destruct E as (-> & _). cbn. lia.
    + cbn [tap_each] in E. destruct before as [|d1 before]; [cbn; lia|]. cbn [app] in E. injection E as <- E.
      destruct before as [|d2 before]; [cbn; lia|]. cbn [app] in E. injection E as <- E.
      destruct before as [|d3 before]; [cbn; lia|]. cbn [app] in E. injection E as <- E.
      cbn [down_after]. rewrite alone_goes_up.
      destruct before as [|d4 before]; [cbn; lia|]. cbn [app] in E. injection E as <- E. cbn [down_after].
      exact (IH before after E).
  - exists (map Press keys), (map Release keys ++ [Run (frames - hold)]). split; [reflexivity|].
    intros one I. rewrite down_together, app_nil_r. apply in_rev in I. exact I.
Qed.

(** The machine moves by the frames that were asked for: once for keys pressed
    together, and once for each key pressed in turn. *)
Theorem the_machine_moves_by_what_was_asked :
  forall most in_turn hold frames has_a_place keys deeds,
    press most in_turn hold frames has_a_place keys = Do_all deeds ->
    frames_run deeds = (if in_turn then length keys * frames else frames) /\ frames <= most.
Proof.
  intros most in_turn hold frames has_a_place keys deeds P. destruct (what_is_done _ _ _ _ _ _ _ P) as (_ & L & U & _ & ->).
  split; [|exact U]. destruct in_turn; [apply each | apply together]; lia.
Qed.

End Keys.

(** ---- The disk in the drive ---- *)

(** [shelf]: the disks that were in the drive before, as they were left. *)
Record disks (id image : Type) := { inside : id; written : image; shelf : list (id * image) }.
Arguments inside {id image}. Arguments written {id image}. Arguments shelf {id image}.

(** One after the other. The first that fails is the last. [copy]: the machine
    that has the other disk in its drive. *)
Inductive step (machine id image : Type) :=
  | Back_up
  | Go_on_with (copy : machine) (now : disks id image).
Arguments Back_up {machine id image}. Arguments Go_on_with {machine id image}.

Section Drive.
Context {machine id image : Type}.
Variable same : id -> id -> bool.

Fixpoint kept (which : id) (on : list (id * image)) : option image :=
  match on with
  | [] => None
  | (one, its) :: rest => if same one which then Some its else kept which rest
  end.

Definition without (which : id) (on : list (id * image)) : list (id * image) :=
  filter (fun one => negb (same (fst one) which)) on.

Definition put_in (which : id) (from_file : image) (now : disks id image) : disks id image :=
  let all := (inside now, written now) :: without (inside now) (shelf now) in
  {| inside := which;
     written := match kept which all with Some left_as => left_as | None => from_file end;
     shelf := without which all |}.

(** The disk to try on a copy of the machine, and what is done when the copy
    takes it. No disk in the drive: the game does not run from one, and there is
    nothing to change. *)
Definition change (which : id) (from_file : image) (now : option (disks id image))
  : option (image * (machine -> list (step machine id image))) :=
  match now with
  | None => None
  | Some now =>
    let next := put_in which from_file now in
    Some (written next, fun copy => [Back_up; Go_on_with copy next])
  end.

Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.

(** What is on a disk: in the drive, or on the shelf. *)
Definition on_disk (which : id) (now : disks id image) : option image :=
  if same (inside now) which then Some (written now) else kept which (shelf now).

Lemma kept_without :
  forall which other on, kept which (without other on) = if same other which then None else kept which on.
Proof.
  intros which other on. induction on as [|(one, its) rest IH]; cbn [without filter kept fst].
  - destruct (same other which); reflexivity.
  - destruct (same one other) eqn:E; cbn [negb].
    + apply same_is_equal in E. subst other. fold (without one rest). rewrite IH.
      destruct (same one which); reflexivity.
    + cbn [kept]. fold (without other rest). rewrite IH. destruct (same one which) eqn:F; [|reflexivity].
      apply same_is_equal in F. subst which. destruct (same other one) eqn:G; [|reflexivity].
      apply same_is_equal in G. subst other. rewrite (proj2 (same_is_equal one one) eq_refl) in E. discriminate E.
Qed.

(** What a game wrote on a disk is there when that disk comes back, however
    many others were in the drive in between. Only a disk that was never in the
    drive is read from its file. *)
Theorem changing_disks_loses_nothing_that_was_written :
  forall which from_file now any,
    on_disk any (put_in which from_file now)
    = match on_disk any now with
      | Some as_left => Some as_left
      | None => if same which any then Some from_file else None
      end.
Proof.
  intros which from_file now any.
  assert (All : forall one, kept one ((inside now, written now) :: without (inside now) (shelf now)) = on_disk one now).
  { intros one. unfold on_disk. cbn [kept]. rewrite kept_without. destruct (same (inside now) one); reflexivity. }
  unfold on_disk at 1. unfold put_in. cbn [inside written shelf]. rewrite kept_without, !All.
  destruct (same which any) eqn:E.
  - apply same_is_equal in E. subst any. destruct (on_disk which now); reflexivity.
  - destruct (on_disk any now); reflexivity.
Qed.

(** The game that runs, and the backup, while the steps are done one after the
    other. [works] says which of them do. *)
Fixpoint done_in_turn (works : step machine id image -> bool) (steps : list (step machine id image))
    (running : machine * disks id image) (backup : option (machine * disks id image))
  : (machine * disks id image) * option (machine * disks id image) :=
  match steps with
  | [] => (running, backup)
  | one :: rest =>
    if works one then
      match one with
      | Back_up => done_in_turn works rest running (Some running)
      | Go_on_with copy now => done_in_turn works rest (copy, now) backup
      end
    else (running, backup)
  end.

(** Either the game goes on as it was, or the disk that was tried is in the
    drive and the game from before the change is in the backup. *)
Theorem a_disk_change_leaves_a_way_back :
  forall which from_file now tried and_then,
    change which from_file (Some now) = Some (tried, and_then) ->
    tried = written (put_in which from_file now)
    /\ forall game copy works backup,
         fst (done_in_turn works (and_then copy) (game, now) backup) = (game, now)
         \/ (fst (done_in_turn works (and_then copy) (game, now) backup) = (copy, put_in which from_file now)
             /\ snd (done_in_turn works (and_then copy) (game, now) backup) = Some (game, now)).
Proof.
  intros which from_file now tried and_then H. unfold change in H. injection H as <- <-. split; [reflexivity|].
  intros game copy works backup. cbn [done_in_turn].
  destruct (works Back_up); [|left; reflexivity].
  match goal with |- context [works (Go_on_with ?c ?n)] => destruct (works (Go_on_with c n)) end; [|left; reflexivity].
  right. split; reflexivity.
Qed.

End Drive.

(** ---- What the board hears ---- *)

Section Announcement.
Context {medium : Type}.
Variable same : medium -> medium -> bool.

(** A post reaches everybody. *)
Definition announced (before after : option medium) : option medium :=
  match after with
  | None => None
  | Some now =>
    match before with
    | Some was => if same was now then None else Some now
    | None => Some now
    end
  end.

Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.

(** The board hears of a game that was not in the machine. It hears nothing when
    the same one is loaded again. *)
Theorem the_board_hears_of_a_new_game_only :
  forall before after now, announced before after = Some now <-> after = Some now /\ before <> Some now.
Proof.
  intros before after now. unfold announced. destruct after as [new|]; [|split; [discriminate | intros (E & _); discriminate E]].
  destruct before as [was|].
  - destruct (same was new) eqn:S.
    + apply same_is_equal in S. subst new. split; [discriminate|]. intros (E & N). exfalso. exact (N E).
    + split.
      * intros E. injection E as <-. split; [reflexivity|]. intros E. injection E as ->.
        rewrite (proj2 (same_is_equal new new) eq_refl) in S. discriminate S.
      * intros (E & _). exact E.
  - split; [intros E; split; [exact E | discriminate] | intros (E & _); exact E].
Qed.

End Announcement.
