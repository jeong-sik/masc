(** Presenter revisions explicitly submitted to the station's patch. *)

val prepare :
  ?rights:Radio_store.Excerpt.rights ->
  ?reload:(unit -> (Radio_station.Config.t * Radio_store.Excerpt.rights, string) result) ->
  Radio_store.Database.t -> station:Radio_station.Config.t -> now:(unit -> float) ->
  max_reply_bytes:int -> fetch:(string -> (Radio_store.Script_question.page, string) result) ->
  (unit, string) result
(** Prepare the requested rounds of current presenters. They can be judged
    in any order. The recording desk enforces the order of the programme.

    [station] holds the settings from the file. For mutable settings, supply
    [reload] to read the file and permissions again in the transaction that
    files each question. The stored timetable and assignments are checked
    there too.

    [fetch] reads the cited page on behalf of the station outside any
    transaction. Its [Error] is the station's reason for having no source text.
    [rights] is the station's current permission to use excerpts. Without it
    an excerpt cannot be supplied.

    Already asked rounds, withdrawn copies and other desks' scripts are left
    alone. Each question commits independently. An error preparing one does
    not prevent the others from being considered or kept questions from
    being listed through {!Radio_worker_questions.answer}. *)
