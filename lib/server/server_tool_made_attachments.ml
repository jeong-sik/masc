module String_map = Map.Make (String)

(* What the selected rows of one execution say: how many rows there are,
   and the files they name, in order and without repeats. *)
type found = { rows : int; made : Agent_core_sha256.t list }

let without_repeats made =
  List.fold_left
    (fun kept sha256 ->
       if List.exists (Agent_core_sha256.equal sha256) kept then kept else kept @ [ sha256 ])
    [] made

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
    let made, unread =
      match Keeper_tool_call_log.made_attachments_of_row row with
      | Ok made -> made, gathered.unread
      | Error detail ->
        [], gathered.unread @ [ Printf.sprintf "tool call %s names its files wrongly: %s" execution detail ]
    in
    let held =
      Option.value ~default:{ rows = 0; made = [] } (String_map.find_opt execution gathered.found)
    in
    { found =
        String_map.add execution
          { rows = held.rows + 1; made = without_repeats (held.made @ made) }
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
    | Some { rows = 1; made } -> made
    | Some { rows; made = _ } ->
      Log.Server.warn
        "keeper %s tool call %s: %d rows share this execution, so the files it made are not shown"
        keeper_name execution rows;
      []
