(** What a patch is told about a presenter's script. Whoever judges it cannot
    ask the station anything, so all that belongs to the judgment is in the
    question: the draft and its earlier versions with what was said of them, the
    text of the source, the passage, the listener's request, what the catalogue
    says of the song, and what the channel said lately. *)

type page = { title : string option; text : string }

type desk = {
  previous :
    Radio_store_script.kept -> Radio_store_script.version -> string -> (Yojson.Safe.t option, string) result;
  (** As for a reader of {!Radio_store_script_pages}. *)
  passage : Radio_store_script.kept -> string -> (Radio_store_briefs.passage option, string) result;
  fetched : string -> (page, string) result;
  (** What the station itself found at this address before the transaction, or
      why it has no text. Never the presenter's account of it. *)
  fits : string -> bool;
  (** Whether one answer of the worker can carry a question with this text. The
      answer holds it as a JSON string, which has more bytes than the text. *)
}

val write :
  Radio_store_database.t -> Radio_store_clock.context -> desk -> Radio_store_script.kept ->
  (Radio_store_script_verdict.question, string) result
(** Reads in the caller's transaction, which may just have filed the script.

    A source that does not fit is left out whole and counts as not fetched:
    nobody should confirm a text of which they saw the beginning. Of what was
    said since the programme before this one began, the last lines that fit go
    along. [Error] when the script does not fit even without them. *)
