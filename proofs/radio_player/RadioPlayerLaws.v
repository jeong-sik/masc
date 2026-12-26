(** One local Spotify player, shared by the listener's requests. The station
    observes file metadata and the last child process. Only a successful
    start replaces the last attempt. *)

From Stdlib Require Import Bool String.

(** The pairing folder is private. The executable and its working directories
    must belong to the station and admit no writes by anyone else. The cache
    alone can be absent. A symlink is neither a directory nor a regular file. *)
Inductive part := Pairing | Executable | Data | Cache.
Inductive entry :=
| Absent
| Directory (owner private writable_by_others : bool)
| Regular (owner executable writable_by_others : bool)
| Other
| Unreadable.

Definition allowed (which : part) (seen : entry) : bool :=
  match which, seen with
  | Pairing, Directory owner private writable =>
      owner && private && negb writable
  | Executable, Regular owner runnable writable =>
      owner && runnable && negb writable
  | Data, Directory owner _ writable
  | Cache, Directory owner _ writable => owner && negb writable
  | Cache, Absent => true
  | _, _ => false
  end.

Theorem no_link_or_read_error_is_accepted :
  forall which, allowed which Other = false /\ allowed which Unreadable = false.
Proof. destruct which; split; reflexivity. Qed.

Theorem only_the_cache_can_be_absent :
  forall which, allowed which Absent = true <-> which = Cache.
Proof. destruct which; cbn; split; congruence. Qed.

Theorem only_a_private_folder_can_hold_the_pairing :
  forall seen, allowed Pairing seen = true <-> seen = Directory true true false.
Proof.
  destruct seen as [|[] [] []| | |]; cbn; split; congruence.
Qed.

Theorem only_an_owner_controlled_program_can_run :
  forall seen, allowed Executable seen = true <-> seen = Regular true true false.
Proof.
  destruct seen as [| |[] [] []| |]; cbn; split; congruence.
Qed.

Theorem neither_working_directory_can_be_changed_by_others :
  forall owner private,
    allowed Data (Directory owner private true) = false /\
    allowed Cache (Directory owner private true) = false.
Proof. destruct owner; split; reflexivity. Qed.

(** The child is opaque to the decision. A replacement must stop the particular
    child observed in the locked section before it can start another one. *)
Record observed (child : Type) := {
  process : child;
  segment : string;
  recording : string;
  attempt : string;
  exited : bool
}.

Arguments process {child} _.
Arguments segment {child} _.
Arguments recording {child} _.
Arguments attempt {child} _.
Arguments exited {child} _.

Inductive action (child : Type) :=
| Unsupported
| Start
| Keep (id : string)
| Replace (old : child).

Arguments Unsupported {child}.
Arguments Start {child}.
Arguments Keep {child} _.
Arguments Replace {child} _.

Definition play {child : Type} (last : option (observed child))
    (key : string) (spotify_id : option string) (again : bool) : action child :=
  match spotify_id, last with
  | None, _ => Unsupported
  | Some _, None => Start
  | Some song, Some old =>
      if exited old then Start
      else if negb again && String.eqb key (segment old) && String.eqb song (recording old)
           then Keep (attempt old)
           else Replace (process old)
  end.

Definition ended {child : Type} (last : option (observed child)) : option string :=
  match last with
  | None => None
  | Some old => if exited old then Some (attempt old) else None
  end.

Theorem another_service_never_interrupts_the_player :
  forall {child : Type} (last : option (observed child)) key again,
    play last key None again = Unsupported.
Proof. reflexivity. Qed.

Theorem only_the_same_live_attempt_continues :
  forall {child : Type} (old : observed child) key song again id,
    play (Some old) key (Some song) again = Keep id <->
    exited old = false /\ again = false /\ key = segment old /\
    song = recording old /\ id = attempt old.
Proof.
  intros child old key song again id. unfold play.
  destruct (exited old), again; cbn; try (split; [discriminate|intuition discriminate]).
  destruct (String.eqb_spec key (segment old)), (String.eqb_spec song (recording old));
    cbn; intuition congruence.
Qed.

Theorem a_live_player_must_be_stopped_before_a_new_start :
  forall {child : Type} (old : observed child) key song again,
    exited old = false ->
    play (Some old) key (Some song) again = Keep (attempt old) \/
    play (Some old) key (Some song) again = Replace (process old).
Proof.
  intros child old key song again H. unfold play. rewrite H.
  destruct (negb again && String.eqb key (segment old) && String.eqb song (recording old)); auto.
Qed.

Theorem a_restart_replaces_the_live_player :
  forall {child : Type} (old : observed child) key song,
    exited old = false ->
    play (Some old) key (Some song) true = Replace (process old).
Proof. intros child old key song H. unfold play. rewrite H. reflexivity. Qed.

Theorem an_exit_is_reported_for_exactly_the_attempt_that_ended :
  forall {child : Type} (old : observed child) id,
    ended (Some old) = Some id <-> exited old = true /\ id = attempt old.
Proof.
  intros child old id. unfold ended. destruct (exited old); intuition congruence.
Qed.

Theorem an_ended_song_starts_again :
  forall {child : Type} (old : observed child) key song again,
    exited old = true -> play (Some old) key (Some song) again = Start.
Proof. intros child old key song again H. unfold play. rewrite H. reflexivity. Qed.
