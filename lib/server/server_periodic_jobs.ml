type first_run =
  | At_the_first_pass
  | After_one_period

type job =
  { name : string
  ; every_s : float
  ; first_run : first_run
  ; run : unit -> unit
  }

let each_pass name run = { name; every_s = 0.0; first_run = At_the_first_pass; run }
let every every_s first_run name run = { name; every_s; first_run; run }

let start ~sw ~clock ~label ~pass_every_s jobs =
  let started_at = Eio.Time.now clock in
  let next_runs =
    List.map
      (fun job ->
         let next =
           match job.first_run with
           | At_the_first_pass -> started_at
           | After_one_period -> started_at +. job.every_s
         in
         job, ref next)
      jobs
  in
  let step now (job, next) =
    if !next > now
    then None
    else
      Some
        ( job.name
        , fun () ->
            next := now +. job.every_s;
            job.run () )
  in
  Server_bootstrap_loops_fiber.fork_logged_fiber
    ~sw
    ~on_error:(Server_bootstrap_loops_fiber.log_server_fiber_crash label)
    (fun () ->
      while true do
        Eio.Time.sleep clock pass_every_s;
        Server_bootstrap_loops_fiber.run_steps
          ~on_error:(Server_bootstrap_loops_fiber.log_server_step_failure label)
          (List.filter_map (step (Eio.Time.now clock)) next_runs)
      done)
;;
