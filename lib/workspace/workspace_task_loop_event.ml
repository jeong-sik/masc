module Key = struct
  let event_type = "type"
  let recorded_at = "ts"
  let from_status = "from_status"
  let to_status = "to_status"
  let transition_task = "task"
  let verdict_task = "task_id"
  let verdict = "verdict"
end

let transition_type = "task_transition"
let verdict_type = "task_completion_verdict"

type t =
  | Transition of
      { task_id : string
      ; at : float
      ; from_status : Masc_domain.Task_status_tag.t
      ; to_status : Masc_domain.Task_status_tag.t
      }
  | Verdict of
      { task_id : string
      ; at : float
      ; verdict : Masc_domain.Completion_verdict_tag.t
      }

let ( let* ) = Option.bind

let text fields key =
  match List.assoc_opt key fields with
  | Some (`String value) -> Some value
  | Some _ | None -> None
;;

let status fields key = Option.bind (text fields key) Masc_domain.Task_status_tag.of_string

let of_json = function
  | `Assoc fields ->
    let* event_type = text fields Key.event_type in
    let* at = Option.bind (text fields Key.recorded_at) Masc_domain.parse_iso8601_opt in
    if String.equal event_type transition_type
    then
      let* task_id = text fields Key.transition_task in
      let* from_status = status fields Key.from_status in
      let* to_status = status fields Key.to_status in
      Some (Transition { task_id; at; from_status; to_status })
    else if String.equal event_type verdict_type
    then
      let* task_id = text fields Key.verdict_task in
      let* verdict =
        Option.bind (text fields Key.verdict) Masc_domain.Completion_verdict_tag.of_string
      in
      Some (Verdict { task_id; at; verdict })
    else None
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;
