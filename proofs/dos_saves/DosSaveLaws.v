(** What the shared DOS machine may write over, and what a restart brings back.

    After every call that runs the guest the machine writes its state to one
    file, the autosave. A new game keeps the autosave it finds in a second file,
    the previous autosave, before it writes its own. A mark beside the two says
    that the autosave belongs to the game that is running, and only a marked
    autosave is brought back after a restart.

    The caller reads the files and carries out what a plan asks.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 11. *)

From Stdlib Require Import Bool List String.
Import ListNotations.

(** ---- The slots ---- *)

Inductive slot (name : Type) :=
  | Named (chosen : name)  (** A name that a caller chose. *)
  | Current_autosave
  | Previous_autosave.
Arguments Named {name} chosen.
Arguments Current_autosave {name}.
Arguments Previous_autosave {name}.

(** The name that a caller may save over or delete. The machine's own two files
    are not among them. *)
Definition callers_own {name} (s : slot name) : option name :=
  match s with
  | Named chosen => Some chosen
  | Current_autosave => None
  | Previous_autosave => None
  end.

(** ---- What a new game would discard ---- *)

Inductive consent :=
  | Keep_previous_autosave
  | Discard_previous_autosave.

(** [previous] is what a new game would discard, and [current] is what moves
    into its place. *)
Record discard (held : Type) := { previous : held; current : held }.
Arguments previous {held} _.
Arguments current {held} _.

(** The first autosave of a new game copies the autosave over the previous one.
    So the previous one is lost exactly when both are there. *)
Definition would_lose {held} (agreed : consent)
    (previous_now current_now : unit -> option held) : option (discard held) :=
  match agreed with
  | Discard_previous_autosave => None
  | Keep_previous_autosave =>
      match previous_now tt with
      | None => None
      | Some p =>
          match current_now tt with
          | None => None
          | Some c => Some {| previous := p; current := c |}
          end
      end
  end.

(** Either autosave goes on with its own game and discards nobody else's. A
    named slot that is not there is not asked about. *)
Definition restore_would_lose {name held} (s : slot name) (there : unit -> bool)
    (agreed : consent) (previous_now current_now : unit -> option held)
    : option (discard held) :=
  match s with
  | Named _ => if there tt then would_lose agreed previous_now current_now else None
  | Current_autosave => None
  | Previous_autosave => None
  end.

(** A restore is prepared while the machine may still run. Before it takes the
    machine's place the files are looked at again. *)
Inductive objection (held : Type) :=
  | Slot_saved_again
  | Previous_replaced
  | Would_discard (what : discard held).
Arguments Slot_saved_again {held}.
Arguments Previous_replaced {held}.
Arguments Would_discard {held} what.

Definition restore_objection {name held} (s : slot name)
    (slot_as_read previous_as_agreed : bool) (agreed : consent)
    (previous_now current_now : unit -> option held) : option (objection held) :=
  if slot_as_read then
    if previous_as_agreed then
      match restore_would_lose s (fun _ => true) agreed previous_now current_now with
      | Some what => Some (Would_discard what)
      | None => None
      end
    else Some Previous_replaced
  else Some Slot_saved_again.

(** ---- What the machine asks of the disk ---- *)

(** What the running game knows about the files. [kept]: the autosave there may
    be written over. [marked]: this game has set the mark since it was last
    taken away. *)
Record notes := { kept : bool; marked : bool }.

(** A game that goes on from the autosave writes over its own last save. Every
    other game finds another game's. *)
Definition first_notes {name} (from : option (slot name)) : notes :=
  {| kept := match from with
             | Some Current_autosave => true
             | Some Previous_autosave => false
             | Some (Named _) => false
             | None => false
             end;
     marked := false |}.

Inductive deed :=
  | Keep_autosave  (** Copy the autosave, if there is one, over the previous one. *)
  | Write_autosave
  | Set_mark
  | Drop_mark.

(** [Try]'s notes hold from before its deed, whatever becomes of the deed. *)
Inductive plan (answer : Type) :=
  | Say (n : notes) (a : answer)
  | Try (n : notes) (d : deed) (well : plan answer) (badly : string -> plan answer).
Arguments Say {answer} n a.
Arguments Try {answer} n d well badly.

Definition unmarked (n : notes) : notes := {| kept := kept n; marked := false |}.

Definition drop_mark {answer} (n : notes) (say : option string -> answer) : plan answer :=
  Try (unmarked n) Drop_mark
    (Say (unmarked n) (say None))
    (fun why => Say (unmarked n) (say (Some why))).

(** Before a load or an eject, and after a run that ended without an autosave.
    The answer is why the mark is still there. A load or an eject is then
    refused: a restart would bring the replaced game back. *)
Definition leave (n : notes) : plan (option string) := drop_mark n (fun why => why).

(** Before a restore. The autosave's own game keeps the mark as it is. *)
Definition before_restore {name} (n : notes) (s : slot name) : plan (option string) :=
  match s with
  | Current_autosave => Say n None
  | Previous_autosave => leave n
  | Named _ => leave n
  end.

(** What became of the autosave after a run. [still_marked] is why the mark
    could not be taken away. *)
Inductive autosave :=
  | Saved
  | Exited  (** The program has ended. The autosave is from before that. *)
  | Exited_still_marked (why : string)
  | Not_kept (why : string) (still_marked : option string)
  | Not_written (why : string) (still_marked : option string)
  | Saved_not_marked (why : string).

Definition write_autosave (n : notes) : plan autosave :=
  Try n Write_autosave
    (if marked n then Say n Saved
     else Try n Set_mark
            (Say {| kept := kept n; marked := true |} Saved)
            (fun why => Say n (Saved_not_marked why)))
    (fun why => drop_mark n (Not_written why)).

(** After a run that ended with an answer. *)
Definition after_run (n : notes) (exited : bool) : plan autosave :=
  if exited then
    drop_mark n (fun still =>
      match still with
      | None => Exited
      | Some why => Exited_still_marked why
      end)
  else if kept n then write_autosave n
  else
    Try n Keep_autosave
      (write_autosave {| kept := true; marked := marked n |})
      (fun why => drop_mark n (Not_kept why)).

(** ---- When the worker starts ---- *)

Inductive start :=
  | Already_running
  | Nothing_to_resume
  | Resume_autosave.

Definition at_start (running : bool) (mark_there autosave_there : unit -> bool) : start :=
  if running then Already_running
  else if mark_there tt then
    if autosave_there tt then Resume_autosave else Nothing_to_resume
  else Nothing_to_resume.

(** ---- The machine over any history of calls ---- *)

(** What the disk makes of a deed. A deed that fails may still have landed. The
    server can go down at any deed, before or after it lands. *)
Inductive fate :=
  | Works
  | Fails (why : string) (landed : bool)
  | Goes_down (landed : bool).

Section History.

(** What one written file holds. *)
Context {save name : Type}.

Record game := {
  now_at : save;  (** What a save would write now. *)
  own : option save;  (** Its last save among the two files, once it has one. *)
  agreed : option save;  (** The previous autosave its caller agreed to discard. *)
  has : notes }.

Record world := {
  autosave_file : option save;
  previous_file : option save;
  mark : bool;
  playing : option game;
  last_played : option save }.
  (** With no game running: the last save of the game that ran when the server
      went down, unless somebody ejected or replaced it. *)

Definition noted (n : notes) (w : world) : world :=
  match playing w with
  | None => w
  | Some g =>
      {| autosave_file := autosave_file w; previous_file := previous_file w; mark := mark w;
         playing := Some {| now_at := now_at g; own := own g; agreed := agreed g; has := n |};
         last_played := last_played w |}
  end.

Definition moved (now : save) (w : world) : world :=
  match playing w with
  | None => w
  | Some g =>
      {| autosave_file := autosave_file w; previous_file := previous_file w; mark := mark w;
         playing := Some {| now_at := now; own := own g; agreed := agreed g; has := has g |};
         last_played := last_played w |}
  end.

Definition landed (d : deed) (w : world) : world :=
  match d with
  | Keep_autosave =>
      match autosave_file w with
      | None => w
      | Some x =>
          {| autosave_file := Some x; previous_file := Some x; mark := mark w;
             playing := playing w; last_played := last_played w |}
      end
  | Write_autosave =>
      match playing w with
      | None => w
      | Some g =>
          {| autosave_file := Some (now_at g); previous_file := previous_file w; mark := mark w;
             playing := Some {| now_at := now_at g; own := Some (now_at g); agreed := agreed g;
                                has := has g |};
             last_played := last_played w |}
      end
  | Set_mark =>
      {| autosave_file := autosave_file w; previous_file := previous_file w; mark := true;
         playing := playing w; last_played := last_played w |}
  | Drop_mark =>
      {| autosave_file := autosave_file w; previous_file := previous_file w; mark := false;
         playing := playing w; last_played := last_played w |}
  end.

(** No answer: the server went down, or the deed raised. *)
Fixpoint follow {answer} (p : plan answer) (fates : list fate) (w : world) {struct p}
    : option answer * world :=
  match p with
  | Say n a => (Some a, noted n w)
  | Try n d well badly =>
      match fates with
      | [] => (None, w)
      | Works :: rest => follow well rest (landed d (noted n w))
      | Fails why true :: rest => follow (badly why) rest (landed d (noted n w))
      | Fails why false :: rest => follow (badly why) rest (noted n w)
      | Goes_down true :: _ => (None, landed d (noted n w))
      | Goes_down false :: _ => (None, noted n w)
      end
  end.

Inductive call :=
  | Load (c : consent) (fresh : save) (fates : list fate) (fits : bool)
  | Restore (s : slot name) (named : option save) (c : consent) (fates : list fate) (fits : bool)
      (** [named] is what a named slot holds. *)
  | Run (now : save) (exited : bool) (fates : list fate)
  | Fault (now : save) (fates : list fate)  (** A run that ended without an answer. *)
  | Eject (fates : list fate)
  | Server_stops
  | Server_starts (fits : bool).
      (** [fits] is false when a machine could not be put in place after all. *)

Definition put (w : world) (now : save) (last : option save) (may_go : option save) (n : notes)
    : world :=
  {| autosave_file := autosave_file w; previous_file := previous_file w; mark := mark w;
     playing := Some {| now_at := now; own := last; agreed := may_go; has := n |};
     last_played := None |}.

Definition notes_now (w : world) : notes :=
  match playing w with
  | Some g => has g
  | None => first_notes (@None (slot name))
  end.

Definition may_discard (c : consent) (w : world) : option save :=
  match c with
  | Discard_previous_autosave => previous_file w
  | Keep_previous_autosave => None
  end.

Definition replaced (gone : option (option string) * world) (fits : bool) (next : world -> world)
    : world :=
  match gone with
  | (Some None, w) => if fits then next w else w
  | (Some (Some _), w) => w
  | (None, w) => w
  end.

Definition nobody (last : option save) (w : world) : world :=
  {| autosave_file := autosave_file w; previous_file := previous_file w; mark := mark w;
     playing := None; last_played := last |}.

(** The last save of the game that runs, or that ran when the server went down. *)
Definition last_save (w : world) : option save :=
  match playing w with
  | Some g => own g
  | None => last_played w
  end.

Definition is_there (file : option save) : bool :=
  match file with
  | Some _ => true
  | None => false
  end.

Definition is_running (w : world) : bool :=
  match playing w with
  | Some _ => true
  | None => false
  end.

Definition after (w : world) (c : call) : world :=
  match c with
  | Load c fresh fates fits =>
      match would_lose c (fun _ => previous_file w) (fun _ => autosave_file w) with
      | Some _ => w
      | None =>
          replaced (follow (leave (notes_now w)) fates w) fits
            (fun w' => put w' fresh None (may_discard c w) (first_notes (@None (slot name))))
      end
  | Restore s named c fates fits =>
      match restore_objection s true true c (fun _ => previous_file w) (fun _ => autosave_file w) with
      | Some _ => w
      | None =>
          match
            match s with
            | Named _ => named
            | Current_autosave => autosave_file w
            | Previous_autosave => previous_file w
            end
          with
          | None => w
          | Some x =>
              replaced (follow (before_restore (notes_now w) s) fates w) fits
                (fun w' =>
                  match s with
                  | Named _ => put w' x None (may_discard c w) (first_notes (Some s))
                  | Current_autosave => put w' x (Some x) None (first_notes (Some s))
                  | Previous_autosave => put w' x (Some x) None (first_notes (Some s))
                  end)
          end
      end
  | Run now exited fates =>
      match playing w with
      | None => w
      | Some g => snd (follow (after_run (has g) exited) fates (moved now w))
      end
  | Fault now fates =>
      match playing w with
      | None => w
      | Some g => snd (follow (leave (has g)) fates (moved now w))
      end
  | Eject fates =>
      match playing w with
      | None => w
      | Some g => replaced (follow (leave (has g)) fates w) true (nobody None)
      end
  | Server_stops => nobody (last_save w) w
  | Server_starts fits =>
      match at_start (is_running w) (fun _ => mark w) (fun _ => is_there (autosave_file w)) with
      | Already_running => w
      | Nothing_to_resume => w
      | Resume_autosave =>
          match autosave_file w with
          | None => w
          | Some x =>
              if fits then put w x (Some x) None (first_notes (Some (@Current_autosave name)))
              else w
          end
      end
  end.

(** Any two files, no mark and no game. *)
Definition at_first (autosave_there previous_there : option save) : world :=
  {| autosave_file := autosave_there; previous_file := previous_there; mark := false;
     playing := None; last_played := None |}.

Definition is_saved (w : world) (x : save) : Prop :=
  autosave_file w = Some x \/ previous_file w = Some x.

(** ---- What holds throughout ---- *)

Definition careful (w : world) : Prop :=
  match playing w with
  | None => True
  | Some g =>
      (if kept (has g) then
         autosave_file w = None \/ autosave_file w = own g \/ autosave_file w = previous_file w
       else
         autosave_file w = None \/ previous_file w = None \/ previous_file w = own g
         \/ previous_file w = agreed g \/ previous_file w = autosave_file w)
      /\ (marked (has g) = true -> mark w = true)
  end
  /\ (mark w = true -> autosave_file w <> None /\ autosave_file w = last_save w).

(** Runs a call. What is said about its result stays folded: unfolding it first
    would copy the whole result into every place that speaks of it. *)
Ltac run_out :=
  cbv beta iota zeta delta
    [after fold_left follow landed moved noted put replaced nobody may_discard notes_now
     is_there is_running at_start after_run write_autosave before_restore leave drop_mark
     unmarked first_notes restore_objection restore_would_lose would_lose autosave_file
     previous_file mark playing last_played now_at own agreed has kept marked previous current
     fst snd].

Ltac split_cases :=
  repeat (run_out;
    match goal with
    | |- context [match ?x with _ => _ end] => is_var x; destruct x
    end);
  run_out.

Ltac work_out :=
  cbv beta iota zeta delta
    [careful is_saved last_save after fold_left follow landed moved noted put replaced nobody
     may_discard notes_now is_there is_running at_start after_run write_autosave before_restore
     leave drop_mark unmarked first_notes restore_objection restore_would_lose would_lose
     autosave_file previous_file mark playing last_played now_at own agreed has kept marked
     previous current fst snd] in *.

Ltac settle :=
  repeat (work_out;
    match goal with
    | |- context [match ?x with _ => _ end] => is_var x; destruct x
    | _ : context [match ?x with _ => _ end] |- _ => is_var x; destruct x
    end);
  work_out; intuition congruence.

Lemma careful_after : forall w c, careful w -> careful (after w c).
Proof.
  intros [a p m [[at0 own0 agreed0 [k mk]]|] last] c H.
  - destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                  | fates | | fits]; split_cases; settle.
  - destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                  | fates | | fits]; split_cases; settle.
Qed.

Lemma careful_always : forall calls w, careful w -> careful (fold_left after calls w).
Proof.
  induction calls as [|c calls IH]; intros w H; [exact H|].
  cbn [fold_left]. apply IH. apply careful_after. exact H.
Qed.

Lemma careful_at_first : forall a p, careful (at_first a p).
Proof. intros a p. split; [exact I | cbn; intros H; discriminate H]. Qed.

Lemma careful_history : forall calls a p, careful (fold_left after calls (at_first a p)).
Proof. intros calls a p. apply careful_always. apply careful_at_first. Qed.

(** ---- What the people at the machine can count on ---- *)

(** A save leaves both files only when the game that wrote it goes on, or when
    the caller who started the game agreed to discard it. This holds when any
    write fails and when the server goes down in the middle. *)
Theorem a_save_goes_only_with_its_own_game_or_with_consent :
  forall calls a p c x,
    let w := fold_left after calls (at_first a p) in
    is_saved w x -> ~ is_saved (after w c) x ->
    exists g, playing w = Some g /\ (own g = Some x \/ agreed g = Some x).
Proof.
  intros calls a p c x w. pose proof (careful_history calls a p) as H. fold w in H. clearbody w.
  destruct w as [a' p' m [[at0 own0 agreed0 [k mk]]|] last].
  - intros Hin Hout.
    exists {| now_at := at0; own := own0; agreed := agreed0; has := {| kept := k; marked := mk |} |}.
    split; [reflexivity|]. revert H Hin Hout.
    destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                  | fates | | fits]; split_cases; settle.
  - revert H.
    destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                  | fates | | fits]; split_cases; settle.
Qed.

Definition starts_a_game (c : call) : Prop :=
  (exists fresh, c = Load Keep_previous_autosave fresh [Works] true)
  \/ (exists chosen x, c = Restore (Named chosen) (Some x) Keep_previous_autosave [Works] true).

Definition runs_apart_from (x : save) (c : call) : Prop :=
  exists now exited fates, c = Run now exited fates /\ now <> x.

Definition apart_from (x : save) (w : world) : Prop :=
  careful w /\ is_saved w x
  /\ exists g, playing w = Some g /\ own g <> Some x /\ agreed g = None.

Lemma apart_after_run :
  forall x w c, runs_apart_from x c -> apart_from x w -> apart_from x (after w c).
Proof.
  intros x w c (now & exited & fates & -> & Hnow) (H & Hin & g & Hg & Hown & Hagreed).
  split; [apply careful_after; exact H|].
  destruct w as [a p m pl last]. cbn in Hg. subst pl.
  destruct g as [at0 own0 agreed0 [k mk]]. cbn in Hown, Hagreed. subst agreed0.
  revert H Hin Hown Hnow.
  split_cases; intros H Hin Hown Hnow;
    (split; [settle | eexists; split; [reflexivity | settle]]).
Qed.

(** A game that started without being asked loses nobody's save, however long
    it runs. *)
Theorem a_game_that_asked_nothing_loses_no_save :
  forall calls a p c runs x,
    let w := fold_left after calls (at_first a p) in
    starts_a_game c ->
    would_lose Keep_previous_autosave (fun _ => previous_file w) (fun _ => autosave_file w) = None ->
    is_saved w x -> Forall (runs_apart_from x) runs ->
    is_saved (fold_left after runs (after w c)) x.
Proof.
  intros calls a p c runs x w Hc Hask Hin Hruns.
  pose proof (careful_history calls a p) as H. fold w in H. clearbody w.
  assert (A : apart_from x (after w c)).
  { split; [apply careful_after; exact H|]. revert H Hask Hin. unfold is_saved.
    destruct w as [a' p' m [[at0 own0 agreed0 [k mk]]|] last];
      destruct Hc as [[fresh ->]|(chosen & y & ->)]; destruct a', p'; work_out;
      intros H Hask Hin; try discriminate Hask;
      (split; [settle | eexists; split; [reflexivity | settle]]). }
  clear H Hask Hin Hc. revert A. generalize (after w c) as w1.
  induction Hruns as [|r runs Hr _ IH]; intros w1 A.
  - destruct A as (_ & Hin & _). exact Hin.
  - cbn [fold_left]. apply IH. apply apart_after_run; assumption.
Qed.

(** What the caller is asked about is what goes: the previous autosave makes
    room, and the autosave takes its place. *)
Theorem what_is_asked_about_is_what_goes :
  forall w what fresh now,
    would_lose Keep_previous_autosave (fun _ => previous_file w) (fun _ => autosave_file w)
      = Some what ->
    previous_file w = Some (previous what)
    /\ previous_file
         (fold_left after
            [Load Discard_previous_autosave fresh [Works] true; Run now false [Works; Works; Works]] w)
       = Some (current what).
Proof.
  intros [a p m pl last] what fresh now H.
  destruct p as [p|], a as [a|]; cbn in H; try discriminate H.
  injection H as H. subst what.
  destruct pl as [[at0 own0 agreed0 [k mk]]|]; split; reflexivity.
Qed.

(** Nobody is asked when nothing would go. *)
Theorem nobody_is_asked_in_vain :
  forall held (previous_now current_now : unit -> option held),
    would_lose Keep_previous_autosave previous_now current_now = None
    <-> previous_now tt = None \/ current_now tt = None.
Proof.
  intros held p c. unfold would_lose.
  destruct (p tt) as [x|], (c tt) as [y|]; split; intros H; intuition congruence.
Qed.

(** Going on from the autosave leaves the previous one alone, however long the
    game runs. *)
Theorem going_on_from_the_autosave_leaves_the_other_save_alone :
  forall w c x runs,
    autosave_file w = Some x ->
    Forall (fun r => exists now exited fates, r = Run now exited fates) runs ->
    previous_file (fold_left after runs (after w (Restore Current_autosave None c [] true)))
      = previous_file w.
Proof.
  intros w c x runs Hx Hruns.
  assert (A : forall w1,
    (exists g, playing w1 = Some g /\ kept (has g) = true) ->
    previous_file (fold_left after runs w1) = previous_file w1).
  { induction Hruns as [|r runs (now & exited & fates & ->) _ IH];
      intros w1 (g & Hg & Hk); [reflexivity|].
    cbn [fold_left]. destruct w1 as [a p m pl last]. cbn in Hg. subst pl.
    destruct g as [at0 own0 agreed0 [k mk]]. cbn in Hk. subst k.
    rewrite IH; clear IH; destruct mk; split_cases;
      first [reflexivity | eexists; split; reflexivity]. }
  destruct w as [a p m pl last]. cbn in Hx. subst a. rewrite A.
  - destruct pl; reflexivity.
  - destruct pl; eexists; split; reflexivity.
Qed.

(** A restart brings back only the game that was running when the server went
    down, as it last saved it. *)
Theorem a_restart_brings_back_only_the_game_that_was_running :
  forall calls a p,
    let w := fold_left after calls (at_first a p) in
    at_start false (fun _ => mark w) (fun _ => is_there (autosave_file w)) = Resume_autosave ->
    autosave_file w <> None /\ autosave_file w = last_save w.
Proof.
  intros calls a p w H. pose proof (careful_history calls a p) as [_ C]. fold w in C.
  apply C. unfold at_start in H. destruct (mark w); [reflexivity | discriminate H].
Qed.

Definition stops_or_starts (c : call) : Prop :=
  c = Server_stops \/ exists fits, c = Server_starts fits.

(** A game that somebody ejected does not come back, however often the server
    restarts. *)
Theorem an_ejected_game_does_not_come_back :
  forall w g fates restarts,
    playing w = Some g -> playing (after w (Eject fates)) = None ->
    Forall stops_or_starts restarts ->
    playing (fold_left after restarts (after w (Eject fates))) = None.
Proof.
  intros w g fates restarts Hg Hgone Hrestarts.
  assert (M : mark (after w (Eject fates)) = false).
  { revert Hgone. destruct w as [a p m pl last]. cbn in Hg. subst pl.
    destruct g as [at0 own0 agreed0 [k mk]]. split_cases; intros H; congruence. }
  revert M Hgone. generalize (after w (Eject fates)) as w1.
  induction Hrestarts as [|r restarts [->|[fits ->]] _ IH]; intros [a p m pl last] M Hgone.
  - exact Hgone.
  - cbn in M, Hgone. subst m pl. cbn [fold_left]. apply IH; reflexivity.
  - cbn in M, Hgone. subst m pl. cbn [fold_left]. apply IH; reflexivity.
Qed.

Definition written_down (now : save) (run : option autosave * world) : Prop :=
  fst run = Some Saved -> autosave_file (snd run) = Some now /\ mark (snd run) = true.

Lemma saved_is_written_down : forall w g now fates,
  careful w -> playing w = Some g ->
  written_down now (follow (after_run (has g) false) fates (moved now w)).
Proof.
  intros [a p m pl last] g now fates H Hg. cbn in Hg. subst pl.
  destruct g as [at0 own0 agreed0 [k mk]]. split_cases; unfold written_down; settle.
Qed.

(** A game that said it was saved comes back exactly there. *)
Theorem a_saved_game_comes_back :
  forall calls a p g now fates,
    let w := fold_left after calls (at_first a p) in
    playing w = Some g ->
    fst (follow (after_run (has g) false) fates (moved now w)) = Some Saved ->
    exists g',
      playing (fold_left after [Run now false fates; Server_stops; Server_starts true] w) = Some g'
      /\ now_at g' = now.
Proof.
  intros calls a p g now fates w Hg Hs.
  pose proof (saved_is_written_down w g now fates (careful_history calls a p) Hg Hs) as [A M].
  assert (E : after w (Run now false fates)
              = snd (follow (after_run (has g) false) fates (moved now w))).
  { unfold after. rewrite Hg. reflexivity. }
  cbn [fold_left]. rewrite E. revert A M.
  generalize (snd (follow (after_run (has g) false) fates (moved now w))) as w1.
  intros [a1 p1 m1 pl1 last1] A M. cbn in A, M. subst a1 m1.
  eexists. split; reflexivity.
Qed.

(** When the mark cannot be taken away, the eject is refused and the game stays
    where it was. *)
Theorem a_refused_eject_changes_nothing :
  forall w g fates why,
    playing w = Some g ->
    fst (follow (leave (has g)) fates w) = Some (Some why) ->
    exists g',
      playing (after w (Eject fates)) = Some g' /\ now_at g' = now_at g
      /\ autosave_file (after w (Eject fates)) = autosave_file w
      /\ previous_file (after w (Eject fates)) = previous_file w.
Proof.
  intros [a p m pl last] g fates why Hg. cbn in Hg. subst pl.
  destruct g as [at0 own0 agreed0 [k mk]]. split_cases; intros H;
    first [ discriminate H | eexists; split; [reflexivity | repeat split; reflexivity] ].
Qed.

End History.

(** A caller cannot save over the machine's own files or delete them. *)
Theorem the_machines_own_files_are_not_the_callers :
  forall name (s : slot name) chosen, callers_own s = Some chosen <-> s = Named chosen.
Proof.
  intros name [n| |] chosen; cbn; split; intros H; congruence.
Qed.
