(** Admit only a recording of the exact decision claimed by the reader.
    The station owns the audio file and checks its identity, profile and
    availability again before calling this code. *)

type approval = private {
  writer : Radio_store_database.writing;
  at : float;
  kept : Radio_store_script.kept;
}

val with_approval :
  Radio_store_retakes.attempt -> now:(unit -> float) ->
  (approval -> ('a, string) result) -> ('a option, string) result
(** [Retakes.commit] with the writer, clock and accepted revision
    bound together. The approval is usable only inside this callback. *)

type recording = { speaker : string; words : string; file : string; seconds : float }
type clearance = Withheld | Ready of Radio_store_copy.song option

val material :
  Radio_store_script_review.desk -> Radio_store_script.kept -> (clearance, string) result
(** Check the current script and independent review with any new
    curators. [Ready] carries the selection with its current deadline. *)

type publication = {
  headline : string;
  deadline : int option;
  permission : Radio_news_laws.publication;
}

val publication :
  Radio_store_database.t -> Radio_store_clock.context -> feeds:Radio_store_story.feeds ->
  Radio_store_copy.story -> (publication, string) result
(** Resolve the submitted edition, current feed credit and deadline
    inside the same station view. Only [May_read] permits using the
    headline. A private revision keeps its original creation time. *)

val enqueue :
  approval -> Radio_store_clock.context ->
  feeds:Radio_store_story.feeds -> desk:Radio_store_script_review.desk -> recording ->
  (Radio_store_script.kept option, string) result
(** Use the writer, clock, programme and review desk of a single
    [Retakes.commit]. Recheck the material. [None] admits nothing.
    On success the voice, any song and its introduction, the approved
    copy, listener request and author notice are staged together.
    Before committing, link any invitation or reply and check the
    actual running order. Return every error to the transaction. *)
