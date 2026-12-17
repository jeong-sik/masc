module Laws = Failure_progress_laws
module Row = Types_core.Flaw_rejection

(* A row as the laws count it: a first or shrunk list becomes the baseline,
   a list that did not shrink leaves the baseline where it was. *)
let entry (row : Row.t) =
  let progress : Rejection_flaws.flaw Laws.progress =
    match row.progress with
    | First -> Laws.First
    | Shrunk -> Laws.Shrunk
    | Not_shrinking { previous } -> Laws.Not_shrinking (Rejection_flaws.items previous)
  in
  Laws.entry_of (Rejection_flaws.items row.flaws) progress
;;

let progress rows flaws =
  let baseline = Laws.baseline (List.map entry rows) in
  match Laws.classify Rejection_flaws.id String.equal baseline (Rejection_flaws.items flaws) with
  | Laws.First -> Ok Row.First
  | Laws.Shrunk -> Ok Row.Shrunk
  | Laws.Not_shrinking previous ->
    (* [previous] is the flaws of the row that is the baseline. *)
    Rejection_flaws.of_items previous
    |> Result.map (fun previous -> Row.Not_shrinking { previous })
    |> Result.map_error Rejection_flaws.refusal_to_string
  | Laws.Unread ->
    (* Only [progress_of] answers this, for a record that did not read; the
       chain here is the Task's own rows. *)
    Error "the progress laws answered unread for a chain that was read"
;;

let append rows ~verification_id ~authority ~flaws ~rejected_at =
  if List.exists (fun (row : Row.t) -> String.equal row.verification_id verification_id) rows
  then Error (Printf.sprintf "verification %s already has a flaw rejection" verification_id)
  else
    Result.map
      (fun progress ->
         let row = { Row.verification_id; authority; flaws; progress; rejected_at } in
         rows @ [ row ], row)
      (progress rows flaws)
;;
