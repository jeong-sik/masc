(** producer-typed turn outcome.

    The keeper reply payload declares at the write boundary whether its
    [reply] text is model output ([Visible_reply]), absent from the
    visible surface ([No_visible_reply]), a continuation boundary
    ([Continuation_checkpoint]), a stalled operation that saved nothing and
    goes back to the queue to run again from its input ([Input_restart]),
    or a completed terminal external delivery ([Terminal_effect_settled]).
    Consumers (lane persistence, stream terminal, direct-reply surface,
    dashboard) match on the decoded variant; control state is never
    synthesized into assistant prose.

    [Input_restart] says nothing to the person who asked. No progress was
    kept, so a status that the work was saved would be untrue, and one such
    status per attempt piles up under the same message. The answer, or the
    operation's failure once its restarts run out, is what reaches them.

    No turn produces [Awaiting_gate_approval]. A Gate deferral used to end
    the turn and that ending was this outcome; the deferral now parks the call and lets the turn keep
    running, so a parked call is said on an approval lifecycle row
    ({!Keeper_approval_lifecycle.Approval_requested}) instead. The variant stays
    because chat lanes written before that change carry its label on
    disk and the store is append-only. {!of_label} is the only way back
    in, and both of its callers reject an unknown label rather than
    skipping the row, so dropping the variant would turn those rows into
    decode failures rather than retiring them. *)

(** Re-export the same closed set as the extracted connector plan. *)
type t = Connector_laws.turn_outcome =
  | Visible_reply
  | Continuation_checkpoint
  | Input_restart
  | Terminal_effect_settled
  | Awaiting_gate_approval
  | No_visible_reply

val equal : t -> t -> bool

val to_label : t -> string
(** Closed wire labels: ["visible_reply"] / ["continuation_checkpoint"] /
    ["input_restart"] / ["external_effect_completed"] / ["external_effect_pending"] /
    ["no_visible_reply"].

    Two constructors were renamed to what their outcome is while their
    labels stayed where readers already look — the dashboard decoder, the
    cross-language parity test that reads these strings out of this file,
    and the chat lanes that hold them on disk.
    [Terminal_effect_settled] keeps ["external_effect_completed"]: a
    terminal tool finished delivering the reply, which has nothing to do
    with the Gate. [Awaiting_gate_approval] keeps
    ["external_effect_pending"]: what the turn was waiting for was an
    operator's answer at the Gate. *)

val of_label : string -> t option
(** Inverse of {!to_label}; [None] on any other string. *)

val wire_key : string
(** JSON field name carrying the label in the keeper reply payload:
    ["turn_outcome"]. *)

val turn_ref_wire_key : string
(** JSON field name carrying the turn's join key in the keeper reply
    payload: ["turn_ref"].  Shared by the producer
    ({!Keeper_turn} reply_json) and the consumer
    ({!turn_ref_of_reply_payload}) so the wire name cannot drift. *)

val of_result_surface : response_text:string -> Runtime_agent.stop_reason -> t
(** Classify the reply-surface contract for a completed keeper run.
    [Completed] with blank [response_text] is [No_visible_reply], not
    [Visible_reply].  This keeps hidden read-only/tool-only runtime turns
    from being reported as user-visible replies while preserving the
    explicit continuation checkpoint outcome for control-yield stops.
    No stop reason maps to [Awaiting_gate_approval]; see the header for
    why that variant is still decodable. A runtime execution-limit
    observation does not create a MASC lifecycle gate. *)

type decode_error =
  | Payload_missing
  | Payload_not_object
  | Turn_outcome_missing
  | Turn_outcome_duplicate
  | Turn_outcome_not_string
  | Turn_outcome_unknown of string

val decode_error_to_string : decode_error -> string

val of_reply_payload : Yojson.Safe.t option -> (t, decode_error) result
(** Decode the required current [turn_outcome] contract. Missing, malformed,
    duplicate, or unknown values are explicit errors; there is no legacy
    visible-reply default. *)

val turn_ref_of_reply_payload : Yojson.Safe.t option -> Ids.Turn_ref.t option
(** Decode the turn's join key ([turn_ref_wire_key]) from a parsed keeper
    reply payload.  Parse, don't repair: absent payload,
    absent field, or a malformed value all decode to [None]
    ([Ids.Turn_ref.of_string] never raises).  The server stamps the
    result on the persisted chat row via {!Keeper_chat_store.append_turn}
    [?turn_ref]. *)
