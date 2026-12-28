(** Take a recording of the exact approved revision. No microphone
    permission or database lock survives a call to a voice service. *)

type view = {
  context : Radio_store.Clock.context;
  previous : Radio_store.Piece.kept option;
  (** In a prepared conversation, the last waiting voice or, with an
      empty queue, the currently audible one. Otherwise [None]. *)
}

type take
type result_of_reading = Spoken of take | Changed | Unavailable

val capture :
  Radio_voices_reading.t -> Radio_store.Retakes.attempt -> live:Radio_voices_laws.choice option ->
  current:(Radio_store.Database.t -> Radio_store.Script.kept -> (view option, string) result) ->
  (result_of_reading, string) result
(** Inside each short snapshot recheck programme, material and private
    invitation for this attempt. A changed adjacency can change the
    voice's timing. Use the live reader selected for this station run. *)

val commit :
  take -> now:(unit -> float) ->
  current:(Radio_store.Script_release.approval -> ((view * 'a) option, string) result) ->
  (Radio_store.Script_release.approval -> 'a -> Radio_store.Script_release.recording -> ('b, string) result) ->
  ('b option, string) result
(** Reopen the same approval in the writer. The first callback reads
    the current view and prepares the state needed by the second. Only
    the second callback may write. Return [None] for a lost turn, changed
    programme, different timing, voice selection or measured file. *)
