(** Presenter revisions explicitly submitted to the station's patch. *)

type reader

val settings :
  station:string option -> unit -> (Radio_station.Config.t * Radio_store.Excerpt.rights, string) result
(** Load station.toml and the permissions beside it. No permissions are
    granted by a missing or unreadable file. *)

val may_send :
  Radio_store.Database.t ->
  load:(unit -> (Radio_station.Config.t * Radio_store.Excerpt.rights, string) result) ->
  now:(unit -> float) -> Radio_store.Script_verdict.asked -> (bool, string) result
(** Check that the current revision still owns this request. A retained
    excerpt must still belong to this programme and be authorized at
    delivery, including on a later page or after reopening the station. *)

val reader : sw:Eio.Switch.t -> report:(string -> unit) -> reader
(** One source reader for the lifetime of the desk. Repeated pages share
    outstanding reads. Close the switch before closing the station file. *)

val prepare :
  ?reader:reader ->
  Radio_store.Database.t ->
  load:(unit -> (Radio_station.Config.t * Radio_store.Excerpt.rights, string) result) ->
  now:(unit -> float) ->
  max_reply_bytes:int -> fetch:(string -> (Radio_store.Script_question.page, string) result) ->
  (Radio_worker_questions.preparation, string) result
(** Prepare the requested rounds of current presenters. They can be judged
    in any order. The recording desk enforces the order of the programme.

    [load] supplies the settings and permissions for new questions only.
    They are read again in the transaction that files each question, with
    the stored timetable and assignments.

    [fetch] reads each cited page on behalf of the station, one after the
    other, outside any transaction. A script citing an excerpt needs
    permission for that excerpt before queuing a read and when the reader
    takes its turn.
    Filing the question checks the permission again after the read.
    Given a [reader], the host never waits on the network.
    While a read is queued or active, [Preparing] asks the host for a
    fresh listing on its next maintenance pass. A failed first write
    without a source also requests that pass. A failure to assemble the
    question, such as a missing excerpt, does not start a write retry.
    The reader reports each failed write and keeps only the request key
    and the fetched sources or read failures. A later listing checks the
    live assignment, addresses and permissions again before retrying the
    write. [Retrying_write] names a failed retry. The reader discards
    the result once filed or no longer requested, and on shutdown.
    Without a reader the caller waits.
    A read error is the station's reason for having no source text.
    A station that cannot confirm permission supplies [Excerpt.none].

    Already asked rounds, withdrawn copies and other desks' scripts are left
    alone. Each question commits independently. An error preparing one does
    not prevent the others from being considered or kept questions from
    being listed through {!Radio_worker_questions.answer}. *)
