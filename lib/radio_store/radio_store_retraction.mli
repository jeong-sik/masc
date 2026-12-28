(** A host may end a pending question. The guest retains control of
    the answer, including after it has aired. *)

type request
val request : Yojson.Safe.t -> (request, Radio_store_command.trouble) result

type ending = Cancel_question | Cancel_answer | Skip_answer

type finish =
  Radio_store_database.writing -> Radio_store_piece.kept -> ending -> at:float -> (unit, string) result
(** Apply the normal queue ending inside this writer. For a pending
    question also withdraw its script and any song it introduces. *)

val retire_question :
  Radio_store_database.writing -> finish:finish -> Radio_store_ask.kept -> at:float -> (unit, string) result
(** Retire only the unheard question of a just-declined or withdrawn
    invitation. Propagate failure to the caller's transaction. *)

type receipt = private {
  page : Yojson.Safe.t;
  question : string option;
  stopped : string option;
  audio : string option;
}
(** Only [page] goes to the caller. After commit, retire any mix for
    [question], stop the exact [stopped] segment on local playback and
    release any unreferenced audio file. *)

val invoke :
  Radio_store_database.t ->
  load:(Radio_store_database.t -> (Radio_station.Config.t, Radio_store_command.trouble) result) ->
  actor:string option -> now:(unit -> float) -> finish:finish ->
  mark_effect:(unit -> unit) -> fits:(Yojson.Safe.t -> bool) -> request ->
  (receipt, Radio_store_command.trouble) result
(** Resolve roster and authority in one writer. [None] identifies the
    authenticated operator. A guest may still withdraw after handover.
    Commit the invitation, notices, queue changes and erasure together. *)
