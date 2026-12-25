module R = Patch_walk_receipt_record
module A = Patch_walk_answer_store
module E = Patch_walk_store_error
module I = Patch_walk_incarnation
module Io = Patch_walk_receipt_io
module K = Patch_walk_key
module L = Patch_walk_laws
module Lock = Patch_walk_store_lock

let ( let* ) = Result.bind

type scan =
  { receipts : R.t list
  ; unread : (Agent_core_sha256.t * E.t) list
  }

let scan ~masc_dir =
  let* names = E.list_dir ~path:(R.receipts_dir ~masc_dir) in
  let receipts, unread =
    List.fold_left
      (fun (receipts, unread) digest ->
        match Io.read_by_digest ~masc_dir digest with
        | Ok (Some r) -> (r :: receipts, unread)
        (* Gone between the listing and the read. *)
        | Ok None -> (receipts, unread)
        | Error e -> (receipts, (digest, e) :: unread))
      ([], []) (K.digests_of_json_names names)
  in
  Ok { receipts = List.rev receipts; unread = List.rev unread }

type restart =
  | Restart_none of R.t
  | Restart_already_taken of R.t
  | Restart_recover of { receipt : R.t; result : R.walk_result }
  | Restart_rerun of R.t
  | Restart_resend of
      { receipt : R.t
      ; settlement : R.settlement
      ; recipients : R.recipient list
      ; output_event_id : string
      }

(* The law: a walk runs again only when a restart finds no result
   ([Patch_walk_laws.on_restart Receipt_claimed false = Restart_rerun]).
   Taking it rewrites the claim's incarnation to this process's and leaves
   the stage [Claimed], so [receipt_next] is not asked. The rewrite runs
   under the store lock after the read that found another incarnation,
   which makes it a compare-and-set: a second take reads this process's
   incarnation and is refused. *)
let take ~masc_dir ~receipt_id (r : R.t) =
  match r.stage with
  | R.Claimed _ ->
    let next = { r with stage = R.Claimed { incarnation = I.this_process () } } in
    let* () = Io.replace ~masc_dir next in
    Ok (Restart_rerun next)
  | R.Settled _ | R.Emitted _ ->
    Io.disagrees ~receipt_id "rerun was asked for a receipt that is not claimed"

let decide ~masc_dir ~receipt_id (r : R.t) =
  let* stored =
    match r.stage with
    | R.Claimed _ ->
      A.find_complete ~masc_dir ~key:r.key ~input_rev:(R.input_rev r.claim.input)
        ~policy:r.claim.policy
    | R.Settled _ | R.Emitted _ -> Ok None
  in
  match L.on_restart (R.law_of_stage r.stage) (Option.is_some stored) with
  | L.Restart_none -> Ok (Restart_none r)
  | L.Restart_rerun -> take ~masc_dir ~receipt_id r
  | L.Restart_recover -> (
    match stored with
    | Some answer -> Ok (Restart_recover { receipt = r; result = R.answered answer })
    | None -> Io.disagrees ~receipt_id "recover was asked without a stored answer")
  | L.Restart_resend -> (
    match r.stage with
    | R.Settled { settlement; recipients } ->
      let* () =
        if L.all_settled (R.statuses recipients) then Ok ()
        else Io.check_answer ~masc_dir ~receipt_id r settlement.result
      in
      Ok
        (Restart_resend
           { receipt = r
           ; settlement
           ; recipients
           ; output_event_id = K.output_event_id r.key
           })
    | R.Claimed _ | R.Emitted _ ->
      Io.disagrees ~receipt_id "resend was asked for a receipt that is not settled")

(* A claim of this process belongs to a walk that runs here, or to one this
   process took before; the restart leaves it to that walk. *)
let held_here (r : R.t) =
  match r.stage with
  | R.Claimed { incarnation } -> I.equal incarnation (I.this_process ())
  | R.Settled _ | R.Emitted _ -> false

let on_restart ~masc_dir key =
  let receipt_id = K.receipt_id key in
  Lock.with_store (fun () ->
      let* r = Io.current ~masc_dir key in
      if held_here r then Ok (Restart_already_taken r) else decide ~masc_dir ~receipt_id r)
