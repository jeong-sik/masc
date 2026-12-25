(* The Keeper cost window's answer changes when a row is written and, with no
   write, when a kept row or a kept day file leaves it. A write announces
   through the observer [install] puts on the metrics ledger. This fiber
   sleeps until the earliest leaving instant and announces it. A read that
   kept rows wakes it to look again: a file read for the first time can hold
   rows that leave sooner. *)

let install ~sw ~clock ~(config : Workspace.config) =
  let wake = Eio.Stream.create 1 in
  let wake_mu = Stdlib.Mutex.create () in
  (* The announcement neither yields nor raises, so the ledger writer can make
     it right after its append. *)
  let announce () = Workspace_dataset_event.announce Workspace_dataset_event.Keeper_costs in
  Keeper_types_support.install_cost_row_written_observer (fun ~base_path:_ -> announce ());
  Dashboard_http_keeper_feeds.install_keeper_costs_kept_observer (fun ~base_path ->
    if String.equal base_path config.base_path then
      Stdlib.Mutex.protect wake_mu (fun () ->
        if Eio.Stream.is_empty wake then Eio.Stream.add wake ()));
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec watch () =
      (* Goes over every kept row of every Keeper, each time one row leaves. A
         row kept meanwhile stays in [wake], so the wait below ends at once. *)
      let now = Eio.Time.now clock in
      let next =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          Dashboard_http_keeper_feeds.keeper_costs_next_change ~base_path:config.base_path
            ~now)
      in
      (match next with
       | None -> Eio.Stream.take wake
       | Some at ->
         (match
            Eio.Fiber.first
              (fun () ->
                Eio.Stream.take wake;
                `Kept_rows_changed)
              (fun () ->
                Eio.Time.sleep_until clock at;
                `Left_window)
          with
          (* The row can have left while the job above waited for a worker, and
             the next look counts only rows still to leave. *)
          | `Kept_rows_changed -> if at <= Eio.Time.now clock then announce ()
          | `Left_window -> announce ()));
      watch ()
    in
    watch ())
;;
