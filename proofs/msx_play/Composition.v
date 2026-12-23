(** Calls to a shared machine, one after the other: what becomes of its saves,
    of its pad and of the board's last word.

    Everybody at a machine uses the same names for the saves and the same pad.
    A save that goes may be somebody else's game, and a pad that is freed may
    be somebody else's turn. *)

From Stdlib Require Import Bool List String.
From MascMachinePad Require MachinePadLaws.
From MascMachineSaves Require MachineSavesLaws.
From MascDosSaves Require DosSaveLaws.
From MascMsxPlay Require MsxPlayLaws.
Import ListNotations.
Module Pad := MachinePadLaws.
Module Saves := MachineSavesLaws.
Module Dos := DosSaveLaws.
Module Msx := MsxPlayLaws.

(** ---- The saves of one machine ---- *)

Section Folder.
(** [game]: what a save holds. [deed]: what the machine does by itself. *)
Context {text value name small game deed : Type}.

(** The name that a value is, when it can be one. *)
Variable name_of : value -> option name.

(** The rule compares names as if they were written in small letters. A disk
    may keep one file for two names, and then they are one name for the rule. *)
Variable in_small : name -> small.
Variable same one_file : name -> name -> bool.
Hypothesis same_is_small : forall a b, same a b = true <-> in_small a = in_small b.
Hypothesis one_file_is_one_name : forall a b, one_file a b = true -> same a b = true.

(** The names that the machine keeps to itself, the name of a save call that
    gives none, and what a deed of the machine writes. *)
Variable own : list name.
Variable usual : name.
Variable writes : deed -> option name.
Hypothesis it_writes_its_own : forall d its, writes d = Some its -> In its own.

(** A call that finds no room, and a write that fails before it replaced the
    file, leave the folder as it was, so they are not among these. A write that
    fails after that is one of them: its file is there. *)
Inductive event :=
  | Save_call (words : list (Saves.word text * value)) (now : game)
  | Delete_call (words : list (Saves.word text * value))
  | Machine_does (d : deed) (now : game).

Definition folder := name -> option game.

Definition on_file (its : name) (now : option game) (saves : folder) : folder :=
  fun chosen => if one_file its chosen then now else saves chosen.

Definition by_a_caller (its : name) (now : option game) (saves : folder) : folder :=
  match Saves.callers_own same own its with
  | Some its => on_file its now saves
  | None => saves
  end.

Definition after (saves : folder) (one : event) : folder :=
  match one with
  | Save_call words now =>
    match Saves.save_call words with
    | Saves.Saves_as None => by_a_caller usual (Some now) saves
    | Saves.Saves_as (Some its) =>
      match name_of its with
      | Some its => by_a_caller its (Some now) saves
      | None => saves
      end
    | Saves.Save_refused _ => saves
    end
  | Delete_call words =>
    match Saves.delete_call words with
    | Saves.Deletes its =>
      match name_of its with
      | Some its => by_a_caller its None saves
      | None => saves
      end
    | Saves.Delete_refused _ => saves
    end
  | Machine_does d now =>
    match writes d with
    | Some its => on_file its (Some now) saves
    | None => saves
    end
  end.

Definition says (chosen : name) (words : list (Saves.word text * value)) : Prop :=
  exists its as_name,
    In (Saves.Slot, its) words /\ name_of its = Some as_name /\ one_file as_name chosen = true.

(** The call says this name. A save call that says nothing means the usual one. *)
Definition a_call_names (chosen : name) (one : event) : Prop :=
  match one with
  | Save_call words _ => says chosen words \/ (words = [] /\ one_file usual chosen = true)
  | Delete_call words => says chosen words
  | Machine_does _ _ => False
  end.

Definition the_machine_writes (chosen : name) (one : event) : Prop :=
  match one with
  | Save_call _ _ => False
  | Delete_call _ => False
  | Machine_does d _ => exists its, writes d = Some its /\ one_file its chosen = true
  end.

Lemma one_name_has_one_owner :
  forall a b, same a b = true -> Saves.callers_own same own a = None -> Saves.callers_own same own b = None.
Proof.
  intros a b E H. unfold Saves.callers_own in *.
  destruct (existsb (same a) own) eqn:A; [|discriminate H]. apply existsb_exists in A.
  destruct A as (its & I & S). apply same_is_small in E. apply same_is_small in S.
  assert (B : existsb (same b) own = true).
  { apply existsb_exists. exists its. split; [exact I|]. apply same_is_small. congruence. }
  rewrite B. reflexivity.
Qed.

Lemma a_caller_writes_elsewhere :
  forall its now saves chosen,
    (Saves.callers_own same own chosen <> None -> one_file its chosen = false) ->
    by_a_caller its now saves chosen = saves chosen.
Proof.
  intros its now saves chosen H. unfold by_a_caller.
  destruct (Saves.callers_own same own its) as [found|] eqn:O; [|reflexivity].
  assert (found = its) as ->.
  { unfold Saves.callers_own in O. destruct (existsb (same its) own); [discriminate O|].
    injection O as <-. reflexivity. }
  unfold on_file. destruct (one_file its chosen) eqn:F; [|reflexivity].
  assert (T : same chosen its = true).
  { apply same_is_small. symmetry. apply same_is_small. apply one_file_is_one_name. exact F. }
  destruct (Saves.callers_own same own chosen) as [mine|] eqn:C.
  - assert (X : true = false) by (apply H; discriminate). discriminate X.
  - rewrite (one_name_has_one_owner chosen its T C) in O. discriminate O.
Qed.

Lemma one_event :
  forall one saves chosen,
    match Saves.callers_own same own chosen with
    | Some _ => ~ a_call_names chosen one
    | None => ~ the_machine_writes chosen one
    end ->
    after saves one chosen = saves chosen.
Proof.
  intros one saves chosen H.
  assert (Call : forall its now,
    (one_file its chosen = true -> a_call_names chosen one) ->
    by_a_caller its now saves chosen = saves chosen).
  { intros its now N. apply a_caller_writes_elsewhere. intros O.
    destruct (Saves.callers_own same own chosen); [|contradiction].
    destruct (one_file its chosen); [exfalso; exact (H (N eq_refl)) | reflexivity]. }
  destruct one as [words now|words|d now]; cbn [after].
  - destruct (Saves.save_call words) as [[its|]|why] eqn:E; [| |reflexivity];
      apply Saves.a_save_goes_where_the_call_said in E; subst words.
    + destruct (name_of its) as [as_name|] eqn:N; [|reflexivity]. apply Call. intros F.
      left. exists its, as_name. split; [left; reflexivity|]. split; [exact N | exact F].
    + apply Call. intros F. right. split; [reflexivity | exact F].
  - destruct (Saves.delete_call words) as [its|why] eqn:E; [|reflexivity].
    apply Saves.nothing_is_deleted_without_its_name in E. subst words.
    destruct (name_of its) as [as_name|] eqn:N; [|reflexivity]. apply Call. intros F.
    exists its, as_name. split; [left; reflexivity|]. split; [exact N | exact F].
  - destruct (writes d) as [its|] eqn:W; [|reflexivity]. unfold on_file.
    destruct (one_file its chosen) eqn:F; [|reflexivity]. exfalso.
    assert (O : Saves.callers_own same own chosen = None).
    { apply (one_name_has_one_owner its); [apply one_file_is_one_name; exact F|].
      unfold Saves.callers_own.
      assert (B : existsb (same its) own = true).
      { apply existsb_exists. exists its. split; [exact (it_writes_its_own d its W)|].
        apply same_is_small. reflexivity. }
      rewrite B. reflexivity. }
    rewrite O in H. apply H. exists its. split; [exact W | exact F].
Qed.

(** What a caller saved stays until a call names it. What the machine wrote by
    itself stays until the machine writes there again. *)
Lemma a_save_waits_for_its_owner :
  forall events saves chosen,
    match Saves.callers_own same own chosen with
    | Some _ => forall one, In one events -> ~ a_call_names chosen one
    | None => forall one, In one events -> ~ the_machine_writes chosen one
    end ->
    fold_left after events saves chosen = saves chosen.
Proof.
  intros events. induction events as [|one rest IH]; intros saves chosen H; [reflexivity|].
  cbn [fold_left]. rewrite IH.
  - apply one_event. destruct (Saves.callers_own same own chosen); apply H; left; reflexivity.
  - destruct (Saves.callers_own same own chosen); intros other I; apply H; right; exact I.
Qed.

End Folder.

Arguments Save_call {text value game deed}.
Arguments Delete_call {text value game deed}.
Arguments Machine_does {text value game deed}.

(** ---- The two machines ---- *)

(** What [lib/msx_lane/msx_lane.ml] writes for each step of a change of disk. *)
Definition msx_writes {name machine id image : Type} (backup : name) (one : Msx.step machine id image)
  : option name :=
  match one with
  | Msx.Back_up => Some backup
  | Msx.Go_on_with _ _ => None
  end.

(** What [lib/dos_lane/dos_lane.ml] writes for each deed. The mark is not a save. *)
Definition dos_writes {name : Type} (autosave previous : name) (one : Dos.deed) : option name :=
  match one with
  | Dos.Keep_autosave => Some previous
  | Dos.Write_autosave => Some autosave
  | Dos.Set_mark => None
  | Dos.Drop_mark => None
  end.

Section Machines.
Context {text value name small game : Type}.
Variable name_of : value -> option name.
Variable in_small : name -> small.
Variable same one_file : name -> name -> bool.
Hypothesis same_is_small : forall a b, same a b = true <-> in_small a = in_small b.
Hypothesis one_file_is_one_name : forall a b, one_file a b = true -> same a b = true.
Variable usual : name.

Abbreviation call_names := (@a_call_names text value name game).

(** On the MSX machine a save that a caller made stays until a save call or a
    delete call names it, however often a disk is changed. The backup from a
    change of disk stays until a disk is changed again, whatever callers save
    or delete. *)
Theorem an_msx_save_changes_only_by_its_owner :
  forall (machine id image : Type) (backup : name)
         (events : list (@event text value game (Msx.step machine id image))) saves chosen,
    match Saves.callers_own same [backup] chosen with
    | Some _ => forall one, In one events -> ~ call_names name_of one_file usual chosen one
    | None => forall now, ~ In (Machine_does Msx.Back_up now) events
    end ->
    fold_left (after name_of same one_file [backup] usual (msx_writes backup)) events saves chosen
    = saves chosen.
Proof.
  intros machine id image backup events saves chosen H.
  apply (a_save_waits_for_its_owner name_of in_small same one_file same_is_small one_file_is_one_name).
  - intros d its W. destruct d as [|copy now]; [|discriminate W]. injection W as <-. left. reflexivity.
  - destruct (Saves.callers_own same [backup] chosen); [exact H|].
    intros [words now|words|d now] I W; [exact W | exact W|]. destruct W as (its & W & _).
    destruct d as [|copy disks]; [exact (H now I) | discriminate W].
Qed.

(** On the DOS machine a save that a caller made stays until a save call or a
    delete call names it, however often the machine saves by itself. *)
Theorem a_dos_save_changes_only_by_its_owner :
  forall (autosave previous : name) (events : list (@event text value game Dos.deed)) saves chosen,
    match Saves.callers_own same [autosave; previous] chosen with
    | Some _ => forall one, In one events -> ~ call_names name_of one_file usual chosen one
    | None => forall now, ~ In (Machine_does Dos.Keep_autosave now) events
                          /\ ~ In (Machine_does Dos.Write_autosave now) events
    end ->
    fold_left (after name_of same one_file [autosave; previous] usual (dos_writes autosave previous))
      events saves chosen
    = saves chosen.
Proof.
  intros autosave previous events saves chosen H.
  apply (a_save_waits_for_its_owner name_of in_small same one_file same_is_small one_file_is_one_name).
  - intros d its W. destruct d; try discriminate W; injection W as <-; [right; left | left]; reflexivity.
  - destruct (Saves.callers_own same [autosave; previous] chosen); [exact H|].
    intros [words now|words|d now] I W; [exact W | exact W|]. destruct W as (its & W & _).
    destruct (H now) as (K & A). destruct d; [exact (K I) | exact (A I) | discriminate W | discriminate W].
Qed.

End Machines.

(** After a change of disk the backup is the way back: the game from before it,
    with the disk in the drive and the disks on the shelf. It stays that until a
    disk is changed again, whatever callers save or delete. *)
Theorem the_way_back_from_a_disk_change_stays :
  forall (text value name small machine id image : Type)
         (name_of : value -> option name) (in_small : name -> small) (same one_file : name -> name -> bool)
         (backup usual : name) (same_disk : id -> id -> bool)
         which from_file (now : Msx.disks id image) tried and_then copy works playing running on_backup
         (saves : name -> option (machine * Msx.disks id image))
         (later : list (@event text value (machine * Msx.disks id image) (Msx.step machine id image))),
    (forall a b, same a b = true <-> in_small a = in_small b) ->
    (forall a b, one_file a b = true -> same a b = true) ->
    one_file backup backup = true ->
    Msx.change same_disk which from_file (Some now) = Some (tried, and_then) ->
    Msx.done_in_turn works (and_then copy) (playing, now) (saves backup) = (running, on_backup) ->
    running <> (playing, now) ->
    (forall game, ~ In (Machine_does Msx.Back_up game) later) ->
    fold_left (after name_of same one_file [backup] usual (msx_writes backup)) later
      (on_file one_file backup on_backup saves) backup
    = Some (playing, now).
Proof.
  intros text value name small machine id image name_of in_small same one_file backup usual same_disk
    which from_file now tried and_then copy works playing running on_backup saves later
    Small One Itself Change Done Changed Later.
  rewrite (an_msx_save_changes_only_by_its_owner name_of in_small same one_file Small One usual machine id image
             backup later).
  - unfold on_file. rewrite Itself.
    destruct (Msx.a_disk_change_leaves_a_way_back same_disk which from_file now tried and_then Change) as (_ & W).
    destruct (W playing copy works (saves backup)) as [Stays | (_ & Back)].
    + rewrite Done in Stays. contradiction.
    + rewrite Done in Back. exact Back.
  - assert (O : Saves.callers_own same [backup] backup = None).
    { unfold Saves.callers_own. cbn [existsb]. rewrite (One backup backup Itself). reflexivity. }
    rewrite O. exact Later.
Qed.

(** ---- The pad ---- *)

(** What a restore call does to the pad, where [t] is the turn that a move of
    its caller would be. Without a slot the call lists the saves, and then
    nobody is asked about the pad. [reads]: the cursor and the limit can be
    read. A call that cannot be read is asked as a move, and is refused after
    that. [Machine_controller_contract.controller_need] says this once for the
    host and for the worker. *)
Definition pad_after {text value : Type} (reads : option value -> option value -> bool)
    (now : Pad.pad) (words : list (Saves.word text * value)) (t : Pad.turn) : Pad.pad :=
  match Saves.restore_call words with
  | Saves.Lists from at_most => if reads from at_most then now else Pad.play now t
  | Saves.Restores _ => Pad.play now t
  | Saves.Restore_refused _ => Pad.play now t
  end.

(** Whoever only looks at the list of saves takes the pad from nobody, also not
    from a holder that cannot play now. *)
Theorem a_look_at_the_list_frees_no_pad :
  forall (text value : Type) reads now (words : list (Saves.word text * value)) t,
    (forall one its, In (one, its) words -> one = Saves.Cursor \/ one = Saves.Limit) ->
    reads (Saves.value_of Saves.is_cursor words) (Saves.value_of Saves.is_limit words) = true ->
    pad_after reads now words t = now.
Proof.
  intros text value reads now words t Only Reads. unfold pad_after.
  destruct (Saves.restore_call words) as [its|from at_most|why] eqn:E.
  - exfalso. apply Saves.nothing_is_restored_without_its_name in E. destruct E as (I & _).
    destruct (Only _ _ I) as [X | X]; discriminate X.
  - unfold Saves.restore_call in E. destruct (Saves.value_of Saves.is_slot words).
    + destruct (Saves.first_refused Saves.stray_in_a_restore words); discriminate E.
    + destruct (Saves.first_refused Saves.stray_in_a_list words); [discriminate E|].
      injection E as <- <-. rewrite Reads. reflexivity.
  - exfalso. unfold Saves.restore_call in E.
    assert (No_slot : Saves.value_of Saves.is_slot words = None).
    { clear - Only. induction words as [|(one, its) rest IH]; [reflexivity|]. cbn [Saves.value_of].
      destruct (Only one its (or_introl eq_refl)) as [-> | ->]; cbn [Saves.is_slot]; apply IH;
        intros other more I; apply (Only other more); right; exact I. }
    assert (No_stray : Saves.first_refused Saves.stray_in_a_list words = None).
    { clear - Only. induction words as [|(one, its) rest IH]; [reflexivity|]. cbn [Saves.first_refused].
      destruct (Only one its (or_introl eq_refl)) as [-> | ->]; cbn [Saves.stray_in_a_list]; apply IH;
        intros other more I; apply (Only other more); right; exact I. }
    rewrite No_slot, No_stray in E. discriminate E.
Qed.

(** ---- The board ---- *)

Section Board.
Context {text value medium : Type}.
Variable same_medium : medium -> medium -> bool.
Hypothesis same_is_equal : forall a b, same_medium a b = true <-> a = b.

(** [last_word]: the game that the board heard of last, unless it heard since
    that the game was taken out. [disk_changed]: somebody changed the disk
    after that word. *)
Record arcade := { on_screen : option medium; last_word : option medium; disk_changed : bool }.

Definition nothing_yet : arcade :=
  {| on_screen := None; last_word := None; disk_changed := false |}.

(** [brings]: what the save that a restore names holds at that moment, if it can
    be read: the cartridge or the disk of its game, or a machine with neither.
    The same name may bring another game the next time. *)
Inductive move :=
  | Load (its : option medium)
  | Restore_call (words : list (Saves.word text * value)) (brings : option (option medium))
  | Eject
  | Change_disk (its : medium)
  | Worker_starts.

(** A load and a restore ask the same [announced], with what was on the screen
    before and what is there now. *)
Definition brought_on (its : option medium) (now : arcade) : arcade :=
  match Msx.announced same_medium (on_screen now) its with
  | Some word => {| on_screen := its; last_word := Some word; disk_changed := false |}
  | None => {| on_screen := its; last_word := last_word now; disk_changed := disk_changed now |}
  end.

Definition next (now : arcade) (one : move) : arcade :=
  match one with
  | Load its => brought_on its now
  | Restore_call words brings =>
    match Saves.restore_call words with
    | Saves.Restores _ => match brings with Some its => brought_on its now | None => now end
    | Saves.Lists _ _ => now
    | Saves.Restore_refused _ => now
    end
  | Eject => nothing_yet
  | Change_disk its =>
    {| on_screen := Some its; last_word := last_word now; disk_changed := true |}
  | Worker_starts =>
    {| on_screen := None; last_word := last_word now; disk_changed := disk_changed now |}
  end.

Definition in_step (now : arcade) : Prop :=
  forall game, on_screen now = Some game -> disk_changed now = false -> last_word now = Some game.

Lemma brought_on_in_step : forall its now, in_step now -> in_step (brought_on its now).
Proof.
  intros its now H game. unfold brought_on.
  destruct (Msx.announced same_medium (on_screen now) its) as [word|] eqn:A; cbn [on_screen last_word disk_changed].
  - intros E _. apply (Msx.the_board_hears_of_a_new_game_only same_medium same_is_equal) in A.
    destruct A as (E' & _). congruence.
  - intros E D. subst its. destruct (on_screen now) as [was|] eqn:W; [|discriminate A].
    apply H; [|exact D]. rewrite W. cbn in A. destruct (same_medium was game) eqn:T; [|discriminate A].
    apply same_is_equal in T. subst was. reflexivity.
Qed.

(** The game on the screen is the one that the board heard of last. Only a
    change of disk goes on without a word: the same game asks for its next
    disk, and the board hears nothing of it. *)
Theorem the_board_names_the_game_on_the_screen :
  forall moves game,
    let now := fold_left next moves nothing_yet in
    on_screen now = Some game -> disk_changed now = false -> last_word now = Some game.
Proof.
  intros moves.
  assert (H : forall now, in_step now -> in_step (fold_left next moves now)).
  { induction moves as [|one rest IH]; intros now I; [exact I|]. cbn [fold_left]. apply IH.
    destruct one as [its|words brings| |its|]; cbn [next].
    - apply brought_on_in_step. exact I.
    - destruct (Saves.restore_call words) as [its|from at_most|why]; [|exact I|exact I].
      destruct brings as [its'|]; [apply brought_on_in_step; exact I | exact I].
    - intros game E. discriminate E.
    - intros game _ D. discriminate D.
    - intros game E. discriminate E. }
  intros game. cbv zeta. apply H. intros other E. discriminate E.
Qed.

End Board.

(** ---- What went wrong before ---- *)

Local Open Scope string_scope.

Definition a_name (written : string) : option string := if String.eqb written "" then None else Some written.
Definition called (its : string) : list (Saves.word string * string) := [(Saves.Slot, its)].

(** The MSX machine kept no name to itself. The backup of a disk change went over
    the save that a caller had made under that name. *)
Example a_backup_that_shares_its_name_replaces_a_callers_save :
  let events := [Save_call (called "before-disk-change") 1; Machine_does (@Msx.Back_up nat nat nat) 2] in
  let left_under own :=
    fold_left (after a_name String.eqb String.eqb own "quick" (msx_writes "before-disk-change"))
      events (fun _ => None) "before-disk-change" in
  left_under [] = Some 2
  /\ after a_name String.eqb String.eqb ["before-disk-change"] "quick" (msx_writes "before-disk-change")
       (fun _ => None) (@Save_call _ _ _ (Msx.step nat nat nat) (called "before-disk-change") 1)
       "before-disk-change" = None.
Proof. split; reflexivity. Qed.

(** The DOS machine took an empty name for no name and saved over "quick". *)
Example an_empty_name_is_not_the_usual_one :
  let own := ["autosave"; "autosave-prev"] in
  let save words := after a_name String.eqb String.eqb own "quick" (dos_writes "autosave" "autosave-prev")
                      (fun _ => Some 1) (Save_call words 2) "quick" in
  save (called "") = Some 1 /\ save [] = Some 2.
Proof. split; reflexivity. Qed.

(** A Keeper that waits for its operator holds the pad, and another one looks at
    the list of saves. Asked as a move, the look freed the pad. *)
Example a_look_that_is_asked_as_a_move_frees_a_waiting_holders_pad :
  let look :=
    {| Pad.sees := {| Pad.phase_of := fun _ => Some Pad.Paused;
                      Pad.keeper_of := fun _ => Pad.Keeper_on_file;
                      Pad.account_of := fun _ => Pad.No_accounts;
                      Pad.seat_of := fun _ => Pad.Connected;
                      Pad.people_here := fun _ => Pad.People [] |};
       Pad.stands := Pad.Named_only;
       Pad.caller := Some "watcher";
       Pad.asks := Pad.Play;
       Pad.seen := Some "holder";
       Pad.ends := Pad.Nothing_happened;
       Pad.ejects := false |} in
  Pad.play (Some "holder") look = None
  /\ pad_after (fun _ _ => true) (Some "holder") (@nil (Saves.word string * string)) look = Some "holder".
Proof. split; reflexivity. Qed.

(** A restore put the second game on the screen and told nobody. The next load of
    that game found it there and told nobody either. *)
Example a_restore_without_a_word_leaves_the_board_with_the_old_game :
  let silent now := {| on_screen := Some 2; last_word := last_word now; disk_changed := disk_changed now |} in
  let load its now := next Nat.eqb now (@Load string string nat (Some its)) in
  let restore now := next Nat.eqb now (Restore_call (called "second") (Some (Some 2))) in
  load 2 (silent (load 1 nothing_yet)) = {| on_screen := Some 2; last_word := Some 1; disk_changed := false |}
  /\ load 2 (restore (load 1 nothing_yet)) = {| on_screen := Some 2; last_word := Some 2; disk_changed := false |}.
Proof. split; reflexivity. Qed.
