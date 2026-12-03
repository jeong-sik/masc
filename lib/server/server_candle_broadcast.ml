let announce events =
  if events <> [] then (
    Candle_shop_receipts.wake ();
    Workspace_dataset_event.announce Candle_ledger);
  match Candle_observe.keepers_touched events with
  | Candle_observe.Every_keeper -> Keeper_row_broadcast.roster_changed ()
  | Candle_observe.Keepers keepers ->
    List.iter (fun keeper_name -> Keeper_row_broadcast.changed ~keeper_name) keepers
;;

let install () = Candle_ledger.install_append_observer announce

let start_shop_receipts ~sw ~base_path =
  Candle_shop_receipts.start ~sw ~base_path
    ~on_change:(fun () -> Workspace_dataset_event.announce Candle_shop_receipts)
;;
