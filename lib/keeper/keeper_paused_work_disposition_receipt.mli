(** Durable typed intent receipts for explicit paused-work disposition. *)

type continuation_binding =
  | Routed of Keeper_continuation_channel.t
  | No_channel

type transfer_owner =
  { from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  ; source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; continuation_binding : continuation_binding
  }

type source_terminal_operation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; source_receipt : Keeper_event_queue_state.source_terminal_receipt
  }

type operation =
  | Resume_owner
  | Transfer_owner of transfer_owner
  | Ack_source_terminal of source_terminal_operation

type t =
  { keeper_name : string
  ; expected_trace_id : Keeper_id.Trace_id.t
  ; operator_operation_id : string
  ; requested_at : float
  ; operation : operation
  }

type save_result =
  | Created
  | Existing of t
  | Queue_conflict

type keeper_lock

val equal : t -> t -> bool

val continuation_binding_of_source :
  Keeper_event_queue.stimulus -> continuation_binding
(** Extract the exact routed channel carried by channel-bearing source kinds;
    all other typed stimuli use [No_channel]. *)

val store_version : string
(** The one place the receipt store's generation is written. The schema string
    and the directory name are both derived from it, so a shape change moves
    both or neither. *)

val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
(** Strict, lossless codec for durable records. *)

val load :
  Workspace.config ->
  keeper_name:string ->
  operator_operation_id:string ->
  (t option, string) result
(** Load a receipt in the current schema. Retired schemas are rejected. *)

val with_keeper_lock :
  Workspace.config ->
  keeper_name:string ->
  (keeper_lock -> 'a) ->
  ('a, string) result
(** Serialize every disposition operation for one Keeper across processes. *)

val load_confirmed :
  keeper_lock -> Workspace.config -> operator_operation_id:string ->
  (t option, string) result
(** Re-read under this Keeper's lock and confirm the file and parent
    directory before a stored intent can authorize a new effect. *)

val confirm_if_present :
  Workspace.config -> keeper_name:string -> operator_operation_id:string ->
  (t option, string) result
(** Confirm an observed receipt under the writer lock. For use by recovery
    outside that lock. An absent receipt does not create a directory. A busy
    writer defers confirmation without pinning a recovery worker. *)

val confirmed_transfer :
  Workspace.config -> from_keeper:string -> operator_operation_id:string ->
  ((Keeper_event_queue_state.accepted_transfer * float) option, string) result
(** The transfer a stored [Transfer_owner] receipt asked for, with its request
    time, confirmed as {!confirm_if_present} does. 0.92 and earlier wrote these
    receipts. [None] when no receipt has the id or the receipt is for another
    action. *)

val check_committed_transfer :
  Workspace.config -> applied_at:float ->
  Keeper_event_queue_state.accepted_transfer -> (unit, string) result
(** Before a committed transfer is delivered: [Ok ()] when no
    {!confirmed_transfer} has its id, or the stored one agrees with it in every
    field and in its time. *)

val with_queue_operation :
  Workspace.config -> keeper_name:string -> operator_operation_id:string ->
  state:Keeper_event_queue_state.t ->
  (unit -> ('a, string) result) -> ('a option, string) result
(** Claim a new ordinary transfer or cancellation while holding the
    paused-work writer lock. Supply the same queue state used to resolve
    a replay. [Ok None] means the id is reserved, evicted or owned by a
    paused action. Busy writers and unreadable receipts fail before the
    callback. An existing queue operation must be replayed separately. *)

val save_if_absent :
  keeper_lock -> Workspace.config -> t -> (save_result, string) result
(** Persist [t] with a strict durable atomic write. An existing operation ID is
    returned for exact replay or conflict handling and is never overwritten.
    [Queue_conflict] means the id is reserved or has a known queue owner. *)

val store_dirname : string
(** The receipt store directory below [<base>/.masc]. *)
