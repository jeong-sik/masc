(** Host-to-worker control envelope. This travels on an unexported control tool,
    never in the model's arguments. It is trusted only on the host-owned stdio
    connection, not as an authentication scheme for a public worker endpoint. *)
type principal = Keeper of string | Authenticated_agent of string | Host_actor of string | Operator | Anonymous
(** [Host_actor] is identity admitted by a host HTTP authorization boundary,
    including explicitly allowed token-less local attribution. It conveys no
    Keeper-private installation access. *)
type host_refusal = Rejected of string | Unavailable of string
  | Activity_disabled of string | Activity_unobserved of string
type dispatch_check = unit -> (unit, host_refusal) result

type admission =
  | Controller of Machine_controller_contract.admission
  | Webhook_recipient of string
  | Checked_webhook_recipient of {event_id:string; recheck:dispatch_check}

val stored_file_marker : string
val stored_file_mark : max_bytes:int -> string * Yojson.Safe.t
(** What a package adds to a string in the schema of an exported tool whose value
    names a stored file. [max_bytes] bounds all files together that one call
    names there: a list can name several. *)

type file = { mime_type : string; bytes : string }
(** A stored file that the host read for the Keeper that calls. *)

type sent_files
val no_files : sent_files
val files_to_send : (string * file) list -> sent_files
(** Each file under the reference that the arguments name it with. The bytes
    are written as base64 here, so a large file is a host thread's work. *)

type t = private { tool : string; arguments : Yojson.Safe.t; principal : principal;
  controller : Machine_controller_contract.admission option;
  webhook_event_id : string option;
  files : (string * file) list;
  model : string option }
(** [files] holds what the marked arguments of this call name, and nothing
    else: the arguments keep the reference, and a worker finds the file under
    it. It has no other way to a stored file. [model] comes only to a worker
    that asks for it ({!asks_for_caller_model}). *)
val webhook_input_schema : Yojson.Safe.t -> (Yojson.Safe.t option, string) result
(** [Some schema] is the input contract without the single root recipient
    marker. An absent marker gives [None]. Malformed markers are refused. *)
val tool_name : string
val operator_tool : string
(** The host's private operator port. Only the host calls it. *)

val to_json_with_admission : admission:admission option -> files:sent_files -> model:string option ->
  tool:string -> arguments:Yojson.Safe.t -> principal:principal -> Yojson.Safe.t
(** [Webhook_recipient event_id] is the host's attestation of delivery to this
    Keeper. A tool argument with the same spelling has no such authority.
    A checked recipient carries a host-local guard through mediation.
    It has the same envelope. The transport must run the guard after
    acquiring the worker mutex and before marking a dispatch.
    [model] goes only to a worker that asks for it ({!asks_for_caller_model}):
    another one may refuse a field that it does not know. *)
val to_json_with_controller : controller:Machine_controller_contract.admission option ->
  tool:string -> arguments:Yojson.Safe.t -> principal:principal -> Yojson.Safe.t
val to_json : tool:string -> arguments:Yojson.Safe.t -> principal:principal -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
val input_schema : Yojson.Safe.t
val caller_model_marker : string
val asks_for_caller_model : Yojson.Safe.t -> bool
(** Whether the input schema of [lane_call] carries exactly one
    [caller_model_marker] of a supported version. The envelope of such a
    worker has [model]: the model that MASC asked the calling Keeper's runtime
    for. It is absent for other callers, and where the runtime's own default
    decides. *)

val actor_label : principal -> string
(** Distinct provenance labels; these are not host account identifiers. *)

(** {1 Observation effects}

    What a call to an exported tool can do to the worker's last observation,
    in the worker's own words on the private [effects_tool] port. MCP
    [readOnlyHint] is a different promise: it says a tool does not modify its
    environment, and a tool can keep that promise while its call still changes
    what the next observation shows. *)
type observation_effect =
  | Reads_only  (** the last observation still shows the worker after the call *)
  | May_change  (** the call may change what the next observation shows *)

val operator_effect : observation_effect -> string * Yojson.Safe.t
(** The private member of an operator reply that {!inspect_operator_reply} reads. *)

val inspect_operator_reply : Yojson.Safe.t -> observation_effect option * Yojson.Safe.t
(** Private operator replies can describe the effect of one invocation. A
    missing, duplicate or unknown declaration gives [None]. Only an explicit
    [Some Reads_only] lets the host omit the post-call observation. The
    client receives the original payload with duplicate markers removed. *)

val effects_tool : string
(** The private port when explicitly opted into and not already named as an
    action or export. It takes no arguments and answers {!effects_to_json}. *)

val effects_marker : string
val effects_input_schema : Yojson.Safe.t
(** Empty arguments with a namespaced, versioned opt-in annotation, the
    [effects_marker]. *)
val supports_effects_tool : Yojson.Safe.t -> bool
(** Whether the input schema contains exactly one supported opt-in marker. *)

val effects_to_json : (string * observation_effect) list -> Yojson.Safe.t
(** [{"tools": {"<tool name>": "reads_only" | "may_change", ...}}]. *)

val effects_of_json : listed:string list -> Yojson.Safe.t ->
  ((string * observation_effect) list, string) result
(** Reads a declaration. A value other than the two names, a tool missing from
    [listed] (the worker's own tools/list), a tool named twice or any other
    shape is an [Error]. A tool left out is not in the result. *)

(** {1 What a call stands for}

    The arguments of a call can name things by numbers that only its worker
    knows. A worker that advertises [explain_tool] with [explain_marker] says
    what they stand for and does nothing of the call. The host asks it before it
    puts such a call to whoever approves it. A refusal says why the call cannot
    be made as it is, and then nobody is asked. *)

val explain_tool : string
(** The private port when explicitly opted into and not already named as an
    action or export. It takes {!to_json} and answers {!explained_to_json}. *)

val explain_marker : string
val explain_input_schema : Yojson.Safe.t
val supports_explain_tool : Yojson.Safe.t -> bool
(** Whether the input schema contains exactly one supported opt-in marker. *)

type window = { app : string; title : string }

type explained = {
  in_words : Yojson.Safe.t;
      (** The arguments, with words where a number tells nobody anything. The same
          call gives the same words as long as they stand for the same. *)
  window : window option;
      (** Where the call goes, as it is now. The title of a window can be another
          one a moment later, so it is not in the arguments. *)
}

val explained_to_json : explained -> Yojson.Safe.t
val explained_of_json : Yojson.Safe.t -> (explained, string) result

(** {1 Calls that take long}

    The host and a worker exchange one message at a time, so a call that the
    worker answers late holds up all the others. A worker that advertises
    [wait_tool] with [wait_marker] may answer a call with {!unfinished} instead
    and go on with it. The host asks after the ticket until the reply is another
    one, and lets the calls that wait in before each of these questions. The
    worker keeps such a question for a moment when the call still goes on, so
    that the host does not ask without a pause. *)

val wait_tool : string
val wait_marker : string
val wait_input_schema : Yojson.Safe.t
val supports_wait_tool : Yojson.Safe.t -> bool
(** Whether the input schema contains exactly one supported opt-in marker. *)

val wait_arguments : int -> Yojson.Safe.t
val ticket_of_arguments : Yojson.Safe.t option -> (int, string) result

val unfinished : int -> Mcp_protocol.Mcp_types.tool_result
val ticket_of_reply : Mcp_protocol.Mcp_types.tool_result -> (int option, string) result
(** [None]: the reply ends its call. *)

type invocation_error = Host_refusal of host_refusal | Transport_error of string

(** Host mediation obtains credential admission before any worker RPC mutex.
    Each RPC is serialized independently. Keep admission through [invoke]; the
    worker rechecks the observed holder atomically before effects. A failed
    snapshot is never an empty controller. Lifecycle callers may use
    [release_controller] under a Play seat lock they already hold. *)
type mediation =
  release_controller:(holder:string -> reason:Machine_controller_contract.holder_departure ->
    (Mcp_protocol.Mcp_types.tool_result, invocation_error) result) ->
  snapshot:(unit -> (string option, string) result) ->
  invoke:(admission option -> (Mcp_protocol.Mcp_types.tool_result, invocation_error) result) ->
  (Mcp_protocol.Mcp_types.tool_result, invocation_error) result
