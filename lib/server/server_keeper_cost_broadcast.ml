(* The Keeper cost window's answer changes when a row is written and, with no
   write, when a kept row or a kept day file leaves it. A write announces
   through the observer [install] puts on the metrics ledger. This fiber
   sleeps until the earliest leaving instant and announces it. A read that
   kept rows wakes it to look again: a file read for the first time can hold
   rows that leave sooner. *)

(* The cost read is cached per workspace and standard window. *)
let cache_key_prefix = "keeper_costs:"

let cache_key ~base_path ~window_minutes =
  Printf.sprintf "%s%s:%d" cache_key_prefix base_path window_minutes

(* The cost answer changed. Cached windows go first, so the read an
   announcement starts computes again. Every workspace's windows go, as for
   the harness verdicts: a writer may spell the workspace path differently
   from the reader that built the key. Neither call yields or raises, so the
   ledger writer can call this right after its append. *)
let announce_changed () =
  Dashboard_cache.invalidate_prefix cache_key_prefix;
  Workspace_dataset_event.announce Workspace_dataset_event.Keeper_costs

let install ~sw ~clock ~(config : Workspace.config) =
  let wake = Eio.Stream.create 1 in
  let wake_mu = Stdlib.Mutex.create () in
  Keeper_types_support.install_cost_row_written_observer (fun ~base_path:_ ->
    announce_changed ());
  Dashboard_http_keeper_feeds.install_keeper_costs_kept_observer (fun ~base_path ->
    if String.equal base_path config.base_path then
      Stdlib.Mutex.protect wake_mu (fun () ->
        if Eio.Stream.is_empty wake then Eio.Stream.add wake ()));
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec watch () =
      let next =
        Dashboard_http_keeper_feeds.keeper_costs_next_change ~base_path:config.base_path
          ~now:(Eio.Time.now clock)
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
          | `Kept_rows_changed -> ()
          | `Left_window -> announce_changed ()));
      watch ()
    in
    watch ())
;;
