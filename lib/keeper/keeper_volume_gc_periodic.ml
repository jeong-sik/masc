type outcome =
  | Reported of Keeper_volume_gc_answer.t
  | Skipped of string
  | Failed of string

type t =
  { observed_at : float
  ; outcome : outcome
  ; left_volumes : (Keeper_microvm_old_volume_removal.left_volumes, string) result option
  }

let judged ready ~resolve_claims_image ~judge =
  match resolve_claims_image () with
  | Error reason -> Failed reason
  | Ok claims_image ->
    (match judge ready ~claims_image ~request:Keeper_volume_gc.Report_only with
     | Error reason -> Failed reason
     | Ok report ->
       Reported
         (Keeper_volume_gc_answer.of_report
            ~executed:false
            ~image_given:(Option.is_some claims_image)
            report))
;;

let or_raised ~failed step =
  match step () with
  | value -> value
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> failed (Printexc.to_string exn)
;;

let observe ~now ~ready ~resolve_claims_image ~judge ~left_volumes =
  let failed reason = Failed reason in
  let ready =
    or_raised
      ~failed:(fun reason -> Error (Failed reason))
      (fun () -> Result.map_error (fun reason -> Skipped reason) (ready ()))
  in
  let outcome, left_volumes =
    match ready with
    | Error outcome -> outcome, None
    | Ok ready ->
      let outcome =
        or_raised ~failed (fun () -> judged ready ~resolve_claims_image ~judge)
      in
      outcome, Some (or_raised ~failed:Result.error (fun () -> left_volumes ready))
  in
  { observed_at = now (); outcome; left_volumes }
;;

let reported_name = "reported"
let skipped_name = "skipped"
let failed_name = "failed"
let observed_at_field = "observed_at"
let outcome_field = "outcome"
let answer_field = "answer"
let reason_field = "reason"
let left_volumes_field = "left_volumes"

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
  let left_volumes =
    match t.left_volumes with
    | None -> []
    | Some read ->
      [ left_volumes_field, Keeper_microvm_old_volume_answer.left_volumes_to_json read ]
  in
  `Assoc (((observed_at_field, `Float t.observed_at) :: outcome) @ left_volumes)
;;
