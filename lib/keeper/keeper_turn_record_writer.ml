let write ~config (record : Turn_record.t) =
  let keeper_name = record.keeper in
  try
    let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
    Dated_jsonl.append store (Turn_record.to_json record);
    Keeper_memory_health_input.written Health_only
      ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper_name;
    match record.turn_kind with
    | Turn_record.Autonomous ->
      Keeper_chat_broadcast.chat_appended
        ~keeper_name
        ~connector:(Surface_ref.lane_label Surface_ref.Agent)
        ()
    | Turn_record.Direct -> ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.warn
      "turn record append failed: keeper=%s trace=%s turn=%d err=%s"
      keeper_name
      record.trace_id
      record.absolute_turn
      (Printexc.to_string exn)
;;
