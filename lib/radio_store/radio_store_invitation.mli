(** One verified guest delivery. All reads use the caller's active
    station snapshot. A receipt never opens a guest's whole inbox. *)

type question = private {
  item : Radio_store_ask.kept;
  event : string;
  identity : Radio_store_fields.fields;
  (** Only the verified delivery and addressee. No prompt or answer. *)
  summary : Radio_store_fields.fields;
}

type t = Final of Yojson.Safe.t | Pending of question

val read :
  Radio_store_database.t -> Radio_station.Config.t -> installation:string -> actor:string option ->
  outputs:string list -> now:float -> Radio_store_command.delivery ->
  (t, Radio_store_command.trouble) result
(** Check the current roster, original installation, line, event and guest.
    [Final] is a complete receipt, state or draft pointer. [Pending]
    still requires the clock's duty, playback mode, deadline and recording
    checks before the caller may attach a question to [summary]. *)

val draft :
  Radio_store_database.t -> reader:string option -> Radio_store_ask.kept -> (Yojson.Safe.t option, string) result
(** Identify only the invited guest's pending answer to this question.
    The result holds the script id, revision and state. *)
