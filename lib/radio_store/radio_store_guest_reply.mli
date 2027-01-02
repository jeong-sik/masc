(** The decision of the guest invited to a single question. *)

type observation = {
  context : Radio_store_clock.context;
  preparing : bool;
  revision : string option;
  sources : string list;
  can_mix : bool;
  available : string -> (bool, string) result;
}

type desk = {
  current : bool;
  station : Radio_station.Config.t;
  lines : Radio_store_panel_notices.lines;
  observe : Radio_store_ask.kept -> event:string option -> (observation option, string) result;
  (** Use the same on-duty, queue, preview and recording checks as
      the guest inbox. For a delivery supply its exact revision and
      the guest's visible sources from the same transcript. *)
  question : Radio_store_script.kept -> (Radio_store_script_verdict.question, string) result;
  (** What the patch is asked about the answer. It leaves with the draft. *)
  refusal : Radio_store_script.kept -> string option;
}

type request
val request : grant:string option -> Yojson.Safe.t -> (request, Radio_store_command.trouble) result
val id : request -> string

type recording = private {
  form : request;
  actor : string option;
  programme : string;
  item : Radio_store_ask.kept;
  prepared : bool;
  words : string;
  about : Radio_store_copy.answer;
  identity : Radio_store_fields.fields option;
}

type outcome =
  | Record of recording
  | Filed of Yojson.Safe.t
  | Repeated of Yojson.Safe.t
  | Declined of Yojson.Safe.t

val receive :
  Radio_store_database.writing -> desk -> installation:string -> actor:string option -> at:float ->
  finish:Radio_store_retraction.finish -> mark_effect:(unit -> unit) -> fits:(Yojson.Safe.t -> bool) ->
  request -> (outcome, Radio_store_command.trouble) result
(** Run inside [Command.in_one_piece] with a single view of the
    programme. A decline can cancel only the unheard question. Wake
    delivery only after committing [Declined] or [Filed]. [Repeated]
    returns an existing answer draft. [Record] has not queued audio. *)

val recheck :
  Radio_store_database.t -> desk -> installation:string -> actor:string option -> at:float ->
  recording -> (Radio_store_clock.context, Radio_store_command.trouble) result
(** Check before each reader and again in the writer before recording
    the answer. Preserve the original evidence when the question starts
    during synthesis. *)

val receipt :
  recording -> Radio_store_fields.fields -> (Yojson.Safe.t, string) result
(** Attach the channel, question, thread and verified delivery to the
    reply segment fields. Size this response before committing. *)
