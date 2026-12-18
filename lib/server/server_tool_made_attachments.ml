module String_map = Map.Make (String)

(* What the selected rows of one execution say: how many rows there are,
   and the files they name, in order and without repeats. *)
type found = { rows : int; ids : string list }

let without_repeats ids =
  List.fold_left (fun kept id -> if List.mem id kept then kept else kept @ [ id ]) [] ids

let execution_of_row = function
  | `Assoc fields ->
    (match List.assoc_opt "execution_id" fields with
     | Some (`String execution) -> Some execution
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

(* The fold may replay its callback, so the callback only computes: the
   rows it cannot read go into the accumulator and are logged once after. *)
type gathered = { found : found String_map.t; unread : string list }

let add_row gathered row =
  match execution_of_row row with
  | None ->
    { gathered with
      unread = gathered.unread @ [ "a row selected by execution has no execution" ] }
  | Some execution ->
    let ids, unread =
      match Keeper_tool_call_log.made_attachments_of_row row with
      | Ok ids -> ids, gathered.unread
      | Error detail ->
        [], gathered.unread @ [ Printf.sprintf "tool call %s names its files wrongly: %s" execution detail ]
    in
    let held =
      Option.value ~default:{ rows = 0; ids = [] } (String_map.find_opt execution gathered.found)
    in
    { found =
        String_map.add execution
          { rows = held.rows + 1; ids = without_repeats (held.ids @ ids) }
          gathered.found
    ; unread
    }

let read ~dated_store_root ~keeper_name executions =
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at dated_store_root Dated_jsonl.Store.Root.Tool_calls)
  in
  match
    Keeper_tool_call_index.fold_by_execution_ids ~store ~keeper_name
      ~execution_ids:(List.map Ids.Execution_id.to_string executions)
      ~init:{ found = String_map.empty; unread = [] }
      ~f:(fun gathered row -> Ok (add_row gathered row))
  with
  | Ok { found; unread } ->
    List.iter
      (fun reason ->
         Log.Server.warn "keeper %s: %s, so those files are not shown" keeper_name reason)
      unread;
    found
  | Error detail ->
    Log.Server.warn
      "keeper %s: tool call rows could not be read, so the files those calls made are not shown: %s"
      keeper_name detail;
    String_map.empty

let by_execution ~dated_store_root ~keeper_name executions =
  let found =
    match executions with
    | [] -> String_map.empty
    | _ :: _ -> read ~dated_store_root ~keeper_name executions
  in
  fun execution ->
    let execution = Ids.Execution_id.to_string execution in
    match String_map.find_opt execution found with
    | None -> []
    | Some { rows = 1; ids } -> ids
    | Some { rows; ids = _ } ->
      Log.Server.warn
        "keeper %s tool call %s: %d rows share this execution, so the files it made are not shown"
        keeper_name execution rows;
      []
