(** An editor's decision on a script. Only an invitation attested by
    the host can name the revision. A decision grants no shelf access. *)

type request
val request :
  grant:string option -> Yojson.Safe.t -> (request, Radio_store_command.trouble) result

type desk = {
  inputs : Radio_store_script_pages.inputs;
  prepared : bool; (** The station's current review_prepared_replies setting. *)
  passage : Radio_store_script.kept -> string -> (Radio_store_briefs.passage option, string) result;
  (** Resolve the exact excerpt under the present assignment and rights. *)
  origin : Radio_store_script.kept -> Radio_store_copy.song ->
    (Radio_store_copy.offer option, string) result;
  (** Include the original offers and the current links to this recording. *)
}

val needs_note : prepared:bool -> Radio_store_copy.t -> bool

val source_checked :
  Radio_store_copy.t -> decision:Radio_scripts_laws.decision -> verified:bool -> feedback:string option -> bool
(** A wire edition or cited panel opening needs a fresh source check
    on approval. An earlier review cannot supply the editor's evidence. *)

val independent : editor:string -> Radio_store_copy.offer option -> bool
(** Recheck this at recording time with the then current curators. *)

val invoke :
  Radio_store_database.t ->
  load:(Radio_store_database.t -> at:float -> (desk, Radio_store_command.trouble) result) ->
  actor:string option -> now:(unit -> float) -> mark_effect:(unit -> unit) ->
  fits:(Yojson.Safe.t -> bool) -> request ->
  (Yojson.Safe.t * Radio_store_script.kept, Radio_store_command.trouble) result
(** The writer owns the invitation, current copy, verdict, return
    notice and whole reply. Only after success should the caller wake
    delivery or make the accepted revision due for recording. An approval
    is durable before audio exists. Never expose the private [kept] row. *)
