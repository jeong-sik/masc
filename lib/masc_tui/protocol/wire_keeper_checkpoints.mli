(** A Keeper's checkpoint wire codecs: the inventory, a purge, and a deletion. *)

val keeper_checkpoints_path : keeper:string -> string
(** The route a checkpoint purge or delete POSTs to. *)

val keeper_checkpoints_read_path : keeper:string -> string
(** The GraphQL read of one Keeper's checkpoints. *)

type checkpoint_summary = {
  snapshot_id : string;
  source_kind : string;
  is_current : bool;
  status : string;
  created_at : float option;
  message_count : int option;
  system_prompt_present : bool option;
  latest_preview : string option;
  size_bytes : int option;
  error_kind : string option;
  error_detail : string option;
}

type keeper_checkpoints_inventory = {
  keeper : string;
  trace_id : string;
  current_status : string;
  current : checkpoint_summary option;
  current_error_kind : string option;
  current_error_detail : string option;
  history : checkpoint_summary list;
  history_errors : checkpoint_summary list;
}

type checkpoint_purge_report = {
  messages_before : int;
  messages_after : int;
  bytes_before : int;
  bytes_after : int;
  bytes_removed : int;
  reasoning_blocks_stripped : int;
  tool_results_cleared : int;
  messages_dropped_at_structural_break : int;
}

type checkpoint_purge_result = {
  action : string;
  keeper : string;
  trace_id : string;
  apply_allowed : bool;
  applied : bool;
  backup_path : string option;
  report : checkpoint_purge_report;
  warnings : string list;
  inventory : keeper_checkpoints_inventory option;
}

type checkpoint_delete_result = {
  deleted : string list;
  missing : string list;
  refused : string list;
  failed : string list;
  inventory : keeper_checkpoints_inventory option;
}

val decode_keeper_checkpoints_inventory :
  Yojson.Safe.t -> (keeper_checkpoints_inventory, string) result
(** The inventory a purge or delete answer carries. *)

val decode_keeper_checkpoints :
  Yojson.Safe.t -> (keeper_checkpoints_inventory, string) result
(** The answer to {!keeper_checkpoints_read_path}. *)

val decode_checkpoint_purge_result :
  Yojson.Safe.t -> (checkpoint_purge_result, string) result
val decode_checkpoint_delete_result :
  Yojson.Safe.t -> (checkpoint_delete_result, string) result
val encode_checkpoint_purge_body : apply:bool -> Yojson.Safe.t
val encode_checkpoint_delete_history_body :
  snapshot_ids:string list -> Yojson.Safe.t
