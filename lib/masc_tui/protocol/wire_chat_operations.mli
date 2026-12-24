(** Chat operation wire codecs: the queue a Keeper answers from, and one operation. *)

type chat_operation = {
  id : Keeper_chat_operation.Operation_id.t;
  sequence : int64;
  state : Keeper_chat_operation.State_name.t;
  message : string option;
  failure_detail : string option;
  batch_execution_id : Keeper_chat_operation.Operation_id.t option;
}

val chat_queue_path : keeper:string -> after:int64 option -> string

val chat_operation_path : keeper:string -> operation_id:string -> string

val is_absent_operation_error : keeper:string -> operation_id:string -> status:int -> body:string -> bool
(** Only a scoped 404 from a successful exact owner lookup carries this evidence. *)

val decode_chat_operation : Yojson.Safe.t -> (chat_operation, string) result

val decode_chat_queue :
  after:int64 option -> Yojson.Safe.t -> (chat_operation list, string) result

type running_chat_batch = {
  execution_id : Keeper_chat_operation.Operation_id.t;
  member_count : int;
}

val decode_running_chat_batch :
  Yojson.Safe.t -> (running_chat_batch option, string) result
(** A server-observed running execution with at least two frozen inputs. *)

val operation_state : Yojson.Safe.t -> (Keeper_chat_operation.State_name.t, string) result

val operation_id_of_run_id : string -> string option
