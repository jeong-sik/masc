open Wire_common
open Result.Syntax

let keeper_waiting_inventory_path ~keeper =
  Keeper_waiting_inventory_graphql_query.get_path ~keeper:(String.trim keeper)

type keeper_waiting_row = {
  keeper_name : string option;
  source : string;
  waiting_on : string;
  what : string;
  wake_producer : string;
  since : float option;
  due_at : float option;
  next_action : string;
}

type keeper_waiting_inventory = {
  keeper_count : int;
  waiting_keeper_count : int;
  row_count : int;
  total_row_count : int;
  oldest_age_seconds : float option;
  rows : keeper_waiting_row list;
}

let decode_keeper_waiting_row (r : Keeper_waiting_inventory_graphql_t.row) =
  let* source = required_text ~what:"keeperWaitingInventory source" r.source in
  let* waiting_on =
    required_text ~what:"keeperWaitingInventory waitingOn" r.waiting_on
  in
  let* wake_producer =
    required_text ~what:"keeperWaitingInventory wakeProducer" r.wake_producer
  in
  let keeper_name =
    Option.bind r.keeper_name (fun name ->
        match String.trim name with "" -> None | trimmed -> Some trimmed)
  in
  Ok
    ({
       keeper_name;
       source;
       waiting_on;
       what = r.what;
       wake_producer;
       since = r.since;
       due_at = r.due_at;
       next_action = r.next_action;
     }
      : keeper_waiting_row)

let decode_keeper_waiting_inventory json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_waiting_inventory_graphql_t.query_root) =
    try
      Ok
        (Keeper_waiting_inventory_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper waiting inventory GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper waiting inventory GraphQL JSON error: " ^ msg)
  in
  let inventory = root.keeper_waiting_inventory in
  let* keeper_count =
    nonnegative ~what:"keeperWaitingInventory keeperCount"
      inventory.keeper_count
  in
  let* waiting_keeper_count =
    nonnegative ~what:"keeperWaitingInventory waitingKeeperCount"
      inventory.waiting_keeper_count
  in
  let* row_count =
    nonnegative ~what:"keeperWaitingInventory rowCount" inventory.row_count
  in
  let* total_row_count =
    nonnegative ~what:"keeperWaitingInventory totalRowCount"
      inventory.total_row_count
  in
  let* rows = map_result decode_keeper_waiting_row inventory.rows in
  Ok
    {
      keeper_count;
      waiting_keeper_count;
      row_count;
      total_row_count;
      oldest_age_seconds = inventory.oldest_age_seconds;
      rows;
    }
