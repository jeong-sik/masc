(** One DOS call moves the pad, the machine and its two autosave files under one
    lock. The lane says once how far the call got. [ending_of] makes of that both
    what the pad becomes and what a caller whose call failed is told, so neither
    can say something else than what became of the game.

    An exception has a second reporter. The lane keeps the pad as after a run
    that broke off and raises it again, and the worker tells the caller that the
    machine may have moved. The worker says so of every exception in a call that
    can change something, also of one raised before the call began or by a load
    that was preparing. The pad is then as the lane found it, and the caller
    looks at a screen that has not changed. *)
From Stdlib Require Import Bool List String.
From MascMachinePad Require MachinePadLaws.
From MascDosSaves Require DosSaveLaws.
Import ListNotations.

Module P := MachinePadLaws.
Module D := DosSaveLaws.

Section Call.
Context {save name : Type}.

Abbreviation world := (@D.world save).
Abbreviation call := (@D.call save name).
Abbreviation after := (@D.after save name).
Abbreviation notes_now := (@D.notes_now save name).

(** What the lane says of a call: an answer, or an error ([Dos_lane.error]). *)
Inductive report :=
  | Refused  (** The machine, its saves and the mark are as they were. *)
  | Mark_gone  (** A load or a restore failed when the mark was already gone. *)
  | Broken_off  (** A run ended without an answer, or something raised. *)
  | Done.

(** [Dos_lane.reach] *)
Definition got (r : report) : P.reach :=
  match r with
  | Refused => P.Not_begun
  | Mark_gone => P.Not_begun
  | Broken_off => P.Broke_off
  | Done => P.Answered
  end.

(** A load, a restore or an eject takes the mark away first. A load or a restore
    that fails after that looks whether there is a mark. *)
Definition replacing (gone : option (option string) * world) (fits : bool) : report :=
  match gone with
  | (None, _) => Broken_off
  | (Some (Some _), _) => Refused
  | (Some None, w) => if fits then Done else if D.mark w then Refused else Mark_gone
  end.

Definition says (w : world) (c : call) : report :=
  match c with
  | D.Load agreed _ fates fits =>
      match D.would_lose agreed (fun _ => D.previous_file w) (fun _ => D.autosave_file w) with
      | Some _ => Refused
      | None => replacing (D.follow (D.leave (notes_now w)) fates w) fits
      end
  | D.Restore s named agreed fates fits =>
      match D.restore_objection s true true agreed
              (fun _ => D.previous_file w) (fun _ => D.autosave_file w) with
      | Some _ => Refused
      | None =>
          match
            match s with
            | D.Named _ => named
            | D.Current_autosave => D.autosave_file w
            | D.Previous_autosave => D.previous_file w
            end
          with
          | None => Refused
          | Some _ => replacing (D.follow (D.before_restore (notes_now w) s) fates w) fits
          end
      end
  | D.Run now exited fates =>
      match D.playing w with
      | None => Refused
      | Some g =>
          match fst (D.follow (D.after_run (D.has g) exited) fates (D.moved now w)) with
          | None => Broken_off
          | Some _ => Done
          end
      end
  | D.Fault _ _ =>
      match D.playing w with
      | None => Refused
      | Some _ => Broken_off
      end
  | D.Eject fates =>
      match D.playing w with
      | None => Refused
      | Some g => replacing (D.follow (D.leave (D.has g)) fates w) true
      end
  | D.Server_stops => Refused
  | D.Server_starts _ => Refused
  end.

(** What the pad is told of the call, and the caller when it failed. *)
Definition told (w : world) (c : call) : P.ending :=
  P.ending_of P.Changes_state (got (says w c)).

(** A player asks for it. The server stops and starts without one. *)
Definition asked_for (c : call) : Prop :=
  match c with
  | D.Load _ _ _ _ | D.Restore _ _ _ _ _ | D.Run _ _ _ | D.Fault _ _ | D.Eject _ => True
  | D.Server_stops | D.Server_starts _ => False
  end.

Definition takes_the_game_away (c : call) : bool :=
  match c with
  | D.Eject _ => true
  | D.Load _ _ _ _ | D.Restore _ _ _ _ _ | D.Run _ _ _ | D.Fault _ _ => false
  | D.Server_stops | D.Server_starts _ => false
  end.

(** The turn [t] in which its caller makes the call [c]. *)
Definition makes (t : P.turn) (w : world) (c : call) : Prop :=
  asked_for c /\ P.asks t = P.Play /\ P.ends t = told w c /\ P.ejects t = takes_the_game_away c.

(** The pad and the machine after that turn. *)
Definition both (now : P.pad) (w : world) (t : P.turn) (c : call) : P.pad * world :=
  (P.play now t, if P.runs now t then after w c else w).

(** Where the game on the machine stands. *)
Definition game_now (w : world) : option save := option_map D.now_at (D.playing w).

Definition deeds (c : call) : list D.fate :=
  match c with
  | D.Load _ _ fates _ => fates
  | D.Restore _ _ _ fates _ => fates
  | D.Run _ _ fates => fates
  | D.Fault _ fates => fates
  | D.Eject fates => fates
  | D.Server_stops => []
  | D.Server_starts _ => []
  end.

(** No deed that the disk called failed had happened after all. *)
Definition the_disk_kept_its_word (c : call) : Prop :=
  Forall (fun f => forall why, f <> D.Fails why true) (deeds c).

Ltac open_up :=
  cbv beta iota zeta delta
    [told got says replacing P.ending_of game_now option_map asked_for
     D.after D.follow D.landed D.moved D.noted D.put D.replaced D.nobody D.may_discard
     D.notes_now D.after_run D.write_autosave D.before_restore D.leave D.drop_mark D.unmarked
     D.first_notes D.restore_objection D.restore_would_lose D.would_lose D.autosave_file
     D.previous_file D.mark D.playing D.last_played D.now_at D.own D.agreed D.has D.kept
     D.marked fst snd].

(** Every way the call can go. *)
Ltac each_way :=
  repeat (open_up;
    match goal with
    | |- context [match ?x with _ => _ end] => is_var x; destruct x
    end);
  open_up.

(** A caller who is told that nothing happened finds the game where it was, and
    both autosave files as they were. *)
Theorem a_call_told_nothing_left_the_game_and_its_files :
  forall w c,
    asked_for c -> told w c = P.Nothing_happened ->
    game_now (after w c) = game_now w
    /\ D.autosave_file (after w c) = D.autosave_file w
    /\ D.previous_file (after w c) = D.previous_file w.
Proof.
  intros [a p m [[at0 own0 agreed0 [k mk]]|] last] c;
    destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                  | fates | | fits]; each_way; intuition congruence.
Qed.

(** The mark is as it was too, or the lane says that it is gone, and then a
    restart loads no machine by itself. *)
Theorem a_lost_mark_is_told :
  forall w c,
    asked_for c -> told w c = P.Nothing_happened -> the_disk_kept_its_word c ->
    (D.mark (after w c) = D.mark w \/ says w c = Mark_gone)
    /\ (says w c = Mark_gone -> D.mark (after w c) = false).
Proof.
  intros w c Hc Hn Hd. split.
  - revert Hc Hn Hd. unfold the_disk_kept_its_word.
    destruct w as [a p m [[at0 own0 agreed0 [k mk]]|] last];
      destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                    | fates | | fits]; cbn [deeds];
      each_way; intros Hc Hn Hd; try discriminate Hn; try contradiction; auto;
      inversion Hd as [|f fs Hf Hfs]; destruct (Hf _ eq_refl).
  - clear Hc Hn Hd.
    destruct w as [a p m [[at0 own0 agreed0 [k mk]]|] last];
      destruct c as [c fresh fates fits | s named c fates fits | now exited fates | now fates
                    | fates | | fits]; each_way; intuition congruence.
Qed.

Lemma the_lane_gives_its_player_the_pad :
  forall now who t,
    P.lets now who = true -> P.asks t = P.Play -> P.ends t = P.Ran -> P.ejects t = false ->
    P.lane now who t = Some who.
Proof.
  intros now who t Hl Ha He Hj. unfold P.lets in Hl. unfold P.lane.
  destruct (P.held_by_another now who); [discriminate Hl|].
  rewrite He, Hj, Ha. reflexivity.
Qed.

(** Whoever may have moved the machine holds it. The same word that tells the
    caller to look at the screen keeps the pad for that caller. *)
Theorem who_may_have_moved_the_machine_holds_it :
  forall now w t c,
    makes t w c -> takes_the_game_away c = false -> P.runs now t = true ->
    told w c = P.Ran \/ game_now (after w c) <> game_now w ->
    exists who, P.caller t = Some who /\ P.play now t = Some who.
Proof.
  intros now w t c (Hc & Ha & He & Hj) Hstays Hruns Hmoved.
  assert (Ht : told w c = P.Ran).
  { destruct Hmoved as [H|H]; [exact H|]. destruct (told w c) eqn:E; [reflexivity|].
    destruct (a_call_told_nothing_left_the_game_and_its_files w c Hc E) as [G _].
    contradiction. }
  rewrite Ht in He. rewrite Hstays in Hj. unfold P.runs in Hruns. unfold P.play.
  destruct (P.check (P.sees t) (P.stands t) (P.caller t) (P.asks t) (fun _ => P.Seen (P.seen t)))
    as [why|word]; [discriminate Hruns|].
  destruct (P.recheck (P.caller t) (P.asks t) (Some word) (fun _ => P.Seen now)) as [why| |holder];
    [discriminate Hruns | |];
    (destruct (P.caller t) as [who|]; [|discriminate Hruns]);
    exists who; (split; [reflexivity|]);
    apply the_lane_gives_its_player_the_pad; assumption.
Qed.

(** Who a call that runs can come from. *)
Lemma who_runs :
  forall now t,
    P.runs now t = true ->
    exists who, P.caller t = Some who
      /\ (now = None \/ now = Some who
          \/ exists holder why, now = Some holder /\ P.gone (P.sees t) holder = Some why).
Proof.
  intros now t H. unfold P.runs in H.
  destruct (P.check (P.sees t) (P.stands t) (P.caller t) (P.asks t) (fun _ => P.Seen (P.seen t)))
    as [why|word] eqn:Ha; [discriminate H|].
  apply P.sent in Ha. destruct Ha as (who & Hwho & _ & _ & Hw).
  exists who. split; [exact Hwho|]. rewrite Hwho in H. subst word.
  destruct now as [holder|]; [|left; reflexivity]. right.
  destruct (String.eqb holder who) eqn:E.
  - left. apply String.eqb_eq in E. subst holder. reflexivity.
  - right. exists holder.
    unfold P.recheck in H. cbn [P.observed_holder P.release P.handoff_target] in H.
    destruct (P.same (Some holder) (P.seen t)) eqn:Hs; [|discriminate H].
    apply P.same_is_equal in Hs. rewrite <- Hs in H.
    unfold P.held_by_another in H. rewrite E in H.
    destruct (P.gone (P.sees t) holder) as [why|] eqn:Hg;
      [exists why; split; reflexivity|].
    exfalso.
    assert (N : P.lets (Some holder) who = false).
    { unfold P.lets, P.held_by_another. rewrite E. reflexivity. }
    destruct (P.asks t); cbn [P.target] in H;
      try (destruct (P.same _ _)); try rewrite N in H; discriminate H.
Qed.

(** A save goes only in the turn of a player whom the pad lets move, and only the
    running game's own last save or one whose loss was agreed to. *)
Theorem a_save_goes_only_in_its_players_turn :
  forall calls a b now t c x,
    let w := fold_left after calls (D.at_first a b) in
    D.is_saved w x -> ~ D.is_saved (snd (both now w t c)) x ->
    exists who g, P.caller t = Some who
      /\ (now = None \/ now = Some who
          \/ exists holder why, now = Some holder /\ P.gone (P.sees t) holder = Some why)
      /\ D.playing w = Some g /\ (D.own g = Some x \/ D.agreed g = Some x).
Proof.
  intros calls a b now t c x w Hin Hout. unfold both, snd in Hout.
  destruct (P.runs now t) eqn:Hr; [|contradiction].
  destruct (who_runs now t Hr) as (who & Hwho & Hpad).
  destruct (D.a_save_goes_only_with_its_own_game_or_with_consent calls a b c x Hin Hout)
    as (g & Hg & Hx).
  exists who, g. repeat split; assumption.
Qed.

End Call.

(** ---- One press ---- *)

Local Open Scope string_scope.

Definition everyone_is_here : P.eyes :=
  {| P.phase_of := fun _ => None;
     P.keeper_of := fun _ => P.No_such_keeper;
     P.account_of := fun _ => P.Browser_account;
     P.seat_of := fun _ => P.Connected;
     P.people_here := fun _ => P.People [] |}.

(** A game that saved itself at 1. Nobody holds the pad. *)
Definition a_game : @D.world nat :=
  {| D.autosave_file := Some 1; D.previous_file := None; D.mark := true;
     D.playing := Some {| D.now_at := 1; D.own := Some 1; D.agreed := None;
                          D.has := {| D.kept := true; D.marked := true |} |};
     D.last_played := None |}.

Definition a_press (how : P.ending) : P.turn :=
  {| P.sees := everyone_is_here; P.stands := P.Checked_seat; P.caller := Some "ann";
     P.asks := P.Play; P.seen := None; P.ends := how; P.ejects := false |}.

(** The press moves the game to 2, and then something raises. *)
Definition it_raised : @D.call nat nat := D.Fault 2 [D.Works].

Example a_press_that_broke_off_keeps_the_pad :
  makes (a_press (told a_game it_raised)) a_game it_raised
  /\ P.play None (a_press (told a_game it_raised)) = Some "ann"
  /\ game_now (D.after a_game it_raised) = Some 2.
Proof. repeat split. Qed.

(** Told that nothing happened, the pad would be free, and the game that the press
    left half-way would be the next player's. *)
Example a_pad_told_nothing_would_give_the_moved_game_away :
  P.play None (a_press P.Nothing_happened) = None
  /\ P.runs None (a_press P.Nothing_happened) = true
  /\ game_now (D.after a_game it_raised) <> game_now a_game
  /\ ~ makes (a_press P.Nothing_happened) a_game it_raised.
Proof.
  repeat split; try discriminate. intros (_ & _ & H & _). discriminate H.
Qed.

(** A load that cannot start its ledger leaves the old game running without a
    mark, and says so. A restart then loads nothing. *)
Example a_load_that_fails_late_says_the_mark_is_gone :
  let late := D.Load D.Keep_previous_autosave 9 [D.Works] false in
  says a_game late = Mark_gone
  /\ told a_game late = P.Nothing_happened
  /\ game_now (D.after a_game late) = Some 1
  /\ D.playing (fold_left (@D.after nat nat) [late; D.Server_stops; D.Server_starts true] a_game)
     = None.
Proof. repeat split. Qed.
