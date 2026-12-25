type io = Fs_compat.private_jsonl_transaction_io_for_testing option

let read io path = match io with
  | None -> Fs_compat.read_private_jsonl_durable_locked_result path ~after:None
  | Some io -> Fs_compat.read_private_jsonl_durable_locked_with_io_for_testing ~io path ~after:None

let append io path ~expected suffix = match io with
  | None -> Fs_compat.append_private_jsonl_durable_locked_at_snapshot_result path ~expected suffix
  | Some io ->
    Fs_compat.append_private_jsonl_durable_locked_at_snapshot_with_io_for_testing ~io path ~expected suffix

let rewrite io path ~expected bytes = match io with
  | None -> Fs_compat.rewrite_private_jsonl_durable_locked_at_snapshot_result path ~expected bytes
  | Some io ->
    Fs_compat.rewrite_private_jsonl_durable_locked_at_snapshot_with_io_for_testing
      ~io ~before_sync_rewrite_parent:io.Fs_compat.before_sync_parent path ~expected bytes

let guard io path ~expected ~f = match io with
  | None -> Fs_compat.with_private_jsonl_snapshot_guard_result path ~expected ~f
  | Some io -> Fs_compat.with_private_jsonl_snapshot_guard_with_io_for_testing ~io path ~expected ~f
