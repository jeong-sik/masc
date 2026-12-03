open Result.Syntax

type t =
  { seq : int
  ; at : Candle_time.t
  ; item : Keeper_portrait_item.t
  ; amount_milli : int
  }

let read ~base_path ~buyer =
  let* ledger = Candle_ledger.read ~base_path |> Result.map_error Candle_ledger.read_error_to_string in
  let events = Candle_ledger.events ledger in
  let buyer = Keeper_id.Keeper_name.to_string buyer in
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let* _ = Candle_balance.replay events |> Result.map_error Candle_balance.error_to_string in
    let rec collect seq purchases = function
      | [] -> purchases
      | (event : Candle_event.t) :: rest ->
        let purchases = match event.body with
          | Purchased { keeper; item; amount_milli; equipped = _ } when String.equal keeper buyer ->
            { seq; at = event.at; item; amount_milli } :: purchases
          | Purchased _ | Equipped _ | Granted _ | Gifted _ | Gifted_item _ | Half_life_set _
          | Snapshot _ | Payout_owed _ | Candidates _ | Candidates_fenced _
          | Candidate_window_held _ | Candidate_window_released _ | Paid _
          | Unattributed _ | Payout_failed _ -> purchases
        in
        collect (seq + 1) purchases rest
    in
    Ok (collect 1 [] events))
