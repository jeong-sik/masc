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

type confirmation =
  { baseline : Rejection_flaws.t
  ; new_flaws : Rejection_flaws.flaw list
  }

let confirmation_of ~baseline ~new_flaws =
  let baseline_ids = Rejection_flaws.ids baseline in
  match
    List.find_opt
      (fun (flaw : Rejection_flaws.flaw) -> List.mem flaw.id baseline_ids)
      new_flaws
  with
  | Some flaw -> Error (Printf.sprintf "new flaw %s is a baseline flaw" flaw.id)
  | None ->
    (match new_flaws with
     | [] -> Ok { baseline; new_flaws }
     | _ :: _ ->
       Rejection_flaws.of_list new_flaws
       |> Result.map (fun _ -> { baseline; new_flaws })
       |> Result.map_error Rejection_flaws.refusal_to_string)
;;

let same_id (left : Rejection_flaws.flaw) (right : Rejection_flaws.flaw) =
  String.equal left.id right.id
;;

let with_new_flaws baseline found flaws =
  List.fold_left
    (fun found (flaw : Rejection_flaws.flaw) ->
       if List.exists (String.equal flaw.id) (Rejection_flaws.ids baseline)
       then found
       else if List.exists (same_id flaw) found
       then List.map (fun seen -> if same_id seen flaw then flaw else seen) found
       else found @ [ flaw ])
    found
    (Rejection_flaws.to_list flaws)
;;

(* The rows after the baseline are the ones the laws did not count, so the
   entry that moves the baseline also starts the new flaws again. *)
let confirmation rows =
  let step current (row : Row.t) =
    match entry row, current with
    | Laws.Counted _, (Some _ | None) -> Some { baseline = row.flaws; new_flaws = [] }
    | Laws.Uncounted, Some { baseline; new_flaws } ->
      Some
        { baseline = Rejection_flaws.redescribe baseline ~by:row.flaws
        ; new_flaws = with_new_flaws baseline new_flaws row.flaws
        }
    | Laws.Uncounted, None ->
      (* No row counted yet, so the laws hold no baseline either. *)
      None
    | Laws.Cleared, (Some _ | None) ->
      (* [entry_of] gives no row of a Task this entry: a Task's chain holds no
         pass. *)
      None
  in
  List.fold_left step None rows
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
