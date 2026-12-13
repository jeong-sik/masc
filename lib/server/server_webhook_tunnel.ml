type provider =
  | Cloudflared
  | Tailscale_funnel

type start_error =
  | Already_starting
  | Different_provider_running of provider
  | Binary_not_found of string
  | Invalid_local_target of string
  | Cancelled
  | Start_failed of string

let provider_to_string = function
  | Cloudflared -> "cloudflared"
  | Tailscale_funnel -> "tailscale_funnel"
;;

let provider_of_string = function
  | "cloudflared" -> Some Cloudflared
  | "tailscale_funnel" -> Some Tailscale_funnel
  | _ -> None
;;

let provider_label = function
  | Cloudflared -> "Cloudflare Quick Tunnel"
  | Tailscale_funnel -> "Tailscale Funnel"
;;

let provider_binary_name = function
  | Cloudflared -> "cloudflared"
  | Tailscale_funnel -> "tailscale"
;;

let provider_install_hint = function
  | Cloudflared -> "brew install cloudflared"
  | Tailscale_funnel -> "https://tailscale.com/download"
;;

let start_error_to_string = function
  | Already_starting -> "webhook tunnel is already starting"
  | Different_provider_running active ->
    Printf.sprintf
      "%s is already running; stop it before starting another tunnel provider"
      (provider_label active)
  | Binary_not_found message -> message
  | Invalid_local_target reason -> reason
  | Cancelled -> "webhook tunnel startup was cancelled"
  | Start_failed reason -> reason
;;

let is_dns_label label =
  let len = String.length label in
  len >= 1
  && len <= 63
  && label.[0] <> '-'
  && label.[len - 1] <> '-'
  &&
  let rec check i =
    if i >= len
    then true
    else
      match label.[i] with
      | 'a' .. 'z' | '0' .. '9' | '-' -> check (i + 1)
      | _ -> false
  in
  check 0
;;

let is_host_char = function
  | 'a' .. 'z' | '0' .. '9' | '.' | '-' -> true
  | _ -> false
;;

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

(* Allowlisted trailing delimiters after an origin token on a log line.
   Rejects '%' (percent-encoded suffix), '@' (userinfo), ':' / '.' / '-' / '_' /
   alphanumerics so truncated or spoofed hostnames never match. *)
let is_origin_terminator = function
  | ' ' | '\t' | '\r' | '\n' | '/' | '|' | '"' | '\'' | ')' | ']' | ',' | ';' | '?' | '#' ->
    true
  | _ -> false
;;

let find_substring ~needle ~start haystack =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  let rec loop i =
    if i + nlen > hlen
    then None
    else if String.sub haystack i nlen = needle
    then Some i
    else loop (i + 1)
  in
  if nlen = 0 then Some start else loop start
;;

let scan_https_origins ~accept text =
  let lower = String.lowercase_ascii text in
  let len = String.length lower in
  let prefix = "https://" in
  let prefix_len = String.length prefix in
  let rec loop pos =
    match find_substring ~needle:prefix ~start:pos lower with
    | None -> None
    | Some idx ->
      let host_start = idx + prefix_len in
      let rec scan_host i =
        if i < len && is_host_char lower.[i] then scan_host (i + 1) else i
      in
      let host_end = scan_host host_start in
      let cand_end =
        if host_end < len && lower.[host_end] = ':'
        then (
          let rec scan_port i =
            if i < len && is_digit lower.[i] then scan_port (i + 1) else i
          in
          let port_end = scan_port (host_end + 1) in
          if port_end > host_end + 1 then port_end else host_end)
        else host_end
      in
      let boundary_ok =
        cand_end >= len || is_origin_terminator lower.[cand_end]
      in
      let matched =
        if host_end > host_start && boundary_ok
        then (
          let candidate = String.sub lower idx (cand_end - idx) in
          match Server_request_authority.parse_serialized_origin candidate with
          | Ok ({ Http_origin.scheme = Http_origin.Https; authority } as origin)
            when authority.port <> Some 0 && accept authority ->
            Some (Server_request_authority.serialized_origin_to_string origin)
          | Ok { Http_origin.scheme = Http_origin.Https | Http_origin.Http; _ }
          | Error `Malformed -> None)
        else None
      in
      (match matched with
       | Some _ as found -> found
       | None -> loop host_start)
  in
  loop 0
;;

let parse_cloudflared_origin text =
  let suffix = ".trycloudflare.com" in
  let suffix_len = String.length suffix in
  scan_https_origins text ~accept:(fun (authority : Http_origin.host_port) ->
    authority.port = None
    && String.ends_with ~suffix authority.host
    && String.length authority.host > suffix_len
    &&
    let sub = String.sub authority.host 0 (String.length authority.host - suffix_len) in
    not (String.contains sub '.') && is_dns_label sub)
;;

let parse_tailscale_funnel_origin text =
  let suffix = ".ts.net" in
  let suffix_len = String.length suffix in
  scan_https_origins text ~accept:(fun (authority : Http_origin.host_port) ->
    authority.port <> Some 0
    && String.ends_with ~suffix authority.host
    && String.length authority.host > suffix_len
    &&
    let prefix = String.sub authority.host 0 (String.length authority.host - suffix_len) in
    let labels = String.split_on_char '.' prefix in
    labels <> [] && List.for_all is_dns_label labels)
;;

let parse_origin_for_provider = function
  | Cloudflared -> parse_cloudflared_origin
  | Tailscale_funnel -> parse_tailscale_funnel_origin
;;

let configured_public_https_origin () =
  match Env_config_core.masc_http_base_url_opt () with
  | None -> None
  | Some raw ->
    let trimmed = Host_address.trim_trailing_slashes (String.trim raw) in
    (match Server_request_authority.parse_serialized_origin trimmed with
     | Ok ({ Http_origin.scheme = Http_origin.Https; authority } as origin)
       when authority.port <> Some 0
            && Server_request_authority.is_public_dns_host authority.host ->
       Some (Server_request_authority.serialized_origin_to_string origin)
     | Ok { Http_origin.scheme = Http_origin.Https | Http_origin.Http; _ }
     | Error `Malformed -> None)
;;

let fallback_bin_dirs = [ "/opt/homebrew/bin"; "/usr/local/bin" ]

let is_executable_file path =
  try
    let st = Unix.stat path in
    match st.Unix.st_kind with
    | Unix.S_REG ->
      Unix.access path [ Unix.X_OK ];
      true
    | Unix.S_DIR
    | Unix.S_CHR
    | Unix.S_BLK
    | Unix.S_LNK
    | Unix.S_FIFO
    | Unix.S_SOCK -> false
  with
  | Unix.Unix_error _ -> false
;;

let detect_binary_in_path ?path_env name =
  if name = "" || String.contains name '/' || String.contains name '\x00'
  then None
  else (
    let raw_path =
      match path_env with
      | Some value -> value
      | None -> Option.value ~default:"" (Sys.getenv_opt "PATH")
    in
    let path_dirs =
      String.split_on_char ':' raw_path
      |> List.filter (fun dir -> not (Filename.is_relative dir))
    in
    let extra_dirs =
      match path_env with
      | Some _ -> []
      | None ->
        List.filter (fun dir -> not (List.mem dir path_dirs)) fallback_bin_dirs
    in
    let dirs = path_dirs @ extra_dirs in
    List.find_map
      (fun dir ->
         let candidate = Filename.concat dir name in
         if is_executable_file candidate then Some candidate else None)
      dirs)
;;

let validate_loopback_http_target raw =
  let trimmed = Host_address.trim_trailing_slashes (String.trim raw) in
  match Server_request_authority.parse_serialized_origin trimmed with
  | Ok ({ Http_origin.scheme = Http_origin.Http; authority } as origin)
    when authority.port <> Some 0 && Host_address.is_loopback_host authority.host ->
    Ok (Server_request_authority.serialized_origin_to_string origin)
  | Ok { Http_origin.scheme = Http_origin.Http | Http_origin.Https; _ }
  | Error `Malformed ->
    Error "local webhook tunnel target must be a loopback http:// origin"
;;

type owned_fd = {
  fd : Unix.file_descr;
  mutable closed : bool;
}

let make_owned_fd fd =
  Unix.set_nonblock fd;
  { fd; closed = false }
;;

let close_owned owned =
  if not owned.closed
  then (
    owned.closed <- true;
    try Unix.close owned.fd with
    | Unix.Unix_error _ -> ())
;;

let rec waitpid_blocking pid =
  try Some (snd (Unix.waitpid [] pid)) with
  | Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_blocking pid
  | Unix.Unix_error (Unix.ECHILD, _, _) -> None
;;

(* Serialize signalling and waitpid so an already-reaped PID cannot be signalled. *)
type managed_process = {
  pid : int;
  reap_mu : Mutex.t;
  mutable reaped : bool;
  mutable exit_status : Unix.process_status option;
}

let make_managed_process ~pid =
  { pid; reap_mu = Mutex.create (); reaped = false; exit_status = None }
;;

let with_mutex mu f =
  Mutex.lock mu;
  Fun.protect ~finally:(fun () -> Mutex.unlock mu) f
;;

let poll_reap_nonblocking (proc : managed_process) =
  with_mutex proc.reap_mu (fun () ->
    if proc.reaped
    then Some proc.exit_status
    else (
      let rec poll () =
        try
          let wpid, status = Unix.waitpid [ Unix.WNOHANG ] proc.pid in
          if wpid = 0
          then None
          else (
            proc.reaped <- true;
            proc.exit_status <- Some status;
            Some (Some status))
        with
        | Unix.Unix_error (Unix.EINTR, _, _) -> poll ()
        | Unix.Unix_error (Unix.ECHILD, _, _) ->
          proc.reaped <- true;
          Some proc.exit_status
      in
      poll ()))
;;

let signal_child proc signal =
  (* [create_process_env] returns a foreground child, not a new process group. *)
  let rec send () =
    try Unix.kill proc.pid signal with
    | Unix.Unix_error (Unix.EINTR, _, _) -> send ()
    | Unix.Unix_error (Unix.ESRCH, _, _) -> ()
  in
  if not proc.reaped then send ()
;;

let kill_and_reap (proc : managed_process) =
  with_mutex proc.reap_mu (fun () -> signal_child proc Sys.sigterm);
  let started = Mtime_clock.counter () in
  let rec await () =
    match poll_reap_nonblocking proc with
    | Some _ -> ()
    | None when Mtime.Span.to_float_ns (Mtime_clock.count started) < 1.5e9 ->
      Unix.sleepf 0.02;
      await ()
    | None ->
      with_mutex proc.reap_mu (fun () ->
        if not proc.reaped
        then (
          signal_child proc Sys.sigkill;
          proc.exit_status <- waitpid_blocking proc.pid;
          proc.reaped <- true))
  in
  await ()
;;

let describe_exit_status = function
  | None -> "tunnel process exited"
  | Some (Unix.WEXITED code) -> Printf.sprintf "tunnel process exited with code %d" code
  | Some (Unix.WSIGNALED sig_num) ->
    Printf.sprintf "tunnel process terminated by signal %d" sig_num
  | Some (Unix.WSTOPPED sig_num) ->
    Printf.sprintf "tunnel process stopped by signal %d" sig_num
;;

let tail_snippet buf =
  let text = String.trim (Buffer.contents buf) in
  if text = ""
  then None
  else (
    let lines =
      String.split_on_char '\n' text
      |> List.map String.trim
      |> List.filter (fun s -> s <> "")
    in
    let rev = List.rev lines in
    let rec take n acc = function
      | [] -> acc
      | _ when n <= 0 -> acc
      | x :: xs -> take (n - 1) (x :: acc) xs
    in
    let last_lines = String.concat " | " (take 3 [] rev) |> String_util.sanitize_utf8 in
    if String.length last_lines > 280
    then Some (String_util.utf8_prefix ~max_bytes:280 last_lines ^ "...")
    else Some last_lines)
;;

type starting_slot = {
  id : int;
  provider : provider;
  local_target : string;
  cancel_requested : bool Atomic.t;
  proc : managed_process option Atomic.t;
  finished : bool Atomic.t;
}

type running_tunnel = {
  id : int;
  provider : provider;
  public_origin : string;
  local_target : string;
  proc : managed_process;
  started_at : float;
}

type tunnel_state =
  | Stopped of { last_error : string option }
  | Starting of starting_slot
  | Running of running_tunnel

let state_mu = Mutex.create ()
let next_tunnel_id = ref 0
let state_ref : tunnel_state ref = ref (Stopped { last_error = None })

let with_state_lock f = with_mutex state_mu f

let mark_starting_finished (slot : starting_slot) =
  Atomic.set slot.finished true
;;

let wait_starting_finished ~timeout_sec (slot : starting_slot) =
  let started = Mtime_clock.now () in
  let rec loop () =
    if Atomic.get slot.finished
    then ()
    else (
      let elapsed =
        Mtime.Span.to_float_ns (Mtime.span started (Mtime_clock.now ())) /. 1e9
      in
      if elapsed >= timeout_sec
      then ()
      else (
        Unix.sleepf 0.02;
        loop ()))
  in
  loop ()
;;

let current_state_locked () =
  (match !state_ref with
   | Running r ->
     (match poll_reap_nonblocking r.proc with
      | None -> ()
      | Some status ->
        Server_request_authority.clear_webhook_tunnel_origin ();
        state_ref := Stopped { last_error = Some (describe_exit_status status) })
   | Starting _ | Stopped _ -> ());
  !state_ref
;;

let effective_public_https_origin () =
  let running_origin =
    with_state_lock (fun () ->
      match current_state_locked () with
      | Running r -> Some r.public_origin
      | Starting _ | Stopped _ -> None)
  in
  match running_origin with
  | Some _ as active -> active
  | None -> configured_public_https_origin ()
;;

let drain_nonblocking_once ~buf owned =
  if owned.closed
  then false
  else (
    let rec read_all got_any =
      try
        let n = Unix.read owned.fd buf 0 (Bytes.length buf) in
        if n = 0
        then (
          close_owned owned;
          got_any)
        else read_all true
      with
      | Unix.Unix_error (Unix.EINTR, _, _) -> read_all got_any
      | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> got_any
      | Unix.Unix_error _ ->
        close_owned owned;
        got_any
    in
    read_all false)
;;

let spawn_drain_and_reaper ~(tunnel_id : int) ~(proc : managed_process)
    ~(stdout_owned : owned_fd) ~(stderr_owned : owned_fd) () =
  let _tid =
    Thread.create
      (fun () ->
         let drain_buffer = Bytes.create 4096 in
         let exit_status =
           Fun.protect
             ~finally:(fun () ->
               close_owned stdout_owned;
               close_owned stderr_owned)
             (fun () ->
                let rec monitor () =
                  let got_out = drain_nonblocking_once ~buf:drain_buffer stdout_owned in
                  let got_err = drain_nonblocking_once ~buf:drain_buffer stderr_owned in
                  match poll_reap_nonblocking proc with
                  | Some status -> status
                  | None ->
                    if not got_out && not got_err then Unix.sleepf 0.05;
                    monitor ()
                in
                monitor ())
         in
         with_state_lock (fun () ->
           match !state_ref with
           | Running r when r.id = tunnel_id ->
             Server_request_authority.clear_webhook_tunnel_origin ();
             state_ref := Stopped { last_error = Some (describe_exit_status exit_status) }
           | Running _ | Starting _ | Stopped _ -> ()))
      ()
  in
  ()
;;

let max_startup_capture_bytes = 32_768
let default_startup_timeout_sec = 20.0
let startup_poll_interval_sec = 0.02

type line_stream = {
  owned : owned_fd;
  pending : Buffer.t;
}

let make_line_stream owned = { owned; pending = Buffer.create 512 }

let extract_complete_lines (stream : line_stream) =
  let raw = Buffer.contents stream.pending in
  let len = String.length raw in
  let rec split acc line_start i =
    if i >= len
    then List.rev acc, line_start
    else if raw.[i] = '\n' || raw.[i] = '\r'
    then (
      let line = String.sub raw line_start (i - line_start) in
      split (line :: acc) (i + 1) (i + 1))
    else split acc line_start (i + 1)
  in
  let lines, remainder_start = split [] 0 0 in
  if remainder_start > 0
  then (
    let rem = String.sub raw remainder_start (len - remainder_start) in
    Buffer.clear stream.pending;
    Buffer.add_string stream.pending rem);
  lines
;;

let flush_remaining_line (stream : line_stream) =
  if Buffer.length stream.pending = 0
  then []
  else (
    let line = Buffer.contents stream.pending in
    Buffer.clear stream.pending;
    [ line ])
;;

let wait_for_startup_origin ~provider ~cancel_requested ~proc ~stdout_owned
    ~stderr_owned ~timeout_sec =
  let parse = parse_origin_for_provider provider in
  let diag_capture = Buffer.create 1024 in
  let stdout_stream = make_line_stream stdout_owned in
  let stderr_stream = make_line_stream stderr_owned in
  let chunk = Bytes.create 4096 in
  let started = Mtime_clock.now () in
  let append_diag line =
    let remaining = max_startup_capture_bytes - Buffer.length diag_capture in
    if remaining > 1
    then (
      let piece =
        if String.length line + 1 <= remaining
        then line ^ "\n"
        else String.sub line 0 (remaining - 1) ^ "\n"
      in
      Buffer.add_string diag_capture piece)
  in
  let read_stream (stream : line_stream) =
    if stream.owned.closed
    then false, []
    else (
      let rec drain got_any =
        try
          let n = Unix.read stream.owned.fd chunk 0 (Bytes.length chunk) in
          if n = 0
          then (
            close_owned stream.owned;
            let lines = extract_complete_lines stream @ flush_remaining_line stream in
            true, lines)
          else (
            (* Cap per-line buffer so an un-terminated binary flood stays bounded. *)
            if Buffer.length stream.pending < max_startup_capture_bytes
            then Buffer.add_subbytes stream.pending chunk 0 n;
            drain true)
        with
        | Unix.Unix_error (Unix.EINTR, _, _) -> drain got_any
        | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) ->
          got_any, extract_complete_lines stream
        | Unix.Unix_error _ ->
          close_owned stream.owned;
          let lines = extract_complete_lines stream @ flush_remaining_line stream in
          true, lines
      in
      drain false)
  in
  let scan_lines lines =
    List.iter append_diag lines;
    List.find_map parse lines
  in
  let check_candidate origin =
    (* Let an immediately exiting banner writer finish before reporting readiness. *)
    Unix.sleepf startup_poll_interval_sec;
    if Atomic.get cancel_requested
    then Error `Cancelled
    else
      match poll_reap_nonblocking proc with
      | Some status -> Error (`Exited (Some (describe_exit_status status)))
      | None -> Ok origin
  in
  let rec loop () =
    if Atomic.get cancel_requested
    then Error `Cancelled
    else (
      let got_out, out_lines = read_stream stdout_stream in
      match scan_lines out_lines with
      | Some origin -> check_candidate origin
      | None ->
        let got_err, err_lines = read_stream stderr_stream in
        (match scan_lines err_lines with
         | Some origin -> check_candidate origin
         | None ->
           let elapsed =
             Mtime.Span.to_float_ns (Mtime.span started (Mtime_clock.now ())) /. 1e9
           in
           if elapsed >= timeout_sec
           then Error (`Timeout (tail_snippet diag_capture))
           else if stdout_stream.owned.closed && stderr_stream.owned.closed
           then Error (`Exited (tail_snippet diag_capture))
           else (
             match poll_reap_nonblocking proc with
             | Some status -> Error (`Exited (Some (describe_exit_status status)))
             | None ->
               if not got_out && not got_err then Unix.sleepf startup_poll_interval_sec;
               loop ())))
  in
  loop ()
;;

let stop () =
  let action =
    with_state_lock (fun () ->
      match !state_ref with
      | Stopped _ ->
        Server_request_authority.clear_webhook_tunnel_origin ();
        `Nothing
      | Starting slot ->
        Atomic.set slot.cancel_requested true;
        `Cancel_starting slot
      | Running r ->
        Server_request_authority.clear_webhook_tunnel_origin ();
        state_ref := Stopped { last_error = None };
        `Kill_running r.proc)
  in
  match action with
  | `Nothing -> ()
  | `Kill_running proc -> kill_and_reap proc
  | `Cancel_starting slot ->
    (match Atomic.get slot.proc with
     | Some proc ->
       (* The startup thread owns cleanup. *)
       with_mutex proc.reap_mu (fun () -> signal_child proc Sys.sigterm)
     | None -> ());
    wait_starting_finished ~timeout_sec:5.0 slot
;;

let () = Stdlib.at_exit (fun () -> stop ())

let argv_for_provider ~bin ~local_target = function
  | Cloudflared -> [ bin; "tunnel"; "--no-autoupdate"; "--url"; local_target ]
  | Tailscale_funnel -> [ bin; "funnel"; local_target ]
;;

let provider_env () =
  let absolute name =
    match Sys.getenv_opt name with
    | Some path when not (Filename.is_relative path) -> Some (name ^ "=" ^ path)
    | Some _ | None -> None
  in
  Array.of_list
    ("PATH=/usr/bin:/bin" :: "LANG=C" :: List.filter_map absolute [ "HOME"; "TMPDIR" ])
;;

let launch_provider ~bin ~provider ~local_target =
  let close fd = try Unix.close fd with Unix.Unix_error _ -> () in
  let pipe f =
    let reader, writer = Unix.pipe ~cloexec:true () in
    Fun.protect ~finally:(fun () -> close writer) (fun () ->
      try
        let owned = make_owned_fd reader in
        f owned writer
      with exn ->
        close reader;
        raise exn)
  in
  try
    let argv = Array.of_list (argv_for_provider ~bin ~local_target provider) in
    let env = provider_env () in
    let input = Unix.openfile Filename.null [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    Fun.protect ~finally:(fun () -> close input) (fun () ->
      pipe (fun stdout_owned stdout_fd ->
        pipe (fun stderr_owned stderr_fd ->
          let started_at = Unix.gettimeofday () in
          let pid = Unix.create_process_env bin argv env input stdout_fd stderr_fd in
          Ok (make_managed_process ~pid, stdout_owned, stderr_owned, started_at))))
  with
  | Unix.Unix_error (err, fn, _) -> Error (fn ^ ": " ^ Unix.error_message err)
  | Failure reason | Invalid_argument reason -> Error reason
;;

let start_supervised ~provider ~local_target ~bin ~startup_timeout_sec () =
  match validate_loopback_http_target local_target with
  | Error reason -> Error (Invalid_local_target reason)
  | Ok normalized_target ->
    let reservation =
      with_state_lock (fun () ->
        match current_state_locked () with
        | Running r when r.provider = provider && String.equal r.local_target normalized_target ->
          Ok `Already_running
        | Running r when r.provider = provider ->
          Error
            (Start_failed
               "webhook tunnel is already running for a different local target; stop it first")
        | Running r -> Error (Different_provider_running r.provider)
        | Starting _ -> Error Already_starting
        | Stopped _ ->
          incr next_tunnel_id;
          let slot =
            { id = !next_tunnel_id
            ; provider
            ; local_target = normalized_target
            ; cancel_requested = Atomic.make false
            ; proc = Atomic.make None
            ; finished = Atomic.make false
            }
          in
          state_ref := Starting slot;
          Ok (`Reserved slot))
    in
    (match reservation with
     | Error _ as err -> err
     | Ok `Already_running -> Ok ()
     | Ok (`Reserved slot) ->
       Fun.protect
         ~finally:(fun () -> mark_starting_finished slot)
         (fun () ->
            let finish_failed ~record_error err =
              with_state_lock (fun () ->
                match !state_ref with
                | Starting s when s.id = slot.id ->
                  state_ref := Stopped { last_error = record_error }
                | Starting _ | Running _ | Stopped _ -> ());
              Error err
            in
            if Atomic.get slot.cancel_requested
            then finish_failed ~record_error:None Cancelled
            else (
              match launch_provider ~bin ~provider ~local_target:normalized_target with
              | Error reason ->
                let msg =
                  Printf.sprintf "failed to launch %s: %s" (provider_label provider) reason
                in
                finish_failed ~record_error:(Some msg) (Start_failed msg)
              | Ok (proc, stdout_owned, stderr_owned, started_at) ->
                Atomic.set slot.proc (Some proc);
                let cleanup_child () =
                  kill_and_reap proc;
                  close_owned stdout_owned;
                  close_owned stderr_owned
                in
                let startup_result =
                  try
                    wait_for_startup_origin
                      ~provider
                      ~cancel_requested:slot.cancel_requested
                      ~proc
                      ~stdout_owned
                      ~stderr_owned
                      ~timeout_sec:startup_timeout_sec
                  with
                  | exn ->
                    cleanup_child ();
                    let msg =
                      Printf.sprintf "tunnel startup failed: %s" (Printexc.to_string exn)
                    in
                    ignore (finish_failed ~record_error:(Some msg) (Start_failed msg));
                    raise exn
                in
                (match startup_result with
                 | Error `Cancelled ->
                   cleanup_child ();
                   finish_failed ~record_error:None Cancelled
                 | Error (`Timeout snippet) ->
                   cleanup_child ();
                   let base =
                     Printf.sprintf
                       "%s did not emit a public HTTPS URL within %.0fs"
                       (provider_label provider)
                       startup_timeout_sec
                   in
                   let msg =
                     match snippet with
                     | None -> base
                     | Some detail -> Printf.sprintf "%s (%s)" base detail
                   in
                   finish_failed ~record_error:(Some msg) (Start_failed msg)
                 | Error (`Exited _) when Atomic.get slot.cancel_requested ->
                   cleanup_child ();
                   finish_failed ~record_error:None Cancelled
                 | Error (`Exited snippet) ->
                   cleanup_child ();
                   let base =
                     Printf.sprintf
                       "%s exited during startup"
                       (provider_label provider)
                   in
                   let msg =
                     match snippet with
                     | None -> base
                     | Some detail -> Printf.sprintf "%s: %s" base detail
                   in
                   finish_failed ~record_error:(Some msg) (Start_failed msg)
                 | Ok parsed_origin ->
                   let publish_result =
                     with_state_lock (fun () ->
                       match !state_ref, poll_reap_nonblocking proc with
                       | Starting s, Some status when s.id = slot.id && not (Atomic.get slot.cancel_requested) ->
                         let msg = describe_exit_status status in
                         state_ref := Stopped { last_error = Some msg };
                         Error (Start_failed msg)
                       | Starting s, None when s.id = slot.id && not (Atomic.get slot.cancel_requested) ->
                         (match Server_request_authority.set_webhook_tunnel_origin parsed_origin with
                          | Error `Malformed ->
                            let msg =
                              Printf.sprintf
                                "%s emitted an invalid tunnel origin: %s"
                                (provider_label provider)
                                parsed_origin
                            in
                            state_ref := Stopped { last_error = Some msg };
                            Error (Start_failed msg)
                          | Ok admitted_origin ->
                            let canonical =
                              Server_request_authority.serialized_origin_to_string admitted_origin
                            in
                            state_ref
                            := Running
                                 { id = slot.id
                                 ; provider
                                 ; public_origin = canonical
                                 ; local_target = normalized_target
                                 ; proc
                                 ; started_at
                                 };
                            Ok ())
                       | Starting s, _ when s.id = slot.id ->
                         state_ref := Stopped { last_error = None };
                         Error Cancelled
                       | (Starting _ | Running _ | Stopped _), _ -> Error Cancelled)
                   in
                   (match publish_result with
                    | Ok () ->
                      (try
                         spawn_drain_and_reaper
                           ~tunnel_id:slot.id
                           ~proc
                           ~stdout_owned
                           ~stderr_owned
                           ();
                         Ok ()
                       with
                       | exn ->
                         let msg =
                           Printf.sprintf
                             "failed to start tunnel monitor thread: %s"
                             (Printexc.to_string exn)
                         in
                         with_state_lock (fun () ->
                           match !state_ref with
                           | Running r when r.id = slot.id ->
                             Server_request_authority.clear_webhook_tunnel_origin ();
                             state_ref := Stopped { last_error = Some msg }
                           | Running _ | Starting _ | Stopped _ -> ());
                         cleanup_child ();
                         Error (Start_failed msg))
                    | Error _ as err ->
                      cleanup_child ();
                      err)))))
;;

let resolve_provider_and_binary requested =
  match requested with
  | Some provider ->
    (match detect_binary_in_path (provider_binary_name provider) with
     | Some bin -> Ok (provider, bin)
     | None ->
       Error
         (Binary_not_found
            (Printf.sprintf
               "%s binary (%s) is not installed on PATH (%s)"
               (provider_label provider)
               (provider_binary_name provider)
               (provider_install_hint provider))))
  | None ->
    (match detect_binary_in_path (provider_binary_name Cloudflared) with
     | Some bin -> Ok (Cloudflared, bin)
     | None ->
       (match detect_binary_in_path (provider_binary_name Tailscale_funnel) with
        | Some bin -> Ok (Tailscale_funnel, bin)
        | None ->
          Error
            (Binary_not_found
               "no supported HTTPS tunnel binary found on PATH; install cloudflared (brew install cloudflared) or tailscale")))
;;

let start ?provider ~local_target () =
  match validate_loopback_http_target local_target with
  | Error reason -> Error (Invalid_local_target reason)
  | Ok normalized_target ->
    let auto_check =
      match provider with
      | Some _ -> `Proceed
      | None ->
        with_state_lock (fun () ->
          match current_state_locked () with
          | Running r when String.equal r.local_target normalized_target -> `Already_running
          | Running _ ->
            `Target_mismatch
              "webhook tunnel is already running for a different local target; stop it first"
          | Starting _ | Stopped _ -> `Proceed)
    in
    (match auto_check with
     | `Already_running -> Ok ()
     | `Target_mismatch msg -> Error (Start_failed msg)
     | `Proceed ->
       (match resolve_provider_and_binary provider with
        | Error _ as err -> err
        | Ok (resolved_provider, bin) ->
          start_supervised
            ~provider:resolved_provider
            ~local_target:normalized_target
            ~bin
            ~startup_timeout_sec:default_startup_timeout_sec
            ()))
;;

let available_providers_json () =
  let entry provider =
    let installed = Option.is_some (detect_binary_in_path (provider_binary_name provider)) in
    `Assoc
      [ "id", `String (provider_to_string provider)
      ; "label", `String (provider_label provider)
      ; "installed", `Bool installed
      ; "install_hint", `String (provider_install_hint provider)
      ]
  in
  `List [ entry Cloudflared; entry Tailscale_funnel ]
;;

let string_opt_json = function
  | Some s -> `String s
  | None -> `Null
;;

let float_opt_json = function
  | Some f -> `Float f
  | None -> `Null
;;

let status_json () =
  let state_str, provider_opt, public_origin_opt, local_target_opt, started_at_opt, last_error_opt =
    with_state_lock (fun () ->
      match current_state_locked () with
      | Stopped { last_error } -> "stopped", None, None, None, None, last_error
      | Starting s -> "starting", Some s.provider, None, Some s.local_target, None, None
      | Running r ->
        ( "running"
        , Some r.provider
        , Some r.public_origin
        , Some r.local_target
        , Some r.started_at
        , None ))
  in
  let configured_origin = configured_public_https_origin () in
  let effective_origin, effective_source =
    match public_origin_opt, configured_origin with
    | Some origin, _ -> Some origin, "tunnel"
    | None, Some origin -> Some origin, "configured"
    | None, None -> None, "none"
  in
  `Assoc
    [ "state", `String state_str
    ; "provider", string_opt_json (Option.map provider_to_string provider_opt)
    ; "public_origin", string_opt_json public_origin_opt
    ; "configured_public_origin", string_opt_json configured_origin
    ; "effective_public_origin", string_opt_json effective_origin
    ; "effective_source", `String effective_source
    ; "local_target", string_opt_json local_target_opt
    ; "started_at", float_opt_json started_at_opt
    ; "last_error", string_opt_json last_error_opt
    ; "scope", `String "POST /api/v1/lane-webhooks/<installation>/<binding>"
    ; "available_providers", available_providers_json ()
    ]
;;
