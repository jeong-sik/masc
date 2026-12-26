open Runtime_claude_error.Shared_json
open Result.Syntax

let login_environment ~account_home =
  Runtime_claude_account.selected_account (Runtime_official_account.Current (Some account_home))
  |> Result.map Runtime_official_account.environment
  |> Result.map_error (fun detail -> Runtime_claude_error.Invalid_config detail)
;;

(* What signs the CLI in depends on where its account came from.
   [Runtime_claude_environment_projection.inherited_names] gives a declared
   account home none of the credential or routing variables, so exporting one
   in the server's environment changes nothing for it: only a sign-in on that
   home does. An inherited account also runs on those variables. *)
let not_signed_in_detail source =
  match source with
  | Runtime_official_account.Declared_directory ->
    "Claude Code is not signed in on the account home this runtime declares. Sign that \
     home in with /login in the MASC TUI, or with `masc runtime-account-login --client claude \
     --account-home <the provider's account-home in runtime.toml>`. A declared account \
     home receives no credential or routing variable from the server environment, so \
     exporting one does not sign it in."
  | Runtime_official_account.Inherited_directory
  | Runtime_official_account.Inherited_user_home ->
    "Claude Code is not signed in and the server environment carries no CLI credential. \
     Sign in with `claude auth login`, or export the CLI credential/routing variables in \
     the server environment; the CLI loads no settings layer, so a settings-only \
     apiKeyHelper credential is not read."
;;

let parse_subscription ~source json =
  let stage = "auth status" in
  let* fields = assoc_at stage json in
  let* logged_in = required_bool stage "loggedIn" fields in
  if not logged_in then Error (Runtime_claude_error.Subscription_required (not_signed_in_detail source))
  else
    let* method_name = required_string stage "authMethod" fields in
    let* authentication = match method_name with
      | "claude.ai" -> Ok Runtime_claude_account.Claude_ai | "api_key" -> Ok Runtime_claude_account.Api_key
      | "oauth_token" -> Ok Runtime_claude_account.OAuth_token | "third_party" -> Ok Runtime_claude_account.Third_party
      | _ -> Runtime_claude_error.protocol_error stage "unsupported authentication method reported by Claude Code" in
    let* provider_name = required_string stage "apiProvider" fields in
    let* api_provider = match provider_name with
      | "firstParty" -> Ok Runtime_claude_account.First_party | "bedrock" -> Ok Runtime_claude_account.Bedrock
      | "vertex" -> Ok Runtime_claude_account.Vertex | "foundry" -> Ok Runtime_claude_account.Foundry | "mantle" -> Ok Runtime_claude_account.Mantle
      | _ -> Runtime_claude_error.protocol_error stage "unsupported API provider reported by Claude Code" in
    let* subscription_type = optional_string stage "subscriptionType" fields in
    Ok { Runtime_claude_account.authentication; subscription_type; api_provider }
;;

(* The CLI's stderr is the only witness when its stdout stops mid-document:
   keep an excerpt with the probe's failures so the next truncated probe
   names the crash instead of only the cut. The excerpt is flattened to one
   line, capped at 300 bytes on a UTF-8 boundary, with control bytes
   neutralised: the detail is shown in the UI. *)
let subscription_stderr_limit = 300

let subscription_stderr_excerpt stderr_buf =
  let mapped =
    Buffer.contents stderr_buf
    |> String.trim
    |> String.map (fun char ->
      if char = '\n' || char = '\r' || char = '\t' then ' '
      else if Char.code char < 0x20 || char = '\x7f' then '?'
      else char)
  in
  if mapped = "" then None
  else if String.length mapped <= subscription_stderr_limit then Some mapped
  else
    Some (String_util.utf8_prefix ~max_bytes:subscription_stderr_limit mapped ^ "…")

(* A document the CLI stopped in the middle names no reason by itself. The
   byte count tells a cut at the very start from one near the end. The probe
   decides "cut" where the text fails to parse, not from the error's wording,
   so this only annotates a failure it was already told is a cut document. *)
let note_cut_document ~bytes = function
  | Error (Runtime_claude_error.Protocol_error { stage; detail }) ->
      Error (Runtime_claude_error.Protocol_error { stage; detail = Printf.sprintf "%s (stdout %d bytes)" detail bytes })
  | ( Ok _
    | Error
        ( Runtime_claude_error.Invalid_config _ | Runtime_claude_error.Spawn_refused _ | Runtime_claude_error.Subscription_required _
        | Runtime_claude_error.Unsupported_control_request _ | Runtime_claude_error.Turn_transport_interrupted _
        | Runtime_claude_error.Context_window_exceeded _ | Runtime_claude_error.Turn_failed _ | Runtime_claude_error.Turn_failed_with_observation _
        | Runtime_claude_error.Startup_refused _ | Runtime_claude_error.Stopped_by_host _ | Runtime_claude_error.Quota_blocked _ | Runtime_claude_error.Process_exited _
        | Runtime_claude_error.Unhandled_exception _ | Runtime_claude_error.Timeout _ ) ) as result -> result

(* Puts what the CLI prints for an account -- its login
   status, its version, or what a purge deleted -- in a private temporary file
   for the length of one call.

   Claude Code exits before a write to a non-blocking pipe drains. On macOS
   (Claude Code 2.1.318, 2026-11-06) its [--help] reached a pipe as 1024 or
   2048 of its 22,344 bytes, and every cut [auth status] document the log
   recorded on 2026-11-05 stopped at exactly 512 bytes. A regular file
   takes each write whole, so the CLI's stdout is one: created 0600 in the
   folder of this process and unlinked before the CLI starts, then read back
   through a second descriptor once it exits. [cwd] names that path, so it
   must reach that folder, as one built from [Eio.Stdenv.fs] does. *)
let open_stdout_capture ~sw ~cwd =
  let path =
    Filename.temp_file ~temp_dir:(Runtime_process_folder.temp_dir ()) "claude-auth-status-" ".json"
  in
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () ->
      let file = Eio.Path.(cwd / path) in
      let reader = Eio.Path.open_in ~sw file in
      reader, Eio.Path.open_out ~sw ~create:`Never file)
;;

(* The boolean is true when the CLI exited cleanly but its stdout was not a
   complete JSON document. *)
let probe_auth_status ~mgr ~cwd ~account config =
  let stderr_buf = Buffer.create 256 in
  let enrich ~excerpt result =
    match result, excerpt with
    | Error (Runtime_claude_error.Protocol_error { stage; detail }), Some text ->
        true, Error (Runtime_claude_error.Protocol_error { stage; detail = detail ^ "; stderr: " ^ text })
    | Error (Runtime_claude_error.Protocol_error _), None -> false, result
    | ( Ok _
      | Error
          ( Runtime_claude_error.Invalid_config _ | Runtime_claude_error.Spawn_refused _ | Runtime_claude_error.Subscription_required _
          | Runtime_claude_error.Unsupported_control_request _ | Runtime_claude_error.Turn_transport_interrupted _
          | Runtime_claude_error.Context_window_exceeded _ | Runtime_claude_error.Turn_failed _ | Runtime_claude_error.Turn_failed_with_observation _
          | Runtime_claude_error.Startup_refused _ | Runtime_claude_error.Stopped_by_host _ | Runtime_claude_error.Quota_blocked _ | Runtime_claude_error.Process_exited _
          | Runtime_claude_error.Unhandled_exception _ | Runtime_claude_error.Timeout _ ) ),
      (None | Some _) -> false, result
  in
  let environment = Runtime_claude_command.client_environment account in
    try
    let spawned =
      Eio.Switch.run (fun sw ->
        let reader, writer = open_stdout_capture ~sw ~cwd in
        match
          Process_eio.spawn_child
            ~sw
            mgr
            ~cwd
            ~stdout:writer
            ~stderr:(Eio.Flow.buffer_sink stderr_buf)
            ~env:environment
            [ config.Runtime_claude_command.cli_path
            ; Runtime_native_tools.claude_setting_sources_arg
            ; "auth"; "status"; "--json" ]
        with
        | Error _ as refused -> refused
        | Ok child ->
          (* [auth status] exits 1 when signed out; both codes print the
             document. *)
          (match Eio.Process.await child with
           | `Exited (0 | 1) -> ()
           | (`Exited _ | `Signaled _) as status ->
             raise (Eio.Exn.create (Eio.Process.E (Eio.Process.Child_error status))));
          Ok (Eio.Buf_read.parse_exn ~max_size:max_int Eio.Buf_read.take_all reader))
    in
    match spawned with
    | Error refusal -> Error (Runtime_claude_error.Spawn_refused refusal), false
    | Ok stdout ->
    (* [Process.run] joins its stderr copier before it returns, so the buffer
       is drained here. *)
    let excerpt = subscription_stderr_excerpt stderr_buf in
    let parsed = Runtime_claude_error.parse_json_value ~stage:"auth status" (String.trim stdout) in
    let cut_document = Result.is_error parsed in
    let result =
      let* json = parsed in
      let* () = validate_unique_object_keys ~stage:"auth status" ~path:"$" json in
      parse_subscription
        ~source:(Runtime_official_account.source (Runtime_account_access.account account))
        json
    in
    let result =
      if cut_document then note_cut_document ~bytes:(String.length stdout) result else result
    in
    let attached, result = enrich ~excerpt result in
    (* Stderr that the detail does not carry still reaches the debug log:
       success-path warnings were inherited by the server log before this
       probe captured its stderr. *)
    if not attached then Option.iter (Log.Runtime_agent.debug "auth probe stderr: %s") excerpt;
    result, cut_document
  with
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      (* The child started: a refusal before it existed returned
         [Spawn_refused] above. A crashed probe may still have told its stderr
         why: keep what the copier had drained, best-effort past this point. *)
      let detail = Printexc.to_string exn in
      let detail =
        match subscription_stderr_excerpt stderr_buf with
        | None -> detail
        | Some text -> detail ^ "; stderr: " ^ text
      in
      Error (Runtime_claude_error.Protocol_error { stage = "auth status"; detail }), false
;;

(* [auth status] only reads. A CLI that exits cleanly after writing a cut
   document into a regular file stopped writing early, so one more probe is
   cheaper than failing the Keeper request. A second cut document is reported
   as the failure it is. *)
let read_subscription ~mgr ~cwd ~account config =
  let first, cut_document = probe_auth_status ~mgr ~cwd ~account config in
  if cut_document
  then (
    (* [cut_document] is only true for a [Protocol_error], so the first result
       carries the reason. *)
    (match first with
     | Ok _ -> ()
     | Error error ->
       Log.Runtime_agent.warn
         "auth probe returned a cut document, retrying once: %s"
         (Runtime_claude_error.error_to_string error));
    fst (probe_auth_status ~mgr ~cwd ~account config))
  else first
;;

let probe_subscription ~mgr ~clock ~cwd ~account config =
  let* () = Runtime_claude_command.validate_process_config config in
  let* config = Runtime_claude_command.with_program ~clock config in
  try
    with_idle_timeout clock config.Runtime_claude_command.admission_timeout_s (fun () ->
      read_subscription ~mgr ~cwd ~account config)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Idle_timeout seconds -> Error (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds seconds))
  | Eio.Time.Timeout as exn -> raise exn
;;
