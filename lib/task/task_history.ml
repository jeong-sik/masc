type t =
  { changes : Yojson.Safe.t list
  ; unreadable_rows : int
  }

(* A transition row names its Task under ["task"], a verdict row under
   ["task_id"]. *)
let is_about ~task_id row =
  let names key = Safe_ops.json_string_opt key row = Some task_id in
  names "task" || names "task_id"
;;

let read ?verification_id (config : Workspace_core.config) ~task_id =
  let ledger = Dated_jsonl.open_store (Workspace_core.task_ledger config) in
  let changes = ref [] in
  let unreadable_rows = ref 0 in
  let matches row =
    is_about ~task_id row
    && (match verification_id with
        | None -> true
        | Some id -> Safe_ops.json_string_opt "verification_id" row = Some id)
  in
  Dated_jsonl.iter_all_entries_result ledger (function
    | Dated_jsonl.Parsed row -> if matches row then changes := row :: !changes
    | Dated_jsonl.Malformed_json _ -> incr unreadable_rows)
  |> Result.map (fun () -> { changes = !changes; unreadable_rows = !unreadable_rows })
;;
