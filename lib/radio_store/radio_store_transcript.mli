(** Lines used for the presenter's recap and the invited guest's reply.
    All inputs and reads belong to the caller's one station snapshot. *)

val aired :
  Radio_store_database.t -> channel:string -> thread:string -> words_only:bool ->
  (Radio_store_piece.kept list, string) result

val prior :
  Radio_store_database.t -> channel:string -> author:string -> programme:string ->
  Radio_store_copy.t -> (string option, string) result
(** Bind a new question to an exact completed exchange on this programme.
    Use the resulting id with [repeated] when reviewing that copy. *)

val repeated :
  Radio_store_database.t -> channel:string -> author:string -> reference:string ->
  Radio_store_copy.t -> (Yojson.Safe.t option, string) result
(** Read the exact finished exchange cited by this revision. The
    production prompt can identify it but is never in the result. *)

val opening :
  Radio_store_database.t -> channel:string -> thread:string -> told:string list ->
  (Yojson.Safe.t, string) result

val previous :
  Radio_store_database.t -> programme:string option -> told:string list -> answer:string option ->
  Radio_panel_laws.ask -> Radio_panel_laws.piece -> (Yojson.Safe.t, string) result
(** Exclude a quoted pair when both lines are in [told]. Compare the
    presenter's recorded words, and any supplied answer, without a private prompt. *)

type t = private {
  lines : Radio_store_piece.kept list;
  opening : Yojson.Safe.t;
  previous : Yojson.Safe.t;
  private_replies : string list;
}

val for_invitation :
  Radio_store_database.t -> delivery:bool -> preparing_for:string option ->
  waiting:Radio_store_piece.kept list ->
  ready:(Radio_store_piece.kept -> (bool, string) result) ->
  Radio_store_ask.kept -> (t, string) result
(** For an invitation already admitted by the station. Supply the
    authenticated guest only for a question still open for preparation.
    [waiting] is the channel's current queue in playout order. [ready]
    checks the slot and available recording. A delivery includes voices
    only and omits summaries already in the transcript. [private_replies]
    names precisely the guest's unpublished answers in the resulting window. *)
