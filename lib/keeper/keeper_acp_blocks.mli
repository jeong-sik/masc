(** The message one ACP prompt writes, as the content blocks a Keeper's stream
    reads.

    An ACP host sends pieces of text, thoughts, pictures and reports about its
    calls; it numbers no block and closes none. This value holds what is open,
    and each move answers with the notices that bring a reader of the stream
    along. It does nothing itself, so the caller decides when the notices are
    told. *)

type native_call =
  { index : int  (** The block that shows the call. *)
  ; observation : Runtime_native_tools.observation
  }
(** A call the host runs itself. *)

type notice =
  | Stream of Agent_core.Types.sse_event
  | Native_started of native_call
  | Native_ended of native_call * Runtime_native_tools.completion
  (** Always after the block of the call opened and before it stops: a reader
      takes the outcome of an open block only. *)

type t

val create : message_id:string -> model:string -> t

(** {1 What the host's agent says}

    An agent cannot go on past a call before the call has a result. These moves
    therefore end every native call that is still open: Mistral Vibe's
    [search_tool_functions] reported no end of its own and stayed open until the
    turn ended, while the model was already answering. *)

type writing =
  | Text
  | Thinking

val write : writing -> string -> t -> t * notice list
val picture : Runtime_acp_media.media_output -> t -> t * notice list

val picture_of_call :
  call_id:string -> Runtime_acp_media.media_output -> t -> t * notice list
(** {!picture}, once for each picture of a call: a host sends the pictures again
    with every update of the call. *)

(** {1 Calls the host runs itself} *)

val native_reported :
  call_id:string
  -> tool_name:string
  -> arguments:Yojson.Safe.t
  -> observation:Runtime_native_tools.observation
  -> completion:Runtime_native_tools.completion option
  -> t
  -> t * notice list
(** One report about a call: it opens the call that was not seen before, and
    ends the call when the report has a [completion]. A fast call arrives as one
    report that does both. With an empty [call_id] every report is a call of its
    own, because nothing says which earlier call it could be about. *)

val native_ended :
  call_id:string -> Runtime_native_tools.completion -> t -> t * notice list
(** A completion whose report names no native tool. It ends the open native call
    of that id, and nothing when there is none. *)

(** {1 Calls of the Keeper's tools} *)

val open_own_call :
  call_id:string
  -> tool_name:string
  -> arguments:Yojson.Safe.t
  -> t
  -> (t * notice list * int) option
(** With the index of the call's block. [None] when the message is finished or a
    call of that id is open. *)

val end_own_call : call_id:string -> t -> (t * notice list) option
(** [None] when no call of that id is open. A call can end after {!finish}, which
    stopped its block already. *)

(** {1 The end} *)

val finish :
  stop_reason:Agent_core.Types.stop_reason
  -> usage:Agent_core.Types.api_usage option
  -> t
  -> t * notice list
(** Stops every open block and ends the message. No later move changes what the
    stream shows. *)

val calls_json : t -> Yojson.Safe.t
(** Every call opened so far, in order. *)
