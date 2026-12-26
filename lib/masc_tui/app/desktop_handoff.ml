open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_term

let is_existing_dir path =
  try Sys.is_directory path with Sys_error _ -> false

let artifact_export_dirs ?(getenv = Sys.getenv_opt) ?(is_dir = is_existing_dir)
    ~base_path () =
  let in_downloads =
    Option.bind (getenv "HOME") Local_operator_login.nonblank_trimmed
    |> Option.map (fun home -> Filename.concat home "Downloads")
    |> Option.to_list
    |> List.filter is_dir
    |> List.map (fun downloads -> Filename.concat downloads "masc-artifacts")
  in
  let in_workspace =
    Option.to_list base_path
    |> List.map (fun base_path ->
           Filename.concat (Common.masc_dir_from_base_path ~base_path) "exports")
  in
  in_downloads @ in_workspace

let rec save_in_first save = function
  | [] -> Error "there is no Downloads folder and no workspace to save it in"
  | [ dir ] -> save dir
  | dir :: others -> (
      match save dir with
      | Ok _ as saved -> saved
      | Error _ -> save_in_first save others)

let normalize_export_ext ext =
  match String.lowercase_ascii (String.trim ext) with
  | ".html" | "html" -> ".html"
  | ".md" | "md" | "markdown" -> ".md"
  | (".png" | ".jpg" | ".webp" | ".gif") as image -> image
  | _ -> ".bin"

let build_artifact_export_filename ~filename_stem ~id ~ext =
  let safe_ext = normalize_export_ext ext in
  let raw_stem = Common.safe_filename (String.trim filename_stem) in
  let stem =
    let s =
      if String.length raw_stem > 48 then String.sub raw_stem 0 48 else raw_stem
    in
    if String.equal s "" then "artifact" else s
  in
  let safe_id = Common.safe_filename (String.trim id) in
  let stripped_id =
    if String.starts_with ~prefix:"artifact-" safe_id
       && String.length safe_id > String.length "artifact-"
    then
      String.sub safe_id
        (String.length "artifact-")
        (String.length safe_id - String.length "artifact-")
    else safe_id
  in
  let short_id =
    let len = String.length stripped_id in
    if len > 8 then String.sub stripped_id (len - 8) 8 else stripped_id
  in
  let suffix =
    if String.equal short_id "" then "" else "-" ^ short_id
  in
  stem ^ suffix ^ safe_ext

let openable_extensions = [ ".html"; ".md"; ".png"; ".jpg"; ".webp"; ".gif" ]

let is_safe_local_export_file path =
  let lower = String.lowercase_ascii (String.trim path) in
  let ext_ok =
    List.exists (fun suffix -> String.ends_with ~suffix lower) openable_extensions
  in
  if not ext_ok then false
  else
    try
      let st = Unix.lstat path in
      match st.Unix.st_kind with
      | Unix.S_REG -> true
      | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
      | Unix.S_SOCK ->
          false
    with Unix.Unix_error _ -> false

let url_opener_timeout_s = 3.0

let kill_and_reap_pid pid =
  (match Unix.kill pid Sys.sigkill with
   | () -> ()
   | exception Unix.Unix_error _ -> ());
  let rec reap () =
    match Unix.waitpid [] pid with
    | _, _ -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
    | exception Unix.Unix_error _ -> ()
  in
  reap ()

let wait_reap_pid ?(timeout_s = url_opener_timeout_s)
    ?(cancelled = fun () -> false) pid =
  let timeout_s =
    if Float.is_finite timeout_s && timeout_s > 0.0 then timeout_s
    else url_opener_timeout_s
  in
  let deadline = Clock.Mono.after_s (Clock.Mono.now ()) timeout_s in
  let rec loop poll_s =
    if cancelled () then begin
      kill_and_reap_pid pid;
      Error "url opener cancelled"
    end
    else
      match Unix.waitpid [ Unix.WNOHANG ] pid with
      | 0, _ ->
          let remaining =
            Clock.Mono.seconds_since deadline ~since:(Clock.Mono.now ())
          in
          if remaining <= 0.0 then begin
            kill_and_reap_pid pid;
            Error (Printf.sprintf "url opener timed out after %.1fs" timeout_s)
          end
          else begin
            Unix.sleepf (Float.min poll_s remaining);
            loop (Float.min 0.025 (poll_s *. 1.5))
          end
      | _, Unix.WEXITED 0 -> Ok ()
      | _, Unix.WEXITED code ->
          Error (Printf.sprintf "url opener exited with status %d" code)
      | _, Unix.WSIGNALED sig_num ->
          Error (Printf.sprintf "url opener stopped by signal %d" sig_num)
      | _, Unix.WSTOPPED sig_num ->
          kill_and_reap_pid pid;
          Error (Printf.sprintf "url opener stopped by signal %d" sig_num)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop poll_s
      | exception Unix.Unix_error (Unix.ECHILD, _, _) -> Ok ()
      | exception Unix.Unix_error (err, fn, _) ->
          kill_and_reap_pid pid;
          Error (Printf.sprintf "%s: %s" fn (Unix.error_message err))
  in
  try loop 0.005 with
  | Eio.Cancel.Cancelled _ as ex ->
      Eio.Cancel.protect (fun () -> kill_and_reap_pid pid);
      raise ex
  | ex ->
      kill_and_reap_pid pid;
      raise ex

let run_cancellable_systhread ~closed fn =
  let cancel_flag = Atomic.make false in
  let is_cancelled () = Atomic.get cancel_flag || Atomic.get closed in
  let done_p, done_u = Eio.Promise.create () in
  let result_ref = ref None in
  Eio.Fiber.both
    (fun () ->
      try Eio.Promise.await done_p
      with Eio.Cancel.Cancelled _ as ex ->
        Atomic.set cancel_flag true;
        raise ex)
    (fun () ->
      Fun.protect
        ~finally:(fun () -> Eio.Promise.resolve done_u ())
        (fun () ->
          let res =
            Eio_unix.run_in_systhread (fun () -> fn ~cancelled:is_cancelled)
          in
          result_ref := Some res));
  !result_ref

let open_url_sync ?timeout_s ?(cancelled = fun () -> false) url =
  let opener =
    match Executable_path.absolute_on_path "open" with
    | Some bin -> Some bin
    | None -> Executable_path.absolute_on_path "xdg-open"
  in
  match opener with
  | None -> Error "neither 'open' nor 'xdg-open' found on PATH"
  | Some bin -> (
      match Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 with
      | devnull ->
          Fun.protect
            ~finally:(fun () ->
              try Unix.close devnull with Unix.Unix_error _ -> ())
            (fun () ->
              if cancelled () then Error "url opener cancelled"
              else
                match
                  Unix.create_process bin [| bin; url |] devnull devnull devnull
                with
                | pid -> wait_reap_pid ?timeout_s ~cancelled pid
                | exception Unix.Unix_error (err, fn, _) ->
                    Error (Printf.sprintf "%s: %s" fn (Unix.error_message err)))
      | exception Unix.Unix_error (err, fn, _) ->
          Error (Printf.sprintf "%s: %s" fn (Unix.error_message err)))

let open_in_browser t address =
  Executor_state.fork_safe t (fun () ->
      match
        run_cancellable_systhread ~closed:t.Executor_state.closed (fun ~cancelled ->
            open_url_sync ~cancelled address)
      with
      | Some (Ok ()) | None -> ()
      | Some (Error detail) ->
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch = Atomic.get t.Executor_state.stream_epoch;
                 reply =
                   Msg.Reply_action_ack
                     {
                       label = Say.make ~ko:"외부 링크 열기" ~en:"Open external URL";
                       ack_scope = Msg.Ack_toast_only;
                       for_modal = None;
                       result = Error (Msg.Transport (Health.Other_io detail));
                     };
               }))

let open_local_export_file ?timeout_s ?cancelled path =
  if not (is_safe_local_export_file path) then
    Error ("refusing to open unsafe or missing export file: " ^ path)
  else open_url_sync ?timeout_s ?cancelled path

(* Run external clipboard tools off the UI domain via a cancellable, bounded
   systhread, capturing any OSC 52 payload instead of writing to [Terminal_out]
   from a background OS thread. Emitting OSC 52 back on the UI-domain fiber
   keeps every write strictly atomic with [Presenter.present_back]. *)
let copy_text_to_clipboard_async t ~in_tmux text =
  let session = Clipboard.copy_session Sys.getenv_opt in
  match
    run_cancellable_systhread ~closed:t.Executor_state.closed (fun ~cancelled ->
        let osc52_raw = ref None in
        let outcome =
          Clipboard.copy_text ~cancelled session
            ~write_osc52:(fun raw -> osc52_raw := Some raw)
            text
        in
        (outcome, !osc52_raw))
  with
  | None -> None
  | Some (outcome, osc52_raw) ->
      (match osc52_raw with
       | Some raw
         when (not (Atomic.get t.Executor_state.closed)) && not (Atomic.get t.Executor_state.editor_active) ->
           let seq = Clipboard.osc52_sequence ~in_tmux raw in
           Terminal_out.write seq;
           Terminal_out.flush ()
       | Some _ | None -> ());
      Some outcome

let publish_clipboard_outcome t ~epoch ~bytes outcome =
  let say = Clipboard.copy_outcome_say outcome in
  let label =
    Say.make
      ~ko:(Printf.sprintf "%s (%dB)" (Say.resolve Say.Lang_ko say) bytes)
      ~en:(Printf.sprintf "%s (%dB)" (Say.resolve Say.Lang_en say) bytes)
  in
  Ui_bus.publish_stream_receipt t.Executor_state.bus
    (Msg.Http_reply
       {
         epoch;
         reply =
           Msg.Reply_action_ack
             {
               label;
               ack_scope = Msg.Ack_toast_only;
               for_modal = None;
               result = Ok ();
             };
       })
