open Result.Syntax

type role = Giver | Recipient

type t =
  { seq : int
  ; role : role
  ; from_keeper : string
  ; to_keeper : string
  ; item : Keeper_portrait_item.t
  ; at : Candle_time.t
  }

let read ~base_path ~keeper ~seq =
  let* ledger = Candle_ledger.read ~base_path
    |> Result.map_error Candle_ledger.read_error_to_string in
  let events = Candle_ledger.events ledger in
  let keeper = Keeper_id.Keeper_name.to_string keeper in
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let* _balance = Candle_balance.replay events
      |> Result.map_error Candle_balance.error_to_string in
    let rec collect position found = function
      | [] -> found
      | (event : Candle_event.t) :: rest ->
        let found =
          match event.body with
          | Gifted_item { from_keeper; to_keeper; item }
            when Option.fold ~none:true ~some:(Int.equal position) seq ->
            let half role = { seq = position; role; from_keeper; to_keeper; item; at = event.at } :: found in
            if String.equal from_keeper keeper then half Giver
            else if String.equal to_keeper keeper then half Recipient
            else found
          | Gifted_item _ | Gifted _ | Granted _ | Equipped _ | Purchased _ | Paid _
          | Unattributed _ | Payout_failed _ | Payout_owed _ | Snapshot _
          | Candidate_window_held _ | Candidate_window_released _
          | Candidates _ | Candidates_fenced _ | Half_life_set _ -> found
        in
        match seq with
        | Some wanted when position >= wanted -> found
        | None | Some _ -> collect (position + 1) found rest
    in
    Ok (collect 1 [] events))
