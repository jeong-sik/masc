type t =
  | Succeeded
  | Failed
  | Cancelled
  | Owner_lost
  | Unrecorded
[@@deriving enumerate]

let cancelled_fact = "cancelled"
let ended_without_verdict_fact = "ended_without_verdict"

(* [Cancelled] has no label: its observation predates the others and carries
   no ending field. *)
let label = function
  | Succeeded -> Some "succeeded"
  | Failed -> Some "failed"
  | Owner_lost -> Some "owner_lost"
  | Unrecorded -> Some "unrecorded"
  | Cancelled -> None

(* [all] is derived from the type, so an ending added later is read back as
   soon as [label] names it. *)
let of_label text =
  List.find_opt (fun ending -> Option.equal String.equal (label ending) (Some text)) all

let observation ~runtime_id ending =
  match label ending with
  | None -> `Assoc [ "fact", `String cancelled_fact; "runtime_id", `String runtime_id ]
  | Some label ->
    `Assoc
      [ "fact", `String ended_without_verdict_fact
      ; "runtime_id", `String runtime_id
      ; "ending", `String label
      ]

let of_observation json =
  match
    Json_decode_fields.object_fields
      ~context:"review ending observation"
      ~required:[ "fact"; "runtime_id" ]
      ~optional:[ "ending" ]
      json
  with
  | Error _ -> None
  | Ok fields ->
    (match
       List.assoc "fact" fields, List.assoc "runtime_id" fields, List.assoc_opt "ending" fields
     with
     | `String fact, `String runtime_id, None
       when String.equal fact cancelled_fact && String.trim runtime_id <> "" ->
       Some (runtime_id, Cancelled)
     | `String fact, `String runtime_id, Some (`String ending)
       when String.equal fact ended_without_verdict_fact && String.trim runtime_id <> "" ->
       of_label ending |> Option.map (fun ending -> runtime_id, ending)
     | _, _, _ -> None)
