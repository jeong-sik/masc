module R = Patch_walk_receipt_record
module E = Patch_walk_store_error
module I = Patch_walk_incarnation
module Io = Patch_walk_receipt_io
module J = Patch_walk_store_json
module K = Patch_walk_key
module L = Patch_walk_laws
module Lock = Patch_walk_store_lock

let ( let* ) = Result.bind

let read = Io.read
let read_hex = Io.read_hex

type admission =
  | Admitted of R.t
  | Already_claimed of R.t
  | Settled_awaiting_emit of R.t
  | Already_emitted of R.t

let classify (r : R.t) =
  match r.stage with
  | R.Claimed _ -> Already_claimed r
  | R.Settled _ -> Settled_awaiting_emit r
  | R.Emitted _ -> Already_emitted r

(* Rename-noreplace is the compare-and-set of the claim: it publishes only
   where no receipt is, across processes too. *)
let claim ~masc_dir ~key ~policy ~input_rev ~now =
  let* () =
    if J.is_blank input_rev
    then Error (E.Bad_input "walk input_rev must not be blank")
    else Io.check_time ~what:"claim time" now
  in
  let receipt_id = K.receipt_id key in
  let fresh =
    { R.key
    ; claim = { R.policy; input_rev; claimed_at = now }
    ; stage = R.Claimed { incarnation = I.this_process () }
    }
  in
  Lock.with_store (fun () ->
      let* () =
        Io.ask_law ~receipt_id ~at:L.Receipt_absent ~step:L.Step_claim
          ~expect:L.Receipt_claimed
      in
      let* created = Io.create ~masc_dir fresh in
      match created with
      | Patch_walk_store_write.Created -> Ok (Admitted fresh)
      | Patch_walk_store_write.Name_taken -> (
        let* existing = Io.current ~masc_dir key in
        match L.receipt_next (R.law_of_stage existing.stage) L.Step_claim with
        | None -> Ok (classify existing)
        | Some _ ->
          Io.disagrees ~receipt_id "a stored receipt was let be claimed again"))

let check_recipients recipients =
  let rec go seen = function
    | [] -> Ok ()
    | r :: rest ->
      if J.is_blank r
      then Error (E.Bad_input "a walk recipient must not be blank")
      else if List.mem r seen
      then Error (E.Bad_input (Printf.sprintf "walk recipient %S is listed twice" r))
      else go (r :: seen) rest
  in
  go [] recipients

let settle ~masc_dir ~key ~result ~recipients ~wiring_rev ~now =
  let receipt_id = K.receipt_id key in
  let* () =
    if J.is_blank wiring_rev
    then Error (E.Bad_input "walk wiring_rev must not be blank")
    else check_recipients recipients
  in
  let* () = Io.check_time ~what:"settle time" now in
  Lock.with_store (fun () ->
      let* current = Io.current ~masc_dir key in
      let* () =
        Io.ask_law ~receipt_id ~at:(R.law_of_stage current.stage) ~step:L.Step_settle
          ~expect:L.Receipt_settled
      in
      match current.stage with
      | R.Settled _ | R.Emitted _ ->
        Io.disagrees ~receipt_id "a settled receipt was let settle again"
      | R.Claimed _ ->
        let* () = Io.check_answer ~masc_dir ~receipt_id current result in
        let recipients =
          List.map
            (fun recipient -> { R.recipient; status = L.Recipient_pending })
            recipients
        in
        let next =
          { current with
            stage =
              R.Settled
                { settlement = { R.result; wiring_rev; settled_at = now }
                ; recipients
                }
          }
        in
        let* () = Io.replace ~masc_dir next in
        Ok next)

let settled_parts ~receipt_id (r : R.t) =
  match r.stage with
  | R.Settled { settlement; recipients } -> Ok (settlement, recipients)
  | R.Claimed _ | R.Emitted _ ->
    Error (E.Not_settled { receipt_id; at = R.law_of_stage r.stage })

let equal_status a b =
  match a, b with
  | L.Recipient_pending, L.Recipient_pending
  | L.Recipient_accepted, L.Recipient_accepted
  | L.Recipient_undeliverable, L.Recipient_undeliverable -> true
  | L.Recipient_pending, (L.Recipient_accepted | L.Recipient_undeliverable)
  | L.Recipient_accepted, (L.Recipient_pending | L.Recipient_undeliverable)
  | L.Recipient_undeliverable, (L.Recipient_pending | L.Recipient_accepted) ->
    false

(* Writes the settled receipt with [recipients] unless nothing changed. *)
let with_recipients ~masc_dir (current : R.t) settlement recipients old =
  if List.equal equal_status (R.statuses recipients) (R.statuses old)
  then Ok current
  else
    let next = { current with stage = R.Settled { settlement; recipients } } in
    let* () = Io.replace ~masc_dir next in
    Ok next

type send_plan =
  { receipt : R.t
  ; send_now : string list
  }

let plan_sends ~masc_dir ~key ~allowed_now =
  let receipt_id = K.receipt_id key in
  Lock.with_store (fun () ->
      let* current = Io.current ~masc_dir key in
      let* settlement, old = settled_parts ~receipt_id current in
      let decided =
        List.map
          (fun (r : R.recipient) ->
            (r, L.decide_send r.status (List.mem r.recipient allowed_now)))
          old
      in
      let send_now =
        List.filter_map
          (fun ((r : R.recipient), decision) ->
            match decision with
            | L.Send_now -> Some r.recipient
            | L.No_send _ -> None)
          decided
      in
      let recipients =
        List.map
          (fun ((r : R.recipient), decision) ->
            match decision with
            | L.Send_now -> r
            | L.No_send status -> { r with R.status = status })
          decided
      in
      (* A withdrawn route stays closed even if a different recipient
         must wait for its stored answer to be restored. *)
      let* receipt = with_recipients ~masc_dir current settlement recipients old in
      let* () =
        match send_now with
        | [] -> Ok ()
        | _ :: _ -> Io.check_answer ~masc_dir ~receipt_id current settlement.result
      in
      Ok { receipt; send_now })

let record_send ~masc_dir ~key ~recipient result =
  let receipt_id = K.receipt_id key in
  Lock.with_store (fun () ->
      let* current = Io.current ~masc_dir key in
      let* settlement, old = settled_parts ~receipt_id current in
      match
        List.find_opt (fun (r : R.recipient) -> String.equal r.recipient recipient) old
      with
      | None -> Error (E.Unknown_recipient { receipt_id; recipient })
      | Some { R.status = (L.Recipient_accepted | L.Recipient_undeliverable) as status; _ }
        ->
        Error (E.Recipient_not_pending { receipt_id; recipient; status })
      | Some { R.status = L.Recipient_pending; _ } ->
        let status = L.status_after_send result in
        let recipients =
          List.map
            (fun (r : R.recipient) ->
              if String.equal r.recipient recipient then { r with R.status = status } else r)
            old
        in
        with_recipients ~masc_dir current settlement recipients old)

let mark_emitted ~masc_dir ~key ~now =
  let receipt_id = K.receipt_id key in
  let* () = Io.check_time ~what:"emit time" now in
  Lock.with_store (fun () ->
      let* current = Io.current ~masc_dir key in
      let stored =
        match current.stage with
        | R.Claimed _ -> []
        | R.Settled { recipients; _ } | R.Emitted { recipients; _ } ->
          R.statuses recipients
      in
      let* () =
        Io.ask_law ~receipt_id ~at:(R.law_of_stage current.stage)
          ~step:(L.Step_emit stored) ~expect:L.Receipt_emitted
      in
      match current.stage with
      | R.Settled { settlement; recipients } ->
        let next =
          { current with stage = R.Emitted { settlement; recipients; emitted_at = now } }
        in
        let* () = Io.replace ~masc_dir next in
        Ok next
      | R.Claimed _ | R.Emitted _ ->
        Io.disagrees ~receipt_id "a receipt that is not settled was let emit")

let read_pointed_answer ~masc_dir ~receipt_id ~digest =
  match Patch_walk_key.hex_of_receipt_id receipt_id with
  | None ->
      Error
        (Patch_walk_store_error.Bad_input
           (Printf.sprintf "not a walk receipt id: %S" receipt_id))
  | Some hex -> (
      match read_hex ~masc_dir hex with
      | Error _ as failed -> failed
      | Ok None -> Ok None
      | Ok (Some (receipt : R.t)) -> (
          match Patch_walk_answer_store.answer_ref ~key:receipt.key ~digest with
          | Error detail -> Error (Patch_walk_store_error.Bad_input detail)
          | Ok answer_ref -> (
              match Patch_walk_answer_store.read ~masc_dir answer_ref with
              | Ok answer -> Ok (Some answer)
              | Error (Patch_walk_store_error.Answer_missing { path = _ }) ->
                  Ok None
              | Error
                  ( Patch_walk_store_error.Bad_input _
                  | Patch_walk_store_error.Io _
                  | Patch_walk_store_error.Corrupt _
                  | Patch_walk_store_error.Identity_mismatch _
                  | Patch_walk_store_error.Digest_mismatch _
                  | Patch_walk_store_error.Answer_conflict _
                  | Patch_walk_store_error.Answer_off_claim _
                  | Patch_walk_store_error.Receipt_missing _
                  | Patch_walk_store_error.Step_refused _
                  | Patch_walk_store_error.Not_settled _
                  | Patch_walk_store_error.Unknown_recipient _
                  | Patch_walk_store_error.Recipient_not_pending _
                  | Patch_walk_store_error.Law_disagrees _ ) as failed ->
                  failed)))
