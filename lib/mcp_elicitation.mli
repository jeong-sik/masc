(** Server-side confirmation for destructive MCP tool calls.

    When a client calls a tool that [needs_confirmation], the server does not
    execute it. Instead it answers with a Multi Round-Trip
    [resultType = input_required] interim result carrying one
    [elicitation/create] input request and an opaque [requestState].
    The client confirms (or declines) and resumes with the same tool,
    arguments, [requestState], and an [inputResponses] answer. The server
    executes only on an [Accept] answer; [Decline]/[Cancel]/unknown state
    never reach [execute_tool_eio].

    Approval is not a clock decision: time passing alone never turns a
    pending request into an approval. Pending requests live in this
    process until resumed or consumed; a server restart drops them and a
    resume against a forgotten state is refused. *)

type decision =
  | Accept
  | Decline
  | Cancel
(** The user's answer to one elicitation request, as a closed sum. The wire
    strings ["accept"; "decline"; "cancel"] never steer branching directly;
    they decode to this type first. *)

val decision_to_string : decision -> string
val decision_of_string : string -> (decision, string) result

type owner
(** The verified workspace, endpoint profile, caller and client credential
    of a request. [credential] is the id of the session, PAT or service
    credential the gate admitted, not the bearer itself; the pending row keeps
    only its digest. *)

val owner :
  workspace:string -> profile:string -> agent_name:string -> credential:string -> owner

type pending = private {
  id : string;  (** Opaque [requestState] minted by the server. *)
  request_id : string;  (** The single [inputRequests] key for this round. *)
  tool_name : string;
  arguments : Yojson.Safe.t;
  created_iso : string;
  owner : owner;
}
(** One unanswered confirmation. The tool and arguments the client must
    replay verbatim on resume; a resume naming a different tool or
    arguments is refused. *)

val needs_confirmation : string -> bool
(** [true] exactly for the destructive tools this server asks about before
    executing: the operations the owning name vocabularies mark
    [Tool_name.Board_name.is_destructive] or
    [Keeper_tool_name.is_destructive]. A name in no vocabulary is [false]
    (dispatch refuses unknown tools itself). A cleanup whose [dry_run] is
    not false does not ask, although its operation is in the set;
    [evaluate] reads that argument. *)

val confirmation_message : tool_name:string -> string
(** The user-facing question for [tool_name]. *)

val new_pending : owner:owner -> tool_name:string -> arguments:Yojson.Safe.t -> pending
(** Mint a fresh pending confirmation. *)

val pending_for_test : string -> pending option
(** Read-only lookup for tests; production code uses [take_pending]. *)

val input_requests_json : pending -> Yojson.Safe.t
(** The [inputRequests] object carried by the interim result. *)

val decode_responses :
  request_id:string -> Yojson.Safe.t option -> (decision, string) result
(** Validate the [inputResponses] object against the one pending request.
    [None] (a state-only resume), a missing/extra key, or an unknown
    action is an [Error]; nothing here approves by itself. *)

val reset_store_for_test : unit -> unit
(** Drop every pending request. Test seam only. *)

type gate_outcome =
  | Proceed of bool
  (** Run the call. The flag is [true] only when a pending confirmation
      was resumed on an [Accept] answer; callers audit that case. *)
  | Ask of pending
  (** Minted and registered a confirmation; answer [input_required]. *)
  | Refuse of { message : string; decision : decision option }
  (** Do not execute. [decision] names the user's decline/cancel when the
      refusal came from an answer; [None] covers capability, unknown
      state, call mismatch, and malformed answers. *)
  | Forbidden of Masc_domain.masc_error
  (** Do not execute, and do not ask: the caller may not run this tool. *)

val evaluate :
  stateless:bool ->
  supports_form_elicitation:bool ->
  authorization:(unit, Masc_domain.masc_error) result ->
  owner:owner option ->
  tool_name:string ->
  arguments:Yojson.Safe.t ->
  request_state:string option ->
  input_responses:Yojson.Safe.t option ->
  gate_outcome
(** The pre-execution verdict for one [tools/call].

    [stateless=false] (a pre-Multi Round-Trip request) never elicits:
    there is no wire for the answer. On the stateless protocol the verdict
    is [Proceed false] for non-destructive calls, including dry-run cleanup,
    with neither continuation field, [Ask] for a first call
    to a destructive tool, and on resume only an [Accept] matching the
    pending call [Proceed true]. Every other resume is [Refuse], and a
    stateless client without form capability or an authenticated owner
    gets [Refuse]. Only a resume with the same owner can consume its
    pending confirmation.

    [authorization] is whether the caller may run [tool_name]. It is read only
    for a call that needs confirmation, before anything else about it: an
    [Error] is [Forbidden], and a pending confirmation is left as it was.
    [Ok] grants nothing; the executor checks the permission again. *)
