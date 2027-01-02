(** What a patch is told about a script. Whoever judges it cannot
    ask the station anything, so all that belongs to the judgment is in the
    question: the draft and its earlier versions with what was said of them, the
    question that a guest answers and the articles behind it, the text of each
    source, the passage, the listener's request, what the catalogue says of the
    song, and what the channel said lately. *)

type page = { title : string option; text : string }

type desk = {
  previous :
    Radio_store_script.kept -> Radio_store_script.version -> string -> (Yojson.Safe.t option, string) result;
  (** As for a reader of {!Radio_store_script_pages}. *)
  passage : Radio_store_script.kept -> string -> (Radio_store_briefs.passage option, string) result;
  fetched : string -> (page, string) result;
  (** What the station itself found at this address before the transaction, or
      why it has no text. Never the presenter's account of it. The text is valid
      UTF-8. The reason is the station's own short sentence. *)
  size : Yojson.Safe.t -> int;  (** In bytes, as the worker sends it. *)
  most : int;  (** What one answer of the worker can carry of a request. *)
}

type overflow = Reject | Leave_to_listing

val write :
  ?overflow:overflow ->
  Radio_store_database.t -> Radio_store_clock.context -> desk -> Radio_store_script.kept ->
  (Radio_store_script_verdict.question, string) result
(** Reads in the caller's transaction, which may just have filed the script.

    The sources have their room in the order of the script. One that does not
    fit is left out whole and counts as not fetched: nobody should confirm a
    text of which they saw the beginning. Then the last of the earlier
    versions that fit go along, and then the last lines of what was said or
    announced since the programme before this one began. On a channel without
    programmes that is since yesterday began. If the draft does not fit without
    any of these, [Reject] (the default)
    returns an error before admission. [Leave_to_listing] is for a
    revision the station has already accepted. It keeps the smallest
    complete question so the listing can check its actual request id and
    record an input refusal for the author if it still cannot fit. *)
