(** What one call of a Keeper tool does, and whose text its result brings into
    the session: RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.4.

    This module answers for the tools a handler tells apart by a closed
    vocabulary: the tool's name, or a typed field of its input.
    {!Keeper_tool_effect} answers for every handler and uses these. Adding a
    constructor to one of the vocabularies is a compile error here. *)

type 'a known =
  | Before_call of 'a
      (** The tool's name, its input and the turn decide it before the call. *)
  | At_handler
      (** Only the handler can say: it resolves where the call lands, or the
          rows it read name their writers. *)

type t =
  | Known of
      { effect_kind : Outside_text_laws.effect_kind known
      ; writers : Outside_text_writer.identity list known
      }
  | Unresolved
      (** A name the handler's vocabulary does not have, or an input the tool
          cannot read: [Writes_outside] with [{Unknown}] (§3.4). *)

val kind : t -> Outside_text_laws.effect_kind
(** The kind known before the call. A call that only its handler can place, and
    one the vocabulary does not have, are [Writes_outside]. *)

(** {1 Kinds that a handler asks the Gate with}

    These handlers ask the Gate themselves, where they hold no descriptor.
    {!Keeper_tool_effect} takes the kind of the tool from here too, so an
    outside-text rule and a tool cable go by one kind of one call. *)

val runs_command : Outside_text_laws.effect_kind
(** [Tool_execute]. *)

val queries_code : Outside_text_laws.effect_kind
(** [Tool_keeper_code_query_dispatch], when it starts a language server. *)

val asks_language_server : Yojson.Safe.t -> bool
(** Whether a [keeper_code_query] call names a [question]. The handler starts
    a language server for such a call and for no other. *)

val code_query : Yojson.Safe.t -> Outside_text_laws.effect_kind
(** {!queries_code} for a call that {!asks_language_server}. A name or a
    file's outline is read the way [Tool_search_files] reads: no code of the
    project runs. *)

val writes_file : Outside_text_laws.effect_kind
(** [Tool_edit_file], [Tool_write_file] and [Tool_ide_annotate]. *)

val starts_thread : Outside_text_laws.effect_kind
(** [Tool_surface_start_thread]: a new thread is a new conversation. *)

val reads_image : Outside_text_laws.effect_kind
(** {!image_read}: the operator's own reader sees the image. *)

(** {1 Tools a handler tells apart by name}

    Each takes the name the handler receives, the descriptor's internal
    name. *)

val keeper : string -> t
(** [Tool_masc_keeper_dispatch]: {!Keeper_tool_name.t}. *)

val task : string -> t
(** [Tool_task_dispatch]: {!Keeper_tooling.Name.t}. *)

val masc_task : string -> t
(** [Tool_masc_task_dispatch]: {!Tool_name.Task_name.t}. *)

val board : string -> t
(** [Tool_board_dispatch]: {!Tool_name.Board_name.t}. *)

val workspace : string -> t
(** [Tool_masc_workspace_dispatch]: {!Tool_schemas_workspace_core.operation},
    then {!Tool_name.Goal_name.t}. *)

val file : string -> t
(** [Tool_masc_file_dispatch]: {!Tool_name.File_name.t}. *)

val plan : string -> t
(** [Tool_masc_plan_dispatch]: {!Tool_schemas_misc.plan_operation}. *)

val run : string -> t
(** [Tool_masc_run_dispatch]: {!Tool_schemas_run.operation}. *)

val agent : string -> t
(** [Tool_masc_agent_dispatch]: {!Tool_schemas_agent.operation}. *)

val agent_timeline : string -> t
(** [Tool_masc_agent_timeline_dispatch]: {!Tool_schemas_agent_timeline.operation}. *)

val schedule : string -> t
(** [Tool_masc_schedule_dispatch]: {!Tool_schemas_schedule.action}. Making or
    changing a schedule is [Persists]; scheduling a Lane action is
    [Writes_outside]. *)

val fork : string -> t
(** [Tool_keeper_fork_dispatch]: {!Tool_schemas_fork.action}. *)

val check : string -> t
(** [Tool_keeper_check_dispatch]: {!Tool_schemas_check_run.action}. *)

val wiki : string -> t
(** [Tool_masc_wiki_dispatch]: {!Tool_schemas_wiki.operation}. *)

val voice : string -> t
(** [Tool_voice_dispatch]: {!Keeper_tool_voice_runtime.voice_command}. Speaking
    reaches whoever hears the host or the dashboard: [Posts_elsewhere]. A clip
    keeps an attachment to send later: [Persists]. Listening records the
    host's microphone: [Writes_outside]. *)

val misc : Keeper_tool_descriptor.t -> Yojson.Safe.t -> t
(** [Tool_masc_misc_dispatch]: {!Tool_schemas_misc.misc_operation}, and for
    some of its tools the input: Lane updates and the play room by their typed
    request, Lane evidence by the descriptor's read-only judgment of the
    input. [masc_ask] is [At_handler] in kind: the handler resolves where the
    question goes. A Lane read is [At_handler] in writers: the handler names
    the Add-ons whose text it shows. *)

(** {1 Tools a handler tells apart by input} *)

val peer_artifact : Yojson.Safe.t -> t
(** [Tool_peer_artifact]: {!Keeper_peer_artifact_request.t}. A file sent to a
    shared host folder is [Posts_elsewhere]; one kept by this Keeper is
    [Persists]. *)

val artifact_draft : Yojson.Safe.t -> t
(** [Tool_artifact_draft]: {!Keeper_artifact_draft.Action.t}. Publishing puts
    the document where people open it: [Posts_elsewhere]. *)

val artifact_publish : Yojson.Safe.t -> t
(** [Tool_artifact_publish]: [Posts_elsewhere]. The answer quotes the document:
    the Keeper's own text, or a stored file's, whose writer is unknown. *)

val browser_act : Yojson.Safe.t -> t
(** [Tool_browser_act]: {!Browser_lane.Action.t}. Opening a tab, going back or
    forward, reloading and uploading are requests to addresses the page or
    the model chose: [Sends_to_network]. Cookies, emulation, request blocking,
    dialogs, closing a tab and finishing a Space change the browser's state:
    [Writes_outside]. *)

val image_read :
  file_writers:(path:string -> cwd:string option -> Outside_text_writer.identity list known) ->
  Yojson.Safe.t ->
  t
(** Reading or analysing one image. A sandbox image
    ({!Keeper_image_source.sandbox_path}) is a file like any other a tool
    reads there: [file_writers] says whose, from its path.
    A stored attachment may be one a connector received, and the attachment
    store keeps no sender, so any other input is [Unknown_writer]. *)

(** {1 Tools of one kind wherever they are reached} *)

val web_search : t
val web_fetch : t
val browser_read : t
(** Listing the tabs or reading a page. *)

val browser_goto : t
val browser_session : t
val browser_interact : t
