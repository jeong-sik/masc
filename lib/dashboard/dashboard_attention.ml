(** Dashboard Attention — items an operator may want to look at.

    Pure functions. Scans workspace snapshots and the operator task list and
    returns the items sorted by severity. Each item carries a suggested next
    step: an MCP tool name, or a sentence when no single tool applies. *)

(* ===== Masc_domain ===== *)

type severity = Critical | Warning | Info

type attention_item = {
  severity : severity;
  summary : string;
  suggested_tool : string;
}

let severity_icon = function
  | Critical -> "[!]"
  | Warning -> "[~]"
  | Info -> "[i]"

let severity_order = function Critical -> 0 | Warning -> 1 | Info -> 2

(* ===== Detection Rules ===== *)

let stuck_item ({ agent; elapsed_s } : Dashboard_labels.observation) =
  let task = match agent.current_task with Some id -> ", task: " ^ id | None -> "" in
  let age =
    match elapsed_s with
    | Some seconds -> Printf.sprintf "%.0fm" (seconds /. 60.)
    | None -> "no liveness evidence"
  in
  { severity = Critical
  ; summary = Printf.sprintf "Agent stuck: %s (%s%s)" agent.name age task
  ; suggested_tool = "masc_agent_timeline"
  }

let idle_with_pending ~idle_count ~pending_count =
  if idle_count > 0 && pending_count > 0 then
    [
      {
        severity = Info;
        summary =
          Printf.sprintf "%d idle agent%s with %d pending task%s" idle_count
            (if idle_count > 1 then "s" else "")
            pending_count
            (if pending_count > 1 then "s" else "");
        suggested_tool = "masc_add_task";
      };
    ]
  else []

(** Keeper routing observations shared with rejection delivery. A missing
    route is not proof that the owner has stopped, so neither case is graded
    as a critical abandoned task. A submission awaiting a verdict is [Info]:
    the list does not know whether its review is running. *)
let detect_operator_tasks (items : Operator_task_attention.item list)
    : attention_item list =
  List.map
    (fun item ->
       let severity =
         match item with
         | Operator_task_attention.Held_without_keeper_route _ -> Warning
         | Operator_task_attention.Producer_identity_ambiguous _
         | Operator_task_attention.Producer_record_unreadable _ -> Warning
         | Operator_task_attention.Awaiting_verdict _ -> Info
       in
       { severity
       ; summary = Operator_task_attention.summary ~ko:false item
       ; suggested_tool = Operator_task_attention.next_step item
       })
    items

(* ===== Main Collection ===== *)

type task_evidence =
  | Current of { pending_count : int; operator_tasks : Operator_task_attention.item list }
  | Incomplete of string

let collect_work ~(roster : Dashboard_labels.roster) ~incomplete_roster ~tasks =
  let gap summary = { severity = Warning; summary; suggested_tool = "masc_status" } in
  let coverage =
    if incomplete_roster then [gap "Agent roster incomplete. Some sources could not be read."]
    else []
  in
  let work =
    match tasks with
    | Incomplete message -> [gap message]
    | Current { pending_count; operator_tasks } ->
        idle_with_pending ~idle_count:(List.length roster.idle) ~pending_count
        @ detect_operator_tasks operator_tasks
  in
  let items = List.map stuck_item roster.stuck @ coverage @ work in
  List.stable_sort
    (fun a b -> Int.compare (severity_order a.severity) (severity_order b.severity))
    items

let collect ~now ~operator_tasks snapshots =
  let open Dashboard_labels in
  let agents =
    List.concat_map (fun snapshot ->
      List.map (fun agent -> agent, Workspace.Agent_record) snapshot.agents) snapshots
  in
  let pending_count =
    List.fold_left (fun count snapshot ->
      count + List_util.count_if (fun (task : Masc_domain.task) ->
        task.task_status = Masc_domain.Todo) snapshot.tasks) 0 snapshots
  in
  collect_work ~roster:(roster ~now agents) ~incomplete_roster:false
    ~tasks:(Current { pending_count; operator_tasks })

(** Format attention items as content lines for a dashboard section. Items
    are sorted by severity, so neighbours often share one suggested action. A
    run of items with the same action lists it once, after the run, with the
    number of items above it when there is more than one. *)
let format_items (items : attention_item list) : string list =
  let runs =
    List.fold_right
      (fun item runs ->
        match runs with
        | [] -> [ (item.suggested_tool, [ item ]) ]
        | (tool, members) :: later ->
          if String.equal tool item.suggested_tool
          then (tool, item :: members) :: later
          else (item.suggested_tool, [ item ]) :: runs)
      items []
  in
  List.concat_map
    (fun (tool, members) ->
      let count = List.length members in
      List.map
        (fun item -> Printf.sprintf "%s %s" (severity_icon item.severity) item.summary)
        members
      @ [ (if count > 1
           then Printf.sprintf "    -> %s (%d items above)" tool count
           else Printf.sprintf "    -> %s" tool)
        ])
    runs

(** One-line summary for compact mode. Every severity that has an item is
    named, so the counts in parentheses add up to the total. *)
let compact_summary (items : attention_item list) : string =
  let critical, warning, info =
    List.fold_left
      (fun (critical, warning, info) item ->
        match item.severity with
        | Critical -> critical + 1, warning, info
        | Warning -> critical, warning + 1, info
        | Info -> critical, warning, info + 1)
      (0, 0, 0) items
  in
  match critical + warning + info with
  | 0 -> "No action needed"
  | total ->
    let part count label =
      if count > 0 then [ Printf.sprintf "%d %s" count label ] else []
    in
    Printf.sprintf "%d item%s (%s)" total
      (if total > 1 then "s" else "")
      (String.concat ", "
         (part critical "critical" @ part warning "warning" @ part info "info"))
