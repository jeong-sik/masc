(* Host_fd_pressure_poller — see .mli for contract.

   Design choices worth noting:
   - [Keeper_fd_pressure.engage_external] records each exact (level, ts)
     signal once, so an unchanged state file does not inflate telemetry.
   - Missing files are normal absence. Parse failures are throttled warnings —
     during normal operation the file is *absent* most of the time. *)

type state_file_source =
  | Canonical_env
  | Default

type state_file_resolution =
  { path : string
  ; source : state_file_source
  }

let state_file_source_to_string = function
  | Canonical_env -> Env_config_core.host_fd_pressure_state_file_env_key
  | Default -> "default"

let state_filename = "masc-host-pressure.state"

let default_state_file_path ~base_path =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path)
    state_filename
;;

let resolve_state_file_path ~base_path () =
  match Env_config_core.host_fd_pressure_state_file_path_opt () with
  | Some path -> { path; source = Canonical_env }
  | None -> { path = default_state_file_path ~base_path; source = Default }
;;

let poll_interval_sec = Env_config_runtime_services.Host_pressure.fd_poll_interval_sec

(* sysmon emits compact numeric offsets such as [+0900]. This is the sole
   production caller that explicitly opts into Ptime's non-strict ISO-8601
   compatibility surface; the offset is still applied to the UTC result. *)
let parse_iso8601_opt value = Time_codec.parse_rfc3339_opt ~strict:false value

module For_testing = struct
  let parse_state_timestamp = parse_iso8601_opt
end

type parsed =
  { level : Keeper_fd_pressure.external_level
  ; ts : float
  ; reason : string
  }

let parse_state_line line =
  match Yojson.Safe.from_string line with
  | json ->
    (try
       let level_str = (match Json_util.assoc_member_opt "level" json with Some (`String s) -> s | _ -> "") in
       let level =
         match String.uppercase_ascii level_str with
         | "WARN" -> Some Keeper_fd_pressure.External_warn
         | "CRIT" -> Some Keeper_fd_pressure.External_crit
         | _ -> None
       in
       let ts_str =
         match json |> Json_util.assoc_member_opt "ts" with
         | Some (`String s) -> s
         | _ -> ""
       in
       let kinds =
         match json |> Json_util.assoc_member_opt "kinds" with
         | Some (`String s) -> s
         | _ -> "?"
       in
       let summary =
         match json |> Json_util.assoc_member_opt "summary" with
         | Some (`String s) -> s
         | _ -> ""
       in
       match level, parse_iso8601_opt ts_str with
       | Some level, Some ts ->
         let reason =
           let r = Printf.sprintf "sysmon kinds=%s %s" kinds summary in
           if String.length r > 200 then String_util.utf8_prefix ~max_bytes:200 r else r
         in
         Some { level; ts; reason }
       | _ -> None
     with
     (* Narrowed from a wildcard to the only exception the
        Yojson projection helpers raise on wrong-typed JSON. *)
     | Yojson.Safe.Util.Type_error _ -> None)
  (* Narrowed from a wildcard to the only exception
     [Yojson.Safe.from_string] raises on malformed JSON.  An I/O or
     internal runtime exception bubbles to the caller. *)
  | exception Yojson.Json_error _ -> None
;;

let read_state_file path =
  try
    let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    let ic =
      try Unix.in_channel_of_descr fd with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        (try Unix.close fd with Unix.Unix_error _ -> ());
        Printexc.raise_with_backtrace exn bt
    in
    Ok
      (Fun.protect
         ~finally:(fun () -> close_in_noerr ic)
         (fun () ->
            match input_line ic with
            | line -> Some line
            | exception End_of_file -> None))
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | Unix.Unix_error (error, operation, argument) ->
    Error
      (Printf.sprintf
         "%s(%s): %s"
         operation
         argument
         (Unix.error_message error))
  | Sys_error detail -> Error detail
;;

(* A state line that does not parse is quoted in the warning, cut to this many
   bytes. *)
let malformed_line_log_max_bytes = 80

let last_warn_log_at = Atomic.make 0.0

(* 1 hour throttle for poller WARN logs: parse failures should not flood.
   Takes a thunk so the message-building work is skipped when throttled. *)
let log_throttled_warn (mk_msg : unit -> string) =
  let now = Time_compat.now () in
  let last = Atomic.get last_warn_log_at in
  if now -. last >= Masc_time_constants.hour && Atomic.compare_and_set last_warn_log_at last now
  then Log.Server.warn "%s" (mk_msg ())
;;

let one_tick path =
  match read_state_file path with
  | Ok None -> ()
  | Error detail ->
    log_throttled_warn (fun () ->
      Printf.sprintf
        "host_fd_pressure_poller: state read failed path=%s detail=%s"
        path
        detail)
  | Ok (Some line) ->
    (match parse_state_line line with
     | Some p ->
       Keeper_fd_pressure.engage_external
         ~reason:p.reason
         ~level:p.level
         ~ts:p.ts
         ()
     | None ->
       log_throttled_warn (fun () ->
         let truncated =
           if String.length line > malformed_line_log_max_bytes
           then String_util.utf8_prefix ~max_bytes:malformed_line_log_max_bytes line
           else line
         in
         Printf.sprintf
           "host_fd_pressure_poller: malformed state line (truncated): %s"
           truncated))
;;

let start ~sw ~clock ~base_path =
  Eio.Fiber.fork ~sw (fun () ->
    let resolution = resolve_state_file_path ~base_path () in
    let path = resolution.path in
    let interval = poll_interval_sec () in
    Log.Server.info
      "host_fd_pressure_poller: started path=%s source=%s interval=%.1fs"
      path
      (state_file_source_to_string resolution.source)
      interval;
    let rec loop () =
      Eio.Time.sleep clock interval;
      (try one_tick path with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
         log_throttled_warn (fun () ->
           Printf.sprintf
             "host_fd_pressure_poller: tick crashed: %s"
             (Printexc.to_string exn)));
      loop ()
    in
    try loop () with
    | Eio.Cancel.Cancelled _ as exn ->
      Eio.Cancel.protect (fun () ->
        Log.Server.info "host_fd_pressure_poller: cancelled, exiting cleanly");
      raise exn)
;;
