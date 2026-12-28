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
  |> Result.map (fun () ->
    let changes =
      match verification_id with
      | None -> !changes
      | Some _ ->
        (* A replay can append the submission after its verdict. The verdict
           of a verification is causally later, even with that file order. *)
        let verdicts, submissions =
          List.partition (fun row ->
            Safe_ops.json_string_opt Workspace_task_loop_event.Key.event_type row
            = Some Workspace_task_loop_event.verdict_type) !changes
        in
        verdicts @ submissions
    in
    { changes; unreadable_rows = !unreadable_rows })
;;
