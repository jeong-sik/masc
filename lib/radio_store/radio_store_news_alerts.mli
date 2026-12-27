(** Direct submissions to the newsroom. The feeds have their own
    editions and are handled separately by the news desk. *)

val add :
  Radio_store_database.writing -> Radio_store_clock.context -> outputs:string list ->
  kind:Radio_news_laws.kind -> actor:string option -> title:string -> body:string ->
  ?spoken:string -> priority:int -> unit ->
  (Radio_store_story.kept * string list, string) result
(** After the command has authorized the writer, store the story and
    its notices together, including submissions to an inactive channel.
    [None] identifies an operator submission, independently of any
    participant named "operator". The current presenter comes first. Announce
    the returned names only after commit. This does not put words on air. *)

val check :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  outputs:string list -> (Radio_store_recipients.decision, string) result
(** Only for a direct submission, after the news desk defers to the
    owner. Use the current roster and outputs at reservation time. *)
