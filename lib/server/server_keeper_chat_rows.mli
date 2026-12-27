(** The transcript rows a chat turn leaves: which ones its reply asks for, and writing them. *)

(** {1 What a reply leaves} *)

val blocks_of_reply :
  reply:string ->
  turn_outcome:Keeper_turn_outcome.t ->
  Keeper_chat_blocks.chat_block list option ->
  Keeper_chat_blocks.chat_block list option
(** The blocks of the reply's row, given the media the turn made. A status says
    that the turn goes on later, or waits for an approval without a word. *)

val shows_nothing :
  reply:string ->
  turn_outcome:Keeper_turn_outcome.t ->
  Keeper_chat_blocks.chat_block list option ->
  bool
(** [true] when the turn claims to be over and gives its reader neither words
    nor {!blocks_of_reply}. That is a failure. A turn that waits, goes on later
    or was answered by a tool may be silent. *)

type kept =
  | Answer of string  (** The words that answer the request. *)
  | Row_without_answer of string
      (** The request's row all the same: what a turn said before it stopped, or
          [""] beside a status or media. *)
  | Words_before_waiting of string
      (** Words of a request that stays open. They get a row of their own, and
          the run that resumes writes the request's. *)
  | Tool_calls_only
      (** No row for the reply: a tool delivered it, or a later run or turn
          writes the answer. *)

val kept_of_reply :
  waits:bool -> turn_outcome:Keeper_turn_outcome.t -> reply:string -> kept
(** [waits]: the request has a stored continuation, so this run is not its
    last. Its reply then writes no row, except for what the person was told
    before an approval. Without that row the request still looks unanswered,
    and an autonomous turn answers it a second time before the decision
    arrives. *)

(** {1 Writing them} *)

type t

val create :
  base_path:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  run:Server_keeper_operation_transcript.run ->
  surface:Surface_ref.t ->
  conversation_id:string option ->
  t
(** The rows of one run of an operation. *)

val request_id : t -> (Keeper_chat_delivery_identity.Request_id.t, string) result

val keep_calls_of_cut_runs : t -> (unit, string) result
(** {!Server_keeper_operation_transcript.keep_calls_of_cut_runs} for this run.
    Call it before the turn, so the calls stand ahead of its own. *)

val write :
  t ->
  ?blocks:Keeper_chat_blocks.chat_block list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?reply_capture:Keeper_reply_capture.t ->
  tool_calls:Keeper_chat_store.tool_call list ->
  Server_keeper_operation_transcript.settlement ->
  (unit, string) result
(** {!Server_keeper_operation_transcript.persist} for this run. Without
    [turn_ref] the rows name the turn in the Owner's slot: a turn that a stop or
    an exception ended returned nothing to name it. *)

val committed_tool_events :
  t ->
  Keeper_chat_store.tool_call list ->
  (Keeper_chat_events.keeper_chat_event list, string) result
(** The events that tell a live reader which rows hold these calls. Publish them
    after {!write}. *)
