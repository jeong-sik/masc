(** Optional Lane Add-on views and asynchronous lifecycle operations.
    Read handlers never wait for an observation worker. *)
val add_routes : sw:Eio.Switch.t -> clock:float Eio.Time.clock_ty Eio.Resource.t -> Http_server_eio.Router.t -> Http_server_eio.Router.t

val decode_body : string -> (Yojson.Safe.t, string) result
val action_status_response :
  config:Workspace.config -> access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller ->
  (string * string) list ->
  (Httpun.Status.t * Yojson.Safe.t, Lane_addon_operation.error) result
(** Only an authorized, successful read of a binding after a missing receipt
    returns [lane_action_not_recorded], with all three request coordinates. *)

type operator_request =
  | Describe_worker of { instance_id : string; expected_incarnation : string }
  | Invoke_worker of { instance_id : string; expected_incarnation : string; arguments : Yojson.Safe.t }
  | Invoke_installation of { installation_id : string; addon_id : string; arguments : Yojson.Safe.t }
      (** Whichever worker serves this installation now ({!Lane_addon_tool_call.call_installation}). *)
val decode_operator_request : string -> (operator_request, unit) result
(** Closed private request envelope. Parse errors carry no request text. *)

(** {2 Installation questions}

    The wire of [GET /api/v1/lane-addons/asks] and
    [POST /api/v1/lane-addons/ask-answer], exposed so the TUI's decoders are
    checked against what this server writes. *)

val installation_ask_json :
  ?target:Lane_addon_host_cycle.question_target ->
  declaration_id:string -> string * (Lane_addon_asks.ask * Keeper_ask.resolution) -> Yojson.Safe.t

val decode_ask_answer :
  string -> (string * string * (string * Keeper_ask.response) list * string option, string) result
(** The answer body: exactly [declaration_id], [ask_id], [answers] and an
    optional [session_id]; any other field is refused. *)

val ask_answer_recorded_json :
  declaration_id:string -> ask_id:string -> answer_count:int ->
  told:(Keeper_id.Keeper_name.t * (unit, string) result) option -> Yojson.Safe.t
(** [told] is null for a question asked for nobody in particular, else
    [{"keeper", "delivered": true}] or
    [{"keeper", "delivered": false, "detail"}]. *)

val ask_answer_failure_response :
  ask_id:string -> Lane_addon_asks.answer_failure ->
  [> `Bad_request | `Conflict | `Internal_server_error | `Not_found ] * Yojson.Safe.t
val decode_slice_query : (string * string) list -> (Yojson.Safe.t, string) result

val decode_inspect_query :
  (string * string) list -> (Lane_addon_operation.operation * Yojson.Safe.t, string) result

(** A spectator's last mark: the change count it read and the incarnation it
    read it under. *)
type since = { count : int; incarnation : string }

val decode_live_query :
  (string * string) list -> (Machine_lane.t * since option, string) result
(** [source_kind] (required), read as the machine whose screen it captures
    ([msx_capture], [dos_capture]), and [since] with [incarnation] (optional, always
    together: a nonnegative decimal change count and the incarnation it was
    read under). A kind with no screen ([snapshot_file], [lane_output],
    [browser_document]), an unknown kind, an unknown or repeated parameter, a
    [since] that is not decimal digits, and [since] or [incarnation] alone are
    errors. *)

(** What a live read can say from the published mark alone. *)
type live_answer =
  | Answered of Yojson.Safe.t
      (** No machine, or a [since] that still names the current mark
          ([state] ["unchanged"]). *)
  | Needs_locked_read
      (** The mark moved, no [since] was given, or the machine is running:
          the frame has to be copied under the machine lock. *)

type screen_publication = since Machine_live_publication.t
val answer_from_publication :
  Machine_lane.t -> since:since option -> screen_publication -> live_answer
(** Both machine kinds use the same rule: [Running] always needs a locked read,
    even when its last published mark equals [since]. *)

type stream_sample =
  | No_machine of string
  | Unchanged
  | Superseded
  | Frame of { mark : since; event : string }

val stream_sample :
  config:Workspace.config -> Machine_lane.t -> since:since option ->
  (stream_sample, string) result
(** The latest completed observation as an SSE [machine_frame] event, sharing
    the live read's cache and authorization-independent publication boundary.
    No attached worker or an unloaded machine yields [No_machine]. [since]
    identifies the last frame delivered, and [None] requests the latest frame
    even if it was seen on another connection. [Superseded] means a different
    observation became current during the read and should be sampled again. *)

val query_fields : Httpun.Request.t -> (string * string) list
(** Preserve repeated query values so both transports reject duplicates. *)

val package_catalog_payload : Mcp_server.server_state -> (string * string) list ->
  (Yojson.Safe.t, string) result
val package_preview_payload : access:Lane_addon_sources.access ->
  Mcp_server.server_state -> (string * string) list -> (Yojson.Safe.t, string) result
(** Shared H1/H2 payloads. The transport applies its read-auth gate before
    calling these filesystem readers. The catalog asks the engine about each
    container package's pinned image only for [images=check]; with no
    parameter its rows carry no [image] field. The preview opens only what
    [access] may name ({!Lane_addon_manifest.resolve_for_preview}). *)

val live_workspace_precondition :
  config:Workspace.config -> (string * string) list ->
  ((string * string) list, [ `Bad_request | `Conflict ] * string) result
(** The optional [expected_base_path] and [expected_masc_root] pair of a live
    read. Absent, the fields are returned unchanged. Present and equal to this
    workspace, they are removed. A different workspace is a [`Conflict] and a
    lone or malformed one a [`Bad_request]; the read is not served in either
    case. *)

val asks_payload :
  config:Workspace.config -> reader:Lane_addon_visibility.reader -> include_resolved:bool -> (Yojson.Safe.t, string) result
(** [GET /api/v1/lane-addons/asks] shows questions within both the current
    installation's and the original question's audience. They are grouped
    by declaration id and ordered as asked, with the
    Keeper question and resolution wire form. Only open questions unless
    [include_resolved]. Only the operator receives study addresses.
    [keeper] is null, or the Keeper the package asks for: [{"name", "called"}],
    with the [detail] why the answer goes to the package alone when [called] is
    false. *)

val handle_asks : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Return the list above. Only operators may supply [declaration_id] with
    optional [ask_id] for just the study address and resolution state.
    The scoped response never includes question or answer bodies. Both forms
    accept the {!live_workspace_precondition} pair. *)

val handle_ask_answer :
  principal:Authz_types.Principal.t -> pat_binding:Authz_types.Pat_binding.t ->
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** [POST /api/v1/lane-addons/ask-answer] after its admin gate. The body is
    [declaration_id], [ask_id], [answers] and an optional [session_id]; the
    responder is the Dashboard surface with [principal]. A missing question is
    404, one already answered or withdrawn is 409 with the recorded state,
    answers that do not fit the questions are 400 with every reason. A
    recorded answer to a question asked for a Keeper is then sent to that
    Keeper ({!Server_lane_addon_ask_keeper.tell}); one that did not reach it
    is still 200, and [told] says why. *)
