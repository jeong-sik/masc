type t =
  { changes : Yojson.Safe.t list
  ; unreadable_rows : int
  }

type position = { day : string; ordinal : int }
type positioned_change = { position : position; row : Yojson.Safe.t }

(* A transition row names its Task under ["task"], a verdict row under
   ["task_id"]. *)
let is_about ~task_id row =
  let names key = Safe_ops.json_string_opt key row = Some task_id in
  names "task" || names "task_id"
;;

let scan ?verification_id (config : Workspace_core.config) ~task_id ~on_file ~project =
  let ledger = Dated_jsonl.open_store (Workspace_core.task_ledger config) in
  let changes = ref [] in
  let unreadable_rows = ref 0 in
  let matches row =
    is_about ~task_id row
    && (match verification_id with
        | None -> true
        | Some id -> Safe_ops.json_string_opt "verification_id" row = Some id)
  in
  Dated_jsonl.iter_all_entries_result ~on_file ledger (function
    | Dated_jsonl.Parsed row -> if matches row then changes := project row :: !changes
    | Dated_jsonl.Malformed_json _ -> incr unreadable_rows)
  |> Result.map (fun () -> !changes, !unreadable_rows)
;;

let read ?verification_id config ~task_id =
  scan ?verification_id config ~task_id ~on_file:ignore ~project:Fun.id
  |> Result.map (fun (changes, unreadable_rows) ->
    let changes =
      match verification_id with
      | None -> changes
      | Some _ ->
        (* A replay can append the submission after its verdict. The verdict
           of a verification is causally later, even with that file order. *)
        let verdicts, submissions =
          List.partition (fun row ->
            Safe_ops.json_string_opt Workspace_task_loop_event.Key.event_type row
            = Some Workspace_task_loop_event.verdict_type) changes
        in
        verdicts @ submissions
    in
    { changes; unreadable_rows })
;;

let read_with_positions config ~task_id =
  let day = ref "" and ordinal = ref 0 in
  let on_file path =
    let month = Filename.basename (Filename.dirname path) in
    let number = Dated_jsonl.Layout.day_number_of_day_file_name (Filename.basename path) in
    let next_day = month ^ "-" ^ number in
    if not (String.equal !day next_day) then (
      day := next_day;
      ordinal := 0)
  in
  let project row =
    let position = { day = !day; ordinal = !ordinal } in
    incr ordinal;
    { position; row }
  in
  scan config ~task_id ~on_file ~project
;;
