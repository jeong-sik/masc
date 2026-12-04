type t =
  { seq : int
  ; at : Candle_time.t
  ; item : Keeper_portrait_item.t
  ; amount_milli : int
  }

type page = { receipts : t list; next_before_seq : int option }

type read_error =
  | Preparing
  | Unavailable of string

module Buyer = Map.Make (String)
module Newest_first = Map.Make (struct
  type t = int
  let compare a b = Int.compare b a
end)

type index = t Newest_first.t Buyer.t

type progress =
  { reader : Candle_ledger.reader
  ; balance : Candle_balance.t
  ; purchases : index
  }

let empty =
  { reader = Candle_ledger.reader
  ; balance = Candle_balance.empty
  ; purchases = Buyer.empty
  }
;;

type runtime =
  { base_path : string
  ; notify : unit -> unit
  ; wake : Eio.Condition.t
  ; pending : bool Atomic.t
  ; visible : (progress, read_error) result Atomic.t
  }

let owner : runtime option Atomic.t = Atomic.make None

let page_size = 40

let request_refresh runtime =
  Atomic.set runtime.pending true;
  Eio.Condition.broadcast runtime.wake
;;

let page index ~buyer ~before_seq =
  let receipts =
    match Buyer.find_opt (Keeper_id.Keeper_name.to_string buyer) index with
    | None -> []
    | Some rows ->
      let entries =
        match before_seq with
        | None -> Newest_first.to_seq rows
        | Some seq when seq > 1 -> Newest_first.to_seq_from (seq - 1) rows
        | Some _ -> Seq.empty
      in
      entries |> Seq.take (page_size + 1) |> Seq.map snd |> List.of_seq
  in
  if List.length receipts > page_size
  then
    let receipts = List.take page_size receipts in
    let next_before_seq = List.nth_opt receipts (page_size - 1) |> Option.map (fun row -> row.seq) in
    { receipts; next_before_seq }
  else { receipts; next_before_seq = None }
;;

let read ~base_path ~buyer ~before_seq =
  match Atomic.get owner with
  | None -> Error Preparing
  | Some runtime when not (String.equal runtime.base_path base_path) -> Error Preparing
  | Some runtime ->
    let published = Atomic.get runtime.visible in
    match published with
    | Error _ as error -> error
    | Ok progress ->
      match Candle_ledger.reader_matches_file ~base_path progress.reader with
      | Ok true -> Ok (page progress.purchases ~buyer ~before_seq)
      | Ok false ->
        ignore (Atomic.compare_and_set runtime.visible published (Error Preparing) : bool);
        request_refresh runtime;
        Error Preparing
      | Error detail -> Error (Unavailable (Candle_ledger.read_error_to_string detail))
;;

let add_purchase index (seq, (event : Candle_event.t)) =
  match event.body with
  | Purchased { keeper; item; amount_milli; equipped = _ } ->
    let receipt = { seq; at = event.at; item; amount_milli } in
    Buyer.update keeper
      (fun rows ->
         let rows = Option.value rows ~default:Newest_first.empty in
         Some (Newest_first.add seq receipt rows))
      index
  | Equipped _ | Granted _ | Gifted _ | Gifted_item _ | Half_life_set _
  | Snapshot _ | Payout_owed _ | Candidates _ | Candidates_fenced _
  | Candidate_window_held _ | Candidate_window_released _ | Paid _
  | Unattributed _ | Payout_failed _ -> index
;;

let publish runtime next =
  let prev = Atomic.exchange runtime.visible next in
  match prev, next with
  | Ok prev, Ok next when prev.purchases == next.purchases -> ()
  | Error Preparing, Error Preparing -> ()
  | Error (Unavailable previous), Error (Unavailable next) when String.equal previous next -> ()
  | (Ok _ | Error (Preparing | Unavailable _)), (Ok _ | Error (Preparing | Unavailable _)) ->
    runtime.notify ()
;;

let advance progress reader rows =
  Candle_balance.replay_from progress.balance (List.map snd rows)
  |> Result.map (fun balance ->
    { reader; balance; purchases = List.fold_left add_purchase progress.purchases rows })
;;

let rec refresh runtime progress =
  match Candle_ledger.read_chunk ~base_path:runtime.base_path progress.reader with
  | Error (Candle_ledger.Locked _) -> progress
  | Error ((Candle_ledger.Store_failed _ | Candle_ledger.Row_rejected _) as err) ->
    publish runtime (Error (Unavailable (Candle_ledger.read_error_to_string err)));
    progress
  | Ok Candle_ledger.Source_changed ->
    publish runtime (Error Preparing);
    Eio.Fiber.yield ();
    refresh runtime empty
  | Ok (Candle_ledger.More (reader, rows) | Candle_ledger.At_tip (reader, rows) as chunk) ->
    (match advance progress reader rows with
     | Error err ->
       publish runtime (Error (Unavailable (Candle_balance.error_to_string err)));
       progress
     | Ok next ->
       match chunk with
       | Candle_ledger.At_tip _ -> publish runtime (Ok next); next
       | Candle_ledger.More _ ->
         Eio.Fiber.yield ();
         refresh runtime next
       | Candle_ledger.Source_changed -> next)
;;

let wake () =
  match Atomic.get owner with
  | None -> ()
  | Some runtime -> request_refresh runtime
;;

let install ~sw ~base_path ~on_change =
  let runtime =
    { base_path
    ; notify = on_change
    ; wake = Eio.Condition.create ()
    ; pending = Atomic.make true
    ; visible = Atomic.make (Error Preparing)
    }
  in
  let installed = Some runtime in
  if Atomic.compare_and_set owner None installed then (
    Eio.Switch.on_release sw (fun () ->
      ignore (Atomic.compare_and_set owner installed None : bool));
    Some runtime)
  else None
;;

let start ~sw ~base_path ~on_change =
  Eio.Switch.check sw;
  match install ~sw ~base_path ~on_change with
  | None -> ()
  | Some runtime ->
    Eio.Fiber.fork_daemon ~sw (fun () ->
      let progress = ref empty in
      Eio.Condition.loop_no_mutex runtime.wake (fun () ->
        if Atomic.exchange runtime.pending false then progress := refresh runtime !progress;
        None))
;;

module For_testing = struct
  let with_refreshed ~base_path f =
    Eio.Switch.run @@ fun sw ->
    match install ~sw ~base_path ~on_change:(fun () -> ()) with
    | None -> f ()
    | Some runtime ->
      ignore (refresh runtime empty : progress);
      f ()
end
