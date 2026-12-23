open Result.Syntax
open Keeper_msg_async_types
open Keeper_msg_async_state
open Keeper_msg_async_locks
open Keeper_msg_async_store
module Settlement = Keeper_msg_async_settlement

let validate_request_store_root ~base_path =
  match
    Fs_compat.inspect_owned_directory_chain
      ~ownership_root:base_path
      (request_dir ~base_path)
  with
  | Ok (Fs_compat.Owned_directory_missing | Fs_compat.Owned_directory _) -> Ok ()
  | Error rejection ->
    Error
      (Invalid_base_path
         { reason = Fs_compat.owned_directory_chain_rejection_to_string rejection })
;;

(* The row is taken before the files are looked at, so two submissions never
   work with one id. An id that names a run on the disk is given back. A new id
   whose files cannot be read means that the store cannot be read, and another
   id would not help. *)
let rec reserve ~ops ~base_path ~submitted_by ~keeper_name ~request_context =
  let again () = reserve ~ops ~base_path ~submitted_by ~keeper_name ~request_context in
  let request_id = ops.generate_request_id () in
  let key : Request_key.t = { base_path; request_id } in
  let opened =
    { request_id
    ; keeper_name
    ; base_path
    ; submitted_by
    ; request_context
    ; submitted_at = Time_compat.now ()
    ; state = Queued
    }
  in
  if not (is_safe_request_id request_id && add_row key opened)
  then again ()
  else (
    match load_request ~base_path ~request_id with
    | Ok None -> Ok (key, opened)
    | Ok (Some (Open _ | Closed _)) ->
      drop_row key;
      again ()
    | Error reason ->
      drop_row key;
      Error (Initial_persistence_failed { reason })
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      drop_row key;
      Printexc.raise_with_backtrace exn backtrace)
;;

let not_started reason = Never_started { reason }

let cut_off exn =
  let reason =
    if Eio.Fiber.is_cancelled ()
    then "The server runtime cancelled the run before its exit status was recorded."
    else
      Printf.sprintf
        "Execute raised before it returned a result (%s). Its exit status was not recorded."
        (Printexc.to_string exn)
  in
  Cut_off { reason }
;;

(* [f] gets the command only after [Running] is saved for good. An open record
   that still says [Queued] is then one whose command nobody was given. *)
let run_command ~ops ~f key (opened : opened record) =
  let running = { opened with state = Running } in
  match save_opened ~ops running with
  | Error reason ->
    not_started
      (Printf.sprintf
         "The start of the run could not be recorded (%s), so the server did not start it."
         reason)
  | exception ((Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
  | exception exn -> (* cancel-guard-ok: the caller settles this end before the fiber stops. *)
    not_started
      (Printf.sprintf
         "The server stopped the run before it started (%s)."
         (Printexc.to_string exn))
  | Ok () ->
    command_starts key running;
    (* The answer is kept as soon as there is one. What the switch does while
       it closes, or a release hook that raises, does not take it back. *)
    let answer = ref None in
    (match
       Eio.Switch.run (fun request_sw ->
         let given = f ~request_id:opened.request_id request_sw in
         answer := Some given;
         given)
     with
     | given -> Answered given
     | exception ((Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
     | exception exn -> (* cancel-guard-ok: the caller settles this end before the fiber stops. *)
       (match !answer with
        | Some given -> Answered given
        | None -> cut_off exn))
;;

let work ~ops ~tell ~wake ~f key opened =
  let ending = run_command ~ops ~f key opened in
  worker_ended key { ending; completed_at = Time_compat.now () };
  match Settlement.settle ~ops ~tell key with
  | Settlement.In_other_hands | Settlement.Not_open | Settlement.Still_owed _ -> ()
  | Settlement.Settled ended ->
    (match wake ended with
     | () -> ()
     | exception ((Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
     | exception exn -> (* cancel-guard-ok: this fiber ends here. The receipt is written, and the maintenance pulse wakes the Keeper for it. *)
       Log.Keeper.warn
         ~keeper_name:(Keeper_id.Keeper_name.to_string ended.keeper_name)
         "keeper_msg_async: the wake for run %s raised: %s"
         ended.request_id
         (Printexc.to_string exn))
;;

let start_worker ~background_sw work =
  let started = ref false in
  match
    Eio.Fiber.fork_daemon ~sw:background_sw (fun () ->
      started := true;
      work ();
      `Stop_daemon)
  with
  | () ->
    (* Eio drops a daemon of a switch that is being cancelled, and says nothing.
       One that has only not been scheduled yet still runs. *)
    (match !started, Eio.Switch.get_error background_sw with
     | true, (Some _ | None) | false, None -> Ok ()
     | false, Some cause -> Error (Printexc.to_string cause))
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Printexc.to_string exn)
;;

(* The run was never handed to a worker. A record that cannot be removed says
   [Queued], and the next pass tells the Keeper that the run never started. *)
let withdraw ~ops ~wait_budget key (opened : opened record) =
  let stays reason =
    Log.Keeper.warn
      ~keeper_name:(Keeper_id.Keeper_name.to_string opened.keeper_name)
      "keeper_msg_async: the record of the refused run %s may stay: %s"
      opened.request_id
      reason
  in
  Eio.Cancel.protect (fun () ->
    (match remove_opened ~ops ~wait_budget opened with
     | Ok () -> ()
     | Error reason -> stays reason
     | exception Lane_admission_timeout lane ->
       stays (Printf.sprintf "the %s lane was held too long" lane));
    drop_row key)
;;

let admit ~ops ~tell ~wake ~background_sw ~f ~remaining_budget key (opened : opened record) =
  let withdraw () = withdraw ~ops ~wait_budget:(remaining_budget ()) key opened in
  match save_opened ~ops ~wait_budget:(remaining_budget ()) opened with
  | exception exn ->
    (* The lane was not entered: it is held too long, or the caller was
       cancelled while it waited. Nothing was written. *)
    let backtrace = Printexc.get_raw_backtrace () in
    drop_row key;
    Printexc.raise_with_backtrace exn backtrace
  | Error reason ->
    withdraw ();
    Error (Initial_persistence_failed { reason })
  | Ok () ->
    (match
       start_worker ~background_sw (fun () -> work ~ops ~tell ~wake ~f key opened)
     with
     | Ok () -> Ok opened.request_id
     | Error reason ->
       withdraw ();
       Error (Background_fork_failed { reason })
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       withdraw ();
       Printexc.raise_with_backtrace exn backtrace)
;;

let submit
      ~ops
      ?request_context
      ~tell
      ~wake
      ~background_sw
      ~base_path
      ~caller
      ~f
      ~keeper_name
      ()
  =
  let* request_context =
    Keeper_msg_async_record.normalize_request_context request_context
    |> Result.map_error (fun reason -> Submit_invalid_request_context { reason })
  in
  let rejected result =
    Result.map_error (fun rejection -> Submit_rejected rejection) result
  in
  let* base_path, submitted_by = resolve_access_identity ~base_path ~caller |> rejected in
  let* keeper_name =
    Keeper_id.Keeper_name.of_string keeper_name
    |> Result.map_error (fun reason -> Submit_invalid_keeper_name { reason })
  in
  (* One admission deadline per submit, shared by every lane it waits for:
     the submission lane, and the persistence lane for the first record and for
     its removal when the run is refused (#25398). *)
  let wait_budget_sec = Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec () in
  let admission_started = Mtime_clock.now () in
  let remaining_budget () =
    Float.max 0.0 (wait_budget_sec -. elapsed_seconds admission_started)
  in
  match
    with_keeper_submission_lock
      ~wait_budget:(remaining_budget ())
      ~base_path
      ~keeper_name
      (fun () ->
         let* () = validate_request_store_root ~base_path |> rejected in
         let* key, opened =
           reserve ~ops ~base_path ~submitted_by ~keeper_name ~request_context
         in
         admit
           ~ops
           ~tell
           ~wake
           ~background_sw
           ~f
           ~remaining_budget
           key
           opened)
  with
  | result -> result
  | exception Lane_admission_timeout lane ->
    Error (Submit_lane_unavailable { lane; wait_budget_sec })
;;
