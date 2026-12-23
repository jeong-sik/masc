
(** Public keeper MCP tools. *)

type 'a context = 'a Keeper_types_profile.context = {
  config : Workspace.config;
  agent_name : string;
  sw : Eio.Switch.t;
  clock : 'a Eio.Time.clock;
  proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option;
  net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option;
  publication_recovery_provider :
    Keeper_publication_recovery_availability.provider;
}

type tool_result = Keeper_types_profile.tool_result

val schemas : Masc_domain.tool_schema list

(** Keeper tools for a caller outside a Keeper's own turn: an MCP client, an
    HTTP route, the dashboard. [ctx.agent_name] names that caller, so a
    masc_keeper_msg or masc_keeper_delegate it submits is never recorded as a
    Keeper's and keeps the tool approval gate. A Keeper's own turn reaches
    the same tools through [Keeper_dispatch_ref]. *)
val dispatch :
  ?invocation_ref:Tool_invocation_ref.t ->
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  ?keeper_caller:Keeper_access.caller ->
  _ context ->
  name:string ->
  args:Yojson.Safe.t ->
  tool_result option

type list_error =
  | List_rejected of string  (** An argument the list does not take. *)
  | Roster_unavailable of string  (** The Keeper census could not be read. *)

(** One list answer. [portrait] reads the response's equipment ledger once,
    on first use. *)
type 'page list_answer = {
  page : 'page;
  portrait : string -> Keeper_portrait_equipment.reading;
  cache_bypassed : bool;
}

type list_request = {
  fresh : bool;
  named : Keeper_id.Keeper_name.t option;
  limit : int;
}

(** One Keeper's whole row and the response's portrait reader. *)
type keeper_answer = {
  keeper_row : Keeper_roster_row.row;
  keeper_portrait : string -> Keeper_portrait_equipment.reading;
}

(** Lists the Keepers once and gives the reader of one Keeper's row: the row a
    detailed list gives the name, or [None] when the list gives it no row. The
    reader reads the row each time it is called; nothing is cached. [Error]
    carries why the Keeper census could not be read. *)
val observer_keepers :
  ?candle:Candle_observe.t Lazy.t ->
  config:Workspace.config -> unit ->
  (Keeper_id.Keeper_name.t -> keeper_answer option, string) result

(** The detailed page {!observer_list} answers for [detailed = true].
    [Error] carries why the Keeper census could not be read. *)
val observer_detailed_page :
  ?candle:Candle_observe.t Lazy.t ->
  ?offset:Keeper_roster_page.offset ->
  instance:string -> config:Workspace.config -> list_request ->
  (Keeper_roster_row.detailed list_answer, string) result

(** Read the Keeper list for an HTTP observer's captured workspace. Its
    projection cache belongs to that instance, including after a replacement
    at the same filesystem path. [offset] continues the detailed name census
    without using or replacing the first-page cache. *)
val observer_list :
  ?candle:Candle_observe.t Lazy.t ->
  ?offset:Keeper_roster_page.offset ->
  instance:string -> config:Workspace.config -> Yojson.Safe.t -> tool_result

(** Internal async-message entry point for adapters whose authenticated
    submission principal differs from the target turn's [ctx.agent_name].
    [submitted_by] is trusted boundary context, never model input. It names
    the caller and never makes the message a Keeper's, as {!dispatch}. *)
val dispatch_keeper_msg
  :  submitted_by:string
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> _ context
  -> message:Keeper_invocation_contract.direct_message
  -> tool_result

(** Submit through the same resolution and preflight as [dispatch_keeper_msg],
    returning the canonical Keeper name and the Owner's durable acceptance.
    Adapters serialize that receipt at their own response boundary. *)
val submit_keeper_msg
  :  submitted_by:string
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> _ context
  -> message:Keeper_invocation_contract.direct_message
  -> (string * Keeper_operation_inventory.operation_acceptance, tool_result) result

module For_testing : sig
  val reset_keeper_list_cache : unit -> unit
  val keeper_list_cache_entry_count : unit -> int
  val cached_keeper_list_data :
    key:string -> ttl_s:float ->
    (unit -> Keeper_roster_row.short_body Keeper_roster_row.page) ->
    Keeper_roster_row.short_body Keeper_roster_row.page
  val invalidate_keeper_list_cache : unit -> unit

end

val dispatch_keeper_msg_stream_admitted :
  operation_id:Keeper_chat_operation.Operation_id.t ->
  admission_token:Keeper_turn_dispatch_authority.token ->
  ?on_text_delta:(string -> unit) ->
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_tool_stream_observation:
    (Keeper_hooks_agent_core.tool_stream_observation -> unit) ->
  ?on_tool_result_ready:(tool_call_id:string -> turn:int -> planned_index:int -> execution_id:Ids.Execution_id.t -> is_error:bool option -> unit) ->
  ?approval_gate:Keeper_tool_approval_gate.t ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  chat_writer:Keeper_chat_writer.t ->
  _ context ->
  message:Keeper_invocation_contract.direct_message ->
  input_speaker:Keeper_input_speaker.t ->
  input_writers:Outside_text_writer.identity list ->
  input_marker:Keeper_input_marker.t ->
  Keeper_turn.dispatch option
(** The typed failure travels with the tool result: the server
    reads the cause as a value instead of re-reading the message it wrote. *)
