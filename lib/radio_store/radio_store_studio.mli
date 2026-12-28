(** Admission of approved and immediate speech against the actual queue. All callback
    reads use the same transaction and station as the approval. *)

type booth = {
  prepare : bool;
  lines : Radio_store_panel_notices.lines;
  on_duty : Radio_store_ask.kept -> (bool, string) result;
  ready : Radio_store_piece.kept -> bool;
  tick : float;
  order : Radio_store_piece.kept -> (float * Radio_store_piece.kept list, string) result;
  (** Next handoff and running order including the new voice or standalone song.
      Include the exact introduced song and all pieces on the way to it.
      Read this after insertion, without starting another transaction. *)
}

type outcome = Published of Radio_store_script.kept | Postponed of string | Withdrawn

val invitation :
  Radio_store_clock.context -> prepare:bool -> outputs:string list -> Radio_store_copy.t ->
  (Radio_retakes_laws.invitation, string) result
(** A reviewed answer needs a dedicated guest line before recording.
    Ordinary questions may wait until their first sample. *)

val need :
  Radio_store_database.t -> Radio_store_clock.context -> feeds:Radio_store_story.feeds ->
  Radio_store_copy.t -> selection:Radio_store_copy.song option ->
  (Radio_store_recording_window.need, string) result
(** Use the current credited selection for an introduction. A bulletin
    must still be permitted and meet its own deadline. *)

val publish :
  Radio_store_script_release.approval -> Radio_store_clock.context ->
  desk:Radio_store_script_review.desk -> feeds:Radio_store_story.feeds ->
  booth -> Radio_store_script_release.recording -> (outcome, string) result
(** Use inside the approval's writer after checking the source, speaker,
    private access and live programme. The actual placement determines
    the outcome. [Postponed] keeps the approval and no tentative rows.
    [Withdrawn] cancels only after undoing that attempt. Reconcile the
    next turn under the same writer. Wake the sender after commit. *)

type queued = private {
  voice : Radio_store_piece.kept option;
  song : Radio_store_piece.kept option;
  ask : Radio_store_ask.kept option;
}

val direct :
  Radio_store_speech.immediate -> booth -> audio:Radio_store_script_release.recording option ->
  mark_effect:(unit -> unit) -> finish:(queued -> ('a, string) result) ->
  ('a, Radio_store_command.trouble) result
(** Consume the turn in its original writer. Supply the confirmed voice
    file for speech, and no file for a standalone song. Queue the request
    and any guest question with the actual pieces. A shared line must wait
    for the question to start before inviting the guest. A placement
    refusal leaves no partial admission. [finish] stages the presenter's
    receipts and response before commit. Propagate failures to the writer,
    and wake external senders only after a successful commit. *)
