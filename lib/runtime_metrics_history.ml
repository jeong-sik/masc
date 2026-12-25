(* The runtime history answers the last day, an hour per bucket. *)
let window_minutes = 1440
let bucket_minutes = 60

(* An answer goes over every row of the day even when none is new, so it is a
   pool job of its own. It starts after the shared refresh has given its worker
   back: a caller that waits for another caller's refresh holds no worker. *)
let answer reading =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       Model_inference_metrics.runtime_history ~bucket_minutes reading))
;;

let history_now ~base_path =
  let shared =
    Model_inference_metrics_kept.refresh_shared_now ~name:__FUNCTION__ ~base_path ~window_minutes ()
  in
  ( shared.Model_inference_metrics_kept.observed_at
  , answer shared.Model_inference_metrics_kept.reading )
;;

let next_change ~base_path ~after =
  match Model_inference_metrics_kept.peek_shared ~base_path ~window_minutes with
  | None -> None
  | Some kept -> Model_inference_metrics_kept.next_change kept ~window_minutes ~after
;;

let install ~sw ~clock ~(config : Workspace.config) =
  let announce () =
    Workspace_dataset_event.announce Workspace_dataset_event.Runtime_metrics
  in
  let own_masc_root = Common.masc_dir_from_base_path ~base_path:config.base_path in
  Cost_ledger_row_signal.install (fun ~masc_root ->
    if String.equal masc_root own_masc_root then announce ());
  let wake = Eio.Stream.create 1 in
  let wake_mu = Stdlib.Mutex.create () in
  Model_inference_metrics_kept.install_shared_observer
    (fun ~base_path ~window_minutes:updated_window ->
      if updated_window = window_minutes && String.equal base_path config.base_path
      then
        Stdlib.Mutex.protect wake_mu (fun () ->
          if Eio.Stream.is_empty wake then Eio.Stream.add wake ()));
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec watch () =
      (* Goes over every kept row, each time one row leaves. A reading kept
         meanwhile stays in [wake], so the wait below ends at once. *)
      let after = Eio.Time.now clock in
      let next =
        Pool_work.submit
          (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
             next_change ~base_path:config.base_path ~after))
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
