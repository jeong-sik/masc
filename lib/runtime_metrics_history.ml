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

(* Goes over every kept row, so it is a pool job. *)
let next_change ~base_path ~after =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       Option.bind
         (Model_inference_metrics_kept.peek_shared ~base_path ~window_minutes)
         (Model_inference_metrics_kept.next_change ~window_minutes ~after)))
;;
