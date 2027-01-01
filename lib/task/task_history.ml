type t =
  { changes : Yojson.Safe.t list
  ; unreadable_rows : int
  }

type position = { day : string; ordinal : int }
type positioned_change = { position : position; row : Yojson.Safe.t }

module Tasks = Set.Make (Int)
module Files = Map.Make (String)

type file_index =
  { cursor : Dated_jsonl.append_cursor
  ; tasks : Tasks.t
  ; malformed : int
  }

(* Keep only membership hashes and damage counts for the last inventory,
   keyed by the store's full paths. Hash collisions cost a read. Only exact
   names from fresh rows can include a change in the response. A concurrent
   reader may replace the index without changing any answer. *)
let last_scan : file_index Files.t Atomic.t = Atomic.make Files.empty

let index_file path ~task_id ~visit =
  let add tasks = function
    | None -> tasks
    | Some id -> Tasks.add (Hashtbl.hash id) tasks
  in
  let observe (tasks, malformed) = function
    | Dated_jsonl.Malformed_json _ -> tasks, malformed + 1
    | Dated_jsonl.Parsed row ->
        (* Transitions and verdicts use different keys. Include both even
           if another producer puts the two names in a single row. *)
        let task = Safe_ops.json_string_opt "task" row in
        let subject = Safe_ops.json_string_opt "task_id" row in
        if task = Some task_id || subject = Some task_id then visit row;
        add (add tasks task) subject, malformed
  in
  let open Result.Syntax in
  let* (tasks, malformed), cursor =
    Dated_jsonl.fold_selected_private_file_result path ~init:(Tasks.empty, 0) ~f:observe
  in
  Ok { cursor; tasks; malformed }
;;

(* An outbox replay may retouch a file even when the row is already there.
   If the selected files change, start once more with fresh rows and ordinals.
   A second invalidation or an actual storage failure reaches the caller. *)
let with_selection read =
  match read () with
  | Error error when Dated_jsonl.needs_fresh_window error -> read ()
  | (Ok _ | Error _) as result -> result
;;

let scan ?(keep = Fun.const true) (config : Workspace_core.config) ~task_id ~on_file ~project =
  let open Result.Syntax in
  let ledger = Dated_jsonl.open_store (Workspace_core.task_ledger config) in
  let previous = Atomic.get last_scan in
  let key = Hashtbl.hash task_id in
  let changes = ref [] in
  let visit row = if keep row then changes := project row :: !changes in
  let file (next, unreadable) path =
    on_file path;
    let* index =
      match Files.find_opt path previous with
      | Some index when not (Tasks.mem key index.tasks)
                        && Dated_jsonl.append_cursor_unchanged index.cursor -> Ok index
      | Some _ | None -> index_file path ~task_id ~visit
    in
    Ok (Files.add path index next, unreadable + index.malformed)
  in
  let* next, unreadable_rows =
    Dated_jsonl.fold_all_day_file_paths_result ledger ~init:(Files.empty, 0) ~f:file
  in
  Atomic.set last_scan next;
  Ok (!changes, unreadable_rows)
;;

(* A replay can append the submission after its verdict. The verdict of a
   verification is causally later, even with that file order. *)
let verdict_first changes =
  let verdicts, submissions =
    List.partition (fun row ->
      Safe_ops.json_string_opt Workspace_task_loop_event.Key.event_type row
      = Some Workspace_task_loop_event.verdict_type) changes
  in
  verdicts @ submissions
;;

let for_version id row = Safe_ops.json_string_opt "verification_id" row = Some id

let read ?verification_id config ~task_id =
  let keep row =
    match verification_id with
    | None -> true
    | Some id -> for_version id row
  in
  with_selection (fun () ->
    scan ~keep config ~task_id ~on_file:ignore ~project:Fun.id)
  |> Result.map (fun (changes, unreadable_rows) ->
    let changes =
      match verification_id with
      | None -> changes
      | Some _ -> verdict_first changes
    in
    { changes; unreadable_rows })
;;

let page ~read_review ?verification_id ?current_for config ~task_id ~limit =
  let open Result.Syntax in
  let limit = max 0 limit in
  let response fields changes unreadable =
    `Assoc
      (fields @
       [ "changes", `List (List.take limit changes)
       ; "older_changes", `Int (max 0 (List.length changes - limit))
       ; "unreadable_rows", `Int unreadable
       ])
  in
  match verification_id with
  | Some id ->
      let module Summary = Task_verification_summary in
      let keep = Summary.related ~verification_id:id in
      let+ rows, unreadable =
        with_selection (fun () -> scan ~keep config ~task_id ~on_file:ignore ~project:Fun.id)
      in
      let summary = Summary.of_rows ~task_id ~verification_id:id rows in
      let supplement = Summary.supplement read_review config summary in
      let summary = Option.value supplement ~default:summary in
      let fields =
        if limit = 0 || Option.is_some supplement || Option.is_some current_for then
          [ "verification", Summary.to_yojson ~include_reason:(limit > 0) summary ]
        else []
      in
      let fields = match current_for with
        | None -> fields
        | Some reader ->
            ("current_review", Summary.current_review config ~reader
               ~unreadable_rows:unreadable ~include_reason:(limit > 0) summary)
            :: fields
      in
      response fields (List.filter (for_version id) rows |> verdict_first) unreadable
  | None ->
      let+ { changes; unreadable_rows } = read config ~task_id in
      response [] changes unreadable_rows
;;

let read_with_positions config ~task_id =
  with_selection @@ fun () ->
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
