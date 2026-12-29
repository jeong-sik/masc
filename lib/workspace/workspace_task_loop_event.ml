module Key = struct
  let event_type = "type"
  let recorded_at = "ts"
  let from_status = "from_status"
  let to_status = "to_status"
  let transition_task = "task"
  let verdict_task = "task_id"
  let verdict = "verdict"
end

let claim_type = "task_claim"
let claim_next_type = "task_claim_next"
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

open Option.Syntax

let text fields key =
  match List.assoc_opt key fields with
  | Some (`String value) -> Some value
  | Some _ | None -> None
;;

let status fields key = Option.bind (text fields key) Masc_domain.Task_status_tag.of_string

type row =
  | Event of t
  | Unreadable_loop_row
  | Not_a_loop_row

let transition_of fields at =
  let* task_id = text fields Key.transition_task in
  let* from_status = status fields Key.from_status in
  let* to_status = status fields Key.to_status in
  Some (Transition { task_id; at; from_status; to_status })
;;

let verdict_of fields at =
  let* task_id = text fields Key.verdict_task in
  let* verdict =
    Option.bind (text fields Key.verdict) Masc_domain.Completion_verdict_tag.of_string
  in
  Some (Verdict { task_id; at; verdict })
;;

let of_json = function
  | `Assoc fields ->
    let loop_row read =
      match Option.bind (Option.bind (text fields Key.recorded_at) Masc_domain.parse_iso8601_opt) read with
      | Some event -> Event event
      | None -> Unreadable_loop_row
    in
    (match text fields Key.event_type with
     | Some event_type when String.equal event_type transition_type ->
       loop_row (transition_of fields)
     | Some event_type when String.equal event_type verdict_type -> loop_row (verdict_of fields)
     | Some _ | None -> Not_a_loop_row)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Not_a_loop_row
;;
