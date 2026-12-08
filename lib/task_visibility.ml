let recent_terminal_limit = 20

let terminal_timestamp (t : Masc_domain.task) =
  (* Exhaustive on [task_status]: a new terminal status must name its own
     recency field here rather than silently never appearing. *)
  match t.task_status with
  | Masc_domain.Done { completed_at; _ } -> Some completed_at
  | Masc_domain.Cancelled { cancelled_at; _ } -> Some cancelled_at
  | Masc_domain.Todo
  | Masc_domain.Claimed _
  | Masc_domain.InProgress _
  | Masc_domain.AwaitingVerification _ -> None
;;

let recent_terminal ~cutoff (tasks : Masc_domain.task list) =
  tasks
  |> List.filter_map (fun (t : Masc_domain.task) ->
    match terminal_timestamp t with
    | None -> None
    | Some timestamp ->
      (* An unparseable timestamp places the row in neither the window nor the
         ordering. The Task still counts toward the backlog total. *)
      (match Masc_domain.parse_iso8601_opt timestamp with
       | Some ts when ts >= cutoff -> Some (ts, t)
       | Some _ | None -> None))
  |> List.sort (fun (left, _) (right, _) -> Float.compare right left)
  |> List.take recent_terminal_limit
  |> List.map snd
;;

type t =
  { active : Masc_domain.task list
  ; recent : Masc_domain.task list
  }

let current ~now (tasks : Masc_domain.task list) =
  { active =
      List.filter
        (fun (t : Masc_domain.task) ->
           not (Masc_domain.task_status_is_terminal t.task_status))
        tasks
  ; recent = recent_terminal ~cutoff:(now -. Masc_time_constants.day) tasks
  }
;;

let listed { active; recent } = active @ recent
