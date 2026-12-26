(** Host-known source of one admitted direct operation. This observation names
    the original operation and its input source; it grants no
    permission and does not change the request body, message role, attribution
    metadata or checkpoint history. *)
type t

val of_admitted_input :
  operation_id:Keeper_chat_operation.Operation_id.t ->
  speaker:Keeper_input_speaker.t ->
  input_marker:Keeper_input_marker.t ->
  t
(** Keeper identity was already matched against the registry by the producer.
    Owner becomes [local_request], never an authenticated operator claim.
    Owner_account, External and Guest retain their host-known channel and
    speaker fields and their kind, so the model knows whether the writer is
    the Keeper's owner, a guest, or an account nobody checked; an agent session
    retains the name its caller gave, unverified;
    Host retains only its cue kind, except that a request the host sent again
    keeps the source of whoever asked. The caller retains this original operation source when
    a host-authored cue resumes the operation. [input_marker] is the mark
    every host line of the operation's rendered user message opens with
    ({!Keeper_input_entry.render}). No registry I/O occurs. *)

val render : t -> string
(** Render only the original operation id, typed input source and input
    marker through
    [keeper_context_direct_input_source]. Template failure remains visible as
    the prompt key and its diagnostic. *)
