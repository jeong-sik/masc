(** Presenter revisions explicitly submitted to the station's patch. *)

val prepare :
  Radio_store.Database.t ->
  load:(unit -> (Radio_station.Config.t * Radio_store.Excerpt.rights, string) result) ->
  now:(unit -> float) ->
  max_reply_bytes:int -> fetch:(string -> (Radio_store.Script_question.page, string) result) ->
  (unit, string) result
(** Prepare the requested rounds of current presenters. They can be judged
    in any order. The recording desk enforces the order of the programme.

    [load] supplies the settings and permissions for new questions only.
    They are read again in the transaction that files each question, with
    the stored timetable and assignments.

    [fetch] reads the cited page on behalf of the station outside any
    transaction. Its [Error] is the station's reason for having no source text.
    A station that cannot confirm permission supplies [Excerpt.none].

    Already asked rounds, withdrawn copies and other desks' scripts are left
    alone. Each question commits independently. An error preparing one does
    not prevent the others from being considered or kept questions from
    being listed through {!Radio_worker_questions.answer}. *)
