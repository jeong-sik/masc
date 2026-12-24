(* The runtime history answers the last day, an hour per bucket. *)
let window_minutes = 1440
let bucket_minutes = 60

let refresh ~name ~base_path ~now =
  (Model_inference_metrics_kept.refresh_shared ~name ~base_path ~window_minutes ~now ())
    .Model_inference_metrics_kept.reading
;;

(* An answer goes over every row of the day even when none is new, so it is a
   pool job of its own. It starts after the shared refresh has given its worker
   back: a caller that waits for another caller's refresh holds no worker. *)
let answer_json ~observed_at reading =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       Model_inference_metrics.runtime_metrics_json ~observed_at ~window_minutes ~bucket_minutes
         reading))
;;

let answer reading =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       Model_inference_metrics.runtime_history ~bucket_minutes reading))
;;

let read ~base_path ~now =
  answer_json ~observed_at:now (refresh ~name:__FUNCTION__ ~base_path ~now)
;;

let read_now ~base_path =
  let shared =
    Model_inference_metrics_kept.refresh_shared_now ~name:__FUNCTION__ ~base_path ~window_minutes ()
  in
  answer_json ~observed_at:shared.Model_inference_metrics_kept.observed_at
    shared.Model_inference_metrics_kept.reading
;;

let history ~base_path ~now = answer (refresh ~name:__FUNCTION__ ~base_path ~now)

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
      (match next_change ~base_path:config.base_path ~after:(Eio.Time.now clock) with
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
          | `Left_window -> announce ()));
      watch ()
    in
    watch ())
;;
