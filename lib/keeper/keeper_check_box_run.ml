type run_id = string

let run_id_max_length = 64

let run_id_of_string value =
  let allowed = function
    | 'a' .. 'z' | '0' .. '9' | '-' -> true
    | _ -> false
  in
  let length = String.length value in
  if length = 0 || length > run_id_max_length
  then
    Error
      (Printf.sprintf
         "check_run_id_invalid: %S must be 1 to %d characters"
         value
         run_id_max_length)
  else if Char.equal value.[0] '-'
  then Error (Printf.sprintf "check_run_id_invalid: %S starts with '-'" value)
  else if not (String.for_all allowed value)
  then
    Error
      (Printf.sprintf "check_run_id_invalid: %S may hold only a-z, 0-9 and '-'" value)
  else Ok value
;;

let run_id_to_string id = id

(* A UUIDv7 is 36 characters of lowercase hex and '-', starting with a hex
   digit, so it is a run id as minted. *)
let fresh_run_id () = Random_id.uuid_v7 ()

type step =
  | Prepare
  | Upload_harness
  | Upload_deliverable

type 'stop outcome =
  | Exited of
      { status : Unix.process_status
      ; stdout : string
      ; stderr : string
      }
  | Timed_out of
      { stdout : string
      ; stderr : string
      }
  | Box_failed of
      { step : step
      ; reason : string
      }
  | Command_unreached of string
  | Stopped of 'stop
  | Raised of string

type cleanup =
  | Removed
  | Nothing_made
  | Left of string

type 'stop report =
  { runner : string
  ; run_root : string
  ; outcome : 'stop outcome
  ; cleanup : cleanup
  }

type refusal =
  | Box_refused of Keeper_sandbox_ssh.check_box_refusal
  | Destination_invalid of string
  | Timeout_invalid of int

let refusal_to_string = function
  | Box_refused refusal -> Keeper_sandbox_ssh.check_box_refusal_to_string refusal
  | Destination_invalid detail -> detail
  | Timeout_invalid seconds ->
    Printf.sprintf "check_timeout_invalid: timeout_sec must be at least 1, got %d" seconds
;;

let checks_dir = ".masc-checks"

(* The RFC names the two files; the harness's command reads them by these
   names in the run's folder. *)
let harness_file = "harness.tar"
let deliverable_file = "deliverable.tar"

let join root name =
  if String.ends_with ~suffix:"/" root then root ^ name else root ^ "/" ^ name
;;

let status_text = function
  | Unix.WEXITED code -> Printf.sprintf "exit %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "stopped by signal %d" signal
;;

(* The run's record, the queue of the Keeper that started it and a Task's
   evidence each keep what the box wrote about a step that failed. *)
let box_words_max_bytes = 8 * 1024

let step_failure status stderr =
  let words, cut =
    Keeper_text_processing.truncate_utf8_prefix ~max_bytes:box_words_max_bytes
      (String.trim stderr)
  in
  let end_ = if cut then Printf.sprintf " (cut at %d bytes)" box_words_max_bytes else "" in
  status_text status ^ ": " ^ words ^ end_
;;

let send ?stdin run argv =
  run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:stdin ~argv ~env:[||]
    ~cwd:None
;;

(* The box steps succeed only on a clean exit: a folder that was not made or
   a file that was not written leaves the command nothing to read. *)
let box_step ~step (outcome : Masc_exec.Sandbox_target.run_outcome) =
  match outcome with
  | Ran { status; stderr; _ } ->
    (match status with
     | Unix.WEXITED 0 -> Ok ()
     | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
       Error (Box_failed { step; reason = step_failure status stderr }))
  | Transport_failed { reason; _ } -> Error (Box_failed { step; reason })
;;

let command_outcome (outcome : Masc_exec.Sandbox_target.run_outcome) =
  match outcome with
  | Ran { status; stdout; stderr; _ } -> Exited { status; stdout; stderr }
  | Transport_failed { failure = Payload_timed_out; stdout; stderr; _ } ->
    Timed_out { stdout; stderr }
  | Transport_failed { failure = (Lane_unavailable | Runner_deadline _); reason; _ } ->
    Command_unreached reason
;;

type place =
  { host : string
  ; user : string
  ; port : int
  ; run_root : string
  }

type box =
  { runner : string
  ; timeout_sec : int
  ; remote : Keeper_sandbox_remote.check_box
  ; root : string
  ; dir : string
  ; place : place
  }

let admit ?ssh_bin ~base_path ~runner ~run_id ~timeout_sec () =
  let open Result.Syntax in
  let* () = if timeout_sec >= 1 then Ok () else Error (Timeout_invalid timeout_sec) in
  let* endpoint =
    Keeper_sandbox_ssh.resolve_check_box ~base_path ~runner
    |> Result.map_error (fun refusal -> Box_refused refusal)
  in
  let* () =
    Exec_ssh_endpoint.validate_destination ~host:endpoint.host ~user:endpoint.user
    |> Result.map_error (fun detail -> Destination_invalid detail)
  in
  let remote =
    Keeper_sandbox_remote.of_check_box ~base_path
      (Keeper_sandbox_ssh.openssh_configuration ?ssh_bin ~base_path ~endpoint ())
  in
  let root =
    Keeper_remote_path.normalize_remote (Keeper_sandbox_remote.check_box_remote_root remote)
  in
  let dir = join root checks_dir in
  (* [Exec_ssh_endpoint.same_account] reads a host without its case. *)
  let place =
    { host = String.lowercase_ascii endpoint.host
    ; user = endpoint.user
    ; port = endpoint.port
    ; run_root = join dir run_id
    }
  in
  Ok { runner; timeout_sec; remote; root; dir; place }
;;

let place (box : box) = box.place

let runner_at ?deadline (box : box) request_root =
  Keeper_sandbox_remote.check_box_runner ?deadline ~request_root
    ~timeout_sec:(Float.of_int box.timeout_sec) box.remote
;;

(* The removal can follow a cancellation, so it has a deadline of its own:
   [timeout_sec] and the box's dispatch overhead in all, including the wait
   for one of the endpoint's session slots. The command can leave a
   subfolder it made unwritable, so permissions are opened before [rm]. A
   runner may raise; the removal reports that rather than replacing the
   run's own result. *)
let remove_folder (box : box) =
  let deadline =
    Monotonic_deadline.after
      ~seconds:
        (Float.of_int box.timeout_sec
         +. Keeper_sandbox_remote.check_box_dispatch_overhead_sec box.remote)
  in
  let cleanup =
    match runner_at ~deadline box box.root with
    | Error reason -> Left reason
    | Ok at_root ->
      (match
         send at_root
           [ "sh"
           ; "-c"
           ; "chmod -R u+rwX -- \"$1\" 2>/dev/null; rm -rf -- \"$1\""
           ; "sh"
           ; box.place.run_root
           ]
       with
       | Ran { status; stderr; _ } ->
         (match status with
          | Unix.WEXITED 0 -> Removed
          | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
            Left (step_failure status stderr))
       | Transport_failed { reason; _ } -> Left reason
       | exception exn -> Left ("check_run_cleanup_raised: " ^ Printexc.to_string exn))
  in
  (match cleanup with
   | Removed | Nothing_made -> ()
   | Left _ ->
     (* A removal the caller's cancellation ended says nothing about the
        folder, so the cancellation goes on instead. Under
        [Eio.Cancel.protect] this does nothing. *)
     Eio.Fiber.check ());
  cleanup
;;

let run_on ?stop (box : box) ~argv ~harness ~deliverable =
  (* Whether the run's folder may be there. It starts true: a [prepare]
     interrupted after its request left may have made it, including a
     signal after mkdir succeeded. A normal nonzero exit means mkdir
     failed, for example because another run's folder was there. *)
  let may_have_made = ref true in
  let prepare () =
    match runner_at box box.root with
    | Error reason ->
      may_have_made := false;
      Error (Box_failed { step = Prepare; reason })
    | Ok at_root ->
      (* [mkdir] without [-p] for the run's own folder: a folder already
         there is not this run's to fill. *)
      let outcome =
        send at_root
          [ "sh"
          ; "-c"
          ; "mkdir -p -- \"$1\" && mkdir -- \"$2\""
          ; "sh"
          ; box.dir
          ; box.place.run_root
          ]
      in
      (match outcome with
       | Ran { status; _ } ->
         (match status with
          | Unix.WEXITED 0 | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> ()
          | Unix.WEXITED _ -> may_have_made := false)
       | Transport_failed _ -> ());
      box_step ~step:Prepare outcome
  in
  let in_run_folder () =
    match runner_at box box.place.run_root with
    | Error reason -> Box_failed { step = Prepare; reason }
    | Ok in_run ->
      let upload step name bytes =
        send in_run ~stdin:bytes [ "sh"; "-c"; "cat > \"$1\""; "sh"; name ]
        |> box_step ~step
      in
      (match upload Upload_harness harness_file harness with
       | Error outcome -> outcome
       | Ok () ->
         (match upload Upload_deliverable deliverable_file deliverable with
          | Error outcome -> outcome
          | Ok () -> command_outcome (send in_run argv)))
  in
  let box_work () =
    match prepare () with
    | Error outcome -> outcome
    | Ok () -> in_run_folder ()
  in
  (* A stop cancels the box work, whose requests end their remote commands,
     and the run goes on to its removal. When the work and the stop both
     finish, the work's result is the run's. *)
  let work () =
    match stop with
    | None -> box_work ()
    | Some stop ->
      Eio.Fiber.first
        ~combine:(fun first second ->
          match first with
          | Stopped _ -> second
          | Exited _ | Timed_out _ | Box_failed _ | Command_unreached _ | Raised _ -> first)
        box_work
        (fun () -> Stopped (Eio.Promise.await stop))
  in
  let cleanup () =
    if !may_have_made then Eio.Cancel.protect (fun () -> remove_folder box) else Nothing_made
  in
  let report outcome =
    ({ runner = box.runner; run_root = box.place.run_root; outcome; cleanup = cleanup () }
     : _ report)
  in
  match work () with
  | outcome -> report outcome
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (* Cancellation reaches here as an exception. The removal runs protected
       from it, and the exception goes on. Its result has no report to ride
       in, so a folder left behind is logged. *)
    let backtrace = Printexc.get_raw_backtrace () in
    (match cleanup () with
     | Removed | Nothing_made -> ()
     | Left detail ->
       Log.Keeper.warn "check_run_cleanup_failed: runner %s left %s: %s" box.runner
         box.place.run_root detail);
    Printexc.raise_with_backtrace exn backtrace
  | exception exn ->
    (* masc itself raised, so the command's result is unknown. The run still
       removes its folder and says what was raised. *)
    let detail = Printexc.to_string exn in
    Log.Keeper.error "check_run_raised: runner %s run %s: %s" box.runner
      box.place.run_root detail;
    report (Raised detail)
;;

let run ?ssh_bin ~base_path ~runner ~run_id ~timeout_sec ~argv ~harness ~deliverable () =
  Result.map
    (fun box -> run_on box ~argv ~harness ~deliverable)
    (admit ?ssh_bin ~base_path ~runner ~run_id ~timeout_sec ())
;;
