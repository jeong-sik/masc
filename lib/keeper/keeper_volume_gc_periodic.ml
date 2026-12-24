type outcome =
  | Reported of Keeper_volume_gc_answer.t
  | Skipped of string
  | Failed of string

type t =
  { observed_at : float
  ; outcome : outcome
  }

let envelope_field = "sandbox_volume_gc_report"

let steps ~ready ~resolve_claims_image ~judge =
  match ready () with
  | Error reason -> Skipped reason
  | Ok ready ->
    (match resolve_claims_image () with
     | Error reason -> Failed reason
     | Ok claims_image ->
       (match judge ready ~claims_image ~request:Keeper_volume_gc.Report_only with
        | Error reason -> Failed reason
        | Ok report ->
          Reported
            (Keeper_volume_gc_answer.of_report
               ~executed:false
               ~image_given:(Option.is_some claims_image)
               report)))
;;

let observe ~now ~ready ~resolve_claims_image ~judge =
  let outcome =
    match steps ~ready ~resolve_claims_image ~judge with
    | outcome -> outcome
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn -> Failed (Printexc.to_string exn)
  in
  { observed_at = now (); outcome }
;;

let reported_name = "reported"
let skipped_name = "skipped"
let failed_name = "failed"
let observed_at_field = "observed_at"
let outcome_field = "outcome"
let answer_field = "answer"
let reason_field = "reason"

let to_json t =
  let outcome =
    match t.outcome with
    | Reported answer ->
      [ outcome_field, `String reported_name
      ; answer_field, Keeper_volume_gc_answer.to_json answer
      ]
    | Skipped reason -> [ outcome_field, `String skipped_name; reason_field, `String reason ]
    | Failed reason -> [ outcome_field, `String failed_name; reason_field, `String reason ]
  in
  `Assoc ((observed_at_field, `Float t.observed_at) :: outcome)
;;
