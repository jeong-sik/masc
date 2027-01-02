(** The private script shelf. The trusted port supplies [actor] and
    [grant]. An editor's invitation opens one revision. A decision
    returned to the author still requires current participation and
    can only identify that author's own script. *)

module Script = Radio_store_script
type request

val request :
  grant:string option -> Yojson.Safe.t -> (request, Radio_store_command.trouble) result
(** Reject a delivery id without the identical host-verified grant. *)

type inputs = {
  current : Script.kept -> (bool, string) result;
  (** A draft on the current programme for the authorized speaker. *)
  usable : Script.kept -> (bool, string) result;
  (** A delivered revision may be read now. Check the current programme,
      invitation or queue clearance, including withdrawal and expiry. *)
  refusal : Script.kept -> string option;
  (** Most recent recording refusal for this exact revision only. *)
}

val invitation :
  Radio_store_database.t -> inputs -> actor:string -> Radio_store_command.delivery ->
  (Script.kept option, Radio_store_command.trouble) result
(** Reading and judging use the same current invitation and programme
    order. An author's returned decision is never an editor invitation. *)

type detail = private {
  kept : Script.kept;
  reader : string option; (** Identity admitted on this same request. *)
  invited : bool; (** Verified invitation to an editor other than the author. *)
  latest : bool; (** No earlier-version cursor. *)
}

type context = {
  inputs : inputs;
  authored_guidance : string;
  (** The station supplies the authored passage of its tool guide. Only a
      participant listing their own scripts receives this guidance. *)
  previous : Script.kept -> Script.version -> string -> (Yojson.Safe.t option, string) result;
  (** Recheck any referenced exchange against the guest's present consent. *)
  more : detail -> (Radio_store_fields.fields, string) result;
  (** Current material for this reader. Cannot replace any recorded field. *)
}

val read :
  Radio_store_database.t ->
  load:(Radio_store_database.t ->
        (Radio_station.Config.t * context, Radio_store_command.trouble) result) ->
  installation:string -> actor:string option -> fits:(Yojson.Safe.t -> bool) ->
  request -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** The authenticated reader, current roster, delivery, history and
    additional material share one read transaction. [load] supplies
    the effective roster including temporary channels. Measure whole
    revisions with their continuation cursor. An editor invitation
    still gives no access to earlier revisions. *)

val by_id :
  Radio_store_database.t -> actor:string option -> string ->
  (Script.kept, Radio_store_command.trouble) result
(** The author's own script or an operator lookup. Use after checking
    the station roster in this transaction. An invitation cannot expand
    this lookup. *)

val pending :
  Radio_store_database.t -> channel:string -> host:string ->
  current:(Script.kept -> (bool, string) result) -> refusal:(Script.kept -> string option) ->
  (Yojson.Safe.t option, string) result
(** Inside the authenticated presenter's status read. Only their first
    current host draft, excluding guest replies and news. *)

val summary :
  Radio_store_database.t -> refusal:(Script.kept -> string option) -> Script.kept ->
  (Yojson.Safe.t, string) result
(** Return a single summary after an authorized operation. *)

val after_change :
  Radio_store_database.t -> fits:(Yojson.Safe.t -> bool) ->
  refusal:(Script.kept -> string option) -> Script.kept ->
  (Yojson.Safe.t, Radio_store_command.trouble) result
(** Inside the writer. A summary that cannot be returned aborts the change. *)

val correction : Script.correction -> Yojson.Safe.t
