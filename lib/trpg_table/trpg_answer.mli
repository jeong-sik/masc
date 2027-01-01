(** What the host delivers for a request of the table.

    [answered] brings what was asked for. Under any other status nothing
    came, and the table goes on without it. The host is upgraded apart from
    this package, so a status or a field without a name here stops nothing.
    An answer without one of its parts is refused: the host keeps it and
    shows that the delivery failed. *)

type 'a result_of =
  | Came of 'a
  | Did_not_come of {
      status : string;
      words : string;
      unfit : bool;  (** A model answered, and the host could not read its answer by the schema. *)
    }

val said : status:string -> words:string -> string
(** As the log writes it. *)

type response = Chose of string list | Wrote of string | Skipped

type answered = {
  responses : response list;  (** In the order of the questions that were asked. *)
  responder : Trpg_event.responder;
  at : float;
}

val output : Yojson.Safe.t -> (Yojson.Safe.t result_of, [> Addon_records.Errors.invalid_result ]) result
(** What a model wrote: the host checked it against the schema. *)

val asked : questions:string list -> Yojson.Safe.t ->
  (answered result_of, [> Addon_records.Errors.invalid_result ]) result
(** The operator's answer to these questions, each answered once. *)
