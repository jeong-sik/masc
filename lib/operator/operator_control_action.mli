(** Operator_control_action — operator action helpers.

    Layered between {!Operator_control_snapshot} (state-readonly) and
    {!Operator_control} (exposed dispatcher).  Adds:

    - the closed {!action} type, and {!action_request} with its parsers.
    - {!generate_confirm_token} (collision-retry with exponential
      backoff).
    - {!preview_of_action} for UI confirmation panes.

    {b Include runtime:} starts with [include Operator_control_snapshot]
    so {!Operator_control}'s [include] propagates the snapshot
    surface (notably the [\\'a context] type) through. *)

include module type of struct
  include Operator_control_snapshot
end

(** {1 Action request} *)

(** An action with what it needs to run. {!action_request_of_args} reads one
    from a request and {!action_request_of_pending_confirm} from a stored
    entry, by one rule. *)
type action =
  | Broadcast of { message : string }
  | Task_inject of
      { title : string
      ; priority : int
      ; description : string
      }
  | Keeper_message of
      { keeper : Keeper_id.Keeper_name.t
      ; message : string
      }
  | Keeper_probe of Keeper_id.Keeper_name.t
  | Keeper_recover of Keeper_id.Keeper_name.t

type action_request = {
  actor : string;
  action : action;
}
(** Parsed operator action — output of {!action_request_of_args}. Its target
    type is {!Operator_action_catalog.target_type} of {!catalog_action} and is
    not carried here. *)

val catalog_action : action -> Operator_action_catalog.t

val action_target_id : action -> string option
(** The Keeper an action addresses; [None] for one that addresses the
    workspace. *)

val action_payload : action -> Yojson.Safe.t
(** The payload the action was read from, with the defaults filled in. Reading
    it again gives the same action. *)

val generate_confirm_token :
  clock:_ Eio.Time.clock -> Workspace.config -> (string, string) result
(** [generate_confirm_token ~clock config] returns a 36-char token
    of the form ["opc_" ^ <32-char-token-suffix>].  Handles
    collisions:

    - 10 retry attempts.
    - Exponential backoff: 1ms -> 2ms -> 4ms -> ... -> ~512ms.
    - On exhaustion: [Error "failed to generate unique confirm token
      after 10 attempts (...)"] including the current pending-confirm
      count (operator-actionable diagnostic). *)

type actor =
  | Actor_name of string
  | Browser_operator of string

val resolved_actor : ?actor:actor -> 'a context -> string * Workspace_hooks.operator_actor_source
(** Resolves the actor name and the origin the caller proved. A context
    without a supplied actor uses its existing actor name and has no
    browser provenance. The request body is never read. *)

val action_request_of_args :
  actor:string ->
  Yojson.Safe.t ->
  (action_request, string) result
(** [action_request_of_args ~actor args] parses an
    [action_request] from raw JSON.  [action_type] is trimmed, lowercased
    and looked up in {!Operator_action_catalog}: an empty value is
    [Error "action_type is required"], any other unknown value
    [Error "unsupported action_type: <value>"].  [target_type] may be absent
    or name the action's own target type; a value outside the operator
    target-type set is the canonical target validation error, and a valid
    one the action does not address is
    [Error "invalid target_type for <action_type> (expected <expected>)"].
    [target_id] names a Keeper for an action that addresses one, and is refused
    for one that addresses the workspace. [payload] holds the fields of its
    {!action} and no other; a missing, unknown, blank or mistyped field is an
    [Error] that names it, and so is a [priority] outside 1 to 5. *)

val action_request_of_pending_confirm :
  pending_confirm -> (action_request, string) result
(** The request a stored pending confirm stands for.  The store only holds
    entries whose [action_type] is in the catalog, but does not read their
    payload: [Error] is for one that is not the payload of its action. *)

val preview_of_action : action_request -> Yojson.Safe.t
(** [preview_of_action r] renders a JSON preview for UI
    confirmation panes.  Schema:

    {[
      {
        "actor": <string>,
        "action_type": <string>,
        "target_type": <string>,
        "target_id": <string|null>,
        "payload": <object>  (* {!action_payload}: what will run *)
      }
    ]} *)
